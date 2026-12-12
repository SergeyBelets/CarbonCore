// CarbonCore backend: public JSON-RPC proxy (the RPC key never reaches the browser) and
// wallet-signed one-time links for document upload and short-lived KYC document access.

import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { GetObjectCommand, PutObjectCommand, type S3Client } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";
import { isAddress, isHex, size, type Address, type Hex, type PublicClient } from "viem";
import { ParticipantNFTAbi, AddressBookAbi } from "../../abi/index.ts";
import type { Deployment } from "../../config/config.d.ts";
import {
  kycDownloadMessage,
  uploadMessage,
  type KycDownloadRequestBody,
  type KycDownloadResponseBody,
  type UploadRequestBody,
  type UploadResponseBody,
} from "../../shared/documents.ts";

export interface DocumentsOptions {
  bucket: string;
  publicBaseUrl: string;
  publicPrefix: string;
  kycPrefix: string;
  uploadUrlTtlSeconds: number;
  kycDownloadUrlTtlSeconds: number;
  maxSizeBytes: number;
  signatureMaxAgeSeconds: number;
  contentTypes: string[];
}

export interface AppOptions {
  chainId: number;
  upstreamRpcUrl: string;
  rpcMethods: string[];
  rpcMaxBatch: number;
  allowedOrigins: string[];
  maxBodyBytes: number;
  documents: DocumentsOptions;
  deployment: Deployment;
  publicClient: PublicClient;
  s3: S3Client;
  now: () => number;
}

