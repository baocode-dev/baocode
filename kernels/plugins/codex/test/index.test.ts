import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeHost(overrides: Partial<KernelHostContext> = {}): KernelHostContext {
  return {
    protocolVersion: 1,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: "/tmp/baocode-data",
    pluginDataDir: "/tmp/baocode-plugin-data",
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...process.env },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    ...overrides,
  };
}

function writeFakeCodex(dir: string, logFile: string, options?: { failModelList?: boolean }): string {
  const scriptPath = join(dir, "fake-codex");
  const bunPath = process.execPath;
  const code = `#!${bunPath}
import { appendFileSync } from "node:fs";

const args = process.argv.slice(2);
const logFile = ${JSON.stringify(logFile)};
const failModelList = ${JSON.stringify(Boolean(options?.failModelList))};

if (args.includes("--version")) {
  console.log("codex-cli 0.145.0-mock");
  process.exit(0);
}

appendFileSync(logFile, JSON.stringify({ argv: args }) + "\\n");

function send(msg: unknown) {
  process.stdout.write(JSON.stringify(msg) + "\\n");
}

let activeTurnId = 0;
let pendingApprovalTurn: { id: string; itemId: string } | null = null;

const reader = Bun.stdin.stream().getReader();
const decoder = new TextDecoder();
let buf = "";

while (true) {
  const { value, done } = await reader.read();
  if (done) break;
  buf += decoder.decode(value, { stream: true });
  let nl;
  while ((nl = buf.indexOf("\\n")) >= 0) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    appendFileSync(logFile, JSON.stringify(msg) + "\\n");

    if (!msg.method && msg.id === 9001 && pendingApprovalTurn) {
      const decision = msg.result?.decision;
      const { id: turnId, itemId } = pendingApprovalTurn;
      pendingApprovalTurn = null;
      send({
        method: "item/started",
        params: {
          item: {
            id: "cmd-1",
            type: "commandExecution",
            command: "echo hi",
            status: "inProgress",
            commandActions: [],
            aggregatedOutput: "",
          },
        },
      });
      send({
        method: "item/commandExecution/outputDelta",
        params: { threadId: "thr-1", turnId, itemId: "cmd-1", delta: "hi\\n" },
      });
      send({
        method: "item/completed",
        params: {
          item: {
            id: "cmd-1",
            type: "commandExecution",
            command: "echo hi",
            status: decision === "accept" || decision === "acceptForSession" ? "completed" : "declined",
            exitCode: 0,
            commandActions: [],
          },
        },
      });
      send({
        method: "item/completed",
        params: {
          item: {
            id: "fc-1",
            type: "fileChange",
            changes: [
              {
                path: "/repo/src/a.ts",
                kind: { type: "update", move_path: null },
                diff: "@@ -1,1 +1,1 @@\\n-old\\n+new\\n",
              },
            ],
          },
        },
      });
      send({
        method: "item/started",
        params: { item: { id: itemId, type: "agentMessage", text: "" } },
      });
      send({
        method: "item/agentMessage/delta",
        params: { itemId, delta: "Done " },
      });
      send({
        method: "item/agentMessage/delta",
        params: { itemId, delta: "(" + decision + ")" },
      });
      send({
        method: "item/completed",
        params: { item: { id: itemId, type: "agentMessage", text: "Done (" + decision + ")" } },
      });
      send({
        method: "thread/tokenUsage/updated",
        params: {
          threadId: "thr-1",
          turnId,
          tokenUsage: {
            modelContextWindow: 200000,
            last: { totalTokens: 1234 },
            total: { totalTokens: 1234 },
          },
        },
      });
      send({ method: "turn/completed", params: { threadId: "thr-1", turn: { id: turnId, status: "completed" } } });
      continue;
    }

    switch (msg.method) {
      case "initialize":
        send({ id: msg.id, result: { userAgent: "mock", codexHome: "/tmp", platformFamily: "unix", platformOs: "macos" } });
        break;
      case "initialized":
        break;
      case "model/list":
        if (failModelList) {
          send({ id: msg.id, error: { code: -32601, message: "not supported" } });
        } else {
          send({
            id: msg.id,
            result: {
              data: [
                {
                  id: "gpt-test",
                  model: "gpt-test",
                  displayName: "GPT Test",
                  description: "Mock model",
                  hidden: false,
                  isDefault: true,
                  defaultReasoningEffort: "high",
                  supportedReasoningEfforts: [
                    { reasoningEffort: "low", description: "Fast" },
                    { reasoningEffort: "high", description: "Deep" },
                  ],
                },
                { id: "hidden-m", model: "hidden-m", displayName: "Hidden", description: "", hidden: true, isDefault: false, defaultReasoningEffort: "low", supportedReasoningEfforts: [] },
              ],
              nextCursor: null,
            },
          });
        }
        break;
      case "thread/start":
        send({ id: msg.id, result: { thread: { id: "thr-1" } } });
        break;
      case "thread/resume":
        send({ id: msg.id, result: { thread: { id: msg.params.threadId } } });
        break;
      case "thread/list":
        send({
          id: msg.id,
          result: {
            data: [
              { id: "thr-a", name: "Fix bug", preview: "preview", cwd: "/repo/a", updatedAt: 1700000010, createdAt: 1700000000 },
              { id: "thr-b", name: null, preview: "Second session\\nmore", cwd: "/repo/b", updatedAt: 1700000020, createdAt: 1700000000 },
            ].filter((t) => !msg.params?.cwd || t.cwd === msg.params.cwd),
            nextCursor: null,
          },
        });
        break;
      case "thread/rollback":
        send({ id: msg.id, result: {} });
        break;
      case "turn/interrupt":
        send({ id: msg.id, result: {} });
        break;
      case "turn/start": {
        const turnId = "srv-turn-" + (++activeTurnId);
        const text = msg.params?.input?.[0]?.text ?? "";
        send({ id: msg.id, result: { turn: { id: turnId } } });
        send({ method: "turn/started", params: { threadId: msg.params.threadId, turn: { id: turnId } } });
        if (text === "hang") {
          break;
        }
        send({ method: "item/started", params: { item: { id: "r-1", type: "reasoning" } } });
        send({ method: "item/reasoning/summaryTextDelta", params: { itemId: "r-1", delta: "Step 1", summaryIndex: 0 } });
        send({ method: "item/reasoning/summaryTextDelta", params: { itemId: "r-1", delta: "Step 2", summaryIndex: 1 } });
        send({ method: "item/completed", params: { item: { id: "r-1", type: "reasoning", summary: ["Step 1", "Step 2"] } } });
        pendingApprovalTurn = { id: turnId, itemId: "msg-" + activeTurnId };
        send({
          id: 9001,
          method: "item/commandExecution/requestApproval",
          params: { threadId: msg.params.threadId, turnId, itemId: "cmd-1", command: "echo hi", reason: "Run echo" },
        });
        break;
      }
      default:
        if (msg.id !== undefined) {
          send({ id: msg.id, error: { code: -32601, message: "unknown" } });
        }
    }
  }
}
`;
  writeFileSync(scriptPath, code, "utf8");
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-codex", () => {
  test("manifest is valid and has no runtime workspace dependencies", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-codex");
    expect(pkg.type).toBe("module");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("codex");
    expect(pkg.baocode.icon).toEqual({ svg: "./icon.svg" });
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(pkg.baocode.configSchema.sandboxMode.type).toBe("enum");
    expect(pkg.baocode.configSchema.approvalPolicy.type).toBe("enum");
  });

  test("checkHealth reports missing binary and fake executable cleanly", async () => {
    const missing = await plugin.checkHealth!(
      makeHost({ config: { binaryPath: "/nonexistent/baocode-codex-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toBe("npm install -g @openai/codex");
    expect(missing.loginHint).toContain("codex login");

    const dir = makeTempDir();
    const fake = writeFakeCodex(dir, join(dir, "log.jsonl"));
    const ready = await plugin.checkHealth!(makeHost({ config: { binaryPath: fake } }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("0.145.0-mock");
  });

  test("full turn lifecycle with models, reasoning, approval, command output, diff, images, usage, rewind, and cancel", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeCodex(dir, logFile);
    const host = makeHost({
      config: {
        binaryPath: fake,
        sandboxMode: "workspace-write",
        approvalPolicy: "untrusted",
        extraArgs: "--enable foo",
      },
    });

    const events: KernelEvent[] = [];
    const patches: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (event) => events.push(event),
      (patch) => patches.push(patch),
    );

    const repoA = join(dir, "repo-a");
    mkdirSync(repoA);
    const session = await plugin.createSession({
      instanceId: "inst-1",
      cwd: repoA,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    const sendPromise = session.send(
      {
        id: "t-1",
        text: "Hello",
        notes: ["Extra note"],
        images: [{ data: "QUJD", mediaType: "image/png" }],
      },
      emit,
    );

    // Wait for approval request
    const deadline = Date.now() + 5000;
    let approvalId: string | undefined;
    while (Date.now() < deadline) {
      const req = events.find((e) => e.type === "interactionRequested");
      if (req && req.type === "interactionRequested") {
        approvalId = req.request.id;
        break;
      }
      if (events.some((e) => e.type === "turnEnded" && e.turnId === "t-1")) {
        break;
      }
      await Bun.sleep(15);
    }
    expect(approvalId).toBeDefined();
    await session.answer!(approvalId!, { type: "approval", decision: "allowAlways" });
    await sendPromise;

    const modelPatch = patches.find((p) => p.model?.options?.some((m) => m.id === "gpt-test"));
    expect(modelPatch?.model?.selected).toBe("gpt-test");
    expect(modelPatch?.model?.options?.some((m) => m.id === "hidden-m")).toBe(false);

    const reasoningDeltas = events.filter((e) => e.type === "textDelta" && e.id === "r-1");
    expect(reasoningDeltas.map((e) => (e.type === "textDelta" ? e.text : "")).join("")).toBe(
      "Step 1\n\nStep 2",
    );

    const msgDone = events.find((e) => e.type === "itemCompleted" && e.id === "msg-1");
    expect(msgDone && msgDone.type === "itemCompleted" && msgDone.item?.t === "text" && msgDone.item.text).toBe(
      "Done (acceptForSession)",
    );

    const terminalWithOutput = events.find(
      (e) => e.type === "itemUpserted" && e.item.t === "terminal" && e.item.output.includes("hi"),
    );
    expect(terminalWithOutput).toBeDefined();

    const diffEvent = events.find((e) => e.type === "itemUpserted" && e.item.t === "diff");
    expect(diffEvent).toBeDefined();
    const fileEdited = events.find((e) => e.type === "fileEdited");
    expect(fileEdited && fileEdited.type === "fileEdited" && fileEdited.change.added).toBe(1);

    const usageEvent = events.find((e) => e.type === "usage");
    expect(usageEvent && usageEvent.type === "usage" && usageEvent.usage).toEqual({
      window: 200000,
      used: 1234,
    });

    const turnEnded = events.find((e) => e.type === "turnEnded" && e.turnId === "t-1");
    expect(turnEnded && turnEnded.type === "turnEnded" && turnEnded.interrupted).toBe(false);

    // Rewind
    const rewound = await session.rewind!({ itemId: "t-1", index: 0, turns: 1 });
    expect(rewound).toBe(true);
    expect(events.some((e) => e.type === "rewound")).toBe(true);

    // Cancel an in-flight turn in ask mode
    await session.select!("mode", "ask");
    const hangPromise = session.send({ id: "t-2", text: "hang" }, emit);
    await Bun.sleep(50);
    await session.cancel!();
    await hangPromise;
    const cancelEnded = events.find((e) => e.type === "turnEnded" && e.turnId === "t-2");
    expect(cancelEnded && cancelEnded.type === "turnEnded" && cancelEnded.interrupted).toBe(true);

    await session.dispose!();

    const logged = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line));
    expect(logged[0].argv).toEqual(["app-server", "--stdio", "--enable", "foo"]);
    const turnStart = logged.find((m) => m.method === "turn/start");
    expect(turnStart.params.approvalPolicy).toBe("untrusted");
    expect(turnStart.params.sandboxPolicy.type).toBe("workspaceWrite");
    expect(turnStart.params.effort).toBe("high");
    expect(turnStart.params.input).toEqual([
      { type: "text", text: "Hello", text_elements: [] },
      { type: "text", text: "Extra note", text_elements: [] },
      { type: "image", url: "data:image/png;base64,QUJD" },
    ]);
    const askTurn = logged.filter((m) => m.method === "turn/start")[1];
    expect(askTurn.params.approvalPolicy).toBe("never");
    expect(askTurn.params.sandboxPolicy.type).toBe("readOnly");
    expect(logged.some((m) => m.method === "thread/rollback" && m.params.numTurns === 1)).toBe(true);
  });

  test("falls back when model/list fails, supports thread/resume, and lists catalog", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeCodex(dir, logFile, { failModelList: true });
    const host = makeHost({ config: { binaryPath: fake } });

    const projects = await plugin.catalog!.projects(host);
    expect(projects.length).toBe(2);
    const inA = await plugin.catalog!.sessionsIn!("/repo/a", host);
    expect(inA.length).toBe(1);
    expect(inA[0].title).toBe("Fix bug");
    expect(inA[0].updatedAt).toBe(1700000010 * 1000);

    const patches: KernelStatePatch[] = [];
    const emit = createSessionEmitter(() => {}, (patch) => patches.push(patch));
    const session = await plugin.createSession({
      instanceId: "inst-2",
      cwd: "/repo/a",
      resume: { id: "thr-a", title: "Fix bug", updatedAt: 0, cwd: "/repo/a" },
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.prepare!(emit);
    await session.dispose!();

    expect(patches.some((p) => p.health?.status === "ready")).toBe(true);
    const logged = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line));
    expect(logged.some((m) => m.method === "thread/resume" && m.params.threadId === "thr-a")).toBe(
      true,
    );
  });
});
