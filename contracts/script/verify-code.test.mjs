import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, writeFileSync } from "node:fs";
import { createPublicClient, http, zeroHash } from "viem";
import { config } from "../../config/config.js";
import { startNode } from "../../relayer/test/anvil.ts";
import { addresses, inspectCode } from "./verify-code.mjs";

test("compare all 15 deployed contracts including constructor immutables at a canonical locked block",
  { timeout: 240_000 }, async t => {
  const local = await startNode(18558, undefined, true);
  t.after(() => local.stop());
  const d = local.deployment;
  const network = { ...config.networks.anvil, deployment: d };
  const names = new Map(Object.entries(addresses(d, undefined))
    .filter(([, address]) => address).map(([name, address]) => [address.toLowerCase(), name]));
  const client = createPublicClient({ transport: http(local.rpcUrl) });
  const block = await client.getBlock();
  const creations = {};
  for (let height = 1n; height <= block.number; height++) {
    const current = await client.getBlock({ blockNumber: height, includeTransactions: true });
    for (const tx of current.transactions) if (!tx.to) {
      const receipt = await client.getTransactionReceipt({ hash: tx.hash });
      creations[names.get(receipt.contractAddress.toLowerCase())] = tx.hash;
    }
  }
  const plan = { height: Number(block.number), blockHash: block.hash, creations, mode: "issuance" };
  const { result } = await inspectCode(network, local.rpcUrl, plan);
  assert.equal(result.length, 15);
  assert.equal(result.filter(row => row.kind === "internal").length, 1);
  assert.ok(result.every(row => row.runtimeSha256 === row.simulatedSha256 && row.runtimeMargin > 0 && row.initMargin > 0));
  for (const [change, message] of [
    [{ blockHash: zeroHash }, /checkpoint/],
    [{ creations: { ...creations, VintageRegistry: creations.OTCMarket } }, /Wrong creation/],
    [{ creations: {} }, /Require 14/],
    [{ deployers: { AddressBook: d.issuanceManager } }, /Wrong creation/],
  ]) await assert.rejects(inspectCode(network, local.rpcUrl, { ...plan, ...change }), message);
  mkdirSync("contracts/deployments-out", { recursive: true });
  writeFileSync("contracts/deployments-out/loopback-code.json", JSON.stringify({
    environment: "isolated-anvil", chainId: d.chainId, block: plan.height, blockHash: block.hash, result,
  }, null, 2) + "\n");
});
