// Match the chain log (including log position), end state and a rebuilt Ponder index.
// Only hashes and counts leave this process. No beneficiary name or signature is exported.
import { decodeEventLog, isHash, keccak256, stringToHex, zeroAddress } from "viem";
import * as abis from "../../abi/index.ts";
import { config } from "../../config/config.js";
import { packet } from "../../shared/packet.ts";
import { readGate, statusHeight, verifyIndex, verifyModules, releaseQuery } from "../../shared/release.ts";
import { sha256 } from "./verify-code.mjs";

function check(ok, field) { if (!ok) throw Error("Reconciliation stopped. " + field); }
const low = x => x.toLowerCase();
const byId = (a, b) => String(a[0]) < String(b[0]) ? -1 : String(a[0]) > String(b[0]) ? 1 : 0;
const digest = rows => sha256(JSON.stringify(rows));
const fields = {
  vintage: "id territoryId periodStart periodEnd status reportHash vvbTokenId tonnes bufferBps standardId methodologyId article6Mode loaHash correspondingAdjustment token monitoringReportHash actualTonnes shortfallTonnes verifiedThrough shortfallProcessed decisionRevision decisionBlock decisionVvbTokenId decisionBasis decisionKind retiredAmount",
  vintageToken: "id vintageId totalSupply lockedBalance bufferStatus",
  tokenBalance: "id token holder balance",
  retirement: "id participantTokenId holder token vintageId territoryId amount beneficiary purposeHash correspondingAdjustment timestamp",
  beneficiaryReview: "id retirementId revision vvbTokenId reviewer sourceHash status organisation txHash blockNumber",
  invoice: "id kind status territoryId issuerTokenId payerTokenId stablecoin amount paidAmount documentHash",
  order: "id kind settlement status sellerTokenId seller vintageToken amount stablecoin pricePerToken counterpartyTokenId rfqId pendingBuyerTokenId pendingBuyer",
  rfq: "id buyerTokenId buyer vintageToken amount detailsHash open",
  completedOperation: "id height txHash",
  relayer: "id allowed",
  sponsorshipRule: "id target selector enabled role dailyLimit",
  documentType: "id active name",
};
function summary(name, rows) {
  const values = rows.map(row => fields[name].split(" ").map(key => {
    const value = row[key];
    check(value !== null && value !== undefined, name + "." + key);
    if (["beneficiary", "organisation", "name"].includes(key)) return value;
    return low(String(value));
  })).sort(byId);
  check(new Set(values.map(row => row[0])).size === rows.length, "Duplicate " + name);
  return { count: values.length, sha256: digest(values) };
}
function activity(rows) {
  check(rows.every(isHash) && new Set(rows).size === rows.length, "Invalid or duplicate event");
  return { count: rows.length, sha256: digest(rows.sort()) };
}

