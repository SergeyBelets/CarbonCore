# contracts

> The follow-up build uses a controlled AddressBook, new ABIs, a locked initial deployment and an operator-approved release. See the [current operating guide](../docs/remediation/README.md) before applying the older instructions below. Existing network manifests are historical.


Solidity sources, tests and deploy scripts (Foundry). Target network: Ethereum Mainnet.

- `src/access` — ParticipantNFT (transferable ERC-721 identity, not soulbound; any number of profiles per address; actions are performed on behalf of a selected tokenId; no PII on-chain), RoleRegistry
- `src/registry` — ReferenceRegistry, StandardsRegistry, TerritoryRegistry, VintageRegistry
- `src/billing` — InvoiceManager (invoices issued by Admin and Expert)
- `src/issuance` — IssuanceManager, VintageToken (ERC-20 per territory and vintage, 1 token = 1 tCO2e, decimals 18, locked buffer)
- `src/retirement` — RetirementRegistry
- `src/market` — OTCMarket
- `src/metatx` — ERC-2771 Forwarder, SponsorshipPolicy (set by Admin)
- `src/upgrade` — AddressBook, ERC-7201 storage; proxy disabled
- `src/interfaces` — I*.sol for every module
- `test/unit`, `test/statemachine`, `test/invariant`, `test/integration`
- `script` — Deploy, ConfigureRoles, WriteConfig (writes addresses into `config/config.js`)

Out of scope: Government role, CommentManager, split/merge/extend, Mock USD, InsuranceManager (external optional module).

## Build and test

```sh
git submodule update --init --recursive
cd contracts
forge build
forge test
```

Toolchain: Foundry, solc 0.8.33, OpenZeppelin Contracts and Contracts Upgradeable 5.6.1 (upgradeable flavour only for the VintageToken clone initializer), forge-std 1.18.0.

## Deploy

```
forge build
node script/deploy.mjs <network> -- <forge wallet options>   # e.g. mainnet -- --ledger
node script/export-abi.mjs                                     # refresh /abi
```

`deploy.mjs` takes every parameter from `config/config.js`, runs `script/Deploy.s.sol` and writes the addresses to `config/deployments.json` (it refuses to overwrite an existing network without `--replace`). The RPC URL comes from the environment variable named in the config.

`Deploy.s.sol` deploys the forwarder, the AddressBook and all modules, registers the modules and starts the two-step hand-over of the AddressBook to the Admin Safe. Until the Safe calls `acceptOwnership()` the deployer remains Admin. Reference data (treasury, stablecoins, issuance lead time, document types, standards, sponsorship rules, relayers) is then set by the Admin Safe.

### Deploy when gas is cheap

```
CARBONCORE_MAINNET_RPC_URL=... node script/deploy-when-cheap.mjs mainnet 0.03 <keystore name> [--replace]
node script/check-deployment.mjs mainnet
```

`deploy-when-cheap.mjs` asks the password of the Foundry keystore `~/.foundry/keystores/<keystore name>` once (create it with `cast wallet import <name> --interactive`), checks it and the chain id, then polls the base fee every `contracts.gasPollSeconds`. When base fee + `contracts.priorityFeeGwei` is at or below the target (in gwei) it runs `deploy.mjs` with max fee = target × `contracts.maxFeeMultiplier` and the configured tip. The password lives only in a 0600 temporary file that is removed on exit. Run it inside `tmux` or `screen` so it survives a closed terminal.

`check-deployment.mjs` is read-only: it verifies the module registry, the Admin, the forwarder of every module and the token implementation.

## Status

| Module | State |
|---|---|
| `interfaces/` | all modules drafted |
| `upgrade/AddressBook` | implemented, tested |
| `access/ParticipantNFT` | implemented, tested |
| `access/RoleRegistry` | implemented, tested (full status x action matrix) |
| `registry/ReferenceRegistry` | implemented, tested |
| `registry/StandardsRegistry` | implemented, tested |
| `registry/TerritoryRegistry` | implemented, tested (full status x action matrix, invariants) |
| `billing/InvoiceManager` | implemented, tested (full status x action matrix) |
| `registry/VintageRegistry` | implemented, tested (full status x action matrix) |
| `issuance/IssuanceManager`, `issuance/VintageToken` | implemented, tested |
| `retirement/RetirementRegistry` | implemented, tested |
| `market/OTCMarket` | implemented, tested (fiat status x action matrix) |
| `metatx/SponsorshipPolicy` | implemented, tested |
| `script/Deploy.s.sol` | implemented, tested (`test/deploy`, anvil) |
| End-to-end lifecycle | `test/integration/FullLifecycle.t.sol` |

Tests use only real contracts. The local ERC-20 fixture in `test/utils/TestStablecoin.sol` is used on disposable test chains only.

## License

Proprietary, see `/LICENSE`. SPDX identifier: `LicenseRef-CarbonCore-Proprietary`.

## Deploying with a gas price limit

`script/deploy-capped.mjs` deploys all contracts and never pays more than `contracts.cappedDeploy.maxFeeGwei` (base fee and tip together). It starts once the base fee is at or below `startBaseFeeGwei` and sends the transactions one by one. While the base fee is above the limit, the current transaction waits.

```
cast wallet import <keystore name> --interactive                                          # once
node script/deploy-capped.mjs <network> <keystore name>                                   # simulation
node script/deploy-capped.mjs <network> <keystore name> --broadcast --replace             # waits and deploys
node script/check-deployment.mjs <network>
```

After an interruption run the same command again: it continues from the first transaction that is not mined. Keep `deployments-out/<network>-capped.json` until the end and send nothing else from the deployer wallet. Raising the limit by at least 10% in the config replaces the waiting transaction. Stopping the script does not cancel a transaction that is already in the mempool.

On restart the script checks receipts for all mined steps before signing the next one. If a receipt is missing, verify the RPC view and the deployer's transaction history. If the configured limit is below the fee cap of a saved pending signature, the script stops before resubmitting it. The original signed transaction may still be mined at its original limit. Check its status before changing the limit again.

If interrupted after saving the deployment entry, rerun the original command. A matching entry and a complete set of receipts allow the script to finish archiving the plan without submitting any further transactions. Keep the plan private and run only one deploy process per wallet and checkout.

## Replacing VintageRegistry and IssuanceManager

`script/deploy-issuance-modules.mjs` deploys a new `VintageRegistry` and `IssuanceManager` (with the token name prefix from `config/config.js`) and registers them as a pair on a compatible fresh deployment. The signer must be the Admin. Any vintage, crediting-start decision or territory name keeps the existing pair in place. The original PR #4 and #5 AddressBooks cannot run this procedure. See [the release checklist](../docs/pr5-fixes.md).

```
node script/deploy-issuance-modules.mjs <network> -- <wallet options> --sender <admin>              # simulation
node script/deploy-issuance-modules.mjs <network> -- <wallet options> --sender <admin> --broadcast  # two deployments and one atomic switch
node script/check-deployment.mjs <network>
```

The script verifies the chain, the manifest and active modules before preparing the change and again before recording the new pair. Reconcile addresses and policy targets, replay the index, verify the release and publish matching ABI, config, backend, relayer and frontend together. No previous token or receipt is migrated by this script.
