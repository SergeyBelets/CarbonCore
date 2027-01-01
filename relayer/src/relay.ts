// Core relay logic: validates a signed ERC-2771 forward request against the on-chain
// SponsorshipPolicy and submits usage and execution in one transaction.

import {
  BaseError,
  ContractFunctionRevertedError,
  concatHex,
  encodeFunctionData,
  TransactionReceiptNotFoundError,
  type TransactionReceipt,
  keccak256,
  stringToHex,
  zeroHash,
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
  AddressBookAbi,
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
import { config } from "../../config/config.js";
import { quotaFor, sponsoredRequestId, type RelayRequestBody, type RelayResponseBody, type RelayErrorBody } from "../../shared/metatx.ts";
import { verifyModules } from "../../shared/release.ts";
import { Admission, Busy } from "./admission.ts";
import { BudgetError, type Reservation, type Snapshot } from "./budget.ts";
import type { Controls } from "./policy.ts";
import { inLane } from "./rpc.ts";

/// Every custom error a forwarded call can revert with, for readable error messages.
const errorAbi = [
  ...AddressBookAbi,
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

  readonly details: Partial<Pick<RelayErrorBody, "quota" | "requestId" | "txHash" | "reason">>;

  constructor(status: number, code: string, message: string, details: RelayError["details"] = {}) {
    super(message);
    this.status = status;
    this.code = code;
    this.details = details;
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
  controls?: Controls; // always set by main. Only the local compatibility fixture may omit it.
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
  if (typeof value !== "string" || value.length > 78 || !/^(0|[1-9][0-9]*)$/.test(value)) bad("INVALID_FIELD", `${field} must be a decimal string`);
  const n = BigInt(value);
  if (n >= 2n ** 256n) bad("INVALID_FIELD", "Integer outside uint256 range");
  return n;
}

export function parseBody(body: unknown, limits: RelayLimits, nowSeconds: number): ParsedRequest {
  if (typeof body !== "object" || body === null) bad("INVALID_BODY", "Body must be a JSON object");
  const { request, tokenId } = body as Partial<RelayRequestBody>;
  if (typeof request !== "object" || request === null) bad("INVALID_BODY", "request is required");

  const { from, to, data, signature } = request;
  if (typeof from !== "string" || !isAddress(from)) bad("INVALID_FIELD", "request.from must be an address");
  if (typeof to !== "string" || !isAddress(to)) bad("INVALID_FIELD", "request.to must be an address");
  if (typeof data !== "string" || !isHex(data, { strict: true }) || data.length % 2 !== 0 || size(data) < 4) {
    bad("INVALID_FIELD", "request.data must be hex calldata with a function selector");
  }
  if (typeof signature !== "string" || !isHex(signature, { strict: true }) || signature.length !== 132) {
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
        return new RelayError(422, "CALL_REVERTED", `${stage}: unknown revert`);
      }
    }
    return new RelayError(502, "CHAIN_ERROR", `${stage}: ${error.shortMessage}`);
  }
  return new RelayError(502, "CHAIN_ERROR", `${stage}: RPC unavailable`);
}

// One instance per signing account and chain. Different profiles wait only for
// nonce assignment and broadcast, never for another profile's receipt.
const lanes = new Map<string, Admission>();
function admission(ctx: RelayContext): Admission {
  const key = ctx.publicClient.chain.id + ":" + ctx.walletClient.account.address.toLowerCase();
  let lane = lanes.get(key);
  if (!lane) {
    lane = new Admission(config.relayer.capacity, config.relayer.queueWaitMs);
    lanes.set(key, lane);
  }
  return lane;
}

