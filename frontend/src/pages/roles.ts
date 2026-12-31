// Role workspaces: Proponent, VVB, Expert, Admin. Lists come from the indexer; every action is a
// contract call through the transaction pipeline (sponsored when SponsorshipPolicy allows it).

import type { Address } from "viem";
import { contracts, publicClient } from "../contracts/contracts.ts";
import { gql, type Page } from "../data/indexer.ts";
import { t } from "../i18n/i18n.ts";
import { getState } from "../state/store.ts";
import { approveIfNeeded } from "../ui/actions.ts";
import { h } from "../ui/dom.ts";
import { badge, enumOptions, label, link, money, table, utcDate } from "../ui/format.ts";
import { act, actions, profileHasRole, requireWallet, roleIds as roleIdsMap, roleNotice, section, type PageRender } from "./common.ts";

const reload = () => window.dispatchEvent(new HashChangeEvent("hashchange"));
const doc = { kind: "document" } as const;

interface InvoiceRow { id: string; kind: number; status: number; territoryId: string; issuerTokenId: string; payerTokenId: string; stablecoin: string; amount: string; paidAmount: string }
interface CoinRow { id: string; symbol: string; decimals: number }

async function coins(): Promise<Map<string, CoinRow>> {
  const data = await gql<{ stablecoins: Page<CoinRow> }>("{ stablecoins { items { id symbol decimals } } }");
  return new Map(data.stablecoins.items.map((c) => [c.id.toLowerCase(), c]));
}

function invoiceTable(rows: InvoiceRow[], coinMap: Map<string, CoinRow>): HTMLElement {
  return table(
    [t("col.id"), t("col.kind"), t("col.status"), t("col.territory"), t("col.amount"), t("col.paid")],
    rows.map((i) => {
      const c = coinMap.get(i.stablecoin.toLowerCase());
      if (!c) throw new Error(`Unknown stablecoin ${i.stablecoin}`);
      return [`#${i.id}`, label("invoiceKind", i.kind), badge("invoice", i.status), link(`#/territory/${i.territoryId}`, `#${i.territoryId}`), money(i.amount, c.decimals, c.symbol), money(i.paidAmount, c.decimals, c.symbol)];
    }),
    t("empty.invoices"),
  );
}

/// Approve the invoice stablecoin before paying.
async function prepareInvoicePayment(args: unknown[]) {
  const invoice = (await publicClient.readContract({ ...contracts.invoiceManager, functionName: "getInvoice", args: [args[0] as bigint] })) as { stablecoin: Address };
  return approveIfNeeded(invoice.stablecoin, contracts.invoiceManager.address, args[1] as bigint);
}

// ------------------------------------------------------------------ Proponent

