// This command has no wallet client. It prints one UNSIGNED transaction for review.
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, encodeFunctionData, http, isAddress, isHash, keccak256, stringToHex, zeroAddress } from "viem";
import { AddressBookAbi } from "../../abi/index.ts";
import { required, selectNetwork } from "../../config/config.js";
import { identity } from "../../scripts/verification.mjs";
import { inspectCode, sha256 } from "./verify-code.mjs";
import { inspectIndex, inspectState } from "./reconcile-index.mjs";
import { sizes } from "./sizes.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
function check(ok, field) { if (!ok) throw Error("Release blocked. " + field); }
export const wire = obj => JSON.stringify(obj, (_, v) => typeof v === "bigint" ? String(v) : v);

export function verifyBundle(folder, approvedDigest, head, chainId) {
  const raw = readFileSync(join(folder, "verified.json"));
  check(/^[0-9a-f]{64}$/.test(approvedDigest) && sha256(raw) === approvedDigest, "Unapproved verification file");
  const info = JSON.parse(raw);
  check(info.clean === true && head.clean && /^[a-f0-9]{40}$/.test(info.commit) &&
    info.commit === head.commit && info.status === "passed", "Wrong commit or dirty source");
  if (chainId !== 31337) {
    check(info.origin === "github-actions" && info.repository === "SergeyBelets/CarbonCore" &&
      /^[1-9][0-9]*$/.test(info.runId) && ["push","merge_group"].includes(info.event), "Require reviewed GitHub check");
  }
  check(sha256(readFileSync(join(root, "package-lock.json"))) === info.lockSha256, "Dependency lock");
  for (const name of ["code-sizes.json", "loopback-code.json", "loopback-index.json", "loopback-populated.json"]) {
    check(sha256(readFileSync(join(folder, name))) === info.files[name], "Evidence digest for " + name);
  }
  const metrics = JSON.parse(readFileSync(join(folder, "code-sizes.json")));
  check(metrics.commit === info.commit && wire(metrics.results) === wire(sizes()) &&
    metrics.results.length === 15 && metrics.results.every(r => r.initMargin >= 0 && r.runtimeMargin >= 0),
    "Rebuilt size or compiler mismatch");
  return { commit: head.commit, origin: info.origin, runId: info.runId, digest: approvedDigest };
}

export function validatePlan(network, plan, indexes) {
  const d = network.deployment;
  check(network.chainId === d.chainId && plan.chainId === d.chainId && plan.book?.toLowerCase() === d.addressBook.toLowerCase() &&
    isHash(plan.blockHash) && Number.isSafeInteger(plan.height) && plan.height >= d.startBlock &&
    Number.isSafeInteger(plan.epoch) && plan.epoch > 0 && ["launch","resume","reference","issuance"].includes(plan.mode),
    "Invalid checkpoint or scope");
  const actors = [network.adminSafe, plan.registrar, plan.approver];
  check(actors.every(a => isAddress(a) && a !== zeroAddress) &&
    new Set(actors.map(a => a.toLowerCase())).size === actors.length, "Require independent authorities");
  const sites = indexes.map(site => new URL(site));
  for (const site of sites) {
    check(site.pathname === "/" && !site.username && !site.password && !site.search && !site.hash &&
      (site.protocol === "https:" || (site.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(site.hostname))),
      "Use an index origin");
  }
  check(sites.length === 2 && sites[0].origin !== sites[1].origin, "Require two separate index origins");
  return sites.map(site => site.origin);
}

