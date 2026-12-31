// Transaction pipeline: simulate → decode custom errors → sign (direct or sponsored) → wait for receipt.
// No gas fallbacks: gas comes from the wallet / node estimate, and every failure is shown.

import { getAccount, sendTransaction } from "@wagmi/core";
import { concatHex, isHash, sliceHex, toHex, encodeFunctionData, formatEther, keccak256, type Abi, type Address, type Hex, type TransactionReceipt } from "viem";
import { t } from "../i18n/i18n.ts";
import { config, network } from "../env.ts";
import { isSponsored, sendSponsored, confirmsRequest, confirmsOperation, recoverOperation, explanation, recoverHash, RelayRejected } from "../metatx/relayer.ts";
import { getState } from "../state/store.ts";
import { isRightChain, wagmiConfig } from "../wallet/wallet.ts";
import { contracts, errorAbi, publicClient, type ContractName } from "./contracts.ts";
import { checkWriteDeployment } from "../data/current.ts";
import { waitForIndexedBlock } from "../data/indexer.ts";

export interface Call {
  address: Address;
  abi: Abi;
  functionName: string;
  args: readonly unknown[];
  authorized?: { key: Hex; serial: bigint; profile: bigint; signer: Address };
}

export type Stage = "simulating" | "signing" | "pending" | "indexing" | "confirmed";

export interface TxResult {
  hash: Hex;
  receipt: TransactionReceipt;
  sponsored: boolean;
}

export function encode(call: Call): Hex {
  return encodeFunctionData({ abi: call.abi, functionName: call.functionName, args: call.args });
}

/// Who pays the gas for this call with the active profile.
export async function gasPayer(call: Call): Promise<"sponsored" | "user"> {
  return (await isSponsored(call.address, encode(call), getState().activeProfile)) ? "sponsored" : "user";
}

export type Trace = {
  key: string;
  sponsored: boolean;
  requestId?: Hex;
  operation?: Hex;
  hash?: Hex;
  confirmed?: bigint;
};

export interface Progress {
  stage: (stage: Stage) => void;
  payer: (text: string) => void;
  trace: (trace: Trace) => void;
}

// Only opaque IDs and hashes are retained. The server and chain provide the
// durable receipt. No signing material or request body is saved by the client.
const unsettled = new Map<string, Trace>();
const initiating = new Set<string>();

export class Pending extends Error {
  readonly trace: Trace;
  constructor(trace: Trace) {
    super(t(trace.confirmed !== undefined ? "tx.awaitIndex" : "tx.unknown"));
    this.trace = trace;
  }
}

class Reverted extends Error {}

/** A read-only recovery path. It cannot reach the wallet send/sign methods. */
export async function resume(trace: Trace, ui: Progress): Promise<TxResult> {
  try {
    ui.stage("pending");
    if (!trace.hash && trace.requestId) trace.hash = await recoverHash(trace.requestId).catch(() => undefined);
    if (!trace.hash && trace.operation) trace.hash = await recoverOperation(trace.operation);
    if (!trace.hash) throw new Pending(trace);
    ui.trace(trace);
    const receipt = await publicClient.waitForTransactionReceipt({
      pollingInterval: (network.chainId === 31337 ? config.relayer.receiptLocal : config.relayer.receiptNetwork).intervalMs,
      hash: trace.hash, confirmations: config.frontend.confirmations, timeout: config.relayer.receiptWaitMs,
    });
    if (receipt.status !== "success") {
      unsettled.delete(trace.key);
      throw new Reverted(t("tx.failed"));
    }
    if (trace.operation && !confirmsOperation(receipt, trace.operation)) throw new Pending(trace);
    if (trace.requestId && !confirmsRequest(receipt, trace.requestId)) throw new Pending(trace);
    if (receipt.transactionHash !== trace.hash) throw new Pending(trace);
    trace.confirmed = receipt.blockNumber;
    ui.stage("indexing");
    ui.trace(trace);
    await waitForIndexedBlock(receipt.blockNumber);
    unsettled.delete(trace.key);
    ui.stage("confirmed");
    return { hash: trace.hash, receipt, sponsored: trace.sponsored };
  } catch (error) {
    if (error instanceof Reverted) throw error;
    throw new Pending(trace);
  }
}

function moduleFor(call: Call) {
  return (Object.keys(contracts) as ContractName[]).find((name) =>
    config.moduleKeys[name] && contracts[name].address.toLowerCase() === call.address.toLowerCase());
}

function suffix(call: Call): Hex | undefined {
  const grant = call.authorized;
  return grant ? concatHex([grant.key, toHex(grant.serial, { size: 32 })]) : undefined;
}

/** Resolve the exact operation before an allowance, then recheck it before the actual send.
 * Only the opaque key is entered. The chain supplies the serial and validates the whole call.
 */
