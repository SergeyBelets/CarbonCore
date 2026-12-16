// Reads from the indexer GraphQL API. Every list in the UI comes from here (no ID enumeration).

import { config, indexerStatusUrl, indexerUrl } from "../env.ts";

export async function gql<T>(query: string, variables: Record<string, unknown> = {}): Promise<T> {
  const res = await fetch(indexerUrl, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query, variables }) });
  if (!res.ok) throw new Error(`Indexer answered ${res.status}: ${(await res.text()).slice(0, 500)}`);
  const json = (await res.json()) as { data?: T; errors?: { message: string }[] };
  if (json.errors?.length) throw new Error(`Indexer: ${json.errors.map((e) => e.message).join("; ")}`);
  if (!json.data) throw new Error("Indexer returned no data");
  return json.data;
}

export interface Page<T> {
  items: T[];
}

/// Waits until the indexer has processed `blockNumber`, so lists shown after a transaction include it.
export async function waitForIndexedBlock(blockNumber: bigint): Promise<void> {
  const deadline = Date.now() + config.frontend.indexerWaitSeconds * 1000;
  for (;;) {
    const res = await fetch(indexerStatusUrl);
    if (!res.ok) throw new Error(`Indexer status answered ${res.status}: ${(await res.text()).slice(0, 500)}`);
    const status = (await res.json()) as Record<string, { block: { number: number } | null }>;
    const chains = Object.values(status);
    if (chains.length !== 1) throw new Error(`Indexer reports ${chains.length} chains, expected 1`);
    const indexed = chains[0]!.block?.number;
    if (indexed !== undefined && BigInt(indexed) >= blockNumber) return;
    if (Date.now() > deadline) throw new Error(`Indexer has not reached block ${blockNumber} within ${config.frontend.indexerWaitSeconds}s`);
    await new Promise((r) => setTimeout(r, 1000));
  }
}
