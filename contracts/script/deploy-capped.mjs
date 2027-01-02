#!/usr/bin/env node
// Deploys all CarbonCore contracts with a hard gas price limit (config.contracts.cappedDeploy).
// No transaction can pay more than the limit: while the base fee is above it, the transaction waits.
//
// One-time setup:  cast wallet import <keystore name> --interactive
// Simulation:      node script/deploy-capped.mjs <network> <keystore name>
// Deploy:          node script/deploy-capped.mjs <network> <keystore name> --broadcast [--replace]
//
// The first transaction is sent once the base fee is at or below startBaseFeeGwei.
// Transactions go out one by one in a fixed nonce order. The plan and every signed transaction are kept in
// deployments-out/<network>-capped.json. After any interruption run the same command again: it continues from
// the first transaction that is not mined and never signs a second one for a used nonce.
// Until it finishes, do not send anything else from the deployer wallet.
// --replace overwrites an existing entry in config/deployments.json.

import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { config, required, selectNetwork } from "../../config/config.js";

const args = process.argv.slice(2);
const [networkName, keystoreName] = args.filter((a) => !a.startsWith("--"));
const broadcast = args.includes("--broadcast");
if (!networkName || !keystoreName || args.some((a) => a.startsWith("--") && !["--broadcast", "--replace"].includes(a))) {
  throw new Error("Usage: node script/deploy-capped.mjs <network> <keystore name> [--broadcast] [--replace]");
}
const network = selectNetwork(networkName, { requireDeployment: false });
const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const keystore = join(homedir(), ".foundry", "keystores", keystoreName);
if (!existsSync(keystore)) throw new Error(`Keystore ${keystore} not found. Create it: cast wallet import ${keystoreName} --interactive`);

const contractsDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const deploymentsPath = join(contractsDir, "..", "config", "deployments.json");
const outDir = join(contractsDir, "deployments-out");
const statePath = join(outDir, `${networkName}-capped.json`);
mkdirSync(outDir, { recursive: true });

function gweiToWei(value) {
  if (!/^\d+(\.\d{1,9})?$/.test(value)) throw new Error(`Invalid gwei amount "${value}"`);
  const [whole, frac = ""] = value.split(".");
  return BigInt(whole) * 10n ** 9n + BigInt(frac.padEnd(9, "0"));
}
const gwei = (wei) => `${(Number(wei) / 1e9).toFixed(4)} gwei`;
const eth = (wei) => `${(Number(wei) / 1e18).toFixed(6)} ETH`;
const settings = required(config.contracts.cappedDeploy, "contracts.cappedDeploy");
const cap = gweiToWei(required(settings.maxFeeGwei, "contracts.cappedDeploy.maxFeeGwei"));
const tip = gweiToWei(required(settings.priorityFeeGwei, "contracts.cappedDeploy.priorityFeeGwei"));
const startBaseFee = gweiToWei(required(settings.startBaseFeeGwei, "contracts.cappedDeploy.startBaseFeeGwei"));
const pollMs = required(settings.pollSeconds, "contracts.cappedDeploy.pollSeconds") * 1000;
const maxErrors = required(config.contracts.gasPollMaxErrors, "contracts.gasPollMaxErrors");
if (startBaseFee + tip > cap) throw new Error("The start base fee plus the tip must not exceed the gas price limit");

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (text) => console.log(`${new Date().toISOString()}  ${text}`);
class RpcError extends Error {}
// Transport errors never include the URL: it can carry a provider key.
async function rpc(method, params) {
  let body;
  try {
    const response = await fetch(rpcUrl, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      signal: AbortSignal.timeout(30_000),
    });
    body = await response.json();
  } catch (error) {
    throw new Error(`${method}: no valid answer from the RPC (${error.name})`);
  }
  if (body.error) throw new RpcError(`${method}: ${body.error.message}`);
  return body.result;
}
const nonceOf = async (address, tag) => Number(await rpc("eth_getTransactionCount", [address, tag]));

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
function cast(castArgs) {
  const r = spawnSync("cast", castArgs, { encoding: "utf8" });
  if (r.error) throw r.error;
  if (r.status !== 0) throw new Error(`cast ${castArgs[0]} failed: ${r.stderr.trim().replaceAll(rpcUrl, "<rpc>")}`);
  return r.stdout.trim();
}

