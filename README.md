# CarbonCore.Earth

Blockchain registry for carbon credit creation, verification, issuance, trading and retirement on Ethereum Mainnet.

This `master` branch is a clean rewrite. The previous code base is archived in branch `main`.

| Path | Purpose |
|---|---|
| `config/` | single configuration source |
| `contracts/` | Solidity modules, tests, deploy scripts |
| `relayer/` | meta-transaction relayer |
| `frontend/` | web3 frontend for all wallets |
| `abi/` | generated ABIs |
| `docs/` | documentation |
| `.github/workflows/` | CI |

Development rules: no browser storage in our code (wallet session excepted), no hardcoding outside config, no mocks, no fallbacks.

License: proprietary, Copyright (c) 2026 CarbonCore. All rights reserved. See [LICENSE](LICENSE).
