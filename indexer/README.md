# indexer

> The follow-up build uses a controlled AddressBook, new ABIs, a locked initial deployment and an operator-approved release. See the [current operating guide](../docs/remediation/README.md) before applying the older instructions below. Existing network manifests are historical.


Ponder indexer of the CarbonCore registry. Serves a read-only GraphQL API used by the frontend for every list (territories, vintages, invoices, orders, retirements, profiles, roles, reference data, activity history). No ID enumeration loops anywhere.

The API reflects the last indexed block. The application reads current balances and coverage from a pinned network block and labels lag. Rebuild the schema for this release. The deployment start block must include the first AddressBook registrations. Replay every ModuleSet in log order, reference data changes, issued token events, transfers, burns and retirements. The block clock applies territory expiration strictly after validUntil. Keep beneficiary reviews separate from original retirements and check both with a clean replay before admitting writes.

## Run

Node.js 22.18 or newer.

```
npm install                       # repository root (npm workspaces)
CARBONCORE_NETWORK=mainnet \
CARBONCORE_MAINNET_INDEXER_RPC_URL=... \
CARBONCORE_INDEXER_DATABASE_URL=postgres://... \
npm start -w indexer -- --port 42069
```

The network, start block and addresses come from `config/config.js` and `config/deployments.json`. Database: `networks.<name>.indexerDatabase` (`postgres` on AWS, `pglite` files for local development). The RPC URL is read from the variable named by `networks.<name>.indexerRpcUrlEnv`, separate from the URL of backend and relayer. No defaults: a missing variable stops the start.

GraphQL: `POST /graphql` (CORS open, read-only). Health: `GET /health`, `GET /ready`.

## On-demand mode (server)

On the server the indexer runs behind `supervisor/main.ts` (`npm run supervise -- --schema <name> --port <public port>`). The supervisor listens on the public port and starts `ponder start` on the first request. Requests wait until Ponder is ready, for at most `indexer.wakeTimeoutSeconds`; after that they get HTTP 503, while Ponder keeps catching up (it is stopped only when idle). Only requests whose `Origin` is listed in `indexer.wakeOrigins.<network>` (the frontend) wake Ponder or count as activity; other clients get HTTP 503 while it sleeps. The supervisor stops Ponder after `indexer.idleStopMinutes` without requests from the site. While nobody uses the site, the indexer makes no RPC calls. On the next wake Ponder resumes from its checkpoint in Postgres. While running it polls the chain every `indexer.pollingSeconds` (Ponder's own default is 1 s). RPC requests are spaced to at most `networks.<name>.indexerRpcMaxRequestsPerSecond` (the provider's per-second credit limit, e.g. Infura answers HTTP 429 above it), and one `eth_getLogs` covers at most `networks.<name>.indexerEthGetLogsBlockRange` blocks.

## Local development

```
anvil
node contracts/script/deploy.mjs anvil -- --private-key <anvil key 0>
cast send <addressBook> "acceptOwnership()" --private-key <anvil key 1>
CARBONCORE_ANVIL_RPC_URL=http://127.0.0.1:8545 node scripts/dev/seed-anvil.ts   # full lifecycle with real contracts
CARBONCORE_NETWORK=anvil CARBONCORE_ANVIL_RPC_URL=http://127.0.0.1:8545 npm run dev -w indexer
```

`scripts/dev/seed-anvil.ts` runs only against the `anvil` network.
