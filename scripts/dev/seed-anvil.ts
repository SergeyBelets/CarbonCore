// Local development only: drives the real contracts on anvil through the whole lifecycle so the
// indexer and the frontend have data to show. Refuses to run on any chain other than the "anvil" network.
//
// Usage: CARBONCORE_ANVIL_RPC_URL=http://127.0.0.1:8545 node scripts/dev/seed-anvil.ts
// Requires: `node contracts/script/deploy.mjs anvil ...`, the Admin Safe acceptOwnership, `forge build`.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createPublicClient,
  createTestClient,
  createWalletClient,
  defineChain,
  http,
  keccak256,
  parseUnits,
  stringToHex,
  toFunctionSelector,
  type Abi,
  type Address,
  type Hex,
} from "viem";
import { privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import * as abis from "../../abi/index.ts";
import { config, required, selectNetwork } from "../../config/config.js";

const network = selectNetwork("anvil");
const d = network.deployment;
const rpcUrl = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const chain = defineChain({
  id: network.chainId,
  name: network.name,
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [rpcUrl] } },
});
const publicClient = createPublicClient({ chain, transport: http(rpcUrl) });
const testClient = createTestClient({ chain, mode: "anvil", transport: http(rpcUrl) });
if ((await publicClient.getChainId()) !== network.chainId) throw new Error("Not the anvil chain");

// Anvil deterministic development keys.
const keys = {
  admin: "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d",
  relayer: "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a",
  proponent: "0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6",
  vvb: "0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a",
  buyer: "0x8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba",
  expert: "0x92db14e403b83dfe3df233f83dfa3a0d7096f21ca9b0d6d6b8d88b2b4ec1564e",
} as const satisfies Record<string, Hex>;
const acc = Object.fromEntries(Object.entries(keys).map(([k, v]) => [k, privateKeyToAccount(v)])) as Record<keyof typeof keys, PrivateKeyAccount>;

const role = (name: string) => keccak256(stringToHex(name));
const PROPONENT = role(config.roles.proponent);
const EXPERT = role(config.roles.expert);
const BUYER = role(config.roles.buyer);
const ZERO32 = `0x${"0".repeat(64)}` as Hex;
const h = (label: string) => keccak256(stringToHex(label));
const DAY = 86400n;

async function tx(who: PrivateKeyAccount, address: Address, abi: Abi, functionName: string, args: unknown[] = []) {
  const wallet = createWalletClient({ chain, transport: http(rpcUrl), account: who });
  const { request, result } = await publicClient.simulateContract({ account: who, address, abi, functionName, args } as never);
  const hash = await wallet.writeContract(request as never);
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error(`${functionName} reverted`);
  console.log(`  ${functionName}`);
  return result as unknown;
}

async function now(): Promise<bigint> {
  return (await publicClient.getBlock()).timestamp;
}

console.log("Test stablecoin (local only)");
const artifact = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "../../contracts/out/TestStablecoin.sol/TestStablecoin.json"), "utf8"));
const deployer = createWalletClient({ chain, transport: http(rpcUrl), account: acc.admin });
const usdHash = await deployer.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode.object });
const usd = (await publicClient.waitForTransactionReceipt({ hash: usdHash })).contractAddress as Address;
await tx(acc.admin, usd, artifact.abi, "mint", [acc.buyer.address, parseUnits("1000000", 6)]);
await tx(acc.admin, usd, artifact.abi, "mint", [acc.proponent.address, parseUnits("100000", 6)]);