export const proponentPage: PageRender = async (root) => {
  if (!requireWallet(root, true)) return;
  if (!(await profileHasRole("proponent"))) {
    root.append(roleNotice("role.proponent"));
    return;
  }
  const profile = getState().activeProfile!.toString();
  const data = await gql<{ territorys: Page<{ id: string; status: number; validUntil: string; issuedVintages: string }>; invoices: Page<InvoiceRow> }>(
    `query($p: BigInt!) {
      territorys(where: { proponentTokenId: $p }, orderBy: "id", orderDirection: "desc") { items { id status validUntil issuedVintages } }
      invoices(where: { payerTokenId: $p }, orderBy: "id", orderDirection: "desc") { items { id kind status territoryId issuerTokenId payerTokenId stablecoin amount paidAmount } }
    }`,
    { p: profile },
  );
  const ids = data.territorys.items.map((x) => x.id);
  const vintages = ids.length === 0 ? [] : (await gql<{ vintages: Page<{ id: string; territoryId: string; status: number; periodStart: string; periodEnd: string; tonnes: string }> }>(
    `query($ids: [BigInt!]) { vintages(where: { territoryId_in: $ids }, orderBy: "id", orderDirection: "desc") { items { id territoryId status periodStart periodEnd tonnes } } }`,
    { ids },
  )).vintages.items;

  root.append(
    section("proponent.territories",
      table([t("col.id"), t("col.status"), t("col.validUntil"), t("col.vintages")], data.territorys.items.map((x) => [link(`#/territory/${x.id}`, `#${x.id}`), badge("territory", x.status), utcDate(x.validUntil), x.issuedVintages]), t("empty.territories")),
      actions(
        act("territoryRegistry", "createTerritory", "action.createTerritory", { proponentTokenId: { kind: "profile" }, geometryHash: doc }, { onDone: reload }),
        act("territoryRegistry", "addDocument", "action.addDocument", { documentHash: { kind: "document", uriField: "uri" } }, { onDone: reload }),
        act("territoryRegistry", "updateGeometry", "action.updateGeometry", { geometryHash: doc }, { onDone: reload }),
        act("territoryRegistry", "submit", "action.submit", {}, { onDone: reload }),
        act("territoryRegistry", "withdrawSubmission", "action.withdrawSubmission", {}, { onDone: reload }),
        act("territoryRegistry", "requestValidation", "action.requestValidation", {}, { onDone: reload }),
        act("territoryRegistry", "withdrawValidationRequest", "action.withdrawValidationRequest", {}, { onDone: reload }),
        act("territoryRegistry", "resubmitForValidation", "action.resubmitForValidation", {}, { onDone: reload }),
        act("territoryRegistry", "reassignVvb", "action.reassignVvb", {}, { onDone: reload }),
        act("territoryRegistry", "applyVvbRevocation", "action.applyVvbRevocation", {}, { onDone: reload }),
      )),
    section("proponent.vintages",
      table([t("col.id"), t("col.territory"), t("col.status"), t("col.period"), t("col.tonnes")], vintages.map((v) => [link(`#/vintage/${v.id}`, `#${v.id}`), `#${v.territoryId}`, badge("vintage", v.status), `${utcDate(v.periodStart)} – ${utcDate(v.periodEnd)}`, v.tonnes]), t("empty.vintages")),
      actions(
        act("vintageRegistry", "submitReport", "action.submitReport", { periodStart: { kind: "date" }, reportHash: { kind: "document", uriField: "uri" } }, { onDone: reload }),
        act("vintageRegistry", "resubmitReport", "action.resubmitReport", { reportHash: { kind: "document", uriField: "uri" } }, { onDone: reload }),
        act("issuanceManager", "issue", "action.issue", {}, { onDone: reload }),
        act("vintageRegistry", "submitMonitoringReport", "action.submitMonitoringReport", { reportHash: { kind: "document", uriField: "uri" } }, { onDone: reload }),
        act("issuanceManager", "settleShortfall", "action.settleShortfall", {}, { onDone: reload }),
        act("vintageRegistry", "confirmCoverage", "action.confirmCoverage", {}, { onDone: reload }),
        act("issuanceManager", "releaseBuffer", "action.releaseBuffer", {}, { onDone: reload }),
        act("vintageRegistry", "resetForNewVvb", "action.resetForNewVvb", {}, { onDone: reload }),
      )),
    section("proponent.invoices",
      invoiceTable(data.invoices.items, await coins()),
      actions(
        act("invoiceManager", "payWithStablecoin", "action.payWithStablecoin", {}, { prepare: prepareInvoicePayment, onDone: reload }),
        act("invoiceManager", "claimFiatPayment", "action.claimFiatPayment", { proofHash: doc }, { onDone: reload }),
      )),
  );
};

// ------------------------------------------------------------------ VVB

