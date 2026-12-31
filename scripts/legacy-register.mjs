// A local, append-only register of redacted observations for manual review.
// Ticket numbers identify review cases. They do not authorise payment or quota changes.
import { DatabaseSync } from "node:sqlite";
import { openSync, closeSync, readFileSync, lstatSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { reviewLegacy, ref } from "./review-legacy.mjs";

const fields = Object.keys(JSON.parse(readFileSync(new URL("../docs/remediation/legacy.example.json", import.meta.url), "utf8"))[0]).sort();
const valid = (field, value) => {
  if (value === null) return true;
  if (field === "reviewers") return Array.isArray(value) && value.length <= 2 && value.every(ref);
  if (field === "late_checked" || field === "prior_credit") return typeof value === "boolean";
  if (field.endsWith("_block") || field === "quota_units") return Number.isSafeInteger(value) && value >= 0;
  return ref(value);
};
function record(row) {
  if (!row || typeof row !== "object" || Array.isArray(row) ||
      Object.keys(row).some(k => !fields.includes(k) || !valid(k, row[k])) ||
      ![row.event_ref, row.source_ref, row.decision_ref].some(ref)) throw Error("Invalid redacted observation");
  return JSON.stringify(Object.fromEntries(fields.filter(k => Object.hasOwn(row, k)).map(k => [k, row[k]])));
}

export function register(mode, file, rows) {
  if (!["init", "append", "status"].includes(mode) || !file.endsWith(".sqlite") ||
      (mode === "append" ? !Array.isArray(rows) || !rows.length : rows !== undefined)) {
    throw Error("Use init FILE.sqlite, append FILE.sqlite CASES.json or status FILE.sqlite");
  }
  if (mode === "init") closeSync(openSync(file, "wx", 0o600));
  if (!lstatSync(file).isFile()) throw Error("Expected an existing regular file");
  const db = new DatabaseSync(file, { readOnly: mode === "status" });
  try {
    db.exec("PRAGMA busy_timeout=10000");
    if (mode === "init") {
      db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; BEGIN IMMEDIATE");
      db.exec("CREATE TABLE observation (id INTEGER PRIMARY KEY, entry TEXT NOT NULL UNIQUE) STRICT");
      db.exec("CREATE TABLE review_case (id INTEGER PRIMARY KEY, origin TEXT NOT NULL UNIQUE) STRICT");
      db.exec("PRAGMA application_id=1128483922; PRAGMA user_version=1; COMMIT");
    }
    if (db.prepare("PRAGMA application_id").get().application_id !== 1128483922 ||
        db.prepare("PRAGMA user_version").get().user_version !== 1) throw Error("Wrong register or version");
    db.exec(mode === "append" ? "PRAGMA synchronous=FULL; BEGIN IMMEDIATE" : "BEGIN");
    let added = 0, opened = 0;
    if (mode === "append") {
      const insert = db.prepare("INSERT INTO observation(entry) VALUES(?) ON CONFLICT(entry) DO NOTHING");
      for (const row of rows) added += insert.run(record(row)).changes;
    }
    const all = db.prepare("SELECT entry FROM observation ORDER BY id").all().map(row => JSON.parse(row.entry));
    const report = reviewLegacy(all);
    const lookup = db.prepare("SELECT id FROM review_case WHERE origin=?");
    for (const item of report) {
      if (!item.source) continue;
      if (mode === "append" && item.state === "REVIEW_ONCE") {
        opened += db.prepare("INSERT INTO review_case(origin) VALUES(?) ON CONFLICT(origin) DO NOTHING").run(item.source).changes;
      }
      // Never reuse a previous positive status. Late evidence may freeze a numbered case.
      item.ticket = lookup.get(item.source)?.id ?? null;
      if (item.state === "REVIEW_ONCE" && item.ticket === null) throw Error("Missing review ticket");
    }
    db.exec("COMMIT");
    return { observed: all.length, added, opened, issued: 0, report };
  } catch (error) {
    if (db.isTransaction) db.exec("ROLLBACK");
    throw error;
  } finally { db.close(); }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [, , mode, file, input, ...tail] = process.argv;
  if (!file || tail.length || (mode === "append") !== Boolean(input)) throw Error("Invalid register arguments");
  const rows = input ? JSON.parse(readFileSync(input, "utf8")) : undefined;
  console.log(JSON.stringify(register(mode, file, rows), null, 2));
}
