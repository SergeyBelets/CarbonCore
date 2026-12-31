// Turns any viem error into a readable message with the decoded custom error name and arguments.

import { BaseError, ContractFunctionRevertedError, UserRejectedRequestError, decodeErrorResult, isHex, size, type Hex } from "viem";
import { t } from "../i18n/i18n.ts";
import { errorAbi } from "./contracts.ts";

function formatArgs(args: readonly unknown[] | undefined): string {
  return (args ?? []).map((a) => (typeof a === "bigint" ? a.toString() : String(a))).join(", ");
}

export function describeError(error: unknown): string {
  if (error instanceof BaseError) {
    if (error.walk((e) => e instanceof UserRejectedRequestError)) return t("error.walletReject");
    const reverted = error.walk((e) => e instanceof ContractFunctionRevertedError);
    if (reverted instanceof ContractFunctionRevertedError) {
      if (reverted.data?.errorName) return t("error.contract", { reason: `${reverted.data.errorName}(${formatArgs(reverted.data.args)})` });
      if (reverted.raw) return decodeRaw(reverted.raw);
      return t("error.contract", { reason: "EVM" });
    }
    return t("error.offline");
  }
  return error instanceof Error ? error.message : String(error);
}

export function decodeRaw(data: Hex): string {
  if (!isHex(data) || size(data) < 4) return t("error.contract", { reason: data.slice(0, 10) });
  try {
    const decoded = decodeErrorResult({ abi: errorAbi, data });
    return t("error.contract", { reason: `${decoded.errorName}(${formatArgs(decoded.args)})` });
  } catch {
    return t("error.contract", { reason: data.slice(0, 10) });
  }
}
