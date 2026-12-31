// Typed contract handles: addresses only from config/deployments.json, ABIs only from /abi.

import { createPublicClient, http, type Abi, type Address } from "viem";
import * as abis from "../../../abi/index.ts";
import { config, deployment, rpcUrl } from "../env.ts";
import { chain } from "../wallet/wallet.ts";

export const publicClient = createPublicClient({
  chain, transport: http(rpcUrl, { batch: { batchSize: config.backend.rpcMaxBatch }, timeout: 8000, retryCount: 0 }),
});

/// All custom errors of the platform, appended to every ABI so nested reverts decode by name.
export const errorAbi = Object.values(abis)
  .flat()
  .filter((item) => (item as { type: string }).type === "error") as unknown as Abi;

export const contracts = {
  participantNft: { address: deployment.participantNft, abi: abis.ParticipantNFTAbi },
  roleRegistry: { address: deployment.roleRegistry, abi: abis.RoleRegistryAbi },
  referenceRegistry: { address: deployment.referenceRegistry, abi: abis.ReferenceRegistryAbi },
  standardsRegistry: { address: deployment.standardsRegistry, abi: abis.StandardsRegistryAbi },
  territoryRegistry: { address: deployment.territoryRegistry, abi: abis.TerritoryRegistryAbi },
  vintageRegistry: { address: deployment.vintageRegistry, abi: abis.VintageRegistryAbi },
  invoiceManager: { address: deployment.invoiceManager, abi: abis.InvoiceManagerAbi },
  issuanceManager: { address: deployment.issuanceManager, abi: abis.IssuanceManagerAbi },
  retirementRegistry: { address: deployment.retirementRegistry, abi: abis.RetirementRegistryAbi },
  otcMarket: { address: deployment.otcMarket, abi: abis.OTCMarketAbi },
  sponsorshipPolicy: { address: deployment.sponsorshipPolicy, abi: abis.SponsorshipPolicyAbi },
  addressBook: { address: deployment.addressBook, abi: abis.AddressBookAbi },
  forwarder: { address: deployment.forwarder, abi: abis.ERC2771ForwarderAbi },
} as const;

export type ContractName = keyof typeof contracts;

/// ABIs of contracts without a fixed address (vintage token clones, stablecoins).
export const tokenAbis = { vintageToken: abis.VintageTokenAbi, erc20: abis.IERC20MetadataAbi } as const;

export function contractAt(name: ContractName): { address: Address; abi: Abi } {
  return contracts[name] as unknown as { address: Address; abi: Abi };
}
