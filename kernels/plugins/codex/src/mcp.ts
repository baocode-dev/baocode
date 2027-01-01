import { timingSafeEqual } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import {
  buildMcpEnvBindings,
  resolveSessionMcpServers,
  type KernelSessionContext,
} from "@baocode/kernel-sdk";
import { resolveEffectiveCodexHome } from "./connection.ts";
import {
  createMcpNameMap,
  sanitizeCodexMcpKey,
  type McpNameMap,
} from "./shared_contracts.ts";

/** Strict Codex MCP server key pattern: ASCII alphanumerics and underscores only (no hyphens). */
const VALID_CODEX_MCP_KEY = /^[A-Za-z0-9_]+$/;
/** TOML bare keys allow hyphens (used for HTTP header map keys). */
const VALID_TOML_BARE_KEY = /^[A-Za-z0-9_-]+$/;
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
  timeoutMs: number;
}

export interface CodexMcpRelayTimeouts {
  /** Max time to read incoming loopback request body (ms). */
  requestBodyTimeoutMs?: number;
  /** Default upstream headers/response timeout for standard MCP servers (ms). */
  headersTimeoutMs?: number;
  /** Upstream headers/response timeout for the `remote` MCP server (ms). */
  remoteHeadersTimeoutMs?: number;
  /** Max silence between chunks while streaming an upstream response body (ms). */
  streamIdleTimeoutMs?: number;
}

export const DEFAULT_CODEX_MCP_RELAY_TIMEOUTS: Required<CodexMcpRelayTimeouts> = Object.freeze({
  requestBodyTimeoutMs: 30_000,
  headersTimeoutMs: 5 * 60_000,
  remoteHeadersTimeoutMs: 11 * 60_000,
  streamIdleTimeoutMs: 120_000,
});

let activeRelayTimeouts: Required<CodexMcpRelayTimeouts> = {
  ...DEFAULT_CODEX_MCP_RELAY_TIMEOUTS,
};

/** Test hook to override token-hiding MCP relay timeouts without sleeping. */
export function setCodexMcpRelayTimeoutsForTest(overrides?: CodexMcpRelayTimeouts): void {
  activeRelayTimeouts = overrides
    ? { ...DEFAULT_CODEX_MCP_RELAY_TIMEOUTS, ...overrides }
    : { ...DEFAULT_CODEX_MCP_RELAY_TIMEOUTS };
}

export interface CodexMcpConfig {
  /** `-c mcp_servers.<key>={...}` arguments to pass after `app-server --stdio`. */
  args: string[];
  /** Environment variables holding bearer tokens and extra HTTP header values. */
  env: Record<string, string>;
  /** Mapping from original BaoCode MCP server name to the sanitized Codex key. */
  serverKeys: Map<string, string>;
  /** Internal injected Codex key to final endpoint URL; may contain secrets. Never publish or log. */
  serverUrls: Map<string, string>;
  /** Bidirectional map for display-layer reverse lookup from sanitized Codex keys to original names. */
  nameMap: McpNameMap;
  /** Idempotently stops any local SDK endpoints and loopback token-hiding relay. */
  close(): Promise<void>;
}

/** Formats a string as a TOML basic string literal. */
export function formatTomlString(value: string): string {
  return JSON.stringify(value).replace(/\u007f/g, "\\u007f");
}

/** Formats a TOML key, quoting whenever it is not a bare key. */
export function formatTomlKey(key: string): string {
  return VALID_TOML_BARE_KEY.test(key) ? key : formatTomlString(key);
}

/**
 * Assigns collision-free Codex MCP server keys normalized strictly to
 * `^[A-Za-z0-9_]+$` (converting `-`, `.`, `:`, etc. to `_`). Exact valid names
 * are reserved first so sanitized names cannot steal them.
 */
export function assignCodexServerKeys(names: readonly string[]): Map<string, string> {
  const assigned = new Map<string, string>();
  const used = new Set<string>();

  for (const name of names) {
    if (!assigned.has(name) && VALID_CODEX_MCP_KEY.test(name)) {
      assigned.set(name, name);
      used.add(name);
    }
  }

  for (const name of names) {
    if (assigned.has(name)) continue;
    const base = sanitizeCodexMcpKey(name);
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

class RelayTimeoutError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "RelayTimeoutError";
  }
}

