import { test } from "node:test";
import assert from "node:assert/strict";
import { assess, caps, sizes } from "./sizes.mjs";
import { config } from "../../config/config.js";

for (const [kind, cap] of Object.entries(caps)) {
  const warn = Math.ceil(0.8 * cap);
  for (const [length, expected] of [[warn - 1, "ok"], [warn, "warning"], [cap, "warning"], [cap + 1, "stop"]]) {
    test(kind + " at " + length + " bytes", () => assert.equal(assess(length, cap), expected));
  }
}

test("all deployable modules including the reference store have constructor arguments", () => {
  const rows = sizes();
  assert.equal(rows.length, 15);
  for (const row of rows) {
    assert.ok(row.argumentBytes >= 32, row.name);
    assert.ok(row.runtimeMargin >= 0 && row.initMargin >= 0, row.name);
    assert.equal(row.compiler.split("+")[0], "0.8.33");
  }
});

test("a longer configured prefix affects initcode independently of runtime", () => {
  const manager = (rows) => rows.find((row) => row.name === "IssuanceManager");
  const baseline = manager(sizes());
  const long = manager(sizes({ ...config.contracts, tokenNamePrefix: "A".repeat(caps.initcode) }));
  assert.equal(long.runtimeBytes, baseline.runtimeBytes);
  assert.ok(long.argumentBytes > baseline.argumentBytes);
  assert.equal(long.initStatus, "stop");
});
