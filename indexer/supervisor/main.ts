// On-demand indexer: Ponder runs only while the site is used, so idle hours cost no RPC credits.
//
// Listens on the public indexer port. The first request starts `ponder start` on config.indexer.ponderPort;
// requests wait for the local index to reach a canonical chain checkpoint. After
// config.indexer.idleStopMinutes without requests Ponder is stopped; the next request wakes it again and it
// resumes from its last checkpoint in Postgres.
//
// Usage (same arguments as `ponder start`, the port is the public one):
//   node supervisor/main.ts --schema <name> --port <public port>

import { spawn, type ChildProcess } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { createServer, request as httpRequest, type IncomingMessage, type ServerResponse } from "node:http";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, http } from "viem";
import { checkpoint } from "./checkpoint.ts";
import { config, required, selectNetwork } from "../../config/config.js";

const indexerDir = join(dirname(fileURLToPath(import.meta.url)), "..");
// The ponder CLI, resolved like an import of "ponder" from this file (npm workspaces hoist it to the root).
function findPonderCli(): string {
  let dir = dirname(fileURLToPath(import.meta.resolve("ponder")));
  for (;;) {
    const manifest = join(dir, "package.json");
    if (existsSync(manifest)) {
      const pkg = JSON.parse(readFileSync(manifest, "utf8")) as { name?: string; bin?: { ponder?: string } };
      if (pkg.name === "ponder" && pkg.bin?.ponder) return join(dir, pkg.bin.ponder);
    }
    if (dirname(dir) === dir) throw new Error("ponder package.json with a ponder bin not found");
    dir = dirname(dir);
  }
}
const ponderCli = findPonderCli();
const args = process.argv.slice(2);

function argValue(name: string): string {
  const i = args.indexOf(name);
  const value = i === -1 ? undefined : args[i + 1];
  if (value === undefined) throw new Error(`Missing argument ${name} <value>`);
  return value;
}

// Ponder refuses to reuse a schema written by a different build (any change of config, deployments, ABI,
// schema or indexing code). The schema name therefore carries a hash of those inputs: an unchanged build
// resumes from its checkpoint, a changed one indexes into a fresh schema (raw RPC data stays cached in
// Ponder's shared sync tables, so re-indexing costs few RPC calls).
function hashInputs(): string {
  const repo = join(indexerDir, "..");
  const files: string[] = [];
  const walk = (path: string) => {
    if (statSync(path).isDirectory()) for (const name of readdirSync(path).sort()) walk(join(path, name));
    else files.push(path);
  };
  for (const path of ["config/config.js", "config/deployments.json", "abi", "shared/packet.ts", "indexer/ponder.config.ts", "indexer/ponder.schema.ts", "indexer/src", "indexer/package.json"]) {
    walk(join(repo, path));
  }
  const hash = createHash("sha256");
  for (const file of files) hash.update(file.slice(repo.length)).update("\0").update(readFileSync(file)).update("\0");
  return hash.digest("hex").slice(0, 10);
}

const schema = `${argValue("--schema")}_${hashInputs()}`;
const publicPort = Number(argValue("--port"));
const { ponderPort, idleStopMinutes, wakeTimeoutSeconds } = config.indexer;
if (!Number.isInteger(publicPort) || publicPort === ponderPort) throw new Error(`--port must be an integer other than ${ponderPort}`);

const networkName = required(process.env.CARBONCORE_NETWORK, "environment variable CARBONCORE_NETWORK");
const wakeOrigins = required(config.indexer.wakeOrigins[networkName], `indexer.wakeOrigins.${networkName}`);
if (!Array.isArray(wakeOrigins) || wakeOrigins.length === 0) throw new Error(`config: indexer.wakeOrigins.${networkName} must be a non-empty list`);

const log = (message: string) => console.log(`${new Date().toISOString()} supervisor: ${message}`);

let child: ChildProcess | null = null;
let ready: Promise<void> | null = null;
let lastRequest = Date.now();
let inFlight = 0;
let isReady = false; // Initial chain and release checkpoint succeeded

const network = selectNetwork(networkName);
const client = createPublicClient({
  transport: http(required(process.env[network.indexerRpcUrlEnv], network.indexerRpcUrlEnv), { timeout: 6000, retryCount: 0 }),
  cacheTime: 0,
});
const check = () => checkpoint(client, network.deployment, "http://127.0.0.1:" + ponderPort);
let latest: Promise<boolean> | undefined;
function current() {
  latest ??= check()().finally(() => { latest = undefined; });
  return latest;
}

