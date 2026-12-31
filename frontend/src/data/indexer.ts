// Read-only queries never trigger a transaction or an automatic re-submission.
import { config, indexerStatusUrl, indexerUrl, network } from "../env.ts";
import { t } from "../i18n/i18n.ts";
import { checkedFetch, checkedJson } from "./http.ts";

export async function gql<T>(query: string, variables: Record<string, unknown> = {}): Promise<T> {
  const res = await checkedFetch(indexerUrl, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query, variables }),
  });
  const json = await checkedJson<{ data?: T; errors?: unknown[] }>(res);
  if (json?.errors?.length || !json?.data) throw new Error(t("error.noData"));
  return json.data;
}

export interface Page<T> {
  items: T[];
}

export async function indexedBlock(timeoutMs = 8000): Promise<bigint> {
  const res = await checkedFetch(indexerStatusUrl, { cache: "no-store" }, timeoutMs);
  const status = await checkedJson<Record<string, { id: number; block: { number: number } | null }>>(res);
  const chains = Object.values(status ?? {});
  const chain = chains[0];
  const number = chain?.block?.number;
  if (chains.length !== 1 || chain?.id !== network.chainId || number === undefined || !Number.isSafeInteger(number) || number < 0) {
    throw new Error(t("error.noData"));
  }
  return BigInt(number);
}

export async function waitForIndexedBlock(blockNumber: bigint): Promise<void> {
  const deadline = Date.now() + config.frontend.indexerWaitSeconds * 1000;
  while (Date.now() < deadline) {
    if (await indexedBlock(Math.max(1, Math.min(8000, deadline - Date.now()))) >= blockNumber) return;
    await new Promise((resolve) => setTimeout(resolve, 1000));
  }
  throw new Error(t("error.indexWait"));
}
