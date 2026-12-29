import {
  defineKernel,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  isAccountAvailable,
  splitPath,
  type McpActionParams,
  type CommandStatus,
  type FileChangeKind,
  type FileOriginal,
  type ForeignBrief,
  type ImageAttachment,
  type InteractionAnswer,
  type KernelCommand,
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
  codexEnvironment,
  resolveCodexBinary,
  resolveExtraArgs,
  initializeCodex,
  openCodex,
  redactDiagnostics,
} from "./connection.ts";
import { fileDiff } from "./items.ts";
import { renderHistoryTurn, type ThreadResult, type HistoryTurn, type Row } from "./history.ts";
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
  getModelRetryDelaysMs,
  getModels,
  listModels,
  readLastModels,
  saveLastModels,
} from "./models.ts";
import {
  classifyCodexFailoverError,
  codexAccountStoreFor,
  formatCodexAccountDisplay,
  resolveCodexHomeForAccount,
  type CodexAccountChangeEvent,
  type CodexAccountStore,
  type CodexFailoverClassification,
} from "./accounts.ts";
import { codexAccountsHandler } from "./accounts.ts";
import { codexStatusHooks, rateLimitWindows } from "./status.ts";
import { CodexClient, CodexRpcError } from "./client.ts";
import { prepareCodexMcpConfig, type CodexMcpConfig } from "./mcp.ts";
import {
  GOAL_CHECK_SYSTEM,
  GOAL_CHECK_TIMEOUT_MS,
  MAX_GOAL_CHECKS,
  buildGoalCheckPrompt,
  buildGoalContinuationPrompt,
  buildGoalInitialPrompt,
  buildGoalInstruction,
  extractActiveGoalFromChain,
  extractTranscriptFromChain,
  formatGoalTranscript,
  parseGoalCommand,
  parseGoalVerdict,
  toGoalStatusStoreEntry,
  trimTranscriptEntries,
  type ActiveGoalState,
  type GoalStatusRecord,
  type GoalVerdict,
} from "./goal.ts";
import {
  buildSessionCommands,
  commandsSignature,
  dedupeCodexSkills,
  expandBriefCommand,
  expandBriefSkill,
  expandCodexSkillInline,
  findDollarSkillMentions,
  formatSkillsListNotice,
  normalizeSkillPathKey,
  parseSkillsListDetails,
  resolveSkillExtraRoots,
  resolveSlashSkillInvocation,
  scanLocalCodexSkills,
  type CodexSkillEntry,
  type ResolvedSkillCatalog,
} from "./skills.ts";

const DEFAULT_CONTEXT_WINDOW = 272_000;
const MAX_CATALOG_PAGES = 5;
const SLASH_COMMAND_PATTERN = /^\/[^\s/]+(?:\s|$)/;
const UNSUPPORTED_INSTRUCTIONS_PATTERN =
  /unknown field|unrecognized field|invalid param|baseInstructions|developerInstructions/i;
const UNSUPPORTED_CONFIG_PATTERN =
  /unknown field|unrecognized field|invalid param|\bconfig\b|model_context_window/i;
const SERVICE_TIER_FIELD_PATTERN = /serviceTier|service_tier/i;
const UNSUPPORTED_SERVICE_TIER_PATTERN =
  /unknown field|unrecognized field|invalid param|serviceTier|service_tier/i;
const UNSUPPORTED_SKILL_INPUT_PATTERN =
  /unknown variant|unknown field|invalid.*skill|unsupported.*skill|UserInput/i;
const UNSUPPORTED_ISOLATION_PATTERN =
  /unknown field|unrecognized field|invalid param|isolatedDynamicTools|dynamicTools|environments/i;
const APPROVAL_POLICY_FIELD_PATTERN =
  /approvalPolicy|approval_policy|granular|sandbox_approval|skill_approval|request_permissions|mcp_elicitations|AskForApproval/i;
const UNSUPPORTED_APPROVAL_POLICY_PATTERN =
  /unknown variant|unknown field|unrecognized field|invalid type|expected a string|invalid param|approvalPolicy|approval_policy|granular|AskForApproval/i;
const UNSUPPORTED_REMOTE_APPROVAL_MODE_PATTERN =
  /default_tools_approval_mode|unknown configuration field[^\n]*mcp_servers|unknown field[^\n]*mcp_servers/i;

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
interface GranularApprovalPolicy {
  granular: {
    sandbox_approval: boolean;
    rules: boolean;
    skill_approval: boolean;
    request_permissions: boolean;
    mcp_elicitations: boolean;
  };
}
type CodexApprovalPolicy = ApprovalPolicy | GranularApprovalPolicy;

const GRANULAR_MCP_ONLY_APPROVAL: GranularApprovalPolicy = {
  granular: {
    sandbox_approval: false,
    rules: false,
    skill_approval: false,
    request_permissions: false,
    mcp_elicitations: true,
  },
};

function isGranularApprovalPolicy(value: unknown): value is GranularApprovalPolicy {
  return typeof value === "object" && value !== null && "granular" in value;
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
  { id: "default", label: "Ask on request" },
  { id: "acceptEdits", label: "Allow workspace edits" },
  { id: "dontAsk", label: "Reject requests for extra access" },
  { id: "bypassPermissions", label: "Full access without prompts", caution: true },
];

interface QueuedTurn {
  turn: KernelTurn;
  emit: SessionEmitter;
  resolve: () => void;
  reject: (err: unknown) => void;
}

const COMMANDS: KernelCommand[] = [
  {
    name: "goal",
    description: "Set a goal the agent keeps working toward until it is met",
    argumentHint: "<condition | clear>",
  },
  {
    name: "skill",
    description: "List or invoke an available skill",
    argumentHint: "[name] [args]",
  },
  { name: "review", description: "Review uncommitted changes" },
  { name: "compact", description: "Summarize the conversation" },
  { name: "init", description: "Write an AGENTS.md for this project" },
  { name: "diff", description: "Ask Codex to summarize the current Git diff" },
  { name: "new", description: "Start a new chat" },
];
const BUILTIN_COMMAND_NAMES = new Set(COMMANDS.map((c) => c.name.toLowerCase()));

