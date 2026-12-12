# CarbonCore.Earth

Blockchain registry for carbon credit creation, verification, issuance, trading and retirement on Ethereum Mainnet.

This `master` branch is a clean rewrite. The previous code base is archived in branch `main`.

| Path | Purpose |
|---|---|
| `config/` | single configuration source |
| `contracts/` | Solidity modules, tests, deploy scripts |
| `relayer/` | meta-transaction relayer |
| `indexer/` | Ponder indexer, GraphQL read API |
| `backend/` | RPC proxy and document upload / KYC links |
| `scripts/dev/` | local development tools (anvil only) |
| `frontend/` | web3 frontend for all wallets |
| `abi/` | generated ABIs |
| `shared/` | TypeScript shared by relayer and frontend (EIP-712 forward request) |
| `docs/` | documentation |
| `.github/workflows/` | CI |

JavaScript packages are npm workspaces: run `npm install` in the repository root.

Development rules: no browser storage in our code (wallet session excepted), no hardcoding outside config, no mocks, no fallbacks.

License: proprietary, Copyright (c) 2026 CarbonCore. All rights reserved. See [LICENSE](LICENSE).
