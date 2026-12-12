// Backend tests on anvil with the real deployment. S3 links are signed locally with test-only
// credentials (signing needs no network); the upload itself is not exercised here.

import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import type { AddressInfo } from "node:net";
import type { Server } from "node:http";
import { S3Client } from "@aws-sdk/client-s3";
import { createPublicClient, createWalletClient, http, type Hex } from "viem";
import { privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import { ParticipantNFTAbi } from "../../abi/index.ts";
import { config } from "../../config/config.js";
import { kycDownloadMessage, uploadMessage, type UploadRequestBody } from "../../shared/documents.ts";
import { keys, localChain, startNode, type Node } from "../../relayer/test/anvil.ts";
import { createApp, type AppOptions } from "../src/app.ts";

const ORIGIN = "http://allowed.test";
const chainId = config.networks.anvil.chainId;
let node: Node;
let server: Server;
let base: string;
let clock = 0;
const user = privateKeyToAccount(keys.user);
const other = privateKeyToAccount(keys.other);
const admin = privateKeyToAccount(keys.admin);
const fileBytes = Buffer.from("CarbonCore test document");
const sha256 = `0x${createHash("sha256").update(fileBytes).digest("hex")}` as Hex;
let userToken: bigint;

async function post(path: string, body: unknown, origin: string | null = ORIGIN) {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (origin) headers.origin = origin;
  const res = await fetch(`${base}${path}`, { method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body) });
  return { status: res.status, body: (await res.json()) as Record<string, unknown> };
}

async function uploadBody(signer: PrivateKeyAccount, patch: Partial<UploadRequestBody> = {}, signAs: PrivateKeyAccount = signer): Promise<UploadRequestBody> {
  const unsigned = { kind: "public" as const, sha256, size: fileBytes.length, contentType: "application/pdf", signer: signer.address, issuedAt: clock, ...patch };
  const signature = await signAs.signMessage({ message: uploadMessage(unsigned, chainId) });
  return { ...unsigned, signature };
}

async function kycBody(signer: PrivateKeyAccount, tokenId: bigint, hash: Hex = sha256) {
  const unsigned = { sha256: hash, tokenId: tokenId.toString(), signer: signer.address, issuedAt: clock };
  return { ...unsigned, signature: await signer.signMessage({ message: kycDownloadMessage(unsigned, chainId) }) };
}

before(async () => {
  node = await startNode(18546);
  const chain = localChain(node.rpcUrl);
  const publicClient = createPublicClient({ chain, transport: http(node.rpcUrl) });
  clock = Number((await publicClient.getBlock()).timestamp);

  const wallet = createWalletClient({ chain, transport: http(node.rpcUrl), account: user });
  const hash = await wallet.writeContract({ address: node.deployment.participantNft, abi: ParticipantNFTAbi, functionName: "createProfile", args: [sha256, "uri"] });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  userToken = BigInt(receipt.logs[0].topics[3]!);

  const options: AppOptions = {
    chainId,
    upstreamRpcUrl: node.rpcUrl,
    rpcMethods: config.backend.rpcMethods,
    rpcMaxBatch: config.backend.rpcMaxBatch,
    allowedOrigins: [ORIGIN],
    maxBodyBytes: config.backend.maxBodyBytes,
    documents: config.documents,
    deployment: node.deployment,
    publicClient: publicClient as never,
    // Test-only static credentials: presigning is local HMAC, no AWS call is made.
    s3: new S3Client({ region: "eu-west-1", credentials: { accessKeyId: "AKIATESTONLY", secretAccessKey: "test-only-secret" } }),
    now: () => clock,
  };
  server = createApp(options);
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});

after(() => {
  server?.close();
  node?.stop();
});

describe("rpc proxy", () => {
  test("forwards allowed read methods, single and batch", async () => {
    const single = await post("/rpc", { jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] });
    assert.equal(single.status, 200);
    assert.equal(single.body.result, `0x${chainId.toString(16)}`);
    const batch = await fetch(`${base}/rpc`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify([{ jsonrpc: "2.0", id: 1, method: "eth_blockNumber" }, { jsonrpc: "2.0", id: 2, method: "eth_chainId" }]) });
    assert.equal(((await batch.json()) as unknown[]).length, 2);
  });

  test("refuses methods outside the allowlist, even inside a batch", async () => {
    for (const method of ["eth_sendRawTransaction", "eth_sendTransaction", "anvil_setBalance", "eth_accounts", "debug_traceTransaction", "eth_getLogs"]) {
      const res = await post("/rpc", { jsonrpc: "2.0", id: 1, method, params: [] });
      assert.equal(res.status, 403, method);
    }
    const mixed = await post("/rpc", [{ jsonrpc: "2.0", id: 1, method: "eth_chainId" }, { jsonrpc: "2.0", id: 2, method: "anvil_mine" }]);
    assert.equal(mixed.status, 403);
  });

  test("batch limits and malformed requests", async () => {
    const tooMany = Array.from({ length: config.backend.rpcMaxBatch + 1 }, (_, i) => ({ jsonrpc: "2.0", id: i, method: "eth_chainId" }));
    assert.equal((await post("/rpc", tooMany)).body.error, "BATCH_TOO_LARGE");
    assert.equal((await post("/rpc", [])).body.error, "EMPTY_BATCH");
    assert.equal((await post("/rpc", { id: 1, method: "eth_chainId" })).body.error, "INVALID_RPC");
    assert.equal((await post("/rpc", "{")).body.error, "INVALID_JSON");
  });
});

