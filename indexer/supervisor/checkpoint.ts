import type { PublicClient } from "viem";
import type { Deployment } from "../../config/config.d.ts";
import { config } from "../../config/config.js";
import { readGate, releaseQuery, statusHeight, verifyIndex, verifyModules, type IndexedRelease } from "../../shared/release.ts";

/** Probe a fixed target, not a moving tip. A changed canonical hash discards that target.
 * A locked but coherent release is readable. Write availability is independent of read availability.
 */
export function checkpoint(client: PublicClient, d: Deployment, url: string) {
  let target: { number: bigint; hash: string } | undefined;
  async function get(path: string, query?: string) {
    const response = await fetch(url + path, {
      signal: AbortSignal.timeout(6000),
      ...(query ? { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query }) } : {}),
    });
    if (!response.ok) throw Error("Unavailable index");
    return response;
  }

  return async () => {
    try {
      const probe = await get("/ready");
      await probe.body?.cancel();
      if (!target) {
        const [chain, block] = await Promise.all([client.getChainId(), client.getBlock()]);
        if (chain !== d.chainId || (chain !== 31337 &&
            Math.abs(Date.now() / 1000 - Number(block.timestamp)) > config.relayer.maxBlockAgeSeconds)) return false;
        target = { number: block.number, hash: block.hash };
      }
      const { number, hash } = target;
      if (statusHeight(await (await get("/status")).json(), d.chainId) < number) {
        const pinned = await client.getBlock({ blockNumber: number }).catch(() => undefined);
        if (pinned?.hash !== hash) target = undefined;
        return false;
      }
      const [gate, graph] = await Promise.all([
        readGate(client, d, number),
        get("/graphql", releaseQuery(d.addressBook)).then(r => r.json() as Promise<{ data: IndexedRelease; errors?: unknown[] }>),
        verifyModules(client, d, config.moduleKeys, number),
      ]);
      if (graph.errors?.length) throw Error("GraphQL failure");
      const row = verifyIndex(graph.data, gate, d, config.moduleKeys);
      if (row && (await client.getBlock({ blockNumber: BigInt(row.height) })).hash !== row.blockHash) {
        throw Error("Different admission block");
      }
      const same = (await client.getBlock({ blockNumber: number })).hash === hash;
      target = undefined;
      return same;
    } catch {
      target = undefined;
      return false;
    }
  };
}
