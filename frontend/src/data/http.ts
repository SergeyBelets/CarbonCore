import { t } from "../i18n/i18n.ts";

/** Do not display an upstream error page, internal exception or unlocalised response to the user. */
export async function checkedFetch(url: string, init: RequestInit = {}, timeoutMs = 12_000): Promise<Response> {
  let res: Response;
  try {
    res = await fetch(url, { ...init, signal: AbortSignal.timeout(timeoutMs) });
  } catch (error) {
    const name = error instanceof Error ? error.name : "";
    throw new Error(t(name === "TimeoutError" || name === "AbortError" ? "error.timeout" : "error.offline"));
  }
  if (!res.ok) {
    throw new Error(t(res.status === 404 ? "error.missing" : "error.http", { code: res.status }));
  }
  return res;
}

export async function checkedJson<T>(response: Response): Promise<T> {
  try { return await response.json() as T; }
  catch { throw new Error(t("error.noData")); }
}
