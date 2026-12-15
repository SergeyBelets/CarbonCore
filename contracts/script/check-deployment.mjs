#!/usr/bin/env node
// Read-only check of a deployment recorded in config/deployments.json: every AddressBook entry,
// the Admin, the forwarder trusted by each module and the token implementation. Uses `cast`.
//
// Usage: node script/check-deployment.mjs <network>   (RPC URL from the variable in config)

import { spawnSync } from "node:child_process";
import { config, required, selectNetwork } from "../../config/config.js";

const name = process.argv[2];
if (!name) throw new Error("Usage: node script/check-deployment.mjs <network>");
const network = selectNetwork(name);
const d = network.deployment;
const rpc = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);

function call(address, sig, ...args) {
  const r = spawnSync("cast", ["call", address, sig, ...args, "--rpc-url", rpc], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`cast call ${sig} on ${address} failed: ${r.stderr}`);
  return r.stdout.trim();
}
function keccak(text) {
  const r = spawnSync("cast", ["keccak", text], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(r.stderr);
  return r.stdout.trim();
}

let failures = 0;
function check(label, actual, expected) {
  const ok = actual.toLowerCase() === expected.toLowerCase();
  if (!ok) failures++;
  console.log(`${ok ? "OK  " : "FAIL"} ${label}: ${actual}${ok ? "" : ` (expected ${expected})`}`);
}

const chainId = spawnSync("cast", ["chain-id", "--rpc-url", rpc], { encoding: "utf8" }).stdout.trim();
check("chain id", chainId, String(network.chainId));

for (const [field, key] of Object.entries(config.moduleKeys)) {
  check(`AddressBook ${key}`, call(d.addressBook, "getModule(bytes32)(address)", keccak(key)), d[field]);
}
check("Admin", call(d.addressBook, "admin()(address)"), required(network.adminSafe, `networks.${name}.adminSafe`));

const modules = ["participantNft", "roleRegistry", "referenceRegistry", "standardsRegistry", "territoryRegistry", "vintageRegistry",
  "invoiceManager", "vintageTokenImplementation", "issuanceManager", "retirementRegistry", "otcMarket", "sponsorshipPolicy"];
for (const m of modules) check(`${m} trusted forwarder`, call(d[m], "trustedForwarder()(address)"), d.forwarder);
check("IssuanceManager token implementation", call(d.issuanceManager, "tokenImplementation()(address)"), d.vintageTokenImplementation);

if (failures > 0) {
  console.error(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\nDeployment is consistent.");