function toSandboxPolicy(
  mode: SandboxMode,
  writableRoots: readonly string[] = [],
): Record<string, unknown> {
  if (mode === "read-only") {
    return { type: "readOnly", networkAccess: false };
  }
  if (mode === "danger-full-access") {
    return { type: "dangerFullAccess" };
  }
  return {
    type: "workspaceWrite",
    writableRoots: [...writableRoots],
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
    let supportsSortKey = true;
    for (let page = 0; page < MAX_CATALOG_PAGES; page++) {
      const params: Record<string, unknown> = { archived: false, limit: 100 };
      if (supportsSortKey) params.sortKey = "updated_at";
      if (cwd) params.cwd = cwd;
      if (cursor) params.cursor = cursor;
      let response: {
        data?: CodexThreadEntry[];
        nextCursor?: string | null;
      };
      try {
        response =
          (await client.request<{
            data?: CodexThreadEntry[];
            nextCursor?: string | null;
          }>("thread/list", params)) ?? {};
      } catch (err) {
        if (supportsSortKey && err instanceof CodexRpcError && err.code === -32602) {
          supportsSortKey = false;
          delete params.sortKey;
          response =
            (await client.request<{
              data?: CodexThreadEntry[];
              nextCursor?: string | null;
            }>("thread/list", params)) ?? {};
        } else {
          throw err;
        }
      }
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
  private readonly extraTurnItems = new Map<string, string>();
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
  private needsDefaultModeSync = false;
  private manualCompact = false;
  private hasServerModels = false;
  private modelRetryTimer: ReturnType<typeof setTimeout> | null = null;
  private readOnlyTurn = false;
  private diffTurn = false;
  private compactReported = false;
  private readonly edits = new Map<string, Promise<void>>();
  private readonly editHooks = new Set<Promise<void>>();
  private disposed = false;
  private currentAccountId: string | undefined;
  private clientAccountId: string | undefined;
  private pendingAccountSwitch: string | null = null;
  private pendingSwitchHandoff = false;
  private accountSwitchPromise: Promise<void> | null = null;
  private unsubAccounts: (() => void) | null = null;
  private turnHadText = false;
  private turnHadToolExecution = false;
  private turnCompletedSummaries: string[] = [];
  private activeTurnFailure: {
    message: string;
    classification: CodexFailoverClassification;
  } | null = null;
  private clientProxyKey: string | null = null;
  private pendingProxyRelease = false;
  private unsubConfig: (() => void) | null = null;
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
  private serverRejectsGranularApproval = false;
  private serverRejectsRemoteApprovalMode = false;
  private appliedContextWindow: number | null = null;
  private threadHasRollout = false;
  private contextWindow = DEFAULT_CONTEXT_WINDOW;

  private activeTurnId: string | null = null;
  private serverTurnId: string | null = null;
  private turnStartedAt: number | null = null;
  private pendingInterrupt: Promise<void> | null = null;
  private subTurnResolver: ((interrupted: boolean) => void) | null = null;
  private lastTotalUsage: CodexTokenBreakdown | null = null;
  private turnBaselineTotal: CodexTokenBreakdown | null = null;
  private turnLatestTotal: CodexTokenBreakdown | null = null;
  private turnLastAccum: CodexTokenBreakdown | null = null;
  private turnPrevTotalKey: string | null = null;
  private readonly sentTurns = new Set<string>();
  private readonly cancelledTurns = new Set<string>();
  private readonly pendingCancelResolvers = new Map<string, () => void>();

  private localSkills: CodexSkillEntry[] = [];
  private serverSkills: CodexSkillEntry[] | null = null;
  private disabledSkillNames = new Set<string>();
  private disabledSkillPaths = new Set<string>();
  private lastCommandsSig = "";
  private skillsRefreshPromise: Promise<void> | null = null;
  private serverRejectsSkillInput = false;

  private activeGoal: ActiveGoalState | null = null;
  private goalRestored = false;
  private goalRestorePromise: Promise<void> | null = null;
  private goalCheckAbort: AbortController | null = null;
  private goalTranscript: string[] = [];
  private goalCheckTokens = 0;
  private readonly auxThreads = new Map<
    string,
    {
      onNotification: (method: string, params: Record<string, unknown>) => void;
      onAbort: (error: Error) => void;
    }
  >();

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
    this.currentAccountId = ctx.accountId;
    this.disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
    const accountCodexHome = resolveCodexHomeForAccount(ctx.host, this.currentAccountId);
    const cachedCatalog = readLastModels(ctx.host, {
      accountId: this.currentAccountId,
      codexHome: accountCodexHome,
    });
    if (cachedCatalog) {
      this.models = cachedCatalog.models;
      this.effortOptionsByModel = cachedCatalog.effortsByModel;
      this.fastOptionsByModel = cachedCatalog.fastByModel;
      this.fastWireTierByModel = cachedCatalog.fastWireTierByModel;
      this.hasServerFastMetadata = Object.keys(cachedCatalog.fastByModel).length > 0;
    }
    const model = ctx.settings.model || ctx.model;
    this.explicitModel = !!model;
    this.selectedModel = model || cachedCatalog?.defaultModel || this.models[0]!.id;
    this.selectedMode =
      ctx.settings.mode === "ask"
        ? "ask"
        : ctx.settings.mode === "plan" || ctx.permissionMode === "plan"
          ? "plan"
          : "agent";
    const permission = ctx.settings.permission || ctx.permissionMode;
    this.selectedPermission = PERMISSIONS.find((opt) => opt.id === permission)?.id ?? "default";
    const rawEffort = ctx.settings.effort || ctx.effort;
    this.selectedEffort = rawEffort || "medium";
    if (rawEffort) this.effortByModel[this.selectedModel] = this.selectedEffort;
    if (cachedCatalog) {
      for (const { id } of cachedCatalog.models) {
        const choices = cachedCatalog.effortsByModel[id];
        if (choices && !choices.length) {
          delete this.effortByModel[id];
          continue;
        }
        const existing = this.effortByModel[id];
        if (!existing || (choices && !choices.some((item) => item.id === existing))) {
          const fallback = cachedCatalog.defaults[id] || choices?.[0]?.id;
          if (fallback) this.effortByModel[id] = fallback;
        }
      }
      this.selectedEffort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
    }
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
    if (cachedCatalog && !this.modelSupportsFast(this.selectedModel)) {
      this.selectedFast = "standard";
      if (this.fastByModel[this.selectedModel] === "fast") {
        this.fastByModel[this.selectedModel] = "standard";
      }
    }
    this.contextWindow = this.resolveContextWindow() ?? DEFAULT_CONTEXT_WINDOW;
    this.resumeId = ctx.resume?.id;
    this.localSkills = scanLocalCodexSkills({
      cwd: ctx.cwd,
      host: ctx.host,
      accountCodexHome,
    });
    this.emitInitialState(ctx.emit);
    if (typeof ctx.host.onConfigUpdated === "function") {
      this.unsubConfig = ctx.host.onConfigUpdated((update) => {
        if (this.disposed) return;
        const nextProxyKey = JSON.stringify(update.proxyEnv ?? {});
        if (this.clientProxyKey === null || nextProxyKey === this.clientProxyKey) {
          return;
        }
        if (!this.client && !this.connectPromise && !this.pendingClient) {
          this.clientProxyKey = null;
          return;
        }
        if (this.running || this.activeTurnId || this.queue.length > 0) {
          this.pendingProxyRelease = true;
          return;
        }
        this.pendingProxyRelease = false;
        void this.release()
          .then(() => {
            if (!this.disposed) this.currentEmit.health({ status: "idle" });
          })
          .catch(() => {});
      });
    }
    if (ctx.host.pluginDataDir) {
      this.unsubAccounts = codexAccountStoreFor(ctx.host).onAccountChanged((event) => {
        this.handleAccountChanged(event);
      });
    }
    if (ctx.resume?.id || ctx.sessionId) {
      void this.restoreGoalIfNeeded();
    }
  }

  private getSkillCatalog(): ResolvedSkillCatalog {
    const brief = this.resolveBrief();
    const allowBrief = Boolean(brief && brief.ownPrompt !== true);
    const briefCommands = allowBrief && Array.isArray(brief?.commands) ? brief.commands : [];
    const briefSkills =
      allowBrief && !Array.isArray(brief?.commands) && Array.isArray(brief?.skills)
        ? brief.skills
        : [];
    const enabledLocal = this.localSkills.filter(
      (s) =>
        !this.disabledSkillNames.has(s.name.toLowerCase()) &&
        !this.disabledSkillPaths.has(normalizeSkillPathKey(s.path)),
    );
    const codexSkills = this.serverSkills
      ? dedupeCodexSkills([...this.serverSkills, ...enabledLocal])
      : enabledLocal;
    return {
      codexSkills,
      briefCommands,
      briefSkills,
    };
  }

  private buildCommands(): KernelCommand[] {
    return buildSessionCommands(COMMANDS, this.getSkillCatalog(), this.resolveBrief());
  }

  private emitCommandsIfChanged(emit: SessionEmitter): void {
    const commands = this.buildCommands();
    const sig = commandsSignature(commands);
    if (sig === this.lastCommandsSig) return;
    this.lastCommandsSig = sig;
    emit.state({ commands });
  }

  private emitInitialState(emit: SessionEmitter): void {
    const commands = this.buildCommands();
    this.lastCommandsSig = commandsSignature(commands);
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
      commands,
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
    const generation = this.generation;
    try {
      await this.ensureConnected(emit);
      if (this.resumeId && !this.threadId && !this.disposed && this.generation === generation) {
        await this.ensureThread(emit);
      }
    } catch (err) {
      if (this.disposed || this.generation !== generation) return;
      const message = err instanceof Error ? err.message : String(err);
      emit.health({ status: "failed", message });
    }
  }

  private requestModel(): string | undefined {
    // Fallback picker entries are suggestions. Let the CLI choose its default
    // if it could not give us a catalog and the user has not selected one.
    return this.explicitModel || this.hasServerModels ? this.selectedModel : undefined;
  }

  private policy(forceReadOnly = false): {
    sandbox: SandboxMode;
    approvalPolicy: CodexApprovalPolicy;
  } {
    const sandbox: SandboxMode =
      forceReadOnly || this.selectedMode !== "agent" || this.disablesBuiltinTools
        ? "read-only"
        : this.selectedPermission === "bypassPermissions"
          ? "danger-full-access"
          : "workspace-write";
    if (this.selectedPermission === "dontAsk") {
      return { sandbox, approvalPolicy: "never" };
    }
    const needsGranularMcp =
      !forceReadOnly &&
      (this.disablesBuiltinTools ||
        (this.selectedMode === "agent" && this.selectedPermission === "bypassPermissions"));
    if (needsGranularMcp) {
      return {
        sandbox,
        approvalPolicy: this.serverRejectsGranularApproval ? "never" : GRANULAR_MCP_ONLY_APPROVAL,
      };
    }
    const approvalPolicy: CodexApprovalPolicy =
      sandbox === "read-only" || this.selectedPermission === "bypassPermissions"
        ? "never"
        : "on-request";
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
      if (this.pendingAccountSwitch && !this.disposed && this.queue.length === 0) {
        const targetId = this.pendingAccountSwitch;
        this.pendingAccountSwitch = null;
        this.pendingProxyRelease = false;
        void this.switchAccount(targetId, {
          emitSwitchEvent: this.hasConversationHistory(),
          emitIdleHealth: true,
        }).catch(() => {});
      } else if (this.pendingProxyRelease && !this.disposed && this.queue.length === 0) {
        this.pendingProxyRelease = false;
        void this.release()
          .then(() => {
            if (!this.disposed) this.currentEmit.health({ status: "idle" });
          })
          .catch(() => {});
      }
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
    const trimmed = entry.turn.text.trimStart();
    const isGoalCommand = parseGoalCommand(trimmed) !== null;
    if (
      !this.threadId ||
      !this.client ||
      !this.serverTurnId ||
      this.manualCompact ||
      SLASH_COMMAND_PATTERN.test(trimmed)
    ) {
      this.moveQueued(turnId, 0);
      if (isGoalCommand) {
        void this.cancel();
      }
      return;
    }
    this.queue.splice(index, 1);
    const generation = this.generation;
    try {
      const built = this.buildTurnInput(entry.turn);
      const steeredTurnId = this.serverTurnId;
      await this.client.request("turn/steer", {
        threadId: this.threadId,
        expectedTurnId: steeredTurnId,
        clientUserMessageId: turnId,
        input: built.input,
      });
      if (steeredTurnId) this.extraTurnItems.set(turnId, steeredTurnId);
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

  private totalSessionTokens(): number {
    const threadTokens = this.lastTotalUsage
      ? this.lastTotalUsage.input + this.lastTotalUsage.output
      : 0;
    return threadTokens + this.goalCheckTokens;
  }

  private appendGoalTranscript(role: string, text: string): void {
    const trimmed = text.trim();
    if (!trimmed) return;
    this.goalTranscript.push(`${role}:\n${trimmed.slice(0, 4000)}`);
    if (this.goalTranscript.length > 200) {
      this.goalTranscript = trimTranscriptEntries(this.goalTranscript);
    }
  }

  private recordGoalStatus(record: GoalStatusRecord): void {
    try {
      this.ctx.host.storeNote?.(this.ctx.instanceId, toGoalStatusStoreEntry(record), "append");
    } catch (err) {
      this.ctx.host.log?.("warn", "Failed to persist Codex goal_status record", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private restoreGoalIfNeeded(): Promise<void> {
    if (this.goalRestored) return Promise.resolve();
    if (this.goalRestorePromise) return this.goalRestorePromise;
    const reader = this.ctx.host.readStoreChain;
    if (typeof reader !== "function") {
      this.goalRestored = true;
      return Promise.resolve();
    }
    const promise = (async () => {
      try {
        const snapshot = await reader.call(this.ctx.host, this.ctx.instanceId);
        const chain = Array.isArray(snapshot?.chain) ? snapshot.chain : [];
        if (chain.length > 0) {
          if (!this.activeGoal) {
            this.activeGoal = extractActiveGoalFromChain(chain, this.totalSessionTokens());
          }
          if (this.goalTranscript.length === 0) {
            this.goalTranscript = extractTranscriptFromChain(chain);
          }
        }
      } catch {
        // Ignore store-chain errors when unavailable (e.g. unit tests or ephemeral sessions).
      } finally {
        this.goalRestored = true;
      }
    })().finally(() => {
      if (this.goalRestorePromise === promise) this.goalRestorePromise = null;
    });
    this.goalRestorePromise = promise;
    return promise;
  }

  private isFullHandoffNote(note: string): boolean {
    return (
      note.includes("<system-reminder>") &&
      note.includes("This conversation began with another model before you joined it.")
    );
  }

  private isAnyHandoffNote(note: string): boolean {
    return (
      note.includes("<system-reminder>") &&
      (note.includes("This conversation began with another model before you joined it.") ||
        note.includes("This conversation went on with another model since you last took part in it.") ||
        note.includes("The conversation so far (prior turns moved from another Codex account):"))
    );
  }

  private buildTurnInput(
    turn: KernelTurn,
    opts?: {
      reminder?: string | null;
      overrideText?: string;
      includeAttachments?: boolean;
      allowSkillResolve?: boolean;
      replaceHandoffNotes?: boolean;
    },
  ): { input: Array<Record<string, unknown>>; fallbackInput?: Array<Record<string, unknown>> } {
    const rawText = opts?.overrideText ?? turn.text;
    const command = rawText.trim();
    const isRemote =
      Boolean(this.ctx.host.hostInfo?.isRemote) ||
      this.disablesBuiltinTools ||
      Boolean(this.ctx.mcpServers?.some((s) => s.name === "remote"));
    const includeAttachments = opts?.includeAttachments !== false;
    const allowSkillResolve = opts?.allowSkillResolve !== false;
    const rawNotes = includeAttachments ? (turn.notes ?? []) : [];
    const notes = opts?.replaceHandoffNotes
      ? rawNotes.filter((note) => !this.isAnyHandoffNote(note))
      : rawNotes;
    const imageItems = includeAttachments
      ? (turn.images ?? []).map((image) => ({
          type: "image",
          url: `data:${image.mediaType || "image/png"};base64,${image.data}`,
        }))
      : [];

    const makeTextItems = (primary: string, extraTexts: string[] = []): Array<Record<string, unknown>> => {
      const texts = [primary, ...extraTexts];
      if (opts?.reminder) {
        if (SLASH_COMMAND_PATTERN.test(command)) texts.push(opts.reminder);
        else texts.unshift(opts.reminder);
      }
      return [
        ...[...texts, ...notes].map((text) => ({
          type: "text",
          text,
          text_elements: [],
        })),
        ...imageItems,
      ];
    };

    if (command === "/init") {
      return {
        input: makeTextItems(
          "Inspect this project and create or update AGENTS.md with concise repository-specific instructions.",
        ),
      };
    }
    if (command === "/diff") {
      return {
        input: makeTextItems(
          "Inspect and summarize the staged and unstaged Git diff in this workspace. Do not modify any files.",
        ),
      };
    }

    if (allowSkillResolve) {
      const catalog = this.getSkillCatalog();
      const slash = resolveSlashSkillInvocation(rawText, catalog, BUILTIN_COMMAND_NAMES);
      if (slash?.kind === "invoke") {
        if (slash.target.kind === "codex") {
          const { skill } = slash.target;
          const promptText = slash.args
            ? `Use $${skill.name}\n\n${slash.args}`
            : (skill.defaultPrompt ?? `Use $${skill.name}.`);
          const fallbackText = expandCodexSkillInline(skill, slash.args, !isRemote);
          const fallbackInput = makeTextItems(fallbackText);
          if (this.serverRejectsSkillInput) {
            return { input: fallbackInput };
          }
          return {
            input: [
              ...makeTextItems(promptText),
              { type: "skill", name: skill.name, path: skill.path },
            ],
            fallbackInput,
          };
        }
        if (slash.target.kind === "briefCommand") {
          const expanded = expandBriefCommand(
            slash.target.command,
            slash.args,
            this.ctx.sessionId ?? this.threadId ?? "",
            !isRemote,
          );
          return { input: makeTextItems(expanded) };
        }
        const expanded = expandBriefSkill(slash.target.skill, slash.args);
        return { input: makeTextItems(expanded) };
      }

      const mentions = findDollarSkillMentions(rawText, catalog.codexSkills);
      if (mentions.length > 0) {
        const inlineExtras = mentions.map((s) => expandCodexSkillInline(s, "", !isRemote));
        const fallbackInput = makeTextItems(rawText, inlineExtras);
        if (this.serverRejectsSkillInput) {
          return { input: fallbackInput };
        }
        return {
          input: [
            ...makeTextItems(rawText),
            ...mentions.map((s) => ({ type: "skill", name: s.name, path: s.path })),
          ],
          fallbackInput,
        };
      }
    }

    return { input: makeTextItems(rawText) };
  }

  private async startCodexSubTurn(
    client: CodexClient,
    params: Record<string, unknown>,
    fallbackInput?: Array<Record<string, unknown>>,
  ): Promise<{ turn?: { id?: string } }> {
    let usedFallbackInput = false;
    for (let attempt = 0; attempt < 5; attempt++) {
      try {
        return (await client.request<{ turn?: { id?: string } }>("turn/start", params)) ?? {};
      } catch (err) {
        if (this.disposed || client.isClosed || this.client !== client) throw err;
        const hasFallbackInput = Boolean(fallbackInput && !usedFallbackInput);
        const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
        if (
          params.serviceTier !== undefined &&
          this.isUnsupportedServiceTierError(err, hasFallbackInput || hasGranularApproval)
        ) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected serviceTier; retrying without fast service tier",
            { error: err instanceof Error ? err.message : String(err) },
          );
          delete params.serviceTier;
          continue;
        }
        if (
          hasGranularApproval &&
          this.isUnsupportedGranularApprovalError(err, hasFallbackInput)
        ) {
          this.serverRejectsGranularApproval = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected granular approvalPolicy; falling back to never",
            { error: err instanceof Error ? err.message : String(err) },
          );
          params.approvalPolicy = "never";
          continue;
        }
        if (
          fallbackInput &&
          !usedFallbackInput &&
          this.isUnsupportedSkillInputError(err)
        ) {
          this.serverRejectsSkillInput = true;
          usedFallbackInput = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected native skill input; falling back to inline skill expansion",
            { error: err instanceof Error ? err.message : String(err) },
          );
          params.input = fallbackInput;
          continue;
        }
        if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
          this.serverRejectsGranularApproval = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected granular approvalPolicy; falling back to never",
            { error: err instanceof Error ? err.message : String(err) },
          );
          params.approvalPolicy = "never";
          continue;
        }
        if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected serviceTier; retrying without fast service tier",
            { error: err instanceof Error ? err.message : String(err) },
          );
          delete params.serviceTier;
          continue;
        }
        throw err;
      }
    }
    return {};
  }

  private getAccountStore(): CodexAccountStore | null {
    return this.ctx.host.pluginDataDir ? codexAccountStoreFor(this.ctx.host) : null;
  }

  private hasConversationHistory(): boolean {
    return (
      this.threadId !== null ||
      this.resumeId !== undefined ||
      this.turnIds.size > 0 ||
      this.threadHasRollout ||
      this.goalTranscript.length > 0
    );
  }

  private handleAccountChanged(event: CodexAccountChangeEvent): void {
    if (this.disposed) return;
    const store = this.getAccountStore();
    if (!store) return;

    let targetId: string | null = null;
    if (event.reason === "activate" || event.reason === "add") {
      targetId = event.activeAccountId;
    } else if (event.reason === "remove") {
      if (this.currentAccountId && event.accountId === this.currentAccountId) {
        targetId = event.activeAccountId;
      }
    } else if (event.reason === "setEnabled") {
      if (this.currentAccountId && event.accountId === this.currentAccountId) {
        const current = store.find(this.currentAccountId);
        if (!current || !current.enabled) {
          const active = event.activeAccountId ? store.find(event.activeAccountId) : undefined;
          targetId =
            active?.enabled
              ? active.id
              : (store.selectNextAvailable({ strategy: "fill-first" })?.id ?? null);
        }
      }
    } else {
      // Strategy changes apply to new sessions and subsequent failover selection.
      return;
    }

    if (!targetId) return;
    if (targetId === this.currentAccountId) {
      this.pendingAccountSwitch = null;
      return;
    }

    if (this.running || this.activeTurnId || this.queue.length > 0) {
      this.pendingAccountSwitch = targetId;
      return;
    }

    this.pendingAccountSwitch = null;
    void this.switchAccount(targetId, {
      emitSwitchEvent: this.hasConversationHistory(),
      emitIdleHealth: true,
    }).catch(() => {});
  }

  private switchAccount(
    targetId: string,
    opts: {
      emitSwitchEvent: boolean;
      emitIdleHealth?: boolean;
      inTurnFailover?: boolean;
      emit?: SessionEmitter;
    },
  ): Promise<void> {
    const run = async () => {
      const emit = opts.emit ?? this.currentEmit;
      const prevId = this.currentAccountId;
      if (prevId === targetId && !opts.inTurnFailover) return;
      if (
        !opts.inTurnFailover &&
        (this.running || this.activeTurnId || this.queue.length > 0)
      ) {
        this.pendingAccountSwitch = targetId;
        return;
      }
      const store = this.getAccountStore();
      const prevSlot = prevId ? store?.find(prevId) : undefined;
      const nextSlot = store?.find(targetId);
      if (store && (!nextSlot || !nextSlot.enabled)) {
        if (this.pendingAccountSwitch === targetId) {
          this.pendingAccountSwitch = null;
        }
        return;
      }

      // Always recycle the client without ending an active turn or cancelling queued turns.
      await this.recycleClientForFailover();

      const hadHistory = opts.emitSwitchEvent;
      this.threadId = null;
      this.appliedContextWindow = null;
      this.threadHasRollout = false;
      this.resumeId = undefined;
      this.threadPromise = null;
      this.lastTotalUsage = null;
      this.contextUsed = 0;
      this.needsDefaultModeSync = false;
      this.pendingPlan = undefined;
      this.turnIds.clear();
      this.extraTurnItems.clear();
      this.historyMode = undefined;
      this.historyCursor = undefined;
      this.loadedHistory = false;
      if (this.loadingHistory) {
        this.loadingHistory = false;
        emit.state({ loadingHistory: false, loadingEarlier: false });
      }
      this.briefInjectedThreads.clear();
      this.pendingBriefFallbackThreads.clear();
      this.hasServerModels = false;
      this.serverSkills = null;
      this.disabledSkillNames.clear();
      this.disabledSkillPaths.clear();
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.serverRejectsGranularApproval = false;
      this.serverRejectsRemoteApprovalMode = false;

      this.currentAccountId = targetId;
      if (this.pendingAccountSwitch === targetId) {
        this.pendingAccountSwitch = null;
      }
      if (hadHistory && !opts.inTurnFailover && !this.disposed) {
        this.pendingSwitchHandoff = true;
      }

      const nextCodexHome = resolveCodexHomeForAccount(this.ctx.host, targetId);
      this.localSkills = scanLocalCodexSkills({
        cwd: this.ctx.cwd,
        host: this.ctx.host,
        accountCodexHome: nextCodexHome,
      });
      this.emitCommandsIfChanged(emit);

      if (hadHistory && !this.disposed) {
        emit.state({ sessionId: null, canFork: false, hasEarlierHistory: false });
        emit.accountSwitched({
          account: formatCodexAccountDisplay(nextSlot),
          fromAccount: formatCodexAccountDisplay(prevSlot),
          name: "Codex",
          resetThread: true,
        });
      }
      if (opts.emitIdleHealth && !this.disposed) {
        emit.health({ status: "idle" });
      }
    };

    const prev = this.accountSwitchPromise ?? Promise.resolve();
    const promise = prev.catch(() => {}).then(run).finally(() => {
      if (this.accountSwitchPromise === promise) {
        this.accountSwitchPromise = null;
      }
    });
    this.accountSwitchPromise = promise;
    return promise;
  }

  private async syncAccountBeforeTurn(emit: SessionEmitter): Promise<boolean> {
    if (this.accountSwitchPromise) {
      await this.accountSwitchPromise;
    }
    if (this.disposed) return false;

    const consumePendingHandoff = (switched: boolean): boolean => {
      const pending = this.pendingSwitchHandoff;
      this.pendingSwitchHandoff = false;
      return switched || pending;
    };

    const store = this.getAccountStore();
    if (this.pendingAccountSwitch) {
      const targetId = this.pendingAccountSwitch;
      this.pendingAccountSwitch = null;
      const nextSlot = store?.find(targetId);
      if (
        (!store || (nextSlot && nextSlot.enabled)) &&
        targetId !== this.currentAccountId
      ) {
        const hadHistory = this.hasConversationHistory();
        await this.switchAccount(targetId, {
          emitSwitchEvent: hadHistory,
          inTurnFailover: true,
          emit,
        });
        return consumePendingHandoff(hadHistory);
      }
    }

    if (!store || store.accounts.length === 0) {
      return consumePendingHandoff(false);
    }
    const activeId = store.activeAccountId;
    const current = this.currentAccountId ? store.find(this.currentAccountId) : undefined;

    if (!current || !current.enabled) {
      const activeSlot = activeId ? store.find(activeId) : undefined;
      const fallback =
        activeSlot?.enabled
          ? activeSlot
          : store.selectNextAvailable({ strategy: "fill-first" });
      if (fallback && fallback.id !== this.currentAccountId) {
        const hadHistory = this.hasConversationHistory();
        await this.switchAccount(fallback.id, {
          emitSwitchEvent: hadHistory,
          inTurnFailover: true,
          emit,
        });
        return consumePendingHandoff(hadHistory);
      }
      return consumePendingHandoff(false);
    }

    if (store.balanceStrategy === "manual") {
      return consumePendingHandoff(false);
    }

    const snap = store.toSnapshot();
    const currentInfo = snap.accounts.find((a) => a.id === current.id);
    if (currentInfo && !isAccountAvailable(currentInfo)) {
      const next = store.selectNextAvailable({
        strategy: store.balanceStrategy,
        exclude: [current.id],
      });
      if (next && next.id !== this.currentAccountId) {
        const hadHistory = this.hasConversationHistory();
        await this.switchAccount(next.id, {
          emitSwitchEvent: hadHistory,
          inTurnFailover: true,
          emit,
        });
        return consumePendingHandoff(hadHistory);
      }
    }
    return consumePendingHandoff(false);
  }

  private classifyFailoverIfEligible(message: string): CodexFailoverClassification | null {
    if (!this.getAccountStore() || !this.currentAccountId) return null;
    return classifyCodexFailoverError(message);
  }

  private recordFailoverError(
    accountId: string | undefined,
    classification: CodexFailoverClassification,
    message: string,
  ): void {
    const store = this.getAccountStore();
    if (!store || !accountId) return;
    if (classification.kind === "auth") {
      store.markSlotSignedOut(accountId, message);
    } else {
      store.markSlotLimited(accountId, classification.resetUntilMs, message);
    }
    this.ctx.host.reportAccountsUpdated(store.toSnapshot());
  }

  private async buildFailoverHandoff(
    midTurnProgress: boolean,
    progressSummary: readonly string[],
    currentUserText: string,
  ): Promise<string | null> {
    let entries: string[] = [];
    const reader = this.ctx.host.readStoreChain;
    if (typeof reader === "function") {
      try {
        const snapshot = await reader.call(this.ctx.host, this.ctx.instanceId);
        const chain = Array.isArray(snapshot?.chain) ? snapshot.chain : [];
        if (chain.length > 0) {
          entries = extractTranscriptFromChain(chain);
        }
      } catch {
        // Fall back to in-memory transcript.
      }
    }
    if (entries.length === 0 && this.goalTranscript.length > 0) {
      entries = [...this.goalTranscript];
    }
    const trimmedUser = currentUserText.trim().slice(0, 4000);
    if (!midTurnProgress && trimmedUser && entries.length > 0) {
      const last = entries[entries.length - 1]!;
      if (last === `User:\n${trimmedUser}`) {
        entries.pop();
      }
    }
    const parts: string[] = [];
    if (entries.length > 0) {
      parts.push(
        "The conversation so far (prior turns moved from another Codex account):\n\n" +
          formatGoalTranscript(entries),
      );
    }
    if (midTurnProgress) {
      const summary =
        progressSummary.length > 0
          ? `\nActions recorded before the switch:\n${progressSummary
              .slice(-20)
              .map((s) => `- ${s}`)
              .join("\n")}\n`
          : "";
      parts.push(
        "The previous account hit its quota limit mid-turn after the progress recorded above." +
          summary +
          " Continue seamlessly from where it stopped to complete the user's request. Do not repeat completed actions; re-run any action marked as interrupted/failed (not completed) if it is still needed. Do not mention the account switch.",
      );
    }
    if (parts.length === 0) return null;
    return `<system-reminder>\n${parts.join("\n\n")}\n</system-reminder>`;
  }

  private async runTurn(turn: KernelTurn, emit: SessionEmitter): Promise<void> {
    this.currentEmit = emit;
    this.activeTurnId = turn.id;
    this.pendingPlan = undefined;
    this.serverTurnId = null;
    this.turnStartedAt = Date.now();
    this.manualCompact = false;
    this.diffTurn = turn.text.trim() === "/diff";
    this.readOnlyTurn = this.diffTurn || this.policy(this.diffTurn).sandbox === "read-only";
    this.compactReported = false;
    this.turnHadText = false;
    this.turnHadToolExecution = false;
    this.turnCompletedSummaries = [];
    this.activeTurnFailure = null;

    emit.turnStarted(turn.id);
    emit.userMessage(turn.id, turn);

    try {
      const command = turn.text.trim();
      if (command === "/new") {
        if (this.activeGoal) {
          this.recordGoalStatus({
            condition: this.activeGoal.condition,
            met: true,
            sentinel: true,
          });
          this.activeGoal = null;
        }
        this.resetThread();
        emit.state({ sessionId: null });
        emit.notice(turn.id + ":new", "command", "Started a new Codex conversation.");
        this.endTurn(turn.id, false);
        return;
      }

      await this.restoreGoalIfNeeded();
      if (this.activeTurnId !== turn.id) return;

      const goalCmd = parseGoalCommand(command);
      let initialPromptOverride: string | undefined;
      let allowSkillResolve = true;
      if (goalCmd) {
        allowSkillResolve = false;
        if (goalCmd.action === "status") {
          emit.notice(
            `${turn.id}:goal`,
            "command",
            this.activeGoal ? `Goal active: ${this.activeGoal.condition}` : "No goal set",
          );
          this.endTurn(turn.id, false);
          return;
        }
        if (goalCmd.action === "clear") {
          if (!this.activeGoal) {
            emit.notice(`${turn.id}:goal`, "command", "No goal set");
          } else {
            const prev = this.activeGoal.condition;
            this.recordGoalStatus({ condition: prev, met: true, sentinel: true });
            this.activeGoal = null;
            emit.notice(`${turn.id}:goal`, "command", `Goal cleared: ${prev}`);
          }
          this.endTurn(turn.id, false);
          return;
        }
        if (this.activeGoal) {
          this.recordGoalStatus({
            condition: this.activeGoal.condition,
            met: true,
            sentinel: true,
          });
        }
        this.activeGoal = {
          condition: goalCmd.condition,
          setAt: Date.now(),
          checks: 0,
          tokensAtStart: this.totalSessionTokens(),
        };
        this.recordGoalStatus({
          condition: goalCmd.condition,
          met: false,
          sentinel: true,
        });
        emit.notice(`${turn.id}:goal`, "command", `Goal set: ${goalCmd.condition}`);
        initialPromptOverride = buildGoalInitialPrompt(goalCmd.condition);
      }

      const switchedBeforeTurn = await this.syncAccountBeforeTurn(emit);
      if (this.activeTurnId !== turn.id) return;

      if (allowSkillResolve && /^\/(?:skills?)(?:\s|$)/i.test(command)) {
        if (this.skillsRefreshPromise) {
          await Promise.race([this.skillsRefreshPromise, Bun.sleep(2_500)]);
          if (this.activeTurnId !== turn.id) return;
        }
        const parsedSkill = resolveSlashSkillInvocation(
          command,
          this.getSkillCatalog(),
          BUILTIN_COMMAND_NAMES,
        );
        if (parsedSkill?.kind === "listSkills") {
          emit.notice(`${turn.id}:skills`, "command", formatSkillsListNotice(this.getSkillCatalog()));
          this.endTurn(turn.id, false);
          return;
        }
        if (parsedSkill?.kind === "unknownSkill") {
          // If not yet connected, connect once and refresh server skills before giving up.
          if (!this.client) {
            await this.ensureConnected(emit);
            if (this.activeTurnId !== turn.id) return;
          }
          if (this.skillsRefreshPromise) {
            await Promise.race([this.skillsRefreshPromise, Bun.sleep(2_500)]);
            if (this.activeTurnId !== turn.id) return;
          }
          const retryParsed = resolveSlashSkillInvocation(
            command,
            this.getSkillCatalog(),
            BUILTIN_COMMAND_NAMES,
          );
          if (!retryParsed || retryParsed.kind === "unknownSkill") {
            emit.notice(
              `${turn.id}:skills`,
              "command",
              `Unknown skill: ${parsedSkill.name}.\n\n${formatSkillsListNotice(this.getSkillCatalog())}`,
            );
            this.endTurn(turn.id, false);
            return;
          }
        }
      }

      if (this.pendingInterrupt) {
        await this.pendingInterrupt;
        if (this.activeTurnId !== turn.id) return;
      }

      const triedAccounts = new Set<string>();
      const storeForFailover = this.getAccountStore();
      const maxFailovers = Math.max(0, (storeForFailover?.accounts.length ?? 1) - 1);
      let failoverAttempts = 0;
      let failoverReminder: string | null = null;
      let replaceHandoffNotes = false;
      let resumeMidTurn = false;
      let continuationReason: string | null = null;
      let iteration = 0;
      let recordedIteration = -1;
      const skipGoalCheck = command === "/diff";

      if (
        switchedBeforeTurn &&
        !(turn.notes ?? []).some((note) => this.isFullHandoffNote(note))
      ) {
        failoverReminder = await this.buildFailoverHandoff(
          false,
          [],
          initialPromptOverride ?? turn.text,
        );
        if (this.activeTurnId !== turn.id) return;
        if (failoverReminder) {
          replaceHandoffNotes = true;
        }
      }

      const tryFailover = async (
        message: string,
        classification: CodexFailoverClassification,
      ): Promise<boolean> => {
        if (this.activeTurnId !== turn.id || this.disposed) return false;
        const failedId = this.currentAccountId;
        this.recordFailoverError(failedId, classification, message);
        const store = this.getAccountStore();
        if (!store || !failedId || store.balanceStrategy === "manual") return false;
        if (failoverAttempts >= maxFailovers) return false;
        triedAccounts.add(failedId);
        const next = store.selectNextAvailable({
          strategy: store.balanceStrategy,
          exclude: triedAccounts,
        });
        if (!next || next.id === failedId) return false;

        const midTurn = this.turnHadText || this.turnHadToolExecution;
        const progressSnapshot = [...this.turnCompletedSummaries];
        store.activate(next.id);
        this.ctx.host.reportAccountsUpdated(store.toSnapshot());
        failoverReminder = await this.buildFailoverHandoff(
          midTurn,
          progressSnapshot,
          initialPromptOverride ?? turn.text,
        );
        if (this.activeTurnId !== turn.id || this.disposed) return false;
        if (failoverReminder) {
          replaceHandoffNotes = true;
        }
        resumeMidTurn = midTurn;
        await this.switchAccount(next.id, {
          emitSwitchEvent: true,
          inTurnFailover: true,
          emit,
        });
        if (this.activeTurnId !== turn.id || this.disposed) return false;
        // Keep turnHadText / turnHadToolExecution / turnCompletedSummaries across
        // consecutive failovers within the same turn (A -> B -> C) so completed
        // side effects are never re-executed from scratch.
        this.activeTurnFailure = null;
        failoverAttempts += 1;
        return true;
      };

      while (true) {
        if (this.activeTurnId !== turn.id) return;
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
          const subTurnDone = new Promise<boolean>((resolve) => {
            this.subTurnResolver = resolve;
          });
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
          const subInterrupted = await subTurnDone;
          if (this.activeTurnId === turn.id) {
            const failure = this.activeTurnFailure;
            this.activeTurnFailure = null;
            if (subInterrupted && failure) {
              emit.notice(`${turn.id}:error`, "error", failure.message);
            }
            this.endTurn(turn.id, subInterrupted);
          }
          return;
        }

        // If this turn looks like a skill invocation and server skills are still
        // loading, wait briefly so system/remote skills can resolve cleanly.
        if (
          allowSkillResolve &&
          this.skillsRefreshPromise &&
          (command.startsWith("/") || command.includes("$"))
        ) {
          await Promise.race([this.skillsRefreshPromise, Bun.sleep(2_500)]);
          if (this.activeTurnId !== turn.id) return;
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

        const goal = this.activeGoal;
        const goalReminder = goal ? buildGoalInstruction(goal.condition) : null;
        const hasFailoverReminder = failoverReminder !== null;
        const combinedReminder =
          [fallbackReminder, failoverReminder, goalReminder].filter(Boolean).join("\n\n") || null;
        failoverReminder = null;
        const shouldReplaceHandoff = hasFailoverReminder && replaceHandoffNotes;
        replaceHandoffNotes = false;

        const effectiveOverride = resumeMidTurn
          ? "Continue."
          : iteration === 0
            ? initialPromptOverride
            : buildGoalContinuationPrompt(
                goal!.condition,
                continuationReason || "The goal is not met yet.",
              );
        const includeAttachments = !resumeMidTurn && iteration === 0;
        const allowSkill = !resumeMidTurn && iteration === 0 && allowSkillResolve;
        resumeMidTurn = false;

        const built = this.buildTurnInput(turn, {
          reminder: combinedReminder,
          overrideText: effectiveOverride,
          includeAttachments,
          allowSkillResolve: allowSkill,
          replaceHandoffNotes: shouldReplaceHandoff,
        });

        if (recordedIteration !== iteration) {
          recordedIteration = iteration;
          this.appendGoalTranscript(
            "User",
            effectiveOverride ?? turn.text,
          );
        }

        const { sandbox, approvalPolicy } = this.policy(this.diffTurn);
        const effort =
          this.effortOptionsByModel[this.selectedModel]?.length === 0
            ? undefined
            : (this.effortByModel[this.selectedModel] ?? this.selectedEffort);
        this.readOnlyTurn ||= sandbox === "read-only";
        const requestedModel = this.requestModel();
        const writableRoots = [
          ...(this.resolveBrief()?.directories ?? []),
          ...(this.ctx.workspace?.folders ?? []),
          ...(this.ctx.workspace?.reaches ?? []),
        ].filter((d, i, arr) => d.length > 0 && arr.indexOf(d) === i);
        const clientUserMessageId =
          failoverAttempts > 0
            ? `${turn.id}:failover:${failoverAttempts}${iteration > 0 ? `:goal:${iteration}` : ""}`
            : iteration === 0
              ? turn.id
              : `${turn.id}:goal:${iteration}`;
        const params: Record<string, unknown> = {
          threadId,
          input: built.input,
          model: requestedModel,
          approvalPolicy,
          sandboxPolicy: toSandboxPolicy(
            this.readOnlyTurn ? "read-only" : sandbox,
            writableRoots,
          ),
          clientUserMessageId,
        };
        if (this.ctx.cwd) params.cwd = this.ctx.cwd;
        if (effort && (requestedModel || this.ctx.settings.effort || this.ctx.effort))
          params.effort = effort;
        const desiredServiceTier = this.resolveServiceTierForRequest();
        if (desiredServiceTier !== undefined) {
          params.serviceTier = desiredServiceTier;
        }
        const plan = this.selectedMode === "plan";
        if ((plan || this.needsDefaultModeSync) && requestedModel) {
          params.collaborationMode = {
            mode: plan ? "plan" : "default",
            settings: {
              model: requestedModel,
              reasoning_effort: effort ?? null,
              developer_instructions: null,
            },
          };
        }

        this.activeTurnFailure = null;
        const subTurnDone = new Promise<boolean>((resolve) => {
          this.subTurnResolver = resolve;
        });
        let started: { turn?: { id?: string } };
        try {
          started = await this.startCodexSubTurn(client, params, built.fallbackInput);
        } catch (err) {
          this.subTurnResolver = null;
          const message = err instanceof Error ? err.message : String(err);
          const classified = this.classifyFailoverIfEligible(message);
          if (classified && (await tryFailover(message, classified))) {
            continue;
          }
          throw err;
        }
        if (params.serviceTier !== undefined) {
          this.appliedServiceTier =
            typeof params.serviceTier === "string" ? params.serviceTier : null;
        }
        this.threadHasRollout = true;
        if (params.collaborationMode) this.needsDefaultModeSync = plan;
        this.acceptTurnId(turn.id, started.turn?.id);
        const subInterrupted = await subTurnDone;
        if (this.activeTurnId !== turn.id) return;

        const failure = this.activeTurnFailure;
        this.activeTurnFailure = null;
        if (subInterrupted && failure) {
          if (await tryFailover(failure.message, failure.classification)) {
            continue;
          }
          if (this.activeTurnId !== turn.id) return;
          emit.notice(`${turn.id}:error`, "error", failure.message);
          this.endTurn(turn.id, true);
          return;
        }
        if (failure) {
          emit.notice(`${turn.id}:error`, "error", failure.message);
        }

        if (
          subInterrupted ||
          skipGoalCheck ||
          this.pendingPlan ||
          !this.activeGoal ||
          this.disposed ||
          this.client !== client
        ) {
          this.endTurn(turn.id, subInterrupted);
          return;
        }

        const currentGoal = this.activeGoal;
        const checkAbort = new AbortController();
        this.goalCheckAbort = checkAbort;
        emit.activity("waiting");
        let verdict: GoalVerdict;
        try {
          verdict = await this.verifyGoal(client, currentGoal.condition, checkAbort.signal);
        } catch (err) {
          emit.activity(null);
          if (checkAbort.signal.aborted || this.activeTurnId !== turn.id) {
            if (this.activeTurnId === turn.id) this.endTurn(turn.id, true);
            return;
          }
          const message = err instanceof Error ? err.message : String(err);
          emit.notice(`${turn.id}:goal-check-error`, "warning", `Goal check failed: ${message}`);
          this.endTurn(turn.id, false);
          return;
        } finally {
          if (this.goalCheckAbort === checkAbort) this.goalCheckAbort = null;
        }
        emit.activity(null);
        if (this.activeTurnId !== turn.id || this.activeGoal !== currentGoal) {
          if (this.activeTurnId === turn.id) this.endTurn(turn.id, true);
          return;
        }

        currentGoal.checks += 1;
        if (verdict.ok) {
          this.recordGoalStatus({
            condition: currentGoal.condition,
            met: true,
            reason: verdict.reason,
            iterations: currentGoal.checks,
            durationMs: Math.max(0, Date.now() - currentGoal.setAt),
            tokens: Math.max(0, this.totalSessionTokens() - currentGoal.tokensAtStart),
          });
          this.activeGoal = null;
          this.endTurn(turn.id, false);
          return;
        }

        if (currentGoal.checks >= MAX_GOAL_CHECKS) {
          this.recordGoalStatus({
            condition: currentGoal.condition,
            met: false,
            failed: true,
            reason: verdict.reason,
            iterations: currentGoal.checks,
            durationMs: Math.max(0, Date.now() - currentGoal.setAt),
            tokens: Math.max(0, this.totalSessionTokens() - currentGoal.tokensAtStart),
          });
          this.activeGoal = null;
          this.endTurn(turn.id, false);
          return;
        }

        this.recordGoalStatus({
          condition: currentGoal.condition,
          met: false,
          reason: verdict.reason,
        });
        emit.notice(
          `${turn.id}:goal:${currentGoal.checks}`,
          "command",
          `Goal active: ${currentGoal.condition}`,
        );
        continuationReason = verdict.reason;
        iteration += 1;
      }
    } catch (err) {
      if (this.activeTurnId !== turn.id) return;
      const message = err instanceof Error ? err.message : String(err);
      emit.notice(`${turn.id}:error`, "error", message);
      if (this.activeTurnId === turn.id) {
        this.endTurn(turn.id, true);
      }
      return;
    }
  }

  private acceptTurnId(id: string, serverId?: string): void {
    if (!serverId) return;
    if (this.activeTurnId !== id) {
      if (this.cancelledTurns.delete(id)) {
        const settlePending = this.pendingCancelResolvers.get(id);
        this.pendingCancelResolvers.delete(id);
        settlePending?.();
        this.sendInterrupt(serverId);
      }
      this.finishedIds.add(serverId);
      return;
    }
    if (this.ctx.persist !== false && !this.turnIds.has(id)) {
      this.turnIds.set(id, serverId);
      if (this.turnIds.size === 1) this.currentEmit.state({ canFork: true });
    }
    if (this.finishedIds.has(serverId)) return;
    this.serverTurnId = serverId;
  }

  async cancel(): Promise<void> {
    const turnId = this.activeTurnId;
    if (!turnId) return;
    const wasGoalChecking = this.goalCheckAbort !== null;
    this.goalCheckAbort?.abort(new DOMException("Codex goal check cancelled", "AbortError"));
    const client = this.client;
    const serverTurnId = this.serverTurnId;
    if (!serverTurnId) {
      if (!wasGoalChecking) {
        this.cancelledTurns.add(turnId);
        if (this.cancelledTurns.size > 32) {
          const oldest = this.cancelledTurns.values().next().value!;
          this.cancelledTurns.delete(oldest);
          const settleOldest = this.pendingCancelResolvers.get(oldest);
          this.pendingCancelResolvers.delete(oldest);
          settleOldest?.();
        }
        if (client && !client.isClosed) {
          const graceMs = activeCodexSessionTimings.cancelGraceMs;
          if (graceMs > 0) {
            this.trackPendingInterrupt(
              new Promise<void>((resolve) => {
                let settled = false;
                const finish = (): void => {
                  if (settled) return;
                  settled = true;
                  clearTimeout(timer);
                  this.pendingCancelResolvers.delete(turnId);
                  resolve();
                };
                const timer = setTimeout(() => {
                  this.pendingCancelResolvers.delete(turnId);
                  if (
                    this.cancelledTurns.has(turnId) &&
                    this.client === client &&
                    !this.disposed
                  ) {
                    this.cancelledTurns.delete(turnId);
                    void this.recycleHungClient(client).finally(() => {
                      if (!settled) {
                        settled = true;
                        resolve();
                      }
                    });
                    return;
                  }
                  finish();
                }, graceMs);
                timer.unref?.();
                this.pendingCancelResolvers.set(turnId, finish);
              }),
            );
          }
        }
      }
    } else {
      this.sendInterrupt(serverTurnId);
    }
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

  private async withMcpTimeout<T>(task: Promise<T>, ms: number, label: string): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      return await Promise.race([
        task,
        new Promise<never>((_, reject) => {
          timer = setTimeout(() => reject(new Error(label)), ms);
          timer.unref?.();
        }),
      ]);
    } finally {
      if (timer) clearTimeout(timer);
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
      const servers = await this.withMcpTimeout(reopen(), 25_000, "MCP restart timed out");
      return { ok: true, servers };
    } catch (err) {
      if (old === undefined) this.mcpOverrides.delete(key);
      else this.mcpOverrides.set(key, old);
      if (!this.disposed) {
        await this.withMcpTimeout(reopen(), 12_000, "MCP rollback timed out").catch(() => {});
      }
      return {
        ok: false,
        error: redactDiagnostics(err instanceof Error ? err.message : String(err)),
      };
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
      if (ref) {
        ids.set(ref.itemId, ref.turnId);
        for (const extraId of ref.userItemIds) {
          if (extraId !== ref.itemId) this.extraTurnItems.set(extraId, ref.turnId);
        }
      }
    }
    // Preserve existing chronological order if a paginated fetch overlaps live turns.
    const merged = new Map<string, string>();
    for (const [key, value] of ids) {
      if (!this.turnIds.has(key)) merged.set(key, value);
    }
    for (const [key, value] of this.turnIds) {
      merged.set(key, value);
    }
    this.turnIds = merged;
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
      if (this.client === client && threadId === this.threadId) {
        this.loadingHistory = false;
        this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
      }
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
      const lastKey = keys.at(-1);
      const lastServerTurnId = lastKey ? this.turnIds.get(lastKey) : undefined;
      const lastSeenMatches =
        !params.lastSeen ||
        params.lastSeen === lastKey ||
        (lastServerTurnId !== undefined &&
          this.extraTurnItems.get(params.lastSeen) === lastServerTurnId);
      if (!beforeTurnId || !lastSeenMatches) return false;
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
      const removedServerTurnIds = new Set<string>();
      for (const id of keys.slice(index)) {
        const serverId = this.turnIds.get(id);
        if (serverId) removedServerTurnIds.add(serverId);
        this.turnIds.delete(id);
      }
      for (const [extraId, serverId] of this.extraTurnItems) {
        if (removedServerTurnIds.has(serverId)) this.extraTurnItems.delete(extraId);
      }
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
    this.pendingSwitchHandoff = false;
    this.appliedContextWindow = null;
    this.threadHasRollout = false;
    void this.terminals?.refresh();
    this.resumeId = undefined;
    this.threadPromise = null;
    this.lastTotalUsage = null;
    this.contextUsed = 0;
    this.needsDefaultModeSync = false;
    this.pendingPlan = undefined;
    this.turnIds.clear();
    this.extraTurnItems.clear();
    this.historyMode = undefined;
    this.historyCursor = undefined;
    this.loadedHistory = false;
    if (this.loadingHistory) {
      this.loadingHistory = false;
      this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
    }
    this.currentEmit.state({ canFork: false, hasEarlierHistory: false });
    this.briefInjectedThreads.clear();
    this.pendingBriefFallbackThreads.clear();
    this.goalTranscript = [];
    this.goalCheckTokens = 0;
  }

  async release(): Promise<void> {
    this.resumeId = this.ctx.persist === false ? undefined : (this.threadId ?? this.resumeId);
    if (this.loadingHistory) {
      this.loadingHistory = false;
      this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
    }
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
    this.unsubConfig?.();
    this.unsubConfig = null;
    this.unsubAccounts?.();
    this.unsubAccounts = null;
    this.clearModelRetry();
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

  private abortAuxThreads(reason: Error): void {
    for (const entry of [...this.auxThreads.values()]) {
      entry.onAbort(reason);
    }
    this.auxThreads.clear();
  }

  private declineAuxRequest(client: CodexClient, id: string | number, method: string): void {
    switch (method) {
      case "item/commandExecution/requestApproval":
      case "item/fileChange/requestApproval":
      case "item/mcpToolCall/requestApproval":
        client.respond(id, { decision: "decline" });
        return;
      case "item/permissions/requestApproval":
        client.respond(id, { permissions: {}, scope: "turn" });
        return;
      case "mcpServer/elicitation/request":
      case "mcpServer/elicitation":
        client.respond(id, { action: "decline", content: null, _meta: null });
        return;
      case "item/tool/requestUserInput":
        client.respond(id, { answers: {} });
        return;
      case "item/tool/call":
        client.respond(id, { success: false, contentItems: [] });
        return;
      default:
        client.respondError(id, -32601, "Unsupported auxiliary request");
    }
  }

  private async verifyGoal(
    client: CodexClient,
    condition: string,
    signal: AbortSignal,
  ): Promise<GoalVerdict> {
    const cancelled = new DOMException("Codex goal check cancelled", "AbortError");
    if (signal.aborted) throw cancelled;
    const conversation = formatGoalTranscript(this.goalTranscript);
    const checkPrompt = buildGoalCheckPrompt(condition, conversation || "(no messages yet)");

    const baseParams: Record<string, unknown> = {
      model: this.requestModel(),
      approvalPolicy: "never",
      sandbox: "read-only",
      ephemeral: true,
      isolatedDynamicTools: true,
      environments: [],
      dynamicTools: [],
      baseInstructions:
        "Answer the user directly using only the supplied text. Do not use tools.",
      developerInstructions: GOAL_CHECK_SYSTEM,
    };
    if (this.ctx.cwd) baseParams.cwd = this.ctx.cwd;

    let embeddedSystemPrompt = false;
    let started: { thread?: { id?: string } } = {};
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        started =
          (await client.request<{ thread?: { id?: string } }>("thread/start", baseParams, 15_000)) ??
          {};
        break;
      } catch (err) {
        if (signal.aborted || this.disposed || client.isClosed || this.client !== client) {
          throw signal.aborted ? cancelled : err;
        }
        const message = err instanceof Error ? err.message : String(err);
        if (
          baseParams.isolatedDynamicTools !== undefined &&
          (UNSUPPORTED_ISOLATION_PATTERN.test(message) ||
            (err instanceof CodexRpcError && err.code === -32602))
        ) {
          delete baseParams.isolatedDynamicTools;
          delete baseParams.environments;
          delete baseParams.dynamicTools;
          continue;
        }
        if (
          (baseParams.baseInstructions !== undefined ||
            baseParams.developerInstructions !== undefined) &&
          UNSUPPORTED_INSTRUCTIONS_PATTERN.test(message)
        ) {
          delete baseParams.baseInstructions;
          delete baseParams.developerInstructions;
          embeddedSystemPrompt = true;
          continue;
        }
        throw err;
      }
    }

    const checkThreadId = started.thread?.id;
    if (!checkThreadId) {
      throw new Error("Codex did not start an ephemeral goal-check thread.");
    }

    let checkTurnId: string | undefined;
    let finalText = "";
    const messages = new Map<string, string>();
    let settled = false;
    let finish!: (error?: Error) => void;
    const done = new Promise<Error | undefined>((resolve) => {
      finish = (error?: Error) => {
        if (settled) return;
        settled = true;
        resolve(error);
      };
    });

    const capture = (item: Record<string, unknown>) => {
      if (item.type !== "agentMessage" || typeof item.id !== "string") return;
      if (item.phase === "commentary") {
        messages.delete(item.id);
        return;
      }
      if (typeof item.text === "string" && item.text) {
        messages.set(item.id, item.text);
        if (item.phase === "final_answer") finalText = item.text;
      }
    };

    this.auxThreads.set(checkThreadId, {
      onNotification: (method, event) => {
        const turn = asCodexRecord(event.turn);
        const id = nonEmptyCodexString(event.turnId) ?? nonEmptyCodexString(turn?.id);
        if (checkTurnId && id && id !== checkTurnId) return;
        if (method === "turn/started" && id) checkTurnId = id;
        if (
          method === "item/agentMessage/delta" &&
          typeof event.itemId === "string" &&
          typeof event.delta === "string" &&
          event.delta
        ) {
          messages.set(event.itemId, (messages.get(event.itemId) ?? "") + event.delta);
        } else if (method === "item/completed" && asCodexRecord(event.item)) {
          capture(asCodexRecord(event.item)!);
        } else if (method === "thread/tokenUsage/updated") {
          const tokenUsage = asCodexRecord(event.tokenUsage);
          const counts = asCodexRecord(tokenUsage?.total) ?? asCodexRecord(tokenUsage?.last);
          const total = typeof counts?.totalTokens === "number" ? counts.totalTokens : 0;
          if (total > 0) this.goalCheckTokens += total;
        } else if (method === "error" && event.willRetry !== true) {
          const errObj = asCodexRecord(event.error);
          finish(new Error(String(errObj?.message ?? "Codex goal check failed")));
        } else if (method === "turn/completed" && turn) {
          if (turn.status !== "completed") {
            const errObj = asCodexRecord(turn.error);
            finish(new Error(String(errObj?.message ?? `Codex goal check ${turn.status}`)));
            return;
          }
          if (Array.isArray(turn.items)) {
            for (const item of turn.items) {
              const rec = asCodexRecord(item);
              if (rec) capture(rec);
            }
          }
          finish();
        }
      },
      onAbort: (error) => finish(error),
    });

    const onAbort = () => {
      if (checkTurnId) {
        void client
          .request("turn/interrupt", { threadId: checkThreadId, turnId: checkTurnId })
          .catch(() => {});
      }
      finish(cancelled);
    };
    const timer = setTimeout(() => {
      if (checkTurnId) {
        void client
          .request("turn/interrupt", { threadId: checkThreadId, turnId: checkTurnId })
          .catch(() => {});
      }
      finish(new Error("Codex goal check timed out"));
    }, GOAL_CHECK_TIMEOUT_MS);
    signal.addEventListener("abort", onAbort, { once: true });

    try {
      const promptText = embeddedSystemPrompt
        ? `${GOAL_CHECK_SYSTEM}\n\n${checkPrompt}`
        : checkPrompt;
      const turnParams: Record<string, unknown> = {
        threadId: checkThreadId,
        input: [{ type: "text", text: promptText, text_elements: [] }],
        model: this.requestModel(),
        approvalPolicy: "never",
        sandboxPolicy: { type: "readOnly", networkAccess: false },
      };
      if (this.ctx.cwd) turnParams.cwd = this.ctx.cwd;
      const result = await client.request<{ turn?: { id?: string } }>("turn/start", turnParams, 15_000);
      checkTurnId = result?.turn?.id ?? checkTurnId;
      const error = await done;
      if (error) throw error;
      const answer = (finalText || [...messages.values()].join("\n")).trim();
      if (!answer) throw new Error("Codex goal check returned no answer.");
      return parseGoalVerdict(answer);
    } finally {
      clearTimeout(timer);
      signal.removeEventListener("abort", onAbort);
      this.auxThreads.delete(checkThreadId);
      if (!client.isClosed) {
        void client.request("thread/unsubscribe", { threadId: checkThreadId }, 3_000).catch(() => {});
      }
    }
  }

  private clearPendingCancelResolvers(): void {
    for (const settle of [...this.pendingCancelResolvers.values()]) {
      settle();
    }
    this.pendingCancelResolvers.clear();
  }

  private async recycleClientForFailover(): Promise<void> {
    ++this.generation;
    this.clearModelRetry();
    this.clearPendingCancelResolvers();
    this.finishedIds.clear();
    this.pendingInterrupt = null;
    this.threadPromise = null;
    this.skillsRefreshPromise = null;
    this.serverRejectsSkillInput = false;
    this.goalCheckAbort?.abort(new DOMException("Codex session stopped", "AbortError"));
    this.abortAuxThreads(new Error("Codex session stopped"));
    this.dropTerminals();
    this.mcpStatus?.dispose();
    this.mcpStatus = undefined;
    this.interactions?.clear();
    this.interactions = undefined;
    this.connectPromise = null;
    this.clientProxyKey = null;
    this.clientAccountId = undefined;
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

  private async stopClient(): Promise<void> {
    for (const { turn } of [...this.queue]) this.cancelQueued(turn.id);
    if (this.activeTurnId) {
      this.endTurn(this.activeTurnId, true);
    }
    await this.recycleClientForFailover();
  }

  private async ensureConnected(emit: SessionEmitter): Promise<CodexClient> {
    if (this.disposed) throw new Error("Codex session disposed");
    if (this.accountSwitchPromise) {
      await this.accountSwitchPromise;
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (
      this.client &&
      !this.client.isClosed &&
      this.clientAccountId !== this.currentAccountId
    ) {
      await this.recycleClientForFailover();
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (this.connectPromise) return this.connectPromise;
    if (this.client && !this.client.isClosed) return this.client;

    const generation = this.generation;
    const targetAccountId = this.currentAccountId;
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
      const accountCodexHome = resolveCodexHomeForAccount(
        this.ctx.host,
        targetAccountId,
      );
      if (targetAccountId && !accountCodexHome) {
        const message = "The selected Codex account is unavailable. Select an account and retry.";
        emit.health({ status: "failed", message });
        throw new Error(message);
      }
      const launchProxyKey = JSON.stringify(this.ctx.host.proxyEnv ?? {});
      this.clientProxyKey = launchProxyKey;
      let client!: CodexClient;
      let mcpConfig!: CodexMcpConfig;
      for (let attempt = 0; attempt < 2; attempt++) {
        const approveRemoteTools =
          this.disablesBuiltinTools && !this.serverRejectsRemoteApprovalMode;
        const attemptMcpConfig = prepareCodexMcpConfig(this.ctx, {
          approveRemoteTools,
          codexHome: accountCodexHome,
        });
        let initializing = true;
        let attemptClient: CodexClient;
        try {
          attemptClient = new CodexClient({
            executable,
            // Keep all `-c` overrides after `app-server --stdio` (alongside user
            // extraArgs) so Codex's clap parser never drops pre-subcommand `-c`.
            extraArgs: [
              ...attemptMcpConfig.args,
              ...resolveExtraArgs(this.ctx.host),
              ...[...this.mcpOverrides].flatMap(([name, enabled]) => [
                "-c",
                `mcp_servers.${name}.enabled=${enabled}`,
              ]),
            ],
            cwd: this.ctx.cwd,
            env: {
              ...codexEnvironment(this.ctx.host, accountCodexHome),
              ...attemptMcpConfig.env,
            },
            onNotification: (method, params) => {
              if (this.client === attemptClient) this.handleNotification(method, params);
            },
            onRequest: (id, method, params) => {
              if (this.client !== attemptClient) {
                attemptClient.respondError(id, -32601, "No active Codex turn");
                return;
              }
              const reqThreadId =
                nonEmptyCodexString(params.threadId) ??
                nonEmptyCodexString(params.thread_id);
              if (reqThreadId && this.auxThreads.has(reqThreadId)) {
                this.declineAuxRequest(attemptClient, id, method);
                return;
              }
              if (this.interactions && this.activeTurnId) {
                this.interactions.request(id, method, params);
              } else {
                attemptClient.respondError(id, -32601, "No active Codex turn");
              }
            },
            onExit: (code, stderrTail) => {
              if (initializing) return;
              this.handleProcessExit(attemptClient, code, stderrTail);
            },
            onLog: (line) => this.ctx.host.log?.("debug", redactDiagnostics(line)),
          });
        } catch (err) {
          await attemptMcpConfig.close();
          if (!this.disposed && this.generation === generation) {
            const message = err instanceof Error ? err.message : String(err);
            emit.health({ status: "failed", message });
          }
          throw err;
        }
        if (this.disposed || this.generation !== generation) {
          await attemptClient.close();
          await attemptMcpConfig.close();
          throw new Error("Codex session disposed");
        }
        this.pendingClient = attemptClient;
        this.mcpConfig = attemptMcpConfig;

        try {
          await initializeCodex(attemptClient, this.ctx.host);
          if (this.disposed || this.pendingClient !== attemptClient) {
            throw new Error("Codex session disposed");
          }
          initializing = false;
          client = attemptClient;
          mcpConfig = attemptMcpConfig;
          break;
        } catch (err) {
          initializing = false;
          const stderrTail = attemptClient.stderrTail;
          const diag = `${err instanceof Error ? err.message : String(err)}\n${stderrTail}`;
          if (this.pendingClient === attemptClient) this.pendingClient = null;
          if (this.client === attemptClient) this.client = null;
          await attemptClient.close();
          await this.closeMcpConfig(attemptMcpConfig);
          if (
            approveRemoteTools &&
            !this.disposed &&
            this.generation === generation &&
            UNSUPPORTED_REMOTE_APPROVAL_MODE_PATTERN.test(diag)
          ) {
            this.serverRejectsRemoteApprovalMode = true;
            this.ctx.host.log?.(
              "warn",
              "Codex CLI rejected default_tools_approval_mode on remote MCP server; retrying without it",
              {
                error: redactDiagnostics(diag).slice(-500),
              },
            );
            continue;
          }
          if (!this.disposed && this.generation === generation) {
            const message = err instanceof Error ? err.message : String(err);
            if (stderrTail) {
              this.ctx.host.log?.("warn", "Codex app-server failed to initialize", {
                stderr: redactDiagnostics(stderrTail).slice(-2000),
              });
            }
            emit.health({ status: "failed", message });
          }
          throw err;
        }
      }

      this.pendingClient = null;
      // Callbacks are already scoped to client identity. A restarted CLI may
      // reuse a turn ID from a previous process.
      this.finishedIds.clear();
      this.client = client;
      this.clientAccountId = targetAccountId;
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
        () =>
          !this.diffTurn &&
          this.selectedMode === "agent" &&
          this.selectedPermission === "bypassPermissions",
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
      this.kickoffSkillsRefresh(client, emit, false, accountCodexHome);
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

  private kickoffSkillsRefresh(
    client: CodexClient,
    emit: SessionEmitter,
    forceReload = false,
    accountCodexHome?: string,
  ): void {
    const resolvedHome =
      accountCodexHome ?? resolveCodexHomeForAccount(this.ctx.host, this.currentAccountId);
    const promise = this.refreshSkills(client, emit, forceReload, resolvedHome).finally(() => {
      if (this.skillsRefreshPromise === promise) this.skillsRefreshPromise = null;
    });
    this.skillsRefreshPromise = promise;
  }

  private async refreshSkills(
    client: CodexClient,
    emit: SessionEmitter,
    forceReload: boolean,
    accountCodexHome: string | undefined,
  ): Promise<void> {
    try {
      if (!forceReload) {
        const extraRoots = resolveSkillExtraRoots(
          this.ctx.host,
          accountCodexHome,
          this.resolveBrief(),
        );
        if (extraRoots.length > 0 && this.client === client && !client.isClosed) {
          await client.request("skills/extraRoots/set", { extraRoots }, 5_000).catch(() => {});
        }
      }
      if (this.client !== client || client.isClosed) return;
      const params: Record<string, unknown> = {};
      if (this.ctx.cwd) params.cwds = [this.ctx.cwd];
      if (forceReload) params.forceReload = true;
      const res = await client.request("skills/list", params, 5_000);
      if (this.client !== client || this.disposed) return;
      const parsed = parseSkillsListDetails(res);
      this.serverSkills = parsed.skills;
      this.disabledSkillNames = parsed.disabledNames;
      this.disabledSkillPaths = parsed.disabledPaths;
      if (forceReload) {
        this.localSkills = scanLocalCodexSkills({
          cwd: this.ctx.cwd,
          host: this.ctx.host,
          accountCodexHome,
        });
      }
      this.emitCommandsIfChanged(emit);
    } catch {
      // Older Codex CLIs or test fixtures may not support skills/list; keep local + brief skills.
    }
  }

  private clearModelRetry(): void {
    if (this.modelRetryTimer !== null) {
      clearTimeout(this.modelRetryTimer);
      this.modelRetryTimer = null;
    }
  }

  private async refreshModels(
    client: CodexClient,
    emit: SessionEmitter,
    attempt = 0,
  ): Promise<void> {
    this.clearModelRetry();
    try {
      const catalog = await listModels(client);
      if (this.client !== client || this.disposed) return;
      if (!catalog.models.length) {
        if (this.hasServerModels) return;
        throw new Error("Codex model/list returned an empty catalog");
      }
      const { models, effortsByModel, fastByModel, fastWireTierByModel, defaults, defaultModel } =
        catalog;
      saveLastModels(this.ctx.host, catalog, {
        accountId: this.currentAccountId,
        codexHome: resolveCodexHomeForAccount(this.ctx.host, this.currentAccountId),
      });
      // A thread opened before a retry succeeded already runs on its own model.
      const keepSelected = this.explicitModel || (attempt > 0 && this.hasServerModels);
      const nextModels = [...models];
      if (
        keepSelected &&
        this.selectedModel &&
        !nextModels.some((option) => option.id === this.selectedModel)
      ) {
        const preserved = this.models.find((option) => option.id === this.selectedModel) ?? {
          id: this.selectedModel,
          label: this.selectedModel,
          brand: "openai",
        };
        nextModels.push(preserved);
      }
      this.hasServerModels = true;
      this.models = nextModels;
      this.effortOptionsByModel = effortsByModel;
      this.fastOptionsByModel = fastByModel;
      this.fastWireTierByModel = fastWireTierByModel;
      this.hasServerFastMetadata = Object.keys(fastByModel).length > 0;
      if (!keepSelected) this.selectedModel = defaultModel ?? nextModels[0]!.id;
      const requested = this.ctx.settings.effort || this.ctx.effort;
      if (requested && !this.effortByModel[this.selectedModel]) {
        this.effortByModel[this.selectedModel] = requested;
      }
      for (const { id } of nextModels) {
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
    } catch (error) {
      if (this.client !== client || this.disposed) return;
      // Older CLIs have no model/list: keep the current options, asking again won't help.
      if (error instanceof CodexRpcError && error.code === -32601) return;
      const delay = getModelRetryDelaysMs()[attempt];
      this.ctx.host.log?.("warn", "Codex session could not load models", {
        error: redactDiagnostics(error instanceof Error ? error.message : String(error)),
        attempt: attempt + 1,
        ...(delay !== undefined ? { retryInMs: delay } : {}),
      });
      if (delay === undefined || client.isClosed) return;
      this.modelRetryTimer = setTimeout(() => {
        this.modelRetryTimer = null;
        if (this.client !== client || this.disposed || client.isClosed) return;
        void this.refreshModels(client, this.currentEmit, attempt + 1);
      }, delay);
      this.modelRetryTimer.unref?.();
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
    if (SERVICE_TIER_FIELD_PATTERN.test(message) || APPROVAL_POLICY_FIELD_PATTERN.test(message)) {
      return false;
    }
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_CONFIG_PATTERN.test(message);
  }

  private isUnsupportedServiceTierError(err: unknown, strict = false): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (SERVICE_TIER_FIELD_PATTERN.test(message)) return true;
    if (strict || APPROVAL_POLICY_FIELD_PATTERN.test(message)) return false;
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_SERVICE_TIER_PATTERN.test(message);
  }

  private isUnsupportedGranularApprovalError(err: unknown, strict = false): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (SERVICE_TIER_FIELD_PATTERN.test(message)) return false;
    if (APPROVAL_POLICY_FIELD_PATTERN.test(message)) return true;
    if (strict) return false;
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_APPROVAL_POLICY_PATTERN.test(message);
  }

  private isUnsupportedSkillInputError(err: unknown): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (SERVICE_TIER_FIELD_PATTERN.test(message) || APPROVAL_POLICY_FIELD_PATTERN.test(message)) {
      return false;
    }
    if (err instanceof CodexRpcError && err.code === -32602) return true;
    return UNSUPPORTED_SKILL_INPUT_PATTERN.test(message);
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
        for (let attempt = 0; attempt < 6; attempt++) {
          try {
            res = (await client.request<ThreadResult>("thread/resume", params)) ?? {};
            break;
          } catch (err) {
            if (this.disposed || client.isClosed || this.client !== client) throw err;
            const message = err instanceof Error ? err.message : String(err);
            const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
            if (
              params.excludeTurns &&
              err instanceof CodexRpcError &&
              err.code === -32602 &&
              /excludeTurns|exclude_turns|unknown field|unexpected field/i.test(message)
            ) {
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected excludeTurns; retrying without it",
                { error: message },
              );
              delete params.excludeTurns;
              continue;
            }
            if (
              params.serviceTier !== undefined &&
              this.isUnsupportedServiceTierError(
                err,
                params.config !== undefined || hasGranularApproval,
              )
            ) {
              this.serverRejectsServiceTier = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected serviceTier; retrying without fast service tier",
                { error: message },
              );
              delete params.serviceTier;
              continue;
            }
            if (
              hasGranularApproval &&
              this.isUnsupportedGranularApprovalError(err, params.config !== undefined)
            ) {
              this.serverRejectsGranularApproval = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected granular approvalPolicy; falling back to never",
                { error: message },
              );
              params.approvalPolicy = "never";
              continue;
            }
            if (params.config && this.isUnsupportedConfigError(err)) {
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected config override; retrying without model_context_window",
                { error: message },
              );
              delete params.config;
              continue;
            }
            if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
              this.serverRejectsGranularApproval = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected granular approvalPolicy; falling back to never",
                { error: message },
              );
              params.approvalPolicy = "never";
              continue;
            }
            if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
              this.serverRejectsServiceTier = true;
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected serviceTier; retrying without fast service tier",
                { error: message },
              );
              delete params.serviceTier;
              continue;
            }
            if (params.excludeTurns && err instanceof CodexRpcError && err.code === -32602) {
              delete params.excludeTurns;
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
        // Codex can retain Plan across processes. Older servers may omit the
        // mode on resume, so explicitly sync it on the next turn either way.
        this.needsDefaultModeSync = true;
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
    for (let attempt = 0; attempt < 5; attempt++) {
      try {
        started = (await client.request<ThreadResult>("thread/start", params)) ?? {};
        break;
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        if (this.disposed || client.isClosed) throw err;
        const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
        if (
          params.serviceTier !== undefined &&
          this.isUnsupportedServiceTierError(
            err,
            usedNativeBrief || params.config !== undefined || hasGranularApproval,
          )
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
        if (
          hasGranularApproval &&
          this.isUnsupportedGranularApprovalError(
            err,
            usedNativeBrief || params.config !== undefined,
          )
        ) {
          this.serverRejectsGranularApproval = true;
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected granular approvalPolicy; falling back to never",
            { error: message },
          );
          params.approvalPolicy = "never";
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
        if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
          this.serverRejectsGranularApproval = true;
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected granular approvalPolicy; falling back to never",
            { error: message },
          );
          params.approvalPolicy = "never";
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
    this.needsDefaultModeSync = false;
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

  private trackPendingInterrupt(promise: Promise<void>): void {
    const prev = this.pendingInterrupt;
    const chained = (prev ? prev.then(() => promise, () => promise) : promise).finally(() => {
      if (this.pendingInterrupt === chained) {
        this.pendingInterrupt = null;
      }
    });
    this.pendingInterrupt = chained;
  }

  private async recycleHungClient(target: CodexClient): Promise<void> {
    if (this.client !== target) return;
    ++this.generation;
    this.clearModelRetry();
    this.threadId = null;
    this.threadPromise = null;
    this.connectPromise = null;
    this.skillsRefreshPromise = null;
    this.serverRejectsServiceTier = false;
    this.serverRejectsGranularApproval = false;
    this.serverRejectsSkillInput = false;
    this.appliedContextWindow = null;
    this.appliedServiceTier = undefined;
    this.lastTotalUsage = null;
    this.dropTerminals();
    this.mcpStatus?.dispose();
    this.mcpStatus = undefined;
    this.interactions?.clear();
    this.interactions = undefined;
    this.abortAuxThreads(new Error("Codex app-server restarted after timeout"));
    this.client = null;
    try {
      await target.close();
    } finally {
      await this.closeMcpConfig();
    }
  }

  private sendInterrupt(turnId = this.serverTurnId): void {
    const client = this.client;
    const threadId = this.threadId;
    if (!turnId || !threadId || !client) return;
    const graceMs = activeCodexSessionTimings.cancelGraceMs;
    const task = client
      .request(
        "turn/interrupt",
        {
          threadId,
          turnId,
        },
        graceMs > 0 ? graceMs : undefined,
      )
      .then(
        () => undefined,
        async (err) => {
          // A live server returning a JSON-RPC error (e.g. turn already finished)
          // is still responsive; only recycle when the transport/timeout fails.
          if (err instanceof CodexRpcError) return;
          if (this.disposed || this.client !== client) return;
          await this.recycleHungClient(client);
        },
      );
    this.trackPendingInterrupt(task);
  }

  private handleProcessExit(client: CodexClient, code: number | null, stderrTail: string): void {
    if (client !== this.pendingClient && client !== this.client) return;
    if (this.pendingClient === client) {
      this.pendingClient = null;
    }
    if (this.client === client) {
      this.clearModelRetry();
      this.dropTerminals();
      this.mcpStatus?.dispose();
      this.mcpStatus = undefined;
      this.interactions?.clear();
      this.interactions = undefined;
      this.threadId = null;
      this.appliedContextWindow = null;
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.serverRejectsGranularApproval = false;
      this.serverRejectsSkillInput = false;
      this.skillsRefreshPromise = null;
      this.client = null;
      this.lastTotalUsage = null;
      this.abortAuxThreads(new Error(`Codex app-server exited (code ${code ?? "null"})`));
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
    if (method === "skills/changed") {
      if (this.client) this.kickoffSkillsRefresh(this.client, this.currentEmit, true);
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
    if (eventThreadId && this.auxThreads.has(eventThreadId)) {
      this.auxThreads.get(eventThreadId)!.onNotification(method, params);
      return;
    }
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
        if (turn?.status === "completed") {
          if (this.activeTurnFailure && !this.subTurnResolver) {
            this.currentEmit.notice(
              `${this.activeTurnId ?? "turn"}:error`,
              "error",
              this.activeTurnFailure.message,
            );
            this.activeTurnFailure = null;
          }
        } else if (turn?.status === "failed" && turn.error?.message) {
          const classification = this.classifyFailoverIfEligible(turn.error.message);
          if (classification && this.subTurnResolver) {
            this.activeTurnFailure = { message: turn.error.message, classification };
          } else {
            this.currentEmit.notice(
              `${this.activeTurnId ?? "turn"}:error`,
              "error",
              turn.error.message,
            );
          }
        }
        if (this.activeTurnId) {
          const interrupted = turn?.status === "interrupted" || turn?.status === "failed";
          if (this.subTurnResolver) {
            this.completeSubTurn(interrupted);
          } else {
            this.endTurn(this.activeTurnId, interrupted);
          }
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
        if (delta.length > 0) this.turnHadText = true;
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
          const classification = this.classifyFailoverIfEligible(errorObj.message);
          if (classification && this.subTurnResolver) {
            this.activeTurnFailure = { message: errorObj.message, classification };
          } else {
            this.currentEmit.notice(`error:${Date.now()}`, "error", errorObj.message);
          }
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
        this.turnHadToolExecution = true;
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
        this.turnHadToolExecution = true;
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
        this.turnHadToolExecution = true;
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
        if (text) {
          this.turnHadText = true;
          this.appendGoalTranscript("Assistant", text);
        }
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
        const cmdText = typeof merged.command === "string" ? merged.command : "";
        const cmdOut = typeof merged.aggregatedOutput === "string" ? merged.aggregatedOutput : "";
        if (cmdText) {
          const exitCode = typeof merged.exitCode === "number" ? ` (exit ${merged.exitCode})` : "";
          const snippet = cmdOut.trim().slice(-1500);
          const cmdStatus = nonEmptyCodexString(merged.status);
          const succeeded =
            cmdStatus === "completed" ||
            (cmdStatus === undefined && (merged.exitCode === undefined || merged.exitCode === 0));
          this.turnHadToolExecution = true;
          this.turnCompletedSummaries.push(
            succeeded
              ? `Ran command: ${cmdText.slice(0, 160)}${exitCode}`
              : `Interrupted/failed command (not completed): ${cmdText.slice(0, 160)}${exitCode || (cmdStatus ? ` (${cmdStatus})` : "")}`,
          );
          this.appendGoalTranscript(
            "Command",
            snippet ? `${cmdText}${exitCode}\n${snippet}` : `${cmdText}${exitCode}`,
          );
        }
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
          this.turnHadToolExecution = true;
          this.turnCompletedSummaries.push(
            `File change (${change.kind?.type ?? "modify"}): ${change.path}`,
          );
          this.appendGoalTranscript(
            "FileChange",
            `${change.kind?.type ?? "modify"} ${change.path}`,
          );
        }
        return;
      }
      case "mcpToolCall": {
        const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
        this.emitMcpToolCallItem(id, merged, true);
        const server = nonEmptyCodexString(merged.server) ?? "mcp";
        const tool = nonEmptyCodexString(merged.tool) ?? "tool";
        const statusRaw = nonEmptyCodexString(merged.status) ?? "completed";
        const { output } = extractCodexMcpContent(merged.result);
        this.turnHadToolExecution = true;
        this.turnCompletedSummaries.push(
          statusRaw === "completed"
            ? `MCP tool: mcp__${server}__${tool} (completed)`
            : `Interrupted/failed MCP tool (not completed): mcp__${server}__${tool} (${statusRaw})`,
        );
        this.appendGoalTranscript(
          "Tool",
          output
            ? `mcp__${server}__${tool} (${statusRaw}): ${output.slice(-1000)}`
            : `mcp__${server}__${tool} (${statusRaw})`,
        );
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

  private flushSubTurnItems(interrupted: boolean): void {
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
  }

  private recordFinishedServerTurn(): void {
    const serverId = this.serverTurnId;
    this.serverTurnId = null;
    if (!serverId) return;
    this.finishedIds.add(serverId);
    if (this.finishedIds.size > 128) {
      this.finishedIds.delete(this.finishedIds.values().next().value!);
    }
  }

  private completeSubTurn(interrupted: boolean): void {
    this.recordFinishedServerTurn();
    this.flushSubTurnItems(interrupted);
    const resolve = this.subTurnResolver;
    this.subTurnResolver = null;
    resolve?.(interrupted);
  }

  private endTurn(turnId: string, interrupted: boolean): void {
    if (this.activeTurnId !== turnId) return;
    this.recordFinishedServerTurn();
    this.activeTurnId = null;
    this.diffTurn = false;
    this.flushSubTurnItems(interrupted);

    const usage = this.consumeTurnUsage();
    const finishedAt = Date.now();
    this.currentEmit.turnEnded(turnId, {
      interrupted,
      ...(this.turnStartedAt !== null ? { workedMs: finishedAt - this.turnStartedAt } : {}),
      ...(usage ? { usage } : {}),
      finishedAt,
    });
    this.turnStartedAt = null;

    const resolve = this.subTurnResolver;
    this.subTurnResolver = null;
    resolve?.(interrupted);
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

export interface CodexSessionTimings {
  /** Grace window (ms) for `turn/interrupt` before recycling a hung app-server. */
  cancelGraceMs?: number;
}

export const DEFAULT_CODEX_SESSION_TIMINGS: Required<CodexSessionTimings> = Object.freeze({
  cancelGraceMs: 8_000,
});

let activeCodexSessionTimings: Required<CodexSessionTimings> = {
  ...DEFAULT_CODEX_SESSION_TIMINGS,
};

/** Test hook to override Codex cancel grace timings. */
export function setCodexSessionTimingsForTest(overrides?: CodexSessionTimings): void {
  activeCodexSessionTimings = overrides
    ? { ...DEFAULT_CODEX_SESSION_TIMINGS, ...overrides }
    : { ...DEFAULT_CODEX_SESSION_TIMINGS };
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
