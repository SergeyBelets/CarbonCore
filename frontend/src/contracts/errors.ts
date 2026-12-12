// Turns any viem error into a readable message with the decoded custom error name and arguments.

import { BaseError, ContractFunctionRevertedError, UserRejectedRequestError, decodeErrorResult, isHex, size, type Hex } from "viem";
import { errorAbi } from "./contracts.ts";

function formatArgs(args: readonly unknown[] | undefined): string {
  return (args ?? []).map((a) => (typeof a === "bigint" ? a.toString() : String(a))).join(", ");
}

export function describeError(error: unknown): string {
  if (error instanceof BaseError) {
    if (error.walk((e) => e instanceof UserRejectedRequestError)) return "Rejected in wallet";
    const reverted = error.walk((e) => e instanceof ContractFunctionRevertedError);
    if (reverted instanceof ContractFunctionRevertedError) {
      if (reverted.data?.errorName) return `${reverted.data.errorName}(${formatArgs(reverted.data.args)})`;
      if (reverted.raw) return decodeRaw(reverted.raw);
      return reverted.shortMessage;
    }
    return error.shortMessage;
  }
  return error instanceof Error ? error.message : String(error);
}

export function decodeRaw(data: Hex): string {
  if (!isHex(data) || size(data) < 4) return `Unknown revert ${data}`;
  try {
    const decoded = decodeErrorResult({ abi: errorAbi, data });
    return `${decoded.errorName}(${formatArgs(decoded.args)})`;
  } catch {
    return `Unknown revert ${data}`;
  }
}
