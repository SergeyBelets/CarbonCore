# frontend

Vite + TypeScript, framework-free.

- `public/` — static assets (img migrated from main)
- `src/wallet` — EIP-6963 discovery + WalletConnect (Reown AppKit) on wagmi/viem: MetaMask, Rabby, Trust, Coinbase and others
- `src/contracts` — typed clients generated from `/abi`, addresses from `config`
- `src/metatx` — EIP-712 signing, submission to relayer
- `src/documents` — uploads to documents.carboncore.earth, hash stored on-chain
- `src/state` — in-memory state only (no localStorage / sessionStorage)
- `src/pages` — landing, economics, carbon-token, dashboard, territory, issuance, otc, retirement
- `src/styles` — CSS migrated from main (to be cleaned up)