export async function relay(ctx: RelayContext, body: unknown): Promise<RelayResponseBody> {
  const { publicClient, walletClient, deployment: d, limits } = ctx;
  const lane = admission(ctx);
  // Reject malformed input before any RPC. The actual deadline is checked against chain time.
  const req = parseBody(body, limits, 0);
  const { tokenId, selector, ...forward } = req;
  const requestId = sponsoredRequestId(body as RelayRequestBody);
  try {
    const group = await lane.verify(async () => {
      const block = await publicClient.getBlock();
      if (req.deadline < Number(block.timestamp) + limits.minDeadlineSeconds) {
        bad("DEADLINE_TOO_SOON", "Request is too close to expiry");
      }
      const owner = await publicClient.readContract({
        address: d.participantNft, abi: ParticipantNFTAbi, functionName: "ownerOf", args: [tokenId], blockNumber: block.number,
      }).catch((e: unknown) => { throw revertToRelayError(e, "profile"); });
      if (owner.toLowerCase() !== req.from.toLowerCase()) {
        throw new RelayError(403, "PROFILE_NOT_OWNED", "Profile is not owned by the signer");
      }
      const valid = await publicClient.readContract({
        address: d.forwarder, abi: ERC2771ForwarderAbi, functionName: "verify", args: [forward], blockNumber: block.number,
      });
      if (!valid) throw new RelayError(401, "INVALID_REQUEST", "Forwarder rejected the request", { requestId });
      if (!ctx.controls) return undefined;
      // Use the registry after proof of profile ownership. Unattested profiles share the zero bucket.
      return publicClient.readContract({ address: d.retirementRegistry, abi: RetirementRegistryAbi,
        functionName: "organisationOf", args: [tokenId], blockNumber: block.number });
    });

    return await lane.admit(req.from, tokenId, async () => {
      const quota = await quotaFor(publicClient, d, req.to, selector, tokenId);
      if (quota.reason !== "AVAILABLE") {
        throw new RelayError(403, "NOT_SPONSORED", "Call is not currently sponsored", { quota });
      }
      // Decode target errors for the caller. The outer simulation also tests the policy and forwarder together.
      await publicClient.call({
        account: d.forwarder, to: req.to, data: concatHex([req.data, req.from]), gas: req.gas,
      }).catch((e: unknown) => { throw revertToRelayError(e, "simulation"); });
      const action = {
        address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi, functionName: "executeSponsored",
        args: [tokenId, forward],
      } as const;
      await checkHealth(ctx);
      await publicClient.simulateContract({ ...action, account: walletClient.account })
        .catch((e: unknown) => { throw revertToRelayError(e, "sponsorship"); });

      const txHash = await lane.submit(() => inLane("finish", async () => {
        if (ctx.controls) {
          const account = walletClient.account;
          if (!account.signTransaction || account.type !== "local") throw new BudgetError("UNCERTAIN");
          const nonce = await publicClient.getTransactionCount({ address: account.address, blockTag: "pending" });
          const snapshot = await inspect(ctx, publicClient.chain.id);
          if (req.deadline < Number(snapshot.timestamp) + limits.minDeadlineSeconds) bad("DEADLINE_TOO_SOON", "Request expired in queue");
          const treasury = ctx.controls.treasury;
          treasury.check(snapshot);
          const priority = snapshot.gasPrice < 1500000000n ? snapshot.gasPrice : 1500000000n;
          // Local signing does not publish. Reservation is durable before the first network send.
          const raw = await account.signTransaction({
            chainId: publicClient.chain.id, to: action.address, value: 0n, type: "eip1559",
            data: encodeFunctionData(action), gas: snapshot.gas, nonce,
            maxFeePerGas: treasury.limits.priceCapWei, maxPriorityFeePerGas: priority,
          });
          const hash = keccak256(raw);
          treasury.check(snapshot, { id: requestId, hash, nonce });
          try {
            const accepted = await publicClient.sendRawTransaction({ serializedTransaction: raw });
            if (accepted.toLowerCase() !== hash) throw Error("Unexpected broadcast id");
            return hash;
          } catch {
            try { treasury.freeze("UNCERTAIN"); } catch { /* the reservation is already durable */ }
            throw new RelayError(503, "OUTCOME_UNKNOWN", "Check the result before retrying", { requestId, txHash: hash });
          }
        }
        try { return await walletClient.writeContract(action); }
        catch { throw new RelayError(503, "OUTCOME_UNKNOWN", "Check the result before retrying", { requestId }); }
      }), group);
      const poll = publicClient.chain.id === 31337 ? config.relayer.receiptLocal : config.relayer.receiptNetwork;
      await new Promise(resolve => setTimeout(resolve, poll.firstMs));
      const receipt = await inLane("finish", () => publicClient.waitForTransactionReceipt({
        hash: txHash, timeout: config.relayer.receiptWaitMs - poll.firstMs, pollingInterval: poll.intervalMs,
      })).catch(() => {
        throw new RelayError(503, "OUTCOME_UNKNOWN", "Awaiting receipt", { requestId, txHash });
      });
      if (ctx.controls) {
        if (receipt.transactionHash.toLowerCase() !== txHash) {
          try { ctx.controls.treasury.freeze("UNCERTAIN"); } catch { /* report the original tx id */ }
          throw new RelayError(503, "OUTCOME_UNKNOWN", "Different transaction confirmed", { requestId, txHash });
        }
        // The background worker retries settlement if the receipt is not yet final.
        await inLane("finish", () => accountFor(ctx, txHash, receipt)).catch(() => {});
      }
      if (receipt.status !== "success") {
        throw new RelayError(422, "EXECUTE_FAILED", "Sponsored transaction reverted", { requestId, txHash });
      }
      // A replacement may be a cancellation. A successful receipt alone does not identify this action.
      const idLogs = receipt.logs.filter((log) => log.address.toLowerCase() === d.sponsorshipPolicy.toLowerCase()
        && log.topics[0] === sponsoredEvent && log.topics[1] === requestId);
      if (idLogs.length !== 1) throw new RelayError(503, "OUTCOME_UNKNOWN", "Receipt does not confirm request", { requestId, txHash });
      return { requestId, usageTxHash: receipt.transactionHash, txHash: receipt.transactionHash };
    }, group, ctx.controls?.groupLimit);
  } catch (error) {
    if (error instanceof BudgetError) {
      if (error.reason === "CONFLICT") throw new RelayError(503, "OUTCOME_UNKNOWN", "Reservation already exists", { requestId });
      throw new RelayError(503, "NOT_READY", "Sponsorship paused", { reason: error.reason });
    }
    if (error instanceof Busy) throw new RelayError(429, "BUSY", error.message);
    if (error instanceof RelayError) throw error;
    throw new RelayError(503, "RPC_UNAVAILABLE", "Cannot verify the request right now");
  }
}