console.log("Admin reference data");
await tx(acc.admin, d.referenceRegistry, abis.ReferenceRegistryAbi, "setTreasury", [acc.admin.address]);
await tx(acc.admin, d.referenceRegistry, abis.ReferenceRegistryAbi, "setIssuanceLeadTime", [60n * DAY]);
await tx(acc.admin, d.referenceRegistry, abis.ReferenceRegistryAbi, "setStablecoin", [usd, true]);
for (const [id, name] of [[1n, "Territory geometry"], [2n, "Land title"], [10n, "Project design document"]] as const) {
  await tx(acc.admin, d.referenceRegistry, abis.ReferenceRegistryAbi, "setDocumentType", [id, true, name]);
}
await tx(acc.admin, d.referenceRegistry, abis.ReferenceRegistryAbi, "setOnboardingDocumentTypes", [[1n, 2n]]);
await tx(acc.admin, d.standardsRegistry, abis.StandardsRegistryAbi, "setStandard", [1n, true, "Example Standard", [10n]]);
await tx(acc.admin, d.standardsRegistry, abis.StandardsRegistryAbi, "setMethodology", [1n, 100n, true, "Example Methodology"]);
await tx(acc.admin, d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "setRelayer", [acc.relayer.address, true]);
for (const [target, sig] of [
  [d.participantNft, "updateProfile(uint256,bytes32,string)"],
  [d.roleRegistry, "applyForRole(uint256,bytes32,bytes32)"],
  [d.territoryRegistry, "addDocument(uint256,uint256,bytes32,string)"],
] as const) {
  await tx(acc.admin, d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "setRule", [target, toFunctionSelector(sig), { enabled: true, role: ZERO32, dailyLimit: 10 }]);
}

console.log("Profiles and roles");
const profiles: Record<string, bigint> = {};
for (const name of ["proponent", "vvb", "buyer", "expert"] as const) {
  profiles[name] = (await tx(acc[name], d.participantNft, abis.ParticipantNFTAbi, "createProfile", [h(`kyc:${name}`), `${config.documents.publicBaseUrl}/${config.documents.publicPrefix}profiles/${name}.json`])) as bigint;
}
for (const [name, r] of [["proponent", PROPONENT], ["buyer", BUYER], ["expert", EXPERT], ["proponent", BUYER]] as const) {
  await tx(acc[name], d.roleRegistry, abis.RoleRegistryAbi, "applyForRole", [profiles[name], r, h(`application:${name}`)]);
  await tx(acc.admin, d.roleRegistry, abis.RoleRegistryAbi, "approveRole", [profiles[name], r]);
}
await tx(acc.vvb, d.roleRegistry, abis.RoleRegistryAbi, "applyForAccreditation", [profiles.vvb, 1n, h("accreditation")]);
await tx(acc.admin, d.roleRegistry, abis.RoleRegistryAbi, "approveAccreditation", [profiles.vvb, 1n]);

console.log("Territory to VALIDATED");
const T = d.territoryRegistry;
const territoryId = (await tx(acc.proponent, T, abis.TerritoryRegistryAbi, "createTerritory", [profiles.proponent, h("geometry")])) as bigint;
for (const type of [1n, 2n]) {
  await tx(acc.proponent, T, abis.TerritoryRegistryAbi, "addDocument", [territoryId, type, h(`doc:${type}`), `${config.documents.publicBaseUrl}/${config.documents.publicPrefix}doc-${type}.pdf`]);
}
await tx(acc.proponent, T, abis.TerritoryRegistryAbi, "submit", [territoryId]);
const invoiceId = (await tx(acc.admin, d.invoiceManager, abis.InvoiceManagerAbi, "issueOnboardingInvoice", [territoryId, usd, parseUnits("1000", 6), h("invoice")])) as bigint;
await tx(acc.proponent, usd, artifact.abi, "approve", [d.invoiceManager, parseUnits("1000", 6)]);
await tx(acc.proponent, d.invoiceManager, abis.InvoiceManagerAbi, "payWithStablecoin", [invoiceId, parseUnits("1000", 6)]);
await tx(acc.proponent, T, abis.TerritoryRegistryAbi, "addDocument", [territoryId, 10n, h("doc:pdd"), `${config.documents.publicBaseUrl}/${config.documents.publicPrefix}pdd.pdf`]);
await tx(acc.proponent, T, abis.TerritoryRegistryAbi, "requestValidation", [territoryId, profiles.vvb, 1n]);
await tx(acc.vvb, T, abis.TerritoryRegistryAbi, "acceptValidation", [territoryId]);
await tx(acc.vvb, T, abis.TerritoryRegistryAbi, "validate", [territoryId, 100n, 0, (await now()) + 3n * 365n * DAY, true, h("validation")]);

