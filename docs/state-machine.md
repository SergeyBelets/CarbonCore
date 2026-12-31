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

Only **verified actual results** are issued (decision 2026-12-30, replaces ex-ante issuance of 2026-12-12). The VVB confirms the tonnes achieved from the period start up to `verifiedThrough`, a moment that has already passed. Issuance is possible during the period or after it. A forecast, or the validation of the territory alone, gives no right to issue.

### Verification and issuance

| From → To | Actor | Condition |
|---|---|---|
| — → REPORT_SUBMITTED | Proponent | report on actual results; territory VALIDATED; period has started and lies inside [creditingStart, validUntil]; no overlap with other vintages |
| REPORT_SUBMITTED → UNDER_VERIFICATION | territory VVB | |
| UNDER_VERIFICATION ⇄ REVISION | VVB / Proponent | |
| UNDER_VERIFICATION → REJECTED | VVB | |
| REJECTED → REPORT_SUBMITTED | Proponent | resubmission under the same vintage id |
| UNDER_VERIFICATION → AUTHORIZED | VVB | actual volume tCO2e, buffer %, periodStart < verifiedThrough ≤ min(now, periodEnd) |
| AUTHORIZED → ART6_ATTESTED | Admin | only for 6.2 / 6.4 |
| AUTHORIZED / ART6_ATTESTED → ISSUED | Proponent (via IssuanceManager) | one per vintage; the verifying VVB is still accredited; allowed even after the territory expired, if authorized |

One issuance per vintage: the vintage covers the whole period, so results after `verifiedThrough` are never issued, neither under this vintage nor under another one.

### Final monitoring and corrections

| From → To | Actor | Condition |
|---|---|---|
| ISSUED / MONITORING_REVISION → MONITORING_SUBMITTED | Proponent | final monitoring report; period has ended |
| MONITORING_SUBMITTED → MONITORING_REVISION | territory VVB | comment hash |
| MONITORING_SUBMITTED → VERIFIED | territory VVB | covered; surplus is not issued |
| MONITORING_SUBMITTED → SHORTFALL | territory VVB | not covered |
| ISSUED and later → SHORTFALL | territory VVB (`correctVolume`) | lower confirmed volume, not covered |
| SHORTFALL → VERIFIED | IssuanceManager (`settleShortfall`), anyone (`confirmCoverage`), or VVB (`correctVolume`) | covered |

Covered: tokens in circulation (owner, buyers, buffer, escrow) + retired tokens ≤ confirmed volume, down to one minimal unit. Tokens of another vintage never cover this one.

`settleShortfall` runs once per VVB decision. If the waterfall does not cover the shortfall, the vintage stays in SHORTFALL. To settle again (for example after the owner buys tokens back), the VVB calls `correctVolume` again.

Tokens can be traded and retired from ISSUED. Retirement of the whole vintage is blocked in SHORTFALL (`isRetirable`). The certificate page shows the current coverage next to the permanent receipt. A correction can reduce the confirmed volume below the sum already retired. The historical retirements stand and any unresolved gap remains visible. An independent burn can reduce the gap to zero before the lock is lifted. The lock persists until settlement, a valid correction or explicit confirmation closes the state.

The coverage decision records the applied revision, block, VVB, decision kind and basis hash. The initial version uses the report accepted at issuance. A pending monitoring report can never replace an applied decision. Monitoring verification cites the accepted report. Corrections cite their separate reason and preserve the monitoring submission. The initial verified-through date always refers to issuance.

### Period

- A period starting exactly on 1 January 00:00:00 UTC is a calendar year (365 or 366 days). Any other start: 365 days.
- validFrom = moment the territory became VALIDATED.
- creditingStart = validFrom, unless the territory VVB recorded an earlier date with `setCreditingStart` (hash of the justification). The record is valid for the current validation only.

### Implementation rules (VintageRegistry)

- During revalidation (territory VVB_REQUESTED and later) vintages are frozen.
- VVB actions require the caller to hold the territory's current VVB NFT, accredited for the territory standard. A vintage verified by a VVB that later lost accreditation is returned to REPORT_SUBMITTED by `resetForNewVvb` (callable by anyone) from UNDER_VERIFICATION, REVISION, AUTHORIZED or ART6_ATTESTED; issued vintages are never reset. Checks after issuance are done by the territory's current VVB.
- Authorization: whole tonnes > 0, buffer 0 ≤ bufferBps < 10000. Standard, methodology and Article 6 mode are snapshotted from the territory at authorization.
- Article 6.2 / 6.4: ISSUED only from ART6_ATTESTED. Mode NONE: ISSUED from AUTHORIZED, attestation is refused.
- Resubmission after REJECTED is not time-limited; the VVB decides.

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

