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

## 3. Invoice (`InvoiceManager`, Admin and Expert)

- ISSUED → PAYMENT_CLAIMED (payer, fiat) → CONFIRMED (issuer)
- ISSUED → CONFIRMED (stablecoin, automatic)
- PAYMENT_CLAIMED → ISSUED (payment not found)
- ISSUED → CANCELLED (issuer)

An Admin invoice moves the territory; an Expert invoice does not.

## 4. Role / accreditation (`RoleRegistry`)

APPLIED → APPROVED | REJECTED (Admin); APPROVED → REVOKED (Admin). VVB accreditation is per standard.

## 5. Buffer

LOCKED → RELEASED (territory EXPIRED) | CANCELLED (reversal by VVB).

## Invariants

- A territory is pinned to one standard forever.
- One ISSUED per (territory, vintage).
- Mint only by the Proponent at AUTHORIZED / ART6_ATTESTED.
- Admin does not change production statuses.
- Every transition emits an event.
- Territory owner = current holder of the NFT.
- supply = issued − retired − reversed.
