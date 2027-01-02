// Run from the root of a candidate with npm dependencies installed. No network or credentials.
import { readFileSync, mkdtempSync, writeFileSync, rmSync, cpSync, mkdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";
import { test } from "node:test";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

test("operator commands require a healthy ledger and the active incident before reopening", { timeout: 90000 }, async () => {
  const root = process.cwd();
  mkdirSync(join(root, "contracts/deployments-out"), { recursive: true });
  const dir = mkdtempSync(join(root, "contracts/deployments-out/finance-case-"));
  const file = join(dir, "test.sqlite");
  const policy = join(dir, "policy.json");
  const signer = "0x" + "1".repeat(40), book = "0x" + "2".repeat(40);
  const settings = { ...JSON.parse(readFileSync(join(root, "docs/remediation/relay.example.json"), "utf8")),
    chainId: 31337, book, epoch: 1, signer, evidenceHash: "0x" + "3".repeat(64), dailyWei: "1000",
    priceCapWei: "10", maxPending: 4, confirmations: 1, rpcPerSecond: 100 };
  const d = { addressBook: book, chainId: 31337 };
  const env = { CARBONCORE_NETWORK: "anvil", CARBONCORE_LEDGER: file, CARBONCORE_RELAY_POLICY: policy };

  function cli(args, error) {
    const x = spawnSync(process.execPath, ["relayer/src/finance.ts", ...args.split(" ")], { cwd: dir, env, encoding:"utf8" });
    if (error) {
      assert.equal(x.status, 1, args);
      assert.match(x.stderr, error);
      return;
    }
    assert.equal(x.status, 0, x.stderr);
    return JSON.parse(x.stdout);
  }
  try {
    cpSync(join(root, "config"), join(dir, "config"), { recursive: true });
    mkdirSync(join(dir, "relayer"));
    cpSync(join(root, "relayer/src"), join(dir,"relayer/src"), { recursive: true });
    cpSync(join(root,"relayer/package.json"), join(dir,"relayer/package.json"));
    writeFileSync(join(dir,"config/deployments.json"), JSON.stringify({ anvil: d }));
    writeFileSync(policy, JSON.stringify(settings));
    cli("status", /Existing local ledger required/);
    const { openControls } = await import(pathToFileURL(join(dir,"relayer/src/policy.ts")));
    const { treasury:t } = openControls(policy, file, d, signer);
    assert.equal(cli("status").state.pause, "NEW_LEDGER");
    assert.equal(cli("status").recovery, "OBSERVE");
    cli("ack 1 CASE-1", /explicit reopen/);
    const check = { timestamp:86399n, balance:2000n, pending:2000n, gasPrice:10n, gas:20n, height:100n };
    const observe = (height, reason) => assert.throws(() => t.check({ ...check, height }, undefined, true), {reason});
    observe(100n, "NEW_LEDGER"); observe(100n, "NEW_LEDGER");
    cli("reopen 1 CASE-1", /Two healthy/);
    observe(101n, "NEW_LEDGER");
    assert.equal(cli("reopen 1 CASE-1").state.pause,"");
    cli("reopen 1 CASE-1", /Unknown or acknowledged/);
    const job = {id:"0x"+"7".repeat(64),hash:"0x"+"9".repeat(64),nonce:2};
    t.check({ ...check, gas:70n, height:102n }, job);
    assert.equal(cli("status").heldWei, "700");
    assert.throws(() => t.check({ ...check, height:103n }), {reason:"BUDGET"});
    assert.equal(cli("ack 3 WARN-1").state.pause, "BUDGET");
    cli("reopen 4 CASE-2", /Two healthy/);
    t.settle(job.hash, 104n, 86399n, 220n);
    observe(105n,"BUDGET"); observe(106n,"BUDGET");
    assert.equal(cli("reopen 4 CASE-2").state.pause, "");
    assert.equal(cli("status").heldWei, "0");
    assert.equal(t.spent(0n),220n);
    assert.equal(t.spent(1n),0n);
    t.close();
    assert.throws(() => openControls(policy, file, d,book), /Invalid relay policy/);
    assert.equal(cli("status").recovery, "OPEN");
  } finally { rmSync(dir,{recursive:true,force:true}); }
});
