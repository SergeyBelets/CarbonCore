import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { toHex } from "viem";
import { config } from "../config/config.js";
import { sizes } from "../contracts/script/sizes.mjs";
import { validatePlan, verifyBundle } from "../contracts/script/verify-release.mjs";
import { sha256 } from "../contracts/script/verify-code.mjs";
import { identity } from "./verification.mjs";
import { packet } from "../shared/packet.ts";

const address = n => toHex(n, { size: 20 });
const hash = n => toHex(n, { size: 32 });
const network = { chainId: 31337, adminSafe: address(1), deployment: { chainId: 31337, startBlock: 1, addressBook: address(2) } };
const plan = { chainId: 31337, book: address(2), blockHash: hash(123), height: 45, epoch: 3,
  mode: "resume", registrar: address(3), approver: address(4) };
const sources = ["http://127.0.0.1:8001","http://127.0.0.1:8002"];

test("separate roles, pinned chain and two distinct read models are required", () => {
  assert.deepEqual(validatePlan(network, plan, sources), sources);
  for (const edit of [{ chainId: 1 }, { book: address(4) }, { height: 0 }, { blockHash: "0x" }, { epoch: 0 },
    { registrar: plan.approver }, { approver: network.adminSafe }, { registrar: address(0) }]) {
    assert.throws(() => validatePlan(network, { ...plan, ...edit }, sources), /blocked/);
  }
  for (const indexes of [[sources[0]], [sources[0],sources[0] + "/"], [sources[0],"http://insecure.invalid"]]) {
    assert.throws(() => validatePlan(network, plan, indexes), /blocked/);
  }
});

test("evidence requires exact commit, trusted digest and matching files, local files cannot clear a public gate", t => {
  const dir = mkdtempSync(join(tmpdir(), "cc-evidence-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const files = {};
  const head = { commit: "a".repeat(40), clean: true };
  for (const name of ["code-sizes.json", "loopback-code.json", "loopback-index.json", "loopback-populated.json"]) {
    const bytes = JSON.stringify(name === "code-sizes.json" ? { commit: head.commit, results: sizes() } : { sample: name });
    files[name] = sha256(bytes);
    writeFileSync(join(dir, name), bytes);
  }
  const bytes = JSON.stringify({ ...head, origin: "local", status: "passed", files,
    lockSha256: sha256(readFileSync("package-lock.json")) });
  const expected = sha256(bytes);
  writeFileSync(join(dir, "verified.json"), bytes);
  assert.equal(verifyBundle(dir, expected, head, 31337).commit, head.commit);
  assert.throws(() => verifyBundle(dir, expected, head, 1), /GitHub/);
  assert.throws(() => verifyBundle(dir, "b".repeat(64), head, 31337), /Unapproved/);
  for (const delta of [{ commit: "c".repeat(40) }, { clean: false }]) {
    assert.throws(() => verifyBundle(dir, expected, { ...head, ...delta }, 31337), /dirty/);
  }
  writeFileSync(join(dir, "loopback-index.json"), "{}");
  assert.throws(() => verifyBundle(dir, expected, head, 31337), /Evidence/);
  assert.throws(() => identity(dir, { GITHUB_ACTIONS: "true" }), /checkout/);
  assert.equal(identity(dir, {}).clean, false);
  assert.equal(config.networks.anvil.chainId, 31337);
});

test("historical null padding matches live events, interior holes and different event positions do not", () => {
  const log = { address: address(1), topics: [hash(1), hash(2)], logIndex: 1, data: "0x" };
  const expected = packet(log, hash(3), 7n);
  assert.equal(packet({ ...log, topics: [...log.topics, null, null] }, hash(3), 7n), expected);
  assert.notEqual(packet({ ...log, logIndex: 2 }, hash(3), 7n), expected);
  assert.throws(() => packet({ ...log, topics: [hash(1), null, hash(2)] }, hash(3), 7n));
});

import { reviewLegacy } from "./review-legacy.mjs";
import { normalize } from "../contracts/script/prepare-operation.mjs";
import { InvoiceManagerAbi } from "../abi/index.ts";
import { encodeFunctionData } from "viem";

test("historical rows, aliases, late execution and incomplete or repeated approvals cannot create a credit", () => {
  const valid = { source_ref: "S1", event_ref: "E1", object_ref: "O1", kind: "installment", line_ref: "L1", part_ref: "P1",
    profile_ref: "U1", route: "direct", external_ref: "N1", quota_block: 11, action_block: null, final_block: 98,
    finality_state: "FINAL", quota_units: 1, action_state: "NOT_EXECUTED", late_checked: true,
    prior_credit: false, decision_ref: "D1", reviewers: ["A","B"] };
  const also = { ...valid, route: "relay", external_ref: "N2" };
  const report = (...rows) => reviewLegacy(rows).map(r => r.state);
  assert.deepEqual(report(valid, also), ["REVIEW_ONCE"]);
  assert.deepEqual(report(valid, { ...also, action_block: 92 }), ["LOOK_UP_RECEIPT"]);
  assert.deepEqual(report(valid, { ...also, prior_credit: true }), ["ALREADY_RECORDED"]);
  assert.deepEqual(report(valid, { ...also, source_ref: "S2" }), ["HOLD_CONFLICT","HOLD_CONFLICT"]);
  for (const field of Object.keys(valid)) {
    const missing = { ...valid };
    delete missing[field];
    assert.notEqual(report(missing)[0], "REVIEW_ONCE", field);
  }
  for (const change of [{ reviewers: ["A","A"] }, { quota_units: "1" }, { finality_state: "PENDING" },
    { action_state: "UNKNOWN" }, { late_checked: false }, { final_block: 5 }]) {
    assert.equal(report({ ...valid, ...change })[0], "HOLD_SOURCE");
  }
});

test("approval is bound to the reviewed invoice, canonical data and decimal origin", () => {
  const d = { ...network.deployment, invoiceManager: address(5) };
  const source = { review: "APPROVED", chainId: d.chainId, book: d.addressBook, signer: address(6),
    registrar: plan.registrar, epoch: "3", objectRef: hash(4), sourceRef: hash(110), evidenceHash: hash(33),
    module: "invoiceManager", line: "1", part: "2", profile: "6", validUntil: "1800000000",
    data: encodeFunctionData({ abi: InvoiceManagerAbi, functionName: "payWithStablecoin", args: [4n, 500n] }) };
  assert.equal(normalize(d, source).origin.part, 2n);
  for (const change of [{ review: "REVIEW" }, { objectRef: hash(3) }, { line: "2" }, { part: "01" }, { sourceRef: hash(0) },
    { profile: "-1" }, { data: source.data + hash(1).slice(2) }]) assert.throws(() => normalize(d, { ...source, ...change }));
});
