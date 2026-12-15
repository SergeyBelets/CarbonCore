# config

`config.js` is the single source of configuration for the whole platform: networks and chain ids, names of environment variables that carry RPC URLs and keys (never the values), Admin Safe per network, contract constructor parameters, relayer limits and CORS origins, frontend settings, module keys and role names.

`deployments.json` holds contract addresses per network. It is written only by `contracts/script/deploy.mjs`; do not edit it by hand.

Every application selects its network explicitly by name with `selectNetwork(name)`. There is no default network. Unknown names, missing deployments and unset values (`null`) throw.

Value that must still be filled in before the mainnet frontend build: `frontend.walletConnectProjectId`.

Mainnet endpoints: `api.carboncore.earth` (backend: `/rpc` proxy and document links), `relayer.carboncore.earth`, `indexer.carboncore.earth` (`/graphql`, `/status`). Each needs DNS and TLS pointing to its service.

Rules: no hardcoded addresses, URLs or keys elsewhere, no fallbacks, no mocks. Secrets come only from environment / AWS Secrets Manager.
