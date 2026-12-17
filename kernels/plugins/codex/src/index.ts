import {
  defineKernel,
  findExecutable,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  parseCliArgs,
  parseUnifiedDiff,
  splitPath,
  type ApprovalPreview,
  type CommandStatus,
  type FileChangeKind,
  type FileOriginal,
  type ForeignBrief,
  type HealthCheckResult,
  type ImageAttachment,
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
  type ToolStatus,
  type TurnUsage,
} from "@baocode/kernel-sdk";
import { CodexClient } from "./client.ts";
import { prepareCodexMcpConfig, type CodexMcpConfig } from "./mcp.ts";

const BINARY = "codex";
const INSTALL_COMMAND = "npm install -g @openai/codex";
const LOGIN_HINT = "Run `codex login` in a terminal.";
const DEFAULT_CONTEXT_WINDOW = 272_000;
const VERSION_TIMEOUT_MS = 3_000;
const CATALOG_TIMEOUT_MS = 10_000;
const MAX_CATALOG_PAGES = 5;
const SLASH_COMMAND_PATTERN = /^\/[A-Za-z0-9:_-]+(?:\s|$)/;
const UNSUPPORTED_INSTRUCTIONS_PATTERN =
  /unknown field|unrecognized field|invalid param|baseInstructions|developerInstructions/i;

type SandboxMode = "read-only" | "workspace-write" | "danger-full-access";
type ApprovalPolicy = "untrusted" | "on-request" | "never";

interface PendingCodexApproval {
  rpcId: RpcId;
  kind: "decision" | "elicitation";
}

function asCodexRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function nonEmptyCodexString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function extractCodexImages(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) extractCodexImages(entry, out);
    return;
  }
  const rec = asCodexRecord(value);
  if (!rec || rec.type !== "image") return;
  const name = nonEmptyCodexString(rec.name);
  const flatData = nonEmptyCodexString(rec.data);
  if (flatData) {
    const mediaType =
      nonEmptyCodexString(rec.mediaType ?? rec.mimeType ?? rec.media_type) ??
      "image/png";
    out.push({ data: flatData, mediaType, ...(name ? { name } : {}) });
    return;
  }
  const src = asCodexRecord(rec.source);
  if (!src) return;
  const srcType = nonEmptyCodexString(src.type);
  if (srcType && srcType !== "base64") return;
  const srcData = nonEmptyCodexString(src.data);
  if (!srcData) return;
  const mediaType =
    nonEmptyCodexString(
      src.media_type ??
        src.mediaType ??
        src.mimeType ??
        rec.mediaType ??
        rec.mimeType,
    ) ?? "image/png";
  out.push({ data: srcData, mediaType, ...(name ? { name } : {}) });
}

function extractCodexMcpContent(result: unknown): {
  output?: string;
  images: ImageAttachment[];
  isError: boolean;
} {
  const images: ImageAttachment[] = [];
  if (typeof result === "string") {
    return { output: result, images, isError: false };
  }
  const rec = asCodexRecord(result);
  if (!rec) {
    if (Array.isArray(result)) {
      extractCodexImages(result, images);
      const parts: string[] = [];
      for (const block of result) {
        if (typeof block === "string") parts.push(block);
        else {
          const b = asCodexRecord(block);
          if (b && typeof b.text === "string") parts.push(b.text);
        }
      }
      return {
        output: parts.length > 0 ? parts.join("\n") : undefined,
        images,
        isError: false,
      };
    }
    return { images, isError: false };
  }

  const isError = rec.isError === true;
  const parts: string[] = [];
  if (Array.isArray(rec.content)) {
    extractCodexImages(rec.content, images);
    for (const block of rec.content) {
      if (typeof block === "string") {
        parts.push(block);
        continue;
      }
      const b = asCodexRecord(block);
      if (!b) continue;
      if (typeof b.text === "string") {
        parts.push(b.text);
      } else if (b.type === "resource") {
        const resource = asCodexRecord(b.resource);
        if (resource && typeof resource.text === "string") {
          parts.push(resource.text);
        } else if (resource) {
          parts.push(JSON.stringify(resource));
        }
      }
    }
  }
  if (parts.length > 0) {
    return { output: parts.join("\n"), images, isError };
  }
  if (
    images.length === 0 &&
    rec.structuredContent !== undefined &&
    rec.structuredContent !== null
  ) {
    return {
      output:
        typeof rec.structuredContent === "string"
          ? rec.structuredContent
          : JSON.stringify(rec.structuredContent, null, 2),
      images,
      isError,
    };
  }
  return { images, isError };
}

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

