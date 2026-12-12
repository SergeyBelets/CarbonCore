// Backend entry point. Network name from CARBONCORE_NETWORK; everything else from config/config.js.
// The upstream RPC URL comes only from the environment; S3 credentials from the AWS runtime role.

import { S3Client } from "@aws-sdk/client-s3";
import { createPublicClient, defineChain, http } from "viem";
import { config, required, selectNetwork } from "../../config/config.js";
import { createApp } from "./app.ts";

const networkName = required(process.env.CARBONCORE_NETWORK, "environment variable CARBONCORE_NETWORK");
const network = selectNetwork(networkName);
const upstreamRpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const port = Number(required(process.env[config.backend.portEnv], `environment variable ${config.backend.portEnv}`));
if (!Number.isInteger(port) || port <= 0 || port > 65535) throw new Error(`Invalid port ${port}`);
const region = required(config.documents.region, "documents.region");

const chain = defineChain({
  id: network.chainId,
  name: network.name,
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [upstreamRpcUrl] } },
});
const publicClient = createPublicClient({ chain, transport: http(upstreamRpcUrl) });
const chainId = await publicClient.getChainId();
if (chainId !== network.chainId) throw new Error(`RPC chainId ${chainId} does not match configured ${network.chainId}`);

createApp({
  chainId: network.chainId,
  upstreamRpcUrl,
  rpcMethods: config.backend.rpcMethods,
  rpcMaxBatch: config.backend.rpcMaxBatch,
  allowedOrigins: required(config.backend.allowedOrigins[networkName], `backend.allowedOrigins.${networkName}`),
  maxBodyBytes: config.backend.maxBodyBytes,
  documents: config.documents,
  deployment: network.deployment,
  publicClient,
  s3: new S3Client({ region }),
  now: () => Math.floor(Date.now() / 1000),
}).listen(port, () => {
  console.log(`CarbonCore backend on ${network.name} listening on :${port}`);
});
