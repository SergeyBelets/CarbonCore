// Shared page pieces: guards for wallet / network / profile / role, sections, async loading.

import { keccak256, stringToHex, type Abi, type Address } from "viem";
import { contracts } from "../contracts/contracts.ts";
import { gql, type Page } from "../data/indexer.ts";
import { config } from "../env.ts";
import { t } from "../i18n/i18n.ts";
import { getState } from "../state/store.ts";
import { renderAction, type Action, type FieldHint } from "../ui/actions.ts";
import { h } from "../ui/dom.ts";
import { isRightChain, openConnect, switchToConfiguredChain } from "../wallet/wallet.ts";

export type PageRender = (root: HTMLElement, params: string[]) => Promise<void>;

export const roleIds = {
  proponent: keccak256(stringToHex(config.roles.proponent)),
  expert: keccak256(stringToHex(config.roles.expert)),
  buyer: keccak256(stringToHex(config.roles.buyer)),
};

export function section(titleKey: string, ...children: (Node | null)[]): HTMLElement {
  return h("section", { class: "card" }, h("h3", {}, t(titleKey)), ...children.filter((c): c is Node => c !== null));
}

export function actions(...list: Action[]): HTMLElement {
  return h("div", { class: "actions" }, ...list.map(renderAction));
}

/// Shorthand for an action on one of the platform contracts.
export function act(name: keyof typeof contracts, fn: string, label: string, fields: Record<string, FieldHint> = {}, extra: Partial<Action> = {}): Action {
  const c = contracts[name];
  return { label, address: () => c.address as Address, abi: c.abi as unknown as Abi, fn, fields, ...extra };
}

/// Renders a guard message and returns false when the page cannot be used yet.
export function requireWallet(root: HTMLElement, needProfile: boolean): boolean {
  const s = getState();
  if (!s.account) {
    root.append(h("div", { class: "card notice" }, h("p", {}, t("guard.connect")), h("button", { onclick: () => openConnect() }, t("wallet.connect"))));
    return false;
  }
  if (!isRightChain()) {
    root.append(h("div", { class: "card notice" }, h("p", {}, t("guard.wrongNetwork")), h("button", { onclick: () => void switchToConfiguredChain() }, t("wallet.switch"))));
    return false;
  }
  if (needProfile && s.activeProfile === null) {
    root.append(h("div", { class: "card notice" }, h("p", {}, t("guard.profile")), h("a", { href: "#/profile" }, t("nav.profile"))));
    return false;
  }
  return true;
}

export async function profileHasRole(role: keyof typeof roleIds): Promise<boolean> {
  const profile = getState().activeProfile;
  if (profile === null) return false;
  const data = await gql<{ role: { status: number } | null }>(`query($id: String!) { role(id: $id) { status } }`, { id: `${profile}:${roleIds[role]}` });
  return data.role?.status === 2;
}

export function roleNotice(roleKey: string): HTMLElement {
  return h("div", { class: "card notice" }, h("p", {}, t("guard.role", { role: t(roleKey) })), h("a", { href: "#/profile" }, t("nav.profile")));
}

export type { Page };