export const vvbPage: PageRender = async (root) => {
  if (!requireWallet(root, true)) return;
  const profile = getState().activeProfile!.toString();
  const data = await gql<{ accreditations: Page<{ standardId: string }>; territorys: Page<{ id: string; status: number; standardId: string; validUntil: string }> }>(
    `query($p: BigInt!) {
      accreditations(where: { tokenId: $p, status: 2 }) { items { standardId } }
      territorys(where: { vvbTokenId: $p }, orderBy: "updatedAt", orderDirection: "desc") { items { id status standardId validUntil } }
    }`,
    { p: profile },
  );
  if (data.accreditations.items.length === 0) {
    root.append(roleNotice("role.vvb"));
    return;
  }
  const ids = data.territorys.items.map((x) => x.id);
  const vintages = ids.length === 0 ? [] : (await gql<{ vintages: Page<{ id: string; territoryId: string; status: number; periodStart: string; periodEnd: string; tonnes: string }> }>(
    `query($ids: [BigInt!]) { vintages(where: { territoryId_in: $ids }, orderBy: "updatedAt", orderDirection: "desc") { items { id territoryId status periodStart periodEnd tonnes } } }`,
    { ids },
  )).vintages.items;

  root.append(
    h("p", { class: "muted" }, t("vvb.accredited", { standards: data.accreditations.items.map((a) => a.standardId).join(", ") })),
    section("vvb.territories",
      table([t("col.id"), t("col.status"), t("col.standard"), t("col.validUntil")], data.territorys.items.map((x) => [link(`#/territory/${x.id}`, `#${x.id}`), badge("territory", x.status), x.standardId, utcDate(x.validUntil)]), t("empty.territories")),
      actions(
        act("territoryRegistry", "acceptValidation", "action.acceptValidation", {}, { onDone: reload }),
        act("territoryRegistry", "declineValidation", "action.declineValidation", { reasonHash: doc }, { onDone: reload }),
        act("territoryRegistry", "requestRevision", "action.requestRevision", { commentHash: doc }, { onDone: reload }),
        act("territoryRegistry", "reject", "action.reject", { reasonHash: doc }, { onDone: reload }),
        act("territoryRegistry", "validate", "action.validate", { article6Mode: { kind: "enum", options: enumOptions("article6") }, validUntil: { kind: "date" }, reportHash: doc }, { onDone: reload }),
      )),
    section("vvb.vintages",
      table([t("col.id"), t("col.territory"), t("col.status"), t("col.period"), t("col.tonnes")], vintages.map((v) => [link(`#/vintage/${v.id}`, `#${v.id}`), `#${v.territoryId}`, badge("vintage", v.status), `${utcDate(v.periodStart)} – ${utcDate(v.periodEnd)}`, v.tonnes]), t("empty.vintages")),
      actions(
        act("issuanceManager", "setTerritoryName", "action.setTerritoryName", {}, { onDone: reload }),
        act("vintageRegistry", "setCreditingStart", "action.setCreditingStart", { creditingStart: { kind: "date" }, basisHash: doc }, { onDone: reload }),
        act("vintageRegistry", "startVerification", "action.startVerification", {}, { onDone: reload }),
        act("vintageRegistry", "requestRevision", "action.requestVintageRevision", { commentHash: doc }, { onDone: reload }),
        act("vintageRegistry", "reject", "action.rejectVintage", { reasonHash: doc }, { onDone: reload }),
        act("vintageRegistry", "authorize", "action.authorize", { bufferBps: { kind: "percentBps" }, verifiedThrough: { kind: "date" } }, { onDone: reload }),
        act("vintageRegistry", "requestMonitoringRevision", "action.requestMonitoringRevision", { commentHash: doc }, { onDone: reload }),
        act("vintageRegistry", "verifyMonitoring", "action.verifyMonitoring", {}, { onDone: reload }),
        act("vintageRegistry", "correctVolume", "action.correctVolume", { reasonHash: doc }, { onDone: reload }),
        act("issuanceManager", "reverse", "action.reverse", { reasonHash: doc }, { onDone: reload }),
      )),
    section("vvb.beneficiary",
      h("p", { class: "muted" }, t("vvb.nameHelp")),
      actions(
        act("retirementRegistry", "reviewBeneficiary", "action.reviewBeneficiary", {}, { onDone: reload }),
        act("retirementRegistry", "disputeBeneficiary", "action.disputeBeneficiary", {}, { onDone: reload }),
      )),
  );
};

// ------------------------------------------------------------------ Expert

