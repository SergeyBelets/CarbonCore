# relayer

Meta-transaction relayer. Accepts EIP-712 signed ERC-2771 forward requests from the frontend, checks them against `SponsorshipPolicy` on-chain, records the usage and submits them through the forwarder. The relayer pays the gas.

## Run

Node.js 22.18 or newer (runs TypeScript directly, no build step).

```
npm install            # from the repository root (npm workspaces)
CARBONCORE_NETWORK=mainnet \
CARBONCORE_MAINNET_RPC_URL=... \
CARBONCORE_RELAYER_PRIVATE_KEY=... \
CARBONCORE_RELAYER_PORT=8787 \
npm start -w relayer
```

Variable names come from `config/config.js` (`networks.<name>.rpcUrlEnv`, `relayer.privateKeyEnv`, `relayer.portEnv`). The key and RPC URL are injected from AWS Secrets Manager; they are never written to files. There are no defaults: a missing variable stops the start.

On start the relayer checks the RPC chain id and that its address is on the `SponsorshipPolicy` relayer allowlist (Admin: `setRelayer`). Otherwise it refuses to start.

## API

`POST /relay` with `{ request: { from, to, value, gas, deadline, data, signature }, tokenId }` (integers as decimal strings) returns `{ usageTxHash, txHash }`.

Checks, in order. A rejected request costs no gas.
1. Fields: `value` must be 0, `gas` 1..`relayer.maxCallGas`, `deadline` at least `relayer.minDeadlineSeconds` ahead.
2. `tokenId` (the ParticipantNFT profile charged for the call) is owned by `from`.
3. `Forwarder.verify`: signature, nonce, deadline, trusted target.
4. `SponsorshipPolicy.isSponsored(to, selector, tokenId)`: rule enabled, role, daily limit.
5. The call is simulated as the forwarder would make it; a revert returns the decoded custom error (HTTP 422).

Then `recordUsage` and `Forwarder.execute` are sent one after the other. Submissions are serialised, so nonces and daily counters never race.

`GET /health` returns `{ relayer, chainId }`. CORS is limited to `relayer.allowedOrigins.<network>`.

Errors: `{ error, message }` with HTTP 400 (invalid field), 401 (forwarder rejected), 403 (not sponsored, profile not owned, origin), 413, 422 (call reverts), 502 (chain error).

## Test

`npm test -w relayer` starts anvil, deploys the real contracts with `contracts/script/Deploy.s.sol` and exercises the relayer end to end. Requires `anvil` and `forge` on PATH.
