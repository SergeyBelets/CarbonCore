// Profile: list the connected wallet's ParticipantNFT profiles, choose the active one, create and
// update profiles, apply for roles and VVB accreditations.

import { gql, type Page } from "../data/indexer.ts";
import { kycDownloadUrl } from "../documents/documents.ts";
import { t } from "../i18n/i18n.ts";
import { getState, setState } from "../state/store.ts";
import { h } from "../ui/dom.ts";
import { badge, table, utcDate } from "../ui/format.ts";
import { act, actions, requireWallet, roleIds, section, type PageRender } from "./common.ts";
import type { Hex } from "viem";

interface ProfileRow { id: string; profileUri: string; kycHash: Hex; createdAt: string }

export async function loadProfiles(): Promise<void> {
  const account = getState().account;
  if (!account) return;
  const data = await gql<{ profiles: Page<ProfileRow> }>(`query($owner: String!) { profiles(where: { owner: $owner }, orderBy: "id") { items { id profileUri kycHash createdAt } } }`, { owner: account.toLowerCase() });
  const profiles = data.profiles.items.map((p) => ({ tokenId: BigInt(p.id), profileUri: p.profileUri }));
  const active = getState().activeProfile;
  setState({
    profiles,
    activeProfile: active !== null && profiles.some((p) => p.tokenId === active) ? active : profiles.length === 1 ? profiles[0]!.tokenId : null,
  });
}

const refresh = () => {
  void loadProfiles().then(() => window.dispatchEvent(new HashChangeEvent("hashchange")));
};

export const profilePage: PageRender = async (root) => {
  if (!requireWallet(root, false)) return;
  const account = getState().account!;
  const data = await gql<{ profiles: Page<ProfileRow> }>(`query($owner: String!) { profiles(where: { owner: $owner }, orderBy: "id") { items { id profileUri kycHash createdAt } } }`, { owner: account.toLowerCase() });
  const active = getState().activeProfile;

  root.append(section("profile.mine", table(
    [t("col.id"), t("col.created"), t("col.profileUri"), t("col.kyc"), ""],
    data.profiles.items.map((p) => {
      const isActive = active !== null && BigInt(p.id) === active;
      const choose = h("button", { class: "small", type: "button", disabled: isActive }, t(isActive ? "profile.active" : "profile.use"));
      choose.addEventListener("click", () => {
        setState({ activeProfile: BigInt(p.id) });
        window.dispatchEvent(new HashChangeEvent("hashchange"));
      });
      const kyc = h("button", { class: "small", type: "button" }, t("profile.openKyc"));
      kyc.addEventListener("click", () => {
        kycDownloadUrl(BigInt(p.id), p.kycHash).then((url) => window.open(url, "_blank", "noopener"), (e: Error) => (kyc.textContent = e.message));
      });
      return [`#${p.id}`, utcDate(p.createdAt), p.profileUri, kyc, choose];
    }),
    t("empty.profiles"))));

  root.append(section("profile.create", actions(
    act("participantNft", "createProfile", "action.createProfile", { kycHash_: { kind: "document", documentKind: "kyc" } }, { onDone: refresh }),
  )));

  if (active === null) return;

  const roles = await gql<{ roles: Page<{ role: Hex; status: number; updatedAt: string }>; accreditations: Page<{ standardId: string; status: number; updatedAt: string }> }>(
    `query($token: BigInt!) {
      roles(where: { tokenId: $token }) { items { role status updatedAt } }
      accreditations(where: { tokenId: $token }) { items { standardId status updatedAt } }
    }`,
    { token: active.toString() },
  );
  const roleName = (id: Hex): string => {
    const found = (Object.keys(roleIds) as (keyof typeof roleIds)[]).find((k) => roleIds[k] === id);
    if (!found) throw new Error(`Unknown role ${id}`);
    return t(`role.${found}`);
  };
  root.append(section("profile.roles",
    table([t("col.role"), t("col.status"), t("col.updated")], roles.roles.items.map((r) => [roleName(r.role), badge("role", r.status), utcDate(r.updatedAt)]), t("empty.roles")),
    table([t("col.standard"), t("col.status"), t("col.updated")], roles.accreditations.items.map((a) => [a.standardId, badge("role", a.status), utcDate(a.updatedAt)]), t("empty.accreditations")),
    actions(
      act("participantNft", "updateProfile", "action.updateProfile", { tokenId: { kind: "profile" }, kycHash_: { kind: "document", documentKind: "kyc" } }, { onDone: refresh }),
      act("roleRegistry", "applyForRole", "action.applyForRole", { tokenId: { kind: "profile" }, role: { kind: "role" }, applicationHash: { kind: "document" } }, { onDone: refresh }),
      act("roleRegistry", "applyForAccreditation", "action.applyForAccreditation", { tokenId: { kind: "profile" }, applicationHash: { kind: "document" } }, { onDone: refresh }),
    )));
};
