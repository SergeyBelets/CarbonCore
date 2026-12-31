// CI guard: EN and FR have the same keys, every literal key used in src exists, and every input of
// every contract function rendered as a form has a field label.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { en } from "../src/i18n/en.ts";
import { fr } from "../src/i18n/fr.ts";
import * as abis from "../../abi/index.ts";

const src = fileURLToPath(new URL("../src", import.meta.url));
const problems: string[] = [];

for (const k of Object.keys(en)) if (!(k in fr)) problems.push(`fr missing ${k}`);
for (const k of Object.keys(fr)) if (!(k in en)) problems.push(`en missing ${k}`);

const files: string[] = [];
(function walk(dir: string) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) walk(p);
    else if (name.endsWith(".ts") && !p.includes("/i18n/")) files.push(p);
  }
})(src);

const prefixes = /^(action|admin|certificate|col|doc|empty|error|expert|explorer|form|guard|home|nav|otc|profile|proponent|read|retire|role|territory|tx|vintage|vvb|wallet)\./;
const contractAbis: Record<string, readonly { type: string; name?: string; inputs?: readonly { name: string; components?: readonly { name: string }[] }[] }[]> = {
  participantNft: abis.ParticipantNFTAbi, roleRegistry: abis.RoleRegistryAbi, referenceRegistry: abis.ReferenceRegistryAbi,
  standardsRegistry: abis.StandardsRegistryAbi, territoryRegistry: abis.TerritoryRegistryAbi, vintageRegistry: abis.VintageRegistryAbi,
  invoiceManager: abis.InvoiceManagerAbi, issuanceManager: abis.IssuanceManagerAbi, retirementRegistry: abis.RetirementRegistryAbi,
  otcMarket: abis.OTCMarketAbi, sponsorshipPolicy: abis.SponsorshipPolicyAbi,
};

for (const file of files) {
  const text = readFileSync(file, "utf8");
  for (const m of text.matchAll(/"([a-z][A-Za-z0-9]*\.[A-Za-z0-9_.]+)"/g)) {
    if (prefixes.test(m[1]!) && !(m[1]! in en)) problems.push(`${file}: unknown key ${m[1]}`);
  }
  for (const m of text.matchAll(/act\("(\w+)", "(\w+)"/g)) {
    const abi = contractAbis[m[1]!];
    const fn = abi?.find((x) => x.type === "function" && x.name === m[2]);
    if (!fn) { problems.push(`${file}: ${m[1]}.${m[2]} not in ABI`); continue; }
    const names = fn.inputs!.flatMap((i) => (i.components ? i.components.map((c) => c.name) : [i.name]));
    for (const n of names) if (!(`field.${n.replace(/_$/, "")}` in en)) problems.push(`missing field.${n.replace(/_$/, "")} (${m[2]})`);
  }
}

if (problems.length) {
  console.error(problems.join("\n"));
  process.exit(1);
}
console.log(`i18n OK: ${Object.keys(en).length} keys in EN and FR`);
