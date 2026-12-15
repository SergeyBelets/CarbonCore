#!/usr/bin/env node
// Deploys all CarbonCore contracts to a network from config/config.js and records the addresses
// in config/deployments.json.
//
// Usage: node script/deploy.mjs <network> [--replace] -- <forge wallet options>
//   e.g. node script/deploy.mjs mainnet -- --ledger
//        node script/deploy.mjs anvil -- --private-key <anvil key>
//
// The RPC URL is read from the environment variable named by config.networks.<network>.rpcUrlEnv.
// An existing deployment entry is never overwritten without --replace.

import { spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { config, selectNetwork, required } from "../../config/config.js";

const here = dirname(fileURLToPath(import.meta.url));
const contractsDir = join(here, "..");
const deploymentsPath = join(contractsDir, "..", "config", "deployments.json");

const args = process.argv.slice(2);
const separator = args.indexOf("--");
const own = separator === -1 ? args : args.slice(0, separator);
const walletArgs = separator === -1 ? [] : args.slice(separator + 1);
const networkName = own.find((a) => !a.startsWith("--"));
const replace = own.includes("--replace");

if (!networkName) throw new Error("Usage: node script/deploy.mjs <network> [--replace] -- <forge wallet options>");
if (walletArgs.length === 0) throw new Error("Forge wallet options are required after -- (e.g. --ledger, --account <name>)");

const network = selectNetwork(networkName, { requireDeployment: false });
const deployments = JSON.parse(readFileSync(deploymentsPath, "utf8"));
if (deployments[networkName] && !replace) {
  throw new Error(`config/deployments.json already has "${networkName}". Pass --replace to overwrite it.`);
}

const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const outDir = join(contractsDir, "deployments-out");
mkdirSync(outDir, { recursive: true });
const outPath = join(outDir, `${networkName}.json`);

const env = {
  ...process.env,
  CARBONCORE_ADMIN_SAFE: required(network.adminSafe, `networks.${networkName}.adminSafe`),
  CARBONCORE_FORWARDER_NAME: required(config.contracts.forwarderName, "contracts.forwarderName"),
  CARBONCORE_PARTICIPANT_NFT_NAME: required(config.contracts.participantNftName, "contracts.participantNftName"),
  CARBONCORE_PARTICIPANT_NFT_SYMBOL: required(config.contracts.participantNftSymbol, "contracts.participantNftSymbol"),
  CARBONCORE_TOKEN_NAME_PREFIX: required(config.contracts.tokenNamePrefix, "contracts.tokenNamePrefix"),
  CARBONCORE_TOKEN_SYMBOL_PREFIX: required(config.contracts.tokenSymbolPrefix, "contracts.tokenSymbolPrefix"),
  CARBONCORE_DEPLOYMENT_OUT: join("deployments-out", `${networkName}.json`),
};

const forge = spawnSync(
  "forge",
  ["script", "script/Deploy.s.sol:Deploy", "--rpc-url", rpcUrl, "--broadcast", "--slow", ...walletArgs],
  { cwd: contractsDir, env, stdio: "inherit" },
);
if (forge.error) throw forge.error;
if (forge.status !== 0) throw new Error(`forge script failed with status ${forge.status}`);

const record = JSON.parse(readFileSync(outPath, "utf8"));
if (record.chainId !== network.chainId) {
  throw new Error(`Deployed to chainId ${record.chainId}, expected ${network.chainId} for "${networkName}"`);
}
deployments[networkName] = record;
writeFileSync(deploymentsPath, `${JSON.stringify(deployments, null, 2)}\n`);

console.log(`\nDeployment of "${networkName}" written to config/deployments.json.`);
if (record.deployer.toLowerCase() === network.adminSafe.toLowerCase()) {
  console.log(`The deployer ${record.deployer} is the Admin. No further step is needed.`);
} else {
  console.log(`Next: the Admin ${network.adminSafe} must call acceptOwnership() on AddressBook ${record.addressBook}.`);
  console.log("Until then the deployer remains Admin.");
}