const sponsoredEvent = keccak256(stringToHex("Sponsored(bytes32,uint256,address)"));
const policyKey = keccak256(stringToHex(config.moduleKeys.sponsorshipPolicy));

class Unavailable extends Error {
  readonly reason: "NETWORK" | "STALE_HEAD" | "POLICY" | "FUNDS" | "CAPACITY" | "RELEASE";
  constructor(reason: Unavailable["reason"], message: string) {
    super(message);
    this.reason = reason;
  }
}

const validated = new WeakMap<Controls, string>();
/** Check fresh chain state, the current policy and funds for one maximum configured call. */
async function inspect(ctx: RelayContext, expectedChainId: number): Promise<Snapshot> {
  const { publicClient: client, deployment: d } = ctx;
  const account = ctx.walletClient.account.address;
  const chainId = await client.getChainId();
  if (chainId !== expectedChainId) throw new Unavailable("NETWORK", `RPC chainId ${chainId} does not match configured ${expectedChainId}`);
  const block = await client.getBlock();
  const drift = Math.floor(Date.now() / 1000) - Number(block.timestamp);
  if (Math.abs(drift) > config.relayer.maxBlockAgeSeconds) throw new Unavailable("STALE_HEAD", "RPC head is stale or clock is incorrect");
  const blockNumber = block.number;
  const policy = { address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi, blockNumber } as const;
  const [allowed, active, forwarder, balance, price] = await Promise.all([
    client.readContract({ ...policy, functionName: "isRelayer", args: [account] }),
    client.readContract({ address: d.addressBook, abi: AddressBookAbi, functionName: "getModule", args: [policyKey], blockNumber }),
    client.readContract({ ...policy, functionName: "trustedForwarder" }),
    client.getBalance({ address: account, blockTag: "pending" }),
    client.getGasPrice(),
    client.readContract({ ...policy, functionName: "sponsoredBlock", args: [zeroHash] }), // fail closed on legacy policies
  ]);
  if (!allowed) throw new Unavailable("POLICY", `Relayer ${account} is not allowed in SponsorshipPolicy`);
  if (active.toLowerCase() !== d.sponsorshipPolicy.toLowerCase() || forwarder.toLowerCase() !== d.forwarder.toLowerCase()) {
    throw new Unavailable("POLICY", "Sponsorship policy or forwarder does not match the deployment");
  }
  const gas = BigInt(ctx.limits.maxCallGas + config.relayer.gasReserve);
  if (!ctx.controls) {
    if (chainId !== 31337 || await client.readContract({
      address: d.addressBook, abi: AddressBookAbi, functionName: "controlled", blockNumber,
    }) !== false) throw new Unavailable("RELEASE", "An approved relay policy is required");
    if (balance === 0n || balance < gas * price) throw new Unavailable("FUNDS", "Relayer funding below the required gas reserve");
    return { gas, timestamp: block.timestamp, height: blockNumber, balance, pending: balance, gasPrice: price };
  }
  const book = { address: d.addressBook, abi: AddressBookAbi, blockNumber } as const;
  const [controlled, open, epoch, admission, confirmed] = await Promise.all([
    client.readContract({ ...book, functionName: "controlled" }),
    client.readContract({ ...book, functionName: "writesOpen" }),
    client.readContract({ ...book, functionName: "epoch" }),
    client.readContract({ ...book, functionName: "admission" }),
    client.getBalance({ address: account, blockNumber }),
  ]);
  if (!controlled || !open || epoch !== ctx.controls.epoch || admission.evidenceHash !== ctx.controls.evidenceHash ||
      chainId !== d.chainId) throw new Unavailable("RELEASE", "Deployment is locked or unapproved");
  const fingerprint = JSON.stringify([chainId, d, String(epoch), admission.evidenceHash]);
  if (validated.get(ctx.controls) !== fingerprint) {
    await verifyModules(client, d, config.moduleKeys, blockNumber);
    if ((await client.getBlock({ blockNumber })).hash !== block.hash) throw new Unavailable("RELEASE", "Checkpoint changed");
    validated.set(ctx.controls, fingerprint);
  }
  return { gas, timestamp: block.timestamp, height: blockNumber, balance: confirmed, pending: balance, gasPrice: price };
}

