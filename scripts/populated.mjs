import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { keccak256, stringToHex, zeroAddress, zeroHash } from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import * as abi from "../abi/index.ts";
import { inspectState, inspectIndex } from "../contracts/script/reconcile-index.mjs";
import { localIndex } from "./local-index.mjs";

const digest = value => keccak256(stringToHex(value));

export async function populated({ t, node, client, d, tx, admin, vvb, buyer, owner, expert, id, admit, unit, token, clock, roles }) {
  const alt = privateKeyToAccount(generatePrivateKey());
  await clock.setBalance({ address: alt.address, value: 30n * unit });
  const profile = await tx(alt, d.participantNft, abi.ParticipantNFTAbi, "createProfile", [zeroHash, "ipfs://extra"]);
  const secondId = BigInt(profile.logs[0].topics[3]);
  await roles(alt, "applyForAccreditation", [secondId, 1n, digest("other vvb")]);
  await roles(admin, "approveAccreditation", [secondId, 1n]);
  const retirement = (account, fn, ...args) => tx(account, d.retirementRegistry, abi.RetirementRegistryAbi, fn, args);
  const receipt = () => client.readContract({ address: d.retirementRegistry, abi: abi.RetirementRegistryAbi,
    functionName: "getRetirement", args: [1n] });
  const readVintage = fn => client.readContract({ address: d.vintageRegistry, abi: abi.VintageRegistryAbi, functionName: fn, args: [1n] });
  const immutable = await receipt();
  const validUntil = (await client.getBlock()).timestamp + 86400n;
  await retirement(admin, "setIdentitySource", expert.address, digest("example register"));
  for (const profile of [id(buyer), id(owner), id(vvb), secondId]) {
    await retirement(expert, "attestOrganisation", profile, digest("org-" + profile), digest("doc-" + profile), validUntil);
  }
  async function review(signer, reviewer, revision, name) {
    const source = digest("source-" + revision);
    await retirement(expert, "approveReviewSource", source, {
      receipt: 1n, revision, reviewer, beneficiaryId: digest("registry beneficiary"), nameHash: digest(name), validUntil,
    });
    await retirement(signer, "reviewBeneficiary", 1n, revision - 1n, name, source);
  }
  await review(vvb, id(vvb), 1n, "Fixture");
  await retirement(buyer, "disputeBeneficiary", 1n, 1n, digest("dispute"));
  await tx(buyer, d.otcMarket, abi.OTCMarketAbi, "createRfq", [id(buyer), token, unit, digest("RFQ")]);
  await tx(owner, token, abi.VintageTokenAbi, "approve", [d.otcMarket, 3n * unit]);
  await tx(owner, d.otcMarket, abi.OTCMarketAbi, "createOrder", [{
    sellerTokenId: id(owner), kind: 0, settlement: 1, vintageToken: token, amount: 3n * unit,
    stablecoin: zeroAddress, pricePerToken: 0n, counterpartyTokenId: 0n,
  }]);
  await tx(vvb, d.vintageRegistry, abi.VintageRegistryAbi, "correctVolume", [1n, 900n, digest("corrected volume")]);
  assert.equal(await readVintage("isRetirable"), false);
  assert.equal((await readVintage("getVintage")).shortfallTonnes, 100n);
  const snapshots = [];
  async function replay(stage) {
    await tx(admin, d.addressBook, abi.AddressBookAbi, "lockWrites", []);
    const block = await client.getBlock();
    const state = await inspectState(client, d, block);
    const copies = [];
    for (const name of ["one","two"]) {
      const site = await localIndex(t, node, client, d, stage + name);
      const result = await inspectIndex(client, d, state, site.url);
      copies.push({ readyAt: site.first, verifiedAt: site.height, digest: result.digest });
      await site.stop();
    }
    assert.equal(copies[0].digest, copies[1].digest);
    assert.deepEqual(await receipt(), immutable);
    assert.equal(state.totals.retirement.count, stage === "gap" ? 1 : 2);
    assert.equal(state.totals.beneficiaryReview.count, stage === "gap" ? 2 : 3);
    snapshots.push({ stage, height: Number(block.number), events: state.events, inventory: state.totals,
      copies, quotaBuckets: state.quotaBuckets, charged: state.sponsored, grants: state.grants,
      gap: String((await readVintage("getVintage")).shortfallTonnes), retirable: await readVintage("isRetirable") });
    console.log("Pinned", stage, Number(block.number), "events", state.events.count);
  }
  await replay("gap");
  await admit();
  await review(alt, secondId, 3n, "Revised Organisation");
  await tx(owner, d.issuanceManager, abi.IssuanceManagerAbi, "settleShortfall", [1n]);
  assert.equal(await readVintage("isRetirable"), true);
  await retirement(buyer, "retire", id(buyer), token, unit, "Fixture", digest("second"));
  await replay("covered");
  writeFileSync(new URL("../contracts/deployments-out/loopback-populated.json", import.meta.url), JSON.stringify(snapshots, null, 2) + "\n");
}