describe("document upload links", () => {
  test("a profile owner gets a signed PUT link bound to type, size and SHA-256", async () => {
    const res = await post("/documents/upload-url", await uploadBody(user));
    assert.equal(res.status, 200, JSON.stringify(res.body));
    const key = `${config.documents.publicPrefix}${sha256.slice(2)}`;
    assert.equal(res.body.key, key);
    assert.equal(res.body.uri, `${config.documents.publicBaseUrl}/${key}`);
    const url = new URL(res.body.uploadUrl as string);
    assert.ok(url.pathname.endsWith(key));
    assert.equal(url.searchParams.get("X-Amz-Expires"), String(config.documents.uploadUrlTtlSeconds));
    const signed = url.searchParams.get("X-Amz-SignedHeaders")!.split(";");
    for (const header of ["content-length", "content-type", "x-amz-checksum-sha256"]) assert.ok(signed.includes(header), header);
    assert.deepEqual(res.body.headers, { "content-type": "application/pdf", "x-amz-checksum-sha256": Buffer.from(sha256.slice(2), "hex").toString("base64") });
  });

  test("public upload needs a profile; KYC upload does not", async () => {
    assert.equal((await post("/documents/upload-url", await uploadBody(other))).body.error, "NO_PROFILE");
    const kyc = await post("/documents/upload-url", await uploadBody(other, { kind: "kyc" }));
    assert.equal(kyc.status, 200);
    assert.equal(kyc.body.uri, `${config.documents.kycPrefix}${sha256.slice(2)}`);
  });

  test("signature edge cases", async () => {
    assert.equal((await post("/documents/upload-url", await uploadBody(user, {}, other))).body.error, "INVALID_SIGNATURE");
    const maxAge = config.documents.signatureMaxAgeSeconds;
    assert.equal((await post("/documents/upload-url", await uploadBody(user, { issuedAt: clock - maxAge - 1 }))).body.error, "SIGNATURE_EXPIRED");
    assert.equal((await post("/documents/upload-url", await uploadBody(user, { issuedAt: clock + maxAge + 1 }))).body.error, "SIGNATURE_EXPIRED");
    assert.equal((await post("/documents/upload-url", await uploadBody(user, { issuedAt: clock - maxAge }))).status, 200, "boundary age accepted");
    // A signature over different terms does not authorise a bigger file.
    const signed = await uploadBody(user);
    assert.equal((await post("/documents/upload-url", { ...signed, size: signed.size + 1 })).body.error, "INVALID_SIGNATURE");
  });

  test("field edge cases", async () => {
    const cases: [Partial<UploadRequestBody> | Record<string, unknown>, string][] = [
      [{ kind: "private" as never }, "INVALID_FIELD"],
      [{ sha256: sha256.toUpperCase().replace("0X", "0x") as Hex }, "INVALID_FIELD"],
      [{ sha256: "0x1234" }, "INVALID_FIELD"],
      [{ size: 0 }, "INVALID_SIZE"],
      [{ size: config.documents.maxSizeBytes + 1 }, "INVALID_SIZE"],
      [{ size: 1.5 }, "INVALID_SIZE"],
      [{ contentType: "text/html" }, "INVALID_CONTENT_TYPE"],
      [{ issuedAt: "now" as never }, "INVALID_FIELD"],
    ];
    for (const [patch, code] of cases) {
      const res = await post("/documents/upload-url", { ...(await uploadBody(user)), ...patch });
      assert.equal(res.body.error, code, JSON.stringify(patch));
    }
    // The signer is part of the signed message, so altering it in any form breaks the signature.
    const lower = await post("/documents/upload-url", { ...(await uploadBody(user)), signer: user.address.toLowerCase() });
    assert.equal(lower.body.error, "INVALID_SIGNATURE");
    assert.equal((await post("/documents/upload-url", { ...(await uploadBody(user)), signer: "0x123" })).body.error, "INVALID_FIELD");
    assert.equal((await post("/documents/upload-url", await uploadBody(user, { size: config.documents.maxSizeBytes }))).status, 200, "max size accepted");
  });
});

describe("KYC download links", () => {
  test("owner and Admin get a short-lived link", async () => {
    for (const signer of [user, admin]) {
      const res = await post("/documents/kyc-download-url", await kycBody(signer, userToken));
      assert.equal(res.status, 200, JSON.stringify(res.body));
      assert.equal(res.body.expiresIn, config.documents.kycDownloadUrlTtlSeconds);
      const url = new URL(res.body.downloadUrl as string);
      assert.ok(url.pathname.endsWith(`${config.documents.kycPrefix}${sha256.slice(2)}`));
      assert.equal(url.searchParams.get("X-Amz-Expires"), String(config.documents.kycDownloadUrlTtlSeconds));
    }
  });

  test("strangers, wrong hashes and unknown profiles are refused", async () => {
    assert.equal((await post("/documents/kyc-download-url", await kycBody(other, userToken))).body.error, "NOT_ALLOWED");
    const wrong = `0x${"ab".repeat(32)}` as Hex;
    assert.equal((await post("/documents/kyc-download-url", await kycBody(user, userToken, wrong))).body.error, "HASH_MISMATCH");
    assert.equal((await post("/documents/kyc-download-url", await kycBody(user, 999n))).body.error, "PROFILE_NOT_FOUND");
    assert.equal((await post("/documents/kyc-download-url", { ...(await kycBody(user, userToken)), tokenId: "0" })).body.error, "INVALID_FIELD");
  });
});

describe("http", () => {
  test("origin allowlist, unknown routes, health", async () => {
    assert.equal((await post("/rpc", { jsonrpc: "2.0", id: 1, method: "eth_chainId" }, "http://evil.test")).status, 403);
    assert.equal((await post("/other", {})).status, 404);
    const health = await fetch(`${base}/health`);
    assert.deepEqual(await health.json(), { chainId });
    const big = await post("/rpc", JSON.stringify({ pad: "x".repeat(config.backend.maxBodyBytes) }));
    assert.equal(big.status, 413);
  });
});
