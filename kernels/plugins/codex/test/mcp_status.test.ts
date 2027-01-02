import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createSessionEmitter,
  type KernelHostContext,
  type KernelSessionContext,
  type McpServer,
} from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "../src/client.ts";
import {
  assignCodexServerKeys,
  prepareCodexMcpConfig,
  readExistingCodexMcpServers,
} from "../src/mcp.ts";
import {
  CodexMcpStatus,
  MCP_STATUS_TIMEOUT_MS,
  sanitizeMcpError,
} from "../src/mcp_status.ts";
import { createMcpNameMap, type McpNameMap } from "../src/shared_contracts.ts";

type Request = { method: string; params?: Record<string, unknown>; timeoutMs: number };

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  while (cleanups.length) await cleanups.pop()!();
});

function harness(
  respond: (request: Request) => unknown,
  names: [string, string][] = [],
  explicitNameMap?: McpNameMap,
  serverUrls = new Map<string, string>(),
) {
  let thread: string | null = "main";
  const calls: Request[] = [];
  const updates: McpServer[][] = [];
  const emit = createSessionEmitter(
    () => {},
    ({ mcpServers }) => {
      if (mcpServers) updates.push(mcpServers);
    },
  );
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
    { serverKeys: new Map(names), serverUrls, env: {}, args: [], async close() {} },
    () => thread,
    () => emit,
    new Map(),
    explicitNameMap,
  );
  return {
    calls,
    updates,
    status,
    setThread(id: string | null) {
      thread = id;
    },
  };
}

