# indexer

Ponder indexer of the CarbonCore registry. Serves a read-only GraphQL API used by the frontend for every list (territories, vintages, invoices, orders, retirements, profiles, roles, reference data, activity history). No ID enumeration loops anywhere.

Every entity is re-read from its contract (at the event block) after each event that touches it, so rows always equal on-chain state. Vintage tokens are discovered from `IssuanceManager.VintageIssued` (factory pattern); balances are tracked per holder.

## Run

Node.js 22.18 or newer.

```
npm install                       # repository root (npm workspaces)
CARBONCORE_NETWORK=mainnet \
CARBONCORE_MAINNET_RPC_URL=... \
CARBONCORE_INDEXER_DATABASE_URL=postgres://... \
npm start -w indexer -- --port 42069
```

The network, start block and addresses come from `config/config.js` and `config/deployments.json`. Database: `networks.<name>.indexerDatabase` (`postgres` on AWS, `pglite` files for local development). No defaults: a missing variable stops the start.

GraphQL: `POST /graphql` (CORS open, read-only). Health: `GET /health`, `GET /ready`.

## Local development

```
anvil
node contracts/script/deploy.mjs local -- --private-key <anvil key 0>
cast send <addressBook> "acceptOwnership()" --private-key <anvil key 1>
CARBONCORE_LOCAL_RPC_URL=http://127.0.0.1:8545 node scripts/dev/seed-local.ts   # full lifecycle with real contracts
CARBONCORE_NETWORK=local CARBONCORE_LOCAL_RPC_URL=http://127.0.0.1:8545 npm run dev -w indexer
```

`scripts/dev/seed-local.ts` runs only against the `local` network.
