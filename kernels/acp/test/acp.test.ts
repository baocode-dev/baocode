import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

import { createSessionEmitter } from "@baocode/kernel-sdk";
import type {
  KernelEvent,
  KernelHostContext,
  KernelSessionContext,
  KernelStatePatch,
} from "@baocode/kernel-sdk";

import {
  AcpClient,
  createAcpKernel,
  formatAcpMcpServers,
  formatForeignBriefReminder,
} from "../src/index.ts";

const tempDirs: string[] = [];

function makeTempDir(prefix = "baocode-acp-test-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

function makeHostCtx(
  config: Record<string, unknown> = {},
): {
  ctx: KernelHostContext;
  edits: string[];
} {
  const edits: string[] = [];
  const ctx: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: tmpdir(),
    pluginDataDir: tmpdir(),
    locale: "en",
    config,
    secrets: {},
    proxyEnv: {},
    env: { ...(process.env as Record<string, string | undefined>) },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    log() {},
    async openUrl() {
      return true;
    },
    async beforeEdit(_id, p) {
      edits.push(`before:${p}`);
    },
    async afterEdit(_id, p) {
      edits.push(`after:${p}`);
    },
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
      return { chain: [] };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
  };
  return { ctx, edits };
}

function makeSessionCtx(
  overrides: Partial<KernelSessionContext> &
    Pick<KernelSessionContext, "instanceId" | "host" | "emit">,
): KernelSessionContext {
  return {
    settings: {},
    mcpServers: [],
    sdkServers: [],
    hostInfo: overrides.host.hostInfo,
    emitStream() {},
    beforeEdit: async () => {},
    afterEdit: async () => {},
    ...overrides,
  };
}

