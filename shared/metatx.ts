// EIP-712 definition of the OpenZeppelin ERC2771Forwarder request, shared by the relayer and the frontend.

import { encodeAbiParameters, getAbiItem, keccak256, type Address, type Hex, type PublicClient, zeroHash } from "viem";
import { AddressBookAbi, RoleRegistryAbi, SponsorshipPolicyAbi } from "../abi/index.ts";

export const forwardRequestTypes = {
  ForwardRequest: [
    { name: "from", type: "address" },
    { name: "to", type: "address" },
    { name: "value", type: "uint256" },
    { name: "gas", type: "uint256" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint48" },
    { name: "data", type: "bytes" },
  ],
} as const;

export function forwarderDomain(name: string, chainId: number, forwarder: Address) {
  return { name, version: "1", chainId, verifyingContract: forwarder } as const;
}

/// Request as sent to the relayer (JSON: integers are decimal strings).
export interface RelayRequestBody {
  request: {
    from: Address;
    to: Address;
    value: string;
    gas: string;
    deadline: string;
    data: Hex;
    signature: Hex;
  };
  /// ParticipantNFT profile the sponsored call is counted against; must be owned by `from`.
  tokenId: string;
}

export interface RelayResponseBody {
  requestId: Hex;
  /// Compatibility alias. Usage and execution now share the same transaction.
  usageTxHash: Hex;
  txHash: Hex;
}

export interface RelayErrorBody {
  error: string;
  message: string;
  quota?: QuotaStatus;
  reason?: "NETWORK" | "STALE_HEAD" | "POLICY" | "FUNDS" | "CAPACITY" | "RPC" | "FEE" | "BUDGET" | "UNCERTAIN" | "CONFLICT" | "NEW_LEDGER" | "RELEASE";
  requestId?: Hex;
  txHash?: Hex;
}

export interface QuotaStatus {
  reason: "DAILY_LIMIT" | "DISABLED" | "ROLE_REQUIRED" | "UNAVAILABLE" | "AVAILABLE";
  used?: number;
  limit?: number;
  /** Epoch seconds, only when the UTC counter is the reason for refusal. */
  resetAt?: number;
}

/** Consistent snapshot for a sponsored request. Never predict a reset for a disabled rule or a missing role. */
export async function quotaFor(
  client: Pick<PublicClient, "readContract" | "getBlock">,
  deployment: { sponsorshipPolicy: Address; roleRegistry: Address },
  target: Address, selector: Hex, profile: bigint,
): Promise<QuotaStatus> {
  const block = await client.getBlock();
  const policy = { address: deployment.sponsorshipPolicy, abi: SponsorshipPolicyAbi, blockNumber: block.number } as const;
  const rule = await client.readContract({ ...policy, functionName: "getRule", args: [target, selector] });
  if (!rule.enabled) return { reason: "DISABLED" };
  if (rule.role !== zeroHash && !(await client.readContract({
    address: deployment.roleRegistry, abi: RoleRegistryAbi, functionName: "hasRole",
    args: [profile, rule.role], blockNumber: block.number,
  }))) return { reason: "ROLE_REQUIRED" };
  const used = await client.readContract({ ...policy, functionName: "usageToday", args: [target, selector, profile] });
  const limit = rule.dailyLimit;
  if (used < limit) return { reason: "AVAILABLE", used, limit };
  return { reason: "DAILY_LIMIT", used, limit, resetAt: Number((block.timestamp / 86400n + 1n) * 86400n) };
}

/** Works after a restart without retaining the signature or the request body. */
export function sponsoredRequestId(body: RelayRequestBody): Hex {
  const r = body.request;
  const inputs = getAbiItem({ abi: SponsorshipPolicyAbi, name: "executeSponsored" }).inputs;
  return keccak256(encodeAbiParameters(inputs, [
    BigInt(body.tokenId),
    { ...r, value: BigInt(r.value), gas: BigInt(r.gas), deadline: Number(r.deadline) },
  ]));
}

/** Read one canonical block. A missing result remains indeterminate. Never re-send here. */
export async function confirmedResult(
  client: Pick<PublicClient, "readContract" | "getLogs">, policy: Address, requestId: Hex,
): Promise<RelayResponseBody | null> {
  const at = await client.readContract({
    address: policy, abi: SponsorshipPolicyAbi, functionName: "sponsoredBlock", args: [requestId],
  });
  if (at === 0n) return null;
  const logs = await client.getLogs({
    address: policy, event: getAbiItem({ abi: SponsorshipPolicyAbi, name: "Sponsored" }),
    args: { requestId }, fromBlock: at, toBlock: at, strict: true,
  });
  if (logs.length !== 1 || logs[0]!.removed || !logs[0]!.transactionHash) return null;
  const txHash = logs[0]!.transactionHash;
  return { requestId, txHash, usageTxHash: txHash };
}

/** A single business operation may have several request identifiers or no relayer at all. */
export async function confirmedOperation(
  client: Pick<PublicClient, "readContract" | "getLogs">, book: Address, key: Hex,
): Promise<{ key: Hex; txHash: Hex } | null> {
  const grant = await client.readContract({ address: book, abi: AddressBookAbi, functionName: "operation", args: [key] });
  const at = grant.completedBlock;
  if (at === 0n) return null;
  const logs = await client.getLogs({
    address: book, event: getAbiItem({ abi: AddressBookAbi, name: "OperationConsumed" }),
    args: { key }, fromBlock: at, toBlock: at, strict: true,
  });
  const log = logs[0];
  if (logs.length !== 1 || !log || log.removed || !log.transactionHash || log.blockNumber !== at ||
      log.args.signer.toLowerCase() !== grant.signer.toLowerCase() || log.args.profile !== grant.profile ||
      log.args.target.toLowerCase() !== grant.target.toLowerCase() || log.args.key.toLowerCase() !== key.toLowerCase()) return null;
  return { key, txHash: log.transactionHash };
}
