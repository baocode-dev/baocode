import {
  defineKernel,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  splitPath,
  type McpActionParams,
  type CommandStatus,
  type FileChangeKind,
  type FileOriginal,
  type ForeignBrief,
  type ImageAttachment,
  type InteractionAnswer,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelSessionContext,
  type KernelTurn,
  type KernelTask,
  type ModelSettingState,
  type ProjectRecord,
  type SessionEmitter,
  type SessionRecord,
  type ToolStatus,
  type TurnUsage,
} from "@baocode/kernel-sdk";
import {
  BINARY,
  INSTALL_COMMAND,
  LOGIN_HINT,
  checkCodexHealth,
  resolveCodexBinary,
  resolveExtraArgs,
  initializeCodex,
  openCodex,
  codexEnvironment,
  redactDiagnostics,
} from "./connection.ts";
import { fileDiff } from "./items.ts";
import { renderHistoryTurn, type ThreadResult, type HistoryTurn, type Row } from "./history.ts";
import { builtins, commandsFor, expandCommand } from "./commands.ts";
import { restoreSwarm, readSwarmTranscript } from "./swarm.ts";
import { CodexActivity } from "./activity.ts";
import { auxiliaryPrompt } from "./auxiliary.ts";
import { CodexInteractions } from "./interactions.ts";
import { CodexTerminals } from "./terminals.ts";
import { CodexMcpStatus } from "./mcp_status.ts";
import {
  DEFAULT_CONTEXTS,
  DEFAULT_EFFORTS,
  DEFAULT_FAST,
  DEFAULT_MODELS,
  getModels,
  listModels,
} from "./models.ts";
import { codexAccountsHandler, resolveCodexHomeForAccount } from "./accounts.ts";
import { codexStatusHooks, rateLimitWindows } from "./status.ts";
import { CodexClient, CodexRpcError } from "./client.ts";
import { prepareCodexMcpConfig, type CodexMcpConfig } from "./mcp.ts";

const DEFAULT_CONTEXT_WINDOW = 272_000;
const MAX_CATALOG_PAGES = 5;
const SLASH_COMMAND_PATTERN = /^\/[A-Za-z0-9:_-]+(?:\s|$)/;
const UNSUPPORTED_INSTRUCTIONS_PATTERN =
  /unknown field|unrecognized field|invalid param|baseInstructions|developerInstructions/i;
const UNSUPPORTED_CONFIG_PATTERN =
  /unknown field|unrecognized field|invalid param|\bconfig\b|model_context_window/i;
const SERVICE_TIER_FIELD_PATTERN = /serviceTier|service_tier/i;
const UNSUPPORTED_SERVICE_TIER_PATTERN =
  /unknown field|unrecognized field|invalid param|serviceTier|service_tier/i;

function normalizeFastSelection(value: string | undefined): "fast" | "standard" {
  const lower = value?.trim().toLowerCase();
  return lower === "fast" || lower === "priority" ? "fast" : "standard";
}

function isFastServiceTier(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const lower = value.trim().toLowerCase();
  return lower === "fast" || lower === "priority";
}

function parseContextTokens(value: unknown): number | undefined {
  if (typeof value === "number") {
    return Number.isFinite(value) && value > 0 ? Math.trunc(value) : undefined;
  }
  if (typeof value !== "string") return undefined;
  const normalized = value.trim().toLowerCase().replaceAll("_", "").replaceAll(",", "");
  if (!normalized || normalized === "default") return undefined;
  const match = /^(\d+(?:\.\d+)?)\s*([km])?$/.exec(normalized);
  if (!match) return undefined;
  const num = Number(match[1]);
  if (!Number.isFinite(num) || num <= 0) return undefined;
  const unit = match[2];
  const mult = unit === "m" ? 1_000_000 : unit === "k" ? 1_000 : 1;
  const tokens = Math.round(num * mult);
  return tokens > 0 ? tokens : undefined;
}

function normalizeContextSelection(value: string | undefined): string {
  if (!value) return "default";
  const trimmed = value.trim();
  if (!trimmed || trimmed.toLowerCase() === "default") return "default";
  if (DEFAULT_CONTEXTS.some((o) => o.id === trimmed)) return trimmed;
  const tokens = parseContextTokens(trimmed);
  return tokens !== undefined ? String(tokens) : "default";
}

type SandboxMode = "read-only" | "workspace-write" | "danger-full-access";
type ApprovalPolicy = "untrusted" | "on-request" | "never";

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
      nonEmptyCodexString(rec.mediaType ?? rec.mimeType ?? rec.media_type) ?? "image/png";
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
      src.media_type ?? src.mediaType ?? src.mimeType ?? rec.mediaType ?? rec.mimeType,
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
  "permission",
  "effort",
  "contextSize",
  "fast",
  "commands",
  "startPlans",
  "suggestFiles",
  "context",
  "usage",
  "backgroundTasks",
  "queue",
  "watchEdits",
  "rewind",
  "fork",
  "rename",
  "images",
  "loadHistory",
  "catalog",
  "mcp",
  "mcpServers",
  "subagents",
  "swarm",
  "quota",
  "accounts",
  "auxiliary",
  "remote",
  "auth",
  "actions",
  "statusPanel",
] as const;

const MODES: KernelOption[] = [
  {
    id: "agent",
    label: "Agent",
    description: "Edit the workspace, ask before commands",
  },
  {
    id: "plan",
    label: "Plan",
    description: "Prepare a plan without modifying the workspace",
  },
  {
    id: "ask",
    label: "Ask",
    description: "Read-only: answer questions",
  },
];

const PERMISSIONS: KernelOption[] = [
  { id: "default", label: "Use configured approvals" },
  { id: "acceptEdits", label: "Allow workspace edits" },
  { id: "dontAsk", label: "Reject requests for extra access" },
  { id: "bypassPermissions", label: "No prompts within the configured sandbox", caution: true },
];

interface QueuedTurn {
  turn: KernelTurn;
  emit: SessionEmitter;
  resolve: () => void;
  reject: (err: unknown) => void;
}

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

