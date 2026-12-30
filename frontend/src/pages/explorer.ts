// Public pages: landing, registry explorer, territory and vintage details, retirement certificate check.

import type { Hex } from "viem";
import { gql, type Page } from "../data/indexer.ts";
import { verifyDocument } from "../documents/documents.ts";
import { network } from "../env.ts";
import { t } from "../i18n/i18n.ts";
import { h, shortHex } from "../ui/dom.ts";
import { address, badge, enums, label, link, table, tonnes, utcDate } from "../ui/format.ts";
import { section, type PageRender } from "./common.ts";

export const home: PageRender = async (root) => {
  const stats = await gql<{ territorys: { totalCount: number }; vintages: { totalCount: number }; retirements: { totalCount: number } }>(
    "{ territorys { totalCount } vintages { totalCount } retirements { totalCount } }",
  );
  root.append(
    h("section", { class: "hero" },
      h("img", { src: "/img/logo-with-text.svg", alt: "CarbonCore", class: "hero-logo" }),
      h("h1", {}, t("home.title")),
      h("p", {}, t("home.subtitle")),
      h("p", { class: "muted" }, t("home.network", { network: network.name, chainId: network.chainId }))),
    h("div", { class: "stats" },
      h("div", { class: "stat" }, h("strong", {}, stats.territorys.totalCount), h("span", {}, t("home.territories"))),
      h("div", { class: "stat" }, h("strong", {}, stats.vintages.totalCount), h("span", {}, t("home.vintages"))),
      h("div", { class: "stat" }, h("strong", {}, stats.retirements.totalCount), h("span", {}, t("home.retirements")))),
    section("home.howTitle", h("ol", {}, ...["home.step1", "home.step2", "home.step3", "home.step4"].map((k) => h("li", {}, t(k))))),
  );
};

interface TerritoryRow { id: string; status: number; proponentTokenId: string; standardId: string; vvbTokenId: string; validUntil: string; issuedVintages: string }

export const explorer: PageRender = async (root) => {
  const data = await gql<{ territorys: Page<TerritoryRow>; retirements: Page<{ id: string; amount: string; beneficiary: string; vintageId: string; timestamp: string }> }>(
    `{ territorys(orderBy:"id", orderDirection:"desc", limit: 200) { items { id status proponentTokenId standardId vvbTokenId validUntil issuedVintages } }
       retirements(orderBy:"id", orderDirection:"desc", limit: 50) { items { id amount beneficiary vintageId timestamp } } }`,
  );
  root.append(
    section("explorer.territories", table(
      [t("col.id"), t("col.status"), t("col.proponent"), t("col.standard"), t("col.vvb"), t("col.validUntil"), t("col.vintages")],
      data.territorys.items.map((x) => [link(`#/territory/${x.id}`, `#${x.id}`), badge("territory", x.status), `#${x.proponentTokenId}`, x.standardId, x.vvbTokenId === "0" ? "—" : `#${x.vvbTokenId}`, utcDate(x.validUntil), x.issuedVintages]),
      t("empty.territories"))),
    section("explorer.retirements", table(
      [t("col.id"), t("col.date"), t("col.vintage"), t("col.amount"), t("col.beneficiary")],
      data.retirements.items.map((r) => [link(`#/certificate/${r.id}`, `#${r.id}`), utcDate(r.timestamp), link(`#/vintage/${r.vintageId}`, `#${r.vintageId}`), tonnes(r.amount), r.beneficiary]),
      t("empty.retirements"))),
  );
};

function kv(rows: [string, Node | string][]): HTMLElement {
  return h("dl", { class: "kv" }, ...rows.flatMap(([k, v]) => [h("dt", {}, t(k)), h("dd", {}, v)]));
}

function verifyButton(uri: string, hash: Hex): HTMLElement {
  const out = h("span", { class: "verify" });
  const button = h("button", { class: "small", type: "button" }, t("doc.verify"));
  button.addEventListener("click", () => {
    out.textContent = t("doc.checking");
    verifyDocument(uri, hash).then(
      (ok) => { out.textContent = t(ok ? "doc.match" : "doc.mismatch"); out.className = ok ? "verify ok" : "verify error"; },
      (e: Error) => { out.textContent = e.message; out.className = "verify error"; },
    );
  });
  return h("span", {}, button, " ", out);
}

function activityTable(items: { event: string; timestamp: string; txHash: string }[]): HTMLElement {
  return table([t("col.date"), t("col.event"), t("col.tx")], items.map((a) => [utcDate(a.timestamp), a.event, h("code", {}, shortHex(a.txHash))]), t("empty.activity"));
}

