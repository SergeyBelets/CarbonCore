#!/usr/bin/env node
// Replaces VintageRegistry and IssuanceManager of a deployed network and records the new addresses in config/deployments.json.
// Requires a compatible, pristine pair without names, dates or vintages. The signer must be the Admin.
//
// Usage: node script/deploy-issuance-modules.mjs <network> -- <forge wallet options>
//   Without --broadcast among the options the run is only a simulation and nothing is recorded.
//   e.g. node script/deploy-issuance-modules.mjs mainnet -- --ledger --sender <admin address>
//        node script/deploy-issuance-modules.mjs mainnet -- --ledger --sender <admin address> --broadcast

import { spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync, renameSync, unlinkSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { inspectDeployment } from "./deployment-check.mjs";
import { config, required, selectNetwork } from "../../config/config.js";

const contractsDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const deploymentsPath = join(contractsDir, "..", "config", "deployments.json");

const args = process.argv.slice(2);
const separator = args.indexOf("--");
const networkName = args[0];
const walletArgs = separator === -1 ? [] : args.slice(separator + 1);
if (!networkName || separator !== 1 || walletArgs.length === 0) {
  throw new Error("Usage: node script/deploy-issuance-modules.mjs <network> -- <forge wallet options>");
}

if (walletArgs.some((arg) => /^(--rpc-url|--fork-url|--resume|--skip-simulation|--chain|--chain-id|-f)(=|$)/.test(arg))) {
  throw new Error("Use the configured network with a fresh simulation");
}
const initial = readFileSync(deploymentsPath, "utf8");
const network = selectNetwork(networkName);
if (JSON.stringify(JSON.parse(initial)[networkName]) !== JSON.stringify(network.deployment)) {
  throw new Error("Manifest changed during startup");
}
const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
await inspectDeployment(network, rpcUrl, { requirePristine: true, requireLocked: true });
const outFile = join("deployments-out", `${networkName}-issuance-modules-${process.pid}.json`);
mkdirSync(join(contractsDir, "deployments-out"), { recursive: true });

const forge = spawnSync(
  "forge",
  ["script", "script/DeployIssuanceModules.s.sol:DeployIssuanceModules", "--rpc-url", rpcUrl, "--slow", ...walletArgs],
  {
    cwd: contractsDir,
    stdio: "inherit",
    env: {
      ...process.env,
      CARBONCORE_ADDRESS_BOOK: network.deployment.addressBook,
      CARBONCORE_FORWARDER: network.deployment.forwarder,
      CARBONCORE_EXPECTED_REGISTRY: network.deployment.vintageRegistry,
      CARBONCORE_EXPECTED_MANAGER: network.deployment.issuanceManager,
      CARBONCORE_EXPECTED_CHAIN: String(network.chainId),
      CARBONCORE_TOKEN_NAME_PREFIX: required(config.contracts.tokenNamePrefix, "contracts.tokenNamePrefix"),
      CARBONCORE_TOKEN_SYMBOL_PREFIX: required(config.contracts.tokenSymbolPrefix, "contracts.tokenSymbolPrefix"),
      CARBONCORE_DEPLOYMENT_OUT: outFile,
    },
  },
);
if (forge.error) throw forge.error;
if (forge.status !== 0) throw new Error(`forge script failed with status ${forge.status}`);

if (!walletArgs.includes("--broadcast")) {
  console.log("\nSimulation only: nothing was sent and config/deployments.json is unchanged.");
  process.exit(0);
}

const record = JSON.parse(readFileSync(join(contractsDir, outFile), "utf8"));
if (record.chainId !== network.chainId) {
  throw new Error(`Deployed to chainId ${record.chainId}, expected ${network.chainId} for "${networkName}"`);
}
const deployments = JSON.parse(initial);
for (const field of ["vintageRegistry", "issuanceManager"]) {
  console.log(`${field} of "${networkName}": ${deployments[networkName][field]} -> ${record[field]}`);
  deployments[networkName][field] = record[field];
}
const after = await inspectDeployment({ ...network, deployment: deployments[networkName] }, rpcUrl);
console.log("New pair confirmed at block", after.blockNumber, after.blockHash);
const pending = deploymentsPath + "." + process.pid;
writeFileSync(pending, `${JSON.stringify(deployments, null, 2)}\n`, { flag: "wx" });
try {
  if (readFileSync(deploymentsPath, "utf8") !== initial) {
    throw new Error("Manifest changed. Reconcile the current AddressBook with " + outFile + " before restarting.");
  }
  renameSync(pending, deploymentsPath);
} catch (error) {
  unlinkSync(pending);
  throw error;
}
console.log("Recorded in config/deployments.json.");
console.log("Next: node script/check-deployment.mjs, commit the config, redeploy indexer, backend, relayer and frontend.");
