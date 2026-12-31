// Application shell: header (navigation, language, wallet, active profile), hash router, in-memory state.

import "./styles/app.css";
import { config, network, networkKey } from "./env.ts";
import { required } from "../../config/config.js";
import { describeError } from "./contracts/errors.ts";
import { t } from "./i18n/i18n.ts";
import { getState, initState, setState, subscribe } from "./state/store.ts";
import { clear, h, shortHex } from "./ui/dom.ts";
import { disconnect, isRightChain, openConnect, switchToConfiguredChain, watchWallet } from "./wallet/wallet.ts";
import type { PageRender } from "./pages/common.ts";
import { certificatePage, explorer, home, territoryPage, vintagePage } from "./pages/explorer.ts";
import { resultPage, operationPage } from "./pages/result.ts";
import { loadProfiles, profilePage } from "./pages/profile.ts";
import { adminPage, expertPage, proponentPage, vvbPage } from "./pages/roles.ts";
import { otcPage, retirePage } from "./pages/market.ts";

initState(config.frontend.defaultLocale);

const routes: Record<string, PageRender> = {
  "": home,
  explorer,
  territory: territoryPage,
  vintage: vintagePage,
  certificate: certificatePage,
  result: resultPage,
  operation: operationPage,
  profile: profilePage,
  proponent: proponentPage,
  vvb: vvbPage,
  expert: expertPage,
  admin: adminPage,
  otc: otcPage,
  retire: retirePage,
};

const nav: [string, string][] = [
  ["#/explorer", "nav.explorer"],
  ["#/otc", "nav.otc"],
  ["#/retire", "nav.retire"],
  ["#/certificate", "nav.certificate"],
  ["#/proponent", "nav.proponent"],
  ["#/vvb", "nav.vvb"],
  ["#/expert", "nav.expert"],
  ["#/admin", "nav.admin"],
  ["#/profile", "nav.profile"],
];

const app = document.getElementById("app");
if (!app) throw new Error("#app element missing");
const header = h("header", { class: "top" });
const main = h("main", {});
app.append(header, main);

function renderHeader(): void {
  const s = getState();
  const lang = h("select", { class: "lang", "aria-label": "Language" }, ...config.frontend.locales.map((l) => h("option", { value: l, selected: l === s.locale }, l.toUpperCase())));
  lang.addEventListener("change", () => {
    setState({ locale: (lang as HTMLSelectElement).value });
    void route();
  });

  // Network switch: each network is a separate build on its own URL; switching opens that URL on the same route.
  const switchNames = config.frontend.switchNetworks.includes(networkKey) ? config.frontend.switchNetworks : [...config.frontend.switchNetworks, networkKey];
  const netSelect = h("select", { class: "net", "aria-label": t("nav.network") },
    ...switchNames.map((name) => h("option", { value: name, selected: name === networkKey }, config.networks[name]!.name)));
  netSelect.addEventListener("change", () => {
    const target = config.networks[(netSelect as HTMLSelectElement).value]!;
    location.assign(required(target.appUrl, "config.networks.<name>.appUrl") + "/" + location.hash);
  });

  const wallet = h("div", { class: "wallet" });
  if (!s.account) {
    wallet.append(h("button", { onclick: () => openConnect() }, t("wallet.connect")));
  } else {
    if (!isRightChain()) wallet.append(h("button", { class: "warn", onclick: () => void switchToConfiguredChain() }, t("wallet.switchTo", { network: network.name })));
    if (s.profiles && s.profiles.length > 0) {
      const picker = h("select", { "aria-label": t("nav.profile") }, h("option", { value: "" }, t("profile.choose")),
        ...s.profiles.map((p) => h("option", { value: p.tokenId.toString(), selected: s.activeProfile === p.tokenId }, t("profile.option", { id: p.tokenId }))));
      picker.addEventListener("change", () => {
        const v = (picker as HTMLSelectElement).value;
        setState({ activeProfile: v === "" ? null : BigInt(v) });
        void route();
      });
      wallet.append(picker);
    }
    wallet.append(h("button", { class: "secondary", onclick: () => openConnect(), title: s.account }, shortHex(s.account)), h("button", { class: "secondary", onclick: () => disconnect() }, t("wallet.disconnect")));
  }
  const current = location.hash.split("/")[1] ?? "";
  clear(header);
  header.append(
    h("a", { href: "#/", class: "brand" }, h("img", { src: "/img/logo.png", alt: "" }), config.project.name),
    h("nav", {}, ...nav.map(([href, key]) => h("a", { href, class: href === `#/${current}` ? "active" : undefined }, t(key)))),
    netSelect,
    lang,
    wallet,
  );
}

let generation = 0;
async function route(): Promise<void> {
  const mine = ++generation;
  renderHeader();
  const [name = "", ...params] = location.hash.replace(/^#\/?/, "").split("/");
  const page = routes[name];
  clear(main);
  if (!page) {
    main.append(h("p", { class: "empty" }, t("empty.notFound")));
    return;
  }
  main.append(h("p", { class: "muted loading" }, t("loading")));
  const container = h("div", { class: "page" });
  try {
    await page(container, params);
    if (mine !== generation) return; // a newer navigation or state change replaced this render
    clear(main);
    main.append(container);
  } catch (error) {
    if (mine !== generation) return;
    clear(main);
    main.append(h("div", { class: "card error" }, h("strong", {}, t("error.title")), h("pre", {}, describeError(error))));
    console.error(error);
  }
}

// Session changes (account, chain, disconnect) reset state; reload profiles and re-render.
let lastAccount: string | null = null;
let lastChain: number | null = null;
subscribe((s) => {
  if (s.account !== lastAccount || s.chainId !== lastChain) {
    lastAccount = s.account;
    lastChain = s.chainId;
    if (s.account && isRightChain()) void loadProfiles().catch((e: unknown) => console.error(e));
    void route();
  } else {
    renderHeader();
  }
});

window.addEventListener("hashchange", () => void route());
watchWallet();
void route();