const secretDir = mkdtempSync(join(tmpdir(), "carboncore-"));
process.on("exit", () => rmSync(secretDir, { recursive: true, force: true }));
process.on("SIGINT", () => process.exit(130));
process.on("SIGTERM", () => process.exit(143));
const passwordFile = join(secretDir, "password");
writeFileSync(passwordFile, await readPassword(`Password for keystore "${keystoreName}": `), { mode: 0o600 });
const wallet = ["--keystore", keystore, "--password-file", passwordFile];
const deployer = cast(["wallet", "address", ...wallet]).toLowerCase();

const chainId = Number(await rpc("eth_chainId", []));
if (chainId !== network.chainId) throw new Error(`RPC chain id ${chainId} does not match ${networkName} (${network.chainId})`);

// Gas limit of a transaction in percent of its simulated use.
const GAS_MARGIN = 130;

/// Runs the Foundry script without sending anything and returns its transactions and addresses.
function simulate() {
  const outFile = join("deployments-out", `${networkName}-capped-simulation.json`);
  const c = config.contracts;
  const forge = spawnSync("forge", ["script", "script/Deploy.s.sol:Deploy", "--rpc-url", rpcUrl, "--sender", deployer,
    "--gas-estimate-multiplier", String(GAS_MARGIN)], {
    cwd: contractsDir,
    stdio: ["ignore", "ignore", "inherit"],
    env: {
      ...process.env,
      CARBONCORE_ADMIN_SAFE: required(network.adminSafe, `networks.${networkName}.adminSafe`),
      CARBONCORE_FORWARDER_NAME: required(c.forwarderName, "contracts.forwarderName"),
      CARBONCORE_PARTICIPANT_NFT_NAME: required(c.participantNftName, "contracts.participantNftName"),
      CARBONCORE_PARTICIPANT_NFT_SYMBOL: required(c.participantNftSymbol, "contracts.participantNftSymbol"),
      CARBONCORE_TOKEN_NAME_PREFIX: required(c.tokenNamePrefix, "contracts.tokenNamePrefix"),
      CARBONCORE_TOKEN_SYMBOL_PREFIX: required(c.tokenSymbolPrefix, "contracts.tokenSymbolPrefix"),
      CARBONCORE_DEPLOYMENT_OUT: outFile,
    },
  });
  if (forge.error) throw forge.error;
  if (forge.status !== 0) throw new Error(`forge script failed with status ${forge.status}`);
  const run = JSON.parse(readFileSync(join(contractsDir, "broadcast", "Deploy.s.sol", String(chainId), "dry-run", "run-latest.json"), "utf8"));
  const record = JSON.parse(readFileSync(join(contractsDir, outFile), "utf8"));
  const startNonce = Number(run.transactions[0].transaction.nonce);
  const transactions = run.transactions.map(({ transaction: t, transactionType, contractAddress, contractName }, i) => {
    if (t.from.toLowerCase() !== deployer || Number(t.nonce) !== startNonce + i || BigInt(t.value ?? 0) !== 0n) {
      throw new Error(`Unexpected transaction ${i} in the simulation`);
    }
    const create = transactionType === "CREATE";
    return { label: create ? `deploy ${contractName}` : `register module ${i}`, create, to: create ? null : t.to,
      address: create ? contractAddress.toLowerCase() : null, gas: Number(t.gas), data: t.input, signed: [] };
  });
  if (record.chainId !== chainId || record.deployer.toLowerCase() !== deployer) throw new Error("The simulation used another chain or wallet");
  return { chainId, deployer, startNonce, record, transactions };
}
function save(state) {
  writeFileSync(`${statePath}.tmp`, `${JSON.stringify(state)}\n`);
  renameSync(`${statePath}.tmp`, statePath);
}

