// OTC market and retirement.

import type { Address } from "viem";
import { contracts, publicClient } from "../contracts/contracts.ts";
import { gql, type Page } from "../data/indexer.ts";
import { t } from "../i18n/i18n.ts";
import { getState } from "../state/store.ts";
import { approveIfNeeded } from "../ui/actions.ts";
import { badge, enumOptions, label, link, money, table, tonnes, utcDate, address } from "../ui/format.ts";
import { act, actions, profileHasRole, requireWallet, roleNotice, section, type PageRender } from "./common.ts";

const reload = () => window.dispatchEvent(new HashChangeEvent("hashchange"));

interface OrderRow { id: string; kind: number; settlement: number; status: number; sellerTokenId: string; seller: string; vintageToken: string; amount: string; stablecoin: string; pricePerToken: string; counterpartyTokenId: string; pendingBuyerTokenId: string }

/// Stablecoin cost of a fill, rounded up exactly as OTCMarket does: ceil(amount × price / 1e18).
export function fillCost(amount: bigint, pricePerToken: bigint): bigint {
  const product = amount * pricePerToken;
  const unit = 10n ** 18n;
  return product / unit + (product % unit === 0n ? 0n : 1n);
}

async function prepareFill(args: unknown[]) {
  const order = (await publicClient.readContract({ ...contracts.otcMarket, functionName: "getOrder", args: [args[0] as bigint] })) as { settlement: number; stablecoin: Address; pricePerToken: bigint };
  if (order.settlement !== 0) return [];
  return approveIfNeeded(order.stablecoin, contracts.otcMarket.address, fillCost(args[2] as bigint, order.pricePerToken));
}

async function prepareListing(args: unknown[]) {
  const p = args[0] as { vintageToken: Address; amount: bigint };
  return approveIfNeeded(p.vintageToken, contracts.otcMarket.address, p.amount);
}

async function prepareQuote(args: unknown[]) {
  return approveIfNeeded(args[2] as Address, contracts.otcMarket.address, args[3] as bigint);
}

export const otcPage: PageRender = async (root) => {
  const data = await gql<{ orders: Page<OrderRow>; rfqs: Page<{ id: string; buyerTokenId: string; vintageToken: string; amount: string; createdAt: string }>; stablecoins: Page<{ id: string; symbol: string; decimals: number }> }>(`{
    orders(where: { status_in: [1, 2] }, orderBy: "id", orderDirection: "desc", limit: 200) { items { id kind settlement status sellerTokenId seller vintageToken amount stablecoin pricePerToken counterpartyTokenId pendingBuyerTokenId } }
    rfqs(where: { open: true }, orderBy: "id", orderDirection: "desc") { items { id buyerTokenId vintageToken amount createdAt } }
    stablecoins { items { id symbol decimals } }
  }`);
  const coins = new Map(data.stablecoins.items.map((c) => [c.id.toLowerCase(), c]));
  const price = (o: OrderRow) => {
    if (o.settlement === 1) return t("otc.fiatPrice");
    const c = coins.get(o.stablecoin.toLowerCase());
    if (!c) throw new Error(`Unknown stablecoin ${o.stablecoin}`);
    return `${money(o.pricePerToken, c.decimals, c.symbol)} / t`;
  };
  root.append(
    section("otc.orders", table(
      [t("col.id"), t("col.kind"), t("col.settlement"), t("col.status"), t("col.seller"), t("col.token"), t("col.amount"), t("col.price"), t("col.counterparty")],
      data.orders.items.map((o) => [`#${o.id}`, label("orderKind", o.kind), label("settlement", o.settlement), badge("order", o.status), `#${o.sellerTokenId}`, address(o.vintageToken), tonnes(o.amount), price(o), o.counterpartyTokenId === "0" ? "—" : `#${o.counterpartyTokenId}`]),
      t("empty.orders"))),
    section("otc.rfqs", table(
      [t("col.id"), t("col.buyer"), t("col.token"), t("col.amount"), t("col.date")],
      data.rfqs.items.map((r) => [`#${r.id}`, `#${r.buyerTokenId}`, address(r.vintageToken), tonnes(r.amount), utcDate(r.createdAt)]),
      t("empty.rfqs"))),
  );
  if (!requireWallet(root, true)) return;
  const [isBuyer, isProponent] = await Promise.all([profileHasRole("buyer"), profileHasRole("proponent")]);
  if (!isBuyer && !isProponent) {
    root.append(roleNotice("role.buyer"));
    return;
  }
  const orderFields = {
    sellerTokenId: { kind: "profile" },
    kind: { kind: "enum", options: enumOptions("orderKind").slice(0, 2) },
    settlement: { kind: "enum", options: enumOptions("settlement") },
    vintageToken: { kind: "vintageToken" },
    amount: { kind: "tokens" },
    stablecoin: { kind: "stablecoinOrNone" },
    pricePerToken: { kind: "stable", stablecoinField: "stablecoin" },
  } as const;
  root.append(section("otc.trade", actions(
    act("otcMarket", "createOrder", "action.createOrder", orderFields, { prepare: prepareListing, onDone: reload }),
    act("otcMarket", "fill", "action.fill", { buyerTokenId: { kind: "profile" }, amount: { kind: "tokens" } }, { prepare: prepareFill, onDone: reload }),
    act("otcMarket", "cancel", "action.cancelOrder", {}, { onDone: reload }),
    act("otcMarket", "confirmFiatSettlement", "action.confirmFiatSettlement", {}, { onDone: reload }),
    act("otcMarket", "rejectFiatSettlement", "action.rejectFiatSettlement", {}, { onDone: reload }),
    act("otcMarket", "createRfq", "action.createRfq", { buyerTokenId: { kind: "profile" }, vintageToken: { kind: "vintageToken" }, amount: { kind: "tokens" }, detailsHash: { kind: "document" } }, { onDone: reload }),
    act("otcMarket", "quoteRfq", "action.quoteRfq", { sellerTokenId: { kind: "profile" }, vintageToken: { kind: "vintageToken" }, amount: { kind: "tokens" }, settlement: { kind: "enum", options: enumOptions("settlement") }, stablecoin: { kind: "stablecoinOrNone" }, pricePerToken: { kind: "stable", stablecoinField: "stablecoin" } }, { prepare: prepareQuote, onDone: reload }),
    act("otcMarket", "closeRfq", "action.closeRfq", {}, { onDone: reload }),
  )));
};

