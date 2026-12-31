import { canonical, head, live, synced, asOf } from "../data/current.ts";
import { gql, type Page } from "../data/indexer.ts";
import { t } from "../i18n/i18n.ts";
import { h } from "../ui/dom.ts";
import { link, table, tonnes, utcDate } from "../ui/format.ts";

// Isolate each organisation label and reveal formatting controls as code points.
export function organisationLabel(raw: string) {
  const visible = raw.replace(/[\p{Cf}\p{Cc}\p{Zl}\p{Zp}]/gu, (value) =>
    "[U+" + value.codePointAt(0)!.toString(16).toUpperCase().padStart(4, "0") + "]");
  return h("bdi", { class: "organisation" }, visible);
}

interface Receipt {
  id: string;
  amount: string;
  beneficiary: string;
  vintageId: string;
  timestamp: string;
}

type Filter = { holder?: string; vintageId?: string };

export function history(base: string, [direction, cursor]: string[], filter: Filter = {}) {
  const size = 50;
  const valid = cursor && /^[1-9][0-9]{0,77}$/.test(cursor);
  const newer = valid && direction === "newer";
  const older = valid && direction === "older";
  const vars: Record<string, string> = {};
  const fields: string[] = [];
  const types: string[] = [];
  if (newer || older) {
    fields.push(newer ? "id_gt: $cursor" : "id_lt: $cursor");
    types.push("$cursor: BigInt!");
    vars.cursor = cursor!;
  }
  if (filter.vintageId) {
    fields.push("vintageId: $vintage");
    types.push("$vintage: BigInt!");
    vars.vintage = filter.vintageId;
  }
  if (filter.holder) {
    fields.push("holder: $holder");
    types.push("$holder: String!");
    vars.holder = filter.holder;
  }
  const signature = types.length ? "(" + types.join(",") + ")" : "";
  const where = fields.length ? "where: {" + fields.join(",") + "}," : "";
  const query = "query" + signature + " { retirements(" + where +
    'orderBy:"id",orderDirection:"' + (newer ? "asc" : "desc") + '",limit:' + (size + 1) +
    ") { items { id amount beneficiary vintageId timestamp } } }";

  return live(async () => {
    const block = await head("retirementRegistry");
    const fresh = await synced(block);
    const { retirements } = await gql<{ retirements: Page<Receipt> }>(query, vars);
    await canonical(block);
    const more = retirements.items.length > size;
    const rows = retirements.items.slice(0, size);
    if (newer) rows.reverse();
    const nav = h("nav", { class: "inline", "aria-label": t("read.page") });
    if (newer || older) nav.append(link(base, t("read.first")));
    if (rows.length && (older || (newer && more))) nav.append(link(base + "/newer/" + rows[0]!.id, t("read.newer")));
    if (rows.length && (newer || more)) nav.append(link(base + "/older/" + rows.at(-1)!.id, t("read.older")));
    return [
      fresh ? asOf(block) : h("p", { class: "notice" }, t("read.waiting")),
      table([t("col.id"), t("col.date"), t("col.vintage"), t("col.amount"), t("col.beneficiary")],
        rows.map((r) => [
          link("#/certificate/" + r.id, "#" + r.id), utcDate(r.timestamp),
          link("#/vintage/" + r.vintageId, "#" + r.vintageId), tonnes(r.amount), organisationLabel(r.beneficiary),
        ]),
        t(fresh ? "empty.retirements" : "read.waiting")),
      nav,
    ];
  });
}
