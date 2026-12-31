// Isolated browser smoke test. Only two generated fixture files are served to a fresh local profile.
import { createServer } from "node:http";
import { execFile } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const mode = process.argv[2] === "reads" ? "reads" : "forms";
const expected = mode === "reads" ? 78 : 50;
const binary = process.env.CHROME_BIN || (process.platform === "darwin" ?
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "google-chrome");
const dir = mkdtempSync(join(tmpdir(), "carboncore-forms-"));
const run = promisify(execFile);
const here = dirname(fileURLToPath(import.meta.url));
const server = createServer((request, response) => {
  const script = request.url === "/forms.js";
  if (request.method !== "GET" || (!script && request.url !== "/")) {
    response.writeHead(404).end();
    return;
  }
  response.writeHead(200, {
    "content-type": script ? "application/javascript" : "text/html",
    "cache-control": "no-store",
    "content-security-policy": "default-src 'none'; script-src 'self'; connect-src 'none'; form-action 'none'",
  });
  response.end(readFileSync(join(dir, script ? "forms.js" : "index.html")));
});

try {
  await run(process.execPath, [join(here, "build-forms.mjs"), dir, mode], { timeout: 60_000 });
  await new Promise((ok, fail) => {
    server.once("error", fail);
    server.listen(0, "127.0.0.1", ok);
  });
  const url = "http://127.0.0.1:" + server.address().port + "/";
  const { stdout } = await run(binary, [
    "--headless", "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
    "--disable-extensions", "--disable-sync", "--user-data-dir=" + join(dir, "profile"),
    "--virtual-time-budget=15000", "--dump-dom", url,
  ], { timeout: 60_000, maxBuffer: 2 * 1024 * 1024 });
  if (!stdout) throw new Error("No DOM from Chrome. Check CHROME_BIN and the system user environment.");
  const report = stdout.match(/<pre id="result">([\s\S]*?)<\/pre>/)?.[1];
  if (!stdout.includes("<main>PASS " + expected + "</main>") || !report) {
    throw new Error("Form checks did not pass. " + (report ?? "No result.").slice(0, 320));
  }
  const rows = JSON.parse(report);
  if (rows.length !== expected || ["en", "fr"].some((l) => rows.filter((r) => r.locale === l).length !== expected / 2)) {
    throw new Error("Missing browser case or language");
  }
  for (const row of rows) console.log([row.locale, row.payer ?? row.group ?? "form", row.mode, row.sends ?? 0].join(" "));
  console.log("Browser cases passed:", expected, mode);
} finally {
  server.closeAllConnections();
  server.close();
  rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
}