export const retirePage: PageRender = async (root) => {
  if (!requireWallet(root, true)) return;
  const account = getState().account!.toLowerCase();
  const data = await gql<{ tokenBalances: Page<{ token: string; balance: string }>; retirements: Page<{ id: string; vintageId: string; amount: string; beneficiary: string; timestamp: string }> }>(
    `query($a: String!) {
      tokenBalances(where: { holder: $a, balance_gt: "0" }) { items { token balance } }
      retirements(where: { holder: $a }, orderBy: "id", orderDirection: "desc") { items { id vintageId amount beneficiary timestamp } }
    }`,
    { a: account },
  );
  const tokens = data.tokenBalances.items.map((b) => b.token.toLowerCase());
  const meta = tokens.length === 0 ? [] : (await gql<{ vintageTokens: Page<{ id: string; vintageId: string; territoryId: string; holder: string; lockedBalance: string }> }>(
    `query($ids: [String!]) { vintageTokens(where: { id_in: $ids }) { items { id vintageId territoryId holder lockedBalance } } }`,
    { ids: tokens },
  )).vintageTokens.items;
  const vintageIds = meta.map((m) => m.vintageId);
  const statuses = vintageIds.length === 0 ? [] : (await gql<{ vintages: Page<{ id: string; status: number }> }>(`query($ids: [BigInt!]) { vintages(where: { id_in: $ids }) { items { id status } } }`, { ids: vintageIds })).vintages.items;
  const status = new Map(statuses.map((s) => [s.id, s.status]));

  root.append(section("retire.balances", table(
    [t("col.vintage"), t("col.territory"), t("col.status"), t("col.balance"), t("col.locked")],
    data.tokenBalances.items.map((b) => {
      const m = meta.find((x) => x.id.toLowerCase() === b.token.toLowerCase());
      if (!m) throw new Error(`Unknown vintage token ${b.token}`);
      const locked = m.holder.toLowerCase() === account ? m.lockedBalance : "0";
      return [link(`#/vintage/${m.vintageId}`, `#${m.vintageId}`), `#${m.territoryId}`, badge("vintage", status.get(m.vintageId)!), tonnes(b.balance), tonnes(locked)];
    }),
    t("empty.balances"))));

  if (!(await profileHasRole("buyer"))) {
    root.append(roleNotice("role.buyer"));
  } else {
    root.append(section("retire.retire", actions(
      act("retirementRegistry", "retire", "action.retire", { participantTokenId: { kind: "profile" }, token: { kind: "vintageToken" }, amount: { kind: "tokens" }, purposeHash: { kind: "document" } }, { onDone: reload }),
    ), (() => { const p = document.createElement("p"); p.className = "muted"; p.textContent = t("retire.beneficiaryNote"); return p; })()));
  }
  root.append(section("retire.mine", table(
    [t("col.id"), t("col.date"), t("col.vintage"), t("col.amount"), t("col.beneficiary")],
    data.retirements.items.map((r) => [link(`#/certificate/${r.id}`, `#${r.id}`), utcDate(r.timestamp), `#${r.vintageId}`, tonnes(r.amount), r.beneficiary]),
    t("empty.retirements"))));
};
