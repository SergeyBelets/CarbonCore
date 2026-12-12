# contracts

Solidity sources, tests and deploy scripts (Foundry). Target network: Ethereum Mainnet.

- `src/access` — Roles, UserNFT (transferable identity NFT, no PII on-chain)
- `src/registry` — StandardsRegistry, TerritoryRegistry (single state machine)
- `src/billing` — InvoiceManager (invoices issued by Admin and Expert)
- `src/issuance` — IssuanceFactory, VintageToken (ERC-20 per territory and vintage, 1 token = 1 tCO2e, locked buffer)
- `src/retirement` — RetirementRegistry
- `src/market` — OTC
- `src/metatx` — ERC-2771 Forwarder, SponsorshipPolicy (set by Admin)
- `src/upgrade` — upgradeability scaffold, disabled by default
- `src/interfaces` — I*.sol for every module
- `test/unit`, `test/statemachine`, `test/invariant`, `test/integration`
- `script` — Deploy, ConfigureRoles, WriteConfig (writes addresses into `config/config.js`)

Out of scope: Government role, CommentManager, split/merge/extend, Mock USD, InsuranceManager (external optional module).
