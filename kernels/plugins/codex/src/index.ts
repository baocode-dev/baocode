import {
  defineKernel,
  findExecutable,
  parseCliArgs,
  parseUnifiedDiff,
  splitPath,
  type ApprovalPreview,
  type CommandStatus,
  type FileChangeKind,
  type FileOriginal,
  type HealthCheckResult,
  type InteractionAnswer,
  type KernelCommand,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelSessionContext,
  type KernelTurn,
  type ModelSettingState,
  type ProjectRecord,
  type RpcId,
  type SessionEmitter,
  type SessionRecord,
} from "@baocode/kernel-sdk";
import { CodexClient } from "./client.ts";

const BINARY = "codex";
const INSTALL_COMMAND = "npm install -g @openai/codex";
const LOGIN_HINT = "Run `codex login` in a terminal.";
const DEFAULT_CONTEXT_WINDOW = 272_000;
const VERSION_TIMEOUT_MS = 3_000;
const CATALOG_TIMEOUT_MS = 10_000;
const MAX_CATALOG_PAGES = 5;

type SandboxMode = "read-only" | "workspace-write" | "danger-full-access";
type ApprovalPolicy = "untrusted" | "on-request" | "never";

interface CodexModelEntry {
  id?: string;
  model?: string;
  displayName?: string;
  description?: string;
  hidden?: boolean;
  isDefault?: boolean;
  defaultReasoningEffort?: string;
  supportedReasoningEfforts?: Array<{
    reasoningEffort?: string;
    description?: string;
  }>;
}

interface CodexThreadEntry {
  id?: string;
  name?: string | null;
  preview?: string | null;
  cwd?: string;
  path?: string | null;
  createdAt?: number;
  updatedAt?: number;
}

interface CodexCommandAction {
  type?: string;
  path?: string | null;
  query?: string | null;
  command?: string;
}

interface CodexFileUpdateChange {
  path?: string;
  diff?: string;
  kind?: { type?: string };
}

export const CODEX_CAPABILITIES = [
  "model",
  "mode",
  "effort",
  "commands",
  "context",
  "rewind",
  "images",
  "catalog",
] as const;

const DEFAULT_MODELS: KernelOption[] = [
  {
    id: "gpt-5.5-codex",
    label: "GPT-5.5 Codex",
    description: "Tuned for coding",
    brand: "openai",
  },
  {
    id: "gpt-5.5",
    label: "GPT-5.5",
    description: "General purpose",
    brand: "openai",
  },
  {
    id: "gpt-5.5-mini",
    label: "GPT-5.5 mini",
    description: "Fastest",
    brand: "openai",
  },
];

const MODES: KernelOption[] = [
  {
    id: "agent",
    label: "Agent",
    description: "Edit the workspace, ask before commands",
  },
  {
    id: "ask",
    label: "Ask",
    description: "Read-only: answer questions",
  },
];

const DEFAULT_EFFORTS: KernelOption[] = [
  { id: "low", label: "Low", description: "Faster responses with lighter reasoning" },
  { id: "medium", label: "Medium", description: "Balanced reasoning and speed" },
  { id: "high", label: "High", description: "Deeper reasoning for harder tasks" },
];

const COMMANDS: KernelCommand[] = [
  { name: "review", description: "Review uncommitted changes" },
  { name: "compact", description: "Summarize the conversation" },
  { name: "init", description: "Write an AGENTS.md for this project" },
  { name: "diff", description: "Show the git diff" },
  { name: "new", description: "Start a new chat" },
];

