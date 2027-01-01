import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";
import { toHex } from "viem";
import { BudgetError, Treasury, loadLimits, type Snapshot } from "../src/budget.ts";
import { Admission, Busy } from "../src/admission.ts";
import { RpcQueue, type Lane } from "../src/rpc.ts";

const limits = loadLimits({ dailyWei: "1000", warnBps: 7000, stopBps: 9000, priceCapWei: "10", maxPending: 4, confirmations: 1 });
const msg = (i: number) => ({ id: toHex(i, { size: 32 }), hash: toHex(i + 10, { size: 32 }), nonce: i });
const s: Snapshot = { height: 100n, timestamp: 86399n, balance: 2000n, pending: 2000n, gasPrice: 10n, gas: 20n };
function open(t: Treasury) {
  const err = { reason: "NEW_LEDGER" };
  assert.throws(() => t.check(s, msg(0)), err);
  assert.throws(() => t.check(s, undefined, true), err);
  assert.throws(() => t.check(s, undefined, true), err);
  assert.throws(() => t.acknowledge(1, "operator", true), /Two healthy/);
  assert.throws(() => t.check({ ...s, height: 101n }, undefined, true), err);
  t.acknowledge(1, "operator", true);
  assert.equal(t.outstanding().length, 0);
}

test("operator gate requires two different good heads and cannot be opened by a probe", () => {
  const t = new Treasury(":memory:", "x", limits);
  assert.throws(() => t.acknowledge(1, "startup"), /reopen/);
  open(t);
  assert.equal(t.check(s), 200n);
  assert.throws(() => t.acknowledge(1, "operator", true));
  t.close();
});

