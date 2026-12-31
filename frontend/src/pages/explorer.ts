// Public pages: landing, registry explorer, territory and vintage details, retirement certificate check.

import { formatUnits, keccak256, stringToHex, parseEventLogs, zeroHash, type Hex } from "viem";
import { contracts, publicClient } from "../contracts/contracts.ts";
import { asOf, canonical, head, live, seriesAt, synced } from "../data/current.ts";
import { history, organisationLabel } from "./receipts.ts";
import { gql, type Page } from "../data/indexer.ts";
import { verifyDocument } from "../documents/documents.ts";
import { network } from "../env.ts";
import { t } from "../i18n/i18n.ts";
import { h, shortHex } from "../ui/dom.ts";
import { address, badge, label, link, table, tonnes, utcDate } from "../ui/format.ts";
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

export const explorer: PageRender = async (root, params) => {
  root.append(
    section("explorer.territories", live(async () => {
      const block = await head("territoryRegistry");
      const fresh = await synced(block);
      const data = await gql<{ territorys: Page<TerritoryRow> }>(
        '{ territorys(orderBy:"id", orderDirection:"desc", limit: 200) { items { id status proponentTokenId standardId vvbTokenId validUntil issuedVintages } } }',
      );
      await canonical(block);
      return [
        fresh ? asOf(block) : h("p", { class: "notice" }, t("read.waiting")),
        table(
          [t("col.id"), t("col.status"), t("col.proponent"), t("col.standard"), t("col.vvb"), t("col.validUntil"), t("col.vintages")],
          data.territorys.items.map((x) => [
            link("#/territory/" + x.id, "#" + x.id),
            fresh ? badge("territory", x.status === 10 && block.timestamp > BigInt(x.validUntil) ? 11 : x.status) : "—",
            "#" + x.proponentTokenId, x.standardId, x.vvbTokenId === "0" ? "—" : "#" + x.vvbTokenId, utcDate(x.validUntil), x.issuedVintages,
          ]), t(fresh ? "empty.territories" : "read.waiting")),
      ];
    })),
    section("explorer.retirements", history("#/explorer", params)),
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
    live(async () => {
      const block = await head("territoryRegistry");
      const territory = await publicClient.readContract({
        ...contracts.territoryRegistry, functionName: "getTerritory", args: [BigInt(x.id)], blockNumber: block.number,
      });
      await canonical(block);
      return [
        h("h2", {}, t("territory.title", { id: x.id }), " ", badge("territory", territory.status)),
        asOf(block), kv([["col.validFrom", utcDate(territory.validFrom)], ["col.validUntil", utcDate(territory.validUntil)]]),
      ];
    }),
    section("territory.details", kv([
      ["col.name", x.name ?? "—"],
      ["col.proponent", `#${x.proponentTokenId}`],
      ["col.standard", x.standardId],
      ["col.methodology", x.methodologyId],
      ["col.vvb", x.vvbTokenId === "0" ? "—" : `#${x.vvbTokenId}`],
      ["col.article6", label("article6", x.article6Mode)],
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

export const vintagePage: PageRender = async (root, [id, ...params]) => {
  const data = await gql<{
    vintage: { id: string; territoryId: string; status: number; periodStart: string; periodEnd: string; tonnes: string; bufferBps: number; token: string; reportHash: Hex; reportUri: string | null; monitoringReportHash: Hex; monitoringReportUri: string | null; actualTonnes: string; shortfallTonnes: string; verifiedThrough: string; retiredAmount: string; article6Mode: number; correspondingAdjustment: boolean; vvbTokenId: string } | null;
    activitys: Page<{ event: string; timestamp: string; txHash: string }>;
  }>(
    `query($id: BigInt!, $subject: String!) {
      vintage(id: $id) { id territoryId status periodStart periodEnd tonnes bufferBps token reportHash reportUri monitoringReportHash monitoringReportUri actualTonnes shortfallTonnes verifiedThrough retiredAmount article6Mode correspondingAdjustment vvbTokenId }
      activitys(where: { subjectId: $subject }, orderBy: "blockNumber", orderDirection: "desc") { items { event timestamp txHash } }
    }`,
    { id, subject: `vintage:${id}` },
  );
  const v = data.vintage;
  if (!v) {
    root.append(h("p", { class: "empty" }, t("empty.notFound")));
    return;
  }
  root.append(
    live(async () => {
      const block = await head("vintageRegistry", "retirementRegistry");
      const state = await seriesAt(BigInt(v.id), block);
      const current = state.v;
      await canonical(block);
      return [
        h("h2", {}, t("vintage.title", { id: v.id }), " ", badge("vintage", current.status)),
        section("vintage.details", asOf(block), kv([
          ["col.territory", link("#/territory/" + current.territoryId, "#" + current.territoryId)],
          ["col.period", utcDate(current.periodStart) + " – " + utcDate(current.periodEnd)],
          ["col.verifiedThrough", utcDate(current.verifiedThrough)],
          ["col.tonnes", String(current.tonnes)],
          ["col.buffer", String(current.bufferBps / 100) + "%"],
          ["col.actualTonnes", state.issued ? String(current.actualTonnes) : "—"],
          ["col.coverage", coverage(state)],
          ...decisionRows(state),
          ["col.shortfall", state.issued ? tonnes(state.gap) : "—"],
          ["col.retired", state.issued ? tonnes(state.retired) : "—"],
          ["col.article6", label("article6", current.article6Mode)],
          ["col.correspondingAdjustment", t(current.correspondingAdjustment ? "yes" : "no")],
          ["col.token", state.issued ? address(current.token) : "—"],
          ["col.supply", state.issued ? tonnes(state.supply) : "—"],
          ["col.locked", state.issued ? tonnes(state.locked) + " (" + label("buffer", state.bufferStatus) + ")" : "—"],
          ["col.report", documentLink(v.reportUri, v.reportHash, current.reportHash)],
          ["col.monitoringReport", documentLink(v.monitoringReportUri, v.monitoringReportHash, current.monitoringReportHash)],
        ])),
      ];
    }),
    section("vintage.retirements", history("#/vintage/" + v.id, params, { vintageId: v.id })),
    section("vintage.activity", activityTable(data.activitys.items)),
  );
};

function documentLink(uri: string | null, indexed: Hex, current: Hex) {
  if (!uri || indexed !== current) return current === zeroHash ? "—" : h("code", { title: current }, shortHex(current));
  return h("span", {}, h("a", { href: uri, target: "_blank", rel: "noopener" }, t("doc.open")), " ", verifyButton(uri, current));
}

function decisionRows(state: Awaited<ReturnType<typeof seriesAt>>): [string, Node | string][] {
  if (!state.issued) return [];
  const d = state.decision;
  const kind = d.kind === 1 ? t("read.issue") : d.kind === 2 ? t("read.monitor") : t("read.correction");
  return [
    ["read.decision", t("read.revision", { kind, revision: d.revision, block: d.blockNumber })],
    ["read.verified", h("code", { title: d.basisHash }, shortHex(d.basisHash))],
    ["read.decisionVvb", "#" + d.vvbTokenId],
  ];
}

function coverage(state: Awaited<ReturnType<typeof seriesAt>>) {
  if (!state.issued) return t("read.unissued");
  if (state.gap > 0n) return h("strong", { class: "error" },
    t("certificate.shortfall", { tonnes: formatUnits(state.gap, 18) }), " ", t("read.blocked"));
  return t(state.allowed ? "certificate.covered" : "read.lock");
}

// The index is used only to discover the transaction hash. Verify the event
// against the active registry before linking it to the on-chain receipt.
async function receiptLink(id: string) {
  try {
    const { retirement } = await gql<{ retirement: { txHash: Hex } | null }>(
      "query($id: BigInt!) { retirement(id: $id) { txHash } }", { id },
    );
    if (retirement) {
      const hash = retirement.txHash;
      const receipt = await publicClient.getTransactionReceipt({ hash });
      const logs = receipt.logs.filter((log) => log.address.toLowerCase() === contracts.retirementRegistry.address.toLowerCase());
      const events = parseEventLogs({ abi: contracts.retirementRegistry.abi, logs, eventName: "Retired" });
      if (receipt.status === "success" && events.some((event) => event.args.retirementId === BigInt(id))) {
        return network.explorerUrl
          ? h("a", { href: network.explorerUrl + "/tx/" + hash, target: "_blank", rel: "noopener", title: hash }, shortHex(hash))
          : h("code", { title: hash }, shortHex(hash));
      }
    }
  } catch { /* An unavailable index cannot invalidate a permanent receipt. */ }
  return t("read.waitTx");
}

export const certificatePage: PageRender = async (root, [id]) => {
  const input = h("input", { type: "text", value: id ?? "", placeholder: t("certificate.placeholder") }) as HTMLInputElement;
  root.append(section("certificate.title", h("form", { class: "inline", onsubmit: (e: Event) => { e.preventDefault(); location.hash = `#/certificate/${input.value.trim()}`; } }, input, h("button", { type: "submit" }, t("certificate.check")))));
  if (!id) return;
  if (!/^[1-9][0-9]*$/.test(id)) {
    root.append(h("p", { class: "error" }, t("error.invalidNumber", { field: t("col.id") })));
    return;
  }
  root.append(live(async () => {
    const block = await head("vintageRegistry", "retirementRegistry");
    const count = await publicClient.readContract({
      ...contracts.retirementRegistry, functionName: "retirementCount", blockNumber: block.number,
    });
    if (BigInt(id) > count) {
      await canonical(block);
      return [asOf(block), h("p", { class: "empty" }, t("certificate.notFound", { id }))];
    }
    const r = await publicClient.readContract({
      ...contracts.retirementRegistry, functionName: "getRetirement", args: [BigInt(id)], blockNumber: block.number,
    });
    const [state, transaction, review] = await Promise.all([
      seriesAt(r.vintageId, block), receiptLink(id),
      publicClient.readContract({
        ...contracts.retirementRegistry, functionName: "beneficiaryReview", args: [BigInt(id)], blockNumber: block.number,
      }),
    ]);
    if (!state.issued || state.v.token.toLowerCase() !== r.token.toLowerCase() || state.v.territoryId !== r.territoryId) {
      throw new Error(t("read.unknown"));
    }
    const source = review.status === 1 || review.status === 2 ? await Promise.all([
      publicClient.readContract({ ...contracts.retirementRegistry, functionName: "reviewSource",
        args: [review.sourceHash], blockNumber: block.number }),
      publicClient.readContract({ ...contracts.retirementRegistry, functionName: "registryVersion", blockNumber: block.number }),
    ]).catch(() => undefined) : undefined;
    await canonical(block);
    const nameStatuses = [t("read.declared"), t("read.checked"), t("read.corrected"), t("read.disputed")];
    let nameStatus = nameStatuses[review.status];
    const record = source?.[0];
    const matches = record && record.registry !== zeroHash && record.basis.receipt === BigInt(id) &&
      record.basis.revision === review.revision && record.basis.reviewer === review.vvbTokenId &&
      record.basis.nameHash === keccak256(stringToHex(review.organisation));
    if (review.status === 1 || review.status === 2) {
      if (!matches || source?.[1] !== record.version || record.basis.validUntil <= block.timestamp) nameStatus = t("read.noBasis");
      if (record?.revoked) nameStatus = t("read.revoked");
    }
    if (!nameStatus || (review.revision === 0n) !== (review.status === 0)) throw new Error(t("read.unknown"));
    const reviewFields: [string, Node | string][] = [
      ["read.declaredName", organisationLabel(r.beneficiary)],
      ["read.nameStatus", review.status === 3 ? h("strong", { class: "error" }, nameStatus) : nameStatus],
      ["read.nameVersion", String(review.revision)],
    ];
    if (review.status === 2) reviewFields.push(["read.reviewedName", organisationLabel(review.organisation)]);
    if (review.status !== 0) reviewFields.push(
      review.vvbTokenId === 0n ? ["read.holderDispute", address(review.reviewer)] :
        ["read.reviewer", h("span", {}, "#" + review.vvbTokenId + " ", address(review.reviewer))],
      ["read.source", h("code", {}, review.sourceHash)],
    );
    if (matches) reviewFields.push(
      ["read.registry", h("code", {}, record.registry)],
      ["read.basisVersion", String(record.version)],
      ["read.sourceOfficer", address(record.attestor)],
      ["read.beneficiaryId", h("code", {}, record.basis.beneficiaryId)],
      ["read.sourceExpiry", record.basis.validUntil <= 8640000000000n
        ? new Date(Number(record.basis.validUntil) * 1000).toISOString() : record.basis.validUntil.toString()],
    );
    return [h("section", { class: "card certificate" },
      h("h2", {}, t("certificate.heading", { id })),
      h("p", { class: "big" }, tonnes(r.amount)), h("p", {}, t("read.permanent")),
      kv([
        ...reviewFields,
        ["col.date", utcDate(r.timestamp)],
        ["col.coverage", coverage(state)],
        ["read.origin", asOf(block)],
        ["read.hash", h("code", { title: block.hash }, shortHex(block.hash))],
        ["col.actualTonnes", String(state.v.actualTonnes) + " t"],
        ["col.supply", tonnes(state.supply)],
        ["col.retired", tonnes(state.retired)],
        ["read.issueThrough", utcDate(state.v.verifiedThrough)],
        ...decisionRows(state),
        ["col.vintage", link("#/vintage/" + r.vintageId, "#" + r.vintageId)],
        ["col.territory", link("#/territory/" + r.territoryId, "#" + r.territoryId)],
        ["col.correspondingAdjustment", t(r.correspondingAdjustment ? "yes" : "no")],
        ["col.holder", address(r.holder)],
        ["col.purposeHash", h("code", {}, r.purposeHash)],
        ["col.tx", transaction],
      ]))];
  }));
};
