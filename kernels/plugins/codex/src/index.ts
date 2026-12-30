import {
  defineKernel,
  formatForeignBriefReminder,
  splitPath,
  type McpActionParams,
  type FileChangeKind,
  type FileOriginal,
  type ForeignBrief,
  type InteractionAnswer,
  type KernelCommand,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelSessionContext,
  type KernelTurn,
  type KernelTask,
  type ModelSettingState,
  type RpcId,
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
  collectHostSecrets,
  defaultModeRequestUserInputLaunchArgs,
  initializeCodex,
  isUnsupportedDefaultModeRequestUserInputError,
  markDefaultModeRequestUserInputArgUnsupported,
  prepareCodexLaunchAuth,
  redactDiagnostics,
  resolveCodexBinary,
  resolveEffectiveCodexHome,
  resolveExtraArgs,
  safeResolveCodexAuthConfig,
  shouldEnableDefaultModeRequestUserInput,
  verifyApiKeyProviderConfig,
} from "./connection.ts";
import { extractAgentMessageDisplay, fileDiff } from "./items.ts";
import {
  commandDisplay,
  renderHistoryTurn,
  type ThreadResult,
  type HistoryTurn,
  type Row,
} from "./history.ts";
import { restoreSwarm, readSwarmTranscript } from "./swarm.ts";
import { CodexActivity } from "./activity.ts";
import { auxiliaryPrompt } from "./auxiliary.ts";
import {
  CodexInteractions,
  matchInFlightMcpElicitationCall,
  matchInFlightMcpItemCall,
  normalizeAsyncQuestions,
  type ActiveMcpTurnContext,
  type InFlightMcpCall,
  type McpElicitationMatchContext,
  type McpItemMatchContext,
} from "./interactions.ts";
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
  readCachedModels,
  saveLastModels,
  type CodexInputModality,
  type CodexModelList,
  type CodexModelUpgradeInfo,
} from "./models.ts";
import {
  assertAccountPoolUsable,
  classifyCodexFailoverError,
  codexAccountStoreFor,
  codexAccountsHandler,
  commitAccountUse,
  exportLocalCodexCredentials,
  formatCodexAccountDisplay,
  mergeSparseRateLimits,
  recordAccountLimited,
  resolveCodexHomeForAccount,
  syncCodexCredentials,
  type CodexAccountChangeEvent,
  type CodexAccountStore,
  type CodexFailoverClassification,
} from "./accounts.ts";
import { codexStatusHooks, invalidateStatusInspection, rateLimitWindows } from "./status.ts";
import { CodexClient, CodexRpcError, type CodexClientCallbacks } from "./client.ts";
import { prepareCodexMcpConfig, type CodexMcpConfig } from "./mcp.ts";
import {
  BAOCODE_CUSTOM_PROVIDER_ID,
  CodexSessionStateStore,
  codexClientRegistry,
  normalizeComparePath,
  type CodexAuthConfig,
  type McpNameMap,
} from "./shared_contracts.ts";
import {
  GOAL_CHECK_SYSTEM,
  GOAL_CHECK_TIMEOUT_MS,
  MAX_GOAL_CHECKS,
  GoalCheckAnswerCollector,
  GoalTokenCounter,
  buildGoalCheckPrompt,
  buildGoalContinuationPrompt,
  buildGoalInitialPrompt,
  buildGoalInstruction,
  extractActiveGoalFromChain,
  extractTranscriptFromChain,
  formatGoalTranscript,
  isIgnoredGoalMessagePhase,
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
  getCachedLocalCodexSkills,
  normalizeSkillPathKey,
  parseSkillsListDetails,
  resolveSkillExtraRoots,
  resolveSlashSkillInvocation,
  scanLocalCodexSkillsAsync,
  type CodexSkillEntry,
  type ResolvedSkillCatalog,
} from "./skills.ts";
import {
  APPROVAL_POLICY_FIELD_PATTERN,
  APPROVALS_REVIEWER_FIELD_PATTERN,
  DEFAULT_CONTEXT_WINDOW,
  DEFAULT_MODE_FEATURE_FIELD_PATTERN,
  GRANULAR_MCP_ONLY_APPROVAL,
  MODEL_CONTEXT_WINDOW_FIELD_PATTERN,
  MODEL_PROVIDER_FIELD_PATTERN,
  RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN,
  SERVICE_TIER_FIELD_PATTERN,
  SLASH_COMMAND_PATTERN,
  UNSUPPORTED_APPROVAL_POLICY_PATTERN,
  UNSUPPORTED_CONFIG_PATTERN,
  UNSUPPORTED_INSTRUCTIONS_PATTERN,
  UNSUPPORTED_ISOLATION_PATTERN,
  UNSUPPORTED_REMOTE_APPROVAL_MODE_PATTERN,
  UNSUPPORTED_SERVICE_TIER_PATTERN,
  UNSUPPORTED_SKILL_INPUT_PATTERN,
  addCodexBreakdown,
  asCodexRecord,
  codexBreakdownKey,
  diffCodexBreakdown,
  extractCodexMcpContent,
  formatWarningNotice,
  isFastServiceTier,
  isGranularApprovalPolicy,
  isUnsupportedRpcMethodError,
  isValidAbsoluteRootPath,
  nonEmptyCodexString,
  normalizeContextSelection,
  normalizeFastSelection,
  parseCodexBreakdown,
  parseContextTokens,
  renderReasoningBuffer,
  toSandboxPolicy,
  zeroCodexBreakdown,
  type CodexApprovalPolicy,
  type CodexFileUpdateChange,
  type CodexTokenBreakdown,
  type CodexTokenCounts,
  type ReasoningBuffer,
  type SandboxMode,
} from "./tokens.ts";
import {
  buildPendingRuleSync,
  deleteRuleFingerprint,
  resolveThreadRules,
  syncThreadRulesWithFallback,
  writeRuleFingerprint,
  type PendingRuleSync,
  type ResolvedThreadRules,
  type RuleFingerprintMeta,
} from "./rules.ts";
import {
  codexCatalog,
  groupThreadItemEntries,
  toSessionRecord,
  type CodexThreadEntry,
} from "./catalog.ts";
import {
  buildFailoverHandoffText,
  checkResumeThreadOwnership,
  handleChatgptAuthTokenRefreshRequest,
  isFullHandoffNote,
  isStaleIncrementalHandoffNote,
} from "./failover.ts";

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

interface QueuedAsyncQuestionBatch {
  dedupeKey: string;
  itemId: string;
  questions: unknown[];
}

