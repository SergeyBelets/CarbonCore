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
    tokenNamePrefix: "CarbonCore",
    tokenSymbolPrefix: "CCT",
    // deploy-when-cheap.mjs: how often the base fee is checked, the tip offered, and the max fee
    // per gas allowed during the deploy as a multiple of the target price (room for base-fee rises).
    gasPollSeconds: 60,
    // deploy-when-cheap.mjs stops after this many failed base-fee polls in a row (each failure is printed).
    gasPollMaxErrors: 30,
    priorityFeeGwei: "0.01",
    maxFeeMultiplier: 2,
    // deploy-capped.mjs: hard limit of the gas price (base fee + tip) and the tip inside it. Transactions wait
    // (after the first one, sent once the base fee is at or below startBaseFeeGwei) wait in the mempool while the base fee is above the limit. 0.001 gwei is the default minimum tip of a Geth block producer.
    cappedDeploy: { startBaseFeeGwei: "0.035", maxFeeGwei: "0.038", priorityFeeGwei: "0.001", pollSeconds: 12 },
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
      // Environment variable with the RPC URL of the indexer only (secret key indexerRpcUrl on the server).
      // A separate provider key, so the indexer backfill does not share the per-second limit with relayer and backend.
      indexerRpcUrlEnv: "CARBONCORE_MAINNET_INDEXER_RPC_URL",
      // Public RPC proxy of the CarbonCore backend used by the frontend. Must be set before the frontend build.
      rpcProxyUrl: "https://api.app.carboncore.earth/rpc",
      // Public endpoint of the CarbonCore backend (document upload links). Must be set before the frontend build.
      backendUrl: "https://api.app.carboncore.earth",
      // Public relayer endpoint used by the frontend. Must be set before the frontend build.
      relayerUrl: "https://relayer.app.carboncore.earth",
      // Public GraphQL endpoint of the indexer used by the frontend. Must be set before the frontend build.
      indexerUrl: "https://indexer.app.carboncore.earth/graphql",
      // Indexer status endpoint (indexed block), used to refresh the UI only after a transaction is indexed.
      indexerStatusUrl: "https://indexer.app.carboncore.earth/status",
      // Indexer database: "postgres" (connection string from indexer.databaseUrlEnv) or "pglite" (local files).
      indexerDatabase: "postgres",
      // Indexer RPC throughput. The provider limits credits per second (Infura free plan: about 500 credits/s,
      // eth_getLogs costs about 255), so the indexer spaces its requests evenly to stay below the limit.
      indexerRpcMaxRequestsPerSecond: 1,
      // Maximum block range of one eth_getLogs request of the indexer (Ponder ethGetLogsBlockRange).
      indexerEthGetLogsBlockRange: 5000,
      explorerUrl: "https://etherscan.io",
      // Public URL of the frontend built for this network (target of the network switch in the header).
      appUrl: "https://app.carboncore.earth",
    },
    sepolia: {
      chainId: 11155111,
      name: "Sepolia",
      // Rehearsal network.
      adminSafe: "0x5285B8c3c28e1C50D939Ab3e1ebBC739b80EBf80",
      rpcUrlEnv: "CARBONCORE_SEPOLIA_RPC_URL",
      indexerRpcUrlEnv: "CARBONCORE_SEPOLIA_INDEXER_RPC_URL",
      rpcProxyUrl: "https://api.testnet.carboncore.earth/rpc",
      backendUrl: "https://api.testnet.carboncore.earth",
      relayerUrl: "https://relayer.testnet.carboncore.earth",
      indexerUrl: "https://indexer.testnet.carboncore.earth/graphql",
      indexerStatusUrl: "https://indexer.testnet.carboncore.earth/status",
      indexerDatabase: "postgres",
      indexerRpcMaxRequestsPerSecond: 1,
      indexerEthGetLogsBlockRange: 5000,
      explorerUrl: "https://sepolia.etherscan.io",
      appUrl: "https://testnet.carboncore.earth",
    },
    anvil: {
      chainId: 31337,
      name: "Anvil",
      // Anvil default account #1 acts as the Admin Safe on the local node (account #0 deploys).
      adminSafe: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      rpcUrlEnv: "CARBONCORE_ANVIL_RPC_URL",
      // The local node serves every service.
      indexerRpcUrlEnv: "CARBONCORE_ANVIL_RPC_URL",
      rpcProxyUrl: "http://127.0.0.1:8788/rpc",
      backendUrl: "http://127.0.0.1:8788",
      relayerUrl: "http://127.0.0.1:8787",
      indexerUrl: "http://127.0.0.1:42069/graphql",
      indexerStatusUrl: "http://127.0.0.1:42069/status",
      indexerDatabase: "pglite",
      // The local node has no rate limit.
      indexerRpcMaxRequestsPerSecond: 100,
      indexerEthGetLogsBlockRange: 10000,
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
      mainnet: ["https://app.carboncore.earth"],
      sepolia: ["https://testnet.carboncore.earth"],
      anvil: ["http://localhost:5173", "http://127.0.0.1:5173"],
    },
    // Request bodies above this size are rejected.
    maxBodyBytes: 65536,
    // Forward requests that expire sooner than this are rejected, so they cannot expire in the mempool.
    minDeadlineSeconds: 120,
    // Gas limit of a forwarded call accepted by the relayer.
    maxCallGas: 3000000,
    // Local starting values. Confirm these budgets against production traffic and fees.
    capacity: 16,
    queueWaitMs: 5000,
    rpcTimeoutMs: 8000,
    receiptWaitMs: 60000,
    // These are polling intervals, never confirmation or finality thresholds.
    receiptLocal: { firstMs: 25, intervalMs: 200 },
    receiptNetwork: { firstMs: 250, intervalMs: 1000 },
    maxBlockAgeSeconds: 180,
    gasReserve: 250000,
  },

  backend: {
    // Environment variable with the listen port.
    portEnv: "CARBONCORE_BACKEND_PORT",
    allowedOrigins: {
      mainnet: ["https://app.carboncore.earth"],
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
    contentTypes: [
      "application/pdf", "image/png", "image/jpeg", "application/json", "application/geo+json", "application/zip",
      "application/vnd.google-earth.kml+xml", "application/vnd.google-earth.kmz",
    ],
    // Content type by file extension (lower case), used by the frontend instead of the browser-reported type:
    // browsers report an empty or generic type for these extensions.
    extensionContentTypes: {
      ".kml": "application/vnd.google-earth.kml+xml",
      ".kmz": "application/vnd.google-earth.kmz",
      ".geojson": "application/geo+json",
    },
  },

  indexer: {
    // Environment variable with the Postgres connection string (AWS Secrets Manager injects it).
    databaseUrlEnv: "CARBONCORE_INDEXER_DATABASE_URL",
    // RPC polling interval of the running indexer (Ponder's own default is 1 s, which burns RPC credits).
    pollingSeconds: 12,
    // On-demand mode (indexer/supervisor): Ponder runs only while the site is used. The supervisor listens on
    // the public indexer port, starts Ponder on the first request and stops it after idleStopMinutes without requests.
    idleStopMinutes: 10,
    // Requests wait at most this long for a waking indexer to catch up; then they fail with HTTP 503 while
    // Ponder keeps catching up (it is stopped only after idleStopMinutes without requests).
    wakeTimeoutSeconds: 900,
    // Port of the Ponder process behind the supervisor (inside the container).
    ponderPort: 42070,
    // Only requests with one of these Origin headers (the network's frontend) wake Ponder or keep it awake.
    // Other requests (bots, crawlers, monitors) get HTTP 503 while it sleeps and do not extend its idle time.
    wakeOrigins: {
      mainnet: ["https://app.carboncore.earth"],
      sepolia: ["https://testnet.carboncore.earth"],
      anvil: ["http://localhost:5173", "http://127.0.0.1:5173"],
    },
  },

  frontend: {
    // Reown (WalletConnect) Cloud project id. Must be set before the frontend build.
    walletConnectProjectId: "ca230d5821fee085023f434b11104402",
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

  // Single EC2 server (deploy/ec2): one Caddy (TLS, static frontends, reverse proxy) and one Postgres
  // shared by the per-network stacks (indexer, backend, relayer).
  hosting: {
    // Networks whose stacks run on the server; each needs a deployment and its public URLs set.
    networks: ["sepolia", "mainnet"],
    // Name of the AWS resources (instance, role, security group, Elastic IP tag).
    resourceName: "carboncore-server",
    // Ubuntu 24.04 LTS, resolved through the public SSM parameter of Canonical.
    amiParameter: "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id",
    instanceType: "t3.small",
    diskGb: 30,
    // Swap on the server so the frontend build fits in the instance memory.
    swapGb: 4,
    // Route 53 hosted zone that holds the public hostnames.
    dnsZone: "carboncore.earth",
    // Repository cloned on the server (public).
    repoUrl: "https://github.com/SergeyBelets/CarbonCore.git",
    repoBranch: "master",
    // Repository folder on the server.
    serverDir: "/opt/carboncore",
    // AWS region of the server and of its Secrets Manager secrets.
    awsRegion: "eu-north-1",
    // Secrets Manager secret of a network: secretPrefix + network name, JSON with keys rpcUrl and relayerPrivateKey.
    secretPrefix: "carboncore/",
    // Server directories: secretsDir is a tmpfs for env files built from the secrets at each start;
    // stateDir keeps the generated Postgres password.
    secretsDir: "/run/carboncore",
    stateDir: "/var/lib/carboncore",
    // Ports inside the containers (not published; only Caddy is reachable from outside).
    ports: { backend: 8788, relayer: 8787, indexer: 42069 },
    // Base images (Docker official images from the ECR Public mirror, which has no anonymous pull limit like Docker Hub).
    nodeImage: "public.ecr.aws/docker/library/node:24-slim",
    caddyImage: "public.ecr.aws/docker/library/caddy:2",
    postgresImage: "public.ecr.aws/docker/library/postgres:17",
    // Postgres role and database shared by the indexers (each network indexes into its own schema).
    postgresUser: "carboncore",
    postgresDatabase: "carboncore",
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