interface CodexTokenCounts {
  inputTokens?: number;
  cachedInputTokens?: number;
  outputTokens?: number;
  reasoningOutputTokens?: number;
  totalTokens?: number;
}

interface CodexTokenBreakdown {
  input: number;
  cachedInput: number;
  output: number;
  reasoningOutput: number;
  hasCached: boolean;
  hasReasoning: boolean;
}

function asFiniteNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function parseCodexBreakdown(counts: CodexTokenCounts | undefined): CodexTokenBreakdown | null {
  if (!counts || typeof counts !== "object") return null;
  const input = asFiniteNumber(counts.inputTokens);
  const cachedInput = asFiniteNumber(counts.cachedInputTokens);
  const output = asFiniteNumber(counts.outputTokens);
  const reasoningOutput = asFiniteNumber(counts.reasoningOutputTokens);
  if (
    input === undefined &&
    cachedInput === undefined &&
    output === undefined &&
    reasoningOutput === undefined
  ) {
    return null;
  }
  return {
    input: input ?? 0,
    cachedInput: cachedInput ?? 0,
    output: output ?? 0,
    reasoningOutput: reasoningOutput ?? 0,
    hasCached: cachedInput !== undefined,
    hasReasoning: reasoningOutput !== undefined,
  };
}

function zeroCodexBreakdown(): CodexTokenBreakdown {
  return {
    input: 0,
    cachedInput: 0,
    output: 0,
    reasoningOutput: 0,
    hasCached: false,
    hasReasoning: false,
  };
}

function diffCodexBreakdown(
  current: CodexTokenBreakdown,
  baseline: CodexTokenBreakdown,
): CodexTokenBreakdown | null {
  if (
    current.input < baseline.input ||
    current.cachedInput < baseline.cachedInput ||
    current.output < baseline.output ||
    current.reasoningOutput < baseline.reasoningOutput
  ) {
    return null;
  }
  return {
    input: current.input - baseline.input,
    cachedInput: current.cachedInput - baseline.cachedInput,
    output: current.output - baseline.output,
    reasoningOutput: current.reasoningOutput - baseline.reasoningOutput,
    hasCached: current.hasCached || baseline.hasCached,
    hasReasoning: current.hasReasoning || baseline.hasReasoning,
  };
}

function addCodexBreakdown(
  base: CodexTokenBreakdown | null,
  step: CodexTokenBreakdown,
): CodexTokenBreakdown {
  if (!base) return { ...step };
  return {
    input: base.input + step.input,
    cachedInput: base.cachedInput + step.cachedInput,
    output: base.output + step.output,
    reasoningOutput: base.reasoningOutput + step.reasoningOutput,
    hasCached: base.hasCached || step.hasCached,
    hasReasoning: base.hasReasoning || step.hasReasoning,
  };
}

function codexBreakdownKey(b: CodexTokenBreakdown, totalTokens?: number): string {
  return `${b.input}:${b.cachedInput}:${b.output}:${b.reasoningOutput}:${totalTokens ?? ""}`;
}

