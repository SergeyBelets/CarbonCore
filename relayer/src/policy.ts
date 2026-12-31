// Configuration checked once on start. A policy never carries a private key.
import { readFileSync } from "node:fs";
import { isAddress, isHash, zeroHash, type Address, type Hex } from "viem";
import { config } from "../../config/config.js";
import type { Deployment } from "../../config/config.d.ts";
import { Treasury, loadLimits } from "./budget.ts";
import { RpcQueue } from "./rpc.ts";

export type Controls = {
  treasury: Treasury;
  epoch: bigint;
  evidenceHash: Hex;
  groupLimit: number;
  monitorMs: number;
  rpc: RpcQueue;
};

export function openControls(file: string, database: string, d: Deployment, signer?: Address): Controls {
  const x = JSON.parse(readFileSync(file, "utf8"));
  const positive = (v: number, min: number, max: number) => Number.isSafeInteger(v) && v >= min && v <= max;
  if (!isAddress(x.signer) || (signer && x.signer.toLowerCase() !== signer.toLowerCase()) ||
      x.chainId !== d.chainId || !isAddress(x.book) || x.book.toLowerCase() !== d.addressBook.toLowerCase() ||
      !isHash(x.evidenceHash) || x.evidenceHash.toLowerCase() === zeroHash ||
      !positive(x.epoch, 1, Number.MAX_SAFE_INTEGER) || !positive(x.monitorMs, 1000, 60000) ||
      !positive(x.groupLimit, 1, config.relayer.capacity - 1) || !positive(x.rpcSeats, 1, 128) ||
      !positive(x.rpcPerSecond, 1, 100000) || !Array.isArray(x.weights)) throw Error("Invalid relay policy or deployment");
  const limits = loadLimits(x);
  const rpc = new RpcQueue(x.rpcSeats, config.relayer.capacity * 2, config.relayer.queueWaitMs, x.weights, x.rpcPerSecond);
  const treasury = new Treasury(database, d.chainId + ":" + x.signer.toLowerCase(), limits);
  return { treasury, rpc, groupLimit: x.groupLimit, monitorMs: x.monitorMs, epoch: BigInt(x.epoch),
    evidenceHash: x.evidenceHash.toLowerCase() as Hex };
}