const replace = args.includes("--replace");
const entry = JSON.parse(readFileSync(deploymentsPath, "utf8"))[networkName];
if (broadcast && entry && !replace) throw new Error(`config/deployments.json already has "${networkName}". Pass --replace to overwrite it.`);

for (const file of readdirSync(outDir).filter((f) => f.startsWith(`${networkName}-capped-`) && f.endsWith("-done.json"))) {
  const finished = JSON.parse(readFileSync(join(outDir, file), "utf8")).record.addressBook;
  if (broadcast && entry?.addressBook === finished) {
    throw new Error(`This deployment is already finished (AddressBook ${finished}). To deploy once more, move ${join(outDir, file)} away.`);
  }
}

let state = existsSync(statePath) ? JSON.parse(readFileSync(statePath, "utf8")) : null;
if (state) {
  if (state.chainId !== chainId || state.deployer !== deployer) throw new Error(`${statePath} belongs to another chain or wallet`);
  console.log(`Continuing the deployment saved in ${statePath}`);
} else {
  const [mined, pending] = [await nonceOf(deployer, "latest"), await nonceOf(deployer, "pending")];
  if (mined !== pending) throw new Error("The deployer wallet has a pending transaction. Wait for it or cancel it first.");
  state = simulate();
  if (state.startNonce !== mined) throw new Error("The nonce changed during the simulation. Start again.");
}
const total = state.transactions.length;
const done = (await nonceOf(deployer, "latest")) - state.startNonce;
// Nodes ask for the full gas limit of the next transaction, only the used part is charged.
let gasLeft = 0;
let gasNeeded = 0;
for (const t of state.transactions.slice(Math.max(done, 0))) {
  gasNeeded = Math.max(gasNeeded, gasLeft + t.gas);
  gasLeft += Math.ceil((t.gas * 100) / GAS_MARGIN);
}
const needed = BigInt(gasNeeded) * cap;
const balance = BigInt(await rpc("eth_getBalance", [deployer, "latest"]));
console.log(`Deployer ${deployer} on ${network.name}, nonce ${state.startNonce}, ${Math.max(done, 0)} of ${total} transactions mined`);
console.log(`Gas price limit ${gwei(cap)} including a tip of ${gwei(tip)}. Start at a base fee of ${gwei(startBaseFee)} or lower.`);
console.log(`Gas left ${gasLeft}: ${eth(BigInt(gasLeft) * cap)} at the limit. Required balance ${eth(needed)}, balance ${eth(balance)}`);
if (!broadcast) {
  console.log(`${balance < needed ? `Top up at least ${eth(needed - balance)} before the start.\n` : ""}Simulation only: nothing was sent.`);
  process.exit(0);
}
if (balance < needed) throw new Error(`Not enough ETH: top up at least ${eth(needed - balance)}`);
save(state);

/// Signs transaction i, or replaces a waiting one when the configured limit was raised by at least 10%.
function signedFor(i) {
  const t = state.transactions[i];
  const last = t.signed.at(-1);
  if (last && cap * 10n < BigInt(last.maxFee) * 11n) return last;
  const bumped = last ? (BigInt(last.tip) * 11n + 9n) / 10n : 0n;
  const nextTip = bumped > tip ? bumped : tip;
  const raw = cast(["mktx", ...wallet, "--rpc-url", rpcUrl, "--chain", String(chainId), "--nonce", String(state.startNonce + i),
    "--gas-limit", String(t.gas), "--gas-price", String(cap), "--priority-gas-price", String(nextTip),
    ...(t.create ? ["--create", t.data] : [t.to, t.data])]);
  const next = { raw, hash: cast(["keccak", raw]), maxFee: String(cap), tip: String(nextTip) };
  t.signed.push(next);
  save(state);
  return next;
}
/// Receipt of transaction i, checked against the plan. Null while the node does not return it.
async function minedReceipt(i) {
  const t = state.transactions[i];
  for (const { hash } of t.signed) {
    const receipt = await rpc("eth_getTransactionReceipt", [hash]);
    if (!receipt) continue;
    if (receipt.status !== "0x1") throw new Error(`Transaction ${hash} (${t.label}) reverted. Stop and investigate.`);
    if (t.create && receipt.contractAddress.toLowerCase() !== t.address) throw new Error(`${t.label}: unexpected address ${receipt.contractAddress}`);
    return receipt;
  }
  return null;
}

