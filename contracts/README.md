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

Toolchain: Foundry, solc 0.8.33, OpenZeppelin Contracts 5.6.1, forge-std 1.18.0.

## Status

| Module | State |
|---|---|
| `interfaces/` | all modules drafted |
| `upgrade/AddressBook` | implemented, tested |
| `registry/TerritoryRegistry` | implemented, tested (`test/statemachine` covers every status × action, including forbidden ones) |
| other modules | not started |

`test/utils/TestDoubles.sol` holds test-only stand-ins for modules that do not exist yet. They live only under `test/` and are never deployed.
