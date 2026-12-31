// Indexer configuration. Network name from CARBONCORE_NETWORK; RPC URL from the variable named by
// networks.<name>.indexerRpcUrlEnv; everything else from config/config.js.

import { createConfig, factory } from "ponder";
import { custom, getAbiItem, http, type Transport } from "viem";
import {
  AddressBookAbi,
  InvoiceManagerAbi,
  IssuanceManagerAbi,
  OTCMarketAbi,
  ParticipantNFTAbi,
  ReferenceRegistryAbi,
  RetirementRegistryAbi,
  RoleRegistryAbi,
  SponsorshipPolicyAbi,
  StandardsRegistryAbi,
  TerritoryRegistryAbi,
  VintageRegistryAbi,
  VintageTokenAbi,
} from "../abi/index.ts";
import { config, required, selectNetwork } from "../config/config.js";

const networkName = required(process.env.CARBONCORE_NETWORK, "environment variable CARBONCORE_NETWORK");
const network = selectNetwork(networkName);
const d = network.deployment;
const rpc = required(process.env[network.indexerRpcUrlEnv], `environment variable ${network.indexerRpcUrlEnv}`);
const chain = "registry";

// RPC transport that spaces requests evenly at no more than maxRequestsPerSecond. Ponder 0.18 ignores its own
// (deprecated) maxRequestsPerSecond and never goes below 3 requests/s, which exceeds the per-second credit limit
// of providers such as Infura (HTTP 429). Requests wait here, in order, before they are sent.
function rateLimitedHttp(url: string, maxRequestsPerSecond: number): Transport {
  if (!Number.isFinite(maxRequestsPerSecond) || maxRequestsPerSecond <= 0) {
    throw new Error(`config: networks.${networkName}.indexerRpcMaxRequestsPerSecond must be a positive number`);
  }
  const intervalMs = 1000 / maxRequestsPerSecond;
  let nextSlot = 0; // shared by every client Ponder creates from this transport
  return (params) => {
    const inner = http(url)(params);
    return custom({
      async request(args) {
        const now = Date.now();
        const slot = Math.max(now, nextSlot);
        nextSlot = slot + intervalMs;
        if (slot > now) await new Promise((resolve) => setTimeout(resolve, slot - now));
        return inner.request(args);
      },
    })(params);
  };
}

const maxRequestsPerSecond = required(network.indexerRpcMaxRequestsPerSecond, `networks.${networkName}.indexerRpcMaxRequestsPerSecond`);
const ethGetLogsBlockRange = required(network.indexerEthGetLogsBlockRange, `networks.${networkName}.indexerEthGetLogsBlockRange`);
if (!Number.isInteger(ethGetLogsBlockRange) || ethGetLogsBlockRange <= 0) {
  throw new Error(`config: networks.${networkName}.indexerEthGetLogsBlockRange must be a positive integer`);
}
const startBlock = d.startBlock;

const database =
  network.indexerDatabase === "postgres"
    ? {
        kind: "postgres" as const,
        connectionString: required(process.env[config.indexer.databaseUrlEnv], `environment variable ${config.indexer.databaseUrlEnv}`),
      }
    : { kind: "pglite" as const, directory: `.ponder/${networkName}` };

export default createConfig({
  database,
  chains: {
    [chain]: {
      id: network.chainId,
      rpc: rateLimitedHttp(rpc, maxRequestsPerSecond),
      pollingInterval: config.indexer.pollingSeconds * 1000,
      ethGetLogsBlockRange,
    },
  },
  // Contract status expires on the first *block* strictly after validUntil.
  blocks: { RegistryClock: { chain, startBlock, interval: 1 } },
  contracts: {
    AddressBook: { chain, abi: AddressBookAbi, address: d.addressBook, startBlock },
    ParticipantNFT: { chain, abi: ParticipantNFTAbi, address: d.participantNft, startBlock },
    RoleRegistry: { chain, abi: RoleRegistryAbi, address: d.roleRegistry, startBlock },
    // Follow every address linked by the book. Handlers below also check the active
    // slot in log order, including a switch and rollback within a single block.
    ReferenceRegistry: {
      chain, abi: ReferenceRegistryAbi, startBlock,
      address: factory({
        address: d.addressBook, event: getAbiItem({ abi: AddressBookAbi, name: "ModuleSet" }), parameter: "current",
      }),
    },
    StandardsRegistry: { chain, abi: StandardsRegistryAbi, address: d.standardsRegistry, startBlock },
    TerritoryRegistry: { chain, abi: TerritoryRegistryAbi, address: d.territoryRegistry, startBlock },
    VintageRegistry: { chain, abi: VintageRegistryAbi, address: d.vintageRegistry, startBlock },
    InvoiceManager: { chain, abi: InvoiceManagerAbi, address: d.invoiceManager, startBlock },
    IssuanceManager: { chain, abi: IssuanceManagerAbi, address: d.issuanceManager, startBlock },
    RetirementRegistry: { chain, abi: RetirementRegistryAbi, address: d.retirementRegistry, startBlock },
    OTCMarket: { chain, abi: OTCMarketAbi, address: d.otcMarket, startBlock },
    SponsorshipPolicy: { chain, abi: SponsorshipPolicyAbi, address: d.sponsorshipPolicy, startBlock },
    VintageToken: {
      chain,
      abi: VintageTokenAbi,
      address: factory({
        address: d.issuanceManager,
        event: getAbiItem({ abi: IssuanceManagerAbi, name: "VintageIssued" }),
        parameter: "token",
      }),
      startBlock,
    },
  },
});
