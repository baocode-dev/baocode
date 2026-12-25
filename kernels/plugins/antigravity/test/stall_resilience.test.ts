import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createSessionEmitter,
  type CredentialSyncResult,
  type KernelHostContext,
  type KernelSessionContext,
  type McpHttpServerConfig,
} from "@baocode/kernel-sdk";
import {
  AgyTransport,
  type AcpExitInfo,
  type AgyAcpTransport,
  type AgyTransportRuntime,
  type AgyTransportTimings,
} from "../src/transport.ts";

interface Deferred<T> {
  promise: Promise<T>;
  resolve: (value: T) => void;
  reject: (err: unknown) => void;
}

function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (err: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function waitFor(predicate: () => boolean, timeoutMs = 3_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) {
      throw new Error(`waitFor timed out after ${timeoutMs}ms`);
    }
    await Bun.sleep(10);
  }
}

type FakeAgentHandler = (
  agent: FakeAcpTransport,
  method: string,
  params: Record<string, unknown>,
) => Promise<unknown> | unknown;

class FakeAcpTransport implements AgyAcpTransport {
  private readonly listeners = new Set<(msg: Record<string, unknown>) => void>();
  private readonly doneListeners = new Set<() => void>();
  private readonly asked = new Map<number, Deferred<unknown>>();
  private readonly exitDeferred = deferred<AcpExitInfo>();
  private nextId = 1000;
  ended = false;
  idle = false;
  readonly exited: Promise<AcpExitInfo> = this.exitDeferred.promise;

  constructor(private readonly handler: FakeAgentHandler) {}

  onMessage(cb: (msg: Record<string, unknown>) => void): () => void {
    this.listeners.add(cb);
    return () => this.listeners.delete(cb);
  }

  onDone(cb: () => void): () => void {
    if (this.ended) {
      cb();
      return () => {};
    }
    this.doneListeners.add(cb);
    return () => this.doneListeners.delete(cb);
  }

  touch(): void {}

  write(message: Record<string, unknown>): void {
    if (this.ended) return;
    if (typeof message.method === "string") {
      const method = message.method;
      const params =
        message.params && typeof message.params === "object"
          ? (message.params as Record<string, unknown>)
          : {};
      const id = message.id;
      if (id === undefined || id === null) {
        void Promise.resolve(this.handler(this, method, params)).catch(() => {});
        return;
      }
      void Promise.resolve()
        .then(() => this.handler(this, method, params))
        .then(
          (result) => this.send({ jsonrpc: "2.0", id, result }),
          (err: unknown) => {
            this.send({
              jsonrpc: "2.0",
              id,
              error: {
                code: -32603,
                message: err instanceof Error ? err.message : String(err),
              },
            });
          },
        );
      return;
    }
    if (typeof message.id === "number") {
      const pending = this.asked.get(message.id);
      if (pending) {
        this.asked.delete(message.id);
        pending.resolve(message.result);
      }
    }
  }

  send(message: Record<string, unknown>): void {
    if (this.ended) return;
    for (const cb of [...this.listeners]) cb(message);
  }

  say(sessionId: string, update: Record<string, unknown>): void {
    this.send({
      jsonrpc: "2.0",
      method: "session/update",
      params: { sessionId, update },
    });
  }

  ask(method: string, params: Record<string, unknown>): Promise<unknown> {
    const id = ++this.nextId;
    const d = deferred<unknown>();
    this.asked.set(id, d);
    this.send({ jsonrpc: "2.0", id, method, params });
    return d.promise;
  }

  close(code = 0, stderr = ""): void {
    if (this.ended) return;
    this.ended = true;
    this.exitDeferred.resolve({ code, stderr });
    for (const cb of [...this.doneListeners]) cb();
    this.doneListeners.clear();
    this.listeners.clear();
  }
}

