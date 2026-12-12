// Display helpers: statuses as translated labels, token and stablecoin amounts, dates in UTC.

import { formatUnits } from "viem";
import { t } from "../i18n/i18n.ts";
import { h, shortHex } from "./dom.ts";
import { network } from "../env.ts";

export const enums = {
  territory: ["NONE", "DRAFT", "SUBMITTED", "INVOICED", "PAID", "ONBOARDED", "VVB_REQUESTED", "UNDER_VALIDATION", "REVISION", "REJECTED", "VALIDATED", "EXPIRED"],
  vintage: ["NONE", "REPORT_SUBMITTED", "UNDER_VERIFICATION", "REVISION", "REJECTED", "AUTHORIZED", "ART6_ATTESTED", "ISSUED", "MONITORING_SUBMITTED", "MONITORING_REVISION", "SHORTFALL", "VERIFIED"],
  invoice: ["NONE", "ISSUED", "PAYMENT_CLAIMED", "CONFIRMED", "CANCELLED"],
  invoiceKind: ["ONBOARDING", "EXPERT"],
  order: ["NONE", "OPEN", "FIAT_PENDING", "FILLED", "CANCELLED", "FORCE_CANCELLED"],
  orderKind: ["MARKET", "DIRECT", "RFQ"],
  settlement: ["STABLECOIN", "FIAT"],
  role: ["NONE", "APPLIED", "APPROVED", "REJECTED", "REVOKED"],
  article6: ["NONE", "ARTICLE_6_2", "ARTICLE_6_4"],
  buffer: ["NONE", "LOCKED", "RELEASED", "CANCELLED"],
} as const;

export type EnumName = keyof typeof enums;

export function label(kind: EnumName, value: number | string): string {
  const name = enums[kind][Number(value)];
  if (name === undefined) throw new Error(`Unknown ${kind} value ${value}`);
  return t(`enum.${kind}.${name}`);
}

/// Options for an enum select, by index.
export function enumOptions(kind: EnumName, from = 0): [number, string][] {
  return enums[kind].map((name, i) => [i, `enum.${kind}.${name}`] as [number, string]).slice(from);
}

export function badge(kind: EnumName, value: number | string): HTMLElement {
  return h("span", { class: `badge ${kind}-${enums[kind][Number(value)]?.toLowerCase()}` }, label(kind, value));
}

export function tonnes(amount: string | bigint): string {
  return `${formatUnits(BigInt(amount), 18)} t`;
}

export function money(amount: string | bigint, decimals: number, symbol: string): string {
  return `${formatUnits(BigInt(amount), decimals)} ${symbol}`;
}

export function utcDate(seconds: string | bigint | number): string {
  const s = Number(seconds);
  return s === 0 ? "—" : new Date(s * 1000).toISOString().slice(0, 10);
}

export function address(value: string): HTMLElement {
  if (!network.explorerUrl) return h("code", { title: value }, shortHex(value));
  return h("a", { href: `${network.explorerUrl}/address/${value}`, target: "_blank", rel: "noopener", title: value }, shortHex(value));
}

export function table(headers: string[], rows: (Node | string)[][], empty: string): HTMLElement {
  if (rows.length === 0) return h("p", { class: "empty" }, empty);
  return h("table", {}, h("thead", {}, h("tr", {}, ...headers.map((x) => h("th", {}, x)))), h("tbody", {}, ...rows.map((r) => h("tr", {}, ...r.map((c) => h("td", {}, c))))));
}

export function link(href: string, text: string): HTMLElement {
  return h("a", { href }, text);
}