export const expertPage: PageRender = async (root) => {
  if (!requireWallet(root, true)) return;
  if (!(await profileHasRole("expert"))) {
    root.append(roleNotice("role.expert"));
    return;
  }
  const data = await gql<{ invoices: Page<InvoiceRow> }>(
    `query($p: BigInt!) { invoices(where: { issuerTokenId: $p, kind: 1 }, orderBy: "id", orderDirection: "desc") { items { id kind status territoryId issuerTokenId payerTokenId stablecoin amount paidAmount } } }`,
    { p: getState().activeProfile!.toString() },
  );
  root.append(section("expert.invoices",
    invoiceTable(data.invoices.items, await coins()),
    actions(
      act("invoiceManager", "issueExpertInvoice", "action.issueExpertInvoice", { expertTokenId: { kind: "profile" }, stablecoin: { kind: "stablecoin" }, amount: { kind: "stable", stablecoinField: "stablecoin" }, documentHash: doc }, { onDone: reload }),
      act("invoiceManager", "confirmPayment", "action.confirmPayment", {}, { onDone: reload }),
      act("invoiceManager", "rejectPaymentClaim", "action.rejectPaymentClaim", { reasonHash: doc }, { onDone: reload }),
      act("invoiceManager", "cancelInvoice", "action.cancelInvoice", {}, { onDone: reload }),
    )));
};

// ------------------------------------------------------------------ Admin

