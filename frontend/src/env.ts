// Network and endpoints of this build. The Vite mode is the network name from config/config.js
// (`vite --mode local`, `vite build --mode mainnet`); there is no default network.

import { config, required, selectNetwork } from "../../config/config.js";

export const network = selectNetwork(import.meta.env.MODE);
export const deployment = network.deployment;
export const rpcUrl = required(network.rpcProxyUrl, `networks.${network.name}.rpcProxyUrl`);
export const relayerUrl = required(network.relayerUrl, `networks.${network.name}.relayerUrl`);
export const walletConnectProjectId = required(config.frontend.walletConnectProjectId, "frontend.walletConnectProjectId");
export { config };
