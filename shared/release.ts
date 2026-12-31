// The index and the current AddressBook must describe the same release. A process health
// endpoint on its own says nothing about the height or the module set.
import { isHash, keccak256, stringToHex, zeroHash, type Address, type Hex, type PublicClient } from "viem";
import { AddressBookAbi } from "../abi/index.ts";
import type { Deployment } from "../config/config.d.ts";

export type Gate = {
  id: Hex; epoch: string; open: boolean; evidence: Hex; height: string; blockHash: Hex;
};
export type IndexedRelease = {
  writeGate: Gate | null;
  moduleSlots: { items: { id: Hex; current: Address; fromBlock: string; blockHash: Hex }[] };
};
export type ExpectedGate = {
  epoch: bigint; evidence: Hex; open: boolean; height: bigint; controlled: boolean;
};

export function statusHeight(input: unknown, chainId: number) {
  if (!input || typeof input !== "object" || Array.isArray(input)) throw Error("Missing index status");
  const rows = Object.values(input);
  const height = rows[0]?.block?.number;
  if (rows.length !== 1 || rows[0]?.id !== chainId || !Number.isSafeInteger(height) || height < 0) {
    throw Error("Wrong index or height");
  }
  return BigInt(height);
}

export function releaseQuery(book: Address) {
  return `{ writeGate(id: "${book.toLowerCase()}") { id epoch open evidence height blockHash }
    moduleSlots(limit: 100) { items { id current fromBlock blockHash } } }`;
}

export function verifyIndex(rows: IndexedRelease, expected: ExpectedGate, d: Deployment, keys: Record<string, string>) {
  const gate = rows.writeGate;
  const items = rows.moduleSlots.items;
  const bySlot = new Map(items.map(row => [row.id.toLowerCase(), row]));
  if (!Object.keys(keys).length || bySlot.size !== items.length || items.length !== Object.keys(keys).length) {
    throw Error("Missing or repeated module");
  }
  for (const [name, value] of Object.entries(keys)) {
    const row = bySlot.get(keccak256(stringToHex(value)));
    if (!row || row.current.toLowerCase() !== String(d[name as keyof Deployment]).toLowerCase() ||
        !isHash(row.blockHash) || row.blockHash === zeroHash || !/^[0-9]+$/.test(row.fromBlock) ||
        BigInt(row.fromBlock) > expected.height || BigInt(row.fromBlock) < d.startBlock) throw Error("Wrong indexed module");
  }
  if (!expected.controlled && d.chainId === 31337 && !gate) return null;
  if (!expected.controlled || !gate || gate.id.toLowerCase() !== d.addressBook.toLowerCase() ||
      String(expected.epoch) !== gate.epoch || gate.open !== expected.open ||
      gate.evidence.toLowerCase() !== (expected.open ? expected.evidence.toLowerCase() : zeroHash) ||
      (expected.open && gate.evidence === zeroHash) || !isHash(gate.blockHash) || gate.blockHash === zeroHash ||
      !/^[0-9]+$/.test(gate.height) || BigInt(gate.height) > expected.height || BigInt(gate.height) < d.startBlock) {
    throw Error("Wrong indexed generation");
  }
  return gate;
}

export async function readGate(client: Pick<PublicClient, "readContract">, d: Deployment, blockNumber: bigint) {
  const b = { address: d.addressBook, abi: AddressBookAbi, blockNumber } as const;
  const [controlled, open, epoch, admission] = await Promise.all([
    client.readContract({ ...b, functionName: "controlled" }),
    client.readContract({ ...b, functionName: "writesOpen" }),
    client.readContract({ ...b, functionName: "epoch" }),
    client.readContract({ ...b, functionName: "admission" }),
  ]);
  if (typeof controlled !== "boolean" || typeof open !== "boolean" || (!controlled && d.chainId !== 31337)) {
    throw Error("Incompatible deployment");
  }
  return { controlled, open, epoch, evidence: admission.evidenceHash, height: blockNumber };
}

export async function verifyModules(client: Pick<PublicClient, "readContract">, d: Deployment,
  keys: Record<string, string>, blockNumber: bigint) {
  await Promise.all(Object.entries(keys).map(async ([name, key]) => {
    const current = await client.readContract({ address: d.addressBook, abi: AddressBookAbi,
      functionName: "getModule", args: [keccak256(stringToHex(key))], blockNumber });
    if (current.toLowerCase() !== String(d[name as keyof Deployment]).toLowerCase()) throw Error("Wrong module");
  }));
}
