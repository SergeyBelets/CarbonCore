import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { register } from "./legacy-register.mjs";

const row = { source_ref: "S1", event_ref: "E1", object_ref: "O1", kind: "installment", line_ref: "L1", part_ref: "P1",
  profile_ref: "U1", route: "direct", external_ref: "N1", quota_block: 11, action_block: null, final_block: 98,
  finality_state: "FINAL", quota_units: 1, action_state: "NOT_EXECUTED", late_checked: true,
  prior_credit: false, decision_ref: "D1", reviewers: ["A","B"] };
function setup(t) {
  const dir = mkdtempSync(join(tmpdir(), "cc-legacy-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const db = join(dir, "review.sqlite");
  assert.throws(() => register("append", db, [row]));
  assert.equal(existsSync(db), false);
  register("init", db);
  assert.throws(() => register("init", db));
  return db;
}

test("two simultaneous imports and a replay open one review, late evidence changes its state", async t => {
  const db = setup(t);
  const input = db + ".json";
  writeFileSync(input, JSON.stringify([row]));
  const cli = fileURLToPath(new URL("./legacy-register.mjs", import.meta.url));
  const run = async () => JSON.parse((await promisify(execFile)(process.execPath, [cli, "append", db, input])).stdout);
  const results = await Promise.all([run(), run()]);
  assert.deepEqual(results.map(x => x.opened).sort(), [0,1]);
  assert.deepEqual(results.map(x => x.report[0].ticket), [1,1]);
  assert.equal(register("append", db, [Object.fromEntries(Object.entries(row).reverse())]).added, 0);
  assert.equal(register("append", db, [{ ...row, route: "relay", external_ref: "N2" }]).opened, 0);
  register("append", db, [{ ...row, action_state: "EXECUTED", action_block: 19 }]);
  const final = register("status", db);
  assert.deepEqual([final.observed, final.issued, final.report[0].state, final.report[0].ticket], [3,0,"LOOK_UP_RECEIPT",1]);
});

test("incomplete or conflicting origins suspend a case across imports, no partial write on a bad batch", t => {
  const db = setup(t);
  assert.throws(() => register("append", db, [row, { ...row, unknown: "field" }]));
  assert.equal(register("status", db).observed, 0);
  register("append", db, [row]);
  assert.equal(register("append", db, [{ event_ref: "E1" }]).report[0].state, "HOLD_CONFLICT");
  const next = register("append", db, [{ ...row, source_ref: "S2", decision_ref: "D2", event_ref: "E2" }]);
  assert.deepEqual(next.report.map(x => x.state), ["HOLD_CONFLICT","HOLD_SOURCE","HOLD_CONFLICT"]);
  assert.equal(next.opened, 0);
  assert.equal(next.issued, 0);
});

test("an independent installment can be reviewed and prior credit supersedes an old ticket", t => {
  const db = setup(t);
  const another = { ...row, source_ref: "S2", event_ref: "E2", external_ref: "N2", part_ref: "P2", decision_ref: "D2" };
  assert.equal(register("append", db, [row, another]).opened, 2);
  const recheck = register("append", db, [{ ...row, prior_credit: true }]);
  assert.deepEqual(recheck.report.map(x => x.state), ["ALREADY_RECORDED","REVIEW_ONCE"]);
  assert.equal(recheck.issued, 0);
});
