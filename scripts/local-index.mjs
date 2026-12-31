// Disposable loopback-only Ponder site for integration checks. No change to config/deployments.json.
import { createServer } from "node:net";
import { once } from "node:events";
import { cpSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { spawn } from "node:child_process";
import { join, resolve } from "node:path";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";
import { checkpoint } from "../indexer/supervisor/checkpoint.ts";

export async function localIndex(t, node, client, deployment, name) {
  if (deployment.chainId !== 31337 || !/^http:\/\/127\.0\.0\.1:[0-9]+$/.test(node.rpcUrl)) throw Error("Loopback fixture only");
  const dir = mkdtempSync(join(tmpdir(), "cc-index-"));
  const cwd = join(dir, "indexer");
  mkdirSync(cwd);
  let close;
  t.after(async () => {
    await close?.();
    rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
  });
  for (const file of ["package.json","config","abi","shared","indexer/package.json","indexer/tsconfig.json",
    "indexer/ponder.config.ts","indexer/ponder.schema.ts","indexer/src"]) {
    cpSync(file, join(dir, file), { recursive: true, filter: path => !path.includes("node_modules") });
  }
  writeFileSync(join(dir, "config/deployments.json"), JSON.stringify({ anvil: deployment }));
  symlinkSync(resolve("node_modules"), join(dir, "node_modules"), "dir");
  const probe = createServer();
  probe.listen(0, "127.0.0.1");
  await once(probe, "listening");
  const port = probe.address().port;
  await new Promise(resolve => probe.close(resolve));
  const url = "http://127.0.0.1:" + port;
  const proc = spawn(resolve("node_modules/.bin/ponder"), ["start", "--hostname", "127.0.0.1", "--port", String(port), "--schema", name], {
    cwd, env: { ...process.env, CARBONCORE_NETWORK: "anvil", CARBONCORE_ANVIL_RPC_URL: node.rpcUrl,
      PONDER_TELEMETRY_DISABLED: "1", DO_NOT_TRACK: "1" }, stdio: ["ignore", "pipe", "pipe"],
  });
  const exit = once(proc, "exit");
  const stop = async () => {
    if (proc.exitCode !== null || proc.signalCode) return;
    proc.kill("SIGTERM");
    const timer = setTimeout(() => proc.kill("SIGKILL"), 10000).unref();
    try { await exit; } finally { clearTimeout(timer); }
  };
  close = stop;
  let tail = "";
  const record = chunk => { tail = (tail + chunk).slice(-12000); };
  proc.stdout.on("data", record);
  proc.stderr.on("data", record);
  const ready = checkpoint(client, deployment, url);
  const started = Date.now();
  let first = null;
  try {
    while (Date.now() - started < 90000) {
      if (proc.exitCode !== null || proc.signalCode) break;
      if (first === null) {
        try {
          const raw = await fetch(url + "/ready", { signal: AbortSignal.timeout(2000) });
          if (raw.ok) {
            const status = await (await fetch(url + "/status")).json();
            first = Object.values(status)[0]?.block?.number ?? -1;
          }
        } catch { /* cold start */ }
      }
      if (await ready()) {
        const status = await (await fetch(url + "/status")).json();
        return { url, first, height: Object.values(status)[0].block.number, elapsed: Date.now() - started, stop };
      }
      await delay(350);
    }
    throw Error("Index not ready at checkpoint. " + tail);
  } catch (e) { await stop(); throw e; }
}
