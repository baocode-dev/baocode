import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const RUNNER_TS = resolve(HERE, "..", "src", "runner.ts");
const SDK_TS = resolve(HERE, "..", "..", "sdk", "src", "index.ts");
const ACP_TS = resolve(HERE, "..", "..", "acp", "src", "index.ts");

const tempDirs: string[] = [];

function makeTempDir(prefix = "baocode-host-test-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

interface RpcMessage {
  jsonrpc?: string;
  id?: string | number | null;
  method?: string;
  params?: unknown;
  result?: unknown;
  error?: { code: number; message: string; data?: unknown };
}

class RunnerHarness {
  readonly proc: ReturnType<typeof Bun.spawn>;
  readonly notifications: Array<{ method: string; params: unknown }> = [];
  readonly rawStdoutLines: string[] = [];
  stderrText = "";
  private readonly pending = new Map<
    number,
    { resolve: (v: unknown) => void; reject: (e: unknown) => void }
  >();
  private readonly stdin: {
    write(d: string | Uint8Array): unknown;
    flush?(): void;
    end?(): void;
  };
  private nextId = 0;
  private readonly hostHandler?: (
    method: string,
    params: unknown,
  ) => Promise<unknown> | unknown;

  constructor(opts: {
    runnerPath?: string;
    pluginDir: string;
    entry: string;
    sdkPath?: string;
    acpPath?: string;
    env?: Record<string, string>;
    onHostRequest?: (method: string, params: unknown) => Promise<unknown> | unknown;
  }) {
    this.hostHandler = opts.onHostRequest;
    const args = [
      process.execPath,
      "run",
      opts.runnerPath ?? RUNNER_TS,
      "--plugin",
      opts.pluginDir,
      "--entry",
      opts.entry,
    ];
    if (opts.sdkPath) args.push("--sdk", opts.sdkPath);
    if (opts.acpPath) args.push("--acp", opts.acpPath);

    this.proc = Bun.spawn(args, {
      cwd: opts.pluginDir,
      ...(opts.env ? { env: opts.env } : {}),
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
    });
    this.stdin = this.proc.stdin as typeof this.stdin;

    void this.readStdout(this.proc.stdout as ReadableStream<Uint8Array>);
    void this.readStderr(this.proc.stderr as ReadableStream<Uint8Array>);
  }

  request(method: string, params?: unknown): Promise<unknown> {
    const id = ++this.nextId;
    return new Promise((resolvePromise, rejectPromise) => {
      this.pending.set(id, { resolve: resolvePromise, reject: rejectPromise });
      this.writeRaw(
        `${JSON.stringify({ jsonrpc: "2.0", id, method, params: params ?? {} })}\n`,
      );
    });
  }

  notify(method: string, params?: unknown): void {
    this.writeRaw(
      `${JSON.stringify({ jsonrpc: "2.0", method, params: params ?? {} })}\n`,
    );
  }

  writeRaw(chunk: string | Uint8Array): void {
    this.stdin.write(chunk);
    this.stdin.flush?.();
  }

  closeStdin(): void {
    this.stdin.end?.();
  }

  private async readStdout(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder();
    let buf = "";
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buf += decoder.decode(value, { stream: true });
        let idx = buf.indexOf("\n");
        while (idx !== -1) {
          const line = buf.slice(0, idx).replace(/\r$/, "");
          buf = buf.slice(idx + 1);
          if (line.length > 0) this.onLine(line);
          idx = buf.indexOf("\n");
        }
      }
      buf += decoder.decode();
      if (buf.trim().length > 0) this.onLine(buf.trim());
    } finally {
      reader.releaseLock();
      for (const [, p] of this.pending) {
        p.reject(new Error(`Runner exited prematurely. stderr:\n${this.stderrText}`));
      }
      this.pending.clear();
    }
  }

  private async readStderr(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder();
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        this.stderrText += decoder.decode(value, { stream: true });
      }
      this.stderrText += decoder.decode();
    } finally {
      reader.releaseLock();
    }
  }

  private onLine(line: string): void {
    this.rawStdoutLines.push(line);
    const msg = JSON.parse(line) as RpcMessage;
    if (typeof msg.method === "string") {
      if (msg.id === undefined || msg.id === null) {
        this.notifications.push({ method: msg.method, params: msg.params });
      } else {
        void (async () => {
          try {
            const result = this.hostHandler
              ? await this.hostHandler(msg.method!, msg.params)
              : { ok: true };
            this.writeRaw(
              `${JSON.stringify({ jsonrpc: "2.0", id: msg.id, result })}\n`,
            );
          } catch (err) {
            this.writeRaw(
              `${JSON.stringify({
                jsonrpc: "2.0",
                id: msg.id,
                error: { code: -32603, message: String(err) },
              })}\n`,
            );
          }
        })();
      }
      return;
    }
    if (typeof msg.id === "number") {
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      if (msg.error) {
        p.reject(Object.assign(new Error(msg.error.message), { code: msg.error.code }));
      } else {
        p.resolve(msg.result);
      }
    }
  }
}

