import { test } from "node:test";
import assert from "node:assert/strict";
import { Admission, Busy } from "../src/admission.ts";

function gate() {
  let open!: () => void;
  const wait = new Promise<void>((resolve) => { open = resolve; });
  return { wait, open };
}

test("four jobs waiting for receipts cannot hold the next user's signer slot", async () => {
  const lane = new Admission(5, 1000);
  const receipts = gate();
  const order: number[] = [];
  const task = (n: number) => lane.admit("user" + n, BigInt(n), async () => {
    await lane.submit(async () => { order.push(n); });
    if (n < 5) await receipts.wait;
    return n;
  });
  const held = [1, 2, 3, 4].map(task);
  try {
    assert.equal(await task(5), 5);
    assert.deepEqual(order, [1, 2, 3, 4, 5]);
    await assert.rejects(task(1), Busy);
    await assert.rejects(lane.admit("user1", 6n, async () => {}), Busy);
    await assert.rejects(lane.admit("other", 1n, async () => {}), Busy);
  } finally { receipts.open(); }
  await Promise.all(held);
  assert.equal(await task(1), 1);
});

test("expired work is removed and never submitted later", async () => {
  const lane = new Admission(1, 20);
  const hold = gate();
  let submitted = 0;
  const first = lane.submit(() => hold.wait);
  const second = lane.submit(async () => { submitted++; });
  await assert.rejects(lane.submit(async () => {}), Busy);
  await assert.rejects(second, Busy);
  hold.open();
  await first;
  await lane.submit(async () => {});
  assert.equal(submitted, 0);
});

test("verification capacity, signer and nonce locks are released after failures", async () => {
  const lane = new Admission(1, 100);
  const hold = gate();
  assert.equal(lane.hasCapacity, true);
  const first = lane.verify(() => hold.wait);
  assert.equal(lane.hasCapacity, false);
  await assert.rejects(lane.verify(async () => {}), Busy);
  hold.open();
  await first;
  assert.equal(lane.hasCapacity, true);
  const run = (fail: boolean) => lane.verify(() => lane.admit("A", 1n, () => lane.submit(async () => {
    if (fail) throw new Error("cancelled");
    return "ok";
  })));
  await assert.rejects(run(true), /cancelled/);
  assert.equal(await run(false), "ok");
});
