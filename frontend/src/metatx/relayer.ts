// Sponsored calls: EIP-712 ForwardRequest signed in the wallet and submitted to the relayer.

import { getAccount, signTypedData } from "@wagmi/core";
import { concatHex, isHash, parseEventLogs, sliceHex, type Address, type Hex, type TransactionReceipt } from "viem";
import { forwardRequestTypes, forwarderDomain, sponsoredRequestId, quotaFor, type QuotaStatus, type RelayErrorBody, type RelayRequestBody, type RelayResponseBody } from "../../../shared/metatx.ts";
import { contracts, publicClient } from "../contracts/contracts.ts";
import { t } from "../i18n/i18n.ts";
import { config, deployment, network, relayerUrl } from "../env.ts";
import { gql } from "../data/indexer.ts";
import { wagmiConfig } from "../wallet/wallet.ts";

export async function isSponsored(target: Address, data: Hex, tokenId: bigint | null): Promise<boolean> {
  if (tokenId === null) return false;
  return publicClient.readContract({
    ...contracts.sponsorshipPolicy,
    functionName: "isSponsored",
    args: [target, sliceHex(data, 0, 4), tokenId],
  });
}

export function quotaMessage(quota?: QuotaStatus) {
  if (quota?.reason === "DAILY_LIMIT" && quota.resetAt !== undefined) {
    return t("tx.reset", {
      used: quota.used!, limit: quota.limit!,
      time: new Date(quota.resetAt * 1000).toISOString().slice(0, 19).replace("T", " "),
    });
  }
  if (quota?.reason === "ROLE_REQUIRED") return t("tx.role");
  if (quota?.reason === "DISABLED") return t("tx.disabled");
  return t("tx.noSponsor");
}

export async function explanation(target: Address, data: Hex, profile: bigint) {
  const state = await quotaFor(publicClient, deployment, target, sliceHex(data, 0, 4), profile);
  return state.reason === "AVAILABLE" ? "" : quotaMessage(state);
}

export class RelayRejected extends Error {
  readonly code: string;
  constructor(body: RelayErrorBody) {
    super(body.quota ? quotaMessage(body.quota) :
      body.error === "BUSY" ? t("tx.busy") : body.error === "NOT_READY" ? t("tx.noRelay") :
      t("tx.refused", { code: body.error }));
    this.code = body.error;
  }
}

export function confirmsRequest(receipt: TransactionReceipt, id: Hex) {
  const logs = receipt.logs.filter((log) => log.address.toLowerCase() === contracts.sponsorshipPolicy.address.toLowerCase());
  return parseEventLogs({ abi: contracts.sponsorshipPolicy.abi, logs, eventName: "Sponsored" })
    .filter((event) => !event.removed && event.args.requestId.toLowerCase() === id.toLowerCase()).length === 1;
}

export function confirmsOperation(receipt: TransactionReceipt, id: Hex) {
  const logs = receipt.logs.filter((log) => log.address.toLowerCase() === contracts.addressBook.address.toLowerCase());
  return parseEventLogs({ abi: contracts.addressBook.abi, logs, eventName: "OperationConsumed" })
    .filter((event) => !event.removed && event.args.key.toLowerCase() === id.toLowerCase()).length === 1;
}

export async function recoverOperation(id: Hex): Promise<Hex> {
  if (!isHash(id)) throw new Error(t("tx.unknown"));
  try {
    const res = await fetch(relayerUrl + "/operation/" + id, { cache: "no-store", signal: AbortSignal.timeout(6000) });
    if (res.status === 200) {
      const row = await res.json() as { key: Hex; txHash: Hex };
      if (isHash(row.txHash) && row.key.toLowerCase() === id.toLowerCase()) return row.txHash;
    }
  } catch { /* The index is an independent locator. Both paths still require the receipt event. */ }
  const data = await gql<{ completedOperation: { txHash: Hex } | null }>(
    '{ completedOperation(id: "' + id.toLowerCase() + '") { txHash } }');
  if (data.completedOperation && isHash(data.completedOperation.txHash)) return data.completedOperation.txHash;
  throw new Error(t("tx.unknown"));
}

function responseHash(value: RelayResponseBody, id: Hex): Hex {
  if (!isHash(value.txHash) || value.requestId?.toLowerCase() !== id.toLowerCase() || value.usageTxHash !== value.txHash) {
    throw new Error(t("tx.unknown"));
  }
  return value.txHash;
}

export async function recoverHash(id: Hex): Promise<Hex> {
  const res = await fetch(relayerUrl + "/result/" + id, { cache: "no-store", signal: AbortSignal.timeout(10_000) });
  if (res.status !== 200) throw new Error(t("tx.unknown"));
  return responseHash(await res.json() as RelayResponseBody, id);
}

export async function sendSponsored(target: Address, data: Hex, tokenId: bigint, onSigned: (id: Hex) => void): Promise<Hex> {
  const from = getAccount(wagmiConfig).address;
  if (!from) throw new Error(t("error.noWallet"));

  // Gas of the inner call exactly as the forwarder will make it (ERC-2771 appends the sender).
  const gas = await publicClient.estimateGas({ account: contracts.forwarder.address, to: target, data: concatHex([data, from]) });
  const nonce = await publicClient.readContract({ ...contracts.forwarder, functionName: "nonces", args: [from] });
  const block = await publicClient.getBlock();
  const deadline = Number(block.timestamp) + config.frontend.metaTxDeadlineSeconds;

  const signature = await signTypedData(wagmiConfig, {
    account: from,
    domain: forwarderDomain(config.contracts.forwarderName, network.chainId, contracts.forwarder.address),
    types: forwardRequestTypes,
    primaryType: "ForwardRequest",
    message: { from, to: target, value: 0n, gas, nonce, deadline, data },
  });

  const body: RelayRequestBody = {
    request: { from, to: target, value: "0", gas: gas.toString(), deadline: String(deadline), data, signature },
    tokenId: tokenId.toString(),
  };
  const id = sponsoredRequestId(body);
  onSigned(id);
  const res = await fetch(relayerUrl + "/relay", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    signal: AbortSignal.timeout(config.relayer.receiptWaitMs + 15_000),
  });
  const result = await res.json() as RelayResponseBody | RelayErrorBody;
  if (!res.ok) {
    const error = result as RelayErrorBody;
    // Explicit, pre-submission denials can be corrected. A lost or ambiguous
    // response must be reconciled via the original ID before any new signature.
    if (error.error === "EXECUTE_FAILED" && error.txHash && isHash(error.txHash)) return error.txHash;
    if (error.error !== "INVALID_REQUEST" && (res.status < 500 || error.error === "NOT_READY" || error.error === "RPC_UNAVAILABLE")) {
      throw new RelayRejected(error);
    }
    throw new Error(t("tx.unknown"));
  }
  return responseHash(result as RelayResponseBody, id);
}
