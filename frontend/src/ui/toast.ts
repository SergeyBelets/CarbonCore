// Persistent notifications that survive page re-renders (e.g. the result of a transaction).

import { h } from "./dom.ts";

let area: HTMLElement | null = null;

export function notify(content: Node | string, kind: "ok" | "error"): void {
  if (!area) {
    area = h("div", { class: "toasts", role: "status", "aria-live": "polite" });
    document.body.append(area);
  }
  const close = h("button", { class: "small secondary", type: "button", "aria-label": "Close" }, "×");
  const toast = h("div", { class: `toast ${kind}` }, h("div", {}, content), close);
  close.addEventListener("click", () => toast.remove());
  area.append(toast);
  if (kind === "ok") setTimeout(() => toast.remove(), 12000);
}
