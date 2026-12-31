# CarbonCore relayer

Use Node.js 24 and the deployment described in [the release checklist](../docs/pr5-fixes.md). Work from the workspace root with the lockfile. The pre-existing public deployment manifests belong to earlier releases.

## Start

Supply the network, its matching RPC variable, the relayer signing key and port via the environment. The main entry point also requires CARBONCORE_LEDGER and CARBONCORE_RELAY_POLICY. See [the operator guide](../docs/remediation/README.md) for the non-secret policy template, durable signer volume, incident acknowledgement and new deployment requirements.

Missing or invalid configuration stops startup. A new ledger, funding or chain fault pauses sponsorship. Keep the read endpoints and independent reconciliation available during a pause.

## HTTP

* `POST /relay` accepts a `RelayRequestBody` as specified in [shared/metatx.ts](../shared/metatx.ts). All integers are canonical decimal strings. The relayer checks ownership, signature, nonce, target, deadline, value, gas, role, rule and daily allowance. It simulates the inner and outer calls. The on-chain policy enforces eligibility and executes the signed call via ERC-2771 in one transaction. A revert rolls back both execution and usage. Mined failures may cost the relayer gas.
* A successful response contains `requestId`, `txHash` and `usageTxHash`. Both hash fields identify the same transaction. The ID is derived from the exact profile and signed request. Keep the ID before posting. Never retain signed bodies in request logs.
* `GET /result/<requestId>` returns 200 with that same result if the policy recorded its block and a single canonical Sponsored event matches. A 202 response means the outcome remains unknown. A 503 indicates unavailable evidence. The read can be repeated after a restart. Confirm the transaction receipt, event and required confirmation depth before relying on it. Do not resubmit, switch payer, or solicit a new signature while an earlier outcome remains unknown.
* `GET /live` tests the running process. `GET /ready` and `GET /health` check available capacity and repeat the funding, policy and chain checks. A 503 includes a reason such as `FUNDS`, `NETWORK`, `STALE_HEAD`, `POLICY`, `CAPACITY` or `RPC`. Budget and release gates also return NEW_LEDGER, BUDGET, FEE, UNCERTAIN or RELEASE.
* For daily exhaustion the 403 body carries `quota.reason=DAILY_LIMIT`, `used`, `limit`, and `resetAt` in UTC epoch seconds. A missing role or a disabled rule has no reset time. The next UTC date resets only the counter. All eligibility checks still apply.
* Other responses include 400 for invalid input, 401 for a rejected signed request, 403 for policy, origin or ownership, 413 for a body above the configured limit, 422 for a reverted call and 429 for a busy signer, profile or queue. A lost response or `OUTCOME_UNKNOWN` requires result reconciliation. CORS controls browser origins only.

* GET /operation/<key> locates a completed direct or relayed operation. A missing event remains unknown.

## Operations

`config.relayer` holds admission, timeout and reserve settings. Pre-verification and pending requests have bounded capacity. The relayer admits one pending job per signer or profile. Only submission is serialized for the relayer nonce. Receipt waiting happens outside that queue. Monitor capacity, RPC errors, oldest pending request, success by route, fee consumption and the available signing balance. The spending check covers outstanding reservations plus the next maximum call at the configured fee cap. Mined reverts cost network gas but leave the corresponding on-chain quota unused.

Run a single active signer per network and account. Fence the old signer, reconcile the local ledger, nonces and confirmed events, verify the release manifest and admit the replacement. The AddressBook binds guarded operations to the registrar's one-time source record. Business identity is established outside the relay.

## Verify

`npm run verify` executes the full suite. `npm test -w relayer` runs the relay tests with local Anvil nodes. The suite uses disposable deployments, deterministic development accounts and a local test stablecoin. No hosted RPC or real payment is needed.