export class HttpError extends Error {
  readonly status: number;
  readonly code: string;
  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const bad = (code: string, message: string): never => {
  throw new HttpError(400, code, message);
};

function readBody(req: IncomingMessage, maxBytes: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    req.on("data", (chunk: Buffer) => {
      total += chunk.length;
      if (total > maxBytes) {
        req.removeAllListeners("data");
        req.resume();
        reject(new HttpError(413, "BODY_TOO_LARGE", `Body exceeds ${maxBytes} bytes`));
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

// ------------------------------------------------------------------ RPC proxy

interface RpcRequest {
  jsonrpc: "2.0";
  id: unknown;
  method: string;
  params?: unknown;
}

export function validateRpc(body: unknown, options: Pick<AppOptions, "rpcMethods" | "rpcMaxBatch">): void {
  const calls = Array.isArray(body) ? body : [body];
  if (calls.length === 0) bad("EMPTY_BATCH", "Empty JSON-RPC batch");
  if (calls.length > options.rpcMaxBatch) bad("BATCH_TOO_LARGE", `At most ${options.rpcMaxBatch} calls per batch`);
  for (const call of calls) {
    if (typeof call !== "object" || call === null || (call as RpcRequest).jsonrpc !== "2.0" || typeof (call as RpcRequest).method !== "string") {
      bad("INVALID_RPC", "Not a JSON-RPC 2.0 request");
    }
    const method = (call as RpcRequest).method;
    if (!options.rpcMethods.includes(method)) throw new HttpError(403, "METHOD_NOT_ALLOWED", `Method ${method} is not served`);
  }
}

async function proxyRpc(body: unknown, options: AppOptions): Promise<unknown> {
  validateRpc(body, options);
  const res = await fetch(options.upstreamRpcUrl, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  if (!res.ok) throw new HttpError(502, "UPSTREAM_ERROR", `Upstream RPC answered ${res.status}`);
  return res.json();
}

// ------------------------------------------------------------------ signed requests

function requireHash(value: unknown, field: string): Hex {
  if (typeof value !== "string" || !isHex(value, { strict: true }) || size(value) !== 32 || value !== value.toLowerCase()) {
    bad("INVALID_FIELD", `${field} must be a lowercase 0x-prefixed 32-byte hex string`);
  }
  return value as Hex;
}

function requireSigned(b: { signer?: unknown; issuedAt?: unknown; signature?: unknown }, options: AppOptions): { signer: Address; issuedAt: number; signature: Hex } {
  if (typeof b.signer !== "string" || !isAddress(b.signer, { strict: true })) bad("INVALID_FIELD", "signer must be an address");
  if (typeof b.signature !== "string" || !isHex(b.signature, { strict: true })) bad("INVALID_FIELD", "signature must be hex");
  if (typeof b.issuedAt !== "number" || !Number.isSafeInteger(b.issuedAt)) bad("INVALID_FIELD", "issuedAt must be an integer (seconds)");
  const age = options.now() - (b.issuedAt as number);
  if (age > options.documents.signatureMaxAgeSeconds || age < -options.documents.signatureMaxAgeSeconds) {
    throw new HttpError(401, "SIGNATURE_EXPIRED", `Signed request is older than ${options.documents.signatureMaxAgeSeconds}s or from the future`);
  }
  return { signer: b.signer as Address, issuedAt: b.issuedAt as number, signature: b.signature as Hex };
}

async function verify(options: AppOptions, signer: Address, message: string, signature: Hex): Promise<void> {
  // Supports EOAs and contract wallets such as Safe (ERC-1271).
  const ok = await options.publicClient.verifyMessage({ address: signer, message, signature });
  if (!ok) throw new HttpError(401, "INVALID_SIGNATURE", "Signature does not match the signer");
}

function base64OfHex(hex: Hex): string {
  return Buffer.from(hex.slice(2), "hex").toString("base64");
}

export async function createUploadUrl(body: unknown, options: AppOptions): Promise<UploadResponseBody> {
  if (typeof body !== "object" || body === null) bad("INVALID_BODY", "Body must be a JSON object");
  const b = body as Partial<UploadRequestBody>;
  if (b.kind !== "public" && b.kind !== "kyc") bad("INVALID_FIELD", 'kind must be "public" or "kyc"');
  const sha256 = requireHash(b.sha256, "sha256");
  if (typeof b.size !== "number" || !Number.isSafeInteger(b.size) || b.size <= 0 || b.size > options.documents.maxSizeBytes) {
    bad("INVALID_SIZE", `size must be 1..${options.documents.maxSizeBytes} bytes`);
  }
  if (typeof b.contentType !== "string" || !options.documents.contentTypes.includes(b.contentType)) {
    bad("INVALID_CONTENT_TYPE", `contentType must be one of ${options.documents.contentTypes.join(", ")}`);
  }
  const { signer, issuedAt, signature } = requireSigned(b, options);
  const kind = b.kind!;
  const message = uploadMessage({ kind, sha256, size: b.size!, contentType: b.contentType!, signer, issuedAt }, options.chainId);
  await verify(options, signer, message, signature);

  // Public documents need an existing participant profile. KYC documents are uploaded before the
  // profile exists (its hash goes into createProfile), so any signed wallet may upload them.
  if (kind === "public") {
    const profiles = await options.publicClient.readContract({ address: options.deployment.participantNft, abi: ParticipantNFTAbi, functionName: "balanceOf", args: [signer] });
    if (profiles === 0n) throw new HttpError(403, "NO_PROFILE", `${signer} has no participant profile`);
  }

  const key = `${kind === "public" ? options.documents.publicPrefix : options.documents.kycPrefix}${sha256.slice(2)}`;
  const checksum = base64OfHex(sha256);
  const command = new PutObjectCommand({
    Bucket: options.documents.bucket,
    Key: key,
    ContentType: b.contentType,
    ContentLength: b.size,
    ChecksumSHA256: checksum,
  });
  const uploadUrl = await getSignedUrl(options.s3, command, {
    expiresIn: options.documents.uploadUrlTtlSeconds,
    signableHeaders: new Set(["content-type", "content-length", "x-amz-checksum-sha256"]),
    // Kept as a header so S3 verifies the uploaded bytes against the SHA-256.
    unhoistableHeaders: new Set(["x-amz-checksum-sha256"]),
  });
  return {
    uploadUrl,
    headers: { "content-type": b.contentType!, "x-amz-checksum-sha256": checksum },
    key,
    uri: kind === "public" ? `${options.documents.publicBaseUrl}/${key}` : key,
  };
}

export async function createKycDownloadUrl(body: unknown, options: AppOptions): Promise<KycDownloadResponseBody> {
  if (typeof body !== "object" || body === null) bad("INVALID_BODY", "Body must be a JSON object");
  const b = body as Partial<KycDownloadRequestBody>;
  const sha256 = requireHash(b.sha256, "sha256");
  if (typeof b.tokenId !== "string" || !/^[1-9][0-9]*$/.test(b.tokenId)) bad("INVALID_FIELD", "tokenId must be a decimal string");
  const { signer, issuedAt, signature } = requireSigned(b, options);
  await verify(options, signer, kycDownloadMessage({ sha256, tokenId: b.tokenId!, signer, issuedAt }, options.chainId), signature);

  const tokenId = BigInt(b.tokenId!);
  const d = options.deployment;
  const [kycHash, owner, admin] = await Promise.all([
    options.publicClient.readContract({ address: d.participantNft, abi: ParticipantNFTAbi, functionName: "kycHash", args: [tokenId] }),
    options.publicClient.readContract({ address: d.participantNft, abi: ParticipantNFTAbi, functionName: "ownerOf", args: [tokenId] }),
    options.publicClient.readContract({ address: d.addressBook, abi: AddressBookAbi, functionName: "admin" }),
  ]).catch((e: unknown) => {
    throw new HttpError(404, "PROFILE_NOT_FOUND", `Profile ${tokenId}: ${e instanceof Error ? e.message.split("\n")[0] : String(e)}`);
  });
  if (kycHash.toLowerCase() !== sha256) throw new HttpError(403, "HASH_MISMATCH", `sha256 is not the KYC hash of profile ${tokenId}`);
  const s = signer.toLowerCase();
  if (s !== owner.toLowerCase() && s !== admin.toLowerCase()) {
    throw new HttpError(403, "NOT_ALLOWED", "Only the profile owner or the Admin may open KYC documents");
  }

  const downloadUrl = await getSignedUrl(
    options.s3,
    new GetObjectCommand({ Bucket: options.documents.bucket, Key: `${options.documents.kycPrefix}${sha256.slice(2)}` }),
    { expiresIn: options.documents.kycDownloadUrlTtlSeconds },
  );
  return { downloadUrl, expiresIn: options.documents.kycDownloadUrlTtlSeconds };
}

// ------------------------------------------------------------------ HTTP

function send(res: ServerResponse, status: number, body: unknown, origin: string | null): void {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (origin) {
    headers["access-control-allow-origin"] = origin;
    headers["vary"] = "Origin";
  }
  res.writeHead(status, headers);
  res.end(JSON.stringify(body));
}

export function createApp(options: AppOptions): Server {
  const routes: Record<string, (body: unknown, o: AppOptions) => Promise<unknown>> = {
    "/rpc": proxyRpc,
    "/documents/upload-url": createUploadUrl,
    "/documents/kyc-download-url": createKycDownloadUrl,
  };

  return createServer(async (req, res) => {
    const requestOrigin = req.headers.origin ?? null;
    const origin = requestOrigin && options.allowedOrigins.includes(requestOrigin) ? requestOrigin : null;
    if (requestOrigin && !origin) {
      send(res, 403, { error: "ORIGIN_NOT_ALLOWED", message: `Origin ${requestOrigin} is not allowed` }, null);
      return;
    }
    if (req.method === "OPTIONS") {
      res.writeHead(204, {
        "access-control-allow-origin": origin ?? "",
        "access-control-allow-methods": "POST, GET",
        "access-control-allow-headers": "content-type",
        "access-control-max-age": "600",
        vary: "Origin",
      });
      res.end();
      return;
    }
    if (req.method === "GET" && req.url === "/health") {
      send(res, 200, { chainId: options.chainId }, origin);
      return;
    }
    const route = req.method === "POST" && req.url ? routes[req.url] : undefined;
    if (!route) {
      send(res, 404, { error: "NOT_FOUND", message: `${req.method} ${req.url} is not served` }, origin);
      return;
    }
    try {
      const raw = await readBody(req, options.maxBodyBytes);
      let body: unknown;
      try {
        body = JSON.parse(raw);
      } catch {
        throw new HttpError(400, "INVALID_JSON", "Body is not valid JSON");
      }
      send(res, 200, await route(body, options), origin);
    } catch (error) {
      if (error instanceof HttpError) {
        if (error.status === 413) res.shouldKeepAlive = false;
        send(res, error.status, { error: error.code, message: error.message }, origin);
        return;
      }
      console.error(error);
      send(res, 500, { error: "INTERNAL", message: error instanceof Error ? error.message : String(error) }, origin);
    }
  });
}
