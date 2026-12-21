import type {
  KernelSessionContext,
  McpActionParams,
  McpServer,
  SessionEmitter,
} from "@baocode/kernel-sdk";
import { CodexRpcError, type CodexClient } from "./client.ts";
import type { CodexMcpConfig } from "./mcp.ts";

const QUERY_TIMEOUT_MS = 3_000;
type Fields = Record<string, unknown>;
type Server = { key: string; environmentId?: string; info: McpServer };

function record(value: unknown): value is Fields {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

function statusOf(row: Fields): McpServer["status"] {
  const state = row.runtimeStatus ?? row.status;
  if (state === "disabled") return "disabled";
  if (state === "authenticationRequired" || row.failureReason === "reauthenticationRequired" ||
      row.authStatus === "notLoggedIn") return "needsAuth";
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

/** The app-server owns MCP connections and OAuth. Never persist CLI config changes. */
export class CodexMcpStatus {
  private readonly names = new Map<string, string>();
  private readonly logins = new Map<string, string>();
  private servers = new Map<string, Server>();
  private disposed = false;
  private legacy = false;
  private unsupported = false;
  private pending?: { thread: string | null; promise: Promise<McpServer[]> };

  constructor(
    private readonly ctx: KernelSessionContext,
    private readonly client: CodexClient,
    config: CodexMcpConfig,
    private readonly threadId: () => string | null,
    private readonly emit: () => SessionEmitter,
    private readonly overrides: ReadonlyMap<string, boolean> = new Map(),
  ) {
    for (const [name, key] of config.serverKeys) {
      this.names.set(key, name);
      this.servers.set(key, this.decode(key, {}));
    }
    for (const key of overrides.keys()) {
      if (!this.servers.has(key)) this.servers.set(key, this.decode(key, {}));
    }
    if (this.servers.size) this.publish();
  }

  private decode(key: string, row: Fields): Server {
    const name = this.names.get(key) ?? key;
    const status = this.overrides.get(key) === false ? "disabled" : statusOf(row);
    const scope = this.names.has(key)
      ? this.ctx.sdkServers?.includes(name) ? "sdk" : "host"
      : "codex";
    const version = record(row.serverInfo) ? row.serverInfo.version : undefined;
    // Do not forward endpoint URLs, tool schemas, raw errors or other metadata.
    return {
      key,
      ...(typeof row.environmentId === "string" ? { environmentId: row.environmentId } : {}),
      info: {
        name, scope, status,
        ...(typeof version === "string" ? { version } : {}),
        ...(record(row.tools) ? { tools: Object.keys(row.tools).sort() } : {}),
        ...(status === "failed" ? { error: row.toolsError
          ? "MCP tool discovery failed" : "MCP server failed to start" } : {}),
      },
    };
  }

  localKey(name: string): string | undefined {
    const server = [...this.servers.values()].find((s) => s.info.name === name);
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

  private async list(thread: string | null): Promise<McpServer[]> {
    const before = new Map(this.servers);
    const next = new Map<string, Server>();
    const deadline = Date.now() + QUERY_TIMEOUT_MS;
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
          next.set(row.name, this.decode(row.name, row));
        }
      }
      if (!page.nextCursor) {
        // A startup notification received during pagination is newer than the list.
        for (const [key, current] of this.servers) {
          const listed = next.get(key);
          if (current !== before.get(key)) {
            next.set(key, {
              ...current,
              info: {
                ...current.info,
                version: listed?.info.version ?? current.info.version,
                tools: listed?.info.tools ?? current.info.tools,
              },
            });
          } else if ((this.names.has(key) || this.overrides.has(key)) && !listed) {
            next.set(key, this.decode(key, {}));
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

  async action(params: McpActionParams) {
    if (this.disposed || this.client.isClosed) return { ok: false };
    if (params.action === "refresh") return { servers: await this.refresh() };
    // Only the session owner can relaunch with a temporary CLI override.
    if (params.action === "setEnabled") return { ok: false, servers: this.snapshot() };
    const server = [...this.servers.values()].find(({ info }) => info.name === params.name);
    if (!server) return { ok: false };
    const { key, environmentId } = server;
    const threadId = this.threadId();
    try {
      if (params.action === "reconnect") {
        // Codex exposes one reload for all MCP registrations, with no params.
        await this.client.request("config/mcpServer/reload", undefined, QUERY_TIMEOUT_MS);
        if (this.pending) await this.pending.promise;
        return { servers: await this.refresh() };
      }
      if (params.action === "authenticate") {
        const login = (params: Fields) =>
          this.client.request("mcpServer/oauth/login", params, QUERY_TIMEOUT_MS);
        const result = await login({
          name: key,
          ...(threadId && !this.legacy ? { threadId } : {}),
          ...(environmentId ? { environmentId } : {}),
        }).catch((error) => {
          if (threadId && !this.legacy && !environmentId && !this.disposed &&
              error instanceof CodexRpcError && error.code === -32602) {
            return login({ name: key });
          }
          throw error;
        });
        const url = loginUrl(result.authorizationUrl);
        if (url && !this.disposed && this.threadId() === threadId) {
          this.logins.set(key, typeof result.loginId === "string" ? result.loginId : "");
          return { url };
        }
      }
    } catch {
      // Failure details can include endpoint tokens. Return only the outcome.
    }
    return { ok: false };
  }

  notification(method: string, params: Fields): boolean {
    const login = method === "mcpServer/oauthLogin/completed";
    if (!login && method !== "mcpServer/startupStatus/updated") return false;
    const key = params.name;
    if (this.disposed || typeof key !== "string" || !key ||
        (params.threadId && params.threadId !== this.threadId())) return true;
    if (login) {
      if (params.loginId && params.loginId !== this.logins.get(key)) return true;
      this.logins.delete(key);
      if (params.success === true) {
        if (this.pending) void this.pending.promise.then(() => this.refresh());
        else void this.refresh();
        return true;
      }
    }
    const server = this.decode(key, login ? { authStatus: "notLoggedIn" } : params);
    const previous = this.servers.get(key);
    if (previous) {
      server.environmentId ??= previous.environmentId;
      server.info.tools = previous.info.tools;
      server.info.version = previous.info.version;
    }
    this.servers.set(key, server);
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
