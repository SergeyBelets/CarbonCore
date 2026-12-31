// Read model of the CarbonCore registry. Entities mirror the on-chain structs; every row is
// refreshed from the contract after each event that touches it.

import { index, onchainTable } from "ponder";

export const moduleSlot = onchainTable("module_slot", (t) => ({
  id: t.hex().primaryKey(),
  current: t.hex().notNull(),
  fromBlock: t.bigint().notNull(),
  blockHash: t.hex().notNull(),
}));

export const writeGate = onchainTable("write_gate", (t) => ({
  id: t.hex().primaryKey(),
  epoch: t.bigint().notNull(),
  open: t.boolean().notNull(),
  evidence: t.hex().notNull(),
  height: t.bigint().notNull(),
  blockHash: t.hex().notNull(),
}));

export const completedOperation = onchainTable("completed_operation", (t) => ({
  id: t.hex().primaryKey(),
  txHash: t.hex().notNull(),
  height: t.bigint().notNull(),
}));

export const expiryClock = onchainTable("expiry_clock", (t) => ({
  id: t.text().primaryKey(),
  next: t.bigint().notNull(),
}));

export const profile = onchainTable("profile", (t) => ({
  id: t.bigint().primaryKey(),
  owner: t.hex().notNull(),
  kycHash: t.hex().notNull(),
  profileUri: t.text().notNull(),
  createdAt: t.bigint().notNull(),
}), (table) => ({ ownerIdx: index().on(table.owner) }));

