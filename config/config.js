// CarbonCore single configuration source.
// Rules: no addresses, URLs or keys anywhere else; no defaults; secrets are never stored here,
// only the names of the environment variables that carry them.
// Contract addresses are written to ./deployments.json by contracts/script/deploy.mjs.

import deployments from "./deployments.json" with { type: "json" };

export const config = {
  project: {
    name: "CarbonCore",
    documentsBucket: "documents.carboncore.earth",
  },

  // Constructor parameters of the contracts, used by the deploy script.
  contracts: {
    forwarderName: "CarbonCoreForwarder",
    participantNftName: "CarbonCore Participant",
    participantNftSymbol: "CCP",
    tokenNamePrefix: "CarbonCore Territory ",
    tokenSymbolPrefix: "CCT",
  },

  // Every application selects one network explicitly by name (see selectNetwork).
  networks: {
    mainnet: {
      chainId: 1,
      name: "Ethereum",
      // Admin Safe that becomes the AddressBook owner. Must be set before the mainnet deploy.
      adminSafe: null,
      // Environment variable with the RPC URL used by the deploy script and the relayer (never the URL itself).
      rpcUrlEnv: "CARBONCORE_MAINNET_RPC_URL",
      // Public RPC proxy of the CarbonCore backend used by the frontend. Must be set before the frontend build.
      rpcProxyUrl: null,
      // Public relayer endpoint used by the frontend. Must be set before the frontend build.
      relayerUrl: null,
      // Public GraphQL endpoint of the indexer used by the frontend. Must be set before the frontend build.
      indexerUrl: null,
      // Indexer database: "postgres" (connection string from indexer.databaseUrlEnv) or "pglite" (local files).
      indexerDatabase: "postgres",
      explorerUrl: "https://etherscan.io",
    },
    local: {
      chainId: 31337,
      name: "Anvil",
      // Anvil default account #1 acts as the Admin Safe on the local node (account #0 deploys).
      adminSafe: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      rpcUrlEnv: "CARBONCORE_LOCAL_RPC_URL",
      rpcProxyUrl: "http://127.0.0.1:8545",
      relayerUrl: "http://127.0.0.1:8787",
      indexerUrl: "http://127.0.0.1:42069/graphql",
      indexerDatabase: "pglite",
      explorerUrl: null,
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
      local: ["http://localhost:5173", "http://127.0.0.1:5173"],
    },
    // Request bodies above this size are rejected.
    maxBodyBytes: 65536,
    // Forward requests that expire sooner than this are rejected, so they cannot expire in the mempool.
    minDeadlineSeconds: 120,
    // Gas limit of a forwarded call accepted by the relayer.
    maxCallGas: 3000000,
  },

  indexer: {
    // Environment variable with the Postgres connection string (AWS Secrets Manager injects it).
    databaseUrlEnv: "CARBONCORE_INDEXER_DATABASE_URL",
  },

  frontend: {
    // Reown (WalletConnect) Cloud project id. Must be set before the frontend build.
    walletConnectProjectId: null,
    locales: ["en", "fr"],
    defaultLocale: "en",
    // Lifetime of a signed meta-transaction; must exceed relayer.minDeadlineSeconds.
    metaTxDeadlineSeconds: 600,
    // Confirmations awaited before a transaction is shown as final.
    confirmations: 1,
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
