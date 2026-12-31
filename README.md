# CarbonCore.Earth

Blockchain registry for carbon credit creation, verification, issuance, trading and retirement on Ethereum Mainnet.

This local candidate applies seven follow-up controls to the PR #5 build over PR #4. It requires a fresh deployment with writes locked by default. Existing public addresses in the configuration are historical. See [the operating guide and approval requirements](docs/remediation/README.md) before any deployment. The older [PR #5 notes](docs/pr5-fixes.md) describe the baseline only.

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

Run `npm run verify` from the repository root with Node 24, Foundry, solc 0.8.33, Chrome and the pinned Solidity dependencies. A fresh copy installs the JavaScript workspaces from the lockfile.

Development rules: no browser storage in our code (wallet session excepted), no hardcoding outside config, no mocks, no fallbacks.

License: proprietary, Copyright (c) 2026 CarbonCore. All rights reserved. See [LICENSE](LICENSE).