export async function assertReady(ctx: RelayContext, expectedChainId: number): Promise<void> {
  const snapshot = await inspect(ctx, expectedChainId);
  ctx.controls?.treasury.check(snapshot);
}

// Probes include free slots. A request that already holds its own slot must still be able to finish.
export async function checkHealth(ctx: RelayContext, includeCapacity = false): Promise<void> {
  try {
    if (includeCapacity && !admission(ctx).hasCapacity) throw new Unavailable("CAPACITY", "Queue at capacity");
    await assertReady(ctx, ctx.publicClient.chain.id);
  } catch (error) {
    const reason = error instanceof Unavailable || error instanceof BudgetError ? error.reason : "RPC";
    throw new RelayError(503, "NOT_READY", "Relayer unavailable", { reason });
  }
}

async function accountFor(ctx: RelayContext, hash: Hex, receipt: TransactionReceipt) {
  const { treasury } = ctx.controls!;
  const client = ctx.publicClient;
  if (receipt.transactionHash.toLowerCase() !== hash || receipt.from.toLowerCase() !== ctx.walletClient.account.address.toLowerCase() ||
      receipt.to?.toLowerCase() !== ctx.deployment.sponsorshipPolicy.toLowerCase()) {
    throw Error("Receipt does not match");
  }
  const h = receipt.blockNumber;
  const [block, tip] = await Promise.all([
    client.getBlock({ blockNumber: h }),
    client.getBlockNumber({ cacheTime: 0 }),
  ]);
  if (block.hash !== receipt.blockHash || h > tip) throw Error("Non-canonical receipt");
  if (tip + 1n - h < BigInt(treasury.limits.confirmations)) return;
  treasury.settle(hash, h, block.timestamp, receipt.gasUsed * receipt.effectiveGasPrice);
}

async function reconcile(ctx: RelayContext, job: Reservation) {
  try {
    const receipt = await ctx.publicClient.getTransactionReceipt({ hash: job.hash });
    await accountFor(ctx, job.hash, receipt);
  } catch (e) {
    if (!(e instanceof TransactionReceiptNotFoundError)) throw e;
    // A replacement or a lost broadcast is an incident. Time alone never clears a hold.
    const next = await ctx.publicClient.getTransactionCount({ address: ctx.walletClient.account.address, blockTag: "pending" });
    if (next <= job.nonce || (await ctx.publicClient.getTransactionCount({ address: ctx.walletClient.account.address })) > job.nonce) {
      ctx.controls!.treasury.freeze("UNCERTAIN");
    }
  }
}

/** Probes cannot build up the two recovery observations. Only this worker can. */
export async function monitor(ctx: RelayContext) {
  const { treasury } = ctx.controls!;
  return inLane("sync", async () => {
    try {
      for (const job of treasury.outstanding()) await reconcile(ctx, job);
      const snapshot = await inspect(ctx, ctx.publicClient.chain.id);
      if (treasury.status().state.pause === "UNCERTAIN" && treasury.outstanding().length) return;
      treasury.check(snapshot, undefined, true);
    } catch (err) {
      // Keep a release, network, clock or permission problem distinct from a transport failure.
      if (!(err instanceof BudgetError)) treasury.freeze(err instanceof Unavailable ? err.reason : "RPC");
    }
  });
}
