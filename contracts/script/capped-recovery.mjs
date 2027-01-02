import { mkdtempSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { isDeepStrictEqual } from "node:util";

// A lower budget cannot retract an earlier submission. Never re-send it above the current cap.
export function signingTip(last, cap, tip) {
  if (!last) return tip;
  const previous = BigInt(last.maxFee);
  if (cap < previous) {
    throw new Error("FATAL: the configured fee cap is lower than a saved signature. Check its receipt or pending status before resuming.");
  }
  if (cap * 10n < previous * 11n) return null;
  const bumped = (BigInt(last.tip) * 11n + 9n) / 10n;
  return bumped > tip ? bumped : tip;
}

// Reconcile the entire mined prefix on restart. A nonce alone cannot confirm a planned step.
export async function confirmThrough({ count, total, checked, startNonce, finalizeOnly, receiptAt, onConfirmed }) {
  if (!Number.isSafeInteger(count) || count < checked || count > total || (finalizeOnly && count !== total)) {
    throw new Error("FATAL: the deployer nonce does not match the plan");
  }
  for (let i = checked; i < count; i++) {
    const receipt = await receiptAt(i);
    if (!receipt) throw new Error(`No receipt yet for nonce ${startNonce + i}. Verify the planned transaction before continuing.`);
    onConfirmed(i, receipt);
  }
  return count;
}

// A crash can leave a completed plan next to its already committed manifest entry.
// Only that exact record may finish without --replace, and it may never submit more work.
export function resumeFinalization(entry, state, replace, network) {
  if (!entry) return false;
  if (state && isDeepStrictEqual(entry, state.record)) return true;
  if (!replace) throw new Error(`config/deployments.json already has "${network}". Pass --replace to overwrite it.`);
  return false;
}

// Both files are read on a subsequent invocation. Publish each full JSON document by rename.
export function atomicJSON(path, value, pretty = false) {
  const dir = mkdtempSync(join(dirname(path), ".capped-write-"));
  const temp = join(dir, "record");
  try {
    writeFileSync(temp, JSON.stringify(value, null, pretty ? 2 : 0) + "\n", {
      flag: "wx", flush: true, mode: pretty ? 0o644 : 0o600,
    });
    renameSync(temp, path);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
