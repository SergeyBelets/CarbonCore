// Test harness: a fresh anvil node with the real CarbonCore deployment (contracts/script/Deploy.s.sol).
// Requires `anvil` and `forge` on PATH and a built contracts/ project.

import { spawn, spawnSync, type ChildProcess } from "node:child_process";
import { createServer } from "node:net";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, createWalletClient, defineChain, http, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { config } from "../../config/config.js";
import type { Deployment } from "../../config/config.d.ts";

const contractsDir = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "contracts");

// Anvil's deterministic development keys (test-only, never used on a real network).
export const keys = {
  deployer: "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
  admin: "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d",
  relayer: "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a",
  user: "0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6",
  other: "0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a",
} as const satisfies Record<string, Hex>;

export interface Node {
  rpcUrl: string;
  deployment: Deployment;
  stop: () => void;
}

async function waitForRpc(url: string): Promise<void> {
  for (let i = 0; i < 100; i++) {
    try {
      const res = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' });
      if (res.ok) return;
    } catch {
      // node not up yet
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`anvil did not start at ${url}`);
}

export async function startNode(port: number, timestamp?: number, strict = false): Promise<Node> {
  // Never send fixture transactions to an existing listener.
  await new Promise<void>((resolve, reject) => {
    const probe = createServer();
    probe.once("error", reject);
    probe.listen(port, "127.0.0.1", () => probe.close(() => resolve()));
  });
  const dir = join(contractsDir, "deployments-out");
  mkdirSync(dir, { recursive: true });
  const scratch = mkdtempSync(join(dir, "test-"));
  const clock = timestamp === undefined ? [] : ["--timestamp", String(timestamp)];
  const anvil: ChildProcess = spawn("anvil", ["--host", "127.0.0.1", "--port", String(port), "--silent", ...clock], { stdio: "ignore" });
  const rpcUrl = `http://127.0.0.1:${port}`;
  try {
    await waitForRpc(rpcUrl);

    const outFile = join(relative(contractsDir, scratch), "deployment.json");
    const adminAddress = privateKeyToAccount(keys.admin).address;
    const forge = spawnSync(
      "forge",
      ["script", "script/Deploy.s.sol:Deploy", "--rpc-url", rpcUrl, "--broadcast", "--slow", "--private-key", keys.deployer],
      {
        cwd: contractsDir,
        timeout: 180_000,
        encoding: "utf8",
        env: {
          ...process.env,
          FOUNDRY_BROADCAST: join(scratch, "broadcast"),
          FOUNDRY_CACHE_PATH: join(scratch, "cache"),
          FOUNDRY_OUT: join(scratch, "out"),
          CARBONCORE_LOCAL_FIXTURE: strict ? "false" : "true",
          CARBONCORE_ADMIN_SAFE: adminAddress,
          CARBONCORE_FORWARDER_NAME: config.contracts.forwarderName,
          CARBONCORE_PARTICIPANT_NFT_NAME: config.contracts.participantNftName,
          CARBONCORE_PARTICIPANT_NFT_SYMBOL: config.contracts.participantNftSymbol,
          CARBONCORE_TOKEN_NAME_PREFIX: config.contracts.tokenNamePrefix,
          CARBONCORE_TOKEN_SYMBOL_PREFIX: config.contracts.tokenSymbolPrefix,
          CARBONCORE_DEPLOYMENT_OUT: outFile,
        },
      },
    );
    if (forge.status !== 0) {
      const detail = `${forge.stdout ?? ""}\n${forge.stderr ?? ""}`.replace(/0x[0-9a-f]{64,}/gi, "[omitted]");
      const code = forge.error ? (forge.error as NodeJS.ErrnoException).code : forge.status;
      throw new Error(`Local deployment failed (${code ?? forge.signal}).\n${detail}`);
    }
    const outPath = join(contractsDir, outFile);
    const deployment = JSON.parse(readFileSync(outPath, "utf8")) as Deployment;

    const chain = localChain(rpcUrl);
    const admin = createWalletClient({ chain, transport: http(rpcUrl), account: privateKeyToAccount(keys.admin) });
    const publicClient = createPublicClient({ chain, transport: http(rpcUrl) });
    const hash = await admin.writeContract({
      address: deployment.addressBook,
      abi: [{ type: "function", name: "acceptOwnership", inputs: [], outputs: [], stateMutability: "nonpayable" }],
      functionName: "acceptOwnership",
    });
    const receipt = await publicClient.waitForTransactionReceipt({ hash, timeout: 30_000 });
    if (receipt.status !== "success") throw new Error("Admin setup reverted");
    return { rpcUrl, deployment, stop: () => anvil.kill() };
  } catch (error) {
    anvil.kill();
    throw error;
  } finally {
    // Each run owns its own broadcast journal. Do not resume a previous deployment.
    rmSync(scratch, { recursive: true, force: true });
  }
}

export function localChain(rpcUrl: string) {
  return defineChain({
    id: config.networks.anvil.chainId,
    name: config.networks.anvil.name,
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: { default: { http: [rpcUrl] } },
  });
}