describe("host-owned MCP authorization", () => {
  const injected = "http://127.0.0.1:8123/mcp/relay/secure";
  test("delegates only the native-selected injected endpoint, then verifies it before reload", async () => {
    let row: Record<string, unknown> = {
      name: "secure", environmentId: null, httpUrl: injected, runtimeStatus: "authenticationRequired",
    };
    const { status, calls, updates } = harness(
      ({ method, params }) => {
        if (method === "mcpServerStatus/list") {
          if (params?.serverName) expect(params).toEqual({ serverName: "secure", threadId: "main" });
          return { data: [row] };
        }
        return {};
      }, [["secure", "secure"]], undefined, new Map([["secure", injected]]),
    );
    const auth = await status.action({ action: "authenticate", name: "secure" });
    expect((auth as { hostServer: string }).hostServer).toBe("secure");
    expect(typeof (auth as { hostBindingId: string }).hostBindingId).toBe("string");
    const duplicate = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    expect(duplicate.hostBindingId).toBe((auth as { hostBindingId: string }).hostBindingId);
    status.notification("mcpServer/oauthLogin/completed", { name: "secure", success: true });
    expect(calls.some((c) => c.method === "mcpServer/oauth/login")).toBe(false);
    row = { ...row, runtimeStatus: "connected", tools: { read: {} } };
    const result = await status.action({ action: "reconnect", name: "secure", hostBindingId: (auth as { hostBindingId: string }).hostBindingId });
    expect(result).toMatchObject({ ok: true, reloadedAll: true, server: { tools: ["read"] } });
    expect(calls.filter((c) => c.method === "config/mcpServer/reload")).toHaveLength(1);
    expect(JSON.stringify([auth, result, updates])).not.toContain(injected);
  });

  for (const change of ["owner", "endpoint", "environment"]) {
    test(`does not reload after the ${change} changes while authorization is pending`, async () => {
      let row: Record<string, unknown> = { name: "secure", environmentId: null, httpUrl: injected };
      const respond = ({ method }: Request) => method === "mcpServerStatus/list" ? { data: [row] } : {};
      const first = harness(respond, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
      const auth = await first.status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
      let active = first;
      if (change === "owner") {
        first.status.dispose();
        active = harness(respond, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
      } else if (change === "endpoint") row = { ...row, httpUrl: "https://native.example/mcp" };
      else row = { ...row, environmentId: "another-registration" };
      expect(await active.status.action({ action: "reconnect", name: "secure", hostBindingId: auth.hostBindingId })).toEqual({ bindingChanged: true });
      expect([...first.calls, ...active.calls].some((c) => c.method === "config/mcpServer/reload")).toBe(false);
    });
  }

  for (const selected of [
    { name: "secure", environmentId: null },
    { name: "secure", httpUrl: injected },
    { name: "secure", environmentId: null, httpUrl: injected, duplicate: true },
  ]) {
    test(`rejects unproven host ownership ${JSON.stringify(selected)}`, async () => {
      const { status, calls } = harness(() => ({ data: selected.duplicate ? [selected, selected] : [selected] }), [["secure", "secure"]], undefined, new Map([["secure", injected]]));
      expect(await status.action({ action: "authenticate", name: "secure" })).toEqual({ ok: false });
      expect(calls.some((c) => c.method === "mcpServer/oauth/login")).toBe(false);
    });
  }

  test("native-selected environment and endpoint retain their native OAuth route", async () => {
    const { status, calls } = harness(({ method }) => method === "mcpServerStatus/list"
      ? { data: [{ name: "secure", environmentId: "native-env", httpUrl: "https://native.example/mcp" }] }
      : { authorizationUrl: "https://native.example/authorize", loginId: "native-login" },
      [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    expect(await status.action({ action: "authenticate", name: "secure" })).toEqual({ url: "https://native.example/authorize" });
    expect(calls.find((c) => c.method === "mcpServer/oauth/login")?.params).toEqual({ name: "secure", threadId: "main", environmentId: "native-env" });
  });

  test("notifications without endpoint evidence preserve native registration ownership", async () => {
    const { status, updates } = harness(() => ({ data: [{ name: "secure", environmentId: null, httpUrl: "https://native.example/mcp", runtimeStatus: "connected" }] }), [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    await status.refresh();
    expect(updates.at(-1)?.[0]?.scope).toBe("codex");
    status.notification("mcpServer/startupStatus/updated", { name: "secure", threadId: "main", environmentId: null, status: "ready" });
    expect(updates.at(-1)?.[0]?.scope).toBe("codex");
  });

  for (const direction of ["host-to-native", "native-to-host", "host-to-environment"]) {
    test(`list endpoint ownership survives concurrent startup status ${direction}`, async () => {
      const nativeUrl = "https://native.example/mcp";
      const initial = {
        name: "secure", environmentId: null,
        httpUrl: direction === "native-to-host" ? nativeUrl : injected,
        runtimeStatus: "connected", tools: { old: {} },
      };
      let finish!: (value: unknown) => void;
      const gate = new Promise((resolve) => { finish = resolve; });
      let hold = false;
      const { status, calls, updates } = harness(() => hold ? gate : { data: [initial] },
        [["secure", "secure"]], undefined, new Map([["secure", injected]]));
      await status.refresh();
      hold = true;
      const refreshing = status.refresh();
      const environmentId = direction === "host-to-environment" ? "native-env" : null;
      status.notification("mcpServer/startupStatus/updated", {
        name: "secure", threadId: "main", environmentId, status: "failed",
        error: "latest startup failure",
      });
      finish({ data: [{
        ...initial, environmentId,
        httpUrl: direction === "native-to-host" ? injected : nativeUrl,
        serverInfo: { version: "2.0" }, tools: { fresh: {} },
      }] });
      const result = await refreshing;
      expect(result).toEqual([{
        name: "secure", scope: direction === "native-to-host" ? "host" : "codex",
        status: "failed", error: "latest startup failure", tools: ["fresh"], version: "2.0",
      }]);
      expect(calls).toHaveLength(2);
      expect(JSON.stringify(updates)).not.toContain(nativeUrl);
      expect(JSON.stringify(updates)).not.toContain(injected);
    });
  }

  test("native ownership proved by an action survives failed refreshes and notifications", async () => {
    const { status, updates } = harness(({ method, params }) => {
      if (method === "mcpServerStatus/list") {
        if (!params?.serverName) throw new Error("status unavailable");
        return { data: [{ name: "secure", environmentId: null,
          httpUrl: "https://native.example/mcp", runtimeStatus: "connected" }] };
      }
      return { authorizationUrl: "https://native.example/authorize", loginId: "native-login" };
    }, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    expect(await status.action({ action: "authenticate", name: "secure" }))
      .toEqual({ url: "https://native.example/authorize" });
    expect((await status.refresh())[0]?.scope).toBe("codex");
    status.notification("mcpServer/startupStatus/updated", {
      name: "secure", threadId: "main", environmentId: null, status: "ready",
    });
    expect(updates.at(-1)?.[0]?.scope).toBe("codex");
    expect(JSON.stringify(updates)).not.toContain("https://native.example");
  });

  test("an action updates only its selected ownership and preserves newer startup failures", async () => {
    let finish!: (value: unknown) => void;
    const selected = new Promise((resolve) => { finish = resolve; });
    const { status, updates } = harness(({ params }) => params?.serverName ? selected : { data: [
      { name: "secure", environmentId: null, httpUrl: "https://native.example/mcp", runtimeStatus: "connected" },
      { name: "secure", environmentId: "sibling", httpUrl: "https://sibling.example/mcp", runtimeStatus: "failed" },
    ] }, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    await status.refresh();
    const authenticating = status.action({ action: "authenticate", name: "secure" });
    status.notification("mcpServer/startupStatus/updated", {
      name: "secure", threadId: "main", environmentId: null, status: "failed",
      error: "latest startup failure",
    });
    finish({ data: [{ name: "secure", environmentId: null, httpUrl: injected, runtimeStatus: "connected" }] });
    expect(await authenticating).toMatchObject({ hostServer: "secure" });
    expect(updates.at(-1)).toEqual([
      { name: "secure", scope: "host", status: "failed", error: "latest startup failure", tools: undefined, version: undefined },
      { name: "secure", scope: "codex", status: "failed", error: "MCP server failed to start" },
    ]);
    expect(JSON.stringify(updates)).not.toContain(injected);
  });

  for (const direction of ["host-to-native", "native-to-host"]) {
    test(`a newer action ownership proof survives an older list response ${direction}`, async () => {
      const host = { name: "secure", environmentId: null, httpUrl: injected, runtimeStatus: "connected" };
      const native = { ...host, httpUrl: "https://native.example/mcp" };
      const initial = direction === "host-to-native" ? host : native;
      const current = direction === "host-to-native" ? native : host;
      let finish!: (value: unknown) => void;
      const gate = new Promise((resolve) => { finish = resolve; });
      let hold = false;
      const { status, updates } = harness(({ method, params }) => {
        if (method !== "mcpServerStatus/list") {
          return { authorizationUrl: "https://native.example/authorize", loginId: "native-login" };
        }
        return params?.serverName ? { data: [current] } : hold ? gate : { data: [initial] };
      }, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
      await status.refresh();
      hold = true;
      const oldList = status.refresh();
      await status.action({ action: "authenticate", name: "secure" });
      const scope = direction === "host-to-native" ? "codex" : "host";
      expect(updates.at(-1)?.[0]?.scope).toBe(scope);
      status.notification("mcpServer/startupStatus/updated", {
        name: "secure", threadId: "main", environmentId: null, status: "ready",
      });
      finish({ data: [initial] });
      expect((await oldList)[0]?.scope).toBe(scope);
      expect(JSON.stringify(updates)).not.toContain(injected);
      expect(JSON.stringify(updates)).not.toContain(native.httpUrl);
    });
  }

  test("host authorization leaves no native login transaction to finish on failure or cancellation", async () => {
    let native = false;
    const { status, calls } = harness(({ method }) => method === "mcpServerStatus/list"
      ? { data: [{ name: "secure", environmentId: native ? "native-env" : null, httpUrl: native ? "https://native.example/mcp" : injected }] }
      : { authorizationUrl: "https://native.example/authorize", loginId: "native-login" },
      [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    const first = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    expect(first.hostBindingId).toBeString();
    native = true;
    expect(await status.action({ action: "authenticate", name: "secure" })).toEqual({ url: "https://native.example/authorize" });
    expect(await status.action({ action: "reconnect", name: "secure", hostBindingId: first.hostBindingId })).toEqual({ bindingChanged: true });
    expect(calls.filter((c) => c.method === "mcpServer/oauth/login")).toHaveLength(1);
    expect(calls.some((c) => c.method === "config/mcpServer/reload")).toBe(false);
  });

  test("a failed recovery binding query permits another attempt with the same live owner", async () => {
    let rejectQuery = false;
    const { status, calls } = harness(({ method }) => {
      if (method !== "mcpServerStatus/list") return {};
      if (rejectQuery) throw new Error("query failed");
      return { data: [{ name: "secure", environmentId: null, httpUrl: injected }] };
    }, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    const first = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    rejectQuery = true;
    expect(await status.action({ action: "reconnect", name: "secure", hostBindingId: first.hostBindingId })).toEqual({ ok: false });
    rejectQuery = false;
    const retry = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    expect(retry.hostBindingId).toBeString();
    expect(retry.hostBindingId).toBe(first.hostBindingId);
    expect(await status.action({ action: "reconnect", name: "secure", hostBindingId: retry.hostBindingId })).toMatchObject({ ok: true });
    expect(calls.filter((c) => c.method === "config/mcpServer/reload")).toHaveLength(1);
  });

  test("disposal during the recovery binding query cannot reload or publish", async () => {
    let finish!: (value: unknown) => void;
    const gate = new Promise((resolve) => { finish = resolve; });
    let hold = false;
    const selected = { data: [{ name: "secure", environmentId: null, httpUrl: injected }] };
    const { status, calls, updates } = harness(({ method }) =>
      method === "mcpServerStatus/list" ? hold ? gate : selected : {},
      [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    const auth = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    hold = true;
    const restoring = status.action({ action: "reconnect", name: "secure", hostBindingId: auth.hostBindingId });
    status.dispose();
    const published = updates.length;
    finish(selected);
    expect(await restoring).toEqual({ bindingChanged: true });
    expect(calls.some((c) => c.method === "config/mcpServer/reload")).toBe(false);
    expect(updates).toHaveLength(published);
  });

  for (const phase of ["binding-query", "reload"]) {
    for (const change of ["dispose", "thread-switch"]) {
      test(`a rejected ${phase} after ${change} reports a stale recovery binding`, async () => {
        let fail!: (error: Error) => void;
        const gate = new Promise((_, reject) => { fail = reject; });
        let hold = false;
        const selected = { data: [{ name: "secure", environmentId: null, httpUrl: injected }] };
        let entered!: () => void;
        const started = new Promise<void>((resolve) => { entered = resolve; });
        const { status, calls, updates, setThread } = harness(({ method, params }) => {
          if (hold && (phase === "binding-query"
            ? method === "mcpServerStatus/list" && params?.serverName
            : method === "config/mcpServer/reload")) {
            entered();
            return gate;
          }
          return method === "mcpServerStatus/list" ? selected : {};
        }, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
        const auth = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
        hold = true;
        const restoring = status.action({ action: "reconnect", name: "secure", hostBindingId: auth.hostBindingId });
        await started;
        if (change === "dispose") status.dispose();
        else setThread("another-thread");
        const published = updates.length;
        fail(new Error("old request failed"));
        expect(await restoring).toEqual({ bindingChanged: true });
        expect(updates).toHaveLength(published);
        expect(calls.filter((call) => call.method === "config/mcpServer/reload"))
          .toHaveLength(phase === "reload" ? 1 : 0);
      });
    }
  }

  test("native login and host binding remain independent across selected registrations", async () => {
    let native = true;
    let finish!: (value: unknown) => void;
    const gate = new Promise((resolve) => { finish = resolve; });
    const { status } = harness(({ method }) => method === "mcpServerStatus/list"
      ? { data: [{ name: "secure", environmentId: native ? "native-env" : null, httpUrl: native ? "https://native.example/mcp" : injected }] }
      : gate, [["secure", "secure"]], undefined, new Map([["secure", injected]]));
    const signingIn = status.action({ action: "authenticate", name: "secure" });
    await new Promise((resolve) => setTimeout(resolve, 0));
    native = false;
    const hostDuringNative = await status.action({ action: "authenticate", name: "secure" }) as { hostBindingId: string };
    expect(hostDuringNative.hostBindingId).toBeString();
    finish({ authorizationUrl: "https://native.example/authorize", loginId: "native-login" });
    await signingIn;
    status.notification("mcpServer/oauthLogin/completed", { name: "secure", loginId: "native-login", success: false });
    const host = await status.action({ action: "authenticate", name: "secure" });
    expect((host as { hostServer: string }).hostServer).toBe("secure");
    expect((host as { hostBindingId: string }).hostBindingId).toBe(hostDuringNative.hostBindingId);
  });
});

describe("Codex MCP key sanitization, collision detection & nameMap", () => {
  test("assignCodexServerKeys normalizes all non-[A-Za-z0-9_] chars (including hyphens) to _ with collision suffixes", () => {
    const keys = assignCodexServerKeys(["a-b", "a_b", "a.b", "plugin:x:y", "remote"]);
    expect(keys.get("a_b")).toBe("a_b");
    expect(keys.get("a-b")).toBe("a_b_2");
    expect(keys.get("a.b")).toBe("a_b_3");
    expect(keys.get("plugin:x:y")).toBe("plugin_x_y");
    expect(keys.get("remote")).toBe("remote");
    for (const value of keys.values()) {
      expect(value).toMatch(/^[A-Za-z0-9_]+$/);
    }
  });

  test("readExistingCodexMcpServers tracks both raw and sanitized keys to prevent a-b/a_b collisions and protect host bridges", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-mcp-collide-"));
    cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
    writeFileSync(
      join(dir, "config.toml"),
      [
        "[mcp_servers.a-b]",
        'command = "node"',
        'args = ["local-ab.js"]',
        "",
        "[mcp_servers.my-sdk]",
        'command = "node"',
        'args = ["local-sdk.js"]',
        "",
        "[mcp_servers.remote]",
        'command = "node"',
        'args = ["local-remote.js"]',
      ].join("\n"),
    );

    const existing = readExistingCodexMcpServers(dir);
    expect(existing.rawKeys.has("a-b")).toBe(true);
    expect(existing.sanitizedKeys.has("a_b")).toBe(true);
    expect(existing.keys.has("a-b")).toBe(true);
    expect(existing.keys.has("a_b")).toBe(true);

    const logs: string[] = [];
    const host = {
      pluginDataDir: dir,
      env: { ...process.env, CODEX_HOME: dir },
      log(_level: string, msg: string) {
        logs.push(msg);
      },
      async mcpCall() {
        return null;
      },
    } as unknown as KernelHostContext;

    const cfg = prepareCodexMcpConfig(
      {
        instanceId: "inst-collide",
        host,
        sdkServers: ["my-sdk"],
        mcpServers: [
          { name: "a-b", type: "http", url: "http://127.0.0.1:41001/mcp" },
          { name: "a_b", type: "http", url: "http://127.0.0.1:41002/mcp" },
          { name: "remote", type: "http", url: "http://127.0.0.1:41003/mcp" },
          { name: "foo-bar", type: "http", url: "http://127.0.0.1:41004/mcp" },
          { name: "foo_bar", type: "http", url: "http://127.0.0.1:41005/mcp" },
        ],
      },
      { codexHome: dir },
    );
    cleanups.push(() => cfg.close());

    // Non-bridge `a-b` and `a_b` both collide with local config.toml `[mcp_servers.a-b]` and are skipped.
    expect(cfg.serverKeys.has("a-b")).toBe(false);
    expect(cfg.serverKeys.has("a_b")).toBe(false);

    // Host bridges (`remote` and SDK `my-sdk`) are NEVER dropped — kept under `*_baocode` keys.
    expect(cfg.serverKeys.get("remote")).toBe("remote_baocode");
    expect(cfg.serverKeys.get("my-sdk")).toBe("my_sdk_baocode");

    // Non-colliding `foo_bar` & `foo-bar` get distinct [A-Za-z0-9_]+ keys and bidirectional nameMap lookup.
    expect(cfg.serverKeys.get("foo_bar")).toBe("foo_bar");
    expect(cfg.serverKeys.get("foo-bar")).toBe("foo_bar_2");

    expect(cfg.nameMap.toDisplayName("remote_baocode")).toBe("remote");
    expect(cfg.nameMap.toDisplayName("my_sdk_baocode")).toBe("my-sdk");
    expect(cfg.nameMap.toDisplayName("foo_bar_2")).toBe("foo-bar");
    expect(cfg.nameMap.toCodexKey("foo-bar")).toBe("foo_bar_2");
    expect(cfg.nameMap.toCodexKey("my-sdk")).toBe("my_sdk_baocode");
    expect(logs.some((m) => m.includes("my_sdk_baocode"))).toBe(true);
  });
});

describe("Codex MCP status", () => {
  test("paginates with 10s deadline, maps bridge aliases via nameMap and strips sensitive server metadata", async () => {
    const nameMap = createMcpNameMap([
      { displayName: "sdk:name", codexKey: "sdk_name_2" },
      { displayName: "sdk-name", codexKey: "sdk_name" },
    ]);
    const { calls, updates, status } = harness(
      ({ params }) =>
        params?.cursor
          ? {
              data: [
                { name: "native", runtimeStatus: "authenticationRequired" },
                { name: "off", runtimeStatus: "disabled" },
                { name: "broken", toolsError: "secret endpoint" },
                { name: "startup", runtimeStatus: "notStarted" },
                { name: "old", tools: {}, authStatus: "unsupported" },
                { name: "unknown", tools: {}, runtimeStatus: null },
              ],
            }
          : {
              data: [
                {
                  name: "sdk_name_2",
                  serverInfo: { version: "1.2" },
                  runtimeStatus: "connected",
                  tools: { write: { description: "secret" }, get: {} },
                  httpUrl: "http://localhost/secret",
                },
                { name: "sdk_name", authStatus: "notLoggedIn" },
              ],
              nextCursor: "page2",
            },
      [],
      nameMap,
    );
    expect(MCP_STATUS_TIMEOUT_MS).toBe(10_000);
    expect(updates[0]).toEqual([
      { name: "sdk:name", scope: "sdk", status: "pending" },
      { name: "sdk-name", scope: "host", status: "pending" },
    ]);
    const [all, same] = await Promise.all([status.refresh(), status.refresh()]);
    expect(calls.map((c) => c.method)).toEqual(["mcpServerStatus/list", "mcpServerStatus/list"]);
    expect(calls[0]!.params).toEqual({ limit: 100, threadId: "main" });
    expect(calls[1]!.params).toEqual({ limit: 100, threadId: "main", cursor: "page2" });
    expect(calls[1]!.timeoutMs).toBeLessThanOrEqual(calls[0]!.timeoutMs);
    expect(calls[0]!.timeoutMs).toBeGreaterThan(3_000);
    expect(calls[0]!.timeoutMs).toBeLessThanOrEqual(10_000);
    expect(same).toEqual(all);
    expect(all[0]).toEqual({
      name: "sdk:name",
      scope: "sdk",
      status: "connected",
      version: "1.2",
      tools: ["get", "write"],
    });
    expect(all[1]?.name).toBe("sdk-name");
    expect(all.map((s) => s.status)).toEqual([
      "connected",
      "needsAuth",
      "needsAuth",
      "disabled",
      "failed",
      "pending",
      "connected",
      "pending",
    ]);
    expect(JSON.stringify(updates)).not.toContain("secret");
  });

  test("recognizes an initialized stdio MCP server before a thread exists", async () => {
    const { calls, status, setThread } = harness(() => ({
      data: [
        {
          name: "probe",
          runtimeStatus: null,
          serverInfo: { name: "probe", version: "1.1" },
          tools: { lookup: { name: "lookup" } },
          toolsError: null,
          authStatus: "unsupported",
        },
      ],
    }));
    setThread(null);
    expect(await status.refresh()).toEqual([
      { name: "probe", scope: "codex", status: "connected", tools: ["lookup"], version: "1.1" },
    ]);
    expect(calls[0]!.params).toEqual({ limit: 100 });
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
    expect(first[0]!.name).toBe("existing");
    expect(calls[1]!.params).toEqual({ limit: 100 });
    expect(await status.refresh()).toEqual(first);
    expect(await status.refresh()).toEqual(first);
    expect(await status.action({ action: "refresh" })).toEqual({ servers: first });
    expect(calls).toHaveLength(5);
  });

  test("reload uses honest global config/mcpServer/reload with undefined params and refreshes aliased/environment state", async () => {
    const nameMap = createMcpNameMap([
      { displayName: "my-docs", codexKey: "my_docs" },
      { displayName: "remote", codexKey: "remote" },
    ]);
    const { status, calls } = harness(
      () => ({
        data: [
          { name: "remote", runtimeStatus: "connected" },
          { name: "my_docs", environmentId: "env-a", runtimeStatus: "connected" },
          { name: "my_docs", environmentId: "env-b", runtimeStatus: "failed" },
        ],
      }),
      [],
      nameMap,
    );
    await status.refresh();
    expect(await status.action({ action: "setEnabled", name: "remote", enabled: false })).toMatchObject({
      ok: false,
    });
    expect(await status.action({ action: "reconnect", name: "unregistered" })).toEqual({ ok: false });

    const reloaded = await status.action({
      action: "reconnect",
      name: "my-docs",
      environmentId: "env-b",
    });
    expect(reloaded).toMatchObject({
      ok: true,
      scope: "all",
      reloadedAll: true,
      server: { name: "my-docs", status: "failed", scope: "host" },
    });
    const reloadCall = calls.find((c) => c.method === "config/mcpServer/reload");
    expect(reloadCall).toBeDefined();
    expect(reloadCall!.params).toBeUndefined();
    expect(reloadCall!.timeoutMs).toBe(10_000);

    // Targeted refresh resolves the exact environment slot without clobbering sibling env.
    const envA = await status.refreshTarget("my-docs", "env-a");
    const envB = await status.refreshTarget("my-docs", "env-b");
    expect(envA?.status).toBe("connected");
    expect(envB?.status).toBe("failed");
  });

  test("routes OAuth to the exact key and environment and ignores stale login notifications", async () => {
    const url = "https://example.org/login?state=secret";
    const { calls, updates, status } = harness(
      ({ method }) =>
        method === "mcpServer/oauth/login"
          ? { authorizationUrl: url, loginId: "current" }
          : { data: [{ name: "sdk_name", environmentId: "workspace", runtimeStatus: "connected" }] },
      [["sdk:name", "sdk_name"]],
    );
    await status.refresh();
    expect(await status.action({ action: "authenticate", name: "sdk:name" })).toEqual({ url });
    expect(calls[1]!.params).toEqual({
      name: "sdk_name",
      threadId: "main",
      environmentId: "workspace",
    });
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

  test("rejects unsafe OAuth URLs and preserves redacted errors from status & OAuth notifications", async () => {
    expect(
      sanitizeMcpError(
        "Auth failed: Bearer supersecrettoken123 at https://user:pass@auth.example.com/cb?code=xyz",
      ),
    ).toBe("Auth failed: Bearer [REDACTED] at [REDACTED_URL]");

    for (const authorizationUrl of [
      "javascript:alert('secret')",
      "https://secret@example.org/",
      "http://example.org/",
    ]) {
      const { status, updates } = harness(() => ({ authorizationUrl }), [["local", "local"]]);
      expect(await status.action({ action: "authenticate", name: "local" })).toEqual({ ok: false });
      status.notification("mcpServer/oauthLogin/completed", {
        name: "local",
        success: false,
        error: "OAuth callback failed (token=secret_value_12345 at https://user:pass@host/cb)",
      });
      const last = updates.at(-1)?.[0];
      expect(last?.status).toBe("needsAuth");
      expect(last?.error).toContain("OAuth callback failed");
      expect(last?.error).not.toContain("secret_value_12345");
      expect(last?.error).not.toContain("user:pass");
      expect(JSON.stringify(updates)).not.toContain("secret");
    }
  });

  test("new startup notifications win over stale responses, preserve redacted error and tool discovery", async () => {
    const { status, updates } = harness(() => ({
      data: [{ name: "docs", runtimeStatus: "connected", tools: { read: {} } }],
    }));
    const pending = status.refresh();
    const event = "mcpServer/startupStatus/updated";
    expect(status.notification("item/mcpToolCall/progress", {})).toBeFalse();
    status.notification(event, { name: "foreign", threadId: "other", status: "starting" });
    status.notification(event, {
      name: "docs",
      threadId: "main",
      status: "failed",
      failureReason: "reauthenticationRequired",
      error: "Re-auth needed for https://admin:secret@mcp.example.org/v1?token=tok123",
    });
    const refreshed = await pending;
    expect(refreshed).toEqual([
      {
        name: "docs",
        scope: "codex",
        status: "needsAuth",
        tools: ["read"],
        error: "Re-auth needed for [REDACTED_URL]",
      },
    ]);
    expect(JSON.stringify(updates)).not.toContain("secret");
    expect(JSON.stringify(updates)).not.toContain("tok123");

    status.notification(event, { name: "docs", status: "ready" });
    expect(updates.at(-1)?.[0]).toMatchObject({ name: "docs", status: "connected" });
    expect(updates.at(-1)?.[0]?.error).toBeUndefined();
  });

  test("late responses cannot publish after a thread switch or disposal", async () => {
    const { status, updates, setThread, calls } = harness(() => ({
      data: [{ name: "late", tools: {} }],
    }));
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
