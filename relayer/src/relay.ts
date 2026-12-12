// Core relay logic: validates a signed ERC-2771 forward request against the on-chain
// SponsorshipPolicy, records the usage and submits the request through the forwarder.

import {
  BaseError,
  ContractFunctionRevertedError,
  concatHex,
  decodeErrorResult,
  isAddress,
  isHex,
  size,
  sliceHex,
  type Abi,
  type Account,
  type Address,
  type Chain,
  type Hex,
  type PublicClient,
  type Transport,
  type WalletClient,
} from "viem";
import {
  ERC2771ForwarderAbi,
  InvoiceManagerAbi,
  IssuanceManagerAbi,
  OTCMarketAbi,
  ParticipantNFTAbi,
  ReferenceRegistryAbi,
  RetirementRegistryAbi,
  RoleRegistryAbi,
  SponsorshipPolicyAbi,
  StandardsRegistryAbi,
  TerritoryRegistryAbi,
  VintageRegistryAbi,
  VintageTokenAbi,
} from "../../abi/index.ts";
import type { Deployment } from "../../config/config.d.ts";
import type { RelayRequestBody, RelayResponseBody } from "../../shared/metatx.ts";

/// Every custom error a forwarded call can revert with, for readable error messages.
const errorAbi = [
  ...ERC2771ForwarderAbi,
  ...InvoiceManagerAbi,
  ...IssuanceManagerAbi,
  ...OTCMarketAbi,
  ...ParticipantNFTAbi,
  ...ReferenceRegistryAbi,
  ...RetirementRegistryAbi,
  ...RoleRegistryAbi,
  ...SponsorshipPolicyAbi,
  ...StandardsRegistryAbi,
  ...TerritoryRegistryAbi,
  ...VintageRegistryAbi,
  ...VintageTokenAbi,
].filter((item) => item.type === "error") as Abi;

export class RelayError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export interface RelayLimits {
  minDeadlineSeconds: number;
  maxCallGas: number;
}

export interface RelayContext {
  publicClient: PublicClient<Transport, Chain>;
  walletClient: WalletClient<Transport, Chain, Account>;
  deployment: Deployment;
  limits: RelayLimits;
}

interface ParsedRequest {
  from: Address;
  to: Address;
  value: bigint;
  gas: bigint;
  deadline: number;
  data: Hex;
  signature: Hex;
  tokenId: bigint;
  selector: Hex;
}

function bad(code: string, message: string): never {
  throw new RelayError(400, code, message);
}

function parseUint(value: unknown, field: string): bigint {
  if (typeof value !== "string" || !/^(0|[1-9][0-9]*)$/.test(value)) bad("INVALID_FIELD", `${field} must be a decimal string`);
  return BigInt(value);
}

export function parseBody(body: unknown, limits: RelayLimits, nowSeconds: number): ParsedRequest {
  if (typeof body !== "object" || body === null) bad("INVALID_BODY", "Body must be a JSON object");
  const { request, tokenId } = body as Partial<RelayRequestBody>;
  if (typeof request !== "object" || request === null) bad("INVALID_BODY", "request is required");

  const { from, to, data, signature } = request;
  if (typeof from !== "string" || !isAddress(from)) bad("INVALID_FIELD", "request.from must be an address");
  if (typeof to !== "string" || !isAddress(to)) bad("INVALID_FIELD", "request.to must be an address");
  if (typeof data !== "string" || !isHex(data, { strict: true }) || size(data) < 4) {
    bad("INVALID_FIELD", "request.data must be hex calldata with a function selector");
  }
  if (typeof signature !== "string" || !isHex(signature, { strict: true }) || size(signature) !== 65) {
    bad("INVALID_FIELD", "request.signature must be a 65-byte hex signature");
  }

  const value = parseUint(request.value, "request.value");
  if (value !== 0n) bad("VALUE_NOT_SPONSORED", "The relayer does not forward ETH value");
  const gas = parseUint(request.gas, "request.gas");
  if (gas === 0n || gas > BigInt(limits.maxCallGas)) bad("GAS_OUT_OF_RANGE", `request.gas must be 1..${limits.maxCallGas}`);
  const deadline = parseUint(request.deadline, "request.deadline");
  if (deadline > 2n ** 48n - 1n) bad("INVALID_FIELD", "request.deadline does not fit uint48");
  if (deadline < BigInt(nowSeconds + limits.minDeadlineSeconds)) {
    bad("DEADLINE_TOO_SOON", `request.deadline must be at least ${limits.minDeadlineSeconds}s in the future`);
  }

  return {
    from,
    to,
    value,
    gas,
    deadline: Number(deadline),
    data,
    signature,
    tokenId: parseUint(tokenId, "tokenId"),
    selector: sliceHex(data, 0, 4),
  };
}

