// Event handlers. Each entity is re-read from its contract after every event that touches it
// (the client is pinned to the event block), so the read model always equals on-chain state.

import { ponder, type Context } from "ponder:registry";
import * as schema from "ponder:schema";
import { and, asc, eq, lt, replaceBigInts } from "ponder";
import { zeroHash, erc20Abi, keccak256, stringToHex, type Address, type Hex } from "viem";
import { packet, type Packet } from "../../shared/packet.ts";
import { config } from "../../config/config.js";

type Block = { number: bigint; timestamp: bigint };

async function logActivity(
  context: Context,
  event: { id: string; log: Packet; args: unknown; block: Block; transaction: { hash: Hex } },
  contract: string,
  name: string,
  subjectId: string | null,
) {
  await context.db.insert(schema.activity).values({
    packet: packet(event.log, event.transaction.hash, event.block.number),
    id: event.id,
    contract,
    event: name,
    subjectId,
    args: replaceBigInts(event.args as object, (v) => v.toString()),
    blockNumber: event.block.number,
    timestamp: event.block.timestamp,
    txHash: event.transaction.hash,
  });
}

ponder.on("AddressBook:WritesLocked", async ({ event, context }) => {
  const row = { epoch: event.args.epoch, open: false, evidence: zeroHash, height: event.block.number, blockHash: event.block.hash };
  await context.db.insert(schema.writeGate).values({ id: event.log.address, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "AddressBook", "WritesLocked", "release:" + event.args.epoch);
});

ponder.on("AddressBook:WritesOpened", async ({ event, context }) => {
  const row = { epoch: event.args.epoch, open: true, evidence: event.args.evidenceHash,
    height: event.block.number, blockHash: event.block.hash };
  await context.db.insert(schema.writeGate).values({ id: event.log.address, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "AddressBook", "WritesOpened", "release:" + event.args.epoch);
});

ponder.on("AddressBook:OperationConsumed", async ({ event, context }) => {
  await context.db.insert(schema.completedOperation).values({
    id: event.args.key, height: event.block.number, txHash: event.transaction.hash,
  });
  await logActivity(context, event, "AddressBook", "OperationConsumed", "operation:" + event.args.key);
});

const REFERENCE = keccak256(stringToHex(config.moduleKeys.referenceRegistry));
ponder.on("AddressBook:ModuleSet", async ({ event, context }) => {
  const { key, current } = event.args;
  const row = { current, fromBlock: event.block.number, blockHash: event.block.hash };
  await context.db.insert(schema.moduleSlot).values({ id: key, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "AddressBook", "ModuleSet", `module:${key}`);
});

async function activeReference(context: Context, address: Address) {
  const slot = await context.db.find(schema.moduleSlot, { id: REFERENCE });
  if (!slot) throw new Error("Missing reference history. Reindex from the AddressBook deployment block.");
  return slot.current.toLowerCase() === address.toLowerCase();
}

const VALIDATED = 10;
const EXPIRED = 11;
const clockId = { id: "territory" };
async function trackExpiry(context: Context, until: bigint) {
  const scheduled = await context.db.find(schema.expiryClock, clockId);
  if (!scheduled || until < scheduled.next) {
    await context.db.insert(schema.expiryClock).values({ ...clockId, next: until }).onConflictDoUpdate({ next: until });
  }
}

// Skip SQL scans and RPC calls on ordinary blocks. A renewal can leave an early
// alarm. Recheck the stored status and date before expiring any row.
ponder.on("RegistryClock:block", async ({ event, context }) => {
  const scheduled = await context.db.find(schema.expiryClock, clockId);
  if (!scheduled || event.block.timestamp <= scheduled.next) return;
  const t = schema.territory;
  const due = await context.db.sql.select({ id: t.id }).from(t)
    .where(and(eq(t.status, VALIDATED), lt(t.validUntil, event.block.timestamp)));
  for (const { id } of due) {
    await context.db.update(t, { id }).set({ status: EXPIRED, updatedAt: event.block.timestamp });
  }
  const [following] = await context.db.sql.select({ until: t.validUntil }).from(t)
    .where(eq(t.status, VALIDATED)).orderBy(asc(t.validUntil)).limit(1);
  if (following) await context.db.update(schema.expiryClock, clockId).set({ next: following.until });
  else await context.db.delete(schema.expiryClock, clockId);
});

// ---------------------------------------------------------------- refreshers

async function refreshTerritory(context: Context, territoryId: bigint, block: Block) {
  const t = await context.client.readContract({
    abi: context.contracts.TerritoryRegistry.abi,
    address: context.contracts.TerritoryRegistry.address as Address,
    functionName: "getTerritory",
    args: [territoryId],
  });
  if (t.status === VALIDATED) await trackExpiry(context, BigInt(t.validUntil));
  const row = {
    proponentTokenId: t.proponentTokenId,
    status: t.status,
    geometryHash: t.geometryHash,
    documentsRoot: t.documentsRoot,
    standardId: t.standardId,
    standardPinned: t.standardPinned,
    vvbTokenId: t.vvbTokenId,
    methodologyId: t.methodologyId,
    article6Mode: t.article6Mode,
    validFrom: BigInt(t.validFrom),
    validUntil: BigInt(t.validUntil),
    warningsReviewed: t.warningsReviewed,
    issuedVintages: t.issuedVintages,
    updatedAt: block.timestamp,
  };
  await context.db
    .insert(schema.territory)
    .values({ id: territoryId, createdAt: block.timestamp, ...row })
    .onConflictDoUpdate(row);
}

async function refreshVintage(context: Context, vintageId: bigint, block: Block, uris: { reportUri?: string; monitoringReportUri?: string | null } = {}) {
  const v = await context.client.readContract({
    abi: context.contracts.VintageRegistry.abi,
    address: context.contracts.VintageRegistry.address as Address,
    functionName: "getVintage",
    args: [vintageId],
  });
  const decision = await context.client.readContract({
    abi: context.contracts.VintageRegistry.abi,
    address: context.contracts.VintageRegistry.address as Address,
    functionName: "coverageDecision",
    args: [vintageId],
  });
  const retired = await context.client.readContract({
    abi: context.contracts.RetirementRegistry.abi,
    address: context.contracts.RetirementRegistry.address as Address,
    functionName: "retiredAmount",
    args: [vintageId],
  });
  const row = {
    territoryId: v.territoryId,
    periodStart: BigInt(v.periodStart),
    periodEnd: BigInt(v.periodEnd),
    status: v.status,
    reportHash: v.reportHash,
    vvbTokenId: v.vvbTokenId,
    tonnes: v.tonnes,
    bufferBps: v.bufferBps,
    standardId: v.standardId,
    methodologyId: v.methodologyId,
    article6Mode: v.article6Mode,
    loaHash: v.loaHash,
    correspondingAdjustment: v.correspondingAdjustment,
    token: v.token,
    monitoringReportHash: v.monitoringReportHash,
    decisionRevision: decision.revision,
    decisionBlock: decision.blockNumber,
    decisionVvbTokenId: decision.vvbTokenId,
    decisionBasis: decision.basisHash,
    decisionKind: decision.kind,
    actualTonnes: v.actualTonnes,
    shortfallTonnes: v.shortfallTonnes,
    verifiedThrough: BigInt(v.verifiedThrough),
    shortfallProcessed: v.shortfallProcessed,
    retiredAmount: retired,
    updatedAt: block.timestamp,
    ...uris,
  };
  await context.db.insert(schema.vintage).values({ id: vintageId, ...row }).onConflictDoUpdate(row);
}

async function refreshInvoice(context: Context, invoiceId: bigint, block: Block) {
  const i = await context.client.readContract({
    abi: context.contracts.InvoiceManager.abi,
    address: context.contracts.InvoiceManager.address as Address,
    functionName: "getInvoice",
    args: [invoiceId],
  });
  const row = {
    kind: i.kind,
    status: i.status,
    territoryId: i.territoryId,
    issuerTokenId: i.issuerTokenId,
    payerTokenId: i.payerTokenId,
    stablecoin: i.stablecoin,
    amount: i.amount,
    paidAmount: i.paidAmount,
    documentHash: i.documentHash,
    updatedAt: block.timestamp,
  };
  await context.db.insert(schema.invoice).values({ id: invoiceId, ...row }).onConflictDoUpdate(row);
}

async function refreshOrder(context: Context, orderId: bigint, block: Block) {
  const o = await context.client.readContract({
    abi: context.contracts.OTCMarket.abi,
    address: context.contracts.OTCMarket.address as Address,
    functionName: "getOrder",
    args: [orderId],
  });
  const row = {
    kind: o.kind,
    settlement: o.settlement,
    status: o.status,
    sellerTokenId: o.sellerTokenId,
    seller: o.seller,
    vintageToken: o.vintageToken,
    amount: o.amount,
    stablecoin: o.stablecoin,
    pricePerToken: o.pricePerToken,
    counterpartyTokenId: o.counterpartyTokenId,
    rfqId: o.rfqId,
    pendingBuyerTokenId: o.pendingBuyerTokenId,
    pendingBuyer: o.pendingBuyer,
    updatedAt: block.timestamp,
  };
  await context.db.insert(schema.order).values({ id: orderId, createdAt: block.timestamp, ...row }).onConflictDoUpdate(row);
}

async function refreshRfq(context: Context, rfqId: bigint, block: Block) {
  const r = await context.client.readContract({
    abi: context.contracts.OTCMarket.abi,
    address: context.contracts.OTCMarket.address as Address,
    functionName: "getRfq",
    args: [rfqId],
  });
  const row = { buyerTokenId: r.buyerTokenId, buyer: r.buyer, vintageToken: r.vintageToken, amount: r.amount, detailsHash: r.detailsHash, open: r.open };
  await context.db.insert(schema.rfq).values({ id: rfqId, createdAt: block.timestamp, ...row }).onConflictDoUpdate(row);
}

async function refreshRole(context: Context, tokenId: bigint, role: Hex, block: Block, extra: { applicationHash?: Hex; reasonHash?: Hex } = {}) {
  const status = await context.client.readContract({
    abi: context.contracts.RoleRegistry.abi,
    address: context.contracts.RoleRegistry.address as Address,
    functionName: "roleStatus",
    args: [tokenId, role],
  });
  const row = { status, updatedAt: block.timestamp, ...extra };
  await context.db.insert(schema.role).values({ id: `${tokenId}:${role}`, tokenId, role, ...row }).onConflictDoUpdate(row);
}

async function refreshAccreditation(context: Context, tokenId: bigint, standardId: bigint, block: Block, extra: { applicationHash?: Hex; reasonHash?: Hex } = {}) {
  const status = await context.client.readContract({
    abi: context.contracts.RoleRegistry.abi,
    address: context.contracts.RoleRegistry.address as Address,
    functionName: "accreditationStatus",
    args: [tokenId, standardId],
  });
  const row = { status, updatedAt: block.timestamp, ...extra };
  await context.db
    .insert(schema.accreditation)
    .values({ id: `${tokenId}:${standardId}`, tokenId, standardId, ...row })
    .onConflictDoUpdate(row);
}

async function setBalance(context: Context, token: Address, holder: Address) {
  const balance = await context.client.readContract({ abi: erc20Abi, address: token, functionName: "balanceOf", args: [holder] });
  await context.db
    .insert(schema.tokenBalance)
    .values({ id: `${token}:${holder}`, token, holder, balance })
    .onConflictDoUpdate({ balance });
}

/// Re-reads the token's own state; creates the row on the first token event (mint precedes VintageIssued).
async function refreshVintageToken(context: Context, token: Address) {
  const read = <T>(functionName: string) =>
    context.client.readContract({ abi: context.contracts.VintageToken.abi, address: token, functionName } as never) as Promise<T>;
  const [metadata, holder, lockedBalance, bufferStatus, totalSupply] = await Promise.all([
    read<{ vintageId: bigint; territoryId: bigint }>("metadata"),
    read<Address>("bufferHolder"),
    read<bigint>("lockedBalance"),
    read<number>("bufferStatus"),
    read<bigint>("totalSupply"),
  ]);
  const row = { holder, lockedBalance, bufferStatus, totalSupply };
  await context.db
    .insert(schema.vintageToken)
    .values({ id: token, vintageId: metadata.vintageId, territoryId: metadata.territoryId, ...row })
    .onConflictDoUpdate(row);
  return metadata.vintageId;
}

const SETTINGS_ID = "registry";
async function patchSettings(context: Context, patch: Partial<typeof schema.settings.$inferInsert>) {
  await context.db.insert(schema.settings).values({ id: SETTINGS_ID, ...patch }).onConflictDoUpdate(patch);
}

// ---------------------------------------------------------------- AddressBook

ponder.on("AddressBook:OwnershipTransferred", async ({ event, context }) => {
  await patchSettings(context, { admin: event.args.newOwner });
  await logActivity(context, event, "AddressBook", "OwnershipTransferred", null);
});

// ---------------------------------------------------------------- ParticipantNFT

ponder.on("ParticipantNFT:ProfileCreated", async ({ event, context }) => {
  await context.db.insert(schema.profile).values({
    id: event.args.tokenId,
    owner: event.args.owner,
    kycHash: event.args.kycHash,
    profileUri: event.args.profileUri,
    createdAt: event.block.timestamp,
  });
  await logActivity(context, event, "ParticipantNFT", "ProfileCreated", `profile:${event.args.tokenId}`);
});

ponder.on("ParticipantNFT:ProfileUpdated", async ({ event, context }) => {
  await context.db.update(schema.profile, { id: event.args.tokenId }).set({ kycHash: event.args.kycHash, profileUri: event.args.profileUri });
  await logActivity(context, event, "ParticipantNFT", "ProfileUpdated", `profile:${event.args.tokenId}`);
});

ponder.on("ParticipantNFT:Transfer", async ({ event, context }) => {
  // Mint is reflected by ProfileCreated but the Transfer remains part of the reconciliation history.
  await logActivity(context, event, "ParticipantNFT", "Transfer", `profile:${event.args.tokenId}`);
  if (event.args.from === "0x0000000000000000000000000000000000000000") return;
  await context.db.update(schema.profile, { id: event.args.tokenId }).set({ owner: event.args.to });
});

// ---------------------------------------------------------------- RoleRegistry

ponder.on("RoleRegistry:RoleApplied", async ({ event, context }) => {
  await refreshRole(context, event.args.tokenId, event.args.role, event.block, { applicationHash: event.args.applicationHash });
  await logActivity(context, event, "RoleRegistry", "RoleApplied", `profile:${event.args.tokenId}`);
});
ponder.on("RoleRegistry:RoleStatusChanged", async ({ event, context }) => {
  await refreshRole(context, event.args.tokenId, event.args.role, event.block);
  await logActivity(context, event, "RoleRegistry", "RoleStatusChanged", `profile:${event.args.tokenId}`);
});
ponder.on("RoleRegistry:RoleDecisionReason", async ({ event, context }) => {
  await logActivity(context, event, "RoleRegistry", "RoleDecisionReason", null);
  await refreshRole(context, event.args.tokenId, event.args.role, event.block, { reasonHash: event.args.reasonHash });
});
ponder.on("RoleRegistry:AccreditationApplied", async ({ event, context }) => {
  await refreshAccreditation(context, event.args.tokenId, event.args.standardId, event.block, { applicationHash: event.args.applicationHash });
  await logActivity(context, event, "RoleRegistry", "AccreditationApplied", `profile:${event.args.tokenId}`);
});
ponder.on("RoleRegistry:AccreditationStatusChanged", async ({ event, context }) => {
  await refreshAccreditation(context, event.args.tokenId, event.args.standardId, event.block);
  await logActivity(context, event, "RoleRegistry", "AccreditationStatusChanged", `profile:${event.args.tokenId}`);
});
ponder.on("RoleRegistry:AccreditationDecisionReason", async ({ event, context }) => {
  await logActivity(context, event, "RoleRegistry", "AccreditationDecisionReason", null);
  await refreshAccreditation(context, event.args.tokenId, event.args.standardId, event.block, { reasonHash: event.args.reasonHash });
});

// ---------------------------------------------------------------- Reference and standards

ponder.on("ReferenceRegistry:DocumentTypeSet", async ({ event, context }) => {
  if (!(await activeReference(context, event.log.address))) return;
  const row = { active: event.args.active, name: event.args.name };
  await context.db.insert(schema.documentType).values({ id: event.args.documentTypeId, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "ReferenceRegistry", "DocumentTypeSet", null);
});
ponder.on("ReferenceRegistry:OnboardingDocumentTypesSet", async ({ event, context }) => {
  if (!(await activeReference(context, event.log.address))) return;
  await patchSettings(context, { onboardingDocumentTypes: [...event.args.documentTypeIds] });
  await logActivity(context, event, "ReferenceRegistry", "OnboardingDocumentTypesSet", null);
});
ponder.on("ReferenceRegistry:StablecoinSet", async ({ event, context }) => {
  if (!(await activeReference(context, event.log.address))) return;
  const [symbol, decimals] = await Promise.all([
    context.client.readContract({ abi: erc20Abi, address: event.args.token, functionName: "symbol" }),
    context.client.readContract({ abi: erc20Abi, address: event.args.token, functionName: "decimals" }),
  ]);
  const row = { accepted: event.args.accepted, symbol, decimals };
  await context.db.insert(schema.stablecoin).values({ id: event.args.token, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "ReferenceRegistry", "StablecoinSet", null);
});
ponder.on("ReferenceRegistry:TreasurySet", async ({ event, context }) => {
  if (!(await activeReference(context, event.log.address))) return;
  await patchSettings(context, { treasury: event.args.current });
  await logActivity(context, event, "ReferenceRegistry", "TreasurySet", null);
});
ponder.on("ReferenceRegistry:IssuanceLeadTimeSet", async ({ event, context }) => {
  if (!(await activeReference(context, event.log.address))) return;
  await patchSettings(context, { issuanceLeadTime: BigInt(event.args.leadTime) });
  await logActivity(context, event, "ReferenceRegistry", "IssuanceLeadTimeSet", null);
});
ponder.on("StandardsRegistry:StandardSet", async ({ event, context }) => {
  const row = { active: event.args.active, name: event.args.name, requiredDocumentTypes: [...event.args.requiredDocumentTypes] };
  await context.db.insert(schema.standard).values({ id: event.args.standardId, ...row }).onConflictDoUpdate(row);
  await logActivity(context, event, "StandardsRegistry", "StandardSet", null);
});
ponder.on("StandardsRegistry:MethodologySet", async ({ event, context }) => {
  const row = { active: event.args.active, name: event.args.name };
  await context.db
    .insert(schema.methodology)
    .values({ id: `${event.args.standardId}:${event.args.methodologyId}`, standardId: event.args.standardId, methodologyId: event.args.methodologyId, ...row })
    .onConflictDoUpdate(row);
  await logActivity(context, event, "StandardsRegistry", "MethodologySet", null);
});

// ---------------------------------------------------------------- TerritoryRegistry

const territoryEvents = [
  "TerritoryCreated",
  "GeometryUpdated",
  "StatusChanged",
  "ValidationRequested",
  "ValidationDeclined",
  "RevisionRequested",
  "TerritoryRejected",
  "TerritoryValidated",
  "VvbRemoved",
  "VvbReassigned",
  "IssuanceRecorded",
] as const;

for (const name of territoryEvents) {
  ponder.on(`TerritoryRegistry:${name}`, async ({ event, context }) => {
    const territoryId = (event.args as { territoryId: bigint }).territoryId;
    await refreshTerritory(context, territoryId, event.block);
    await logActivity(context, event, "TerritoryRegistry", name, `territory:${territoryId}`);
  });
}

ponder.on("TerritoryRegistry:DocumentAdded", async ({ event, context }) => {
  await context.db.insert(schema.territoryDocument).values({
    id: event.id,
    territoryId: event.args.territoryId,
    documentTypeId: event.args.documentTypeId,
    documentHash: event.args.documentHash,
    uri: event.args.uri,
    addedAt: event.block.timestamp,
  });
  await refreshTerritory(context, event.args.territoryId, event.block);
  await logActivity(context, event, "TerritoryRegistry", "DocumentAdded", `territory:${event.args.territoryId}`);
});

// ---------------------------------------------------------------- VintageRegistry

const vintageEvents = [
  "VintageStatusChanged",
  "VerificationStarted",
  "RevisionRequested",
  "VintageRejected",
  "IssuanceAuthorized",
  "Article6Attested",
  "VintageIssued",
  "VintageReset",
  "MonitoringRevisionRequested",
  "MonitoringVerified",
  "ShortfallSettled",
  "ShortfallRemaining",
] as const;

for (const name of vintageEvents) {
  ponder.on(`VintageRegistry:${name}`, async ({ event, context }) => {
    const vintageId = (event.args as { vintageId: bigint }).vintageId;
    await refreshVintage(context, vintageId, event.block);
    await logActivity(context, event, "VintageRegistry", name, `vintage:${vintageId}`);
  });
}

ponder.on("VintageRegistry:ReportSubmitted", async ({ event, context }) => {
  await refreshVintage(context, event.args.vintageId, event.block, { reportUri: event.args.uri });
  await logActivity(context, event, "VintageRegistry", "ReportSubmitted", `vintage:${event.args.vintageId}`);
});
// The decision has its own basis. The monitoring submission keeps its original URI.
ponder.on("VintageRegistry:VolumeCorrected", async ({ event, context }) => {
  await refreshVintage(context, event.args.vintageId, event.block);
  await logActivity(context, event, "VintageRegistry", "VolumeCorrected", `vintage:${event.args.vintageId}`);
});
ponder.on("VintageRegistry:CreditingStartSet", async ({ event, context }) => {
  await logActivity(context, event, "VintageRegistry", "CreditingStartSet", `territory:${event.args.territoryId}`);
});
ponder.on("VintageRegistry:MonitoringReportSubmitted", async ({ event, context }) => {
  await refreshVintage(context, event.args.vintageId, event.block, { monitoringReportUri: event.args.uri });
  await logActivity(context, event, "VintageRegistry", "MonitoringReportSubmitted", `vintage:${event.args.vintageId}`);
});

// ---------------------------------------------------------------- InvoiceManager

for (const name of ["InvoiceIssued", "InvoiceStatusChanged", "StablecoinPayment", "FiatPaymentClaimed", "PaymentClaimRejected"] as const) {
  ponder.on(`InvoiceManager:${name}`, async ({ event, context }) => {
    const invoiceId = (event.args as { invoiceId: bigint }).invoiceId;
    await refreshInvoice(context, invoiceId, event.block);
    await logActivity(context, event, "InvoiceManager", name, `invoice:${invoiceId}`);
  });
}

// ---------------------------------------------------------------- IssuanceManager and VintageToken

ponder.on("IssuanceManager:VintageIssued", async ({ event, context }) => {
  await refreshVintageToken(context, event.args.token);
  await context.db
    .update(schema.vintageToken, { id: event.args.token })
    .set({ netAmount: event.args.netAmount, bufferAmount: event.args.bufferAmount });
  await logActivity(context, event, "IssuanceManager", "VintageIssued", `vintage:${event.args.vintageId}`);
});

ponder.on("IssuanceManager:TerritoryNameSet", async ({ event, context }) => {
  await context.db.update(schema.territory, { id: event.args.territoryId }).set({ name: event.args.name, updatedAt: event.block.timestamp });
  await logActivity(context, event, "IssuanceManager", "TerritoryNameSet", `territory:${event.args.territoryId}`);
});

ponder.on("IssuanceManager:Reversal", async ({ event, context }) => {
  await context.db.insert(schema.reversal).values({
    id: event.id,
    territoryId: event.args.territoryId,
    vintageId: event.args.vintageId,
    amount: event.args.amount,
    bufferBurned: event.args.bufferBurned,
    ownerBurned: event.args.ownerBurned,
    escrowBurned: event.args.escrowBurned,
    unrecovered: event.args.unrecovered,
    reasonHash: event.args.reasonHash,
    timestamp: event.block.timestamp,
  });
  await logActivity(context, event, "IssuanceManager", "Reversal", `territory:${event.args.territoryId}`);
});

ponder.on("IssuanceManager:BufferReleased", async ({ event, context }) => {
  await refreshVintageToken(context, (await context.db.find(schema.vintage, { id: event.args.vintageId }))!.token);
  await logActivity(context, event, "IssuanceManager", "BufferReleased", `vintage:${event.args.vintageId}`);
});

ponder.on("VintageToken:Transfer", async ({ event, context }) => {
  await logActivity(context, event, "VintageToken", "Transfer", null);
  const token = event.log.address;
  const zero = "0x0000000000000000000000000000000000000000";
  if (event.args.from !== zero) await setBalance(context, token, event.args.from);
  if (event.args.to !== zero) await setBalance(context, token, event.args.to);
  if (event.args.from === zero || event.args.to === zero) {
    const id = await refreshVintageToken(context, token);
    // A territory-wide reversal can reduce a locked series without a new vintage event.
    if (event.args.to === zero) await refreshVintage(context, id, event.block);
  }
});

ponder.on("VintageToken:BufferStatusChanged", async ({ event, context }) => {
  await logActivity(context, event, "VintageToken", "BufferStatusChanged", null);
  await refreshVintageToken(context, event.log.address);
});

// ---------------------------------------------------------------- RetirementRegistry

ponder.on("RetirementRegistry:BeneficiaryReviewed", async ({ event, context }) => {
  const { retirementId, revision } = event.args;
  await context.db.insert(schema.beneficiaryReview).values({
    id: `${retirementId}:${revision}`, ...event.args,
    blockNumber: event.block.number, txHash: event.transaction.hash,
  });
  await logActivity(context, event, "RetirementRegistry", "BeneficiaryReviewed", `retirement:${retirementId}`);
});

ponder.on("RetirementRegistry:Retired", async ({ event, context }) => {
  const r = await context.client.readContract({
    abi: context.contracts.RetirementRegistry.abi,
    address: context.contracts.RetirementRegistry.address as Address,
    functionName: "getRetirement",
    args: [event.args.retirementId],
  });
  await context.db.insert(schema.retirement).values({
    id: event.args.retirementId,
    participantTokenId: r.participantTokenId,
    holder: r.holder,
    token: r.token,
    vintageId: r.vintageId,
    territoryId: r.territoryId,
    amount: r.amount,
    beneficiary: r.beneficiary,
    purposeHash: r.purposeHash,
    correspondingAdjustment: r.correspondingAdjustment,
    timestamp: BigInt(r.timestamp),
    txHash: event.transaction.hash,
  });
  await refreshVintage(context, r.vintageId, event.block);
  await logActivity(context, event, "RetirementRegistry", "Retired", `vintage:${r.vintageId}`);
});

// ---------------------------------------------------------------- OTCMarket

for (const name of ["OrderCreated", "OrderStatusChanged", "OrderFilled", "FiatFillReserved", "FiatFillRejected"] as const) {
  ponder.on(`OTCMarket:${name}`, async ({ event, context }) => {
    const orderId = (event.args as { orderId: bigint }).orderId;
    await refreshOrder(context, orderId, event.block);
    await logActivity(context, event, "OTCMarket", name, `order:${orderId}`);
  });
}

for (const name of ["RfqCreated", "RfqClosedEvent"] as const) {
  ponder.on(`OTCMarket:${name}`, async ({ event, context }) => {
    const rfqId = (event.args as { rfqId: bigint }).rfqId;
    await refreshRfq(context, rfqId, event.block);
    await logActivity(context, event, "OTCMarket", name, `rfq:${rfqId}`);
  });
}

ponder.on("OTCMarket:ForceCancelled", async ({ event, context }) => {
  await logActivity(context, event, "OTCMarket", "ForceCancelled", null);
});

// ---------------------------------------------------------------- SponsorshipPolicy

ponder.on("SponsorshipPolicy:RuleSet", async ({ event, context }) => {
  const row = { enabled: event.args.rule.enabled, role: event.args.rule.role, dailyLimit: BigInt(event.args.rule.dailyLimit) };
  await context.db
    .insert(schema.sponsorshipRule)
    .values({ id: `${event.args.target}:${event.args.selector}`, target: event.args.target, selector: event.args.selector, ...row })
    .onConflictDoUpdate(row);
  await logActivity(context, event, "SponsorshipPolicy", "RuleSet", null);
});

ponder.on("SponsorshipPolicy:RelayerSet", async ({ event, context }) => {
  await context.db.insert(schema.relayer).values({ id: event.args.relayer, allowed: event.args.allowed }).onConflictDoUpdate({ allowed: event.args.allowed });
  await logActivity(context, event, "SponsorshipPolicy", "RelayerSet", null);
});

for (const name of ["OperationGranted", "AdmissionProposed", "OwnershipTransferStarted"] as const) {
  ponder.on(`AddressBook:${name}`, async ({ event, context }) => {
    await logActivity(context, event, "AddressBook", name, null);
  });
}
for (const name of ["RegistryApproved", "AffiliationSet", "ReviewSourceSet", "ReviewSourceRevoked"] as const) {
  ponder.on(`RetirementRegistry:${name}`, async ({ event, context }) => {
    await logActivity(context, event, "RetirementRegistry", name, null);
  });
}
for (const name of ["Sponsored", "UsageRecorded"] as const) {
  ponder.on(`SponsorshipPolicy:${name}`, async ({ event, context }) => {
    await logActivity(context, event, "SponsorshipPolicy", name, null);
  });
}
for (const name of ["Approval", "ApprovalForAll"] as const) {
  ponder.on(`ParticipantNFT:${name}`, async ({ event, context }) => {
    await logActivity(context, event, "ParticipantNFT", name, null);
  });
}
