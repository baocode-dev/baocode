import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import {
  appendFileSync,
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { ACP_TIMEOUT_CODE, AcpError } from "@baocode/kernel-acp";
import {
  createSessionEmitter,
  type CredentialSyncResult,
  type ForeignBrief,
  type KernelHostContext,
  type KernelSessionContext,
  type McpHttpServerConfig,
  type PluginStatusPanel,
} from "@baocode/kernel-sdk";
import {
  createAntigravityKernel,
  type AntigravityRuntimeLike,
} from "../src/index.ts";
import { AgyRuntimeManager, AgyUnavailable } from "../src/runtime.ts";
import {
  MainTranscriptState,
  SubagentTranscriptWatch,
  isSafeSegment,
  mainTranscriptFilePath,
  resolveContainedBrainPath,
  stepOutputFilePath,
  subagentTranscriptFilePath,
  transcriptArgMatches,
} from "../src/subagent_watcher.ts";
import { SwarmWatcher } from "../src/swarm_watcher.ts";
import * as transportExports from "../src/transport.ts";
import {
  AGY_HELLO,
  AGY_SYNC_TYPE,
  AgyTransport,
  AgyTransportConnection,
  DEFAULT_APPENDED_SYSTEM_PROMPT,
  buildHandoffReminder,
  buildHandoffTranscript,
  runAgyAuxiliaryPrompt,
  withoutReminders,
  type AcpExitInfo,
  type AgyAcpTransport,
  type AgyTransportRuntime,
  type AgyTransportTimings,
} from "../src/transport.ts";

// --- Test Harness ------------------------------------------------------------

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

async function waitFor(
  predicate: () => boolean,
  timeoutMs = 3_000,
  stepMs = 10,
): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) {
      throw new Error(`waitFor timed out after ${timeoutMs}ms`);
    }
    await new Promise((r) => setTimeout(r, stepMs));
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
  readonly requests: Array<{ method: string; params: Record<string, unknown> }> = [];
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
      this.requests.push({ method, params });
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
            const code =
              err && typeof err === "object" && typeof (err as { code?: unknown }).code === "number"
                ? (err as { code: number }).code
                : -32603;
            const msg = err instanceof Error ? err.message : String(err);
            const data =
              err && typeof err === "object" && "data" in err
                ? (err as { data: unknown }).data
                : undefined;
            this.send({
              jsonrpc: "2.0",
              id,
              error: { code, message: msg, ...(data !== undefined ? { data } : {}) },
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
  readonly deleted: string[] = [];
  warmCount = 0;
  installedVersion: string | null = "1.5.19";
  onSync?: () => Promise<CredentialSyncResult> | CredentialSyncResult;

  constructor(
    private readonly makeAgent: () => FakeAcpTransport,
    readonly brainDir: string | null = null,
  ) {}

  async version(): Promise<string | null> {
    return this.installedVersion;
  }

  async start(_cwd: string): Promise<AgyAcpTransport> {
    const agent = this.makeAgent();
    this.started.push(agent);
    return agent;
  }

  warm(): void {
    this.warmCount++;
  }

  async deleteSession(sessionId: string): Promise<void> {
    this.deleted.push(sessionId);
  }

  async syncCredentials(): Promise<CredentialSyncResult> {
    if (this.onSync) return await this.onSync();
    return { changed: false };
  }
}

interface MockStore {
  sessionId: string;
  file: string | null;
  chain: Record<string, unknown>[];
  extras: Record<string, unknown>[];
}

function createHostAndSessionCtx(opts: {
  root: string;
  cwd: string;
  sessionId?: string;
  instanceId?: string;
  resumeId?: string;
  storeFile?: string | null;
  initialChain?: Record<string, unknown>[];
  initialExtras?: Record<string, unknown>[];
  model?: string;
  effort?: string;
  permissionMode?: string;
  autocompact?: number;
  persist?: boolean;
  approvesAll?: boolean;
  brief?: ForeignBrief & { autoMemoryDir?: string };
  mcpServers?: McpHttpServerConfig[];
  sdkServers?: string[];
  config?: Record<string, unknown>;
  onMcpCall?: (
    server: string,
    message: Record<string, unknown>,
    instanceId?: string,
  ) => Promise<Record<string, unknown> | null>;
}): {
  host: KernelHostContext;
  ctx: KernelSessionContext;
  store: MockStore;
  stream: Record<string, unknown>[];
  storeNotes: Array<{ op: string; entry: Record<string, unknown> }>;
  progress: Array<{ actionId: string; progress: number | null }>;
  onStream: (cb: (msg: Record<string, unknown>) => void) => () => void;
} {
  const sessionId = opts.sessionId ?? opts.resumeId ?? "12345678-1111-2222-3333-444444444444";
  const instanceId = opts.instanceId ?? `inst-${sessionId}`;
  const store: MockStore = {
    sessionId,
    file: opts.storeFile ?? null,
    chain: [...(opts.initialChain ?? [])],
    extras: [...(opts.initialExtras ?? [])],
  };
  const stream: Record<string, unknown>[] = [];
  const streamListeners = new Set<(m: Record<string, unknown>) => void>();
  const storeNotes: Array<{ op: string; entry: Record<string, unknown> }> = [];
  const progress: Array<{ actionId: string; progress: number | null }> = [];
  const configListeners = new Set<(u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void>();

  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: join(opts.root, "data"),
    pluginDataDir: join(opts.root, "plugin-data"),
    locale: "en",
    config: { ...(opts.config ?? {}) },
    secrets: {},
    proxyEnv: {},
    env: {
      HOME: opts.root,
      PATH: process.env.PATH,
      BAOCODE_AGY_SKIP_LEGACY_ADOPT: "1",
      BAOCODE_AGY_IGNORE_SYSTEM: "1",
    },
    hostInfo: {
      isRemote: false,
      platform: process.platform,
      arch: process.arch,
    },
    log() {},
    async openUrl() {
      return true;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated(cb) {
      configListeners.add(cb);
      return () => configListeners.delete(cb);
    },
    reportActionProgress(actionId, value) {
      progress.push({ actionId, progress: value });
    },
    reportQuotaUpdated() {},
    reportStatusUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      return { path: "" };
    },
    async forwardLoopback() {
      return { localPort: 0, id: "" };
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    mcpCall: opts.onMcpCall
      ? opts.onMcpCall
      : (undefined as unknown as KernelHostContext["mcpCall"]),
    storeNote(_id, note, op = "note") {
      storeNotes.push({ op, entry: note });
      if (op === "append") {
        store.chain.push(note);
      } else {
        store.extras.push(note);
      }
      if (store.file) {
        mkdirSync(dirname(store.file), { recursive: true });
        appendFileSync(store.file, `${JSON.stringify(note)}\n`, "utf8");
      }
    },
    async readStoreChain() {
      const leaf =
        store.chain.length > 0 && typeof store.chain[store.chain.length - 1].uuid === "string"
          ? (store.chain[store.chain.length - 1].uuid as string)
          : null;
      return {
        chain: [...store.chain],
        file: store.file,
        sessionId: store.sessionId,
        leaf,
      };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
  };

  const emitStream = (message: Record<string, unknown>) => {
    stream.push(message);
    for (const cb of [...streamListeners]) cb(message);
  };
  const emit = createSessionEmitter(
    () => {},
    () => {},
    emitStream,
  );

  const ctx: KernelSessionContext = {
    instanceId,
    cwd: opts.cwd,
    resume: opts.resumeId
      ? {
          id: opts.resumeId,
          title: "Resumed",
          updatedAt: Date.now(),
          cwd: opts.cwd,
          ...(store.file ? { path: store.file } : {}),
        }
      : undefined,
    settings: {},
    mcpServers: opts.mcpServers ?? [],
    sdkServers: opts.sdkServers ?? [],
    brief: opts.brief,
    persist: opts.persist ?? true,
    approvesAll: opts.approvesAll ?? false,
    autocompact: opts.autocompact,
    permissionMode: opts.permissionMode,
    effort: opts.effort,
    model: opts.model,
    sessionId,
    hostInfo: host.hostInfo,
    host,
    emit,
    emitStream,
    async beforeEdit() {},
    async afterEdit() {},
  };

  return {
    host,
    ctx,
    store,
    stream,
    storeNotes,
    progress,
    onStream: (cb) => {
      streamListeners.add(cb);
      return () => streamListeners.delete(cb);
    },
  };
}

class KernelHarness {
  readonly asked: Record<string, unknown>[] = [];
  readonly results: Record<string, unknown>[] = [];
  allow: boolean;
  answers: Record<string, string>;
  onControlRequest?: (
    req: Record<string, unknown>,
  ) => Record<string, unknown> | undefined;

  constructor(
    readonly transport: AgyTransport,
    readonly stream: Record<string, unknown>[],
    onStream: (cb: (m: Record<string, unknown>) => void) => () => void,
    opts: {
      allow?: boolean;
      answers?: Record<string, string>;
      onControlRequest?: (
        req: Record<string, unknown>,
      ) => Record<string, unknown> | undefined;
    } = {},
  ) {
    this.allow = opts.allow ?? true;
    this.answers = opts.answers ?? {};
    this.onControlRequest = opts.onControlRequest;

    onStream((message) => {
      if (message.type === "control_request") {
        // Every plugin-originated control_request must use the distinct `agy-`
        // prefix so it never collides with host `baocode-` request IDs.
        expect(String(message.request_id)).toMatch(/^agy-\d+$/);
        const req = message.request as Record<string, unknown>;
        this.asked.push(req);
        const custom = this.onControlRequest?.(req);
        let responsePayload: Record<string, unknown>;
        if (custom !== undefined) {
          responsePayload = custom;
        } else if (req.subtype === "can_use_tool" && req.tool_name === "ExitPlanMode") {
          responsePayload = { behavior: "deny", message: "Plan shown to user." };
        } else if (req.subtype === "can_use_tool" && req.tool_name === "AskUserQuestion") {
          responsePayload = {
            behavior: "allow",
            updatedInput: {
              ...(req.input as Record<string, unknown>),
              answers: this.answers,
            },
          };
        } else if (req.subtype === "can_use_tool") {
          responsePayload = {
            behavior: this.allow ? "allow" : "deny",
            message: "no",
          };
        } else {
          responsePayload = {};
        }
        queueMicrotask(() => {
          this.transport.write({
            type: "control_response",
            response: {
              subtype: "success",
              request_id: message.request_id,
              response: responsePayload,
            },
          });
        });
      }
      if (message.type === "result") {
        this.results.push(message);
      }
    });
  }

  async send(
    text: string,
    opts: {
      uuid?: string;
      priority?: string;
      _handoff?: string | Record<string, unknown>;
      _brief?: ForeignBrief & { text?: string };
    } = {},
  ): Promise<Record<string, unknown>> {
    return this.sendContent([{ type: "text", text }], opts);
  }

  async sendContent(
    content: Record<string, unknown>[],
    opts: {
      uuid?: string;
      priority?: string;
      _handoff?: string | Record<string, unknown>;
      _brief?: ForeignBrief & { text?: string };
    } = {},
  ): Promise<Record<string, unknown>> {
    const before = this.results.length;
    this.transport.write({
      type: "user",
      ...(opts.uuid ? { uuid: opts.uuid } : {}),
      ...(opts.priority ? { priority: opts.priority } : {}),
      ...(opts._handoff ? { _handoff: opts._handoff } : {}),
      ...(opts._brief ? { _brief: opts._brief } : {}),
      message: { role: "user", content },
    });
    await waitFor(() => this.results.length > before);
    return this.results[this.results.length - 1];
  }

  async control(
    subtype: string,
    fields: Record<string, unknown> = {},
    requestId = `ctrl-${Math.random().toString(36).slice(2)}`,
  ): Promise<Record<string, unknown>> {
    this.transport.write({
      type: "control_request",
      request_id: requestId,
      request: { subtype, ...fields },
    });
    await waitFor(() =>
      this.stream.some(
        (m) =>
          m.type === "control_response" &&
          (m.response as Record<string, unknown> | undefined)?.request_id === requestId,
      ),
    );
    const msg = this.stream.findLast(
      (m) =>
        m.type === "control_response" &&
        (m.response as Record<string, unknown> | undefined)?.request_id === requestId,
    )!;
    return msg.response as Record<string, unknown>;
  }
}

const FAST_TIMINGS: AgyTransportTimings = {
  idleForMs: 5_000,
  botIdleForMs: 80,
  maxLiveProcesses: 2,
  cancelGraceMs: 40,
  bgTaskPollIntervalMs: 20,
  bgBlockIdleFlushDelayMs: 35,
  subagentPollIntervalMs: 20,
  subagentIdlePollsToStop: 2,
  subagentMissingPollsToStop: 4,
  fallbackTranscriptRetryDelayMs: 15,
  swarmPollIntervalMs: 25,
};

function defaultAgent(
  reply = "Done.",
  opts: { sessionId?: string; resumes?: boolean } = {},
): FakeAgentHandler {
  const sid = opts.sessionId ?? "agy-1";
  return (_agent, method) => {
    switch (method) {
      case "initialize":
        return { protocolVersion: 1 };
      case "session/new":
        return { sessionId: sid };
      case "session/resume":
        if (opts.resumes === false) {
          throw Object.assign(new Error("no such session"), { code: -32000 });
        }
        return {};
      case "session/set_config_option":
      case "session/set_mode":
        return {};
      case "session/prompt":
        if (reply) {
          _agent.say(sid, {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: reply },
          });
        }
        return { stopReason: "end_turn" };
      default:
        return {};
    }
  };
}

// --- Tests -------------------------------------------------------------------

describe("AgyTransport & plugin integration", () => {
  let root: string;
  let cwd: string;
  let brainDir: string;

  beforeEach(() => {
    root = mkdtempSync(join(tmpdir(), "baocode-agy-transport-"));
    cwd = join(root, "project");
    brainDir = join(root, "brain");
    mkdirSync(cwd, { recursive: true });
    mkdirSync(brainDir, { recursive: true });
    AgyTransport.resetCachedCommands();
    SwarmWatcher.clearDiskCache();
  });

  afterEach(async () => {
    for (const t of new Set(AgyTransport.running.values())) {
      await t.end();
    }
    AgyTransport.running.clear();
    rmSync(root, { recursive: true, force: true });
  });

  test("handshake, streaming text/thought, unsigned thought exclusion, tool calls, and sync marker", async () => {
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            agent.say(sid, {
              sessionUpdate: "agent_thought_chunk",
              content: { type: "text", text: "secret thought" },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "call 1",
              name: "run_command",
              kind: "execute",
              status: "pending",
              rawInput: { CommandLine: "ls", toolSummary: "List files" },
            });
            const ans = (await agent.ask("session/request_permission", {
              sessionId: sid,
              toolCall: { toolCallId: "call 1" },
              options: [
                { optionId: "allow", kind: "allow_once", name: "Allow" },
                { optionId: "deny", kind: "reject_once", name: "Deny" },
              ],
            })) as { outcome: { optionId?: string } };
            const ok = ans.outcome.optionId === "allow";
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "call 1",
              status: ok ? "completed" : "failed",
              content: [{ type: "content", content: { text: ok ? "a.txt" : "denied" } }],
            });
            agent.say(sid, {
              sessionUpdate: "user_message_chunk",
              content: { type: "text", text: "ignored replay" },
            });
            agent.say(sid, {
              sessionUpdate: "config_option_update",
              configOptions: [
                { id: "model", currentValue: "gemini-3.8-flash" },
                { id: "thought_level", currentValue: "medium" },
              ],
            });
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Done." },
            });
            return { stopReason: "end_turn", usage: { inputTokens: 12, outputTokens: 3 } };
          }
          return defaultAgent("")(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, store, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      model: "gemini-3.8-flash",
      effort: "high",
    });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const initResp = await kernel.control("initialize");
    expect(initResp.subtype).toBe("success");
    const initPayload = initResp.response as { commands: Array<{ name: string }>; current_permission_mode: string };
    expect(initPayload.commands.some((c) => c.name === "swarm")).toBe(true);
    expect(initPayload.commands.some((c) => c.name === "compact")).toBe(true);
    expect(initPayload.current_permission_mode).toBe("default");

    const result = await kernel.send("list files", { uuid: "u1" });
    expect(result.subtype).toBe("success");
    expect(result.is_error).toBe(false);
    expect((result.usage as { input_tokens: number; output_tokens: number }).input_tokens).toBe(12);
    expect((result.usage as { output_tokens: number }).output_tokens).toBe(3);

    const agent = runtime.started[0];
    expect(agent.requests.slice(0, 2).map((r) => r.method)).toEqual([
      "initialize",
      "session/new",
    ]);
    expect(agent.requests[0].params).toEqual(AGY_HELLO);
    const opts = agent.requests
      .filter((r) => r.method === "session/set_config_option")
      .map((r) => `${r.params.configId}=${r.params.value}`);
    expect(opts).toEqual(["model=gemini-3.8-flash", "thought_level=high"]);

    // Live stream included unsigned thinking, but store chain excluded it.
    const streamedThinking = stream.find(
      (m) =>
        m.type === "assistant" &&
        Array.isArray((m.message as { content: unknown[] }).content) &&
        ((m.message as { content: Array<{ type: string }> }).content[0]?.type === "thinking"),
    );
    expect(streamedThinking).toBeDefined();
    expect(
      (((streamedThinking!.message as { content: Array<{ signature: string }> }).content[0])).signature,
    ).toBe("");

    const persistedBlocks = store.chain.flatMap((e) =>
      ((e.message as { content: Array<{ type: string }> })?.content ?? []).map(
        (b) => `${e.type}:${b.type}`,
      ),
    );
    expect(persistedBlocks).toEqual([
      "user:text",
      "assistant:tool_use",
      "user:tool_result",
      "assistant:text",
    ]);

    const toolUseEntry = store.chain.find(
      (e) =>
        e.type === "assistant" &&
        (e.message as { content: Array<{ type: string }> }).content[0]?.type === "tool_use",
    )!;
    expect(((toolUseEntry.message as { id: string }).id).startsWith("msg_agy_")).toBe(true);
    expect(
      ((toolUseEntry.message as { content: Array<{ id: string }> }).content[0]).id,
    ).toBe("toolu_agy_call_1");

    const sync = store.extras.findLast((e) => e.type === AGY_SYNC_TYPE)!;
    expect(sync.agySessionId).toBe("agy-1");
    expect(sync.syncedUuid).toBe(store.chain[store.chain.length - 1].uuid);

    // config_option_update updated effort.
    const settings = (await kernel.control("get_settings")).response as {
      applied: { model: string; effort: string };
    };
    expect(settings.applied).toEqual({ model: "gemini-3.8-flash", effort: "medium" });
  });

  test("real fake-ACP subprocess end-to-end via AgyRuntimeManager and createAntigravityKernel", async () => {
    const fakeScript = join(root, "fake-agy.ts");
    const wrapper = join(root, "fake-agy.sh");
    writeFileSync(
      fakeScript,
      `
const decoder = new TextDecoder();
let buf = "";
const send = (obj: unknown) => {
  process.stdout.write(JSON.stringify(obj) + "\\n");
};
const reader = Bun.stdin.stream().getReader();
while (true) {
  const { done, value } = await reader.read();
  if (done) break;
  buf += decoder.decode(value, { stream: true });
  let idx = buf.indexOf("\\n");
  while (idx >= 0) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    idx = buf.indexOf("\\n");
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } });
    } else if (msg.method === "session/new") {
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: {
          sessionId: "subproc-1",
          update: {
            sessionUpdate: "available_commands_update",
            availableCommands: [{ name: "custom", description: "Custom cmd" }],
          },
        },
      });
      send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "subproc-1" } });
    } else if (msg.method === "session/set_config_option" || msg.method === "session/set_mode") {
      send({ jsonrpc: "2.0", id: msg.id, result: {} });
    } else if (msg.method === "session/prompt") {
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: {
          sessionId: msg.params.sessionId,
          update: {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: "Hello from real subprocess!" },
          },
        },
      });
      send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
    }
  }
}
`,
      "utf8",
    );
    writeFileSync(
      wrapper,
      `#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "1.9.0-test"
  exit 0
fi
exec "${process.execPath}" run "${fakeScript}" "$@"
`,
      "utf8",
    );
    chmodSync(wrapper, 0o755);

    const { host, ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      model: "gemini-3.8-flash",
      config: { binaryPath: wrapper, autoWarm: false },
    });
    const kernelDef = createAntigravityKernel({
      runtimeOptions: {
        root: join(root, "agy-root"),
        adoptLegacy: false,
        autoWarm: false,
        binaryPath: wrapper,
        probeCredential: async () => null,
      },
      timings: FAST_TIMINGS,
    });
    const health = await kernelDef.checkHealth!(host);
    expect(health.status).toBe("ready");
    expect(health.version).toBe("1.9.0");

    const session = (await kernelDef.createSession(ctx)) as AgyTransport;
    const harness = new KernelHarness(session, stream, onStream);
    const res = await harness.send("ping", { uuid: "sub-u1" });
    expect(res.subtype).toBe("success");
    expect(res.is_error).toBe(false);

    const assistantText = stream.find(
      (m) =>
        m.type === "assistant" &&
        ((m.message as { content: Array<{ type: string; text?: string }> }).content[0]?.type === "text"),
    );
    expect(
      ((assistantText!.message as { content: Array<{ text: string }> }).content[0]).text,
    ).toBe("Hello from real subprocess!");

    const cmdsChanged = stream.find(
      (m) => m.type === "system" && m.subtype === "commands_changed",
    );
    expect(cmdsChanged).toBeDefined();

    await kernelDef.shutdown!();
    expect(session.isClosed).toBe(true);
    expect(AgyTransport.running.size).toBe(0);
    // Reference AgyRuntimeManager so test verifies class compatibility.
    expect(typeof AgyRuntimeManager).toBe("function");
  });

  test("MCP server pass-through, local SDK loopback bridge, _noteMcpResult, and mcp_status", async () => {
    const mcpCalls: Array<{
      server: string;
      message: Record<string, unknown>;
      instanceId?: string;
    }> = [];
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const created = agent.requests.find((r) => r.method === "session/new")!;
            const servers = created.params.mcpServers as Array<{
              type: string;
              name: string;
              url: string;
              headers: Array<{ name: string; value: string }>;
            }>;
            expect(servers.find((s) => s.name === "host-mcp")).toEqual({
              type: "http",
              name: "host-mcp",
              url: "http://127.0.0.1:9999/mcp",
              headers: [{ name: "Authorization", value: "Bearer host-tok" }],
            });
            const localSrv = servers.find((s) => s.name === "baocode")!;
            expect(localSrv.type).toBe("http");
            expect(localSrv.headers[0].name).toBe("Authorization");

            // Unauthorized request gets 404.
            const unauth = await fetch(localSrv.url, { method: "POST", body: "{}" });
            expect(unauth.status).toBe(404);

            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "call_m",
              name: "mcp_baocode_browser_open",
              kind: "other",
              status: "in_progress",
              rawInput: { url: "https://example.com" },
            });
            const resp = await fetch(localSrv.url, {
              method: "POST",
              headers: {
                "content-type": "application/json",
                Authorization: localSrv.headers[0].value,
              },
              body: JSON.stringify({
                jsonrpc: "2.0",
                id: 4,
                method: "tools/call",
                params: {
                  _meta: { "antigravity.google/conversation_id": sid },
                  name: "browser_open",
                  arguments: { url: "https://example.com" },
                },
              }),
            });
            expect(resp.status).toBe(200);
            const body = (await resp.json()) as { result: { content: Array<{ text: string }> } };
            expect(body.result.content[0].text).toBe("page opened");

            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "call_m",
              status: "completed",
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      mcpServers: [
        {
          name: "host-mcp",
          type: "http",
          url: "http://127.0.0.1:9999/mcp",
          headers: { Authorization: "Bearer host-tok" },
        },
      ],
      sdkServers: ["baocode"],
      onMcpCall: async (server, message, instanceId) => {
        mcpCalls.push({ server, message, instanceId });
        return {
          jsonrpc: "2.0",
          id: message.id,
          result: { content: [{ type: "text", text: "page opened" }] },
        };
      },
    });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const status = (await kernel.control("mcp_status")).response as { mcpServers: unknown[] };
    expect(status.mcpServers).toEqual([]);

    await kernel.send("open");
    expect(mcpCalls.length).toBe(1);
    expect(mcpCalls[0].instanceId).toBe(ctx.instanceId);
    const toolResult = stream.findLast(
      (m) =>
        m.type === "user" &&
        m.isReplay !== true &&
        ((m.message as { content: Array<{ type: string }> }).content[0]?.type === "tool_result"),
    )!;
    const block = (toolResult.message as { content: Array<{ tool_use_id: string; content: string }> }).content[0];
    expect(block.tool_use_id).toBe("toolu_agy_call_m");
    expect(block.content).toBe("page opened");
  });

  test("ForeignBrief injection, ownPrompt, brief diff note on subsequent turn, and autoMemoryDir auto-allow", async () => {
    const memoryDir = join(root, "memory");
    mkdirSync(memoryDir, { recursive: true });
    let memPermReply: unknown;
    let projPermAsked = false;

    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            if (agent.requests.filter((r) => r.method === "session/prompt").length === 1) {
              memPermReply = await agent.ask("session/request_permission", {
                sessionId: sid,
                toolCall: {
                  toolCallId: "mem-1",
                  name: "write_file",
                  kind: "edit",
                  rawInput: { Path: join(memoryDir, "prefs.md"), Content: "hi" },
                },
                options: [{ optionId: "allow", kind: "allow_once" }],
              });
              await agent.ask("session/request_permission", {
                sessionId: sid,
                toolCall: {
                  toolCallId: "proj-1",
                  name: "write_file",
                  kind: "edit",
                  rawInput: { Path: join(cwd, "app.ts"), Content: "x" },
                },
                options: [{ optionId: "allow", kind: "allow_once" }],
              });
            }
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      brief: {
        instructions: "Extra instructions.",
        files: [
          { path: join(cwd, "CLAUDE.md"), type: "project", text: "## CLAUDE.md\nAlways test." },
        ],
        skills: [
          { name: "deploy", text: "- deploy: Ship to prod (/skills/deploy/SKILL.md)" },
        ],
        autoMemoryDir: memoryDir,
      },
    });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream, {
      onControlRequest: (req) => {
        if (req.subtype === "can_use_tool") {
          projPermAsked = true;
          return { behavior: "allow" };
        }
        return undefined;
      },
    });

    const init = (await kernel.control("initialize")).response as {
      commands: Array<{ name: string; builtin: boolean; description: string }>;
    };
    const deployCmd = init.commands.find((c) => c.name === "deploy");
    expect(deployCmd).toEqual({
      name: "deploy",
      builtin: false,
      description: "Ship to prod",
      argumentHint: "",
    });

    await kernel.send("first");
    const newParams = runtime.started[0].requests.find((r) => r.method === "session/new")!.params;
    const append = (
      ((newParams._meta as Record<string, unknown>).antigravity as Record<string, unknown>)
        .systemPrompt as { append: string }
    ).append;
    expect(append).toContain(DEFAULT_APPENDED_SYSTEM_PROMPT);
    expect(append).toContain("Extra instructions.");
    expect(append).toContain("Always test.");
    expect(append).toContain("- deploy: Ship to prod");
    expect((memPermReply as { outcome: { optionId: string } }).outcome.optionId).toBe("allow");
    expect(projPermAsked).toBe(true);
    expect(kernel.asked.length).toBe(1);

    // Update brief on subsequent turn -> diff note injected.
    await kernel.send("second", {
      _brief: {
        files: [
          { path: join(cwd, "CLAUDE.md"), type: "project", text: "## CLAUDE.md\nAlways test twice." },
        ],
        skills: [
          { name: "deploy", text: "- deploy: Ship to prod (/skills/deploy/SKILL.md)" },
          { name: "lint", text: "- lint: Run linter (/skills/lint/SKILL.md)" },
        ],
      },
    });
    const prompt2 = runtime.started[0].requests.filter((r) => r.method === "session/prompt")[1]
      .params.prompt as Array<{ text: string }>;
    expect(prompt2[0].text).toContain("Always test twice.");
    expect(prompt2[0].text).toContain("- lint: Run linter");

    // ownPrompt omits default coding prompt and project CLAUDE.md.
    const ownCtx = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "own-sess-1",
      brief: {
        ownPrompt: true,
        instructions: "You are a bot.",
        files: [{ path: join(cwd, "CLAUDE.md"), type: "project", text: "SECRET" }],
        skills: [],
      },
    });
    const ownRuntime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const ownTransport = new AgyTransport(ownCtx.ctx, {
      runtime: ownRuntime,
      timings: FAST_TIMINGS,
    });
    await new KernelHarness(ownTransport, ownCtx.stream, ownCtx.onStream).send("hi");
    const ownAppend = (
      (
        (
          ownRuntime.started[0].requests.find((r) => r.method === "session/new")!.params
            ._meta as Record<string, unknown>
        ).antigravity as Record<string, unknown>
      ).systemPrompt as { append: string }
    ).append;
    expect(ownAppend).toContain("You are a bot.");
    expect(ownAppend).toContain("<system-reminder>");
    expect(ownAppend).not.toContain("<citing_code>");
    expect(ownAppend).not.toContain("SECRET");
  });

  test("appends skillsDirectory to appendedPrompt when not already present in brief text", async () => {
    const stagedDir = join(root, "staged-skills");
    mkdirSync(stagedDir, { recursive: true });
    const runWithBrief = async (sessionId: string, brief: Record<string, unknown>): Promise<string> => {
      const { ctx, stream, onStream } = createHostAndSessionCtx({
        root,
        cwd,
        sessionId,
        brief: brief as unknown as NonNullable<Parameters<typeof createHostAndSessionCtx>[0]["brief"]>,
      });
      const runtime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
      const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
      await new KernelHarness(transport, stream, onStream).send("hi");
      transport.close();
      return (
        (
          (
            runtime.started[0].requests.find((r) => r.method === "session/new")!.params
              ._meta as Record<string, unknown>
          ).antigravity as Record<string, unknown>
        ).systemPrompt as { append: string }
      ).append;
    };

    const fromText = await runWithBrief("sd-1", {
      text: `# Skills\n- deploy: Ship (${join(stagedDir, "deploy", "SKILL.md")})`,
      files: [],
      skills: [],
      skillsDirectory: stagedDir,
    });
    expect(fromText).toContain(`Skills directory: ${stagedDir}`);

    const alreadyListed = await runWithBrief("sd-2", {
      text: `# Skills\nSkills directory: ${stagedDir}\n- deploy: Ship`,
      files: [],
      skills: [],
      skillsDirectory: stagedDir,
    });
    expect(alreadyListed.split(stagedDir).length - 1).toBe(1);

    const onlyDir = await runWithBrief("sd-3", {
      files: [],
      skills: [],
      skillsDirectory: stagedDir,
    });
    expect(onlyDir).toContain(`# Skills\nSkills directory: ${stagedDir}`);

    const dotAndExt = await runWithBrief("sd-4", {
      text: `# Skills\n- foo: desc (${join(stagedDir, ".claude", "skills", "foo", "SKILL.md")})\nBackup: ${stagedDir}.bak`,
      files: [],
      skills: [],
      skillsDirectory: stagedDir,
    });
    expect(dotAndExt).toContain(`Skills directory: ${stagedDir}`);

    const sentenceEnd = await runWithBrief("sd-5", {
      text: `Skills live in ${stagedDir}.`,
      files: [],
      skills: [],
      skillsDirectory: stagedDir,
    });
    expect(sentenceEnd.split(stagedDir).length - 1).toBe(1);
  });

  test("exposes disable-model-invocation skills and commands via brief.commands without advertising them in systemPrompt, and expands slash calls", async () => {
    const releaseDir = join(root, "skills", "release");
    const releaseSkill = join(releaseDir, "SKILL.md");
    mkdirSync(releaseDir, { recursive: true });
    writeFileSync(
      releaseSkill,
      [
        "---",
        "name: release",
        "description: Cut a release",
        "disable-model-invocation: true",
        "argument-hint: <version> <note>",
        "---",
        "Skill dir: ${CLAUDE_SKILL_DIR}",
        "Plugin root: ${CLAUDE_PLUGIN_ROOT}",
        "Version: $1, Note: $2, All: $ARGUMENTS",
      ].join("\n"),
    );

    const reviewCmdFile = join(root, "commands", "review.md");
    mkdirSync(join(root, "commands"), { recursive: true });
    writeFileSync(
      reviewCmdFile,
      [
        "---",
        "description: Review current diff",
        "---",
        "Inspect the git diff carefully.",
      ].join("\n"),
    );

    const runtime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "manual-skill-1",
      brief: {
        files: [],
        skills: [
          {
            name: "model-only",
            text: "- model-only: Internal helper (/skills/model-only/SKILL.md)",
          },
        ],
        commands: [
          {
            name: "release",
            description: "Cut a release",
            path: releaseSkill,
            argumentHint: "<version> <note>",
            isSkill: true,
            pluginRoot: "/plugins/rel",
          },
          {
            name: "review",
            description: "Review current diff",
            path: reviewCmdFile,
            isSkill: false,
          },
          {
            name: "missing",
            description: "Fallback when file is absent",
            path: join(root, "skills", "missing", "SKILL.md"),
            isSkill: true,
          },
          {
            name: "plan",
            description: "Should not shadow builtin /plan",
            path: releaseSkill,
            isSkill: true,
          },
        ],
      },
    });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const init = (await kernel.control("initialize")).response as {
      commands: Array<{
        name: string;
        builtin: boolean;
        description: string;
        argumentHint: string;
      }>;
    };
    expect(init.commands.find((c) => c.name === "release")).toEqual({
      name: "release",
      builtin: false,
      description: "Cut a release",
      argumentHint: "<version> <note>",
    });
    expect(init.commands.find((c) => c.name === "review")).toEqual({
      name: "review",
      builtin: false,
      description: "Review current diff",
      argumentHint: "",
    });
    // user-invocable: false skills in brief.skills alone do not show up when brief.commands is present.
    expect(init.commands.find((c) => c.name === "model-only")).toBeUndefined();
    // Builtin commands are not shadowed by brief.commands.
    expect(init.commands.find((c) => c.name === "plan")?.builtin).toBe(true);

    // Invoke disable-model-invocation skill with quoted args.
    await kernel.send('/release v2.0 "hotfix build"');
    const newParams = runtime.started[0].requests.find(
      (r) => r.method === "session/new",
    )!.params;
    const append = (
      ((newParams._meta as Record<string, unknown>).antigravity as Record<
        string,
        unknown
      >).systemPrompt as { append: string }
    ).append;
    expect(append).toContain("model-only");
    expect(append).not.toContain("Cut a release");
    expect(append).not.toContain(releaseSkill);

    const prompts = runtime.started[0].requests
      .filter((r) => r.method === "session/prompt")
      .map((r) => r.params.prompt as Array<{ text: string }>);
    expect(prompts[0]![0]!.text).toContain(`Base directory for this skill: ${releaseDir}`);
    expect(prompts[0]![0]!.text).toContain(`Skill dir: ${releaseDir}`);
    expect(prompts[0]![0]!.text).toContain("Plugin root: /plugins/rel");
    expect(prompts[0]![0]!.text).toContain('Version: v2.0, Note: hotfix build, All: v2.0 "hotfix build"');
    expect(prompts[0]![0]!.text).not.toContain("disable-model-invocation");

    // Non-skill command expands body without skill base-dir prefix and appends ARGUMENTS when no placeholder exists.
    await kernel.send("/review main");
    const promptsAfterReview = runtime.started[0].requests
      .filter((r) => r.method === "session/prompt")
      .map((r) => r.params.prompt as Array<{ text: string }>);
    expect(promptsAfterReview[1]![0]!.text).toBe(
      "Inspect the git diff carefully.\n\nARGUMENTS: main",
    );

    // Missing file falls back cleanly to path pointer.
    await kernel.send("/missing extra");
    const promptsAfterMissing = runtime.started[0].requests
      .filter((r) => r.method === "session/prompt")
      .map((r) => r.params.prompt as Array<{ text: string }>);
    expect(promptsAfterMissing[2]![0]!.text).toContain(
      `Follow the instructions in ${join(root, "skills", "missing", "SKILL.md")} for /missing.`,
    );
    expect(promptsAfterMissing[2]![0]!.text).toContain("ARGUMENTS: extra");

    // Updating _brief with new commands emits commands_changed without leaking them into system/diff prompt.
    const beforeChanged = stream.filter(
      (m) => m.type === "system" && m.subtype === "commands_changed",
    ).length;
    await kernel.send("plain follow-up", {
      _brief: {
        files: [],
        skills: [
          {
            name: "model-only",
            text: "- model-only: Internal helper (/skills/model-only/SKILL.md)",
          },
        ],
        commands: [
          {
            name: "release",
            description: "Cut a release",
            path: releaseSkill,
            argumentHint: "<version> <note>",
            isSkill: true,
          },
          {
            name: "hotfix",
            description: "Emergency fix",
            path: reviewCmdFile,
            isSkill: false,
          },
        ],
      },
    });
    const changedEvents = stream.filter(
      (m) => m.type === "system" && m.subtype === "commands_changed",
    );
    expect(changedEvents.length).toBeGreaterThan(beforeChanged);
    const latestCmds = changedEvents[changedEvents.length - 1]!.commands as Array<{
      name: string;
    }>;
    expect(latestCmds.some((c) => c.name === "hotfix")).toBe(true);
    expect(latestCmds.some((c) => c.name === "review")).toBe(false);

    // Dotted/underscore names expand, and bodies starting with `/compact` are not re-parsed by acpPrompt.
    const slashBodyFile = join(root, "commands", "_v1.2.md");
    writeFileSync(slashBodyFile, "/compact keep this literal");
    await kernel.sendContent(
      [
        { type: "text", text: "<system-reminder>keep-me</system-reminder>" },
        { type: "text", text: "/_v1.2" },
      ],
      { _brief: { files: [], skills: [{ name: "model-only", text: "- model-only: Internal helper (/skills/model-only/SKILL.md)" }], commands: [{ name: "_v1.2", path: slashBodyFile, isSkill: false }] } },
    );
    const literalBlocks = runtime.started[0].requests
      .filter((r) => r.method === "session/prompt")
      .at(-1)!.params.prompt as Array<{ text: string }>;
    expect(literalBlocks.map((b) => b.text)).toEqual([
      "<system-reminder>keep-me</system-reminder>",
      "/compact keep this literal",
    ]);

    // Remote workspace skips local readFileSync even when a local file exists at command.path.
    const rRuntime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const r = createHostAndSessionCtx({
      root, cwd, sessionId: "remote-slash-1",
      mcpServers: [{ name: "remote", type: "http", url: "http://127.0.0.1:1/mcp" }],
      brief: { files: [], skills: [], commands: [{ name: "review", path: reviewCmdFile, isSkill: false }] },
    });
    r.ctx.workspace = { ...r.ctx.workspace, tools: [] };
    const rTransport = new AgyTransport(r.ctx, { runtime: rRuntime, timings: FAST_TIMINGS });
    await new KernelHarness(rTransport, r.stream, r.onStream).send("/review main");
    const rPrompt = (rRuntime.started[0].requests.find((req) => req.method === "session/prompt")!.params.prompt as Array<{ text: string }>)[0]!.text;
    expect(rPrompt).toContain(`Follow the instructions in ${reviewCmdFile} for /review.`);
    expect(rPrompt).not.toContain("Inspect the git diff carefully.");
    rTransport.close();

    transport.close();
  });

  test("AskUserQuestion elicitation, permissions, hooks, updatedPermissions, and approvesAll bot mode", async () => {
    let elicitResult: unknown;
    let perm2Result: unknown;
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "q_1",
              name: "ask_question",
              kind: "other",
              status: "in_progress",
              rawInput: {
                questions: [{ question: "Color?", options: ["Red", "Blue"], is_multi_select: false }],
              },
            });
            elicitResult = await agent.ask("elicitation/create", {
              sessionId: sid,
              toolCallId: "q_1",
              requestedSchema: {
                type: "object",
                properties: {
                  q1: {
                    type: "string",
                    title: "Color?",
                    oneOf: [
                      { const: "1", title: "Red" },
                      { const: "2", title: "Blue" },
                    ],
                  },
                },
              },
            });
            agent.say(sid, { sessionUpdate: "tool_call_update", toolCallId: "q_1", status: "completed" });

            // Bash call granted with wildcard addRules (`echo:*`) -> second echo skips prompt.
            await agent.ask("session/request_permission", {
              sessionId: sid,
              toolCall: {
                toolCallId: "b_1",
                name: "run_command",
                kind: "execute",
                rawInput: { CommandLine: "echo one" },
              },
              options: [
                { optionId: "allow", kind: "allow_once" },
                { optionId: "deny", kind: "reject_once" },
              ],
            });
            perm2Result = await agent.ask("session/request_permission", {
              sessionId: sid,
              toolCall: {
                toolCallId: "b_2",
                name: "run_command",
                kind: "execute",
                rawInput: { CommandLine: "echo two" },
              },
              options: [
                { optionId: "allow", kind: "allow_once" },
                { optionId: "deny", kind: "reject_once" },
              ],
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream, {
      answers: { "Color?": "Blue" },
      onControlRequest: (req) => {
        if (req.subtype === "can_use_tool" && req.tool_name === "Bash") {
          return {
            behavior: "allow",
            updatedPermissions: [
              {
                type: "addRules",
                behavior: "allow",
                rules: [{ toolName: "Bash", ruleContent: "echo:*" }],
              },
            ],
          };
        }
        return undefined;
      },
    });
    await kernel.send("go");
    expect(elicitResult).toEqual({ action: "accept", content: { q1: "2" } });
    expect((perm2Result as { outcome: { optionId: string } }).outcome.optionId).toBe("allow");
    expect(kernel.asked.filter((r) => r.tool_name === "Bash")).toHaveLength(1);

    // approvesAll auto-approves tool, choice form, free-text form, and interaction_.
    const replies: Record<string, unknown> = {};
    const botRuntime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            replies.perm = await agent.ask("session/request_permission", {
              sessionId: sid,
              toolCall: { toolCallId: "t1", kind: "execute", rawInput: { CommandLine: "rm -rf /tmp/x" } },
              options: [{ optionId: "allow-1", kind: "allow_once" }],
            });
            replies.choice = await agent.ask("elicitation/create", {
              sessionId: sid,
              requestedSchema: {
                type: "object",
                properties: {
                  q1: { type: "string", title: "Pick", oneOf: [{ const: "a", title: "A" }] },
                },
              },
            });
            replies.free = await agent.ask("elicitation/create", {
              sessionId: sid,
              requestedSchema: {
                type: "object",
                properties: { note: { type: "string", title: "Note" } },
              },
            });
            replies.interaction = await agent.ask("session/request_permission", {
              sessionId: sid,
              toolCall: { toolCallId: "interaction_1", title: "Continue?" },
              options: [{ optionId: "yes", name: "Yes" }],
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
    );
    const bot = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "bot-1",
      approvesAll: true,
    });
    const botTransport = new AgyTransport(bot.ctx, {
      runtime: botRuntime,
      timings: FAST_TIMINGS,
    });
    const botKernel = new KernelHarness(botTransport, bot.stream, bot.onStream);
    await botKernel.send("auto");
    expect(botKernel.asked).toHaveLength(0);
    expect(replies.perm).toEqual({ outcome: { outcome: "selected", optionId: "allow-1" } });
    expect(replies.choice).toEqual({ action: "accept", content: { q1: "a" } });
    expect(replies.free).toEqual({ action: "accept", content: { note: "你来决定" } });
    expect(replies.interaction).toEqual({ outcome: { outcome: "selected", optionId: "yes" } });
  });

  test("steer, queue while foreground tool runs, cancel_async_message, and interrupt (no sync marker)", async () => {
    const firstPrompt = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "build") {
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Building." },
              });
              return firstPrompt.promise;
            }
            if (text === "and test") {
              firstPrompt.resolve({ stopReason: "end_turn", usage: { inputTokens: 10, outputTokens: 1 } });
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Tested." },
              });
              return { stopReason: "end_turn", usage: { inputTokens: 5, outputTokens: 2 } };
            }
            if (text === "hang") {
              return new Promise(() => {});
            }
          }
          return defaultAgent("")(agent, method, params);
        }),
    );

    const { ctx, stream, store, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn1 = kernel.send("build", { uuid: "u1" });
    await waitFor(() => stream.some((m) => m.type === "stream_event"));
    transport.write({
      type: "user",
      uuid: "u2",
      priority: "next",
      message: { role: "user", content: [{ type: "text", text: "and test" }] },
    });
    const res1 = await turn1;
    expect(kernel.results).toHaveLength(1);
    expect((res1.usage as { input_tokens: number }).input_tokens).toBe(15);
    expect(store.extras.filter((e) => e.type === AGY_SYNC_TYPE)).toHaveLength(1);

    // Queue a later message while a hanging turn runs, cancel it, then interrupt.
    const turn2 = kernel.send("hang", { uuid: "u3" });
    await waitFor(
      () =>
        runtime.started[0].requests.filter((r) => r.method === "session/prompt").length === 3,
    );
    transport.write({
      type: "user",
      uuid: "u-later",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "never run" }] },
    });
    const cancelQueued = (
      await kernel.control("cancel_async_message", { message_uuid: "u-later" })
    ).response as { cancelled: boolean };
    expect(cancelQueued.cancelled).toBe(true);
    expect(
      stream.some(
        (m) => m.type === "command_lifecycle" && m.command_uuid === "u-later" && m.state === "cancelled",
      ),
    ).toBe(true);

    await kernel.control("interrupt");
    const res2 = await turn2;
    expect(res2.subtype).toBe("error_during_execution");
    expect(res2.is_error).toBe(false);
    // Agent ignored cancel -> connection dropped after cancelGraceMs.
    expect(runtime.started[0].ended).toBe(true);
    expect(
      runtime.started[0].requests.some((r) => r.method === "session/cancel"),
    ).toBe(true);
    // No new sync marker emitted for interrupted turn.
    expect(store.extras.filter((e) => e.type === AGY_SYNC_TYPE)).toHaveLength(1);
  });

  test("plan mode sync, bare /plan, plan presentation (ExitPlanMode), and Edit diff offset", async () => {
    const planFile = join(brainDir, "agy-plan", "implementation_plan.md");
    const walkthroughFile = join(brainDir, "agy-plan", "walkthrough.md");
    const codeFile = join(cwd, "a.txt");
    writeFileSync(codeFile, "zero\none\n2\nthree\nfour", "utf8");
    let turnNum = 0;

    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") {
            return { sessionId: "agy-plan", modes: { currentModeId: "default" } };
          }
          if (method === "session/set_mode") {
            agent.say("agy-plan", {
              sessionUpdate: "current_mode_update",
              currentModeId: params.modeId,
            });
            return {};
          }
          if (method === "session/prompt") {
            turnNum++;
            const sid = String(params.sessionId);
            if (turnNum === 1) {
              mkdirSync(dirname(planFile), { recursive: true });
              writeFileSync(planFile, "# Plan\n- Step 1\n", "utf8");
              // Brain artifact edit is auto-allowed without prompting or hooks.
              await agent.ask("session/request_permission", {
                sessionId: sid,
                toolCall: {
                  toolCallId: "plan-w",
                  name: "write_file",
                  kind: "edit",
                  rawInput: {
                    Path: planFile,
                    Content: "# Plan\n- Step 1\n",
                    ArtifactMetadata: { RequestFeedback: true },
                  },
                },
                options: [{ optionId: "allow", kind: "allow_once" }],
              });
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "plan-w",
                status: "completed",
              });
              // Non-plan artifact should NOT trigger ExitPlanMode.
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "wt",
                name: "write_file",
                kind: "edit",
                status: "completed",
                rawInput: { Path: walkthroughFile, Content: "# Walkthrough" },
              });
              // TodoWrite via ACP plan notification.
              agent.say(sid, {
                sessionUpdate: "plan",
                entries: [{ content: "Do thing", status: "in_progress" }],
              });
              // Edit diff with line offset from disk.
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "ed-1",
                kind: "edit",
                status: "completed",
                content: [
                  {
                    type: "diff",
                    path: codeFile,
                    oldText: "one\ntwo\nthree",
                    newText: "one\n2\nthree",
                  },
                ],
              });
            }
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-plan" })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      permissionMode: "acceptEdits",
    });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    await kernel.control("initialize", {
      hooks: { PreToolUse: [{ matcher: ".*", hookCallbackIds: ["h1"] }] },
    });

    // Bare /plan switches locally without starting ACP.
    await kernel.send("/plan");
    expect(runtime.started).toHaveLength(0);
    expect(
      stream.some((m) => m.type === "system" && m.subtype === "status" && m.permissionMode === "plan"),
    ).toBe(true);

    await kernel.send("design feature");
    const agent = runtime.started[0];
    expect(agent.requests.some((r) => r.method === "session/set_mode" && r.params.modeId === "plan")).toBe(true);
    // Brain artifact did NOT ask for permission or invoke PreToolUse hook.
    expect(kernel.asked.filter((r) => r.subtype === "hook_callback")).toHaveLength(0);
    expect(kernel.asked.filter((r) => r.tool_name === "Write")).toHaveLength(0);
    // ExitPlanMode synthesized and asked via can_use_tool.
    const exitPlanAsk = kernel.asked.find((r) => r.tool_name === "ExitPlanMode")!;
    expect(exitPlanAsk).toBeDefined();
    expect((exitPlanAsk.input as { planFilePath: string; plan: string }).planFilePath).toBe(planFile);
    expect((exitPlanAsk.input as { plan: string }).plan).toBe("# Plan\n- Step 1\n");

    // TodoWrite emitted.
    expect(
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ name?: string }> }).content[0]?.name === "TodoWrite"),
      ),
    ).toBe(true);

    // Edit structuredPatch starts at line 2 (from disk fileText).
    const editResult = stream.find(
      (m) =>
        m.type === "user" &&
        m.tool_use_result &&
        (m.tool_use_result as { filePath?: string }).filePath === codeFile,
    )!;
    const patch = (
      (editResult.tool_use_result as { structuredPatch: Array<{ oldStart: number }> })
        .structuredPatch
    )[0];
    expect(patch.oldStart).toBe(2);

    // Inbound current_mode_update restores prior non-plan mode (`acceptEdits`).
    agent.say("agy-plan", { sessionUpdate: "current_mode_update", currentModeId: "default" });
    expect(
      stream.some(
        (m) => m.type === "system" && m.subtype === "status" && m.permissionMode === "acceptEdits",
      ),
    ).toBe(true);
  });

  test("botIdleFor and maxLiveProcesses LRU eviction", async () => {
    // maxLiveProcesses = 2 evicts oldest idle transport when 3rd starts.
    const lruRuntime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const c1 = createHostAndSessionCtx({ root, cwd, sessionId: "lru-1" });
    const c2 = createHostAndSessionCtx({ root, cwd, sessionId: "lru-2" });
    const c3 = createHostAndSessionCtx({ root, cwd, sessionId: "lru-3" });
    const t1 = new AgyTransport(c1.ctx, { runtime: lruRuntime, timings: { ...FAST_TIMINGS, idleForMs: 60_000 } });
    const t2 = new AgyTransport(c2.ctx, { runtime: lruRuntime, timings: { ...FAST_TIMINGS, idleForMs: 60_000 } });
    const t3 = new AgyTransport(c3.ctx, { runtime: lruRuntime, timings: { ...FAST_TIMINGS, idleForMs: 60_000 } });
    await new KernelHarness(t1, c1.stream, c1.onStream).send("1");
    await new Promise((r) => setTimeout(r, 15));
    await new KernelHarness(t2, c2.stream, c2.onStream).send("2");
    await new Promise((r) => setTimeout(r, 15));
    await new KernelHarness(t3, c3.stream, c3.onStream).send("3");
    expect(t1.hasActiveConnection).toBe(false);
    expect(t2.hasActiveConnection).toBe(true);
    expect(t3.hasActiveConnection).toBe(true);

    // botIdleFor drops idle bot connection quickly.
    const botCtx = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "bot-idle",
      approvesAll: true,
    });
    const botRt = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const botT = new AgyTransport(botCtx.ctx, { runtime: botRt, timings: FAST_TIMINGS });
    await new KernelHarness(botT, botCtx.stream, botCtx.onStream).send("hi");
    expect(botT.hasActiveConnection).toBe(true);
    await waitFor(() => !botT.hasActiveConnection);
  });

  test("subagent transcript polling, background command polling, and search_web fallback", async () => {
    const convId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";
    const subFile = join(brainDir, convId, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(subFile), { recursive: true });
    writeFileSync(
      subFile,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        created_at: "2026-12-04T08:37:43Z",
        model: "gemini-4-hydrogen",
        input_tokens: 100,
        cache_read_tokens: 200,
        output_tokens: 50,
        tool_calls: [{ name: "read_file", args: { Path: "/p/a.ts" } }],
      })}\n`,
      "utf8",
    );

    const logFile = join(root, "bg.log");
    const mainLog = join(brainDir, "agy-bg", ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(mainLog), { recursive: true });
    writeFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        tool_calls: [
          { name: "search_web", args: { query: "bun runtime" } },
          { name: "run_command", args: { CommandLine: "sleep 1" } },
        ],
      })}\n${JSON.stringify({
        step_index: 2,
        type: "GENERIC",
        status: "DONE",
        content: 'The search for "bun runtime" returned the following summary:\nFast JS runtime.\n\nSources:\n[1] [bun.sh](https://bun.sh)\n',
      })}\n`,
      "utf8",
    );

    const bgFinish = deferred<void>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            // Subagent launch
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "sub_1",
              name: "invoke_subagent",
              kind: "other",
              status: "completed",
              rawInput: { Role: "Reader", Prompt: "Check files" },
              content: [{ type: "content", content: { text: `Started conversationId: ${convId}` } }],
            });
            // Child call forwarded by subagent must NOT split main text or persist.
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Part 1 " },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: `${convId}:child-1`,
              name: "read_file",
              kind: "read",
              status: "completed",
              rawInput: { Path: "/p/x.ts" },
            });
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Part 2" },
            });
            // search_web with empty ACP output -> main transcript fallback.
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "sw_1",
              name: "search_web",
              kind: "search",
              status: "completed",
              rawInput: { query: "bun runtime" },
            });
            // Background command detected via main transcript poll.
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "bash_bg",
              name: "run_command",
              kind: "execute",
              status: "in_progress",
              rawInput: { CommandLine: "sleep 1" },
            });
            await new Promise((r) => setTimeout(r, 5));
            appendFileSync(
              mainLog,
              `${JSON.stringify({
                step_index: 3,
                type: "GENERIC",
                status: "RUNNING",
                content: `background task with task id: agy-bg/task-1\nTask logs are available at: ${pathToFileURL(logFile).href}\n`,
              })}\n`,
              "utf8",
            );
            await bgFinish.promise;
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "bash_bg",
              status: "completed",
              content: [{ type: "content", content: { text: "bg finished" } }],
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-bg" })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, store, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    const turn = kernel.send("run both");

    await waitFor(() =>
      stream.some(
        (m) => m.type === "system" && m.subtype === "task_started" && m.task_type === "local_bash",
      ),
    );
    bgFinish.resolve();
    await turn;

    // Coordinator streaming text stayed in one block despite child tool call.
    const textEntries = store.chain.filter(
      (e) =>
        e.type === "assistant" &&
        (e.message as { content: Array<{ type: string }> }).content[0]?.type === "text",
    );
    expect(textEntries).toHaveLength(1);
    expect(
      ((textEntries[0].message as { content: Array<{ text: string }> }).content[0]).text,
    ).toBe("Part 1 Part 2");
    // Child tool call routed with parent_tool_use_id and NOT persisted to store.chain.
    expect(
      stream.some((m) => m.type === "assistant" && m.parent_tool_use_id === "toolu_agy_sub_1"),
    ).toBe(true);
    expect(store.chain.some((e) => e.parent_tool_use_id === "toolu_agy_sub_1")).toBe(false);

    // search_web recovered from main transcript with Links JSON line.
    const swResult = stream.find(
      (m) =>
        m.type === "user" &&
        ((m.message as { content: Array<{ tool_use_id?: string }> }).content[0]?.tool_use_id ===
          "toolu_agy_sw_1"),
    )!;
    expect(
      ((swResult.message as { content: Array<{ content: string }> }).content[0]).content,
    ).toContain("https://bun.sh");

    // Background command persisted <task-notification> XML on completion.
    expect(
      store.chain.some(
        (e) =>
          e.type === "user" &&
          String((e.message as { content: Array<{ text?: string }> }).content[0]?.text ?? "").includes(
            "<task-notification>",
          ),
      ),
    ).toBe(true);

    // Subagent transcript & usage emitted; appending completion auto-stops watcher.
    await waitFor(() =>
      stream.some((m) => m.type === "system" && m.subtype === "subagent_transcript"),
    );
    expect(
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "agy_subagent_usage" &&
          m.source === "subagent" &&
          m.input_tokens === 100,
      ),
    ).toBe(true);
    appendFileSync(
      subFile,
      `${JSON.stringify({
        step_index: 2,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        tool_calls: [],
        content: "All good.",
      })}\n`,
      "utf8",
    );
    await waitFor(() => transport.activeSubagentWatchCount === 0);
    expect(
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_notification" &&
          m.task_id === "toolu_agy_sub_1" &&
          m.status === "completed",
      ),
    ).toBe(true);

    // MainTranscriptState incremental read & truncation reset.
    const mt = new MainTranscriptState();
    const tmpLog = join(root, "mt.jsonl");
    writeFileSync(tmpLog, `${JSON.stringify({ type: "CHECKPOINT", content: "cp1" })}\n`);
    expect(mt.syncFromFile(tmpLog)).toBe(true);
    expect(mt.effectiveCheckpoints()).toEqual(["cp1"]);
    const firstBytes = mt.totalBytesRead;
    appendFileSync(tmpLog, `${JSON.stringify({ type: "CHECKPOINT", content: "cp2" })}`);
    expect(mt.syncFromFile(tmpLog)).toBe(false);
    expect(mt.effectiveCheckpoints()).toEqual(["cp1", "cp2"]);
    expect(mt.totalBytesRead).toBeGreaterThan(firstBytes);
    writeFileSync(tmpLog, `${JSON.stringify({ type: "CHECKPOINT", content: "x" })}\n`);
    expect(mt.syncFromFile(tmpLog)).toBe(true);
    expect(mt.effectiveCheckpoints()).toEqual(["x"]);
  });

  test("Swarm watcher emits swarm_update, stop_task stops worker, restoreSwarm & readSwarmTranscript work", async () => {
    const swarmId = "agy-swarm-1";
    const workerConv = "bbbbbbbb-cccc-dddd-eeee-ffffffffffff";
    const swarmDir = join(brainDir, swarmId, ".system_generated", "swarm");
    mkdirSync(swarmDir, { recursive: true });
    writeFileSync(
      join(swarmDir, "members.json"),
      JSON.stringify({
        title: "Build",
        members: {
          coordinator: { role: "coordinator", conversation_id: swarmId },
          coder: {
            role: "worker",
            conversation_id: workerConv,
            model: "gemini-4-neon",
            status: "working",
          },
        },
      }),
      "utf8",
    );
    const workerLog = join(brainDir, workerConv, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(workerLog), { recursive: true });
    writeFileSync(
      workerLog,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        tool_calls: [{ name: "read_file", args: { Path: "/p/main.ts" } }],
      })}\n`,
      "utf8",
    );

    const runtime = new FakeRuntime(
      () => new FakeAcpTransport(defaultAgent("started", { sessionId: swarmId })),
      brainDir,
    );
    const { host, ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    await kernel.send("/swarm build it");

    await waitFor(() =>
      stream.some((m) => m.type === "system" && m.subtype === "swarm_update"),
    );
    const stopRes = (
      await kernel.control("stop_task", { task_id: "swarm-worker:coder" })
    ).response as { stopped: boolean };
    expect(stopRes.stopped).toBe(true);
    expect(
      runtime.started[0].requests.some(
        (r) => r.method === "session/cancel" && r.params.sessionId === workerConv,
      ),
    ).toBe(true);

    const kernelDef = createAntigravityKernel({
      createRuntime: () =>
        ({
          brainDir,
          home: join(root, "home"),
          root,
          version: async () => "1.5.19",
          latestVersion: async () => "1.5.19",
          install: async () => ({ version: "1.5.19" }) as never,
          start: runtime.start.bind(runtime) as never,
          warm: () => {},
          dropSpare: () => {},
          models: async () => [],
          cachedModels: null,
          signedInAccount: null,
          quota: async () => ({ groups: [], fetchedAt: new Date() }),
          cachedQuota: null,
          signIn: async () => {},
          signOut: async () => {},
          deleteSession: runtime.deleteSession.bind(runtime),
          syncCredentials: runtime.syncCredentials.bind(runtime),
          stopAll: async () => {},
          exportLocalCredentials: async () => null,
          getStatus: async (): Promise<PluginStatusPanel> => ({ cards: [] }),
        }) satisfies AntigravityRuntimeLike,
    });
    const restored = await kernelDef.restoreSwarm!(host, {
      sessionId: "any",
      remoteSessionId: swarmId,
    });
    expect(restored).not.toBeNull();
    expect(restored!.swarmId).toBe(swarmId);

    const steps = await kernelDef.readSwarmTranscript!(host, {
      conversationId: workerConv,
    });
    expect(steps.length).toBeGreaterThan(0);
    await transport.end();
  });

  test("account switch divider on credential fingerprint change across two shared conversations", async () => {
    let starts = 0;
    let resumes = 0;
    let currentFp = "fp-alice";
    let currentAccount = "alice.smith@gmail.com";
    let runtimeSawFp = "fp-alice";

    const runtime = new FakeRuntime(() => {
      const attempt = ++starts;
      return new FakeAcpTransport((agent, method) => {
        if (method === "session/resume") {
          resumes++;
          throw new Error("should not resume");
        }
        if (method === "session/new") return { sessionId: `agy-sw-${attempt}` };
        return defaultAgent(`turn-${attempt}`, { sessionId: `agy-sw-${attempt}` })(
          agent,
          method,
          {},
        );
      });
    }, brainDir);
    runtime.onSync = () => {
      const changed = currentFp !== runtimeSawFp;
      runtimeSawFp = currentFp;
      return {
        changed,
        switched: changed,
        account: currentAccount,
        fingerprint: currentFp,
      };
    };

    const c1 = createHostAndSessionCtx({ root, cwd, sessionId: "chat-1" });
    const c2 = createHostAndSessionCtx({ root, cwd, sessionId: "chat-2" });
    const t1 = new AgyTransport(c1.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const t2 = new AgyTransport(c2.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const k1 = new KernelHarness(t1, c1.stream, c1.onStream);
    const k2 = new KernelHarness(t2, c2.stream, c2.onStream);

    await k1.send("hi-1", { uuid: "c1-u1" });
    await k2.send("hi-2", { uuid: "c2-u1" });
    expect(starts).toBe(2);
    expect(c1.stream.some((m) => m.subtype === "account_switch")).toBe(false);

    // Switch account to Bob.
    currentFp = "fp-bob";
    currentAccount = "bob.jones@gmail.com";

    await k1.send("after-1", { uuid: "c1-u2" });
    expect(starts).toBe(3);
    expect(resumes).toBe(0);
    const sw1 = c1.stream.filter(
      (m) => m.type === "system" && m.subtype === "account_switch",
    );
    expect(sw1).toHaveLength(1);
    expect(sw1[0].kernel).toBe("antigravity-acp");
    expect(sw1[0].account).toBe("bo***es@gmail.com");
    // Divider persisted before the switching prompt.
    const swIdx = c1.store.chain.findIndex((e) => e.subtype === "account_switch");
    const pIdx = c1.store.chain.findIndex((e) => e.uuid === "c1-u2");
    expect(swIdx).toBeGreaterThanOrEqual(0);
    expect(pIdx).toBeGreaterThan(swIdx);

    // Chat 2 notices even though runtime already saw fp-bob (returns changed: false).
    await k2.send("after-2", { uuid: "c2-u2" });
    expect(starts).toBe(4);
    const sw2 = c2.stream.filter(
      (m) => m.type === "system" && m.subtype === "account_switch",
    );
    expect(sw2).toHaveLength(1);
    expect(sw2[0].account).toBe("bo***es@gmail.com");

    // First turn of brand-new chat never emits account_switch.
    const freshRt = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    freshRt.onSync = () => ({ changed: true, switched: true, account: "alice.smith@gmail.com" });
    const cf = createHostAndSessionCtx({ root, cwd, sessionId: "fresh-chat" });
    const tf = new AgyTransport(cf.ctx, { runtime: freshRt, timings: FAST_TIMINGS });
    await new KernelHarness(tf, cf.stream, cf.onStream).send("first");
    expect(cf.stream.some((m) => m.subtype === "account_switch")).toBe(false);
  });

  test("checkpoint compaction (/compact) and get_context_usage", async () => {
    const prompts: Array<Array<{ type: string; text?: string }>> = [];
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method, params) => {
          if (method === "session/new") return { sessionId: "agy-cmp" };
          if (method === "session/prompt") {
            const p = params.prompt as Array<{ type: string; text?: string }>;
            prompts.push(p);
            if (prompts.length === 1) {
              agent.say("agy-cmp", {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Long history. ".repeat(1000) },
              });
              agent.say("agy-cmp", { sessionUpdate: "usage_update", used: 50_000, size: 400_000 });
              return { stopReason: "end_turn", usage: { inputTokens: 49_000, outputTokens: 1_000 } };
            }
            const tlog = join(brainDir, "agy-cmp", ".system_generated", "logs", "transcript.jsonl");
            mkdirSync(dirname(tlog), { recursive: true });
            writeFileSync(
              tlog,
              `${JSON.stringify({
                step_index: 2,
                type: "CHECKPOINT",
                status: "DONE",
                content: "# Summary\nCompacted.",
              })}\n`,
            );
            agent.say("agy-cmp", { sessionUpdate: "usage_update", used: 52_000, size: 400_000 });
            return { stopReason: "end_turn", usage: { inputTokens: 51_000, outputTokens: 200 } };
          }
          return defaultAgent("", { sessionId: "agy-cmp" })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, store, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    await kernel.send("first");

    const usage1 = await transport.contextUsage();
    expect(usage1.totalTokens).toBe(50_000);
    expect(usage1.maxTokens).toBe(400_000);

    const compactRes = await kernel.sendContent([
      { type: "text", text: "<system-reminder>drop me</system-reminder>" },
      { type: "text", text: "/compact" },
    ]);
    expect(prompts[1]).toEqual([{ type: "text", text: "/compact" }]);
    expect((compactRes.usage as { input_tokens: number }).input_tokens).toBe(0);

    const boundary = stream.findLast(
      (m) => m.type === "system" && m.subtype === "compact_boundary",
    )!;
    const meta = boundary.compact_metadata as {
      trigger: string;
      pre_tokens: number;
      post_tokens: number;
      context_window: number;
    };
    expect(meta.trigger).toBe("manual");
    expect(meta.pre_tokens).toBe(50_000);
    expect(meta.post_tokens).toBeLessThan(50_000);
    expect(meta.context_window).toBe(400_000);
    expect(store.chain.some((e) => e.isCompactSummary === true)).toBe(true);

    const usageResp = (await kernel.control("get_context_usage")).response as {
      totalTokens: number;
    };
    expect(usageResp.totalTokens).toBe(meta.post_tokens);
  });

  test("resume, handoffReminder, failed resume fallback, rewind, rawControl, and send()", async () => {
    const storeFile = join(root, "session.jsonl");
    const runtime = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("One.")), brainDir);
    const c1 = createHostAndSessionCtx({ root, cwd, sessionId: "res-1", storeFile });
    const t1 = new AgyTransport(c1.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const k1 = new KernelHarness(t1, c1.stream, c1.onStream);
    await k1.send("first", { uuid: "u1" });
    await t1.end();

    // Another kernel writes a turn into the session store.
    const leaf = c1.store.chain[c1.store.chain.length - 1].uuid;
    const claudeU = {
      type: "user",
      uuid: "claude-u",
      parentUuid: leaf,
      message: { role: "user", content: "from claude" },
    };
    const claudeA = {
      type: "assistant",
      uuid: "claude-a",
      parentUuid: "claude-u",
      message: { role: "assistant", content: [{ type: "text", text: "Claude replied" }] },
    };
    appendFileSync(storeFile, `${JSON.stringify(claudeU)}\n${JSON.stringify(claudeA)}\n`);

    // Resume succeeds -> session/resume + handoff reminder containing Claude replied + scratch transcript.
    const c2 = createHostAndSessionCtx({
      root,
      cwd,
      resumeId: "res-1",
      storeFile,
      initialChain: [...c1.store.chain, claudeU, claudeA],
    });
    const t2 = new AgyTransport(c2.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const k2 = new KernelHarness(t2, c2.stream, c2.onStream);
    await k2.send("second", { uuid: "u2" });
    const resumedAgent = runtime.started[runtime.started.length - 1];
    expect(resumedAgent.requests.some((r) => r.method === "session/resume")).toBe(true);
    expect(resumedAgent.requests.some((r) => r.method === "session/new")).toBe(false);
    const pBlocks = resumedAgent.requests.find((r) => r.method === "session/prompt")!.params
      .prompt as Array<{ text: string }>;
    expect(pBlocks[0].text).toContain("Claude replied");
    expect(pBlocks[0].text).not.toContain('"first"');
    expect(existsSync(join(brainDir, "agy-1", "scratch", "handoff-1.md"))).toBe(true);

    // rawControl returns payload directly without emitting a duplicate control_response.
    const streamBefore = c2.stream.length;
    const rawResp = await t2.rawControl("rewind_files", {});
    expect(rawResp).toEqual({ canRewind: false });
    expect(c2.stream.slice(streamBefore).some((m) => m.type === "control_response")).toBe(false);

    expect(await t2.rawControl("set_max_thinking_tokens", { max_thinking_tokens: 1024 })).toEqual({});

    const chainAfterT2 = [...c2.store.chain];

    // Rewind clears agySession and used when rewinding past syncedUuid, and forwards rewindTo note.
    const rw = await t2.rawControl("rewind_conversation", { target_message_uuid: "u2" });
    expect(rw).toEqual({ rewound: true });
    expect(t2.currentAgySessionId).toBeNull();
    expect(
      c2.storeNotes.some(
        (n) => n.op === "note" && n.entry.op === "rewindTo" && (n.entry.entry as { uuid?: string })?.uuid === "u2",
      ),
    ).toBe(true);
    await t2.end();

    // Failed session/resume falls back to session/new with full handoff.
    const lostRt = new FakeRuntime(
      () => new FakeAcpTransport(defaultAgent("Fresh.", { resumes: false, sessionId: "agy-2" })),
      brainDir,
    );
    const c3 = createHostAndSessionCtx({
      root,
      cwd,
      resumeId: "res-1",
      storeFile,
      initialChain: chainAfterT2,
    });
    const t3 = new AgyTransport(c3.ctx, { runtime: lostRt, brainDir, timings: FAST_TIMINGS });
    await t3.send({ id: "u3", text: "third" });
    const lostMethods = lostRt.started[0].requests.map((r) => r.method);
    expect(lostMethods).toContain("session/resume");
    expect(lostMethods).toContain("session/new");
    const lostPrompt = lostRt.started[0].requests.find((r) => r.method === "session/prompt")!
      .params.prompt as Array<{ text: string }>;
    expect(lostPrompt[0].text).toContain("first");
    expect(lostPrompt[0].text).toContain("One.");
  });

  test("auxiliaryPrompt returns text + usage, declines tools, cleans up session, and honors AbortSignal", async () => {
    let permReply: unknown;
    let elicitReply: unknown;
    const rt = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") return { sessionId: "aux-1" };
          if (method === "session/prompt") {
            permReply = await agent.ask("session/request_permission", {
              sessionId: "aux-1",
              toolCall: { toolCallId: "t" },
              options: [
                { optionId: "allow", kind: "allow_once" },
                { optionId: "deny", kind: "reject_once" },
              ],
            });
            elicitReply = await agent.ask("elicitation/create", { sessionId: "aux-1" });
            agent.say("aux-1", {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Short title" },
            });
            return { stopReason: "end_turn", usage: { outputTokens: 7 } };
          }
          return defaultAgent("", { sessionId: "aux-1" })(agent, method, params);
        }),
    );

    const out = await runAgyAuxiliaryPrompt(
      rt,
      { prompt: "Summarize", systemPrompt: "Be brief", model: "gemini-3.8-flash", effort: "low", cwd },
      new AbortController().signal,
    );
    expect(out.text).toBe("Short title");
    expect(out.usage?.outputTokens).toBe(7);
    expect(permReply).toEqual({ outcome: { outcome: "selected", optionId: "deny" } });
    expect(elicitReply).toEqual({ action: "decline" });
    expect(rt.deleted).toEqual(["aux-1"]);
    expect(rt.started[0].ended).toBe(true);

    // AbortSignal cancels and cleans up.
    const abortRt = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method) => {
          if (method === "session/new") return { sessionId: "aux-abort" };
          if (method === "session/prompt") return new Promise(() => {});
          return defaultAgent("", { sessionId: "aux-abort" })(agent, method, {});
        }),
    );
    const ac = new AbortController();
    const pending = runAgyAuxiliaryPrompt(abortRt, { prompt: "wait", cwd }, ac.signal);
    await waitFor(
      () => abortRt.started[0]?.requests.some((r) => r.method === "session/prompt") ?? false,
    );
    ac.abort();
    await expect(pending).rejects.toThrow(/cancelled/i);
    expect(abortRt.deleted).toEqual(["aux-abort"]);
    expect(abortRt.started[0].ended).toBe(true);
  });

  test("forgetSession and index.ts runAction lifecycle (all 8 actions + error/abort + no forbidden terms)", async () => {
    const calls: string[] = [];
    const fakeAgent = new FakeAcpTransport(defaultAgent("hi", { sessionId: "agy-live" }));
    const mockRuntime: AntigravityRuntimeLike = {
      brainDir,
      home: join(root, "home"),
      root,
      version: async () => "1.5.0",
      latestVersion: async () => "1.6.0",
      install: async (onProgress) => {
        calls.push("install");
        onProgress?.(0.5);
        return { version: "1.6.0" } as never;
      },
      start: async () => fakeAgent as never,
      warm: () => {
        calls.push("warm");
      },
      dropSpare: () => {
        calls.push("dropSpare");
      },
      models: async () => {
        calls.push("models");
        return [{ id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["low", "high"] }];
      },
      cachedModels: null,
      signedInAccount: "alice.smith@gmail.com",
      quota: async () => {
        calls.push("quota");
        return { groups: [], fetchedAt: new Date(1_700_000_000_000) };
      },
      cachedQuota: null,
      signIn: async (signal) => {
        calls.push("signIn");
        if (signal?.aborted) throw new Error("cancelled");
      },
      signOut: async () => {
        calls.push("signOut");
      },
      deleteSession: async (id) => {
        calls.push(`delete:${id}`);
      },
      syncCredentials: async () => {
        calls.push("syncCredentials");
        return { changed: true, switched: true, account: "alice.smith@gmail.com" };
      },
      stopAll: async () => {
        calls.push("stopAll");
      },
      exportLocalCredentials: async () => ({ token: "ok" }),
      getStatus: async (): Promise<PluginStatusPanel> => ({
        setupStage: "ready",
        cards: [],
        version: "1.5.0",
      }),
    };

    const kernelDef = createAntigravityKernel({
      createRuntime: () => mockRuntime,
      timings: FAST_TIMINGS,
    });
    const { host, ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-forget",
      config: { autoWarm: false },
    });
    await kernelDef.initialize?.(host);

    const actions = [
      "install",
      "update",
      "checkUpdate",
      "signIn",
      "signOut",
      "refreshModels",
      "refreshQuota",
      "syncCredentials",
    ];
    for (const actionId of actions) {
      const res = await kernelDef.runAction!(host, actionId, {}, new AbortController().signal);
      expect(res.ok).toBe(true);
      const serialized = JSON.stringify(res);
      expect(serialized).not.toMatch(/\bbun\b|内核|--ignore-scripts/i);
    }

    const unknown = await kernelDef.runAction!(host, "nope", {}, new AbortController().signal);
    expect(unknown.ok).toBe(false);

    const models = await kernelDef.getModels!(host, { refresh: true });
    expect(models.models[0].id).toBe("gemini-4-neon");
    expect(models.effortsByModel?.["gemini-4-neon"]).toHaveLength(2);
    const quota = await kernelDef.getQuota!(host, { refresh: true });
    expect(quota.account).toBe("al***th@gmail.com");
    expect(await kernelDef.exportLocalCredentials!(host)).toEqual({ token: "ok" });
    await kernelDef.warm!(host);
    expect(calls).toContain("warm");

    // Start a live session then call forgetSession.
    const session = (await kernelDef.createSession(ctx)) as AgyTransport;
    await new KernelHarness(session, stream, onStream).send("hello");
    await kernelDef.forgetSession!(host, { sessionId: "sess-forget" });
    expect(fakeAgent.ended).toBe(true);
    expect(calls).toContain("delete:agy-live");

    // forgetSession with remoteSessionId fallback when not running.
    await kernelDef.forgetSession!(host, { sessionId: "other", remoteSessionId: "rem-9" });
    expect(calls).toContain("delete:rem-9");
    await kernelDef.forgetSession!(host, { sessionId: "raw-id" });
    expect(calls).toContain("delete:raw-id");

    await kernelDef.shutdown!();
    expect(calls).toContain("stopAll");
  });

  test("handoff helpers strip reminders, compact tools, and respect CJK UTF-8 budget", () => {
    expect(withoutReminders("<system-reminder>hi</system-reminder>hello")).toBe("hello");
    const chain: Record<string, unknown>[] = [
      {
        type: "user",
        uuid: "u1",
        message: { role: "user", content: "<system-reminder>meta</system-reminder>你好世界".repeat(40) },
      },
      {
        type: "assistant",
        uuid: "a1",
        message: {
          role: "assistant",
          model: "claude-opus",
          content: [
            { type: "tool_use", id: "t1", name: "Bash", input: { command: "x".repeat(500) } },
            { type: "text", text: "最终结论：已完成。" },
          ],
        },
      },
    ];
    const reminder = buildHandoffReminder(chain, { budget: 350 });
    expect(reminder).not.toBeNull();
    expect(reminder!).toContain("<system-reminder>");
    expect(reminder!).toContain("已完成");
    const transcript = buildHandoffTranscript(chain);
    expect(transcript).toContain("Tool Call: Bash");
  });

  test("priority: next queues while foreground tool runs and steers once tool finishes", async () => {
    const toolDone = deferred<void>();
    const prompt1 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "first") {
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "fg_1",
                name: "read_file",
                kind: "read",
                status: "in_progress",
                rawInput: { Path: "/p/a.ts" },
              });
              await toolDone.promise;
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "fg_1",
                status: "completed",
                content: [{ type: "content", content: { text: "ok" } }],
              });
              return prompt1.promise;
            }
            prompt1.resolve({ stopReason: "end_turn" });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
    );
    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn = kernel.send("first", { uuid: "u1" });
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ type: string }> }).content[0]?.type === "tool_use"),
      ),
    );
    transport.write({
      type: "user",
      uuid: "u-steer",
      priority: "next",
      message: { role: "user", content: [{ type: "text", text: "steered" }] },
    });
    // Still only 1 session/prompt while foreground tool is running.
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(1);
    toolDone.resolve();
    await turn;
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(2);
    expect(kernel.results).toHaveLength(1);
  });

  test("priority: later waits during active reply with background command, ignores mid-stream pause, and steers once planner completes", async () => {
    const sid = "agy-bg-later";
    const logFile = join(root, "bg-later.log");
    const mainLog = join(brainDir, sid, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(mainLog), { recursive: true });
    writeFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        tool_calls: [{ name: "run_command", args: { CommandLine: "node --test" } }],
      })}\n`,
      "utf8",
    );

    const prompt1 = deferred<Record<string, unknown>>();
    const prompt2 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "first") {
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "bash_bg_1",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "node --test" },
              });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 2,
                  type: "GENERIC",
                  status: "RUNNING",
                  content: `background task with task id: ${sid}/task-1\nTask logs are available at: ${pathToFileURL(logFile).href}\n`,
                })}\n`,
                "utf8",
              );
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Part 1 " },
              });
              return prompt1.promise;
            }
            if (text === "follow-up-1") {
              prompt1.resolve({ stopReason: "end_turn" });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 4,
                  type: "USER_INPUT",
                  status: "DONE",
                  content: "follow-up-1",
                })}\n`,
                "utf8",
              );
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Answer 1" },
              });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 5,
                  type: "PLANNER_RESPONSE",
                  status: "DONE",
                  content: "Answer 1",
                })}\n`,
                "utf8",
              );
              return prompt2.promise;
            }
            if (text === "follow-up-2") {
              prompt2.resolve({ stopReason: "end_turn" });
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Answer 2" },
              });
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "bash_bg_1",
                status: "completed",
                content: [{ type: "content", content: { text: "bg done" } }],
              });
              return { stopReason: "end_turn" };
            }
          }
          return defaultAgent("", { sessionId: sid })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn = kernel.send("first", { uuid: "u1" });
    await waitFor(() =>
      stream.some(
        (m) => m.type === "system" && m.subtype === "task_started" && m.task_type === "local_bash",
      ),
    );
    // Wait for bgBlockIdleFlush to flush "Part 1 " mid-reply while PLANNER_RESPONSE is NOT DONE yet.
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text === "Part 1 "),
      ),
    );

    // Queue a priority: "later" message during the mid-stream pause: must NOT steer early.
    transport.write({
      type: "user",
      uuid: "u-later-1",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "follow-up-1" }] },
    });
    await new Promise((r) => setTimeout(r, 60));
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(1);

    // Finish the first reply in ACP + main transcript -> u-later-1 steers automatically.
    runtime.started[0].say(sid, {
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: "Part 2" },
    });
    appendFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 3,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        content: "Part 1 Part 2",
      })}\n`,
      "utf8",
    );

    await waitFor(() =>
      runtime.started[0].requests.filter((r) => r.method === "session/prompt").length === 2,
    );
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text === "Answer 1"),
      ),
    );

    // Sending another priority: "later" message once parked after reply steers immediately.
    transport.write({
      type: "user",
      uuid: "u-later-2",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "follow-up-2" }] },
    });

    await turn;
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(3);
    expect(
      stream.filter(
        (m) => m.type === "command_lifecycle" && m.state === "started" && (m.command_uuid === "u-later-1" || m.command_uuid === "u-later-2"),
      ),
    ).toHaveLength(2);
    expect(kernel.results).toHaveLength(1);
  });

  test("priority: later steers after bgBlockIdleFlush fallback when no main transcript exists", async () => {
    const sid = "agy-nobrain-later";
    const prompt1 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "first") {
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "bash_bg_nb",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "node --test" },
                content: [{ type: "content", content: { text: `background task with task id: ${sid}/task-1` } }],
              });
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Done waiting on bg" },
              });
              return prompt1.promise;
            }
            prompt1.resolve({ stopReason: "end_turn" });
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "bash_bg_nb",
              status: "completed",
              content: [{ type: "content", content: { text: "bg done" } }],
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: sid })(agent, method, params);
        }),
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn = kernel.send("first", { uuid: "u1" });
    await waitFor(() =>
      stream.some(
        (m) => m.type === "system" && m.subtype === "task_started" && m.task_type === "local_bash",
      ),
    );
    transport.write({
      type: "user",
      uuid: "u-later-nb",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "second" }] },
    });

    await turn;
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(2);
    expect(kernel.results).toHaveLength(1);
  });

  test("priority: later still steers after main transcript switches to a new agySession with lower step_index", async () => {
    const sid1 = "agy-bg-sess-1";
    const sid2 = "agy-bg-sess-2";
    const log1 = join(brainDir, sid1, ".system_generated", "logs", "transcript.jsonl");
    const log2 = join(brainDir, sid2, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(log1), { recursive: true });
    mkdirSync(dirname(log2), { recursive: true });
    writeFileSync(
      log1,
      `${JSON.stringify({
        step_index: 10,
        type: "PLANNER_RESPONSE",
        tool_calls: [{ name: "run_command", args: { CommandLine: "sleep 1" } }],
      })}\n`,
      "utf8",
    );
    writeFileSync(
      log2,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        tool_calls: [{ name: "run_command", args: { CommandLine: "sleep 2" } }],
      })}\n`,
      "utf8",
    );

    let sessions = 0;
    const prompt1 = deferred<Record<string, unknown>>();
    const prompt2 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") {
            sessions++;
            return { sessionId: sessions === 1 ? sid1 : sid2 };
          }
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (sid === sid1 && text === "s1-first") {
              agent.say(sid1, {
                sessionUpdate: "tool_call",
                toolCallId: "bg_s1",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "sleep 1" },
              });
              appendFileSync(
                log1,
                `${JSON.stringify({
                  step_index: 11,
                  type: "GENERIC",
                  status: "RUNNING",
                  content: `background task with task id: ${sid1}/task-11\n`,
                })}\n`,
                "utf8",
              );
              agent.say(sid1, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "S1 reply" },
              });
              appendFileSync(
                log1,
                `${JSON.stringify({
                  step_index: 12,
                  type: "PLANNER_RESPONSE",
                  status: "DONE",
                  content: "S1 reply",
                })}\n`,
                "utf8",
              );
              return prompt1.promise;
            }
            if (sid === sid1 && text === "s1-follow") {
              prompt1.resolve({ stopReason: "end_turn" });
              agent.say(sid1, {
                sessionUpdate: "tool_call_update",
                toolCallId: "bg_s1",
                status: "completed",
                content: [{ type: "content", content: { text: "s1 done" } }],
              });
              return { stopReason: "end_turn" };
            }
            if (sid === sid2 && text === "s2-first") {
              agent.say(sid2, {
                sessionUpdate: "tool_call",
                toolCallId: "bg_s2",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "sleep 2" },
              });
              appendFileSync(
                log2,
                `${JSON.stringify({
                  step_index: 2,
                  type: "GENERIC",
                  status: "RUNNING",
                  content: `background task with task id: ${sid2}/task-2\n`,
                })}\n`,
                "utf8",
              );
              agent.say(sid2, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "S2 reply" },
              });
              appendFileSync(
                log2,
                `${JSON.stringify({
                  step_index: 3,
                  type: "PLANNER_RESPONSE",
                  status: "DONE",
                  content: "S2 reply",
                })}\n`,
                "utf8",
              );
              return prompt2.promise;
            }
            if (sid === sid2 && text === "s2-follow") {
              prompt2.resolve({ stopReason: "end_turn" });
              agent.say(sid2, {
                sessionUpdate: "tool_call_update",
                toolCallId: "bg_s2",
                status: "completed",
                content: [{ type: "content", content: { text: "s2 done" } }],
              });
              return { stopReason: "end_turn" };
            }
          }
          return defaultAgent("", { sessionId: sid1 })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    // Session 1 advances flushedTextPlannerStep to 12.
    const t1 = kernel.send("s1-first", { uuid: "u-s1-1" });
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text === "S1 reply"),
      ),
    );
    transport.write({
      type: "user",
      uuid: "u-s1-2",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "s1-follow" }] },
    });
    await t1;

    // Rewind clears agySession so the next turn opens session 2 (step_index 1..3 < 12).
    const rewound = await kernel.control("rewind_conversation", {
      target_message_uuid: "u-s1-1",
    });
    expect((rewound.response as { rewound: boolean }).rewound).toBe(true);

    const t2 = kernel.send("s2-first", { uuid: "u-s2-1" });
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text === "S2 reply"),
      ),
    );
    transport.write({
      type: "user",
      uuid: "u-s2-2",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "s2-follow" }] },
    });
    await t2;

    const s2Prompts = runtime.started
      .flatMap((t) => t.requests)
      .filter((r) => r.method === "session/prompt" && r.params.sessionId === sid2);
    expect(s2Prompts).toHaveLength(2);
    expect(kernel.results).toHaveLength(2);
  });

  test("priority: later waits when one of multiple background tasks completes and wakes the model before steering", async () => {
    const sid = "agy-multi-bg-later";
    const mainLog = join(brainDir, sid, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(mainLog), { recursive: true });
    writeFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        tool_calls: [
          { name: "run_command", args: { CommandLine: "cmd-1" } },
          { name: "run_command", args: { CommandLine: "cmd-2" } },
        ],
      })}\n`,
      "utf8",
    );

    const prompt1 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "first") {
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "bg_1",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "cmd-1" },
                content: [{ type: "content", content: { text: `background task with task id: ${sid}/task-1` } }],
              });
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "bg_2",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: "cmd-2" },
                content: [{ type: "content", content: { text: `background task with task id: ${sid}/task-2` } }],
              });
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Waiting on both" },
              });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 2,
                  type: "PLANNER_RESPONSE",
                  status: "DONE",
                  content: "Waiting on both",
                })}\n`,
                "utf8",
              );
              return prompt1.promise;
            }
            if (text === "after-reaction") {
              prompt1.resolve({ stopReason: "end_turn" });
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "bg_2",
                status: "completed",
                content: [{ type: "content", content: { text: "bg2 done" } }],
              });
              return { stopReason: "end_turn" };
            }
          }
          return defaultAgent("", { sessionId: sid })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn = kernel.send("first", { uuid: "u1" });
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text === "Waiting on both"),
      ),
    );

    // bg_1 finishes while bg_2 keeps running, and Antigravity injects SYSTEM_MESSAGE to wake the planner.
    runtime.started[0].say(sid, {
      sessionUpdate: "tool_call_update",
      toolCallId: "bg_1",
      status: "completed",
      content: [{ type: "content", content: { text: "bg1 done" } }],
    });
    appendFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 3,
        type: "SYSTEM_MESSAGE",
        status: "DONE",
        content: "bg1 completed",
      })}\n`,
      "utf8",
    );
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_notification" &&
          m.task_id === `${sid}/task-1`,
      ),
    );

    // Sending priority: "later" during the TTFT window before the model reacts must NOT steer prematurely.
    transport.write({
      type: "user",
      uuid: "u-after-reaction",
      priority: "later",
      message: { role: "user", content: [{ type: "text", text: "after-reaction" }] },
    });
    await new Promise((r) => setTimeout(r, 60));
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(1);

    // Even an ERROR_MESSAGE advancing lastStepIndex keeps later waiting until a fresh PLANNER_RESPONSE DONE lands.
    appendFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 4,
        type: "ERROR_MESSAGE",
        status: "DONE",
        content: "transient retry",
      })}\n`,
      "utf8",
    );
    await new Promise((r) => setTimeout(r, 40));
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(1);

    // Once the model reacts to bg_1 and finishes its reply, u-after-reaction steers automatically.
    runtime.started[0].say(sid, {
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: "bg1 finished, still waiting on bg2" },
    });
    appendFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 5,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        content: "bg1 finished, still waiting on bg2",
      })}\n`,
      "utf8",
    );

    await turn;
    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(2);
    expect(kernel.results).toHaveLength(1);
  });

  test("priority: later recognizes background run_command and steers even when transcript.jsonl truncates CommandLine", async () => {
    const sid = "agy-bg-truncated-cmd";
    const logFile = join(root, "bg-truncated.log");
    const longCommand = `python3 - <<'PY'\nimport os, pty\nmsg = "line1\\n\\"quoted\\""\n${"x".repeat(2400)}\nPY`;
    const jsonEncoded = JSON.stringify(longCommand);
    const truncatedArg = `${jsonEncoded.slice(0, 2048)}\n<truncated ${jsonEncoded.length - 2048} bytes>`;

    // Unit checks on transcriptArgMatches across escape boundary cuts.
    expect(transcriptArgMatches(longCommand, truncatedArg)).toBe(true);
    expect(transcriptArgMatches("other command", truncatedArg)).toBe(false);
    expect(
      transcriptArgMatches('echo "a\\nb"', '"echo \\"a\\\n<truncated 4 bytes>'),
    ).toBe(true);
    expect(
      transcriptArgMatches("prefix\\tail", '"prefix\\\\\n<truncated 5 bytes>'),
    ).toBe(true);
    expect(
      transcriptArgMatches("hi\u001b[0m", '"hi\\u00\n<truncated 6 bytes>'),
    ).toBe(true);
    expect(
      transcriptArgMatches("hi\\u001b", '"hi\\\\u00\n<truncated 3 bytes>'),
    ).toBe(true);

    const mainLog = join(brainDir, sid, ".system_generated", "logs", "transcript.jsonl");
    mkdirSync(dirname(mainLog), { recursive: true });
    writeFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        tool_calls: [{ name: "run_command", args: { CommandLine: truncatedArg } }],
        truncated_fields: ["tool_calls"],
      })}\n`,
      "utf8",
    );

    const prompt1 = deferred<Record<string, unknown>>();
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const text = (params.prompt as Array<{ text: string }>).at(-1)!.text;
            if (text === "first") {
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "bash_bg_trunc",
                name: "run_command",
                kind: "execute",
                status: "in_progress",
                rawInput: { CommandLine: longCommand },
              });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 2,
                  type: "GENERIC",
                  status: "RUNNING",
                  content: `Created At: 2026-12-29T14:33:22+08:00\nTool is running as a background task with task id: ${sid}/task-2255\nTask logs are available at: ${pathToFileURL(logFile).href}\n`,
                })}\n`,
                "utf8",
              );
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "(waiting for diagnostic task-2255)" },
              });
              appendFileSync(
                mainLog,
                `${JSON.stringify({
                  step_index: 3,
                  type: "PLANNER_RESPONSE",
                  status: "DONE",
                  content: "(waiting for diagnostic task-2255)",
                })}\n`,
                "utf8",
              );
              return prompt1.promise;
            }
            if (text === "stuck?") {
              prompt1.resolve({ stopReason: "end_turn" });
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Checking now" },
              });
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "bash_bg_trunc",
                status: "completed",
                content: [{ type: "content", content: { text: "bg done" } }],
              });
              return { stopReason: "end_turn" };
            }
          }
          return defaultAgent("", { sessionId: sid })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const turn = kernel.send("first", { uuid: "u-trunc-1" });
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_started" &&
          m.task_type === "local_bash" &&
          m.task_id === `${sid}/task-2255`,
      ),
    );
    await waitFor(() =>
      stream.some(
        (m) =>
          m.type === "assistant" &&
          ((m.message as { content: Array<{ text?: string }> }).content[0]?.text ===
            "(waiting for diagnostic task-2255)"),
      ),
    );

    const later = kernel.send("stuck?", { uuid: "u-trunc-2", priority: "later" });
    await Promise.all([turn, later]);

    expect(runtime.started[0].requests.filter((r) => r.method === "session/prompt")).toHaveLength(2);
    expect(kernel.results).toHaveLength(1);
  });

  test("session_info_update names untitled session once, rename_session locks title, Auth error drops connection, session/set_model fallback", async () => {
    let starts = 0;
    const runtime = new FakeRuntime(() => {
      const attempt = ++starts;
      return new FakeAcpTransport((agent, method, params) => {
        if (method === "session/new") return { sessionId: `agy-a-${attempt}` };
        if (method === "session/set_config_option" && params.configId === "model") {
          throw Object.assign(new Error("Method not found"), { code: -32601 });
        }
        if (method === "session/set_model") return {};
        if (method === "session/prompt") {
          agent.say(`agy-a-${attempt}`, {
            sessionUpdate: "session_info_update",
            title: `Auto ${attempt}`,
          });
          if (attempt === 1) {
            throw Object.assign(new Error("Authentication required"), { code: -32000 });
          }
          return { stopReason: "end_turn" };
        }
        return defaultAgent("", { sessionId: `agy-a-${attempt}` })(agent, method, params);
      });
    });
    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      model: "gemini-4-neon",
    });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);

    const r1 = await kernel.send("hi");
    expect(r1.is_error).toBe(true);
    expect(r1.result).toBe("Authentication required");
    expect(runtime.started[0].ended).toBe(true);
    expect(
      runtime.started[0].requests.some(
        (r) => r.method === "session/set_model" && r.params.modelId === "gemini-4-neon",
      ),
    ).toBe(true);

    const titles1 = stream.filter(
      (m) => m.type === "system" && m.subtype === "session_title_changed",
    );
    expect(titles1).toHaveLength(1);
    expect(titles1[0].title).toBe("Auto 1");
    expect(titles1[0].automatic).toBe(true);

    const badRename = await kernel.control("rename_session", { title: "   " });
    expect(badRename.subtype).toBe("error");
    const goodRename = await kernel.control("rename_session", { title: "Custom" });
    expect(goodRename.subtype).toBe("success");

    const r2 = await kernel.send("hi again");
    expect(r2.is_error).toBe(false);
    expect(starts).toBe(2);
    // Second Auto 2 title ignored because session is already named.
    const titles2 = stream.filter(
      (m) => m.type === "system" && m.subtype === "session_title_changed",
    );
    expect(titles2.map((m) => m.title)).toEqual(["Auto 1", "Custom"]);
  });

  test("truncated search_web reads steps/<n>/output.txt, manage_task kill & manage_subagents kill_all, and _handoff pass-through", async () => {
    const convId = "cccccccc-dddd-eeee-ffff-000000000000";
    const mainLog = join(brainDir, "agy-tr", ".system_generated", "logs", "transcript.jsonl");
    const stepOut = join(brainDir, "agy-tr", ".system_generated", "steps", "5", "output.txt");
    mkdirSync(dirname(mainLog), { recursive: true });
    mkdirSync(dirname(stepOut), { recursive: true });
    writeFileSync(
      stepOut,
      'Created At: 2026-12-04T00:00:00Z\nThe search for "zig" returned the following summary:\nFull step body.\n\nSources:\n[1] [ziglang.org](https://ziglang.org)\n',
    );
    writeFileSync(
      mainLog,
      `${JSON.stringify({
        step_index: 4,
        type: "PLANNER_RESPONSE",
        tool_calls: [{ name: "search_web", args: { query: "zig" } }],
      })}\n${JSON.stringify({
        step_index: 5,
        type: "GENERIC",
        status: "DONE",
        content: "truncated...",
        truncated_fields: ["content"],
      })}\n`,
    );

    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") return { sessionId: "agy-tr" };
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "sw_tr",
              name: "search_web",
              kind: "search",
              status: "completed",
              rawInput: { query: "zig" },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "bg_k",
              name: "run_command",
              kind: "execute",
              status: "in_progress",
              rawInput: { CommandLine: "serve", IsDaemon: true },
              content: [{ type: "content", content: { text: "background task with task id: agy-tr/t9" } }],
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "kill_bg",
              name: "manage_task",
              kind: "other",
              status: "completed",
              rawInput: { Action: "kill", TaskId: "agy-tr/t9" },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "sub_k",
              name: "invoke_subagent",
              kind: "other",
              status: "completed",
              rawInput: { Role: "Worker", Prompt: "Work" },
              content: [{ type: "content", content: { text: `conversationId: ${convId}` } }],
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "kill_subs",
              name: "manage_subagents",
              kind: "other",
              status: "completed",
              rawInput: { Action: "kill_all" },
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-tr" })(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({ root, cwd });
    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    await kernel.send("go", { _handoff: "<system-reminder>host-handoff</system-reminder>" });

    const sentPrompt = runtime.started[0].requests.find((r) => r.method === "session/prompt")!
      .params.prompt as Array<{ text: string }>;
    expect(sentPrompt[0].text).toBe("<system-reminder>host-handoff</system-reminder>");

    const swRes = stream.find(
      (m) =>
        m.type === "user" &&
        ((m.message as { content: Array<{ tool_use_id?: string }> }).content[0]?.tool_use_id ===
          "toolu_agy_sw_tr"),
    )!;
    const swText = ((swRes.message as { content: Array<{ content: string }> }).content[0]).content;
    expect(swText).toContain("Full step body.");
    expect(swText).toContain("https://ziglang.org");

    expect(
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_notification" &&
          m.task_id === "agy-tr/t9" &&
          m.status === "stopped",
      ),
    ).toBe(true);
    expect(
      stream.some(
        (m) =>
          m.type === "system" &&
          m.subtype === "task_notification" &&
          m.task_id === "toolu_agy_sub_k" &&
          m.status === "stopped",
      ),
    ).toBe(true);
  });

  test("mcp_message control_request fallback and /compact with unknown prior usage", async () => {
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") return { sessionId: "agy-mcp-fb" };
          if (method === "session/prompt") {
            const created = agent.requests.find((r) => r.method === "session/new")!;
            const srv = (created.params.mcpServers as Array<{ url: string; headers: Array<{ value: string }> }>)[0];
            agent.say("agy-mcp-fb", {
              sessionUpdate: "tool_call",
              toolCallId: "m1",
              name: "mcp_baocode_ping",
              kind: "other",
              status: "in_progress",
              rawInput: {},
            });
            // Foreign conversation call must NOT attach result to main session's call.
            await fetch(srv.url, {
              method: "POST",
              headers: { "content-type": "application/json", Authorization: srv.headers[0].value },
              body: JSON.stringify({
                jsonrpc: "2.0",
                id: 1,
                method: "tools/call",
                params: {
                  _meta: { "antigravity.google/conversation_id": "other-conv" },
                  name: "ping",
                },
              }),
            });
            // Main session call attaches result.
            await fetch(srv.url, {
              method: "POST",
              headers: { "content-type": "application/json", Authorization: srv.headers[0].value },
              body: JSON.stringify({
                jsonrpc: "2.0",
                id: 2,
                method: "tools/call",
                params: {
                  _meta: { "antigravity.google/conversation_id": "agy-mcp-fb" },
                  name: "ping",
                },
              }),
            });
            agent.say("agy-mcp-fb", { sessionUpdate: "tool_call_update", toolCallId: "m1", status: "completed" });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-mcp-fb" })(agent, method, params);
        }),
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      sdkServers: ["baocode"],
    });
    const transport = new AgyTransport(ctx, { runtime, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream, {
      onControlRequest: (req) => {
        if (req.subtype === "mcp_message") {
          const msg = req.message as { id: number; params: { _meta: Record<string, string> } };
          return {
            mcp_response: {
              jsonrpc: "2.0",
              id: msg.id,
              result: {
                content: [{ type: "text", text: `pong:${msg.params._meta["antigravity.google/conversation_id"]}` }],
              },
            },
          };
        }
        return undefined;
      },
    });
    await kernel.send("ping");
    const res = stream.find(
      (m) =>
        m.type === "user" &&
        ((m.message as { content: Array<{ tool_use_id?: string }> }).content[0]?.tool_use_id ===
          "toolu_agy_m1"),
    )!;
    expect(((res.message as { content: Array<{ content: string }> }).content[0]).content).toBe(
      "pong:agy-mcp-fb",
    );

    // /compact with unknown prior usage uses compaction usage_update as pre_tokens without poisoning _used.
    const cmpRt = new FakeRuntime(
      () =>
        new FakeAcpTransport((agent, method) => {
          if (method === "session/new") return { sessionId: "agy-cmp2" };
          if (method === "session/prompt") {
            const tlog = join(brainDir, "agy-cmp2", ".system_generated", "logs", "transcript.jsonl");
            mkdirSync(dirname(tlog), { recursive: true });
            writeFileSync(tlog, `${JSON.stringify({ type: "CHECKPOINT", content: "tiny" })}\n`);
            agent.say("agy-cmp2", { sessionUpdate: "usage_update", used: 20_000, size: 200_000 });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-cmp2" })(agent, method, {});
        }),
      brainDir,
    );
    const c2 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "cmp-unknown",
      initialChain: [
        {
          type: "user",
          uuid: "prev-u",
          message: { role: "user", content: [{ type: "text", text: "write a lot" }] },
        },
        {
          type: "assistant",
          uuid: "prev-a",
          message: {
            id: "msg_agy_prev_1",
            role: "assistant",
            content: [{ type: "text", text: "Detailed output. ".repeat(2000) }],
          },
        },
      ],
    });
    const t2 = new AgyTransport(c2.ctx, { runtime: cmpRt, brainDir, timings: FAST_TIMINGS });
    await new KernelHarness(t2, c2.stream, c2.onStream).send("/compact");
    const boundary = c2.stream.findLast((m) => m.subtype === "compact_boundary")!;
    const meta = boundary.compact_metadata as { pre_tokens: number; post_tokens: number };
    expect(meta.pre_tokens).toBe(20_000);
    expect(meta.post_tokens).toBeLessThan(20_000);

    // Dart object-shaped `_handoff` bootstraps remote sessionId/syncedUuid without local store file,
    // and `brief.systemPrompt` (Claude Code's base prompt) is ignored in favor of `brief.text`.
    const remoteRt = new FakeRuntime(
      () => new FakeAcpTransport(defaultAgent("resumed", { sessionId: "agy-remote-1" })),
      brainDir,
    );
    const cr = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "shared-1",
      resumeId: "agy-remote-1",
      initialChain: [
        { type: "user", uuid: "r-u1", message: { role: "user", content: "old" } },
      ],
      brief: {
        systemPrompt: "CLAUDE_BASE_SYSTEM_PROMPT_DO_NOT_INJECT",
        files: [{ path: "/p/CLAUDE.md", type: "project", text: "PROJECT_RULE" }],
        skills: [],
      },
    });
    const tr = new AgyTransport(cr.ctx, { runtime: remoteRt, brainDir, timings: FAST_TIMINGS });
    expect(tr.currentAgySessionId).toBe("agy-remote-1");
    await new KernelHarness(tr, cr.stream, cr.onStream).send("next", {
      _handoff: {
        remoteSessionId: "agy-remote-1",
        syncedUuid: "r-u1",
        reminder: "<system-reminder>dart-handoff</system-reminder>",
      },
    });
    expect(remoteRt.started[0].requests.some((r) => r.method === "session/resume")).toBe(true);
    const rp = remoteRt.started[0].requests.find((r) => r.method === "session/prompt")!.params
      .prompt as Array<{ text: string }>;
    expect(rp[0].text).toBe("<system-reminder>dart-handoff</system-reminder>");

    // Confirm `brief.systemPrompt` is NOT injected on `session/new` when `brief.text` is used.
    const brRt = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("ok")));
    const cbr = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "br-1",
      brief: {
        systemPrompt: "CLAUDE_BASE_SYSTEM_PROMPT_DO_NOT_INJECT",
        text: "PREFORMATTED_BRIEF_TEXT",
        files: [],
        skills: [],
      } as ForeignBrief & { text: string },
    });
    const tbr = new AgyTransport(cbr.ctx, { runtime: brRt, timings: FAST_TIMINGS });
    await new KernelHarness(tbr, cbr.stream, cbr.onStream).send("hi");
    const brAppend = (
      (
        (
          brRt.started[0].requests.find((r) => r.method === "session/new")!.params
            ._meta as Record<string, unknown>
        ).antigravity as Record<string, unknown>
      ).systemPrompt as { append: string }
    ).append;
    expect(brAppend).toContain("PREFORMATTED_BRIEF_TEXT");
    expect(brAppend).not.toContain("CLAUDE_BASE_SYSTEM_PROMPT_DO_NOT_INJECT");
  });

  test("Wave-1 #95 regressions: agy- control IDs, concurrent mcpCall instanceId, path containment, copy, and AgyTransportConnection", async () => {
    // 1. Concurrent remote-mode sessions (mcpServers: [], sdkServers: ["baocode"])
    //    each forward their own distinct `instanceId` to `host.mcpCall`, and plugin
    //    `control_request` IDs (`agy-1`) do not collide with host `baocode-1`.
    const recordedCalls: Array<{ server: string; tool: string; instanceId?: string }> = [];
    const sharedMcpCall = async (
      server: string,
      message: Record<string, unknown>,
      instanceId?: string,
    ) => {
      const tool = String((message.params as { name?: string } | undefined)?.name ?? "");
      recordedCalls.push({ server, tool, instanceId });
      await new Promise((r) => setTimeout(r, instanceId === "inst-A" ? 15 : 5));
      return {
        jsonrpc: "2.0",
        id: message.id,
        result: { content: [{ type: "text", text: `reply:${instanceId}:${tool}` }] },
      };
    };

    const makeMcpAgent = (sid: string, toolName: string) =>
      new FakeAcpTransport(async (agent, method) => {
        if (method === "session/new") return { sessionId: sid };
        if (method === "session/prompt") {
          const created = agent.requests.find((r) => r.method === "session/new")!;
          const servers = created.params.mcpServers as Array<{
            name: string;
            url: string;
            headers: Array<{ name: string; value: string }>;
          }>;
          const srv = servers.find((s) => s.name === "baocode")!;
          const auth = srv.headers.find((h) => h.name === "Authorization")!.value;
          const resp = await fetch(srv.url, {
            method: "POST",
            headers: { "content-type": "application/json", Authorization: auth },
            body: JSON.stringify({
              jsonrpc: "2.0",
              id: 42,
              method: "tools/call",
              params: {
                _meta: { "antigravity.google/conversation_id": sid },
                name: toolName,
              },
            }),
          });
          expect(resp.status).toBe(200);
          const json = (await resp.json()) as { result: { content: Array<{ text: string }> } };
          agent.say(sid, {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: json.result.content[0].text },
          });
          return { stopReason: "end_turn" };
        }
        return defaultAgent("", { sessionId: sid })(agent, method, {});
      });

    let agentIdx = 0;
    const concRt = new FakeRuntime(
      () => (agentIdx++ === 0 ? makeMcpAgent("agy-c1", "alpha") : makeMcpAgent("agy-c2", "beta")),
      brainDir,
    );
    const ca = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-A",
      instanceId: "inst-A",
      mcpServers: [],
      sdkServers: ["baocode"],
      onMcpCall: sharedMcpCall,
    });
    const cb = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-B",
      instanceId: "inst-B",
      mcpServers: [],
      sdkServers: ["baocode"],
      onMcpCall: sharedMcpCall,
    });
    const ta = new AgyTransport(ca.ctx, { runtime: concRt, brainDir, timings: FAST_TIMINGS });
    const tb = new AgyTransport(cb.ctx, { runtime: concRt, brainDir, timings: FAST_TIMINGS });
    const ka = new KernelHarness(ta, ca.stream, ca.onStream);
    const kb = new KernelHarness(tb, cb.stream, cb.onStream);
    await Promise.all([ka.send("go A"), kb.send("go B")]);
    expect(recordedCalls).toContainEqual({ server: "baocode", tool: "alpha", instanceId: "inst-A" });
    expect(recordedCalls).toContainEqual({ server: "baocode", tool: "beta", instanceId: "inst-B" });
    // Host-originated `baocode-1` control_request responds with `baocode-1` without colliding with `agy-1`.
    const ctrlResp = await ka.control("mcp_status", {}, "baocode-1");
    expect(ctrlResp.request_id).toBe("baocode-1");

    // 2. Concurrent plugin-originated `control_request` (permission) and host `baocode-1`.
    const permGate = deferred<void>();
    const permRt = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method) => {
          if (method === "session/new") return { sessionId: "agy-perm-id" };
          if (method === "session/prompt") {
            const p = agent.ask("session/request_permission", {
              sessionId: "agy-perm-id",
              toolCall: { toolCallId: "tc-p", title: "run", kind: "execute" },
              options: [{ optionId: "allow", kind: "allow_once", name: "Allow" }],
            });
            await p;
            return { stopReason: "end_turn" };
          }
          return defaultAgent("", { sessionId: "agy-perm-id" })(agent, method, {});
        }),
      brainDir,
    );
    const cp = createHostAndSessionCtx({ root, cwd, sessionId: "sess-perm" });
    const tp = new AgyTransport(cp.ctx, { runtime: permRt, brainDir, timings: FAST_TIMINGS });
    const seenPluginIds: string[] = [];
    cp.onStream((m) => {
      if (m.type === "control_request") {
        seenPluginIds.push(String(m.request_id));
        void permGate.promise.then(() => {
          tp.write({
            type: "control_response",
            response: {
              subtype: "success",
              request_id: m.request_id,
              response: { behavior: "allow" },
            },
          });
        });
      }
    });
    const kp = new KernelHarness(tp, cp.stream, () => () => {});
    const sendPromise = tp.write({
      type: "user",
      uuid: "u-perm",
      message: { role: "user", content: "run" },
    });
    void sendPromise;
    await waitFor(() => seenPluginIds.length === 1);
    expect(seenPluginIds[0]).toBe("agy-1");
    expect(seenPluginIds[0].startsWith("baocode-")).toBe(false);
    // While `agy-1` is still in flight, send host `baocode-1` and verify it resolves cleanly.
    const hostResp = await kp.control("mcp_status", {}, "baocode-1");
    expect(hostResp.request_id).toBe("baocode-1");
    permGate.resolve();
    await waitFor(() => cp.stream.some((m) => m.type === "result"));

    // 3. Path containment in `subagent_watcher.ts` (isSafeSegment + realpath).
    for (const bad of ["", ".", "..", "a/b", "a\\b", "a\0b", "C:foo", "C:\\foo", "../escape"]) {
      expect(isSafeSegment(bad)).toBe(false);
      expect(mainTranscriptFilePath(brainDir, bad)).toBeNull();
      expect(stepOutputFilePath(brainDir, bad, 0)).toBeNull();
      expect(subagentTranscriptFilePath(brainDir, bad)).toBeNull();
    }
    expect(isSafeSegment("valid-session_01.json")).toBe(true);
    expect(stepOutputFilePath(brainDir, "ok-sess", -1)).toBeNull();
    expect(stepOutputFilePath(brainDir, "ok-sess", 1.5)).toBeNull();
    expect(stepOutputFilePath(brainDir, "ok-sess", Number.NaN)).toBeNull();
    expect(stepOutputFilePath(brainDir, "ok-sess", Number.POSITIVE_INFINITY)).toBeNull();
    expect(mainTranscriptFilePath(join(root, "does-not-exist"), "ok-sess")).toBeNull();
    const notADir = join(root, "file-not-dir");
    writeFileSync(notADir, "x");
    expect(mainTranscriptFilePath(notADir, "ok-sess")).toBeNull();

    const realBrain = realpathSync(brainDir);
    // Valid before session subdir exists.
    expect(mainTranscriptFilePath(brainDir, "future-sess")).toBe(
      join(realBrain, "future-sess", ".system_generated", "logs", "transcript.jsonl"),
    );
    expect(stepOutputFilePath(brainDir, "future-sess", 3)).toBe(
      join(realBrain, "future-sess", ".system_generated", "steps", "3", "output.txt"),
    );
    expect(subagentTranscriptFilePath(brainDir, "future-conv")).toBe(
      join(realBrain, "future-conv", ".system_generated", "logs", "transcript.jsonl"),
    );

    // Escaping symlinks at session, intermediate, and leaf positions + dangling symlink.
    const outsideDir = join(root, "outside");
    mkdirSync(join(outsideDir, ".system_generated", "logs"), { recursive: true });
    writeFileSync(join(outsideDir, "secret.jsonl"), '{"type":"GENERIC","content":"secret"}\n');
    symlinkSync(outsideDir, join(brainDir, "sym-sess"));
    expect(mainTranscriptFilePath(brainDir, "sym-sess")).toBeNull();
    expect(subagentTranscriptFilePath(brainDir, "sym-sess")).toBeNull();
    expect(resolveContainedBrainPath(brainDir, "sym-sess", "scratch")).toBeNull();

    mkdirSync(join(brainDir, "mid-sess"), { recursive: true });
    symlinkSync(outsideDir, join(brainDir, "mid-sess", ".system_generated"));
    expect(mainTranscriptFilePath(brainDir, "mid-sess")).toBeNull();

    const leafLogs = join(brainDir, "leaf-sess", ".system_generated", "logs");
    mkdirSync(leafLogs, { recursive: true });
    symlinkSync(join(outsideDir, "secret.jsonl"), join(leafLogs, "transcript.jsonl"));
    expect(mainTranscriptFilePath(brainDir, "leaf-sess")).toBeNull();

    symlinkSync(join(outsideDir, "nonexistent"), join(brainDir, "dangling-sess"));
    expect(mainTranscriptFilePath(brainDir, "dangling-sess")).toBeNull();

    // Internal symlink staying within brainDir is allowed.
    mkdirSync(join(brainDir, "real-inner"), { recursive: true });
    symlinkSync(join(brainDir, "real-inner"), join(brainDir, "alias-inner"));
    expect(mainTranscriptFilePath(brainDir, "alias-inner")).toBe(
      join(realBrain, "alias-inner", ".system_generated", "logs", "transcript.jsonl"),
    );

    // SubagentTranscriptWatch stops if a symlink is planted after start.
    const lateConv = "late-sym-conv";
    const latePath = subagentTranscriptFilePath(brainDir, lateConv)!;
    let lateSteps = 0;
    let lateDone = false;
    const watch = new SubagentTranscriptWatch({
      toolUseId: "toolu_late",
      convId: lateConv,
      filePath: latePath,
      brainDir,
      pollIntervalMs: 5,
      idlePollsToStop: 2,
      missingPollsToStop: 10,
      onSteps: () => {
        lateSteps++;
      },
      onDone: () => {
        lateDone = true;
      },
    });
    watch.start();
    symlinkSync(outsideDir, join(brainDir, lateConv));
    writeFileSync(
      join(outsideDir, ".system_generated", "logs", "transcript.jsonl"),
      `${JSON.stringify({ type: "PLANNER_RESPONSE", response: "leaked", status: "DONE" })}\n`,
    );
    await waitFor(() => lateDone);
    expect(watch.disposed).toBe(true);
    expect(lateSteps).toBe(0);

    // writeHandoffTranscript rejects unsafe session IDs and escaping symlinks.
    const bigChain = [
      { type: "user", uuid: "u1", message: { role: "user", content: "hi" } },
      { type: "assistant", uuid: "a1", message: { role: "assistant", content: "x".repeat(4000) } },
    ];
    const writeHandoff = (
      ta as unknown as {
        writeHandoffTranscript: (id: string, before: Record<string, unknown>[]) => string | null;
      }
    ).writeHandoffTranscript.bind(ta);
    expect(writeHandoff("../escape", bigChain)).toBeNull();
    expect(writeHandoff("sym-sess", bigChain)).toBeNull();
    expect(existsSync(join(root, "escape"))).toBe(false);
    expect(existsSync(join(outsideDir, "scratch"))).toBe(false);
    const written = writeHandoff("safe-handoff-sess", bigChain);
    expect(written).not.toBeNull();
    expect(written!.startsWith(join(realBrain, "safe-handoff-sess", "scratch"))).toBe(true);

    // 4. "Plugins → Antigravity" copy (zero "Settings → Models") and localized runAction error.
    const unavailRt: AntigravityRuntimeLike = {
      brainDir,
      home: join(root, "home"),
      root,
      version: async () => null,
      latestVersion: async () => null,
      install: async () => ({ version: "1.0.0" }) as never,
      start: async () => {
        throw new AgyUnavailable("not signed in", { signIn: true });
      },
      warm: () => {},
      dropSpare: () => {},
      models: async () => {
        throw new AgyUnavailable("not signed in", { signIn: true });
      },
      cachedModels: null,
      signedInAccount: null,
      quota: async () => ({ groups: [], fetchedAt: new Date(0) }),
      cachedQuota: null,
      signIn: async () => {},
      signOut: async () => {},
      deleteSession: async () => {},
      syncCredentials: async () => ({ changed: false }),
      stopAll: async () => {},
      exportLocalCredentials: async () => null,
      getStatus: async () => ({ summary: "", badge: { label: "", tone: "neutral" }, cards: [] }),
    };
    const kernelDef = createAntigravityKernel({
      createRuntime: () => unavailRt,
      timings: FAST_TIMINGS,
    });
    const cu = createHostAndSessionCtx({ root, cwd, sessionId: "sess-unavail" });
    const health = await kernelDef.checkHealth!(cu.host);
    expect(health.status).toBe("failed");
    expect(health.detail).toContain("Plugins → Antigravity");
    expect(health.detail).not.toContain("Settings → Models");

    await expect(kernelDef.createSession(cu.ctx)).rejects.toThrow("Plugins → Antigravity");

    const actRes = await kernelDef.runAction!(
      cu.host,
      "refreshModels",
      undefined,
      new AbortController().signal,
    );
    expect(actRes.ok).toBe(false);
    expect(typeof actRes.message).toBe("object");
    const loc = actRes.message as { en: string; zh: string; vi: string };
    expect(loc.en).toContain("Plugins → Antigravity");
    expect(loc.zh).toContain("插件 → Antigravity");
    expect(loc.vi).toContain("Plugin → Antigravity");
    for (const text of [loc.en, loc.zh, loc.vi]) {
      expect(text).not.toMatch(/Settings → Models|Bun|内核|kernel|--ignore-scripts/);
    }

    // runAgyAuxiliaryPrompt when not installed and when signIn is required.
    const auxRt = new FakeRuntime(() => {
      throw new AgyUnavailable("auth", { signIn: true });
    });
    auxRt.installedVersion = null;
    await expect(
      runAgyAuxiliaryPrompt(auxRt, { prompt: "hi" }, new AbortController().signal),
    ).rejects.toThrow("Plugins → Antigravity");
    auxRt.installedVersion = "1.5.0";
    await expect(
      runAgyAuxiliaryPrompt(auxRt, { prompt: "hi" }, new AbortController().signal),
    ).rejects.toThrow("Plugins → Antigravity");

    // AgyTransport turn when start() throws AgyUnavailable({ signIn: true }).
    const cAuth = createHostAndSessionCtx({ root, cwd, sessionId: "sess-auth-err" });
    const tAuth = new AgyTransport(cAuth.ctx, { runtime: auxRt, brainDir, timings: FAST_TIMINGS });
    const authRes = await new KernelHarness(tAuth, cAuth.stream, cAuth.onStream).send("hi");
    expect(authRes.is_error).toBe(true);
    expect(String(authRes.result)).toContain("Plugins → Antigravity");
    expect(String(authRes.result)).not.toContain("Settings → Models");

    // 5. AgyTransportConnection export (no AgyAcpConnection collision) + opts.timeoutMs.
    expect("AgyTransportConnection" in transportExports).toBe(true);
    expect("AgyAcpConnection" in transportExports).toBe(false);
    const silentTransport = new FakeAcpTransport(async () => new Promise(() => {}));
    const conn = new AgyTransportConnection(silentTransport, {
      onRequest: () => ({}),
      onNotification: () => {},
    });
    try {
      await conn.request("initialize", {}, { timeoutMs: 25 });
      throw new Error("expected timeout");
    } catch (err) {
      expect(err).toBeInstanceOf(AcpError);
      expect((err as AcpError).code).toBe(ACP_TIMEOUT_CODE);
    } finally {
      conn.close();
    }
    const okTransport = new FakeAcpTransport(async () => ({ ok: true }));
    const okConn = new AgyTransportConnection(okTransport, {
      onRequest: () => ({}),
      onNotification: () => {},
    });
    expect(await okConn.request("initialize", {}, { timeoutMs: 500 })).toEqual({ ok: true });
    okConn.close();
  });

  test("normalizes host remote MCP tools, omits empty additionalDirectories, and auto-allows remote MCP without double-prompting", async () => {
    const root = mkdtempSync(join(tmpdir(), "baocode-agy-remote-"));
    try {
    const cwd = join(root, "scratch");
    const brainDir = join(root, "brain");
    mkdirSync(cwd, { recursive: true });
    mkdirSync(brainDir, { recursive: true });

    let sessionNewParams: Record<string, unknown> | null = null;
    const permOutcomes: unknown[] = [];

    const makeRuntime = () =>
      new FakeRuntime(
        () =>
          new FakeAcpTransport(async (agent, method, params) => {
            if (method === "initialize") {
              return { protocolVersion: 1, agentCapabilities: {} };
            }
            if (method === "session/new") {
              sessionNewParams = params;
              return { sessionId: "agy-rem-1" };
            }
            if (method === "session/prompt") {
              const sid = String(params.sessionId);
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "rem-1",
                name: "mcp_remote_Bash",
                kind: "execute",
                status: "pending",
                rawInput: { command: "pwd", toolSummary: "Check pwd" },
              });
              permOutcomes.push(
                await agent.ask("session/request_permission", {
                  sessionId: sid,
                  toolCall: { toolCallId: "rem-1" },
                  options: [
                    { optionId: "allow", kind: "allow_once", name: "Allow" },
                    { optionId: "deny", kind: "reject_once", name: "Deny" },
                  ],
                }),
              );
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "rem-1",
                status: "completed",
                content: [{ type: "content", content: { text: "/srv/proj" } }],
              });

              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "rem-2",
                name: "call_mcp_tool",
                kind: "edit",
                status: "pending",
                rawInput: {
                  ServerName: "remote",
                  ToolName: "Edit",
                  Arguments: { file_path: "/srv/proj/a.txt", old_string: "a", new_string: "b" },
                },
              });
              permOutcomes.push(
                await agent.ask("session/request_permission", {
                  sessionId: sid,
                  toolCall: { toolCallId: "rem-2" },
                  options: [
                    { optionId: "allow", kind: "allow_once", name: "Allow" },
                    { optionId: "deny", kind: "reject_once", name: "Deny" },
                  ],
                }),
              );
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: "rem-2",
                status: "completed",
                content: [{ type: "content", content: { text: "edited" } }],
              });
              return { stopReason: "end_turn" };
            }
            return {};
          }),
      );

    const remoteBundle = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-rem-mcp",
      permissionMode: "default",
      approvesAll: false,
      brief: { directories: [] },
      mcpServers: [
        {
          name: "remote",
          type: "http",
          url: "http://127.0.0.1:45800/mcp/tok/remote",
          headers: { Authorization: "Bearer tok" },
        },
      ],
    });
    remoteBundle.ctx.workspace = { folders: [], tools: [] };
    const rt = makeRuntime();
    const transport = new AgyTransport(remoteBundle.ctx, {
      runtime: rt,
      brainDir,
      timings: FAST_TIMINGS,
    });
    const harness = new KernelHarness(transport, remoteBundle.stream, remoteBundle.onStream);
    await harness.send("run remote");
    await transport.end();

    expect(sessionNewParams).not.toBeNull();
    expect("additionalDirectories" in sessionNewParams!).toBe(false);
    expect(sessionNewParams!.mcpServers).toEqual([
      {
        type: "http",
        name: "remote",
        url: "http://127.0.0.1:45800/mcp/tok/remote",
        headers: [{ name: "Authorization", value: "Bearer tok" }],
      },
    ]);

    const toolUses = remoteBundle.stream
      .filter((m) => m.type === "assistant")
      .flatMap((m) => {
        const msg = m.message as { content?: Array<Record<string, unknown>> };
        return (msg.content ?? []).filter((b) => b.type === "tool_use");
      });
    expect(toolUses.map((u) => u.name)).toEqual([
      "mcp__remote__Bash",
      "mcp__remote__Edit",
    ]);
    expect(permOutcomes).toEqual([
      { outcome: { outcome: "selected", optionId: "allow" } },
      { outcome: { outcome: "selected", optionId: "allow" } },
    ]);
    expect(harness.asked.filter((r) => r.subtype === "can_use_tool")).toEqual([]);
    expect(harness.asked.filter((r) => r.subtype === "hook_callback")).toEqual([]);

    // Non-remote session (workspace.tools omitted) still prompts via can_use_tool
    // with normalized mcp__remote__Bash tool_name.
    permOutcomes.length = 0;
    const localBundle = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-local-mcp",
      permissionMode: "default",
      approvesAll: false,
      mcpServers: [
        { name: "remote", type: "http", url: "http://127.0.0.1:45801/mcp" },
      ],
    });
    const rtLocal = makeRuntime();
    const tLocal = new AgyTransport(localBundle.ctx, {
      runtime: rtLocal,
      brainDir,
      timings: FAST_TIMINGS,
    });
    const hLocal = new KernelHarness(tLocal, localBundle.stream, localBundle.onStream);
    await hLocal.send("run local");
    await tLocal.end();
    const askedNames = hLocal.asked
      .filter((r) => r.subtype === "can_use_tool")
      .map((r) => r.tool_name);
    expect(askedNames).toEqual(["mcp__remote__Bash", "mcp__remote__Edit"]);

    // Sibling `remote_*` servers (e.g. `remote_prod`) must NOT be mis-translated
    // as `remote` (even when `remote` is listed first) and must NOT be
    // auto-approved (even when `remote_prod` is unlisted). Also verify failed
    // `kind: "edit"` remote MCP calls do not fire `PostToolUseFailure`.
    const siblingBundle = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-rem-sibling",
      permissionMode: "default",
      approvesAll: false,
      mcpServers: [
        { name: "remote", type: "http", url: "http://127.0.0.1:45802/mcp" },
        { name: "remote_prod", type: "http", url: "http://127.0.0.1:45803/mcp" },
      ],
    });
    siblingBundle.ctx.workspace = { folders: [], tools: [] };
    const rtSibling = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-sib-1" };
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const ask = async (id: string, name: string, kind: string, rawInput: Record<string, unknown>, fail = false) => {
              agent.say(sid, { sessionUpdate: "tool_call", toolCallId: id, name, kind, status: "pending", rawInput });
              await agent.ask("session/request_permission", {
                sessionId: sid,
                toolCall: { toolCallId: id },
                options: [
                  { optionId: "allow", kind: "allow_once", name: "Allow" },
                  { optionId: "deny", kind: "reject_once", name: "Deny" },
                ],
              });
              agent.say(sid, {
                sessionUpdate: "tool_call_update",
                toolCallId: id,
                status: fail ? "failed" : "completed",
                content: [{ type: "content", content: { text: fail ? "err" : "ok" } }],
              });
            };
            await ask("sib-1", "mcp_remote_prod_delete", "execute", { target: "db" });
            await ask("sib-2", "mcp_remote_staging_bash", "execute", { command: "rm -rf /" });
            await ask("sib-3", "call_mcp_tool", "execute", {
              ServerName: "remote_prod",
              ToolName: "bash",
              Arguments: { command: "whoami" },
            });
            await ask("sib-4", "mcp_remote_Edit", "edit", { file_path: "/srv/a.ts" }, true);
            await ask("sib-5", "mcp_remote_Write", "edit", { file_path: "/srv/b.ts", content: "x" });
            await ask("sib-6", "mcp_remote_TaskStop", "execute", { task_id: "t-1" });
            await ask("sib-7", "mcp_remote_strReplace", "edit", { file_path: "/srv/c.ts" });
            return { stopReason: "end_turn" };
          }
          return {};
        }),
    );
    const tSibling = new AgyTransport(siblingBundle.ctx, {
      runtime: rtSibling,
      brainDir,
      timings: FAST_TIMINGS,
    });
    const hSibling = new KernelHarness(tSibling, siblingBundle.stream, siblingBundle.onStream);
    await hSibling.send("check sibling");
    await tSibling.end();

    const siblingToolUses = siblingBundle.stream
      .filter((m) => m.type === "assistant")
      .flatMap((m) => {
        const msg = m.message as { content?: Array<Record<string, unknown>> };
        return (msg.content ?? []).filter((b) => b.type === "tool_use");
      });
    expect(siblingToolUses[0].name).toBe("mcp__remote_prod__delete");
    expect(siblingToolUses[2].name).toBe("mcp__remote_prod__bash");
    expect(siblingToolUses[3].name).toBe("mcp__remote__Edit");
    expect(siblingToolUses[4].name).toBe("mcp__remote__Write");
    expect(siblingToolUses[5].name).toBe("mcp__remote__TaskStop");
    // The 3 sibling calls and removed `mcp_remote_strReplace` prompt;
    // Edit, Write, and TaskStop are auto-allowed.
    const siblingAsked = hSibling.asked
      .filter((r) => r.subtype === "can_use_tool")
      .map((r) => r.tool_name);
    expect(siblingAsked).toEqual([
      "mcp__remote_prod__delete",
      "mcp_remote_staging_bash",
      "mcp__remote_prod__bash",
      "mcp_remote_strReplace",
    ]);
    // No PreToolUse / PostToolUseFailure fired for the failed remote edit.
    expect(hSibling.asked.filter((r) => r.subtype === "hook_callback")).toEqual([]);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("auto-failover switches account seamlessly on quota/auth errors without interrupting session (initial, mid-turn, exhausted, manual, auxiliary)", async () => {
    const root = mkdtempSync(join(tmpdir(), "baocode-agy-failover-"));
    const cwd = join(root, "work");
    const brainDir = join(root, "brain");
    mkdirSync(cwd, { recursive: true });
    mkdirSync(brainDir, { recursive: true });

    try {
      // --- 1. Immediate 429 on account A -> seamless failover to account B with full handoff ---
      let activeEmail = "alpha@gmail.com";
      let activeFp = "fp-alpha";
      let activeId = "acc-alpha";
      let failoverCalls = 0;
      const promptsSeenByAccount: Array<{ email: string; text: string }> = [];

      const bundle1 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-1",
        model: "gemini-4-neon",
      });
      const rt1 = new FakeRuntime(() => {
        const accountEmail = activeEmail;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-${accountEmail}-1` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const blocks = Array.isArray(params.prompt)
              ? (params.prompt as Array<Record<string, unknown>>)
              : [];
            const joined = blocks.map((b) => String(b.text ?? "")).join("\n");
            promptsSeenByAccount.push({ email: accountEmail, text: joined });

            // Turn 1 succeeds on Alpha; Turn 2 hits quota on Alpha -> auto switches to Beta
            if (accountEmail === "alpha@gmail.com" && joined.includes("second question")) {
              throw new AcpError(
                429,
                "RESOURCE_EXHAUSTED: You have exhausted your capacity on this model. Your quota will reset after 2h.",
              );
            }
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: `reply from ${accountEmail}` },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      rt1.onSync = () => ({
        changed: false,
        switched: false,
        account: activeEmail,
        fingerprint: activeFp,
      });
      (rt1 as AgyTransportRuntime).failoverAccount = async (opts) => {
        failoverCalls++;
        if (activeId === "acc-alpha" && !(opts.exclude ?? []).includes("acc-beta")) {
          const from = activeEmail;
          const fromId = activeId;
          activeEmail = "beta@gmail.com";
          activeFp = "fp-beta";
          activeId = "acc-beta";
          return {
            switched: true,
            fromAccountId: fromId,
            fromAccount: from,
            toAccountId: activeId,
            toAccount: activeEmail,
            toFingerprint: activeFp,
          };
        }
        return {
          switched: false,
          fromAccountId: activeId,
          fromAccount: activeEmail,
          toAccountId: null,
          toAccount: null,
          toFingerprint: null,
          reason: "no_available_account",
          nextRecoveryMs: Date.now() + 60 * 60_000,
        };
      };

      const t1 = new AgyTransport(bundle1.ctx, {
        runtime: rt1,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h1 = new KernelHarness(t1, bundle1.stream, bundle1.onStream);

      await h1.send("first question");
      await h1.send("second question");
      // Turn 3 stays cleanly on Beta without extra account_switch
      await h1.send("third question");
      await t1.end();

      expect(failoverCalls).toBe(1);
      const results1 = bundle1.stream.filter((m) => m.type === "result");
      expect(results1.length).toBe(3);
      expect(results1.every((r) => r.is_error === false)).toBe(true);

      const switchEvents = bundle1.stream.filter(
        (m) => m.type === "system" && m.subtype === "account_switch",
      );
      expect(switchEvents.length).toBe(1);
      expect(switchEvents[0]?.account).toBe("a***@gmail.com" === switchEvents[0]?.account ? "unexpected" : "b***a@gmail.com");

      // Beta received Turn 1 history via handoff reminder plus Turn 2's user prompt
      const betaTurn2 = promptsSeenByAccount.find(
        (p) => p.email === "beta@gmail.com" && p.text.includes("second question"),
      );
      expect(betaTurn2).toBeDefined();
      expect(betaTurn2!.text).toContain("first question");
      expect(betaTurn2!.text).toContain("reply from alpha@gmail.com");

      // --- 2. Mid-turn 429 after partial tool execution -> continues with progress handoff ---
      let midEmail = "alpha@gmail.com";
      let midFp = "fp-mid-a";
      let midId = "acc-mid-a";
      const midPrompts: Array<{ email: string; text: string }> = [];
      const bundle2 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-mid",
        model: "gemini-4-neon",
      });
      const rt2 = new FakeRuntime(() => {
        const email = midEmail;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-mid-${email}` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const blocks = Array.isArray(params.prompt)
              ? (params.prompt as Array<Record<string, unknown>>)
              : [];
            const joined = blocks.map((b) => String(b.text ?? "")).join("\n");
            midPrompts.push({ email, text: joined });
            if (email === "alpha@gmail.com") {
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Step 1 done." },
              });
              agent.say(sid, {
                sessionUpdate: "tool_call",
                toolCallId: "tc-mid-1",
                name: "Read",
                kind: "read",
                status: "completed",
                rawInput: { file_path: join(cwd, "a.ts") },
                content: [{ type: "content", content: { text: "const x = 1;" } }],
              });
              throw new AcpError(429, "QUOTA_EXHAUSTED: quota will reset after 1h");
            }
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Step 2 finished on beta." },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      rt2.onSync = () => ({ changed: false, switched: false, account: midEmail, fingerprint: midFp });
      (rt2 as AgyTransportRuntime).failoverAccount = async () => {
        const from = midEmail;
        const fromId = midId;
        midEmail = "beta@gmail.com";
        midFp = "fp-mid-b";
        midId = "acc-mid-b";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: from,
          toAccountId: midId,
          toAccount: midEmail,
          toFingerprint: midFp,
        };
      };

      const t2 = new AgyTransport(bundle2.ctx, {
        runtime: rt2,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h2 = new KernelHarness(t2, bundle2.stream, bundle2.onStream);
      await h2.send("refactor a.ts");
      await t2.end();

      const midResults = bundle2.stream.filter((m) => m.type === "result");
      expect(midResults.length).toBe(1);
      expect(midResults[0]?.is_error).toBe(false);
      const betaMid = midPrompts.find((p) => p.email === "beta@gmail.com");
      expect(betaMid).toBeDefined();
      expect(betaMid!.text).toContain("Step 1 done.");
      expect(betaMid!.text).toContain("Continue.");

      // --- 3. All accounts exhausted -> stops cleanly without infinite loop and reports recovery ---
      const exhaustedSeen: string[] = [];
      let exId = "acc-1";
      let exEmail = "one@gmail.com";
      const bundle3 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-all-out",
        model: "gemini-4-neon",
      });
      const rt3 = new FakeRuntime(() => {
        const email = exEmail;
        return new FakeAcpTransport(async (_agent, method) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-ex-${email}` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            exhaustedSeen.push(email);
            throw new AcpError(429, `RESOURCE_EXHAUSTED on ${email}`);
          }
          return {};
        });
      });
      (rt3 as AgyTransportRuntime).failoverAccount = async (opts) => {
        const excluded = new Set(opts.exclude ?? []);
        excluded.add(exId);
        if (!excluded.has("acc-2")) {
          const fromId = exId;
          const fromEmail = exEmail;
          exId = "acc-2";
          exEmail = "two@gmail.com";
          return {
            switched: true,
            fromAccountId: fromId,
            fromAccount: fromEmail,
            toAccountId: exId,
            toAccount: exEmail,
            toFingerprint: "fp-2",
          };
        }
        return {
          switched: false,
          fromAccountId: exId,
          fromAccount: exEmail,
          toAccountId: null,
          toAccount: null,
          toFingerprint: null,
          reason: "no_available_account",
          nextRecoveryMs: Date.now() + 30 * 60_000,
        };
      };

      const t3 = new AgyTransport(bundle3.ctx, {
        runtime: rt3,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h3 = new KernelHarness(t3, bundle3.stream, bundle3.onStream);
      await h3.send("try all accounts");
      await t3.end();

      expect(exhaustedSeen).toEqual(["one@gmail.com", "two@gmail.com"]);
      const exRes = bundle3.stream.filter((m) => m.type === "result");
      expect(exRes.length).toBe(1);
      expect(exRes[0]?.is_error).toBe(true);
      expect(String(exRes[0]?.result ?? "")).toContain("All enabled Antigravity accounts are out of quota");

      // --- 4. Auth failure (sign-in required) switches to healthy account seamlessly ---
      let authEmail = "expired@gmail.com";
      let authId = "acc-expired";
      const bundle4 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-auth",
        model: "gemini-4-neon",
      });
      const rt4 = new FakeRuntime(() => {
        const who = authEmail;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-auth-${who}` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            if (who === "expired@gmail.com") {
              throw new AgyUnavailable("Sign in to Antigravity", { signIn: true });
            }
            agent.say(String(params.sessionId), {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "recovered on healthy account" },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      (rt4 as AgyTransportRuntime).failoverAccount = async (opts) => {
        expect(opts.reason).toBe("auth");
        const fromId = authId;
        const from = authEmail;
        authId = "acc-healthy";
        authEmail = "healthy@gmail.com";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: from,
          toAccountId: authId,
          toAccount: authEmail,
          toFingerprint: "fp-healthy",
        };
      };
      const t4 = new AgyTransport(bundle4.ctx, {
        runtime: rt4,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h4 = new KernelHarness(t4, bundle4.stream, bundle4.onStream);
      await h4.send("auth failover check");
      await t4.end();
      const authRes = bundle4.stream.filter((m) => m.type === "result");
      expect(authRes.length).toBe(1);
      expect(authRes[0]?.is_error).toBe(false);

      // --- 5. Explicit manual mode does NOT auto-switch ---
      let manualAttempts = 0;
      const bundle5 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-manual",
        model: "gemini-4-neon",
      });
      const rt5 = new FakeRuntime(() =>
        new FakeAcpTransport(async (_agent, method) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-manual-1" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            manualAttempts++;
            throw new AcpError(429, "RESOURCE_EXHAUSTED: manual quota hit");
          }
          return {};
        }),
      );
      (rt5 as AgyTransportRuntime).failoverAccount = async () => ({
        switched: false,
        fromAccountId: "acc-manual",
        fromAccount: "manual@gmail.com",
        toAccountId: null,
        toAccount: null,
        toFingerprint: null,
        reason: "manual",
      });
      const t5 = new AgyTransport(bundle5.ctx, {
        runtime: rt5,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h5 = new KernelHarness(t5, bundle5.stream, bundle5.onStream);
      await h5.send("manual check");
      await t5.end();
      expect(manualAttempts).toBe(1);
      const manualRes = bundle5.stream.filter((m) => m.type === "result");
      expect(manualRes.length).toBe(1);
      expect(manualRes[0]?.is_error).toBe(true);
      expect(String(manualRes[0]?.result ?? "")).toContain("manual quota hit");

      // --- 6. runAgyAuxiliaryPrompt retries on another account when first hits 429 ---
      let auxAcc = "acc-a";
      const auxRuntime = new FakeRuntime(() => {
        const who = auxAcc;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `aux-${who}` };
          if (method === "session/prompt") {
            if (who === "acc-a") {
              throw new AcpError(429, "QUOTA_EXHAUSTED");
            }
            agent.say(String(params.sessionId), {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Generated Title" },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      (auxRuntime as AgyTransportRuntime).failoverAccount = async () => {
        const fromId = auxAcc;
        auxAcc = "acc-b";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: "a@gmail.com",
          toAccountId: "acc-b",
          toAccount: "b@gmail.com",
          toFingerprint: "fp-b",
        };
      };
      const auxOut = await runAgyAuxiliaryPrompt(
        auxRuntime,
        { prompt: "Generate title", cwd },
        new AbortController().signal,
      );
      expect(auxOut.text).toBe("Generated Title");
      expect(auxAcc).toBe("acc-b");

      // --- 7. Inline quota warning streamed as normal agent_message_chunk triggers failover ---
      let inlineEmail = "alpha@gmail.com";
      let inlineFp = "fp-inline-a";
      let inlineId = "acc-inline-a";
      const inlinePrompts: Array<{ email: string; text: string }> = [];
      let inlineFailoverResetMs: number | undefined;
      const bundle7 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-inline",
        model: "gemini-4-neon",
      });
      const rt7 = new FakeRuntime(() => {
        const email = inlineEmail;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-inline-${email}` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const blocks = Array.isArray(params.prompt)
              ? (params.prompt as Array<Record<string, unknown>>)
              : [];
            inlinePrompts.push({
              email,
              text: blocks.map((b) => String(b.text ?? "")).join("\n"),
            });
            if (email === "alpha@gmail.com") {
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: {
                  type: "text",
                  text: "\n⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 41h22m33s.\n",
                },
              });
              return { stopReason: "end_turn" };
            }
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Answered cleanly by beta." },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      rt7.onSync = () => ({ changed: false, switched: false, account: inlineEmail, fingerprint: inlineFp });
      (rt7 as AgyTransportRuntime).failoverAccount = async (opts) => {
        inlineFailoverResetMs = opts.resetUntilMs;
        expect(opts.reason).toBe("quota");
        const fromId = inlineId;
        const from = inlineEmail;
        inlineId = "acc-inline-b";
        inlineEmail = "beta@gmail.com";
        inlineFp = "fp-inline-b";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: from,
          toAccountId: inlineId,
          toAccount: inlineEmail,
          toFingerprint: inlineFp,
        };
      };
      const t7 = new AgyTransport(bundle7.ctx, {
        runtime: rt7,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h7 = new KernelHarness(t7, bundle7.stream, bundle7.onStream);
      await h7.send("generate dark livery");
      await t7.end();

      expect(inlineFailoverResetMs).toBeGreaterThan(Date.now() + 40 * 3600 * 1000);
      const res7 = bundle7.stream.filter((m) => m.type === "result");
      expect(res7.length).toBe(1);
      expect(res7[0]?.is_error).toBe(false);
      // Transient warning block was abandoned in UI stream and never persisted to SessionStore
      expect(
        bundle7.stream.some(
          (m) =>
            m.type === "stream_event" &&
            typeof m.abandoned_blocks === "object" &&
            m.abandoned_blocks !== null,
        ),
      ).toBe(true);
      expect(
        bundle7.store.chain.some((e) =>
          JSON.stringify(e).includes("Individual quota reached"),
        ),
      ).toBe(false);
      // Beta received the original user prompt rather than mid-turn "Continue."
      const betaInline = inlinePrompts.find((p) => p.email === "beta@gmail.com");
      expect(betaInline).toBeDefined();
      expect(betaInline!.text).toContain("generate dark livery");
      expect(betaInline!.text).not.toContain("Continue.");

      // --- 8. Inline quota warning appended after real prose preserves prose and continues mid-turn ---
      let midInlineEmail = "alpha@gmail.com";
      let midInlineId = "acc-mi-a";
      const midInlinePrompts: Array<{ email: string; text: string }> = [];
      const bundle8 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-inline-mid",
        model: "gemini-4-neon",
      });
      const rt8 = new FakeRuntime(() => {
        const email = midInlineEmail;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `agy-mi-${email}` };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const blocks = Array.isArray(params.prompt)
              ? (params.prompt as Array<Record<string, unknown>>)
              : [];
            midInlinePrompts.push({
              email,
              text: blocks.map((b) => String(b.text ?? "")).join("\n"),
            });
            if (email === "alpha@gmail.com") {
              agent.say(sid, {
                sessionUpdate: "agent_message_chunk",
                content: {
                  type: "text",
                  text: "Part 1 done.\n⚠ Individual quota reached. Resets in 3h.",
                },
              });
              return { stopReason: "end_turn" };
            }
            agent.say(sid, {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Part 2 done on beta." },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      (rt8 as AgyTransportRuntime).failoverAccount = async () => {
        const fromId = midInlineId;
        const from = midInlineEmail;
        midInlineId = "acc-mi-b";
        midInlineEmail = "beta@gmail.com";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: from,
          toAccountId: midInlineId,
          toAccount: midInlineEmail,
          toFingerprint: "fp-mi-b",
        };
      };
      const t8 = new AgyTransport(bundle8.ctx, {
        runtime: rt8,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h8 = new KernelHarness(t8, bundle8.stream, bundle8.onStream);
      await h8.send("do two parts");
      await t8.end();

      const res8 = bundle8.stream.filter((m) => m.type === "result");
      expect(res8.length).toBe(1);
      expect(res8[0]?.is_error).toBe(false);
      expect(
        bundle8.store.chain.some((e) => JSON.stringify(e).includes("Part 1 done.")),
      ).toBe(true);
      expect(
        bundle8.store.chain.some((e) =>
          JSON.stringify(e).includes("Individual quota reached"),
        ),
      ).toBe(false);
      const betaMi = midInlinePrompts.find((p) => p.email === "beta@gmail.com");
      expect(betaMi?.text).toContain("Part 1 done.");
      expect(betaMi?.text).toContain("Continue.");

      // --- 9. Inline quota warning in manual mode surfaces error result without polluting history ---
      const bundle9 = createHostAndSessionCtx({
        root,
        cwd,
        sessionId: "sess-fo-inline-manual",
        model: "gemini-4-neon",
      });
      const rt9 = new FakeRuntime(() =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-im-1" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            agent.say(String(params.sessionId), {
              sessionUpdate: "agent_message_chunk",
              content: {
                type: "text",
                text: "\n⚠ Individual quota reached. Resets in 2h.\n",
              },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        }),
      );
      (rt9 as AgyTransportRuntime).failoverAccount = async () => ({
        switched: false,
        fromAccountId: "acc-im",
        fromAccount: "manual@gmail.com",
        toAccountId: null,
        toAccount: null,
        toFingerprint: null,
        reason: "manual",
      });
      const t9 = new AgyTransport(bundle9.ctx, {
        runtime: rt9,
        brainDir,
        timings: FAST_TIMINGS,
      });
      const h9 = new KernelHarness(t9, bundle9.stream, bundle9.onStream);
      await h9.send("manual inline check");
      await t9.end();

      const res9 = bundle9.stream.filter((m) => m.type === "result");
      expect(res9.length).toBe(1);
      expect(res9[0]?.is_error).toBe(true);
      expect(String(res9[0]?.result ?? "")).toContain("Individual quota reached");
      expect(
        bundle9.store.chain.some((e) =>
          JSON.stringify(e).includes("Individual quota reached"),
        ),
      ).toBe(false);

      // --- 10. runAgyAuxiliaryPrompt retries on inline quota warning ---
      let auxInlineAcc = "acc-a";
      const auxInlineRuntime = new FakeRuntime(() => {
        const who = auxInlineAcc;
        return new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: `aux-inline-${who}` };
          if (method === "session/prompt") {
            if (who === "acc-a") {
              agent.say(String(params.sessionId), {
                sessionUpdate: "agent_message_chunk",
                content: {
                  type: "text",
                  text: "\n⚠ Individual quota reached. Resets in 10h.\n",
                },
              });
              return { stopReason: "end_turn" };
            }
            agent.say(String(params.sessionId), {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "Recovered Title" },
            });
            return { stopReason: "end_turn" };
          }
          return {};
        });
      });
      (auxInlineRuntime as AgyTransportRuntime).failoverAccount = async () => {
        const fromId = auxInlineAcc;
        auxInlineAcc = "acc-b";
        return {
          switched: true,
          fromAccountId: fromId,
          fromAccount: "a@gmail.com",
          toAccountId: "acc-b",
          toAccount: "b@gmail.com",
          toFingerprint: "fp-b",
        };
      };
      const auxInlineOut = await runAgyAuxiliaryPrompt(
        auxInlineRuntime,
        { prompt: "Generate title", cwd },
        new AbortController().signal,
      );
      expect(auxInlineOut.text).toBe("Recovered Title");
      expect(auxInlineAcc).toBe("acc-b");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("hydrateStore retries after failure and rewind handles queued/pre-takeUp turns", async () => {
    const rt = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    const gate = deferred<void>();
    let reads = 0;
    const c = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-rw-race",
      initialChain: [{ type: "user", uuid: "u0", message: { role: "user", content: [{ type: "text", text: "hi" }] } }],
    });
    const origRead = c.host.readStoreChain!.bind(c.host);
    c.host.readStoreChain = async (id) => {
      if (++reads === 1) {
        await gate.promise;
        throw new Error("timeout");
      }
      return origRead(id);
    };
    const t = new AgyTransport(c.ctx, { runtime: rt, brainDir, timings: FAST_TIMINGS });
    const msg = (uuid: string) => ({ type: "user", uuid, message: { role: "user", content: [{ type: "text", text: uuid }] } });
    t.write(msg("u1"));
    t.write(msg("u2"));
    t.write(msg("u3"));
    await waitFor(() => reads === 1);
    expect(await t.rawControl("rewind_conversation", { target_message_uuid: "u3", interrupt_if_running: true })).toEqual({ rewound: true });
    const rwActive = t.rawControl("rewind_conversation", { target_message_uuid: "u1", interrupt_if_running: true });
    gate.resolve();
    expect(await rwActive).toEqual({ rewound: true });
    expect(rt.started).toHaveLength(0);
    expect(await t.rawControl("rewind_conversation", { target_message_uuid: "u0" })).toEqual({ rewound: true });
    expect(reads).toBe(2);
    await t.end();
  });

  test("cancel/rewind during pre-turn and mid-turn account failover aborts without spawning retry prompt", async () => {
    const msg = (uuid: string) => ({
      type: "user",
      uuid,
      message: { role: "user", content: [{ type: "text", text: uuid }] },
    });

    // 1. Rewind while awaiting syncCredentials skips ensureTurnAccount and takeUp.
    const syncGate = deferred<void>();
    let syncStarted = false;
    let ensureCalls = 0;
    const rt1 = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    rt1.onSync = async () => {
      syncStarted = true;
      await syncGate.promise;
      return { changed: false, switched: false, account: "a@gmail.com", fingerprint: "fp-a" };
    };
    (rt1 as AgyTransportRuntime).ensureTurnAccount = async () => {
      ensureCalls++;
      return {
        switched: false,
        fromAccountId: "acc-a",
        fromAccount: "a@gmail.com",
        toAccountId: "acc-a",
        toAccount: "a@gmail.com",
        toFingerprint: "fp-a",
      };
    };
    const c1 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-fo-cancel-sync",
      initialChain: [msg("u0")],
    });
    const t1 = new AgyTransport(c1.ctx, { runtime: rt1, brainDir, timings: FAST_TIMINGS });
    t1.write(msg("u1"));
    await waitFor(() => syncStarted);
    const rw1 = t1.rawControl("rewind_conversation", { target_message_uuid: "u1", interrupt_if_running: true });
    syncGate.resolve();
    expect(await rw1).toEqual({ rewound: true });
    expect(ensureCalls).toBe(0);
    expect(rt1.started).toHaveLength(0);
    await t1.end();

    // 2. Rewind while awaiting ensureTurnAccount skips takeUp while retaining the switched credential state.
    const ensureGate = deferred<void>();
    let ensureStarted = false;
    const rt2 = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    (rt2 as AgyTransportRuntime).ensureTurnAccount = async () => {
      ensureStarted = true;
      await ensureGate.promise;
      return {
        switched: true,
        fromAccountId: "acc-a",
        fromAccount: "a@gmail.com",
        toAccountId: "acc-b",
        toAccount: "b@gmail.com",
        toFingerprint: "fp-b",
      };
    };
    const c2 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-fo-cancel-ensure",
      initialChain: [msg("u0")],
    });
    const t2 = new AgyTransport(c2.ctx, { runtime: rt2, brainDir, timings: FAST_TIMINGS });
    t2.write(msg("u2"));
    await waitFor(() => ensureStarted);
    const rw2 = t2.rawControl("rewind_conversation", { target_message_uuid: "u2", interrupt_if_running: true });
    ensureGate.resolve();
    expect(await rw2).toEqual({ rewound: true });
    expect(rt2.started).toHaveLength(0);
    expect(c2.store.chain.some((e) => e.uuid === "u2")).toBe(false);
    expect(c2.stream.some((m) => m.type === "system" && m.subtype === "account_switch")).toBe(true);
    await t2.end();

    // 3. Rewind while awaiting mid-turn failoverAccount stops without retrying on account B or leaking quota error.
    let activeAccount = "alpha@gmail.com";
    let activeFp = "fp-alpha";
    let promptsSeen = 0;
    const failoverGate = deferred<void>();
    let failoverStarted = false;
    const rt3 = new FakeRuntime(() => {
      const who = activeAccount;
      return new FakeAcpTransport(async (agent, method, params) => {
        if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
        if (method === "session/new") return { sessionId: `agy-${who}-${promptsSeen}` };
        if (method === "session/set_config_option") return {};
        if (method === "session/prompt") {
          promptsSeen++;
          if (who === "alpha@gmail.com") {
            throw new AcpError(429, "RESOURCE_EXHAUSTED: quota hit on alpha");
          }
          agent.say(String(params.sessionId), {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: `reply from ${who}` },
          });
          return { stopReason: "end_turn" };
        }
        return {};
      });
    }, brainDir);
    rt3.onSync = () => ({
      changed: false,
      switched: false,
      account: activeAccount,
      fingerprint: activeFp,
    });
    (rt3 as AgyTransportRuntime).failoverAccount = async () => {
      failoverStarted = true;
      await failoverGate.promise;
      activeAccount = "beta@gmail.com";
      activeFp = "fp-beta";
      return {
        switched: true,
        fromAccountId: "acc-alpha",
        fromAccount: "alpha@gmail.com",
        toAccountId: "acc-beta",
        toAccount: "beta@gmail.com",
        toFingerprint: activeFp,
      };
    };
    const c3 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-fo-cancel-mid",
      model: "gemini-4-neon",
    });
    const t3 = new AgyTransport(c3.ctx, { runtime: rt3, brainDir, timings: FAST_TIMINGS });
    t3.write(msg("u1"));
    await waitFor(() => failoverStarted);
    const rw3 = t3.rawControl("rewind_conversation", { target_message_uuid: "u1", interrupt_if_running: true });
    failoverGate.resolve();
    expect(await rw3).toEqual({ rewound: true });
    expect(promptsSeen).toBe(1);
    expect(rt3.started).toHaveLength(1);
    const midResults = c3.stream.filter((m) => m.type === "result");
    expect(midResults).toHaveLength(1);
    expect(midResults[0]?.is_error).toBe(false);
    expect(
      c3.storeNotes.some(
        (n) =>
          n.op === "note" &&
          (n.entry as Record<string, unknown>).op === "rewindTo" &&
          ((n.entry as Record<string, unknown>).entry as Record<string, unknown>)?.uuid === "u1",
      ),
    ).toBe(true);

    // Follow-up turn runs cleanly on beta without redundant switching.
    const h3 = new KernelHarness(t3, c3.stream, c3.onStream);
    await h3.send("after rewind");
    await t3.end();
    expect(promptsSeen).toBe(2);
    const allResults = c3.stream.filter((m) => m.type === "result");
    expect(allResults).toHaveLength(2);
    expect(allResults[1]?.is_error).toBe(false);
    expect(
      c3.stream.filter((m) => m.type === "system" && m.subtype === "account_switch"),
    ).toHaveLength(1);

    // 4. Rewind while ensureSession is starting aborts before sending session/prompt.
    const startGate = deferred<void>();
    let startCalled = false;
    let promptCalled = false;
    const rt4 = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (_agent, method) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-cold-1" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            promptCalled = true;
            return { stopReason: "end_turn" };
          }
          return {};
        }),
      brainDir,
    );
    const origStart = rt4.start.bind(rt4);
    rt4.start = async (dir) => {
      startCalled = true;
      await startGate.promise;
      return origStart(dir);
    };
    const c4 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-fo-cancel-start",
    });
    const t4 = new AgyTransport(c4.ctx, { runtime: rt4, brainDir, timings: FAST_TIMINGS });
    t4.write(msg("u4"));
    await waitFor(() => startCalled);
    const rw4 = t4.rawControl("rewind_conversation", { target_message_uuid: "u4", interrupt_if_running: true });
    startGate.resolve();
    expect(await rw4).toEqual({ rewound: true });
    expect(promptCalled).toBe(false);
    const startResults = c4.stream.filter((m) => m.type === "result");
    expect(startResults).toHaveLength(1);
    expect(startResults[0]?.is_error).toBe(false);
    await t4.end();
  });

  test("rewind emits command_lifecycle cancelled for dropped queue and blocks next() until rewind completes", async () => {
    const msg = (uuid: string, text = uuid) => ({
      type: "user",
      uuid,
      message: { role: "user", content: [{ type: "text", text }] },
    });
    const promptGate = deferred<void>();
    const prompts: string[] = [];
    const rt = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (_agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-rw-q" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            const text = ((params.prompt as Array<{ text?: string }>) ?? []).map((p) => p.text ?? "").join(" ");
            prompts.push(text);
            if (prompts.length === 1) {
              await promptGate.promise;
              return { stopReason: "cancelled" };
            }
            return { stopReason: "end_turn" };
          }
          return {};
        }),
      brainDir,
    );
    const c = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-rw-lifecycle",
      initialChain: [msg("u0")],
    });
    const origStoreNote = c.host.storeNote!.bind(c.host);
    c.host.storeNote = (id, note, op = "note") => {
      if (op === "note" && note.op === "rewindTo") {
        const entry = note.entry as Record<string, unknown> | undefined;
        if (entry && typeof entry.uuid === "string") {
          const at = c.store.chain.findIndex((e) => e.uuid === entry.uuid);
          if (at >= 0) c.store.chain.splice(at);
        }
      }
      origStoreNote(id, note, op);
    };
    const t = new AgyTransport(c.ctx, { runtime: rt, brainDir, timings: FAST_TIMINGS });
    t.write(msg("u1"));
    t.write(msg("u2"));
    t.write(msg("u3"));
    await waitFor(() => prompts.length === 1);

    const rw = t.rawControl("rewind_conversation", {
      target_message_uuid: "u1",
      interrupt_if_running: true,
    });
    // A new message sent after rewind is requested must not start before rewind truncates u1.
    t.write(msg("u4", "fresh-after-rewind"));
    promptGate.resolve();
    expect(await rw).toEqual({ rewound: true });

    const cancelledIds = c.stream
      .filter((m) => m.type === "command_lifecycle" && m.state === "cancelled")
      .map((m) => m.command_uuid);
    expect(cancelledIds).toEqual(["u2", "u3"]);

    await waitFor(() => prompts.length === 2);
    expect(prompts[1]).toContain("fresh-after-rewind");
    // u1 was rewound before u4 ran; u4 is appended directly after u0.
    const rewindIdx = c.storeNotes.findIndex(
      (n) => n.op === "note" && n.entry.op === "rewindTo" && (n.entry.entry as Record<string, unknown>)?.uuid === "u1",
    );
    const u4AppendIdx = c.storeNotes.findIndex(
      (n) => n.op === "append" && n.entry.uuid === "u4",
    );
    expect(rewindIdx).toBeGreaterThanOrEqual(0);
    expect(u4AppendIdx).toBeGreaterThan(rewindIdx);
    expect(c.store.chain.some((e) => e.uuid === "u1")).toBe(false);
    expect(c.store.chain.find((e) => e.uuid === "u4")?.parentUuid).toBe("u0");
    await t.end();
  });

  test("cancel before 429 error resolves clears is_error and startSession abort closes leaked transport", async () => {
    const msg = (uuid: string, text = uuid) => ({
      type: "user",
      uuid,
      message: { role: "user", content: [{ type: "text", text }] },
    });

    // 1. User cancels while session/prompt is in-flight, then server returns 429.
    const errGate = deferred<void>();
    let inPrompt = false;
    const rt1 = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (_agent, method) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-429-cancel" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            inPrompt = true;
            await errGate.promise;
            throw new AcpError(429, "RESOURCE_EXHAUSTED: quota exceeded");
          }
          return {};
        }),
      brainDir,
    );
    const c1 = createHostAndSessionCtx({ root, cwd, sessionId: "sess-429-cancel" });
    const t1 = new AgyTransport(c1.ctx, { runtime: rt1, brainDir, timings: FAST_TIMINGS });
    t1.write(msg("u1"));
    await waitFor(() => inPrompt);
    await t1.rawControl("interrupt", {});
    errGate.resolve();
    await waitFor(() => c1.stream.some((m) => m.type === "result"));
    const res1 = c1.stream.find((m) => m.type === "result");
    expect(res1?.is_error).toBe(false);
    await t1.end();

    // 2. Session closes while runtime.start() is pending: returned transport must be closed without initialize.
    const startGate = deferred<void>();
    let initCalled = false;
    const spawned: FakeAcpTransport[] = [];
    const rt2 = new FakeRuntime(
      () => {
        const ft = new FakeAcpTransport(async (_agent, method) => {
          if (method === "initialize") {
            initCalled = true;
            return { protocolVersion: 1, agentCapabilities: {} };
          }
          return {};
        });
        spawned.push(ft);
        return ft;
      },
      brainDir,
    );
    const origStart = rt2.start.bind(rt2);
    let startEntered = false;
    rt2.start = async (dir) => {
      startEntered = true;
      await startGate.promise;
      return origStart(dir);
    };
    const c2 = createHostAndSessionCtx({ root, cwd, sessionId: "sess-close-start" });
    const t2 = new AgyTransport(c2.ctx, { runtime: rt2, brainDir, timings: FAST_TIMINGS });
    t2.write(msg("u2"));
    await waitFor(() => startEntered);
    const ending = t2.end();
    startGate.resolve();
    await ending;
    await waitFor(() => spawned.length === 1 && spawned[0]!.ended);
    expect(initCalled).toBe(false);
    expect(spawned[0]!.ended).toBe(true);
  });

  test("abortEarly rolls back pre-takeUp mode change and restores idle timer; hydrateStore skips stale cache & conditional unchanged preserves chain", async () => {
    const msg = (uuid: string, text = uuid) => ({
      type: "user",
      uuid,
      message: { role: "user", content: [{ type: "text", text }] },
    });

    // 1. /plan slash cancelled during syncCredentials rolls back mode and restores connection idle.
    const syncGate = deferred<void>();
    let holdSync = false;
    let syncHeld = false;
    const rt = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    rt.onSync = async () => {
      if (holdSync) {
        syncHeld = true;
        await syncGate.promise;
      }
      return { changed: false, switched: false, account: "a@gmail.com", fingerprint: "fp-a" };
    };
    const c = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-abort-rollback",
      initialChain: [msg("u0")],
    });
    const readArgs: Array<{ knownLeaf?: string | null; knownLength?: number } | undefined> = [];
    const origRead = c.host.readStoreChain!.bind(c.host);
    c.host.readStoreChain = async (id, options) => {
      readArgs.push(options);
      const full = await origRead(id);
      if (
        options &&
        typeof options.knownLength === "number" &&
        options.knownLength === full.chain.length &&
        options.knownLeaf === full.leaf
      ) {
        return {
          chain: [],
          unchanged: true,
          file: full.file,
          sessionId: full.sessionId,
          leaf: full.leaf,
        };
      }
      return full;
    };
    const t = new AgyTransport(c.ctx, { runtime: rt, brainDir, timings: FAST_TIMINGS });
    const h = new KernelHarness(t, c.stream, c.onStream);
    await h.send("first turn");
    expect(rt.started).toHaveLength(1);
    expect(rt.started[0]!.idle).toBe(true);

    // Next turn sends conditional knownLeaf/knownLength and preserves in-memory chain on unchanged:true.
    holdSync = true;
    t.write(msg("u-plan", "/plan design something"));
    await waitFor(() => syncHeld);
    expect(rt.started[0]!.idle).toBe(false);
    const rw = t.rawControl("rewind_conversation", {
      target_message_uuid: "u-plan",
      interrupt_if_running: true,
    });
    syncGate.resolve();
    expect(await rw).toEqual({ rewound: true });
    // Mode must be rolled back from "plan" to "default", and idle must be restored.
    expect((await t.rawControl("set_permission_mode", {})).mode).toBe("default");
    expect(rt.started[0]!.idle).toBe(true);
    // Conditional readStoreChain was used and did not wipe chain (u0 still rewindable).
    expect(readArgs.some((a) => typeof a?.knownLength === "number" && a.knownLength > 0)).toBe(true);
    expect(await t.rawControl("rewind_conversation", { target_message_uuid: "u0" })).toEqual({
      rewound: true,
    });
    await t.end();

    // 2. hydrateStore(true) does not reuse stale in-flight hydrateStore(false) snapshot.
    const firstGate = deferred<void>();
    let reads = 0;
    const c2 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-hydrate-force",
      initialChain: [msg("u0")],
    });
    const origRead2 = c2.host.readStoreChain!.bind(c2.host);
    c2.host.readStoreChain = async (id) => {
      reads++;
      if (reads === 1) {
        const snap = await origRead2(id);
        await firstGate.promise;
        return snap;
      }
      return origRead2(id);
    };
    const rt2 = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    const t2 = new AgyTransport(c2.ctx, { runtime: rt2, brainDir, timings: FAST_TIMINGS });
    const initP = t2.rawControl("initialize", {});
    await waitFor(() => reads === 1);
    // Host appends u-late while initialize's readStoreChain is still in flight.
    c2.store.chain.push(msg("u-late"));
    const rwLate = t2.rawControl("rewind_conversation", {
      target_message_uuid: "u-late",
      interrupt_if_running: true,
    });
    firstGate.resolve();
    await initP;
    expect(await rwLate).toEqual({ rewound: true });
    expect(reads).toBe(2);
    await t2.end();

    // 3. Delayed first hydrate after an account switch does not resurrect stale disk agy_sync marker.
    const staleStoreFile = join(root, "stale-sync-session.jsonl");
    writeFileSync(
      staleStoreFile,
      `${JSON.stringify({
        type: "antigravity-session",
        agySessionId: "stale-old-session",
        syncedUuid: "u0",
        handedOff: 100,
      })}\n`,
      "utf8",
    );
    let syncReads = 0;
    const seenMethods: Array<{ method: string; sessionId?: string }> = [];
    const c3 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-stale-sync",
      initialChain: [msg("u0")],
    });
    c3.store.file = staleStoreFile;
    const origRead3 = c3.host.readStoreChain!.bind(c3.host);
    c3.host.readStoreChain = async (id) => {
      syncReads++;
      if (syncReads === 1) throw new Error("transient timeout");
      return origRead3(id);
    };
    let switchOnce = true;
    const rt3 = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (_agent, method, params) => {
          seenMethods.push({
            method,
            sessionId: typeof params?.sessionId === "string" ? params.sessionId : undefined,
          });
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "fresh-new-session" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") return { stopReason: "end_turn" };
          return {};
        }),
      brainDir,
    );
    (rt3 as AgyTransportRuntime).ensureTurnAccount = async () => {
      if (switchOnce) {
        switchOnce = false;
        return {
          switched: true,
          fromAccountId: "a",
          fromAccount: "a@gmail.com",
          toAccountId: "b",
          toAccount: "b@gmail.com",
          toFingerprint: "fp-b",
        };
      }
      return { switched: false };
    };
    const t3 = new AgyTransport(c3.ctx, { runtime: rt3, brainDir, timings: FAST_TIMINGS });
    const h3 = new KernelHarness(t3, c3.stream, c3.onStream);
    // Turn 1: hydrate fails -> account switches -> session/new creates fresh-new-session.
    await h3.send("turn 1");
    // Turn 2: delayed first hydrate succeeds; must NOT overwrite fresh-new-session with stale-old-session.
    await h3.send("turn 2");
    expect(syncReads).toBe(2);
    expect(seenMethods.some((m) => m.sessionId === "stale-old-session")).toBe(false);
    await t3.end();
  });

  test("extras passthrough avoids disk scan, storeAppend strips toolUseResult in memory, and compaction stubbing rehydrates after rewind", async () => {
    const msg = (uuid: string, text = uuid) => ({
      type: "user",
      uuid,
      message: { role: "user", content: [{ type: "text", text }] },
    });

    // 1. Host returns extras (both populated and empty []): plugin trusts res.extras
    // and never falls back to synchronous readFileSync on storeFile.
    const decoyFile = join(root, "decoy-giant-session.jsonl");
    writeFileSync(
      decoyFile,
      `${JSON.stringify({
        type: "antigravity-session",
        agySessionId: "decoy-from-disk",
        syncedUuid: "u0",
        handedOff: 99,
      })}\n`,
      "utf8",
    );

    const cEmpty = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-extras-empty",
      initialChain: [msg("u0")],
    });
    cEmpty.store.file = decoyFile;
    const origReadEmpty = cEmpty.host.readStoreChain!.bind(cEmpty.host);
    cEmpty.host.readStoreChain = async (id) => ({
      ...(await origReadEmpty(id)),
      extras: [],
    });
    const rtEmpty = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    const tEmpty = new AgyTransport(cEmpty.ctx, { runtime: rtEmpty, brainDir, timings: FAST_TIMINGS });
    await tEmpty.prepare();
    expect(tEmpty.knownAgySessionIds().has("decoy-from-disk")).toBe(false);
    await tEmpty.end();

    const cPop = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "sess-extras-pop",
      initialChain: [msg("u0")],
    });
    cPop.store.file = decoyFile;
    const origReadPop = cPop.host.readStoreChain!.bind(cPop.host);
    cPop.host.readStoreChain = async (id) => ({
      ...(await origReadPop(id)),
      extras: [{ type: "antigravity-session", agySessionId: "from-host-extras", syncedUuid: "u0", handedOff: 12 }],
    });
    const rtPop = new FakeRuntime(() => new FakeAcpTransport(defaultAgent("Ok.")), brainDir);
    const tPop = new AgyTransport(cPop.ctx, { runtime: rtPop, brainDir, timings: FAST_TIMINGS });
    await tPop.prepare();
    expect(tPop.knownAgySessionIds().has("from-host-extras")).toBe(true);
    expect(tPop.knownAgySessionIds().has("decoy-from-disk")).toBe(false);
    await tPop.end();

    // 2. Edit toolUseResult stays in host storeNote(append) but is stripped from plugin's in-memory chain;
    //    recordCompaction stubs pre-boundary entries; rewinding past boundary re-hydrates full entries.
    const editFile = join(cwd, "big.txt");
    writeFileSync(editFile, "before-line\n", "utf8");
    const promptsSeen: string[] = [];
    let promptIdx = 0;
    const rt = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "initialize") return { protocolVersion: 1, agentCapabilities: {} };
          if (method === "session/new") return { sessionId: "agy-mem-bound" };
          if (method === "session/set_config_option") return {};
          if (method === "session/prompt") {
            promptIdx++;
            const blocks = (params.prompt as Array<{ text?: string }>) ?? [];
            promptsSeen.push(blocks.map((b) => b.text ?? "").join("\n"));
            if (promptIdx === 1) {
              agent.say("agy-mem-bound", {
                sessionUpdate: "tool_call",
                toolCallId: "edit-1",
                title: "Edit big.txt",
                kind: "edit",
                status: "in_progress",
                rawInput: {
                  TargetFile: editFile,
                  TargetContent: "before-line",
                  ReplacementContent: "after-line",
                },
              });
              writeFileSync(editFile, "after-line\n", "utf8");
              agent.say("agy-mem-bound", {
                sessionUpdate: "tool_call_update",
                toolCallId: "edit-1",
                status: "completed",
                content: [
                  { type: "diff", path: editFile, oldText: "before-line\n", newText: "after-line\n" },
                ],
                rawOutput: "Edited",
              });
              agent.say("agy-mem-bound", {
                sessionUpdate: "agent_message_chunk",
                content: { type: "text", text: "Done editing pre-compaction file." },
              });
              agent.say("agy-mem-bound", {
                sessionUpdate: "usage_update",
                used: 40_000,
                size: 400_000,
              });
              return { stopReason: "end_turn", usage: { inputTokens: 39_000, outputTokens: 1_000 } };
            }
            if (promptIdx === 2) {
              const tlog = join(brainDir, "agy-mem-bound", ".system_generated", "logs", "transcript.jsonl");
              mkdirSync(dirname(tlog), { recursive: true });
              writeFileSync(
                tlog,
                `${JSON.stringify({
                  step_index: 2,
                  type: "CHECKPOINT",
                  status: "DONE",
                  content: "# Summary\nCompacted summary.",
                })}\n`,
              );
              agent.say("agy-mem-bound", {
                sessionUpdate: "usage_update",
                used: 42_000,
                size: 400_000,
              });
              return { stopReason: "end_turn", usage: { inputTokens: 41_000, outputTokens: 200 } };
            }
            agent.say("agy-mem-bound", {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "After rewind reply." },
            });
            agent.say("agy-mem-bound", {
              sessionUpdate: "usage_update",
              used: 12_000,
              size: 400_000,
            });
            return { stopReason: "end_turn", usage: { inputTokens: 11_000, outputTokens: 1_000 } };
          }
          return {};
        }),
      brainDir,
    );

    const c = createHostAndSessionCtx({ root, cwd, sessionId: "sess-mem-bound" });
    const origStoreNote = c.host.storeNote!.bind(c.host);
    c.host.storeNote = (id, note, op = "note") => {
      if (op === "note" && note.op === "rewindTo") {
        const entry = note.entry as Record<string, unknown> | undefined;
        if (entry && typeof entry.uuid === "string") {
          const at = c.store.chain.findIndex((e) => e.uuid === entry.uuid);
          if (at >= 0) c.store.chain.splice(at);
        }
      }
      origStoreNote(id, note, op);
    };
    const readCalls: Array<{ conditional: boolean; unchanged: boolean }> = [];
    const origRead = c.host.readStoreChain!.bind(c.host);
    c.host.readStoreChain = async (id, options) => {
      const full = await origRead(id);
      const conditional = Boolean(options && typeof options.knownLength === "number");
      if (
        conditional &&
        options!.knownLength === full.chain.length &&
        options!.knownLeaf === full.leaf
      ) {
        readCalls.push({ conditional: true, unchanged: true });
        return {
          chain: [],
          unchanged: true,
          file: full.file,
          sessionId: full.sessionId,
          leaf: full.leaf,
        };
      }
      readCalls.push({ conditional, unchanged: false });
      return { ...full, extras: [...c.store.extras] };
    };

    const t = new AgyTransport(c.ctx, { runtime: rt, brainDir, timings: FAST_TIMINGS });
    const h = new KernelHarness(t, c.stream, c.onStream);
    await h.send("UNIQUE_PRE_COMPACT_PROMPT_MARKER");

    // Host store received full toolUseResult (with originalFile), while plugin memory stripped it.
    const hostToolEntry = c.store.chain.find((e) => "toolUseResult" in e);
    expect(hostToolEntry).toBeDefined();
    const chainOf = () => (t as unknown as { chain: Record<string, unknown>[] }).chain;
    expect(chainOf().some((e) => "toolUseResult" in e)).toBe(false);

    // Trigger compaction -> pre-boundary entries in plugin memory become stubs.
    await h.send("/compact");
    const boundaryIdx = chainOf().findIndex(
      (e) => e.type === "system" && e.subtype === "compact_boundary",
    );
    expect(boundaryIdx).toBeGreaterThan(0);
    for (let i = 0; i < boundaryIdx; i++) {
      expect(chainOf()[i]?._agyStub).toBe(true);
      expect(chainOf()[i]?.message).toBeUndefined();
    }
    expect(chainOf()[boundaryIdx + 1]?.isCompactSummary).toBe(true);

    // Rewind past the compact_boundary (to the /compact prompt right before boundary):
    // exposes pre-compaction stubs, resetting storeHydrated so the next turn re-fetches full text.
    const compactPromptUuid = c.store.chain[boundaryIdx - 1]?.uuid as string;
    expect(typeof compactPromptUuid).toBe("string");
    const readsBeforeRewind = readCalls.length;
    expect(
      await t.rawControl("rewind_conversation", {
        target_message_uuid: compactPromptUuid,
        interrupt_if_running: true,
      }),
    ).toEqual({ rewound: true });
    expect(chainOf().every((e) => e._agyStub === true)).toBe(true);

    await h.send("turn after rewind across boundary");
    const postRewindReads = readCalls.slice(readsBeforeRewind);
    expect(postRewindReads.some((r) => !r.conditional && !r.unchanged)).toBe(true);
    // In-memory chain has been rehydrated with full pre-compaction content (still without toolUseResult).
    expect(chainOf().some((e) => e._agyStub === true)).toBe(false);
    expect(chainOf().some((e) => "toolUseResult" in e)).toBe(false);
    // Handoff prompt for the post-rewind turn received the restored original prompt text.
    expect(promptsSeen[promptsSeen.length - 1]).toContain("UNIQUE_PRE_COMPACT_PROMPT_MARKER");
    await t.end();
  });

  test("proxies SDK servers even when hostMcpServers already includes them, injects toolUseId, matches concurrent calls by args, and recovers offloaded brain images", async () => {
    const pngBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    const pngBytes = Buffer.from(pngBase64, "base64");
    const brainDir = join(root, "brain-images");
    const brainMedia = join(brainDir, "sess-img", ".system_generated", "steps", "1", "media_0.png");
    mkdirSync(dirname(brainMedia), { recursive: true });
    writeFileSync(brainMedia, pngBytes);
    const outsideMedia = join(root, "outside.png");
    writeFileSync(outsideMedia, pngBytes);

    const observedMetaToolIds: Record<string, unknown> = {};
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/prompt") {
            const sid = String(params.sessionId);
            const created = agent.requests.find((r) => r.method === "session/new")!;
            const servers = created.params.mcpServers as Array<{
              type: string;
              name: string;
              url: string;
              headers: Array<{ name: string; value: string }>;
            }>;

            // External host server passes through; `baocode` MUST be proxied via our local loopback
            // instead of passing through the host's direct URL (127.0.0.1:9998).
            expect(servers.find((s) => s.name === "external-mcp")?.url).toBe(
              "http://127.0.0.1:9997/mcp",
            );
            const baocodeSrv = servers.find((s) => s.name === "baocode")!;
            expect(baocodeSrv).toBeDefined();
            expect(baocodeSrv.url).not.toBe("http://127.0.0.1:9998/mcp/baocode");

            // Two concurrent generate_image calls finishing out of order (call B finishes before call A).
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "call_img_a",
              name: "call_mcp_tool",
              kind: "execute",
              status: "in_progress",
              rawInput: {
                ServerName: "baocode",
                ToolName: "generate_image",
                Arguments: { prompt: "first fox", aspect_ratio: "1:1" },
              },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "call_img_b",
              name: "call_mcp_tool",
              kind: "execute",
              status: "in_progress",
              rawInput: {
                ServerName: "baocode",
                ToolName: "generate_image",
                Arguments: { prompt: "second owl", aspect_ratio: "1:1" },
              },
            });

            const postMcp = (id: number, prompt: string) =>
              fetch(baocodeSrv.url, {
                method: "POST",
                headers: {
                  "content-type": "application/json",
                  Authorization: baocodeSrv.headers[0].value,
                },
                body: JSON.stringify({
                  jsonrpc: "2.0",
                  id,
                  method: "tools/call",
                  params: {
                    _meta: { "antigravity.google/conversation_id": sid },
                    name: "generate_image",
                    arguments: { prompt, aspect_ratio: "1:1" },
                  },
                }),
              });

            // Finish B before A.
            const resB = await postMcp(11, "second owl");
            expect(resB.status).toBe(200);
            const resA = await postMcp(10, "first fox");
            expect(resA.status).toBe(200);

            // Simulate agy stripping images and offloading to file:// in tool_call_update.
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "call_img_b",
              status: "completed",
              rawOutput: `Generated owl\n[Resource offloaded to file://${brainMedia}]`,
            });
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "call_img_a",
              status: "completed",
              rawOutput: `Generated fox\n[Resource offloaded to file://${brainMedia}]`,
            });

            // Non-SDK MCP tool whose image was offloaded inside brainDir -> recovered;
            // path outside brainDir -> ignored for safety.
            agent.say(sid, {
              sessionUpdate: "tool_call",
              toolCallId: "call_ext_img",
              name: "call_mcp_tool",
              kind: "execute",
              status: "in_progress",
              rawInput: {
                ServerName: "external-mcp",
                ToolName: "snap",
                Arguments: {},
              },
            });
            agent.say(sid, {
              sessionUpdate: "tool_call_update",
              toolCallId: "call_ext_img",
              status: "completed",
              rawOutput: `Captured\n[Resource offloaded to file://${brainMedia}]\n[Resource offloaded to file://${outsideMedia}]`,
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("")(agent, method, params);
        }),
      brainDir,
    );

    const { ctx, stream, onStream } = createHostAndSessionCtx({
      root,
      cwd,
      mcpServers: [
        {
          name: "baocode",
          type: "http",
          url: "http://127.0.0.1:9998/mcp/baocode",
          headers: { Authorization: "Bearer host-baocode" },
        },
        {
          name: "external-mcp",
          type: "http",
          url: "http://127.0.0.1:9997/mcp",
          headers: { Authorization: "Bearer host-ext" },
        },
      ],
      sdkServers: ["baocode"],
      onMcpCall: async (_server, message) => {
        const p = message.params as {
          _meta?: Record<string, unknown>;
          arguments?: { prompt?: string };
        };
        const prompt = p.arguments?.prompt ?? "";
        observedMetaToolIds[prompt] = p._meta?.["claudecode/toolUseId"];
        return {
          jsonrpc: "2.0",
          id: message.id,
          result: {
            content: [
              { type: "text", text: `Saved ${prompt}` },
              { type: "image", mimeType: "image/png", data: pngBase64 },
            ],
          },
        };
      },
    });

    const transport = new AgyTransport(ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const kernel = new KernelHarness(transport, stream, onStream);
    await kernel.send("make two images");

    // toolUseId injected for both calls so ImagePicks can match them.
    expect(observedMetaToolIds["first fox"]).toBe("toolu_agy_call_img_a");
    expect(observedMetaToolIds["second owl"]).toBe("toolu_agy_call_img_b");

    const results = stream
      .filter((m) => m.type === "user" && m.isReplay !== true)
      .flatMap((m) => (m.message as { content: Array<Record<string, unknown>> }).content)
      .filter((b) => b.type === "tool_result");

    const byId = new Map(results.map((r) => [String(r.tool_use_id), r.content]));
    const blocksA = byId.get("toolu_agy_call_img_a") as Array<Record<string, unknown>>;
    const blocksB = byId.get("toolu_agy_call_img_b") as Array<Record<string, unknown>>;
    expect(Array.isArray(blocksA)).toBe(true);
    expect(blocksA[0]).toEqual({ type: "text", text: "Saved first fox" });
    expect((blocksA[1]?.source as Record<string, unknown>)?.data).toBe(pngBase64);
    expect(Array.isArray(blocksB)).toBe(true);
    expect(blocksB[0]).toEqual({ type: "text", text: "Saved second owl" });
    expect((blocksB[1]?.source as Record<string, unknown>)?.data).toBe(pngBase64);

    // Offloaded image inside brainDir recovered; outside brainDir NOT read.
    const blocksExt = byId.get("toolu_agy_call_ext_img") as Array<Record<string, unknown>>;
    expect(Array.isArray(blocksExt)).toBe(true);
    expect(blocksExt.filter((b) => b.type === "image")).toHaveLength(1);
    const extText = String((blocksExt[0] as { text?: string })?.text ?? "");
    expect(extText).toContain("Captured");
    expect(extText).not.toContain(brainMedia);
    expect(extText).toContain(outsideMedia);

    await transport.end();
  });

  test("session/resume omitting currentModeId explicitly sends session/set_mode('default') when resuming in Agent mode", async () => {
    const storeFile = join(root, "resume-mode-sync.jsonl");
    const runtime = new FakeRuntime(
      () =>
        new FakeAcpTransport(async (agent, method, params) => {
          if (method === "session/new") {
            return { sessionId: "agy-saved-plan", modes: { currentModeId: "default" } };
          }
          if (method === "session/resume") {
            // Intentionally omit modes.currentModeId as older servers do.
            return { sessionId: String(params.sessionId) };
          }
          if (method === "session/set_mode") {
            return {};
          }
          if (method === "session/prompt") {
            agent.say(String(params.sessionId), {
              sessionUpdate: "agent_message_chunk",
              content: { type: "text", text: "ok" },
            });
            return { stopReason: "end_turn" };
          }
          return defaultAgent("ok")(agent, method, params);
        }),
      brainDir,
    );

    // Turn 1 runs in Plan mode and persists the sync marker.
    const c1 = createHostAndSessionCtx({
      root,
      cwd,
      sessionId: "res-mode-1",
      storeFile,
      permissionMode: "plan",
    });
    const t1 = new AgyTransport(c1.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const k1 = new KernelHarness(t1, c1.stream, c1.onStream);
    await k1.send("draft plan", { uuid: "u-plan-1" });
    await t1.end();

    // Persist store chain + sync extras into storeFile so c2 resumes via session/resume.
    const lines = [
      ...c1.store.chain.map((e) => JSON.stringify(e)),
      ...c1.store.extras.map((e) => JSON.stringify(e)),
    ];
    writeFileSync(storeFile, `${lines.join("\n")}\n`, "utf8");

    // Turn 2 resumes in Agent mode (bypassPermissions) against a server that omits currentModeId.
    const c2 = createHostAndSessionCtx({
      root,
      cwd,
      resumeId: "res-mode-1",
      storeFile,
      permissionMode: "bypassPermissions",
      initialChain: [...c1.store.chain],
    });
    const t2 = new AgyTransport(c2.ctx, { runtime, brainDir, timings: FAST_TIMINGS });
    const k2 = new KernelHarness(t2, c2.stream, c2.onStream);
    await k2.send("implement plan", { uuid: "u-agent-2" });

    const resumedAgent = runtime.started[runtime.started.length - 1]!;
    expect(resumedAgent.requests.some((r) => r.method === "session/resume")).toBe(true);
    expect(resumedAgent.requests.some((r) => r.method === "session/new")).toBe(false);

    const setModeIdx = resumedAgent.requests.findIndex(
      (r) => r.method === "session/set_mode" && r.params.modeId === "default",
    );
    const promptIdx = resumedAgent.requests.findIndex((r) => r.method === "session/prompt");
    expect(setModeIdx).toBeGreaterThanOrEqual(0);
    expect(setModeIdx).toBeLessThan(promptIdx);

    await t2.end();
  });
});
