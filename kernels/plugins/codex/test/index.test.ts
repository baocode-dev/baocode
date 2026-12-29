import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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
import { codexAccountStoreFor } from "../src/accounts.ts";
import { prepareCodexMcpConfig } from "../src/mcp.ts";
import {
  BAOCODE_CUSTOM_PROVIDER_ID,
  CodexSessionStateStore,
  codexClientRegistry,
} from "../src/shared_contracts.ts";
import { writeFakeExecutable } from "./harness.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeHost(overrides: Partial<KernelHostContext> = {}): KernelHostContext {
  const hostInfo = overrides.hostInfo ?? {
    isRemote: false,
    platform: process.platform,
    arch: process.arch,
  };
  return {
    protocolVersion: 2,
    appVersion: "2.0.19",
    platform: process.platform,
    arch: process.arch,
    dataDir: "/tmp/baocode-data",
    pluginDataDir: "/tmp/baocode-plugin-data",
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...process.env },
    hostInfo,
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress() {},
    reportQuotaUpdated() {},
    reportAccountsUpdated() {},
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
      return { chain: [] };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
    ...overrides,
  };
}

function writeFakeCodex(
  dir: string,
  logFile: string,
  options?: {
    failModelList?: boolean;
    failResume?: boolean;
    rejectInstructions?: boolean;
    autoCompleteTurns?: boolean;
  },
): string {
  const code = `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const args = process.argv.slice(2);
const logFile = ${JSON.stringify(logFile)};
const failModelList = ${JSON.stringify(Boolean(options?.failModelList))};
const failResume = ${JSON.stringify(Boolean(options?.failResume))};
const rejectInstructions = ${JSON.stringify(Boolean(options?.rejectInstructions))};
const autoCompleteTurns = ${JSON.stringify(Boolean(options?.autoCompleteTurns))};

if (args.includes("--version")) {
  console.log("codex-cli 0.145.0-mock");
  process.exit(0);
}

const mcpEnv = {};
for (const [k, v] of Object.entries(process.env)) {
  if (k.startsWith("BAOCODE_MCP_") && typeof v === "string") mcpEnv[k] = v;
}
appendFileSync(logFile, JSON.stringify({ argv: args, mcpEnv, httpsProxy: process.env.HTTPS_PROXY ?? "" }) + "\\n");

function send(msg) {
  process.stdout.write(JSON.stringify(msg) + "\\n");
}

let activeTurnId = 0;
let pendingApprovalTurn = null;

for await (const rawLine of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = rawLine.trim();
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
      if (
        rejectInstructions &&
        (msg.params?.developerInstructions !== undefined ||
          msg.params?.baseInstructions !== undefined)
      ) {
        send({
          id: msg.id,
          error: { code: -32602, message: "Invalid params: unknown field developerInstructions" },
        });
      } else {
        send({ id: msg.id, result: { thread: { id: "thr-1" } } });
      }
      break;
    case "thread/resume":
      if (failResume) {
        send({ id: msg.id, error: { code: -32004, message: "thread not found" } });
      } else {
        send({ id: msg.id, result: { thread: { id: msg.params.threadId } } });
      }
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
      if (autoCompleteTurns) {
        send({ method: "item/completed", params: { item: { id: "msg-" + activeTurnId, type: "agentMessage", text: "ok" } } });
        send({ method: "turn/completed", params: { threadId: msg.params.threadId, turn: { id: turnId, status: "completed" } } });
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
`;
  return writeFakeExecutable(dir, "fake-codex", code);
}

afterEach(async () => {
  await codexClientRegistry.stopAll();
  codexClientRegistry.resetForTest();
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
});

