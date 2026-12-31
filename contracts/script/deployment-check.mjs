// Compare a single block against the release manifest. No signer and no writes.
import { createPublicClient, http, isAddressEqual, keccak256, parseAbi, stringToHex, zeroHash } from "viem";
import { config } from "../../config/config.js";

const abi = parseAbi([
  "function admin() view returns (address)",
  "function controlled() view returns (bool)",
  "function writesOpen() view returns (bool)",
  "function getModule(bytes32) view returns (address)",
  "function addressBook() view returns (address)",
  "function trustedForwarder() view returns (address)",
  "function tokenImplementation() view returns (address)",
  "function store() view returns (address)",
  "function vintageCount() view returns (uint256)",
  "function hasHistory() view returns (bool)",
  "function sponsoredBlock(bytes32) view returns (uint256)",
]);

export async function inspectDeployment(network, rpc, { requirePristine = false, requireLocked = false, atBlock } = {}) {
  const d = network.deployment;
  const client = createPublicClient({ transport: http(rpc, { retryCount: 0, timeout: 15_000 }) });
  const chainId = await client.getChainId();
  if (chainId !== network.chainId || chainId !== d.chainId) throw new Error("RPC and release chain IDs differ");
  const block = await client.getBlock(atBlock === undefined ? {} : { blockNumber: BigInt(atBlock) });
  const blockNumber = block.number;
  if (blockNumber < BigInt(d.startBlock)) throw new Error("RPC head precedes deployment");
  function check(label, actual, expected) {
    if (!isAddressEqual(actual, expected)) throw new Error(`${label} is ${actual}, expected ${expected}`);
  }
  async function read(address, functionName, ...args) {
    try { return await client.readContract({ address, abi, functionName, args, blockNumber }); }
    catch { throw new Error(`Cannot confirm ${functionName} at ${address}. Check RPC and release compatibility.`); }
  }
  check("Admin", await read(d.addressBook, "admin"), network.adminSafe);
  if (requireLocked || chainId !== 31337) {
    if (!await read(d.addressBook, "controlled")) throw Error("A controlled AddressBook is required");
    if (requireLocked && await read(d.addressBook, "writesOpen")) throw Error("Lock writes before replacing modules");
  }
  if (!await client.getCode({ address: d.forwarder, blockNumber })) throw new Error("Missing trusted forwarder code");
  for (const [field, key] of Object.entries(config.moduleKeys)) {
    check(key, await read(d.addressBook, "getModule", keccak256(stringToHex(key))), d[field]);
  }
  for (const field of [...Object.keys(config.moduleKeys), "vintageTokenImplementation"]) {
    check(field + " book", await read(d[field], "addressBook"), d.addressBook);
    check(field + " forwarder", await read(d[field], "trustedForwarder"), d.forwarder);
  }
  const store = await read(d.referenceRegistry, "store");
  check("Reference store book", await read(store, "addressBook"), d.addressBook);
  check("Token implementation", await read(d.issuanceManager, "tokenImplementation"), d.vintageTokenImplementation);
  await read(d.sponsorshipPolicy, "sponsoredBlock", zeroHash);
  const count = await read(d.vintageRegistry, "vintageCount");
  const vintageHistory = await read(d.vintageRegistry, "hasHistory");
  const nameHistory = await read(d.issuanceManager, "hasHistory");
  if (requirePristine) {
    if (count !== 0n) throw new Error(`VintagesExist(${count})`);
    if (vintageHistory || nameHistory) throw new Error("Preserve crediting dates and territory names. No migration supported.");
  }
  if ((await client.getBlock({ blockNumber })).hash !== block.hash) throw new Error("Chain changed during verification");
  return { chainId, blockNumber, blockHash: block.hash, store, count, vintageHistory, nameHistory };
}
