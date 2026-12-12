// End-to-end relayer tests on anvil with the real deployment. No mocks.

import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";
import type { AddressInfo } from "node:net";
import type { Server } from "node:http";
import {
  createPublicClient,
  createWalletClient,
  encodeFunctionData,
  http,
  keccak256,
  stringToHex,
  toFunctionSelector,
  type Account,
  type Address,
  type Hex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { ERC2771ForwarderAbi, ParticipantNFTAbi, RoleRegistryAbi, SponsorshipPolicyAbi } from "../../abi/index.ts";
import { config } from "../../config/config.js";
import { forwardRequestTypes, forwarderDomain, type RelayRequestBody } from "../../shared/metatx.ts";
import { RelayError, assertReady, relay, type RelayContext } from "../src/relay.ts";
import { createRelayServer } from "../src/server.ts";
import { keys, localChain, startNode, type Node } from "./anvil.ts";

const ORIGIN = "http://allowed.test";
const ZERO = "0x0000000000000000000000000000000000000000000000000000000000000000" as Hex;
const BUYER = keccak256(stringToHex(config.roles.buyer));

let node: Node;
let ctx: RelayContext;
let server: Server;
let baseUrl: string;
let userToken: bigint;
const user = privateKeyToAccount(keys.user);
const other = privateKeyToAccount(keys.other);

function clients(account: Account) {
  const chain = localChain(node.rpcUrl);
  return {
    publicClient: createPublicClient({ chain, transport: http(node.rpcUrl) }),
    walletClient: createWalletClient({ chain, transport: http(node.rpcUrl), account }),
  };
}

async function send(account: Account, address: Address, abi: readonly unknown[], functionName: string, args: unknown[]) {
  const { publicClient, walletClient } = clients(account);
  const hash = await walletClient.writeContract({ address, abi: abi as never, functionName: functionName as never, args: args as never });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  assert.equal(receipt.status, "success");
  return receipt;
}

async function now(): Promise<number> {
  return Number((await ctx.publicClient.getBlock()).timestamp);
}

async function signed(signer: Account, from: Address, to: Address, data: Hex, tokenId: bigint, overrides: Partial<RelayRequestBody["request"]> = {}): Promise<RelayRequestBody> {
  const d = node.deployment;
  const nonce = await ctx.publicClient.readContract({ address: d.forwarder, abi: ERC2771ForwarderAbi, functionName: "nonces", args: [from] });
  const deadline = (await now()) + 3600;
  const message = { from, to, value: 0n, gas: 300000n, nonce, deadline, data };
  const signature = await signer.signTypedData!({
    domain: forwarderDomain(config.contracts.forwarderName, config.networks.local.chainId, d.forwarder),
    types: forwardRequestTypes,
    primaryType: "ForwardRequest",
    message,
  });
  return {
    request: { from, to, value: "0", gas: "300000", deadline: String(deadline), data, signature, ...overrides },
    tokenId: tokenId.toString(),
  };
}

function updateProfileData(tokenId: bigint, uri: string): Hex {
  return encodeFunctionData({ abi: ParticipantNFTAbi, functionName: "updateProfile", args: [tokenId, ZERO, uri] });
}

async function rejects(body: unknown, status: number, code: string, messagePart?: string) {
  await assert.rejects(relay(ctx, body), (e: unknown) => {
    assert.ok(e instanceof RelayError, String(e));
    assert.equal(e.code, code, e.message);
    assert.equal(e.status, status);
    if (messagePart) assert.ok(e.message.includes(messagePart), e.message);
    return true;
  });
}

async function post(body: string, origin: string | null = ORIGIN) {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (origin) headers.origin = origin;
  const res = await fetch(`${baseUrl}/relay`, { method: "POST", headers, body });
  return { status: res.status, body: (await res.json()) as Record<string, string>, allow: res.headers.get("access-control-allow-origin") };
}

before(async () => {
  node = await startNode(18545);
  const relayerAccount = privateKeyToAccount(keys.relayer);
  ctx = {
    ...clients(relayerAccount),
    deployment: node.deployment,
    limits: { minDeadlineSeconds: config.relayer.minDeadlineSeconds, maxCallGas: config.relayer.maxCallGas },
  };
  const d = node.deployment;
  const admin = privateKeyToAccount(keys.admin);

  await assert.rejects(assertReady(ctx, config.networks.local.chainId), /not allowed in SponsorshipPolicy/);
  await send(admin, d.sponsorshipPolicy, SponsorshipPolicyAbi, "setRelayer", [relayerAccount.address, true]);
  await assertReady(ctx, config.networks.local.chainId);
  await assert.rejects(assertReady(ctx, 1), /does not match configured 1/);

  const updateSel = toFunctionSelector("updateProfile(uint256,bytes32,string)");
  const applySel = toFunctionSelector("applyForRole(uint256,bytes32,bytes32)");
  await send(admin, d.sponsorshipPolicy, SponsorshipPolicyAbi, "setRule", [d.participantNft, updateSel, { enabled: true, role: ZERO, dailyLimit: 2 }]);
  await send(admin, d.sponsorshipPolicy, SponsorshipPolicyAbi, "setRule", [d.roleRegistry, applySel, { enabled: true, role: ZERO, dailyLimit: 5 }]);

  const receipt = await send(user, d.participantNft, ParticipantNFTAbi, "createProfile", [ZERO, "ipfs://start"]);
  userToken = BigInt(receipt.logs[0].topics[3]!);
  await send(other, d.participantNft, ParticipantNFTAbi, "createProfile", [ZERO, "ipfs://other"]);

  server = createRelayServer(ctx, { allowedOrigins: [ORIGIN], maxBodyBytes: config.relayer.maxBodyBytes });
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
  baseUrl = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});

after(() => {
  server?.close();
  node?.stop();
});

describe("relay", () => {
  test("executes a sponsored call as the signer and records usage", async () => {
    const d = node.deployment;
    const body = await signed(user, user.address, d.participantNft, updateProfileData(userToken, "ipfs://relayed"), userToken);
    const relayerBalance = await ctx.publicClient.getBalance({ address: ctx.walletClient.account.address });
    const userBalance = await ctx.publicClient.getBalance({ address: user.address });

    const result = await relay(ctx, body);
    assert.match(result.txHash, /^0x[0-9a-f]{64}$/);

    const uri = await ctx.publicClient.readContract({ address: d.participantNft, abi: ParticipantNFTAbi, functionName: "profileUri", args: [userToken] });
    assert.equal(uri, "ipfs://relayed");
    const used = await ctx.publicClient.readContract({
      address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi, functionName: "usageToday",
      args: [d.participantNft, toFunctionSelector("updateProfile(uint256,bytes32,string)"), userToken],
    });
    assert.equal(used, 1);
    assert.equal(await ctx.publicClient.getBalance({ address: user.address }), userBalance, "user pays no gas");
    assert.ok((await ctx.publicClient.getBalance({ address: ctx.walletClient.account.address })) < relayerBalance, "relayer pays gas");
  });

  test("replaying the same signed request is rejected by the forwarder", async () => {
    const d = node.deployment;
    const body = await signed(user, user.address, d.participantNft, updateProfileData(userToken, "ipfs://once"), userToken);
    await relay(ctx, body);
    await rejects(body, 401, "INVALID_REQUEST");
  });

  test("daily limit per profile is enforced (limit 2 already used)", async () => {
    const d = node.deployment;
    const body = await signed(user, user.address, d.participantNft, updateProfileData(userToken, "ipfs://third"), userToken);
    await rejects(body, 403, "NOT_SPONSORED");
  });

  test("a profile owned by someone else cannot be charged", async () => {
    const d = node.deployment;
    const body = await signed(other, other.address, d.participantNft, updateProfileData(2n, "ipfs://x"), userToken);
    await rejects(body, 403, "PROFILE_NOT_OWNED");
  });

  test("a nonexistent profile is a decoded revert", async () => {
    const d = node.deployment;
    const body = await signed(other, other.address, d.participantNft, updateProfileData(2n, "ipfs://x"), 999n);
    await rejects(body, 422, "CALL_REVERTED", "ERC721NonexistentToken");
  });

  test("a signature from another key is rejected", async () => {
    const d = node.deployment;
    const body = await signed(other, user.address, d.roleRegistry, encodeFunctionData({ abi: RoleRegistryAbi, functionName: "applyForRole", args: [userToken, BUYER, ZERO] }), userToken);
    await rejects(body, 401, "INVALID_REQUEST");
  });

  test("an unsponsored function is rejected before any transaction", async () => {
    const d = node.deployment;
    const data = encodeFunctionData({ abi: ParticipantNFTAbi, functionName: "createProfile", args: [ZERO, "ipfs://new"] });
    const body = await signed(user, user.address, d.participantNft, data, userToken);
    await rejects(body, 403, "NOT_SPONSORED");
  });

  test("a call that would revert is rejected without consuming the quota", async () => {
    const d = node.deployment;
    const applySel = toFunctionSelector("applyForRole(uint256,bytes32,bytes32)");
    const data = encodeFunctionData({ abi: RoleRegistryAbi, functionName: "applyForRole", args: [userToken, BUYER, ZERO] });
    await relay(ctx, await signed(user, user.address, d.roleRegistry, data, userToken));
    const usedBefore = await ctx.publicClient.readContract({ address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi, functionName: "usageToday", args: [d.roleRegistry, applySel, userToken] });
    assert.equal(usedBefore, 1);

    await rejects(await signed(user, user.address, d.roleRegistry, data, userToken), 422, "CALL_REVERTED", "InvalidRoleStatus");
    const usedAfter = await ctx.publicClient.readContract({ address: d.sponsorshipPolicy, abi: SponsorshipPolicyAbi, functionName: "usageToday", args: [d.roleRegistry, applySel, userToken] });
    assert.equal(usedAfter, 1);
  });

  test("field validation edge cases", async () => {
    const d = node.deployment;
    const base = await signed(user, user.address, d.participantNft, updateProfileData(userToken, "ipfs://v"), userToken);
    const t = await now();
    const cases: [unknown, string][] = [
      [null, "INVALID_BODY"],
      [{}, "INVALID_BODY"],
      [{ ...base, request: { ...base.request, value: "1" } }, "VALUE_NOT_SPONSORED"],
      [{ ...base, request: { ...base.request, value: "-1" } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, gas: "0" } }, "GAS_OUT_OF_RANGE"],
      [{ ...base, request: { ...base.request, gas: String(config.relayer.maxCallGas + 1) } }, "GAS_OUT_OF_RANGE"],
      [{ ...base, request: { ...base.request, deadline: String(t + config.relayer.minDeadlineSeconds - 1) } }, "DEADLINE_TOO_SOON"],
      [{ ...base, request: { ...base.request, deadline: String(2n ** 48n) } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, deadline: "1e9" } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, data: "0x1234" } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, signature: "0x1234" } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, from: "0xnot" } }, "INVALID_FIELD"],
      [{ ...base, request: { ...base.request, to: 5 } }, "INVALID_FIELD"],
      [{ ...base, tokenId: 1 }, "INVALID_FIELD"],
      [{ ...base, tokenId: "01" }, "INVALID_FIELD"],
    ];
    for (const [body, code] of cases) await rejects(body, 400, code);
  });
});