function configuredString(config: Record<string, unknown>, key: string): string | undefined {
  const value = config[key];
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

function configuredSandboxMode(config: Record<string, unknown>): SandboxMode {
  const raw = configuredString(config, "sandboxMode");
  if (raw === "read-only" || raw === "workspace-write" || raw === "danger-full-access") {
    return raw;
  }
  return "workspace-write";
}

function configuredApprovalPolicy(config: Record<string, unknown>): ApprovalPolicy {
  const raw = configuredString(config, "approvalPolicy");
  if (raw === "untrusted" || raw === "on-request" || raw === "never") {
    return raw;
  }
  return "on-request";
}

function toSandboxPolicy(mode: SandboxMode): Record<string, unknown> {
  if (mode === "read-only") {
    return { type: "readOnly", networkAccess: false };
  }
  if (mode === "danger-full-access") {
    return { type: "dangerFullAccess" };
  }
  return {
    type: "workspaceWrite",
    writableRoots: [],
    networkAccess: false,
    excludeTmpdirEnvVar: false,
    excludeSlashTmp: false,
  };
}

function resolveCodexBinary(host: KernelHostContext): string | null {
  return findExecutable(BINARY, {
    configuredPath: configuredString(host.config, "binaryPath"),
    env: host.env,
  });
}

function resolveExtraArgs(host: KernelHostContext): string[] {
  return parseCliArgs(configuredString(host.config, "extraArgs"));
}

function formatEffortLabel(id: string): string {
  if (id.length === 0) return id;
  if (id === "xhigh") return "Extra high";
  return id.charAt(0).toUpperCase() + id.slice(1);
}

function toSessionRecord(thread: CodexThreadEntry): SessionRecord | null {
  if (!thread.id || !thread.cwd) return null;
  const firstLine = thread.preview?.trim().split(/\r?\n/, 1)[0]?.trim() ?? "";
  const title = (thread.name?.trim() || firstLine || "Codex session").slice(0, 120);
  const seconds = thread.updatedAt ?? thread.createdAt ?? 0;
  return {
    id: thread.id,
    title,
    updatedAt: Math.round(seconds * 1000),
    cwd: thread.cwd,
    ...(thread.path ? { path: thread.path } : {}),
  };
}

function cleanSpawnEnv(
  env: Record<string, string | undefined>,
): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(env)) {
    if (value !== undefined) out[key] = value;
  }
  return out;
}

