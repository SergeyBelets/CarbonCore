#!/usr/bin/env node
// Waits until base fee + tip is at or below a target price, then runs deploy.mjs with a Foundry
// keystore. The keystore password is asked once at the start, so the wait can run unattended.
//
// One-time setup:  cast wallet import carboncore-deployer --interactive
// Usage:           node script/deploy-when-cheap.mjs <network> <target gwei> <keystore name> [--replace]
//   e.g.           node script/deploy-when-cheap.mjs mainnet 0.03 carboncore-deployer
//
// The RPC URL comes from the variable named in config.networks.<network>.rpcUrlEnv.
// During the deploy the max fee per gas is target × contracts.maxFeeMultiplier and the tip is
// contracts.priorityFeeGwei (both in config/config.js).

import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { config, required, selectNetwork } from "../../config/config.js";

const [networkName, targetGwei, keystoreName, ...rest] = process.argv.slice(2);
if (!networkName || !targetGwei || !keystoreName) {
  throw new Error("Usage: node script/deploy-when-cheap.mjs <network> <target gwei> <keystore name> [--replace]");
}
const network = selectNetwork(networkName, { requireDeployment: false });
const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const keystore = join(homedir(), ".foundry", "keystores", keystoreName);
if (!existsSync(keystore)) throw new Error(`Keystore ${keystore} not found. Create it: cast wallet import ${keystoreName} --interactive`);

/// Decimal gwei string → wei (exact, no floating point).
export function gweiToWei(value) {
  if (!/^\d+(\.\d{1,9})?$/.test(value)) throw new Error(`Invalid gwei amount "${value}"`);
  const [whole, frac = ""] = value.split(".");
  return BigInt(whole) * 10n ** 9n + BigInt(frac.padEnd(9, "0"));
}
const formatGwei = (wei) => `${(Number(wei) / 1e9).toFixed(4)} gwei`;

const target = gweiToWei(targetGwei);
const tip = gweiToWei(required(config.contracts.priorityFeeGwei, "contracts.priorityFeeGwei"));
const multiplier = BigInt(required(config.contracts.maxFeeMultiplier, "contracts.maxFeeMultiplier"));
const pollMs = required(config.contracts.gasPollSeconds, "contracts.gasPollSeconds") * 1000;
const maxPollErrors = required(config.contracts.gasPollMaxErrors, "contracts.gasPollMaxErrors");
if (tip >= target) throw new Error(`Tip ${formatGwei(tip)} must be below the target ${formatGwei(target)}`);

function readPassword(prompt) {
  return new Promise((resolve, reject) => {
    if (!process.stdin.isTTY) return reject(new Error("A terminal is required to type the keystore password"));
    process.stdout.write(prompt);
    process.stdin.setRawMode(true);
    process.stdin.resume();
    let value = "";
    const onData = (buf) => {
      for (const ch of buf.toString("utf8")) {
        if (ch === "\r" || ch === "\n") {
          process.stdin.setRawMode(false);
          process.stdin.pause();
          process.stdin.off("data", onData);
          process.stdout.write("\n");
          return resolve(value);
        }
        if (ch === "\u0003") process.exit(130);
        if (ch === "\u007f") value = value.slice(0, -1);
        else value += ch;
      }
    };
    process.stdin.on("data", onData);
  });
}

function cast(args) {
  const r = spawnSync("cast", [...args], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`cast ${args[0]} failed: ${r.stderr.trim()}`);
  return r.stdout.trim();
}

const secretDir = mkdtempSync(join(tmpdir(), "carboncore-"));
const passwordFile = join(secretDir, "password");
const cleanup = () => rmSync(secretDir, { recursive: true, force: true });
process.on("exit", cleanup);
process.on("SIGINT", () => process.exit(130));
process.on("SIGTERM", () => process.exit(143));

writeFileSync(passwordFile, await readPassword(`Password for keystore "${keystoreName}": `), { mode: 0o600 });
// Fail now, not hours later, if the password is wrong.
const deployer = cast(["wallet", "address", "--keystore", keystore, "--password-file", passwordFile]);
const chainId = Number(cast(["chain-id", "--rpc-url", rpcUrl]));
if (chainId !== network.chainId) throw new Error(`RPC chain id ${chainId} does not match ${networkName} (${network.chainId})`);
const balance = BigInt(cast(["balance", deployer, "--rpc-url", rpcUrl]));
console.log(`Deployer ${deployer} on ${network.name}, balance ${(Number(balance) / 1e18).toFixed(5)} ETH`);
console.log(`Waiting until base fee + tip ≤ ${formatGwei(target)} (tip ${formatGwei(tip)}, checked every ${pollMs / 1000}s)`);

// A failed poll (e.g. HTTP 429 from the RPC provider) is printed and retried at the next poll;
// only contracts.gasPollMaxErrors failures in a row stop the script.
let failures = 0;
for (;;) {
  let baseFee;
  try {
    baseFee = BigInt(cast(["base-fee", "latest", "--rpc-url", rpcUrl]));
    failures = 0;
  } catch (error) {
    failures += 1;
    console.error(`${new Date().toISOString()}  poll failed (${failures}/${maxPollErrors}): ${error.message.split("\n")[0]}`);
    if (failures >= maxPollErrors) throw error;
    await new Promise((r) => setTimeout(r, pollMs));
    continue;
  }
  const total = baseFee + tip;
  console.log(`${new Date().toISOString()}  base fee ${formatGwei(baseFee)}  → ${formatGwei(total)}${total <= target ? "  ✓" : ""}`);
  if (total <= target) break;
  await new Promise((r) => setTimeout(r, pollMs));
}

const maxFee = target * multiplier;
console.log(`Deploying with max fee ${formatGwei(maxFee)} and tip ${formatGwei(tip)}`);
const deploy = spawnSync(
  process.execPath,
  [join(dirname(fileURLToPath(import.meta.url)), "deploy.mjs"), networkName, ...rest, "--",
    "--keystore", keystore, "--password-file", passwordFile, "--with-gas-price", maxFee.toString(), "--priority-gas-price", tip.toString()],
  { stdio: "inherit", env: process.env },
);
process.exitCode = deploy.status ?? 1;
