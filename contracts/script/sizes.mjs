// EIP-170 and EIP-3860. Measure the complete initcode, including constructor
// arguments. Static address values change hashes but never the encoded sizes.
import { createHash } from "node:crypto";
import { readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { encodeDeployData, isHex, size, zeroAddress } from "viem";
import { config } from "../../config/config.js";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
export const caps = { runtime: 24_576, initcode: 49_152 };

export function assess(bytes, cap) {
  if (!Number.isSafeInteger(bytes) || bytes < 0 || !Number.isSafeInteger(cap) || cap <= 0) {
    throw new Error("Invalid code size or limit");
  }
  if (bytes > cap) return "stop";
  return bytes * 5 >= cap * 4 ? "warning" : "ok";
}

const digest = (data) => createHash("sha256").update(data).digest("hex");
const byteHash = (raw) => digest(Buffer.from(raw.slice(2), "hex"));

export function sizes(settings = config.contracts) {
  const pair = [zeroAddress, zeroAddress];
  const constructors = {
    ERC2771Forwarder: [settings.forwarderName],
    AddressBook: [zeroAddress, false],
    ParticipantNFT: [...pair, settings.participantNftName, settings.participantNftSymbol],
    RoleRegistry: pair,
    ReferenceRegistry: [...pair, zeroAddress],
    ReferenceStore: [zeroAddress], // created by the first ReferenceRegistry
    StandardsRegistry: pair,
    TerritoryRegistry: pair,
    VintageRegistry: pair,
    InvoiceManager: pair,
    VintageToken: pair,
    IssuanceManager: [...pair, zeroAddress, settings.tokenNamePrefix, settings.tokenSymbolPrefix],
    RetirementRegistry: pair,
    OTCMarket: pair,
    SponsorshipPolicy: pair,
  };
  return Object.entries(constructors).map(([name, args]) => {
    const file = join(root, "out", name + ".sol", name + ".json");
    const artifact = JSON.parse(readFileSync(file, "utf8"));
    const bytecode = artifact.bytecode.object;
    const runtime = artifact.deployedBytecode.object;
    for (const code of [bytecode, runtime]) {
      if (!isHex(code, { strict: true }) || code.length % 2 !== 0 || size(code) === 0) throw new Error("Invalid artifact " + name);
    }
    const init = encodeDeployData({ abi: artifact.abi, bytecode, args });
    const runtimeBytes = size(runtime);
    const initBytes = size(init);
    const { optimizer, viaIR = false } = artifact.metadata.settings;
    return {
      name, compiler: artifact.metadata.compiler.version, optimizer, viaIR,
      runtimeBytes, runtimeMargin: caps.runtime - runtimeBytes, runtimeStatus: assess(runtimeBytes, caps.runtime),
      initBytes, argumentBytes: initBytes - size(bytecode), initMargin: caps.initcode - initBytes,
      initStatus: assess(initBytes, caps.initcode),
      runtimeTemplateSha256: byteHash(runtime), initTemplateSha256: byteHash(init),
    };
  });
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const results = sizes();
  const out = join(root, "deployments-out");
  mkdirSync(out, { recursive: true });
  const evidence = {
    commit: process.env.GITHUB_SHA ?? null,
    source: "Foundry templates. Address arguments use zero placeholders for length. Hashes are not deployed bytecode hashes.",
    caps, warnAtPercent: 80, settings: config.contracts, results,
  };
  writeFileSync(join(out, "code-sizes.json"), JSON.stringify(evidence, null, 2) + "\n");
  for (const row of results) {
    const text = row.name + " runtime " + row.runtimeBytes + " initcode " + row.initBytes + " arguments " + row.argumentBytes;
    const status = [row.runtimeStatus, row.initStatus];
    if (status.includes("stop")) {
      console.error("::error::" + text);
      process.exitCode = 1;
    } else if (status.includes("warning")) console.warn("::warning::" + text);
    else console.log(text);
  }
}
