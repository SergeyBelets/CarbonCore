import { keccak256, stringToHex, zeroAddress, zeroHash, type Hex } from "viem";
import { config, network, networkKey, deployment } from "../env.ts";
import { contracts, publicClient, tokenAbis, type ContractName } from "../contracts/contracts.ts";
import { t } from "../i18n/i18n.ts";
import { h } from "../ui/dom.ts";
import { gql, indexedBlock, waitForIndexedBlock } from "./indexer.ts";
import { readGate, verifyIndex, verifyModules, releaseQuery, type IndexedRelease } from "../../../shared/release.ts";

export type Head = { number: bigint; timestamp: bigint; hash: Hex };

/** Pin economic inputs and the active address check to one canonical block. */
export async function head(...modules: ContractName[]): Promise<Head> {
  const [chain, block] = await Promise.all([publicClient.getChainId(), publicClient.getBlock()]);
  if (chain !== network.chainId) throw new Error(t("read.chainMismatch"));
  // The local fixture advances time deliberately when exercising annual periods.
  if (networkKey !== "anvil" && Math.abs(Date.now() / 1000 - Number(block.timestamp)) > config.relayer.maxBlockAgeSeconds) {
    throw new Error(t("read.unknown"));
  }
  await Promise.all(modules.map(async (name) => {
    const key = config.moduleKeys[name];
    if (!key) throw new Error(t("read.chainMismatch"));
    const active = await publicClient.readContract({
      ...contracts.addressBook, functionName: "getModule", args: [keccak256(stringToHex(key))], blockNumber: block.number,
    });
    if (active.toLowerCase() !== contracts[name].address.toLowerCase()) throw new Error(t("read.chainMismatch"));
  }));
  return { number: block.number, timestamp: block.timestamp, hash: block.hash };
}

/** Stored public manifests can still point at an earlier release. Fail before any wallet request. */
export async function checkWriteDeployment(target?: ContractName) {
  const block = await head(...new Set<ContractName>(["sponsorshipPolicy", ...(target ? [target] : [])]));
  const blockNumber = block.number;
  let gate;
  try {
    [gate] = await Promise.all([
      readGate(publicClient, deployment, blockNumber),
      publicClient.readContract({ ...contracts.sponsorshipPolicy, functionName: "sponsoredBlock", args: [zeroHash], blockNumber }),
      publicClient.readContract({ ...contracts.vintageRegistry, functionName: "hasHistory", blockNumber }),
      publicClient.readContract({ ...contracts.issuanceManager, functionName: "hasHistory", blockNumber }),
      publicClient.readContract({ ...contracts.referenceRegistry, functionName: "store", blockNumber }),
    ]);
  } catch { throw new Error(t("read.incompatible")); }
  if (!gate.open) throw new Error(t("tx.locked"));
  if (gate.controlled) {
    try {
      await waitForIndexedBlock(blockNumber);
      const [rows] = await Promise.all([
        gql<IndexedRelease>(releaseQuery(deployment.addressBook)),
        verifyModules(publicClient, deployment, config.moduleKeys, blockNumber),
      ]);
      const row = verifyIndex(rows, gate, deployment, config.moduleKeys);
      if (!row || (await publicClient.getBlock({ blockNumber: BigInt(row.height) })).hash !== row.blockHash) {
        throw new Error("Unconfirmed admission");
      }
    } catch { throw new Error(t("tx.unsynced")); }
  }
  await canonical(block);
  return { gate, block };
}

export async function canonical(block: Head) {
  const again = await publicClient.getBlock({ blockNumber: block.number });
  if (again.hash !== block.hash) throw new Error(t("read.unknown"));
}

export async function synced(block: Head) {
  return await indexedBlock().catch(() => -1n) >= block.number;
}

export function asOf(block: Head) {
  const time = new Date(Number(block.timestamp) * 1000).toISOString().slice(0, 19).replace("T", " ");
  return h("small", { class: "muted", title: block.hash }, t("read.asOf", { network: network.name, block: block.number, time }));
}

/** Run one read at a time, replace stale assertions on failure and stop on navigation. */
export function live(read: () => Promise<Node[]>) {
  const panel = h("div", { "aria-live": "polite", class: "live-data" }, t("loading"));
  let running = false;
  let timer: ReturnType<typeof setTimeout>;
  const refresh = async () => {
    if (running) return;
    running = true;
    clearTimeout(timer);
    try {
      panel.replaceChildren(...await read());
    } catch {
      panel.replaceChildren(h("p", { class: "notice" }, t("read.unknown"), " ",
        h("button", { type: "button", class: "small", onclick: () => void refresh() }, t("read.retry"))));
    } finally {
      running = false;
      timer = setTimeout(() => { if (panel.isConnected) void refresh(); }, config.indexer.pollingSeconds * 1000);
    }
  };
  void refresh();
  return panel;
}

export async function seriesAt(vintageId: bigint, block: Head) {
  const blockNumber = block.number;
  const args = [vintageId] as const;
  const v = await publicClient.readContract({ ...contracts.vintageRegistry, functionName: "getVintage", args, blockNumber });
  if (v.token === zeroAddress) return { v, issued: false } as const;
  const token = { address: v.token, abi: tokenAbis.vintageToken, blockNumber } as const;
  const [supply, retired, allowed, locked, bufferStatus, decision] = await Promise.all([
    publicClient.readContract({ ...token, functionName: "totalSupply" }),
    publicClient.readContract({ ...contracts.retirementRegistry, functionName: "retiredAmount", args, blockNumber }),
    publicClient.readContract({ ...contracts.vintageRegistry, functionName: "isRetirable", args, blockNumber }),
    publicClient.readContract({ ...token, functionName: "lockedBalance" }),
    publicClient.readContract({ ...token, functionName: "bufferStatus" }),
    publicClient.readContract({ ...contracts.vintageRegistry, functionName: "coverageDecision", args, blockNumber }),
  ]);
  const difference = supply + retired - v.actualTonnes * 10n ** 18n;
  const gap = difference > 0n ? difference : 0n;
  if ((allowed && gap !== 0n) || decision.revision === 0n || decision.basisHash === zeroHash ||
      decision.vvbTokenId === 0n || decision.blockNumber > blockNumber || ![1, 2, 3].includes(decision.kind)) {
    throw new Error(t("read.unknown"));
  }
  return { v, issued: true, supply, retired, allowed, locked, bufferStatus, gap, decision } as const;
}
