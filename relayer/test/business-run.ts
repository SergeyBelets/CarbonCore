// Local application checks. All payments use TestStablecoin on a disposable Anvil chain.
import { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync, writeFileSync, mkdtempSync, rmSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import type { AddressInfo } from "node:net";
import {
  createPublicClient, createWalletClient, createTestClient, encodeFunctionData, getAbiItem, http,
  concatHex, toHex, sliceHex, keccak256, stringToHex, toFunctionSelector, zeroHash, type Address, type Abi, type Hex, type TransactionReceipt,
} from "viem";
import { generatePrivateKey, privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import * as abi from "../../abi/index.ts";
import { config } from "../../config/config.js";
import { forwarderDomain, forwardRequestTypes, sponsoredRequestId, type RelayRequestBody, type RelayResponseBody, type RelayErrorBody } from "../../shared/metatx.ts";
import { keys, startNode, localChain } from "./anvil.ts";
import { createRelayServer } from "../src/server.ts";
import { assertReady, type RelayContext } from "../src/relay.ts";

const digest = (label: string) => keccak256(stringToHex(label));
const start2026 = 1_767_225_600n;
const start2027 = 1_798_761_600n;
const day = 86400n;
const unit = 10n ** 18n;
const nextDay = start2027 + 3n * day;

import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { Treasury } from "../src/budget.ts";
import { RpcQueue } from "../src/rpc.ts";
import { monitor, relay } from "../src/relay.ts";

export async function businessRun(t: TestContext, mode: "compatibility" | "inventory" | "pilot" | "smoke") {
  const strict = mode !== "compatibility";
  const pilot = mode === "pilot";
  const port = pilot ? Number(process.env.CARBONCORE_PILOT_PORT ?? 18562) : strict ? 18563 : 18547;
  if (!Number.isSafeInteger(port) || port < 1024 || port > 65535) throw Error("Invalid local test port");
  const dir = mkdtempSync(join(tmpdir(), "cc-business-"));
  t.after(() => rmSync(dir, { recursive: true, force: true, maxRetries: 3 }));
  const tokenPath = new URL("../../contracts/out/TestStablecoin.sol/TestStablecoin.json", import.meta.url);
  if (!existsSync(tokenPath)) {
    execFileSync("forge", ["build", "test/utils/TestStablecoin.sol"], {
      cwd: fileURLToPath(new URL("../../contracts", import.meta.url)), stdio: "ignore", timeout: 120_000,
    });
  }
  const testToken = JSON.parse(readFileSync(tokenPath, "utf8")) as { abi: Abi; bytecode: { object: Hex } };
  const node = await startNode(port, Number(start2026 + 181n * day), strict);
  assert.equal(node.rpcUrl, 'http://127.0.0.1:' + port);
  t.after(() => node.stop());
  const d = node.deployment;
  const chain = localChain(node.rpcUrl);
  const transport = http(node.rpcUrl, { retryCount: 0, timeout: 8000 });
  const client = createPublicClient({ chain, transport, cacheTime: 0, pollingInterval: config.relayer.receiptLocal.intervalMs });
  const clock = createTestClient({ chain, transport, mode: "anvil" });
  const admin = privateKeyToAccount(keys.admin);
  const payer = privateKeyToAccount(keys.relayer);
  const owner = privateKeyToAccount(keys.user);
  const vvb = privateKeyToAccount(keys.other);
  const buyer = privateKeyToAccount(generatePrivateKey());
  const expert = privateKeyToAccount(generatePrivateKey());
  const wallet = (account: PrivateKeyAccount) => createWalletClient({ chain, transport, account });
  for (const account of [buyer, expert]) await clock.setBalance({ address: account.address, value: 100n * unit });

  const users = [owner, vvb, buyer, expert, admin];
  const id = (user: PrivateKeyAccount) => BigInt(users.indexOf(user) + 1);
  const registrar = privateKeyToAccount(keys.deployer);
  const book = { address: d.addressBook, abi: abi.AddressBookAbi } as const;
  const epoch = () => client.readContract({ ...book, functionName: "epoch" });
  const evidenceHash = digest("local-business-acceptance");
  const blockTime = async () => (await client.getBlock()).timestamp;
  const guarded = new Set(["createTerritory", "addDocument", "payWithStablecoin", "issueExpertInvoice",
    "retire", "submitReport", "startVerification", "updateProfile", "createOrder", "createRfq"]);
  let sequence = 0n;
  const cache = new Map<string, Hex>();
  const authorize = async (user: PrivateKeyAccount, target: Address, fn: string, raw: Hex, args: unknown[]) => {
    if (!strict || !guarded.has(fn)) return raw;
    const tag = user.address + target + raw;
    // At UTC-1 the four previews reuse exactly the next day's still-unused grants.
    if (fn !== "payWithStablecoin" && cache.has(tag)) return cache.get(tag)!;
    const i = ++sequence;
    const origin = { objectRef: fn === "payWithStablecoin" ? toHex(args[0] as bigint, { size: 32 }) : digest("line-" + i),
      line: 1n, part: fn === "payWithStablecoin" ? i : 1n, sourceRef: digest("original-" + i) };
    const result = await wallet(registrar).writeContract({ ...book, functionName: "grantOperation",
      args: [await epoch(), origin, target, id(user), user.address, raw, nextDay + 4n * day] });
    assert.equal((await client.waitForTransactionReceipt({ hash: result, pollingInterval: 100 })).status, "success");
    const key = await client.readContract({ ...book, functionName: "operationKey", args: [origin, target, sliceHex(raw, 0, 4)] });
    const data = concatHex([raw, key, toHex(1, { size: 32 })]);
    cache.set(tag, data);
    return data;
  };
  const tx = async (account: PrivateKeyAccount, address: Address, abi: Abi, fn: string, args: unknown[]) => {
    const hash = strict && guarded.has(fn)
      ? await wallet(account).sendTransaction({ to: address,
        data: await authorize(account, address, fn, encodeFunctionData({ abi, functionName: fn, args }), args) })
      : await wallet(account).writeContract({ address, abi, functionName: fn, args });
    if (pilot) await delay(config.relayer.receiptLocal.firstMs);
    const receipt = await client.waitForTransactionReceipt({ hash, pollingInterval: config.relayer.receiptLocal.intervalMs });
    assert.equal(receipt.status, "success", fn);
    return receipt;
  };
  const at = async (timestamp: bigint) => {
    await clock.setNextBlockTimestamp({ timestamp });
    await clock.mine({ blocks: 1 });
    assert.equal(await blockTime(), timestamp);
  };

  const admit = async () => {
    const pin = await client.getBlock();
    const e = await epoch();
    await tx(admin, book.address, book.abi, "proposeAdmission", [e, { checkpoint: pin.number, checkpointHash: pin.hash,
      registrar: registrar.address, approver: vvb.address, evidenceHash }]);
    await tx(vvb, book.address, book.abi, "approveAdmission", [e, evidenceHash]);
  };
  if (strict) await admit();

  const stableHash = await wallet(admin).deployContract({ abi: testToken.abi, bytecode: testToken.bytecode.object });
  const usd = (await client.waitForTransactionReceipt({ hash: stableHash })).contractAddress!;
  await tx(admin, usd, testToken.abi, "mint", [owner.address, 1_000_000n]);
  await tx(owner, usd, testToken.abi, "approve", [d.invoiceManager, 1_000_000n]);
  const ref = (fn: string, args: unknown[]) => tx(admin, d.referenceRegistry, abi.ReferenceRegistryAbi, fn, args);
  await ref("setTreasury", [admin.address]);
  await ref("setStablecoin", [usd, true]);
  await ref("setDocumentType", [1n, true, "Area"]);
  await ref("setOnboardingDocumentTypes", [[1n]]);
  await tx(admin, d.standardsRegistry, abi.StandardsRegistryAbi, "setStandard", [1n, true, "Standard", [1n]]);
  await tx(admin, d.standardsRegistry, abi.StandardsRegistryAbi, "setMethodology", [1n, 100n, true, "Method"]);

  for (const signer of users) {
    await tx(signer, d.participantNft, abi.ParticipantNFTAbi, "createProfile", [zeroHash, "ipfs://profile"]);
  }

  const roles = (account: PrivateKeyAccount, fn: string, args: unknown[]) => tx(account, d.roleRegistry, abi.RoleRegistryAbi, fn, args);
  for (const [user, role] of [[owner, "proponent"], [buyer, "buyer"], [expert, "expert"]] as const) {
    const code = digest(config.roles[role]);
    await roles(user, "applyForRole", [id(user), code, digest(role)]);
    await roles(admin, "approveRole", [id(user), code]);
  }
  await roles(vvb, "applyForAccreditation", [id(vvb), 1n, digest("accreditation")]);
  await roles(admin, "approveAccreditation", [id(vvb), 1n]);
  const territory = (user: PrivateKeyAccount, fn: string, args: unknown[]) =>
    tx(user, d.territoryRegistry, abi.TerritoryRegistryAbi, fn, args);
  await territory(owner, "createTerritory", [id(owner), digest("area")]);
  await territory(owner, "addDocument", [1n, 1n, digest("doc"), "ipfs://doc"]);
  await territory(owner, "submit", [1n]);
  await tx(admin, d.invoiceManager, abi.InvoiceManagerAbi, "issueOnboardingInvoice", [1n, usd, 100n, digest("invoice")]);
  const pay = (invoice: bigint, amount: bigint) => tx(owner, d.invoiceManager, abi.InvoiceManagerAbi, "payWithStablecoin", [invoice, amount]);
  await pay(1n, 100n);
  await territory(owner, "requestValidation", [1n, id(vvb), 1n]);
  await territory(vvb, "acceptValidation", [1n]);
  await territory(vvb, "validate", [1n, 100n, 0, start2027 + 900n * day, true, digest("decision")]);
  await territory(owner, "createTerritory", [id(owner), digest("draft")]);
  await tx(vvb, d.vintageRegistry, abi.VintageRegistryAbi, "setCreditingStart", [1n, start2026, digest("documented earlier start")]);
  await tx(vvb, d.issuanceManager, abi.IssuanceManagerAbi, "setTerritoryName", [1n, "Example Area"]);

  const policy = { address: d.sponsorshipPolicy, abi: abi.SponsorshipPolicyAbi } as const;
  const setPolicy = (fn: string, args: unknown[]) => tx(admin, policy.address, policy.abi, fn, args);
  await setPolicy("setRelayer", [payer.address, true]);
  const actions = {
    updateProfile: [d.participantNft, abi.ParticipantNFTAbi],
    addDocument: [d.territoryRegistry, abi.TerritoryRegistryAbi],
    submitReport: [d.vintageRegistry, abi.VintageRegistryAbi],
    startVerification: [d.vintageRegistry, abi.VintageRegistryAbi],
  } as const;
  type Method = keyof typeof actions;
  const methods = Object.keys(actions) as Method[];
  const selector = (fn: Method) => toFunctionSelector(getAbiItem({ abi: actions[fn][1] as Abi, name: fn }) as never);
  const rule = (fn: Method, dailyLimit: number) => setPolicy("setRule", [
    actions[fn][0], selector(fn), { enabled: true, role: zeroHash, dailyLimit },
  ]);
  for (const method of methods) await rule(method, 1);
  const actor = (fn: Method) => fn === "startVerification" ? vvb : fn === "updateProfile" ? buyer : owner;
  const counter = (fn: Method) => client.readContract({
    ...policy, functionName: "usageToday", args: [actions[fn][0], selector(fn), id(actor(fn))],
  });
  const sign = async (fn: Method, args: unknown[], user = actor(fn)): Promise<RelayRequestBody> => {
    const [to, contract] = actions[fn];
    const data = await authorize(user, to, fn, encodeFunctionData({ abi: contract as Abi, functionName: fn, args }), args);
    const nonce = await client.readContract({
      address: d.forwarder, abi: abi.ERC2771ForwarderAbi, functionName: "nonces", args: [user.address],
    });
    const message = { from: user.address, to, value: 0n, gas: 1_500_000n, nonce, deadline: Number(await blockTime()) + 600, data };
    const signature = await user.signTypedData({
      domain: forwarderDomain(config.contracts.forwarderName, chain.id, d.forwarder),
      types: forwardRequestTypes, primaryType: "ForwardRequest", message,
    });
    return { tokenId: String(id(user)), request: {
      from: user.address, to, value: "0", gas: String(message.gas), deadline: String(message.deadline), data, signature,
    } };
  };
  const args = (fn: Method, year: number): unknown[] => ({
    updateProfile: [id(buyer), zeroHash, "ipfs://profile-" + year],
    addDocument: [2n, 1n, digest("draft" + year), "ipfs://document-" + year],
    submitReport: [1n, year === 2026 ? start2026 : start2027, digest("report" + year), "ipfs://report-" + year],
    startVerification: [year === 2026 ? 1n : 2n],
  })[fn];
  const context: RelayContext = { publicClient: client, walletClient: wallet(payer), deployment: d, limits: config.relayer };
  const server = createRelayServer(context, { maxBodyBytes: config.relayer.maxBodyBytes, allowedOrigins: [] });
  t.after(() => server.close());
  await new Promise<void>((ready) => server.listen(0, "127.0.0.1", ready));
  const base = "http://127.0.0.1:" + (server.address() as AddressInfo).port;
  const post = (body: RelayRequestBody) => fetch(base + "/relay", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(30_000),
  });
  const send = async (body: RelayRequestBody) => {
    const response = await post(body);
    const result = await response.json() as RelayResponseBody;
    assert.equal(response.status, 200, JSON.stringify(result));
    assert.equal(result.txHash, result.usageTxHash);
    assert.equal(result.requestId, sponsoredRequestId(body));
    return result;
  };
  // Only the test process follows the simulated block clock, including the UTC boundary.
  let localTime = Number(nextDay - 1000n) * 1000;
  t.mock.method(Date, "now", () => localTime);
  await at(nextDay - 1000n);
  if (strict) {
    const rpc = new RpcQueue(12, 32, 5000, [4,2,3,1], 300);
    const treasury = new Treasury(join(dir, "usage.sqlite"), "31337:" + payer.address.toLowerCase(), {
      dailyWei: 10n ** 20n, priceCapWei: 6000000000n, warnBps: 7000, stopBps: 9000, maxPending: 12, confirmations: 1,
    });
    t.after(() => treasury.close());
    context.controls = { treasury, rpc, evidenceHash, epoch: await epoch(), groupLimit: 6, monitorMs: 2000 };
    context.publicClient = createPublicClient({ chain, transport: http(node.rpcUrl, { fetchFn: rpc.fetch, retryCount: 0 }), cacheTime: 0 });
    await monitor(context);
    await clock.mine({ blocks: 1 });
    await monitor(context);
    treasury.acknowledge(1, "local-check", true);
  }
  await assertReady(context, chain.id);
  const tokens: Address[] = [];
  for (const year of [2026, 2027]) {
    const serial = year === 2026 ? 1n : 2n;
    for (const fn of methods) {
      assert.equal(await counter(fn), 0);
      await send(await sign(fn, args(fn, year)));
      assert.equal(await counter(fn), 1);
    }
    const through = year === 2026 ? start2027 : await blockTime();
    await tx(vvb, d.vintageRegistry, abi.VintageRegistryAbi, "authorize", [serial, 1000n, 1000, through]);
    await tx(owner, d.issuanceManager, abi.IssuanceManagerAbi, "issue", [serial]);
    const v = await client.readContract({
      address: d.vintageRegistry, abi: abi.VintageRegistryAbi, functionName: "getVintage", args: [serial],
    });
    const asset = { address: v.token, abi: abi.VintageTokenAbi } as const;
    assert.equal(await client.readContract({ ...asset, functionName: "name" }), config.contracts.tokenNamePrefix + " Example Area " + year);
    assert.equal(await client.readContract({ ...asset, functionName: "totalSupply" }), 1000n * unit);
    assert.equal(await client.readContract({ ...asset, functionName: "lockedBalance" }), 100n * unit);
    assert.equal(BigInt(v.verifiedThrough), through);
    tokens.push(v.token);
    if (year === 2026) {
      if (strict) for (const fn of methods) await sign(fn, args(fn, 2027));
      localTime = Number(nextDay - 1n) * 1000;
      await at(nextDay - 1n);
      const before = await client.getTransactionCount({ address: payer.address });
      for (const fn of methods) {
        const response = await post(await sign(fn, args(fn, 2027)));
        const error = await response.json() as RelayErrorBody;
        assert.equal(response.status, 403);
        assert.deepEqual(error.quota, { reason: "DAILY_LIMIT", used: 1, limit: 1, resetAt: Number(nextDay) });
        assert.equal(await counter(fn), 1);
      }
      assert.equal(await client.getTransactionCount({ address: payer.address }), before);
      localTime = Number(nextDay) * 1000;
      await at(nextDay);
      for (const fn of methods) assert.equal(await counter(fn), 0);
    }
  }
  assert.notEqual(tokens[0], tokens[1]);
  t.diagnostic("All four limits refused at UTC-1, reset at UTC and accepted the first action. Both annual names matched.");

  const token = tokens[0]!;
  await tx(owner, token, abi.VintageTokenAbi, "transfer", [buyer.address, 50n * unit]);
  await tx(buyer, d.retirementRegistry, abi.RetirementRegistryAbi, "retire", [id(buyer), token, unit, "Fixture", digest("purpose")]);
  if (mode === "inventory") {
    const { populated } = await import(new URL("../../scripts/populated.mjs", import.meta.url).href);
    t.mock.restoreAll();
    await populated({ t, node, client, d, tx, admin, vvb, buyer, owner, expert, id, admit, unit, token, clock, roles });
    return;
  }
  await rule("updateProfile", pilot ? 1500 : 100);
  const profile = (who: PrivateKeyAccount, tag: string) => sign("updateProfile", [id(who), zeroHash, "ipfs://" + tag], who);
  const checkResult = async (result: RelayResponseBody) => {
    const response = await fetch(base + "/result/" + result.requestId);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), result);
  };

  // Hold the return of four already-mined receipts. This is a deterministic
  // scheduling check, not a traffic benchmark or a claim about a production SLO.
  const timings: Record<string, number[]> = {};
  async function measure<T>(phase: string, route: string, work: () => Promise<T>) {
    const started = performance.now();
    const result = await work();
    (timings[phase + "/" + route] ??= []).push(performance.now() - started);
    return result;
  }
  const windows: Record<string, [number, number]> = pilot
    ? { before: [60, 60000], waiting: [1000, 900000], after: [300, 300000] }
    : Object.fromEntries(["before","waiting","after"].map(k => [k, [mode === "smoke" ? 4 : 20, 0]]));
  const elapsed: Record<string, number> = {};
  const initial = await counter("updateProfile");
  let completed = 0;
  const sample = async (phase: string) => {
    const [rounds, span] = windows[phase];
    await tx(expert, d.invoiceManager, abi.InvoiceManagerAbi, "issueExpertInvoice",
      [id(expert), id(owner), 1n, usd, BigInt(rounds), digest("invoice-" + phase)]);
    const invoice = await client.readContract({ address: d.invoiceManager, abi: abi.InvoiceManagerAbi, functionName: "invoiceCount" });
    const started = performance.now();
    for (let n = 0; n < rounds; n++) {
      if (span) {
        const planned = started + span * n / rounds;
        await delay(Math.max(0, planned - performance.now()));
      }
      if (strict) localTime = Number(await blockTime()) * 1000;
      if (pilot && n % 50 === 0) {
        await monitor(context);
        assert.equal((await fetch(base + "/ready")).status, 200);
        console.log(phase, n, Math.round(performance.now()-started), Object.entries(timings)
          .filter(([k]) => k.startsWith(phase + "/")).map(([k, v]) => k + "=" + Math.round(v.at(-1) ?? 0)).join(" "));
      }

      const cert = await measure(phase, "certificate", () => client.readContract({
        address: d.retirementRegistry, abi: abi.RetirementRegistryAbi, functionName: "getRetirement", args: [1n],
      }));
      assert.equal(cert.amount, unit);
      const balance = await measure(phase, "balance", () => client.readContract({
        address: token, abi: abi.VintageTokenAbi, functionName: "balanceOf", args: [buyer.address],
      }));
      assert.equal(balance, 49n * unit);
      await measure(phase, "payment", () => pay(invoice, 1n));
      const body = await profile(buyer, phase + "-" + n);
      const result = await measure(phase, "relay", () => send(body));
      await measure(phase, "receipt", () => checkResult(result));
      assert.equal(await counter("updateProfile"), initial + ++completed);
    }
    if (span) await delay(Math.max(0, started + span - performance.now()));
    elapsed[phase] = performance.now() - started;
    const settled = await client.readContract({ address: d.invoiceManager, abi: abi.InvoiceManagerAbi, functionName: "getInvoice", args: [invoice] });
    assert.equal(settled.paidAmount, BigInt(rounds));
  };
  await sample("before");
  let release!: () => void;
  let allWaiting!: () => void;
  const hold = new Promise<void>((resolve) => { release = resolve; });
  const four = new Promise<void>((resolve) => { allWaiting = resolve; });
  let delayed = 0;
  const prior = context.publicClient;
  const waitReceipt = async (params: { hash: Hex }): Promise<TransactionReceipt> => {
    const receipt = await prior.waitForTransactionReceipt(params);
    if (delayed < 4) {
      delayed++;
      if (delayed === 4) allWaiting();
      await hold;
    }
    return receipt;
  };
  context.publicClient = { ...prior, waitForTransactionReceipt: waitReceipt } as typeof client;
  const background = [];
  for (const user of [owner, vvb, expert, admin]) background.push(await profile(user, "background"));
  // Delay only the local callback for four background tasks, outside HTTP connection timeouts.
  const jobs = background.map(body => pilot ? relay(context, body) : send(body));
  const done = Promise.all(jobs);
  let timer: ReturnType<typeof setTimeout>;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error("Four receipts could not enter the wait phase")), 15_000);
  });
  try {
    await Promise.race([four, timeout, done]);
    assert.equal(delayed, 4);
    await sample("waiting");
  } finally {
    clearTimeout(timer!);
    release();
    context.publicClient = prior;
    await done;
  }
  await sample("after");
  for (const [label, values] of Object.entries(timings)) {
    const rounds = windows[label.split("/")[0]][0];
    assert.equal(values.length, rounds);
    const p95 = [...values].sort((a, b) => a - b)[Math.ceil(rounds * 0.95) - 1]!;
    t.diagnostic(label + " n=" + rounds + " p95_ms=" + p95.toFixed(3));
  }
  assert.equal(await counter("updateProfile"), 1 + completed);
  if (strict) {
    const { rpc, treasury } = context.controls!;
    assert.equal(treasury.outstanding().length, 0);
    assert.equal(treasury.status().state.pause, "");
    writeFileSync(new URL("../../contracts/deployments-out/" + mode + "-series.json", import.meta.url), JSON.stringify({
      timings, elapsed, mode, completed, rpc: rpc.counters, used: await counter("updateProfile"),
      spent: String(treasury.spent(nextDay / day)), pending: treasury.outstanding().length,
    }, null, 2));
  }
}
