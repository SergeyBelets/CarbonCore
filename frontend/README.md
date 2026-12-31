# frontend

> The follow-up build uses a controlled AddressBook, new ABIs, a locked initial deployment and an operator-approved release. See the [current operating guide](../docs/remediation/README.md) before applying the older instructions below. Existing network manifests are historical.


Vite + TypeScript, framework-free. Reown AppKit on `@wagmi/core` + `viem`.

- `src/wallet`: EIP-6963 discovery (MetaMask, Rabby, Coinbase, Trust, OKX, Brave) plus WalletConnect v2 (mobile wallets, Ledger Live, Safe). Only the network from the build mode is accepted. On another chain every action is blocked and a switch is offered. A change of account or chain, or a disconnect, resets all state.
- `src/contracts` uses the network manifest and generated ABIs. Check compatibility, simulate, confirm any paid path and sign. Preserve the hash at network confirmation. An index failure leaves a read-only retry.
- `src/metatx`: EIP-712 ForwardRequest signing, relayer submission, and the sponsorship check that shows who pays gas.
- `src/documents`: SHA-256 in the browser → wallet-signed upload link from the backend → PUT to the bucket → hash on-chain. Viewing re-hashes the downloaded file. KYC files open through short-lived links.
- `src/data` reads history via GraphQL and verifies current balances, coverage and receipt details directly from a pinned block. Certificate links and `#/result/<id>` are read-only.
- `src/state` uses process memory only. Save the tracking link or hash before closing a pending operation. The site cannot recover an unknown ID from a closed tab.
- `src/pages`: public (landing, registry, territory, vintage, certificate check); profile and roles; Proponent; VVB; Expert; Admin; OTC; Retirement.
- `src/i18n`: EN and FR. A missing key throws.
- `src/ui`: DOM helpers and contract-action forms generated from the ABI.

## Run

```
npm install                                   # repository root
npm run dev -w frontend                       # vite --mode anvil (local stack, see indexer/README.md)
npm run build -w frontend                     # vite build --mode mainnet
npm run check:storage -w frontend             # our code never touches browser storage
npm run check:i18n -w frontend                # EN/FR keys complete
```

The Vite mode is the network name from `config/config.js`. There is no default. A mainnet build needs `rpcProxyUrl`, `backendUrl`, `relayerUrl`, `indexerUrl`, `indexerStatusUrl` and `frontend.walletConnectProjectId` filled in. The documents bucket must allow CORS `PUT` and `GET` from the frontend origin.

Browser storage: our code never uses it, and CI checks that. The only exception is the internal wallet session of wagmi / AppKit / WalletConnect.
