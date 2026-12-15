// CarbonCore single configuration source.
// Rules: no addresses, URLs or keys anywhere else; no defaults; secrets are never stored here,
// only the names of the environment variables that carry them.
// Contract addresses are written to ./deployments.json by contracts/script/deploy.mjs.

import deployments from "./deployments.json" with { type: "json" };

export const config = {
  project: {
    name: "CarbonCore",
  },

  // Constructor parameters of the contracts, used by the deploy script.
  contracts: {
    forwarderName: "CarbonCoreForwarder",
    participantNftName: "CarbonCore Participant",
    participantNftSymbol: "CCP",
    tokenNamePrefix: "CarbonCore Territory ",
    tokenSymbolPrefix: "CCT",
    // deploy-when-cheap.mjs: how often the base fee is checked, the tip offered, and the max fee
    // per gas allowed during the deploy as a multiple of the target price (room for base-fee rises).
    gasPollSeconds: 60,
    priorityFeeGwei: "0.01",
    maxFeeMultiplier: 2,
  },

  // Every application selects one network explicitly by name (see selectNetwork).
  networks: {
    mainnet: {
      chainId: 1,
      name: "Ethereum",
      // Admin wallet that owns the AddressBook (personal wallet or Safe). The deploy may be sent from it.
      adminSafe: "0x5285B8c3c28e1C50D939Ab3e1ebBC739b80EBf80",
      // Environment variable with the RPC URL used by the deploy script and the relayer (never the URL itself).
      rpcUrlEnv: "CARBONCORE_MAINNET_RPC_URL",
      // Public RPC proxy of the CarbonCore backend used by the frontend. Must be set before the frontend build.
      rpcProxyUrl: "https://api.carboncore.earth/rpc",
      // Public endpoint of the CarbonCore backend (document upload links). Must be set before the frontend build.
      backendUrl: "https://api.carboncore.earth",
      // Public relayer endpoint used by the frontend. Must be set before the frontend build.
      relayerUrl: "https://relayer.carboncore.earth",
      // Public GraphQL endpoint of the indexer used by the frontend. Must be set before the frontend build.
      indexerUrl: "https://indexer.carboncore.earth/graphql",
      // Indexer status endpoint (indexed block), used to refresh the UI only after a transaction is indexed.
      indexerStatusUrl: "https://indexer.carboncore.earth/status",
      // Indexer database: "postgres" (connection string from indexer.databaseUrlEnv) or "pglite" (local files).
      indexerDatabase: "postgres",
      explorerUrl: "https://etherscan.io",
      // Public URL of the frontend built for this network (target of the network switch in the header).
      appUrl: "https://carboncore.earth",
    },
    sepolia: {
      chainId: 11155111,
      name: "Sepolia",
      // Rehearsal network.
      adminSafe: "0x5285B8c3c28e1C50D939Ab3e1ebBC739b80EBf80",
      rpcUrlEnv: "CARBONCORE_SEPOLIA_RPC_URL",
      rpcProxyUrl: "https://api.testnet.carboncore.earth/rpc",
      backendUrl: "https://api.testnet.carboncore.earth",
      relayerUrl: "https://relayer.testnet.carboncore.earth",
      indexerUrl: "https://indexer.testnet.carboncore.earth/graphql",
      indexerStatusUrl: "https://indexer.testnet.carboncore.earth/status",
      indexerDatabase: "postgres",
      explorerUrl: "https://sepolia.etherscan.io",
      appUrl: "https://testnet.carboncore.earth",
    },
    anvil: {
      chainId: 31337,
      name: "Anvil",
      // Anvil default account #1 acts as the Admin Safe on the local node (account #0 deploys).
      adminSafe: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      rpcUrlEnv: "CARBONCORE_ANVIL_RPC_URL",
      rpcProxyUrl: "http://127.0.0.1:8788/rpc",
      backendUrl: "http://127.0.0.1:8788",
      relayerUrl: "http://127.0.0.1:8787",
      indexerUrl: "http://127.0.0.1:42069/graphql",
      indexerStatusUrl: "http://127.0.0.1:42069/status",
      indexerDatabase: "pglite",
      explorerUrl: null,
      appUrl: "http://localhost:5173",
    },
  },

  relayer: {
    // Environment variable with the relayer private key (AWS Secrets Manager injects it).
    privateKeyEnv: "CARBONCORE_RELAYER_PRIVATE_KEY",
    // Environment variable with the listen port.
    portEnv: "CARBONCORE_RELAYER_PORT",
    // Origins allowed to call the relayer (CORS), per network.
    allowedOrigins: {
      mainnet: ["https://carboncore.earth"],
      sepolia: ["https://testnet.carboncore.earth"],
      anvil: ["http://localhost:5173", "http://127.0.0.1:5173"],
    },
    // Request bodies above this size are rejected.
    maxBodyBytes: 65536,
    // Forward requests that expire sooner than this are rejected, so they cannot expire in the mempool.
    minDeadlineSeconds: 120,
    // Gas limit of a forwarded call accepted by the relayer.
    maxCallGas: 3000000,
  },

  backend: {
    // Environment variable with the listen port.
    portEnv: "CARBONCORE_BACKEND_PORT",
    allowedOrigins: {
      mainnet: ["https://carboncore.earth"],
      sepolia: ["https://testnet.carboncore.earth"],
      anvil: ["http://localhost:5173", "http://127.0.0.1:5173"],
    },
    maxBodyBytes: 262144,
    // JSON-RPC methods the public proxy forwards; everything else is refused.
    rpcMethods: [
      "eth_chainId", "eth_blockNumber", "eth_call", "eth_estimateGas", "eth_gasPrice", "eth_maxPriorityFeePerGas",
      "eth_feeHistory", "eth_getBalance", "eth_getCode", "eth_getTransactionCount", "eth_getBlockByNumber",
      "eth_getBlockByHash", "eth_getTransactionByHash", "eth_getTransactionReceipt", "eth_getStorageAt", "net_version",
    ],
    rpcMaxBatch: 20,
  },

  documents: {
    bucket: "documents.carboncore.earth",
    // AWS region of the bucket. Must be set before the backend starts. Credentials come from the AWS runtime role.
    region: "eu-north-1",
    // Public base URL of documents (the URI stored on-chain is publicBaseUrl + "/" + key).
    publicBaseUrl: "https://documents.carboncore.earth",
    // Key prefixes: public-by-link documents and private KYC documents.
    publicPrefix: "documents/",
    kycPrefix: "kyc/",
    uploadUrlTtlSeconds: 300,
    kycDownloadUrlTtlSeconds: 120,
    maxSizeBytes: 52428800,
    // A wallet-signed request older than this is refused.
    signatureMaxAgeSeconds: 300,
    contentTypes: ["application/pdf", "image/png", "image/jpeg", "application/json", "application/geo+json", "application/zip"],
  },

  indexer: {
    // Environment variable with the Postgres connection string (AWS Secrets Manager injects it).
    databaseUrlEnv: "CARBONCORE_INDEXER_DATABASE_URL",
  },

  frontend: {
    // Reown (WalletConnect) Cloud project id. Must be set before the frontend build.
    walletConnectProjectId: "4c2024b3625cdceac3e3c30c9e87b2a4",
    locales: ["en", "fr"],
    defaultLocale: "en",
    // Lifetime of a signed meta-transaction; must exceed relayer.minDeadlineSeconds.
    metaTxDeadlineSeconds: 600,
    // Confirmations awaited before a transaction is shown as final.
    confirmations: 1,
    // How long the UI waits for the indexer to reach a confirmed transaction before reporting an error.
    indexerWaitSeconds: 60,
    // Networks offered by the network switch in the header (each needs networks.<name>.appUrl).
    switchNetworks: ["mainnet", "sepolia"],
  },

  // AddressBook keys and role identifiers mirror contracts/src/libraries.
  moduleKeys: {
    participantNft: "CarbonCore.ParticipantNFT",
    roleRegistry: "CarbonCore.RoleRegistry",
    referenceRegistry: "CarbonCore.ReferenceRegistry",
    standardsRegistry: "CarbonCore.StandardsRegistry",
    territoryRegistry: "CarbonCore.TerritoryRegistry",
    vintageRegistry: "CarbonCore.VintageRegistry",
    invoiceManager: "CarbonCore.InvoiceManager",
    issuanceManager: "CarbonCore.IssuanceManager",
    retirementRegistry: "CarbonCore.RetirementRegistry",
    otcMarket: "CarbonCore.OTCMarket",
    sponsorshipPolicy: "CarbonCore.SponsorshipPolicy",
  },
  roles: {
    proponent: "CarbonCore.Role.PROPONENT",
    expert: "CarbonCore.Role.EXPERT",
    buyer: "CarbonCore.Role.BUYER",
  },
};

/// Returns the network config with its deployment. Throws on an unknown name or a missing deployment.
export function selectNetwork(name, { requireDeployment = true } = {}) {
  const network = config.networks[name];
  if (!network) throw new Error(`Unknown network "${name}". Known: ${Object.keys(config.networks).join(", ")}`);
  const deployment = deployments[name];
  if (requireDeployment && !deployment) throw new Error(`No deployment for network "${name}" in config/deployments.json`);
  if (deployment && deployment.chainId !== network.chainId) {
    throw new Error(`Deployment chainId ${deployment.chainId} does not match network "${name}" chainId ${network.chainId}`);
  }
  return { name, ...network, deployment };
}

/// Returns a config value, throwing when it is null or undefined (no silent defaults).
export function required(value, path) {
  if (value === null || value === undefined) throw new Error(`config: ${path} is not set`);
  return value;
}
