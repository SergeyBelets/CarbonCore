// Relayer entry point. Network name comes from CARBONCORE_NETWORK; everything else from config/config.js.
// Secrets (private key, RPC URL) come only from the environment variables named in the config.

import { createPublicClient, createWalletClient, defineChain, http } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { config, required, selectNetwork } from "../../config/config.js";
import { assertReady, type RelayContext } from "./relay.ts";
import { createRelayServer } from "./server.ts";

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
const transport = http(rpcUrl);
const account = privateKeyToAccount(privateKey as `0x${string}`);

const ctx: RelayContext = {
  publicClient: createPublicClient({ chain, transport }),
  walletClient: createWalletClient({ chain, transport, account }),
  deployment: network.deployment,
  limits: { minDeadlineSeconds: config.relayer.minDeadlineSeconds, maxCallGas: config.relayer.maxCallGas },
};

await assertReady(ctx, network.chainId);
createRelayServer(ctx, { allowedOrigins, maxBodyBytes: config.relayer.maxBodyBytes }).listen(port, () => {
  console.log(`CarbonCore relayer ${account.address} on ${network.name} listening on :${port}`);
});
