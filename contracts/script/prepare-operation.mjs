// Build an unsigned grant from an already reconciled source record. No RPC writes, no keys.
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, decodeFunctionData, encodeFunctionData, http, isAddress, isHash, isHex,
  keccak256, sliceHex, zeroAddress, zeroHash, concatHex, toHex } from "viem";
import * as abis from "../../abi/index.ts";
import { required, selectNetwork, config } from "../../config/config.js";
import { readGate, verifyModules } from "../../shared/release.ts";

const guard = (condition, reason) => { if (!condition) throw Error("Source verification failed. " + reason); };
function number(value, bits) {
  guard(typeof value === "string" && /^[1-9][0-9]{0,77}$/.test(value) && BigInt(value) < (1n << BigInt(bits)), "Invalid integer");
  return BigInt(value);
}
export function normalize(d, source) {
  guard(source.review === "APPROVED" && source.chainId === d.chainId &&
    isAddress(source.book) && source.book.toLowerCase() === d.addressBook.toLowerCase(), "Hold for source review");
  guard(isAddress(source.signer) && source.signer !== zeroAddress &&
    isAddress(source.registrar) && source.registrar !== zeroAddress, "Missing actor");
  guard([source.sourceRef, source.objectRef, source.evidenceHash].every(x => isHash(x) && x !== zeroHash), "Missing reference");
  guard(Object.hasOwn(config.moduleKeys, source.module) && isHex(source.data, { strict: true }) &&
    source.data.length >= 74 && source.data.length <= config.relayer.maxBodyBytes * 2 &&
    (source.data.length - 10) % 64 === 0, "Invalid module call");
  const target = d[source.module];
  const abi = abis[config.moduleKeys[source.module].split(".").at(-1) + "Abi"];
  const { functionName, args } = decodeFunctionData({ abi, data: source.data });
  const data = encodeFunctionData({ abi, functionName, args });
  guard(data === source.data.toLowerCase(), "Use canonical ABI without a trailer");
  const origin = { objectRef: source.objectRef.toLowerCase(), sourceRef: source.sourceRef.toLowerCase(),
    line: number(source.line, 64), part: number(source.part, 64) };
  if (["payWithStablecoin","claimFiatPayment"].includes(functionName)) {
    guard(origin.objectRef === toHex(args[0], { size: 32 }) && origin.line === 1n, "Wrong invoice line");
  }
  return { epoch: number(source.epoch, 64), origin, profile: number(source.profile, 256),
    validUntil: number(source.validUntil, 64), data, target, functionName };
}

export async function prepareOperation(client, d, source) {
  const { epoch, origin, profile, validUntil, data, target, functionName } = normalize(d, source);
  const [block, chainId] = await Promise.all([client.getBlock(), client.getChainId()]);
  const book = { address: d.addressBook, abi: abis.AddressBookAbi, blockNumber: block.number };
  const read = (functionName, ...args) => client.readContract({ ...book, functionName, args });
  const gate = await readGate(client, d, block.number);
  guard(chainId === d.chainId && gate.controlled && gate.open && gate.epoch === epoch &&
    gate.evidence === source.evidenceHash.toLowerCase(), "Inactive release");
  await verifyModules(client, d, config.moduleKeys, block.number);
  const admission = await read("admission");
  guard(admission.registrar.toLowerCase() === source.registrar.toLowerCase(), "Inactive registrar");
  const key = await read("operationKey", origin, target, sliceHex(data, 0, 4));
  const [linked, grant] = await Promise.all([read("sourceOperation", origin.sourceRef), read("operation", key)]);
  guard(linked === zeroHash || linked === key, "Source has another operation");
  const dataHash = keccak256(data);
  const base = { chainId, key, functionName, target, dataHash, height: String(block.number), blockHash: block.hash };
  if (grant.sourceRef !== zeroHash) {
    guard(grant.sourceRef === origin.sourceRef && grant.profile === profile && grant.dataHash === dataHash &&
      grant.signer.toLowerCase() === source.signer.toLowerCase() && grant.target.toLowerCase() === target.toLowerCase(),
      "Conflicting operation. Reconcile this source before proceeding");
    if (grant.completedBlock !== 0n) return { ...base, status: "COMPLETE", at: String(grant.completedBlock) };
    const ownerVersion = await client.readContract({ abi: abis.ParticipantNFTAbi, address: d.participantNft,
      blockNumber: block.number, functionName: "ownershipVersion", args: [profile] });
    if (grant.epoch === epoch && grant.validUntil >= block.timestamp && grant.ownerVersion === ownerVersion) {
      await read("checkSponsoredOperation", target, source.signer, profile, concatHex([data, key, toHex(grant.serial, { size: 32 })]));
      return { ...base, status: "EXISTING", serial: String(grant.serial), validUntil: String(grant.validUntil) };
    }
  }
  guard(validUntil > block.timestamp, "Expired authorisation");
  const command = { ...book, functionName: "grantOperation",
    args: [epoch, origin, target, profile, source.signer, data, validUntil] };
  const { result } = await client.simulateContract({ ...command, account: admission.registrar });
  guard(result === key && (await client.getBlock({ blockNumber: block.number })).hash === block.hash, "Changed checkpoint");
  return { ...base, status: "UNSIGNED", unsigned: { from: admission.registrar, to: d.addressBook, value: "0",
    data: encodeFunctionData(command) } };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [name, path, extra] = process.argv.slice(2);
  if (!path || extra) throw Error("Expected NETWORK APPROVED_SOURCE_JSON");
  const network = selectNetwork(name);
  const url = required(process.env[network.rpcUrlEnv], network.rpcUrlEnv);
  try {
    const client = createPublicClient({ transport: http(url, { retryCount: 0 }), cacheTime: 0 });
    console.log(JSON.stringify(await prepareOperation(client, network.deployment, JSON.parse(readFileSync(path))), null, 2));
  } catch (e) {
    console.error(e.message.startsWith("Source verification failed.") ? e.message : "Source on hold. Review source, chain and current grant.");
    process.exitCode = 1;
  }
}
