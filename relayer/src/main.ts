// Relayer entry point. Network name comes from CARBONCORE_NETWORK; everything else from config/config.js.
// Secrets (private key, RPC URL) come only from the environment variables named in the config.

import { createPublicClient, createWalletClient, defineChain, http } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { config, required, selectNetwork } from "../../config/config.js";
import { monitor, type RelayContext } from "./relay.ts";
import { createRelayServer } from "./server.ts";
import { openControls } from "./policy.ts";

const networkName = required(process.env.CARBONCORE_NETWORK, "environment variable CARBONCORE_NETWORK");
const network = selectNetwork(networkName);
const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const privateKey = required(process.env[config.relayer.privateKeyEnv], `environment variable ${config.relayer.privateKeyEnv}`);
const port = Number(required(process.env[config.relayer.portEnv], `environment variable ${config.relayer.portEnv}`));
if (!Number.isInteger(port) || port <= 0 || port > 65535) throw new Error(`Invalid port ${port}`);
const allowedOrigins = required(config.relayer.allowedOrigins[networkName], `relayer.allowedOrigins.${networkName}`);

const chain = defineChain({
  id: network.chainId,
  name: network.name,
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [rpcUrl] } },
});
const account = privateKeyToAccount(privateKey as `0x${string}`);
const controls = openControls(required(process.env.CARBONCORE_RELAY_POLICY, "CARBONCORE_RELAY_POLICY"),
  required(process.env.CARBONCORE_LEDGER, "CARBONCORE_LEDGER"), network.deployment, account.address);
const transport = http(rpcUrl, { timeout: config.relayer.rpcTimeoutMs, retryCount: 0, fetchFn: controls.rpc.fetch });

const ctx: RelayContext = {
  controls,
  publicClient: createPublicClient({ chain, transport, cacheTime: 0 }),
  walletClient: createWalletClient({ chain, transport, account }),
  deployment: network.deployment,
  limits: { minDeadlineSeconds: config.relayer.minDeadlineSeconds, maxCallGas: config.relayer.maxCallGas },
};

// No overlapping runs. Keep live and result lookups available while paid work is paused.
let lastSignal = 0;
async function watch() {
  try {
    await monitor(ctx);
    for (const msg of controls.treasury.status().signals) {
      if (Number(msg.seq) <= lastSignal) continue;
      lastSignal = Number(msg.seq);
      console.warn(JSON.stringify({ event: "relay-budget", chainId: chain.id, ...msg }));
    }
  } catch {
    // An unreliable ledger requires supervision. Stop the signer, never recreate the file here.
    console.error("Relay ledger unavailable");
    process.exit(1);
  }
  setTimeout(watch, controls.monitorMs).unref();
}
void watch();
createRelayServer(ctx, { allowedOrigins, maxBodyBytes: config.relayer.maxBodyBytes }).listen(port, () => {
  console.log(`CarbonCore relayer ${account.address} on ${network.name} listening on :${port}`);
});
