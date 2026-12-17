import { randomBytes, timingSafeEqual } from "node:crypto";
import type { KernelSessionContext, McpHttpServerConfig } from "./types.ts";

export interface LocalMcpEndpoint {
  name: string;
  type: "http";
  url: string;
  headers: Record<string, string>;
  close(): Promise<void>;
}

export interface ResolvedMcpEndpoints {
  servers: McpHttpServerConfig[];
  close(): Promise<void>;
}

export interface McpEnvBinding {
  server: McpHttpServerConfig;
  envVar?: string;
  token?: string;
}

export interface McpEnvBindingsResult {
  bindings: McpEnvBinding[];
  env: Record<string, string>;
}

const RPC_INTERNAL_ERROR = -32603;
const textEncoder = new TextEncoder();

function isRecord(value: unknown): value is Record<string, unknown> {
  return Boolean(value && typeof value === "object" && !Array.isArray(value));
}

function isRpcId(value: unknown): value is string | number {
  return typeof value === "string" || typeof value === "number";
}

function safeEqual(a: string, b: string): boolean {
  const bufA = textEncoder.encode(a);
  const bufB = textEncoder.encode(b);
  if (bufA.byteLength !== bufB.byteLength) return false;
  return timingSafeEqual(bufA, bufB);
}

function decodePathSegment(segment: string): string | null {
  try {
    return decodeURIComponent(segment);
  } catch {
    return null;
  }
}

function jsonRpcErrorResponse(id: unknown, err: unknown, status = 500): Response {
  const message = err instanceof Error ? err.message : String(err);
  return Response.json(
    {
      jsonrpc: "2.0",
      id: isRpcId(id) ? id : null,
      error: { code: RPC_INTERNAL_ERROR, message },
    },
    { status },
  );
}

/**
 * Starts an ephemeral streamable-HTTP JSON-RPC loopback server bound to
 * `127.0.0.1:0` for a single MCP server `name`, protected by a random hex
 * bearer token both in the path (`/mcp/<token>/<encodedName>`) and the
 * `Authorization: Bearer <token>` header.
 *
 * Returns `404` on path or token mismatch, `200` with JSON on request replies,
 * `202` when `handler` returns `null` or the message is a notification, `400`
 * on invalid JSON / non-object payloads, `500` with a JSON-RPC error object
 * when `handler` throws, `200` on `DELETE`, and `405` on other HTTP methods.
 *
 * `close()` stops the server immediately and is idempotent.
 */
export function startLocalMcpEndpoint(
  name: string,
  handler: (
    message: Record<string, unknown>,
  ) => Promise<Record<string, unknown> | null>,
): LocalMcpEndpoint {
  const token = randomBytes(24).toString("hex");
  const encodedName = encodeURIComponent(name);
  const tokenPrefix = `/mcp/${token}/`;
  const expectedPath = `${tokenPrefix}${encodedName}`;
  const expectedAuth = `Bearer ${token}`;

  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    async fetch(req): Promise<Response> {
      const url = new URL(req.url);
      const auth = req.headers.get("authorization") ?? "";
      const pathMatches =
        url.pathname === expectedPath ||
        (url.pathname.startsWith(tokenPrefix) &&
          !url.pathname.slice(tokenPrefix.length).includes("/") &&
          decodePathSegment(url.pathname.slice(tokenPrefix.length)) === name);

      if (!pathMatches || !safeEqual(auth, expectedAuth)) {
        return new Response(null, { status: 404 });
      }
      if (req.method === "DELETE") {
        return new Response(null, { status: 200 });
      }
      if (req.method !== "POST") {
        return new Response(null, { status: 405 });
      }

      let body: unknown;
      try {
        body = await req.json();
      } catch {
        return new Response(null, { status: 400 });
      }

      if (Array.isArray(body)) {
        if (body.length === 0) {
          return new Response(null, { status: 400 });
        }
        const replies: Record<string, unknown>[] = [];
        for (const item of body) {
          if (!isRecord(item)) {
            return new Response(null, { status: 400 });
          }
          try {
            const reply = await handler(item);
            if (
              reply !== null &&
              reply !== undefined &&
              item.id !== undefined &&
              item.id !== null
            ) {
              replies.push(reply);
            }
          } catch (err) {
            return jsonRpcErrorResponse(item.id, err, 500);
          }
        }
        if (replies.length === 0) {
          return new Response(null, { status: 202 });
        }
        return Response.json(replies);
      }

      if (!isRecord(body)) {
        return new Response(null, { status: 400 });
      }

      try {
        const reply = await handler(body);
        if (
          reply === null ||
          reply === undefined ||
          body.id === undefined ||
          body.id === null
        ) {
          return new Response(null, { status: 202 });
        }
        return Response.json(reply);
      } catch (err) {
        return jsonRpcErrorResponse(body.id, err, 500);
      }
    },
  });

  let closePromise: Promise<void> | null = null;
  const close = (): Promise<void> => {
    if (closePromise) return closePromise;
    try {
      closePromise = Promise.resolve(server.stop(true)).then(
        () => undefined,
        () => undefined,
      );
    } catch {
      closePromise = Promise.resolve();
    }
    return closePromise;
  };

  return {
    name,
    type: "http",
    url: `http://127.0.0.1:${server.port}${expectedPath}`,
    headers: { Authorization: expectedAuth },
    close,
  };
}

