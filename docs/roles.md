# Roles

All roles are validated by Admin through `RoleRegistry`.

## Identity

- `ParticipantNFT` (ERC-721) is the participant identity. It is **transferable** (not soulbound); rights move with the NFT.
- No PII on-chain: only a KYC hash and a profile URI.
- An address may hold any number of profiles. Every action is performed on behalf of a selected `tokenId`; contracts check `ownerOf(tokenId) == _msgSender()`.
- Territory owner = current holder of the Proponent NFT that registered it.

## Role lifecycle

`APPLIED → APPROVED | REJECTED` (Admin), `APPROVED → REVOKED` (Admin). VVB accreditation is per (tokenId, standardId).

## Role matrix

| Role | Can do | Cannot do |
|---|---|---|
| Admin (Safe 1-of-1) | validate roles and VVB accreditation; manage reference data and standards; issue and confirm onboarding invoices; set `SponsorshipPolicy`; Article 6 attestation | change territory or vintage statuses (except through its own onboarding invoices and Article 6 attestation) |
| Proponent (land owner) | register territory, upload documents, pay, choose VVB, submit monitoring reports, issue tokens, hold buffer | validate, authorize issuance |
| Expert (optional) | prepare the document package; issue and confirm own invoices | affect territory status |
| VVB (per standard) | accept/decline requests, validate, request revision, reject, verify vintages, authorize issuance (volume, buffer %), reversal | issue tokens; VVB invoices are handled outside the platform |
| Buyer | OTC trading, retirement | — |

## Treasury

Treasury is a separate Safe 1-of-1; Admin is its default signer. Its address is stored in `ReferenceRegistry`.
