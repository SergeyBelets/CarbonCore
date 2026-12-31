// Sponsored execution, read-only result lookup, liveness and readiness.

import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { inLane } from "./rpc.ts";
import { confirmedOperation, confirmedResult, type RelayErrorBody } from "../../shared/metatx.ts";
import type { Hex } from "viem";
import { RelayError, checkHealth, relay, type RelayContext } from "./relay.ts";

export interface ServerOptions {
  allowedOrigins: string[];
  maxBodyBytes: number;
}

function send(res: ServerResponse, status: number, body: unknown, origin: string | null): void {
  const headers: Record<string, string> = { "content-type": "application/json" };
  headers["cache-control"] = "no-store";
  if (status === 429 || status === 503) headers["retry-after"] = "2";
  if (origin) {
    headers["access-control-allow-origin"] = origin;
    headers["vary"] = "Origin";
  }
  res.writeHead(status, headers);
  res.end(JSON.stringify(body));
}

function fail(res: ServerResponse, status: number, error: string, message: string, origin: string | null): void {
  const body: RelayErrorBody = { error, message };
  send(res, status, body, origin);
}

function readBody(req: IncomingMessage, maxBytes: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    req.on("data", (chunk: Buffer) => {
      total += chunk.length;
      if (total > maxBytes) {
        // Stop buffering; the rest of the upload is discarded and the connection is closed after the reply.
        req.removeAllListeners("data");
        req.resume();
        reject(new RelayError(413, "BODY_TOO_LARGE", `Body exceeds ${maxBytes} bytes`));
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

export function createRelayServer(ctx: RelayContext, options: ServerOptions): Server {
  return createServer(async (req, res) => {
    const requestOrigin = req.headers.origin ?? null;
    const origin = requestOrigin && options.allowedOrigins.includes(requestOrigin) ? requestOrigin : null;
    if (requestOrigin && !origin) {
      fail(res, 403, "ORIGIN_NOT_ALLOWED", `Origin ${requestOrigin} is not allowed`, null);
      return;
    }

    if (req.method === "OPTIONS") {
      res.writeHead(204, {
        "access-control-allow-origin": origin ?? "",
        "access-control-allow-methods": "POST, GET",
        "access-control-allow-headers": "content-type",
        "access-control-max-age": "600",
        vary: "Origin",
      });
      res.end();
      return;
    }

    if (req.method === "GET") {
      if (req.url === "/live") {
        send(res, 200, { live: true }, origin);
        return;
      }
      if (req.url === "/health" || req.url === "/ready") {
        try {
          await inLane("read", () => checkHealth(ctx, true));
          send(res, 200, { relayer: ctx.walletClient.account.address, chainId: ctx.publicClient.chain.id }, origin);
        } catch (error) {
          const reason = error instanceof RelayError ? error.details.reason : "RPC";
          send(res, 503, { error: "NOT_READY", reason, message: "Relayer unavailable" }, origin);
        }
        return;
      }
      const key = /^\/operation\/(0x[0-9a-fA-F]{64})$/.exec(req.url ?? "")?.[1] as Hex | undefined;
      if (key) {
        try {
          const result = await inLane("read", () => confirmedOperation(ctx.publicClient, ctx.deployment.addressBook, key));
          if (result) send(res, 200, result, origin);
          else send(res, 202, { key, status: "UNKNOWN" }, origin);
        } catch { fail(res, 503, "RPC_UNAVAILABLE", "Result is not available", origin); }
        return;
      }
      const match = /^\/result\/(0x[0-9a-fA-F]{64})$/.exec(req.url ?? "");
      if (match) {
        const requestId = match[1] as Hex;
        try {
          const result = await inLane("read", () => confirmedResult(ctx.publicClient, ctx.deployment.sponsorshipPolicy, requestId));
          if (result) send(res, 200, result, origin);
          else send(res, 202, { requestId, status: "UNKNOWN" }, origin);
        } catch {
          fail(res, 503, "RPC_UNAVAILABLE", "Result is not available", origin);
        }
        return;
      }
    }

    if (req.method !== "POST" || req.url !== "/relay") {
      fail(res, 404, "NOT_FOUND", `${req.method} ${req.url} is not served`, origin);
      return;
    }

    try {
      const raw = await readBody(req, options.maxBodyBytes);
      let body: unknown;
      try {
        body = JSON.parse(raw);
      } catch {
        throw new RelayError(400, "INVALID_JSON", "Body is not valid JSON");
      }
      const result = await inLane("start", () => relay(ctx, body));
      send(res, 200, result, origin);
    } catch (error) {
      if (error instanceof RelayError) {
        if (error.status === 413) res.shouldKeepAlive = false;
        send(res, error.status, { error: error.code, message: error.message, ...error.details }, origin);
        return;
      }
      fail(res, 500, "INTERNAL", "Relay unavailable", origin);
    }
  });
}
