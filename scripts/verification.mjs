// Bind the successful verification bundle to the actual checkout. This code cannot
// configure GitHub branch protection. Independent operators must confirm the remote check.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync, rmSync, existsSync } from "node:fs";
import { join } from "node:path";
import { createHash } from "node:crypto";
const sha256 = value => createHash("sha256").update(value).digest("hex");

const names = ["code-sizes.json", "loopback-code.json", "loopback-index.json", "loopback-populated.json"];
const git = (root, ...args) => execFileSync("git", args, { cwd: root, encoding: "utf8", stdio: ["ignore","pipe","pipe"] }).trim();
export function identity(root, env = process.env) {
  const ci = env.GITHUB_ACTIONS === "true";
  const expected = env.GITHUB_SHA;
  if (!existsSync(join(root, ".git"))) {
    if (ci || expected) throw Error("A real checkout is required to attest a commit");
    return { commit: null, clean: false, origin: "archive" };
  }
  const commit = git(root, "rev-parse", "HEAD");
  if ((expected || ci) && expected !== commit) throw Error("CI and checked out SHA differ");
  const clean = git(root, "status", "--porcelain", "--untracked-files=normal") === "";
  if (ci && (!clean || !env.GITHUB_RUN_ID || !env.GITHUB_REPOSITORY)) throw Error("Unverified checkout");
  return { commit, clean, origin: ci ? "github-actions" : "local",
    runId: ci ? env.GITHUB_RUN_ID : null, repository: ci ? env.GITHUB_REPOSITORY : null,
    event: ci ? env.GITHUB_EVENT_NAME : null, ref: ci ? env.GITHUB_REF : null };
}

export function startVerification(root) {
  const folder = join(root, "contracts/deployments-out");
  for (const name of [...names, "verified.json"]) rmSync(join(folder, name), { force: true });
  const start = identity(root);
  if (start.commit) process.env.GITHUB_SHA = start.commit;
  return function complete() {
    const end = identity(root);
    if (JSON.stringify(end) !== JSON.stringify(start)) throw Error("Checkout changed during verification");
    const files = Object.fromEntries(names.map(name => [name, sha256(readFileSync(join(folder, name)))]));
    const sizes = JSON.parse(readFileSync(join(folder, names[0]), "utf8"));
    if (sizes.commit !== start.commit || sizes.results.length !== 15 ||
        sizes.results.some(r => r.initMargin < 0 || r.runtimeMargin < 0)) throw Error("Mismatched size artifact");
    const out = { ...start, status: "passed", files, lockSha256: sha256(readFileSync(join(root, "package-lock.json"))) };
    writeFileSync(join(folder, "verified.json"), JSON.stringify(out, null, 2) + "\n", { flag: "wx" });
    console.log("Verified checkout", start.commit, start.origin, "clean", start.clean);
  };
}