class CodexSession implements KernelSession {
  private readonly ctx: KernelSessionContext;
  private client: CodexClient | null = null;
  private pendingClient: CodexClient | null = null;
  private pendingInteractions?: CodexInteractions;
  private pendingConnGeneration = 0;
  private pendingCodexHome?: string;
  private pendingMcpNameMap?: McpNameMap;
  private mcpConfig: CodexMcpConfig | null = null;
  private activeMcpNameMap: McpNameMap | undefined;
  private connectPromise: Promise<CodexClient> | null = null;
  private threadId: string | null = null;
  private resumeId?: string;
  private threadPromise: Promise<string> | null = null;
  private generation = 0;
  private connectionGeneration = 0;
  private readonly queue: QueuedTurn[] = [];
  private running = false;
  private turnIds = new Map<string, string>();
  private readonly turnServerIds = new Map<string, string[]>();
  private readonly turnItemIds = new Map<string, Set<string>>();
  private readonly shownHistoryIds = new Set<string>();
  private readonly extraTurnItems = new Map<string, string>();
  private historyMode?: string;
  private loadedHistory = false;
  private historyCursor?: string;
  private itemsHistoryCursor?: string;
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
    async (req) => {
      const activeClient = this.client;
      if (!activeClient || activeClient.isClosed) return null;
      return activeClient.request<{ url?: string; result?: string }>(
        "thread/images/read",
        req,
        10_000,
      );
    },
  );
  private interactions?: CodexInteractions;
  private mcpStatus?: CodexMcpStatus;
  private readonly mcpOverrides = new Map<string, boolean>();
  private changingMcp?: Promise<unknown>;
  private selectedPermission: string;
  private contextUsed = 0;
  private pendingPlan?: { id: string; text: string };
  private serverCollabMode: "plan" | "default" | "unknown" = "unknown";
  private lastTurnCollabMode: "plan" | "default" | "unknown" = "unknown";
  private modeSelectionEpoch = 0;
  private modeSyncedToServerEpoch = 0;
  private inFlightModeTarget: "plan" | "default" | null = null;
  private liveSettingsChain: Promise<void> = Promise.resolve();
  private activeTurnMode: "agent" | "ask" | "plan" | null = null;
  private activeTurnSandbox: SandboxMode | null = null;
  private resumedCollaborationModel?: string;
  private manualCompact = false;
  private interruptPendingCompact = false;
  private hasServerModels = false;
  private hasCachedModels = false;
  private modelRetryTimer: ReturnType<typeof setTimeout> | null = null;
  private readOnlyTurn = false;
  private diffTurn = false;
  private compactReported = false;
  private readonly edits = new Map<string, Promise<void>>();
  private readonly editHooks = new Set<Promise<void>>();
  private disposed = false;
  private readonly requestedAccountId: string | undefined;
  private hasConnectedOnAccount = false;
  private currentAccountId: string | undefined;
  private clientAccountId: string | undefined;
  private sessionAuthFingerprint: string;
  private clientAuthFingerprint: string | null = null;
  private clientAuthIsApiKey = false;
  private clientCodexHome: string | undefined;
  private pendingAccountSwitch: string | null = null;
  private pendingSwitchHandoff = false;
  private pendingAuthReset = false;
  private accountSwitchPromise: Promise<void> | null = null;
  private authResetPromise: Promise<void> | null = null;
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
  private pendingRuleSync?: PendingRuleSync;
  private pendingMissingRuleText: string | null = null;
  private pendingMissingRuleMeta: RuleFingerprintMeta | null = null;

  private models: KernelOption[] = [...DEFAULT_MODELS];
  private selectedModel: string;
  private explicitModel: boolean;
  private selectedMode: "agent" | "ask" | "plan";
  private selectedEffort: string;
  private effortByModel: Record<string, string> = {};
  private effortOptionsByModel: Record<string, KernelOption[]> = {};
  private selectedContext: string;
  private contextByModel: Record<string, string> = {};
  private selectedFast: "fast" | "ultrafast" | "standard" = "standard";
  private explicitFast = false;
  private fastByModel: Record<string, "fast" | "ultrafast" | "standard"> = {};
  private fastOptionsByModel: Record<string, KernelOption[]> = {};
  private fastWireTierByModel: Record<string, string> = {};
  private serviceTierWireByModel: Record<string, Record<string, string>> = {};
  private defaultServiceTierByModel: Record<string, string> = {};
  private inputModalitiesByModel: Record<string, CodexInputModality[]> = {};
  private upgradeInfoByModel: Record<string, CodexModelUpgradeInfo> = {};
  private hasServerFastMetadata = false;
  private appliedServiceTier: string | null | undefined = undefined;
  private activeTurnAppliedSettings?: {
    model?: string;
    effort?: string;
    serviceTier?: string | null;
  };
  private serverRejectsServiceTier = false;
  private serverRejectsGranularApproval = false;
  private serverRejectsRemoteApprovalMode = false;
  private serverRejectsContextConfig = false;
  private serverRejectsDefaultModeFeatureConfig = false;
  private serverRejectsApprovalsReviewer = false;
  private serverRejectsRuntimeWorkspaceRoots = false;
  private serverRejectsModelProvider = false;
  private serverRejectsThreadSettingsUpdate = false;
  private serverRejectsTurnSettingsUpdate = false;
  private serverRejectsLegacyRollback = false;
  private serverRejectsInjectItems = false;
  private appliedContextWindow: number | null = null;
  private threadHasRollout = false;
  private contextWindow = DEFAULT_CONTEXT_WINDOW;

  private activeTurnId: string | null = null;
  private activeTurnModel: string | null = null;
  private serverTurnId: string | null = null;
  private rpcDispatchingTurnId: string | null = null;
  private awaitingServerTurnIdFor: string | null = null;
  private turnStartedAt: number | null = null;
  private pendingInterrupt: Promise<void> | null = null;
  private subTurnResolver: ((interrupted: boolean) => void) | null = null;
  private lastTotalUsage: CodexTokenBreakdown | null = null;
  private turnBaselineTotal: CodexTokenBreakdown | null = null;
  private turnLatestTotal: CodexTokenBreakdown | null = null;
  private turnLastAccum: CodexTokenBreakdown | null = null;
  private turnPrevTotalKey: string | null = null;
  private outerTurnUsageAccum: CodexTokenBreakdown | null = null;
  private outerTurnReroutedModel: string | null = null;
  private lastRateLimitsSnapshot: Record<string, unknown> | null = null;
  private lastTurnDiff?: string;
  private noticeSeq = 0;
  private readonly sentTurns = new Set<string>();
  private readonly cancelledTurns = new Set<string>();
  private readonly pendingCancelResolvers = new Map<string, () => void>();
  private asyncQuestionQueue: QueuedAsyncQuestionBatch[] = [];
  private readonly seenAsyncQuestionKeys = new Set<string>();
  private asyncQuestionSeq = 0;
  private asyncQuestionAbort: AbortController | null = null;

  private localSkills: CodexSkillEntry[] = [];
  private localSkillsScanPromise: Promise<void> | null = null;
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
  private readonly goalTokenCounter = new GoalTokenCounter();
  private readonly auxThreads = new Map<
    string,
    {
      onNotification: (method: string, params: Record<string, unknown>) => void;
      onAbort: (error: Error) => void;
    }
  >();

  private readonly textLength = new Map<string, number>();
  private readonly reasoningBuffers = new Map<string, ReasoningBuffer>();
  private readonly commandStartedAt = new Map<string, number>();
  private readonly commands = new Map<string, Record<string, unknown>>();
  private readonly commandOutput = new Map<string, string>();
  private readonly mcpToolCalls = new Map<string, Record<string, unknown>>();
  private readonly inFlightMcpCalls = new Map<string, InFlightMcpCall>();
  private readonly planText = new Map<string, string>();
  private readonly disablesBuiltinTools: boolean;
  private currentEmit: SessionEmitter;

  constructor(ctx: KernelSessionContext) {
    this.ctx = ctx;
    this.currentEmit = ctx.emit;
    this.disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
    const auth = this.getAuthConfig();
    const isApiKey = auth.authMode === "apiKey";
    this.sessionAuthFingerprint = auth.configFingerprint;
    this.requestedAccountId = isApiKey ? undefined : nonEmptyCodexString(ctx.accountId);
    this.currentAccountId = isApiKey ? undefined : ctx.accountId;
    const accountCodexHome = isApiKey
      ? auth.isolatedHomeDir
      : resolveCodexHomeForAccount(ctx.host, this.currentAccountId);
    const cachedCatalog = isApiKey
      ? readCachedModels(ctx.host)
      : readCachedModels(ctx.host, {
          accountId: this.currentAccountId,
          codexHome: accountCodexHome,
        });
    this.applyCatalogSnapshot(cachedCatalog, /* fromServer */ false);
    const model = ctx.settings.model || ctx.model;
    this.explicitModel = !!model;
    this.selectedModel = model || cachedCatalog?.defaultModel || this.models[0]!.id;
    const explicitMode = nonEmptyCodexString(ctx.settings.mode);
    this.selectedMode =
      explicitMode === "ask" || explicitMode === "plan" || explicitMode === "agent"
        ? explicitMode
        : ctx.permissionMode === "plan"
          ? "plan"
          : "agent";
    const permission = nonEmptyCodexString(ctx.settings.permission) ?? ctx.permissionMode;
    this.selectedPermission = PERMISSIONS.find((opt) => opt.id === permission)?.id ?? "default";
    const rawEffort = ctx.settings.effort || ctx.effort;
    this.selectedEffort = rawEffort || "medium";
    if (rawEffort) this.effortByModel[this.selectedModel] = this.selectedEffort;
    if (cachedCatalog) {
      this.syncEffortDefaultsFromCatalog(cachedCatalog);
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
    if (cachedCatalog && !this.modelSupportsFast(this.selectedModel, this.selectedFast)) {
      this.selectedFast = "standard";
      if (this.fastByModel[this.selectedModel] && this.fastByModel[this.selectedModel] !== "standard") {
        this.fastByModel[this.selectedModel] = "standard";
      }
    }
    this.contextWindow = this.resolveContextWindow() ?? DEFAULT_CONTEXT_WINDOW;
    this.resumeId = ctx.resume?.id;
    if (!isApiKey) {
      const store = this.getSessionStateStore();
      if (store?.getPendingHandoff(this.sessionStateKey)) {
        this.pendingSwitchHandoff = true;
      }
    }
    const cachedSkills = getCachedLocalCodexSkills({
      cwd: ctx.cwd,
      host: ctx.host,
      accountCodexHome,
    });
    this.localSkills = cachedSkills;
    this.emitInitialState(ctx.emit);
    this.kickoffLocalSkillsScan(accountCodexHome);
    if (typeof ctx.host.onConfigUpdated === "function") {
      this.unsubConfig = ctx.host.onConfigUpdated((update) => {
        if (this.disposed) return;
        const nextHost = {
          ...this.ctx.host,
          config: update.config ?? this.ctx.host.config,
          secrets: update.secrets ?? this.ctx.host.secrets,
          proxyEnv: update.proxyEnv ?? this.ctx.host.proxyEnv,
        };
        const nextAuth = safeResolveCodexAuthConfig(nextHost);
        const activeFingerprint = this.clientAuthFingerprint ?? this.sessionAuthFingerprint;
        const authChanged = nextAuth.configFingerprint !== activeFingerprint;
        if (nextAuth.authMode === "oauth" && !this.unsubAccounts && this.ctx.host.pluginDataDir) {
          this.unsubAccounts = codexAccountStoreFor(this.ctx.host).onAccountChanged((event) => {
            this.handleAccountChanged(event);
          });
        }
        if (authChanged) {
          // Immediately void pending interactions on the previous auth/gateway connection so
          // late answers can NEVER reach gateway A after config switched to gateway B.
          this.pendingAuthReset = true;
          this.interactions?.cancel();
          this.pendingInteractions?.cancel();
          this.goalCheckAbort?.abort(new DOMException("Codex auth/gateway changed", "AbortError"));
          this.asyncQuestionAbort?.abort(
            new DOMException("Codex auth/gateway changed", "AbortError"),
          );
          void this.resetForAuthChange(this.currentEmit).catch(() => {});
          return;
        }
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
    if (!isApiKey && ctx.host.pluginDataDir) {
      this.unsubAccounts = codexAccountStoreFor(ctx.host).onAccountChanged((event) => {
        this.handleAccountChanged(event);
      });
    }
    if (ctx.resume?.id || ctx.sessionId) {
      void this.restoreGoalIfNeeded();
    }
  }

  private getAuthConfig(): CodexAuthConfig {
    return safeResolveCodexAuthConfig(this.ctx.host);
  }

  private isApiKeyMode(): boolean {
    return this.getAuthConfig().authMode === "apiKey";
  }

  private getSessionStateStore(): CodexSessionStateStore | null {
    const dir = this.ctx.host.pluginDataDir?.trim();
    return dir ? new CodexSessionStateStore(dir) : null;
  }

  private get sessionStateKey(): string {
    return this.ctx.sessionId || this.ctx.instanceId;
  }

  private applyCatalogSnapshot(catalog: CodexModelList | undefined, fromServer: boolean): void {
    if (!catalog) return;
    this.models = catalog.models;
    this.effortOptionsByModel = catalog.effortsByModel;
    this.fastOptionsByModel = catalog.fastByModel;
    this.fastWireTierByModel = catalog.fastWireTierByModel;
    this.serviceTierWireByModel = catalog.serviceTierWireByModel ?? {};
    this.defaultServiceTierByModel = catalog.defaultServiceTierByModel ?? {};
    this.inputModalitiesByModel = catalog.inputModalitiesByModel ?? {};
    this.upgradeInfoByModel = catalog.upgradeInfoByModel ?? {};
    this.hasServerFastMetadata = Object.keys(catalog.fastByModel).length > 0;
    if (fromServer) this.hasServerModels = true;
    else this.hasCachedModels = catalog.models.length > 0;
  }

  private syncEffortDefaultsFromCatalog(catalog: CodexModelList): void {
    for (const { id } of catalog.models) {
      const choices = catalog.effortsByModel[id];
      if (choices && !choices.length) {
        delete this.effortByModel[id];
        continue;
      }
      const existing = this.effortByModel[id];
      if (!existing || (choices && !choices.some((item) => item.id === existing))) {
        const fallback = catalog.defaults[id] || choices?.[0]?.id;
        if (fallback) this.effortByModel[id] = fallback;
      }
    }
    this.selectedEffort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
  }

  private hasAuthFingerprintDrift(): boolean {
    const current = this.getAuthConfig().configFingerprint;
    return (
      (this.clientAuthFingerprint !== null && this.clientAuthFingerprint !== current) ||
      this.sessionAuthFingerprint !== current
    );
  }

  private async resetForAuthChange(emit: SessionEmitter): Promise<void> {
    if (this.authResetPromise) {
      await this.authResetPromise;
      if (!this.pendingAuthReset && !this.hasAuthFingerprintDrift()) {
        return;
      }
    }
    const task = (async () => {
      // Synchronously cancel pending interactions and conclude any active turn BEFORE clearing
      // the client or closing the process so bypass callers (mcp/suggestFiles/onConfigUpdated)
      // never leave subTurnDone orphaned, while preserving queued turns for the new gateway.
      this.interactions?.cancel();
      this.pendingInteractions?.cancel();
      this.goalCheckAbort?.abort(new DOMException("Codex auth/gateway changed", "AbortError"));
      this.asyncQuestionAbort?.abort(
        new DOMException("Codex auth/gateway changed", "AbortError"),
      );
      if (this.activeTurnId) {
        this.endTurn(this.activeTurnId, true);
      } else if (this.subTurnResolver) {
        const resolve = this.subTurnResolver;
        this.subTurnResolver = null;
        resolve(true);
      }
      // Clear thread ownership synchronously BEFORE awaiting process shutdown so a
      // concurrent send() can never reuse the previous gateway's threadId.
      this.resetThread();
      await this.recycleClientForFailover();
      if (this.disposed) return;
      const auth = this.getAuthConfig();
      this.sessionAuthFingerprint = auth.configFingerprint;
      this.pendingAuthReset = false;
      if (auth.authMode === "apiKey") {
        this.currentAccountId = undefined;
      }
      this.hasServerModels = false;
      this.hasCachedModels = false;
      this.serverSkills = null;
      this.disabledSkillNames.clear();
      this.disabledSkillPaths.clear();
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.serverRejectsGranularApproval = false;
      this.serverRejectsRemoteApprovalMode = false;
      this.serverRejectsContextConfig = false;
      this.serverRejectsDefaultModeFeatureConfig = false;
      this.serverRejectsApprovalsReviewer = false;
      this.serverRejectsRuntimeWorkspaceRoots = false;
      this.serverRejectsModelProvider = false;
      this.serverRejectsThreadSettingsUpdate = false;
      this.serverRejectsTurnSettingsUpdate = false;
      this.serverRejectsLegacyRollback = false;
      this.serverRejectsInjectItems = false;
      const cached =
        auth.authMode === "apiKey"
          ? readCachedModels(this.ctx.host)
          : readCachedModels(this.ctx.host, {
              accountId: this.currentAccountId,
              codexHome: resolveCodexHomeForAccount(this.ctx.host, this.currentAccountId),
            });
      if (cached) {
        this.applyCatalogSnapshot(cached, false);
        this.syncEffortDefaultsFromCatalog(cached);
        if (!this.explicitModel && cached.defaultModel) {
          this.selectedModel = cached.defaultModel;
        }
      } else {
        this.models = [...DEFAULT_MODELS];
        this.effortOptionsByModel = {};
        this.fastOptionsByModel = {};
        this.fastWireTierByModel = {};
        this.serviceTierWireByModel = {};
        this.hasServerFastMetadata = false;
      }
      emit.state({
        sessionId: null,
        model: { options: this.models, selected: this.selectedModel },
        effort: this.buildEffortState(),
        fast: this.buildFastState(),
      });
      emit.health({ status: "idle" });
    })().finally(() => {
      if (this.authResetPromise === task) this.authResetPromise = null;
    });
    this.authResetPromise = task;
    await task;
  }

  private kickoffLocalSkillsScan(accountCodexHome: string | undefined, force = false): void {
    const promise = scanLocalCodexSkillsAsync({
      cwd: this.ctx.cwd,
      host: this.ctx.host,
      accountCodexHome,
      force,
    })
      .then((skills) => {
        if (this.disposed) return;
        this.localSkills = skills;
        this.emitCommandsIfChanged(this.currentEmit);
      })
      .catch(() => {})
      .finally(() => {
        if (this.localSkillsScanPromise === promise) this.localSkillsScanPromise = null;
      });
    this.localSkillsScanPromise = promise;
  }

  /** Bounded non-blocking await for initial local skill discovery during async session creation. */
  async waitInitialLocalSkills(timeoutMs = 150): Promise<void> {
    const pending = this.localSkillsScanPromise;
    if (!pending) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      await Promise.race([
        pending,
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, timeoutMs);
          timer.unref?.();
        }),
      ]);
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  private resolveMcpDisplayName(codexKey: string): string {
    return (
      this.activeMcpNameMap?.toDisplayName(codexKey) ??
      this.pendingMcpNameMap?.toDisplayName(codexKey) ??
      codexKey
    );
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

  private modelSupportsFast(model: string, mode: "fast" | "ultrafast" | "standard" = "fast"): boolean {
    if (mode === "standard") return true;
    if (!this.hasServerFastMetadata) return !this.hasServerModels && mode === "fast";
    const opts = this.fastOptionsByModel[model];
    if (!opts || opts.length === 0) return false;
    return opts.some((o) => o.id === mode) || (mode === "fast" && opts.length > 0);
  }

  private resolveServiceTierForRequest(): string | null | undefined {
    if (this.serverRejectsServiceTier) return undefined;
    const model = this.selectedModel;
    const mode = this.fastByModel[model] ?? this.selectedFast;
    if (mode !== "standard" && this.modelSupportsFast(model, mode)) {
      return (
        this.serviceTierWireByModel[model]?.[mode] ??
        (mode === "ultrafast" ? "ultrafast" : (this.fastWireTierByModel[model] ?? "fast"))
      );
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
      const message = redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(this.ctx.host),
      );
      emit.health({ status: "failed", message });
    }
  }

  private requestModel(): string | undefined {
    // Fallback picker entries are suggestions. Let the CLI choose its default
    // if it could not give us a catalog and the user has not selected one.
    return this.explicitModel || this.hasServerModels || this.hasCachedModels
      ? this.selectedModel
      : undefined;
  }

  private resolveApprovalsReviewer(): "user" | undefined {
    if (this.serverRejectsApprovalsReviewer) return undefined;
    if (
      this.selectedMode === "ask" ||
      this.selectedMode === "plan" ||
      this.selectedPermission === "default"
    ) {
      return "user";
    }
    return undefined;
  }

  private resolveValidatedWorkspaceRoots(): string[] {
    const raw = [
      ...(this.resolveBrief()?.directories ?? []),
      ...(this.ctx.workspace?.folders ?? []),
      ...(this.ctx.workspace?.reaches ?? []),
    ];
    const seen = new Set<string>();
    const out: string[] = [];
    for (const dir of raw) {
      if (typeof dir !== "string") continue;
      const trimmed = dir.trim();
      if (!trimmed || !isValidAbsoluteRootPath(trimmed)) continue;
      const key = normalizeComparePath(trimmed) || trimmed;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(trimmed);
    }
    return out;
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
        if (this.pendingAuthReset || this.hasAuthFingerprintDrift()) {
          this.pendingAccountSwitch = null;
          this.pendingProxyRelease = false;
          await this.resetForAuthChange(this.currentEmit);
          if (this.disposed) break;
        }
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
      if ((this.pendingAuthReset || this.hasAuthFingerprintDrift()) && !this.disposed && this.queue.length === 0) {
        this.pendingAccountSwitch = null;
        this.pendingProxyRelease = false;
        void this.resetForAuthChange(this.currentEmit).catch(() => {});
      } else if (this.pendingAccountSwitch && !this.disposed && this.queue.length === 0) {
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
    if (this.pendingAuthReset || this.hasAuthFingerprintDrift()) {
      // Never steer a queued message onto the previous auth/gateway client.
      // Abort the old turn first so drainQueue resets auth and runs this turn on the new gateway.
      this.pendingAuthReset = true;
      this.moveQueued(turnId, 0);
      await this.cancel();
      void this.drainQueue();
      return;
    }
    if (!this.isApiKeyMode()) {
      const store = this.getAccountStore();
      if (store && store.accounts.length > 0) {
        let oauthUsable = true;
        try {
          assertAccountPoolUsable(this.ctx.host, this.currentAccountId, this.selectedModel);
        } catch {
          oauthUsable = false;
        }
        if (!oauthUsable || this.pendingAccountSwitch) {
          // Never steer onto a disabled, cooled-down, or superseded OAuth client.
          this.moveQueued(turnId, 0);
          await this.cancel();
          void this.drainQueue();
          return;
        }
      }
    }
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
    const nextPolicy = this.policy(trimmed === "/diff");
    const modeOrSandboxChanged =
      (this.activeTurnMode !== null && this.activeTurnMode !== this.selectedMode) ||
      (this.activeTurnSandbox !== null && this.activeTurnSandbox !== nextPolicy.sandbox);
    if (modeOrSandboxChanged) {
      // Never steer onto an in-flight turn whose collaboration mode or sandbox no longer
      // matches (e.g. user switched from Plan to Agent or changed permission/sandbox).
      this.moveQueued(turnId, 0);
      await this.cancel();
      void this.drainQueue();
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
      this.recordShownItemId(turnId);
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
    return threadTokens + this.goalTokenCounter.total;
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

  private buildTurnInput(
    turn: KernelTurn,
    opts?: {
      reminder?: string | null;
      overrideText?: string;
      includeAttachments?: boolean;
      includeNotes?: boolean;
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
    const includeNotes = opts?.includeNotes !== false;
    const allowSkillResolve = opts?.allowSkillResolve !== false;
    const rawNotes = includeNotes ? (turn.notes ?? []) : [];
    // Preserve all original user/workspace turn.notes; only strip stale incremental Dart handoffs
    // when injecting a fresh full Codex failover handoff.
    const notes = opts?.replaceHandoffNotes
      ? rawNotes.filter((note) => !isStaleIncrementalHandoffNote(note))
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
    for (let attempt = 0; attempt < 7; attempt++) {
      try {
        return (await client.request<{ turn?: { id?: string } }>("turn/start", params)) ?? {};
      } catch (err) {
        if (this.disposed || client.isClosed || this.client !== client) throw err;
        const message = err instanceof Error ? err.message : String(err);
        const hasFallbackInput = Boolean(fallbackInput && !usedFallbackInput);
        const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
        if (
          params.approvalsReviewer !== undefined &&
          APPROVALS_REVIEWER_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsApprovalsReviewer = true;
          delete params.approvalsReviewer;
          continue;
        }
        if (
          params.runtimeWorkspaceRoots !== undefined &&
          RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsRuntimeWorkspaceRoots = true;
          delete params.runtimeWorkspaceRoots;
          continue;
        }
        if (
          params.serviceTier !== undefined &&
          this.isUnsupportedServiceTierError(err, hasFallbackInput || hasGranularApproval)
        ) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected serviceTier; retrying without fast service tier",
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
          );
          params.input = fallbackInput;
          continue;
        }
        if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
          this.serverRejectsGranularApproval = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected granular approvalPolicy; falling back to never",
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
          );
          params.approvalPolicy = "never";
          continue;
        }
        if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
          this.serverRejectsServiceTier = true;
          this.ctx.host.log(
            "warn",
            "Codex turn/start rejected serviceTier; retrying without fast service tier",
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
          );
          delete params.serviceTier;
          continue;
        }
        if (
          params.approvalsReviewer !== undefined &&
          err instanceof CodexRpcError &&
          err.code === -32602
        ) {
          this.serverRejectsApprovalsReviewer = true;
          delete params.approvalsReviewer;
          continue;
        }
        if (
          params.runtimeWorkspaceRoots !== undefined &&
          err instanceof CodexRpcError &&
          err.code === -32602
        ) {
          this.serverRejectsRuntimeWorkspaceRoots = true;
          delete params.runtimeWorkspaceRoots;
          continue;
        }
        throw err;
      }
    }
    return {};
  }

  private getAccountStore(): CodexAccountStore | null {
    if (this.isApiKeyMode()) return null;
    return this.ctx.host.pluginDataDir?.trim() ? codexAccountStoreFor(this.ctx.host) : null;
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
    if (this.disposed || this.isApiKeyMode()) return;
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
          // Never auto-switch away from a disabled slot in manual strategy or on explicit-account sessions;
          // recycle an idle disabled client immediately so the next turn fails closed cleanly.
          if (store.balanceStrategy === "manual" || Boolean(this.requestedAccountId)) {
            if (!this.running && !this.activeTurnId && this.queue.length === 0) {
              void this.recycleClientForFailover()
                .then(() => {
                  if (!this.disposed) this.currentEmit.health({ status: "idle" });
                })
                .catch(() => {});
            }
            return;
          }
          // Non-manual strategy: read-only resolveSelection (never advances rrCursor).
          try {
            const resolved = store.resolveSelection({
              strategy: store.balanceStrategy,
              model: this.selectedModel,
            });
            targetId = resolved.accountId;
          } catch {
            targetId = null;
          }
          if (!targetId) {
            if (!this.running && !this.activeTurnId && this.queue.length === 0) {
              void this.recycleClientForFailover()
                .then(() => {
                  if (!this.disposed) this.currentEmit.health({ status: "idle" });
                })
                .catch(() => {});
            }
            return;
          }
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
      if (this.isApiKeyMode()) return;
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
      const hadHistory = opts.emitSwitchEvent;
      this.threadId = null;
      this.appliedContextWindow = null;
      this.threadHasRollout = false;
      this.resumeId = undefined;
      this.threadPromise = null;
      this.lastTotalUsage = null;
      this.contextUsed = 0;
      this.serverCollabMode = "unknown";
      this.lastTurnCollabMode = "unknown";
      this.inFlightModeTarget = null;
      this.activeTurnMode = null;
      this.activeTurnSandbox = null;
      this.resumedCollaborationModel = undefined;
      this.pendingPlan = undefined;
      this.turnIds.clear();
      this.turnServerIds.clear();
      this.turnItemIds.clear();
      this.shownHistoryIds.clear();
      this.extraTurnItems.clear();
      this.historyMode = undefined;
      this.historyCursor = undefined;
      this.itemsHistoryCursor = undefined;
      this.loadedHistory = false;
      if (this.loadingHistory) {
        this.loadingHistory = false;
        emit.state({ loadingHistory: false, loadingEarlier: false });
      }
      this.briefInjectedThreads.clear();
      this.pendingBriefFallbackThreads.clear();
      this.pendingRuleSync = undefined;
      this.hasServerModels = false;
      this.hasCachedModels = false;
      this.serverSkills = null;
      this.disabledSkillNames.clear();
      this.disabledSkillPaths.clear();
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.serverRejectsGranularApproval = false;
      this.serverRejectsRemoteApprovalMode = false;
      this.serverRejectsContextConfig = false;
      this.serverRejectsDefaultModeFeatureConfig = false;
      this.serverRejectsInjectItems = false;

      this.currentAccountId = targetId;
      if (this.pendingAccountSwitch === targetId) {
        this.pendingAccountSwitch = null;
      }
      if (hadHistory && !this.disposed) {
        this.pendingSwitchHandoff = true;
        this.getSessionStateStore()?.setPendingHandoff(this.sessionStateKey, {
          fromAccountId: prevId ?? null,
          toAccountId: targetId,
          createdAt: Date.now(),
        });
        emit.state({ sessionId: null, canFork: false, hasEarlierHistory: false });
        emit.accountSwitched({
          account: formatCodexAccountDisplay(nextSlot),
          fromAccount: formatCodexAccountDisplay(prevSlot),
          name: "Codex",
          resetThread: true,
        });
        try {
          this.ctx.host.storeNote?.(
            this.ctx.instanceId,
            {
              type: "kernel-session",
              kernelId: "codex",
              remoteSessionId: null,
              syncedUuid: null,
            },
            "note",
          );
        } catch {
          // Best-effort host pointer reset.
        }
      }

      await this.recycleClientForFailover();
      if (this.disposed) return;

      const nextCodexHome = resolveCodexHomeForAccount(this.ctx.host, targetId);
      this.localSkills = getCachedLocalCodexSkills({
        cwd: this.ctx.cwd,
        host: this.ctx.host,
        accountCodexHome: nextCodexHome,
      });
      this.emitCommandsIfChanged(emit);
      this.kickoffLocalSkillsScan(nextCodexHome);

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

  private hasPendingHandoffState(): boolean {
    if (this.isApiKeyMode()) return false;
    if (this.pendingSwitchHandoff) return true;
    const persisted = this.getSessionStateStore()?.getPendingHandoff(this.sessionStateKey);
    if (persisted) {
      this.pendingSwitchHandoff = true;
      return true;
    }
    return false;
  }

  private async syncAccountBeforeTurn(emit: SessionEmitter): Promise<boolean> {
    if (this.isApiKeyMode()) return false;
    if (this.accountSwitchPromise) {
      await this.accountSwitchPromise;
    }
    if (this.disposed) return false;

    const checkPendingHandoff = (switched: boolean): boolean =>
      switched || this.hasPendingHandoffState();

    const verifyCurrentUsable = async (explicitRequestedId?: string): Promise<void> => {
      try {
        const usable = assertAccountPoolUsable(
          this.ctx.host,
          explicitRequestedId ?? this.currentAccountId,
          this.selectedModel,
        );
        if (usable && !this.currentAccountId) {
          this.currentAccountId = usable.id;
        }
      } catch (err) {
        await this.recycleClientForFailover();
        const message = redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(this.ctx.host),
        );
        emit.health({ status: "failed", message });
        throw new Error(message);
      }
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
        await verifyCurrentUsable(targetId);
        return checkPendingHandoff(hadHistory);
      }
    }

    if (!store || store.accounts.length === 0) {
      return checkPendingHandoff(false);
    }

    // If the session was created with an explicit ctx.accountId and has not yet
    // connected on it or been explicitly switched away, never silently redirect
    // to a different slot when that requested account is missing/disabled/signedOut.
    if (
      this.requestedAccountId &&
      !this.hasConnectedOnAccount &&
      this.currentAccountId === this.requestedAccountId
    ) {
      const explicitSlot = store.find(this.requestedAccountId);
      if (
        !explicitSlot ||
        !explicitSlot.enabled ||
        explicitSlot.status === "signedOut" ||
        (store.balanceStrategy === "manual" &&
          !store.isSlotAvailable(explicitSlot, this.selectedModel))
      ) {
        await verifyCurrentUsable(this.requestedAccountId);
      }
    }

    const activeId = store.activeAccountId;
    const current = this.currentAccountId ? store.find(this.currentAccountId) : undefined;

    if (!current || !current.enabled || current.status === "signedOut") {
      if (
        store.balanceStrategy === "manual" ||
        (this.requestedAccountId && this.currentAccountId === this.requestedAccountId)
      ) {
        await verifyCurrentUsable(this.currentAccountId);
      }
      const activeSlot = activeId ? store.find(activeId) : undefined;
      const fallback =
        activeSlot && store.isSlotAvailable(activeSlot, this.selectedModel)
          ? activeSlot
          : (() => {
              try {
                const resolved = store.resolveSelection({
                  strategy: store.balanceStrategy,
                  model: this.selectedModel,
                });
                return resolved.accountId ? store.find(resolved.accountId) : undefined;
              } catch {
                return undefined;
              }
            })();
      if (fallback && fallback.id !== this.currentAccountId) {
        const hadHistory = this.hasConversationHistory();
        await this.switchAccount(fallback.id, {
          emitSwitchEvent: hadHistory,
          inTurnFailover: true,
          emit,
        });
        await verifyCurrentUsable(fallback.id);
        return checkPendingHandoff(hadHistory);
      }
      await verifyCurrentUsable(this.currentAccountId);
      return checkPendingHandoff(false);
    }

    if (store.balanceStrategy === "manual") {
      await verifyCurrentUsable(current.id);
      return checkPendingHandoff(false);
    }

    if (!store.isSlotAvailable(current, this.selectedModel)) {
      const next = store.selectNextAvailable({
        strategy: store.balanceStrategy,
        exclude: [current.id],
        model: this.selectedModel,
      });
      if (next && next.id !== this.currentAccountId) {
        const hadHistory = this.hasConversationHistory();
        await this.switchAccount(next.id, {
          emitSwitchEvent: hadHistory,
          inTurnFailover: true,
          emit,
        });
        await verifyCurrentUsable(next.id);
        return checkPendingHandoff(hadHistory);
      }
      await verifyCurrentUsable(current.id);
    }
    return checkPendingHandoff(false);
  }

  private classifyFailoverIfEligible(message: string): CodexFailoverClassification | null {
    if (this.isApiKeyMode()) return null;
    if (!this.getAccountStore() || !this.currentAccountId) return null;
    return classifyCodexFailoverError(message);
  }

  private recordFailoverError(
    accountId: string | undefined,
    classification: CodexFailoverClassification,
    message: string,
  ): void {
    if (this.isApiKeyMode()) return;
    const store = this.getAccountStore();
    if (!store || !accountId) return;
    const safeMessage = redactDiagnostics(message, collectHostSecrets(this.ctx.host));
    if (classification.kind === "auth") {
      store.markSlotSignedOut(accountId, safeMessage);
      this.ctx.host.reportAccountsUpdated(store.toSnapshot());
    } else {
      const modelKey =
        this.selectedModel && this.selectedModel !== "default" ? this.selectedModel : undefined;
      recordAccountLimited(
        this.ctx.host,
        accountId,
        classification.resetUntilMs,
        modelKey,
        safeMessage,
      );
    }
  }

  private buildFailoverHandoff(
    midTurnProgress: boolean,
    progressSummary: readonly string[],
    currentUserText: string,
  ): Promise<string | null> {
    return buildFailoverHandoffText({
      host: this.ctx.host,
      instanceId: this.ctx.instanceId,
      goalTranscript: this.goalTranscript,
      midTurnProgress,
      progressSummary,
      currentUserText,
    });
  }

  private takeActiveTurnFailure(): {
    message: string;
    classification: CodexFailoverClassification;
  } | null {
    const failure = this.activeTurnFailure;
    this.activeTurnFailure = null;
    return failure;
  }

  private settlePendingCancel(turnId: string): void {
    this.cancelledTurns.delete(turnId);
    const settle = this.pendingCancelResolvers.get(turnId);
    this.pendingCancelResolvers.delete(turnId);
    settle?.();
  }

  private async runTurn(turn: KernelTurn, emit: SessionEmitter): Promise<void> {
    this.currentEmit = emit;
    this.activeTurnId = turn.id;
    if (this.pendingPlan) {
      const prevPlan = this.pendingPlan;
      this.pendingPlan = undefined;
      emit.plan(prevPlan.id, { path: "", text: prevPlan.text, status: "sentBack" });
    }
    this.serverTurnId = null;
    this.activeTurnModel = null;
    this.rpcDispatchingTurnId = null;
    this.awaitingServerTurnIdFor = null;
    this.turnStartedAt = Date.now();
    this.manualCompact = false;
    this.diffTurn = turn.text.trim() === "/diff";
    this.readOnlyTurn = this.diffTurn || this.policy(this.diffTurn).sandbox === "read-only";
    this.activeTurnMode = null;
    this.activeTurnSandbox = null;
    this.compactReported = false;
    this.turnHadText = false;
    this.turnHadToolExecution = false;
    this.turnCompletedSummaries = [];
    this.activeTurnFailure = null;
    this.outerTurnUsageAccum = null;
    this.outerTurnReroutedModel = null;
    this.activeTurnAppliedSettings = undefined;
    this.asyncQuestionQueue = [];
    this.asyncQuestionSeq = 0;
    this.interactions?.cancelAsyncQuestions();

    emit.turnStarted(turn.id);
    this.recordShownItemId(turn.id, turn.id);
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
        if (this.localSkillsScanPromise) {
          await Promise.race([this.localSkillsScanPromise, Bun.sleep(2_500)]);
          if (this.activeTurnId !== turn.id) return;
        }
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

      while (this.pendingInterrupt) {
        const pending = this.pendingInterrupt;
        await pending;
        if (this.activeTurnId !== turn.id || this.disposed) return;
      }

      const triedAccounts = new Set<string>();
      const storeForFailover = this.getAccountStore();
      const maxFailovers = Math.max(0, (storeForFailover?.accounts.length ?? 1) - 1);
      let failoverAttempts = 0;
      let failoverReminder: string | null = null;
      let replaceHandoffNotes = false;
      let handoffPending = switchedBeforeTurn;
      let resumeMidTurn = false;
      let continuationReason: string | null = null;
      let pendingAsyncReply: { seq: number; text: string } | null = null;
      let iteration = 0;
      let recordedIteration = -1;
      const skipGoalCheck = command === "/diff";

      if (
        handoffPending &&
        !(turn.notes ?? []).some((note) => isFullHandoffNote(note))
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
        if (this.activeTurnId !== turn.id || this.disposed || this.isApiKeyMode()) return false;
        const failedId = this.currentAccountId;
        this.recordFailoverError(failedId, classification, message);
        const store = this.getAccountStore();
        if (!store || !failedId || store.balanceStrategy === "manual") return false;
        if (failoverAttempts >= maxFailovers) return false;
        triedAccounts.add(failedId);
        const next = store.selectNextAvailable({
          strategy: store.balanceStrategy,
          exclude: triedAccounts,
          model: this.selectedModel,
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
        handoffPending = true;
        resumeMidTurn = midTurn;
        this.asyncQuestionQueue = [];
        pendingAsyncReply = null;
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
        if (!handoffPending && this.hasPendingHandoffState()) {
          handoffPending = true;
          if (!failoverReminder && !(turn.notes ?? []).some((note) => isFullHandoffNote(note))) {
            failoverReminder = await this.buildFailoverHandoff(
              false,
              [],
              initialPromptOverride ?? turn.text,
            );
            if (this.activeTurnId !== turn.id) return;
            if (failoverReminder) replaceHandoffNotes = true;
          }
        }
        await this.syncThreadRules(client, threadId);
        if (this.activeTurnId !== turn.id) return;

        this.turnBaselineTotal = this.lastTotalUsage ? { ...this.lastTotalUsage } : null;
        this.turnLatestTotal = null;
        this.turnLastAccum = null;
        this.turnPrevTotalKey = null;

        const review =
          !pendingAsyncReply &&
          !this.pendingBriefFallbackThreads.has(threadId) &&
          /^\/review(?:\s+([\s\S]+))?$/.exec(command);
        if (!pendingAsyncReply && (command === "/compact" || review)) {
          if (review && (this.policy().sandbox === "read-only" || this.selectedMode !== "agent")) {
            throw new Error("Switch to Agent mode to run a native review.");
          }
          this.manualCompact = !review;
          this.interruptPendingCompact = false;
          if (this.manualCompact) emit.activity("compacting");
          const reviewMissingRuleReminder =
            review && this.pendingMissingRuleText
              ? `<system-reminder>\n${this.pendingMissingRuleText}\n</system-reminder>`
              : null;
          const reviewTarget = review
            ? reviewMissingRuleReminder
              ? {
                  type: "custom",
                  instructions: review[1]
                    ? `${reviewMissingRuleReminder}\n\n${review[1]}`
                    : `${reviewMissingRuleReminder}\n\nReview the uncommitted changes in this workspace.`,
                }
              : review[1]
                ? { type: "custom", instructions: review[1] }
                : { type: "uncommittedChanges" }
            : null;
          const subTurnDone = new Promise<boolean>((resolve) => {
            this.subTurnResolver = resolve;
          });
          this.rpcDispatchingTurnId = turn.id;
          let result: { turn?: { id?: string } };
          try {
            result = review
              ? await client.request<{ turn?: { id?: string } }>("review/start", {
                  threadId,
                  delivery: "inline",
                  target: reviewTarget,
                })
              : await client.request<{ turn?: { id?: string } }>("thread/compact/start", {
                  threadId,
                });
          } catch (err) {
            this.rpcDispatchingTurnId = null;
            this.awaitingServerTurnIdFor = null;
            this.interruptPendingCompact = false;
            this.settlePendingCancel(turn.id);
            this.subTurnResolver = null;
            throw err;
          }
          this.rpcDispatchingTurnId = null;
          if (reviewMissingRuleReminder) {
            this.commitPendingMissingRuleFingerprint();
          }
          if (result.turn?.id) {
            this.acceptTurnId(turn.id, result.turn.id);
          } else if (this.activeTurnId === turn.id && !this.serverTurnId) {
            this.awaitingServerTurnIdFor = turn.id;
          }
          const subInterrupted = await subTurnDone;
          this.accumulateSubTurnUsage();
          if (this.activeTurnId === turn.id) {
            const failure = this.takeActiveTurnFailure();
            if (subInterrupted && failure) {
              emit.notice(
                `${turn.id}:error`,
                "error",
                redactDiagnostics(failure.message, collectHostSecrets(this.ctx.host)),
              );
            }
            this.endTurn(turn.id, subInterrupted);
          }
          return;
        }

        // If this turn looks like a skill invocation and local/server skills are still
        // loading, wait briefly so skills can resolve cleanly.
        if (
          !pendingAsyncReply &&
          allowSkillResolve &&
          (command.startsWith("/") || command.includes("$"))
        ) {
          if (this.localSkillsScanPromise) {
            await Promise.race([this.localSkillsScanPromise, Bun.sleep(2_500)]);
            if (this.activeTurnId !== turn.id) return;
          }
          if (this.skillsRefreshPromise) {
            await Promise.race([this.skillsRefreshPromise, Bun.sleep(2_500)]);
            if (this.activeTurnId !== turn.id) return;
          }
        }

        let fallbackReminder: string | null = null;
        let usedFallbackBrief = false;
        if (
          this.pendingBriefFallbackThreads.has(threadId) &&
          !this.briefInjectedThreads.has(threadId)
        ) {
          const brief = this.resolveBrief();
          fallbackReminder = brief ? formatForeignBriefReminder(brief) : null;
          usedFallbackBrief = true;
        }

        const missingRuleReminder = this.pendingMissingRuleText
          ? `<system-reminder>\n${this.pendingMissingRuleText}\n</system-reminder>`
          : null;
        const usedMissingRule = missingRuleReminder !== null;

        const goal = this.activeGoal;
        const goalReminder = goal ? buildGoalInstruction(goal.condition) : null;
        const hasFailoverReminder = failoverReminder !== null;
        const combinedReminder =
          [missingRuleReminder, fallbackReminder, failoverReminder, goalReminder]
            .filter(Boolean)
            .join("\n\n") || null;
        const shouldReplaceHandoff = hasFailoverReminder && replaceHandoffNotes;

        const isAsyncContinuation = pendingAsyncReply !== null;
        const activeAsyncReply = pendingAsyncReply;
        const effectiveOverride = isAsyncContinuation
          ? activeAsyncReply!.text
          : resumeMidTurn
            ? "Continue."
            : iteration === 0
              ? initialPromptOverride
              : buildGoalContinuationPrompt(
                  goal!.condition,
                  continuationReason || "The goal is not met yet.",
                );
        const includeAttachments = !isAsyncContinuation && !resumeMidTurn && iteration === 0;
        const includeNotes = !isAsyncContinuation && iteration === 0;
        const allowSkill =
          !isAsyncContinuation && !resumeMidTurn && iteration === 0 && allowSkillResolve;

        const built = this.buildTurnInput(turn, {
          reminder: combinedReminder,
          overrideText: effectiveOverride,
          includeAttachments,
          includeNotes,
          allowSkillResolve: allowSkill,
          replaceHandoffNotes: shouldReplaceHandoff,
        });

        const { sandbox, approvalPolicy } = this.policy(this.diffTurn);
        const effort =
          this.effortOptionsByModel[this.selectedModel]?.length === 0
            ? undefined
            : (this.effortByModel[this.selectedModel] ?? this.selectedEffort);
        this.readOnlyTurn = sandbox === "read-only";
        const requestedModel = this.requestModel();
        const writableRoots = this.resolveValidatedWorkspaceRoots();
        const clientUserMessageId = isAsyncContinuation
          ? `${turn.id}:asyncq:${activeAsyncReply!.seq}`
          : failoverAttempts > 0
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
        const reviewer = this.resolveApprovalsReviewer();
        if (reviewer) params.approvalsReviewer = reviewer;
        if (writableRoots.length > 0 && !this.serverRejectsRuntimeWorkspaceRoots) {
          params.runtimeWorkspaceRoots = writableRoots;
        }
        if (this.ctx.cwd) params.cwd = this.ctx.cwd;
        if (effort && (requestedModel || this.ctx.settings.effort || this.ctx.effort))
          params.effort = effort;
        const desiredServiceTier = this.resolveServiceTierForRequest();
        if (desiredServiceTier !== undefined) {
          params.serviceTier = desiredServiceTier;
        }
        const desiredCollab = this.desiredCollabMode();
        const turnModeEpoch = this.modeSelectionEpoch;
        const turnSelectedMode = this.selectedMode;
        const collabModel = requestedModel ?? this.resumedCollaborationModel ?? this.selectedModel;
        if (
          (desiredCollab === "plan" ||
            desiredCollab !== this.serverCollabMode ||
            desiredCollab !== this.lastTurnCollabMode) &&
          collabModel
        ) {
          params.collaborationMode = {
            mode: desiredCollab,
            settings: {
              model: collabModel,
              reasoning_effort: effort ?? null,
              developer_instructions: null,
            },
          };
        }

        this.activeTurnFailure = null;
        this.activeTurnMode = turnSelectedMode;
        this.activeTurnSandbox = sandbox;
        const requestConnGen = this.connectionGeneration;
        const requestConnAuthFingerprint =
          this.clientAuthFingerprint ?? this.sessionAuthFingerprint;
        const requestConnAccountId = this.clientAccountId ?? this.currentAccountId;
        const requestConnIsApiKey = this.clientAuthIsApiKey;
        const subTurnDone = new Promise<boolean>((resolve) => {
          this.subTurnResolver = resolve;
        });
        this.rpcDispatchingTurnId = turn.id;
        let started: { turn?: { id?: string } };
        try {
          started = await this.startCodexSubTurn(client, params, built.fallbackInput);
        } catch (err) {
          this.rpcDispatchingTurnId = null;
          this.awaitingServerTurnIdFor = null;
          this.settlePendingCancel(turn.id);
          this.subTurnResolver = null;
          const message = err instanceof Error ? err.message : String(err);
          const classified = this.classifyFailoverIfEligible(message);
          if (classified && (await tryFailover(message, classified))) {
            continue;
          }
          throw err;
        }
        this.rpcDispatchingTurnId = null;

        // Commit turn-level handoff, missing-rule fallback, and prompt transcript only after
        // turn/start is confirmed accepted by the server. Bind thread ownership strictly to
        // the snapshotted connection generation & auth fingerprint (never live mutable host config).
        failoverReminder = null;
        replaceHandoffNotes = false;
        resumeMidTurn = false;
        pendingAsyncReply = null;
        const sameConnection =
          this.client === client &&
          this.connectionGeneration === requestConnGen &&
          this.clientAuthFingerprint === requestConnAuthFingerprint;
        const stateStore = this.getSessionStateStore();
        if (sameConnection && requestConnAuthFingerprint) {
          stateStore?.setThreadAuthFingerprint(threadId, requestConnAuthFingerprint);
        }
        if (handoffPending) {
          handoffPending = false;
          this.pendingSwitchHandoff = false;
          stateStore?.clearPendingHandoff(this.sessionStateKey);
          if (sameConnection && !requestConnIsApiKey && requestConnAccountId) {
            stateStore?.setThreadAccount(threadId, requestConnAccountId);
          }
          emit.state({ sessionId: threadId });
        } else if (sameConnection && !requestConnIsApiKey && requestConnAccountId) {
          stateStore?.setThreadAccount(threadId, requestConnAccountId);
        }
        if (usedFallbackBrief) {
          this.pendingBriefFallbackThreads.delete(threadId);
          this.briefInjectedThreads.add(threadId);
        }
        if (usedMissingRule) {
          this.commitPendingMissingRuleFingerprint();
        }
        if (isAsyncContinuation || recordedIteration !== iteration) {
          recordedIteration = iteration;
          this.appendGoalTranscript("User", effectiveOverride ?? turn.text);
        }

        if (params.serviceTier !== undefined) {
          this.appliedServiceTier =
            typeof params.serviceTier === "string" ? params.serviceTier : null;
        }
        const effectiveTurnModel = (requestedModel ?? this.selectedModel).trim();
        this.activeTurnModel = effectiveTurnModel || null;
        this.activeTurnAppliedSettings = {
          model: effectiveTurnModel || this.selectedModel,
          effort,
          serviceTier:
            params.serviceTier === undefined
              ? this.appliedServiceTier
              : typeof params.serviceTier === "string"
                ? params.serviceTier
                : null,
        };
        this.threadHasRollout = true;
        if (params.collaborationMode) {
          this.serverCollabMode = desiredCollab;
          this.lastTurnCollabMode = desiredCollab;
        }
        if (
          desiredCollab === this.serverCollabMode &&
          turnModeEpoch > this.modeSyncedToServerEpoch
        ) {
          this.modeSyncedToServerEpoch = turnModeEpoch;
        }
        if (started.turn?.id) {
          this.acceptTurnId(turn.id, started.turn.id);
        } else if (this.activeTurnId === turn.id && !this.serverTurnId) {
          this.awaitingServerTurnIdFor = turn.id;
        }

        const subInterrupted = await subTurnDone;
        this.accumulateSubTurnUsage();
        if (this.activeTurnId !== turn.id) return;

        const failure = this.takeActiveTurnFailure();
        if (subInterrupted && failure) {
          if (await tryFailover(failure.message, failure.classification)) {
            continue;
          }
          if (this.activeTurnId !== turn.id) return;
          emit.notice(
            `${turn.id}:error`,
            "error",
            redactDiagnostics(failure.message, collectHostSecrets(this.ctx.host)),
          );
          this.endTurn(turn.id, true);
          return;
        }
        if (failure) {
          emit.notice(
            `${turn.id}:error`,
            "error",
            redactDiagnostics(failure.message, collectHostSecrets(this.ctx.host)),
          );
        }

        // Drain async question batches within the same outer host turn (independent of /goal).
        if (
          !subInterrupted &&
          !this.disposed &&
          this.client === client &&
          this.asyncQuestionQueue.length > 0 &&
          this.interactions
        ) {
          const batch = this.asyncQuestionQueue.shift()!;
          const seq = ++this.asyncQuestionSeq;
          const aqAbort = new AbortController();
          this.asyncQuestionAbort = aqAbort;
          let result: { text: string | null; skipped: boolean };
          try {
            result = await this.interactions.promptAsyncQuestions(
              `${turn.id}:${seq}:${batch.itemId}`,
              batch.questions,
              this.ctx.host.locale || "en",
              aqAbort.signal,
            );
          } finally {
            if (this.asyncQuestionAbort === aqAbort) this.asyncQuestionAbort = null;
          }
          if (this.activeTurnId !== turn.id || this.disposed || aqAbort.signal.aborted) {
            this.asyncQuestionQueue = [];
            if (this.activeTurnId === turn.id) this.endTurn(turn.id, true);
            return;
          }
          if (result.skipped || !result.text) {
            this.asyncQuestionQueue = [];
            this.endTurn(turn.id, false);
            return;
          }
          pendingAsyncReply = { seq, text: result.text };
          continue;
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
          const message = redactDiagnostics(
            err instanceof Error ? err.message : String(err),
            collectHostSecrets(this.ctx.host),
          );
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
      const message = redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(this.ctx.host),
      );
      emit.notice(`${turn.id}:error`, "error", message);
      if (this.activeTurnId === turn.id) {
        this.endTurn(turn.id, true);
      }
      return;
    } finally {
      if (this.rpcDispatchingTurnId === turn.id) this.rpcDispatchingTurnId = null;
      if (this.awaitingServerTurnIdFor === turn.id) this.awaitingServerTurnIdFor = null;
    }
  }

  private acceptTurnId(id: string, serverId?: string): void {
    if (!serverId) return;
    if (this.awaitingServerTurnIdFor === id) this.awaitingServerTurnIdFor = null;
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
    if (this.ctx.persist !== false) {
      if (!this.turnIds.has(id)) {
        this.turnIds.set(id, serverId);
        if (this.turnIds.size === 1) this.currentEmit.state({ canFork: true });
      }
      const list = this.turnServerIds.get(id) ?? [];
      if (!list.includes(serverId)) {
        list.push(serverId);
        this.turnServerIds.set(id, list);
      }
    }
    if (this.finishedIds.has(serverId)) return;
    this.serverTurnId = serverId;
  }

  async cancel(): Promise<void> {
    this.pendingInteractions?.cancel();
    const turnId = this.activeTurnId;
    if (!turnId) return;
    this.goalCheckAbort?.abort(new DOMException("Codex goal check cancelled", "AbortError"));
    this.asyncQuestionAbort?.abort(
      new DOMException("Codex async question cancelled", "AbortError"),
    );
    this.asyncQuestionQueue = [];
    this.interactions?.cancelAsyncQuestions();
    const client = this.client;
    const serverTurnId = this.serverTurnId;
    const hasInFlightTurnRpc =
      this.rpcDispatchingTurnId === turnId || this.awaitingServerTurnIdFor === turnId;
    if (!serverTurnId) {
      // Only arm the bounded grace timer when a turn/review/compact RPC was actually
      // dispatched to the server. Early cancellations (during connect/thread/rules/skills/
      // goal-check/async-question) settle immediately with zero 8s stall.
      if (hasInFlightTurnRpc) {
        if (this.manualCompact) {
          // thread/compact/start returns {} without turn.id; remember to interrupt as soon as
          // turn/started arrives so we never wait out the 8s grace timer.
          this.interruptPendingCompact = true;
        }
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
    if (this.disposed || this.pendingAuthReset || this.hasAuthFingerprintDrift()) {
      return;
    }
    if (this.interactions) {
      await this.interactions.answer(requestId, answer);
    }
    if (this.pendingInteractions) {
      await this.pendingInteractions.answer(requestId, answer);
    }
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
        error: redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(this.ctx.host),
        ),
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
    if (this.isApiKeyMode()) {
      this.currentEmit.stats({ limits: [], limitsState: "off" });
      return;
    }
    const client = await this.ensureConnected(this.currentEmit);
    try {
      const result = await client.request("account/rateLimits/read", undefined, 5000);
      if (this.client === client) {
        this.lastRateLimitsSnapshot = mergeSparseRateLimits(this.lastRateLimitsSnapshot, result);
        this.updateLimits(
          asCodexRecord(this.lastRateLimitsSnapshot)?.rateLimits ?? result.rateLimits,
        );
      }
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

  private prependHistory(
    turns: HistoryTurn[],
    cursor?: string | null,
    opts?: { itemsCursor?: string | null; replaceAll?: boolean },
  ) {
    const rawRows: Row[] = [];
    const ids = new Map<string, string>();
    const serverIdsByItem = new Map<string, string[]>();
    for (const turn of turns) {
      const ref = renderHistoryTurn(turn, rawRows);
      if (ref) {
        ids.set(ref.itemId, ref.turnId);
        const list = serverIdsByItem.get(ref.itemId) ?? [];
        if (!list.includes(ref.turnId)) list.push(ref.turnId);
        serverIdsByItem.set(ref.itemId, list);
        for (const extraId of ref.userItemIds) {
          if (extraId !== ref.itemId) this.extraTurnItems.set(extraId, ref.turnId);
        }
      }
    }
    const rows: Row[] = [];
    for (const row of rawRows) {
      if (this.shownHistoryIds.has(row.id)) continue;
      this.shownHistoryIds.add(row.id);
      rows.push(row);
    }
    if (opts?.replaceAll) {
      this.turnIds = new Map(ids);
      this.turnServerIds.clear();
      for (const [k, v] of serverIdsByItem) this.turnServerIds.set(k, v);
    } else {
      // Preserve existing chronological order if a paginated fetch overlaps live turns.
      const merged = new Map<string, string>();
      for (const [key, value] of ids) {
        if (!this.turnIds.has(key)) merged.set(key, value);
      }
      for (const [key, value] of this.turnIds) {
        merged.set(key, value);
      }
      this.turnIds = merged;
      for (const [key, list] of serverIdsByItem) {
        if (!this.turnServerIds.has(key)) {
          this.turnServerIds.set(key, list);
        }
      }
    }
    if (cursor !== undefined) {
      this.historyCursor = cursor ?? undefined;
    }
    if (opts && "itemsCursor" in opts) {
      this.itemsHistoryCursor = opts.itemsCursor ?? undefined;
    }
    if (rows.length && (this.loadedHistory || this.ctx.settings.historyAlreadyShown !== "true"))
      this.currentEmit.historyPrepended(rows);
    this.loadedHistory = true;
    this.currentEmit.state({
      canFork: !!this.turnIds.size,
      hasEarlierHistory: Boolean(this.historyCursor || this.itemsHistoryCursor),
    });
  }

  private recordShownItemId(itemId: string, outerTurnId = this.activeTurnId): void {
    if (!itemId) return;
    this.shownHistoryIds.add(itemId);
    if (outerTurnId) {
      let bucket = this.turnItemIds.get(outerTurnId);
      if (!bucket) {
        bucket = new Set<string>();
        this.turnItemIds.set(outerTurnId, bucket);
      }
      bucket.add(itemId);
    }
  }

  async loadEarlier(): Promise<void> {
    const { client, threadId, historyCursor: cursor, itemsHistoryCursor: itemsCursor } = this;
    if (
      !client ||
      !threadId ||
      this.loadingHistory ||
      (!cursor && !itemsCursor && this.loadedHistory)
    ) {
      return;
    }
    this.loadingHistory = true;
    this.currentEmit.state(
      this.loadedHistory ? { loadingEarlier: true } : { loadingHistory: true },
    );
    try {
      if (cursor || !this.loadedHistory) {
        const page = await client.request<{
          data: HistoryTurn[];
          nextCursor?: string | null;
          itemsBackwardsCursor?: string | null;
        }>(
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
        const nextTurnsCursor = page.nextCursor === cursor ? null : (page.nextCursor ?? null);
        this.prependHistory(page.data.slice().reverse(), nextTurnsCursor, {
          ...(page.itemsBackwardsCursor !== undefined
            ? { itemsCursor: page.itemsBackwardsCursor }
            : {}),
        });
      } else if (itemsCursor) {
        const page = await client.request<{
          data?: Array<{
            turnId?: string;
            item?: Record<string, unknown>;
            startedAtMs?: number | null;
            completedAtMs?: number | null;
          }>;
          nextCursor?: string | null;
        }>(
          "thread/items/list",
          {
            threadId,
            cursor: itemsCursor,
            limit: 30,
            sortDirection: "desc",
          },
          10000,
        );
        if (this.client !== client || threadId !== this.threadId) return;
        const grouped = groupThreadItemEntries((page.data ?? []).slice().reverse());
        const nextItemsCursor = page.nextCursor === itemsCursor ? null : (page.nextCursor ?? null);
        this.prependHistory(grouped, null, { itemsCursor: nextItemsCursor });
      }
    } catch (err) {
      if (this.client === client && threadId === this.threadId) {
        this.currentEmit.notice(
          "codex:history",
          "warning",
          redactDiagnostics(String(err), collectHostSecrets(this.ctx.host)),
        );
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
    const forkConnGen = this.connectionGeneration;
    const forkConnAuthFp = this.clientAuthFingerprint ?? this.sessionAuthFingerprint;
    const forkConnAccountId = this.clientAccountId ?? this.currentAccountId;
    const forkConnIsApiKey = this.clientAuthIsApiKey;
    const forkParams: Record<string, unknown> = {
      threadId,
      beforeTurnId,
      excludeTurns: true,
      ...this.policy(),
    };
    let forked: { thread?: CodexThreadEntry };
    try {
      forked = await client.request<{ thread?: CodexThreadEntry }>("thread/fork", forkParams);
    } catch (err) {
      if (
        err instanceof CodexRpcError &&
        err.code === -32602 &&
        /excludeTurns|exclude_turns|unknown field|unexpected field/i.test(err.message)
      ) {
        delete forkParams.excludeTurns;
        forked = await client.request<{ thread?: CodexThreadEntry }>("thread/fork", forkParams);
      } else {
        throw err;
      }
    }
    const { thread } = forked;
    if (!thread?.id || thread.id === threadId) return null;
    const sameForkConn =
      this.client === client &&
      this.connectionGeneration === forkConnGen &&
      this.clientAuthFingerprint === forkConnAuthFp;
    if (sameForkConn) {
      const stateStore = this.getSessionStateStore();
      if (forkConnAuthFp) {
        stateStore?.setThreadAuthFingerprint(thread.id, forkConnAuthFp);
      }
      if (!forkConnIsApiKey && forkConnAccountId) {
        stateStore?.setThreadAccount(thread.id, forkConnAccountId);
      }
    }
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
    let promptText = "Implement the approved plan:\n" + plan.text;
    // On an existing thread where the plan was drafted, continue directly on that thread.
    // Only call thread/prepareApprovedPlan when starting on a brand-new thread.
    if (!this.threadId && !this.resumeId) {
      try {
        const threadId = await this.ensureThread(this.currentEmit);
        const prepared = await this.client?.request<{ prompt?: string }>(
          "thread/prepareApprovedPlan",
          { threadId, markdown: plan.text },
          10_000,
        );
        if (typeof prepared?.prompt === "string" && prepared.prompt.trim()) {
          promptText = prepared.prompt;
        }
      } catch {
        // Older Codex app-servers do not implement thread/prepareApprovedPlan; use fallback prompt.
      }
    }
    await this.send({ id: crypto.randomUUID(), text: promptText }, this.currentEmit);
  }

  private desiredCollabMode(): "plan" | "default" {
    return this.selectedMode === "plan" ? "plan" : "default";
  }

  private syncLiveSettings(
    kind: string,
    targetModel?: string,
    modeEpoch?: number,
  ): Promise<void> {
    const next = this.liveSettingsChain.then(() =>
      this.syncLiveSettingsNow(kind, targetModel, modeEpoch),
    );
    this.liveSettingsChain = next.catch(() => {});
    return next;
  }

  private async syncLiveSettingsNow(
    kind: string,
    targetModel?: string,
    modeEpoch?: number,
  ): Promise<void> {
    const client = this.client;
    const threadId = this.threadId;
    if (!client || client.isClosed || !threadId) return;
    if (targetModel && targetModel !== this.selectedModel) return;
    if (kind === "mode" && modeEpoch !== undefined && modeEpoch !== this.modeSelectionEpoch) {
      return;
    }

    // In-flight turn: only model, effort, and serviceTier can be updated via turn/settings/update.
    if (this.serverTurnId) {
      if (this.serverRejectsTurnSettingsUpdate) return;
      if (kind !== "model" && kind !== "effort" && kind !== "fast") return;
      const patch: Record<string, unknown> = {
        threadId,
        turnId: this.serverTurnId,
      };
      if (kind === "model") {
        patch.model = this.requestModel() ?? this.selectedModel;
      } else if (kind === "effort") {
        patch.effort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
      } else if (kind === "fast") {
        const tier = this.resolveServiceTierForRequest();
        patch.serviceTier = tier === undefined ? null : tier;
      }
      try {
        const res = await client.request<{ status?: string }>("turn/settings/update", patch, 1_000);
        if (res?.status === "applied") {
          const prev = this.activeTurnAppliedSettings ?? {};
          this.activeTurnAppliedSettings = {
            ...prev,
            ...(kind === "model" ? { model: patch.model as string } : {}),
            ...(kind === "effort" ? { effort: patch.effort as string } : {}),
            ...(kind === "fast"
              ? { serviceTier: (patch.serviceTier as string | null) ?? null }
              : {}),
          };
          if (kind === "model" && typeof patch.model === "string" && patch.model.trim()) {
            this.activeTurnModel = patch.model.trim();
          }
          if (kind === "fast") {
            this.appliedServiceTier = (patch.serviceTier as string | null) ?? null;
          }
        }
      } catch (err) {
        if (isUnsupportedRpcMethodError(err) || (err instanceof CodexRpcError && err.code === -32602)) {
          this.serverRejectsTurnSettingsUpdate = true;
        }
      }
      return;
    }

    // Idle thread: push settings changes via thread/settings/update.
    if (this.activeTurnId || this.serverRejectsThreadSettingsUpdate) return;
    const patch: Record<string, unknown> = { threadId };
    let sentCollabMode: "plan" | "default" | null = null;
    let sentModeEpoch: number | null = null;
    if (kind === "model") {
      patch.model = this.requestModel() ?? this.selectedModel;
      const effort = this.effortByModel[this.selectedModel];
      if (effort) patch.effort = effort;
    } else if (kind === "effort") {
      patch.effort = this.effortByModel[this.selectedModel] ?? this.selectedEffort;
    } else if (kind === "fast") {
      const tier = this.resolveServiceTierForRequest();
      patch.serviceTier = tier === undefined ? null : tier;
    } else if (kind === "mode" || kind === "permission") {
      const { approvalPolicy, sandbox } = this.policy();
      patch.approvalPolicy = approvalPolicy;
      patch.sandboxPolicy = toSandboxPolicy(sandbox, this.resolveValidatedWorkspaceRoots());
      const reviewer = this.resolveApprovalsReviewer();
      if (reviewer) patch.approvalsReviewer = reviewer;
      const shouldSyncCollab =
        kind === "mode" ||
        this.modeSelectionEpoch > this.modeSyncedToServerEpoch ||
        this.desiredCollabMode() !== this.serverCollabMode;
      if (shouldSyncCollab) {
        const collabModel =
          this.requestModel() ?? this.resumedCollaborationModel ?? this.selectedModel;
        if (collabModel) {
          sentCollabMode = this.desiredCollabMode();
          sentModeEpoch = this.modeSelectionEpoch;
          patch.collaborationMode = {
            mode: sentCollabMode,
            settings: {
              model: collabModel,
              reasoning_effort: this.effortByModel[this.selectedModel] ?? this.selectedEffort ?? null,
              developer_instructions: null,
            },
          };
        }
      }
    } else {
      return;
    }

    if (sentCollabMode !== null) {
      this.inFlightModeTarget = sentCollabMode;
    }
    let updated = false;
    try {
      for (let attempt = 0; attempt < 5; attempt++) {
        try {
          await client.request("thread/settings/update", patch, 5_000);
          updated = true;
          break;
        } catch (err) {
          if (this.disposed || client.isClosed || this.client !== client) break;
          const message = err instanceof Error ? err.message : String(err);
          const hasGranularApproval = isGranularApprovalPolicy(patch.approvalPolicy);
          if (err instanceof CodexRpcError && err.code === -32601) {
            this.serverRejectsThreadSettingsUpdate = true;
            break;
          }
          if (
            patch.approvalsReviewer !== undefined &&
            APPROVALS_REVIEWER_FIELD_PATTERN.test(message)
          ) {
            this.serverRejectsApprovalsReviewer = true;
            delete patch.approvalsReviewer;
            continue;
          }
          if (
            patch.serviceTier !== undefined &&
            this.isUnsupportedServiceTierError(err, hasGranularApproval)
          ) {
            this.serverRejectsServiceTier = true;
            delete patch.serviceTier;
            continue;
          }
          if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
            this.serverRejectsGranularApproval = true;
            patch.approvalPolicy = "never";
            continue;
          }
          if (
            patch.approvalsReviewer !== undefined &&
            err instanceof CodexRpcError &&
            err.code === -32602
          ) {
            this.serverRejectsApprovalsReviewer = true;
            delete patch.approvalsReviewer;
            continue;
          }
          break;
        }
      }
      if (updated && !this.disposed && this.client === client && this.threadId === threadId) {
        if (kind === "fast" && "serviceTier" in patch) {
          this.appliedServiceTier = (patch.serviceTier as string | null) ?? null;
        }
        if (sentCollabMode !== null) {
          this.serverCollabMode = sentCollabMode;
          if (sentModeEpoch !== null && sentModeEpoch > this.modeSyncedToServerEpoch) {
            this.modeSyncedToServerEpoch = sentModeEpoch;
          }
        }
      }
    } finally {
      if (sentCollabMode !== null && this.inFlightModeTarget === sentCollabMode) {
        this.inFlightModeTarget = null;
      }
    }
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
      const prevFast = this.fastByModel[id] ?? "standard";
      const nextFast: "fast" | "ultrafast" | "standard" = this.modelSupportsFast(id, prevFast)
        ? prevFast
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
      await this.syncLiveSettings("model");
      return;
    }
    if (kind === "mode") {
      if (id !== "agent" && id !== "ask" && id !== "plan") return;
      this.selectedMode = id;
      const epoch = ++this.modeSelectionEpoch;
      this.currentEmit.state({ mode: { selected: this.selectedMode } });
      await this.syncLiveSettings("mode", undefined, epoch);
      return;
    }
    if (kind === "permission" && PERMISSIONS.some((p) => p.id === id)) {
      this.selectedPermission = id;
      this.currentEmit.state({ permission: { selected: id } });
      await this.syncLiveSettings("permission");
      return;
    }
    if (kind === "effort") {
      if (!model || model === this.selectedModel) this.selectedEffort = id;
      const targetModel = model ?? this.selectedModel;
      if (targetModel) {
        this.effortByModel[targetModel] = id;
      }
      this.currentEmit.state({ effort: this.buildEffortState() });
      await this.syncLiveSettings("effort", targetModel);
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
      const effective: "fast" | "ultrafast" | "standard" =
        normalized !== "standard" && targetModel && !this.modelSupportsFast(targetModel, normalized)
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
      await this.syncLiveSettings("fast", targetModel);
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
      let revertedThreadTurns: HistoryTurn[] | undefined;
      if (this.historyMode === "paginated") {
        const res = await this.client!.request<{
          thread?: { turns?: HistoryTurn[] };
          turnsBackwardsCursor?: string | null;
          itemsBackwardsCursor?: string | null;
        }>("thread/revert", { threadId, beforeTurnId });
        if (res && "turnsBackwardsCursor" in res) {
          this.historyCursor = res.turnsBackwardsCursor ?? undefined;
        }
        if (res && "itemsBackwardsCursor" in res) {
          this.itemsHistoryCursor = res.itemsBackwardsCursor ?? undefined;
        }
        if (Array.isArray(res?.thread?.turns) && res.thread.turns.length > 0) {
          revertedThreadTurns = res.thread.turns;
        }
      } else {
        if (this.serverRejectsLegacyRollback) {
          this.currentEmit.notice(
            "codex:rewind",
            "warning",
            "This Codex server does not support native rewind for legacy threads.",
          );
          return false;
        }
        if (keys.length - index !== params.turns) return false;
        let serverTurnCount = 0;
        for (const id of keys.slice(index)) {
          const subIds = this.turnServerIds.get(id);
          serverTurnCount += subIds && subIds.length > 0 ? subIds.length : 1;
        }
        await this.client!.request("thread/rollback", { threadId, numTurns: serverTurnCount });
      }
      this.lastTotalUsage = null;
      this.contextUsed = 0;
      this.pendingPlan = undefined;
      const removedServerTurnIds = new Set<string>();
      for (const id of keys.slice(index)) {
        const serverId = this.turnIds.get(id);
        if (serverId) removedServerTurnIds.add(serverId);
        for (const subId of this.turnServerIds.get(id) ?? []) {
          removedServerTurnIds.add(subId);
        }
        for (const shownId of this.turnItemIds.get(id) ?? []) {
          this.shownHistoryIds.delete(shownId);
        }
        this.turnItemIds.delete(id);
        this.turnIds.delete(id);
        this.turnServerIds.delete(id);
        this.shownHistoryIds.delete(id);
      }
      for (const [extraId, serverId] of this.extraTurnItems) {
        if (removedServerTurnIds.has(serverId)) {
          this.extraTurnItems.delete(extraId);
          this.shownHistoryIds.delete(extraId);
        }
      }
      if (revertedThreadTurns) {
        // Rebuild local turn anchors from ThreadRevertResponse while keeping shownHistoryIds
        // intact for retained turns so overlapping rows are never duplicated.
        this.prependHistory(revertedThreadTurns, this.historyCursor ?? null, {
          itemsCursor: this.itemsHistoryCursor ?? null,
          replaceAll: true,
        });
      } else {
        this.currentEmit.state({
          canFork: !!this.turnIds.size,
          ...(this.historyMode === "paginated"
            ? { hasEarlierHistory: Boolean(this.historyCursor || this.itemsHistoryCursor) }
            : {}),
        });
      }
    } catch (err) {
      if (this.historyMode !== "paginated" && isUnsupportedRpcMethodError(err)) {
        this.serverRejectsLegacyRollback = true;
        this.currentEmit.notice(
          "codex:rewind",
          "warning",
          "This Codex server does not support native rewind for legacy threads.",
        );
        return false;
      }
      this.ctx.host.log("warn", "Codex rewind failed", {
        error: redactDiagnostics(String(err), collectHostSecrets(this.ctx.host)),
      });
      return false;
    }
    this.currentEmit.rewound({ itemId: params.itemId, index: params.index });
    return true;
  }

  private resetThread(): void {
    this.threadId = null;
    this.pendingSwitchHandoff = false;
    this.getSessionStateStore()?.clearPendingHandoff(this.sessionStateKey);
    this.appliedContextWindow = null;
    this.threadHasRollout = false;
    void this.terminals?.refresh();
    this.resumeId = undefined;
    this.threadPromise = null;
    this.lastTotalUsage = null;
    this.contextUsed = 0;
    this.serverCollabMode = "unknown";
    this.lastTurnCollabMode = "unknown";
    this.inFlightModeTarget = null;
    this.activeTurnMode = null;
    this.activeTurnSandbox = null;
    this.resumedCollaborationModel = undefined;
    this.pendingPlan = undefined;
    this.interruptPendingCompact = false;
    this.turnIds.clear();
    this.turnServerIds.clear();
    this.turnItemIds.clear();
    this.shownHistoryIds.clear();
    this.extraTurnItems.clear();
    this.historyMode = undefined;
    this.historyCursor = undefined;
    this.itemsHistoryCursor = undefined;
    this.loadedHistory = false;
    if (this.loadingHistory) {
      this.loadingHistory = false;
      this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
    }
    this.currentEmit.state({ canFork: false, hasEarlierHistory: false });
    this.briefInjectedThreads.clear();
    this.pendingBriefFallbackThreads.clear();
    this.pendingRuleSync = undefined;
    this.pendingMissingRuleText = null;
    this.pendingMissingRuleMeta = null;
    this.asyncQuestionQueue = [];
    this.interactions?.clear();
    this.inFlightMcpCalls.clear();
    this.reasoningBuffers.clear();
    this.goalTranscript = [];
    this.goalTokenCounter.resetAll();
  }

  async release(): Promise<void> {
    this.resumeId = this.ctx.persist === false ? undefined : (this.threadId ?? this.resumeId);
    if (this.loadingHistory) {
      this.loadingHistory = false;
      this.currentEmit.state({ loadingHistory: false, loadingEarlier: false });
    }
    await this.stopClient();
    this.threadId = null;
    this.serverCollabMode = "unknown";
    this.lastTurnCollabMode = "unknown";
    this.inFlightModeTarget = null;
    this.activeTurnMode = null;
    this.activeTurnSandbox = null;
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

  private threadRules(): ResolvedThreadRules {
    return resolveThreadRules(
      this.resolveBrief(),
      this.ctx.cwd,
      Boolean(this.ctx.host.hostInfo?.isRemote),
    );
  }

  private recordThreadSettings(
    sources: readonly string[] | null | undefined,
    rules: ResolvedThreadRules,
    resumed: boolean,
  ): void {
    this.pendingRuleSync = buildPendingRuleSync({
      sources,
      rules,
      resumed,
      persist: this.ctx.persist !== false,
      pluginDataDir: this.ctx.host.pluginDataDir,
      threadId: this.threadId,
    });
  }

  private async syncThreadRules(client: CodexClient, threadId: string): Promise<void> {
    const pending = this.pendingRuleSync;
    if (!pending) return;
    const outcome = await syncThreadRulesWithFallback({
      client,
      threadId,
      pending,
      serverRejectsInjectItems: this.serverRejectsInjectItems,
      host: this.ctx.host,
    });
    if (outcome.status === "fallback") {
      if (outcome.unsupportedInjectItems) {
        this.serverRejectsInjectItems = true;
      }
      this.pendingMissingRuleText = outcome.fallbackText ?? null;
      this.pendingMissingRuleMeta = outcome.fallbackMeta ?? null;
      return;
    }
    this.pendingRuleSync = undefined;
    this.pendingMissingRuleText = null;
    this.pendingMissingRuleMeta = null;
  }

  private commitPendingMissingRuleFingerprint(): void {
    const meta = this.pendingMissingRuleMeta;
    this.pendingRuleSync = undefined;
    this.pendingMissingRuleText = null;
    this.pendingMissingRuleMeta = null;
    writeRuleFingerprint(this.ctx.host, meta);
  }

  private rollbackContextWindowSelection(emit: SessionEmitter, noticeText: string): void {
    const reverted = this.appliedContextWindow ? String(this.appliedContextWindow) : "default";
    this.selectedContext = reverted;
    if (this.selectedModel) {
      this.contextByModel[this.selectedModel] = reverted;
    }
    this.contextWindow = this.appliedContextWindow ?? DEFAULT_CONTEXT_WINDOW;
    emit.state({
      contextSize: this.buildContextState(),
      contextWindow: this.contextWindow,
    });
    emit.notice("codex:context", "warning", noticeText);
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
      case "applyPatchApproval":
      case "execCommandApproval":
        client.respond(id, { decision: "abort" });
        return;
      case "item/permissions/requestApproval":
        client.respond(id, { permissions: {}, scope: "turn" });
        return;
      case "mcpServer/elicitation/request":
      case "mcpServer/elicitation":
        client.respond(id, { action: "decline", content: null, _meta: null });
        return;
      case "item/tool/requestUserInput":
      case "tool/requestUserInput":
        client.respond(id, { answers: {} });
        return;
      case "item/tool/call":
        client.respond(id, { success: false, contentItems: [] });
        return;
      default:
        client.respondError(id, -32601, "Unsupported auxiliary request");
    }
  }

  private handleChatgptAuthTokenRefresh(
    client: CodexClient,
    id: RpcId,
    params: Record<string, unknown>,
  ): void {
    handleChatgptAuthTokenRefreshRequest({
      client,
      id,
      params,
      isApiKeyMode: this.isApiKeyMode(),
      activeCodexHome: client === this.client ? this.clientCodexHome : this.pendingCodexHome,
      accountStore: this.getAccountStore(),
      currentAccountId: this.currentAccountId,
    });
  }

  private handleServerRequest(
    client: CodexClient,
    id: RpcId,
    method: string,
    params: Record<string, unknown>,
  ): void {
    const isLive = client === this.client;
    const isPending = client === this.pendingClient;
    if (!isLive && !isPending) {
      client.respondError(id, -32601, "No active Codex turn");
      return;
    }
    const reqThreadId =
      nonEmptyCodexString(params.conversationId) ??
      nonEmptyCodexString(params.threadId) ??
      nonEmptyCodexString(params.thread_id);
    if (isLive && reqThreadId && this.auxThreads.has(reqThreadId)) {
      this.declineAuxRequest(client, id, method);
      return;
    }
    if (method === "attestation/generate") {
      client.respondError(id, -32601, "Attestation generation is not supported");
      return;
    }
    if (method === "account/chatgptAuthTokens/refresh") {
      this.handleChatgptAuthTokenRefresh(client, id, params);
      return;
    }
    if (method === "mcpServer/elicitation/request" || method === "mcpServer/elicitation") {
      const targetInteractions = isLive ? this.interactions : this.pendingInteractions;
      if (targetInteractions) {
        targetInteractions.request(id, method, params);
      } else {
        client.respond(id, { action: "cancel", content: null, _meta: null });
      }
      return;
    }
    if (isLive && this.interactions && this.activeTurnId) {
      this.interactions.request(id, method, params);
    } else {
      client.respondError(id, -32601, "No active Codex turn");
    }
  }

  private activeMcpTurnContext(): ActiveMcpTurnContext {
    return {
      activeTurnId: this.activeTurnId,
      threadId: this.threadId,
      serverTurnId: this.serverTurnId,
    };
  }

  private isInFlightMcpItem(req: McpItemMatchContext): boolean {
    return matchInFlightMcpItemCall(this.inFlightMcpCalls, this.activeMcpTurnContext(), req);
  }

  private isInFlightMcpElicitation(matchCtx: McpElicitationMatchContext): boolean {
    return matchInFlightMcpElicitationCall(
      this.inFlightMcpCalls,
      this.activeMcpTurnContext(),
      matchCtx,
      (codexKey) => this.resolveMcpDisplayName(codexKey),
    );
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
    if (this.isApiKeyMode() && !this.serverRejectsModelProvider) {
      baseParams.modelProvider = BAOCODE_CUSTOM_PROVIDER_ID;
    }

    let embeddedSystemPrompt = false;
    let started: { thread?: { id?: string; modelProvider?: string | null }; modelProvider?: string | null } = {};
    for (let attempt = 0; attempt < 4; attempt++) {
      try {
        started =
          (await client.request<{
            thread?: { id?: string; modelProvider?: string | null };
            modelProvider?: string | null;
          }>("thread/start", baseParams, 15_000)) ?? {};
        break;
      } catch (err) {
        if (signal.aborted || this.disposed || client.isClosed || this.client !== client) {
          throw signal.aborted ? cancelled : err;
        }
        const message = err instanceof Error ? err.message : String(err);
        if (
          baseParams.modelProvider !== undefined &&
          MODEL_PROVIDER_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsModelProvider = true;
          delete baseParams.modelProvider;
          continue;
        }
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
    await this.assertVerifiedApiKeyProvider(
      client,
      started.modelProvider ?? started.thread?.modelProvider,
    );

    let checkTurnId: string | undefined;
    const answerCollector = new GoalCheckAnswerCollector();
    this.goalTokenCounter.resetThreadBaseline();
    let settled = false;
    let finish!: (error?: Error) => void;
    const done = new Promise<Error | undefined>((resolve) => {
      finish = (error?: Error) => {
        if (settled) return;
        settled = true;
        resolve(error);
      };
    });

    this.auxThreads.set(checkThreadId, {
      onNotification: (method, event) => {
        const turn = asCodexRecord(event.turn);
        const id = nonEmptyCodexString(event.turnId) ?? nonEmptyCodexString(turn?.id);
        if (checkTurnId && id && id !== checkTurnId) return;
        if (method === "turn/started" && id) checkTurnId = id;
        if (method === "item/started" && asCodexRecord(event.item)) {
          answerCollector.onItemStarted(asCodexRecord(event.item)!);
        } else if (
          method === "item/agentMessage/delta" &&
          typeof event.itemId === "string" &&
          typeof event.delta === "string" &&
          event.delta
        ) {
          answerCollector.onDelta(event.itemId, event.delta);
        } else if (method === "item/completed" && asCodexRecord(event.item)) {
          answerCollector.onItemCompleted(asCodexRecord(event.item)!);
        } else if (method === "thread/tokenUsage/updated") {
          this.goalTokenCounter.record(asCodexRecord(event.tokenUsage));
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
              if (rec) answerCollector.onItemCompleted(rec);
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
      const answer = answerCollector.getAnswer();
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
    this.rpcDispatchingTurnId = null;
    this.awaitingServerTurnIdFor = null;
    this.interruptPendingCompact = false;
    this.threadId = null;
    this.threadPromise = null;
    this.appliedContextWindow = null;
    this.skillsRefreshPromise = null;
    this.serverRejectsSkillInput = false;
    this.serverRejectsInjectItems = false;
    this.goalCheckAbort?.abort(new DOMException("Codex session stopped", "AbortError"));
    this.asyncQuestionAbort?.abort(new DOMException("Codex session stopped", "AbortError"));
    this.asyncQuestionQueue = [];
    this.inFlightMcpCalls.clear();
    this.reasoningBuffers.clear();
    this.abortAuxThreads(new Error("Codex session stopped"));
    this.dropTerminals();
    this.mcpStatus?.dispose();
    this.mcpStatus = undefined;
    this.interactions?.cancel();
    this.interactions = undefined;
    this.pendingInteractions?.cancel();
    this.pendingInteractions = undefined;
    this.pendingConnGeneration = 0;
    this.pendingCodexHome = undefined;
    this.pendingMcpNameMap = undefined;
    this.connectPromise = null;
    this.clientProxyKey = null;
    this.clientAccountId = undefined;
    this.clientAuthFingerprint = null;
    this.clientAuthIsApiKey = false;
    this.clientCodexHome = undefined;
    this.activeMcpNameMap = undefined;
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
    if (this.authResetPromise) {
      await this.authResetPromise;
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (this.accountSwitchPromise) {
      await this.accountSwitchPromise;
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (this.pendingAuthReset || this.hasAuthFingerprintDrift()) {
      await this.resetForAuthChange(emit);
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (
      this.client &&
      !this.client.isClosed &&
      !this.isApiKeyMode() &&
      this.clientAccountId !== this.currentAccountId
    ) {
      await this.recycleClientForFailover();
      if (this.disposed) throw new Error("Codex session disposed");
    }
    if (this.connectPromise) return this.connectPromise;
    if (this.client && !this.client.isClosed) {
      if (!this.isApiKeyMode()) {
        try {
          assertAccountPoolUsable(this.ctx.host, this.currentAccountId, this.selectedModel);
        } catch (err) {
          await this.recycleClientForFailover();
          const message = redactDiagnostics(
            err instanceof Error ? err.message : String(err),
            collectHostSecrets(this.ctx.host),
          );
          emit.health({ status: "failed", message });
          throw new Error(message);
        }
      }
      return this.client;
    }

    const generation = this.generation;
    const authConfig = this.getAuthConfig();
    const isApiKey = authConfig.authMode === "apiKey";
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

      let targetAccountId: string | undefined = isApiKey ? undefined : this.currentAccountId;
      let accountCodexHome: string | undefined;
      const userExtraArgs = resolveExtraArgs(this.ctx.host);

      if (!isApiKey) {
        // Secondary guard: BaoCode runner.js swallows errors from selectAccount and still calls createSession.
        try {
          const usableSlot = assertAccountPoolUsable(
            this.ctx.host,
            targetAccountId,
            this.selectedModel,
          );
          if (usableSlot) {
            targetAccountId = usableSlot.id;
            this.currentAccountId = usableSlot.id;
          }
        } catch (err) {
          const message = redactDiagnostics(
            err instanceof Error ? err.message : String(err),
            collectHostSecrets(this.ctx.host),
          );
          emit.health({ status: "failed", message });
          throw new Error(message);
        }
        accountCodexHome = resolveCodexHomeForAccount(this.ctx.host, targetAccountId, {
          model: this.selectedModel,
        });
        if (targetAccountId && !accountCodexHome) {
          const message = "The selected Codex account is unavailable. Select an account and retry.";
          emit.health({ status: "failed", message });
          throw new Error(message);
        }
      }

      let launch: ReturnType<typeof prepareCodexLaunchAuth>;
      try {
        launch = prepareCodexLaunchAuth(this.ctx.host, {
          codexHome: accountCodexHome,
          extraArgs: userExtraArgs,
        });
      } catch (err) {
        const message = redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(this.ctx.host),
        );
        emit.health({ status: "failed", message });
        throw new Error(message);
      }

      const effectiveCodexHome =
        launch.codexHome ?? accountCodexHome ?? resolveEffectiveCodexHome(this.ctx.host);
      const hostSecrets = [...collectHostSecrets(this.ctx.host), ...launch.extraSecrets];
      const launchProxyKey = JSON.stringify(this.ctx.host.proxyEnv ?? {});
      this.clientProxyKey = launchProxyKey;

      let client: CodexClient | null = null;
      let mcpConfig: CodexMcpConfig | null = null;
      let boundInteractions: CodexInteractions | null = null;
      let initializing = true;

      const buildInteractions = (
        targetClient: CodexClient,
        connGen: number,
      ): CodexInteractions =>
        new CodexInteractions(
          targetClient,
          () => this.currentEmit,
          () =>
            !this.readOnlyTurn &&
            this.policy().sandbox !== "read-only" &&
            this.selectedPermission !== "dontAsk",
          (url) => this.ctx.host.openUrl(url),
          () =>
            !this.diffTurn &&
            !this.readOnlyTurn &&
            this.selectedMode === "agent" &&
            (this.selectedPermission === "bypassPermissions" || this.ctx.approvesAll === true),
          {
            connectionGeneration: connGen,
            isInFlightMcpItem: (req) => this.isInFlightMcpItem(req),
            isInFlightMcpElicitation: (matchCtx) => this.isInFlightMcpElicitation(matchCtx),
            resolveMcpDisplayName: (codexKey) => this.resolveMcpDisplayName(codexKey),
            approvesAll: () =>
              this.selectedPermission === "bypassPermissions" || this.ctx.approvesAll === true,
          },
        );

      const callbacksFor = (ref: () => CodexClient | null): CodexClientCallbacks => ({
        onNotification: (method, params) => {
          const bound = ref();
          if (!bound) return;
          if (this.client === bound) {
            this.handleNotification(method, params);
          } else if (this.pendingClient === bound && method === "serverRequest/resolved") {
            const id = params.requestId;
            if (typeof id === "number" || typeof id === "string") {
              this.pendingInteractions?.resolved(id, this.pendingConnGeneration);
            }
          }
        },
        onRequest: (id, method, params) => {
          const bound = ref();
          if (!bound) return;
          this.handleServerRequest(bound, id, method, params);
        },
        onExit: (code, stderrTail) => {
          if (initializing) return;
          const bound = ref();
          if (bound) this.handleProcessExit(bound, code, stderrTail);
        },
        onLog: (line) => this.ctx.host.log?.("debug", redactDiagnostics(line, hostSecrets)),
      });

      let includeDefaultModeFlag = true;
      for (let attempt = 0; attempt < 3; attempt++) {
        const approveRemoteTools =
          this.disablesBuiltinTools && !this.serverRejectsRemoteApprovalMode;
        const attemptMcpConfig = prepareCodexMcpConfig(this.ctx, {
          approveRemoteTools,
          codexHome: effectiveCodexHome,
        });
        const featureArgs = includeDefaultModeFlag
          ? defaultModeRequestUserInputLaunchArgs(executable, effectiveCodexHome, userExtraArgs)
          : [];
        initializing = true;
        let attemptClient: CodexClient;
        let attemptRef: CodexClient | null = null;
        try {
          attemptClient = await CodexClient.create({
            executable,
            codexHome: effectiveCodexHome,
            // Keep plugin `-c` overrides after `app-server --stdio`, and place managed
            // apiKey `launch.args` AFTER `userExtraArgs` so user args cannot override the
            // isolated `baocode_custom` provider configuration.
            extraArgs: [
              ...attemptMcpConfig.args,
              ...featureArgs,
              ...userExtraArgs,
              ...launch.args,
              ...[...this.mcpOverrides].flatMap(([name, enabled]) => [
                "-c",
                `mcp_servers.${name}.enabled=${enabled}`,
              ]),
            ],
            cwd: this.ctx.cwd,
            env: {
              ...launch.env,
              ...attemptMcpConfig.env,
              ...((this.ctx.sessionId?.trim() || this.ctx.resume?.id?.trim())
                ? {
                    BAOCODE_SESSION_ID:
                      this.ctx.sessionId?.trim() || this.ctx.resume?.id?.trim(),
                  }
                : {}),
            },
            ...callbacksFor(() => attemptRef),
          });
          attemptRef = attemptClient;
        } catch (err) {
          await attemptMcpConfig.close();
          if (!this.disposed && this.generation === generation) {
            const message = redactDiagnostics(
              err instanceof Error ? err.message : String(err),
              hostSecrets,
            );
            emit.health({ status: "failed", message });
          }
          throw err;
        }
        if (this.disposed || this.generation !== generation) {
          await attemptClient.close();
          await attemptMcpConfig.close();
          throw new Error("Codex session disposed");
        }
        const attemptConnGen = ++this.connectionGeneration;
        const attemptInteractions = buildInteractions(attemptClient, attemptConnGen);
        this.pendingClient = attemptClient;
        this.pendingInteractions = attemptInteractions;
        this.pendingConnGeneration = attemptConnGen;
        this.pendingCodexHome = effectiveCodexHome;
        this.pendingMcpNameMap = attemptMcpConfig.nameMap;
        this.mcpConfig = attemptMcpConfig;

        try {
          await initializeCodex(attemptClient, this.ctx.host);
          if (this.disposed || this.pendingClient !== attemptClient) {
            throw new Error("Codex session disposed");
          }
          initializing = false;
          client = attemptClient;
          mcpConfig = attemptMcpConfig;
          boundInteractions = attemptInteractions;
          break;
        } catch (err) {
          initializing = false;
          const stderrTail = attemptClient.stderrTail;
          const diag = `${err instanceof Error ? err.message : String(err)}\n${stderrTail}`;
          if (this.pendingClient === attemptClient) this.pendingClient = null;
          if (this.pendingInteractions === attemptInteractions) {
            this.pendingInteractions = undefined;
            this.pendingConnGeneration = 0;
          }
          this.pendingCodexHome = undefined;
          this.pendingMcpNameMap = undefined;
          attemptInteractions.cancel();
          if (this.client === attemptClient) this.client = null;
          await attemptClient.close();
          await this.closeMcpConfig(attemptMcpConfig);
          if (
            includeDefaultModeFlag &&
            featureArgs.length > 0 &&
            !this.disposed &&
            this.generation === generation &&
            isUnsupportedDefaultModeRequestUserInputError(diag)
          ) {
            includeDefaultModeFlag = false;
            markDefaultModeRequestUserInputArgUnsupported(executable);
            this.ctx.host.log?.(
              "warn",
              "Codex CLI rejected default_mode_request_user_input flag; retrying without it",
              {
                error: redactDiagnostics(diag, hostSecrets).slice(-500),
              },
            );
            continue;
          }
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
                error: redactDiagnostics(diag, hostSecrets).slice(-500),
              },
            );
            continue;
          }
          if (!this.disposed && this.generation === generation) {
            const message = redactDiagnostics(
              err instanceof Error ? err.message : String(err),
              hostSecrets,
            );
            if (stderrTail) {
              this.ctx.host.log?.("warn", "Codex app-server failed to initialize", {
                stderr: redactDiagnostics(stderrTail, hostSecrets).slice(-2000),
              });
            }
            emit.health({ status: "failed", message });
          }
          throw err;
        }
      }

      if (!client || !mcpConfig || !boundInteractions) {
        throw new Error("Codex app-server failed to start");
      }

      this.pendingClient = null;
      this.pendingInteractions = undefined;
      this.pendingConnGeneration = 0;
      this.pendingCodexHome = undefined;
      this.pendingMcpNameMap = undefined;
      const activeClient = client;
      const activeMcpConfig = mcpConfig;
      // Callbacks are already scoped to client identity. A restarted CLI may
      // reuse a turn ID from a previous process.
      this.finishedIds.clear();
      this.client = activeClient;
      this.clientAccountId = isApiKey ? undefined : targetAccountId;
      this.hasConnectedOnAccount = !isApiKey;
      this.sessionAuthFingerprint = authConfig.configFingerprint;
      this.clientAuthFingerprint = authConfig.configFingerprint;
      this.clientAuthIsApiKey = isApiKey;
      this.clientCodexHome = effectiveCodexHome;
      this.activeMcpNameMap = activeMcpConfig.nameMap;

      if (!isApiKey && targetAccountId) {
        commitAccountUse(this.ctx.host, targetAccountId, {
          sessionId: this.sessionStateKey,
          model: this.selectedModel,
        });
      }

      const cleanupBound = async (): Promise<void> => {
        if (this.client === activeClient) {
          this.dropTerminals();
          this.mcpStatus?.dispose();
          this.mcpStatus = undefined;
          this.interactions?.cancel();
          this.interactions = undefined;
          this.client = null;
          this.activeMcpNameMap = undefined;
        }
        await activeClient.close();
        await this.closeMcpConfig(activeMcpConfig);
      };

      try {
        this.terminals = new CodexTerminals(
          activeClient,
          () => this.threadId,
          (tasks) => {
            if (this.client !== activeClient) return;
            this.terminalTasks = tasks;
            this.publishTasks();
          },
        );
        this.interactions = boundInteractions;
        this.mcpStatus = new CodexMcpStatus(
          this.ctx,
          activeClient,
          activeMcpConfig,
          () => this.threadId,
          () => this.currentEmit,
          this.mcpOverrides,
          activeMcpConfig.nameMap,
        );
        void this.mcpStatus.refresh();

        if (this.hasCachedModels) {
          // Serve cached catalog immediately and refresh models asynchronously so ready is not blocked.
          void this.refreshModels(activeClient, emit);
        } else {
          await this.refreshModels(activeClient, emit);
        }
        if (this.disposed || this.client !== activeClient) {
          await cleanupBound();
          throw new Error("Codex session disposed");
        }
        this.kickoffSkillsRefresh(activeClient, emit, false, effectiveCodexHome);
        emit.health({ status: "ready" });
        return activeClient;
      } catch (err) {
        await cleanupBound();
        throw err;
      }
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
      accountCodexHome ??
      this.clientCodexHome ??
      resolveCodexHomeForAccount(this.ctx.host, this.currentAccountId);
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
        this.localSkills = await scanLocalCodexSkillsAsync({
          cwd: this.ctx.cwd,
          host: this.ctx.host,
          accountCodexHome,
          force: true,
        });
      }
      if (this.client !== client || this.disposed) return;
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
    const snapAuth = this.getAuthConfig();
    const snapAuthFingerprint = this.clientAuthFingerprint ?? snapAuth.configFingerprint;
    const snapAccountId = this.clientAccountId ?? this.currentAccountId;
    const snapCodexHome =
      this.clientCodexHome ??
      (snapAuth.authMode === "apiKey"
        ? snapAuth.isolatedHomeDir
        : resolveCodexHomeForAccount(this.ctx.host, snapAccountId));
    const isStaleScope = (): boolean => {
      if (this.client !== client || this.disposed) return true;
      const liveAuth = this.getAuthConfig();
      if (liveAuth.configFingerprint !== snapAuthFingerprint) return true;
      if (snapAuth.authMode !== "apiKey") {
        if (this.currentAccountId !== snapAccountId) return true;
        const liveHome =
          this.clientCodexHome ?? resolveCodexHomeForAccount(this.ctx.host, this.currentAccountId);
        if (normalizeComparePath(liveHome) !== normalizeComparePath(snapCodexHome)) return true;
      }
      return false;
    };
    if (isStaleScope()) return;
    try {
      const catalog = await listModels(client);
      if (isStaleScope()) return;
      if (!catalog.models.length) {
        if (this.hasServerModels) return;
        throw new Error("Codex model/list returned an empty catalog");
      }
      const { models, effortsByModel, fastByModel, fastWireTierByModel, defaults, defaultModel } =
        catalog;
      saveLastModels(
        this.ctx.host,
        catalog,
        snapAuth.authMode === "apiKey"
          ? {
              codexHome: snapCodexHome,
              expectedAuthFingerprint: snapAuthFingerprint,
            }
          : {
              accountId: snapAccountId,
              codexHome: snapCodexHome,
              expectedAuthFingerprint: snapAuthFingerprint,
            },
      );
      if (isStaleScope()) return;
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
      this.hasCachedModels = true;
      this.models = nextModels;
      this.effortOptionsByModel = effortsByModel;
      this.fastOptionsByModel = fastByModel;
      this.fastWireTierByModel = fastWireTierByModel;
      this.serviceTierWireByModel = catalog.serviceTierWireByModel ?? {};
      this.defaultServiceTierByModel = catalog.defaultServiceTierByModel ?? {};
      this.inputModalitiesByModel = catalog.inputModalitiesByModel ?? {};
      this.upgradeInfoByModel = catalog.upgradeInfoByModel ?? {};
      this.hasServerFastMetadata = Object.keys(fastByModel).length > 0;
      if (!keepSelected) this.selectedModel = defaultModel ?? nextModels[0]!.id;
      const requested = this.ctx.settings.effort || this.ctx.effort;
      if (requested && !this.effortByModel[this.selectedModel]) {
        this.effortByModel[this.selectedModel] = requested;
      }
      for (const { id } of nextModels) {
        const cachedFast = this.fastByModel[id];
        if (cachedFast && cachedFast !== "standard" && !this.modelSupportsFast(id, cachedFast)) {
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
      if (
        this.selectedFast !== "standard" &&
        !this.modelSupportsFast(this.selectedModel, this.selectedFast)
      ) {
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
      if (isStaleScope()) return;
      // Older CLIs have no model/list: keep the current options, asking again won't help.
      if (error instanceof CodexRpcError && error.code === -32601) return;
      const delay = getModelRetryDelaysMs()[attempt];
      this.ctx.host.log?.("warn", "Codex session could not load models", {
        error: redactDiagnostics(
          error instanceof Error ? error.message : String(error),
          collectHostSecrets(this.ctx.host),
        ),
        attempt: attempt + 1,
        ...(delay !== undefined ? { retryInMs: delay } : {}),
      });
      if (delay === undefined || client.isClosed) return;
      this.modelRetryTimer = setTimeout(() => {
        this.modelRetryTimer = null;
        if (isStaleScope() || client.isClosed) return;
        void this.refreshModels(client, this.currentEmit, attempt + 1);
      }, delay);
      this.modelRetryTimer.unref?.();
    }
  }

  private async ensureThread(emit: SessionEmitter): Promise<string> {
    const desiredContextWindow = this.serverRejectsContextConfig
      ? this.appliedContextWindow
      : (this.resolveContextWindow() ?? null);
    if (
      this.threadId &&
      !this.serverTurnId &&
      this.ctx.persist !== false &&
      !this.serverRejectsContextConfig &&
      desiredContextWindow !== this.appliedContextWindow
    ) {
      await this.reloadThreadForContext(emit);
    }
    if (this.threadPromise) return this.threadPromise;
    if (this.threadId) return this.threadId;
    const promise = this.openThread(emit).finally(() => {
      if (this.threadPromise === promise) this.threadPromise = null;
    });
    this.threadPromise = promise;
    return promise;
  }

  private async reloadThreadForContext(emit: SessionEmitter): Promise<void> {
    const currentId = this.threadId;
    const client = this.client;
    if (!currentId || !client || client.isClosed) return;
    try {
      await client.request("thread/unsubscribe", { threadId: currentId });
    } catch {
      // Do not falsely mark the requested context window as applied; roll back UI state instead.
      this.rollbackContextWindowSelection(
        emit,
        "Codex could not switch context window on this thread; reverted to previous context size.",
      );
      return;
    }
    if (this.client !== client || this.threadId !== currentId) return;
    this.threadId = null;
    this.threadPromise = null;
    this.appliedContextWindow = null;
    this.resumeId = this.threadHasRollout ? currentId : undefined;
  }

  private buildThreadConfig(targetContextWindow?: number): Record<string, unknown> | undefined {
    const cfg: Record<string, unknown> = {};
    if (targetContextWindow !== undefined && !this.serverRejectsContextConfig) {
      cfg.model_context_window = targetContextWindow;
    }
    if (
      !this.serverRejectsDefaultModeFeatureConfig &&
      shouldEnableDefaultModeRequestUserInput(
        this.clientCodexHome,
        resolveExtraArgs(this.ctx.host),
      )
    ) {
      cfg["features.default_mode_request_user_input"] = true;
    }
    return Object.keys(cfg).length > 0 ? cfg : undefined;
  }

  private handleThreadConfigRejection(
    params: Record<string, unknown>,
    message: string,
    emit: SessionEmitter,
  ): boolean {
    const cfg = asCodexRecord(params.config);
    if (!cfg) return false;
    const hasContext = cfg.model_context_window !== undefined;
    const hasFeature = cfg["features.default_mode_request_user_input"] !== undefined;
    const rejectsWholeConfig =
      /unknown field [`'"]?config[`'"]?|unrecognized field [`'"]?config[`'"]?/i.test(message);
    const rejectsFeature = DEFAULT_MODE_FEATURE_FIELD_PATTERN.test(message);
    const rejectsContext = MODEL_CONTEXT_WINDOW_FIELD_PATTERN.test(message);

    if (hasContext && !rejectsWholeConfig && !rejectsFeature) {
      // Selectively drop ONLY model_context_window while preserving features.default_mode_request_user_input!
      this.serverRejectsContextConfig = true;
      delete cfg.model_context_window;
      if (Object.keys(cfg).length === 0) {
        delete params.config;
      }
      this.rollbackContextWindowSelection(
        emit,
        "Codex rejected the requested context window override; reverted to server default.",
      );
      return true;
    }

    if (hasFeature && rejectsFeature && !rejectsContext && !rejectsWholeConfig) {
      this.serverRejectsDefaultModeFeatureConfig = true;
      delete cfg["features.default_mode_request_user_input"];
      if (Object.keys(cfg).length === 0) {
        delete params.config;
      }
      return true;
    }

    // Wholesale config rejection or fallback after context was already removed.
    if (hasContext) {
      this.serverRejectsContextConfig = true;
      this.rollbackContextWindowSelection(
        emit,
        "Codex rejected the requested context window override; reverted to server default.",
      );
    }
    if (hasFeature) {
      this.serverRejectsDefaultModeFeatureConfig = true;
    }
    delete params.config;
    return true;
  }

  private isUnsupportedConfigError(err: unknown): boolean {
    const message = err instanceof Error ? err.message : String(err);
    if (
      SERVICE_TIER_FIELD_PATTERN.test(message) ||
      APPROVAL_POLICY_FIELD_PATTERN.test(message) ||
      APPROVALS_REVIEWER_FIELD_PATTERN.test(message) ||
      RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN.test(message) ||
      MODEL_PROVIDER_FIELD_PATTERN.test(message)
    ) {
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
    if (syncSelection && !this.explicitFast && isFastServiceTier(tier)) {
      const normalized = normalizeFastSelection(tier);
      if (this.modelSupportsFast(this.selectedModel, normalized)) {
        this.selectedFast = normalized;
        this.fastByModel[this.selectedModel] = normalized;
        emit.state({ fast: this.buildFastState() });
      }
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

  private async assertVerifiedApiKeyProvider(
    client: CodexClient,
    observedModelProvider: unknown,
  ): Promise<void> {
    const auth = this.getAuthConfig();
    if (auth.authMode !== "apiKey") return;
    await verifyApiKeyProviderConfig(client, auth, {
      cwd: this.ctx.cwd,
      observedModelProvider,
    });
  }

  private async openThread(emit: SessionEmitter): Promise<string> {
    const client = await this.ensureConnected(emit);
    const { approvalPolicy, sandbox } = this.policy();
    const targetContextWindow = this.serverRejectsContextConfig
      ? undefined
      : this.resolveContextWindow();
    const targetServiceTier = this.resolveServiceTierForRequest();
    const rules = this.threadRules();
    const reviewer = this.resolveApprovalsReviewer();
    const writableRoots = this.resolveValidatedWorkspaceRoots();
    const currentAuth = this.getAuthConfig();
    const openConnGen = this.connectionGeneration;
    const openConnAuthFp = this.clientAuthFingerprint ?? currentAuth.configFingerprint;
    const openConnAccountId = this.clientAccountId ?? this.currentAccountId;
    const isApiKey = this.clientAuthIsApiKey || currentAuth.authMode === "apiKey";
    const stateStore = this.getSessionStateStore();

    const ownership = checkResumeThreadOwnership({
      resumeId: this.resumeId,
      isApiKey,
      openConnAuthFp,
      sessionAuthFingerprint: this.sessionAuthFingerprint,
      currentAccountId: this.currentAccountId,
      stateStore,
      host: this.ctx.host,
    });
    const resumeId = ownership.resumeId;
    if (!resumeId && this.resumeId) {
      this.resumeId = undefined;
      if (ownership.crossAccountOwner && this.currentAccountId) {
        this.pendingSwitchHandoff = true;
        stateStore?.setPendingHandoff(this.sessionStateKey, {
          fromAccountId: ownership.crossAccountOwner,
          toAccountId: this.currentAccountId,
          createdAt: Date.now(),
        });
      }
    }

    type ExtendedThreadResult = ThreadResult & {
      modelProvider?: string | null;
      instructionSources?: string[] | null;
      itemsBackwardsCursor?: string | null;
      collaborationMode?: {
        mode?: string;
        settings?: { model?: string; reasoning_effort?: string | null };
      } | null;
    };

    if (resumeId) {
      const params: Record<string, unknown> = {
        threadId: resumeId,
        // The catalog default need not be the model used by this thread.
        model: this.explicitModel ? this.selectedModel : undefined,
        excludeTurns: true,
        approvalPolicy,
        sandbox,
      };
      if (this.ctx.cwd) params.cwd = this.ctx.cwd;
      if (reviewer) params.approvalsReviewer = reviewer;
      if (writableRoots.length > 0 && !this.serverRejectsRuntimeWorkspaceRoots) {
        params.runtimeWorkspaceRoots = writableRoots;
      }
      if (isApiKey && !this.serverRejectsModelProvider) {
        params.modelProvider = BAOCODE_CUSTOM_PROVIDER_ID;
      }
      const cfg = this.buildThreadConfig(targetContextWindow);
      if (cfg) params.config = cfg;
      if (targetServiceTier !== undefined) {
        params.serviceTier = targetServiceTier;
      }
      try {
        let res: ExtendedThreadResult = {};
        for (let attempt = 0; attempt < 9; attempt++) {
          try {
            res = (await client.request<ExtendedThreadResult>("thread/resume", params)) ?? {};
            break;
          } catch (err) {
            if (this.disposed || client.isClosed || this.client !== client) throw err;
            const message = err instanceof Error ? err.message : String(err);
            const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
            if (
              params.approvalsReviewer !== undefined &&
              APPROVALS_REVIEWER_FIELD_PATTERN.test(message)
            ) {
              this.serverRejectsApprovalsReviewer = true;
              delete params.approvalsReviewer;
              continue;
            }
            if (
              params.runtimeWorkspaceRoots !== undefined &&
              RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN.test(message)
            ) {
              this.serverRejectsRuntimeWorkspaceRoots = true;
              delete params.runtimeWorkspaceRoots;
              continue;
            }
            if (
              params.modelProvider !== undefined &&
              MODEL_PROVIDER_FIELD_PATTERN.test(message)
            ) {
              this.serverRejectsModelProvider = true;
              delete params.modelProvider;
              continue;
            }
            if (
              params.excludeTurns &&
              err instanceof CodexRpcError &&
              err.code === -32602 &&
              /excludeTurns|exclude_turns|unknown field|unexpected field/i.test(message)
            ) {
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected excludeTurns; retrying without it",
                { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
                { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
                { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
              );
              params.approvalPolicy = "never";
              continue;
            }
            if (params.config && this.isUnsupportedConfigError(err)) {
              this.ctx.host.log(
                "warn",
                "Codex thread/resume rejected config override; adjusting config and retrying",
                { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
              );
              if (this.handleThreadConfigRejection(params, message, emit)) continue;
            }
            if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
              this.serverRejectsGranularApproval = true;
              params.approvalPolicy = "never";
              continue;
            }
            if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
              this.serverRejectsServiceTier = true;
              delete params.serviceTier;
              continue;
            }
            if (params.runtimeWorkspaceRoots !== undefined && err instanceof CodexRpcError && err.code === -32602) {
              this.serverRejectsRuntimeWorkspaceRoots = true;
              delete params.runtimeWorkspaceRoots;
              continue;
            }
            if (params.approvalsReviewer !== undefined && err instanceof CodexRpcError && err.code === -32602) {
              this.serverRejectsApprovalsReviewer = true;
              delete params.approvalsReviewer;
              continue;
            }
            if (params.modelProvider !== undefined && err instanceof CodexRpcError && err.code === -32602) {
              this.serverRejectsModelProvider = true;
              delete params.modelProvider;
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
        await this.assertVerifiedApiKeyProvider(
          client,
          res.modelProvider ?? (res.thread as { modelProvider?: unknown } | undefined)?.modelProvider,
        );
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
        this.resumedCollaborationModel = nonEmptyCodexString(res.collaborationMode?.settings?.model);
        this.threadId = res.thread?.id ?? resumeId;
        // Codex can retain Plan across processes. Older servers may omit the
        // mode on resume, so track explicit server state (falling back to "unknown").
        const resumedCollabMode = nonEmptyCodexString(res.collaborationMode?.mode);
        this.serverCollabMode =
          resumedCollabMode === "plan" || resumedCollabMode === "default"
            ? resumedCollabMode
            : "unknown";
        this.lastTurnCollabMode = this.serverCollabMode;
        if (this.serverCollabMode === this.desiredCollabMode()) {
          this.modeSyncedToServerEpoch = this.modeSelectionEpoch;
        }
        this.historyMode = res.thread?.historyMode;
        // The shared chat replays BaoCode's SessionStore itself. Direct
        // catalog sessions need the persisted Codex history, exactly once.
        if (!this.ctx.sessionId && !this.loadedHistory) {
          this.historyCursor = res.turnsBackwardsCursor ?? undefined;
          this.itemsHistoryCursor = res.itemsBackwardsCursor ?? undefined;
          if (res.thread?.turns?.length) this.prependHistory(res.thread.turns, this.historyCursor);
          else if (this.historyMode === "paginated" || this.historyCursor) await this.loadEarlier();
          if (client !== this.client) throw Error("Codex session released");
        }
        const appliedCfg = asCodexRecord(params.config);
        this.appliedContextWindow =
          typeof appliedCfg?.model_context_window === "number"
            ? appliedCfg.model_context_window
            : null;
        this.recordThreadSettings(res.instructionSources, rules, true);
        this.threadHasRollout = true;
        void this.terminals?.refresh();
        void this.mcpStatus?.refresh();
        this.briefInjectedThreads.add(this.threadId);
        if (
          this.client === client &&
          this.connectionGeneration === openConnGen &&
          this.clientAuthFingerprint === openConnAuthFp
        ) {
          stateStore?.setThreadAuthFingerprint(this.threadId, openConnAuthFp);
          if (!isApiKey && openConnAccountId) {
            stateStore?.setThreadAccount(this.threadId, openConnAccountId);
          }
        }
        if (!this.hasPendingHandoffState()) {
          emit.state({ sessionId: this.threadId });
        }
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
          error: redactDiagnostics(
            err instanceof Error ? err.message : String(err),
            collectHostSecrets(this.ctx.host),
          ),
        });
      }
    }

    const params: Record<string, unknown> = {
      model: this.requestModel(),
      approvalPolicy,
      sandbox,
    };
    if (this.ctx.cwd) params.cwd = this.ctx.cwd;
    if (reviewer) params.approvalsReviewer = reviewer;
    if (writableRoots.length > 0 && !this.serverRejectsRuntimeWorkspaceRoots) {
      params.runtimeWorkspaceRoots = writableRoots;
    }
    if (isApiKey && !this.serverRejectsModelProvider) {
      params.modelProvider = BAOCODE_CUSTOM_PROVIDER_ID;
    }
    const cfg = this.buildThreadConfig(targetContextWindow);
    if (cfg) params.config = cfg;
    if (targetServiceTier !== undefined) {
      params.serviceTier = targetServiceTier;
    }

    if (this.ctx.persist === false) params.ephemeral = true;
    let usedNativeBrief = false;
    let needsFallbackReminder = false;
    if (rules.body) {
      if (rules.ownPrompt) {
        params.baseInstructions = rules.body;
      } else {
        params.developerInstructions = rules.body;
      }
      usedNativeBrief = true;
    }

    let started: ExtendedThreadResult = {};
    for (let attempt = 0; attempt < 9; attempt++) {
      try {
        started = (await client.request<ExtendedThreadResult>("thread/start", params)) ?? {};
        break;
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        if (this.disposed || client.isClosed) throw err;
        const hasGranularApproval = isGranularApprovalPolicy(params.approvalPolicy);
        if (
          params.approvalsReviewer !== undefined &&
          APPROVALS_REVIEWER_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsApprovalsReviewer = true;
          delete params.approvalsReviewer;
          continue;
        }
        if (
          params.runtimeWorkspaceRoots !== undefined &&
          RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsRuntimeWorkspaceRoots = true;
          delete params.runtimeWorkspaceRoots;
          continue;
        }
        if (
          params.modelProvider !== undefined &&
          MODEL_PROVIDER_FIELD_PATTERN.test(message)
        ) {
          this.serverRejectsModelProvider = true;
          delete params.modelProvider;
          continue;
        }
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
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
          );
          params.approvalPolicy = "never";
          continue;
        }
        if (usedNativeBrief && UNSUPPORTED_INSTRUCTIONS_PATTERN.test(message)) {
          this.ctx.host.log(
            "warn",
            "Codex thread/start rejected instructions field; falling back to first-turn reminder",
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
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
            "Codex thread/start rejected config override; adjusting config and retrying",
            { error: redactDiagnostics(message, collectHostSecrets(this.ctx.host)) },
          );
          if (this.handleThreadConfigRejection(params, message, emit)) continue;
        }
        if (hasGranularApproval && this.isUnsupportedGranularApprovalError(err)) {
          this.serverRejectsGranularApproval = true;
          params.approvalPolicy = "never";
          continue;
        }
        if (params.serviceTier !== undefined && this.isUnsupportedServiceTierError(err)) {
          this.serverRejectsServiceTier = true;
          delete params.serviceTier;
          continue;
        }
        if (params.runtimeWorkspaceRoots !== undefined && err instanceof CodexRpcError && err.code === -32602) {
          this.serverRejectsRuntimeWorkspaceRoots = true;
          delete params.runtimeWorkspaceRoots;
          continue;
        }
        if (params.approvalsReviewer !== undefined && err instanceof CodexRpcError && err.code === -32602) {
          this.serverRejectsApprovalsReviewer = true;
          delete params.approvalsReviewer;
          continue;
        }
        if (params.modelProvider !== undefined && err instanceof CodexRpcError && err.code === -32602) {
          this.serverRejectsModelProvider = true;
          delete params.modelProvider;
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
    await this.assertVerifiedApiKeyProvider(
      client,
      started.modelProvider ??
        (started.thread as { modelProvider?: unknown } | undefined)?.modelProvider,
    );
    if (this.client !== client) throw new Error("Codex session released");
    this.captureNativeModel(started.model, emit);
    this.captureNativeServiceTier(
      started.serviceTier !== undefined ? started.serviceTier : params.serviceTier,
      emit,
    );
    this.threadId = id;
    const startedCollabMode = nonEmptyCodexString(started.collaborationMode?.mode);
    this.serverCollabMode =
      startedCollabMode === "plan" || startedCollabMode === "default"
        ? startedCollabMode
        : "default";
    this.lastTurnCollabMode = this.serverCollabMode;
    if (this.serverCollabMode === this.desiredCollabMode()) {
      this.modeSyncedToServerEpoch = this.modeSelectionEpoch;
    }
    this.resumedCollaborationModel = undefined;
    this.historyMode = started.thread?.historyMode;
    this.loadedHistory = true;
    const appliedCfg = asCodexRecord(params.config);
    this.appliedContextWindow =
      typeof appliedCfg?.model_context_window === "number"
        ? appliedCfg.model_context_window
        : null;
    this.threadHasRollout = false;
    this.resumeId = this.ctx.persist === false ? undefined : id;
    void this.mcpStatus?.refresh();
    this.lastTotalUsage = zeroCodexBreakdown();
    if (usedNativeBrief) {
      this.briefInjectedThreads.add(id);
      this.recordThreadSettings(started.instructionSources, rules, false);
    } else if (needsFallbackReminder) {
      this.pendingBriefFallbackThreads.add(id);
      this.pendingRuleSync = undefined;
    } else {
      this.recordThreadSettings(started.instructionSources, rules, false);
    }
    // Defer thread ownership & sessionId announcement when a cross-account handoff is still unconfirmed.
    if (!this.hasPendingHandoffState()) {
      if (
        this.client === client &&
        this.connectionGeneration === openConnGen &&
        this.clientAuthFingerprint === openConnAuthFp
      ) {
        stateStore?.setThreadAuthFingerprint(id, openConnAuthFp);
        if (!isApiKey && openConnAccountId) {
          stateStore?.setThreadAccount(id, openConnAccountId);
        }
      }
      emit.state({ sessionId: id });
    }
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
    const hadActiveTurnOnTarget =
      this.activeTurnId !== null &&
      (this.subTurnResolver !== null ||
        this.serverTurnId !== null ||
        this.rpcDispatchingTurnId === this.activeTurnId ||
        this.awaitingServerTurnIdFor === this.activeTurnId);
    this.threadId = null;
    this.threadPromise = null;
    this.connectPromise = null;
    this.skillsRefreshPromise = null;
    this.rpcDispatchingTurnId = null;
    this.awaitingServerTurnIdFor = null;
    this.interruptPendingCompact = false;
    this.serverRejectsServiceTier = false;
    this.serverRejectsGranularApproval = false;
    this.serverRejectsSkillInput = false;
    this.serverRejectsContextConfig = false;
    this.serverRejectsDefaultModeFeatureConfig = false;
    this.serverRejectsApprovalsReviewer = false;
    this.serverRejectsRuntimeWorkspaceRoots = false;
    this.serverRejectsModelProvider = false;
    this.serverRejectsThreadSettingsUpdate = false;
    this.serverRejectsTurnSettingsUpdate = false;
    this.serverRejectsLegacyRollback = false;
    this.serverRejectsInjectItems = false;
    this.serverCollabMode = "unknown";
    this.lastTurnCollabMode = "unknown";
    this.inFlightModeTarget = null;
    this.activeTurnMode = null;
    this.activeTurnSandbox = null;
    this.appliedContextWindow = null;
    this.appliedServiceTier = undefined;
    this.lastTotalUsage = null;
    this.clientAuthFingerprint = null;
    this.clientAuthIsApiKey = false;
    this.clientCodexHome = undefined;
    this.activeMcpNameMap = undefined;
    this.inFlightMcpCalls.clear();
    this.reasoningBuffers.clear();
    this.asyncQuestionQueue = [];
    this.dropTerminals();
    this.mcpStatus?.dispose();
    this.mcpStatus = undefined;
    this.interactions?.cancel();
    this.interactions = undefined;
    this.pendingInteractions?.cancel();
    this.pendingInteractions = undefined;
    this.pendingConnGeneration = 0;
    this.pendingCodexHome = undefined;
    this.pendingMcpNameMap = undefined;
    this.abortAuxThreads(new Error("Codex app-server restarted after timeout"));
    this.client = null;
    if (hadActiveTurnOnTarget && this.activeTurnId) {
      this.goalCheckAbort?.abort(new DOMException("Codex app-server restarted after timeout", "AbortError"));
      this.asyncQuestionAbort?.abort(
        new DOMException("Codex app-server restarted after timeout", "AbortError"),
      );
      this.endTurn(this.activeTurnId, true);
    } else if (this.subTurnResolver) {
      const resolve = this.subTurnResolver;
      this.subTurnResolver = null;
      resolve(true);
    }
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
    const isMaintenance = /\bmaintenance\b/i.test(stderrTail);
    const exitMessage = isMaintenance
      ? "Codex app-server stopped for maintenance."
      : `Codex app-server exited (code ${code ?? "null"})`;
    if (this.pendingClient === client) {
      this.pendingClient = null;
      this.pendingInteractions?.cancel();
      this.pendingInteractions = undefined;
      this.pendingConnGeneration = 0;
      this.pendingCodexHome = undefined;
      this.pendingMcpNameMap = undefined;
    }
    if (this.client === client) {
      this.clearModelRetry();
      this.clearPendingCancelResolvers();
      this.dropTerminals();
      this.mcpStatus?.dispose();
      this.mcpStatus = undefined;
      this.interactions?.cancel();
      this.interactions = undefined;
      this.goalCheckAbort?.abort(new DOMException(exitMessage, "AbortError"));
      this.asyncQuestionAbort?.abort(new DOMException(exitMessage, "AbortError"));
      this.threadId = null;
      this.threadPromise = null;
      this.serverCollabMode = "unknown";
      this.lastTurnCollabMode = "unknown";
      this.inFlightModeTarget = null;
      this.activeTurnMode = null;
      this.activeTurnSandbox = null;
      this.appliedContextWindow = null;
      this.appliedServiceTier = undefined;
      this.serverRejectsServiceTier = false;
      this.serverRejectsGranularApproval = false;
      this.serverRejectsSkillInput = false;
      this.serverRejectsContextConfig = false;
      this.serverRejectsDefaultModeFeatureConfig = false;
      this.serverRejectsApprovalsReviewer = false;
      this.serverRejectsRuntimeWorkspaceRoots = false;
      this.serverRejectsModelProvider = false;
      this.serverRejectsThreadSettingsUpdate = false;
      this.serverRejectsTurnSettingsUpdate = false;
      this.serverRejectsLegacyRollback = false;
      this.serverRejectsInjectItems = false;
      this.skillsRefreshPromise = null;
      this.rpcDispatchingTurnId = null;
      this.awaitingServerTurnIdFor = null;
      this.interruptPendingCompact = false;
      this.client = null;
      this.clientAuthFingerprint = null;
      this.clientAuthIsApiKey = false;
      this.clientCodexHome = undefined;
      this.activeMcpNameMap = undefined;
      this.inFlightMcpCalls.clear();
      this.reasoningBuffers.clear();
      this.asyncQuestionQueue = [];
      this.lastTotalUsage = null;
      this.abortAuxThreads(new Error(exitMessage));
      void this.closeMcpConfig();
    }

    const hostSecrets = collectHostSecrets(this.ctx.host);
    this.ctx.host.log?.("warn", "Codex app-server exited", {
      code,
      ...(isMaintenance ? { maintenance: true } : {}),
      ...(stderrTail ? { stderr: redactDiagnostics(stderrTail, hostSecrets).slice(-2000) } : {}),
    });
    this.currentEmit.health({
      status: isMaintenance && !this.activeTurnId ? "idle" : "failed",
      message: exitMessage,
    });
    if (this.activeTurnId) {
      this.currentEmit.notice(
        `${this.activeTurnId}:exit`,
        "error",
        isMaintenance
          ? "Codex app-server was stopped for maintenance."
          : `Codex app-server exited unexpectedly (code ${code ?? "null"})`,
      );
      this.endTurn(this.activeTurnId, true);
    }
  }

  private nextNoticeId(prefix: string): string {
    this.noticeSeq += 1;
    return `${prefix}:${this.noticeSeq}`;
  }

  private getOrCreateReasoningBuffer(id: string): ReasoningBuffer {
    let buf = this.reasoningBuffers.get(id);
    if (!buf) {
      buf = {
        startedAt: Date.now(),
        summaryParts: new Map<number, string>(),
        contentParts: new Map<number, string>(),
        emittedText: "",
      };
      this.reasoningBuffers.set(id, buf);
      this.currentEmit.thinkingStart(id);
    }
    return buf;
  }

  private emitReasoningUpdate(id: string, buf: ReasoningBuffer): void {
    const next = renderReasoningBuffer(buf);
    if (next === buf.emittedText) return;
    if (next.startsWith(buf.emittedText)) {
      const offset = buf.emittedText.length;
      const delta = next.slice(offset);
      buf.emittedText = next;
      this.currentEmit.textDelta(id, offset, delta, next.length);
    } else {
      // Out-of-order index update: retain canonical full text for thinkingDone.
      buf.emittedText = next;
    }
  }

  private formatWarningNotice(params: Record<string, unknown>, fallback: string): string {
    return formatWarningNotice(this.ctx.host, params, fallback);
  }

  private handleNotification(method: string, params: Record<string, unknown>): void {
    if (method === "serverRequest/resolved") {
      const id = params.requestId;
      if (typeof id === "number" || typeof id === "string") {
        this.interactions?.resolved(id, this.connectionGeneration);
      }
      return;
    }
    if (method === "account/rateLimits/updated") {
      this.lastRateLimitsSnapshot = mergeSparseRateLimits(this.lastRateLimitsSnapshot, params);
      this.updateLimits(
        asCodexRecord(this.lastRateLimitsSnapshot)?.rateLimits ?? params.rateLimits,
      );
      return;
    }
    if (method === "account/updated") {
      if (params.authMode === null || params.account === null) {
        invalidateStatusInspection(this.ctx.host);
      }
      return;
    }
    if (method === "skills/changed") {
      if (this.client) this.kickoffSkillsRefresh(this.client, this.currentEmit, true);
      return;
    }
    if (this.mcpStatus?.notification(method, params)) return;

    // Idle-safe diagnostic & warning notifications (do not drop when no turn is active).
    if (
      method === "warning" ||
      method === "guardianWarning" ||
      method === "configWarning" ||
      method === "deprecationNotice" ||
      method === "windows/worldWritableWarning"
    ) {
      const fallback =
        method === "configWarning"
          ? "Codex configuration warning."
          : method === "deprecationNotice"
            ? "Codex deprecation notice."
            : method === "windows/worldWritableWarning"
              ? "Codex detected world-writable directories in Windows sandbox."
              : method === "guardianWarning"
                ? "Codex guardian warning."
                : "Codex warning.";
      const formatted = this.formatWarningNotice(params, fallback);
      // Suppress only the noisy unstable-feature banner caused solely by our own
      // default_mode_request_user_input flag; preserve any user-enabled unstable feature warnings.
      if (
        (method === "warning" || method === "configWarning") &&
        /^Under-development features enabled:\s*default_mode_request_user_input\./i.test(formatted) &&
        shouldEnableDefaultModeRequestUserInput(
          this.clientCodexHome,
          resolveExtraArgs(this.ctx.host),
        )
      ) {
        this.ctx.host.log?.("debug", formatted);
        return;
      }
      this.currentEmit.notice(
        this.nextNoticeId(`codex:${method}`),
        "warning",
        formatted,
      );
      return;
    }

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

    // Thread-level lifecycle notifications that apply even while idle.
    if (!external) {
      if (method === "thread/name/updated") {
        const name = typeof params.threadName === "string" ? params.threadName.trim() : "";
        if (name.length > 0) {
          this.currentEmit.sessionRenamed(name, true);
        }
        return;
      }
      if (method === "thread/status/changed") {
        const statusObj = asCodexRecord(params.status);
        const statusType =
          nonEmptyCodexString(statusObj?.type) ?? nonEmptyCodexString(params.status);
        if (statusType === "systemError") {
          const detail =
            nonEmptyCodexString(statusObj?.message) ??
            nonEmptyCodexString(params.message) ??
            "Codex thread entered a system error state.";
          this.currentEmit.notice(
            this.nextNoticeId("codex:thread-error"),
            "error",
            redactDiagnostics(detail, collectHostSecrets(this.ctx.host)),
          );
        } else if (statusType === "notLoaded") {
          this.threadId = null;
          this.appliedContextWindow = null;
        } else if (statusType === "active" && Array.isArray(statusObj?.activeFlags)) {
          const flags = statusObj.activeFlags.filter((f): f is string => typeof f === "string");
          if (flags.includes("waitingOnApproval") || flags.includes("waitingOnUserInput")) {
            this.currentEmit.activity("waiting");
          }
        }
        return;
      }
      if (method === "thread/closed") {
        this.threadId = null;
        this.threadPromise = null;
        this.appliedContextWindow = null;
        if (this.activeTurnId) {
          this.endTurn(this.activeTurnId, true);
        }
        return;
      }
      if (method === "thread/reverted") {
        // Distinct from thread/closed: keep threadId intact while resetting usage and cursors.
        this.lastTotalUsage = null;
        this.contextUsed = 0;
        this.pendingPlan = undefined;
        if ("turnsBackwardsCursor" in params) {
          this.historyCursor = nonEmptyCodexString(params.turnsBackwardsCursor);
        }
        if ("itemsBackwardsCursor" in params) {
          this.itemsHistoryCursor = nonEmptyCodexString(params.itemsBackwardsCursor);
        }
        return;
      }
      if (method === "thread/settings/updated") {
        const settings = asCodexRecord(params.threadSettings) ?? params;
        const nextModel = nonEmptyCodexString(settings.model);
        const nextEffort =
          nonEmptyCodexString(settings.effort) ?? nonEmptyCodexString(settings.reasoningEffort);
        const statePatch: Record<string, unknown> = {};
        if (nextModel && nextModel !== this.selectedModel) {
          this.selectedModel = nextModel;
          if (!this.models.some((m) => m.id === nextModel)) {
            this.models = [...this.models, { id: nextModel, label: nextModel, brand: "openai" }];
          }
          statePatch.model = { options: this.models, selected: nextModel };
        }
        if (nextEffort && nextEffort !== this.selectedEffort) {
          this.selectedEffort = nextEffort;
          if (this.selectedModel) this.effortByModel[this.selectedModel] = nextEffort;
          statePatch.effort = this.buildEffortState();
        }
        if ("serviceTier" in settings) {
          const tier = settings.serviceTier;
          this.appliedServiceTier = isFastServiceTier(tier) ? tier : null;
          const nextFast: "fast" | "ultrafast" | "standard" = isFastServiceTier(tier)
            ? normalizeFastSelection(tier)
            : "standard";
          if (
            nextFast === "standard" ||
            this.modelSupportsFast(this.selectedModel, nextFast)
          ) {
            this.selectedFast = nextFast;
            if (this.selectedModel) this.fastByModel[this.selectedModel] = nextFast;
            statePatch.fast = this.buildFastState();
          }
        }
        const collab = asCodexRecord(settings.collaborationMode);
        const collabMode = nonEmptyCodexString(collab?.mode);
        if (collabMode === "plan" || collabMode === "default") {
          const prevServerCollab = this.serverCollabMode;
          this.serverCollabMode = collabMode;
          const hasPendingLocalMode =
            this.modeSelectionEpoch > this.modeSyncedToServerEpoch ||
            this.inFlightModeTarget !== null;
          const serverWasAligned =
            prevServerCollab === this.desiredCollabMode() ||
            (prevServerCollab !== "unknown" && prevServerCollab !== collabMode);
          if (!hasPendingLocalMode && serverWasAligned) {
            if (collabMode === "plan" && this.selectedMode !== "plan") {
              this.selectedMode = "plan";
              statePatch.mode = { selected: "plan" };
            } else if (collabMode === "default" && this.selectedMode === "plan") {
              this.selectedMode = "agent";
              statePatch.mode = { selected: "agent" };
            }
          }
        }
        if (Object.keys(statePatch).length > 0) {
          this.currentEmit.state(statePatch);
        }
        return;
      }
    }

    const serverId =
      nonEmptyCodexString(params.turnId) ??
      nonEmptyCodexString(params.turn_id) ??
      nonEmptyCodexString(asCodexRecord(params.turn)?.id);
    const activeNotDispatchedYet =
      !this.activeTurnId ||
      (!this.subTurnResolver &&
        this.rpcDispatchingTurnId !== this.activeTurnId &&
        this.awaitingServerTurnIdFor !== this.activeTurnId);
    if (
      !external &&
      method === "turn/started" &&
      (this.interruptPendingCompact ||
        (this.cancelledTurns.size > 0 && activeNotDispatchedYet))
    ) {
      const staleServerId =
        serverId ?? nonEmptyCodexString((params.turn as { id?: string } | undefined)?.id);
      this.interruptPendingCompact = false;
      if (staleServerId) {
        this.finishedIds.add(staleServerId);
        this.cancelledTurns.clear();
        // Queue turn/interrupt (and potential hung-client recycle) onto pendingInterrupt BEFORE
        // settling the old grace timer so a queued turn waiting on pendingInterrupt cannot race
        // ahead onto the hung process before interrupt/recycle finishes.
        this.sendInterrupt(staleServerId);
        this.clearPendingCancelResolvers();
      }
      return;
    }
    if (
      !external &&
      serverId &&
      (this.finishedIds.has(serverId) || (this.serverTurnId && this.serverTurnId !== serverId))
    )
      return;
    if (!this.activeTurnId) return;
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
              redactDiagnostics(this.activeTurnFailure.message, collectHostSecrets(this.ctx.host)),
            );
            this.activeTurnFailure = null;
          }
        } else if (turn?.status === "failed" && turn.error?.message) {
          const safeErrorMessage = redactDiagnostics(
            turn.error.message,
            collectHostSecrets(this.ctx.host),
          );
          const classification = this.classifyFailoverIfEligible(turn.error.message);
          if (classification && this.subTurnResolver) {
            this.activeTurnFailure = { message: safeErrorMessage, classification };
          } else {
            this.currentEmit.notice(
              `${this.activeTurnId ?? "turn"}:error`,
              "error",
              safeErrorMessage,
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
          this.outerTurnReroutedModel = model;
          this.currentEmit.notice("codex:reroute", "info", "Codex switched this turn to " + model);
          this.currentEmit.state({ fallbackModel: model });
        }
        return;
      }
      case "turn/diff/updated": {
        if (typeof params.diff === "string") {
          this.lastTurnDiff = params.diff;
        }
        return;
      }
      case "item/fileChange/patchUpdated":
        this.trackChanges(String(params.itemId), params.changes);
        return;
      case "item/commandExecution/terminalInteraction":
        this.terminals?.observeInteraction(params);
        return;
      case "item/autoApprovalReview/started":
        this.currentEmit.activity("waiting");
        return;
      case "item/autoApprovalReview/completed": {
        const review = asCodexRecord(params.review);
        const reviewStatus = nonEmptyCodexString(review?.status);
        const rationale = nonEmptyCodexString(review?.rationale);
        if (reviewStatus === "denied" || reviewStatus === "aborted") {
          const text = rationale
            ? `Auto-approval review ${reviewStatus}: ${rationale}`
            : `Auto-approval review ${reviewStatus}.`;
          this.currentEmit.notice(
            this.nextNoticeId("codex:auto-review"),
            "warning",
            redactDiagnostics(text, collectHostSecrets(this.ctx.host)),
          );
        }
        this.currentEmit.activity(null);
        return;
      }
      case "autoApprovalReview/strictReviewRequired": {
        const reason =
          nonEmptyCodexString(params.reason) ??
          nonEmptyCodexString(params.message) ??
          "Codex requires explicit human approval for this action.";
        this.currentEmit.notice(
          this.nextNoticeId("codex:strict-review"),
          "warning",
          redactDiagnostics(reason, collectHostSecrets(this.ctx.host)),
        );
        return;
      }
      case "hook/started": {
        const run = asCodexRecord(params.run);
        const statusMsg = nonEmptyCodexString(run?.statusMessage);
        if (statusMsg) {
          this.currentEmit.notice(
            this.nextNoticeId("codex:hook"),
            "info",
            redactDiagnostics(statusMsg, collectHostSecrets(this.ctx.host)),
          );
        }
        return;
      }
      case "hook/completed": {
        const run = asCodexRecord(params.run);
        const status = nonEmptyCodexString(run?.status) ?? nonEmptyCodexString(params.status);
        if (status === "failed" || status === "blocked") {
          const msg =
            nonEmptyCodexString(run?.statusMessage) ??
            nonEmptyCodexString(params.message) ??
            `Codex hook ${status}.`;
          this.currentEmit.notice(
            this.nextNoticeId("codex:hook"),
            "warning",
            redactDiagnostics(msg, collectHostSecrets(this.ctx.host)),
          );
        }
        return;
      }
      case "item/started": {
        const item = params.item as Record<string, unknown> | undefined;
        if (item) this.handleItemStarted(item, eventThreadId, serverId);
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
      case "item/reasoning/summaryPartAdded": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const idx = typeof params.summaryIndex === "number" ? params.summaryIndex : 0;
        if (!id) return;
        const buf = this.getOrCreateReasoningBuffer(id);
        if (!buf.summaryParts.has(idx)) buf.summaryParts.set(idx, "");
        return;
      }
      case "item/reasoning/summaryTextDelta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const rawDelta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || rawDelta === undefined) return;
        const idx = typeof params.summaryIndex === "number" ? params.summaryIndex : 0;
        const buf = this.getOrCreateReasoningBuffer(id);
        buf.summaryParts.set(idx, (buf.summaryParts.get(idx) ?? "") + rawDelta);
        this.emitReasoningUpdate(id, buf);
        return;
      }
      case "item/reasoning/textDelta": {
        const id = typeof params.itemId === "string" ? params.itemId : undefined;
        const rawDelta = typeof params.delta === "string" ? params.delta : undefined;
        if (!id || rawDelta === undefined) return;
        const idx = typeof params.contentIndex === "number" ? params.contentIndex : 0;
        const buf = this.getOrCreateReasoningBuffer(id);
        buf.contentParts.set(idx, (buf.contentParts.get(idx) ?? "") + rawDelta);
        this.emitReasoningUpdate(id, buf);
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
      case "error": {
        if (params.willRetry === true) {
          this.currentEmit.notice("codex:retry", "retry", "Codex is retrying the request.");
          return;
        }
        const errorObj = params.error as { message?: string } | undefined;
        if (errorObj?.message) {
          const safeErrorMessage = redactDiagnostics(
            errorObj.message,
            collectHostSecrets(this.ctx.host),
          );
          const classification = this.classifyFailoverIfEligible(errorObj.message);
          if (classification && this.subTurnResolver) {
            this.activeTurnFailure = { message: safeErrorMessage, classification };
          } else {
            this.currentEmit.notice(
              this.nextNoticeId("error"),
              "error",
              safeErrorMessage,
            );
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

  private handleItemStarted(
    item: Record<string, unknown>,
    eventThreadId?: string,
    eventTurnId?: string,
  ): void {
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
        this.recordShownItemId(id);
        this.getOrCreateReasoningBuffer(id);
        return;
      case "agentMessage": {
        this.recordShownItemId(id);
        const noQuestions = (this.ctx.workspace as { noQuestions?: boolean } | undefined)
          ?.noQuestions;
        if (
          item.delivery === "async" &&
          noQuestions !== true &&
          normalizeAsyncQuestions(item.questions).length > 0
        ) {
          return;
        }
        this.textLength.set(id, 0);
        this.currentEmit.assistantStart(id);
        return;
      }
      case "commandExecution":
        this.recordShownItemId(id);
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
        this.recordShownItemId(id);
        this.turnHadToolExecution = true;
        const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
        this.mcpToolCalls.set(id, merged);
        this.inFlightMcpCalls.set(id, {
          server: nonEmptyCodexString(merged.server) ?? "",
          tool: nonEmptyCodexString(merged.tool) ?? null,
          environmentId: nonEmptyCodexString(merged.environmentId) ?? null,
          threadId: nonEmptyCodexString(merged.threadId) ?? eventThreadId ?? this.threadId ?? null,
          turnId: nonEmptyCodexString(merged.turnId) ?? eventTurnId ?? this.serverTurnId ?? null,
        });
        this.emitMcpToolCallItem(id, merged, false);
        return;
      }
      case "plan": {
        this.recordShownItemId(id);
        const text = typeof item.text === "string" ? item.text : "";
        this.planText.set(id, text);
        this.currentEmit.plan(id, { path: "", text, status: "drafting" });
      }
    }
  }

  private handleItemCompleted(item: Record<string, unknown>): void {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) return;
    switch (item.type) {
      case "reasoning": {
        this.recordShownItemId(id);
        const buf = this.reasoningBuffers.get(id);
        this.reasoningBuffers.delete(id);
        const buffered = buf ? renderReasoningBuffer(buf) : "";
        const summary = Array.isArray(item.summary)
          ? item.summary.filter((s): s is string => typeof s === "string" && s.length > 0).join("\n\n")
          : "";
        const content = Array.isArray(item.content)
          ? item.content.filter((s): s is string => typeof s === "string" && s.length > 0).join("\n\n")
          : "";
        const fallback = summary && content ? `${summary}\n\n${content}` : summary || content;
        const text = buffered.length > 0 ? buffered : fallback;
        const seconds = Math.max(
          1,
          Math.round(((buf ? Date.now() - buf.startedAt : 0) || 0) / 1000),
        );
        this.currentEmit.thinkingDone(id, text, seconds);
        return;
      }
      case "agentMessage": {
        this.recordShownItemId(id);
        const hadStartedText = this.textLength.delete(id);
        const extracted = extractAgentMessageDisplay(item);
        if (extracted && (extracted.mode === "hide" || extracted.mode === "block")) {
          this.currentEmit.itemRemoved(id);
          this.currentEmit.notice(`${id}:moderation`, "warning", extracted.noticeText);
          return;
        }
        const text = typeof item.text === "string" ? item.text : extracted?.text;
        const phase = nonEmptyCodexString(item.phase);
        const noQuestions = (this.ctx.workspace as { noQuestions?: boolean } | undefined)?.noQuestions;
        if (
          item.delivery === "async" &&
          noQuestions !== true &&
          normalizeAsyncQuestions(item.questions).length > 0
        ) {
          // Codex CLI synthesizes an AgentMessage from request_user_input_async titles while the
          // model still emits a normal final_answer; suppress the duplicate text bubble and let
          // the interactive question card present the questions.
          if (hadStartedText) this.currentEmit.itemRemoved(id);
          this.turnHadToolExecution = true;
          const dedupeKey = `${this.connectionGeneration}:${this.threadId ?? ""}:${this.serverTurnId ?? ""}:${id}`;
          if (!this.seenAsyncQuestionKeys.has(dedupeKey)) {
            this.seenAsyncQuestionKeys.add(dedupeKey);
            if (this.seenAsyncQuestionKeys.size > 512) {
              this.seenAsyncQuestionKeys.delete(this.seenAsyncQuestionKeys.values().next().value!);
            }
            this.asyncQuestionQueue.push({
              dedupeKey,
              itemId: id,
              questions: item.questions as unknown[],
            });
          }
          return;
        }
        if (text) {
          this.turnHadText = true;
          if (!isIgnoredGoalMessagePhase(phase)) {
            this.appendGoalTranscript("Assistant", text);
          }
        }
        this.currentEmit.assistantDone(id, text, {
          at: Date.now(),
          ...(phase === "final_answer" ? { final: true } : {}),
        });
        return;
      }
      case "commandExecution": {
        this.recordShownItemId(id);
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
          this.recordShownItemId(id);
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
          const diffId = `${id}:${index}`;
          this.recordShownItemId(diffId);
          this.emitFileChange(
            diffId,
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
        this.recordShownItemId(id);
        this.inFlightMcpCalls.delete(id);
        const merged = { ...(this.mcpToolCalls.get(id) ?? {}), ...item };
        this.emitMcpToolCallItem(id, merged, true);
        const rawServer = nonEmptyCodexString(merged.server) ?? "mcp";
        const server = this.resolveMcpDisplayName(rawServer);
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
    const startedAt = this.commandStartedAt.get(id);
    const enriched =
      startedAt !== undefined && item.startedAtMs === undefined
        ? { ...item, startedAtMs: startedAt }
        : item;
    const display = commandDisplay(enriched, false);
    if (display.t === "tool") {
      const { t: _kind, ...rest } = display;
      this.currentEmit.tool(id, rest);
      return;
    }
    if (display.t === "terminal") {
      const { t: _kind, ...rest } = display;
      this.currentEmit.terminal(id, rest);
    }
  }

  private emitMcpToolCallItem(id: string, item: Record<string, unknown>, completed: boolean): void {
    const rawServer = nonEmptyCodexString(item.server) ?? "mcp";
    const server = this.resolveMcpDisplayName(rawServer);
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

  private flushSubTurnItems(interrupted: boolean, isFinalOuterTurn: boolean): void {
    if (this.serverTurnId) {
      this.finishedIds.add(this.serverTurnId);
      if (this.finishedIds.size > 128)
        this.finishedIds.delete(this.finishedIds.values().next().value!);
    }
    this.serverTurnId = null;
    this.edits.clear();
    this.inFlightMcpCalls.clear();
    if (isFinalOuterTurn) {
      this.activity.endTurn(interrupted);
    } else {
      this.activity.endSubTurn(interrupted);
    }
    if (this.threadId) void this.terminals?.refresh();
    if (this.manualCompact && !this.compactReported) this.currentEmit.activity(null);

    for (const id of [...this.reasoningBuffers.keys()]) {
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
    this.flushSubTurnItems(interrupted, false);
    const resolve = this.subTurnResolver;
    this.subTurnResolver = null;
    resolve?.(interrupted);
  }

  private endTurn(turnId: string, interrupted: boolean): void {
    if (this.activeTurnId !== turnId) return;
    this.recordFinishedServerTurn();
    this.activeTurnId = null;
    this.rpcDispatchingTurnId = null;
    this.awaitingServerTurnIdFor = null;
    this.diffTurn = false;
    this.readOnlyTurn = false;
    this.activeTurnMode = null;
    this.activeTurnSandbox = null;
    this.activeTurnAppliedSettings = undefined;
    this.asyncQuestionQueue = [];
    this.flushSubTurnItems(interrupted, true);

    const usage = this.consumeOuterTurnUsage();
    this.activeTurnModel = null;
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

  private accumulateSubTurnUsage(): void {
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
    if (!delta) return;
    if (
      delta.input === 0 &&
      delta.cachedInput === 0 &&
      delta.cacheWriteInput === 0 &&
      delta.output === 0 &&
      delta.reasoningOutput === 0
    ) {
      return;
    }
    this.outerTurnUsageAccum = addCodexBreakdown(this.outerTurnUsageAccum, delta);
  }

  private consumeOuterTurnUsage(): TurnUsage | undefined {
    this.accumulateSubTurnUsage();
    const delta = this.outerTurnUsageAccum;
    this.outerTurnUsageAccum = null;
    const rerouted = this.outerTurnReroutedModel;
    this.outerTurnReroutedModel = null;
    if (rerouted) {
      this.currentEmit.state({ fallbackModel: null });
    }
    if (
      !delta ||
      (delta.input === 0 &&
        delta.cachedInput === 0 &&
        delta.cacheWriteInput === 0 &&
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
    if (delta.hasCacheWrite) usage.cacheCreationTokens = delta.cacheWriteInput;
    if (delta.hasReasoning) usage.reasoningTokens = delta.reasoningOutput;
    const model = (rerouted ?? this.activeTurnModel ?? this.selectedModel).trim();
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

let unsubGlobalConfig: (() => void) | null = null;
let unsubGlobalAccounts: (() => void) | null = null;

export default defineKernel({
  capabilities: [...CODEX_CAPABILITIES],
  initialize(ctx: KernelHostContext) {
    unsubGlobalConfig?.();
    unsubGlobalConfig = null;
    unsubGlobalAccounts?.();
    unsubGlobalAccounts = null;
    invalidateStatusInspection(ctx);
    if (typeof ctx.onConfigUpdated === "function") {
      unsubGlobalConfig = ctx.onConfigUpdated(() => {
        invalidateStatusInspection(ctx);
      });
    }
    if (ctx.pluginDataDir?.trim()) {
      unsubGlobalAccounts = codexAccountStoreFor(ctx).onAccountChanged(() => {
        invalidateStatusInspection(ctx);
      });
    }
    return { capabilities: [...CODEX_CAPABILITIES] };
  },
  async shutdown(): Promise<void> {
    unsubGlobalConfig?.();
    unsubGlobalConfig = null;
    unsubGlobalAccounts?.();
    unsubGlobalAccounts = null;
    await codexClientRegistry.stopAll();
  },
  async forgetSession(
    ctx: KernelHostContext,
    params: { sessionId: string; remoteSessionId?: string },
  ): Promise<void> {
    const dir = ctx.pluginDataDir?.trim();
    deleteRuleFingerprint(dir, params.remoteSessionId);
    if (dir) {
      new CodexSessionStateStore(dir).forgetSession(
        params.sessionId,
        params.remoteSessionId,
      );
      if (safeResolveCodexAuthConfig(ctx).authMode !== "apiKey") {
        codexAccountStoreFor(ctx).forgetSessionBinding(params.sessionId);
      }
    }
  },
  syncCredentials: syncCodexCredentials,
  exportLocalCredentials: exportLocalCodexCredentials,
  checkHealth: checkCodexHealth,
  ...codexStatusHooks,
  accounts: codexAccountsHandler,
  getModels,
  auxiliaryPrompt,
  restoreSwarm,
  readSwarmTranscript,
  catalog: codexCatalog,
  async createSession(ctx: KernelSessionContext): Promise<KernelSession> {
    const session = new CodexSession(ctx);
    await session.waitInitialLocalSkills(150);
    return session;
  },
});