/// Starts Ponder if it is not running and resolves once it is ready; rejects only if Ponder exits.
/// The wait of a single request is bounded separately (waitReady), so a slow backfill is not interrupted.
function wake(): Promise<void> {
  if (ready) return ready;
  log(`starting ponder (schema ${schema}, port ${ponderPort})`);
  const proc = spawn(process.execPath, [ponderCli, "start", "--hostname", "127.0.0.1", "--schema", schema, "--port", String(ponderPort)], {
    cwd: indexerDir,
    stdio: "inherit",
    env: process.env,
  });
  child = proc;
  const exited = new Promise<never>((_, reject) => {
    proc.once("error", (e) => {
      log(`ponder failed to start: ${e.message}`);
      if (child === proc) {
        child = null;
        ready = null;
        isReady = false;
      }
      reject(e);
    });
    proc.once("exit", (code, signal) => {
      log(`ponder exited (code ${code}, signal ${signal})`);
      if (child === proc) {
        child = null;
        ready = null;
        isReady = false;
      }
      reject(new Error(`Indexer process exited (code ${code}, signal ${signal})`));
    });
  });
  exited.catch(() => {}); // observed through `ready`
  const ponderReady = check();
  ready = (async () => {
    while (!(await Promise.race([ponderReady(), exited]))) {
      await new Promise((r) => setTimeout(r, 1000));
    }
    if (child === proc) isReady = true;
    log("ponder ready");
  })();
  // A failed wake is reported to the waiting requests; the next request tries again.
  ready.catch(() => {
    if (child === proc) stop("wake failed");
  });
  return ready;
}

/// Waits for a waking Ponder for at most wakeTimeoutSeconds. On timeout only this request fails (HTTP 503):
/// Ponder keeps catching up and is stopped only by the idle timer (idleStopMinutes without requests).
function waitReady(): Promise<void> {
  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error(`Indexer did not catch up within ${wakeTimeoutSeconds}s; still catching up, retry later`)), wakeTimeoutSeconds * 1000);
  });
  return Promise.race([wake(), timeout]).finally(() => clearTimeout(timer));
}

function stop(reason: string): void {
  if (!child) return;
  log(`stopping ponder (${reason})`);
  child.kill("SIGTERM");
  child = null;
  ready = null;
  isReady = false;
}

setInterval(() => {
  if (child && inFlight === 0 && Date.now() - lastRequest > idleStopMinutes * 60_000) stop(`idle for ${idleStopMinutes} min`);
}, 30_000).unref();

function proxy(req: IncomingMessage, res: ServerResponse): void {
  const upstream = httpRequest(
    { host: "127.0.0.1", port: ponderPort, method: req.method, path: req.url, headers: req.headers },
    (up) => {
      res.writeHead(up.statusCode ?? 502, up.headers);
      up.pipe(res);
    },
  );
  upstream.on("error", (e) => {
    if (!res.headersSent) res.writeHead(502, { "content-type": "text/plain", "access-control-allow-origin": "*" });
    res.end(`Indexer proxy error: ${e.message}`);
  });
  req.pipe(upstream);
}

const server = createServer((req, res) => {
  // CORS preflight is answered here (the API is public and read-only, as Ponder's own cors()), so it neither
  // wakes Ponder nor hides the real response of the following request behind a failed preflight.
  if (req.method === "OPTIONS") {
    res.writeHead(204, {
      "access-control-allow-origin": "*",
      "access-control-allow-methods": "GET, POST, OPTIONS",
      "access-control-allow-headers": req.headers["access-control-request-headers"] ?? "content-type",
      "access-control-max-age": "600",
    });
    res.end();
    return;
  }
  // Only the network's frontend wakes Ponder and keeps it awake. Other clients are served while it is ready
  // anyway, but neither start it nor extend its idle time, so bots and monitors cost no RPC credits.
  const fromSite = wakeOrigins.includes(req.headers.origin ?? "");
  if (!fromSite && !isReady) {
    res.writeHead(503, { "content-type": "text/plain", "access-control-allow-origin": "*" });
    res.end("Indexer asleep: it wakes only for requests from the CarbonCore site");
    return;
  }
  if (fromSite) lastRequest = Date.now();
  inFlight += 1;
  res.on("close", () => {
    inFlight -= 1;
    if (fromSite) lastRequest = Date.now();
  });
  waitReady().then(
    async () => {
      if (req.url?.split("?")[0]?.replace(/\/+$/, "") === "/ready") {
        const ok = await current();
        res.writeHead(ok ? 200 : 503, { "content-type": "application/json", "cache-control": "no-store",
          "access-control-allow-origin": "*" });
        res.end(JSON.stringify({ ready: ok }));
      } else proxy(req, res);
    },
    (e: Error) => {
      res.writeHead(503, { "content-type": "text/plain", "access-control-allow-origin": "*" });
      res.end(`Indexer unavailable: ${e.message}`);
    },
  );
});

server.listen(publicPort, () => log(`listening on :${publicPort}; ponder starts on the first request, stops after ${idleStopMinutes} min idle`));

for (const signal of ["SIGTERM", "SIGINT"] as const) {
  process.on(signal, () => {
    stop(signal);
    server.close();
    process.exit(0);
  });
}