async function listCodexThreads(ctx: KernelHostContext, cwd?: string): Promise<SessionRecord[]> {
  let client: CodexClient | undefined;
  try {
    client = await openCodex(ctx);
    const records: SessionRecord[] = [];
    const cursors = new Set<string>();
    const ids = new Set<string>();
    let cursor: string | null | undefined = null;
    for (let page = 0; page < MAX_CATALOG_PAGES; page++) {
      const params: Record<string, unknown> = {
        archived: false,
        limit: 100,
        sortKey: "updated_at",
      };
      if (cwd) params.cwd = cwd;
      if (cursor) params.cursor = cursor;
      const response =
        (await client.request<{
          data?: CodexThreadEntry[];
          nextCursor?: string | null;
        }>("thread/list", params)) ?? {};
      for (const thread of response.data ?? []) {
        const record = toSessionRecord(thread);
        if (record && !ids.has(record.id)) {
          ids.add(record.id);
          records.push(record);
        }
      }
      if (!response.nextCursor || cursors.has(response.nextCursor)) break;
      cursors.add(response.nextCursor);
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
    await client?.close();
  }
}

class CodexSession implements KernelSession {
  private readonly ctx: KernelSessionContext;
  private client: CodexClient | null = null;
  private pendingClient: CodexClient | null = null;
  private mcpConfig: CodexMcpConfig | null = null;
  private connectPromise: Promise<CodexClient> | null = null;
  private threadId: string | null = null;
  private resumeId?: string;
  private threadPromise: Promise<string> | null = null;
  private generation = 0;
  private readonly queue: QueuedTurn[] = [];
  private running = false;
  private turnIds = new Map<string, string>();
  private historyMode?: string;
  private loadedHistory = false;
  private historyCursor?: string;
  private loadingHistory = false;
  private readonly finishedIds = new Set<string>();
  private agentTasks: KernelTask[] = [];
  private terminalTasks: KernelTask[] = [];
  private terminals?: CodexTerminals;
  private readonly activity = new CodexActivity(
    () => this.currentEmit,
    () => this.threadId,
    (tasks) => {
      this.agentTasks = tasks;
      this.publishTasks();
    },
  );
  private interactions?: CodexInteractions;
  private mcpStatus?: CodexMcpStatus;
  private readonly mcpOverrides = new Map<string, boolean>();
  private changingMcp?: Promise<unknown>;
  private selectedPermission: string;
  private contextUsed = 0;
  private pendingPlan?: { id: string; text: string };
  private inPlanMode = false;
  private manualCompact = false;
  private hasServerModels = false;
  private readOnlyTurn = false;
  private compactReported = false;
  private readonly edits = new Map<string, Promise<void>>();
  private readonly editHooks = new Set<Promise<void>>();
  private disposed = false;
  private readonly briefInjectedThreads = new Set<string>();
  private readonly pendingBriefFallbackThreads = new Set<string>();

  private models: KernelOption[] = [...DEFAULT_MODELS];
  private selectedModel: string;
  private explicitModel: boolean;
  private selectedMode: "agent" | "ask" | "plan";
  private selectedEffort: string;
  private effortByModel: Record<string, string> = {};
  private effortOptionsByModel: Record<string, KernelOption[]> = {};
  private selectedContext: string;
  private contextByModel: Record<string, string> = {};
  private selectedFast: "fast" | "standard" = "standard";
  private explicitFast = false;
  private fastByModel: Record<string, "fast" | "standard"> = {};
  private fastOptionsByModel: Record<string, KernelOption[]> = {};
  private fastWireTierByModel: Record<string, string> = {};
  private hasServerFastMetadata = false;
  private appliedServiceTier: string | null | undefined = undefined;
  private serverRejectsServiceTier = false;
  private appliedContextWindow: number | null = null;
  private threadHasRollout = false;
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
  private readonly disablesBuiltinTools: boolean;
  private currentEmit: SessionEmitter;

  constructor(ctx: KernelSessionContext) {
    this.ctx = ctx;
    this.currentEmit = ctx.emit;
    this.disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
    const model = ctx.settings.model || ctx.model;
    this.explicitModel = !!model;
    this.selectedModel = model || DEFAULT_MODELS[0].id;
    this.selectedMode =
      ctx.settings.mode === "ask"
        ? "ask"
        : ctx.settings.mode === "plan" || ctx.permissionMode === "plan"
          ? "plan"
          : "agent";
    const permission = ctx.settings.permission || ctx.permissionMode;
    this.selectedPermission = PERMISSIONS.find((opt) => opt.id === permission)?.id ?? "default";
    this.selectedEffort = ctx.settings.effort || ctx.effort || "medium";
    if (ctx.settings.effort || ctx.effort)
      this.effortByModel[this.selectedModel] = this.selectedEffort;
    const rawContext =
      nonEmptyCodexString(ctx.settings.context) ??
      (typeof ctx.autocompact === "number" && ctx.autocompact > 0
        ? String(Math.trunc(ctx.autocompact))
        : undefined);
    this.selectedContext = normalizeContextSelection(rawContext);
    if (rawContext) this.contextByModel[this.selectedModel] = this.selectedContext;
    const rawFast = nonEmptyCodexString(ctx.settings.fast) ?? nonEmptyCodexString(ctx.fast);
    if (rawFast !== undefined) {
      this.explicitFast = true;
      this.selectedFast = normalizeFastSelection(rawFast);
      this.fastByModel[this.selectedModel] = this.selectedFast;
    }
    this.contextWindow = this.resolveContextWindow() ?? DEFAULT_CONTEXT_WINDOW;
    this.resumeId = ctx.resume?.id;
    this.emitInitialState(ctx.emit);
  }

  private emitInitialState(emit: SessionEmitter): void {
    emit.state({
      health: { status: "idle" },
      ...(this.ctx.resume?.id ? { sessionId: this.ctx.resume.id } : {}),
      model: { options: this.models, selected: this.selectedModel },
      mode: { options: MODES, selected: this.selectedMode },
      permission: { options: PERMISSIONS, selected: this.selectedPermission },
      canFork: false,
      effort: this.buildEffortState(),
      contextSize: this.buildContextState(),
      fast: this.buildFastState(),
      commands: [
        ...builtins,
        ...[...commandsFor(this.resolveBrief()).values()].map(
          ({ name, description, argumentHint }) => ({ name, description, argumentHint }),
        ),
      ],
      contextWindow: this.contextWindow,
    });
  }

  private buildContextState(): ModelSettingState {
    const state: ModelSettingState = {
      options: DEFAULT_CONTEXTS,
      selected: this.selectedContext,
    };
    if (Object.keys(this.contextByModel).length > 0) {
      state.selectedByModel = { ...this.contextByModel };
    }
    return state;
  }

  private resolveContextWindow(): number | undefined {
    return (
      parseContextTokens(this.selectedContext) ??
      parseContextTokens(this.ctx.host.config.contextWindow)
    );
  }

  private buildFastState(): ModelSettingState {
    const state: ModelSettingState = {
      toggle: true,
      selected: this.selectedFast,
    };
    if (this.hasServerFastMetadata) {
      state.optionsByModel = { ...this.fastOptionsByModel };
    } else if (!this.hasServerModels) {
      state.options = DEFAULT_FAST;
    } else {
      state.options = [];
    }
    if (Object.keys(this.fastByModel).length > 0) {
      state.selectedByModel = { ...this.fastByModel };
    }
    return state;
  }

  private modelSupportsFast(model: string): boolean {
    if (!this.hasServerFastMetadata) return !this.hasServerModels;
    return (this.fastOptionsByModel[model]?.length ?? 0) > 0;
  }

  private resolveServiceTierForRequest(): string | null | undefined {
    if (this.serverRejectsServiceTier) return undefined;
    const model = this.selectedModel;
    const mode = this.fastByModel[model] ?? this.selectedFast;
    if (mode === "fast" && this.modelSupportsFast(model)) {
      return this.fastWireTierByModel[model] ?? "fast";
    }
    if (this.explicitFast || this.appliedServiceTier != null) {
      return null;
    }
    return undefined;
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
      if (this.resumeId && !this.threadId) {
        await this.ensureThread(emit);
      }
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      emit.health({ status: "failed", message });
    }
  }

  private requestModel(): string | undefined {
    // Fallback picker entries are suggestions. Let the CLI choose its default
    // if it could not give us a catalog and the user has not selected one.
    return this.explicitModel || this.hasServerModels ? this.selectedModel : undefined;
  }

  private policy() {
    const config = this.ctx.host.config;
    const configured = configuredSandboxMode(config);
    const sandbox: SandboxMode =
      this.selectedMode !== "agent" || this.disablesBuiltinTools
        ? "read-only"
        : (this.selectedPermission === "acceptEdits" || this.selectedPermission === "dontAsk") &&
            configured !== "read-only"
          ? "workspace-write"
          : configured;
    const noPrompts =
      this.selectedPermission === "dontAsk" || this.selectedPermission === "bypassPermissions";
    const approvalPolicy =
      sandbox === "read-only" || noPrompts ? "never" : configuredApprovalPolicy(config);
    return { sandbox, approvalPolicy };
  }

  async send(turn: KernelTurn, emit: SessionEmitter): Promise<void> {
    if (this.changingMcp) await this.changingMcp;
    if (this.disposed || this.sentTurns.has(turn.id)) return;
    this.sentTurns.add(turn.id);
    if (this.sentTurns.size > 2048) this.sentTurns.delete(this.sentTurns.values().next().value!);
    return new Promise<void>((resolve, reject) => {
      if (this.running) {
        emit.itemUpserted(turn.id, {
          t: "user",
          text: turn.text,
          images: turn.images,
          queued: true,
        });
      }
      this.queue.push({ turn, emit, resolve, reject });
      if (this.running && turn.now) void this.sendQueuedNow(turn.id);
      else void this.drainQueue();
    });
  }

  private async drainQueue(): Promise<void> {
    if (this.running) return;
    this.running = true;
    try {
      while (!this.disposed && this.queue.length) {
        const entry = this.queue.shift()!;
        try {
          await this.runTurn(entry.turn, entry.emit);
          await Promise.allSettled([...this.editHooks]);
          entry.resolve();
        } catch (e) {
          entry.reject(e);
        }
      }
    } finally {
      this.running = false;
    }
  }

  cancelQueued(turnId: string): boolean {
    const idx = this.queue.findIndex((e) => e.turn.id === turnId);
    if (idx < 0) return false;
    const [entry] = this.queue.splice(idx, 1);
    entry.emit.itemRemoved(turnId);
    entry.resolve();
    return true;
  }

  moveQueued(turnId: string, index: number): void {
    const idx = this.queue.findIndex((e) => e.turn.id === turnId);
    if (idx < 0) return;
    const [entry] = this.queue.splice(idx, 1);
    this.queue.splice(Math.max(0, index), 0, entry);
    entry.emit.queueReordered(this.queue.map((e) => e.turn.id));
  }

  async sendQueuedNow(turnId: string): Promise<void> {
    const index = this.queue.findIndex((e) => e.turn.id === turnId);
    if (index < 0) return;
    const entry = this.queue[index];
    if (
      !this.threadId ||
      !this.client ||
      !this.serverTurnId ||
      this.manualCompact ||
      SLASH_COMMAND_PATTERN.test(entry.turn.text.trimStart())
    ) {
      this.moveQueued(turnId, 0);
      return;
    }
    this.queue.splice(index, 1);
    const generation = this.generation;
    try {
      await this.client.request("turn/steer", {
        threadId: this.threadId,
        expectedTurnId: this.serverTurnId,
        clientUserMessageId: turnId,
        input: this.turnInput(entry.turn),
      });
      entry.emit.userMessage(turnId, entry.turn);
      entry.resolve();
    } catch (error) {
      if (this.disposed || this.generation !== generation) {
        entry.emit.itemRemoved(turnId);
        entry.resolve();
      } else if (error instanceof CodexRpcError) {
        // A racing completion or older server rejected steering. Send next.
        this.queue.unshift(entry);
        void this.drainQueue();
      } else {
        // A timeout has unknown delivery status. Never resend automatically.
        entry.emit.notice(turnId + ":steer", "error", "Could not confirm delivery to Codex.");
        entry.emit.itemRemoved(turnId);
        entry.reject(error);
      }
    }
  }

  private turnInput(turn: KernelTurn, reminder?: string | null): Array<Record<string, unknown>> {
    const command = turn.text.trim();
    const prompt =
      command === "/init"
        ? "Inspect this project and create or update AGENTS.md with concise repository-specific instructions."
        : command === "/diff"
          ? "Inspect and summarize the staged and unstaged Git diff in this workspace. Do not modify any files."
          : expandCommand(
              turn.text,
              commandsFor(this.resolveBrief()),
              this.ctx.sessionId || this.threadId || "",
              !this.disablesBuiltinTools || !this.ctx.mcpServers?.some((s) => s.name === "remote"),
            );
    const texts = [prompt];
    if (reminder) {
      if (SLASH_COMMAND_PATTERN.test(command)) texts.push(reminder);
      else texts.unshift(reminder);
    }
    return [
      ...[...texts, ...(turn.notes ?? [])].map((text) => ({
        type: "text",
        text,
        text_elements: [],
      })),
      ...(turn.images ?? []).map((image) => ({
        type: "image",
        url: `data:${image.mediaType || "image/png"};base64,${image.data}`,
      })),
    ];
  }

  private async runTurn(turn: KernelTurn, emit: SessionEmitter): Promise<void> {
    this.currentEmit = emit;
    this.activeTurnId = turn.id;
    this.pendingPlan = undefined;
    this.serverTurnId = null;
    this.turnStartedAt = Date.now();
    this.manualCompact = false;
    this.readOnlyTurn = turn.text.trim() === "/diff" || this.policy().sandbox === "read-only";
    this.compactReported = false;

    emit.turnStarted(turn.id);
    emit.userMessage(turn.id, turn);

    const turnDone = new Promise<void>((resolve) => {
      this.turnResolver = resolve;
    });

    try {
      const command = turn.text.trim();
      if (command === "/new") {
        this.resetThread();
        emit.state({ sessionId: null });
        emit.notice(turn.id + ":new", "command", "Started a new Codex conversation.");
        this.endTurn(turn.id, false);
        return;
      }
      const client = await this.ensureConnected(emit);
      if (this.activeTurnId !== turn.id) return;
      const threadId = await this.ensureThread(emit);
      if (this.activeTurnId !== turn.id) return;
      this.turnBaselineTotal = this.lastTotalUsage ? { ...this.lastTotalUsage } : null;
      this.turnLatestTotal = null;
      this.turnLastAccum = null;
      this.turnPrevTotalKey = null;

      const review =
        !this.pendingBriefFallbackThreads.has(threadId) &&
        /^\/review(?:\s+([\s\S]+))?$/.exec(command);
      if (command === "/compact" || review) {
        if (review && (this.policy().sandbox === "read-only" || this.selectedMode !== "agent")) {
          throw new Error("Switch to Agent mode to run a native review.");
        }
        this.manualCompact = !review;
        if (this.manualCompact) emit.activity("compacting");
        const result = review
          ? await client.request<{ turn?: { id?: string } }>("review/start", {
              threadId,
              delivery: "inline",
              target: review[1]
                ? { type: "custom", instructions: review[1] }
                : { type: "uncommittedChanges" },
            })
          : await client.request<{ turn?: { id?: string } }>("thread/compact/start", { threadId });
        this.acceptTurnId(turn.id, result.turn?.id);
        await turnDone;
        return;
      }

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
      const input = this.turnInput(turn, fallbackReminder);
      const { sandbox, approvalPolicy } = this.policy();
      const effort =
        this.effortOptionsByModel[this.selectedModel]?.length === 0
          ? undefined
          : (this.effortByModel[this.selectedModel] ?? this.selectedEffort);
      this.readOnlyTurn ||= sandbox === "read-only";
      const requestedModel = this.requestModel();
      const params: Record<string, unknown> = {
        threadId,
        input,
        model: requestedModel,
        approvalPolicy: this.readOnlyTurn ? "never" : approvalPolicy,
        sandboxPolicy: toSandboxPolicy(this.readOnlyTurn ? "read-only" : sandbox),
        clientUserMessageId: turn.id,
      };
      if (this.ctx.cwd) params.cwd = this.ctx.cwd;
      if (effort && (requestedModel || this.ctx.settings.effort || this.ctx.effort))
        params.effort = effort;
      const desiredServiceTier = this.resolveServiceTierForRequest();
      if (desiredServiceTier !== undefined) {
        params.serviceTier = desiredServiceTier;
      }
      const plan = this.selectedMode === "plan";
      if ((plan || this.inPlanMode) && requestedModel) {
        params.collaborationMode = {
          mode: plan ? "plan" : "default",
          settings: {
            model: requestedModel,
            reasoning_effort: effort ?? null,
            developer_instructions: null,
          },
        };
      }

      let started: { turn?: { id?: string } };
      try {
        started =
          (await client.request<{ turn?: { id?: string } }>("turn/start", params)) ?? {};
      } catch (err) {
        if (
          params.serviceTier === undefined ||
          this.disposed ||
          client.isClosed ||
          this.client !== client ||
          !this.isUnsupportedServiceTierError(err)
        ) {
          throw err;
        }
        this.serverRejectsServiceTier = true;
        this.ctx.host.log(
          "warn",
          "Codex turn/start rejected serviceTier; retrying without fast service tier",
          { error: err instanceof Error ? err.message : String(err) },
        );
        delete params.serviceTier;
        started =
          (await client.request<{ turn?: { id?: string } }>("turn/start", params)) ?? {};
      }
      if (params.serviceTier !== undefined) {
        this.appliedServiceTier =
          typeof params.serviceTier === "string" ? params.serviceTier : null;
      }
      this.threadHasRollout = true;
      this.inPlanMode = plan && !!requestedModel;
      this.acceptTurnId(turn.id, started.turn?.id);
    } catch (err) {
      if (this.activeTurnId !== turn.id) return;
      const message = err instanceof Error ? err.message : String(err);
      emit.notice(`${turn.id}:error`, "error", message);
      if (this.activeTurnId === turn.id) {
        this.endTurn(turn.id, true);
      }
      return;
    }

    await turnDone;
  }

  private acceptTurnId(id: string, serverId?: string): void {
    if (!serverId) return;
    if (this.activeTurnId !== id) {
      if (this.cancelledTurns.delete(id)) this.sendInterrupt(serverId);
      this.finishedIds.add(serverId);
      return;
    }
    this.serverTurnId = serverId;
    if (this.ctx.persist !== false && !this.turnIds.has(id)) {
      this.turnIds.set(id, serverId);
      if (this.turnIds.size === 1) this.currentEmit.state({ canFork: true });
    }
  }

  async cancel(): Promise<void> {
    const turnId = this.activeTurnId;
    if (!turnId) return;
    if (!this.serverTurnId) {
      this.cancelledTurns.add(turnId);
      if (this.cancelledTurns.size > 32)
        this.cancelledTurns.delete(this.cancelledTurns.values().next().value!);
    }
    this.sendInterrupt();
    this.endTurn(turnId, true);
  }

  async answer(requestId: string, answer: InteractionAnswer): Promise<void> {
    await this.interactions?.answer(requestId, answer);
  }

  async mcp(params: McpActionParams): Promise<unknown> {
    if (this.changingMcp) await this.changingMcp;
    await this.ensureConnected(this.currentEmit);
    if (params.action !== "setEnabled") return this.mcpStatus?.action(params);
    const key = params.name && this.mcpStatus?.localKey(params.name);
    if (
      !key ||
      typeof params.enabled !== "boolean" ||
      this.running ||
      this.changingMcp ||
      this.threadPromise ||
      this.loadingHistory ||
      this.terminalTasks.length ||
      (this.threadId && this.ctx.persist === false)
    )
      return { ok: false };
    const change = this.changeMcp(key, params.enabled);
    this.changingMcp = change;
    try {
      return await change;
    } finally {
      this.changingMcp = undefined;
    }
  }

  private async changeMcp(key: string, enabled: boolean) {
    // Restart only this session. A config/value/write would also change every
    // terminal using the same CODEX_HOME. Retain the previous value on failure.
    const old = this.mcpOverrides.get(key);
    const reopen = async () => {
      await this.release();
      await this.ensureConnected(this.currentEmit);
      if (this.resumeId) await this.ensureThread(this.currentEmit);
      return this.mcpStatus!.refresh();
    };
    this.mcpOverrides.set(key, enabled);
    try {
      const servers = await reopen();
      return { ok: true, servers };
    } catch {
      if (old === undefined) this.mcpOverrides.delete(key);
      else this.mcpOverrides.set(key, old);
      if (!this.disposed) await reopen().catch(() => {});
      return { ok: false };
    }
  }

  async contextUsage(): Promise<Record<string, unknown>> {
    return { maxTokens: this.contextWindow, totalTokens: this.contextUsed, categories: [] };
  }

  private publishTasks(): void {
    this.currentEmit.tasks([...this.terminalTasks, ...this.agentTasks]);
  }

  async stopTask(taskId: string): Promise<void> {
    await this.terminals?.stop(taskId);
  }

  private dropTerminals(): void {
    this.terminals?.dispose();
    this.terminals = undefined;
    if (this.terminalTasks.length) {
      this.terminalTasks = [];
      this.publishTasks();
    }
  }

  private updateLimits(snapshot: unknown): void {
    const limits = rateLimitWindows(snapshot);
    this.currentEmit.state({ accountLimits: limits });
    this.currentEmit.stats({ limits, limitsState: limits.length ? "idle" : "unavailable" });
  }

  async refreshUsage(): Promise<void> {
    const client = await this.ensureConnected(this.currentEmit);
    try {
      const result = await client.request("account/rateLimits/read", undefined, 5000);
      if (this.client === client) this.updateLimits(result.rateLimits);
    } catch {
      if (this.client === client) this.currentEmit.stats({ limitsState: "unavailable" });
    }
  }

  async suggestFiles(query: string): Promise<string[]> {
    if (!this.ctx.cwd || this.disablesBuiltinTools) return [];
    const client = await this.ensureConnected(this.currentEmit);
    const result = await client.request<{ files?: { path: string }[] }>(
      "fuzzyFileSearch",
      {
        query,
        roots: [this.ctx.cwd],
        cancellationToken: null,
      },
      3000,
    );
    return (result.files ?? []).map((item) => item.path).filter(Boolean);
  }

  private prependHistory(turns: HistoryTurn[], cursor?: string | null) {
    const rows: Row[] = [];
    const ids = new Map<string, string>();
    for (const turn of turns) {
      const ref = renderHistoryTurn(turn, rows);
      if (ref) ids.set(ref.itemId, ref.turnId);
    }
    this.turnIds = new Map([...ids, ...this.turnIds]);
    this.historyCursor = cursor ?? undefined;
    if (rows.length && (this.loadedHistory || this.ctx.settings.historyAlreadyShown !== "true"))
      this.currentEmit.historyPrepended(rows);
    this.loadedHistory = true;
    this.currentEmit.state({
      canFork: !!this.turnIds.size,
      hasEarlierHistory: !!this.historyCursor,
    });
  }

  async loadEarlier(): Promise<void> {
    const { client, threadId, historyCursor: cursor } = this;
    if (!client || !threadId || this.loadingHistory || (!cursor && this.loadedHistory)) return;
    this.loadingHistory = true;
    this.currentEmit.state(
      this.loadedHistory ? { loadingEarlier: true } : { loadingHistory: true },
    );
    try {
      const page = await client.request<{ data: HistoryTurn[]; nextCursor?: string }>(
        "thread/turns/list",
        {
          threadId,
          cursor,
          limit: 30,
          sortDirection: "desc",
          itemsView: "full",
        },
        10000,
      );
      if (this.client !== client || threadId !== this.threadId) return;
      this.prependHistory(
        page.data.slice().reverse(),
        page.nextCursor === cursor ? null : page.nextCursor,
      );
    } catch (err) {
      if (this.client === client && threadId === this.threadId) {
        this.currentEmit.notice("codex:history", "warning", redactDiagnostics(String(err)));
        this.currentEmit.state({ hasEarlierHistory: true });
      }
    } finally {
      this.loadingHistory = false;
      this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
    }
  }

  async rename(title: string): Promise<void> {
    if (!title.trim()) return;
    const threadId = await this.ensureThread(this.currentEmit);
    await this.client!.request("thread/name/set", { threadId, name: title.trim() });
  }

  async fork({ before, title }: { before?: string; title: string }): Promise<SessionRecord | null> {
    if (
      this.activeTurnId ||
      this.ctx.persist === false ||
      (!this.resumeId && !this.threadHasRollout)
    )
      return null;
    const threadId = await this.ensureThread(this.currentEmit);
    const beforeTurnId = before ? this.turnIds.get(before) : undefined;
    if (before && !beforeTurnId) return null;
    const client = this.client!;
    const { thread } = await client.request<{ thread: CodexThreadEntry }>("thread/fork", {
      threadId,
      beforeTurnId,
      ...this.policy(),
    });
    if (!thread?.id || thread.id === threadId) return null;
    if (title.trim())
      await client.request("thread/name/set", { threadId: thread.id, name: title.trim() });
    return toSessionRecord({
      ...thread,
      cwd: thread.cwd || this.ctx.cwd,
      name: title.trim() || thread.name,
    });
  }

  async startBuilding(): Promise<void> {
    if (!this.pendingPlan || this.activeTurnId) return;
    const plan = this.pendingPlan;
    this.pendingPlan = undefined;
    this.currentEmit.plan(plan.id, {
      path: "",
      text: plan.text,
      status: "approved",
    });
    await this.select("mode", "agent");
    await this.send(
      { id: crypto.randomUUID(), text: "Implement the approved plan:\n" + plan.text },
      this.currentEmit,
    );
  }

  async select(kind: string, id: string, model?: string): Promise<void> {
    if (kind === "model") {
      this.explicitModel = true;
      this.selectedModel = id;
      const patchEffort = this.effortByModel[id];
      if (patchEffort) this.selectedEffort = patchEffort;
      const patchContext = this.contextByModel[id];
      if (patchContext) {
        this.selectedContext = patchContext;
        this.contextWindow = this.resolveContextWindow() ?? DEFAULT_CONTEXT_WINDOW;
      }
      const nextFast: "fast" | "standard" = this.modelSupportsFast(id)
        ? (this.fastByModel[id] ?? "standard")
        : "standard";
      const fastChanged = nextFast !== this.selectedFast;
      this.selectedFast = nextFast;
      this.currentEmit.state({
        model: { selected: id },
        ...(patchEffort ? { effort: { selected: patchEffort } } : {}),
        ...(patchContext
          ? {
              contextSize: this.buildContextState(),
              contextWindow: this.contextWindow,
            }
          : {}),
        ...(fastChanged ? { fast: this.buildFastState() } : {}),
      });
      return;
    }
    if (kind === "mode") {
      if (id !== "agent" && id !== "ask" && id !== "plan") return;
      this.selectedMode = id;
      this.currentEmit.state({ mode: { selected: this.selectedMode } });
      return;
    }
    if (kind === "permission" && PERMISSIONS.some((p) => p.id === id)) {
      this.selectedPermission = id;
      this.currentEmit.state({ permission: { selected: id } });
      return;
    }
    if (kind === "effort") {
      if (!model || model === this.selectedModel) this.selectedEffort = id;
      const targetModel = model ?? this.selectedModel;
      if (targetModel) {
        this.effortByModel[targetModel] = id;
      }
      this.currentEmit.state({ effort: this.buildEffortState() });
      return;
    }
    if (kind === "context" || kind === "contextSize") {
      const normalized = normalizeContextSelection(id);
      if (!model || model === this.selectedModel) {
        this.selectedContext = normalized;
        this.contextWindow = this.resolveContextWindow() ?? DEFAULT_CONTEXT_WINDOW;
      }
      const targetModel = model ?? this.selectedModel;
      if (targetModel) {
        this.contextByModel[targetModel] = normalized;
      }
      this.currentEmit.state({
        contextSize: this.buildContextState(),
        contextWindow: this.contextWindow,
      });
      return;
    }
    if (kind === "fast") {
      const normalized = normalizeFastSelection(id);
      const targetModel = model ?? this.selectedModel;
      const effective: "fast" | "standard" =
        normalized === "fast" && targetModel && !this.modelSupportsFast(targetModel)
          ? "standard"
          : normalized;
      this.explicitFast = true;
      if (!model || model === this.selectedModel) {
        this.selectedFast = effective;
      }
      if (targetModel) {
        this.fastByModel[targetModel] = effective;
      }
      this.currentEmit.state({ fast: this.buildFastState() });
    }
  }

  async rewind(params: {
    itemId: string;
    index: number;
    turns: number;
    lastSeen?: string;
  }): Promise<boolean> {
    if (
      this.activeTurnId ||
      this.loadingHistory ||
      this.ctx.persist === false ||
      !Number.isInteger(params.turns) ||
      params.turns < 1 ||
      (!this.threadId && !this.resumeId)
    )
      return false;
    try {
      const threadId = await this.ensureThread(this.currentEmit);
      const keys = [...this.turnIds.keys()];
      const beforeTurnId = this.turnIds.get(params.itemId);
      const index = keys.indexOf(params.itemId);
      if (!beforeTurnId || (params.lastSeen && params.lastSeen !== keys.at(-1))) return false;
      // Paginated Codex sessions use a stable native turn boundary. Only
      // legacy servers understand count-based rollback. Never retry a failed
      // mutation after an ambiguous result or timeout.
      if (this.historyMode === "paginated") {
        await this.client!.request("thread/revert", { threadId, beforeTurnId });
      } else {
        if (keys.length - index !== params.turns) return false;
        await this.client!.request("thread/rollback", { threadId, numTurns: params.turns });
      }
      this.lastTotalUsage = null;
      this.contextUsed = 0;
      this.pendingPlan = undefined;
      for (const id of keys.slice(index)) this.turnIds.delete(id);
      this.currentEmit.state({ canFork: !!this.turnIds.size });
    } catch (err) {
      this.ctx.host.log("warn", "Codex rewind failed", { error: redactDiagnostics(String(err)) });
      return false;
    }
    this.currentEmit.rewound({ itemId: params.itemId, index: params.index });
    return true;
  }

  private resetThread(): void {
    this.threadId = null;
    this.appliedContextWindow = null;
    this.threadHasRollout = false;
    void this.terminals?.refresh();
    this.resumeId = undefined;
    this.threadPromise = null;
    this.lastTotalUsage = null;
    this.contextUsed = 0;
    this.inPlanMode = false;
    this.pendingPlan = undefined;
    this.turnIds.clear();
    this.historyMode = undefined;
    this.historyCursor = undefined;
    this.loadedHistory = false;
    this.currentEmit.state({ canFork: false, hasEarlierHistory: false });
    this.briefInjectedThreads.clear();
    this.pendingBriefFallbackThreads.clear();
  }

  async release(): Promise<void> {
    this.resumeId = this.ctx.persist === false ? undefined : (this.threadId ?? this.resumeId);
    await this.stopClient();
    this.threadId = null;
    this.appliedContextWindow = null;
    this.threadHasRollout = this.resumeId !== undefined;
    this.lastTotalUsage = null;
  }

  async restart(): Promise<void> {
    await this.release();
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
    ++this.generation;
    this.threadPromise = null;
    for (const { turn } of [...this.queue]) this.cancelQueued(turn.id);
    this.dropTerminals();
    this.mcpStatus?.dispose();
    this.mcpStatus = undefined;
    this.interactions?.clear();
    this.interactions = undefined;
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
    if (this.connectPromise) return this.connectPromise;
    if (this.client && !this.client.isClosed) return this.client;

    const generation = this.generation;
    const promise = (async () => {
      const executable = resolveCodexBinary(this.ctx.host);
      if (!executable) {
        const message = `${BINARY} not found. Install with: ${INSTALL_COMMAND}`;
        emit.health({ status: "failed", message, detail: LOGIN_HINT });
        throw new Error(message);
      }

      emit.health({ status: "starting" });
      await this.closeMcpConfig();
      if (this.disposed || this.generation !== generation) {
        throw new Error("Codex session disposed");
      }
      const accountCodexHome = resolveCodexHomeForAccount(this.ctx.host, this.ctx.accountId);
      if (this.ctx.accountId && !accountCodexHome) {
        const message = "The selected Codex account is unavailable. Select an account and retry.";
        emit.health({ status: "failed", message });
        throw new Error(message);
      }
      const mcpConfig = prepareCodexMcpConfig(this.ctx);
      let client: CodexClient;
      try {
        client = new CodexClient({
          executable,
          // Keep all `-c` overrides after `app-server --stdio` (alongside user
          // extraArgs) so Codex's clap parser never drops pre-subcommand `-c`.
          extraArgs: [
            ...mcpConfig.args,
            ...resolveExtraArgs(this.ctx.host),
            ...[...this.mcpOverrides].flatMap(([name, enabled]) => [
              "-c",
              `mcp_servers.${name}.enabled=${enabled}`,
            ]),
          ],
          cwd: this.ctx.cwd,
          env: {
            ...codexEnvironment(this.ctx.host, accountCodexHome),
            ...mcpConfig.env,
          },
          onNotification: (method, params) => {
            if (this.client === client) this.handleNotification(method, params);
          },
          onRequest: (id, method, params) => {
            if (this.client === client && this.interactions && this.activeTurnId) {
              this.interactions.request(id, method, params);
            } else {
              client.respondError(id, -32601, "No active Codex turn");
            }
          },
          onExit: (code, stderrTail) => this.handleProcessExit(client, code, stderrTail),
          onLog: (line) => this.ctx.host.log?.("debug", redactDiagnostics(line)),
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
        await initializeCodex(client, this.ctx.host);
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
      // Callbacks are already scoped to client identity. A restarted CLI may
      // reuse a turn ID from a previous process.
      this.finishedIds.clear();
      this.client = client;
      this.terminals = new CodexTerminals(
        client,
        () => this.threadId,
        (tasks) => {
          if (this.client !== client) return;
          this.terminalTasks = tasks;
          this.publishTasks();
        },
      );
      this.interactions = new CodexInteractions(
        client,
        () => this.currentEmit,
        () =>
          !this.readOnlyTurn &&
          this.policy().sandbox !== "read-only" &&
          this.selectedPermission !== "dontAsk",
        (url) => this.ctx.host.openUrl(url),
      );
      this.mcpStatus = new CodexMcpStatus(
        this.ctx,
        client,
        mcpConfig,
        () => this.threadId,
        () => this.currentEmit,
        this.mcpOverrides,
      );
      void this.mcpStatus.refresh();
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
      const { models, effortsByModel, fastByModel, fastWireTierByModel, defaults, defaultModel } =
        await listModels(client);
      if (this.client !== client || !models.length) return;
      this.hasServerModels = true;
      this.models = models;
      this.effortOptionsByModel = effortsByModel;
      this.fastOptionsByModel = fastByModel;
      this.fastWireTierByModel = fastWireTierByModel;
      this.hasServerFastMetadata = Object.keys(fastByModel).length > 0;
      if (!this.explicitModel) this.selectedModel = defaultModel ?? models[0].id;
      const requested = this.ctx.settings.effort || this.ctx.effort;
      if (requested && !this.effortByModel[this.selectedModel]) {
        this.effortByModel[this.selectedModel] = requested;
      }
      for (const { id } of models) {
        if (!this.modelSupportsFast(id) && this.fastByModel[id] === "fast") {
          this.fastByModel[id] = "standard";
        }
        const choices = effortsByModel[id];
        if (choices && !choices.length) {
          delete this.effortByModel[id];
          continue;
        }
        const cached = this.effortByModel[id];
        if (!cached || (choices && !choices.some((item) => item.id === cached))) {
          const fallback = defaults[id] || choices?.[0]?.id;
          if (fallback) this.effortByModel[id] = fallback;
        }
      }
      this.selectedEffort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
      if (!this.modelSupportsFast(this.selectedModel)) {
        this.selectedFast = "standard";
      } else if (this.fastByModel[this.selectedModel]) {
        this.selectedFast = this.fastByModel[this.selectedModel]!;
      }
      emit.state({
        model: { options: this.models, selected: this.selectedModel },
        effort: this.buildEffortState(),
        fast: this.buildFastState(),
      });
    } catch {
      // Gracefully keep DEFAULT_MODELS when model/list is unsupported or fails.
    }
  }

  private async ensureThread(emit: SessionEmitter): Promise<string> {
    const desiredContextWindow = this.resolveContextWindow() ?? null;
    if (
      this.threadId &&
      !this.serverTurnId &&
      this.ctx.persist !== false &&
      desiredContextWindow !== this.appliedContextWindow
    ) {
      await this.reloadThreadForContext();
    }
    if (this.threadPromise) return this.threadPromise;
    if (this.threadId) return this.threadId;
    const promise = this.openThread(emit).finally(() => {
      if (this.threadPromise === promise) this.threadPromise = null;
    });
    this.threadPromise = promise;
    return promise;
  }

  private async reloadThreadForContext(): Promise<void> {
    const currentId = this.threadId;
    const client = this.client;
    if (!currentId || !client || client.isClosed) return;
    try {
      await client.request("thread/unsubscribe", { threadId: currentId });
    } catch {
      // Older servers may not support thread/unsubscribe; keep the active thread intact.
      this.appliedContextWindow = this.resolveContextWindow() ?? null;
      return;
    }
    if (this.client !== client || this.threadId !== currentId) return;
    this.threadId = null;
    this.threadPromise = null;
    this.appliedContextWindow = null;
    this.resumeId = this.threadHasRollout ? currentId : undefined;
  }

  private isUnsupportedConfigError(err: unknown): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (SERVICE_TIER_FIELD_PATTERN.test(message)) return false;
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_CONFIG_PATTERN.test(message);
  }

  private isUnsupportedServiceTierError(err: unknown, strict = false): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (SERVICE_TIER_FIELD_PATTERN.test(message)) return true;
    if (strict) return false;
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_SERVICE_TIER_PATTERN.test(message);
  }

  private captureNativeServiceTier(
    tier: unknown,
    emit: SessionEmitter,
    { syncSelection = false }: { syncSelection?: boolean } = {},
  ): void {
    this.appliedServiceTier = isFastServiceTier(tier) ? tier : null;
    if (
      syncSelection &&
      !this.explicitFast &&
      isFastServiceTier(tier) &&
      this.modelSupportsFast(this.selectedModel)
    ) {
      this.selectedFast = "fast";
      this.fastByModel[this.selectedModel] = "fast";
      emit.state({ fast: this.buildFastState() });
    }
  }

  private captureNativeModel(model: string | undefined, emit: SessionEmitter): void {
    if (!model || this.requestModel()) return;
    this.selectedModel = model;
    this.hasServerModels = true;
    if (!this.models.some((m) => m.id === model))
      this.models = [{ id: model, label: model, brand: "openai" }];
    emit.state({ model: { options: this.models, selected: model } });
  }

  private async openThread(emit: SessionEmitter): Promise<string> {
    const client = await this.ensureConnected(emit);
    const { approvalPolicy, sandbox } = this.policy();
    const targetContextWindow = this.resolveContextWindow();
    const targetServiceTier = this.resolveServiceTierForRequest();
    const resumeId = this.resumeId;
    if (resumeId) {
      const params: Record<string, unknown> = {
        threadId: resumeId,
        // The catalog default need not be the model used by this thread.
        model: this.explicitModel ? this.selectedModel : undefined,
        ...(this.ctx.sessionId || this.loadedHistory ? { excludeTurns: true } : {}),
        approvalPolicy,
        sandbox,
      };
      if (this.ctx.cwd) params.cwd = this.ctx.cwd;
      if (targetContextWindow !== undefined) {
        params.config = { model_context_window: targetContextWindow };
      }
      if (targetServiceTier !== undefined) {
        params.serviceTier = targetServiceTier;
      }
      try {
        let res: ThreadResult = {};
        for (let attempt = 0; attempt < 3; attempt++) {
          try {
            res = (await client.request<ThreadResult>("thread/resume", params)) ?? {};
            break;
          } catch (err) {
            if (this.disposed || client.isClosed || this.client !== client) throw err;
            if (
              params.serviceTier !== undefined &&
              this.isUnsupportedServiceTierError(err, params.config !== undefined)
            ) {
              this.serverRejectsServiceTier = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected serviceTier; retrying without fast service tier",
                { error: err instanceof Error ? err.message : String(err) },
              );
              delete params.serviceTier;
              continue;
            }
            if (params.config && this.isUnsupportedConfigError(err)) {
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected config override; retrying without model_context_window",
                { error: err instanceof Error ? err.message : String(err) },
              );
              delete params.config;
              continue;
            }
            if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
              this.serverRejectsServiceTier = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected serviceTier; retrying without fast service tier",
                { error: err instanceof Error ? err.message : String(err) },
              );
              delete params.serviceTier;
              continue;
            }
            throw err;
          }
        }
        if (this.client !== client) throw new Error("Codex session released");
        if (!this.explicitModel && res.model) {
          this.selectedModel = res.model;
          this.hasServerModels = true;
          const effort =
            this.ctx.settings.effort ||
            this.ctx.effort ||
            res.reasoningEffort ||
            this.effortByModel[res.model];
          if (effort) this.effortByModel[res.model] = this.selectedEffort = effort;
          if (!this.models.some((m) => m.id === res.model))
            this.models.push({ id: res.model, label: res.model, brand: "openai" });
          emit.state({
            model: { options: this.models, selected: this.selectedModel },
            effort: this.buildEffortState(),
          });
        }
        this.captureNativeServiceTier(
          res.serviceTier !== undefined ? res.serviceTier : params.serviceTier,
          emit,
          { syncSelection: true },
        );
        this.threadId = res.thread?.id ?? resumeId;
        this.historyMode = res.thread?.historyMode;
        // The shared chat replays BaoCode's SessionStore itself. Direct
        // catalog sessions need the persisted Codex history, exactly once.
        if (!this.ctx.sessionId && !this.loadedHistory) {
          this.historyCursor = res.turnsBackwardsCursor ?? undefined;
          if (res.thread?.turns?.length) this.prependHistory(res.thread.turns, this.historyCursor);
          else if (this.historyMode === "paginated" || this.historyCursor) await this.loadEarlier();
          if (client !== this.client) throw Error("Codex session released");
        }
        this.appliedContextWindow = targetContextWindow ?? null;
        this.threadHasRollout = true;
        void this.terminals?.refresh();
        void this.mcpStatus?.refresh();
        this.briefInjectedThreads.add(this.threadId);
        emit.state({ sessionId: this.threadId });
        return this.threadId;
      } catch (err) {
        if (this.disposed || client.isClosed || this.client !== client) throw err;
        // A temporary RPC failure must not silently fork the user's conversation.
        if (
          !(err instanceof CodexRpcError && err.code === -32004) &&
          !/thread .*not found|no rollout found|unknown thread/i.test(String(err))
        )
          throw err;
        this.resetThread();
        emit.notice(
          "codex:resume",
          "warning",
          "Codex could not find the saved thread. Starting a new conversation.",
        );
        this.ctx.host.log("warn", "Codex thread/resume failed; starting a new thread", {
          threadId: resumeId,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }

    const params: Record<string, unknown> = {
      model: this.requestModel(),
      approvalPolicy,
      sandbox,
    };
    if (this.ctx.cwd) params.cwd = this.ctx.cwd;
    if (targetContextWindow !== undefined) {
      params.config = { model_context_window: targetContextWindow };
    }
    if (targetServiceTier !== undefined) {
      params.serviceTier = targetServiceTier;
    }

    if (this.ctx.persist === false) params.ephemeral = true;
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

    let started: ThreadResult = {};
    for (let attempt = 0; attempt < 4; attempt++) {
      try {
        started = (await client.request<ThreadResult>("thread/start", params)) ?? {};
        break;
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        if (this.disposed || client.isClosed) throw err;
        if (
          params.serviceTier !== undefined &&
          this.isUnsupportedServiceTierError(err, usedNativeBrief || params.config !== undefined)
        ) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected serviceTier; retrying without fast service tier",
            { error: message },
          );
          delete params.serviceTier;
          continue;
        }
        if (usedNativeBrief && UNSUPPORTED_INSTRUCTIONS_PATTERN.test(message)) {
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected instructions field; falling back to first-turn reminder",
            { error: message },
          );
          delete params.baseInstructions;
          delete params.developerInstructions;
          usedNativeBrief = false;
          needsFallbackReminder = true;
          continue;
        }
        if (params.config && this.isUnsupportedConfigError(err)) {
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected config override; retrying without model_context_window",
            { error: message },
          );
          delete params.config;
          continue;
        }
        if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected serviceTier; retrying without fast service tier",
            { error: message },
          );
          delete params.serviceTier;
          continue;
        }
        throw err;
      }
    }

    const id = started.thread?.id;
    if (!id) {
      throw new Error("Codex thread/start did not return a thread id");
    }
    if (this.client !== client) throw new Error("Codex session released");
    this.captureNativeModel(started.model, emit);
    this.captureNativeServiceTier(
      started.serviceTier !== undefined ? started.serviceTier : params.serviceTier,
      emit,
    );
    this.threadId = id;
    this.historyMode = started.thread?.historyMode;
    this.loadedHistory = true;
    this.appliedContextWindow = targetContextWindow ?? null;
    this.threadHasRollout = false;
    this.resumeId = this.ctx.persist === false ? undefined : id;
    void this.mcpStatus?.refresh();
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

  private handleProcessExit(client: CodexClient, code: number | null, stderrTail: string): void {
    if (client !== this.pendingClient && client !== this.client) return;
    if (this.pendingClient === client) {
      this.pendingClient = null;
    }
    if (this.client === client) {
      this.dropTerminals();
      this.mcpStatus?.dispose();
      this.mcpStatus = undefined;
      this.interactions?.clear();
      this.interactions = undefined;
      this.threadId = null;
      this.appliedContextWindow = null;
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.client = null;
      this.lastTotalUsage = null;
      void this.closeMcpConfig();
    }

    this.ctx.host.log?.("warn", "Codex app-server exited", {
      code,
      ...(stderrTail ? { stderr: redactDiagnostics(stderrTail).slice(-2000) } : {}),
    });
    this.currentEmit.health({
      status: "failed",
      message: `Codex app-server exited (code ${code ?? "null"})`,
    });
    if (this.activeTurnId) {
      this.currentEmit.notice(
        `${this.activeTurnId}:exit`,
        "error",
        `Codex app-server exited unexpectedly (code ${code ?? "null"})`,
      );
      this.endTurn(this.activeTurnId, true);
    }
  }

  private handleNotification(method: string, params: Record<string, unknown>): void {
    if (method === "serverRequest/resolved") {
      const id = params.requestId;
      if (typeof id === "number" || typeof id === "string") this.interactions?.resolved(id);
      return;
    }
    if (method === "account/rateLimits/updated") {
      this.updateLimits(params.rateLimits);
      return;
    }
    if (this.mcpStatus?.notification(method, params)) return;
    const itemRec = asCodexRecord(params.item);
    const eventThreadId =
      nonEmptyCodexString(params.threadId) ??
      nonEmptyCodexString(params.thread_id) ??
      nonEmptyCodexString(asCodexRecord(params.thread)?.id) ??
      nonEmptyCodexString(itemRec?.threadId) ??
      nonEmptyCodexString(itemRec?.thread_id);
    const external = Boolean(eventThreadId && eventThreadId !== this.threadId);
    const serverId =
      nonEmptyCodexString(params.turnId) ??
      nonEmptyCodexString(params.turn_id) ??
      nonEmptyCodexString(asCodexRecord(params.turn)?.id);
    if (
      !external &&
      serverId &&
      (this.finishedIds.has(serverId) || (this.serverTurnId && this.serverTurnId !== serverId))
    )
      return;
    if (!this.activeTurnId && method !== "thread/name/updated") return;
    if (this.activity.notification(method, params) || external) return;
    switch (method) {
      case "turn/started": {
        const turn = params.turn as { id?: string } | undefined;
        if (turn?.id && this.activeTurnId) this.acceptTurnId(this.activeTurnId, turn.id);
        return;
      }
      case "turn/completed": {
        const turn = params.turn as
          | { id?: string; status?: string; error?: { message?: string } | null }
          | undefined;
        if (turn?.id && this.serverTurnId && turn.id !== this.serverTurnId) return;
        if (turn?.id && this.activeTurnId) this.acceptTurnId(this.activeTurnId, turn.id);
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
      case "thread/compacted":
        this.recordCompaction();
        return;
      case "model/rerouted": {
        const model = nonEmptyCodexString(params.toModel);
        if (model) {
          this.currentEmit.notice("codex:reroute", "info", "Codex switched this turn to " + model);
          this.currentEmit.state({ fallbackModel: model });
        }
        return;
      }
      case "item/fileChange/patchUpdated":
        this.trackChanges(String(params.itemId), params.changes);
        return;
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
        // Keep long-running tools from retaining or repeatedly serializing
        // an unlimited transcript. The final server result is still authoritative.
        const nextOutput = ((this.commandOutput.get(id) ?? "") + delta).slice(-128 * 1024);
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
          path: "",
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
            typeof tokenUsage?.modelContextWindow === "number" && tokenUsage.modelContextWindow > 0
              ? tokenUsage.modelContextWindow
              : this.contextWindow;
          this.contextUsed = used;
          if (this.contextWindow !== window) this.currentEmit.state({ contextWindow: window });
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
        if (params.willRetry === true) {
          this.currentEmit.notice("codex:retry", "retry", "Codex is retrying the request.");
          return;
        }
        const errorObj = params.error as { message?: string } | undefined;
        if (errorObj?.message) {
          this.currentEmit.notice(`error:${Date.now()}`, "error", errorObj.message);
        }
      }
    }
  }

  private recordCompaction(): void {
    if (this.compactReported) return;
    this.compactReported = true;
    this.currentEmit.compactionRecorded({
      trigger: this.manualCompact ? "manual" : "auto",
      beforeUsed: this.contextUsed,
    });
    this.currentEmit.notice("compact:" + this.activeTurnId, "compaction", "Context compacted.");
    this.currentEmit.activity(null);
  }

  private trackChanges(id: string, changes: unknown): void {
    this.interactions?.trackChanges(id, changes);
    if (!Array.isArray(changes)) return;
    for (const change of changes) {
      const path = nonEmptyCodexString(change?.path);
      if (!path || this.edits.has(path)) continue;
      const before = this.ctx.beforeEdit(path).catch(() => {});
      this.edits.set(path, before);
    }
  }

  private handleItemStarted(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    switch (item.type) {
      case "contextCompaction":
        this.currentEmit.activity("compacting");
        return;
      case "fileChange":
        this.trackChanges(id, item.changes);
        return;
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
        this.terminals?.observe(item);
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
        this.currentEmit.plan(id, { path: "", text, status: "drafting" });
      }
    }
  }

  private handleItemUpdated(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    if (item.type === "commandExecution") {
      const update = { ...this.commands.get(id), ...item };
      this.commands.set(id, update);
      this.terminals?.observe(update);
      this.emitCommandItem(id, update);
    }
    if (item.type === "fileChange") this.trackChanges(id, item.changes);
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
        const moderationDisplay = asCodexRecord(asCodexRecord(item.moderation)?.display);
        const mode = nonEmptyCodexString(moderationDisplay?.mode);
        if (mode === "hide" || mode === "block") {
          this.currentEmit.itemRemoved(id);
          return;
        }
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
            typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : (accumulated ?? ""),
        };
        this.terminals?.observe(merged);
        this.emitCommandItem(id, merged);
        this.commandStartedAt.delete(id);
        this.commands.delete(id);
        this.commandOutput.delete(id);
        return;
      }
      case "contextCompaction":
        this.recordCompaction();
        return;
      case "fileChange": {
        if (item.status === "failed" || item.status === "declined") {
          this.currentEmit.notice(id, "warning", "File changes " + item.status + ".");
          return;
        }
        const changes = Array.isArray(item.changes)
          ? (item.changes as CodexFileUpdateChange[])
          : [];
        for (let index = 0; index < changes.length; index++) {
          const change = changes[index];
          if (!change?.path) continue;
          const path = change.path;
          const before = this.edits.get(path) ?? Promise.resolve();
          this.edits.delete(path);
          const hook = before.then(() => this.ctx.afterEdit(path)).catch(() => {});
          this.editHooks.add(hook);
          void hook.finally(() => this.editHooks.delete(hook));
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
        const text = typeof item.text === "string" ? item.text : (this.planText.get(id) ?? "");
        this.planText.delete(id);
        this.pendingPlan = text.trim() ? { id, text } : undefined;
        // Wait for turn/completed. A finished item may still be followed
        // by an interrupted turn, which must not offer a runnable plan.
        if (!this.pendingPlan) this.currentEmit.itemRemoved(id);
      }
    }
  }

  private emitCommandItem(id: string, item: Record<string, unknown>): void {
    const actions = Array.isArray(item.commandActions)
      ? (item.commandActions as CodexCommandAction[])
      : [];
    const output = typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : "";
    const statusRaw = typeof item.status === "string" ? item.status : undefined;
    const done = statusRaw === "completed" || statusRaw === "failed" || statusRaw === "declined";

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

  private emitMcpToolCallItem(id: string, item: Record<string, unknown>, completed: boolean): void {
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
    const hasError = (item.error !== undefined && item.error !== null) || resultIsError;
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
      errorMessage ?? resultOutput ?? (status === "running" ? progressMessage : undefined);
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

  private emitFileChange(id: string, filePath: string, diff: string, kind?: string): void {
    const { lines, added, removed } = fileDiff(diff, kind);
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
    if (this.serverTurnId) {
      this.finishedIds.add(this.serverTurnId);
      if (this.finishedIds.size > 128)
        this.finishedIds.delete(this.finishedIds.values().next().value!);
    }
    this.serverTurnId = null;
    this.edits.clear();
    this.activity.endTurn(interrupted);
    if (this.threadId) void this.terminals?.refresh();
    if (this.manualCompact && !this.compactReported) this.currentEmit.activity(null);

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
    if (interrupted) {
      // An interrupted draft must never be promoted to a runnable plan.
      for (const id of this.planText.keys()) this.currentEmit.itemRemoved(id);
      this.planText.clear();
      if (this.pendingPlan) {
        const { id, text } = this.pendingPlan;
        this.currentEmit.plan(id, { path: "", text, status: "sentBack" });
        this.pendingPlan = undefined;
      }
    } else {
      for (const id of [...this.planText.keys()]) {
        this.handleItemCompleted({ type: "plan", id });
      }
      if (this.pendingPlan) {
        const { id, text } = this.pendingPlan;
        this.currentEmit.plan(id, { path: "", text, status: "awaiting" });
        // Older shared-chat adapters render only assistant text.
        if (this.ctx.switches?.planCards !== true) {
          this.currentEmit.assistantDone(id + ":body", text, { at: Date.now() });
        }
      }
    }
    this.interactions?.clear();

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
  ...codexStatusHooks,
  accounts: codexAccountsHandler,
  getModels,
  auxiliaryPrompt,
  restoreSwarm,
  readSwarmTranscript,
  catalog: {
    async delete(id: string, ctx: KernelHostContext): Promise<void> {
      const client = await openCodex(ctx);
      try {
        await client.request("thread/archive", { threadId: id });
      } finally {
        await client.close();
      }
    },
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