export const territoryPage: PageRender = async (root, [id]) => {
  const data = await gql<{
    territory: (TerritoryRow & { name: string | null; geometryHash: Hex; documentsRoot: Hex; methodologyId: string; article6Mode: number; validFrom: string; warningsReviewed: boolean }) | null;
    territoryDocuments: Page<{ documentTypeId: string; documentHash: Hex; uri: string; addedAt: string }>;
    vintages: Page<{ id: string; status: number; periodStart: string; periodEnd: string; tonnes: string; token: string }>;
    activitys: Page<{ event: string; timestamp: string; txHash: string }>;
    reversals: Page<{ vintageId: string; amount: string; unrecovered: string; timestamp: string }>;
  }>(
    `query($id: BigInt!, $subject: String!) {
      territory(id: $id) { id name status proponentTokenId standardId vvbTokenId validUntil issuedVintages geometryHash documentsRoot methodologyId article6Mode validFrom warningsReviewed }
      territoryDocuments(where: { territoryId: $id }, orderBy: "addedAt") { items { documentTypeId documentHash uri addedAt } }
      vintages(where: { territoryId: $id }, orderBy: "periodStart") { items { id status periodStart periodEnd tonnes token } }
      reversals(where: { territoryId: $id }) { items { vintageId amount unrecovered timestamp } }
      activitys(where: { subjectId: $subject }, orderBy: "blockNumber", orderDirection: "desc") { items { event timestamp txHash } }
    }`,
    { id, subject: `territory:${id}` },
  );
  const x = data.territory;
  if (!x) {
    root.append(h("p", { class: "empty" }, t("empty.notFound")));
    return;
  }
  root.append(
    h("h2", {}, t("territory.title", { id: x.id }), " ", badge("territory", x.status)),
    section("territory.details", kv([
      ["col.name", x.name ?? "—"],
      ["col.proponent", `#${x.proponentTokenId}`],
      ["col.standard", x.standardId],
      ["col.methodology", x.methodologyId],
      ["col.vvb", x.vvbTokenId === "0" ? "—" : `#${x.vvbTokenId}`],
      ["col.article6", label("article6", x.article6Mode)],
      ["col.validFrom", utcDate(x.validFrom)],
      ["col.validUntil", utcDate(x.validUntil)],
      ["col.warningsReviewed", t(x.warningsReviewed ? "yes" : "no")],
      ["col.geometryHash", h("code", {}, x.geometryHash)],
      ["col.documentsRoot", h("code", {}, x.documentsRoot)],
    ])),
    section("territory.documents", table(
      [t("col.type"), t("col.date"), t("col.hash"), t("col.document")],
      data.territoryDocuments.items.map((d) => [d.documentTypeId, utcDate(d.addedAt), h("code", {}, shortHex(d.documentHash)), h("span", {}, h("a", { href: d.uri, target: "_blank", rel: "noopener" }, t("doc.open")), " ", verifyButton(d.uri, d.documentHash))]),
      t("empty.documents"))),
    section("territory.vintages", table(
      [t("col.id"), t("col.status"), t("col.period"), t("col.tonnes"), t("col.token")],
      data.vintages.items.map((v) => [link(`#/vintage/${v.id}`, `#${v.id}`), badge("vintage", v.status), `${utcDate(v.periodStart)} – ${utcDate(v.periodEnd)}`, v.tonnes, v.token === "0x0000000000000000000000000000000000000000" ? "—" : address(v.token)]),
      t("empty.vintages"))),
    section("territory.reversals", table(
      [t("col.date"), t("col.vintage"), t("col.amount"), t("col.unrecovered")],
      data.reversals.items.map((r) => [utcDate(r.timestamp), `#${r.vintageId}`, tonnes(r.amount), tonnes(r.unrecovered)]),
      t("empty.reversals"))),
    section("territory.activity", activityTable(data.activitys.items)),
  );
};