let failures = 0;
let reported = Math.max(done, 0);
let status = "";
for (;;) {
  try {
    const i = (await nonceOf(deployer, "latest")) - state.startNonce;
    if (i < 0 || i > total) throw new Error("FATAL: the deployer nonce does not match the plan");
    for (; reported < i; reported++) {
      const receipt = await minedReceipt(reported);
      if (!receipt) throw new Error(`no receipt yet for nonce ${state.startNonce + reported}. If this repeats, another transaction used this nonce.`);
      log(`${reported + 1}/${total} ${state.transactions[reported].label}: mined, ${gwei(BigInt(receipt.effectiveGasPrice))}`);
    }
    if (i === total) break;
    const block = await rpc("eth_getBlockByNumber", ["latest", false]);
    const baseFee = BigInt(block.baseFeePerGas);
    if (i === 0 && state.transactions[0].signed.length === 0 && baseFee > startBaseFee) {
      log(`waiting for the start: base fee ${gwei(baseFee)}`);
      failures = 0;
      await sleep(pollMs);
      continue;
    }
    const tx = signedFor(i);
    let note = "waiting in the mempool";
    try {
      // The same signed bytes: repeating the call cannot create a second transaction.
      await rpc("eth_sendRawTransaction", [tx.raw]);
    } catch (error) {
      if (!(error instanceof RpcError)) throw error;
      if (/insufficient funds/i.test(error.message)) throw new Error("FATAL: not enough ETH for the next transaction");
      if (!/already known|known transaction|already imported/i.test(error.message)) note = error.message;
    }
    const line = `${i + 1}/${total} ${state.transactions[i].label}: ${note}`;
    if (line !== status) log(`${line}, base fee ${gwei(baseFee)}, ${tx.hash}`);
    status = line;
    failures = 0;
  } catch (error) {
    failures += 1;
    console.error(`${new Date().toISOString()}  ${error.message} (${failures}/${maxErrors})`);
    if (/^FATAL|reverted|unexpected address|^cast /.test(error.message) || failures >= maxErrors) throw error;
  }
  await sleep(pollMs);
}

// Everything is mined. Read all receipts once more before recording the addresses.
let paid = 0n;
for (let i = 0; i < total; i++) {
  const receipt = await minedReceipt(i);
  if (!receipt) throw new Error(`No receipt for ${state.transactions[i].label}. Run the same command again.`);
  paid += BigInt(receipt.gasUsed) * BigInt(receipt.effectiveGasPrice);
}
const deployments = JSON.parse(readFileSync(deploymentsPath, "utf8"));
deployments[networkName] = state.record;
writeFileSync(deploymentsPath, `${JSON.stringify(deployments, null, 2)}\n`);
renameSync(statePath, join(outDir, `${networkName}-capped-${state.startNonce}-done.json`));
console.log(`\nDeployed for ${eth(paid)}. Addresses written to config/deployments.json.`);
if (state.deployer !== network.adminSafe.toLowerCase()) {
  console.log(`Next: the Admin ${network.adminSafe} must call acceptOwnership() on AddressBook ${state.record.addressBook}.`);
}
console.log(`Then: node script/check-deployment.mjs ${networkName}`);
