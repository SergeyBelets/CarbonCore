#!/usr/bin/env node
// CI guard: our own frontend code must never use browser storage
// (the only exception is the internal wallet session of wagmi / AppKit / WalletConnect, inside node_modules).

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../src", import.meta.url));
const forbidden = /\b(localStorage|sessionStorage|indexedDB|document\.cookie|caches\.open|navigator\.storage)\b/;
const offenders = [];

function walk(dir) {
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) walk(path);
    else if (/\.(ts|js|mjs|html|css)$/.test(name)) {
      readFileSync(path, "utf8").split("\n").forEach((line, i) => {
        if (forbidden.test(line)) offenders.push(`${path}:${i + 1}: ${line.trim()}`);
      });
    }
  }
}

walk(root);
if (offenders.length > 0) {
  console.error("Browser storage is forbidden in our code:\n" + offenders.join("\n"));
  process.exit(1);
}
console.log("No browser storage usage in frontend/src");
