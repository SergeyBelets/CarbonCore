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