describe("kernels/host runner", () => {
  test("preserves verified MCP host binding through real session dispatch", async () => {
    const dir = makeTempDir();
    const statusUrl = pathToFileURL(resolve(HERE, "../../plugins/codex/src/mcp_status.ts")).href;
    const callsFile = join(dir, "calls.jsonl");
    const endpointFile = join(dir, "endpoint.txt");
    const injected = "http://127.0.0.1:8123/mcp/secure";
    writeFileSync(endpointFile, injected);
    writeFileSync(join(dir, "index.mjs"), `
      import { appendFileSync, readFileSync } from "node:fs";
      import { CodexMcpStatus } from ${JSON.stringify(statusUrl)};
      export default {
        createSession(ctx) {
          const client = {
            async request(method, params) {
              appendFileSync(${JSON.stringify(callsFile)}, JSON.stringify({ method, params }) + "\\n");
              return method === "mcpServerStatus/list" ? { data: [{
                name: "secure", environmentId: null,
                httpUrl: readFileSync(${JSON.stringify(endpointFile)}, "utf8"),
                runtimeStatus: "connected", tools: { read: {} },
              }] } : {};
            },
          };
          const status = new CodexMcpStatus(ctx, client, {
            serverKeys: new Map([["secure", "secure"]]),
            serverUrls: new Map([["secure", ${JSON.stringify(injected)}]]),
          }, () => "main", () => ctx.emit);
          return {
            mcp: (params) => status.action(params),
            dispose: () => status.dispose(),
          };
        },
      };
    `);
    const harness = new RunnerHarness({ pluginDir: dir, entry: "./index.mjs", sdkPath: SDK_TS });
    try {
      await harness.request("initialize", {});
      await harness.request("session/create", { instanceId: "mcp-login" });
      const authenticated = await harness.request("session/mcp", {
        instanceId: "mcp-login", action: "authenticate", name: "secure",
      }) as { result: { hostBindingId: string } };
      expect(authenticated).toEqual({
        ok: true, url: null, result: { hostServer: "secure", hostBindingId: expect.any(String) },
      });
      const recovered = await harness.request("session/mcp", {
        instanceId: "mcp-login", action: "reconnect", name: "secure",
        hostBindingId: authenticated.result.hostBindingId,
      });
      expect(recovered).toMatchObject({
        ok: true, servers: [{ name: "secure", status: "connected", tools: ["read"] }],
        result: { ok: true, reloadedAll: true },
      });
      expect(await harness.request("session/mcp", {
        instanceId: "mcp-login", action: "reconnect", name: "secure", hostBindingId: "stale",
      })).toEqual({ ok: true, result: { bindingChanged: true } });
      for (const invalid of [1, null, "", false, {}]) {
        const error = await harness.request("session/mcp", {
          instanceId: "mcp-login", action: "reconnect", name: "secure", hostBindingId: invalid,
        }).then(() => null, (error) => error);
        expect(error).toMatchObject({ code: -32602 });
      }
      writeFileSync(endpointFile, "https://native.example/mcp");
      expect(await harness.request("session/mcp", {
        instanceId: "mcp-login", action: "reconnect", name: "secure",
        hostBindingId: authenticated.result.hostBindingId,
      })).toEqual({ ok: true, result: { bindingChanged: true } });
      const calls = readFileSync(callsFile, "utf8").trim().split("\n").map((line) => JSON.parse(line));
      expect(calls.filter(({ method }) => method === "config/mcpServer/reload")).toHaveLength(1);
      expect(calls.filter(({ method, params }) => method === "mcpServerStatus/list" && params.serverName))
        .toHaveLength(3);
      expect(JSON.stringify([authenticated, recovered, harness.notifications])).not.toContain(injected);
      await harness.request("shutdown");
      expect(await harness.proc.exited).toBe(0);
    } finally {
      harness.proc.kill();
      await harness.proc.exited;
    }
  });

  test("loads TypeScript ESM plugin via Bun.plugin, isolates console/stdout, and runs bidirectional RPC", async () => {
    const dir = makeTempDir();
    const entry = join(dir, "index.ts");
    const markerFile = join(dir, "shutdown.txt");
    writeFileSync(
      entry,
      `
      import { writeFileSync } from "node:fs";
      import { defineKernel, PROTOCOL_VERSION } from "@baocode/kernel-sdk";
      import { createAcpKernel } from "@baocode/kernel-acp";

      console.log("noisy-console-log");
      console.warn("noisy-console-warn");
      process.stdout.write("noisy-raw-stdout\\n");

      let configUpdates = 0;

      export default defineKernel({
        capabilities: ["model", "rewind", "queue", "mcp", "catalog", "suggestFiles", "fork"],
        async initialize(ctx) {
          ctx.onConfigUpdated(() => { configUpdates++; });
          ctx.log("info", "initialized", { proto: PROTOCOL_VERSION, hasAcp: typeof createAcpKernel === "function" });
          return {
            capabilities: ["model", "rewind", "queue", "mcp", "catalog", "suggestFiles", "fork"],
            descriptorOverrides: { label: "Custom Label" },
          };
        },
        async shutdown() {
          writeFileSync(${JSON.stringify(markerFile)}, "shutdown-ok");
        },
        async checkHealth() {
          return { status: "ready", version: "1.2.3" };
        },
        catalog: {
          async projects() {
            return [{ path: "/proj", sessions: [{ id: "s1", title: "One", updatedAt: 100, cwd: "/proj" }] }];
          },
          async moveSessions() { return 2; },
        },
        createSession(ctx) {
          ctx.emit.health({ status: "ready" });
          return {
            async send(turn, emit) {
              emit.turnStarted(turn.id);
              await ctx.beforeEdit("/proj/a.ts");
              await ctx.afterEdit("/proj/a.ts");
              const openedFalse = await ctx.host.openUrl("https://deny.example");
              const openedTrue = await ctx.host.openUrl("https://allow.example");
              emit.assistantStart(turn.id + ":r");
              emit.textDelta(turn.id + ":r", 0, \`echo:\${turn.text}:cfg=\${configUpdates}:o=\${openedFalse}/\${openedTrue}\`);
              emit.assistantDone(turn.id + ":r");
              emit.turnEnded(turn.id);
            },
            async select(kind, id) {
              ctx.emit.state({ fallbackModel: kind === "endFallback" && id === "" ? null : id });
            },
            async suggestFiles(q) {
              return [q + ".ts", { path: q + ".md" }];
            },
            async rewind() { return true; },
            async fork({ title }) { return { id: "fork1", title, updatedAt: 200, cwd: "/proj" }; },
            async cancelQueued() { return true; },
            async mcp({ action }) {
              if (action === "authenticate") return "https://auth.example";
              return [{ name: "fs", status: "connected" }];
            },
            async dispose() {},
          };
        },
      });
      `,
    );

    const hostCalls: Array<{ method: string; params: unknown }> = [];
    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      onHostRequest(method, params) {
        hostCalls.push({ method, params });
        if (method === "host/openUrl") {
          const url = (params as { url: string }).url;
          return { opened: url.includes("allow") };
        }
        return { ok: true };
      },
    });

    const init = (await harness.request("initialize", {
      protocolVersion: 1,
      appVersion: "0.9.0",
      config: { k: "v" },
      secrets: { token: "shh" },
      proxyEnv: { HTTP_PROXY: "http://127.0.0.1:8080" },
    })) as Record<string, unknown>;
    expect(init.protocolVersion).toBe(2);
    expect(init.hasCatalog).toBe(true);
    expect(init.descriptorOverrides).toEqual({ label: "Custom Label" });

    expect(await harness.request("plugin/checkHealth")).toEqual({
      status: "ready",
      version: "1.2.3",
    });
    expect(await harness.request("plugin/configUpdated", { config: { k: "v2" } })).toEqual({
      ok: true,
    });
    expect(await harness.request("catalog/projects")).toEqual({
      projects: [{ path: "/proj", sessions: [{ id: "s1", title: "One", updatedAt: 100, cwd: "/proj" }] }],
    });
    expect(await harness.request("catalog/sessionsIn", { cwd: "/proj" })).toEqual({
      sessions: [{ id: "s1", title: "One", updatedAt: 100, cwd: "/proj" }],
    });
    expect(await harness.request("catalog/moveSessions", { from: "/a", to: "/b" })).toEqual({
      moved: 2,
    });

    await harness.request("session/create", { instanceId: "i1", cwd: "/proj" });
    await harness.request("session/send", {
      instanceId: "i1",
      turn: { id: "t1", text: "hello" },
    });

    // Empty string id for endFallback
    expect(
      await harness.request("session/select", {
        instanceId: "i1",
        kind: "endFallback",
        id: "",
      }),
    ).toEqual({ ok: true });
    expect(
      await harness.request("session/suggestFiles", { instanceId: "i1", query: "app" }),
    ).toEqual({ files: ["app.ts", "app.md"] });
    expect(
      await harness.request("session/rewind", {
        instanceId: "i1",
        itemId: "t1",
        index: 0,
        turns: 1,
      }),
    ).toEqual({ rewound: true });
    expect(
      await harness.request("session/fork", { instanceId: "i1", title: "Branch" }),
    ).toEqual({ session: { id: "fork1", title: "Branch", updatedAt: 200, cwd: "/proj" } });
    expect(
      await harness.request("session/cancelQueued", { instanceId: "i1", turnId: "q1" }),
    ).toEqual({ cancelled: true });
    expect(
      await harness.request("session/mcp", {
        instanceId: "i1",
        action: "authenticate",
        name: "fs",
      }),
    ).toEqual({ ok: true, url: "https://auth.example", result: "https://auth.example" });
    expect(
      await harness.request("session/mcp", { instanceId: "i1", action: "refresh" }),
    ).toEqual({
      ok: true,
      servers: [{ name: "fs", status: "connected" }],
      result: [{ name: "fs", status: "connected" }],
    });

    expect(hostCalls).toEqual([
      { method: "host/beforeEdit", params: { instanceId: "i1", path: "/proj/a.ts" } },
      { method: "host/afterEdit", params: { instanceId: "i1", path: "/proj/a.ts" } },
      { method: "host/openUrl", params: { url: "https://deny.example" } },
      { method: "host/openUrl", params: { url: "https://allow.example" } },
    ]);

    const deltaNotif = harness.notifications.find(
      (n) =>
        n.method === "session/event" &&
        (n.params as { event: { type: string } }).event.type === "textDelta",
    );
    expect((deltaNotif?.params as { event: { text: string } }).event.text).toBe(
      "echo:hello:cfg=1:o=false/true",
    );

    // Every single stdout line must be valid JSON (no leaked logs!)
    for (const line of harness.rawStdoutLines) {
      expect(() => JSON.parse(line)).not.toThrow();
    }

    await harness.request("shutdown");
    const exitCode = await harness.proc.exited;
    expect(exitCode).toBe(0);
    expect(harness.stderrText).toContain("noisy-console-log");
    expect(harness.stderrText).toContain("noisy-console-warn");
    expect(harness.stderrText).toContain("noisy-raw-stdout");
    expect(readFileSync(markerFile, "utf-8")).toBe("shutdown-ok");
  });

  test("loads plain SDK-less JS ESM plugin and CJS plugin with require(@baocode/kernel-sdk)", async () => {
    const esmDir = makeTempDir();
    writeFileSync(
      join(esmDir, "index.mjs"),
      `
      export default {
        createSession() {
          return {
            send(turn, emit) {
              emit.turnStarted(turn.id);
              emit.assistantDone(turn.id + ":r", "esm-plain:" + turn.text);
              emit.turnEnded(turn.id);
            },
          };
        },
      };
      `,
    );

    const esm = new RunnerHarness({
      pluginDir: esmDir,
      entry: "./index.mjs",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    await esm.request("initialize", {});
    await esm.request("session/create", { instanceId: "e1" });
    await esm.request("session/send", { instanceId: "e1", turn: { id: "t1", text: "ok" } });
    const esmDone = esm.notifications.find(
      (n) =>
        n.method === "session/event" &&
        (n.params as { event: { type: string } }).event.type === "itemCompleted",
    );
    expect((esmDone?.params as { event: { item: { text: string } } }).event.item.text).toBe(
      "esm-plain:ok",
    );
    await esm.request("shutdown");
    expect(await esm.proc.exited).toBe(0);

    const cjsDir = makeTempDir();
    writeFileSync(
      join(cjsDir, "index.cjs"),
      `
      const { defineKernel, PROTOCOL_VERSION } = require("@baocode/kernel-sdk");
      module.exports = defineKernel({
        createSession() {
          return {
            send(turn, emit) {
              emit.turnStarted(turn.id);
              emit.assistantDone(turn.id + ":r", "cjs-v" + PROTOCOL_VERSION + ":" + turn.text);
              emit.turnEnded(turn.id);
            },
          };
        },
      });
      `,
    );

    const cjs = new RunnerHarness({
      pluginDir: cjsDir,
      entry: "./index.cjs",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    await cjs.request("initialize", {});
    await cjs.request("session/create", { instanceId: "c1" });
    await cjs.request("session/send", { instanceId: "c1", turn: { id: "t1", text: "hi" } });
    const cjsDone = cjs.notifications.find(
      (n) =>
        n.method === "session/event" &&
        (n.params as { event: { type: string } }).event.type === "itemCompleted",
    );
    expect((cjsDone?.params as { event: { item: { text: string } } }).event.item.text).toBe(
      "cjs-v2:hi",
    );
    await cjs.request("shutdown");
    expect(await cjs.proc.exited).toBe(0);
  });

  test("handles chunked UTF-8 lines, large payloads, $/cancel, and stdin EOF cleanup", async () => {
    const dir = makeTempDir();
    const disposedMarker = join(dir, "disposed.txt");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { writeFileSync } from "node:fs";
      export default {
        createSession() {
          return {
            async send(turn, emit) {
              if (turn.text === "slow") {
                await new Promise((r) => setTimeout(r, 5000));
                return;
              }
              emit.turnStarted(turn.id);
              emit.assistantDone(turn.id + ":r", "len=" + turn.text.length);
              emit.turnEnded(turn.id);
            },
            async dispose() {
              writeFileSync(${JSON.stringify(disposedMarker)}, "disposed-on-eof");
            },
          };
        },
      };
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });

    // Split a multi-byte UTF-8 initialize frame across arbitrary tiny chunks.
    const initBytes = new TextEncoder().encode(
      `${JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { locale: "zh-CN-你好" } })}\n`,
    );
    const initPromise = new Promise<void>((resolveInit) => {
      const check = setInterval(() => {
        if (harness.rawStdoutLines.length >= 1) {
          clearInterval(check);
          resolveInit();
        }
      }, 10);
    });
    for (let i = 0; i < initBytes.length; i += 3) {
      harness.writeRaw(initBytes.slice(i, i + 3));
    }
    await initPromise;
    expect(JSON.parse(harness.rawStdoutLines[0]).result.protocolVersion).toBe(2);

    await harness.request("session/create", { instanceId: "s1" });

    // Large payload (~256 KB)
    const bigText = "A".repeat(256 * 1024);
    await harness.request("session/send", {
      instanceId: "s1",
      turn: { id: "big", text: bigText },
    });
    const bigDone = harness.notifications.find(
      (n) =>
        n.method === "session/event" &&
        (n.params as { event: { id?: string } }).event.id === "big:r",
    );
    expect((bigDone?.params as { event: { item: { text: string } } }).event.item.text).toBe(
      `len=${256 * 1024}`,
    );

    // Multi-megabyte line split into small chunks with CRLF split across boundary
    const hugeLen = 4 * 1024 * 1024;
    const hugeFrame = JSON.stringify({
      jsonrpc: "2.0",
      id: "huge",
      method: "session/send",
      params: { instanceId: "s1", turn: { id: "huge", text: "B".repeat(hugeLen) } },
    });
    for (let i = 0; i < hugeFrame.length; i += 16 * 1024) {
      harness.writeRaw(hugeFrame.slice(i, i + 16 * 1024));
    }
    harness.writeRaw("\r");
    harness.writeRaw("\n");
    const findHuge = () =>
      harness.notifications.find(
        (n) => n.method === "session/event" && (n.params as { event: { id?: string } }).event.id === "huge:r",
      );
    for (let t = 0; t < 500 && !findHuge(); t++) await new Promise((r) => setTimeout(r, 10));
    expect((findHuge()?.params as { event: { item: { text: string } } }).event.item.text).toBe(`len=${hugeLen}`);

    // $/cancel an in-flight slow request
    const slowPromise = harness.request("session/send", {
      instanceId: "s1",
      turn: { id: "slow", text: "slow" },
    });
    // The slow request is id 4 (ids 1..3 used above by harness: wait, harness started at 0, so id 3).
    harness.notify("$/cancel", { id: 3 });
    await expect(slowPromise).rejects.toMatchObject({ code: -32800 });

    // Stdin EOF triggers dispose and exits 0
    harness.closeStdin();
    expect(await harness.proc.exited).toBe(0);
    expect(readFileSync(disposedMarker, "utf-8")).toBe("disposed-on-eof");
  });

  test("returns RPC error on unserializable result and disposes session created during shutdown", async () => {
    const dir = makeTempDir();
    const lateDisposed = join(dir, "late-disposed.txt");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { writeFileSync } from "node:fs";
      export default {
        async checkHealth() {
          const circular: Record<string, unknown> = {};
          circular.self = circular;
          return circular;
        },
        async createSession() {
          await new Promise((r) => setTimeout(r, 40));
          return {
            send() {},
            dispose() {
              writeFileSync(${JSON.stringify(lateDisposed)}, "disposed-late");
            },
          };
        },
        async shutdown() {
          await new Promise((r) => setTimeout(r, 100));
        },
      };
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });

    await harness.request("initialize", {});
    await expect(harness.request("plugin/checkHealth")).rejects.toMatchObject({
      code: -32603,
    });

    // Start async createSession, then trigger shutdown while createSession is still awaiting.
    const createPromise = harness.request("session/create", { instanceId: "late" });
    await new Promise((r) => setTimeout(r, 10));
    const shutdownPromise = harness.request("shutdown");
    await expect(createPromise).rejects.toMatchObject({ code: -32603 });
    await shutdownPromise;
    expect(await harness.proc.exited).toBe(0);
    expect(readFileSync(lateDisposed, "utf-8")).toBe("disposed-late");

    // Also test BigInt serialization error
    const dir2 = makeTempDir();
    writeFileSync(
      join(dir2, "index.ts"),
      `
      export default {
        async checkHealth() { return { count: 1n }; },
        createSession() { return { send() {} }; },
      };
      `,
    );
    const harness2 = new RunnerHarness({
      pluginDir: dir2,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    await harness2.request("initialize", {});
    await expect(harness2.request("plugin/checkHealth")).rejects.toMatchObject({
      code: -32603,
    });
    await harness2.request("shutdown");
    expect(await harness2.proc.exited).toBe(0);
  });

  test("supports all Wire Protocol v2 RPCs, host callbacks, session/stream, and $/cancel AbortSignal", async () => {
    const dir = makeTempDir();
    const abortedMarker = join(dir, "aborted.json");
    const entry = join(dir, "index.ts");
    writeFileSync(
      entry,
      `
      import { writeFileSync } from "node:fs";
      import { defineKernel } from "@baocode/kernel-sdk";

      let warmed = false;
      const forgotten: unknown[] = [];
      const abortedLog: string[] = [];
      const recordAbort = (label: string) => {
        abortedLog.push(label);
        writeFileSync(${JSON.stringify(abortedMarker)}, JSON.stringify(abortedLog));
      };

      export default defineKernel({
        capabilities: [
          "model",
          "swarm",
          "subagents",
          "quota",
          "auxiliary",
          "remote",
          "auth",
          "actions",
          "statusPanel",
          "skills",
          "mcpServers",
          "claudeStream",
        ],
        async getStatus(ctx, opts) {
          return {
            setupStage: "ready",
            account: "u***@example.com",
            version: "1.0.0",
            latestVersion: opts?.refresh ? "1.1.0" : "1.0.0",
            cards: [
              {
                id: "main",
                title: { en: "Status", zh: "状态" },
                subtitle: ctx.hostInfo.hostName ?? "local",
              },
            ],
          };
        },
        async runAction(ctx, actionId, params, signal) {
          if (actionId === "waitCancel") {
            return await new Promise((resolve) => {
              const onAbort = () => {
                recordAbort("action");
                resolve({ ok: false });
              };
              if (signal.aborted) {
                onAbort();
              } else {
                signal.addEventListener("abort", onAbort, { once: true });
              }
            });
          }
          ctx.reportActionProgress(actionId, 0.5, { en: "Halfway", zh: "完成一半" });
          const input = await ctx.promptInput({
            title: { en: "Code" },
            secret: true,
          });
          const dl = await ctx.downloadAsset({
            url: "https://example.com/a.tar.gz",
            destPath: "/remote/a.tar.gz",
            sha512: "a".repeat(128),
            allowedPrefixes: ["https://example.com/"],
          });
          const lb = await ctx.forwardLoopback(8080);
          await ctx.closeLoopback(lb.id);
          const proxy = await ctx.modelProxy?.({ prompt: false });
          const creds = await ctx.readLocalCredentials();
          const mcpRes = await ctx.mcpCall("srv", { jsonrpc: "2.0", id: 1, method: "ping" });
          const mcpScopedRes = await ctx.mcpCall("srv", { jsonrpc: "2.0", id: 2, method: "ping" }, "v2-i1");
          await ctx.setSecret("k1", "v1");
          const sec = await ctx.getSecret("k1");
          await ctx.deleteSecret("k1");
          const secAfter = await ctx.getSecret("k1");
          ctx.reportQuotaUpdated({ account: "u***@example.com", groups: [] });
          ctx.reportStatusUpdated({ setupStage: "ready", cards: [] });
          ctx.reportModelsUpdated({ models: [{ id: "m1", label: "M1" }] });
          return {
            ok: true,
            refreshStatus: true,
            data: { params, input, dl, lb, proxy, creds, mcpRes, mcpScopedRes, sec, secAfter, hostInfo: ctx.hostInfo },
          };
        },
        async getModels(_ctx, opts) {
          return {
            models: [{ id: "m1", label: opts?.refresh ? "M1 fresh" : "M1" }],
            defaultEfforts: [{ id: "medium", label: "Medium" }],
            account: "u***@example.com",
          };
        },
        async getQuota(_ctx, opts) {
          return {
            account: "u***@example.com",
            updatedAt: opts?.refresh ? 200 : 100,
            groups: [
              {
                name: { en: "Primary" },
                buckets: [
                  {
                    id: "b1",
                    window: "5h",
                    name: { en: "5-hour" },
                    remainingFraction: 0.75,
                    resetTime: "2026-12-17T00:00:00Z",
                  },
                ],
              },
            ],
          };
        },
        async auxiliaryPrompt(_ctx, params, signal) {
          if (params.prompt === "hang") {
            return await new Promise((resolve) => {
              const onAbort = () => {
                recordAbort("aux");
                resolve({ text: "" });
              };
              if (signal.aborted) {
                onAbort();
              } else {
                signal.addEventListener("abort", onAbort, { once: true });
              }
            });
          }
          return {
            text: "aux:" + params.prompt + ":" + (params.model ?? "") + ":" + (params.maxTokens ?? 0),
            usage: { inputTokens: 10, outputTokens: 5 },
          };
        },
        async forgetSession(_ctx, params) {
          forgotten.push(params);
        },
        async syncCredentials() {
          return { changed: true, switched: false, account: "u@example.com", fingerprint: "fp1" };
        },
        warm() {
          warmed = true;
        },
        async restoreSwarm(_ctx, params) {
          return { sessionId: params.sessionId, remoteSessionId: params.remoteSessionId, workers: [] };
        },
        async readSwarmTranscript(_ctx, params) {
          return [{ conversationId: params.conversationId, step: 1 }];
        },
        async exportLocalCredentials() {
          return { token: "local-tok", warmed, forgotten };
        },
        createSession(ctx) {
          const configs: Array<[string, unknown]> = [];
          ctx.emitStream({ type: "system", subtype: "init", session_id: ctx.sessionId });
          ctx.emit.stream({
            type: "meta",
            mcpCount: ctx.mcpServers.length,
            sdkServers: ctx.sdkServers,
            briefFiles: ctx.brief?.files.length ?? 0,
            briefSkills: ctx.brief?.skills.length ?? 0,
            briefText: ctx.brief?.text,
            briefAutoMemoryDir: ctx.brief?.autoMemoryDir,
            persist: ctx.persist,
            approvesAll: ctx.approvesAll,
            autocompact: ctx.autocompact,
            permissionMode: ctx.permissionMode,
            effort: ctx.effort,
            fast: ctx.fast,
            thinking: ctx.thinking,
            model: ctx.model,
            handoffDir: ctx.handoffDir,
            isRemote: ctx.hostInfo.isRemote,
            switches: ctx.switches,
          });
          ctx.host.storeNote(ctx.instanceId, { type: "custom-title", customTitle: "Hello" });
          ctx.host.storeNote(ctx.instanceId, { type: "user", text: "hi" }, "append");
          return {
            send() {},
            async contextUsage() {
              const first = await ctx.host.readStoreChain(ctx.instanceId);
              const second = await ctx.host.readStoreChain(ctx.instanceId, {
                knownLeaf: first.leaf,
                knownLength: first.chain.length,
              });
              return {
                used: first.chain.length,
                file: first.file,
                leaf: first.leaf,
                extrasCount: Array.isArray(first.extras) ? first.extras.length : -1,
                secondUnchanged: second.unchanged === true,
              };
            },
            async rawControl(subtype, request, requestId) {
              if (subtype === "void") return;
              return { subtype, request, requestId, configs };
            },
            async rawMessage(message) {
              ctx.emitStream({ type: "echo", message });
            },
            setConfig(key, value) {
              configs.push([key, value]);
            },
          };
        },
      });
      `,
    );

    const secrets = new Map<string, string>();
    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      onHostRequest(method, params) {
        const p = (params ?? {}) as Record<string, unknown>;
        switch (method) {
          case "host/promptInput":
            return { value: "otp-123" };
          case "host/downloadAsset":
            return { path: p.destPath, size: 1024 };
          case "host/forwardLoopback":
            return { localPort: 18080, id: "lb-1" };
          case "host/closeLoopback":
            return {};
          case "host/modelProxy":
            return {
              proxy: {
                baseUrl: "http://127.0.0.1:43123",
                token: "bcplg_testtoken",
                providers: [
                  {
                    id: "openai",
                    name: "OpenAI",
                    protocol: "openaiChat",
                    baseUrl: "http://127.0.0.1:43123/p/openai",
                    models: ["gpt-5"],
                  },
                ],
              },
            };
          case "host/readLocalCredentials":
            return { credentials: { refresh: "r1" } };
          case "host/mcpCall":
            return {
              response: {
                jsonrpc: "2.0",
                id: (p.message as { id: number }).id,
                result: { pong: true, instanceId: p.instanceId ?? null, hasInstanceId: "instanceId" in p },
              },
            };
          case "host/getSecret":
            return { value: secrets.get(String(p.key)) ?? null };
          case "host/setSecret":
            secrets.set(String(p.key), String(p.value));
            return {};
          case "host/deleteSecret":
            secrets.delete(String(p.key));
            return {};
          case "host/readStoreChain":
            if (p.knownLength === 2 && p.knownLeaf === "u2") {
              return {
                unchanged: true,
                file: "/tmp/s.jsonl",
                sessionId: "sess-abc",
                leaf: "u2",
              };
            }
            return {
              chain: [{ uuid: "u1" }, { uuid: "u2" }],
              extras: [{ type: "custom-title", customTitle: "Hello" }],
              file: "/tmp/s.jsonl",
              sessionId: "sess-abc",
              leaf: "u2",
            };
          default:
            return { ok: true };
        }
      },
    });

    // Reject unsupported protocolVersion
    await expect(
      harness.request("initialize", { protocolVersion: 99 }),
    ).rejects.toMatchObject({ code: -32602 });

    const init = (await harness.request("initialize", {
      protocolVersion: 2,
      appVersion: "2.0.0",
      platform: "linux",
      arch: "x64",
      hostInfo: {
        isRemote: true,
        hostName: "devbox",
        platform: "linux",
        arch: "x64",
      },
    })) as Record<string, unknown>;
    expect(init.protocolVersion).toBe(2);

    expect(await harness.request("plugin/warm")).toEqual({ ok: true });
    expect(
      await harness.request("plugin/forgetSession", {
        sessionId: "s1",
        remoteSessionId: "r1",
      }),
    ).toEqual({ ok: true });
    expect(await harness.request("plugin/status", { refresh: true })).toMatchObject({
      setupStage: "ready",
      latestVersion: "1.1.0",
      cards: [{ id: "main", subtitle: "devbox" }],
    });
    expect(await harness.request("plugin/models", { refresh: true })).toMatchObject({
      models: [{ id: "m1", label: "M1 fresh" }],
    });
    expect(await harness.request("plugin/quota", { refresh: true })).toMatchObject({
      updatedAt: 200,
    });
    expect(await harness.request("plugin/syncCredentials")).toEqual({
      changed: true,
      switched: false,
      account: "u@example.com",
      fingerprint: "fp1",
    });
    expect(
      await harness.request("plugin/restoreSwarm", {
        sessionId: "s1",
        remoteSessionId: "r1",
      }),
    ).toEqual({
      snapshot: { sessionId: "s1", remoteSessionId: "r1", workers: [] },
    });
    expect(
      await harness.request("plugin/readSwarmTranscript", { conversationId: "c1" }),
    ).toEqual({
      steps: [{ conversationId: "c1", step: 1 }],
    });
    expect(await harness.request("plugin/exportLocalCredentials")).toEqual({
      credentials: {
        token: "local-tok",
        warmed: true,
        forgotten: [{ sessionId: "s1", remoteSessionId: "r1" }],
      },
    });
    expect(
      await harness.request("plugin/auxiliaryPrompt", {
        prompt: "summarize",
        model: "haiku",
        maxTokens: 64,
      }),
    ).toEqual({
      text: "aux:summarize:haiku:64",
      usage: { inputTokens: 10, outputTokens: 5 },
    });

    const actionRes = (await harness.request("plugin/action", {
      actionId: "signIn",
      params: { mode: "code" },
    })) as { ok: boolean; refreshStatus?: boolean; data: Record<string, unknown> };
    expect(actionRes.ok).toBe(true);
    expect(actionRes.refreshStatus).toBe(true);
    expect(actionRes.data).toMatchObject({
      params: { mode: "code" },
      input: "otp-123",
      dl: { path: "/remote/a.tar.gz", size: 1024 },
      lb: { localPort: 18080, id: "lb-1" },
      creds: { refresh: "r1" },
      mcpRes: { jsonrpc: "2.0", id: 1, result: { pong: true, instanceId: null, hasInstanceId: false } },
      mcpScopedRes: { jsonrpc: "2.0", id: 2, result: { pong: true, instanceId: "v2-i1", hasInstanceId: true } },
      sec: "v1",
      secAfter: null,
      hostInfo: { isRemote: true, hostName: "devbox", platform: "linux", arch: "x64" },
    });

    // Check push notifications
    expect(
      harness.notifications.some(
        (n) =>
          n.method === "host/actionProgress" &&
          (n.params as { actionId: string; progress: number }).actionId === "signIn",
      ),
    ).toBe(true);
    expect(
      harness.notifications.some(
        (n) =>
          n.method === "plugin/quotaUpdated" &&
          (n.params as { quota: { account: string } }).quota.account === "u***@example.com",
      ),
    ).toBe(true);
    expect(
      harness.notifications.some(
        (n) =>
          n.method === "plugin/statusUpdated" &&
          (n.params as { status: { setupStage: string } }).status.setupStage === "ready",
      ),
    ).toBe(true);
    expect(
      harness.notifications.some(
        (n) =>
          n.method === "plugin/modelsUpdated" &&
          (n.params as { result: { models: unknown[] } }).result.models.length === 1,
      ),
    ).toBe(true);

    // Session create with full v2 context
    await harness.request("session/create", {
      instanceId: "v2-i1",
      cwd: "/proj",
      sessionId: "sess-abc",
      handoffDir: "/tmp/handoff",
      mcpServers: [
        {
          name: "baocode",
          type: "http",
          url: "http://127.0.0.1:9999/mcp",
          headers: { Authorization: "Bearer tok" },
        },
      ],
      sdkServers: ["baocode"],
      brief: {
        instructions: "Follow rules",
        text: "# Preformatted brief",
        autoMemoryDir: "/tmp/memory/proj",
        files: [{ path: "CLAUDE.md", type: "project", text: "Be concise" }],
        skills: [{ name: "deploy", text: "- deploy: ship it", path: "/s/SKILL.md" }],
      },
      switches: { fast: true },
      persist: true,
      approvesAll: true,
      autocompact: 0.8,
      permissionMode: "bypassPermissions",
      effort: "high",
      fast: "fast",
      thinking: true,
      model: "m1",
    });

    const streams = harness.notifications
      .filter((n) => n.method === "session/stream")
      .map((n) => n.params as { instanceId: string; message: Record<string, unknown> });
    expect(streams[0]).toEqual({
      instanceId: "v2-i1",
      message: { type: "system", subtype: "init", session_id: "sess-abc" },
    });
    expect(streams[1]).toEqual({
      instanceId: "v2-i1",
      message: {
        type: "meta",
        mcpCount: 1,
        sdkServers: ["baocode"],
        briefFiles: 1,
        briefSkills: 1,
        briefText: "# Preformatted brief",
        briefAutoMemoryDir: "/tmp/memory/proj",
        persist: true,
        approvesAll: true,
        autocompact: 0.8,
        permissionMode: "bypassPermissions",
        effort: "high",
        fast: "fast",
        thinking: true,
        model: "m1",
        handoffDir: "/tmp/handoff",
        isRemote: true,
        switches: { fast: true },
      },
    });

    const storeNotes = harness.notifications
      .filter((n) => n.method === "host/storeNote")
      .map((n) => n.params);
    expect(storeNotes).toEqual([
      { instanceId: "v2-i1", op: "note", entry: { type: "custom-title", customTitle: "Hello" } },
      { instanceId: "v2-i1", op: "append", entry: { type: "user", text: "hi" } },
    ]);

    expect(
      await harness.request("session/contextUsage", { instanceId: "v2-i1" }),
    ).toEqual({
      usage: {
        used: 2,
        file: "/tmp/s.jsonl",
        leaf: "u2",
        extrasCount: 1,
        secondUnchanged: true,
      },
    });
    expect(
      await harness.request("session/setConfig", {
        instanceId: "v2-i1",
        key: "theme",
        value: "dark",
      }),
    ).toEqual({ ok: true });
    expect(
      await harness.request("session/rawControl", {
        instanceId: "v2-i1",
        subtype: "get_settings",
        request: { include: true },
        requestId: "req-9",
      }),
    ).toEqual({
      response: {
        subtype: "get_settings",
        request: { include: true },
        requestId: "req-9",
        configs: [["theme", "dark"]],
      },
    });
    expect(
      await harness.request("session/rawControl", {
        instanceId: "v2-i1",
        subtype: "void",
      }),
    ).toEqual({ response: null });
    expect(
      await harness.request("session/rawMessage", {
        instanceId: "v2-i1",
        message: { type: "user", text: "ping" },
      }),
    ).toEqual({ ok: true });
    expect(
      harness.notifications.some(
        (n) =>
          n.method === "session/stream" &&
          (n.params as { message: { type: string } }).message.type === "echo",
      ),
    ).toBe(true);

    // $/cancel triggers AbortSignal for both plugin/action and plugin/auxiliaryPrompt
    const actionCancelPromise = harness.request("plugin/action", {
      actionId: "waitCancel",
    });
    const actionCancelId = (harness as unknown as { nextId: number }).nextId;
    const auxCancelPromise = harness.request("plugin/auxiliaryPrompt", {
      prompt: "hang",
    });
    const auxCancelId = (harness as unknown as { nextId: number }).nextId;
    // Attach rejection handlers before sending $/cancel so two -32800 replies
    // arriving in the same stdout chunk never trigger an unhandled rejection.
    const cancelResults = Promise.all([
      actionCancelPromise.then(
        () => null,
        (err) => err,
      ),
      auxCancelPromise.then(
        () => null,
        (err) => err,
      ),
    ]);
    await new Promise((r) => setTimeout(r, 30));
    harness.notify("$/cancel", { id: actionCancelId });
    harness.notify("$/cancel", { id: auxCancelId });
    const [actionErr, auxErr] = await cancelResults;
    expect(actionErr).toMatchObject({ code: -32800 });
    expect(auxErr).toMatchObject({ code: -32800 });
    await new Promise((r) => setTimeout(r, 30));
    const aborted = JSON.parse(readFileSync(abortedMarker, "utf-8")) as string[];
    expect(aborted.sort()).toEqual(["action", "aux"]);

    // Verify v1 backward-compat defaults on a minimal plugin
    const v1Dir = makeTempDir();
    writeFileSync(
      join(v1Dir, "index.mjs"),
      `export default {
        createSession(ctx) {
          ctx.emit.state({ sessionId: "mcp=" + ctx.mcpServers.length + ",sdk=" + ctx.sdkServers.length + ",remote=" + ctx.hostInfo.isRemote });
          return { send() {} };
        },
      };`,
    );
    const v1 = new RunnerHarness({
      pluginDir: v1Dir,
      entry: "./index.mjs",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    await v1.request("initialize", { protocolVersion: 1 });
    await expect(v1.request("plugin/status")).rejects.toMatchObject({ code: -32601 });
    await expect(v1.request("plugin/models")).rejects.toMatchObject({ code: -32601 });
    await expect(v1.request("plugin/quota")).rejects.toMatchObject({ code: -32601 });
    await expect(v1.request("plugin/action", { actionId: "x" })).rejects.toMatchObject({ code: -32601 });
    await expect(v1.request("plugin/auxiliaryPrompt", { prompt: "hi" })).rejects.toMatchObject({ code: -32601 });
    expect(await v1.request("plugin/warm")).toEqual({ ok: true });
    expect(await v1.request("plugin/syncCredentials")).toEqual({ changed: false });
    expect(await v1.request("plugin/forgetSession", { sessionId: "s" })).toEqual({ ok: true });
    expect(await v1.request("plugin/restoreSwarm", { sessionId: "s" })).toEqual({ snapshot: null });
    expect(await v1.request("plugin/readSwarmTranscript", { conversationId: "c" })).toEqual({ steps: [] });
    expect(await v1.request("plugin/exportLocalCredentials")).toEqual({ credentials: null });
    await v1.request("session/create", { instanceId: "min" });
    expect(await v1.request("session/contextUsage", { instanceId: "min" })).toEqual({ usage: null });
    expect(await v1.request("session/setConfig", { instanceId: "min", key: "k", value: 1 })).toEqual({ ok: true });
    await expect(v1.request("session/rawControl", { instanceId: "min", subtype: "x" })).rejects.toMatchObject({ code: -32601 });
    await expect(v1.request("session/rawMessage", { instanceId: "min", message: {} })).rejects.toMatchObject({ code: -32601 });
    expect(
      v1.notifications.some(
        (n) =>
          n.method === "session/state" &&
          (n.params as { state: { sessionId?: string } }).state.sessionId === "mcp=0,sdk=0,remote=false",
      ),
    ).toBe(true);

    await v1.request("shutdown");
    expect(await v1.proc.exited).toBe(0);
    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("supports multi-account RPCs with both declarative balancing and plugin-custom selectAccount", async () => {
    const pluginDir = makeTempDir();
    writeFileSync(
      join(pluginDir, "index.ts"),
      `import { defineKernel } from "@baocode/kernel-sdk";
      let strategy = "round-robin";
      let activeId = "acc-1";
      const items = [
        {
          id: "acc-1",
          label: "Primary",
          email: "a@example.com",
          enabled: true,
          active: true,
          quotaGroups: [{ name: "Default", buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.2 }] }],
        },
        {
          id: "acc-2",
          label: "Backup",
          email: "b@example.com",
          enabled: true,
          active: false,
          quotaGroups: [{ name: "Default", buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.9 }] }],
        },
      ];
      function snap() {
        return {
          accounts: items.map((a) => ({ ...a, active: a.id === activeId })),
          activeAccountId: activeId,
          balanceStrategy: strategy,
          balanceOptions: [
            { id: "manual", label: "Manual" },
            { id: "round-robin", label: "Round robin" },
            { id: "most-remaining", label: "Most remaining" },
            { id: "custom-backup", label: "Backup first", custom: true },
          ],
        };
      }
      export default defineKernel({
        capabilities: ["accounts", "quota"],
        accounts: {
          async list() { return snap(); },
          async setBalance(ctx, next) {
            strategy = next;
            const s = snap();
            ctx.reportAccountsUpdated(s);
            return { ok: true, accounts: s };
          },
          async activate(ctx, id) {
            activeId = id;
            const s = snap();
            ctx.reportAccountsUpdated(s);
            return { ok: true, accounts: s };
          },
          async setEnabled(ctx, id, enabled) {
            const hit = items.find((a) => a.id === id);
            if (hit) hit.enabled = enabled;
            const s = snap();
            ctx.reportAccountsUpdated(s);
            return { ok: true, accounts: s };
          },
          async rename(ctx, id, label) {
            const hit = items.find((a) => a.id === id);
            if (hit) hit.label = label;
            const s = snap();
            ctx.reportAccountsUpdated(s);
            return { ok: true, accounts: s };
          },
          async selectAccount(_ctx, params) {
            // Custom strategy handled by plugin; built-in strategies return undefined
            // to delegate cleanly to the runner's declarative AccountBalancer.
            if (params.strategy === "custom-backup") {
              return { accountId: "acc-2", reason: "plugin-custom" };
            }
            return undefined;
          },
        },
        createSession(ctx) {
          ctx.emit.state({ sessionId: "acct=" + (ctx.accountId ?? "none") });
          return { send() {} };
        },
      });`,
    );

    const harness = new RunnerHarness({
      pluginDir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    const init = (await harness.request("initialize", { protocolVersion: 2 })) as {
      hasAccounts: boolean;
      capabilities: string[];
    };
    expect(init.hasAccounts).toBe(true);
    expect(init.capabilities).toContain("accounts");

    const list = (await harness.request("plugin/accounts", { refresh: false })) as {
      accounts: Array<{ id: string }>;
      balanceStrategy: string;
    };
    expect(list.accounts.map((a) => a.id)).toEqual(["acc-1", "acc-2"]);
    expect(list.balanceStrategy).toBe("round-robin");

    // Declarative round-robin via runner's AccountBalancer
    await harness.request("session/create", { instanceId: "i1", sessionId: "s1" });
    await harness.request("session/create", { instanceId: "i2", sessionId: "s2" });
    const sessionStates = () =>
      harness.notifications
        .filter((n) => n.method === "session/state")
        .map((n) => (n.params as { instanceId: string; state: { sessionId?: string } }));
    expect(sessionStates().find((s) => s.instanceId === "i1")?.state.sessionId).toBe("acct=acc-1");
    expect(sessionStates().find((s) => s.instanceId === "i2")?.state.sessionId).toBe("acct=acc-2");

    // Switch to declarative most-remaining
    await harness.request("plugin/accountAction", {
      action: "setBalance",
      strategy: "most-remaining",
    });
    const mostRem = (await harness.request("plugin/selectAccount", {
      sessionId: "s3",
      peek: true,
    })) as { accountId: string; strategy: string };
    expect(mostRem.accountId).toBe("acc-2");
    expect(mostRem.strategy).toBe("most-remaining");

    // Switch to plugin-custom strategy
    await harness.request("plugin/accountAction", {
      action: "setBalance",
      strategy: "custom-backup",
    });
    await harness.request("session/create", { instanceId: "i3", sessionId: "s4" });
    expect(sessionStates().find((s) => s.instanceId === "i3")?.state.sessionId).toBe("acct=acc-2");
    const customPick = (await harness.request("plugin/selectAccount", {
      sessionId: "s5",
    })) as { accountId: string; reason?: string };
    expect(customPick).toEqual({
      accountId: "acc-2",
      strategy: "custom-backup",
      reason: "plugin-custom",
    });

    // Rename & plugin/accountsUpdated notification
    const renamed = (await harness.request("plugin/accountAction", {
      action: "rename",
      accountId: "acc-1",
      label: "大王",
    })) as { ok: boolean; accounts: { accounts: Array<{ id: string; label: string }> } };
    expect(renamed.ok).toBe(true);
    expect(renamed.accounts.accounts[0]?.label).toBe("大王");
    expect(
      harness.notifications.some((n) => n.method === "plugin/accountsUpdated"),
    ).toBe(true);

    // Explicit activate clears stale sticky bindings so recreated sessions do
    // not stick back to the previously bound account.
    await harness.request("plugin/accountAction", {
      action: "setBalance",
      strategy: "most-remaining",
    });
    await harness.request("plugin/accountAction", {
      action: "activate",
      accountId: "acc-2",
    });
    await harness.request("session/create", { instanceId: "i4", sessionId: "s1" });
    expect(sessionStates().find((s) => s.instanceId === "i4")?.state.sessionId).toBe("acct=acc-2");

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("clears stale startup proxy variables on configUpdated and keeps process.env in sync", async () => {
    const dir = makeTempDir();
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      const updates: Array<{ proxyEnv: Record<string, string> }> = [];

      export default defineKernel({
        initialize(ctx) {
          ctx.onConfigUpdated((u) => {
            updates.push({ proxyEnv: { ...u.proxyEnv } });
          });
        },
        async runAction(ctx) {
          return {
            ok: true,
            data: {
              proxyEnv: { ...ctx.proxyEnv },
              ctxEnv: {
                HTTP_PROXY: ctx.env.HTTP_PROXY ?? null,
                HTTPS_PROXY: ctx.env.HTTPS_PROXY ?? null,
                ALL_PROXY: ctx.env.ALL_PROXY ?? null,
                NO_PROXY: ctx.env.NO_PROXY ?? null,
              },
              procEnv: {
                HTTP_PROXY: process.env.HTTP_PROXY ?? null,
                HTTPS_PROXY: process.env.HTTPS_PROXY ?? null,
                ALL_PROXY: process.env.ALL_PROXY ?? null,
                NO_PROXY: process.env.NO_PROXY ?? null,
              },
              updates,
            },
          };
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    const spawnEnv: Record<string, string> = {};
    for (const [k, v] of Object.entries(process.env)) {
      if (v !== undefined) spawnEnv[k] = v;
    }
    spawnEnv.HTTP_PROXY = "http://127.0.0.1:7890";
    spawnEnv.HTTPS_PROXY = "http://127.0.0.1:7890";
    spawnEnv.ALL_PROXY = "http://127.0.0.1:7891";
    spawnEnv.NO_PROXY = "localhost";

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      env: spawnEnv,
    });

    await harness.request("initialize", {
      protocolVersion: 2,
      proxyEnv: {
        HTTP_PROXY: "http://127.0.0.1:7890",
        HTTPS_PROXY: "http://127.0.0.1:7890",
        NO_PROXY: "localhost",
      },
    });

    const inspect = async () =>
      ((await harness.request("plugin/action", { actionId: "inspect" })) as {
        data: {
          proxyEnv: Record<string, string>;
          ctxEnv: Record<string, string | null>;
          procEnv: Record<string, string | null>;
          updates: Array<{ proxyEnv: Record<string, string> }>;
        };
      }).data;

    // 1. Switching to ProxySource.none ({}) clears stale startup proxy vars.
    await harness.request("plugin/configUpdated", { proxyEnv: {} });
    const afterNone = await inspect();
    expect(afterNone.proxyEnv).toEqual({});
    expect(afterNone.ctxEnv).toEqual({
      HTTP_PROXY: null,
      HTTPS_PROXY: null,
      ALL_PROXY: null,
      NO_PROXY: null,
    });
    expect(afterNone.procEnv).toEqual({
      HTTP_PROXY: null,
      HTTPS_PROXY: null,
      ALL_PROXY: null,
      NO_PROXY: null,
    });

    // 2. Switching to manual proxy updates both ctx.env and process.env.
    await harness.request("plugin/configUpdated", {
      proxyEnv: {
        HTTP_PROXY: "http://127.0.0.1:8888",
        HTTPS_PROXY: "http://127.0.0.1:8888",
        NO_PROXY: "127.0.0.1,localhost,.corp",
      },
    });
    const afterManual = await inspect();
    expect(afterManual.ctxEnv).toEqual({
      HTTP_PROXY: "http://127.0.0.1:8888",
      HTTPS_PROXY: "http://127.0.0.1:8888",
      ALL_PROXY: null,
      NO_PROXY: "127.0.0.1,localhost,.corp",
    });
    expect(afterManual.procEnv).toEqual({
      HTTP_PROXY: "http://127.0.0.1:8888",
      HTTPS_PROXY: "http://127.0.0.1:8888",
      ALL_PROXY: null,
      NO_PROXY: "127.0.0.1,localhost,.corp",
    });

    // 3. Switching to ProxyMode.off (empty strings) deletes from process.env while
    // keeping explicit empty overrides on ctx.env / ctx.proxyEnv for child spawns.
    await harness.request("plugin/configUpdated", {
      proxyEnv: {
        HTTP_PROXY: "",
        HTTPS_PROXY: "",
        ALL_PROXY: "",
        NO_PROXY: "",
      },
    });
    const afterOff = await inspect();
    expect(afterOff.ctxEnv).toEqual({
      HTTP_PROXY: "",
      HTTPS_PROXY: "",
      ALL_PROXY: "",
      NO_PROXY: "",
    });
    expect(afterOff.procEnv).toEqual({
      HTTP_PROXY: null,
      HTTPS_PROXY: null,
      ALL_PROXY: null,
      NO_PROXY: null,
    });
    expect(afterOff.updates).toHaveLength(3);

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("modelProxy rejects malformed provider and default payloads", async () => {
    const cases: Array<{ label: string; response: unknown }> = [
      {
        label: "missing provider id",
        response: {
          proxy: {
            baseUrl: "http://127.0.0.1:43123",
            token: "bcplg_test",
            providers: [
              {
                name: "OpenAI",
                baseUrl: "http://127.0.0.1:43123/p/openai",
                models: ["gpt-5"],
              },
            ],
          },
        },
      },
      {
        label: "non-array models",
        response: {
          proxy: {
            baseUrl: "http://127.0.0.1:43123",
            token: "bcplg_test",
            providers: [
              {
                id: "openai",
                name: "OpenAI",
                baseUrl: "http://127.0.0.1:43123/p/openai",
                models: "gpt-5",
              },
            ],
          },
        },
      },
      {
        label: "non-string model entry",
        response: {
          proxy: {
            baseUrl: "http://127.0.0.1:43123",
            token: "bcplg_test",
            providers: [
              {
                id: "openai",
                name: "OpenAI",
                baseUrl: "http://127.0.0.1:43123/p/openai",
                models: [123],
              },
            ],
          },
        },
      },
      {
        label: "malformed default",
        response: {
          proxy: {
            baseUrl: "http://127.0.0.1:43123",
            token: "bcplg_test",
            default: { providerId: "openai" },
            providers: [
              {
                id: "openai",
                name: "OpenAI",
                baseUrl: "http://127.0.0.1:43123/p/openai",
                models: ["gpt-5"],
              },
            ],
          },
        },
      },
    ];

    const dir = makeTempDir("baocode-model-proxy-validate-");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      export default defineKernel({
        async runAction(ctx) {
          let error: string | null = null;
          try {
            await ctx.modelProxy?.({ prompt: false });
          } catch (e) {
            error = e instanceof Error ? e.message : String(e);
          }
          return { ok: true, data: { error } };
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    for (const tc of cases) {
      const harness = new RunnerHarness({
        pluginDir: dir,
        entry: "./index.ts",
        sdkPath: SDK_TS,
        acpPath: ACP_TS,
        onHostRequest(method) {
          if (method === "host/modelProxy") return tc.response;
          return {};
        },
      });
      await harness.request("initialize", { protocolVersion: 2 });
      const res = (await harness.request("plugin/action", {
        actionId: "check",
      })) as { ok: boolean; data?: { error?: string | null } };
      expect(res.ok, tc.label).toBe(true);
      expect(res.data?.error, tc.label).toBe("Invalid host/modelProxy response");
      await harness.request("shutdown");
      expect(await harness.proc.exited).toBe(0);
    }
  });

  test("rejects business RPCs with -32002 before initialize and allows shutdown", async () => {
    const dir = makeTempDir("baocode-pre-init-gate-");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      const calls: string[] = [];

      export default defineKernel({
        initialize(ctx) {
          calls.push("initialize:" + ctx.dataDir);
        },
        async checkHealth() {
          calls.push("checkHealth");
          return { status: "ready" };
        },
        async getStatus(ctx) {
          calls.push("getStatus:" + ctx.dataDir);
          return { cards: [], actions: [], dataDir: ctx.dataDir, calls };
        },
        accounts: {
          async list() {
            calls.push("accounts.list");
            return { accounts: [] };
          },
        },
        warm() {
          calls.push("warm");
        },
        createSession() {
          calls.push("createSession");
          return { send() {} };
        },
      });
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });

    for (const method of [
      "plugin/status",
      "plugin/accounts",
      "plugin/warm",
      "plugin/checkHealth",
    ]) {
      let caught: (Error & { code?: number }) | null = null;
      try {
        await harness.request(method);
      } catch (err) {
        caught = err as Error & { code?: number };
      }
      expect(caught, method).not.toBeNull();
      expect(caught?.code, method).toBe(-32002);
      expect(caught?.message, method).toContain("Server not initialized");
    }

    await harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/real/data-dir",
    });

    const status = (await harness.request("plugin/status")) as {
      dataDir: string;
      calls: string[];
    };
    expect(status.dataDir).toBe("/real/data-dir");
    expect(status.calls).toEqual([
      "initialize:/real/data-dir",
      "getStatus:/real/data-dir",
    ]);

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);

    // Shutdown must also succeed before initialize on a fresh runner.
    const shutdownFirst = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });
    const res = (await shutdownFirst.request("shutdown")) as { ok: boolean };
    expect(res.ok).toBe(true);
    expect(await shutdownFirst.proc.exited).toBe(0);
  });

  test("keeps runner uninitialized if plugin.initialize throws", async () => {
    const dir = makeTempDir("baocode-init-throw-");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      let attempts = 0;

      export default defineKernel({
        initialize(ctx) {
          attempts++;
          if (attempts === 1) throw new Error("boom");
          if (!ctx.dataDir) throw new Error("missing dataDir");
        },
        async getStatus(ctx) {
          return { cards: [], actions: [], dataDir: ctx.dataDir };
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
    });

    await expect(
      harness.request("initialize", { protocolVersion: 2, dataDir: "" }),
    ).rejects.toThrow("boom");

    let caught: (Error & { code?: number }) | null = null;
    try {
      await harness.request("plugin/status");
    } catch (err) {
      caught = err as Error & { code?: number };
    }
    expect(caught?.code).toBe(-32002);

    await harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/retry/data-dir",
    });
    const status = (await harness.request("plugin/status")) as {
      dataDir: string;
    };
    expect(status.dataDir).toBe("/retry/data-dir");

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("blocks business RPCs and coalesces concurrent initialize while async plugin.initialize is pending", async () => {
    const dir = makeTempDir("baocode-async-init-race-");
    const initStarted = Promise.withResolvers<void>();
    const releaseInit = Promise.withResolvers<void>();

    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      let initCalls = 0;
      const calls: string[] = [];

      export default defineKernel({
        capabilities: ["model"],
        async initialize(ctx) {
          initCalls++;
          calls.push("initialize:" + initCalls + ":" + ctx.dataDir);
          // Notify test harness that async initialize has started and block on host RPC.
          await ctx.promptInput({ title: "hold-init" });
          return {
            capabilities: ["model", "accounts"],
            descriptorOverrides: { label: "Custom Label" },
          };
        },
        async getStatus(ctx) {
          calls.push("getStatus:" + ctx.dataDir);
          return { cards: [], actions: [], dataDir: ctx.dataDir, initCalls, calls };
        },
        accounts: {
          async list() {
            calls.push("accounts.list");
            return { accounts: [] };
          },
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      async onHostRequest(method) {
        if (method === "host/promptInput") {
          initStarted.resolve();
          await releaseInit.promise;
          return { value: "go" };
        }
        return {};
      },
    });

    // Kick off first initialize without awaiting.
    const init1 = harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/first/data-dir",
    }) as Promise<{
      protocolVersion: number;
      capabilities: string[];
      descriptorOverrides?: { label?: string };
    }>;

    // Wait until async plugin.initialize is actively suspended on await.
    await initStarted.promise;

    // Concurrent business RPCs must be rejected with -32002 while initialize is in flight.
    for (const method of ["plugin/status", "plugin/accounts", "plugin/warm"]) {
      let caught: (Error & { code?: number }) | null = null;
      try {
        await harness.request(method);
      } catch (err) {
        caught = err as Error & { code?: number };
      }
      expect(caught, method).not.toBeNull();
      expect(caught?.code, method).toBe(-32002);
      expect(caught?.message, method).toContain("Server not initialized");
    }

    // Concurrent second initialize must coalesce onto in-flight initPromise without
    // overwriting hostCtx.dataDir or invoking plugin.initialize a second time.
    const init2 = harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/second/should-not-overwrite",
    }) as Promise<{
      protocolVersion: number;
      capabilities: string[];
      descriptorOverrides?: { label?: string };
    }>;

    // Give init2 a tick to enter dispatch before releasing init1.
    await Bun.sleep(20);
    releaseInit.resolve();

    const [res1, res2] = await Promise.all([init1, init2]);
    expect(res1.capabilities).toEqual(["model", "accounts"]);
    expect(res1.descriptorOverrides).toEqual({ label: "Custom Label" });
    expect(res2).toEqual(res1);

    // Business RPCs now succeed and see the first initialize's dataDir only.
    const status = (await harness.request("plugin/status")) as {
      dataDir: string;
      initCalls: number;
      calls: string[];
    };
    expect(status.dataDir).toBe("/first/data-dir");
    expect(status.initCalls).toBe(1);
    expect(status.calls).toEqual([
      "initialize:1:/first/data-dir",
      "getStatus:/first/data-dir",
    ]);

    // Subsequent initialize after completion also returns cached initResult without mutating hostCtx.
    const init3 = (await harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/third/should-not-overwrite",
    })) as typeof res1;
    expect(init3).toEqual(res1);
    const statusAfter = (await harness.request("plugin/status")) as typeof status;
    expect(statusAfter.dataDir).toBe("/first/data-dir");
    expect(statusAfter.initCalls).toBe(1);

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("rejects coalesced concurrent initialize callers and keeps gate closed when async init fails", async () => {
    const dir = makeTempDir("baocode-async-init-fail-");
    const initStarted = Promise.withResolvers<void>();
    const releaseInit = Promise.withResolvers<void>();

    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      let attempts = 0;

      export default defineKernel({
        async initialize(ctx) {
          attempts++;
          if (attempts === 1) {
            await ctx.promptInput({ title: "hold-fail" });
            throw new Error("async-boom:" + ctx.dataDir);
          }
          return {
            capabilities: ["model"],
            descriptorOverrides: { label: "Recovered:" + ctx.dataDir },
          };
        },
        async getStatus(ctx) {
          return { cards: [], actions: [], dataDir: ctx.dataDir };
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      async onHostRequest(method) {
        if (method === "host/promptInput") {
          initStarted.resolve();
          await releaseInit.promise;
          return { value: "fail" };
        }
        return {};
      },
    });

    const init1 = harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/first",
    });
    await initStarted.promise;

    const init2 = harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/second",
    });
    const init1Result = init1.then(
      () => null,
      (err: unknown) => err,
    );
    const init2Result = init2.then(
      () => null,
      (err: unknown) => err,
    );
    await Bun.sleep(20);
    releaseInit.resolve();

    const [err1, err2] = await Promise.all([init1Result, init2Result]);
    expect(err1).toBeInstanceOf(Error);
    expect((err1 as Error).message).toContain("async-boom:/first");
    expect(err2).toBeInstanceOf(Error);
    expect((err2 as Error).message).toContain("async-boom:/first");

    let caught: (Error & { code?: number }) | null = null;
    try {
      await harness.request("plugin/status");
    } catch (err) {
      caught = err as Error & { code?: number };
    }
    expect(caught?.code).toBe(-32002);

    const recovered = (await harness.request("initialize", {
      protocolVersion: 2,
      dataDir: "/recovered",
    })) as { descriptorOverrides?: { label?: string } };
    expect(recovered.descriptorOverrides).toEqual({
      label: "Recovered:/recovered",
    });

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  test("promptForm forwards validated schemas, returns typed values or null, and rejects malformed specs", async () => {
    const dir = makeTempDir("runner-prompt-form");
    writeFileSync(
      join(dir, "index.ts"),
      `
      import { defineKernel } from "@baocode/kernel-sdk";

      export default defineKernel({
        async runAction(ctx, actionId) {
          if (actionId === "submit") {
            const values = await ctx.promptForm({
              title: { en: "Add Custom Model", zh: "添加自定义模型" },
              message: { en: "Configure provider details." },
              confirmLabel: { en: "Save" },
              cancelLabel: { en: "Cancel" },
              fields: [
                {
                  key: "modelId",
                  type: "string",
                  label: "Model ID",
                  required: true,
                  placeholder: "gpt-4o",
                },
                {
                  key: "apiKey",
                  type: "string",
                  label: "API Key",
                  secret: true,
                  multiline: true,
                },
                {
                  key: "notes",
                  type: "string",
                  label: "Notes",
                  multiline: true,
                },
                {
                  key: "maxTokens",
                  type: "number",
                  label: "Max Output Tokens",
                  defaultValue: 8192,
                  min: 1,
                  max: 200000,
                  integer: true,
                },
                {
                  key: "protocol",
                  type: "enum",
                  label: "Protocol",
                  required: true,
                  defaultValue: "openai-chat",
                  options: [
                    { value: "openai-chat", label: "OpenAI Chat" },
                    { value: "anthropic", label: "Anthropic" },
                  ],
                },
                {
                  key: "supportsTools",
                  type: "boolean",
                  label: "Tool Call",
                  defaultValue: true,
                },
              ],
            });
            return { ok: true, data: { values } };
          }
          if (actionId === "cancel") {
            const values = await ctx.promptForm({
              title: "Cancel Test",
              fields: [{ key: "name", type: "string", label: "Name" }],
            });
            return { ok: true, data: { values } };
          }
          if (actionId === "invalid") {
            const errors: string[] = [];
            const cases: Array<() => Promise<unknown>> = [
              () => ctx.promptForm({ title: "Empty", fields: [] }),
              () =>
                ctx.promptForm({
                  title: "Too many",
                  fields: Array.from({ length: 51 }, (_, i) => ({
                    key: "k" + i,
                    type: "string" as const,
                    label: "L" + i,
                  })),
                }),
              () =>
                ctx.promptForm({
                  title: "Duplicate",
                  fields: [
                    { key: "dup", type: "string", label: "A" },
                    { key: "dup", type: "boolean", label: "B" },
                  ],
                }),
              () =>
                ctx.promptForm({
                  title: "Proto",
                  fields: [{ key: "__proto__", type: "string", label: "P" }],
                }),
              () =>
                ctx.promptForm({
                  title: "Ctor",
                  fields: [{ key: "constructor", type: "string", label: "C" }],
                }),
              () =>
                ctx.promptForm({
                  title: "Prototype",
                  fields: [{ key: "prototype", type: "string", label: "P" }],
                }),
              () =>
                ctx.promptForm({
                  title: "BadType",
                  fields: [
                    { key: "x", type: "date" as unknown as "string", label: "X" },
                  ],
                }),
              () =>
                ctx.promptForm({
                  title: "EmptyEnum",
                  fields: [
                    { key: "e", type: "enum", label: "E", options: [] },
                  ],
                }),
              () =>
                ctx.promptForm({
                  title: "BadRange",
                  fields: [
                    { key: "n", type: "number", label: "N", min: 100, max: 10 },
                  ],
                }),
            ];
            for (const run of cases) {
              try {
                await run();
                errors.push("UNEXPECTED_OK");
              } catch (err) {
                errors.push(err instanceof Error ? err.message : String(err));
              }
            }
            return { ok: true, data: { errors } };
          }
          return { ok: false };
        },
        createSession() {
          return { send() {} };
        },
      });
      `,
    );

    const seenPayloads: unknown[] = [];
    const harness = new RunnerHarness({
      pluginDir: dir,
      entry: "./index.ts",
      sdkPath: SDK_TS,
      acpPath: ACP_TS,
      onHostRequest(method, params) {
        if (method === "host/promptForm") {
          seenPayloads.push(params);
          const rec = (params ?? {}) as Record<string, unknown>;
          if (rec.title === "Cancel Test") {
            return { values: null };
          }
          return {
            values: {
              modelId: "deepseek-chat",
              apiKey: "sk-super-secret-value",
              notes: "line1\nline2",
              maxTokens: 16384,
              protocol: "openai-chat",
              supportsTools: true,
              undeclared: "dropped",
              ["__proto__"]: { polluted: true },
            },
          };
        }
        return {};
      },
    });

    await harness.request("initialize", { protocolVersion: 2 });

    const submitted = (await harness.request("plugin/action", {
      actionId: "submit",
    })) as { ok: boolean; data: { values: Record<string, unknown> } };
    expect(submitted.ok).toBe(true);
    expect(submitted.data.values).toEqual({
      modelId: "deepseek-chat",
      apiKey: "sk-super-secret-value",
      notes: "line1\nline2",
      maxTokens: 16384,
      protocol: "openai-chat",
      supportsTools: true,
    });
    expect("undeclared" in submitted.data.values).toBe(false);
    expect(({} as { polluted?: unknown }).polluted).toBeUndefined();

    // Secret string fields strip multiline so host inputs never conflict.
    const sentFields = (seenPayloads[0] as { fields: Array<Record<string, unknown>> }).fields;
    const apiKeyField = sentFields.find((f) => f.key === "apiKey");
    expect(apiKeyField?.secret).toBe(true);
    expect(apiKeyField?.multiline).toBeUndefined();

    const cancelled = (await harness.request("plugin/action", {
      actionId: "cancel",
    })) as { ok: boolean; data: { values: unknown } };
    expect(cancelled.ok).toBe(true);
    expect(cancelled.data.values).toBeNull();

    const invalid = (await harness.request("plugin/action", {
      actionId: "invalid",
    })) as { ok: boolean; data: { errors: string[] } };
    expect(invalid.ok).toBe(true);
    expect(invalid.data.errors).toHaveLength(9);
    for (const msg of invalid.data.errors) {
      expect(msg).not.toBe("UNEXPECTED_OK");
    }
    // Invalid calls must fail client-side before sending any host RPC.
    expect(seenPayloads).toHaveLength(2);

    await harness.request("shutdown");
    expect(await harness.proc.exited).toBe(0);
  });

  if (process.platform !== "win32") {
    test("runner enters its own POSIX process group and sweeps leaked plugin subprocess trees on stdin EOF", async () => {
      const dir = makeTempDir();
      const pidFile = join(dir, "leaked.json");
      writeFileSync(
        join(dir, "index.ts"),
        `
        import { writeFileSync } from "node:fs";
        import { spawnProcessTree } from "@baocode/kernel-sdk";

        export default {
          createSession() {
            return {
              async send(turn, emit) {
                // Deliberately spawn a child -> SIGTERM-ignoring grandchild and
                // NEVER dispose it in the plugin to verify runner.ts sweeps it.
                const child = spawnProcessTree(
                  ["/bin/sh", "-c", 'trap "" TERM; sleep 60 & echo GC:$!; wait'],
                  { stdin: "ignore", stdout: "pipe", stderr: "ignore" },
                );
                const reader = (child.stdout as ReadableStream<Uint8Array>).getReader();
                const decoder = new TextDecoder();
                let gcPid = 0;
                let text = "";
                try {
                  while (gcPid === 0) {
                    const { done, value } = await reader.read();
                    if (done) break;
                    text += decoder.decode(value, { stream: true });
                    const m = /GC:(\\d+)/.exec(text);
                    if (m) gcPid = Number.parseInt(m[1], 10);
                  }
                } finally {
                  reader.releaseLock();
                }
                writeFileSync(
                  ${JSON.stringify(pidFile)},
                  JSON.stringify({ childPid: child.pid, grandchildPid: gcPid }),
                );
                emit.turnStarted(turn.id);
                emit.assistantDone(turn.id + ":a", "spawned");
                emit.turnEnded(turn.id);
              },
            };
          },
        };
        `,
      );

      const harness = new RunnerHarness({
        pluginDir: dir,
        entry: "./index.ts",
        sdkPath: SDK_TS,
        acpPath: ACP_TS,
      });

      await harness.request("initialize", {});

      // Verify runner.ts isolated itself into its own PGID == runner.pid.
      const pgidRes = Bun.spawnSync(["ps", "-o", "pgid=", "-p", String(harness.proc.pid)], {
        stdout: "pipe",
        stderr: "ignore",
      });
      const runnerPgid = Number.parseInt(new TextDecoder().decode(pgidRes.stdout).trim(), 10);
      expect(runnerPgid).toBe(harness.proc.pid);

      await harness.request("session/create", { instanceId: "leak-test" });
      await harness.request("session/send", {
        instanceId: "leak-test",
        turn: { id: "t1", text: "spawn" },
      });

      const { childPid, grandchildPid } = JSON.parse(readFileSync(pidFile, "utf-8")) as {
        childPid: number;
        grandchildPid: number;
      };
      expect(childPid).toBeGreaterThan(1);
      expect(grandchildPid).toBeGreaterThan(1);
      expect(() => process.kill(grandchildPid, 0)).not.toThrow();

      // Close stdin without calling shutdown; runner must sweep both child & grandchild.
      harness.closeStdin();
      expect(await harness.proc.exited).toBe(0);

      const deadline = Date.now() + 5_000;
      let gcAlive = true;
      while (Date.now() < deadline) {
        try {
          process.kill(grandchildPid, 0);
          await Bun.sleep(30);
        } catch {
          gcAlive = false;
          break;
        }
      }
      expect(gcAlive).toBe(false);
    });
  }
});