async function readRequestBodyWithTimeout(
  req: Request,
  timeoutMs: number,
): Promise<ArrayBuffer> {
  if (timeoutMs <= 0) return req.arrayBuffer();
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      req.arrayBuffer(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => {
          reject(new RelayTimeoutError("MCP relay request body timed out"));
        }, timeoutMs);
        timer.unref?.();
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

function watchRelayStream(
  body: ReadableStream<Uint8Array>,
  controller: AbortController,
  idleTimeoutMs: number,
  onDone: () => void,
): ReadableStream<Uint8Array> {
  if (idleTimeoutMs <= 0) {
    // Wrap only to detach the client-abort listener when the body drains or cancels.
    const reader = body.getReader();
    return new ReadableStream<Uint8Array>({
      async pull(streamController) {
        try {
          const result = await reader.read();
          if (result.done) {
            onDone();
            streamController.close();
          } else {
            streamController.enqueue(result.value);
          }
        } catch (err) {
          onDone();
          streamController.error(err);
        }
      },
      cancel(reason) {
        onDone();
        controller.abort();
        return reader.cancel(reason).catch(() => {});
      },
    });
  }
  const reader = body.getReader();
  let idleTimer: ReturnType<typeof setTimeout> | undefined;
  const clearIdle = (): void => {
    if (idleTimer !== undefined) {
      clearTimeout(idleTimer);
      idleTimer = undefined;
    }
  };
  return new ReadableStream<Uint8Array>({
    async pull(streamController) {
      let timedOut = false;
      const readPromise = reader.read();
      // Swallow late rejection if timeout wins the race.
      readPromise.catch(() => {});
      try {
        const result = await Promise.race([
          readPromise,
          new Promise<never>((_, reject) => {
            idleTimer = setTimeout(() => {
              timedOut = true;
              reject(new RelayTimeoutError("MCP relay upstream stream timed out"));
              void reader.cancel().catch(() => {});
              controller.abort();
            }, idleTimeoutMs);
            idleTimer.unref?.();
          }),
        ]);
        clearIdle();
        if (result.done) {
          onDone();
          streamController.close();
        } else {
          streamController.enqueue(result.value);
        }
      } catch (err) {
        clearIdle();
        onDone();
        if (timedOut || controller.signal.aborted) {
          try {
            streamController.close();
          } catch {
            // Ignore already-closed stream.
          }
        } else {
          streamController.error(err);
        }
      }
    },
    cancel(reason) {
      clearIdle();
      onDone();
      controller.abort();
      return reader.cancel(reason).catch(() => {});
    },
  });
}

function startTokenHidingRelay(
  routes: Map<string, RelayRoute>,
  timeouts: Required<CodexMcpRelayTimeouts>,
): {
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

      const controller = new AbortController();
      const onClientAbort = (): void => controller.abort();
      if (req.signal.aborted) {
        controller.abort();
      } else {
        req.signal.addEventListener("abort", onClientAbort, { once: true });
      }
      let headersTimedOut = false;
      let headersTimer: ReturnType<typeof setTimeout> | undefined;

      try {
        const hasBody = req.method !== "GET" && req.method !== "HEAD";
        const bodyBytes = hasBody
          ? await readRequestBodyWithTimeout(req, timeouts.requestBodyTimeoutMs)
          : undefined;
        if (route.timeoutMs > 0) {
          headersTimer = setTimeout(() => {
            headersTimedOut = true;
            controller.abort();
          }, route.timeoutMs);
          headersTimer.unref?.();
        }
        const upstream = await fetch(route.targetUrl, {
          method: req.method,
          headers,
          body: bodyBytes && bodyBytes.byteLength > 0 ? bodyBytes : undefined,
          signal: controller.signal,
        });
        if (headersTimer !== undefined) {
          clearTimeout(headersTimer);
          headersTimer = undefined;
        }
        const responseHeaders = new Headers();
        for (const name of FORWARDED_RESPONSE_HEADERS) {
          const value = upstream.headers.get(name);
          if (value !== null) responseHeaders.set(name, value);
        }
        const detachAbort = (): void => {
          req.signal.removeEventListener("abort", onClientAbort);
        };
        const wrappedBody = upstream.body
          ? watchRelayStream(
              upstream.body,
              controller,
              timeouts.streamIdleTimeoutMs,
              detachAbort,
            )
          : (detachAbort(), null);
        return new Response(wrappedBody, {
          status: upstream.status,
          headers: responseHeaders,
        });
      } catch (err) {
        if (headersTimer !== undefined) clearTimeout(headersTimer);
        req.signal.removeEventListener("abort", onClientAbort);
        const timedOut = headersTimedOut || err instanceof RelayTimeoutError;
        // Omit raw fetch error / route.targetUrl so embedded path tokens never leak into logs.
        return Response.json(
          {
            jsonrpc: "2.0",
            id: null,
            error: {
              code: -32603,
              message: timedOut
                ? "MCP relay error: upstream request timed out"
                : "MCP relay error: upstream request failed",
            },
          },
          { status: timedOut ? 504 : 502 },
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

export interface ExistingCodexMcpServers {
  /** Union of raw TOML keys and sanitized `[A-Za-z0-9_]` keys for collision checks. */
  keys: Set<string>;
  rawKeys: Set<string>;
  sanitizedKeys: Set<string>;
  configPath: string | null;
}

/**
 * Reads `CODEX_HOME/config.toml` `mcp_servers` keys and registers both the raw
 * key and its sanitized `[A-Za-z0-9_]` key so `a-b` / `a_b` / native config
 * entries never collide or silently drop host bridges.
 */
export function readExistingCodexMcpServers(
  codexHome: string | undefined,
  log?: (level: "debug" | "info" | "warn" | "error", msg: string) => void,
): ExistingCodexMcpServers {
  const keys = new Set<string>();
  const rawKeys = new Set<string>();
  const sanitizedKeys = new Set<string>();
  if (!codexHome) return { keys, rawKeys, sanitizedKeys, configPath: null };
  const configPath = path.join(codexHome, "config.toml");
  if (!existsSync(configPath)) return { keys, rawKeys, sanitizedKeys, configPath };
  let raw: string;
  try {
    raw = readFileSync(configPath, "utf8");
  } catch {
    return { keys, rawKeys, sanitizedKeys, configPath };
  }
  try {
    const parsed = Bun.TOML.parse(raw) as unknown;
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      const servers = (parsed as Record<string, unknown>).mcp_servers;
      if (servers && typeof servers === "object" && !Array.isArray(servers)) {
        for (const key of Object.keys(servers)) {
          const sanitized = sanitizeCodexMcpKey(key);
          rawKeys.add(key);
          sanitizedKeys.add(sanitized);
          keys.add(key);
          keys.add(sanitized);
        }
      }
    }
  } catch (err) {
    log?.(
      "debug",
      `Failed to parse ${configPath} for MCP collision check: ${err instanceof Error ? err.message : String(err)}`,
    );
  }
  return { keys, rawKeys, sanitizedKeys, configPath };
}

function buildNameMap(serverKeys: ReadonlyMap<string, string>): McpNameMap {
  return createMcpNameMap(
    [...serverKeys.entries()].map(([displayName, codexKey]) => ({
      displayName,
      codexKey,
    })),
  );
}

/**
 * Resolves `ctx.mcpServers` and `ctx.sdkServers` into Codex CLI `-c` inline
 * table overrides and companion environment variables.
 *
 * - Skips any non-bridge server whose raw or sanitized key already exists under
 *   `mcp_servers` in the effective `CODEX_HOME/config.toml` so Codex CLI never
 *   merges a bridged HTTP `url` onto a native stdio `command` entry.
 * - Preserves host bridges (`remote` and `sdkServers`) under a collision-free
 *   `*_baocode` fallback key whenever `config.toml` already claims that name.
 * - Keeps bearer tokens and other HTTP header values strictly in environment
 *   variables (`bearer_token_env_var` and `env_http_headers`), never in argv.
 * - When a loopback server URL embeds its bearer token in the path (such as
 *   BaoCode's `/mcp/<token>/<name>` endpoints), exposes a token-free loopback
 *   relay path so the bearer token is also absent from CLI argv.
 */
export interface PrepareCodexMcpOptions {
  /** Effective `CODEX_HOME` directory used to detect existing `config.toml` MCP servers. */
  codexHome?: string;
  /**
   * When true (remote workspaces with builtin tools disabled), injects
   * `default_tools_approval_mode = "approve"` on the host `remote` MCP server
   * so Codex delegates authorization to BaoCode's RemoteMcpServer instead of
   * rejecting tool calls under `never` / read-only approval policies.
   */
  approveRemoteTools?: boolean;
  /** Optional timeout overrides for the loopback token-hiding MCP relay. */
  relayTimeouts?: CodexMcpRelayTimeouts;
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
      serverUrls: new Map(),
      nameMap: createMcpNameMap([]),
      close: resolved.close,
    };
  }

  let relay: { port: number; close(): Promise<void> } | null = null;
  try {
    const serverKeys = assignCodexServerKeys(resolved.servers.map((s) => s.name));
    const codexHome =
      options?.codexHome ??
      (ctx.host && (ctx.host.pluginDataDir || ctx.host.env)
        ? resolveEffectiveCodexHome(ctx.host)
        : undefined);
    const existing = readExistingCodexMcpServers(codexHome, ctx.host?.log);
    const sdkNames = new Set(ctx.sdkServers ?? []);
    const usedKeys = new Set<string>([...existing.keys, ...serverKeys.values()]);
    const servers = existing.keys.size
      ? resolved.servers.filter((server) => {
          const key = serverKeys.get(server.name) ?? sanitizeCodexMcpKey(server.name);
          const sanitizedRaw = sanitizeCodexMcpKey(server.name);
          const collides =
            existing.keys.has(key) ||
            existing.keys.has(server.name) ||
            existing.keys.has(sanitizedRaw);
          if (!collides) return true;
          if (server.name === "remote" || sdkNames.has(server.name)) {
            const base = sanitizeCodexMcpKey(server.name);
            let fallback = `${base}_baocode`;
            let suffix = 2;
            while (usedKeys.has(fallback)) {
              fallback = `${base}_baocode_${suffix++}`;
            }
            usedKeys.add(fallback);
            serverKeys.set(server.name, fallback);
            ctx.host?.log?.(
              "warn",
              `MCP server "${server.name}" collides with ${existing.configPath}; keeping BaoCode bridge under key "${fallback}"`,
            );
            return true;
          }
          serverKeys.delete(server.name);
          ctx.host?.log?.(
            "warn",
            `Skipping MCP server "${server.name}" (key "${key}"): already configured in ${existing.configPath}`,
          );
          return false;
        })
      : resolved.servers;

    const nameMap = buildNameMap(serverKeys);
    const serverUrls = new Map<string, string>();

    if (servers.length === 0) {
      return {
        args: [],
        env: {},
        serverKeys,
        serverUrls,
        nameMap,
        close: resolved.close,
      };
    }

    const { bindings, env } = buildMcpEnvBindings(servers);
    const usedEnvVars = new Set(Object.keys(env));

    const relayTimeouts: Required<CodexMcpRelayTimeouts> = options?.relayTimeouts
      ? { ...activeRelayTimeouts, ...options.relayTimeouts }
      : activeRelayTimeouts;
    const relayRoutes = new Map<string, RelayRoute>();
    const relayPathByIndex = new Map<number, string>();
    for (let i = 0; i < bindings.length; i++) {
      const { server, token } = bindings[i]!;
      if (!token) continue;
      if (!isLoopbackUrl(server.url) || !urlEmbedsSecret(server.url, token)) continue;
      // Use the sanitized `[A-Za-z0-9_]+` key so clients normalizing percent-encoded
      // RFC 3986 pchars (e.g. `%3A` -> `:`) cannot cause 404 mismatches.
      const key = serverKeys.get(server.name) ?? sanitizeCodexMcpKey(server.name);
      const relayPath = `/mcp/${i}/${key}`;
      relayRoutes.set(relayPath, {
        targetUrl: server.url,
        headers: { ...(server.headers ?? {}) },
        expectedAuth: `Bearer ${token}`,
        timeoutMs:
          server.name === "remote"
            ? relayTimeouts.remoteHeadersTimeoutMs
            : relayTimeouts.headersTimeoutMs,
      });
      relayPathByIndex.set(i, relayPath);
    }

    if (relayRoutes.size > 0) {
      relay = startTokenHidingRelay(relayRoutes, relayTimeouts);
    }

    const args: string[] = [];
    for (let i = 0; i < bindings.length; i++) {
      const { server, envVar } = bindings[i]!;
      const key = serverKeys.get(server.name) ?? sanitizeCodexMcpKey(server.name);
      const relayPath = relayPathByIndex.get(i);
      const effectiveUrl =
        relay && relayPath ? `http://127.0.0.1:${relay.port}${relayPath}` : server.url;
      serverUrls.set(key, effectiveUrl);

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

    return { args, env, serverKeys, serverUrls, nameMap, close };
  } catch (err) {
    if (relay) void relay.close();
    void resolved.close();
    throw err;
  }
}