export const vintagePage: PageRender = async (root, [id]) => {
  const data = await gql<{
    vintage: { id: string; territoryId: string; status: number; periodStart: string; periodEnd: string; tonnes: string; bufferBps: number; token: string; reportHash: Hex; reportUri: string | null; monitoringReportHash: Hex; monitoringReportUri: string | null; actualTonnes: string; shortfallTonnes: string; verifiedThrough: string; retiredAmount: string; article6Mode: number; correspondingAdjustment: boolean; vvbTokenId: string } | null;
    retirements: Page<{ id: string; amount: string; beneficiary: string; timestamp: string }>;
    activitys: Page<{ event: string; timestamp: string; txHash: string }>;
  }>(
    `query($id: BigInt!, $subject: String!) {
      vintage(id: $id) { id territoryId status periodStart periodEnd tonnes bufferBps token reportHash reportUri monitoringReportHash monitoringReportUri actualTonnes shortfallTonnes verifiedThrough retiredAmount article6Mode correspondingAdjustment vvbTokenId }
      retirements(where: { vintageId: $id }, orderBy: "id", orderDirection: "desc") { items { id amount beneficiary timestamp } }
      activitys(where: { subjectId: $subject }, orderBy: "blockNumber", orderDirection: "desc") { items { event timestamp txHash } }
    }`,
    { id, subject: `vintage:${id}` },
  );
  const v = data.vintage;
  if (!v) {
    root.append(h("p", { class: "empty" }, t("empty.notFound")));
    return;
  }
  const token = v.token === "0x0000000000000000000000000000000000000000" ? null : v.token;
  const tokenInfo = token
    ? (await gql<{ vintageToken: { totalSupply: string; lockedBalance: string; bufferStatus: number } | null }>(`query($id: String!) { vintageToken(id: $id) { totalSupply lockedBalance bufferStatus } }`, { id: token.toLowerCase() })).vintageToken
    : null;
  root.append(
    h("h2", {}, t("vintage.title", { id: v.id }), " ", badge("vintage", v.status)),
    section("vintage.details", kv([
      ["col.territory", link(`#/territory/${v.territoryId}`, `#${v.territoryId}`)],
      ["col.period", `${utcDate(v.periodStart)} – ${utcDate(v.periodEnd)}`],
      ["col.verifiedThrough", v.verifiedThrough === "0" ? "—" : utcDate(v.verifiedThrough)],
      ["col.tonnes", v.tonnes],
      ["col.buffer", `${v.bufferBps / 100}%`],
      ["col.actualTonnes", v.actualTonnes],
      ["col.shortfall", v.shortfallTonnes],
      ["col.retired", tonnes(v.retiredAmount)],
      ["col.article6", label("article6", v.article6Mode)],
      ["col.correspondingAdjustment", t(v.correspondingAdjustment ? "yes" : "no")],
      ["col.token", token ? address(token) : "—"],
      ["col.supply", tokenInfo ? tonnes(tokenInfo.totalSupply) : "—"],
      ["col.locked", tokenInfo ? `${tonnes(tokenInfo.lockedBalance)} (${label("buffer", tokenInfo.bufferStatus)})` : "—"],
      ["col.report", v.reportUri ? h("span", {}, h("a", { href: v.reportUri, target: "_blank", rel: "noopener" }, t("doc.open")), " ", verifyButton(v.reportUri, v.reportHash)) : "—"],
      ["col.monitoringReport", v.monitoringReportUri ? h("span", {}, h("a", { href: v.monitoringReportUri, target: "_blank", rel: "noopener" }, t("doc.open")), " ", verifyButton(v.monitoringReportUri, v.monitoringReportHash)) : "—"],
    ])),
    section("vintage.retirements", table(
      [t("col.id"), t("col.date"), t("col.amount"), t("col.beneficiary")],
      data.retirements.items.map((r) => [link(`#/certificate/${r.id}`, `#${r.id}`), utcDate(r.timestamp), tonnes(r.amount), r.beneficiary]),
      t("empty.retirements"))),
    section("vintage.activity", activityTable(data.activitys.items)),
  );
};

export const certificatePage: PageRender = async (root, [id]) => {
  const input = h("input", { type: "text", value: id ?? "", placeholder: t("certificate.placeholder") }) as HTMLInputElement;
  root.append(section("certificate.title", h("form", { class: "inline", onsubmit: (e: Event) => { e.preventDefault(); location.hash = `#/certificate/${input.value.trim()}`; } }, input, h("button", { type: "submit" }, t("certificate.check")))));
  if (!id) return;
  if (!/^[1-9][0-9]*$/.test(id)) {
    root.append(h("p", { class: "error" }, t("error.invalidNumber", { field: t("col.id") })));
    return;
  }
  const { retirement: r } = await gql<{ retirement: { id: string; participantTokenId: string; holder: string; token: string; vintageId: string; territoryId: string; amount: string; beneficiary: string; purposeHash: Hex; correspondingAdjustment: boolean; timestamp: string; txHash: Hex } | null }>(
    `query($id: BigInt!) { retirement(id: $id) { id participantTokenId holder token vintageId territoryId amount beneficiary purposeHash correspondingAdjustment timestamp txHash } }`,
    { id },
  );
  if (!r) {
    root.append(h("p", { class: "empty" }, t("certificate.notFound", { id })));
    return;
  }
  // The receipt is permanent; the coverage of its series can change later.
  const { vintage: series } = await gql<{ vintage: { status: number; shortfallTonnes: string } }>(
    `query($id: BigInt!) { vintage(id: $id) { status shortfallTonnes } }`,
    { id: r.vintageId },
  );
  const inShortfall = enums.vintage[series.status] === "SHORTFALL";
  root.append(h("section", { class: "card certificate" },
    h("h2", {}, t("certificate.heading", { id: r.id })),
    h("p", { class: "big" }, tonnes(r.amount)),
    kv([
      ["col.beneficiary", r.beneficiary],
      ["col.date", utcDate(r.timestamp)],
      ["col.coverage", h("span", { class: inShortfall ? "error" : "" }, inShortfall ? t("certificate.shortfall", { tonnes: series.shortfallTonnes }) : t("certificate.covered"))],
      ["col.vintage", link(`#/vintage/${r.vintageId}`, `#${r.vintageId}`)],
      ["col.territory", link(`#/territory/${r.territoryId}`, `#${r.territoryId}`)],
      ["col.correspondingAdjustment", t(r.correspondingAdjustment ? "yes" : "no")],
      ["col.holder", address(r.holder)],
      ["col.purposeHash", h("code", {}, r.purposeHash)],
      ["col.tx", network.explorerUrl ? h("a", { href: `${network.explorerUrl}/tx/${r.txHash}`, target: "_blank", rel: "noopener" }, shortHex(r.txHash)) : h("code", {}, shortHex(r.txHash))],
    ])));
};
