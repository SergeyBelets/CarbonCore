import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import type { AddressInfo } from "node:net";
import {
  createPublicClient, createWalletClient, encodeFunctionData, keccak256, stringToHex,
  http, concatHex, sliceHex, toHex, zeroHash, type Account, type Address, type Hex, type Abi,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { AddressBookAbi, ERC2771ForwarderAbi, ParticipantNFTAbi, SponsorshipPolicyAbi } from "../../abi/index.ts";
import { config } from "../../config/config.js";
import { confirmedOperation, forwardRequestTypes, forwarderDomain, type RelayRequestBody } from "../../shared/metatx.ts";
import { monitor, relay, assertReady, type RelayContext } from "../src/relay.ts";
import { accountReplacement } from "../src/replacement.ts";
import { openControls } from "../src/policy.ts";
import { createRelayServer } from "../src/server.ts";
import { keys, localChain, startNode } from "./anvil.ts";

test("locked deployment, independent admission, signed relay, interrupted response, persistent fee and read-only recovery", async t => {
  const node = await startNode(18554, undefined, true);
  t.after(() => node.stop());
  const dir = mkdtempSync(join(tmpdir(), "strict-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const db = join(dir, "ledger.sqlite");
  const configFile = join(dir, "test.json");
  const d = node.deployment;
  const admin = privateKeyToAccount(keys.admin);
  const registrar = privateKeyToAccount(keys.deployer);
  const approver = privateKeyToAccount(keys.other);
  const user = privateKeyToAccount(keys.user);
  const account = privateKeyToAccount(keys.relayer);
  const chain = localChain(node.rpcUrl);
  const client = createPublicClient({ chain, transport: http(node.rpcUrl), cacheTime: 0 });
  const book = { address: d.addressBook, abi: AddressBookAbi };
  const epoch = await client.readContract({ ...book, functionName: "epoch" });
  const evidenceHash = keccak256(stringToHex("isolated-release"));
  const file = {
    signer: account.address, book: d.addressBook, epoch: Number(epoch), evidenceHash,
    chainId: d.chainId, groupLimit: 3, monitorMs: 2000, rpcSeats: 8, rpcPerSecond: 1000, weights: [4,2,3,1],
    priceCapWei: "6000000000", dailyWei: "1000000000000000000",
    warnBps: 7000, stopBps: 9000, maxPending: 4, confirmations: 1,
  };
  writeFileSync(configFile, JSON.stringify(file));
  assert.throws(() => openControls(configFile, db, d, user.address), /Invalid/);
  const ctx: RelayContext = {
    publicClient: client, deployment: d,
    walletClient: createWalletClient({ chain, transport: http(node.rpcUrl), account }),
    limits: config.relayer,
  };
  const open = () => {
    ctx.controls = openControls(configFile, db, d, account.address);
    const transport = http(node.rpcUrl, { fetchFn: ctx.controls.rpc.fetch, retryCount: 0 });
    ctx.publicClient = createPublicClient({ chain, transport, cacheTime: 0 });
    return ctx.controls.treasury;
  };
  let treasury = open();
  t.after(() => treasury.close());

  const send = async (signer: Account, address: Address, abi: Abi, functionName: string, args: unknown[] = []) => {
    const wallet = createWalletClient({ account: signer, chain, transport: http(node.rpcUrl) });
    const hash = await wallet.writeContract({ address, abi, functionName, args });
    const receipt = await client.waitForTransactionReceipt({ hash, pollingInterval: 100 });
    assert.equal(receipt.status, "success");
    return receipt;
  };
  const data = (id: bigint, i: number) => encodeFunctionData({
    abi: ParticipantNFTAbi, functionName: "updateProfile", args: [id, zeroHash, "ipfs://sample-" + i],
  });
  const selector = sliceHex(data(1n, 1), 0, 4);
  const policy = { address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi };
  await send(admin, policy.address, policy.abi, "setRelayer", [account.address, true]);
  await assert.rejects(assertReady(ctx, d.chainId), /locked/);
  const checkpoint = await client.getBlock();
  await send(admin, book.address, book.abi, "proposeAdmission", [epoch, {
    registrar: registrar.address, approver: approver.address, evidenceHash,
    checkpoint: checkpoint.number, checkpointHash: checkpoint.hash,
  }]);
  assert.equal(await client.readContract({ ...book, functionName: "writesOpen" }), false);
  await send(approver, book.address, book.abi, "approveAdmission", [epoch, evidenceHash]);
  await assert.rejects(assertReady({ ...ctx, controls: undefined }, d.chainId), /approved relay policy/);
  await monitor(ctx);
  await send(admin, policy.address, policy.abi, "setRule", [d.participantNft, selector, { enabled: true, role: zeroHash, dailyLimit: 3 }]);
  await monitor(ctx);
  assert.equal(treasury.status().state.healthy, 2);
  treasury.acknowledge(1, "local-start", true);
  const created = await send(user, d.participantNft, ParticipantNFTAbi, "createProfile", [zeroHash, "ipfs://sample-0"]);
  const id = BigInt(created.logs[0].topics[3]!);
  const used = () => client.readContract({ ...policy, functionName: "usageToday", args: [d.participantNft, selector, id] });
  const prepare = async (i: number) => {
    const origin = { objectRef: toHex(id, { size: 32 }), line: BigInt(i), part: 1n, sourceRef: toHex(4000 + i, { size: 32 }) };
    const raw = data(id, i);
    const deadline = Number((await client.getBlock()).timestamp) + 3600;
    await send(registrar, book.address, book.abi, "grantOperation", [
      epoch, origin, d.participantNft, id, user.address, raw, BigInt(deadline),
    ]);
    const key = await client.readContract({ ...book, functionName: "operationKey", args: [origin, d.participantNft, selector] });
    const payload = concatHex([raw, key, toHex(1, { size: 32 })]);
    const nonce = await client.readContract({ address: d.forwarder, abi: ERC2771ForwarderAbi, functionName: "nonces", args: [user.address] });
    const message = { from: user.address, to: d.participantNft, value: 0n, gas: 550000n, nonce, deadline, data: payload };
    const signature = await user.signTypedData({
      domain: forwarderDomain(config.contracts.forwarderName, d.chainId, d.forwarder),
      types: forwardRequestTypes, primaryType: "ForwardRequest", message,
    });
    const body: RelayRequestBody = { tokenId: String(id),
      request: { from: user.address, to: d.participantNft, value: "0", gas: "550000", deadline: String(deadline), data: payload, signature } };
    return { body, key, payload };
  };
  const first = await prepare(1);
  assert.equal(await confirmedOperation(client, book.address, first.key), null);
  const result = await relay(ctx, first.body);
  const receipt = await client.getTransactionReceipt({ hash: result.txHash });
  assert.equal((await confirmedOperation(client, book.address, first.key))?.txHash, result.txHash);
  assert.equal(await used(), 1);
  assert.equal(treasury.spent(checkpoint.timestamp / 86400n), receipt.gasUsed * receipt.effectiveGasPrice);
  await assert.rejects(client.call({ account: user.address, to: d.participantNft, data: first.payload }));
  assert.equal(treasury.outstanding().length, 0);
  const second = await prepare(2);
  const broadcast = ctx.publicClient.sendRawTransaction;
  ctx.publicClient.sendRawTransaction = async (arg) => { await broadcast(arg); throw Error("local reply interrupted"); };
  await assert.rejects(relay(ctx, second.body), { code: "OUTCOME_UNKNOWN" });
  assert.equal(treasury.status().state.pause, "UNCERTAIN");
  assert.equal(treasury.outstanding().length, 1);
  const saved = treasury.outstanding()[0];
  assert.ok(ctx.controls!.rpc.counters.start > 0 && ctx.controls!.rpc.counters.finish > 0 && ctx.controls!.rpc.counters.sync > 0);
  treasury.close();
  treasury = open();
  assert.equal(treasury.outstanding()[0].hash, saved.hash);
  await monitor(ctx);
  assert.equal(treasury.outstanding().length, 0);
  assert.equal(await used(), 2);
  const lost = await client.getTransactionReceipt({ hash: saved.hash });
  assert.equal(treasury.spent(checkpoint.timestamp / 86400n),
    receipt.gasUsed * receipt.effectiveGasPrice + lost.gasUsed * lost.effectiveGasPrice);
  const server = createRelayServer(ctx, { allowedOrigins: [], maxBodyBytes: 65536 });
  await new Promise<void>(r => server.listen(0, "127.0.0.1", r));
  t.after(() => { server.close(); });
  const base = "http://127.0.0.1:" + (server.address() as AddressInfo).port;
  assert.equal((await fetch(base + "/ready")).status, 503);
  assert.equal((await fetch(base + "/live")).status, 200);
  assert.equal((await fetch(base + "/operation/" + zeroHash)).status, 202);
  for (const route of ["/operation/" + second.key, "/result/" + saved.id]) {
    const res = await fetch(base + route);
    assert.equal(res.status, 200);
    assert.equal((await res.json() as { txHash: Hex }).txHash, saved.hash);
  }
  assert.ok(ctx.controls!.rpc.counters.read > 0);
  const third = await prepare(3);
  await assert.rejects(relay(ctx, third.body), { code: "NOT_READY" });
  assert.equal(await used(), 2);
  await monitor(ctx);
  treasury.acknowledge(Number(treasury.status().signals.find(r => r.reason === "UNCERTAIN")?.seq), "checked-result", true);
  assert.equal((await fetch(base + "/ready")).status, 200);
  const direct = createWalletClient({ account: user, chain, transport: http(node.rpcUrl) });
  const directHash = await direct.sendTransaction({ to: d.participantNft, data: third.payload });
  await client.waitForTransactionReceipt({ hash: directHash });
  assert.equal((await confirmedOperation(client, book.address, third.key))?.txHash, directHash);
  await assert.rejects(relay(ctx, third.body), { code: "CALL_REVERTED" });
  assert.equal(await used(), 2);
  // A real mined revert after a rule change still costs the sponsor gas. Only the business
  // transaction and the per-profile usage revert. The exact input remains unspent.
  const fourth = await prepare(4);
  const sendRaw = ctx.publicClient.sendRawTransaction;
  const beforeFee = treasury.spent(checkpoint.timestamp / 86400n);
  const updateRule = (enabled: boolean) => send(admin, policy.address, policy.abi, "setRule",
    [d.participantNft, selector, { enabled, role: zeroHash, dailyLimit: 3 }]);
  let reverted: Hex | undefined;
  ctx.publicClient.sendRawTransaction = async params => {
    await updateRule(false);
    reverted = await sendRaw(params);
    return reverted;
  };
  await assert.rejects(relay(ctx, fourth.body), { code: "EXECUTE_FAILED" });
  ctx.publicClient.sendRawTransaction = sendRaw;
  assert.ok(reverted);
  const failed = await client.getTransactionReceipt({ hash: reverted });
  assert.equal(failed.status, "reverted");
  assert.equal(await used(), 2);
  assert.equal(treasury.spent(checkpoint.timestamp / 86400n) - beforeFee, failed.gasUsed * failed.effectiveGasPrice);
  assert.equal(treasury.outstanding().length, 0);
  assert.equal(await confirmedOperation(client, book.address, fourth.key), null);
  await updateRule(true);
  // A local transport that fails before dispatch leaves a hold until there is positive evidence.
  const fifth = await prepare(5);
  ctx.publicClient.sendRawTransaction = async () => { throw Error("local transport offline"); };
  await assert.rejects(relay(ctx, fifth.body), { code: "OUTCOME_UNKNOWN" });
  ctx.publicClient.sendRawTransaction = sendRaw;
  const [waiting] = treasury.outstanding();
  assert.ok(waiting && treasury.status().state.pause === "UNCERTAIN");
  await assert.rejects(accountReplacement(treasury, client, waiting.hash, directHash, "INC-62"));
  assert.equal(treasury.outstanding().length, 1);
  const localReplacement = createWalletClient({ chain, account, transport: http(node.rpcUrl) });
  const alternate = await localReplacement.sendTransaction({ to: account.address, value: 0n, nonce: waiting.nonce });
  const alternateReceipt = await client.waitForTransactionReceipt({ hash: alternate });
  const prior = treasury.spent(checkpoint.timestamp / 86400n);
  await accountReplacement(treasury, client, waiting.hash, alternate, "INC-62");
  assert.equal(treasury.spent(checkpoint.timestamp / 86400n) - prior, alternateReceipt.gasUsed * alternateReceipt.effectiveGasPrice);
  assert.equal(treasury.outstanding().length, 0);
  assert.equal(treasury.status().state.pause, "UNCERTAIN");
  assert.equal(treasury.status().reconciled[0].mined, alternate);
  await assert.rejects(accountReplacement(treasury, client, waiting.hash, alternate, "INC-62"));
  assert.equal(await used(), 2);
  assert.equal(await confirmedOperation(client, book.address, fifth.key), null);
  await send(admin, book.address, book.abi, "lockWrites");
  await assert.rejects(assertReady(ctx, d.chainId), /locked/);
});