console.log("Expert invoice");
await tx(acc.expert, d.invoiceManager, abis.InvoiceManagerAbi, "issueExpertInvoice", [profiles.expert, profiles.proponent, territoryId, usd, parseUnits("250", 6), h("expert-invoice")]);

console.log("Vintage on actual results and issuance");
const V = d.vintageRegistry;
const periodStart = ((await publicClient.readContract({ address: T, abi: abis.TerritoryRegistryAbi, functionName: "getTerritory", args: [territoryId] })) as { validFrom: bigint }).validFrom;
await testClient.increaseTime({ seconds: 86400 });
await testClient.mine({ blocks: 1 });
const vintageId = (await tx(acc.proponent, V, abis.VintageRegistryAbi, "submitReport", [territoryId, periodStart, h("results"), `${config.documents.publicBaseUrl}/${config.documents.publicPrefix}results.pdf`])) as bigint;
await tx(acc.vvb, d.issuanceManager, abis.IssuanceManagerAbi, "setTerritoryName", [territoryId, "Example Area"]);
await tx(acc.vvb, V, abis.VintageRegistryAbi, "startVerification", [vintageId]);
await tx(acc.vvb, V, abis.VintageRegistryAbi, "authorize", [vintageId, 10000n, 1000, await now()]);
const token = (await tx(acc.proponent, d.issuanceManager, abis.IssuanceManagerAbi, "issue", [vintageId])) as Address;

console.log("OTC");
const amount = (t: bigint) => t * 10n ** 18n;
await tx(acc.proponent, token, abis.VintageTokenAbi, "approve", [d.otcMarket, amount(3000n)]);
const params = (kind: number, settlement: number, tonnes: bigint, counterparty = 0n) => ({
  sellerTokenId: profiles.proponent, kind, settlement, vintageToken: token, amount: amount(tonnes), stablecoin: settlement === 0 ? usd : "0x0000000000000000000000000000000000000000", pricePerToken: parseUnits("12", 6), counterpartyTokenId: counterparty,
});
const marketOrder = (await tx(acc.proponent, d.otcMarket, abis.OTCMarketAbi, "createOrder", [params(0, 0, 2000n)])) as bigint;
await tx(acc.proponent, d.otcMarket, abis.OTCMarketAbi, "createOrder", [params(1, 1, 500n, profiles.buyer)]);
await tx(acc.proponent, d.otcMarket, abis.OTCMarketAbi, "createOrder", [params(0, 1, 500n)]);
await tx(acc.buyer, usd, artifact.abi, "approve", [d.otcMarket, parseUnits("100000", 6)]);
await tx(acc.buyer, d.otcMarket, abis.OTCMarketAbi, "fill", [marketOrder, profiles.buyer, amount(1500n)]);
await tx(acc.buyer, d.otcMarket, abis.OTCMarketAbi, "createRfq", [profiles.buyer, token, amount(800n), h("rfq")]);

console.log("Ex-post: monitoring after the period");
const v = (await publicClient.readContract({ address: V, abi: abis.VintageRegistryAbi, functionName: "getVintage", args: [vintageId] })) as { periodEnd: bigint };
await testClient.setNextBlockTimestamp({ timestamp: BigInt(v.periodEnd) + 1n });
await testClient.mine({ blocks: 1 });
await tx(acc.proponent, V, abis.VintageRegistryAbi, "submitMonitoringReport", [vintageId, h("monitoring"), `${config.documents.publicBaseUrl}/${config.documents.publicPrefix}monitoring.pdf`]);
await tx(acc.vvb, V, abis.VintageRegistryAbi, "verifyMonitoring", [vintageId, 10000n]);

console.log("Retirement");
await tx(acc.buyer, d.retirementRegistry, abis.RetirementRegistryAbi, "retire", [profiles.buyer, token, amount(100n), "Example Organisation", h("purpose")]);

console.log(`\nSeeded: territory ${territoryId}, vintage ${vintageId}, token ${token}, test stablecoin ${usd}`);
console.log(`Profiles: ${JSON.stringify(Object.fromEntries(Object.entries(profiles).map(([k, v]) => [k, v.toString()])))}`);