export async function inspectState(client, d, block, range = 1000) {
  const height = block.number;
  const gate = await readGate(client, d, height);
  check(gate.controlled && !gate.open, "Require a locked production-mode book");
  await verifyModules(client, d, config.moduleKeys, height);
  const read = (address, abi, functionName, ...args) =>
    client.readContract({ address, abi, functionName, args, blockNumber: height });
  const targets = new Map([[low(d.addressBook), "AddressBook"]]);
  const keys = new Map();
  for (const [field, label] of Object.entries(config.moduleKeys)) {
    targets.set(low(d[field]), label.split(".").at(-1));
    keys.set(keccak256(stringToHex(label)), label.split(".").at(-1));
  }
  async function logs(address) {
    check(Number.isSafeInteger(range) && range > 0 && range <= 10000, "Invalid block range");
    const result = [];
    for (let fromBlock = BigInt(d.startBlock); fromBlock <= height; fromBlock += BigInt(range)) {
      const last = fromBlock + BigInt(range) - 1n;
      result.push(...await client.getLogs({ address, fromBlock, toBlock: last > height ? height : last }));
    }
    return result;
  }

  const moduleKey = new Map();
  const last = new Map();
  for (const log of await logs(d.addressBook)) {
    const ev = decodeEventLog({ ...log, abi: abis.AddressBookAbi });
    if (ev.eventName !== "ModuleSet") continue;
    const { key, previous, current } = ev.args;
    check(keys.has(key) && low(previous) === (last.get(key) ?? zeroAddress), "Broken module history");
    last.set(key, low(current));
    targets.set(low(current), keys.get(key));
    moduleKey.set(low(current), key);
  }
  check(last.size === keys.size, "Incomplete module history");
  for (const [field, label] of Object.entries(config.moduleKeys)) {
    check(last.get(keccak256(stringToHex(label))) === low(d[field]), "Pointers disagree with history");
  }

  const state = Object.fromEntries(Object.keys(fields).map(k => [k, []]));
  const series = await read(d.vintageRegistry, abis.VintageRegistryAbi, "vintageCount");
  for (let id = 1n; id <= series; id++) {
    const v = await read(d.vintageRegistry, abis.VintageRegistryAbi, "getVintage", id);
    const decision = await read(d.vintageRegistry, abis.VintageRegistryAbi, "coverageDecision", id);
    const retiredAmount = await read(d.retirementRegistry, abis.RetirementRegistryAbi, "retiredAmount", id);
    state.vintage.push({ id, ...v, decisionRevision: decision.revision, decisionBlock: decision.blockNumber,
      decisionVvbTokenId: decision.vvbTokenId, decisionBasis: decision.basisHash, decisionKind: decision.kind, retiredAmount });
    if (low(v.token) === zeroAddress) continue;
    targets.set(low(v.token), "VintageToken");
    const token = name => read(v.token, abis.VintageTokenAbi, name);
    const totalSupply = await token("totalSupply");
    const allowed = await read(d.vintageRegistry, abis.VintageRegistryAbi, "isRetirable", id);
    check(!allowed || totalSupply + retiredAmount <= v.actualTonnes * 10n ** 18n, "Uncovered retirement");
    state.vintageToken.push({ id: v.token, vintageId: id, totalSupply, lockedBalance: await token("lockedBalance"),
      bufferStatus: await token("bufferStatus") });
  }
  for (const [table, address, abi, method] of [
    ["invoice", d.invoiceManager, abis.InvoiceManagerAbi, "getInvoice"],
    ["order", d.otcMarket, abis.OTCMarketAbi, "getOrder"],
    ["rfq", d.otcMarket, abis.OTCMarketAbi, "getRfq"],
    ["retirement", d.retirementRegistry, abis.RetirementRegistryAbi, "getRetirement"],
  ]) {
    const count = await read(address, abi, table + "Count");
    for (let id = 1n; id <= count; id++) state[table].push({ id, ...await read(address, abi, method, id) });
  }
  const packets = [], holders = new Map(), rules = new Map(), payers = new Map(), docs = new Map();
  const quota = new Map(), active = new Map(), daily = new Map();
  const entries = [...targets.keys()];
  const all = [];
  for (let i = 0; i < entries.length; i += 32) all.push(...await logs(entries.slice(i, i + 32)));
  all.sort((a,b) => Number(a.blockNumber - b.blockNumber) || a.logIndex - b.logIndex);
  let grants = 0, sponsored = 0;
  for (const log of all) {
    const address = low(log.address);
    const name = targets.get(address);
    check(!log.removed && name, "Unstable event");
    const event = decodeEventLog({ ...log, abi: abis[name + "Abi"] });
    const kind = event.eventName;
    const a = event.args;
    if (name === "VintageToken" && !["Transfer", "BufferStatusChanged"].includes(kind)) continue;
    if (kind === "ModuleSet") active.set(a.key, low(a.current));
    if (name === "ReferenceRegistry" && active.get(moduleKey.get(address)) !== address) continue;
    packets.push(packet(log, log.transactionHash, log.blockNumber));
    if (name === "VintageToken" && kind === "Transfer") {
      for (const holder of [low(a.from), low(a.to)]) if (holder !== zeroAddress) holders.set(address + ":" + holder, { token: address, holder });
    }
    if (kind === "DocumentTypeSet") docs.set(String(a.documentTypeId), { id: a.documentTypeId, active: a.active, name: a.name });
    if (kind === "BeneficiaryReviewed") state.beneficiaryReview.push({
      id: a.retirementId + ":" + a.revision, ...a, txHash: log.transactionHash, blockNumber: log.blockNumber,
    });
    if (kind === "OperationGranted") grants++;
    if (kind === "OperationConsumed") {
      const grant = await read(d.addressBook, abis.AddressBookAbi, "operation", a.key);
      check(grant.completedBlock === log.blockNumber && low(grant.signer) === low(a.signer) &&
        low(grant.target) === low(a.target) && grant.profile === a.profile, "Operation journal");
      state.completedOperation.push({ id: a.key, height: log.blockNumber, txHash: log.transactionHash });
    }
    if (kind === "RelayerSet") payers.set(low(a.relayer), a.allowed);
    if (kind === "RuleSet") {
      const id = low(a.target) + ":" + a.selector;
      rules.set(id, { id, target: a.target, selector: a.selector, ...a.rule });
    }
    if (kind === "UsageRecorded") {
      const key = moduleKey.get(low(a.target));
      check(!!key, "Unknown quota scope");
      const logical = [key,a.selector,a.tokenId].join(":");
      const bucket = logical + ":" + a.day;
      const used = (daily.get(bucket) ?? 0) + 1;
      check(used === a.used && a.day <= block.timestamp / 86400n, "Quota sequence");
      daily.set(bucket, used);
      quota.set(logical, { target: last.get(key), selector: a.selector, profile: a.tokenId });
    }
    if (kind === "Sponsored") {
      sponsored++;
      check(await read(d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "sponsoredBlock", a.requestId) === log.blockNumber, "Sponsored receipt");
    }
  }
  check(sponsored === [...daily.values()].reduce((s,n) => s+n,0), "Unpaired charges");
  for (const [logical, q] of quota) {
    const used = await read(d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "usageToday", q.target, q.selector, q.profile);
    check(used === (daily.get(logical + ":" + block.timestamp / 86400n) ?? 0), "UTC quota mismatch");
  }
  for (const [id, entry] of holders) state.tokenBalance.push({ id, ...entry,
    balance: await read(entry.token, abis.VintageTokenAbi, "balanceOf", entry.holder) });
  for (const [id, allowed] of payers) {
    check(await read(d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "isRelayer", id) === allowed, "Relayer history");
    state.relayer.push({ id, allowed });
  }
  for (const row of rules.values()) {
    const current = await read(d.sponsorshipPolicy, abis.SponsorshipPolicyAbi, "getRule", row.target, row.selector);
    check(current.role === row.role && current.dailyLimit === row.dailyLimit && (!current.enabled || row.enabled),
      "Current sponsorship rule");
    state.sponsorshipRule.push(row);
  }
  for (const row of docs.values()) {
    check(await read(d.referenceRegistry, abis.ReferenceRegistryAbi, "isDocumentType", row.id) === row.active, "Document type");
    state.documentType.push(row);
  }
  check((await client.getBlock({ blockNumber: height })).hash === block.hash, "Changed block");
  const totals = Object.fromEntries(Object.keys(fields).map(k => [k, summary(k, state[k])]));
  return { gate, totals, events: activity(packets), grants, sponsored, quotaBuckets: daily.size,
    usageSha256: digest([...daily].sort(byId)) };
}

