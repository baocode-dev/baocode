import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { createSessionEmitter } from "@baocode/kernel-sdk";
import type {
  KernelEvent,
  KernelHostContext,
  KernelSessionContext,
} from "@baocode/kernel-sdk";

import { createAcpKernel } from "../src/index.ts";

const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-acp-stall-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

function writeFakeAcpAgent(dir: string, logPath: string): string {
  const scriptPath = join(dir, "fake-acp-agent.mjs");
  const script = `#!/usr/bin/env bun
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const logPath = ${JSON.stringify(logPath)};
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
const log = (entry) => appendFileSync(logPath, JSON.stringify({ pid: process.pid, ...entry }) + "\\n");

let nextReq = 500;
const pending = new Map();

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

  if (method === "initialize") {
    send({ jsonrpc: "2.0", id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
    continue;
  }
  if (method === "session/new") {
    send({ jsonrpc: "2.0", id, result: { sessionId: "acp-sess-1" } });
    continue;
  }
  if (method === "session/load") {
    send({ jsonrpc: "2.0", id, result: { sessionId: params.sessionId } });
    continue;
  }
  if (method === "session/cancel") {
    // Deliberately ignore session/cancel to simulate a hung agent process.
    continue;
  }
  if (method === "session/prompt") {
    const text = (params.prompt ?? []).map((p) => p.text ?? "").join("");
    if (text.includes("HANG_FOREVER")) {
      // Never reply to session/prompt.
      continue;
    }
    if (text.includes("DRIP_SLOW")) {
      // Emit chunks every 45ms across 225ms (> stallAfterMs=120ms), proving live stream never false-stalls.
      (async () => {
        for (let i = 0; i < 5; i++) {
          await Bun.sleep(45);
          send({
            jsonrpc: "2.0",
            method: "session/update",
            params: {
              sessionId: params.sessionId,
              update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "c" + i } },
            },
          });
        }
        send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
      })();
      continue;
    }
    if (text.includes("ASK_APPROVAL")) {
      (async () => {
        const reqId = ++nextReq;
        const waitAnswer = new Promise((resolve) => pending.set(reqId, resolve));
        send({
          jsonrpc: "2.0",
          id: reqId,
          method: "session/request_permission",
          params: {
            toolCall: { toolCallId: "tc-1", name: "Bash", title: "Run ls" },
            options: [
              { optionId: "allow", name: "Allow", kind: "allow_once" },
              { optionId: "deny", name: "Deny", kind: "reject_once" },
            ],
          },
        });
        await waitAnswer;
        send({
          jsonrpc: "2.0",
          method: "session/update",
          params: {
            sessionId: params.sessionId,
            update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "approved-ok" } },
          },
        });
        send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
      })();
      continue;
    }
    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId: params.sessionId,
        update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "reply:" + text } },
      },
    });
    send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
  }
}
`;
  writeFileSync(scriptPath, script, "utf8");
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

function makeHost(dir: string): KernelHostContext {
  return {
    protocolVersion: 2,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...(process.env as Record<string, string | undefined>) },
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
}

function makeSessionCtx(
  dir: string,
  events: KernelEvent[],
): KernelSessionContext {
  const host = makeHost(dir);
  return {
    instanceId: "inst-acp-stall",
    cwd: dir,
    settings: {},
    mcpServers: [],
    sdkServers: [],
    host,
    emit: createSessionEmitter((ev) => events.push(ev), () => {}),
    async beforeEdit() {},
    async afterEdit() {},
  };
}

describe("ACP bridge stall & cancel resilience E2E", () => {
  test("stall watchdog restarts silent hung session/prompt and next turn succeeds", async () => {
    const dir = makeTempDir();
    const logPath = join(dir, "agent.jsonl");
    const agentPath = writeFakeAcpAgent(dir, logPath);
    const events: KernelEvent[] = [];

    const kernel = createAcpKernel({
      id: "demo-acp",
      binary: agentPath,
      resolveLaunch: () => ({ command: process.execPath, args: [agentPath] }),
      stallAfterMs: 120,
      stallCheckEveryMs: 25,
      sleepToleranceMs: 2_000,
      cancelGraceMs: 60,
    });
    const session = kernel.createSession(makeSessionCtx(dir, events));

    try {
      await session.send({ id: "t-stall", text: "HANG_FOREVER" });
      const stallEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-stall",
      );
      expect(stallEnded?.type === "turnEnded" && stallEnded.interrupted).toBe(true);
      const stallNotice = events.find(
        (e) =>
          e.type === "itemUpserted" &&
          e.id === "t-stall:error" &&
          e.item.t === "notice" &&
          e.item.text.includes("stopped answering"),
      );
      expect(stallNotice).toBeDefined();

      // Next turn must spawn a fresh ACP process and answer cleanly.
      await session.send({ id: "t-recover", text: "hello" });
      const recoverEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-recover",
      );
      expect(recoverEnded?.type === "turnEnded" && recoverEnded.interrupted).toBe(false);
      const replyDelta = events.find(
        (e) => e.type === "textDelta" && e.text.includes("reply:hello"),
      );
      expect(replyDelta).toBeDefined();

      const entries = readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line) as { pid: number; method: string });
      const pids = new Set(entries.map((e) => e.pid));
      expect(pids.size).toBe(2);
    } finally {
      await session.dispose();
    }
  });

  test("live streaming chunks and pending human approval suspend stall watchdog", async () => {
    const dir = makeTempDir();
    const logPath = join(dir, "agent.jsonl");
    const agentPath = writeFakeAcpAgent(dir, logPath);
    const events: KernelEvent[] = [];

    const kernel = createAcpKernel({
      id: "demo-acp",
      binary: agentPath,
      resolveLaunch: () => ({ command: process.execPath, args: [agentPath] }),
      stallAfterMs: 120,
      stallCheckEveryMs: 20,
      sleepToleranceMs: 2_000,
    });
    const session = kernel.createSession(makeSessionCtx(dir, events));

    try {
      // 1) Streaming chunks across 225ms > stallAfterMs(120ms) must NOT false-stall.
      await session.send({ id: "t-drip", text: "DRIP_SLOW" });
      const dripEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-drip",
      );
      expect(dripEnded?.type === "turnEnded" && dripEnded.interrupted).toBe(false);
      const combined = events
        .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
        .map((e) => e.text)
        .join("");
      expect(combined).toContain("c0c1c2c3c4");

      // 2) Waiting on human approval for 220ms > stallAfterMs(120ms) must NOT false-stall.
      const approvalTurn = session.send({ id: "t-approve", text: "ASK_APPROVAL" });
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
      session.answer!(reqId!, { type: "approval", decision: "allowOnce" });
      await approvalTurn;

      const approveEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-approve",
      );
      expect(approveEnded?.type === "turnEnded" && approveEnded.interrupted).toBe(false);
    } finally {
      await session.dispose();
    }
  });

  test("cancel() on hung agent that ignores session/cancel recycles after cancelGraceMs", async () => {
    const dir = makeTempDir();
    const logPath = join(dir, "agent.jsonl");
    const agentPath = writeFakeAcpAgent(dir, logPath);
    const events: KernelEvent[] = [];

    const kernel = createAcpKernel({
      id: "demo-acp",
      binary: agentPath,
      resolveLaunch: () => ({ command: process.execPath, args: [agentPath] }),
      stallAfterMs: 60_000,
      cancelGraceMs: 80,
    });
    const session = kernel.createSession(makeSessionCtx(dir, events));

    try {
      const hungTurn = session.send({ id: "t-cancel-hang", text: "HANG_FOREVER" });
      // Wait until session/prompt reaches the agent.
      const deadline = Date.now() + 3_000;
      while (Date.now() < deadline) {
        try {
          if (readFileSync(logPath, "utf8").includes("session/prompt")) break;
        } catch {
          // Not written yet.
        }
        await Bun.sleep(10);
      }
      const startedCancel = Date.now();
      await session.cancel!();
      await hungTurn;
      expect(Date.now() - startedCancel).toBeLessThan(2_000);

      const cancelEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-cancel-hang",
      );
      expect(cancelEnded?.type === "turnEnded" && cancelEnded.interrupted).toBe(true);

      // Follow-up turn spawns a fresh ACP client and completes cleanly.
      await session.send({ id: "t-after-cancel", text: "fresh" });
      const afterEnded = events.find(
        (e) => e.type === "turnEnded" && e.turnId === "t-after-cancel",
      );
      expect(afterEnded?.type === "turnEnded" && afterEnded.interrupted).toBe(false);
      expect(
        events.some(
          (e) => e.type === "textDelta" && e.text.includes("reply:fresh"),
        ),
      ).toBe(true);
    } finally {
      await session.dispose();
    }
  });
});
