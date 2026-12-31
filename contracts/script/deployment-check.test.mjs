import { test } from "node:test";
import assert from "node:assert/strict";
import { config } from "../../config/config.js";
import { startNode } from "../../relayer/test/anvil.ts";
import { inspectDeployment } from "./deployment-check.mjs";

test("release preflight verifies a local deployment and refuses mismatched manifests", { timeout: 240_000 }, async (t) => {
  const local = await startNode(18548);
  t.after(() => local.stop());
  const d = local.deployment;
  const network = { ...config.networks.anvil, deployment: d };
  const state = await inspectDeployment(network, local.rpcUrl, { requirePristine: true });
  await assert.rejects(inspectDeployment(network, local.rpcUrl, { requireLocked: true }), /controlled/);
  assert.equal(state.count, 0n);
  assert.equal(state.vintageHistory, false);
  assert.equal(state.nameHistory, false);
  assert.notEqual(state.store, d.referenceRegistry);
  await assert.rejects(inspectDeployment({ ...network, chainId: 1 }, local.rpcUrl), /chain IDs differ/);
  await assert.rejects(inspectDeployment({ ...network, adminSafe: d.forwarder }, local.rpcUrl), /Admin is/);
  for (const [field, expected] of [["vintageRegistry", /VintageRegistry is/], ["forwarder", /forwarder is/],
    ["vintageTokenImplementation", /Token implementation is/]]) {
    const deployment = { ...d, [field]: d.participantNft };
    await assert.rejects(inspectDeployment({ ...network, deployment }, local.rpcUrl), expected);
  }
});
