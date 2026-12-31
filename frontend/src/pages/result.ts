import { isHash, type Hex } from "viem";
import { publicClient } from "../contracts/contracts.ts";
import { head, live } from "../data/current.ts";
import { config } from "../env.ts";
import { t } from "../i18n/i18n.ts";
import { confirmsRequest, confirmsOperation, recoverHash, recoverOperation } from "../metatx/relayer.ts";
import { h } from "../ui/dom.ts";
import { section, type PageRender } from "./common.ts";

// Bookmarkable, read-only receipt lookup. No signature, wallet or site storage.
function tracker(operation: boolean): PageRender {
  return async (root, [id]) => {
  if (!id || !isHash(id)) {
    root.append(h("p", { class: "error" }, t("read.invalidId")));
    return;
  }
  root.append(section(operation ? "tx.operation" : "tx.track", h("code", {}, id), live(async () => {
    try {
      await head("sponsorshipPolicy");
      const hash = await (operation ? recoverOperation : recoverHash)(id as Hex);
      const receipt = await publicClient.waitForTransactionReceipt({
        hash, confirmations: config.frontend.confirmations, timeout: 10_000,
      });
      if (receipt.status === "success" && receipt.transactionHash === hash && (operation ? confirmsOperation : confirmsRequest)(receipt, id as Hex)) {
        return [h("p", { class: "ok" }, t("tx.confirmed")), h("code", {}, hash)];
      }
    } catch { /* An unknown result never authorises another submission. */ }
    return [h("p", { class: "notice" }, t("tx.unknown"))];
  })));
  };
}

export const resultPage = tracker(false);
export const operationPage = tracker(true);