export async function release(network, rpc, plan, indexes, verification) {
  const sources = validatePlan(network, plan, indexes);
  const d = network.deployment;
  const client = createPublicClient({ transport: http(rpc, { retryCount: 0, timeout: 15000 }), cacheTime: 0 });
  const block = await client.getBlock({ blockNumber: BigInt(plan.height) });
  check(block.hash === plan.blockHash && (await client.getChainId()) === plan.chainId, "Wrong chain or block");
  const code = await inspectCode(network, rpc, plan);
  if (plan.mode === "launch" || plan.mode === "issuance") check(!code.state.vintageHistory &&
    !code.state.nameHistory && code.state.count === 0n, "Preserve populated issuance history");
  const inventory = await inspectState(client, d, block, network.indexerEthGetLogsBlockRange);
  check(inventory.gate.epoch === BigInt(plan.epoch), "Wrong generation");
  const copies = [];
  for (const source of sources) copies.push(await inspectIndex(client, d, inventory, source));
  check(copies[0].digest === copies[1].digest, "Different read models");
  const summary = { schema: 1, chainId: d.chainId, book: d.addressBook, mode: plan.mode, epoch: plan.epoch,
    registrar: plan.registrar, approver: plan.approver, verification, code, inventory, indexDigest: copies[0].digest };
  const evidenceHash = keccak256(stringToHex(wire(summary)));
  const evidence = { registrar: plan.registrar, approver: plan.approver, evidenceHash,
    checkpoint: block.number, checkpointHash: block.hash };
  const tip = await client.getBlock();
  check(tip.number > block.number, "Wait for a block following the checkpoint");
  check(tip.number - block.number < 255n &&
    (await client.getBlock({ blockNumber: block.number })).hash === block.hash, "Expired or changed checkpoint");
  const book = { address: d.addressBook, abi: AddressBookAbi, blockNumber: tip.number };
  const read = functionName => client.readContract({ ...book, functionName });
  const [epoch, open, current, owner, pending, frozenAt] = await Promise.all([
    read("epoch"), read("writesOpen"), read("admission"), read("owner"), read("pendingOwner"), read("lockedAt"),
  ]);
  check(epoch === inventory.gate.epoch && !open && pending === zeroAddress && frozenAt <= block.number &&
    owner.toLowerCase() === network.adminSafe.toLowerCase(), "Authority or lock changed");
  const approve = current.registrar !== zeroAddress;
  if (approve) check(current.evidenceHash === evidenceHash && current.checkpoint === block.number &&
    current.checkpointHash === block.hash && current.registrar.toLowerCase() === plan.registrar.toLowerCase() &&
    current.approver.toLowerCase() === plan.approver.toLowerCase(), "Proposal differs");
  const command = approve ? { functionName: "approveAdmission", args: [epoch, evidenceHash] }
    : { functionName: "proposeAdmission", args: [epoch, evidence] };
  const from = approve ? plan.approver : owner;
  await client.simulateContract({ ...command, ...book, account: from });
  return { summary, evidenceHash, unsigned: { chainId: d.chainId, from, to: d.addressBook, value: "0",
    method: command.functionName, data: encodeFunctionData({ abi: AddressBookAbi, ...command }) } };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [name, path, folder, approvedDigest, extra] = process.argv.slice(2);
  if (!approvedDigest || extra) throw Error("Expected NETWORK PLAN_JSON CI_FOLDER VERIFIED_SHA256");
  const network = selectNetwork(name);
  const plan = JSON.parse(readFileSync(path));
  const checked = verifyBundle(folder, approvedDigest, identity(root, {}), network.chainId);
  const indexes = ["CARBONCORE_INDEX_A", "CARBONCORE_INDEX_B"].map(key => required(process.env[key], key));
  const rpc = required(process.env[network.indexerRpcUrlEnv], network.indexerRpcUrlEnv);
  try { console.log(wire(await release(network, rpc, plan, indexes, checked))); }
  catch (e) {
    // RPC errors can carry private endpoint URLs. Only controlled diagnostics reach stdout.
    console.error(/^(Release blocked|Verification stopped|Reconciliation stopped)/.test(e.message) ?
      e.message : "Release blocked. Inspect deployment, archive availability, index and checkpoint.");
    process.exitCode = 1;
  }
}
