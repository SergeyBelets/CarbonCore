import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createWalletClient, createPublicClient, http, encodeFunctionData, keccak256, sliceHex,
  toHex, stringToHex, zeroHash, concatHex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { keys, startNode, localChain } from "../relayer/test/anvil.ts";
import * as abi from "../abi/index.ts";
import { config } from "../config/config.js";
import { forwardRequestTypes, forwarderDomain } from "../shared/metatx.ts";
import { statusHeight, verifyIndex, releaseQuery } from "../shared/release.ts";
import { inspectState, inspectIndex } from "../contracts/script/reconcile-index.mjs";
import { prepareOperation } from "../contracts/script/prepare-operation.mjs";
import { release } from "../contracts/script/verify-release.mjs";
import { addresses } from "../contracts/script/verify-code.mjs";
import { localIndex } from "./local-index.mjs";

test("strict register, same-store switch, sponsor and two independent Ponder builds on the same locked block",
  { timeout: 240000 }, async t => {
  const local = await startNode(18559, undefined, true);
  t.after(() => local.stop());
  const d = { ...local.deployment };
  const chain = localChain(local.rpcUrl);
  const transport = http(local.rpcUrl, { retryCount: 0 });
  const client = createPublicClient({ chain, transport, cacheTime: 0 });
  const wallet = name => createWalletClient({ chain, transport, account: privateKeyToAccount(keys[name]) });
  const admin = wallet("admin"), actor = wallet("user"), approver = wallet("other");
  const sponsor = wallet("relayer"), registrar = wallet("deployer");
  const book = { address: d.addressBook, abi: abi.AddressBookAbi };
  const policy = { address: d.sponsorshipPolicy, abi: abi.SponsorshipPolicyAbi };
  const nft = { address: d.participantNft, abi: abi.ParticipantNFTAbi };
  const reference = { address: d.referenceRegistry, abi: abi.ReferenceRegistryAbi };
  const receipt = async hash => {
    const row = await client.waitForTransactionReceipt({ hash: await hash, pollingInterval: 100 });
    assert.equal(row.status, "success");
    return row;
  };
  const send = (w, c, functionName, ...args) => receipt(w.writeContract({ ...c, functionName, args }));
  const read = (c, functionName, ...args) => client.readContract({ ...c, functionName, args });
  const epoch = await read(book, "epoch");
  const block = await client.getBlock();
  const evidenceHash = keccak256(stringToHex("fixture"));
  await send(admin, book, "proposeAdmission", epoch, { checkpoint: block.number, checkpointHash: block.hash, evidenceHash,
    registrar: registrar.account.address, approver: approver.account.address });
  await send(approver, book, "approveAdmission", epoch, evidenceHash);
  await send(admin, reference, "setDocumentType", 47n, true, "Type A");
  const store = await read(reference, "store");
  const profile = await send(actor, nft, "createProfile", zeroHash, "ipfs://first");
  const id = BigInt(profile.logs[0].topics[3]);
  const raw = encodeFunctionData({ abi: nft.abi, functionName: "updateProfile", args: [id, zeroHash, "ipfs://second"] });
  const selector = sliceHex(raw, 0, 4);
  await send(admin, policy, "setRule", nft.address, selector, { enabled: true, role: zeroHash, dailyLimit: 4294967295 });
  await send(admin, policy, "setRelayer", sponsor.account.address, true);
  const origin = { objectRef: toHex(id, { size: 32 }), sourceRef: keccak256(raw), line: 1n, part: 1n };
  const deadline = Number(block.timestamp) + 3600;
  const source = { ...origin, line: "1", part: "1", profile: String(id), signer: actor.account.address, epoch: String(epoch),
    registrar: registrar.account.address, chainId: d.chainId, book: d.addressBook, validUntil: String(deadline), data: raw,
    module: "participantNft", review: "APPROVED", evidenceHash };
  const prepared = await prepareOperation(client, d, source);
  assert.equal(prepared.status, "UNSIGNED");
  await receipt(registrar.sendTransaction({ to: prepared.unsigned.to, data: prepared.unsigned.data }));
  assert.equal((await prepareOperation(client, d, source)).status, "EXISTING");
  await assert.rejects(prepareOperation(client, d, { ...source, line: "2" }), /another operation/);
  await assert.rejects(prepareOperation(client, d, { ...source, sourceRef: toHex(77, { size: 32 }) }), /Conflicting/);
  const key = await read(book, "operationKey", origin, nft.address, selector);
  const data = concatHex([raw, key, toHex(1, { size: 32 })]);
  const request = { from: actor.account.address, to: nft.address, value: 0n, gas: 500000n, data, deadline };
  const signature = await actor.account.signTypedData({
    domain: forwarderDomain(config.contracts.forwarderName, d.chainId, d.forwarder),
    types: forwardRequestTypes, primaryType: "ForwardRequest", message: { ...request, nonce: 0n },
  });
  await send(sponsor, policy, "executeSponsored", id, { ...request, signature });
  assert.equal((await prepareOperation(client, d, source)).status, "COMPLETE");
  const artifact = JSON.parse(readFileSync("contracts/out/ReferenceRegistry.sol/ReferenceRegistry.json", "utf8"));
  const replacement = await receipt(registrar.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode.object,
    args: [book.address, d.forwarder, store] }));
  await send(admin, book, "replaceReferenceRegistry", d.referenceRegistry, replacement.contractAddress);
  d.referenceRegistry = replacement.contractAddress;
  assert.equal(await read(book, "writesOpen"), false);
  assert.equal(await read(policy, "usageToday", nft.address, selector, id), 1);
  const pin = await client.getBlock();
  const state = await inspectState(client, d, pin, 15);
  assert.equal(state.grants, 1);
  assert.equal(state.sponsored, 1);
  assert.equal(state.totals.completedOperation.count, 1);
  assert.equal(state.totals.documentType.count, 1);
  const copies = [], sites = [];
  for (const name of ["first", "second"]) {
    const site = await localIndex(t, local, client, d, name);
    sites.push(site.url);
    assert.ok(site.height >= Number(pin.number));
    const result = await inspectIndex(client, d, state, site.url);
    copies.push({ readyAt: site.first, verifiedAt: site.height, ms: site.elapsed, digest: result.digest });
    if (name === "first") {
      const row = await (await fetch(site.url + "/graphql", { method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ query: releaseQuery(book.address) }) })).json();
      const indexed = row.data;
      assert.throws(() => verifyIndex(indexed, { ...state.gate, epoch: 0n }, d, config.moduleKeys), /generation/);
      assert.throws(() => verifyIndex(indexed, state.gate, local.deployment, config.moduleKeys), /module/);
      assert.throws(() => statusHeight({ root: { id: 1, block: { number: 42 } } }, d.chainId), /Wrong/);
      await assert.rejects(inspectIndex(client, d, { ...state, events: { sha256: "" } }, site.url), /Event history/);
      await assert.rejects(inspectIndex(client, d, { ...state, totals: { ...state.totals, retirement: { sha256: "wrong" } } },
        site.url), /Inventory retirement/);
    }
  }
  assert.equal(copies[0].digest, copies[1].digest);
  assert.equal(pin.hash, (await client.getBlock({ blockNumber: pin.number })).hash);
  const targets = new Map(Object.entries(addresses(d, undefined))
    .filter(([, addr]) => addr).map(([name, address]) => [address.toLowerCase(), name]));
  const creations = {};
  let storeCreation;
  for (let height = 1n; height <= pin.number; height++) {
    const row = await client.getBlock({ blockNumber: height, includeTransactions: true });
    for (const tx of row.transactions) if (!tx.to) {
      const born = (await client.getTransactionReceipt({ hash: tx.hash })).contractAddress.toLowerCase();
      if (born === local.deployment.referenceRegistry.toLowerCase()) storeCreation = tx.hash;
      if (targets.has(born)) creations[targets.get(born)] = tx.hash;
    }
  }
  const plan = { mode: "reference", height: Number(pin.number), blockHash: pin.hash, chainId: d.chainId,
    book: d.addressBook, epoch: Number(state.gate.epoch), creations, storeCreation,
    registrar: registrar.account.address, approver: approver.account.address };
  const rehearse = () => release({ ...config.networks.anvil, deployment: d }, local.rpcUrl, plan, sites,
    { origin: "local", digest: "isolated smoke check" });
  await assert.rejects(rehearse, /following the checkpoint/);
  await client.request({ method: "anvil_mine", params: [1] });
  const a = await rehearse();
  assert.equal(a.unsigned.method, "proposeAdmission");
  await receipt(admin.sendTransaction({ to: a.unsigned.to, data: a.unsigned.data }));
  assert.equal(await read(book, "writesOpen"), false);
  const b = await rehearse();
  assert.equal(b.unsigned.method, "approveAdmission");
  assert.equal(a.evidenceHash, b.evidenceHash);
  await receipt(approver.sendTransaction({ to: b.unsigned.to, data: b.unsigned.data }));
  assert.equal(await read(book, "writesOpen"), true);
  assert.equal((await read(book, "admission")).evidenceHash, a.evidenceHash);
  await assert.rejects(rehearse);
  writeFileSync("contracts/deployments-out/loopback-index.json", JSON.stringify({
    chain: d.chainId, height: Number(pin.number), admitted: a.evidenceHash, copies, totals: state.totals, events: state.events,
    grants: state.grants, sponsored: state.sponsored, quotaBuckets: state.quotaBuckets,
  }, null, 2) + "\n");
});
