import type {
  KernelSessionContext,
  McpActionParams,
  McpServer,
  SessionEmitter,
} from "@baocode/kernel-sdk";
import { CodexRpcError, type CodexClient } from "./client.ts";
import { redactDiagnostics } from "./connection.ts";
import type { CodexMcpConfig } from "./mcp.ts";
import { createMcpNameMap, type McpNameMap } from "./shared_contracts.ts";

export const MCP_STATUS_TIMEOUT_MS = 10_000;

type Fields = Record<string, unknown>;
type Server = {
  key: string;
  environmentId?: string;
  /** Retain the identity of a registration proof through metadata-free notifications. */
  registration?: Readonly<Pick<McpServer, "scope">>;
  info: McpServer;
};

interface PendingOAuthLogin {
  loginId: string;
  environmentId?: string;
}

function record(value: unknown): value is Fields {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

function slotKey(key: string, environmentId?: string): string {
  return environmentId ? `${environmentId}\0${key}` : key;
}

/** Redacts tokens, credentials, and endpoint URLs while keeping diagnostic MCP error summaries. */
export function sanitizeMcpError(raw: string): string {
  const withoutUrls = raw.replace(/https?:\/\/[^\s"'<>]+/gi, "[REDACTED_URL]");
  const redacted = redactDiagnostics(withoutUrls).replace(/\s+/g, " ").trim();
  if (!redacted) return "MCP server error";
  return redacted.length > 240 ? `${redacted.slice(0, 239)}…` : redacted;
}

function statusOf(row: Fields): McpServer["status"] {
  const state = row.runtimeStatus ?? row.status;
  if (state === "disabled") return "disabled";
  if (
    state === "authenticationRequired" ||
    row.failureReason === "reauthenticationRequired" ||
    row.authStatus === "notLoggedIn"
  )
    return "needsAuth";
  if (state === "failed" || state === "cancelled" || row.toolsError) return "failed";
  if (state === "connected" || state === "ready") return "connected";
  // A pre-thread lookup has no runtimeStatus, even after a successful MCP handshake.
  if (!state && record(row.serverInfo) && record(row.tools)) return "connected";
  // Older app-servers provide a tool catalog but no runtimeStatus.
  if (!("runtimeStatus" in row) && !state && record(row.tools)) return "connected";
  return "pending";
}

function loginUrl(value: unknown): string | null {
  if (typeof value !== "string") return null;
  try {
    const url = new URL(value);
    const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
    if (url.username || url.password) return null;
    if (url.protocol === "https:" || (url.protocol === "http:" && local)) return url.href;
  } catch {
    // Do not echo untrusted URLs, which may include authorization codes.
  }
  return null;
}

export type CodexMcpStatusConfig = Pick<CodexMcpConfig, "serverKeys"> &
  Partial<Omit<CodexMcpConfig, "serverKeys">>;

/** The app-server owns MCP connections and OAuth. Never persist CLI config changes. */
export class CodexMcpStatus {
  private readonly nameMap: McpNameMap;
  private readonly names = new Map<string, string>();
  private readonly serverUrls: ReadonlyMap<string, string>;
  private readonly hostBindingId = crypto.randomUUID();
  private readonly logins = new Map<string, PendingOAuthLogin>();
  private servers = new Map<string, Server>();
  private disposed = false;
  private legacy = false;
  private unsupported = false;
  private pending?: { thread: string | null; promise: Promise<McpServer[]> };

  constructor(
    private readonly ctx: KernelSessionContext,
    private readonly client: CodexClient,
    config: CodexMcpStatusConfig,
    private readonly threadId: () => string | null,
    private readonly emit: () => SessionEmitter,
    private readonly overrides: ReadonlyMap<string, boolean> = new Map(),
    explicitNameMap?: McpNameMap,
  ) {
    this.serverUrls = config.serverUrls ?? new Map();
    this.nameMap =
      explicitNameMap ??
      config.nameMap ??
      createMcpNameMap(
        [...config.serverKeys.entries()].map(([displayName, codexKey]) => ({
          displayName,
          codexKey,
        })),
      );
    for (const { displayName, codexKey } of this.nameMap.entries()) {
      this.names.set(codexKey, displayName);
      this.servers.set(slotKey(codexKey), this.decode(codexKey, {}));
    }
    for (const [name, key] of config.serverKeys) {
      if (!this.names.has(key)) this.names.set(key, name);
      if (!this.servers.has(slotKey(key))) {
        this.servers.set(slotKey(key), this.decode(key, {}));
      }
    }
    for (const key of overrides.keys()) {
      if (!this.servers.has(slotKey(key))) {
        this.servers.set(slotKey(key), this.decode(key, {}));
      }
    }
    if (this.servers.size) this.publish();
  }

  private displayNameFor(key: string): string {
    return this.names.get(key) ?? this.nameMap.toDisplayName(key);
  }

  private decode(key: string, row: Fields, preserveNotificationError = false): Server {
    const name = this.displayNameFor(key);
    const status = this.overrides.get(key) === false ? "disabled" : statusOf(row);
    const knownMapped = this.names.has(key) || this.nameMap.toDisplayName(key) !== key;
    const injectedUrl = this.serverUrls.get(key);
    const replaced = injectedUrl !== undefined &&
      (typeof row.environmentId === "string" ||
        ("httpUrl" in row && row.httpUrl !== injectedUrl));
    const previous = this.servers.get(slotKey(key,
      typeof row.environmentId === "string" && row.environmentId ? row.environmentId : undefined));
    const mappedScope = knownMapped && !replaced
      ? this.ctx.sdkServers?.includes(name)
        ? "sdk"
        : "host"
      : "codex";
    const registration = "httpUrl" in row || typeof row.environmentId === "string"
      ? { scope: mappedScope } as const
      : previous?.registration;
    const scope = registration?.scope ?? mappedScope;
    const version = record(row.serverInfo) ? row.serverInfo.version : undefined;
    const envId =
      typeof row.environmentId === "string" && row.environmentId ? row.environmentId : undefined;
    const rawNotifError =
      preserveNotificationError && typeof row.error === "string" && row.error.trim()
        ? sanitizeMcpError(row.error)
        : undefined;

    let error: string | undefined;
    if (status === "failed") {
      error =
        rawNotifError ??
        (row.toolsError ? "MCP tool discovery failed" : "MCP server failed to start");
    } else if (status === "needsAuth" && rawNotifError) {
      error = rawNotifError;
    }

    // Do not forward endpoint URLs, tool schemas or unredacted raw errors.
    return {
      key,
      ...(envId ? { environmentId: envId } : {}),
      ...(registration ? { registration } : {}),
      info: {
        name,
        scope,
        status,
        ...(typeof version === "string" ? { version } : {}),
        ...(record(row.tools) ? { tools: Object.keys(row.tools).sort() } : {}),
        ...(error ? { error } : {}),
      },
    };
  }

  /** Finds a tracked server entry by display name, sanitized Codex key, or alias, scoped by environment when given. */
  findServer(nameOrKey: string, environmentId?: string): Server | undefined {
    const mappedKey = this.nameMap.toCodexKey(nameOrKey);
    const candidates = [...this.servers.values()].filter(
      (s) =>
        s.info.name === nameOrKey ||
        s.key === nameOrKey ||
        (mappedKey !== undefined && s.key === mappedKey),
    );
    if (!candidates.length) return undefined;
    if (environmentId !== undefined) {
      return candidates.find((s) => s.environmentId === environmentId);
    }
    return candidates.find((s) => !s.environmentId) ?? candidates[0];
  }

  localKey(name: string): string | undefined {
    const server = this.findServer(name);
    // A remote bridge or another environment must not become a local config key.
    if (
      !server ||
      server.environmentId ||
      server.info.scope !== "codex" ||
      !/^[a-zA-Z0-9_-]+$/.test(server.key)
    )
      return;
    return server.key;
  }

  private snapshot(): McpServer[] {
    return [...this.servers.values()].map(({ info }) => info);
  }

  private publish(): void {
    if (!this.disposed) this.emit().state({ mcpServers: this.snapshot() });
  }

  /** Safe to run in the background. Failed or partial reads preserve the last snapshot. */
  async refresh(): Promise<McpServer[]> {
    if (this.disposed || this.unsupported || this.client.isClosed) return this.snapshot();
    const thread = this.threadId();
    if (this.pending?.thread === thread) return this.pending.promise;
    const promise = this.list(thread);
    this.pending = { thread, promise };
    try {
      return await promise;
    } finally {
      if (this.pending?.promise === promise) this.pending = undefined;
    }
  }

  /** Refreshes server state and returns the targeted server matching alias + optional environmentId. */
  async refreshTarget(nameOrKey: string, environmentId?: string): Promise<McpServer | undefined> {
    await this.refresh();
    return this.findServer(nameOrKey, environmentId)?.info;
  }

  private async list(thread: string | null): Promise<McpServer[]> {
    const before = new Map(this.servers);
    const next = new Map<string, Server>();
    const deadline = Date.now() + MCP_STATUS_TIMEOUT_MS;
    const cursors = new Set<string>();
    let cursor: string | undefined;
    while (!this.disposed && thread === this.threadId() && cursors.size < 50) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) break;
      let page: Fields;
      try {
        page = await this.client.request<Fields>(
          "mcpServerStatus/list",
          {
            limit: 100,
            ...(cursor ? { cursor } : {}),
            ...(thread && !this.legacy ? { threadId: thread } : {}),
          },
          remaining,
        );
      } catch (err) {
        if (err instanceof CodexRpcError) {
          if (err.code === -32601) this.unsupported = true;
          if (err.code === -32602 && thread && !cursor && !this.legacy) {
            this.legacy = true;
            continue;
          }
        }
        break;
      }
      if (this.disposed || thread !== this.threadId() || !Array.isArray(page?.data)) break;
      for (const row of page.data) {
        if (record(row) && typeof row.name === "string" && row.name) {
          const decoded = this.decode(row.name, row, false);
          next.set(slotKey(decoded.key, decoded.environmentId), decoded);
        }
      }
      if (!page.nextCursor) {
        const listedKeys = new Set([...next.values()].map((s) => s.key));
        // A startup notification received during pagination is newer than the list.
        for (const [slot, current] of this.servers) {
          const listed = next.get(slot);
          if (current !== before.get(slot)) {
            const matchedListed =
              listed ??
              (!current.environmentId
                ? [...next.values()].find((s) => s.key === current.key)
                : undefined);
            const targetSlot = matchedListed
              ? slotKey(matchedListed.key, matchedListed.environmentId)
              : slot;
            const mergedVersion = matchedListed?.info.version ?? current.info.version;
            const mergedTools = matchedListed?.info.tools ?? current.info.tools;
            const registration = current.registration !== before.get(slot)?.registration
              ? current.registration
              : matchedListed?.registration ?? current.registration;
            const mergedInfo: McpServer = {
              ...current.info,
              scope: registration?.scope ?? matchedListed?.info.scope ?? current.info.scope,
              ...(mergedVersion !== undefined ? { version: mergedVersion } : {}),
              ...(mergedTools !== undefined ? { tools: mergedTools } : {}),
            };
            next.set(targetSlot, {
              ...current,
              registration,
              ...(matchedListed?.environmentId ?? current.environmentId
                ? { environmentId: matchedListed?.environmentId ?? current.environmentId }
                : {}),
              info: mergedInfo,
            });
          } else if (
            (this.names.has(current.key) || this.overrides.has(current.key)) &&
            !listed &&
            !listedKeys.has(current.key)
          ) {
            next.set(slot, this.decode(current.key, {}));
          }
        }
        this.servers = next;
        this.publish();
        break;
      }
      if (typeof page.nextCursor !== "string" || cursors.has(page.nextCursor)) break;
      cursor = page.nextCursor;
      cursors.add(cursor);
    }
    return this.snapshot();
  }

  async action(params: McpActionParams & { environmentId?: string; hostBindingId?: string }) {
    if (params.hostBindingId && (params.action !== "reconnect" || this.disposed ||
        this.client.isClosed || params.hostBindingId !== this.hostBindingId))
      return { bindingChanged: true };
    if (this.disposed || this.client.isClosed) return { ok: false };
    if (params.action === "refresh") {
      const servers = await this.refresh();
      if (params.name) {
        const target = this.findServer(params.name, params.environmentId)?.info;
        return { servers, ...(target ? { server: target } : {}) };
      }
      return { servers };
    }
    // Only the session owner can relaunch with a temporary CLI override.
    if (params.action === "setEnabled") return { ok: false, servers: this.snapshot() };
    let server = params.name ? this.findServer(params.name, params.environmentId) : undefined;
    if (!server) return params.hostBindingId ? { bindingChanged: true } : { ok: false };
    const threadId = this.threadId();
    const staleHostBinding = () => params.hostBindingId !== undefined &&
      (this.disposed || this.client.isClosed || threadId !== this.threadId());
    if (params.hostBindingId && !this.serverUrls.has(server.key))
      return { bindingChanged: true };
    if ((params.action === "authenticate" || params.hostBindingId) && this.serverUrls.has(server.key)) {
      // Ask the app-server to choose the same registration as a name-only action.
      // A display name or scope does not identify an environment's registration.
      try {
        const page = await this.client.request<Fields>(
          "mcpServerStatus/list",
          {
            serverName: server.key,
            ...(threadId ? { threadId } : {}),
            ...(params.environmentId ? { environmentId: params.environmentId } : {}),
          },
          MCP_STATUS_TIMEOUT_MS,
        );
        if (staleHostBinding()) return { bindingChanged: true };
        if (this.disposed || threadId !== this.threadId() ||
          !Array.isArray(page.data) || page.data.length !== 1 || page.nextCursor)
          return { ok: false };
        const row: unknown = page.data[0];
        if (
          !record(row) || row.name !== server.key ||
          !("environmentId" in row) || !("httpUrl" in row)
        ) return { ok: false };
        server = this.decode(server.key, row);
        const slot = slotKey(server.key, server.environmentId);
        const current = this.servers.get(slot);
        this.servers.set(slot, current
          ? { ...current, registration: server.registration, info: { ...current.info, scope: server.info.scope } }
          : server);
        this.publish();
        if (row.environmentId === null && row.httpUrl === this.serverUrls.get(server.key)) {
          if (!params.hostBindingId) {
            return { hostServer: server.info.name, hostBindingId: this.hostBindingId };
          }
        } else if (params.hostBindingId) {
          return { bindingChanged: true };
        }
      } catch {
        return staleHostBinding() ? { bindingChanged: true } : { ok: false };
      }
    }
    const { key, environmentId } = server;
    try {
      if (params.action === "reconnect") {
        // Codex exposes only a global reload (`config/mcpServer/reload` with `params: undefined`).
        // Honestly report global reload scope, then refresh targeted alias/environment state.
        await this.client.request("config/mcpServer/reload", undefined, MCP_STATUS_TIMEOUT_MS);
        if (this.disposed || threadId !== this.threadId()) return { bindingChanged: true };
        if (this.pending) await this.pending.promise;
        if (this.disposed || threadId !== this.threadId()) return { bindingChanged: true };
        const servers = await this.refresh();
        if (this.disposed || threadId !== this.threadId()) return { bindingChanged: true };
        const refreshedTarget = this.findServer(server.info.name, environmentId)?.info;
        return {
          ok: true,
          scope: "all" as const,
          reloadedAll: true,
          servers,
          ...(refreshedTarget ? { server: refreshedTarget } : {}),
        };
      }
      if (params.action === "authenticate") {
        const login = (reqParams: Fields) =>
          this.client.request("mcpServer/oauth/login", reqParams, MCP_STATUS_TIMEOUT_MS);
        const result = await login({
          name: key,
          ...(threadId && !this.legacy ? { threadId } : {}),
          ...(environmentId ? { environmentId } : {}),
        }).catch((error) => {
          if (
            threadId &&
            !this.legacy &&
            !environmentId &&
            !this.disposed &&
            error instanceof CodexRpcError &&
            error.code === -32602
          ) {
            return login({ name: key });
          }
          throw error;
        });
        const url = loginUrl(result.authorizationUrl);
        if (url && !this.disposed && this.threadId() === threadId) {
          this.logins.set(key, {
            loginId: typeof result.loginId === "string" ? result.loginId : "",
            ...(environmentId ? { environmentId } : {}),
          });
          return { url };
        }
      }
    } catch {
      if (staleHostBinding()) return { bindingChanged: true };
      // Failure details can include endpoint tokens. Return only the outcome.
    }
    return { ok: false };
  }

  notification(method: string, params: Fields): boolean {
    const login = method === "mcpServer/oauthLogin/completed";
    if (!login && method !== "mcpServer/startupStatus/updated") return false;
    const key = params.name;
    if (
      this.disposed ||
      typeof key !== "string" ||
      !key ||
      (params.threadId && params.threadId !== this.threadId())
    )
      return true;

    let envId =
      typeof params.environmentId === "string" && params.environmentId
        ? params.environmentId
        : undefined;

    if (login) {
      const pendingLogin = this.logins.get(key);
      if (params.loginId && pendingLogin && params.loginId !== pendingLogin.loginId) return true;
      if (params.loginId && !pendingLogin) return true;
      if (!envId && pendingLogin?.environmentId) envId = pendingLogin.environmentId;
      this.logins.delete(key);
      if (params.success === true) {
        if (this.pending) void this.pending.promise.then(() => this.refresh());
        else void this.refresh();
        return true;
      }
    }

    // Resolve the exact slot (environment-aware), upgrading an unscoped placeholder if needed.
    let targetSlot = slotKey(key, envId);
    let previous = this.servers.get(targetSlot);
    if (!previous && envId) {
      const unscoped = this.servers.get(slotKey(key));
      if (unscoped) {
        this.servers.delete(slotKey(key));
        previous = unscoped;
      }
    } else if (!previous && !envId) {
      const matches = [...this.servers.entries()].filter(([, s]) => s.key === key);
      if (matches.length === 1) {
        targetSlot = matches[0]![0];
        previous = matches[0]![1];
        envId = previous.environmentId;
      }
    }

    const decodeInput: Fields = login
      ? {
          authStatus: "notLoggedIn",
          ...(envId ? { environmentId: envId } : {}),
          ...(typeof params.error === "string" ? { error: params.error } : {}),
        }
      : {
          ...params,
          ...(envId ? { environmentId: envId } : {}),
        };

    const server = this.decode(key, decodeInput, true);
    if (previous) {
      server.environmentId ??= previous.environmentId;
      server.info.tools = previous.info.tools;
      server.info.version = previous.info.version;
    }
    this.servers.set(slotKey(key, server.environmentId), server);
    this.publish();
    if (server.info.status === "connected" && previous?.info.status !== "connected") {
      void this.refresh();
    }
    return true;
  }

  dispose(): void {
    this.disposed = true;
    this.logins.clear();
    this.servers.clear();
  }
}
