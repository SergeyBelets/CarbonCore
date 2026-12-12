// Wallet-signed requests to the CarbonCore backend for document links (shared by backend and frontend).
// Documents are content-addressed: the key and the on-chain hash are the SHA-256 of the file.

import type { Address, Hex } from "viem";

export type DocumentKind = "public" | "kyc";

export interface UploadRequestBody {
  kind: DocumentKind;
  sha256: Hex;
  size: number;
  contentType: string;
  signer: Address;
  issuedAt: number;
  signature: Hex;
}

export interface UploadResponseBody {
  uploadUrl: string;
  /// Headers the PUT must carry exactly (they are part of the signature).
  headers: Record<string, string>;
  key: string;
  /// URI to store on-chain (public documents) or the private key (KYC documents).
  uri: string;
}

export interface KycDownloadRequestBody {
  sha256: Hex;
  tokenId: string;
  signer: Address;
  issuedAt: number;
  signature: Hex;
}

export interface KycDownloadResponseBody {
  downloadUrl: string;
  expiresIn: number;
}

export function uploadMessage(b: Omit<UploadRequestBody, "signature">, chainId: number): string {
  return [
    "CarbonCore document upload",
    `Kind: ${b.kind}`,
    `SHA-256: ${b.sha256}`,
    `Size: ${b.size}`,
    `Content-Type: ${b.contentType}`,
    `Signer: ${b.signer}`,
    `Chain: ${chainId}`,
    `Issued at: ${b.issuedAt}`,
  ].join("\n");
}

export function kycDownloadMessage(b: Omit<KycDownloadRequestBody, "signature">, chainId: number): string {
  return [
    "CarbonCore KYC document access",
    `SHA-256: ${b.sha256}`,
    `Profile: ${b.tokenId}`,
    `Signer: ${b.signer}`,
    `Chain: ${chainId}`,
    `Issued at: ${b.issuedAt}`,
  ].join("\n");
}
