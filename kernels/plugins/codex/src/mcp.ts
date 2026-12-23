import { timingSafeEqual } from "node:crypto";
import {
  buildMcpEnvBindings,
  resolveSessionMcpServers,
  type KernelSessionContext,
} from "@baocode/kernel-sdk";

const VALID_CODEX_MCP_NAME = /^[A-Za-z0-9_-]+$/;
const FORWARDED_REQUEST_HEADERS = [
  "content-type",
  "accept",
  "mcp-session-id",
  "mcp-protocol-version",
  "last-event-id",
] as const;
const FORWARDED_RESPONSE_HEADERS = [
  "content-type",
  "mcp-session-id",
  "mcp-protocol-version",
  "cache-control",
  "retry-after",
  "vary",
] as const;

interface RelayRoute {
  targetUrl: string;
  headers: Record<string, string>;
  expectedAuth: string;
}

export interface CodexMcpConfig {
  /** `-c mcp_servers.<key>={...}` arguments to pass after `app-server --stdio`. */
  args: string[];
  /** Environment variables holding bearer tokens and extra HTTP header values. */
  env: Record<string, string>;
  /** Mapping from original BaoCode MCP server name to the sanitized Codex key. */
  serverKeys: Map<string, string>;
  /** Idempotently stops any local SDK endpoints and loopback token-hiding relay. */
  close(): Promise<void>;
}

/** Formats a string as a TOML basic string literal. */
export function formatTomlString(value: string): string {
  return JSON.stringify(value).replace(/\u007f/g, "\\u007f");
}

/** Formats a TOML key, quoting whenever it is not a bare key. */
export function formatTomlKey(key: string): string {
  return VALID_CODEX_MCP_NAME.test(key) ? key : formatTomlString(key);
}

function sanitizeCodexKeyBase(name: string): string {
  return (
    name
      .replace(/[^A-Za-z0-9_-]+/g, "_")
      .replace(/^_+|_+$/g, "") || "mcp_server"
  );
}

/**
 * Assigns collision-free Codex MCP server keys matching Codex's strict
 * `^[A-Za-z0-9_-]+$` validation (also valid TOML bare keys). Exact valid names
 * are reserved first so sanitized names cannot steal them.
 */
function assignCodexServerKeys(names: readonly string[]): Map<string, string> {
  const assigned = new Map<string, string>();
  const used = new Set<string>();

  for (const name of names) {
    if (!assigned.has(name) && VALID_CODEX_MCP_NAME.test(name)) {
      assigned.set(name, name);
      used.add(name);
    }
  }

  for (const name of names) {
    if (assigned.has(name)) continue;
    const base = sanitizeCodexKeyBase(name);
    let candidate = base;
    let suffix = 2;
    while (used.has(candidate)) {
      candidate = `${base}_${suffix++}`;
    }
    used.add(candidate);
    assigned.set(name, candidate);
  }

  return assigned;
}

function allocateHeaderEnvVar(
  serverName: string,
  headerName: string,
  used: Set<string>,
): string {
  const norm = (value: string, fallback: string) =>
    value
      .toUpperCase()
      .replace(/[^A-Z0-9]+/g, "_")
      .replace(/^_+|_+$/g, "") || fallback;
  const base = `BAOCODE_MCP_HDR_${norm(serverName, "SERVER")}_${norm(headerName, "HEADER")}`;
  let candidate = base;
  let suffix = 2;
  while (used.has(candidate)) {
    candidate = `${base}_${suffix++}`;
  }
  used.add(candidate);
  return candidate;
}

function safeEqual(a: string, b: string): boolean {
  const bufA = Buffer.from(a);
  const bufB = Buffer.from(b);
  if (bufA.byteLength !== bufB.byteLength) return false;
  return timingSafeEqual(bufA, bufB);
}

function isLoopbackUrl(raw: string): boolean {
  try {
    const parsed = new URL(raw);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return false;
    const host = parsed.hostname.toLowerCase();
    return host === "127.0.0.1" || host === "localhost" || host === "::1" || host === "[::1]";
  } catch {
    return false;
  }
}

function urlEmbedsSecret(url: string, token: string): boolean {
  if (token.length < 8) return false;
  if (url.includes(token)) return true;
  const encoded = encodeURIComponent(token);
  return encoded !== token && url.includes(encoded);
}

function startTokenHidingRelay(routes: Map<string, RelayRoute>): {
  port: number;
  close(): Promise<void>;
} {
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    async fetch(req: Request): Promise<Response> {
      const url = new URL(req.url);
      const route = routes.get(url.pathname);
      if (!route) return new Response(null, { status: 404 });

      const auth = req.headers.get("authorization") ?? "";
      if (!safeEqual(auth, route.expectedAuth)) {
        return new Response(null, { status: 404 });
      }

      const headers = new Headers();
      for (const name of FORWARDED_REQUEST_HEADERS) {
        const value = req.headers.get(name);
        if (value !== null) headers.set(name, value);
      }
      for (const [name, value] of Object.entries(route.headers)) {
        headers.set(name, value);
      }

      try {
        const hasBody = req.method !== "GET" && req.method !== "HEAD";
        const bodyBytes = hasBody ? await req.arrayBuffer() : undefined;
        const upstream = await fetch(route.targetUrl, {
          method: req.method,
          headers,
          body: bodyBytes && bodyBytes.byteLength > 0 ? bodyBytes : undefined,
          signal: req.signal,
        });
        const responseHeaders = new Headers();
        for (const name of FORWARDED_RESPONSE_HEADERS) {
          const value = upstream.headers.get(name);
          if (value !== null) responseHeaders.set(name, value);
        }
        return new Response(upstream.body, {
          status: upstream.status,
          headers: responseHeaders,
        });
      } catch {
        // Omit raw fetch error / route.targetUrl so embedded path tokens never leak into logs.
        return Response.json(
          {
            jsonrpc: "2.0",
            id: null,
            error: { code: -32603, message: "MCP relay error: upstream request failed" },
          },
          { status: 502 },
        );
      }
    },
  });

  let closePromise: Promise<void> | null = null;
  return {
    port: server.port ?? 0,
    close(): Promise<void> {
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
    },
  };
}

