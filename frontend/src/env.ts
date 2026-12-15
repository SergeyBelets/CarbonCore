// Network and endpoints of this build. The Vite mode is the network name from config/config.js
// (`vite --mode anvil`, `vite build --mode mainnet`); there is no default network.

import { config, required, selectNetwork } from "../../config/config.js";

// Key of the network in config.networks (network.name is its display name).
export const networkKey = import.meta.env.MODE;
export const network = selectNetwork(networkKey);
export const deployment = network.deployment;
export const rpcUrl = required(network.rpcProxyUrl, `networks.${network.name}.rpcProxyUrl`);
export const relayerUrl = required(network.relayerUrl, `networks.${network.name}.relayerUrl`);
export const backendUrl = required(network.backendUrl, `networks.${network.name}.backendUrl`);
export const indexerUrl = required(network.indexerUrl, `networks.${network.name}.indexerUrl`);
export const indexerStatusUrl = required(network.indexerStatusUrl, `networks.${network.name}.indexerStatusUrl`);
export const walletConnectProjectId = required(config.frontend.walletConnectProjectId, "frontend.walletConnectProjectId");
export { config };