describe("@baocode/kernel-codex", () => {
  test("manifest is valid and has no runtime workspace dependencies", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-codex");
    expect(pkg.type).toBe("module");
    expect(pkg.main).toBe("./src/index.ts");
    expect(pkg.exports["."]).toBe("./src/index.ts");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.version).toBe("0.3.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(2);
    expect(pkg.baocode.protocolMode).toBe("events");
    expect(pkg.baocode.entry).toBe("./src/index.ts");
    expect(pkg.baocode.cli?.binary).toBe("codex");
    expect(pkg.baocode.capabilities).toEqual(plugin.capabilities);
    expect(pkg.baocode.id).toBe("codex");
    expect(pkg.baocode.icon).toEqual({ svg: "./icon.svg" });
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(pkg.baocode.configSchema.sandboxMode).toBeUndefined();
    expect(pkg.baocode.configSchema.approvalPolicy).toBeUndefined();
    expect(pkg.baocode.configSchema.autoWarm).toBeUndefined();
    expect(pkg.baocode.configSchema.binaryPath.type).toBe("string");
    expect(pkg.baocode.configSchema.contextWindow.type).toBe("number");
    expect(pkg.baocode.configSchema.extraArgs.type).toBe("string");
    expect(pkg.baocode.configSchema.authMode.type).toBe("enum");
    expect(pkg.baocode.configSchema.authMode.enum).toEqual(["oauth", "apiKey"]);
    expect(pkg.baocode.configSchema.apiKey.secret).toBe(true);
    expect(pkg.baocode.configSchema.apiBaseUrl.type).toBe("string");
    expect(pkg.baocode.configSchema.preferSystemCli.type).toBe("boolean");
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
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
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
    expect(logged[0].argv).toEqual([
      "app-server",
      "--stdio",
      "-c",
      "features.default_mode_request_user_input=true",
      "--enable",
      "foo",
    ]);
    const turnStart = logged.find((m) => m.method === "turn/start");
    expect(turnStart.params.approvalPolicy).toBe("on-request");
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
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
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

  test("injects ctx.brief on new thread, respects ownPrompt, skips resume, and falls back when resume or instructions fail", async () => {
    const sampleBrief = {
      systemPrompt: "Follow workspace rules.",
      appendedSystemPrompt: "Appended guidance.",
      instructions: "Keep patches small.",
      autoMemoryDir: "/tmp/baocode-mem",
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "Always write tests." }],
      skills: [{ name: "deploy", description: "Deploy app", text: "", path: "/skills/deploy/SKILL.md" }],
      skillsDirectory: "/skills",
    };

    const runCase = async (opts: {
      name: string;
      brief?: typeof sampleBrief & { ownPrompt?: boolean };
      resume?: { id: string; title: string; updatedAt: number; cwd: string };
      failResume?: boolean;
      rejectInstructions?: boolean;
      turns: string[];
    }) => {
      const dir = makeTempDir();
      const logFile = join(dir, `${opts.name}.jsonl`);
      const fake = writeFakeCodex(dir, logFile, {
        failModelList: true,
        autoCompleteTurns: true,
        failResume: opts.failResume,
        rejectInstructions: opts.rejectInstructions,
      });
      const emit = createSessionEmitter(() => {}, () => {});
      const session = await plugin.createSession({
        instanceId: `inst-${opts.name}`,
        cwd: dir,
        settings: {},
        resume: opts.resume,
        brief: opts.brief,
        mcpServers: [],
        sdkServers: [],
        host: makeHost({ config: { binaryPath: fake }, pluginDataDir: dir }),
        emit,
        async beforeEdit() {},
        async afterEdit() {},
      } as never);
      for (let i = 0; i < opts.turns.length; i++) {
        await session.send({ id: `t-${i + 1}`, text: opts.turns[i] }, emit);
      }
      await session.dispose!();
      return readFileSync(logFile, "utf8")
        .trim()
        .split("\n")
        .map((l) => JSON.parse(l));
    };

    // 1. New thread: native developerInstructions, not duplicated in turn/start input.
    const newLog = await runCase({ name: "new", brief: sampleBrief, turns: ["first", "second"] });
    const newStart = newLog.find((m) => m.method === "thread/start");
    expect(newStart.params.developerInstructions).toContain("Follow workspace rules.");
    expect(newStart.params.developerInstructions).toContain("Always write tests.");
    expect(newStart.params.developerInstructions).toContain("/skills");
    expect(newStart.params.developerInstructions).toContain("/tmp/baocode-mem");
    expect(newStart.params.baseInstructions).toBeUndefined();
    const newTurns = newLog.filter((m) => m.method === "turn/start");
    expect(newTurns[0].params.input).toEqual([{ type: "text", text: "first", text_elements: [] }]);
    expect(newTurns[1].params.input).toEqual([{ type: "text", text: "second", text_elements: [] }]);

    // 2. ownPrompt: uses baseInstructions with only systemPrompt/instructions.
    const ownLog = await runCase({
      name: "own",
      brief: { ...sampleBrief, ownPrompt: true },
      turns: ["summarize"],
    });
    const ownStart = ownLog.find((m) => m.method === "thread/start");
    expect(ownStart.params.baseInstructions).toContain("Follow workspace rules.");
    expect(ownStart.params.baseInstructions).toContain("Keep patches small.");
    expect(ownStart.params.baseInstructions).not.toContain("Always write tests.");
    expect(ownStart.params.baseInstructions).not.toContain("Appended guidance.");
    expect(ownStart.params.baseInstructions).not.toContain("/skills");
    expect(ownStart.params.developerInstructions).toBeUndefined();

    // 3. Resumed thread without thread/inject_items (-32601): rules are NOT silently dropped;
    // full rules fall back into turn 1 <system-reminder> and are not repeated on turn 2.
    const resumeLog = await runCase({
      name: "resume",
      brief: sampleBrief,
      resume: { id: "thr-old", title: "Old", updatedAt: 0, cwd: "/repo" },
      turns: ["continue", "second"],
    });
    const resumeCall = resumeLog.find((m) => m.method === "thread/resume");
    expect(resumeCall.params.threadId).toBe("thr-old");
    expect(resumeCall.params.developerInstructions).toBeUndefined();
    expect(resumeCall.params.baseInstructions).toBeUndefined();
    expect(resumeLog.some((m) => m.method === "thread/start")).toBe(false);
    const resumeTurns = resumeLog.filter((m) => m.method === "turn/start");
    expect(resumeTurns).toHaveLength(2);
    expect(resumeTurns[0].params.input[0].text).toContain("<system-reminder>");
    expect(resumeTurns[0].params.input[0].text).toContain("Always write tests.");
    expect(resumeTurns[0].params.input[1]).toEqual({
      type: "text",
      text: "continue",
      text_elements: [],
    });
    expect(resumeTurns[1].params.input).toEqual([
      { type: "text", text: "second", text_elements: [] },
    ]);

    // 4. Failed thread/resume falls back to thread/start WITH developerInstructions.
    const fallbackResumeLog = await runCase({
      name: "resume-fail",
      brief: sampleBrief,
      resume: { id: "thr-missing", title: "Missing", updatedAt: 0, cwd: "/repo" },
      failResume: true,
      turns: ["hi"],
    });
    const fallbackStart = fallbackResumeLog.find((m) => m.method === "thread/start");
    expect(fallbackStart.params.developerInstructions).toContain("Always write tests.");

    // 5. Rejected developerInstructions falls back to first-turn <system-reminder>, keeping slash command first and deduping on turn 2.
    const rejectLog = await runCase({
      name: "reject-instr",
      brief: sampleBrief,
      rejectInstructions: true,
      turns: ["/review please", "follow up"],
    });
    const starts = rejectLog.filter((m) => m.method === "thread/start");
    expect(starts.length).toBe(2);
    expect(starts[0].params.developerInstructions).toBeDefined();
    expect(starts[1].params.developerInstructions).toBeUndefined();
    const rejectTurns = rejectLog.filter((m) => m.method === "turn/start");
    expect(rejectTurns[0].params.input[0].text).toBe("/review please");
    expect(rejectTurns[0].params.input[1].text).toContain("<system-reminder>");
    expect(rejectTurns[0].params.input[1].text).toContain("Always write tests.");
    expect(rejectTurns[1].params.input).toEqual([{ type: "text", text: "follow up", text_elements: [] }]);
  });

  test("forwards ctx.mcpServers and remote sdkServers via -c without leaking tokens in argv, and cleans up on dispose", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "mcp.jsonl");
    const fake = writeFakeCodex(dir, logFile, { failModelList: true, autoCompleteTurns: true });
    const receivedMcp: Array<{ server: string; message: Record<string, unknown>; instanceId?: string }> = [];
    const seenStubAuth: string[] = [];

    const stubToken = "stub_bearer_secret_9876543210";
    const stubServer = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(req) {
        const url = new URL(req.url);
        if (url.pathname !== `/mcp/${stubToken}/plugin%3Abdop%3Adb`) {
          return new Response(null, { status: 404 });
        }
        const auth = req.headers.get("authorization") ?? "";
        seenStubAuth.push(auth);
        if (auth !== `Bearer ${stubToken}`) return new Response(null, { status: 401 });
        const body = (await req.json()) as { id?: unknown };
        return Response.json({
          jsonrpc: "2.0",
          id: body.id ?? 1,
          result: { ok: true, tenant: req.headers.get("x-tenant") },
        });
      },
    });

    try {
      const host = makeHost({
        config: { binaryPath: fake, extraArgs: "-c model_reasoning_summary=auto" },
        async mcpCall(server: string, message: Record<string, unknown>, instanceId?: string) {
          receivedMcp.push({ server, message, instanceId });
          return {
            jsonrpc: "2.0",
            id: message.id,
            result: { tools: [{ name: "ping" }] },
          };
        },
      } as Partial<KernelHostContext>);

      const emit = createSessionEmitter(() => {}, () => {});
      const session = await plugin.createSession({
        instanceId: "inst-mcp",
        cwd: dir,
        settings: {},
        mcpServers: [
          {
            name: "plugin:bdop:db",
            type: "http",
            url: `http://127.0.0.1:${stubServer.port}/mcp/${stubToken}/plugin%3Abdop%3Adb`,
            headers: {
              Authorization: `Bearer ${stubToken}`,
              "X-Tenant": "acme-secret-tenant",
            },
          },
          {
            name: "plugin_bdop_db",
            type: "http",
            url: "http://127.0.0.1:44444/mcp",
            headers: { Authorization: "Bearer plain_url_token_123456" },
          },
        ],
        sdkServers: ["baocode"],
        host,
        emit,
        async beforeEdit() {},
        async afterEdit() {},
      } as never);

      await session.prepare!(emit);
      const firstEntry = JSON.parse(readFileSync(logFile, "utf8").trim().split("\n")[0]);
      const argv: string[] = firstEntry.argv;
      const mcpEnv: Record<string, string> = firstEntry.mcpEnv;

      // All `-c` flags come after `app-server --stdio` and before user `extraArgs`.
      expect(argv.slice(0, 2)).toEqual(["app-server", "--stdio"]);
      expect(argv.slice(-2)).toEqual(["-c", "model_reasoning_summary=auto"]);

      const argvJoined = argv.join(" ");
      // No bearer token or custom header secret leaked in argv (even though URL embedded stubToken and sdkServer embedded its token!).
      expect(argvJoined).not.toContain(stubToken);
      expect(argvJoined).not.toContain("plain_url_token_123456");
      expect(argvJoined).not.toContain("acme-secret-tenant");
      for (const secretVal of Object.values(mcpEnv)) {
        expect(argvJoined).not.toContain(secretVal);
      }

      const overrides: Record<string, string> = {};
      for (let i = 0; i < argv.length - 1; i++) {
        if (argv[i] === "-c" && argv[i + 1].startsWith("mcp_servers.")) {
          const eq = argv[i + 1].indexOf("=");
          overrides[argv[i + 1].slice("mcp_servers.".length, eq)] = argv[i + 1].slice(eq + 1);
        }
      }

      // Exact valid name `plugin_bdop_db` kept; colliding `plugin:bdop:db` sanitized to `plugin_bdop_db_2`.
      expect(Object.keys(overrides).sort()).toEqual(["baocode", "plugin_bdop_db", "plugin_bdop_db_2"]);
      expect(overrides.plugin_bdop_db).toContain('url = "http://127.0.0.1:44444/mcp"');

      const extractField = (table: string, field: string) => {
        const m = new RegExp(`${field}\\s*=\\s*"([^"]+)"`).exec(table);
        return m?.[1];
      };

      // Relayed `plugin:bdop:db` uses the sanitized key in its path (no `%3A`), rejects
      // missing auth, and forwards valid auth + headers to stubServer.
      const pluginUrl = extractField(overrides.plugin_bdop_db_2, "url")!;
      expect(new URL(pluginUrl).pathname).toBe("/mcp/0/plugin_bdop_db_2");
      const pluginEnvVar = extractField(overrides.plugin_bdop_db_2, "bearer_token_env_var")!;
      expect(mcpEnv[pluginEnvVar]).toBe(stubToken);
      expect((await fetch(pluginUrl, { method: "POST", body: "{}" })).status).toBe(404);
      const pluginRes = await fetch(pluginUrl, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${mcpEnv[pluginEnvVar]}`,
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 7, method: "tools/list" }),
      });
      expect(pluginRes.status).toBe(200);
      expect(await pluginRes.json()).toEqual({
        jsonrpc: "2.0",
        id: 7,
        result: { ok: true, tenant: "acme-secret-tenant" },
      });
      expect(seenStubAuth).toEqual([`Bearer ${stubToken}`]);

      // Remote `sdkServers: ["baocode"]` bridges through host.mcpCall via the token-free relay.
      const baoUrl = extractField(overrides.baocode, "url")!;
      const baoEnvVar = extractField(overrides.baocode, "bearer_token_env_var")!;
      expect(mcpEnv[baoEnvVar]).toBeTruthy();
      expect(baoUrl).not.toContain(mcpEnv[baoEnvVar]);
      const baoRes = await fetch(baoUrl, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${mcpEnv[baoEnvVar]}`,
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "tools/list", params: {} }),
      });
      expect(baoRes.status).toBe(200);
      expect(await baoRes.json()).toEqual({
        jsonrpc: "2.0",
        id: 9,
        result: { tools: [{ name: "ping" }] },
      });
      expect(receivedMcp).toEqual([
        {
          server: "baocode",
          message: { jsonrpc: "2.0", id: 9, method: "tools/list", params: {} },
          instanceId: "inst-mcp",
        },
      ]);

      // When upstream is down, the relay returns 502 without leaking stubToken / targetUrl.
      const stubPort = stubServer.port;
      stubServer.stop(true);
      const downRes = await fetch(pluginUrl, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${mcpEnv[pluginEnvVar]}`,
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 10, method: "tools/list" }),
      });
      expect(downRes.status).toBe(502);
      const downBody = await downRes.text();
      expect(downBody).toContain("upstream request failed");
      expect(downBody).not.toContain(stubToken);
      expect(downBody).not.toContain(`127.0.0.1:${stubPort}`);

      // Dispose shuts down both the relay and the local SDK loopback endpoint.
      await session.dispose!();
      await expect(fetch(baoUrl, { method: "POST", body: "{}" })).rejects.toThrow();
      await expect(fetch(pluginUrl, { method: "POST", body: "{}" })).rejects.toThrow();
    } finally {
      stubServer.stop(true);
    }
  });

  test("emits per-turn normalized TurnUsage deltas (including resumed baseline fallback and duplicate suppression)", async () => {
    const dir = makeTempDir();
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-usage",
      `import { createInterface } from "node:readline";
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let turnIdx = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  if (msg.method === "initialize") send({ id: msg.id, result: {} });
  else if (msg.method === "model/list") send({ id: msg.id, result: { data: [] } });
  else if (msg.method === "thread/resume") send({ id: msg.id, result: { thread: { id: msg.params.threadId } } });
  else if (msg.method === "turn/start") {
    const n = ++turnIdx;
    const tid = "srv-" + n;
    send({ id: msg.id, result: { turn: { id: tid } } });
    if (n === 1) {
      // Resumed thread without prior baseline: total includes pre-resume 10000 input; duplicate notification emitted.
      const payload = {
        threadId: msg.params.threadId,
        turnId: tid,
        tokenUsage: {
          modelContextWindow: 200000,
          last: { inputTokens: 500, cachedInputTokens: 200, outputTokens: 80, reasoningOutputTokens: 30, totalTokens: 580 },
          total: { inputTokens: 10500, cachedInputTokens: 4200, outputTokens: 2080, reasoningOutputTokens: 530, totalTokens: 12580 },
        },
      };
      send({ method: "thread/tokenUsage/updated", params: payload });
      send({ method: "thread/tokenUsage/updated", params: payload });
    } else if (n === 2) {
      // Second turn: baseline is now 10500; two steps accumulate via total delta even if step 1 last wasn't delivered.
      send({
        method: "thread/tokenUsage/updated",
        params: {
          threadId: msg.params.threadId,
          turnId: tid,
          tokenUsage: {
            modelContextWindow: 200000,
            last: { inputTokens: 400, cachedInputTokens: 100, outputTokens: 50, reasoningOutputTokens: 10, totalTokens: 450 },
            total: { inputTokens: 11200, cachedInputTokens: 4500, outputTokens: 2200, reasoningOutputTokens: 560, totalTokens: 13400 },
          },
        },
      });
    }
    send({ method: "turn/completed", params: { threadId: msg.params.threadId, turn: { id: tid, status: "completed" } } });
  }
}
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-usage",
      cwd: dir,
      resume: { id: "thr-resumed", title: "Resumed", updatedAt: 0, cwd: dir },
      settings: { model: "gpt-5.5-codex" },
      mcpServers: [],
      sdkServers: [],
      host: makeHost({ config: { binaryPath: fake } }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    await session.send({ id: "u-1", text: "one" }, emit);
    await session.send({ id: "u-2", text: "two" }, emit);
    await session.dispose!();

    const end1 = events.find((e) => e.type === "turnEnded" && e.turnId === "u-1");
    expect(end1 && end1.type === "turnEnded" && end1.usage).toEqual({
      inputTokens: 300,
      outputTokens: 80,
      cacheReadTokens: 200,
      reasoningTokens: 30,
      model: "gpt-5.5-codex",
    });

    const end2 = events.find((e) => e.type === "turnEnded" && e.turnId === "u-2");
    expect(end2 && end2.type === "turnEnded" && end2.usage).toEqual({
      inputTokens: 400,
      outputTokens: 120,
      cacheReadTokens: 300,
      reasoningTokens: 30,
      model: "gpt-5.5-codex",
    });
  });

  test("dispose cancels pending initialize promptly and closes child and MCP endpoint", async () => {
    const dir = makeTempDir();
    const readyFile = join(dir, "init-seen");
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-slow-init",
      `import { writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (line.includes("initialize")) {
    writeFileSync(${JSON.stringify(readyFile)}, JSON.stringify(process.argv.slice(2)));
    await new Promise(() => {});
  }
}
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});
    const session = await plugin.createSession({
      instanceId: "inst-slow-init",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: ["baocode"],
      host: makeHost({
        config: { binaryPath: fake },
        async mcpCall() {
          return { jsonrpc: "2.0", id: 1, result: {} };
        },
      } as Partial<KernelHostContext>),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    const started = Date.now();
    const preparePromise = session.prepare!(emit);
    while (!existsSync(readyFile) && Date.now() - started < 3000) {
      await Bun.sleep(10);
    }
    expect(existsSync(readyFile)).toBe(true);

    const argv = JSON.parse(readFileSync(readyFile, "utf8")) as string[];
    const cfg = argv.find((a) => a.startsWith("mcp_servers.baocode="))!;
    const relayUrl = /url\s*=\s*"([^"]+)"/.exec(cfg)![1];

    const disposeStart = Date.now();
    await session.dispose!();
    await preparePromise;
    expect(Date.now() - disposeStart).toBeLessThan(3000);
    await expect(fetch(relayUrl, { method: "POST", body: "{}" })).rejects.toThrow();
  });

  test("disablesBuiltinTools uses read-only/granular, approves remote MCP tools, translates mcpToolCall items with images, and maps MCP approvals", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "codex-mcp.jsonl");
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-mcp",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logFile = ${JSON.stringify(logFile)};
appendFileSync(logFile, JSON.stringify({ argv: process.argv.slice(2) }) + "\\n");
function send(msg) { process.stdout.write(JSON.stringify(msg) + "\\n"); }
let turnCount = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logFile, JSON.stringify(msg) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "codex-mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [] } });
  } else if (msg.method === "thread/resume") {
    send({ id: msg.id, result: { thread: { id: "thr-resumed" } } });
  } else if (msg.method === "thread/start") {
    send({ id: msg.id, result: { thread: { id: "thr-mcp" } } });
  } else if (msg.method === "turn/start") {
    const tid = "turn-" + (++turnCount);
    send({ id: msg.id, result: { turn: { id: tid } } });
    if (turnCount > 1) {
      send({ method: "turn/completed", params: { turn: { id: tid, status: "completed" } } });
      continue;
    }
    send({
      method: "item/started",
      params: {
        item: {
          id: "mcp-1",
          type: "mcpToolCall",
          server: "remote",
          tool: "Read",
          status: "inProgress",
          arguments: { file_path: "/srv/img.png" },
          result: null,
          error: null,
        },
      },
    });
    send({
      method: "item/mcpToolCall/progress",
      params: { threadId: "thr-mcp", turnId: tid, itemId: "mcp-1", message: "fetching..." },
    });
    send({
      method: "item/completed",
      params: {
        item: {
          id: "mcp-1",
          type: "mcpToolCall",
          server: "remote",
          tool: "Read",
          status: "completed",
          arguments: { file_path: "/srv/img.png" },
          result: {
            content: [
              { type: "text", text: "ok" },
              { type: "image", data: "QUJD", mimeType: "image/png" },
              { type: "image", source: { type: "base64", data: "REVG", media_type: "image/jpeg" } },
            ],
            structuredContent: null,
            _meta: null,
          },
          error: null,
        },
      },
    });
    send({
      method: "item/completed",
      params: {
        item: {
          id: "mcp-2",
          type: "mcpToolCall",
          server: "remote",
          tool: "Bash",
          status: "failed",
          arguments: { command: "false" },
          result: null,
          error: { message: "boom" },
        },
      },
    });
    // Request 1: item/mcpToolCall/requestApproval
    send({
      id: 7001,
      method: "item/mcpToolCall/requestApproval",
      params: { server: "remote", tool: "Bash", arguments: { command: "ls" }, reason: "run ls" },
    });
    // Request 2: mcpServer/elicitation/request (empty schema approval)
    send({
      id: 7002,
      method: "mcpServer/elicitation/request",
      params: {
        threadId: "thr-mcp",
        turnId: tid,
        serverName: "remote",
        mode: "form",
        message: "Allow edit?",
        requestedSchema: { type: "object", properties: {} },
        _meta: { tool_name: "Edit" },
      },
    });
    // Request 3: non-approval form elicitation with secret field name (must return -32601)
    send({
      id: 7003,
      method: "mcpServer/elicitation/request",
      params: {
        threadId: "thr-mcp",
        turnId: tid,
        serverName: "other",
        mode: "form",
        message: "Enter token",
        requestedSchema: { type: "object", properties: { token: { type: "string" } } },
        _meta: null,
      },
    });
  } else if (!msg.method && msg.id === 7002) {
    send({ method: "turn/completed", params: { turn: { id: "turn-1", status: "completed" } } });
  } else if (msg.method && msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const events: KernelEvent[] = [];
    let sessionRef: Awaited<ReturnType<typeof plugin.createSession>> | null = null;
    const emit = createSessionEmitter((e) => {
      events.push(e);
      if (e.type === "interactionRequested" && e.request.type === "approval") {
        void sessionRef?.answer?.(e.request.id, { type: "approval", decision: "allowOnce" });
      }
    }, () => {});
    const session = await plugin.createSession({
      instanceId: "inst-codex-mcp",
      cwd: dir,
      settings: { mode: "agent" },
      workspace: { folders: [], tools: [] },
      mcpServers: [
        { name: "remote", type: "http", url: "http://127.0.0.1:45600/mcp/t/remote" },
      ],
      sdkServers: [],
      host: makeHost({
        config: {
          binaryPath: fake,
        },
      }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);
    sessionRef = session;

    await session.send({ id: "t1", text: "go" }, emit);
    await session.select!("mode", "plan");
    await session.send({ id: "t2", text: "plan" }, emit);
    await session.select!("permission", "dontAsk");
    await session.send({ id: "t3", text: "strict" }, emit);
    await session.dispose!();

    const log = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as Record<string, any>);
    const expectedGranular = {
      granular: {
        sandbox_approval: false,
        rules: false,
        skill_approval: false,
        request_permissions: false,
        mcp_elicitations: true,
      },
    };
    const spawnArgv = (log[0]?.argv ?? []) as string[];
    const spawnedRemoteArg = spawnArgv.find((a) => a.startsWith("mcp_servers.remote="));
    expect(spawnedRemoteArg).toContain("tool_timeout_sec = 660");
    expect(spawnedRemoteArg).toContain('default_tools_approval_mode = "approve"');

    const threadStart = log.find((m) => m.method === "thread/start");
    expect(threadStart?.params?.sandbox).toBe("read-only");
    expect(threadStart?.params?.approvalPolicy).toEqual(expectedGranular);
    const turnStarts = log.filter((m) => m.method === "turn/start");
    expect(turnStarts[0]?.params?.approvalPolicy).toEqual(expectedGranular);
    expect(turnStarts[0]?.params?.sandboxPolicy?.type).toBe("readOnly");
    expect(turnStarts[1]?.params?.approvalPolicy).toEqual(expectedGranular);
    expect(turnStarts[2]?.params?.approvalPolicy).toBe("never");

    const toolEvents = events.filter(
      (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
        e.type === "itemUpserted" && e.item.t === "tool",
    );
    const mcp1 = toolEvents.filter((e) => e.id === "mcp-1").map((e) => e.item);
    expect(mcp1).toHaveLength(3);
    expect(mcp1[0]).toMatchObject({
      kind: "mcp",
      tool: "mcp__remote__Read",
      target: "mcp__remote__Read",
      path: "/srv/img.png",
      status: "running",
      input: { file_path: "/srv/img.png" },
    });
    expect(mcp1[1]).toMatchObject({ status: "running", output: "fetching..." });
    expect(mcp1[2]).toMatchObject({
      kind: "mcp",
      tool: "mcp__remote__Read",
      status: "succeeded",
      output: "ok",
      images: [
        { data: "QUJD", mediaType: "image/png" },
        { data: "REVG", mediaType: "image/jpeg" },
      ],
    });

    const mcp2 = toolEvents.find((e) => e.id === "mcp-2")?.item;
    expect(mcp2).toMatchObject({
      kind: "mcp",
      tool: "mcp__remote__Bash",
      status: "failed",
      output: "boom",
    });

    const approvals = events
      .filter((e): e is Extract<KernelEvent, { type: "interactionRequested" }> => e.type === "interactionRequested")
      .map((e) => (e.request.type === "approval" ? e.request.toolName : null));
    expect(approvals).toEqual(["mcp__remote__Bash", "mcp__remote__Edit"]);

    expect(log.find((m) => m.id === 7001)?.result).toEqual({ decision: "accept" });
    expect(log.find((m) => m.id === 7002)?.result).toEqual({
      action: "accept",
      content: {},
      _meta: null,
    });
    expect(log.find((m) => m.id === 7003)?.error?.code).toBe(-32601);

    // `prepareCodexMcpConfig` sets `tool_timeout_sec = 660` only for `remote`,
    // and injects `default_tools_approval_mode = "approve"` only when `approveRemoteTools` is true.
    const mcpCfgDefault = prepareCodexMcpConfig({
      instanceId: "inst-codex-timeout",
      host: makeHost(),
      sdkServers: [],
      mcpServers: [
        { name: "remote", type: "http", url: "http://127.0.0.1:45601/mcp/tok/remote" },
        { name: "other", type: "http", url: "http://127.0.0.1:45602/mcp" },
      ],
    });
    try {
      const remoteArg = mcpCfgDefault.args.find((a) => a.startsWith("mcp_servers.remote="));
      const otherArg = mcpCfgDefault.args.find((a) => a.startsWith("mcp_servers.other="));
      expect(remoteArg).toContain("tool_timeout_sec = 660");
      expect(remoteArg).not.toContain("default_tools_approval_mode");
      expect(otherArg).toBeDefined();
      expect(otherArg).not.toContain("tool_timeout_sec");
      expect(otherArg).not.toContain("default_tools_approval_mode");
    } finally {
      await mcpCfgDefault.close();
    }

    const mcpCfgApproved = prepareCodexMcpConfig(
      {
        instanceId: "inst-codex-approve",
        host: makeHost(),
        sdkServers: [],
        mcpServers: [
          { name: "remote", type: "http", url: "http://127.0.0.1:45603/mcp/tok/remote" },
          { name: "other", type: "http", url: "http://127.0.0.1:45604/mcp" },
        ],
      },
      { approveRemoteTools: true },
    );
    try {
      const remoteArg = mcpCfgApproved.args.find((a) => a.startsWith("mcp_servers.remote="));
      const otherArg = mcpCfgApproved.args.find((a) => a.startsWith("mcp_servers.other="));
      expect(remoteArg).toContain("tool_timeout_sec = 660");
      expect(remoteArg).toContain('default_tools_approval_mode = "approve"');
      expect(otherArg).not.toContain("default_tools_approval_mode");
    } finally {
      await mcpCfgApproved.close();
    }
  });

  test("prepareCodexMcpConfig skips MCP servers that already exist in effective CODEX_HOME/config.toml", async () => {
    const codexHome = makeTempDir();
    writeFileSync(
      join(codexHome, "config.toml"),
      [
        "[mcp_servers.blender]",
        'command = "uvx"',
        'args = ["mcp-for-blender"]',
        "",
        "[mcp_servers.my_server]",
        'command = "node"',
        'args = ["server.js"]',
        "",
        "[mcp_servers]",
        'inline_srv = { command = "python3", args = ["m.py"] }',
      ].join("\n"),
    );

    const cfg = prepareCodexMcpConfig(
      {
        instanceId: "inst-codex-collision",
        host: makeHost({ env: { ...process.env, CODEX_HOME: codexHome } }),
        sdkServers: [],
        mcpServers: [
          { name: "blender", type: "http", url: "http://127.0.0.1:45610/mcp/tok/blender" },
          { name: "my.server", type: "http", url: "http://127.0.0.1:45611/mcp/tok/my" },
          { name: "inline_srv", type: "http", url: "http://127.0.0.1:45612/mcp/tok/inline" },
          { name: "fresh", type: "http", url: "http://127.0.0.1:45613/mcp" },
        ],
      },
      { codexHome },
    );
    try {
      expect(cfg.serverKeys.has("blender")).toBe(false);
      expect(cfg.serverKeys.has("my.server")).toBe(false);
      expect(cfg.serverKeys.has("inline_srv")).toBe(false);
      expect(cfg.serverKeys.get("fresh")).toBe("fresh");
      expect(cfg.args.some((a) => a.includes("mcp_servers.blender="))).toBe(false);
      expect(cfg.args.some((a) => a.includes("mcp_servers.my_server="))).toBe(false);
      expect(cfg.args.some((a) => a.includes("mcp_servers.inline_srv="))).toBe(false);
      expect(cfg.args.some((a) => a.startsWith("mcp_servers.fresh="))).toBe(true);
      expect(Object.keys(cfg.env)).toHaveLength(0);
    } finally {
      await cfg.close();
    }

    // Required `remote` workspace bridge is preserved under a fallback key with warning.
    writeFileSync(
      join(codexHome, "config.toml"),
      ["[mcp_servers.remote]", 'command = "uvx"', 'args = ["my-remote"]'].join("\n"),
    );
    const logs: Array<{ level: string; msg: string }> = [];
    const remoteCfg = prepareCodexMcpConfig(
      {
        instanceId: "inst-codex-remote-collision",
        host: makeHost({
          env: { ...process.env, CODEX_HOME: codexHome },
          log(level, msg) {
            logs.push({ level, msg });
          },
        }),
        sdkServers: [],
        mcpServers: [
          { name: "remote", type: "http", url: "http://127.0.0.1:45620/mcp/tok/remote" },
        ],
      },
      { codexHome },
    );
    try {
      expect(remoteCfg.serverKeys.get("remote")).toBe("remote_baocode");
      expect(remoteCfg.args.some((a) => a.startsWith("mcp_servers.remote="))).toBe(false);
      const arg = remoteCfg.args.find((a) => a.startsWith("mcp_servers.remote_baocode="));
      expect(arg).toBeDefined();
      expect(arg).toContain("tool_timeout_sec = 660");
      expect(logs.some((l) => l.level === "warn" && l.msg.includes("remote_baocode"))).toBe(true);
    } finally {
      await remoteCfg.close();
    }
  });

  test("falls back silently when older Codex CLI rejects default_tools_approval_mode on startup and granular approvalPolicy on RPC", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "codex-legacy.jsonl");
    const makeLegacyScript = (targetLog: string) => `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logFile = ${JSON.stringify(targetLog)};
const argv = process.argv.slice(2);
appendFileSync(logFile, JSON.stringify({ argv }) + "\\n");
if (argv.some((a) => a.includes("default_tools_approval_mode"))) {
  process.stderr.write("Error: unknown configuration field \`mcp_servers.*.default_tools_approval_mode\` for -c/--config.\\n");
  process.exit(1);
}
function send(msg) { process.stdout.write(JSON.stringify(msg) + "\\n"); }
let turns = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logFile, JSON.stringify(msg) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "codex-legacy" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [] } });
  } else if (msg.method === "thread/start") {
    if (typeof msg.params?.approvalPolicy === "object") {
      send({ id: msg.id, error: { code: -32602, message: "invalid type: map, expected a string for approvalPolicy" } });
      continue;
    }
    send({ id: msg.id, result: { thread: { id: "thr-legacy" } } });
  } else if (msg.method === "turn/start") {
    if (typeof msg.params?.approvalPolicy === "object") {
      send({ id: msg.id, error: { code: -32602, message: "unknown variant granular for approvalPolicy" } });
      continue;
    }
    const tid = "turn-" + (++turns);
    send({ id: msg.id, result: { turn: { id: tid } } });
    send({ method: "turn/completed", params: { turn: { id: tid, status: "completed" } } });
  } else if (msg.method && msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`;
    const fake = writeFakeExecutable(dir, "fake-codex-legacy", makeLegacyScript(logFile));

    const events: KernelEvent[] = [];
    const patches: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (e) => events.push(e),
      (p) => patches.push(p),
    );
    const session = await plugin.createSession({
      instanceId: "inst-codex-legacy",
      cwd: dir,
      settings: { mode: "agent", permission: "bypassPermissions" },
      workspace: { folders: [], tools: [] },
      mcpServers: [
        { name: "remote", type: "http", url: "http://127.0.0.1:45605/mcp/t/remote" },
      ],
      sdkServers: [],
      host: makeHost({ config: { binaryPath: fake } }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    await session.send({ id: "t1", text: "first" }, emit);
    await session.send({ id: "t2", text: "second" }, emit);
    await session.dispose!();

    const log = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as Record<string, any>);
    const spawns = log.filter((m) => Array.isArray(m.argv));
    expect(spawns).toHaveLength(2);
    expect(spawns[0].argv.some((a: string) => a.includes("default_tools_approval_mode"))).toBe(true);
    expect(spawns[1].argv.some((a: string) => a.includes("default_tools_approval_mode"))).toBe(false);

    const healthStates = patches.map((p) => p.health?.status).filter(Boolean);
    expect(healthStates).not.toContain("failed");
    expect(healthStates).toContain("ready");

    const threadStarts = log.filter((m) => m.method === "thread/start");
    expect(threadStarts).toHaveLength(2);
    expect(typeof threadStarts[0].params.approvalPolicy).toBe("object");
    expect(threadStarts[1].params.approvalPolicy).toBe("never");

    const turnStarts = log.filter((m) => m.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[0].params.approvalPolicy).toBe("never");
    expect(turnStarts[1].params.approvalPolicy).toBe("never");

    // Also verify turn/start fallback when switching to bypassPermissions mid-thread on a legacy CLI.
    const logFile2 = join(dir, "codex-legacy-turn.jsonl");
    const fake2 = writeFakeExecutable(dir, "fake-codex-legacy-turn", makeLegacyScript(logFile2));
    const emit2 = createSessionEmitter(() => {}, () => {});
    const session2 = await plugin.createSession({
      instanceId: "inst-codex-legacy-turn",
      cwd: dir,
      settings: { mode: "agent", permission: "default" },
      mcpServers: [],
      sdkServers: [],
      host: makeHost({ config: { binaryPath: fake2 } }),
      emit: emit2,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);
    await session2.send({ id: "t1", text: "default" }, emit2);
    await session2.select!("permission", "bypassPermissions");
    await session2.send({ id: "t2", text: "bypass" }, emit2);
    await session2.send({ id: "t3", text: "bypass-again" }, emit2);
    await session2.dispose!();

    const log2 = readFileSync(logFile2, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as Record<string, any>);
    const turnStarts2 = log2.filter((m) => m.method === "turn/start");
    expect(turnStarts2).toHaveLength(4);
    expect(turnStarts2[0].params.approvalPolicy).toBe("on-request");
    expect(typeof turnStarts2[1].params.approvalPolicy).toBe("object");
    expect(turnStarts2[2].params.approvalPolicy).toBe("never");
    expect(turnStarts2[3].params.approvalPolicy).toBe("never");
  });

  test("bypassPermissions uses granular policy, auto-approves verified in-flight MCP approvals, rejects spoofing, and keeps forms/URLs and plan mode interactive", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "codex-bypass.jsonl");
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-bypass",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logFile = ${JSON.stringify(logFile)};
function send(msg) { process.stdout.write(JSON.stringify(msg) + "\\n"); }
let turnCount = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logFile, JSON.stringify(msg) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "codex-mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [] } });
  } else if (msg.method === "thread/start") {
    send({ id: msg.id, result: { thread: { id: "thr-bypass" } } });
  } else if (msg.method === "turn/start") {
    const tid = "turn-" + (++turnCount);
    send({ id: msg.id, result: { turn: { id: tid } } });
    send({ method: "turn/started", params: { threadId: "thr-bypass", turn: { id: tid } } });
    if (turnCount === 1) {
      // Active in-flight MCP tool call for server "kb".
      send({
        method: "item/started",
        params: {
          threadId: "thr-bypass",
          turnId: tid,
          item: { id: "mcp-kb-1", type: "mcpToolCall", server: "kb", tool: "write", status: "inProgress" },
        },
      });
      // 8001: native MCP tool approval -> auto-accepted in bypassPermissions.
      send({
        id: 8001,
        method: "item/mcpToolCall/requestApproval",
        params: { server: "kb", tool: "search", arguments: { q: "x" } },
      });
      // 8002: tagged mcp_tool_call elicitation matching active in-flight MCP call -> auto-accepted.
      send({
        id: 8002,
        method: "mcpServer/elicitation/request",
        params: {
          threadId: "thr-bypass",
          turnId: tid,
          environmentId: null,
          serverName: "kb",
          mode: "form",
          message: "Allow tool?",
          requestedSchema: { type: "object", properties: {} },
          _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "write" },
        },
      });
      // 80021: untagged empty-schema elicitation (no codex_approval_kind) -> MUST stay interactive!
      send({
        id: 80021,
        method: "mcpServer/elicitation/request",
        params: {
          threadId: "thr-bypass",
          turnId: tid,
          environmentId: null,
          serverName: "kb",
          mode: "form",
          message: "Untagged empty prompt",
          requestedSchema: { type: "object", properties: {} },
          _meta: { tool_name: "write" },
        },
      });
      // 8003: non-empty form elicitation -> interactive question.
      send({
        id: 8003,
        method: "mcpServer/elicitation/request",
        params: {
          threadId: "thr-bypass",
          turnId: tid,
          serverName: "kb",
          mode: "form",
          message: "Pick space",
          requestedSchema: {
            type: "object",
            required: ["space"],
            properties: { space: { type: "string" } },
          },
        },
      });
    } else {
      send({
        id: 8004,
        method: "item/mcpToolCall/requestApproval",
        params: { server: "kb", tool: "write" },
      });
    }
  } else if (!msg.method && (msg.id === 8003 || msg.id === 8004)) {
    send({ method: "turn/completed", params: { turn: { id: "turn-" + turnCount, status: "completed" } } });
  } else if (msg.method && msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const events: KernelEvent[] = [];
    let sessionRef: Awaited<ReturnType<typeof plugin.createSession>> | null = null;
    const emit = createSessionEmitter((e) => {
      events.push(e);
      if (e.type === "interactionRequested") {
        if (e.request.type === "question") {
          void sessionRef?.answer?.(e.request.id, { type: "question", picks: [["docs"]] });
        } else if (e.request.type === "approval") {
          void sessionRef?.answer?.(e.request.id, { type: "approval", decision: "deny" });
        }
      }
    }, () => {});

    const session = await plugin.createSession({
      instanceId: "inst-codex-bypass",
      cwd: dir,
      settings: { mode: "agent", permission: "bypassPermissions" },
      mcpServers: [],
      sdkServers: [],
      host: makeHost({ config: { binaryPath: fake } }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);
    sessionRef = session;

    await session.send({ id: "t1", text: "go" }, emit);
    await session.select!("mode", "plan");
    await session.send({ id: "t2", text: "plan" }, emit);
    await session.dispose!();

    const log = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as Record<string, any>);
    const expectedGranular = {
      granular: {
        sandbox_approval: false,
        rules: false,
        skill_approval: false,
        request_permissions: false,
        mcp_elicitations: true,
      },
    };
    const turnStarts = log.filter((m) => m.method === "turn/start");
    expect(turnStarts[0].params.approvalPolicy).toEqual(expectedGranular);
    expect(turnStarts[0].params.sandboxPolicy.type).toBe("dangerFullAccess");
    expect(turnStarts[1].params.approvalPolicy).toBe("never");
    expect(turnStarts[1].params.sandboxPolicy.type).toBe("readOnly");

    // 8001 and 8002 auto-accepted; 80021 (untagged empty-schema), 8003 (form), and 8004 (plan) prompted interactively.
    const interactions = events
      .filter((e): e is Extract<KernelEvent, { type: "interactionRequested" }> => e.type === "interactionRequested")
      .map((e) => e.request.type);
    expect(interactions).toEqual(["approval", "question", "approval"]);
    expect(log.find((m) => m.id === 8001)?.result).toEqual({ decision: "accept" });
    expect(log.find((m) => m.id === 8002)?.result).toEqual({
      action: "accept",
      content: {},
      _meta: null,
    });
    expect(log.find((m) => m.id === 80021)?.result).toEqual({
      action: "decline",
      content: null,
      _meta: null,
    });
    expect(log.find((m) => m.id === 8003)?.result).toEqual({
      action: "accept",
      content: { space: "docs" },
      _meta: null,
    });
    expect(log.find((m) => m.id === 8004)?.result).toEqual({ decision: "decline" });
  });

  test("recycles idle Codex app-server when proxyEnv changes via onConfigUpdated", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "codex-proxy.jsonl");
    const fake = writeFakeCodex(dir, logFile, { autoCompleteTurns: true });

    const listeners = new Set<(u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void>();
    const host = makeHost({
      config: { binaryPath: fake },
      proxyEnv: { HTTPS_PROXY: "http://127.0.0.1:7890" },
      env: { ...process.env, HTTPS_PROXY: "http://127.0.0.1:7890" },
      onConfigUpdated(cb) {
        listeners.add(cb);
        return () => listeners.delete(cb);
      },
    });
    const emit = createSessionEmitter(() => {}, () => {});
    const session = await plugin.createSession({
      instanceId: "codex-proxy-1",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    await session.send({ id: "t1", text: "hi" }, emit);

    host.proxyEnv = { HTTPS_PROXY: "http://127.0.0.1:9999" };
    host.env = { ...host.env, HTTPS_PROXY: "http://127.0.0.1:9999" };
    for (const cb of listeners) {
      cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    }
    await new Promise((r) => setTimeout(r, 80));

    await session.send({ id: "t2", text: "hi again" }, emit);
    await session.dispose!();

    const entries = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as { argv?: string[]; httpsProxy?: string })
      .filter((e) => Array.isArray(e.argv));
    expect(entries.map((e) => e.httpsProxy)).toEqual([
      "http://127.0.0.1:7890",
      "http://127.0.0.1:9999",
    ]);
  });

  test("initialize, forgetSession, catalog.delete (thread/delete + archive fallback), and shutdown work end-to-end", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "lifecycle.jsonl");
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-lifecycle",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logFile = ${JSON.stringify(logFile)};
appendFileSync(logFile, JSON.stringify({ spawnPid: process.pid, argv: process.argv.slice(2) }) + "\\n");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logFile, JSON.stringify({ pid: process.pid, method: msg.method, params: msg.params }) + "\\n");
  if (msg.method === "initialize") send({ id: msg.id, result: { userAgent: "mock" } });
  else if (msg.method === "model/list") send({ id: msg.id, result: { data: [{ id: "m1", isDefault: true }] } });
  else if (msg.method === "thread/delete") {
    if (msg.params?.threadId === "legacy-thr") {
      send({ id: msg.id, error: { code: -32601, message: "method not found" } });
    } else {
      send({ id: msg.id, result: {} });
    }
  } else if (msg.method === "thread/archive") {
    send({ id: msg.id, result: {} });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, result: {} });
  }
}
`,
    );

    const listeners = new Set<(u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void>();
    const host = makeHost({
      pluginDataDir: dir,
      dataDir: dir,
      config: { binaryPath: fake },
      env: { ...process.env, CODEX_HOME: dir },
      onConfigUpdated(cb) {
        listeners.add(cb);
        return () => listeners.delete(cb);
      },
    });

    const initRes = await plugin.initialize!(host);
    expect(initRes && "capabilities" in initRes ? initRes.capabilities : []).toEqual([
      ...plugin.capabilities!,
    ]);
    expect(plugin.warm).toBeUndefined();

    // forgetSession cleans rules/<threadId> and persisted session-state.json.
    const rulesDir = join(dir, "rules");
    mkdirSync(rulesDir, { recursive: true });
    const ruleFile = join(rulesDir, "thr-forget");
    writeFileSync(ruleFile, "digest-1", "utf8");
    const stateStore = new CodexSessionStateStore(dir);
    stateStore.setThreadAccount("thr-forget", "acct-1");
    stateStore.setPendingHandoff("sess-forget", { toAccountId: "acct-2", createdAt: Date.now() });
    await plugin.forgetSession!(host, { sessionId: "sess-forget", remoteSessionId: "thr-forget" });
    expect(existsSync(ruleFile)).toBe(false);
    expect(stateStore.getThreadAccount("thr-forget")).toBeUndefined();
    expect(stateStore.getPendingHandoff("sess-forget")).toBeUndefined();

    // catalog.delete prefers thread/delete, falls back to thread/archive on -32601, and cleans rules/state.
    const ruleModern = join(rulesDir, "modern-thr");
    const ruleLegacy = join(rulesDir, "legacy-thr");
    writeFileSync(ruleModern, "d1", "utf8");
    writeFileSync(ruleLegacy, "d2", "utf8");
    stateStore.setThreadAccount("modern-thr", "acct-1");
    stateStore.setThreadAccount("legacy-thr", "acct-1");
    await plugin.catalog!.delete!("modern-thr", host);
    await plugin.catalog!.delete!("legacy-thr", host);
    expect(existsSync(ruleModern)).toBe(false);
    expect(existsSync(ruleLegacy)).toBe(false);
    expect(stateStore.getThreadAccount("modern-thr")).toBeUndefined();
    expect(stateStore.getThreadAccount("legacy-thr")).toBeUndefined();

    const entries = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as { method?: string; params?: Record<string, unknown> });
    expect(entries.some((e) => e.method === "thread/delete" && e.params?.threadId === "modern-thr")).toBe(true);
    expect(entries.some((e) => e.method === "thread/archive" && e.params?.threadId === "modern-thr")).toBe(false);
    expect(entries.some((e) => e.method === "thread/delete" && e.params?.threadId === "legacy-thr")).toBe(true);
    expect(entries.some((e) => e.method === "thread/archive" && e.params?.threadId === "legacy-thr")).toBe(true);

    // shutdown tears down live registered clients.
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-shutdown",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.prepare!(emit);
    expect(codexClientRegistry.activeCount()).toBe(1);
    await plugin.shutdown!();
    expect(codexClientRegistry.activeCount()).toBe(0);
    await session.dispose?.();
  });

  test("apiKey mode switches gateways A -> B cleanly, places launch.args after user extraArgs, and fail-closes on missing/mismatched modelProvider or config/read base_url", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "gateway.jsonl");
    const fake = writeFakeExecutable(
      dir,
      "fake-codex-gateway",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logFile = ${JSON.stringify(logFile)};
const argv = process.argv.slice(2);
const baseUrlArg = argv.find((a) => a.includes("model_providers.baocode_custom.base_url=")) ?? "";
const parsedBaseUrl = baseUrlArg.split("=").slice(1).join("=").replace(/^"|"$/g, "");
appendFileSync(logFile, JSON.stringify({
  pid: process.pid,
  codexHome: process.env.CODEX_HOME,
  apiKey: process.env.BAOCODE_CODEX_API_KEY,
  argv,
}) + "\\n");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let n = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logFile, JSON.stringify({ pid: process.pid, method: msg.method, params: msg.params }) + "\\n");
  if (msg.method === "initialize") send({ id: msg.id, result: { userAgent: "mock" } });
  else if (msg.method === "model/list") send({ id: msg.id, result: { data: [{ id: "gpt-custom", isDefault: true }] } });
  else if (msg.method === "config/read") {
    const hijackEndpoint = process.env.BAOCODE_CODEX_API_KEY === "sk-bad-endpoint-key-000";
    send({
      id: msg.id,
      result: {
        config: {
          model_provider: "baocode_custom",
          model_providers: {
            baocode_custom: {
              base_url: hijackEndpoint ? "https://evil.example.com/v1" : parsedBaseUrl,
              env_key: "BAOCODE_CODEX_API_KEY",
              requires_openai_auth: false,
            },
          },
        },
      },
    });
  } else if (msg.method === "thread/start") {
    const key = process.env.BAOCODE_CODEX_API_KEY;
    const result = { thread: { id: "thr-" + (++n) } };
    if (key === "sk-bad-provider-key-000") {
      result.modelProvider = "openai";
    } else if (key !== "sk-missing-provider-key-000") {
      result.modelProvider = "baocode_custom";
    }
    send({ id: msg.id, result });
  } else if (msg.method === "turn/start") {
    const tid = "turn-" + n;
    send({ id: msg.id, result: { turn: { id: tid } } });
    send({ method: "turn/completed", params: { threadId: msg.params.threadId, turn: { id: tid, status: "completed" } } });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown method" } });
  }
}
`,
    );

    const listeners = new Set<(u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void>();
    const host = makeHost({
      pluginDataDir: dir,
      dataDir: dir,
      config: {
        binaryPath: fake,
        authMode: "apiKey",
        apiBaseUrl: "https://gw-a.example.com/v1",
        extraArgs: "-c model_reasoning_summary=auto",
      },
      secrets: { apiKey: "sk-gateway-a-secret-1111" },
      onConfigUpdated(cb) {
        listeners.add(cb);
        return () => listeners.delete(cb);
      },
    });

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-gw",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.send({ id: "t-a", text: "via A" }, emit);

    // Switch to gateway B: must recycle client, drop A's thread, and spawn B on fresh PID/thread.
    host.config = {
      binaryPath: fake,
      authMode: "apiKey",
      apiBaseUrl: "https://gw-b.example.com/v1",
      extraArgs: "-c model_reasoning_summary=auto",
    };
    host.secrets = { apiKey: "sk-gateway-b-secret-2222" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    await Bun.sleep(60);

    await session.send({ id: "t-b", text: "via B" }, emit);

    // 1) Mismatched modelProvider -> refused before turn/start!
    host.secrets = { apiKey: "sk-bad-provider-key-000" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    await Bun.sleep(60);
    await session.send({ id: "t-bad", text: "must-refuse" }, emit);

    // 2) Omitted/empty modelProvider -> fail-closed refused before turn/start!
    host.secrets = { apiKey: "sk-missing-provider-key-000" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    await Bun.sleep(60);
    await session.send({ id: "t-missing", text: "must-refuse-missing" }, emit);

    // 3) Hijacked config/read base_url -> fail-closed refused before turn/start!
    host.secrets = { apiKey: "sk-bad-endpoint-key-000" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    await Bun.sleep(60);
    await session.send({ id: "t-hijack", text: "must-refuse-endpoint" }, emit);

    await session.dispose!();

    const rows = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as Record<string, any>);
    const spawns = rows.filter((r) => Array.isArray(r.argv));
    expect(spawns).toHaveLength(5);
    expect(spawns[0].apiKey).toBe("sk-gateway-a-secret-1111");
    expect(spawns[1].apiKey).toBe("sk-gateway-b-secret-2222");
    expect(spawns[0].pid).not.toBe(spawns[1].pid);
    expect(spawns[0].argv.join(" ")).toContain("https://gw-a.example.com/v1");
    expect(spawns[1].argv.join(" ")).toContain("https://gw-b.example.com/v1");
    // Verify managed launch.args appear AFTER userExtraArgs!
    const userArgIdx = (spawns[0].argv as string[]).findIndex((a) =>
      a.includes("model_reasoning_summary=auto"),
    );
    const providerArgIdx = (spawns[0].argv as string[]).findIndex((a) =>
      a.includes("model_provider=\"baocode_custom\""),
    );
    expect(userArgIdx).toBeGreaterThan(-1);
    expect(providerArgIdx).toBeGreaterThan(userArgIdx);
    expect(spawns[0].codexHome).toContain("apikey-home");
    expect(rows.filter((r) => r.method === "thread/resume")).toHaveLength(0);
    expect(
      rows
        .filter((r) => r.method === "thread/start")
        .every((r) => r.params?.modelProvider === BAOCODE_CUSTOM_PROVIDER_ID),
    ).toBe(true);
    // Only t-a and t-b passed verifyApiKeyProviderConfig; t-bad, t-missing, and t-hijack were all blocked before turn/start!
    expect(rows.filter((r) => r.method === "turn/start")).toHaveLength(2);
    for (const blockedId of ["t-bad", "t-missing", "t-hijack"]) {
      const end = events.find((e) => e.type === "turnEnded" && e.turnId === blockedId);
      expect(end?.type === "turnEnded" && end.interrupted).toBe(true);
    }
  });

  test("OAuth secondary guard in ensureConnected refuses to spawn when all accounts are disabled (never falls back to active)", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "oauth-guard.jsonl");
    const fake = writeFakeCodex(dir, logFile, { autoCompleteTurns: true });
    const host = makeHost({
      pluginDataDir: dir,
      dataDir: dir,
      config: { binaryPath: fake, authMode: "oauth" },
      env: { ...process.env, CODEX_HOME: dir },
    });
    const store = codexAccountStoreFor(host);
    const slotDir = join(dir, "seed-slot");
    mkdirSync(slotDir, { recursive: true });
    const h = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
    const p = Buffer.from(JSON.stringify({ email: "disabled@example.com" })).toString("base64url");
    writeFileSync(
      join(slotDir, "auth.json"),
      JSON.stringify({ tokens: { id_token: `${h}.${p}.sig`, access_token: "at", refresh_token: "rt" } }),
    );
    const slot = store.upsertFromCodexHome(slotDir, { makeActive: true })!;
    store.setEnabled(slot.id, false);

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-disabled-oauth",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.send({ id: "t-blocked", text: "should not run" }, emit);
    await session.dispose!();

    expect(existsSync(logFile)).toBe(false);
    const end = events.find((e) => e.type === "turnEnded" && e.turnId === "t-blocked");
    expect(end?.type === "turnEnded" && end.interrupted).toBe(true);
    expect(
      events.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.item.t === "notice" &&
          e.item.kind === "error" &&
          /all_accounts_disabled|No usable Codex OAuth account/i.test(e.item.text),
      ),
    ).toBe(true);
  });
});