async function graph(base, query) {
  const res = await fetch(new URL("/graphql", base), { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ query }), signal: AbortSignal.timeout(15000), redirect: "error" });
  check(res.ok, "GraphQL status " + res.status);
  const payload = await res.json();
  check(!payload.errors?.length && payload.data, "GraphQL " + query.slice(0, 30));
  return payload.data;
}

async function readAll(base, table, attrs, where = "") {
  const rows = [];
  let cursor;
  do {
    const after = cursor ? ", after: " + JSON.stringify(cursor) : "";
    const query = "{ " + table + "s(orderBy: \"id\", limit: 500" + after + where + ") { items { " + attrs +
      " } pageInfo { hasNextPage endCursor } } }";
    const page = (await graph(base, query))[table + "s"];
    check(Array.isArray(page.items) && typeof page.pageInfo?.hasNextPage === "boolean", "Missing " + table);
    rows.push(...page.items);
    const next = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : null;
    check(!page.pageInfo.hasNextPage || (next && next !== cursor && page.items.length), "Bad cursor");
    cursor = next;
  } while (cursor);
  return rows;
}

export async function inspectIndex(client, d, state, base) {
  const status = await fetch(new URL("/status", base), { signal: AbortSignal.timeout(10000), redirect: "error" });
  check(status.ok && statusHeight(await status.json(), d.chainId) >= state.gate.height, "Lagging index");
  const rows = await graph(base, releaseQuery(d.addressBook));
  const gate = verifyIndex(rows, state.gate, d, config.moduleKeys);
  check(gate && (await client.getBlock({ blockNumber: BigInt(gate.height) })).hash === gate.blockHash, "Wrong lock block");
  for (const row of rows.moduleSlots.items) {
    check((await client.getBlock({ blockNumber: BigInt(row.fromBlock) })).hash === row.blockHash, "Wrong module block");
  }
  const events = activity((await readAll(base, "activity", "packet", ', where: { blockNumber_lte: "' + state.gate.height + '" }')).map(x => x.packet));
  check(events.sha256 === state.events.sha256, "Event history");
  const totals = {};
  for (const key of Object.keys(fields)) {
    const rows = await readAll(base, key, fields[key]);
    totals[key] = summary(key, rows);
    check(totals[key].sha256 === state.totals[key].sha256, "Inventory " + key);
  }
  return { events, totals, digest: digest([events, totals]) };
}
