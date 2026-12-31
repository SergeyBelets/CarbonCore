// Read-only constructor and code verification. Never estimates from source-file length.
// Supply the 14 actual creation transaction IDs. ReferenceStore is internal CREATE.
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, encodeDeployData, getContractAddress, http, isAddressEqual,
  isHash, size, toHex, zeroAddress } from "viem";
import { config } from "../../config/config.js";
import { inspectDeployment } from "./deployment-check.mjs";
import { sizes } from "./sizes.mjs";

export const sha256 = value => createHash("sha256").update(value).digest("hex");
const digest = hex => sha256(Buffer.from(hex.slice(2), "hex"));
const project = join(dirname(fileURLToPath(import.meta.url)), "..");
function check(value, label) { if (!value) throw Error("Verification stopped. " + label); }

export function addresses(d, store) {
  const values = { ERC2771Forwarder: d.forwarder, AddressBook: d.addressBook,
    VintageToken: d.vintageTokenImplementation, ReferenceStore: store };
  for (const [field, label] of Object.entries(config.moduleKeys)) values[label.split(".").at(-1)] = d[field];
  return values;
}

/** Tests and deployment receipts can derive the expected map independently of compiler artifacts. */
export async function inspectCode(network, rpc, plan) {
  const d = network.deployment;
  const state = await inspectDeployment(network, rpc, { atBlock: plan.height, requirePristine: plan.mode === "issuance" });
  check(isHash(plan.blockHash) && plan.blockHash === state.blockHash, "Wrong chain checkpoint");
  const blockNumber = state.blockNumber;
  const client = createPublicClient({ transport: http(rpc, { retryCount: 0, timeout: 15000 }), cacheTime: 0 });
  const targets = addresses(d, state.store);
  const names = Object.keys(targets);
  check(new Set(Object.values(targets).map(x => x.toLowerCase())).size === names.length, "Duplicate deployment address");
  const txHashes = plan.creations;
  check(names.length === 15 && txHashes && Object.keys(txHashes).length === 14, "Require 14 creation transactions");
  const c = config.contracts;
  const pair = [d.addressBook, d.forwarder];
  const initialStore = getContractAddress({ from: d.referenceRegistry, nonce: 1n });
  const original = isAddressEqual(initialStore, state.store);
  const constructors = {
    ERC2771Forwarder: [c.forwarderName],
    AddressBook: [d.deployer, false],
    ParticipantNFT: [...pair, c.participantNftName, c.participantNftSymbol],
    ReferenceRegistry: [...pair, original ? zeroAddress : state.store],
    ReferenceStore: [d.addressBook],
    IssuanceManager: [...pair, d.vintageTokenImplementation, c.tokenNamePrefix, c.tokenSymbolPrefix],
  };

  function init(name, args) {
    const file = join(project, "out", name + ".sol", name + ".json");
    const artifact = JSON.parse(readFileSync(file, "utf8"));
    return encodeDeployData({ abi: artifact.abi, bytecode: artifact.bytecode.object, args });
  }
  async function creation(hash, expected, deployer) {
    check(isHash(hash), "Missing creation transaction");
    const [tx, receipt] = await Promise.all([client.getTransaction({ hash }), client.getTransactionReceipt({ hash })]);
    const address = getContractAddress({ from: tx.from, nonce: BigInt(tx.nonce) });
    check(tx.to === null && tx.value === 0n && tx.blockNumber > 0n && tx.blockNumber <= blockNumber &&
      tx.blockHash === receipt.blockHash && tx.hash === hash && receipt.transactionHash === hash &&
      receipt.status === "success" && receipt.contractAddress && isAddressEqual(address, receipt.contractAddress) &&
      (!expected || isAddressEqual(address, expected)) && isAddressEqual(tx.from, deployer) &&
      (await client.getBlock({ blockNumber: tx.blockNumber })).hash === tx.blockHash,
      "Wrong creation or deployer " + hash);
    return { address, input: tx.input, height: tx.blockNumber, from: tx.from, hash };
  }

  const registry = await creation(original ? txHashes.ReferenceRegistry : plan.storeCreation, undefined,
    original ? plan.deployers?.ReferenceRegistry ?? d.deployer : d.deployer);
  check(isAddressEqual(getContractAddress({ from: registry.address, nonce: 1n }), state.store) &&
    registry.input === init("ReferenceRegistry", [...pair, zeroAddress]), "Unexpected original store constructor");
  const result = [];
  for (const row of sizes()) {
    const name = row.name;
    const address = targets[name];
    const nested = name === "ReferenceStore";
    const seen = nested ? registry : await creation(txHashes[name], address, plan.deployers?.[name] ?? d.deployer);
    const data = init(name, constructors[name] ?? pair);
    check(size(data) === row.initBytes && row.initStatus !== "stop" && row.runtimeStatus !== "stop", "Size " + name);
    check(nested || data === seen.input, "Constructor byte mismatch " + name);
    const previous = seen.height - 1n;
    const [code, before, reconstructed] = await Promise.all([
      client.getCode({ address, blockNumber }),
      client.getCode({ address, blockNumber: previous }),
      client.request({ method: "eth_call", params: [{ from: seen.from, data }, toHex(previous)] }),
    ]);
    // An archive node is necessary. A compiler template with immutable bytes omitted is insufficient.
    check(!before && code && code === reconstructed && size(code) === row.runtimeBytes, "Runtime mismatch " + name);
    result.push({ name, address, creation: seen.hash, height: Number(seen.height), kind: nested ? "internal" : "direct",
      runtimeBytes: row.runtimeBytes, initBytes: row.initBytes, argumentBytes: row.argumentBytes,
      runtimeMargin: row.runtimeMargin, initMargin: row.initMargin,
      initSha256: digest(data), runtimeSha256: digest(code), simulatedSha256: digest(reconstructed) });
  }
  check(result.length === names.length && (await client.getBlock({ blockNumber })).hash === plan.blockHash,
    "Changed checkpoint");
  return { state, result };
}
