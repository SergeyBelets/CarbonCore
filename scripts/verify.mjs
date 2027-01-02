// Single command for a checkout with initialized submodules, Node and Foundry.
// No live network credentials are used. Integration tests start local Anvil nodes.
import { startVerification } from "./verification.mjs";
import { existsSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
function run(command, args, folder = root) {
  console.log("\n> " + [command, ...args].join(" "));
  const result = spawnSync(command, args, {
    cwd: folder, stdio: "inherit",
    env: { ...process.env, CI: "true", DO_NOT_TRACK: "1", PONDER_TELEMETRY_DISABLED: "1" },
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
}

if (!existsSync(join(root, "node_modules", ".bin", "tsc"))) {
  run("npm", ["ci", "--ignore-scripts", "--no-audit", "--no-fund"]);
}
const complete = startVerification(root);
const contracts = join(root, "contracts");
run("forge", ["--version"]);
run("anvil", ["--version"]);
run("node", ["--test", "contracts/script/capped-recovery.test.mjs"]);
run("forge", ["build"], contracts);
run("node", ["contracts/script/export-abi.mjs", "--check"]);
run("node", ["contracts/script/sizes.mjs"]);
run("node", ["--test", "contracts/script/sizes.test.mjs", "contracts/script/deployment-check.test.mjs", "contracts/script/verify-code.test.mjs"]);
run("node", ["--test", "scripts/rehearse-index.test.mjs", "scripts/release.test.mjs", "scripts/legacy-register.test.mjs",
  "scripts/operator.test.mjs", "scripts/relay-lifecycle.test.mjs"]);
run("node", ["scripts/local-business.mjs", "inventory"]);
run("node", ["scripts/local-business.mjs", "smoke"]);
run("forge", ["test"], contracts);
for (const project of ["backend", "relayer", "indexer", "frontend"]) {
  run("npm", ["--workspace", project, "run", "typecheck"]);
}
for (const project of ["backend", "relayer"]) run("npm", ["--workspace", project, "test"]);
for (const target of ["check:i18n", "check:storage", "build", "build:sepolia", "build:local"]) {
  run("npm", ["--workspace", "frontend", "run", target]);
}
run("node", ["frontend/test/run-forms.mjs"]);
run("node", ["frontend/test/run-forms.mjs", "reads"]);
complete();
