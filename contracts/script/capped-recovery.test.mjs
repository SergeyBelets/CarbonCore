import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { atomicJSON, confirmThrough, resumeFinalization, signingTip } from "./capped-recovery.mjs";

const previous = { maxFee: "38000000", tip: "1000000" };
const tip = 1_000_000n;

test("a lower cap cannot authorize another submission of an older signature", () => {
  assert.throws(() => signingTip(previous, 26_000_000n, tip), /FATAL:.*lower/);
  assert.throws(() => signingTip(previous, 37_999_999n, tip), /FATAL:.*lower/);
  assert.equal(signingTip(undefined, 26_000_000n, tip), tip);
});

test("keep the same signature until the ten percent replacement boundary", () => {
  assert.equal(signingTip(previous, 38_000_000n, tip), null);
  assert.equal(signingTip(previous, 41_799_999n, tip), null);
  assert.equal(signingTip(previous, 41_800_000n, tip), 1_100_000n);
  assert.equal(signingTip({ ...previous, tip: "1000001" }, 42_000_000n, tip), 1_100_002n);
  assert.equal(signingTip(previous, 42_000_000n, 2_000_000n), 2_000_000n);
});

const progress = {
  count: 2, total: 3, checked: 0, startNonce: 14, finalizeOnly: false,
  receiptAt: async (index) => ({ index }), onConfirmed: () => {},
};

test("missing and reverted receipts stop the next step on restart", async () => {
  const confirmed = [];
  await assert.rejects(confirmThrough({
    ...progress, receiptAt: async i => i === 1 ? null : { index: i },
    onConfirmed: i => confirmed.push(i),
  }), /nonce 15/);
  assert.deepEqual(confirmed, [0]);
  await assert.rejects(confirmThrough({
    ...progress, receiptAt: async () => { throw Error("reverted"); },
  }), /reverted/);
  assert.equal(await confirmThrough(progress), 2);
});

test("previously checked receipts need no extra RPC call until the next block", async () => {
  const calls = [];
  assert.equal(await confirmThrough({
    ...progress, checked: 1, receiptAt: async i => { calls.push(i); return { index: i }; },
  }), 2);
  assert.deepEqual(calls, [1]);
  for (const count of [-1, 0, 4, NaN]) {
    await assert.rejects(confirmThrough({ ...progress, checked: 1, count }), /FATAL/);
  }
});

test("finalization without replacement requires the same record and a complete set of receipts", async () => {
  const entry = { addressBook: "book-a", chainId: 31337 };
  const state = { record: { chainId: 31337, addressBook: "book-a" } };
  assert.equal(resumeFinalization(entry, state, false, "anvil"), true);
  assert.equal(resumeFinalization(entry, state, true, "anvil"), true);
  assert.equal(resumeFinalization(undefined, state, false, "anvil"), false);
  assert.throws(() => resumeFinalization(entry, null, false, "anvil"), /--replace/);
  const other = { ...entry, addressBook: "book-b" };
  assert.throws(() => resumeFinalization(other, state, false, "anvil"), /--replace/);
  assert.equal(resumeFinalization(other, state, true, "anvil"), false);
  await assert.rejects(confirmThrough({ ...progress, finalizeOnly: true }), /FATAL/);
  assert.equal(await confirmThrough({ ...progress, finalizeOnly: true, count: 3 }), 3);
});

test("incomplete writes leave the previous JSON readable and the working directory clean", () => {
  const dir = mkdtempSync(join(tmpdir(), "capped-recovery-"));
  try {
    const file = join(dir, "plan.json");
    atomicJSON(file, { first: true });
    if (process.platform !== "win32") assert.equal(statSync(file).mode & 0o077, 0);
    assert.throws(() => atomicJSON(file, { unsupported: 1n }), TypeError);
    assert.deepEqual(JSON.parse(readFileSync(file, "utf8")), { first: true });
    assert.deepEqual(readdirSync(dir), ["plan.json"]);
    atomicJSON(file, { final: true }, true);
    assert.deepEqual(JSON.parse(readFileSync(file, "utf8")), { final: true });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
