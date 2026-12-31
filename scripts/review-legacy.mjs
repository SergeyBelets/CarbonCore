// Read-only triage. No private material, DB connection, transactions or credit issuance.
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const ref = value => typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$/.test(value);
const block = n => Number.isSafeInteger(n) && n > 0;
const canonical = row => [row.object_ref, row.kind, row.line_ref, row.part_ref];
const tuple = row => JSON.stringify(canonical(row));

export function reviewLegacy(rows) {
  if (!Array.isArray(rows)) throw Error("Expected an array of redacted observations");
  const groups = new Map(), aliases = new Map(), conflicts = new Set(), output = [];
  for (const [i, row] of rows.entries()) {
    if (!row || typeof row !== "object") {
      output.push({ rows: [i + 1], state: "HOLD_SOURCE" });
      continue;
    }
    // A row without an origin can still share an event or invoice with an existing case.
    const key = ref(row.source_ref) ? row.source_ref : null;
    if (key === null) {
      output.push({ rows: [i + 1], state: "HOLD_SOURCE" });
    } else {
      const items = groups.get(key) ?? [];
      groups.set(key, items);
      items.push({ i, row });
    }
    const tags = [];
    if (canonical(row).every(ref)) tags.push("line:" + tuple(row));
    if (ref(row.event_ref)) tags.push("event:" + row.event_ref);
    if (ref(row.decision_ref)) tags.push("case:" + row.decision_ref);
    if (ref(row.route) && ref(row.external_ref)) tags.push("alias:" + JSON.stringify([row.route, row.external_ref]));
    for (const tag of tags) {
      const first = aliases.get(tag);
      if (first !== undefined && first !== key) { conflicts.add(first); conflicts.add(key); }
      aliases.set(tag, key);
    }
  }
  for (const [source, items] of groups) {
    const row = items[0].row;
    const every = predicate => items.every(x => predicate(x.row));
    let state = "HOLD_SOURCE";
    if (conflicts.has(source) || !every(r => tuple(r) === tuple(row) && r.profile_ref === row.profile_ref)) {
      state = "HOLD_CONFLICT";
    } else if (items.some(x => x.row.action_state === "EXECUTED" || block(x.row.action_block))) {
      state = "LOOK_UP_RECEIPT";
    } else if (items.some(x => x.row.prior_credit === true)) {
      state = "ALREADY_RECORDED";
    } else if (every(r => r.quota_units === 0 && r.quota_block === null)) {
      state = "NO_DEBIT";
    } else if (every(r => canonical(r).every(ref) && [r.event_ref,r.profile_ref,r.route,r.external_ref].every(ref) &&
         r.quota_units === 1 && block(r.quota_block) && r.quota_block === row.quota_block &&
         block(r.final_block) && r.final_block >= r.quota_block && r.finality_state === "FINAL" &&
         r.action_block === null && r.action_state === "NOT_EXECUTED" && r.late_checked === true &&
         r.prior_credit === false && ref(r.decision_ref) && r.decision_ref === row.decision_ref &&
         Array.isArray(r.reviewers) && r.reviewers.length === 2 && r.reviewers.every(ref) && r.reviewers[0] !== r.reviewers[1])) {
      state = "REVIEW_ONCE";
    }
    output.push({ rows: items.map(x => x.i + 1), source, state });
  }
  return output.sort((a,b) => a.rows[0] - b.rows[0]);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.length !== 3) throw Error("Pass one file of redacted legacy records");
  const report = reviewLegacy(JSON.parse(readFileSync(process.argv[2], "utf8")));
  console.log(JSON.stringify({ readOnly: true, issued: 0, report }, null, 2));
}
