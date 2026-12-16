// Indexer configuration. Network name from CARBONCORE_NETWORK; everything else from config/config.js.

import { createConfig, factory } from "ponder";
import { getAbiItem } from "viem";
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
const rpc = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const chain = "registry";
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
  chains: { [chain]: { id: network.chainId, rpc, pollingInterval: config.indexer.pollingSeconds * 1000 } },
  contracts: {
    AddressBook: { chain, abi: AddressBookAbi, address: d.addressBook, startBlock },
    ParticipantNFT: { chain, abi: ParticipantNFTAbi, address: d.participantNft, startBlock },
    RoleRegistry: { chain, abi: RoleRegistryAbi, address: d.roleRegistry, startBlock },
    ReferenceRegistry: { chain, abi: ReferenceRegistryAbi, address: d.referenceRegistry, startBlock },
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
