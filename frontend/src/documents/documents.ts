// Documents: SHA-256 in the browser → wallet-signed request for a one-time upload link → PUT to the bucket
// → the same hash goes on-chain. On view, the downloaded file is hashed again and compared.

import { getAccount, signMessage } from "@wagmi/core";
import { bytesToHex, getAddress, type Hex } from "viem";
import { kycDownloadMessage, uploadMessage, type DocumentKind, type KycDownloadResponseBody, type UploadResponseBody } from "../../../shared/documents.ts";
import { publicClient } from "../contracts/contracts.ts";
import { backendUrl, config, network } from "../env.ts";
import { wagmiConfig } from "../wallet/wallet.ts";

export async function sha256(file: Blob): Promise<Hex> {
  return bytesToHex(new Uint8Array(await crypto.subtle.digest("SHA-256", await file.arrayBuffer())));
}

async function chainTime(): Promise<number> {
  return Number((await publicClient.getBlock()).timestamp);
}

async function postJson<T>(path: string, body: unknown): Promise<T> {
  const res = await fetch(`${backendUrl}${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const json = (await res.json()) as T & { error?: string; message?: string };
  if (!res.ok) throw new Error(`${json.error}: ${json.message}`);
  return json;
}

export interface UploadedDocument {
  sha256: Hex;
  uri: string;
}

/// Content type of a file: from config.documents.extensionContentTypes when its extension is listed there
/// (browsers report an empty or generic type for KML, KMZ and GeoJSON), otherwise the browser-reported type.
export function contentTypeOf(file: File): string {
  const dot = file.name.lastIndexOf(".");
  const extension = dot === -1 ? "" : file.name.slice(dot).toLowerCase();
  return config.documents.extensionContentTypes[extension] ?? file.type;
}

export async function uploadDocument(file: File, kind: DocumentKind): Promise<UploadedDocument> {
  const address = getAccount(wagmiConfig).address;
  if (!address) throw new Error("Wallet is not connected");
  const signer = getAddress(address);
  const hash = await sha256(file);
  const unsigned = { kind, sha256: hash, size: file.size, contentType: contentTypeOf(file), signer, issuedAt: await chainTime() };
  const signature = await signMessage(wagmiConfig, { message: uploadMessage(unsigned, network.chainId) });
  const link = await postJson<UploadResponseBody>("/documents/upload-url", { ...unsigned, signature });
  const put = await fetch(link.uploadUrl, { method: "PUT", headers: link.headers, body: file });
  if (!put.ok) throw new Error(`Upload failed with HTTP ${put.status}`);
  return { sha256: hash, uri: link.uri };
}

/// Downloads a document and checks it against the on-chain hash.
export async function verifyDocument(uri: string, expected: Hex): Promise<boolean> {
  const res = await fetch(uri);
  if (!res.ok) throw new Error(`Download failed with HTTP ${res.status}`);
  return (await sha256(await res.blob())) === expected.toLowerCase();
}

export async function kycDownloadUrl(tokenId: bigint, hash: Hex): Promise<string> {
  const address = getAccount(wagmiConfig).address;
  if (!address) throw new Error("Wallet is not connected");
  const unsigned = { sha256: hash.toLowerCase() as Hex, tokenId: tokenId.toString(), signer: getAddress(address), issuedAt: await chainTime() };
  const signature = await signMessage(wagmiConfig, { message: kycDownloadMessage(unsigned, network.chainId) });
  return (await postJson<KycDownloadResponseBody>("/documents/kyc-download-url", { ...unsigned, signature })).downloadUrl;
}