export const CODEX_CAPABILITIES = [
  "model",
  "mode",
  "effort",
  "commands",
  "context",
  "usage",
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
  private pendingClient: CodexClient | null = null;
  private mcpConfig: CodexMcpConfig | null = null;
  private connectPromise: Promise<CodexClient> | null = null;
  private threadId: string | null = null;
  private resumed = false;
  private disposed = false;
  private readonly briefInjectedThreads = new Set<string>();
  private readonly pendingBriefFallbackThreads = new Set<string>();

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
  private lastTotalUsage: CodexTokenBreakdown | null = null;
  private turnBaselineTotal: CodexTokenBreakdown | null = null;
  private turnLatestTotal: CodexTokenBreakdown | null = null;
  private turnLastAccum: CodexTokenBreakdown | null = null;
  private turnPrevTotalKey: string | null = null;
  private readonly sentTurns = new Set<string>();
  private readonly cancelledTurns = new Set<string>();

  private readonly textLength = new Map<string, number>();
  private readonly reasoning = new Map<string, string>();
  private readonly reasoningStartedAt = new Map<string, number>();
  private readonly reasoningPart = new Map<string, number>();
  private readonly commandStartedAt = new Map<string, number>();
  private readonly commands = new Map<string, Record<string, unknown>>();
  private readonly commandOutput = new Map<string, string>();
  private readonly mcpToolCalls = new Map<string, Record<string, unknown>>();
  private readonly planText = new Map<string, string>();
  private readonly approvals = new Map<string, PendingCodexApproval>();
  private readonly disablesBuiltinTools: boolean;
  private currentEmit: SessionEmitter;

  constructor(ctx: KernelSessionContext) {
    this.ctx = ctx;
    this.currentEmit = ctx.emit;
    this.disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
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
      this.turnBaselineTotal = this.lastTotalUsage ? { ...this.lastTotalUsage } : null;
      this.turnLatestTotal = null;
      this.turnLastAccum = null;
      this.turnPrevTotalKey = null;

      const input: Array<Record<string, unknown>> = [];
      let fallbackReminder: string | null = null;
      if (
        this.pendingBriefFallbackThreads.has(threadId) &&
        !this.briefInjectedThreads.has(threadId)
      ) {
        this.pendingBriefFallbackThreads.delete(threadId);
        this.briefInjectedThreads.add(threadId);
        const brief = this.resolveBrief();
        fallbackReminder = brief ? formatForeignBriefReminder(brief) : null;
      }
      const isSlashCommand = SLASH_COMMAND_PATTERN.test(turn.text.trimStart());
      if (fallbackReminder && !isSlashCommand) {
        input.push({ type: "text", text: fallbackReminder, text_elements: [] });
      }
      input.push({ type: "text", text: turn.text, text_elements: [] });
      if (fallbackReminder && isSlashCommand) {
        input.push({ type: "text", text: fallbackReminder, text_elements: [] });
      }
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

      const readOnly = this.selectedMode === "ask" || this.disablesBuiltinTools;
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
    const pending = this.approvals.get(requestId);
    if (!pending) return;
    this.approvals.delete(requestId);
    this.currentEmit.interactionResolved(requestId);

    if (pending.kind === "elicitation") {
      const accepted =
        answer.type === "approval" &&
        (answer.decision === "allowOnce" || answer.decision === "allowAlways");
      this.client?.respond(pending.rpcId, {
        action: accepted ? "accept" : "decline",
        content: accepted ? {} : null,
        _meta: null,
      });
      return;
    }

    let decision: "accept" | "acceptForSession" | "decline" = "decline";
    if (answer.type === "approval") {
      if (answer.decision === "allowOnce") decision = "accept";
      else if (answer.decision === "allowAlways") decision = "acceptForSession";
    }
    this.client?.respond(pending.rpcId, { decision });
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
        this.lastTotalUsage = null;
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
    this.lastTotalUsage = null;
    this.briefInjectedThreads.clear();
    this.pendingBriefFallbackThreads.clear();
    this.currentEmit.health({ status: "idle" });
  }

  async dispose(): Promise<void> {
    this.disposed = true;
    await this.stopClient();
  }

  private resolveBrief(): ForeignBrief | null {
    const brief = this.ctx.brief;
    if (!brief) return null;
    const ownPrompt = brief.ownPrompt ?? this.ctx.workspace?.ownPrompt;
    return ownPrompt === brief.ownPrompt ? brief : { ...brief, ownPrompt };
  }

  private async closeMcpConfig(expected?: CodexMcpConfig): Promise<void> {
    const target = expected ?? this.mcpConfig;
    if (!target) return;
    if (this.mcpConfig === target) {
      this.mcpConfig = null;
    }
    await target.close();
  }

  private async stopClient(): Promise<void> {
    if (this.activeTurnId) {
      this.endTurn(this.activeTurnId, true);
    }
    this.connectPromise = null;
    const client = this.client;
    const pending = this.pendingClient;
    this.client = null;
    this.pendingClient = null;
    try {
      if (client) {
        await client.close();
      }
      if (pending && pending !== client) {
        await pending.close();
      }
    } finally {
      await this.closeMcpConfig();
    }
  }

  private async ensureConnected(emit: SessionEmitter): Promise<CodexClient> {
    if (this.disposed) throw new Error("Codex session disposed");
    if (this.client && !this.client.isClosed) return this.client;
    if (this.connectPromise) return this.connectPromise;

    const promise = (async () => {
      const executable = resolveCodexBinary(this.ctx.host);
      if (!executable) {
        const message = `${BINARY} not found. Install with: ${INSTALL_COMMAND}`;
        emit.health({ status: "failed", message, detail: LOGIN_HINT });
        throw new Error(message);
      }

      emit.health({ status: "starting" });
      await this.closeMcpConfig();
      if (this.disposed) {
        throw new Error("Codex session disposed");
      }
      const mcpConfig = prepareCodexMcpConfig(this.ctx);
      let client: CodexClient;
      try {
        client = new CodexClient({
          executable,
          // Keep all `-c` overrides after `app-server --stdio` (alongside user
          // extraArgs) so Codex's clap parser never drops pre-subcommand `-c`.
          extraArgs: [...mcpConfig.args, ...resolveExtraArgs(this.ctx.host)],
          cwd: this.ctx.cwd,
          env: { ...this.ctx.host.env, ...mcpConfig.env },
          onNotification: (method, params) => this.handleNotification(method, params),
          onRequest: (id, method, params) => this.handleServerRequest(id, method, params),
          onExit: (code, stderrTail) => this.handleProcessExit(client, code, stderrTail),
          onLog: (line) => this.ctx.host.log("debug", line),
        });
      } catch (err) {
        await mcpConfig.close();
        if (!this.disposed) {
          const message = err instanceof Error ? err.message : String(err);
          emit.health({ status: "failed", message });
        }
        throw err;
      }
      if (this.disposed) {
        await client.close();
        await mcpConfig.close();
        throw new Error("Codex session disposed");
      }
      this.pendingClient = client;
      this.mcpConfig = mcpConfig;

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
        if (this.disposed || this.pendingClient !== client) {
          throw new Error("Codex session disposed");
        }
      } catch (err) {
        if (this.pendingClient === client) this.pendingClient = null;
        if (this.client === client) this.client = null;
        await client.close();
        await this.closeMcpConfig(mcpConfig);
        if (!this.disposed) {
          const message = err instanceof Error ? err.message : String(err);
          emit.health({ status: "failed", message });
        }
        throw err;
      }

      this.pendingClient = null;
      this.client = client;
      await this.refreshModels(client, emit);
      if (this.disposed || this.client !== client) {
        if (this.client === client) this.client = null;
        await client.close();
        await this.closeMcpConfig(mcpConfig);
        throw new Error("Codex session disposed");
      }
      emit.health({ status: "ready" });
      return client;
    })().finally(() => {
      if (this.connectPromise === promise) {
        this.connectPromise = null;
      }
    });

    this.connectPromise = promise;
    return promise;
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

    const readOnly = this.selectedMode === "ask" || this.disablesBuiltinTools;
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
      try {
        const res = (await client.request<{ thread?: { id?: string } }>(
          "thread/resume",
          params,
        )) ?? {};
        this.threadId = res.thread?.id ?? resumeId;
        this.briefInjectedThreads.add(this.threadId);
        emit.state({ sessionId: this.threadId });
        return this.threadId;
      } catch (err) {
        if (this.disposed || client.isClosed) throw err;
        this.ctx.host.log("warn", "Codex thread/resume failed; starting a new thread", {
          threadId: resumeId,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }

    const params: Record<string, unknown> = {
      model: this.selectedModel,
      approvalPolicy,
      sandbox,
    };
    if (this.ctx.cwd) params.cwd = this.ctx.cwd;

    const brief = this.resolveBrief();
    const briefBody = brief ? formatForeignBriefBody(brief) : null;
    let usedNativeBrief = false;
    let needsFallbackReminder = false;
    if (briefBody) {
      if (brief?.ownPrompt === true) {
        params.baseInstructions = briefBody;
      } else {
        params.developerInstructions = briefBody;
      }
      usedNativeBrief = true;
    }

    let started: { thread?: { id?: string } };
    try {
      started = (await client.request<{ thread?: { id?: string } }>(
        "thread/start",
        params,
      )) ?? {};
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      if (
        !usedNativeBrief ||
        this.disposed ||
        client.isClosed ||
        !UNSUPPORTED_INSTRUCTIONS_PATTERN.test(message)
      ) {
        throw err;
      }
      this.ctx.host.log(
        "warn",
        "Codex thread/start rejected instructions field; falling back to first-turn reminder",
        { error: message },
      );
      delete params.baseInstructions;
      delete params.developerInstructions;
      usedNativeBrief = false;
      needsFallbackReminder = true;
      started = (await client.request<{ thread?: { id?: string } }>(
        "thread/start",
        params,
      )) ?? {};
    }

    const id = started.thread?.id;
    if (!id) {
      throw new Error("Codex thread/start did not return a thread id");
    }
    this.threadId = id;
    this.lastTotalUsage = zeroCodexBreakdown();
    if (usedNativeBrief) {
      this.briefInjectedThreads.add(id);
    } else if (needsFallbackReminder) {
      this.pendingBriefFallbackThreads.add(id);
    }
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
    if (this.pendingClient === client) {
      this.pendingClient = null;
    }
    if (this.client === client) {
      this.client = null;
      this.lastTotalUsage = null;
      void this.closeMcpConfig();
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
    let toolName = method.split("/")[1] ?? method;
    let kind: PendingCodexApproval["kind"] = "decision";
    let preview: ApprovalPreview | undefined;
    let reason =
      typeof params.reason === "string" && params.reason.length > 0
        ? params.reason
        : undefined;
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
    } else if (method === "item/mcpToolCall/requestApproval") {
      const server = nonEmptyCodexString(params.server ?? params.serverName);
      const tool = nonEmptyCodexString(params.tool ?? params.toolName);
      title = server && tool ? `Run MCP tool ${server}/${tool}` : "Run MCP tool";
      toolName =
        server && tool
          ? `mcp__${server}__${tool}`
          : server
            ? `mcp__${server}__tool`
            : "mcpToolCall";
      if (params.arguments !== undefined && params.arguments !== null) {
        preview = {
          type: "text",
          text:
            typeof params.arguments === "string"
              ? params.arguments
              : JSON.stringify(params.arguments, null, 2),
        };
      }
    } else if (
      method === "mcpServer/elicitation/request" ||
      method === "mcpServer/elicitation"
    ) {
      const meta = asCodexRecord(params._meta);
      const schema = asCodexRecord(params.requestedSchema);
      const props = asCodexRecord(schema?.properties);
      const hasFormFields = props !== undefined && Object.keys(props).length > 0;
      const isApprovalElicitation =
        params.mode !== "url" &&
        (!hasFormFields || typeof meta?.codex_approval_kind === "string");
      if (isApprovalElicitation) {
        const server = nonEmptyCodexString(params.serverName ?? params.server);
        const tool = nonEmptyCodexString(
          meta?.tool_name ??
            meta?.toolName ??
            meta?.tool ??
            params.tool ??
            params.toolName,
        );
        kind = "elicitation";
        title =
          server && tool
            ? `Allow MCP tool ${server}/${tool}`
            : server
              ? `Allow MCP request from ${server}`
              : "Allow MCP request";
        toolName = server
          ? `mcp__${server}__${tool ?? "elicitation"}`
          : "mcpToolCall";
        const message = nonEmptyCodexString(params.message);
        if (message && !reason) reason = message;
        if (meta?.tool_params !== undefined && meta.tool_params !== null) {
          preview = {
            type: "text",
            text:
              typeof meta.tool_params === "string"
                ? meta.tool_params
                : JSON.stringify(meta.tool_params, null, 2),
          };
        }
      }
    }

    if (!title) {
      this.client?.respondError(rpcId, -32601, `Unsupported server request: ${method}`);
      return;
    }

    const id = `approval:${rpcId}`;
    this.approvals.set(id, { rpcId, kind });
    this.currentEmit.interactionRequested({
      type: "approval",
      id,
      title,
      toolName,
      ...(reason ? { reason } : {}),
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
      case "item/updated": {
        const item = params.item as Record<string, unknown> | undefined;
        if (item) this.handleItemUpdated(item);
        return;
      }
      case "item/completed": {
        const item = params.item as Record<string, unknown> | undefined;
        if (item) this.handleItemCompleted(item);
        return;
      }
      case "item/mcpToolCall/progress": {
        const id = nonEmptyCodexString(params.itemId);
        const message = typeof params.message === "string" ? params.message : undefined;
        if (!id || message === undefined) return;
        const existing = this.mcpToolCalls.get(id);
        if (!existing) return;
        const updated = { ...existing, progressMessage: message };
        this.mcpToolCalls.set(id, updated);
        this.emitMcpToolCallItem(id, updated, false);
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
          | {
              modelContextWindow?: number | null;
              last?: CodexTokenCounts;
              total?: CodexTokenCounts;
            }
          | undefined;
        const used = tokenUsage?.last?.totalTokens;
        if (typeof used === "number") {
          const window =
            typeof tokenUsage?.modelContextWindow === "number" &&
            tokenUsage.modelContextWindow > 0
              ? tokenUsage.modelContextWindow
              : this.contextWindow;
          this.contextWindow = window;
          this.currentEmit.usage({ window, used });
        }
        const totalBreakdown = parseCodexBreakdown(tokenUsage?.total);
        const lastBreakdown = parseCodexBreakdown(tokenUsage?.last);
        const totalKey = totalBreakdown
          ? codexBreakdownKey(totalBreakdown, tokenUsage?.total?.totalTokens)
          : null;
        if (totalBreakdown) {
          this.lastTotalUsage = totalBreakdown;
        }
        const eventTurnId = typeof params.turnId === "string" ? params.turnId : undefined;
        const matchesActiveTurn =
          this.activeTurnId !== null &&
          (!eventTurnId || !this.serverTurnId || eventTurnId === this.serverTurnId);
        if (matchesActiveTurn) {
          if (totalBreakdown) {
            this.turnLatestTotal = totalBreakdown;
          }
          if (lastBreakdown && (totalKey === null || totalKey !== this.turnPrevTotalKey)) {
            this.turnLastAccum = addCodexBreakdown(this.turnLastAccum, lastBreakdown);
          }
          if (totalKey !== null) {
            this.turnPrevTotalKey = totalKey;
          }
        }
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
      case "mcpToolCall": {
        const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
        this.mcpToolCalls.set(id, merged);
        this.emitMcpToolCallItem(id, merged, false);
        return;
      }
      case "plan": {
        const text = typeof item.text === "string" ? item.text : "";
        this.planText.set(id, text);
        this.currentEmit.plan(id, { path: `plan:${id}`, text, status: "drafting" });
      }
    }
  }

  private handleItemUpdated(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    if (item.type === "mcpToolCall") {
      const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
      this.mcpToolCalls.set(id, merged);
      this.emitMcpToolCallItem(id, merged, false);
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
      case "mcpToolCall": {
        const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
        this.emitMcpToolCallItem(id, merged, true);
        this.mcpToolCalls.delete(id);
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

  private emitMcpToolCallItem(
    id: string,
    item: Record<string, unknown>,
    completed: boolean,
  ): void {
    const server = nonEmptyCodexString(item.server) ?? "mcp";
    const tool = nonEmptyCodexString(item.tool) ?? "tool";
    const fullName = `mcp__${server}__${tool}`;
    const rawArgs = item.arguments;
    const argRec = asCodexRecord(rawArgs);
    const input =
      argRec && Object.keys(argRec).length > 0
        ? argRec
        : rawArgs !== undefined && rawArgs !== null && !argRec
          ? { value: rawArgs }
          : undefined;
    const statusRaw = nonEmptyCodexString(item.status);
    const errRec = asCodexRecord(item.error);
    const errorMessage =
      typeof item.error === "string"
        ? item.error
        : typeof errRec?.message === "string"
          ? errRec.message
          : undefined;
    const {
      output: resultOutput,
      images,
      isError: resultIsError,
    } = extractCodexMcpContent(item.result);
    const hasError =
      (item.error !== undefined && item.error !== null) || resultIsError;
    let status: ToolStatus;
    if (statusRaw === "failed" || hasError) {
      status = "failed";
    } else if (statusRaw === "declined") {
      status = "denied";
    } else if (statusRaw === "completed" || completed) {
      status = "succeeded";
    } else {
      status = "running";
    }

    const progressMessage =
      typeof item.progressMessage === "string" ? item.progressMessage : undefined;
    const output =
      errorMessage ??
      resultOutput ??
      (status === "running" ? progressMessage : undefined);
    const filePath = input
      ? nonEmptyCodexString(input.file_path ?? input.filePath ?? input.path)
      : undefined;

    this.currentEmit.tool(id, {
      kind: "mcp",
      target: fullName,
      tool: fullName,
      callId: id,
      status,
      ...(filePath ? { path: filePath } : {}),
      ...(input ? { input } : {}),
      ...(output !== undefined ? { output } : {}),
      ...(images.length > 0 ? { images } : {}),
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
    for (const item of [...this.mcpToolCalls.values()]) {
      this.handleItemCompleted({ ...item, status: "failed" });
    }
    for (const id of [...this.planText.keys()]) {
      this.handleItemCompleted({ type: "plan", id });
    }
    for (const id of this.approvals.keys()) {
      this.currentEmit.interactionResolved(id);
    }
    this.approvals.clear();

    const usage = this.consumeTurnUsage();
    const finishedAt = Date.now();
    this.currentEmit.turnEnded(turnId, {
      interrupted,
      ...(this.turnStartedAt !== null ? { workedMs: finishedAt - this.turnStartedAt } : {}),
      ...(usage ? { usage } : {}),
      finishedAt,
    });
    this.turnStartedAt = null;

    const resolve = this.turnResolver;
    this.turnResolver = null;
    resolve?.();
  }

  private consumeTurnUsage(): TurnUsage | undefined {
    const baseline = this.turnBaselineTotal;
    const latest = this.turnLatestTotal;
    const accum = this.turnLastAccum;
    this.turnBaselineTotal = null;
    this.turnLatestTotal = null;
    this.turnLastAccum = null;
    this.turnPrevTotalKey = null;

    let delta: CodexTokenBreakdown | null = null;
    if (latest && baseline) {
      delta = diffCodexBreakdown(latest, baseline);
    }
    if (!delta) {
      delta = accum;
    }
    if (
      !delta ||
      (delta.input === 0 &&
        delta.cachedInput === 0 &&
        delta.output === 0 &&
        delta.reasoningOutput === 0)
    ) {
      return undefined;
    }

    const usage: TurnUsage = {
      inputTokens: Math.max(0, delta.input - delta.cachedInput),
      outputTokens: delta.output,
    };
    if (delta.hasCached) usage.cacheReadTokens = delta.cachedInput;
    if (delta.hasReasoning) usage.reasoningTokens = delta.reasoningOutput;
    const model = this.selectedModel.trim();
    if (model && model !== "<synthetic>" && model !== "default") {
      usage.model = model;
    }
    return usage;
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
