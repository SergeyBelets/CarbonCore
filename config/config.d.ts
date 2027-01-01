// Type declarations for config.js (the configuration itself lives only in config.js).

type Address = `0x${string}`;

export interface NetworkConfig {
  chainId: number;
  name: string;
  adminSafe: Address | null;
  rpcUrlEnv: string;
  indexerRpcUrlEnv: string;
  rpcProxyUrl: string | null;
  relayerUrl: string | null;
  backendUrl: string | null;
  indexerUrl: string | null;
  indexerStatusUrl: string | null;
  indexerDatabase: "postgres" | "pglite";
  indexerRpcMaxRequestsPerSecond: number;
  indexerEthGetLogsBlockRange: number;
  explorerUrl: string | null;
  appUrl: string;
}

export interface Deployment {
  chainId: number;
  startBlock: number;
  deployer: Address;
  forwarder: Address;
  addressBook: Address;
  participantNft: Address;
  roleRegistry: Address;
  referenceRegistry: Address;
  standardsRegistry: Address;
  territoryRegistry: Address;
  vintageRegistry: Address;
  invoiceManager: Address;
  vintageTokenImplementation: Address;
  issuanceManager: Address;
  retirementRegistry: Address;
  otcMarket: Address;
  sponsorshipPolicy: Address;
}

export interface SelectedNetwork extends NetworkConfig {
  name: string;
  deployment: Deployment;
}

export declare const config: {
  project: { name: string };
  contracts: {
    forwarderName: string;
    participantNftName: string;
    participantNftSymbol: string;
    tokenNamePrefix: string;
    tokenSymbolPrefix: string;
    gasPollSeconds: number;
    gasPollMaxErrors: number;
    priorityFeeGwei: string;
    maxFeeMultiplier: number;
    cappedDeploy: { startBaseFeeGwei: string; maxFeeGwei: string; priorityFeeGwei: string; pollSeconds: number };
  };
  networks: Record<string, NetworkConfig>;
  relayer: {
    privateKeyEnv: string;
    portEnv: string;
    allowedOrigins: Record<string, string[]>;
    maxBodyBytes: number;
    minDeadlineSeconds: number;
    maxCallGas: number;
    capacity: number;
    queueWaitMs: number;
    rpcTimeoutMs: number;
    receiptWaitMs: number;
    receiptLocal: { firstMs: number; intervalMs: number };
    receiptNetwork: { firstMs: number; intervalMs: number };
    maxBlockAgeSeconds: number;
    gasReserve: number;
  };
  backend: {
    portEnv: string;
    allowedOrigins: Record<string, string[]>;
    maxBodyBytes: number;
    rpcMethods: string[];
    rpcMaxBatch: number;
  };
  documents: {
    bucket: string;
    region: string | null;
    publicBaseUrl: string;
    publicPrefix: string;
    kycPrefix: string;
    uploadUrlTtlSeconds: number;
    kycDownloadUrlTtlSeconds: number;
    maxSizeBytes: number;
    signatureMaxAgeSeconds: number;
    contentTypes: string[];
    extensionContentTypes: Record<string, string>;
  };
  indexer: {
    databaseUrlEnv: string;
    pollingSeconds: number;
    idleStopMinutes: number;
    wakeTimeoutSeconds: number;
    ponderPort: number;
    wakeOrigins: Record<string, string[]>;
  };
  frontend: {
    walletConnectProjectId: string | null;
    locales: string[];
    defaultLocale: string;
    metaTxDeadlineSeconds: number;
    confirmations: number;
    indexerWaitSeconds: number;
    switchNetworks: string[];
  };
  hosting: {
    networks: string[];
    resourceName: string;
    amiParameter: string;
    instanceType: string;
    diskGb: number;
    swapGb: number;
    dnsZone: string;
    repoUrl: string;
    repoBranch: string;
    serverDir: string;
    awsRegion: string;
    secretPrefix: string;
    secretsDir: string;
    stateDir: string;
    ports: { backend: number; relayer: number; indexer: number };
    nodeImage: string;
    caddyImage: string;
    postgresImage: string;
    postgresUser: string;
    postgresDatabase: string;
  };
  moduleKeys: Record<string, string>;
  roles: { proponent: string; expert: string; buyer: string };
};

export declare function selectNetwork(name: string, options?: { requireDeployment?: boolean }): SelectedNetwork;
export declare function required<T>(value: T | null | undefined, path: string): T;