export async function authorize(call: Call, ui: Progress): Promise<Call> {
  const signer = getAccount(wagmiConfig).address;
  const profile = getState().activeProfile;
  if (!signer || !isRightChain()) throw new Error(t("error.wrongChain"));
  const { gate, block } = await checkWriteDeployment(moduleFor(call));
  const book = { ...contracts.addressBook, blockNumber: block.number };
  const raw = encode(call);
  if (!gate.controlled || !await publicClient.readContract({
    ...book, functionName: "operationRequired", args: [call.address, sliceHex(raw, 0, 4)],
  })) {
    if (call.authorized) throw new Error(t("tx.invalidGrant"));
    return call;
  }
  if (profile === null) throw new Error(t("tx.invalidGrant"));
  const input = call.authorized?.key ?? window.prompt(t("tx.grantInput", { digest: keccak256(raw) }))?.trim();
  if (!input || !isHash(input)) throw new Error(t("tx.invalidGrant"));
  const key = input.toLowerCase() as Hex;
  const record = await publicClient.readContract({ ...book, functionName: "operation", args: [key] });
  const trace = { key: "grant:" + key, operation: key, sponsored: false };
  ui.trace(trace);
  if (record.completedBlock !== 0n) throw new Pending(trace);
  if (record.epoch !== gate.epoch || record.validUntil < block.timestamp || record.signer.toLowerCase() !== signer.toLowerCase() ||
      record.target.toLowerCase() !== call.address.toLowerCase() || record.profile !== profile || record.dataHash !== keccak256(raw) ||
      (call.authorized && (call.authorized.serial !== record.serial || call.authorized.signer !== signer ||
        call.authorized.profile !== profile))) throw new Error(t("tx.invalidGrant"));
  const checked = { ...call, authorized: { key, serial: record.serial, signer, profile } };
  await publicClient.readContract({
    ...book, functionName: "checkSponsoredOperation",
    args: [call.address, signer, profile, concatHex([raw, suffix(checked)!])],
  }).catch(() => { throw new Error(t("tx.invalidGrant")); });
  if (!isRightChain() || signer !== getAccount(wagmiConfig).address || profile !== getState().activeProfile) {
    throw new Error(t("error.wrongChain"));
  }
  return checked;
}

export async function execute(call: Call, ui: Progress, forOperation?: Call): Promise<TxResult> {
  const account = getAccount(wagmiConfig).address;
  if (!account) throw new Error(t("error.noWallet"));
  const profile = getState().activeProfile;
  call = await authorize(call, ui);
  const extra = suffix(call);
  const data = extra ? concatHex([encode(call), extra]) : encode(call);
  const key = call.authorized ? "grant:" + call.authorized.key :
    [network.chainId, account, call.address, keccak256(data)].join(":").toLowerCase();
  const prior = unsettled.get(key);
  if (prior) return resume(prior, ui);
  if (initiating.has(key)) throw new Error(t("tx.unknown"));
  initiating.add(key);
  try {
    const currentAccount = () => {
      if (!isRightChain() || getAccount(wagmiConfig).address !== account || getState().activeProfile !== profile) {
        throw new Error(t("error.wrongChain"));
      }
    };
    currentAccount();
    const quoted = await gasPayer(call);
    ui.payer(t(quoted === "sponsored" ? "tx.gasSponsored" : "tx.gasUser"));
    ui.stage("simulating");
    await publicClient.simulateContract({
      account, dataSuffix: extra, address: call.address, abi: [...call.abi, ...errorAbi], functionName: call.functionName, args: call.args,
    });

    const current = await gasPayer(call);
    const changed = quoted !== current;
    const sponsored = current === "sponsored" && profile !== null;
    const warning = changed ? t("tx.payerChanged") + " " : "";
    const payer = t(sponsored ? "tx.gasSponsored" : "tx.gasUser");
    const selection = { network: network.name, id: network.chainId };
    ui.payer(warning + payer);
    if (!sponsored) {
      // Always ask before a paid send, even when the previous quote was also paid.
      const [gas, price, why] = await Promise.all([
        publicClient.estimateGas({ account, to: call.address, data }), publicClient.getGasPrice(),
        profile === null ? "" : explanation(call.address, data, profile),
      ]);
      const cost = t("tx.payQuestion", { ...selection, fee: formatEther(gas * price) });
      const question = [warning + payer, why, cost].filter(Boolean).join("\n");
      ui.payer(question);
      if (!window.confirm(question)) throw new Error(t("tx.cancelled"));
    } else if (changed && !window.confirm(warning + t("tx.swapQuestion", selection))) {
      throw new Error(t("tx.cancelled"));
    }

    if (call.authorized) await authorize(call, ui);
    if (forOperation) await authorize(forOperation, ui);
    currentAccount();
    ui.stage("signing");
    const trace: Trace = { key, sponsored, operation: call.authorized?.key };
    const remember = () => {
      unsettled.set(key, trace);
      ui.trace(trace);
    };
    try {
      trace.hash = sponsored && profile !== null
        ? await sendSponsored(call.address, data, profile, (id) => { trace.requestId = id; remember(); })
        : await sendTransaction(wagmiConfig, { account, chainId: network.chainId, to: call.address, data });
      remember();
    } catch (error) {
      if (error instanceof RelayRejected) {
        unsettled.delete(key);
        throw error;
      }
      if (!trace.requestId && !trace.operation) throw error;
      if (!trace.requestId && trace.operation) {
        const cause = error as { code?: number; cause?: { code?: number } };
        if (cause?.code === 4001 || cause?.cause?.code === 4001) throw error;
        remember();
      }
      // The response might have been lost. The only follow-up here is a read.
    }
    return await resume(trace, ui);
  } finally { initiating.delete(key); }
}
