# PR #5 over PR #4 · local release candidate

> The follow-up build uses a controlled AddressBook, new ABIs, a locked initial deployment and an operator-approved release. See the [current operating guide](remediation/README.md) before applying the older instructions below. Existing network manifests are historical.


The parent is [22e59535](https://github.com/SergeyBelets/CarbonCore/pull/5) on top of [a78767d0](https://github.com/SergeyBelets/CarbonCore/pull/4). Use a new, empty deployment. The public addresses already in this repository belong to earlier builds. No network has been migrated.

## Verify from a clean copy

Use Node 24, npm, Forge, Anvil, solc 0.8.33 and Google Chrome. Set CHROME_BIN if Chrome is outside its default path. Keep the system home directory available on macOS. Tests use an isolated browser profile. Initialize the pinned submodules in a Git checkout. The source distribution already includes the three pinned dependencies.

```sh
git submodule update --init
npm run verify
```

The check installs missing npm workspaces from the lockfile with install scripts disabled. It builds Solidity, compares 15 ABI exports, measures deployed and initcode templates with constructor arguments, checks deployment consistency, runs the Solidity and Node suites, type-checks all packages and builds the three frontend modes. The tests bind disposable Anvil nodes on loopback ports 18545, 18547 and 18548. Leave the local ports free. The first run may need a package cache, the npm registry and a Solidity compiler download. No live key, hosted RPC or paid service is required.

The command ends with 36 browser checks. Run them separately with `node frontend/test/run-forms.mjs`. The browser fixture renders real action forms with isolated wallet, request and index adapters. Its outputs must stay out of deployment builds. The name and quota tests in `relayer/test/business.test.ts` separately exercise the contracts on Anvil with a local stablecoin. Their three phases hold back four mined receipt responses. Twenty observations per route in each phase are a scheduling regression check. Set peak targets and verify them with anonymized operational measurements separately.

## Release constraints

1. **Issuance.** The owner submits a report after the start of the annual period. The territory VVB authorizes actual tonnes, a buffer and an exclusive verified-through time no later than chain time and period end. Accreditation is checked again on issue. Article 6 modes require the Admin attestation. One issue per territory period is allowed. A VVB can support an earlier crediting start with a nonzero basis for that validation. Preserve the PR #5 territory name rules, including the split-year suffix and the freeze at first issue.
2. **Permanent receipts.** Compare total supply plus historical retirements against actual tonnes in units of 10⁻¹⁸ t. The lock persists until coverage is confirmed. The current shortfall in whole tonnes is rounded up. The certificate displays the exact gap, a pinned block, the applied VVB decision and the original receipt separately. A gap above zero after all circulating tokens have been burned stays visible. No administrative override, compensating mint, automatic transfer freeze or forced revision of old receipts is provided.
3. **Name review pilot.** The independent territory VVB may append a confirmation, correction or dispute with a source commitment. A source must bind the external registry, entry, evidence revision and review scope. Attach only an organisation label and a commitment. The review label is limited to 256 bytes without ASCII control characters or leading/trailing spaces. Original receipts are immutable. Different wallet addresses alone cannot establish independence or identity. Obtain the registry owner's approval of the source, review and dispute process before enabling this pilot for real users.
4. **Sponsored calls.** Release the new policy, relayer, client and ABI together. See [the HTTP and recovery contract](../relayer/README.md). The signed request has one nonce, transaction and usage record. Keep the ID of an ambiguous operation. Reconcile by a read. Never silently change to a user-paid transaction. This does not assign a canonical business identity to new signatures or unrelated direct calls. For that purpose, the issuer must supply a primary event identifier and rules for independent identical operations, failover fencing and disputed records.
5. **Module changes.** Only initial registration is generic. Keep the same AddressBook, token implementation and trusted forwarder. The admin may replace a pristine issuance pair atomically or switch the reference facade to the very same ReferenceStore. Do not copy a populated registry, switch a single member of the pair, or point an old client at the new registry. There is no in-place upgrade for previous AddressBooks, policies or populated vintages.
6. **Prior incidents.** Reconcile each earlier quota charge against the original request, receipt, late execution and any previous refund. Require independent approval of any credit. No historical credit or real-world compensation is included.

## Rehearse a change

* Record the chain ID, pinned block hash, owner, active module addresses, forwarder, code and ABI fingerprints. Check the funding reserve and fee budget, expected initial issuance state, application endpoints and the deployment start block including initial ModuleSet events.
* For the issuance pair, use `contracts/script/deploy-issuance-modules.mjs` as described in [the contract guide](../contracts/README.md). Two preparations deploy new modules. The single final transaction checks both previous addresses and both pairs for any history. A rejected switch leaves the operating pair intact. Prepared contracts may remain unused. Stop and compare the manifest with the book after any interruption. Never repeat a broadcast on the basis of missing output.
* For reference data, read `store()` from the active registry and use it in the new facade constructor. Admin calls `replaceReferenceRegistry(expected, next)`. A rollback uses the same store and the newly active address as the expected one. The old facade cannot write while inactive. Recheck document types, treasury, onboarding and stablecoin flags after both changes.
* Reconcile all sponsorship rules by **target address**. Rules and quota buckets do not follow a replacement address. Do not reopen an extra daily allowance during a change. Switch at the UTC boundary or reconcile usage with the operator first.
* Update manifests only after checking the chain. Start with `node contracts/script/check-deployment.mjs <network>` after Admin acceptance. The check is read-only. Verify actual bytecode separately with the immutable addresses and constructor values of the specific release. The size report under `contracts/deployments-out` describes templates.
* Rebuild the Ponder schema from the original start block. Compare addresses, receipt count, totals, decisions, annotations and expiration at a shared height before and after a replay. On a local chain, pause only the index feed for one block, change the applied volume, then restore it. Check the old certificate in EN and FR throughout and settle the gap. Repeat with a one-unit retirement, more than 50 receipts, a reference switch and rollback and the three blocks around expiry.
* Require matching code, deployment manifest, Admin evidence, an independent replay and operator approval before admitting writes. Validate liveness, readiness, RPC health, one active signer, queue limits, recovery, backups and the applicable service objectives. Preserve a safe stop if the old and new states diverge.

## Traceability to the original findings

| IDs | Main implementation | Repeatable check |
|---|---|---|
| З16, З15 | VintageRegistry, IssuanceManager, seriesAt, certificate | CoverageAccounting, Continuity, VintageRegistry, lag and replay checks |
| З1, З14 | SponsorshipPolicy, shared metatx and result lookup | relay.test.ts, recovery-worker.ts, business.test.ts |
| З2, З4 | Admission, readiness and liveness | admission.test.ts, relay.test.ts and the five-route fixture |
| З3 | RetirementRegistry annotations and beneficiaryReview | BeneficiaryReviews and the two-language VVB forms |
| З11, З5, З6 | live block snapshots, expiration clock, keyset pagination | one block of lag, before/at/after expiry and 51 receipts |
| З8, З13, З10 | transaction pipeline, explicit fee consent and translated failures | browser form fixture in EN and FR |
| З12 | AddressBook, ReferenceStore and indexed module history | Continuity, deployment-check and replay |
| З9 | PR #5 names and prefix | IssuanceManager and two releases on Anvil |
| З7, З17 | isolated test harness and size checks | two fresh copies, generated ABI check and threshold tests |
