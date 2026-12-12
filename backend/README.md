# backend

Small HTTP service with two jobs. It holds no sessions and no database.

1. **RPC proxy** (`POST /rpc`). The frontend reads the chain through it, so the RPC key stays on the server. Only read methods from `backend.rpcMethods` are forwarded. Batches are limited to `backend.rpcMaxBatch`. Transactions go through the user's wallet, never through this proxy.
2. **Document links.** Every request is signed by the wallet (EIP-191 text from `shared/documents.ts`; EOAs and Safe/ERC-1271 are both verified). A signature is valid for `documents.signatureMaxAgeSeconds`.
   - `POST /documents/upload-url` returns a one-time S3 PUT link. Documents are content-addressed: key = prefix + SHA-256 of the file. The link is bound to content type, size and `x-amz-checksum-sha256`, so S3 rejects any other bytes. The same SHA-256 is stored on-chain.
     - `public` documents (territory, vintage, invoice documents) need a ParticipantNFT profile and are readable by link at `documents.publicBaseUrl`.
     - `kyc` documents are private. They are uploaded before the profile exists, because their hash goes into `createProfile`, so any signed wallet may upload one.
   - `POST /documents/kyc-download-url` returns a short-lived GET link (`documents.kycDownloadUrlTtlSeconds`). It is given only to the profile owner or the Admin (`AddressBook.admin()`), and only when the hash equals the profile's `kycHash`.

## Run

```
CARBONCORE_NETWORK=mainnet CARBONCORE_MAINNET_RPC_URL=... CARBONCORE_BACKEND_PORT=8788 npm start -w backend
```

S3 credentials come from the AWS runtime role. `documents.region` must be set in `config/config.js`. CORS is limited to `backend.allowedOrigins.<network>`.

## Test

`npm test -w backend` runs against anvil with the real deployment (`anvil` and `forge` on PATH). S3 links are signed locally with test-only credentials; real uploads to the bucket are not part of the test.
