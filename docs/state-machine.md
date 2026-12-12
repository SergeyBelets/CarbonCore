# State machines

Every transition emits an event. There is no generic `setStatus`. Admin does not change production statuses.

## 1. Territory (`TerritoryRegistry`)

| From → To | Actor | Condition |
|---|---|---|
| DRAFT → SUBMITTED | Proponent | geometry hash + base documents |
| SUBMITTED / INVOICED → DRAFT | Proponent | withdrawal before payment; open invoice is cancelled |
| SUBMITTED → INVOICED | Admin (via InvoiceManager) | onboarding invoice issued |
| INVOICED → PAID | Proponent (via InvoiceManager) | fiat payment claimed |
| INVOICED → ONBOARDED | automatic (via InvoiceManager) | full stablecoin payment (overpayment recorded, underpayment changes nothing) |
| PAID → ONBOARDED | Admin (via InvoiceManager) | payment confirmed |
| PAID → INVOICED | Admin (via InvoiceManager) | payment not received |
| ONBOARDED → VVB_REQUESTED | Proponent | accredited VVB of standard S selected; document set of S uploaded |
| VVB_REQUESTED → ONBOARDED | VVB / Proponent | VVB declines / Proponent withdraws |
| VVB_REQUESTED → UNDER_VALIDATION | VVB | accepted |
| UNDER_VALIDATION → REVISION | VVB | with comment hash |
| REVISION → UNDER_VALIDATION | Proponent | resubmission |
| UNDER_VALIDATION → REJECTED | VVB | final |
| UNDER_VALIDATION → VALIDATED | VVB | methodology, Article 6 mode, validUntil, warningsReviewed; standard is pinned |
| VALIDATED → EXPIRED | computed | `block.timestamp > validUntil` |
| EXPIRED → VVB_REQUESTED | Proponent | revalidation, same standard only |
| VVB_REQUESTED / UNDER_VALIDATION / REVISION / VALIDATED without issuances → VVB_REQUESTED | VVB accreditation revoked | waits for a new VVB |

VVB revoked when vintages were already issued: issued tokens are untouched, the territory stays VALIDATED, unissued vintages return to REPORT_SUBMITTED for the new VVB.

Implementation rules (TerritoryRegistry):
- A revoked VVB is removed by `applyVvbRevocation(territoryId)`, callable by anyone (no loops over territories).
- A new VVB of the same standard is assigned with `reassignVvb` (VVB_REQUESTED or VALIDATED with no VVB).
- `recordIssuance` is accepted for any territory that has been validated at least once; the vintage period check belongs to VintageRegistry.
- Documents can be added in DRAFT, ONBOARDED, REVISION and EXPIRED.

Overlap and legacy-duplicate warnings are off-chain and non-blocking; the VVB records `warningsReviewed` at VALIDATED.

## 2. Vintage (`VintageRegistry`)

| From → To | Actor | Condition |
|---|---|---|
| — → REPORT_SUBMITTED | Proponent | territory VALIDATED; one-year period inside validity; no overlap with previous periods |
| REPORT_SUBMITTED → UNDER_VERIFICATION | territory VVB | |
| UNDER_VERIFICATION ⇄ REVISION | VVB / Proponent | |
| UNDER_VERIFICATION → REJECTED | VVB | |
| REJECTED → REPORT_SUBMITTED | Proponent | resubmission allowed |
| UNDER_VERIFICATION → AUTHORIZED | VVB | volume tCO2e, buffer % |
| AUTHORIZED → ART6_ATTESTED | Admin | only for 6.2 / 6.4 |
| AUTHORIZED / ART6_ATTESTED → ISSUED | Proponent | final; one per vintage |

Validation expiring during verification: verification completes if the period is inside the validity term.

Implementation rules (VintageRegistry):
- Period = [periodStart, periodStart + 365 days). It must lie inside [validFrom, validUntil] of the territory (validFrom = moment of VALIDATED), must have ended (`periodEnd <= now`) and must not overlap any other vintage of the territory, including rejected ones (a rejected vintage is resubmitted under the same id).
- Reports can be submitted while the territory is VALIDATED or EXPIRED (so the last year ending exactly at validUntil can be reported). During revalidation (VVB_REQUESTED and later) vintages are frozen.
- VVB actions require the caller to hold the territory's current VVB NFT, accredited for the territory standard. A vintage verified by a VVB that later lost accreditation is returned to REPORT_SUBMITTED by `resetForNewVvb` (callable by anyone) from UNDER_VERIFICATION, REVISION, AUTHORIZED or ART6_ATTESTED; issued vintages are never touched.
- Authorization: whole tonnes > 0, buffer 0 ≤ bufferBps < 10000. Standard, methodology and Article 6 mode are snapshotted from the territory at authorization.
- Article 6.2 / 6.4: ISSUED only from ART6_ATTESTED. Mode NONE: ISSUED from AUTHORIZED, attestation is refused.

## 3. Invoice (`InvoiceManager`, Admin and Expert)

- ISSUED → PAYMENT_CLAIMED (payer, fiat) → CONFIRMED (issuer)
- ISSUED → CONFIRMED (stablecoin, automatic)
- PAYMENT_CLAIMED → ISSUED (payment not found)
- ISSUED → CANCELLED (issuer)

An Admin invoice moves the territory; an Expert invoice does not.

Implementation rules (InvoiceManager):
- Onboarding payments go to the treasury; Expert payments go to the current holder of the Expert NFT.
- Partial stablecoin payments accumulate; the invoice settles when the paid total reaches the amount.
- An onboarding invoice is cancelled only through territory withdrawal (SUBMITTED / INVOICED -> DRAFT); Admin cannot cancel it directly.
- A partially paid invoice cannot be cancelled, so a territory with a partially paid onboarding invoice cannot be withdrawn.
- One open onboarding invoice per territory.

## 4. Role / accreditation (`RoleRegistry`)

APPLIED → APPROVED | REJECTED (Admin); APPROVED → REVOKED (Admin). VVB accreditation is per standard.

A new application (→ APPLIED) is allowed from NONE, REJECTED and REVOKED.

## 5. Buffer

LOCKED → RELEASED (territory EXPIRED) | CANCELLED (reversal by VVB).

The buffer is released once the validity term under which the vintage was issued has ended, even if the territory has since gone to revalidation (decision 2026-12-12).

## Invariants

- A territory is pinned to one standard forever.
- One ISSUED per (territory, vintage).
- Mint only by the Proponent at AUTHORIZED / ART6_ATTESTED.
- Admin does not change production statuses.
- Every transition emits an event.
- Territory owner = current holder of the NFT.
- supply = issued − retired − reversed.