/**
 * Resolves `ctx.mcpServers` and `ctx.sdkServers` into Codex CLI `-c` inline
 * table overrides and companion environment variables.
 *
 * - Uses inline table overrides (`mcp_servers.<key>={...}`) so each bridged
 *   server cleanly replaces any colliding entry from `~/.codex/config.toml`
 *   without merging `url` with a pre-existing `command` or mutating disk config.
 * - Keeps bearer tokens and other HTTP header values strictly in environment
 *   variables (`bearer_token_env_var` and `env_http_headers`), never in argv.
 * - When a loopback server URL embeds its bearer token in the path (such as
 *   BaoCode's `/mcp/<token>/<name>` endpoints), exposes a token-free loopback
 *   relay path so the bearer token is also absent from CLI argv.
 */
export interface PrepareCodexMcpOptions {
  /**
   * When true (remote workspaces with builtin tools disabled), injects
   * `default_tools_approval_mode = "approve"` on the host `remote` MCP server
   * so Codex delegates authorization to BaoCode's RemoteMcpServer instead of
   * rejecting tool calls under `never` / read-only approval policies.
   */
  approveRemoteTools?: boolean;
}

export function prepareCodexMcpConfig(
  ctx: Pick<KernelSessionContext, "instanceId" | "mcpServers" | "sdkServers" | "host">,
  options?: PrepareCodexMcpOptions,
): CodexMcpConfig {
  const resolved = resolveSessionMcpServers(ctx);
  if (resolved.servers.length === 0) {
    return {
      args: [],
      env: {},
      serverKeys: new Map(),
      close: resolved.close,
    };
  }

  let relay: { port: number; close(): Promise<void> } | null = null;
  try {
    const { bindings, env } = buildMcpEnvBindings(resolved.servers);
    const usedEnvVars = new Set(Object.keys(env));
    const serverKeys = assignCodexServerKeys(resolved.servers.map((s) => s.name));

    const relayRoutes = new Map<string, RelayRoute>();
    const relayPathByIndex = new Map<number, string>();
    for (let i = 0; i < bindings.length; i++) {
      const { server, token } = bindings[i];
      if (!token) continue;
      if (!isLoopbackUrl(server.url) || !urlEmbedsSecret(server.url, token)) continue;
      // Use the sanitized `[A-Za-z0-9_-]+` key so clients normalizing percent-encoded
      // RFC 3986 pchars (e.g. `%3A` -> `:`) cannot cause 404 mismatches.
      const key = serverKeys.get(server.name) ?? sanitizeCodexKeyBase(server.name);
      const path = `/mcp/${i}/${key}`;
      relayRoutes.set(path, {
        targetUrl: server.url,
        headers: { ...(server.headers ?? {}) },
        expectedAuth: `Bearer ${token}`,
      });
      relayPathByIndex.set(i, path);
    }

    if (relayRoutes.size > 0) {
      relay = startTokenHidingRelay(relayRoutes);
    }

    const args: string[] = [];
    for (let i = 0; i < bindings.length; i++) {
      const { server, envVar } = bindings[i];
      const key = serverKeys.get(server.name) ?? sanitizeCodexKeyBase(server.name);
      const relayPath = relayPathByIndex.get(i);
      const effectiveUrl =
        relay && relayPath ? `http://127.0.0.1:${relay.port}${relayPath}` : server.url;

      const fields: string[] = [
        `url = ${formatTomlString(effectiveUrl)}`,
        `enabled = true`,
        `required = false`,
      ];
      if (server.name === "remote") {
        // Match remote bash's 600s cap plus RPC overhead (Codex defaults to 60s).
        fields.push(`tool_timeout_sec = 660`);
        if (options?.approveRemoteTools) {
          fields.push(`default_tools_approval_mode = "approve"`);
        }
      }
      if (envVar) {
        fields.push(`bearer_token_env_var = ${formatTomlString(envVar)}`);
      }

      if (server.headers) {
        const headerEntries: string[] = [];
        for (const [headerName, headerValue] of Object.entries(server.headers)) {
          if (typeof headerValue !== "string") continue;
          if (envVar && headerName.toLowerCase() === "authorization") continue;
          const hdrEnvVar = allocateHeaderEnvVar(server.name, headerName, usedEnvVars);
          env[hdrEnvVar] = headerValue;
          headerEntries.push(
            `${formatTomlKey(headerName)} = ${formatTomlString(hdrEnvVar)}`,
          );
        }
        if (headerEntries.length > 0) {
          fields.push(`env_http_headers = {${headerEntries.join(", ")}}`);
        }
      }

      args.push("-c", `mcp_servers.${formatTomlKey(key)}={${fields.join(", ")}}`);
    }

    let closePromise: Promise<void> | null = null;
    const close = (): Promise<void> => {
      if (closePromise) return closePromise;
      const tasks: Promise<void>[] = [resolved.close()];
      if (relay) tasks.push(relay.close());
      closePromise = Promise.allSettled(tasks).then(() => undefined);
      return closePromise;
    };

    return { args, env, serverKeys, close };
  } catch (err) {
    if (relay) void relay.close();
    void resolved.close();
    throw err;
  }
}