test("persistent holds survive restarts, duplicate id, hash or nonce never reserves twice", () => {
  const dir = mkdtempSync(join(tmpdir(), "relay-test-"));
  const file = join(dir, "usage.sqlite");
  try {
    const t = new Treasury(file, "chain-a", limits);
    open(t);
    t.check(s, msg(1));
    t.close();
    const u = new Treasury(file, "chain-a", limits);
    const v = new Treasury(file, "chain-a", limits);
    for (const job of [{ ...msg(2), id: msg(1).id }, { ...msg(2), hash: msg(1).hash }, { ...msg(2), nonce: 1 }]) {
      assert.throws(() => v.check(s, job), { reason: "CONFLICT" });
    }
    assert.equal(u.outstanding().length, 1);
    assert.equal(v.check({ ...s, timestamp: 86400n, balance: 400n, pending: 200n }, msg(2)), 200n);
    assert.equal(u.outstanding().length, 2);
    assert.throws(() => u.check({ ...s, timestamp: 86400n, balance: 599n }), { reason: "FUNDS" });
    v.settle(msg(1).hash, 102n, 86401n, 157n);
    u.settle(msg(1).hash, 102n, 86401n, 157n);
    assert.throws(() => u.settle(msg(1).hash, 102n, 86401n, 159n));
    assert.equal(v.spent(0n), 0n);
    assert.equal(u.spent(1n), 157n);
    assert.throws(() => v.check(s), { reason: "RPC" });
    u.close(); v.close();
    assert.throws(() => new Treasury(file, "chain-b", limits), /scope/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("70 percent signals once, 90 percent stops inclusively, independent acknowledgement and recovery", () => {
  const t = new Treasury(":memory:", "x", limits);
  open(t);
  t.check({ ...s, gas: 70n }, msg(1));
  assert.equal(t.status().signals.filter(row => row.reason === "WARN").length, 1);
  assert.throws(() => t.check(s, msg(2)), { reason: "BUDGET" });
  assert.throws(() => t.check(s), { reason: "BUDGET" });
  assert.equal(t.status().signals.filter(row => row.reason === "BUDGET").length, 1);
  t.acknowledge(3, "accepted");
  t.settle(msg(1).hash, 101n, s.timestamp, 220n);
  for (const height of [102n, 103n]) assert.throws(() => t.check({ ...s, height }, undefined, true), BudgetError);
  t.acknowledge(4, "INC-101", true);
  t.check({ ...s, gas: 50n, height: 104n }, msg(3));
  assert.equal(t.status().signals.filter(row => row.reason === "WARN").length, 0);
  assert.equal(t.spent(0n), 220n);
  t.close();
});

test("exact wei and held capacity, excessive fee, missing fee, credit and invalid settings", () => {
  for (const [field, value] of [["warnBps", 9000], ["priceCapWei", 1], ["dailyWei", "1.5"], ["dailyWei", (1n << 256n).toString()],
    ["confirmations", 0], ["maxPending", -1]]) {
    assert.throws(() => loadLimits({ ...limits, dailyWei: "1000", priceCapWei: "10", [field]: value }));
  }
  const t = new Treasury(":memory:", "x", { ...limits, dailyWei: 1n << 150n, maxPending: 1 });
  open(t);
  const big = 1n << 110n;
  t.check({ ...s, gas: big, balance: 10n * big, pending: 10n * big }, msg(4));
  assert.throws(() => t.check(s), { reason: "CAPACITY" });
  assert.throws(() => t.settle(msg(4).hash, 100n, 1n, big * 10n + 1n));
  t.settle(msg(4).hash, 100n, 1n, big - 1n);
  assert.equal(t.spent(0n), big - 1n);
  assert.throws(() => t.check({ ...s, gasPrice: 11n }), { reason: "FEE" });
  assert.throws(() => t.check({ ...s, gasPrice: 0n }), { reason: "RPC" });
  assert.throws(() => t.check({ ...s, pending: 199n }), { reason: "FUNDS" });
  t.close();
});

test("saturated RPC takes 40/20/30/10, idle queues donate slots", async () => {
  const q = new RpcQueue(1, 150, 5000, [4, 2, 3, 1]);
  const order: Lane[] = [];
  const jobs = [q.run("start", async () => {})];
  for (const lane of ["start", "finish", "sync", "read"] as const) {
    for (let i = 0; i < 100; i++) jobs.push(q.run(lane, async () => { order.push(lane); }));
  }
  await Promise.all(jobs);
  assert.deepEqual(["read", "finish", "start", "sync"].map(k => order.slice(0, 100).filter(x => x === k).length), [40, 20, 30, 10]);
  assert.equal(order.length, 400);
});

test("bounded RPC never dispatches expired or disconnected work", async () => {
  const q = new RpcQueue(1, 1, 20, [4, 2, 3, 1]);
  const active = q.run("finish", () => delay(70));
  let called = 0;
  const late = assert.rejects(q.run("read", async () => called++), Busy);
  await assert.rejects(q.run("read", async () => called++), Busy);
  const stop = new AbortController();
  const aborted = assert.rejects(q.run("sync", async () => called++, stop.signal), Busy);
  stop.abort();
  await Promise.all([active, late, aborted]);
  assert.equal(called, 0);
});

test("round robin rotates verified organisations and limits an unattested group", async () => {
  const a = new Admission(12, 100);
  const order: string[] = [];
  await Promise.all(["a","a","a","b","b","c","c"].map(k => a.submit(async () => { order.push(k); }, k)));
  assert.equal(order.join(""), "abcabca");
  const held = a.admit("x", 1n, () => delay(30), "zero", 1);
  await assert.rejects(a.admit("y", 2n, async () => true, "zero", 1), Busy);
  await held;
  assert.equal(await a.admit("y", 2n, async () => true, "zero", 1), true);
});

test("an RPC interruption never clears an ambiguous send, even after apparently healthy heads", () => {
  const t = new Treasury(":memory:", "x", limits);
  open(t);
  t.check(s, msg(1));
  assert.equal(t.status().heldWei, "200");
  t.freeze("UNCERTAIN");
  t.freeze("RPC");
  assert.equal(t.status().recovery, "RECONCILE");
  assert.equal(t.status().current, 3);
  for (const height of [103n, 104n]) assert.throws(() => t.check({ ...s, height }, undefined, true), { reason: "UNCERTAIN" });
  assert.throws(() => t.acknowledge(3, "incident", true), /outstanding/);
  t.settle(msg(1).hash, 103n, 86399n, 50n);
  assert.throws(() => t.settle(msg(1).hash, 103n, 86400n, 50n), /Conflicting/);
  assert.equal(t.status().heldWei, "0");
  assert.throws(() => t.acknowledge(3, "incident", true), /Two healthy/);
  t.close();
});