The buffer is released once the validity term under which the vintage was issued has ended, even if the territory has since gone to revalidation (decision 2026-12-12), and only after the vintage is VERIFIED (so it still covers a shortfall).

Implementation rules (IssuanceManager / VintageToken):
- Issued amount = tonnes x 1e18. Buffer = ceil(tonnes x bufferBps / 10000) whole tonnes, locked at the address of the territory owner at issuance; the rest is minted unlocked to the same address.
- Token name = prefix from config + territory name + vintage year, e.g. "CarbonCore Río Plátano 2026"; "2026/2027" when the period spans two calendar years. Symbol = prefix + territory id + "-V" + ordinal.
- The territory name is set by the territory's accredited VVB (`setTerritoryName`) after validation and is required for issuance. It is unique (ASCII case ignored) and frozen by the first issuance. Allowed: 1 to 64 bytes, Latin letters with precomposed diacritics, digits, single spaces and . , ' ( ) -
- Locked buffer cannot be transferred, retired or burned except by IssuanceManager.
- Reversal waterfall (shortfall settlement and VVB reversal), over the territory's issued vintages with the affected vintage first: 1) locked buffers; 2) unlocked tokens of the current territory owner; 3) the owner's tokens in OTC escrow (orders force-cancelled). Tokens already sold to others are never burned. Anything not recovered is reported as `unrecovered` in the Reversal event.
- Shortfall settlement is callable by anyone; VVB reversal by the territory's current accredited VVB.
- Retirement burns only while the vintage is issued and not in SHORTFALL.
- A shortfall that the waterfall cannot fully cover is published as `unrecovered` and the vintage stays in SHORTFALL (decision 2026-12-30, replaces variant A of 2026-12-12).

## 6. OTC order (`OTCMarket`)

Kinds: MARKET (anyone with the Buyer role), DIRECT (one named buyer address), RFQ (answer to a buyer's request for quote).

Statuses: OPEN → FILLED | CANCELLED (seller) | FORCE_CANCELLED (IssuanceManager reversal). Fiat orders: OPEN → FIAT_PENDING (buyer reserves) → FILLED (seller confirms receipt of fiat) | OPEN (seller rejects).

Implementation rules:
- The order belongs to the address that escrowed the tokens, not to a participant NFT. The seller needs the Proponent or Buyer role, the buyer needs the Buyer role.
- Tokens are escrowed in the market on creation (permit supported). Locked buffer cannot be escrowed.
- Stablecoin cost = ceil(amount x price / 1e18), paid directly to the seller address.
- Only stablecoin MARKET orders allow partial fills. Fiat, DIRECT and RFQ orders are filled for the full amount.
- Force-cancel for reversal returns all escrow of the seller's orders (OPEN and FIAT_PENDING) to the seller, so IssuanceManager can burn it.

## 7. Retirement (`RetirementRegistry`)

- Caller needs the Buyer role on its participant NFT; the vintage must be issued and not in SHORTFALL.
- Beneficiary and purpose are required. The beneficiary is stored on-chain as a string: an organisation name only, never personal data.
- The record keeps the corresponding-adjustment flag of the vintage at the moment of retirement.
- Name review is an independent annotation. A receipt begins at revision 0 with DECLARED. The current accredited territory VVB may confirm the declaration, publish a corrected organisation or flag a dispute. The original holder, the current holder of the participant profile and the proponent wallet cannot review it. Each successful review needs the current revision and a nonzero hash identifying the source record with its version. The history remains in BeneficiaryReviewed events. These controls do not establish organisational independence or the truth of an external document.

## 8. Sponsorship (`SponsorshipPolicy`)

- Admin sets per-function rules: enabled, required role (0 = any participant profile), daily limit.
- The limit counts per participant profile per UTC day.
- Only an allowlisted relayer can call executeSponsored. The policy checks the active address, profile owner, rule, role and quota before passing the signed request to the trusted forwarder. Any revert rolls back usage, nonce and logs.
- The result is associated with the exact signed request. Sponsored execution emits a single transaction hash. Recovery reads the matching event from the recorded block. Daily limits are per target, selector and profile. Disabled rules and role denials carry no promised reset time.

## Invariants

- A territory is pinned to one standard forever.
- One ISSUED per (territory, vintage).
- Mint only by the Proponent at AUTHORIZED / ART6_ATTESTED.
- Issued tonnes = actual tonnes confirmed by the VVB for a part of the period that has already passed.
- No retirement while circulation + retired > confirmed volume.
- Admin does not change production statuses.
- Every transition emits an event.
- Territory owner = current holder of the NFT.
- supply = issued − retired − reversed.