/**
 * Returns `ctx.mcpServers` combined with a locally spawned loopback HTTP
 * endpoint (via {@link startLocalMcpEndpoint}) for every unique server name in
 * `ctx.sdkServers` not already present in `ctx.mcpServers`, forwarding calls
 * through `ctx.host.mcpCall(name, message, ctx.instanceId)` when available.
 *
 * Call `close()` when the session stops or is disposed; it is idempotent and
 * closes only the endpoints spawned by this call.
 */
export function resolveSessionMcpServers(
  ctx: Pick<
    KernelSessionContext,
    "instanceId" | "mcpServers" | "sdkServers" | "host"
  >,
): ResolvedMcpEndpoints {
  const servers: McpHttpServerConfig[] = [];
  const providedNames = new Set<string>();
  const endpoints: LocalMcpEndpoint[] = [];

  if (Array.isArray(ctx.mcpServers)) {
    for (const server of ctx.mcpServers) {
      if (!isRecord(server)) continue;
      if (
        typeof server.name !== "string" ||
        server.name.length === 0 ||
        typeof server.url !== "string" ||
        server.url.length === 0
      ) {
        continue;
      }
      providedNames.add(server.name);
      const headers =
        server.headers && isRecord(server.headers)
          ? ({ ...server.headers } as Record<string, string>)
          : undefined;
      servers.push({
        name: server.name,
        type: "http",
        url: server.url,
        ...(headers !== undefined ? { headers } : {}),
      });
    }
  }

  const mcpCall =
    ctx.host && typeof ctx.host.mcpCall === "function"
      ? ctx.host.mcpCall.bind(ctx.host)
      : null;

  if (mcpCall && Array.isArray(ctx.sdkServers)) {
    try {
      for (const name of ctx.sdkServers) {
        if (typeof name !== "string" || name.length === 0) continue;
        if (providedNames.has(name)) continue;
        providedNames.add(name);
        const endpoint = startLocalMcpEndpoint(name, (message) =>
          mcpCall(name, message, ctx.instanceId),
        );
        endpoints.push(endpoint);
        servers.push({
          name: endpoint.name,
          type: "http",
          url: endpoint.url,
          headers: { ...endpoint.headers },
        });
      }
    } catch (err) {
      for (const endpoint of endpoints) {
        void endpoint.close();
      }
      endpoints.length = 0;
      throw err;
    }
  }

  let closePromise: Promise<void> | null = null;
  const close = (): Promise<void> => {
    if (closePromise) return closePromise;
    const toClose = endpoints.splice(0, endpoints.length);
    if (toClose.length === 0) {
      closePromise = Promise.resolve();
      return closePromise;
    }
    closePromise = Promise.allSettled(toClose.map((ep) => ep.close())).then(
      () => undefined,
    );
    return closePromise;
  };

  return { servers, close };
}

/**
 * Extracts the bearer token from a header map, matching both the
 * `Authorization` header name and the `Bearer` scheme case-insensitively.
 */
export function extractBearerToken(
  headers?: Record<string, string>,
): string | undefined {
  if (!headers || typeof headers !== "object") return undefined;
  for (const [key, value] of Object.entries(headers)) {
    if (key.toLowerCase() !== "authorization") continue;
    if (typeof value !== "string") continue;
    const match = /^bearer\s+(.+)$/i.exec(value.trim());
    if (!match) continue;
    const token = match[1].trim();
    if (token.length > 0) return token;
  }
  return undefined;
}

/**
 * Builds collision-free environment variable bindings for HTTP MCP servers
 * that carry a bearer token, so CLI plugins can avoid placing tokens in argv.
 */
export function buildMcpEnvBindings(
  servers: readonly McpHttpServerConfig[],
  prefix = "BAOCODE_MCP_TOKEN_",
): McpEnvBindingsResult {
  const bindings: McpEnvBinding[] = [];
  const env: Record<string, string> = {};
  const usedVars = new Set<string>();

  for (const server of servers) {
    const token = extractBearerToken(server.headers);
    if (token === undefined) {
      bindings.push({ server });
      continue;
    }
    const sanitized =
      server.name
        .toUpperCase()
        .replace(/[^A-Z0-9]+/g, "_")
        .replace(/^_+|_+$/g, "") || "SERVER";
    const base = `${prefix}${sanitized}`;
    let envVar = base;
    let suffix = 2;
    while (usedVars.has(envVar)) {
      envVar = `${base}_${suffix++}`;
    }
    usedVars.add(envVar);
    env[envVar] = token;
    bindings.push({ server, envVar, token });
  }

  return { bindings, env };
}
