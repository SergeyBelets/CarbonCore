# contracts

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

Tests use only real contracts. The single test-only contract is `test/utils/TestStablecoin.sol`, a local ERC-20 in place of a mainnet stablecoin; it is never deployed.

## License

Proprietary, see `/LICENSE`. SPDX identifier: `LicenseRef-CarbonCore-Proprietary`.