class FakeRuntime implements AgyTransportRuntime {
  readonly started: FakeAcpTransport[] = [];
  readonly brainDir: string | null = null;
  constructor(private readonly makeAgent: () => FakeAcpTransport) {}
  async version(): Promise<string | null> {
    return "1.5.19";
  }
  async start(): Promise<AgyAcpTransport> {
    const agent = this.makeAgent();
    this.started.push(agent);
    return agent;
  }
  warm(): void {}
  async deleteSession(): Promise<void> {}
  async syncCredentials(): Promise<CredentialSyncResult> {
    return { changed: false };
  }
}

function createCtx(opts: {
  root: string;
  mcpServers?: McpHttpServerConfig[];
  sdkServers?: string[];
  includeHostMcpCall?: boolean;
  onMcpCall?: (
    server: string,
    message: Record<string, unknown>,
    instanceId?: string,
  ) => Promise<Record<string, unknown> | null>;
}): {
  ctx: KernelSessionContext;
  stream: Record<string, unknown>[];
  onStream: (cb: (msg: Record<string, unknown>) => void) => () => void;
} {
  const stream: Record<string, unknown>[] = [];
  const listeners = new Set<(m: Record<string, unknown>) => void>();

  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: join(opts.root, "data"),
    pluginDataDir: join(opts.root, "plugin-data"),
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: {
      HOME: opts.root,
      PATH: process.env.PATH,
      BAOCODE_AGY_SKIP_LEGACY_ADOPT: "1",
      BAOCODE_AGY_IGNORE_SYSTEM: "1",
    },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    log() {},
    async openUrl() {
      return true;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress() {},
    reportQuotaUpdated() {},
    reportStatusUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      return { path: "" };
    },
    async forwardLoopback(p) {
      return { localPort: p, id: "lb" };
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    ...(opts.includeHostMcpCall === false
      ? {}
      : {
          mcpCall:
            opts.onMcpCall ??
            (async () => ({ jsonrpc: "2.0", id: 1, result: {} })),
        }),
    storeNote() {},
    async readStoreChain() {
      return [];
    },
  } as KernelHostContext;

  const ctx: KernelSessionContext = {
    instanceId: "inst-agy-stall",
    cwd: opts.root,
    settings: {},
    mcpServers: opts.mcpServers ?? [],
    sdkServers: opts.sdkServers ?? [],
    host,
    emit: createSessionEmitter(
      () => {},
      () => {},
      (msg) => {
        stream.push(msg);
        for (const cb of [...listeners]) cb(msg);
      },
    ),
    async beforeEdit() {},
    async afterEdit() {},
  };

  return {
    ctx,
    stream,
    onStream: (cb) => {
      listeners.add(cb);
      return () => listeners.delete(cb);
    },
  };
}

const cleanup: Array<() => Promise<void>> = [];

afterEach(async () => {
  for (const fn of cleanup.splice(0)) {
    await fn();
  }
});