export const role = onchainTable("role", (t) => ({
  id: t.text().primaryKey(),
  tokenId: t.bigint().notNull(),
  role: t.hex().notNull(),
  status: t.integer().notNull(),
  applicationHash: t.hex(),
  reasonHash: t.hex(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({ tokenIdx: index().on(table.tokenId), statusIdx: index().on(table.status) }));

export const accreditation = onchainTable("accreditation", (t) => ({
  id: t.text().primaryKey(),
  tokenId: t.bigint().notNull(),
  standardId: t.bigint().notNull(),
  status: t.integer().notNull(),
  applicationHash: t.hex(),
  reasonHash: t.hex(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({ tokenIdx: index().on(table.tokenId), standardIdx: index().on(table.standardId) }));

export const territory = onchainTable("territory", (t) => ({
  id: t.bigint().primaryKey(),
  proponentTokenId: t.bigint().notNull(),
  status: t.integer().notNull(),
  geometryHash: t.hex().notNull(),
  documentsRoot: t.hex().notNull(),
  standardId: t.bigint().notNull(),
  standardPinned: t.boolean().notNull(),
  vvbTokenId: t.bigint().notNull(),
  methodologyId: t.bigint().notNull(),
  article6Mode: t.integer().notNull(),
  validFrom: t.bigint().notNull(),
  validUntil: t.bigint().notNull(),
  warningsReviewed: t.boolean().notNull(),
  issuedVintages: t.bigint().notNull(),
  // Set by the VVB in IssuanceManager; null until then.
  name: t.text(),
  createdAt: t.bigint().notNull(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({
  proponentIdx: index().on(table.proponentTokenId),
  vvbIdx: index().on(table.vvbTokenId),
  statusIdx: index().on(table.status),
  expiryIdx: index().on(table.status, table.validUntil),
}));

export const territoryDocument = onchainTable("territory_document", (t) => ({
  id: t.text().primaryKey(),
  territoryId: t.bigint().notNull(),
  documentTypeId: t.bigint().notNull(),
  documentHash: t.hex().notNull(),
  uri: t.text().notNull(),
  addedAt: t.bigint().notNull(),
}), (table) => ({ territoryIdx: index().on(table.territoryId) }));

export const vintage = onchainTable("vintage", (t) => ({
  id: t.bigint().primaryKey(),
  territoryId: t.bigint().notNull(),
  periodStart: t.bigint().notNull(),
  periodEnd: t.bigint().notNull(),
  status: t.integer().notNull(),
  reportHash: t.hex().notNull(),
  reportUri: t.text(),
  vvbTokenId: t.bigint().notNull(),
  tonnes: t.bigint().notNull(),
  bufferBps: t.integer().notNull(),
  standardId: t.bigint().notNull(),
  methodologyId: t.bigint().notNull(),
  article6Mode: t.integer().notNull(),
  loaHash: t.hex().notNull(),
  correspondingAdjustment: t.boolean().notNull(),
  token: t.hex().notNull(),
  monitoringReportHash: t.hex().notNull(),
  monitoringReportUri: t.text(),
  decisionRevision: t.bigint().notNull(),
  decisionBlock: t.bigint().notNull(),
  decisionVvbTokenId: t.bigint().notNull(),
  decisionBasis: t.hex().notNull(),
  decisionKind: t.integer().notNull(),
  actualTonnes: t.bigint().notNull(),
  shortfallTonnes: t.bigint().notNull(),
  verifiedThrough: t.bigint().notNull(),
  shortfallProcessed: t.boolean().notNull(),
  retiredAmount: t.bigint().notNull(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({
  territoryIdx: index().on(table.territoryId),
  vvbIdx: index().on(table.vvbTokenId),
  statusIdx: index().on(table.status),
}));

export const vintageToken = onchainTable("vintage_token", (t) => ({
  id: t.hex().primaryKey(),
  vintageId: t.bigint().notNull(),
  territoryId: t.bigint().notNull(),
  holder: t.hex().notNull(),
  // Set by IssuanceManager.VintageIssued, which is emitted after the token's own mint events.
  netAmount: t.bigint(),
  bufferAmount: t.bigint(),
  lockedBalance: t.bigint().notNull(),
  bufferStatus: t.integer().notNull(),
  totalSupply: t.bigint().notNull(),
}));

export const tokenBalance = onchainTable("token_balance", (t) => ({
  id: t.text().primaryKey(),
  token: t.hex().notNull(),
  holder: t.hex().notNull(),
  balance: t.bigint().notNull(),
}), (table) => ({ holderIdx: index().on(table.holder), tokenIdx: index().on(table.token) }));

export const reversal = onchainTable("reversal", (t) => ({
  id: t.text().primaryKey(),
  territoryId: t.bigint().notNull(),
  vintageId: t.bigint().notNull(),
  amount: t.bigint().notNull(),
  bufferBurned: t.bigint().notNull(),
  ownerBurned: t.bigint().notNull(),
  escrowBurned: t.bigint().notNull(),
  unrecovered: t.bigint().notNull(),
  reasonHash: t.hex().notNull(),
  timestamp: t.bigint().notNull(),
}), (table) => ({ territoryIdx: index().on(table.territoryId) }));

export const invoice = onchainTable("invoice", (t) => ({
  id: t.bigint().primaryKey(),
  kind: t.integer().notNull(),
  status: t.integer().notNull(),
  territoryId: t.bigint().notNull(),
  issuerTokenId: t.bigint().notNull(),
  payerTokenId: t.bigint().notNull(),
  stablecoin: t.hex().notNull(),
  amount: t.bigint().notNull(),
  paidAmount: t.bigint().notNull(),
  documentHash: t.hex().notNull(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({
  issuerIdx: index().on(table.issuerTokenId),
  payerIdx: index().on(table.payerTokenId),
  territoryIdx: index().on(table.territoryId),
}));

export const order = onchainTable("otc_order", (t) => ({
  id: t.bigint().primaryKey(),
  kind: t.integer().notNull(),
  settlement: t.integer().notNull(),
  status: t.integer().notNull(),
  sellerTokenId: t.bigint().notNull(),
  seller: t.hex().notNull(),
  vintageToken: t.hex().notNull(),
  amount: t.bigint().notNull(),
  stablecoin: t.hex().notNull(),
  pricePerToken: t.bigint().notNull(),
  counterpartyTokenId: t.bigint().notNull(),
  rfqId: t.bigint().notNull(),
  pendingBuyerTokenId: t.bigint().notNull(),
  pendingBuyer: t.hex().notNull(),
  createdAt: t.bigint().notNull(),
  updatedAt: t.bigint().notNull(),
}), (table) => ({
  statusIdx: index().on(table.status),
  sellerIdx: index().on(table.seller),
  tokenIdx: index().on(table.vintageToken),
}));

export const rfq = onchainTable("rfq", (t) => ({
  id: t.bigint().primaryKey(),
  buyerTokenId: t.bigint().notNull(),
  buyer: t.hex().notNull(),
  vintageToken: t.hex().notNull(),
  amount: t.bigint().notNull(),
  detailsHash: t.hex().notNull(),
  open: t.boolean().notNull(),
  createdAt: t.bigint().notNull(),
}));

export const retirement = onchainTable("retirement", (t) => ({
  id: t.bigint().primaryKey(),
  participantTokenId: t.bigint().notNull(),
  holder: t.hex().notNull(),
  token: t.hex().notNull(),
  vintageId: t.bigint().notNull(),
  territoryId: t.bigint().notNull(),
  amount: t.bigint().notNull(),
  beneficiary: t.text().notNull(),
  purposeHash: t.hex().notNull(),
  correspondingAdjustment: t.boolean().notNull(),
  timestamp: t.bigint().notNull(),
  txHash: t.hex().notNull(),
}), (table) => ({ holderIdx: index().on(table.holder), vintageIdx: index().on(table.vintageId) }));

export const beneficiaryReview = onchainTable("beneficiary_review", (t) => ({
  id: t.text().primaryKey(),
  retirementId: t.bigint().notNull(),
  revision: t.bigint().notNull(),
  vvbTokenId: t.bigint().notNull(),
  reviewer: t.hex().notNull(),
  sourceHash: t.hex().notNull(),
  status: t.integer().notNull(),
  organisation: t.text().notNull(),
  txHash: t.hex().notNull(),
  blockNumber: t.bigint().notNull(),
}), (table) => ({ receiptIdx: index().on(table.retirementId, table.revision) }));

export const standard = onchainTable("standard", (t) => ({
  id: t.bigint().primaryKey(),
  active: t.boolean().notNull(),
  name: t.text().notNull(),
  requiredDocumentTypes: t.bigint().array().notNull(),
}));

export const methodology = onchainTable("methodology", (t) => ({
  id: t.text().primaryKey(),
  standardId: t.bigint().notNull(),
  methodologyId: t.bigint().notNull(),
  active: t.boolean().notNull(),
  name: t.text().notNull(),
}));

export const documentType = onchainTable("document_type", (t) => ({
  id: t.bigint().primaryKey(),
  active: t.boolean().notNull(),
  name: t.text().notNull(),
}));

export const stablecoin = onchainTable("stablecoin", (t) => ({
  id: t.hex().primaryKey(),
  accepted: t.boolean().notNull(),
  symbol: t.text().notNull(),
  decimals: t.integer().notNull(),
}));

export const settings = onchainTable("settings", (t) => ({
  id: t.text().primaryKey(),
  treasury: t.hex(),
  issuanceLeadTime: t.bigint(),
  onboardingDocumentTypes: t.bigint().array(),
  admin: t.hex(),
}));

export const sponsorshipRule = onchainTable("sponsorship_rule", (t) => ({
  id: t.text().primaryKey(),
  target: t.hex().notNull(),
  selector: t.hex().notNull(),
  enabled: t.boolean().notNull(),
  role: t.hex().notNull(),
  dailyLimit: t.bigint().notNull(),
}));

export const relayer = onchainTable("relayer", (t) => ({
  id: t.hex().primaryKey(),
  allowed: t.boolean().notNull(),
}));

export const activity = onchainTable("activity", (t) => ({
  packet: t.hex().notNull(),
  id: t.text().primaryKey(),
  contract: t.text().notNull(),
  event: t.text().notNull(),
  subjectId: t.text(),
  args: t.json().notNull(),
  blockNumber: t.bigint().notNull(),
  timestamp: t.bigint().notNull(),
  txHash: t.hex().notNull(),
}), (table) => ({ subjectIdx: index().on(table.subjectId), contractIdx: index().on(table.contract) }));
