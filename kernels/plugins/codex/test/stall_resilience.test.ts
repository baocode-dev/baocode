import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
  type KernelSession,
  type KernelSessionContext,
} from "@baocode/kernel-sdk";
import plugin, { setCodexSessionTimingsForTest } from "../src/index.ts";
import { prepareCodexMcpConfig, setCodexMcpRelayTimeoutsForTest } from "../src/mcp.ts";
import { setModelRetryDelaysForTest } from "../src/models.ts";

const cleanup: Array<() => Promise<void>> = [];

afterEach(async () => {
  setCodexSessionTimingsForTest();
  setCodexMcpRelayTimeoutsForTest();
  setModelRetryDelaysForTest();
  for (const fn of cleanup.splice(0)) {
    await fn();
  }
});

function writeFakeCodexAppServer(dir: string, logPath: string): string {
  const scriptPath = join(dir, "fake-codex-stall.mjs");
  const script = `#!/usr/bin/env bun
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const logPath = ${JSON.stringify(logPath)};
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
const log = (entry) => appendFileSync(logPath, JSON.stringify({ pid: process.pid, ...entry }) + "\\n");

let tid = "thr-1";
let active = null;
let reqSeq = 900;
const pending = new Map();

const event = (method, params) => send({ method, params: { threadId: tid, ...params } });

for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.id !== undefined && !msg.method) {
    const resolve = pending.get(msg.id);
    if (resolve) {
      pending.delete(msg.id);
      resolve(msg.result);
    }
    continue;
  }
  const { id, method, params } = msg;
  log({ method, params });
  const reply = (result) => send({ id, result });

  switch (method) {
    case "initialize":
      reply({});
      break;
    case "model/list":
      reply({ data: [{ model: "gpt-5.5-codex", isDefault: true, supportedReasoningEfforts: [] }] });
      break;
    case "thread/start":
      tid = "thr-" + process.pid;
      reply({ thread: { id: tid } });
      break;
    case "thread/resume":
      tid = params.threadId;
      reply({ thread: { id: tid } });
      break;
    case "account/rateLimits/read":
      reply({ rateLimits: {} });
      break;
    case "mcpServerStatus/list":
      reply({ data: [] });
      break;
    case "turn/interrupt":
      // When HUNG_INTERRUPT is set, deliberately never reply to turn/interrupt.
      if (process.env.HUNG_INTERRUPT === "1") break;
      reply({});
      event("turn/completed", { turn: { id: params.turnId, status: "interrupted" } });
      break;
    case "turn/start": {
      active = params.clientUserMessageId;
      const text = params.input?.[0]?.text ?? "";
      event("turn/started", { turn: { id: active } });
      reply({ turn: { id: active } });

      if (text === "SILENT_HANG") {
        // Never emits turn/completed.
        break;
      }
      if (text === "RETRY_SPAM_HANG") {
        // Emits willRetry:true error spam every 30ms without real progress.
        const spam = setInterval(() => {
          event("error", { willRetry: true, error: { message: "retrying..." } });
        }, 30);
        spam.unref?.();
        break;
      }
      if (text === "DRIP_PROGRESS") {
        (async () => {
          for (let i = 0; i < 5; i++) {
            await Bun.sleep(45);
            event("item/agentMessage/delta", { turnId: active, itemId: "m1", delta: "p" + i });
          }
          event("item/completed", { turnId: active, item: { id: "m1", type: "agentMessage", text: "p0p1p2p3p4" } });
          event("turn/completed", { turn: { id: active, status: "completed" } });
        })();
        break;
      }
      if (text === "ASK_APPROVAL") {
        (async () => {
          const rid = ++reqSeq;
          const wait = new Promise((resolve) => pending.set(rid, resolve));
          send({
            id: rid,
            method: "item/commandExecution/requestApproval",
            params: { threadId: tid, turnId: active, itemId: "cmd-1", command: "echo ok" },
          });
          await wait;
          event("item/completed", { turnId: active, item: { id: "m-app", type: "agentMessage", text: "approved" } });
          event("turn/completed", { turn: { id: active, status: "completed" } });
        })();
        break;
      }
      event("item/completed", { turnId: active, item: { id: "m-" + active, type: "agentMessage", text: "ok:" + text } });
      event("turn/completed", { turn: { id: active, status: "completed" } });
      break;
    }
    default:
      if (id !== undefined) reply({});
  }
}
`;
  writeFileSync(scriptPath, script, "utf8");
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

function startSession(
  extraEnv: Record<string, string> = {},
): {
  session: KernelSession;
  send: (id: string, text: string) => Promise<void>;
  events: KernelEvent[];
  logPath: string;
} {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-stall-"));
  const logPath = join(dir, "codex.jsonl");
  const fakeBin = writeFakeCodexAppServer(dir, logPath);
  const events: KernelEvent[] = [];
  const emit = createSessionEmitter((ev) => events.push(ev), () => {});

  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "en",
    config: { binaryPath: fakeBin },
    secrets: {},
    proxyEnv: {},
    env: { ...(process.env as Record<string, string | undefined>), ...extraEnv },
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
    async downloadAsset(opts) {
      return { path: opts.destPath };
    },
    async forwardLoopback(remotePort) {
      return { localPort: remotePort, id: "lb" };
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    async mcpCall() {
      return null;
    },
    storeNote() {},
    async readStoreChain() {
      return [];
    },
  };

  const ctx: KernelSessionContext = {
    instanceId: "inst-codex-stall",
    cwd: dir,
    settings: {},
    mcpServers: [],
    sdkServers: [],
    host,
    emit,
    async beforeEdit() {},
    async afterEdit() {},
  };

  const session = plugin.createSession(ctx);
  cleanup.push(async () => {
    await session.dispose();
    rmSync(dir, { recursive: true, force: true });
  });
  const send = (id: string, text: string) => session.send({ id, text }, emit);
  return { session, send, events, logPath };
}

describe("Codex plugin stall, cancel, and MCP relay resilience E2E", () => {
  test("watchdog terminates silent hang and retry-loop spam, then follow-up turn spawns a fresh process", async () => {
    setCodexSessionTimingsForTest({
      stallAfterMs: 120,
      toolStallAfterMs: 240,
      checkEveryMs: 20,
      sleepToleranceMs: 2_000,
      cancelGraceMs: 80,
    });
    const { send, events, logPath } = startSession();

    // 1) Completely silent turn stalls and restarts.
    await send("t-silent", "SILENT_HANG");
    const silentEnded = events.find(
      (e) => e.type === "turnEnded" && e.turnId === "t-silent",
    );
    expect(silentEnded?.type === "turnEnded" && silentEnded.interrupted).toBe(true);
    expect(
      events.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.id === "t-silent:stall" &&
          e.item.t === "notice" &&
          e.item.text.includes("stopped answering"),
      ),
    ).toBe(true);

    // 2) Infinite willRetry:true spam MUST NOT silence the watchdog.
    await send("t-retry-spam", "RETRY_SPAM_HANG");
    const spamEnded = events.find(
      (e) => e.type === "turnEnded" && e.turnId === "t-retry-spam",
    );
    expect(spamEnded?.type === "turnEnded" && spamEnded.interrupted).toBe(true);
    expect(
      events.some(
        (e) => e.type === "itemUpserted" && e.id === "t-retry-spam:stall",
      ),
    ).toBe(true);

    // 3) Follow-up turn starts a fresh process and replies cleanly.
    await send("t-ok", "back");
    const okEnded = events.find(
      (e) => e.type === "turnEnded" && e.turnId === "t-ok",
    );
    expect(okEnded?.type === "turnEnded" && okEnded.interrupted).toBe(false);
    expect(
      events.some(
        (e) =>
          e.type === "itemCompleted" &&
          e.item?.t === "text" &&
          e.item.text === "ok:back",
      ),
    ).toBe(true);

    const pids = new Set(
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .map((line) => (JSON.parse(line) as { pid: number }).pid),
    );
    expect(pids.size).toBe(3);
  });

  test("live deltas keep watchdog alive and pending approval suspends watchdog", async () => {
    setCodexSessionTimingsForTest({
      stallAfterMs: 120,
      checkEveryMs: 20,
      sleepToleranceMs: 2_000,
    });
    const { session, send, events } = startSession();

    await send("t-drip", "DRIP_PROGRESS");
    const dripEnded = events.find(
      (e) => e.type === "turnEnded" && e.turnId === "t-drip",
    );
    expect(dripEnded?.type === "turnEnded" && dripEnded.interrupted).toBe(false);

    const approvalTurn = send("t-app", "ASK_APPROVAL");
    const deadline = Date.now() + 3_000;
    let reqId: string | null = null;
    while (!reqId && Date.now() < deadline) {
      const req = events.find((e) => e.type === "interactionRequested");
      if (req && req.type === "interactionRequested") {
        reqId = req.request.id;
        break;
      }
      await Bun.sleep(10);
    }
    expect(reqId).toBeTruthy();
    await Bun.sleep(220);
    await session.answer!(reqId!, { type: "approval", decision: "allowOnce" });
    await approvalTurn;

    const appEnded = events.find(
      (e) => e.type === "turnEnded" && e.turnId === "t-app",
    );
    expect(appEnded?.type === "turnEnded" && appEnded.interrupted).toBe(false);
  });

  test("cancel() recycles hung app-server when turn/interrupt times out so next turn runs on fresh process", async () => {
    setCodexSessionTimingsForTest({
      stallAfterMs: 60_000,
      cancelGraceMs: 80,
    });
    const { session, send, events, logPath } = startSession({ HUNG_INTERRUPT: "1" });

    const first = send("t-1", "SILENT_HANG");
    const deadline = Date.now() + 3_000;
    while (Date.now() < deadline) {
      try {
        if (readFileSync(logPath, "utf8").includes('"method":"turn/start"')) break;
      } catch {
        // Not written yet.
      }
      await Bun.sleep(10);
    }

    await session.cancel!();
    await first;
    const ended1 = events.find((e) => e.type === "turnEnded" && e.turnId === "t-1");
    expect(ended1?.type === "turnEnded" && ended1.interrupted).toBe(true);

    // Send next turn immediately: awaits bounded cancelGraceMs, recycles hung PID, and succeeds on new PID.
    const t2Start = Date.now();
    await send("t-2", "recovered");
    expect(Date.now() - t2Start).toBeLessThan(3_000);

    const ended2 = events.find((e) => e.type === "turnEnded" && e.turnId === "t-2");
    expect(ended2?.type === "turnEnded" && ended2.interrupted).toBe(false);
    expect(
      events.some(
        (e) =>
          e.type === "itemCompleted" &&
          e.item?.t === "text" &&
          e.item.text === "ok:recovered",
      ),
    ).toBe(true);

    const pids = new Set(
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .map((line) => (JSON.parse(line) as { pid: number }).pid),
    );
    expect(pids.size).toBe(2);
  });

  test("token-hiding MCP relay enforces headers timeout (504, no secret leak) and stream idle timeout", async () => {
    const secretToken = "super_secret_token_9876543210";
    let mode: "hang-headers" | "hang-stream" = "hang-headers";
    let upstreamStreamAborted = false;
    const upstream = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      idleTimeout: 0,
      fetch(req) {
        if (mode === "hang-headers") {
          return new Promise<Response>((_resolve, reject) => {
            req.signal.addEventListener("abort", () => reject(new Error("aborted")), {
              once: true,
            });
          });
        }
        req.signal.addEventListener("abort", () => {
          upstreamStreamAborted = true;
        });
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode("data: first\n\n"));
            // Deliberately stall after the first chunk.
          },
          cancel() {
            upstreamStreamAborted = true;
          },
        });
        return new Response(stream, {
          status: 200,
          headers: { "content-type": "text/event-stream" },
        });
      },
    });
    cleanup.push(async () => {
      await upstream.stop(true);
    });

    const dir = mkdtempSync(join(tmpdir(), "baocode-codex-relay-"));
    cleanup.push(async () => {
      rmSync(dir, { recursive: true, force: true });
    });

    const mcpCfg = prepareCodexMcpConfig(
      {
        instanceId: "inst-relay",
        mcpServers: [
          {
            name: "docs",
            type: "http",
            url: `http://127.0.0.1:${upstream.port}/mcp/${secretToken}/docs`,
            headers: { Authorization: `Bearer ${secretToken}` },
          },
        ],
        sdkServers: [],
        host: {} as KernelHostContext,
      },
      {
        relayTimeouts: {
          headersTimeoutMs: 100,
          streamIdleTimeoutMs: 100,
          requestBodyTimeoutMs: 100,
        },
      },
    );
    cleanup.push(() => mcpCfg.close());

    const cfgArg = mcpCfg.args.find((a) => a.startsWith("mcp_servers.docs="))!;
    const relayUrl = /url\s*=\s*"([^"]+)"/.exec(cfgArg)![1];
    const tokenEnvVar = /bearer_token_env_var\s*=\s*"([^"]+)"/.exec(cfgArg)![1];
    const bearer = mcpCfg.env[tokenEnvVar];

    // 1) Hung upstream headers -> 504 with sanitized JSON-RPC error (no token/URL leak).
    mode = "hang-headers";
    const t0 = Date.now();
    const res1 = await fetch(relayUrl, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bearer}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    });
    expect(Date.now() - t0).toBeLessThan(2_000);
    expect(res1.status).toBe(504);
    const body1 = await res1.text();
    expect(body1).toContain("timed out");
    expect(body1).not.toContain(secretToken);
    expect(body1).not.toContain(`:${upstream.port}`);

    // 2) Hung mid-stream SSE -> relay aborts upstream & ends downstream cleanly after streamIdleTimeoutMs.
    mode = "hang-stream";
    upstreamStreamAborted = false;
    const t1 = Date.now();
    const res2 = await fetch(relayUrl, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bearer}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call" }),
    });
    expect(res2.status).toBe(200);
    let sawFirst = false;
    try {
      const reader = res2.body!.getReader();
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        if (new TextDecoder().decode(value).includes("data: first")) {
          sawFirst = true;
        }
      }
    } catch {
      // Aborted mid-stream is also an expected non-hanging termination.
    }
    const elapsedStream = Date.now() - t1;
    expect(elapsedStream).toBeGreaterThanOrEqual(80);
    expect(elapsedStream).toBeLessThan(2_000);
    expect(sawFirst).toBe(true);
    // Allow microtask/socket close delivery to upstream server.
    const abortDeadline = Date.now() + 1_000;
    while (!upstreamStreamAborted && Date.now() < abortDeadline) {
      await Bun.sleep(10);
    }
    expect(upstreamStreamAborted).toBe(true);
  });
});