describe("Antigravity plugin MCP & watchdog stall resilience E2E", () => {
  test("forwardHostMcpHttp enforces both headers timeout and mid-body hang timeout", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-agy-mcp-http-"));
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));

    let mode: "hang-headers" | "hang-body" = "hang-headers";
    const hungMcpServer = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      idleTimeout: 0,
      fetch(req) {
        if (mode === "hang-headers") {
          return new Promise<Response>((_res, rej) => {
            req.signal.addEventListener("abort", () => rej(new Error("aborted")), {
              once: true,
            });
          });
        }
        // Send 200 OK headers immediately, then stall body forever.
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode('{"partial":'));
          },
        });
        return new Response(body, {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      },
    });
    cleanup.push(async () => {
      await hungMcpServer.stop(true);
    });

    let localEndpoint: { url: string; headers: Array<{ name: string; value: string }> } | null =
      null;
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1 };
          if (method === "session/new") {
            const servers = params.mcpServers as Array<{
              name: string;
              url: string;
              headers: Array<{ name: string; value: string }>;
            }>;
            const entry = servers.find((s) => s.name === "baocode");
            if (entry) localEndpoint = { url: entry.url, headers: entry.headers };
            return { sessionId: "agy-mcp-1" };
          }
          if (method === "session/set_config_option" || method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            agent.say("agy-mcp-1", {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "ready" },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        }),
    );

    const { ctx, stream } = createCtx({
      root: dir,
      includeHostMcpCall: false,
      sdkServers: ["baocode"],
      mcpServers: [
        {
          name: "baocode",
          type: "http",
          url: `http://127.0.0.1:${hungMcpServer.port}/mcp`,
        },
      ],
    });
    const timings: AgyTransportTimings = {
      mcpRequestTimeoutMs: 120,
      mcpBodyTimeoutMs: 90,
      stallAfterMs: 10_000,
      checkEveryMs: 50,
    };
    const transport = new AgyTransport(ctx, { runtime, timings });
    cleanup.push(() => transport.end());

    // Boot session so local MCP endpoint is exposed to the agent.
    transport.write({
      type: "user",
      uuid: "u-boot",
      message: { role: "user", content: [{ type: "text", text: "hi" }] },
    });
    await waitFor(() => stream.some((m) => m.type === "result"));
    expect(localEndpoint).not.toBeNull();

    const authHeader =
      localEndpoint!.headers.find((h) => h.name.toLowerCase() === "authorization")?.value ?? "";

    // 1) Headers hang -> bounded by mcpRequestTimeoutMs, returns JSON-RPC error instead of hanging forever.
    mode = "hang-headers";
    const t0 = Date.now();
    const res1 = await fetch(localEndpoint!.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: authHeader,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: {} }),
    });
    expect(Date.now() - t0).toBeLessThan(2_000);
    expect(res1.status).toBe(500);
    const json1 = (await res1.json()) as { error?: { message?: string } };
    expect(json1.error?.message).toContain("timed out");

    // 2) Body hang after 200 OK -> bounded by mcpBodyTimeoutMs.
    mode = "hang-body";
    const t1 = Date.now();
    const res2 = await fetch(localEndpoint!.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: authHeader,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call", params: {} }),
    });
    expect(Date.now() - t1).toBeLessThan(2_000);
    expect(res2.status).toBe(500);
    const json2 = (await res2.json()) as { error?: { message?: string } };
    expect(json2.error?.message).toContain("response body timed out");
  });

  test("hung host.mcpCall obeys mcpRequestTimeoutMs and aborts immediately on interrupt", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-agy-host-mcp-"));
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));

    let localEndpoint: { url: string; headers: Array<{ name: string; value: string }> } | null =
      null;
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1 };
          if (method === "session/new") {
            const servers = params.mcpServers as Array<{
              name: string;
              url: string;
              headers: Array<{ name: string; value: string }>;
            }>;
            const entry = servers.find((s) => s.name === "baocode");
            if (entry) localEndpoint = { url: entry.url, headers: entry.headers };
            return { sessionId: "agy-mcp-2" };
          }
          if (method === "session/set_config_option" || method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            return new Promise(() => {});
          }
          return {};
        }),
    );

    const { ctx, stream } = createCtx({
      root: dir,
      sdkServers: ["baocode"],
      // Deliberately never resolves.
      onMcpCall: () => new Promise(() => {}),
    });
    const transport = new AgyTransport(ctx, {
      runtime,
      timings: {
        mcpRequestTimeoutMs: 120,
        stallAfterMs: 60_000,
        waitingStallAfterMs: 60_000,
        cancelGraceMs: 40,
        checkEveryMs: 25,
      },
    });
    cleanup.push(() => transport.end());

    transport.write({
      type: "user",
      uuid: "u-hang-mcp",
      message: { role: "user", content: [{ type: "text", text: "run tool" }] },
    });
    await waitFor(() => localEndpoint !== null);

    const authHeader =
      localEndpoint!.headers.find((h) => h.name.toLowerCase() === "authorization")?.value ?? "";

    // 1) Hung host.mcpCall times out cleanly at mcpRequestTimeoutMs.
    const t0 = Date.now();
    const res1 = await fetch(localEndpoint!.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: authHeader,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 10, method: "tools/call", params: {} }),
    });
    expect(Date.now() - t0).toBeLessThan(2_000);
    expect(res1.status).toBe(500);
    const json1 = (await res1.json()) as { error?: { message?: string } };
    expect(json1.error?.message).toContain("timed out");

    // 2) Interrupt aborts in-flight MCP immediately and cancels the turn.
    const pendingFetch = fetch(localEndpoint!.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: authHeader,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 11, method: "tools/call", params: {} }),
    });
    await Bun.sleep(20);
    transport.write({
      type: "control_request",
      request_id: "int-1",
      request: { subtype: "interrupt" },
    });
    const res2 = await pendingFetch;
    expect(res2.status).toBe(500);
    const json2 = (await res2.json()) as { error?: { message?: string } };
    expect(json2.error?.message).toContain("cancelled");
    await waitFor(() => stream.some((m) => m.type === "result"));
  });

  test("stuck running tool hits waitingStallAfterMs while human approval still pauses watchdog", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-agy-waiting-stall-"));
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));

    // Case A: Running tool call stalls forever -> bounded by waitingStallAfterMs.
    const stuckToolRuntime = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method) => {
          if (method === "initialize") return { protocolVersion: 1 };
          if (method === "session/new") return { sessionId: "agy-tool-1" };
          if (method === "session/set_config_option" || method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            agent.say("agy-tool-1", {
              sessionUpdate: "tool_call",
              toolCallId: "tc-stuck",
              title: "Bash",
              kind: "execute",
              status: "in_progress",
              rawInput: { command: "sleep 99999" },
            });
            return new Promise(() => {});
          }
          return {};
        }),
    );

    const ctxA = createCtx({ root: dir });
    const transportA = new AgyTransport(ctxA.ctx, {
      runtime: stuckToolRuntime,
      timings: {
        stallAfterMs: 80,
        waitingStallAfterMs: 160,
        checkEveryMs: 20,
        sleepToleranceMs: 2_000,
        cancelGraceMs: 40,
      },
    });
    cleanup.push(() => transportA.end());

    const t0 = Date.now();
    transportA.write({
      type: "user",
      uuid: "u-stuck-tool",
      message: { role: "user", content: [{ type: "text", text: "run forever" }] },
    });
    await waitFor(() => ctxA.stream.some((m) => m.type === "result"));
    const elapsed = Date.now() - t0;
    // Must wait past stallAfterMs(80ms) and fire around waitingStallAfterMs(160ms).
    expect(elapsed).toBeGreaterThanOrEqual(130);
    expect(elapsed).toBeLessThan(2_000);
    const resA = ctxA.stream.find((m) => m.type === "result")!;
    expect(resA.is_error).toBe(true);
    expect(resA.result).toBe("Antigravity stopped answering, and was restarted.");
    expect(stuckToolRuntime.started[0].ended).toBe(true);

    // Case B: Pending human approval pauses watchdog longer than waitingStallAfterMs without false stall.
    const approvalRuntime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method) => {
          if (method === "initialize") return { protocolVersion: 1 };
          if (method === "session/new") return { sessionId: "agy-app-1" };
          if (method === "session/set_config_option" || method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            await agent.ask("session/request_permission", {
              sessionId: "agy-app-1",
              toolCall: { toolCallId: "tc-perm", title: "Run cmd", kind: "execute" },
              options: [
                { optionId: "allow", name: "Allow", kind: "allow_once" },
                { optionId: "deny", name: "Deny", kind: "reject_once" },
              ],
            });
            agent.say("agy-app-1", {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "human-approved" },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        }),
    );

    const ctxB = createCtx({ root: dir });
    const transportB = new AgyTransport(ctxB.ctx, {
      runtime: approvalRuntime,
      timings: {
        stallAfterMs: 80,
        waitingStallAfterMs: 120,
        checkEveryMs: 20,
        sleepToleranceMs: 2_000,
        cancelGraceMs: 40,
      },
    });
    cleanup.push(() => transportB.end());

    let permReqId: string | null = null;
    ctxB.onStream((msg) => {
      if (
        msg.type === "control_request" &&
        (msg.request as Record<string, unknown> | undefined)?.subtype === "can_use_tool"
      ) {
        permReqId = msg.request_id as string;
      }
    });

    transportB.write({
      type: "user",
      uuid: "u-human",
      message: { role: "user", content: [{ type: "text", text: "ask me" }] },
    });
    await waitFor(() => permReqId !== null);
    // Hold approval for 240ms (> both stallAfterMs=80 and waitingStallAfterMs=120).
    await Bun.sleep(240);
    transportB.write({
      type: "control_response",
      response: {
        subtype: "success",
        request_id: permReqId,
        response: { behavior: "allow" },
      },
    });
    await waitFor(() => ctxB.stream.some((m) => m.type === "result"));
    const resB = ctxB.stream.find((m) => m.type === "result")!;
    expect(resB.is_error).toBe(false);
    expect(approvalRuntime.started[0].ended).toBe(false);
  });

  test("running background command suspends watchdog until it finishes, then catches subsequent stall", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-agy-bg-wait-"));
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));
    const sid = "agy-bg-wait-1";

    let fakeAgent: FakeAcpTransport | null = null;
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method) => {
          fakeAgent = agent;
          if (method === "initialize") return { protocolVersion: 1 };
          if (method === "session/new") return { sessionId: sid };
          if (method === "session/set_config_option" || method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "tc-bg-watch",
              title: "Watch release build",
              kind: "execute",
              status: "in_progress",
              rawInput: {
                CommandLine: "gh run watch 51732399234",
                toolSummary: "Watch Release build run 51732399234",
              },
              content: [
                {
                  type: "content",
                  content: {
                    text: `Tool is running as a background task with task id: ${sid}/task-445`,
                  },
                },
              ],
            });
            return new Promise(() => {});
          }
          return {};
        }),
    );

    const ctx = createCtx({ root: dir });
    const transport = new AgyTransport(ctx.ctx, {
      runtime,
      timings: {
        stallAfterMs: 90,
        waitingStallAfterMs: 140,
        backgroundStallAfterMs: 140,
        checkEveryMs: 20,
        sleepToleranceMs: 2_000,
        cancelGraceMs: 40,
        bgTaskPollIntervalMs: 20,
      },
    });
    cleanup.push(() => transport.end());

    transport.write({
      type: "user",
      uuid: "u-watch",
      message: { role: "user", content: [{ type: "text", text: "watch release" }] },
    });

    await waitFor(() =>
      ctx.stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_started" &&
          m.task_type === "local_bash",
      ),
    );

    // Silent past both stallAfterMs (90ms) and waitingStallAfterMs (140ms):
    // must NOT false-stall while background command is running.
    await Bun.sleep(260);
    expect(ctx.stream.some((m) => m.type === "result")).toBe(false);
    expect(runtime.started[0].ended).toBe(false);

    // Complete the background command; session/prompt still hangs without ending -> watchdog catches it.
    fakeAgent!.say(sid, {
      sessionUpdate: "tool_call_update",
      toolCallId: "tc-bg-watch",
      status: "completed",
      content: [{ type: "content", content: { text: "Build succeeded" } }],
    });

    await waitFor(() => ctx.stream.some((m) => m.type === "result"));
    const res = ctx.stream.find((m) => m.type === "result")!;
    expect(res.is_error).toBe(true);
    expect(res.result).toBe("Antigravity stopped answering, and was restarted.");
  });
});
