// HTTP front of the relayer. POST /relay with a RelayRequestBody, GET /health.

import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { RelayErrorBody } from "../../shared/metatx.ts";
import { RelayError, relay, type RelayContext } from "./relay.ts";

export interface ServerOptions {
  allowedOrigins: string[];
  maxBodyBytes: number;
}

function send(res: ServerResponse, status: number, body: unknown, origin: string | null): void {
  const headers: Record<string, string> = { "content-type": "application/json" };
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

    if (req.method === "GET" && req.url === "/health") {
      send(res, 200, { relayer: ctx.walletClient.account.address, chainId: ctx.publicClient.chain.id }, origin);
      return;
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
      const result = await relay(ctx, body);
      send(res, 200, result, origin);
    } catch (error) {
      if (error instanceof RelayError) {
        if (error.status === 413) res.shouldKeepAlive = false;
        fail(res, error.status, error.code, error.message, origin);
        return;
      }
      console.error(error);
      fail(res, 500, "INTERNAL", error instanceof Error ? error.message : String(error), origin);
    }
  });
}