async function checkCodexHealth(ctx: KernelHostContext): Promise<HealthCheckResult> {
  const executable = resolveCodexBinary(ctx);
  if (!executable) {
    return {
      status: "failed",
      message: `${BINARY} not found`,
      installCommand: INSTALL_COMMAND,
      loginHint: LOGIN_HINT,
    };
  }
  let proc: Bun.Subprocess<"ignore", "pipe", "pipe">;
  try {
    proc = Bun.spawn([executable, "--version"], {
      env: cleanSpawnEnv(ctx.env),
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    });
  } catch (err) {
    return {
      status: "failed",
      message: `Failed to execute ${BINARY}`,
      detail: err instanceof Error ? err.message : String(err),
      installCommand: INSTALL_COMMAND,
      loginHint: LOGIN_HINT,
    };
  }

  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    try {
      proc.kill();
    } catch {
      // Ignore already-exited process.
    }
  }, VERSION_TIMEOUT_MS);

  try {
    const [stdout, stderr, code] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]);
    if (timedOut) {
      return {
        status: "failed",
        message: `${BINARY} --version timed out`,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    const output = (stdout || stderr).trim();
    if (code !== 0) {
      return {
        status: "failed",
        message: `${BINARY} exited with code ${code}`,
        detail: output || undefined,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    return {
      status: "ready",
      version: output || undefined,
      loginHint: LOGIN_HINT,
    };
  } finally {
    clearTimeout(timer);
  }
}

async function listCodexThreads(
  ctx: KernelHostContext,
  cwd?: string,
): Promise<SessionRecord[]> {
  const executable = resolveCodexBinary(ctx);
  if (!executable) return [];

  let client: CodexClient;
  try {
    client = new CodexClient({
      executable,
      extraArgs: resolveExtraArgs(ctx),
      env: ctx.env,
      requestTimeoutMs: CATALOG_TIMEOUT_MS,
    });
  } catch (err) {
    ctx.log("warn", "Failed to spawn Codex for catalog listing", {
      error: err instanceof Error ? err.message : String(err),
    });
    return [];
  }

  try {
    await client.request("initialize", {
      clientInfo: {
        name: "baocode",
        title: "BaoCode",
        version: ctx.appVersion || "0.1.0",
      },
      capabilities: null,
    });
    client.notify("initialized");

    const records: SessionRecord[] = [];
    let cursor: string | null | undefined = null;
    for (let page = 0; page < MAX_CATALOG_PAGES; page++) {
      const params: Record<string, unknown> = { archived: false, limit: 100 };
      if (cwd) params.cwd = cwd;
      if (cursor) params.cursor = cursor;
      const response = (await client.request<{
        data?: CodexThreadEntry[];
        nextCursor?: string | null;
      }>("thread/list", params)) ?? {};
      for (const thread of response.data ?? []) {
        const record = toSessionRecord(thread);
        if (record) records.push(record);
      }
      if (!response.nextCursor) break;
      cursor = response.nextCursor;
    }

    records.sort((a, b) => b.updatedAt - a.updatedAt);
    return records;
  } catch (err) {
    ctx.log("warn", "Failed to list Codex threads", {
      error: err instanceof Error ? err.message : String(err),
    });
    return [];
  } finally {
    await client.close();
  }
}

class CodexSession implements KernelSession {
  private readonly ctx: KernelSessionContext;
  private client: CodexClient | null = null;
  private connectPromise: Promise<CodexClient> | null = null;
  private threadId: string | null = null;
  private resumed = false;
  private disposed = false;

  private models: KernelOption[] = [...DEFAULT_MODELS];
  private selectedModel: string;
  private readonly explicitModel: boolean;
  private selectedMode: "agent" | "ask";
  private selectedEffort: string;
  private effortByModel: Record<string, string> = {};
  private effortOptionsByModel: Record<string, KernelOption[]> = {};
  private contextWindow = DEFAULT_CONTEXT_WINDOW;

  private activeTurnId: string | null = null;
  private serverTurnId: string | null = null;
  private turnStartedAt: number | null = null;
  private turnResolver: (() => void) | null = null;
  private readonly sentTurns = new Set<string>();
  private readonly cancelledTurns = new Set<string>();

  private readonly textLength = new Map<string, number>();
  private readonly reasoning = new Map<string, string>();
  private readonly reasoningStartedAt = new Map<string, number>();
  private readonly reasoningPart = new Map<string, number>();
  private readonly commandStartedAt = new Map<string, number>();
  private readonly commands = new Map<string, Record<string, unknown>>();
  private readonly commandOutput = new Map<string, string>();
  private readonly planText = new Map<string, string>();
  private readonly approvals = new Map<string, RpcId>();
  private currentEmit: SessionEmitter;

  constructor(ctx: KernelSessionContext) {
    this.ctx = ctx;
    this.currentEmit = ctx.emit;
    this.explicitModel = typeof ctx.settings.model === "string" && ctx.settings.model.length > 0;
    this.selectedModel = this.explicitModel ? ctx.settings.model : DEFAULT_MODELS[0].id;
    this.selectedMode = ctx.settings.mode === "ask" ? "ask" : "agent";
    this.selectedEffort =
      typeof ctx.settings.effort === "string" && ctx.settings.effort.length > 0
        ? ctx.settings.effort
        : "medium";
    if (ctx.resume?.id) {
      this.threadId = null;
    }
    this.emitInitialState(ctx.emit);
  }

  private emitInitialState(emit: SessionEmitter): void {
    emit.state({
      health: { status: "idle" },
      ...(this.ctx.resume?.id ? { sessionId: this.ctx.resume.id } : {}),
      model: { options: this.models, selected: this.selectedModel },
      mode: { options: MODES, selected: this.selectedMode },
      effort: this.buildEffortState(),
      commands: COMMANDS,
      contextWindow: this.contextWindow,
    });
  }

  private buildEffortState(): ModelSettingState {
    const state: ModelSettingState = {
      options: DEFAULT_EFFORTS,
      selected: this.selectedEffort,
    };
    if (Object.keys(this.effortOptionsByModel).length > 0) {
      state.optionsByModel = { ...this.effortOptionsByModel };
    }
    if (Object.keys(this.effortByModel).length > 0) {
      state.selectedByModel = { ...this.effortByModel };
    }
    return state;
  }

  async prepare(emit: SessionEmitter): Promise<void> {
    this.currentEmit = emit;
    try {
      await this.ensureConnected(emit);
      if (this.ctx.resume?.id && !this.resumed) {
        await this.ensureThread(emit);
      }
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      emit.health({ status: "failed", message });
    }
  }

  async send(turn: KernelTurn, emit: SessionEmitter): Promise<void> {
    if (this.disposed || this.sentTurns.has(turn.id)) return;
    this.sentTurns.add(turn.id);
    this.currentEmit = emit;
    this.activeTurnId = turn.id;
    this.serverTurnId = null;
    this.turnStartedAt = Date.now();

    emit.turnStarted(turn.id);
    emit.userMessage(turn.id, turn);

    const turnDone = new Promise<void>((resolve) => {
      this.turnResolver = resolve;
    });

    try {
      const client = await this.ensureConnected(emit);
      const threadId = await this.ensureThread(emit);

      const input: Array<Record<string, unknown>> = [
        { type: "text", text: turn.text, text_elements: [] },
      ];
      for (const note of turn.notes ?? []) {
        input.push({ type: "text", text: note, text_elements: [] });
      }
      for (const image of turn.images ?? []) {
        const mediaType = image.mediaType || "image/png";
        input.push({
          type: "image",
          url: `data:${mediaType};base64,${image.data}`,
        });
      }

      const readOnly = this.selectedMode === "ask";
      const approvalPolicy: ApprovalPolicy = readOnly
        ? "never"
        : configuredApprovalPolicy(this.ctx.host.config);
      const sandboxMode: SandboxMode = readOnly
        ? "read-only"
        : configuredSandboxMode(this.ctx.host.config);

      const effort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
      const params: Record<string, unknown> = {
        threadId,
        input,
        model: this.selectedModel,
        approvalPolicy,
        sandboxPolicy: toSandboxPolicy(sandboxMode),
      };
      if (this.ctx.cwd) params.cwd = this.ctx.cwd;
      if (effort) params.effort = effort;

      const started = (await client.request<{ turn?: { id?: string } }>(
        "turn/start",
        params,
      )) ?? {};
      const returnedTurnId = started.turn?.id;
      if (returnedTurnId && !this.serverTurnId) {
        this.serverTurnId = returnedTurnId;
      }

      if (this.activeTurnId !== turn.id) {
        if (this.cancelledTurns.has(turn.id) && returnedTurnId) {
          this.sendInterrupt(returnedTurnId);
        }
        return;
      }
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      emit.notice(`${turn.id}:error`, "error", message);
      if (this.activeTurnId === turn.id) {
        this.endTurn(turn.id, true);
      }
      return;
    }

    await turnDone;
  }

  async cancel(): Promise<void> {
    const turnId = this.activeTurnId;
    if (!turnId) return;
    this.cancelledTurns.add(turnId);
    this.sendInterrupt();
    this.endTurn(turnId, true);
  }

  async answer(requestId: string, answer: InteractionAnswer): Promise<void> {
    if (!this.approvals.has(requestId)) return;
    const rpcId = this.approvals.get(requestId)!;
    this.approvals.delete(requestId);
    this.currentEmit.interactionResolved(requestId);

    let decision: "accept" | "acceptForSession" | "decline" = "decline";
    if (answer.type === "approval") {
      if (answer.decision === "allowOnce") decision = "accept";
      else if (answer.decision === "allowAlways") decision = "acceptForSession";
    }
    this.client?.respond(rpcId, { decision });
  }

  async select(kind: string, id: string, model?: string): Promise<void> {
    if (kind === "model") {
      this.selectedModel = id;
      const patchEffort = this.effortByModel[id];
      this.currentEmit.state({
        model: { selected: id },
        ...(patchEffort ? { effort: { selected: patchEffort } } : {}),
      });
      return;
    }
    if (kind === "mode") {
      this.selectedMode = id === "ask" ? "ask" : "agent";
      this.currentEmit.state({ mode: { selected: this.selectedMode } });
      return;
    }
    if (kind === "effort") {
      this.selectedEffort = id;
      const targetModel = model ?? this.selectedModel;
      if (targetModel) {
        this.effortByModel[targetModel] = id;
      }
      this.currentEmit.state({ effort: this.buildEffortState() });
    }
  }

  async rewind(params: {
    itemId: string;
    index: number;
    turns: number;
  }): Promise<boolean> {
    if (this.threadId && this.client && params.turns > 0) {
      try {
        await this.client.request("thread/rollback", {
          threadId: this.threadId,
          numTurns: params.turns,
        });
      } catch (err) {
        this.ctx.host.log("warn", "Codex thread/rollback failed", {
          error: err instanceof Error ? err.message : String(err),
        });
        return false;
      }
    }
    this.currentEmit.rewound({ itemId: params.itemId, index: params.index });
    return true;
  }

  async restart(): Promise<void> {
    await this.stopClient();
    this.threadId = null;
    this.resumed = false;
    this.currentEmit.health({ status: "idle" });
  }

  async dispose(): Promise<void> {
    this.disposed = true;
    await this.stopClient();
  }

  private async stopClient(): Promise<void> {
    if (this.activeTurnId) {
      this.endTurn(this.activeTurnId, true);
    }
    this.connectPromise = null;
    const client = this.client;
    this.client = null;
    if (client) {
      await client.close();
    }
  }

  private async ensureConnected(emit: SessionEmitter): Promise<CodexClient> {
    if (this.client && !this.client.isClosed) return this.client;
    if (this.connectPromise) return this.connectPromise;

    this.connectPromise = (async () => {
      const executable = resolveCodexBinary(this.ctx.host);
      if (!executable) {
        const message = `${BINARY} not found. Install with: ${INSTALL_COMMAND}`;
        emit.health({ status: "failed", message, detail: LOGIN_HINT });
        throw new Error(message);
      }

      emit.health({ status: "starting" });
      const client = new CodexClient({
        executable,
        extraArgs: resolveExtraArgs(this.ctx.host),
        cwd: this.ctx.cwd,
        env: this.ctx.host.env,
        onNotification: (method, params) => this.handleNotification(method, params),
        onRequest: (id, method, params) => this.handleServerRequest(id, method, params),
        onExit: (code, stderrTail) => this.handleProcessExit(client, code, stderrTail),
        onLog: (line) => this.ctx.host.log("debug", line),
      });

      try {
        await client.request("initialize", {
          clientInfo: {
            name: "baocode",
            title: "BaoCode",
            version: this.ctx.host.appVersion || "0.1.0",
          },
          capabilities: null,
        });
        client.notify("initialized");
      } catch (err) {
        await client.close();
        const message = err instanceof Error ? err.message : String(err);
        emit.health({ status: "failed", message });
        throw err;
      }

      this.client = client;
      await this.refreshModels(client, emit);
      emit.health({ status: "ready" });
      return client;
    })().finally(() => {
      this.connectPromise = null;
    });

    return this.connectPromise;
  }

  private async refreshModels(client: CodexClient, emit: SessionEmitter): Promise<void> {
    try {
      const response = (await client.request<{ data?: CodexModelEntry[] }>(
        "model/list",
        { limit: 100 },
        CATALOG_TIMEOUT_MS,
      )) ?? {};
      const entries = (response.data ?? []).filter((m) => !m.hidden && (m.model || m.id));
      if (entries.length === 0) return;

      const options: KernelOption[] = [];
      const effortOptionsByModel: Record<string, KernelOption[]> = {};
      const defaultEfforts: Record<string, string> = {};
      let serverDefault: string | undefined;

      for (const entry of entries) {
        const id = (entry.model ?? entry.id)!;
        options.push({
          id,
          label: entry.displayName?.trim() || id,
          ...(entry.description?.trim() ? { description: entry.description.trim() } : {}),
          brand: "openai",
        });
        if (entry.isDefault && !serverDefault) serverDefault = id;
        const efforts = (entry.supportedReasoningEfforts ?? [])
          .filter((item) => typeof item.reasoningEffort === "string" && item.reasoningEffort.length > 0)
          .map((item) => ({
            id: item.reasoningEffort!,
            label: formatEffortLabel(item.reasoningEffort!),
            ...(item.description?.trim() ? { description: item.description.trim() } : {}),
          }));
        if (efforts.length > 0) {
          effortOptionsByModel[id] = efforts;
        }
        if (entry.defaultReasoningEffort) {
          defaultEfforts[id] = entry.defaultReasoningEffort;
        }
      }

      this.models = options;
      this.effortOptionsByModel = effortOptionsByModel;
      for (const [modelId, effort] of Object.entries(defaultEfforts)) {
        if (!this.effortByModel[modelId]) {
          this.effortByModel[modelId] = effort;
        }
      }
      if (!this.explicitModel && serverDefault) {
        this.selectedModel = serverDefault;
      }
      if (!this.ctx.settings.effort && defaultEfforts[this.selectedModel]) {
        this.selectedEffort = defaultEfforts[this.selectedModel];
      }

      emit.state({
        model: { options: this.models, selected: this.selectedModel },
        effort: this.buildEffortState(),
      });
    } catch {
      // Gracefully keep DEFAULT_MODELS when model/list is unsupported or fails.
    }
  }

  private async ensureThread(emit: SessionEmitter): Promise<string> {
    if (this.threadId) return this.threadId;
    const client = await this.ensureConnected(emit);

    const readOnly = this.selectedMode === "ask";
    const approvalPolicy: ApprovalPolicy = readOnly
      ? "never"
      : configuredApprovalPolicy(this.ctx.host.config);
    const sandbox: SandboxMode = readOnly
      ? "read-only"
      : configuredSandboxMode(this.ctx.host.config);

    const resumeId = this.ctx.resume?.id;
    if (resumeId && !this.resumed) {
      this.resumed = true;
      const params: Record<string, unknown> = {
        threadId: resumeId,
        model: this.selectedModel,
        approvalPolicy,
        sandbox,
      };
      if (this.ctx.cwd) params.cwd = this.ctx.cwd;
      const res = (await client.request<{ thread?: { id?: string } }>(
        "thread/resume",
        params,
      )) ?? {};
      this.threadId = res.thread?.id ?? resumeId;
      emit.state({ sessionId: this.threadId });
      return this.threadId;
    }

    const params: Record<string, unknown> = {
      model: this.selectedModel,
      approvalPolicy,
      sandbox,
    };
    if (this.ctx.cwd) params.cwd = this.ctx.cwd;
    const started = (await client.request<{ thread?: { id?: string } }>(
      "thread/start",
      params,
    )) ?? {};
    const id = started.thread?.id;
    if (!id) {
      throw new Error("Codex thread/start did not return a thread id");
    }
    this.threadId = id;
    emit.state({ sessionId: id });
    return id;
  }

  private sendInterrupt(turnId = this.serverTurnId): void {
    if (!turnId || !this.threadId || !this.client) return;
    void this.client
      .request("turn/interrupt", {
        threadId: this.threadId,
        turnId,
      })
      .catch(() => {
        // Ignore interrupt failures if the turn already finished.
      });
  }

  private handleProcessExit(
    client: CodexClient,
    code: number | null,
    stderrTail: string,
  ): void {
    if (this.client === client) {
      this.client = null;
    }
    const detail = stderrTail ? `: ${stderrTail}` : "";
    this.currentEmit.health({
      status: "failed",
      message: `Codex app-server exited (code ${code ?? "null"})`,
      detail: stderrTail || undefined,
    });
    if (this.activeTurnId) {
      this.currentEmit.notice(
        `${this.activeTurnId}:exit`,
        "error",
        `Codex app-server exited unexpectedly (code ${code ?? "null"})${detail}`,
      );
      this.endTurn(this.activeTurnId, true);
    }
  }

  private handleServerRequest(
    rpcId: RpcId,
    method: string,
    params: Record<string, unknown>,
  ): void {
    let title: string | null = null;
    let preview: ApprovalPreview | undefined;
    if (method === "item/commandExecution/requestApproval") {
      title = "Run command";
      if (params.command !== undefined && params.command !== null) {
        preview = { type: "command", command: String(params.command) };
      }
    } else if (method === "item/fileChange/requestApproval") {
      title = "Apply changes";
      if (typeof params.grantRoot === "string" && params.grantRoot.length > 0) {
        preview = { type: "text", text: `Allow writes under ${params.grantRoot}` };
      }
    }

    if (!title) {
      this.client?.respondError(rpcId, -32601, `Unsupported server request: ${method}`);
      return;
    }

    const id = `approval:${rpcId}`;
    this.approvals.set(id, rpcId);
    this.currentEmit.interactionRequested({
      type: "approval",
      id,
      title,
      toolName: method.split("/")[1] ?? method,
      ...(typeof params.reason === "string" && params.reason.length > 0
        ? { reason: params.reason }
        : {}),
      ...(preview ? { preview } : {}),
      alwaysAllowLabel: "Approve for this session",
    });
  }

  private handleNotification(method: string, params: Record<string, unknown>): void {
    switch (method) {
      case "turn/started": {
        const turn = params.turn as { id?: string } | undefined;
        if (turn?.id) this.serverTurnId = turn.id;
        return;
      }
      case "turn/completed": {
        const turn = params.turn as
          | { id?: string; status?: string; error?: { message?: string } | null }
          | undefined;
        if (turn?.id && this.serverTurnId && turn.id !== this.serverTurnId) return;
        this.serverTurnId = null;
        if (turn?.status === "failed" && turn.error?.message) {
          this.currentEmit.notice(
            `${this.activeTurnId ?? "turn"}:error`,
            "error",
            turn.error.message,
          );
        }
        if (this.activeTurnId) {
          this.endTurn(
            this.activeTurnId,
            turn?.status === "interrupted" || turn?.status === "failed",
          );
        }
        return;
      }
      case "item/started": {
        const item = params.item as Record<string, unknown> | undefined;
        if (item) this.handleItemStarted(item);
        return;
      }
      case "item/completed": {
        const item = params.item as Record<string, unknown> | undefined;
        if (item) this.handleItemCompleted(item);
        return;
      }
      case "item/reasoning/summaryTextDelta":
      case "item/reasoning/textDelta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const rawDelta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || rawDelta === undefined) return;
        let current = this.reasoning.get(id);
        if (current === undefined) {
          current = "";
          this.reasoning.set(id, current);
          this.reasoningStartedAt.set(id, Date.now());
          this.currentEmit.thinkingStart(id);
        }
        const part = typeof params.summaryIndex === "number" ? params.summaryIndex : undefined;
        const separate =
          part !== undefined &&
          current.length > 0 &&
          this.reasoningPart.get(id) !== undefined &&
          this.reasoningPart.get(id) !== part;
        if (part !== undefined) this.reasoningPart.set(id, part);
        const delta = `${separate ? "\n\n" : ""}${rawDelta}`;
        const offset = current.length;
        const next = current + delta;
        this.reasoning.set(id, next);
        this.currentEmit.textDelta(id, offset, delta, next.length);
        return;
      }
      case "item/agentMessage/delta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const delta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || delta === undefined) return;
        let offset = this.textLength.get(id);
        if (offset === undefined) {
          offset = 0;
          this.textLength.set(id, 0);
          this.currentEmit.assistantStart(id);
        }
        this.textLength.set(id, offset + delta.length);
        this.currentEmit.textDelta(id, offset, delta);
        return;
      }
      case "item/commandExecution/outputDelta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const delta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || delta === undefined) return;
        const nextOutput = (this.commandOutput.get(id) ?? "") + delta;
        this.commandOutput.set(id, nextOutput);
        const cmd = this.commands.get(id);
        if (cmd) {
          const updated = { ...cmd, aggregatedOutput: nextOutput };
          this.commands.set(id, updated);
          this.emitCommandItem(id, updated);
        }
        return;
      }
      case "item/plan/delta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const delta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || delta === undefined) return;
        const nextText = (this.planText.get(id) ?? "") + delta;
        this.planText.set(id, nextText);
        this.currentEmit.plan(id, {
          path: `plan:${id}`,
          text: nextText,
          status: "drafting",
        });
        return;
      }
      case "thread/tokenUsage/updated": {
        const tokenUsage = params.tokenUsage as
          | { modelContextWindow?: number | null; last?: { totalTokens?: number } }
          | undefined;
        const used = tokenUsage?.last?.totalTokens;
        if (typeof used !== "number") return;
        const window =
          typeof tokenUsage?.modelContextWindow === "number" &&
          tokenUsage.modelContextWindow > 0
            ? tokenUsage.modelContextWindow
            : this.contextWindow;
        this.contextWindow = window;
        this.currentEmit.usage({ window, used });
        return;
      }
      case "thread/name/updated": {
        const name = typeof params.threadName === "string" ? params.threadName.trim() : "";
        if (name.length > 0) {
          this.currentEmit.sessionRenamed(name, true);
        }
        return;
      }
      case "error": {
        if (params.willRetry === true) return;
        const errorObj = params.error as { message?: string } | undefined;
        if (errorObj?.message) {
          this.currentEmit.notice(`error:${Date.now()}`, "error", errorObj.message);
        }
      }
    }
  }

  private handleItemStarted(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    switch (item.type) {
      case "reasoning":
        this.reasoning.set(id, "");
        this.reasoningStartedAt.set(id, Date.now());
        this.currentEmit.thinkingStart(id);
        return;
      case "agentMessage":
        this.textLength.set(id, 0);
        this.currentEmit.assistantStart(id);
        return;
      case "commandExecution":
        this.commandStartedAt.set(id, Date.now());
        this.commands.set(id, { ...item });
        this.commandOutput.set(
          id,
          typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : "",
        );
        this.emitCommandItem(id, item);
        return;
      case "plan": {
        const text = typeof item.text === "string" ? item.text : "";
        this.planText.set(id, text);
        this.currentEmit.plan(id, { path: `plan:${id}`, text, status: "drafting" });
      }
    }
  }

  private handleItemCompleted(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    switch (item.type) {
      case "reasoning": {
        const buffered = this.reasoning.get(id);
        this.reasoning.delete(id);
        const startedAt = this.reasoningStartedAt.get(id);
        this.reasoningStartedAt.delete(id);
        this.reasoningPart.delete(id);
        const summary = Array.isArray(item.summary) ? item.summary.join("\n\n") : "";
        const content = Array.isArray(item.content) ? item.content.join("\n\n") : "";
        const text = buffered && buffered.length > 0 ? buffered : summary || content;
        const seconds = Math.max(
          1,
          Math.round(((startedAt ? Date.now() - startedAt : 0) || 0) / 1000),
        );
        this.currentEmit.thinkingDone(id, text, seconds);
        return;
      }
      case "agentMessage": {
        this.textLength.delete(id);
        const text = typeof item.text === "string" ? item.text : undefined;
        this.currentEmit.assistantDone(id, text, { at: Date.now() });
        return;
      }
      case "commandExecution": {
        const accumulated = this.commandOutput.get(id);
        const merged: Record<string, unknown> = {
          ...(this.commands.get(id) ?? {}),
          ...item,
          aggregatedOutput:
            typeof item.aggregatedOutput === "string"
              ? item.aggregatedOutput
              : accumulated ?? "",
        };
        this.emitCommandItem(id, merged);
        this.commandStartedAt.delete(id);
        this.commands.delete(id);
        this.commandOutput.delete(id);
        return;
      }
      case "fileChange": {
        const changes = Array.isArray(item.changes)
          ? (item.changes as CodexFileUpdateChange[])
          : [];
        for (let index = 0; index < changes.length; index++) {
          const change = changes[index];
          if (!change?.path) continue;
          this.emitFileChange(
            `${id}:${index}`,
            change.path,
            typeof change.diff === "string" ? change.diff : "",
            change.kind?.type,
          );
        }
        return;
      }
      case "plan": {
        const text =
          typeof item.text === "string" ? item.text : this.planText.get(id) ?? "";
        this.planText.delete(id);
        this.currentEmit.plan(id, { path: `plan:${id}`, text, status: "awaiting" });
      }
    }
  }

  private emitCommandItem(id: string, item: Record<string, unknown>): void {
    const actions = Array.isArray(item.commandActions)
      ? (item.commandActions as CodexCommandAction[])
      : [];
    const output = typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : "";
    const statusRaw = typeof item.status === "string" ? item.status : undefined;
    const done =
      statusRaw === "completed" || statusRaw === "failed" || statusRaw === "declined";

    if (actions.length > 0 && actions.every((a) => a.type === "read" && a.path)) {
      const filePath = actions[0].path!;
      const { fileName } = splitPath(filePath);
      this.currentEmit.tool(id, {
        kind: "read",
        target: fileName || filePath,
        path: filePath,
        status: !done
          ? "running"
          : statusRaw === "declined"
            ? "denied"
            : item.exitCode === 0
              ? "succeeded"
              : "failed",
      });
      return;
    }

    if (actions.length > 0 && actions.every((a) => a.type === "search" && a.query)) {
      const matches = output
        .split("\n")
        .filter((line) => line.length > 0)
        .map((line) => line.split(":").slice(0, 2).join(":"));
      this.currentEmit.tool(id, {
        kind: "grep",
        target: actions[0].query!,
        ...(done ? { detail: `${matches.length} results` } : {}),
        results: matches,
        status: !done
          ? "running"
          : statusRaw === "declined"
            ? "denied"
            : item.exitCode === 0
              ? "succeeded"
              : "failed",
      });
      return;
    }

    const status: CommandStatus = !done
      ? "running"
      : item.exitCode === 0 && statusRaw === "completed"
        ? "succeeded"
        : "failed";
    this.currentEmit.terminal(id, {
      command: typeof item.command === "string" ? item.command : "",
      output,
      status,
      ...(this.commandStartedAt.has(id) ? { startedAt: this.commandStartedAt.get(id) } : {}),
    });
  }

  private emitFileChange(
    id: string,
    filePath: string,
    diff: string,
    kind?: string,
  ): void {
    const { lines, added, removed } = parseUnifiedDiff(diff);
    const { fileName, directory } = splitPath(filePath);
    this.currentEmit.diff(id, {
      fileName,
      directory,
      lines,
      added,
      removed,
    });

    let original: FileOriginal;
    let fileKind: FileChangeKind;
    if (kind === "add") {
      original = { type: "text", text: null };
      fileKind = "added";
    } else if (kind === "delete") {
      original = { type: "text", text: diff };
      fileKind = "deleted";
    } else {
      original = { type: "patch", diff };
      fileKind = "modified";
    }

    this.currentEmit.fileEdited(
      { path: filePath, added, removed, kind: fileKind },
      {
        ...(this.activeTurnId ? { turnId: this.activeTurnId } : {}),
        original,
      },
    );
  }

  private endTurn(turnId: string, interrupted: boolean): void {
    if (this.activeTurnId !== turnId) return;
    this.activeTurnId = null;
    this.serverTurnId = null;

    for (const id of [...this.reasoning.keys()]) {
      this.handleItemCompleted({ type: "reasoning", id });
    }
    for (const id of [...this.textLength.keys()]) {
      this.textLength.delete(id);
      this.currentEmit.itemCompleted(id);
    }
    for (const item of [...this.commands.values()]) {
      this.handleItemCompleted({ ...item, status: "failed" });
    }
    for (const id of [...this.planText.keys()]) {
      this.handleItemCompleted({ type: "plan", id });
    }
    for (const id of this.approvals.keys()) {
      this.currentEmit.interactionResolved(id);
    }
    this.approvals.clear();

    const finishedAt = Date.now();
    this.currentEmit.turnEnded(turnId, {
      interrupted,
      ...(this.turnStartedAt !== null ? { workedMs: finishedAt - this.turnStartedAt } : {}),
      finishedAt,
    });
    this.turnStartedAt = null;

    const resolve = this.turnResolver;
    this.turnResolver = null;
    resolve?.();
  }
}

export default defineKernel({
  capabilities: [...CODEX_CAPABILITIES],
  checkHealth: checkCodexHealth,
  catalog: {
    async projects(ctx: KernelHostContext): Promise<ProjectRecord[]> {
      const sessions = await listCodexThreads(ctx);
      const grouped = new Map<string, SessionRecord[]>();
      for (const session of sessions) {
        const list = grouped.get(session.cwd);
        if (list) list.push(session);
        else grouped.set(session.cwd, [session]);
      }
      return [...grouped.entries()].map(([path, list]) => ({
        path,
        sessions: list,
      }));
    },
    async sessionsIn(cwd: string, ctx: KernelHostContext): Promise<SessionRecord[]> {
      return listCodexThreads(ctx, cwd);
    },
  },
  createSession(ctx: KernelSessionContext): KernelSession {
    return new CodexSession(ctx);
  },
});