/// Turns a revert into a RelayError carrying the decoded custom error name.
function revertToRelayError(error: unknown, stage: string): RelayError {
  if (error instanceof BaseError) {
    const reverted = error.walk((e) => e instanceof ContractFunctionRevertedError);
    if (reverted instanceof ContractFunctionRevertedError && reverted.data?.errorName) {
      return new RelayError(422, "CALL_REVERTED", `${stage}: ${reverted.data.errorName}(${(reverted.data.args ?? []).join(", ")})`);
    }
    const raw = error.walk((e) => typeof (e as { data?: unknown }).data === "string") as { data?: Hex } | null;
    if (raw?.data && isHex(raw.data) && size(raw.data) >= 4) {
      try {
        const decoded = decodeErrorResult({ abi: errorAbi, data: raw.data });
        return new RelayError(422, "CALL_REVERTED", `${stage}: ${decoded.errorName}(${(decoded.args ?? []).join(", ")})`);
      } catch {
        return new RelayError(422, "CALL_REVERTED", `${stage}: unknown revert ${raw.data}`);
      }
    }
    return new RelayError(502, "CHAIN_ERROR", `${stage}: ${error.shortMessage}`);
  }
  return new RelayError(502, "CHAIN_ERROR", `${stage}: ${String(error)}`);
}

/// Serialises submissions so nonces and sponsorship counters never race.
let queue: Promise<unknown> = Promise.resolve();
function exclusive<T>(task: () => Promise<T>): Promise<T> {
  const run = queue.then(task, task);
  queue = run.catch(() => undefined);
  return run;
}

export async function relay(ctx: RelayContext, body: unknown): Promise<RelayResponseBody> {
  const { publicClient, walletClient, deployment, limits } = ctx;
  const block = await publicClient.getBlock();
  const req = parseBody(body, limits, Number(block.timestamp));

  const owner = await publicClient
    .readContract({ address: deployment.participantNft, abi: ParticipantNFTAbi, functionName: "ownerOf", args: [req.tokenId] })
    .catch((e: unknown) => {
      throw revertToRelayError(e, "profile");
    });
  if (owner.toLowerCase() !== req.from.toLowerCase()) {
    throw new RelayError(403, "PROFILE_NOT_OWNED", `Profile ${req.tokenId} is not owned by ${req.from}`);
  }

  const forwardRequest = {
    from: req.from,
    to: req.to,
    value: req.value,
    gas: req.gas,
    deadline: req.deadline,
    data: req.data,
    signature: req.signature,
  } as const;

  const valid = await publicClient.readContract({
    address: deployment.forwarder,
    abi: ERC2771ForwarderAbi,
    functionName: "verify",
    args: [forwardRequest],
  });
  if (!valid) throw new RelayError(401, "INVALID_REQUEST", "Forwarder rejected the request (signature, nonce, deadline or target)");

  return exclusive(async () => {
    const sponsored = await publicClient.readContract({
      address: deployment.sponsorshipPolicy,
      abi: SponsorshipPolicyAbi,
      functionName: "isSponsored",
      args: [req.to, req.selector, req.tokenId],
    });
    if (!sponsored) {
      throw new RelayError(403, "NOT_SPONSORED", `Call ${req.selector} on ${req.to} is not sponsored for profile ${req.tokenId} today`);
    }

    // The forwarder does not bubble the inner revert, so the call itself is simulated as the forwarder would make it.
    await publicClient
      .call({ account: deployment.forwarder, to: req.to, data: concatHex([req.data, req.from]), gas: req.gas })
      .catch((e: unknown) => {
        throw revertToRelayError(e, "simulation");
      });

    const usageTxHash = await walletClient
      .writeContract({
        address: deployment.sponsorshipPolicy,
        abi: SponsorshipPolicyAbi,
        functionName: "recordUsage",
        args: [req.to, req.selector, req.tokenId],
      })
      .catch((e: unknown) => {
        throw revertToRelayError(e, "recordUsage");
      });
    const usageReceipt = await publicClient.waitForTransactionReceipt({ hash: usageTxHash });
    if (usageReceipt.status !== "success") throw new RelayError(502, "USAGE_FAILED", `recordUsage reverted in ${usageTxHash}`);

    const txHash = await walletClient
      .writeContract({
        address: deployment.forwarder,
        abi: ERC2771ForwarderAbi,
        functionName: "execute",
        args: [forwardRequest],
        value: 0n,
      })
      .catch((e: unknown) => {
        throw revertToRelayError(e, "execute");
      });
    const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
    if (receipt.status !== "success") throw new RelayError(502, "EXECUTE_FAILED", `execute reverted in ${txHash}`);

    return { usageTxHash, txHash };
  });
}

/// Startup checks: correct chain and the relayer account is on the Admin allowlist.
export async function assertReady(ctx: RelayContext, expectedChainId: number): Promise<void> {
  const chainId = await ctx.publicClient.getChainId();
  if (chainId !== expectedChainId) throw new Error(`RPC chainId ${chainId} does not match configured ${expectedChainId}`);
  const allowed = await ctx.publicClient.readContract({
    address: ctx.deployment.sponsorshipPolicy,
    abi: SponsorshipPolicyAbi,
    functionName: "isRelayer",
    args: [ctx.walletClient.account.address],
  });
  if (!allowed) throw new Error(`Relayer ${ctx.walletClient.account.address} is not allowed in SponsorshipPolicy`);
}