export const adminPage: PageRender = async (root) => {
  if (!requireWallet(root, false)) return;
  const admin = (await publicClient.readContract({ ...contracts.addressBook, functionName: "admin" })) as Address;
  if (admin.toLowerCase() !== getState().account!.toLowerCase()) {
    root.append(h("div", { class: "card notice" }, h("p", {}, t("guard.admin", { admin }))));
    return;
  }
  const data = await gql<{
    roles: Page<{ tokenId: string; role: string; status: number }>;
    accreditations: Page<{ tokenId: string; standardId: string; status: number }>;
    invoices: Page<InvoiceRow>;
    vintages: Page<{ id: string; territoryId: string; article6Mode: number }>;
    standards: Page<{ id: string; name: string; active: boolean; requiredDocumentTypes: string[] }>;
    documentTypes: Page<{ id: string; name: string; active: boolean }>;
    sponsorshipRules: Page<{ target: string; selector: string; enabled: boolean; dailyLimit: number }>;
    relayers: Page<{ id: string; allowed: boolean }>;
    settings: { treasury: string | null; issuanceLeadTime: string | null } | null;
  }>(`{
    roles(where: { status: 1 }) { items { tokenId role status } }
    accreditations(where: { status: 1 }) { items { tokenId standardId status } }
    invoices(where: { kind: 0, status_in: [1, 2] }, orderBy: "id", orderDirection: "desc") { items { id kind status territoryId issuerTokenId payerTokenId stablecoin amount paidAmount } }
    vintages(where: { status: 5, article6Mode_gt: 0 }) { items { id territoryId article6Mode } }
    standards { items { id name active requiredDocumentTypes } }
    documentTypes { items { id name active } }
    sponsorshipRules { items { target selector enabled dailyLimit } }
    relayers { items { id allowed } }
    settings(id: "registry") { treasury issuanceLeadTime }
  }`);

  const roleKey = (id: string) => Object.entries({ proponent: "role.proponent", expert: "role.expert", buyer: "role.buyer" }).find(([k]) => (roleIdsMap as Record<string, string>)[k] === id)?.[1];
  root.append(
    section("admin.applications",
      table([t("col.profile"), t("col.role"), t("col.status")], data.roles.items.map((r) => {
        const key = roleKey(r.role);
        if (!key) throw new Error(`Unknown role ${r.role}`);
        return [`#${r.tokenId}`, t(key), badge("role", r.status)];
      }), t("empty.applications")),
      table([t("col.profile"), t("col.standard"), t("col.status")], data.accreditations.items.map((a) => [`#${a.tokenId}`, a.standardId, badge("role", a.status)]), t("empty.accreditations")),
      actions(
        act("roleRegistry", "approveRole", "action.approveRole", { role: { kind: "role" } }, { onDone: reload }),
        act("roleRegistry", "rejectRole", "action.rejectRole", { role: { kind: "role" }, reasonHash: doc }, { onDone: reload }),
        act("roleRegistry", "revokeRole", "action.revokeRole", { role: { kind: "role" }, reasonHash: doc }, { onDone: reload }),
        act("roleRegistry", "approveAccreditation", "action.approveAccreditation", {}, { onDone: reload }),
        act("roleRegistry", "rejectAccreditation", "action.rejectAccreditation", { reasonHash: doc }, { onDone: reload }),
        act("roleRegistry", "revokeAccreditation", "action.revokeAccreditation", { reasonHash: doc }, { onDone: reload }),
      )),
    section("admin.onboarding",
      invoiceTable(data.invoices.items, await coins()),
      actions(
        act("invoiceManager", "issueOnboardingInvoice", "action.issueOnboardingInvoice", { stablecoin: { kind: "stablecoin" }, amount: { kind: "stable", stablecoinField: "stablecoin" }, documentHash: doc }, { onDone: reload }),
        act("invoiceManager", "confirmPayment", "action.confirmPayment", {}, { onDone: reload }),
        act("invoiceManager", "rejectPaymentClaim", "action.rejectPaymentClaim", { reasonHash: doc }, { onDone: reload }),
        act("invoiceManager", "cancelOnboardingInvoice", "action.cancelOnboardingInvoice", {}, { onDone: reload }),
      )),
    section("admin.article6",
      table([t("col.vintage"), t("col.territory"), t("col.article6")], data.vintages.items.map((v) => [link(`#/vintage/${v.id}`, `#${v.id}`), `#${v.territoryId}`, label("article6", v.article6Mode)]), t("empty.article6")),
      actions(act("vintageRegistry", "attestArticle6", "action.attestArticle6", { loaHash: doc }, { onDone: reload }))),
    section("admin.reference",
      h("p", {}, t("admin.treasury", { value: data.settings?.treasury ?? "—" }), " · ", t("admin.leadTime", { days: data.settings?.issuanceLeadTime ? Number(data.settings.issuanceLeadTime) / 86400 : "—" })),
      table([t("col.id"), t("col.name"), t("col.active")], data.documentTypes.items.map((d) => [d.id, d.name, t(d.active ? "yes" : "no")]), t("empty.documentTypes")),
      table([t("col.id"), t("col.name"), t("col.active"), t("col.requiredDocuments")], data.standards.items.map((s) => [s.id, s.name, t(s.active ? "yes" : "no"), s.requiredDocumentTypes.join(", ")]), t("empty.standards")),
      actions(
        act("referenceRegistry", "setTreasury", "action.setTreasury", {}, { onDone: reload }),
        act("referenceRegistry", "setIssuanceLeadTime", "action.setIssuanceLeadTime", { leadTime: { kind: "days" } }, { onDone: reload }),
        act("referenceRegistry", "setStablecoin", "action.setStablecoin", {}, { onDone: reload }),
        act("referenceRegistry", "setDocumentType", "action.setDocumentType", {}, { onDone: reload }),
        act("referenceRegistry", "setOnboardingDocumentTypes", "action.setOnboardingDocumentTypes", {}, { onDone: reload }),
        act("standardsRegistry", "setStandard", "action.setStandard", {}, { onDone: reload }),
        act("standardsRegistry", "setMethodology", "action.setMethodology", {}, { onDone: reload }),
      )),
    section("admin.sponsorship",
      table([t("col.target"), t("col.selector"), t("col.active"), t("col.dailyLimit")], data.sponsorshipRules.items.map((r) => [r.target, r.selector, t(r.enabled ? "yes" : "no"), String(r.dailyLimit)]), t("empty.rules")),
      table([t("col.relayer"), t("col.active")], data.relayers.items.map((r) => [r.id, t(r.allowed ? "yes" : "no")]), t("empty.relayers")),
      actions(
        act("sponsorshipPolicy", "setRule", "action.setRule", { role: { kind: "role", allowAny: true } }, { onDone: reload }),
        act("sponsorshipPolicy", "setRelayer", "action.setRelayer", {}, { onDone: reload }),
      )),
  );
};