describe("http server", () => {
  test("health reports the relayer and chain", async () => {
    const res = await fetch(`${baseUrl}/health`);
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { relayer: ctx.walletClient.account.address, chainId: config.networks.local.chainId });
  });

  test("disallowed origin is refused", async () => {
    const res = await post("{}", "http://evil.test");
    assert.equal(res.status, 403);
    assert.equal(res.body.error, "ORIGIN_NOT_ALLOWED");
    assert.equal(res.allow, null);
  });

  test("invalid JSON, oversize body and unknown routes", async () => {
    assert.equal((await post("{")).body.error, "INVALID_JSON");
    const big = await post(JSON.stringify({ pad: "x".repeat(config.relayer.maxBodyBytes) }));
    assert.equal(big.status, 413);
    const res = await fetch(`${baseUrl}/other`, { method: "POST" });
    assert.equal(res.status, 404);
  });

  test("a valid request through HTTP returns the transaction hashes with CORS header", async () => {
    const d = node.deployment;
    const data = encodeFunctionData({ abi: RoleRegistryAbi, functionName: "applyForRole", args: [2n, BUYER, ZERO] });
    const res = await post(JSON.stringify(await signed(other, other.address, d.roleRegistry, data, 2n)));
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.match(res.body.txHash, /^0x[0-9a-f]{64}$/);
    assert.equal(res.allow, ORIGIN);
  });
});
