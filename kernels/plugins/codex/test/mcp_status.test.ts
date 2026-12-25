import { describe, expect, test } from "bun:test";
import { createSessionEmitter, type KernelSessionContext, type McpServer } from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "../src/client.ts";
import { CodexMcpStatus } from "../src/mcp_status.ts";

type Request = { method: string; params?: Record<string, unknown>; timeoutMs: number };

function harness(
  respond: (request: Request) => unknown,
  names: [string, string][] = [],
) {
  let thread: string | null = "main";
  const calls: Request[] = [];
  const updates: McpServer[][] = [];
  const emit = createSessionEmitter(() => {}, ({ mcpServers }) => {
    if (mcpServers) updates.push(mcpServers);
  });
  const client = {
    async request(method: string, params: Request["params"], timeoutMs: number) {
      const call = { method, params, timeoutMs };
      calls.push(call);
      return respond(call);
    },
  } as unknown as CodexClient;
  const status = new CodexMcpStatus(
    { sdkServers: ["sdk:name"] } as KernelSessionContext,
    client,
    { serverKeys: new Map(names), env: {}, args: [], async close() {} },
    () => thread, () => emit,
  );
  return { calls, updates, status, setThread(id: string | null) { thread = id; } };
}

describe("Codex MCP status", () => {
  test("paginates with one deadline, maps bridge aliases and strips sensitive server metadata", async () => {
    const { calls, updates, status } = harness(({ params }) =>
      params?.cursor ? {
        data: [
          { name: "native", runtimeStatus: "authenticationRequired" },
          { name: "off", runtimeStatus: "disabled" },
          { name: "broken", toolsError: "secret endpoint" },
          { name: "startup", runtimeStatus: "notStarted" },
          { name: "old", tools: {}, authStatus: "unsupported" },
          { name: "unknown", tools: {}, runtimeStatus: null },
        ],
      } : {
        data: [
          {
            name: "sdk_name_2", serverInfo: { version: "1.2" }, runtimeStatus: "connected",
            tools: { write: { description: "secret" }, get: {} }, httpUrl: "http://localhost/secret",
          },
          { name: "sdk_name", authStatus: "notLoggedIn" },
        ],
        nextCursor: "page2",
      }, [["sdk:name", "sdk_name_2"], ["sdk_name", "sdk_name"]]);
    expect(updates[0]).toEqual([
      { name: "sdk:name", scope: "sdk", status: "pending" },
      { name: "sdk_name", scope: "host", status: "pending" },
    ]);
    const [all, same] = await Promise.all([status.refresh(), status.refresh()]);
    expect(calls.map((c) => c.method)).toEqual(["mcpServerStatus/list", "mcpServerStatus/list"]);
    expect(calls[0].params).toEqual({ limit: 100, threadId: "main" });
    expect(calls[1].params).toEqual({ limit: 100, threadId: "main", cursor: "page2" });
    expect(calls[1].timeoutMs).toBeLessThanOrEqual(calls[0].timeoutMs);
    expect(calls[0].timeoutMs).toBeLessThanOrEqual(3000);
    expect(same).toEqual(all);
    expect(all[0]).toEqual({
      name: "sdk:name", scope: "sdk", status: "connected", version: "1.2", tools: ["get", "write"],
    });
    expect(all.map((s) => s.status)).toEqual([
      "connected", "needsAuth", "needsAuth", "disabled", "failed", "pending", "connected", "pending",
    ]);
    expect(JSON.stringify(updates)).not.toContain("secret");
  });

  test("recognizes an initialized stdio MCP server before a thread exists", async () => {
    const { calls, status, setThread } = harness(() => ({
      data: [{
        name: "probe", runtimeStatus: null, serverInfo: { name: "probe", version: "1.1" },
        tools: { lookup: { name: "lookup" } }, toolsError: null, authStatus: "unsupported",
      }],
    }));
    setThread(null);
    expect(await status.refresh()).toEqual([
      { name: "probe", scope: "codex", status: "connected", tools: ["lookup"], version: "1.1" },
    ]);
    expect(calls[0].params).toEqual({ limit: 100 });
  });

  test("retries older schemas without threadId and keeps the previous snapshot on errors", async () => {
    let count = 0;
    const { calls, status } = harness(({ params }) => {
      if (params?.threadId) throw new CodexRpcError(-32602, "unknown field");
      if (++count === 1) return { data: [{ name: "existing", tools: { read: {} } }] };
      if (count < 4) return { data: [{ name: "partial" }], nextCursor: "repeat" };
      throw new CodexRpcError(-32601, "unknown method");
    });
    const first = await status.refresh();
    expect(first[0].name).toBe("existing");
    expect(calls[1].params).toEqual({ limit: 100 });
    expect(await status.refresh()).toEqual(first);
    expect(await status.refresh()).toEqual(first);
    expect(await status.action({ action: "refresh" })).toEqual({ servers: first });
    expect(calls).toHaveLength(5);
  });

  test("reload uses native global reload, never changes config, and rejects unknown servers", async () => {
    const { status, calls } = harness(() => ({ data: [{ name: "remote", runtimeStatus: "connected" }] }),
      [["remote", "remote"]]);
    expect(await status.action({ action: "setEnabled", name: "remote", enabled: false }))
      .toMatchObject({ ok: false });
    expect(await status.action({ action: "reconnect", name: "unregistered" })).toEqual({ ok: false });
    expect(await status.action({ action: "reconnect", name: "remote" })).toMatchObject({
      servers: [{ name: "remote", status: "connected", scope: "host" }],
    });
    expect(calls.map((c) => c.method)).toEqual(["config/mcpServer/reload", "mcpServerStatus/list"]);
    expect(calls[0].params).toBeUndefined();
  });

  test("routes OAuth to the exact key and environment and ignores stale login notifications", async () => {
    const url = "https://example.org/login?state=secret";
    const { calls, updates, status } = harness(({ method }) => method === "mcpServer/oauth/login"
      ? { authorizationUrl: url, loginId: "current" }
      : { data: [{ name: "sdk_name", environmentId: "workspace", runtimeStatus: "connected" }] },
      [["sdk:name", "sdk_name"]]);
    await status.refresh();
    expect(await status.action({ action: "authenticate", name: "sdk:name" })).toEqual({ url });
    expect(calls[1].params).toEqual({ name: "sdk_name", threadId: "main", environmentId: "workspace" });
    const event = "mcpServer/oauthLogin/completed";
    const params = { name: "sdk_name", threadId: "main", success: true, loginId: "current" };
    status.notification(event, { ...params, loginId: "stale" });
    status.notification(event, { ...params, threadId: "unrelated" });
    expect(calls).toHaveLength(2);
    status.notification(event, params);
    await status.refresh();
    expect(calls).toHaveLength(3);
    expect(JSON.stringify(updates)).not.toContain("secret");
  });

  test("does not expose unsafe OAuth URLs or raw errors", async () => {
    for (const authorizationUrl of ["javascript:alert('secret')", "https://secret@example.org/", "http://example.org/"]) {
      const { status, updates } = harness(() => ({ authorizationUrl }), [["local", "local"]]);
      expect(await status.action({ action: "authenticate", name: "local" })).toEqual({ ok: false });
      status.notification("mcpServer/oauthLogin/completed", { name: "local", success: false, error: "secret" });
      expect(updates.at(-1)?.[0].status).toBe("needsAuth");
      expect(JSON.stringify(updates)).not.toContain("secret");
    }
  });

  test("new startup notifications win over stale responses and preserve tool discovery", async () => {
    const { status, updates } = harness(() => ({
      data: [{ name: "docs", runtimeStatus: "connected", tools: { read: {} } }],
    }));
    const pending = status.refresh();
    const event = "mcpServer/startupStatus/updated";
    expect(status.notification("item/mcpToolCall/progress", {})).toBeFalse();
    status.notification(event, { name: "foreign", threadId: "other", status: "starting" });
    status.notification(event, {
      name: "docs", threadId: "main", status: "failed",
      failureReason: "reauthenticationRequired", error: "secret",
    });
    expect(await pending).toEqual([
      { name: "docs", scope: "codex", status: "needsAuth", tools: ["read"] },
    ]);
    status.notification(event, { name: "docs", status: "ready" });
    expect(updates.at(-1)?.[0].status).toBe("connected");
    expect(JSON.stringify(updates)).not.toContain("secret");
  });

  test("late responses cannot publish after a thread switch or disposal", async () => {
    const { status, updates, setThread, calls } = harness(() => ({ data: [{ name: "late", tools: {} }] }));
    const old = status.refresh();
    setThread("new");
    await old;
    const current = status.refresh();
    status.dispose();
    await current;
    status.notification("mcpServer/startupStatus/updated", { name: "late", status: "ready" });
    await status.refresh();
    expect(calls).toHaveLength(2);
    expect(updates).toEqual([]);
  });
});