function writeFakeAcpAgent(dir: string): string {
  const scriptPath = join(dir, "fake-acp.ts");
  const script = `#!/usr/bin/env bun
if (process.argv.includes("--version")) {
  console.log("fake-acp 2.4.0");
  process.exit(0);
}

const state = {
  sessionId: "sess-1",
  mode: "agent",
  model: "m1",
  effort: "medium",
  activePromptId: null as number | string | null,
};

let nextReq = 0;
const pending = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();

function send(obj: unknown) {
  process.stdout.write(JSON.stringify(obj) + "\\n");
}

function request(method: string, params: unknown): Promise<any> {
  const id = ++nextReq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    send({ jsonrpc: "2.0", id, method, params });
  });
}

function update(u: Record<string, unknown>) {
  send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: state.sessionId, update: u } });
}

const decoder = new TextDecoder();
let buf = "";
process.stdin.on("data", (chunk: Uint8Array) => {
  buf += decoder.decode(chunk, { stream: true });
  let idx = buf.indexOf("\\n");
  while (idx !== -1) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    if (line) void onMessage(JSON.parse(line));
    idx = buf.indexOf("\\n");
  }
});
process.stdin.resume();

async function onMessage(msg: any) {
  if (!msg.method && typeof msg.id === "number") {
    const p = pending.get(msg.id);
    if (!p) return;
    pending.delete(msg.id);
    if (msg.error) p.reject(msg.error);
    else p.resolve(msg.result);
    return;
  }

  const { id, method, params = {} } = msg;
  try {
    if (method === "initialize") {
      send({
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion: 1,
          agentCapabilities: { loadSession: true, sessionCapabilities: { list: {} } },
        },
      });
      return;
    }
    if (method === "session/list") {
      send({
        jsonrpc: "2.0",
        id,
        result: {
          sessions: [
            { sessionId: "sess-old", title: "Old chat", cwd: params.cwd ?? "/work", updatedAt: "2026-01-01T00:00:00Z" },
          ],
        },
      });
      return;
    }
    if (method === "session/new") {
      send({
        jsonrpc: "2.0",
        id,
        result: {
          sessionId: state.sessionId,
          modes: {
            currentModeId: state.mode,
            availableModes: [
              { id: "agent", name: "Agent" },
              { id: "plan", name: "Plan" },
            ],
          },
          models: {
            currentModelId: state.model,
            availableModels: [
              { modelId: "m1", name: "Model 1" },
              { modelId: "m2", name: "Model 2" },
            ],
          },
          configOptions: [
            {
              id: "thought_level",
              category: "thought_level",
              currentValue: state.effort,
              options: [
                { value: "low", name: "Low" },
                { value: "medium", name: "Medium" },
                { value: "high", name: "High" },
              ],
            },
          ],
        },
      });
      return;
    }
    if (method === "session/load") {
      state.sessionId = params.sessionId;
      update({ sessionUpdate: "user_message_chunk", content: { type: "text", text: "prior q" } });
      update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: "prior a" } });
      send({ jsonrpc: "2.0", id, result: { sessionId: state.sessionId } });
      return;
    }
    if (method === "session/set_mode") {
      state.mode = params.modeId;
      update({ sessionUpdate: "current_mode_update", currentModeId: state.mode });
      send({ jsonrpc: "2.0", id, result: {} });
      return;
    }
    if (method === "session/set_model") {
      state.model = params.modelId;
      send({ jsonrpc: "2.0", id, result: {} });
      return;
    }
    if (method === "session/set_config_option") {
      state.effort = params.value;
      send({
        jsonrpc: "2.0",
        id,
        result: {
          configOptions: [{ id: "thought_level", category: "thought_level", currentValue: state.effort }],
        },
      });
      return;
    }
    if (method === "session/cancel") {
      if (state.activePromptId !== null) {
        const pid = state.activePromptId;
        state.activePromptId = null;
        send({ jsonrpc: "2.0", id: pid, result: { stopReason: "cancelled" } });
      }
      return;
    }
    if (method === "session/prompt") {
      const promptText = (params.prompt ?? []).map((b: any) => b.text ?? "[" + b.type + "]").join("|");
      if (promptText === "hang") {
        state.activePromptId = id;
        return;
      }

      update({ sessionUpdate: "available_commands_update", availableCommands: [{ name: "compact", description: "Compact" }] });
      update({ sessionUpdate: "session_info_update", title: "Auto Title" });
      update({ sessionUpdate: "agent_thought_chunk", content: { type: "text", text: "plan..." } });
      update({ sessionUpdate: "plan", entries: [{ content: "Read", status: "completed" }, { content: "Edit", status: "in_progress" }, { content: "Test", status: "pending" }] });

      // Test fs/read_text_file & path traversal rejection
      const readRes = await request("fs/read_text_file", { path: "note.txt", line: 1, limit: 1 });
      let blocked = false;
      try {
        await request("fs/read_text_file", { path: "../escape.txt" });
      } catch {
        blocked = true;
      }

      // Test permission request + fs/write_text_file
      const perm = await request("session/request_permission", {
        toolCall: { toolCallId: "tc-edit", title: "Edit note.txt", kind: "edit", rawInput: { path: "note.txt" } },
        options: [
          { optionId: "allow", name: "Allow", kind: "allow_once" },
          { optionId: "always", name: "Always", kind: "allow_always" },
          { optionId: "deny", name: "Deny", kind: "reject_once" },
        ],
      });
      await request("fs/write_text_file", { path: "out.txt", content: "written:" + readRes.content + ":blocked=" + blocked + ":perm=" + perm.outcome.optionId });

      // Test terminal/*
      const term = await request("terminal/create", { command: process.execPath, args: ["-e", "console.log('term-hi')"] });
      const exitStatus = await request("terminal/wait_for_exit", { terminalId: term.terminalId });
      const termOut = await request("terminal/output", { terminalId: term.terminalId });
      await request("terminal/release", { terminalId: term.terminalId });

      // Test tool_call + diff + execute
      update({
        sessionUpdate: "tool_call",
        toolCallId: "tc-edit",
        kind: "edit",
        title: "Edit note.txt",
        status: "completed",
        content: [{ type: "diff", path: "note.txt", oldText: "line1\\nline2", newText: "line1\\nline2-mod" }],
      });
      update({
        type: "tool_call",
        toolCallId: "tc-exec",
        kind: "execute",
        title: "Run echo",
        status: "completed",
        rawInput: { command: "echo hi" },
        rawOutput: { output: termOut.output.trim() + ":" + exitStatus.exitCode },
      });

      // Stream message chunks
      update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: "Hello " } });
      update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: promptText + " (" + state.mode + "/" + state.model + "/" + state.effort + ")" } });
      update({ sessionUpdate: "usage_update", size: 128000, used: 4200 });

      send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn", usage: { inputTokens: 100, outputTokens: 20 } } });
      return;
    }

    send({ jsonrpc: "2.0", id, error: { code: -32601, message: "Unknown " + method } });
  } catch (err) {
    send({ jsonrpc: "2.0", id, error: { code: -32603, message: String(err) } });
  }
}
`;
  writeFileSync(scriptPath, script);
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

describe("@baocode/kernel-acp", () => {
  test("checkHealth reports missing binary and detects version for fake executable", async () => {
    const dir = makeTempDir();
    const missingKernel = createAcpKernel({
      id: "missing",
      binary: "definitely-not-installed-xyz-98765",
      installCommand: "bun add -g fake",
      loginHint: "fake login",
    });
    const { ctx: emptyCtx } = makeHostCtx();
    const missing = await missingKernel.checkHealth!(emptyCtx);
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toBe("bun add -g fake");
    expect(missing.loginHint).toBe("fake login");

    const script = writeFakeAcpAgent(dir);
    const okKernel = createAcpKernel({
      id: "fake",
      binary: "fake-acp",
      resolveLaunch: () => ({ command: process.execPath, args: ["run", script] }),
      versionArgs: ["--version"],
    });
    // Use direct executable via script with bun shebang for version probe
    const directKernel = createAcpKernel({
      id: "fake-direct",
      binary: "fake-acp",
    });
    const { ctx: directCtx } = makeHostCtx({ binaryPath: script });
    // Ensure bun is in PATH for `#!/usr/bin/env bun`
    directCtx.env.PATH = `${join(process.execPath, "..")}:${directCtx.env.PATH ?? ""}`;
    const ready = await directKernel.checkHealth!(directCtx);
    expect(ready).toEqual({ status: "ready", version: "fake-acp 2.4.0" });
    expect(okKernel).toBeDefined();
  });

  test("full ACP lifecycle: init, catalog, select, prompt, streaming, diff, approval, fs, terminal, cancel, resume", async () => {
    const agentDir = makeTempDir("baocode-acp-agent-");
    const outerDir = makeTempDir("baocode-acp-outer-");
    const workDir = join(outerDir, "work");
    mkdirSync(workDir);
    writeFileSync(join(workDir, "note.txt"), "line1\nline2");
    writeFileSync(join(outerDir, "escape.txt"), "secret");
    const script = writeFakeAcpAgent(agentDir);

    const kernel = createAcpKernel({
      id: "fake",
      binary: "fake-acp",
      capabilities: ["model", "mode", "effort", "commands", "context", "images", "watchEdits", "catalog"],
      resolveLaunch: (_ctx, cwd) => ({
        command: process.execPath,
        args: ["run", script],
        cwd,
      }),
    });

    const { ctx: host, edits } = makeHostCtx();

    // Catalog projects & sessionsIn
    const projects = await kernel.catalog!.projects(host);
    expect(projects.length).toBe(1);
    expect(projects[0].sessions[0].id).toBe("sess-old");
    const inDir = await kernel.catalog!.sessionsIn!(workDir, host);
    expect(inDir[0].cwd).toBe(workDir);

    // Create & prepare session
    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    let sessionRef: ReturnType<typeof kernel.createSession> | null = null;
    const emit = createSessionEmitter(
      (event) => {
        events.push(event);
        if (event.type === "interactionRequested" && event.request.type === "approval") {
          const s = sessionRef as { answer?: (id: string, a: unknown) => void };
          s.answer?.(event.request.id, { type: "approval", decision: "allowAlways" });
        }
      },
      (patch) => states.push(patch),
    );

    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "inst-1",
        cwd: workDir,
        host,
        emit,
        beforeEdit: (p) => host.beforeEdit("inst-1", p),
        afterEdit: (p) => host.afterEdit("inst-1", p),
      }),
    );
    sessionRef = session;

    await session.prepare!(emit);
    expect(states.some((s) => s.sessionId === "sess-1")).toBe(true);
    expect(states.some((s) => s.model?.selected === "m1" && s.model.options?.length === 2)).toBe(true);
    expect(states.some((s) => s.effort?.selected === "medium")).toBe(true);

    // Select mode, model, effort
    await session.select!("mode", "plan");
    await session.select!("model", "m2");
    await session.select!("effort", "high");

    // Send prompt with note + image
    await session.send(
      {
        id: "turn-1",
        text: "go",
        notes: ["ctx-note"],
        images: [{ data: "AAAA", mediaType: "image/png" }],
      },
      emit,
    );

    // Duplicate turn id is ignored
    const countBefore = events.length;
    await session.send({ id: "turn-1", text: "go" }, emit);
    expect(events.length).toBe(countBefore);

    // Verify fs/write_text_file ran with beforeEdit/afterEdit and blocked traversal
    const written = readFileSync(join(workDir, "out.txt"), "utf-8");
    expect(written).toBe("written:line1:blocked=true:perm=always");
    expect(edits.length).toBe(2);
    expect(edits[0].startsWith("before:")).toBe(true);
    expect(edits[1].startsWith("after:")).toBe(true);

    // Verify streaming message deltas & offsets
    const msgDeltas = events.filter(
      (e): e is Extract<KernelEvent, { type: "textDelta" }> =>
        e.type === "textDelta" && e.id.includes(":msg:"),
    );
    expect(msgDeltas.map((d) => d.offset)).toEqual([0, 6]);
    expect(msgDeltas.map((d) => d.text).join("")).toBe(
      "Hello go|ctx-note|[image] (plan/m2/high)",
    );

    // Verify thought, plan, diff, fileEdited, terminal, commands, rename, usage, turnEnded
    expect(events.some((e) => e.type === "itemCompleted" && e.id.includes(":thought:"))).toBe(true);
    const planEvt = events.find(
      (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
        e.type === "itemUpserted" && e.item.t === "plan",
    );
    expect(planEvt?.item.t === "plan" && planEvt.item.text).toBe(
      "- [x] Read\n- [-] Edit\n- [ ] Test",
    );
    const diffEvt = events.find(
      (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
        e.type === "itemUpserted" && e.item.t === "diff",
    );
    expect(diffEvt?.item.t === "diff" && diffEvt.item.added).toBe(1);
    expect(diffEvt?.item.t === "diff" && diffEvt.item.removed).toBe(1);
    expect(events.some((e) => e.type === "fileEdited")).toBe(true);
    const termEvt = events.find(
      (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
        e.type === "itemUpserted" && e.item.t === "terminal",
    );
    expect(termEvt?.item.t === "terminal" && termEvt.item.output).toBe("term-hi:0");
    expect(events.some((e) => e.type === "sessionRenamed" && e.title === "Auto Title" && e.automatic)).toBe(true);
    expect(events.some((e) => e.type === "usage" && e.usage.used === 4200 && e.usage.window === 128000)).toBe(true);
    expect(states.some((s) => s.commands?.[0]?.name === "compact")).toBe(true);

    const endEvt = events.find(
      (e): e is Extract<KernelEvent, { type: "turnEnded" }> =>
        e.type === "turnEnded" && e.turnId === "turn-1",
    );
    expect(endEvt?.interrupted).toBe(false);
    expect(endEvt?.usage).toEqual({ inputTokens: 100, outputTokens: 20 });

    // Cancel an in-flight prompt
    const hangPromise = session.send({ id: "turn-2", text: "hang" }, emit);
    await new Promise((r) => setTimeout(r, 80));
    await session.cancel!();
    await hangPromise;
    const cancelEnd = events.find(
      (e): e is Extract<KernelEvent, { type: "turnEnded" }> =>
        e.type === "turnEnded" && e.turnId === "turn-2",
    );
    expect(cancelEnd?.interrupted).toBe(true);

    await session.dispose!();

    // Resume via session/load
    const resumeEvents: KernelEvent[] = [];
    const resumeStates: KernelStatePatch[] = [];
    const resumeEmit = createSessionEmitter(
      (e) => resumeEvents.push(e),
      (s) => resumeStates.push(s),
    );
    const resumed = await kernel.createSession(
      makeSessionCtx({
        instanceId: "inst-2",
        cwd: workDir,
        resume: { id: "sess-old", title: "Old chat", updatedAt: 0, cwd: workDir },
        host,
        emit: resumeEmit,
      }),
    );
    await resumed.prepare!(resumeEmit);
    expect(
      resumeEvents.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.item.t === "user" &&
          e.item.text === "prior q",
      ),
    ).toBe(true);
    expect(
      resumeEvents.some(
        (e) => e.type === "textDelta" && e.text === "prior a",
      ),
    ).toBe(true);
    await resumed.dispose!();
  });

  test("rejects live/dangling/loop symlink escapes and malformed or external file:// URLs", async () => {
    const outerDir = makeTempDir("baocode-acp-sec-");
    const workDir = join(outerDir, "work");
    const outsideDir = join(outerDir, "outside");
    mkdirSync(workDir);
    mkdirSync(outsideDir);
    writeFileSync(join(outsideDir, "secret.txt"), "top-secret");
    writeFileSync(join(workDir, "ok.txt"), "safe");

    symlinkSync(join(outsideDir, "secret.txt"), join(workDir, "live-escape"));
    symlinkSync(join(outsideDir, "pwned.txt"), join(workDir, "dangling-escape"));
    symlinkSync(join(workDir, "loop"), join(workDir, "loop"));

    const agentScript = join(outerDir, "sec-agent.ts");
    const insideUrl = pathToFileURL(join(workDir, "ok.txt")).href;
    const outsideUrl = pathToFileURL(join(outsideDir, "secret.txt")).href;
    writeFileSync(
      agentScript,
      `
      let nextReq = 0;
      const pending = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const req = (method: string, params: unknown) =>
        new Promise((resolve, reject) => {
          const id = ++nextReq;
          pending.set(id, { resolve, reject });
          send({ jsonrpc: "2.0", id, method, params });
        });
      const probe = async (method: string, params: unknown) => {
        try { return { ok: true, res: await req(method, params) }; }
        catch (err: any) { return { ok: false, code: err?.code }; }
      };
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          if (!msg.method && typeof msg.id === "number") {
            const p = pending.get(msg.id);
            pending.delete(msg.id);
            msg.error ? p?.reject(msg.error) : p?.resolve(msg.result);
            continue;
          }
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } });
          } else if (msg.method === "session/new") {
            send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s" } });
          } else if (msg.method === "session/prompt") {
            void (async () => {
              const results = {
                liveRead: await probe("fs/read_text_file", { path: "live-escape" }),
                liveWrite: await probe("fs/write_text_file", { path: "live-escape", content: "x" }),
                danglingWrite: await probe("fs/write_text_file", { path: "dangling-escape", content: "x" }),
                danglingNested: await probe("fs/write_text_file", { path: "dangling-escape/sub", content: "x" }),
                loopRead: await probe("fs/read_text_file", { path: "loop" }),
                badUrl: await probe("fs/read_text_file", { path: "file://not a valid url" }),
                outsideUrl: await probe("fs/read_text_file", { path: ${JSON.stringify(outsideUrl)} }),
                insideUrl: await probe("fs/read_text_file", { path: ${JSON.stringify(insideUrl)} }),
              };
              send({
                jsonrpc: "2.0",
                method: "session/update",
                params: { sessionId: "s", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: JSON.stringify(results) } } },
              });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
            })();
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const kernel = createAcpKernel({
      id: "sec",
      binary: "sec",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "sec-1",
        cwd: workDir,
        host,
        emit,
      }),
    );
    await session.send({ id: "t1", text: "check" }, emit);
    await session.dispose!();

    const text = events
      .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
      .map((e) => e.text)
      .join("");
    const results = JSON.parse(text) as Record<string, { ok: boolean; res?: { content: string } }>;
    expect(results.liveRead.ok).toBe(false);
    expect(results.liveWrite.ok).toBe(false);
    expect(results.danglingWrite.ok).toBe(false);
    expect(results.danglingNested.ok).toBe(false);
    expect(results.loopRead.ok).toBe(false);
    expect(results.badUrl.ok).toBe(false);
    expect(results.outsideUrl.ok).toBe(false);
    expect(results.insideUrl).toEqual({ ok: true, res: { content: "safe" } });
    expect(existsSync(join(outsideDir, "pwned.txt"))).toBe(false);
    expect(readFileSync(join(outsideDir, "secret.txt"), "utf-8")).toBe("top-secret");
  });

  test("handles tool_call_update statuses/rawInput, auth retry on session/load, pre-start select, endFallback, and start races", async () => {
    const dir = makeTempDir("baocode-acp-edge-");
    const logFile = join(dir, "calls.log");
    const agentScript = join(dir, "edge-agent.ts");
    writeFileSync(
      agentScript,
      `
      import { appendFileSync } from "node:fs";
      let authed = false;
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const upd = (u: Record<string, unknown>) =>
        send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "resume-99", update: u } });
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          appendFileSync(${JSON.stringify(logFile)}, msg.method + ":" + JSON.stringify(msg.params ?? {}) + "\\n");
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, authMethods: [{ id: "auto", name: "Auto" }], agentCapabilities: { loadSession: true } } });
          } else if (msg.method === "authenticate") {
            authed = true;
            send({ jsonrpc: "2.0", id: msg.id, result: {} });
          } else if (msg.method === "session/load") {
            if (!authed) {
              send({ jsonrpc: "2.0", id: msg.id, error: { code: -32000, message: "auth required" } });
            } else {
              // Intentionally omit currentModelId/currentModeId
              send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: msg.params.sessionId } });
            }
          } else if (msg.method === "session/set_model" || msg.method === "session/set_mode" || msg.method === "session/set_config_option") {
            send({ jsonrpc: "2.0", id: msg.id, result: {} });
          } else if (msg.method === "session/prompt") {
            upd({ sessionUpdate: "tool_call", toolCallId: "tc1", kind: "execute", status: "in_progress", rawInput: { command: "echo keep" } });
            // Empty object and array must not overwrite command
            upd({ sessionUpdate: "tool_call_update", toolCallId: "tc1", status: "in_progress", rawInput: {} });
            upd({ sessionUpdate: "tool_call_update", toolCallId: "tc1", status: "completed", rawInput: ["bad"] });

            // Diffs in non-completed statuses must NOT emit fileEdited until completed
            upd({ sessionUpdate: "tool_call", toolCallId: "tc2", kind: "edit", status: "pending", content: [{ type: "diff", path: "a.ts", oldText: "a", newText: "b" }] });
            upd({ sessionUpdate: "tool_call_update", toolCallId: "tc2", status: "in_progress", content: [{ type: "diff", path: "a.ts", oldText: "a", newText: "b" }] });
            upd({ sessionUpdate: "tool_call_update", toolCallId: "tc2", status: "completed", content: [{ type: "diff", path: "a.ts", oldText: "a", newText: "c" }] });

            // Failed edit must NOT emit fileEdited
            upd({ sessionUpdate: "tool_call", toolCallId: "tc3", kind: "edit", status: "failed", content: [{ type: "diff", path: "fail.ts", oldText: "x", newText: "y" }] });
            send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const kernel = createAcpKernel({
      id: "edge",
      binary: "edge",
      defaultModels: [{ id: "m1", label: "M1" }, { id: "m2", label: "M2" }],
      defaultModes: [{ id: "agent", label: "Agent" }, { id: "plan", label: "Plan" }],
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "edge-1",
        cwd: dir,
        resume: { id: "resume-99", title: "Prev", updatedAt: 0, cwd: dir },
        settings: { context: "200k", endFallback: "" },
        host,
        emit,
      }),
    );

    // Optimistic pre-start selects must still propagate to server when session/load omits currentModelId/currentModeId
    await session.select!("model", "m2");
    await session.select!("mode", "plan");
    await session.select!("endFallback", "");
    await session.send({ id: "t1", text: "go" }, emit);
    await session.select!("endFallback", "");
    await session.dispose!();

    const calls = readFileSync(logFile, "utf-8").trim().split("\n");
    expect(calls.filter((l) => l.startsWith("session/load:")).length).toBe(2);
    expect(calls.some((l) => l.startsWith("session/new:"))).toBe(false);
    expect(calls.some((l) => l.includes("session/set_model:") && l.includes('"modelId":"m2"'))).toBe(true);
    expect(calls.some((l) => l.includes("session/set_mode:") && l.includes('"modeId":"plan"'))).toBe(true);
    expect(calls.some((l) => l.includes("contextSize"))).toBe(true);
    expect(calls.some((l) => l.includes("endFallback"))).toBe(false);

    const lastTerm = [...events]
      .reverse()
      .find((e): e is Extract<KernelEvent, { type: "itemUpserted" }> => e.type === "itemUpserted" && e.id === "tc1");
    expect(lastTerm?.item.t === "terminal" && lastTerm.item.command).toBe("echo keep");

    const fileEdits = events.filter((e): e is Extract<KernelEvent, { type: "fileEdited" }> => e.type === "fileEdited");
    expect(fileEdits.length).toBe(1);
    expect(fileEdits[0].change.path).toBe("a.ts");

    // Race 1: dispose during resolveLaunch must not spawn
    let resolveGate!: () => void;
    let spawnCount = 0;
    const raceKernel = createAcpKernel({
      id: "race",
      binary: "race",
      async resolveLaunch(_ctx, cwd) {
        await new Promise<void>((r) => { resolveGate = r; });
        spawnCount++;
        return { command: process.execPath, args: ["run", agentScript], cwd };
      },
    });
    const raceEmit = createSessionEmitter(() => {}, () => {});
    const sDispose = await raceKernel.createSession(
      makeSessionCtx({
        instanceId: "r1",
        cwd: dir,
        host,
        emit: raceEmit,
      }),
    );
    const logLenBeforeRace = readFileSync(logFile, "utf-8").length;
    const prep = sDispose.prepare!(raceEmit);
    const disp = sDispose.dispose!();
    resolveGate();
    await expect(prep).rejects.toThrow();
    await disp;
    await new Promise((r) => setTimeout(r, 30));
    expect(readFileSync(logFile, "utf-8").length).toBe(logLenBeforeRace);

    // Race 2: cancel during ensureStarted must not call session/prompt
    let gate2!: () => void;
    const cancelLog = join(dir, "cancel.log");
    const cancelAgent = join(dir, "cancel-agent.ts");
    writeFileSync(
      cancelAgent,
      `
      import { appendFileSync } from "node:fs";
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          appendFileSync(${JSON.stringify(cancelLog)}, msg.method + "\\n");
          if (msg.method === "initialize") send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } });
          if (msg.method === "session/new") send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s" } });
          if (msg.method === "session/prompt") send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
        }
      });
      process.stdin.resume();
      `,
    );
    const cancelKernel = createAcpKernel({
      id: "cancel-race",
      binary: "cancel-race",
      async resolveLaunch(_ctx, cwd) {
        await new Promise<void>((r) => { gate2 = r; });
        return { command: process.execPath, args: ["run", cancelAgent], cwd };
      },
    });
    const cancelEvents: KernelEvent[] = [];
    const cancelEmit = createSessionEmitter((e) => cancelEvents.push(e), () => {});
    const sCancel = await cancelKernel.createSession(
      makeSessionCtx({
        instanceId: "r2",
        cwd: dir,
        host,
        emit: cancelEmit,
      }),
    );
    const sendPromise = sCancel.send({ id: "t-cancel", text: "hi" }, cancelEmit);
    await sCancel.cancel!();
    gate2();
    await sendPromise;
    await sCancel.dispose!();
    const ended = cancelEvents.find((e): e is Extract<KernelEvent, { type: "turnEnded" }> => e.type === "turnEnded");
    expect(ended?.interrupted).toBe(true);
    expect(readFileSync(cancelLog, "utf-8")).not.toContain("session/prompt");
    expect(spawnCount).toBe(1);
  });

  test("formatAcpMcpServers and formatForeignBriefReminder produce expected output", () => {
    expect(formatAcpMcpServers([])).toEqual([]);
    expect(
      formatAcpMcpServers([
        {
          name: "baocode",
          type: "http",
          url: "http://127.0.0.1:4321/mcp",
          headers: { Authorization: "Bearer secret", "X-Test": "1" },
        },
        { name: "plain", type: "http", url: "http://127.0.0.1:4322/mcp" },
      ]),
    ).toEqual([
      {
        type: "http",
        name: "baocode",
        url: "http://127.0.0.1:4321/mcp",
        headers: [
          { name: "Authorization", value: "Bearer secret" },
          { name: "X-Test", value: "1" },
        ],
      },
      {
        type: "http",
        name: "plain",
        url: "http://127.0.0.1:4322/mcp",
        headers: [],
      },
    ]);

    expect(formatForeignBriefReminder({ files: [], skills: [] })).toBeNull();

    const reminder = formatForeignBriefReminder({
      appendedSystemPrompt: "Extra guidance",
      instructions: "Always run tests",
      files: [
        { path: "CLAUDE.md", type: "project", text: "Use strict TS" },
        { path: "DUP.md", type: "project", text: "Always run tests" },
      ],
      skills: [
        { name: "deploy", description: "Deploy app", text: "", path: "/skills/deploy/SKILL.md" },
        { name: "lint", text: "- lint: Run linter (/skills/lint/SKILL.md)" },
      ],
    });
    expect(reminder).not.toBeNull();
    expect(reminder!.startsWith("<system-reminder>\n")).toBe(true);
    expect(reminder!.endsWith("\n</system-reminder>")).toBe(true);
    expect(reminder).toContain("Extra guidance");
    expect(reminder).toContain("Always run tests");
    expect(reminder).toContain("## CLAUDE.md (project)");
    expect(reminder).toContain("Use strict TS");
    expect(reminder).not.toContain("## DUP.md");
    expect(reminder).toContain("- deploy: Deploy app (/skills/deploy/SKILL.md)");
    expect(reminder).toContain("- lint: Run linter (/skills/lint/SKILL.md)");

    // Avoid duplicating appendedSystemPrompt / instructions already embedded in systemPrompt
    const deduped = formatForeignBriefReminder({
      systemPrompt: "Base appended prompt\n\nCustom workspace rules",
      appendedSystemPrompt: "Base appended prompt",
      instructions: "Custom workspace rules",
      ownPrompt: false,
      files: [{ path: "CLAUDE.md", type: "project", text: "Custom workspace rules" }],
      skills: [],
    })!;
    expect(deduped.split("Base appended prompt").length - 1).toBe(1);
    expect(deduped.split("Custom workspace rules").length - 1).toBe(1);

    const ownPromptDeduped = formatForeignBriefReminder({
      systemPrompt: "Sole bot prompt",
      instructions: "Sole bot prompt",
      ownPrompt: true,
      files: [],
      skills: [],
    })!;
    expect(ownPromptDeduped.split("Sole bot prompt").length - 1).toBe(1);

    // Distinct systemPrompt, appendedSystemPrompt, and instructions are all retained
    const distinct = formatForeignBriefReminder({
      systemPrompt: "Sys",
      appendedSystemPrompt: "App",
      instructions: "Inst",
      files: [],
      skills: [],
    })!;
    expect(distinct).toContain("Sys");
    expect(distinct).toContain("App");
    expect(distinct).toContain("Inst");
  });

  test("forwards mcpServers, retries with [] on unsupported MCP error, remembers per client, and injects ForeignBrief once", async () => {
    const dir = makeTempDir("baocode-acp-v2-");
    const logFile = join(dir, "v2.log");
    const agentScript = join(dir, "v2-agent.ts");
    writeFileSync(
      agentScript,
      `
      import { appendFileSync } from "node:fs";
      const rejectMcp = process.env.REJECT_MCP === "1";
      const rejectLoad = process.env.REJECT_LOAD === "1";
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ method: msg.method, params: msg.params }) + "\\n");
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
          } else if (msg.method === "session/load") {
            if (rejectMcp && Array.isArray(msg.params?.mcpServers) && msg.params.mcpServers.length > 0) {
              send({ jsonrpc: "2.0", id: msg.id, error: { code: -32602, message: "Invalid params: mcpServers unsupported" } });
            } else if (rejectLoad) {
              send({ jsonrpc: "2.0", id: msg.id, error: { code: -32004, message: "Session not found" } });
            } else {
              send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: msg.params.sessionId } });
            }
          } else if (msg.method === "session/new") {
            if (rejectMcp && Array.isArray(msg.params?.mcpServers) && msg.params.mcpServers.length > 0) {
              send({ jsonrpc: "2.0", id: msg.id, error: { code: -32602, message: "Invalid params: mcpServers unsupported" } });
            } else {
              send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "new-1" } });
            }
          } else if (msg.method === "session/prompt") {
            send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const mcpServers = [
      {
        name: "app",
        type: "http" as const,
        url: "http://127.0.0.1:7777/mcp",
        headers: { Authorization: "Bearer abc" },
      },
    ];
    const brief = {
      files: [{ path: "CLAUDE.md", type: "project", text: "Rule A" }],
      skills: [{ name: "s1", text: "- s1: desc", path: "/s1/SKILL.md" }],
    };

    const readCalls = () =>
      readFileSync(logFile, "utf-8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { method: string; params: Record<string, unknown> });

    // 1. Happy path: forwards mcpServers + injects brief on first prompt only + keeps slash command first
    const { ctx: host } = makeHostCtx();
    const kernel = createAcpKernel({
      id: "v2",
      binary: "v2",
      protocolMode: "events",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const emit = createSessionEmitter(() => {}, () => {});
    const s1 = await kernel.createSession(
      makeSessionCtx({ instanceId: "i1", cwd: dir, host, emit, mcpServers, brief }),
    );
    await s1.send({ id: "t1", text: "hello" }, emit);
    await s1.send({ id: "t2", text: "second" }, emit);
    await s1.dispose!();

    const calls1 = readCalls();
    const newCall = calls1.find((c) => c.method === "session/new")!;
    expect(newCall.params.mcpServers).toEqual([
      {
        type: "http",
        name: "app",
        url: "http://127.0.0.1:7777/mcp",
        headers: [{ name: "Authorization", value: "Bearer abc" }],
      },
    ]);
    const prompts1 = calls1.filter((c) => c.method === "session/prompt");
    expect(prompts1.length).toBe(2);
    const p1Blocks = prompts1[0].params.prompt as Array<{ type: string; text: string }>;
    expect(p1Blocks[0].text).toContain("<system-reminder>");
    expect(p1Blocks[0].text).toContain("Rule A");
    expect(p1Blocks[1].text).toBe("hello");
    const p2Blocks = prompts1[1].params.prompt as Array<{ type: string; text: string }>;
    expect(p2Blocks).toEqual([{ type: "text", text: "second" }]);

    // 2. Fallback when agent rejects mcpServers, remembered across session/load -> session/new on same client
    writeFileSync(logFile, "");
    const fallbackKernel = createAcpKernel({
      id: "v2-fb",
      binary: "v2-fb",
      env: () => ({ REJECT_MCP: "1", REJECT_LOAD: "1" }),
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const s2 = await fallbackKernel.createSession(
      makeSessionCtx({
        instanceId: "i2",
        cwd: dir,
        host,
        emit,
        mcpServers,
        brief,
        resume: { id: "missing", title: "x", updatedAt: 0, cwd: dir },
      }),
    );
    await s2.send({ id: "t1", text: "/plan build" }, emit);
    await s2.dispose!();

    const calls2 = readCalls();
    const loadCalls = calls2.filter((c) => c.method === "session/load");
    expect(loadCalls.length).toBe(2);
    expect((loadCalls[0].params.mcpServers as unknown[]).length).toBe(1);
    expect(loadCalls[1].params.mcpServers).toEqual([]);
    const newCalls2 = calls2.filter((c) => c.method === "session/new");
    expect(newCalls2.length).toBe(1);
    expect(newCalls2[0].params.mcpServers).toEqual([]);
    // Slash command stays first when brief is injected
    const slashPrompt = calls2.find((c) => c.method === "session/prompt")!.params
      .prompt as Array<{ text: string }>;
    expect(slashPrompt[0].text).toBe("/plan build");
    expect(slashPrompt[1].text).toContain("<system-reminder>");

    // 3. Resumed session skips brief injection; skipMcpServers & skipBriefInjection opt out
    writeFileSync(logFile, "");
    const s3 = await kernel.createSession(
      makeSessionCtx({
        instanceId: "i3",
        cwd: dir,
        host,
        emit,
        mcpServers,
        brief,
        resume: { id: "existing-9", title: "x", updatedAt: 0, cwd: dir },
      }),
    );
    await s3.send({ id: "t1", text: "resume-msg" }, emit);
    await s3.dispose!();
    const calls3 = readCalls();
    expect(calls3.find((c) => c.method === "session/prompt")!.params.prompt).toEqual([
      { type: "text", text: "resume-msg" },
    ]);

    writeFileSync(logFile, "");
    const skipKernel = createAcpKernel({
      id: "v2-skip",
      binary: "v2-skip",
      skipBriefInjection: true,
      skipMcpServers: true,
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const s4 = await skipKernel.createSession(
      makeSessionCtx({ instanceId: "i4", cwd: dir, host, emit, mcpServers, brief }),
    );
    await s4.send({ id: "t1", text: "bare" }, emit);
    await s4.dispose!();
    const calls4 = readCalls();
    expect(calls4.find((c) => c.method === "session/new")!.params.mcpServers).toEqual([]);
    expect(calls4.find((c) => c.method === "session/prompt")!.params.prompt).toEqual([
      { type: "text", text: "bare" },
    ]);
  });

  test("AcpClient exposes onRawNotification, isClosed, stderrTail, and exited", async () => {
    const dir = makeTempDir("baocode-acp-client-");
    const script = join(dir, "raw.ts");
    writeFileSync(
      script,
      `
      console.error("err-1");
      console.error("err-2");
      console.error("err-3");
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", method: "custom/ping", params: { n: 1 } }) + "\\n");
      process.stdin.on("data", (chunk: Uint8Array) => {
        const line = new TextDecoder().decode(chunk).trim();
        if (!line) return;
        const msg = JSON.parse(line);
        if (msg.method === "echo") {
          process.stdout.write(JSON.stringify({ jsonrpc: "2.0", method: "custom/ping", params: { n: 2 } }) + "\\n");
          process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { ok: true } }) + "\\n");
        }
      });
      process.stdin.resume();
      `,
    );

    const optSeen: number[] = [];
    const subSeen: number[] = [];
    const client = new AcpClient({
      command: process.execPath,
      args: ["run", script],
      onRawNotification(method, params) {
        if (method === "custom/ping") optSeen.push(Number(params.n));
      },
    });
    expect(client.isClosed).toBe(false);
    const unsub = client.onRawNotification((method, params) => {
      if (method === "custom/ping") subSeen.push(Number(params.n));
    });

    await new Promise((r) => setTimeout(r, 60));
    unsub();
    expect(await client.request("echo")).toEqual({ ok: true });
    expect(optSeen).toEqual([1, 2]);
    expect(subSeen).toEqual([1]);
    expect(client.stderrTail(2)).toBe("err-2\nerr-3");
    expect(client.stderrTail(0)).toBe("");

    await client.close();
    expect(client.isClosed).toBe(true);
    expect(typeof (await client.exited)).toBe("number");
  });

  test("bridges sdkServers via loopback HTTP, reuses across load->new, emits mcpServers status/refresh, and closes on release/dispose", async () => {
    const dir = makeTempDir("baocode-acp-sdkmcp-");
    const logFile = join(dir, "sdkmcp.log");
    const agentScript = join(dir, "sdkmcp-agent.ts");
    writeFileSync(
      agentScript,
      `
      import { appendFileSync } from "node:fs";
      let sessionMcp: any[] = [];
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ method: msg.method, mcpServers: msg.params?.mcpServers }) + "\\n");
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
          } else if (msg.method === "session/load") {
            send({ jsonrpc: "2.0", id: msg.id, error: { code: -32004, message: "not found" } });
          } else if (msg.method === "session/new") {
            sessionMcp = msg.params?.mcpServers ?? [];
            send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s-mcp" } });
          } else if (msg.method === "session/prompt") {
            void (async () => {
              const bao = sessionMcp.find((s) => s.name === "baocode");
              const auth = bao?.headers?.find((h: any) => h.name === "Authorization")?.value ?? "";
              const r = await fetch(bao.url, {
                method: "POST",
                headers: { Authorization: auth, "content-type": "application/json" },
                body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
              });
              const body = await r.json();
              send({
                jsonrpc: "2.0",
                method: "session/update",
                params: { sessionId: "s-mcp", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: JSON.stringify(body) } } },
              });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
            })();
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const mcpCalls: Array<{ server: string; instanceId?: string }> = [];
    const { ctx: host } = makeHostCtx();
    host.mcpCall = async (server, message, instanceId) => {
      mcpCalls.push({ server, instanceId });
      return { jsonrpc: "2.0", id: message.id, result: { tools: ["ping"] } };
    };

    const kernel = createAcpKernel({
      id: "sdkmcp",
      binary: "sdkmcp",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "inst-remote-1",
        cwd: dir,
        resume: { id: "missing-id", title: "old", updatedAt: 0, cwd: dir },
        host,
        emit,
        mcpServers: [{ name: "remote-http", type: "http", url: "http://127.0.0.1:18888/mcp" }],
        sdkServers: ["baocode"],
      }),
    );

    // Pre-start refresh reports pending without spawning
    const preRefresh = await session.mcp!({ action: "refresh" }) as { servers: Array<{ name: string; status: string }> };
    expect(preRefresh.servers.map((s) => `${s.name}:${s.status}`)).toEqual([
      "remote-http:pending",
      "baocode:pending",
    ]);

    await session.send({ id: "t1", text: "hi" }, emit);
    expect(mcpCalls).toEqual([{ server: "baocode", instanceId: "inst-remote-1" }]);
    const reply = events
      .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
      .map((e) => e.text)
      .join("");
    expect(JSON.parse(reply)).toEqual({ jsonrpc: "2.0", id: 1, result: { tools: ["ping"] } });

    const calls = readFileSync(logFile, "utf-8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l) as { method: string; mcpServers?: Array<{ name: string; url: string; headers: Array<{ name: string; value: string }> }> });
    const loadBao = calls.find((c) => c.method === "session/load")!.mcpServers!.find((s) => s.name === "baocode")!;
    const newBao = calls.find((c) => c.method === "session/new")!.mcpServers!.find((s) => s.name === "baocode")!;
    expect(loadBao.url).toBe(newBao.url);

    // State patch and post-start refresh report connected
    const connectedPatch = [...states].reverse().find((s) => s.mcpServers)?.mcpServers ?? [];
    expect(connectedPatch.map((s) => `${s.name}:${s.status}`)).toEqual([
      "remote-http:connected",
      "baocode:connected",
    ]);

    // release() closes the local loopback endpoint
    await session.release!();
    await expect(fetch(newBao.url, { method: "POST", body: "{}" })).rejects.toThrow();

    await session.dispose!();
  });

  test("fs/read_text_file allows canonicalized brief/handoff roots while keeping writes, terminals, and symlink escapes blocked", async () => {
    const outer = makeTempDir("baocode-acp-readroots-");
    const workDir = join(outer, "work");
    const claudeDir = join(outer, "claude-home");
    const skillDir = join(outer, "skills-ext", "my-skill");
    const skillsRoot = join(outer, "staged-skills");
    const readableDir = join(outer, "extra-readable");
    const extraDir = join(outer, "extra-dir");
    const memoryDir = join(outer, "memory");
    const handoffDir = join(outer, "handoff");
    const secretDir = join(outer, "secret");
    for (const d of [workDir, claudeDir, skillDir, skillsRoot, readableDir, extraDir, memoryDir, handoffDir, secretDir]) {
      mkdirSync(d, { recursive: true });
    }
    const briefFile = join(claudeDir, "CLAUDE.md");
    const siblingSecret = join(claudeDir, "credentials.json");
    const skillFile = join(skillDir, "SKILL.md");
    const skillSibling = join(skillDir, "helper.sh");
    const stagedSkill = join(skillsRoot, "deploy", "SKILL.md");
    mkdirSync(join(skillsRoot, "deploy"), { recursive: true });
    const readableFile = join(readableDir, "ref.txt");
    const dirFile = join(extraDir, "info.txt");
    const memFile = join(memoryDir, "MEMORY.md");
    const handoffFile = join(handoffDir, "transcript.md");
    const secretFile = join(secretDir, "top.txt");
    writeFileSync(briefFile, "claude-rule");
    writeFileSync(siblingSecret, "cred-secret");
    writeFileSync(skillFile, "skill-body");
    writeFileSync(skillSibling, "helper-body");
    writeFileSync(stagedSkill, "staged-body");
    writeFileSync(readableFile, "readable-body");
    writeFileSync(dirFile, "dir-body");
    writeFileSync(memFile, "mem-body");
    writeFileSync(handoffFile, "handoff-body");
    writeFileSync(secretFile, "nope");
    // Symlink escape inside allowed skill directory must fail closed.
    const skillEscape = join(skillDir, "escape.txt");
    symlinkSync(secretFile, skillEscape);

    const agentScript = join(outer, "rr-agent.ts");
    writeFileSync(
      agentScript,
      `
      let nextReq = 0;
      const pending = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const req = (method: string, params: unknown) =>
        new Promise((resolve, reject) => {
          const id = ++nextReq;
          pending.set(id, { resolve, reject });
          send({ jsonrpc: "2.0", id, method, params });
        });
      const probe = async (method: string, params: unknown) => {
        try { return { ok: true, res: await req(method, params) }; }
        catch (err: any) { return { ok: false, code: err?.code }; }
      };
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          if (!msg.method && typeof msg.id === "number") {
            const p = pending.get(msg.id);
            pending.delete(msg.id);
            msg.error ? p?.reject(msg.error) : p?.resolve(msg.result);
            continue;
          }
          if (msg.method === "initialize") send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } });
          else if (msg.method === "session/new") send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s" } });
          else if (msg.method === "session/prompt") {
            void (async () => {
              const results = {
                briefFile: await probe("fs/read_text_file", { path: ${JSON.stringify(briefFile)} }),
                siblingSecret: await probe("fs/read_text_file", { path: ${JSON.stringify(siblingSecret)} }),
                skillFile: await probe("fs/read_text_file", { path: ${JSON.stringify(skillFile)} }),
                skillSibling: await probe("fs/read_text_file", { path: ${JSON.stringify(skillSibling)} }),
                stagedSkill: await probe("fs/read_text_file", { path: ${JSON.stringify(stagedSkill)} }),
                readableFile: await probe("fs/read_text_file", { path: ${JSON.stringify(readableFile)} }),
                dirFile: await probe("fs/read_text_file", { path: ${JSON.stringify(dirFile)} }),
                memFile: await probe("fs/read_text_file", { path: ${JSON.stringify(memFile)} }),
                handoffFile: await probe("fs/read_text_file", { path: ${JSON.stringify(handoffFile)} }),
                skillEscape: await probe("fs/read_text_file", { path: ${JSON.stringify(skillEscape)} }),
                secretFile: await probe("fs/read_text_file", { path: ${JSON.stringify(secretFile)} }),
                writeSkill: await probe("fs/write_text_file", { path: ${JSON.stringify(skillFile)}, content: "pwn" }),
                writeBrief: await probe("fs/write_text_file", { path: ${JSON.stringify(briefFile)}, content: "pwn" }),
                termSkill: await probe("terminal/create", { command: "true", cwd: ${JSON.stringify(skillDir)} }),
              };
              send({
                jsonrpc: "2.0",
                method: "session/update",
                params: { sessionId: "s", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: JSON.stringify(results) } } },
              });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
            })();
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const kernel = createAcpKernel({
      id: "rr",
      binary: "rr",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "rr-1",
        cwd: workDir,
        host,
        emit,
        handoffDir,
        brief: {
          files: [{ path: briefFile, type: "user", text: "claude-rule" }],
          skills: [{ name: "my-skill", text: "- my-skill", path: skillFile }],
          skillsDirectory: skillsRoot,
          readable: [readableDir],
          directories: [extraDir],
          autoMemoryDir: memoryDir,
        },
      }),
    );
    await session.send({ id: "t1", text: "probe" }, emit);
    await session.dispose!();

    const text = events
      .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
      .map((e) => e.text)
      .join("");
    const res = JSON.parse(text) as Record<string, { ok: boolean; res?: { content: string } }>;
    expect(res.briefFile).toEqual({ ok: true, res: { content: "claude-rule" } });
    expect(res.siblingSecret.ok).toBe(false);
    expect(res.skillFile).toEqual({ ok: true, res: { content: "skill-body" } });
    expect(res.skillSibling).toEqual({ ok: true, res: { content: "helper-body" } });
    expect(res.stagedSkill).toEqual({ ok: true, res: { content: "staged-body" } });
    expect(res.readableFile).toEqual({ ok: true, res: { content: "readable-body" } });
    expect(res.dirFile).toEqual({ ok: true, res: { content: "dir-body" } });
    expect(res.memFile).toEqual({ ok: true, res: { content: "mem-body" } });
    expect(res.handoffFile).toEqual({ ok: true, res: { content: "handoff-body" } });
    expect(res.skillEscape.ok).toBe(false);
    expect(res.secretFile.ok).toBe(false);
    expect(res.writeSkill.ok).toBe(false);
    expect(res.writeBrief.ok).toBe(false);
    expect(res.termSkill.ok).toBe(false);
    expect(readFileSync(skillFile, "utf-8")).toBe("skill-body");
    expect(readFileSync(briefFile, "utf-8")).toBe("claude-rule");

    // ownPrompt: true gates brief.files/skills/skillsDirectory/autoMemoryDir while keeping readable/directories/handoffDir.
    const ownEvents: KernelEvent[] = [];
    const ownEmit = createSessionEmitter((e) => ownEvents.push(e), () => {});
    const ownSession = await kernel.createSession(
      makeSessionCtx({
        instanceId: "rr-own",
        cwd: workDir,
        host,
        emit: ownEmit,
        handoffDir,
        brief: {
          ownPrompt: true,
          files: [{ path: briefFile, type: "user", text: "claude-rule" }],
          skills: [{ name: "my-skill", text: "- my-skill", path: skillFile }],
          skillsDirectory: skillsRoot,
          readable: [readableDir],
          directories: [extraDir],
          autoMemoryDir: memoryDir,
        },
      }),
    );
    await ownSession.send({ id: "t-own", text: "probe" }, ownEmit);
    await ownSession.dispose!();
    const ownText = ownEvents
      .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
      .map((e) => e.text)
      .join("");
    const ownRes = JSON.parse(ownText) as Record<string, { ok: boolean; res?: { content: string } }>;
    expect(ownRes.briefFile.ok).toBe(false);
    expect(ownRes.skillFile.ok).toBe(false);
    expect(ownRes.skillSibling.ok).toBe(false);
    expect(ownRes.stagedSkill.ok).toBe(false);
    expect(ownRes.memFile.ok).toBe(false);
    expect(ownRes.readableFile).toEqual({ ok: true, res: { content: "readable-body" } });
    expect(ownRes.dirFile).toEqual({ ok: true, res: { content: "dir-body" } });
    expect(ownRes.handoffFile).toEqual({ ok: true, res: { content: "handoff-body" } });
  });

  test("brief.commands grants read access to manual skill dirs and exact command files only", async () => {
    const outer = makeTempDir("baocode-acp-commands-");
    const workDir = join(outer, "work");
    const manualSkillDir = join(outer, "manual-skill");
    const manualSkillFile = join(manualSkillDir, "SKILL.md");
    const manualSkillHelper = join(manualSkillDir, "ref.md");
    const commandsDir = join(outer, "commands-dir");
    const cmdFile = join(commandsDir, "review.md");
    const cmdSibling = join(commandsDir, "secret.md");
    mkdirSync(workDir, { recursive: true });
    mkdirSync(manualSkillDir, { recursive: true });
    mkdirSync(commandsDir, { recursive: true });
    writeFileSync(manualSkillFile, "manual-skill-body");
    writeFileSync(manualSkillHelper, "manual-helper-body");
    writeFileSync(cmdFile, "cmd-body");
    writeFileSync(cmdSibling, "cmd-secret");

    const agentScript = join(outer, "cmd-probe-agent.ts");
    writeFileSync(
      agentScript,
      `
      let nextReq = 0;
      const pending = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const req = (method: string, params: unknown) =>
        new Promise((resolve, reject) => {
          const id = ++nextReq;
          pending.set(id, { resolve, reject });
          send({ jsonrpc: "2.0", id, method, params });
        });
      const probe = async (method: string, params: unknown) => {
        try { return { ok: true, res: await req(method, params) }; }
        catch (err: any) { return { ok: false, code: err?.code }; }
      };
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (;;) {
          const nl = buf.indexOf("\\n");
          if (nl === -1) break;
          const line = buf.slice(0, nl).trim();
          buf = buf.slice(nl + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          if (msg.id !== undefined && !msg.method) {
            const p = pending.get(msg.id);
            if (p) {
              pending.delete(msg.id);
              if (msg.error) p.reject(msg.error); else p.resolve(msg.result);
            }
            continue;
          }
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } });
          } else if (msg.method === "session/new") {
            send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s-cmd" } });
          } else if (msg.method === "session/prompt") {
            void (async () => {
              const results = {
                manualSkillFile: await probe("fs/read_text_file", { path: ${JSON.stringify(manualSkillFile)} }),
                manualSkillHelper: await probe("fs/read_text_file", { path: ${JSON.stringify(manualSkillHelper)} }),
                cmdFile: await probe("fs/read_text_file", { path: ${JSON.stringify(cmdFile)} }),
                cmdSibling: await probe("fs/read_text_file", { path: ${JSON.stringify(cmdSibling)} }),
              };
              send({
                jsonrpc: "2.0",
                method: "session/update",
                params: {
                  sessionId: "s-cmd",
                  update: {
                    sessionUpdate: "agent_message_chunk",
                    content: { type: "text", text: JSON.stringify(results) },
                  },
                },
              });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
            })();
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const kernel = createAcpKernel({
      id: "cmd-probe",
      binary: "cmd-probe",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "cmd-1",
        cwd: workDir,
        host,
        emit,
        brief: {
          files: [],
          skills: [],
          commands: [
            { name: "manual", path: manualSkillFile, isSkill: true },
            { name: "review", path: cmdFile, isSkill: false },
          ],
        },
      }),
    );
    await session.send({ id: "t1", text: "probe" }, emit);
    await session.dispose!();

    const text = events
      .filter((e): e is Extract<KernelEvent, { type: "textDelta" }> => e.type === "textDelta")
      .map((e) => e.text)
      .join("");
    const res = JSON.parse(text) as Record<string, { ok: boolean; res?: { content: string } }>;
    expect(res.manualSkillFile).toEqual({ ok: true, res: { content: "manual-skill-body" } });
    expect(res.manualSkillHelper).toEqual({ ok: true, res: { content: "manual-helper-body" } });
    expect(res.cmdFile).toEqual({ ok: true, res: { content: "cmd-body" } });
    expect(res.cmdSibling.ok).toBe(false);
  });

  test("parses expanded ACP TurnUsage, tracks usage_update cost deltas without double-counting, and respects resumed baseline", async () => {
    const dir = makeTempDir("baocode-acp-usage-");
    const agentScript = join(dir, "usage-agent.ts");
    writeFileSync(
      agentScript,
      `
      let turn = 0;
      const send = (o: unknown) => process.stdout.write(JSON.stringify(o) + "\\n");
      const upd = (u: Record<string, unknown>) =>
        send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "s-u", update: u } });
      const dec = new TextDecoder();
      let buf = "";
      process.stdin.on("data", (c: Uint8Array) => {
        buf += dec.decode(c, { stream: true });
        for (let i = buf.indexOf("\\n"); i !== -1; i = buf.indexOf("\\n")) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line) continue;
          const msg = JSON.parse(line);
          if (msg.method === "initialize") {
            send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
          } else if (msg.method === "session/load") {
            // Replayed cumulative baseline cost before any new turn.
            upd({ sessionUpdate: "usage_update", size: 100000, used: 2000, cost: { amount: 0.40, currency: "USD" } });
            send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: msg.params.sessionId } });
          } else if (msg.method === "session/new") {
            send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s-u" } });
          } else if (msg.method === "session/prompt") {
            turn++;
            if (turn === 1) {
              // Both usage_update tokens+cost and result.usage+result.cost -> result wins (no double-count).
              upd({ sessionUpdate: "usage_update", size: 100000, used: 2500, cost: { amount: 0.50, currency: "USD" }, inputTokens: 999, outputTokens: 999 });
              send({
                jsonrpc: "2.0",
                id: msg.id,
                result: {
                  stopReason: "end_turn",
                  usage: {
                    inputTokens: 100,
                    outputTokens: 40,
                    cachedReadTokens: 25,
                    cachedWriteTokens: 10,
                    thoughtTokens: 15,
                    totalTokens: 175,
                    cost: { amount: 0.08, currency: "usd" },
                    model: "gemini-2.5-pro",
                  },
                },
              });
            } else if (turn === 2) {
              // No result.usage tokens or cost -> fall back to accumulated usage_update tokens and cumulative cost delta (0.50 -> 0.55 -> 0.62 = 0.12).
              upd({ sessionUpdate: "usage_update", size: 100000, used: 3000, cost: { amount: 0.55, currency: "USD" }, input_tokens: 50, output_tokens: 10, cache_read_input_tokens: 5 });
              upd({ sessionUpdate: "usage_update", size: 100000, used: 3200, cost: { amount: 0.62 }, usage: { input_tokens: 30, output_tokens: 20, reasoning_tokens: 7, cache_creation_input_tokens: 4 } });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn", model: "<synthetic>" } });
            } else if (turn === 3) {
              // _meta.usage + non-USD cost ignored + reset cumulative cost drop (0.62 -> 0.03 = delta 0.03).
              upd({ sessionUpdate: "usage_update", size: 100000, used: 500, cost: { amount: 0.99, currency: "EUR" } });
              upd({ sessionUpdate: "usage_update", size: 100000, used: 600, cost: { amount: 0.03, currency: "USD" } });
              send({
                jsonrpc: "2.0",
                id: msg.id,
                result: {
                  stopReason: "end_turn",
                  cost: { amount: 5.0, currency: "EUR" },
                  _meta: { usage: { input_tokens: 12, output_tokens: 8, model: "default" } },
                },
              });
            } else {
              // Context snapshots (size + totalTokens, with or without used, no breakdown) and no result.usage -> usage omitted (not summed).
              upd({ sessionUpdate: "usage_update", size: 100000, totalTokens: 700 });
              upd({ sessionUpdate: "usage_update", size: 200000, used: 12000, totalTokens: 12000 });
              upd({ sessionUpdate: "usage_update", size: 200000, used: 12000, totalTokens: 12000 });
              send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
            }
          }
        }
      });
      process.stdin.resume();
      `,
    );

    const kernel = createAcpKernel({
      id: "usage-test",
      binary: "usage-test",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "u-1",
        cwd: dir,
        resume: { id: "s-u", title: "prior", updatedAt: 0, cwd: dir },
        host,
        emit,
      }),
    );

    await session.send({ id: "t1", text: "1" }, emit);
    await session.send({ id: "t2", text: "2" }, emit);
    await session.send({ id: "t3", text: "3" }, emit);
    await session.send({ id: "t4", text: "4" }, emit);
    await session.dispose!();

    const ended = events.filter(
      (e): e is Extract<KernelEvent, { type: "turnEnded" }> => e.type === "turnEnded",
    );
    expect(ended[0].usage).toEqual({
      inputTokens: 100,
      outputTokens: 40,
      cacheReadTokens: 25,
      cacheCreationTokens: 10,
      reasoningTokens: 15,
      totalTokens: 175,
      costUsd: 0.08,
      model: "gemini-2.5-pro",
    });

    expect(ended[1].usage?.inputTokens).toBe(80);
    expect(ended[1].usage?.outputTokens).toBe(30);
    expect(ended[1].usage?.cacheReadTokens).toBe(5);
    expect(ended[1].usage?.cacheCreationTokens).toBe(4);
    expect(ended[1].usage?.reasoningTokens).toBe(7);
    expect(ended[1].usage?.costUsd).toBeCloseTo(0.12, 10);
    expect("model" in (ended[1].usage ?? {})).toBe(false);

    expect(ended[2].usage?.inputTokens).toBe(12);
    expect(ended[2].usage?.outputTokens).toBe(8);
    expect(ended[2].usage?.costUsd).toBeCloseTo(0.03, 10);
    expect("model" in (ended[2].usage ?? {})).toBe(false);

    expect(ended[3].usage).toBeUndefined();
    expect("usage" in ended[3]).toBe(false);

    const statsCosts = events
      .filter((e): e is Extract<KernelEvent, { type: "stats" }> => e.type === "stats")
      .map((e) => e.stats.costUsd);
    expect(statsCosts).toEqual([0.4, 0.5, 0.55, 0.62, 0.03]);
  });

  test("disablesBuiltinTools advertises false fs/terminal caps, rejects fs/terminal calls, and preserves tool images", async () => {
    const dir = makeTempDir();
    const resultFile = join(dir, "remote-caps-result.json");
    const agentScript = join(dir, "remote-caps-agent.ts");
    writeFileSync(
      agentScript,
      `
import { writeFileSync } from "node:fs";
const decoder = new TextDecoder();
let buf = "";
let nextId = 0;
const pending = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();
const recorded: Record<string, unknown> = {};
function send(msg: unknown) { process.stdout.write(JSON.stringify(msg) + "\\n"); }
function req(method: string, params: unknown) {
  const id = ++nextId;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    send({ jsonrpc: "2.0", id, method, params });
  });
}
async function captureErr(method: string, params: unknown) {
  try {
    await req(method, params);
    return { ok: true };
  } catch (err: any) {
    return { ok: false, code: err?.code, message: err?.message ?? String(err) };
  }
}
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let nl;
  while ((nl = buf.indexOf("\\n")) >= 0) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    if (!msg.method && msg.id !== undefined) {
      const p = pending.get(msg.id);
      if (p) {
        pending.delete(msg.id);
        if (msg.error) p.reject(msg.error);
        else p.resolve(msg.result);
      }
      continue;
    }
    if (msg.method === "initialize") {
      recorded.clientCapabilities = msg.params?.clientCapabilities;
      send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } });
    } else if (msg.method === "session/new") {
      send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s-rem" } });
    } else if (msg.method === "session/prompt") {
      void (async () => {
        recorded.readErr = await captureErr("fs/read_text_file", { path: "a.txt" });
        recorded.writeErr = await captureErr("fs/write_text_file", { path: "a.txt", content: "nope" });
        recorded.termErr = await captureErr("terminal/create", { command: "echo hi" });
        writeFileSync(${JSON.stringify(resultFile)}, JSON.stringify(recorded));
        send({
          jsonrpc: "2.0",
          method: "session/update",
          params: {
            sessionId: "s-rem",
            update: {
              sessionUpdate: "tool_call",
              toolCallId: "tc-img",
              name: "mcp__remote__Read",
              kind: "other",
              status: "completed",
              content: [
                { type: "content", content: { type: "text", text: "Image read" } },
                { type: "content", content: { type: "image", data: "QUJD", mimeType: "image/jpeg" } },
                { type: "image", source: { type: "base64", data: "REVG", media_type: "image/webp" }, name: "shot.webp" },
              ],
            },
          },
        });
        send({
          jsonrpc: "2.0",
          method: "session/update",
          params: {
            sessionId: "s-rem",
            update: {
              sessionUpdate: "tool_call",
              toolCallId: "tc-mcp-exec",
              name: "mcp__remote__Bash",
              kind: "execute",
              status: "completed",
              rawInput: { command: "echo hi" },
              content: [
                { type: "content", content: { type: "text", text: "hi" } },
                { type: "image", data: "QUJD", mimeType: "image/png" },
              ],
            },
          },
        });
        send({
          jsonrpc: "2.0",
          method: "session/update",
          params: {
            sessionId: "s-rem",
            update: {
              sessionUpdate: "tool_call",
              toolCallId: "tc-mcp-exec-2",
              name: "call_mcp_tool",
              kind: "execute",
              status: "completed",
              rawInput: { ServerName: "remote", ToolName: "Bash", Arguments: { command: "pwd" } },
              content: [{ type: "content", content: { type: "text", text: "/srv" } }],
            },
          },
        });
        send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
      })();
    }
  }
}
`,
    );

    const kernel = createAcpKernel({
      id: "rem-acp",
      binary: "rem-acp",
      resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
    });
    const { ctx: host } = makeHostCtx();
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession(
      makeSessionCtx({
        instanceId: "rem-1",
        cwd: dir,
        workspace: { folders: [], tools: [] },
        mcpServers: [
          {
            name: "remote",
            type: "http",
            url: "http://127.0.0.1:45555/mcp/tok/remote",
            headers: { Authorization: "Bearer tok" },
          },
        ],
        host,
        emit,
      }),
    );

    await session.send({ id: "t1", text: "check" }, emit);
    await session.dispose!();

    const recorded = JSON.parse(readFileSync(resultFile, "utf8")) as Record<string, any>;
    expect(recorded.clientCapabilities).toEqual({
      fs: { readTextFile: false, writeTextFile: false },
      terminal: false,
    });
    for (const key of ["readErr", "writeErr", "termErr"]) {
      expect(recorded[key].ok).toBe(false);
      expect(recorded[key].message).toContain("Read, Edit, Write, Bash, TaskStop");
    }
    expect(existsSync(join(dir, "a.txt"))).toBe(false);

    const toolEv = events.find(
      (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
        e.type === "itemUpserted" && e.id === "tc-img",
    );
    expect(toolEv?.item.t).toBe("tool");
    if (toolEv?.item.t === "tool") {
      expect(toolEv.item.output).toBe("Image read");
      expect(toolEv.item.images).toEqual([
        { data: "QUJD", mediaType: "image/jpeg" },
        { data: "REVG", mediaType: "image/webp", name: "shot.webp" },
      ]);
    }

    // MCP calls tagged kind: "execute" must stay on emit.tool (kind: "mcp"),
    // never emit.terminal, so tool name, input, and images remain intact.
    for (const [id, expectedTool] of [
      ["tc-mcp-exec", "mcp__remote__Bash"],
      ["tc-mcp-exec-2", "call_mcp_tool"],
    ] as const) {
      const ev = events.find(
        (e): e is Extract<KernelEvent, { type: "itemUpserted" }> =>
          e.type === "itemUpserted" && e.id === id,
      );
      expect(ev?.item.t).toBe("tool");
      if (ev?.item.t === "tool") {
        expect(ev.item.kind).toBe("mcp");
        expect(ev.item.tool).toBe(expectedTool);
        if (id === "tc-mcp-exec") {
          expect(ev.item.input).toEqual({ command: "echo hi" });
          expect(ev.item.output).toBe("hi");
          expect(ev.item.images).toEqual([{ data: "QUJD", mediaType: "image/png" }]);
        }
      }
    }
  });

  test("fails loudly when required remote MCP is rejected without retrying mcpServers: []", async () => {
    const dir = makeTempDir();
    const runScenario = async (mode: "new-reject" | "load-explicit-reject" | "load-generic-then-new-ok") => {
      const logFile = join(dir, `log-${mode}.json`);
      const agentScript = join(dir, `agent-${mode}.ts`);
      writeFileSync(
        agentScript,
        `
import { writeFileSync } from "node:fs";
const mode = ${JSON.stringify(mode)};
const calls: Array<{ method: string; mcpServers: unknown }> = [];
const decoder = new TextDecoder();
let buf = "";
function send(msg: unknown) { process.stdout.write(JSON.stringify(msg) + "\\n"); }
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let nl;
  while ((nl = buf.indexOf("\\n")) >= 0) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
    } else if (msg.method === "session/load") {
      calls.push({ method: "session/load", mcpServers: msg.params?.mcpServers });
      writeFileSync(${JSON.stringify(logFile)}, JSON.stringify(calls));
      if (mode === "load-explicit-reject") {
        send({ jsonrpc: "2.0", id: msg.id, error: { code: -32602, message: "HTTP MCP transport not supported" } });
      } else {
        send({ jsonrpc: "2.0", id: msg.id, error: { code: -32602, message: "Unknown session id" } });
      }
    } else if (msg.method === "session/new") {
      calls.push({ method: "session/new", mcpServers: msg.params?.mcpServers });
      writeFileSync(${JSON.stringify(logFile)}, JSON.stringify(calls));
      if (mode === "new-reject") {
        send({ jsonrpc: "2.0", id: msg.id, error: { code: -32602, message: "Invalid params: mcpServers unsupported" } });
      } else {
        send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "fresh-1" } });
      }
    }
  }
}
`,
      );
      const kernel = createAcpKernel({
        id: "rem-fail",
        binary: "rem-fail",
        resolveLaunch: (_ctx, cwd) => ({ command: process.execPath, args: ["run", agentScript], cwd }),
      });
      const { ctx: host } = makeHostCtx();
      const patches: KernelStatePatch[] = [];
      const emit = createSessionEmitter(() => {}, (p) => patches.push(p));
      const session = await kernel.createSession(
        makeSessionCtx({
          instanceId: `rf-${mode}`,
          cwd: dir,
          workspace: { folders: [], tools: [] },
          ...(mode !== "new-reject"
            ? { resume: { id: "old-sess", title: "old", updatedAt: 0, cwd: dir } }
            : {}),
          mcpServers: [
            { name: "remote", type: "http", url: "http://127.0.0.1:45556/mcp/t/remote" },
          ],
          host,
          emit,
        }),
      );
      let error: unknown = null;
      try {
        await session.prepare!(emit);
      } catch (err) {
        error = err;
      } finally {
        await session.dispose!();
      }
      const calls = existsSync(logFile)
        ? (JSON.parse(readFileSync(logFile, "utf8")) as Array<{ method: string; mcpServers: unknown[] }>)
        : [];
      return { error, calls, patches };
    };

    const s1 = await runScenario("new-reject");
    expect(s1.error).toBeInstanceOf(Error);
    expect((s1.error as Error).message).toContain("remote");
    expect((s1.error as Error).message).toContain("HTTP MCP");
    expect(s1.calls).toHaveLength(1);
    expect(s1.calls[0].method).toBe("session/new");
    expect(s1.calls[0].mcpServers).toHaveLength(1);

    const s2 = await runScenario("load-explicit-reject");
    expect(s2.error).toBeInstanceOf(Error);
    expect((s2.error as Error).message).toContain("remote");
    expect(s2.calls).toHaveLength(1);
    expect(s2.calls[0].method).toBe("session/load");
    expect(s2.calls[0].mcpServers).toHaveLength(1);

    const s3 = await runScenario("load-generic-then-new-ok");
    expect(s3.error).toBeNull();
    expect(s3.calls.map((c) => c.method)).toEqual(["session/load", "session/new"]);
    expect(s3.calls[0].mcpServers).toHaveLength(1);
    expect(s3.calls[1].mcpServers).toHaveLength(1);
  });

  test("passes launch purpose to resolveLaunch for health, catalog, and session", async () => {
    const dir = makeTempDir("baocode-acp-purpose-");
    const script = writeFakeAcpAgent(dir);
    const purposes: Array<string | undefined> = [];
    const kernel = createAcpKernel({
      id: "fake",
      binary: "fake-acp",
      capabilities: ["catalog"],
      resolveLaunch: (_ctx, cwd, _settings, purpose) => {
        purposes.push(purpose);
        return { command: process.execPath, args: ["run", script], cwd };
      },
    });
    const { ctx: host } = makeHostCtx();
    await kernel.checkHealth!(host);
    await kernel.catalog!.projects(host);
    await kernel.catalog!.sessionsIn!(dir, host);
    const emit = createSessionEmitter(() => {}, () => {});
    const session = await kernel.createSession({
      instanceId: "purpose-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.prepare!(emit);
    await session.dispose!();
    expect(purposes).toEqual(["health", "catalog", "catalog", "session"]);
  });

  test("AcpClient handles multi-megabyte chunked stdout frames with split CRLF in linear time", async () => {
    const dir = makeTempDir("baocode-acp-huge-");
    const scriptPath = join(dir, "huge-frame-agent.ts");
    const payloadLen = 4 * 1024 * 1024;
    writeFileSync(
      scriptPath,
      `
const payload = JSON.stringify({ jsonrpc: "2.0", id: 1, result: { blob: "A".repeat(${payloadLen}) } });
for await (const chunk of Bun.stdin.stream()) {
  if (new TextDecoder().decode(chunk).includes("\\n")) break;
}
const encoder = new TextEncoder();
for (let i = 0; i < payload.length; i += 16 * 1024) {
  await Bun.write(Bun.stdout, encoder.encode(payload.slice(i, i + 16 * 1024)));
}
await Bun.write(Bun.stdout, encoder.encode("\\r"));
await Bun.write(Bun.stdout, encoder.encode("\\n"));
`,
    );
    const client = new AcpClient({
      command: process.execPath,
      args: ["run", scriptPath],
      cwd: dir,
      defaultTimeoutMs: 15_000,
    });
    try {
      const res = await client.request("ping", {});
      expect(typeof res.blob).toBe("string");
      expect((res.blob as string).length).toBe(payloadLen);
    } finally {
      await client.close();
    }
  });

  test("recycles idle ACP process when proxyEnv updates via onConfigUpdated", async () => {
    const dir = makeTempDir("baocode-acp-proxy-");
    const envLog = join(dir, "proxy-env.log");
    const scriptPath = join(dir, "proxy-agent.ts");
    writeFileSync(
      scriptPath,
      `
import { appendFileSync } from "node:fs";
appendFileSync(${JSON.stringify(envLog)}, (process.env.HTTPS_PROXY ?? "") + "\\n");
const decoder = new TextDecoder();
let buf = "";
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let idx = buf.indexOf("\\n");
  while (idx !== -1) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    idx = buf.indexOf("\\n");
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } }) + "\\n");
    } else if (msg.method === "session/new") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "s-proxy" } }) + "\\n");
    } else if (msg.method === "session/load") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
    } else if (msg.method === "session/prompt") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } }) + "\\n");
    }
  }
}
`,
    );

    const listeners = new Set<(u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void>();
    const { ctx: host } = makeHostCtx();
    host.proxyEnv = { HTTPS_PROXY: "http://127.0.0.1:7890" };
    host.env = { ...host.env, HTTPS_PROXY: "http://127.0.0.1:7890" };
    host.onConfigUpdated = (cb) => {
      listeners.add(cb);
      return () => listeners.delete(cb);
    };

    const kernel = createAcpKernel({
      id: "proxy-acp",
      binary: process.execPath,
      args: ["run", scriptPath],
    });
    const emit = createSessionEmitter(() => {}, () => {});
    const session = await kernel.createSession({
      instanceId: "proxy-i1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.send({ id: "t1", text: "first" }, emit);

    // Update proxyEnv while session is idle: should recycle the underlying client.
    host.proxyEnv = { HTTPS_PROXY: "http://127.0.0.1:9999" };
    host.env = { ...host.env, HTTPS_PROXY: "http://127.0.0.1:9999" };
    for (const cb of listeners) {
      cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });
    }
    await new Promise((r) => setTimeout(r, 60));

    await session.send({ id: "t2", text: "second" }, emit);
    await session.dispose!();

    const lines = readFileSync(envLog, "utf8").trim().split("\n");
    expect(lines).toEqual(["http://127.0.0.1:7890", "http://127.0.0.1:9999"]);
  });

  test("injects per-session BAOCODE_SESSION_ID from ctx.sessionId or standalone ctx.resume.id", async () => {
    const dir = makeTempDir();
    const envLog = join(dir, "session-env.log");
    const script = join(dir, "session-id-agent.js");
    writeFileSync(
      script,
      `
const fs = require("node:fs");
const rl = require("node:readline").createInterface({ input: process.stdin });
fs.appendFileSync(${JSON.stringify(envLog)}, (process.env.BAOCODE_SESSION_ID || "") + "\\n");
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === "initialize") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } }) + "\\n");
  } else if (msg.method === "session/new") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "acp-new" } }) + "\\n");
  } else if (msg.method === "session/load") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
  } else if (msg.method === "session/prompt") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } }) + "\\n");
  }
});
`,
    );

    const kernel = createAcpKernel({
      id: "session-env-acp",
      binary: process.execPath,
      args: ["run", script],
    });
    const { ctx: host } = makeHostCtx();
    const emit = createSessionEmitter(() => {}, () => {});

    const s1 = await kernel.createSession({
      instanceId: "i1",
      cwd: dir,
      sessionId: "shared-sess-1",
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await s1.send({ id: "t1", text: "hi" }, emit);
    await s1.dispose!();

    const s2 = await kernel.createSession({
      instanceId: "i2",
      cwd: dir,
      resume: { id: "standalone-resume-2", title: "Resumed", updatedAt: new Date().toISOString(), cwd: dir },
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await s2.send({ id: "t2", text: "hi again" }, emit);
    await s2.dispose!();

    const lines = readFileSync(envLog, "utf8").trim().split("\n");
    expect(lines).toEqual(["shared-sess-1", "standalone-resume-2"]);
  });

  test("session/load omitting currentModeId sends session/set_mode('default') from permissionMode fallback, waits for startPromise in select(), and re-syncs drifted mode before session/prompt", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "mode-sync.log");
    const script = join(dir, "mode-sync-agent.js");
    writeFileSync(
      script,
      `
const fs = require("node:fs");
const rl = require("node:readline").createInterface({ input: process.stdin });
let failedFirstDefault = false;
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  fs.appendFileSync(${JSON.stringify(logFile)}, msg.method + ":" + JSON.stringify(msg.params ?? {}) + "\\n");
  if (msg.method === "initialize") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } }) + "\\n");
  } else if (msg.method === "session/load") {
    // Deliberately delay and omit modes.currentModeId to test startPromise wait + unknown mode sync.
    setTimeout(() => {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { sessionId: msg.params.sessionId } }) + "\\n");
    }, 30);
  } else if (msg.method === "session/set_mode") {
    if (msg.params.modeId === "default" && !failedFirstDefault) {
      failedFirstDefault = true;
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, error: { code: -32000, message: "transient busy" } }) + "\\n");
      return;
    }
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
  } else if (msg.method === "session/prompt") {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } }) + "\\n");
  }
});
`,
    );

    const kernel = createAcpKernel({
      id: "mode-sync-acp",
      binary: process.execPath,
      args: ["run", script],
    });
    const { ctx: host } = makeHostCtx();
    const emit = createSessionEmitter(() => {}, () => {});

    // 1. Resume with permissionMode='bypassPermissions' (no ctx.settings.mode) -> fallback 'default'.
    const s1 = await kernel.createSession(
      makeSessionCtx({
        instanceId: "ms-1",
        cwd: dir,
        resume: { id: "saved-plan-acp", title: "Saved", updatedAt: 0, cwd: dir },
        permissionMode: "bypassPermissions",
        settings: {},
        host,
        emit,
      }),
    );

    // Start prepare() and concurrently select mode='plan' then mode='default' while startPromise is in flight.
    const prep = s1.prepare!(emit);
    const selPlan = s1.select!("mode", "plan").catch(() => {});
    const selDefault = s1.select!("mode", "default").catch(() => {});
    await Promise.all([prep, selPlan, selDefault]);

    // First session/set_mode('default') failed transiently -> send() MUST re-verify and re-send
    // session/set_mode('default') strictly BEFORE session/prompt.
    await s1.send({ id: "t1", text: "carry out plan" }, emit);
    await s1.dispose!();

    const calls = readFileSync(logFile, "utf-8").trim().split("\n");
    const defaultModeIndices = calls
      .map((c, idx) => (c.startsWith("session/set_mode:") && c.includes('"modeId":"default"') ? idx : -1))
      .filter((i) => i >= 0);
    const promptIndex = calls.findIndex((c) => c.startsWith("session/prompt:"));
    expect(defaultModeIndices.length).toBeGreaterThanOrEqual(2);
    expect(promptIndex).toBeGreaterThan(defaultModeIndices[defaultModeIndices.length - 1]!);
  });
});
