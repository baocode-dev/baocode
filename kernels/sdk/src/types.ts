/** Wire protocol version spoken between the BaoCode host and the Bun runner. */
export const PROTOCOL_VERSION = 2 as const;

/**
 * A user-facing string or a map of BCP-47 locale tags to localized strings
 * (e.g. `{ en: "Settings", zh: "设置", vi: "Cài đặt" }`).
 */
export type LocalizedText = string | Record<string, string>;

// --- JSON-RPC 2.0 ------------------------------------------------------------

export type RpcId = string | number;

export interface RpcErrorObject {
  code: number;
  message: string;
  data?: unknown;
}

export interface RpcRequest {
  jsonrpc: "2.0";
  id: RpcId;
  method: string;
  params?: unknown;
}

export interface RpcResponse {
  jsonrpc: "2.0";
  id: RpcId;
  result?: unknown;
  error?: RpcErrorObject;
}

export interface RpcNotification {
  jsonrpc: "2.0";
  method: string;
  params?: unknown;
}

// --- Capabilities & Choices --------------------------------------------------

export type KernelCapability =
  | "model"
  | "mode"
  | "permission"
  | "effort"
  | "contextSize"
  | "fast"
  | "commands"
  | "suggestFiles"
  | "context"
  | "usage"
  | "usageLimit"
  | "backgroundTasks"
  | "queue"
  | "revertChanges"
  | "watchEdits"
  | "rewind"
  | "fork"
  | "rename"
  | "images"
  | "loadHistory"
  | "mcp"
  | "confirmModelSwitch"
  | "modelFallback"
  | "startPlans"
  | "catalog"
  | "swarm"
  | "subagents"
  | "quota"
  | "accounts"
  | "auxiliary"
  | "remote"
  | "auth"
  | "actions"
  | "statusPanel"
  | "skills"
  | "mcpServers"
  | "claudeStream";

export type KernelChoiceKind =
  | "model"
  | "mode"
  | "permission"
  | "effort"
  | "context"
  | "contextSize"
  | "fast";

export interface KernelOptionGroup {
  id: string;
  label: string;
  warning?: string;
  brand?: string;
}

export interface KernelOption {
  id: string;
  label: string;
  description?: string;
  icon?: string;
  brand?: string;
  caution?: boolean;
  group?: KernelOptionGroup;
}

export interface ChoiceState {
  options?: KernelOption[];
  selected?: string | null;
}

export interface ModelSettingState {
  /** Default options when no model-specific entry matches. */
  options?: KernelOption[];
  /** Per-model options keyed by model id. */
  optionsByModel?: Record<string, KernelOption[]>;
  selected?: string | null;
  selectedByModel?: Record<string, string | null>;
  toggle?: boolean;
}

export interface KernelCommand {
  name: string;
  description?: string;
  icon?: string;
  argumentHint?: string;
}

// --- Health & Manifest -------------------------------------------------------

export type KernelHealthStatus = "idle" | "starting" | "ready" | "failed";

export interface KernelHealth {
  status: KernelHealthStatus;
  message?: string;
  detail?: string;
  missingFolder?: string;
  noModel?: boolean;
  noModelNote?: string;
}

export interface HealthCheckResult {
  status: KernelHealthStatus;
  message?: string;
  detail?: string;
  installCommand?: string;
  loginHint?: string;
  version?: string;
}

export type PluginIconSpec =
  | { brand: string }
  | { svg: string }
  | { image: string };

export interface PluginCliSpec {
  binary: string;
  installCommand?: string;
  homepage?: string;
  loginHint?: LocalizedText;
}

export interface PluginConfigField {
  type: "string" | "boolean" | "number" | "enum";
  title?: LocalizedText;
  description?: LocalizedText;
  group?: LocalizedText;
  default?: unknown;
  enum?: string[];
  enumLabels?: Record<string, LocalizedText>;
  secret?: boolean;
  placeholder?: LocalizedText;
  pathKind?: "file" | "directory";
  required?: boolean;
}

export interface PluginManifest {
  type: "kernel";
  apiVersion: 1 | 2;
  id: string;
  label: LocalizedText;
  description?: LocalizedText;
  icon?: PluginIconSpec;
  entry?: string;
  protocolMode?: "events" | "claude-stream";
  legacyKernelIds?: string[];
  capabilities?: KernelCapability[];
  platforms?: Array<"macos" | "windows" | "linux">;
  cli?: PluginCliSpec;
  configSchema?: Record<string, PluginConfigField>;
  skills?: string;
  mcpServers?: Record<string, unknown>;
  actions?: PluginActionSpec[];
  accounts?: PluginAccountsManifest;
  supportsRemote?: boolean;
  usesAppModels?: boolean;
}

// --- Attachments, Usage, Tasks, MCP -----------------------------------------

export interface ImageAttachment {
  /** Base64-encoded image bytes. */
  data: string;
  /** MIME type, e.g. `image/png`, `image/jpeg`, `image/gif`, `image/webp`. */
  mediaType: string;
  name?: string;
  number?: number;
}

export interface TurnUsage {
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens?: number;
  cacheCreationTokens?: number;
  reasoningTokens?: number;
  totalTokens?: number;
  tokensPerSecond?: number;
  costUsd?: number;
  model?: string;
}

export interface TurnOutput {
  tokens: number;
  tokensPerSecond?: number;
  estimatedTokensPerSecond?: number;
}

export type ContextKind = "used" | "free" | "buffer" | "deferred";

export interface ContextSegment {
  label: string;
  tokens: number;
  kind?: ContextKind;
}

export interface ContextUsage {
  window: number;
  used: number;
  segments?: ContextSegment[];
}

export interface RateLimitWindow {
  label: string;
  /** Fraction between 0 and 1. */
  utilization: number;
  /** Epoch milliseconds when the window resets, if known. */
  resetsAt?: number;
}

export type LimitsState = "idle" | "checking" | "unavailable" | "off";

export interface CacheTokens {
  read?: number;
  written?: number;
  uncached?: number;
}

export interface PromptCache {
  last: CacheTokens;
  conversation: CacheTokens;
}

export interface UsageStats {
  costUsd?: number;
  limits?: RateLimitWindow[];
  limitsState?: LimitsState;
  limitsOffBy?: string;
  cache?: PromptCache;
  account?: string;
}

export type McpServerStatus =
  | "connected"
  | "pending"
  | "failed"
  | "needsAuth"
  | "disabled";

export interface McpServer {
  name: string;
  status: McpServerStatus;
  error?: string;
  scope?: string;
  version?: string;
  tools?: string[];
}

export type KernelTaskKind = "command" | "agent" | "other";

export type CommandStatus = "running" | "succeeded" | "failed";

export interface KernelTask {
  id: string;
  description: string;
  kind: KernelTaskKind;
  status: CommandStatus;
  /** Epoch milliseconds. */
  startedAt: number;
  toolUseId?: string;
  background?: boolean;
  stoppable?: boolean;
  summary?: string;
  outputFile?: string;
}

// --- Chat Items & Diffs ------------------------------------------------------

export type ToolKind =
  | "read"
  | "grep"
  | "listDir"
  | "search"
  | "edit"
  | "command"
  | "web"
  | "agent"
  | "mcp"
  | "todo"
  | "message"
  | "question"
  | "goal"
  | "browser"
  | "image"
  | "other";

export type ToolStatus = "running" | "succeeded" | "failed" | "denied";

export type NoticeKind =
  | "compaction"
  | "retry"
  | "error"
  | "info"
  | "warning"
  | "command";

export type PlanStatus = "drafting" | "awaiting" | "approved" | "sentBack";

export type DiffLineType = "added" | "removed" | "context";

export interface DiffLine {
  type: DiffLineType;
  lineNumber: number;
  text: string;
}

export type FileChangeKind = "added" | "modified" | "deleted";

export interface FileChange {
  path: string;
  added: number;
  removed: number;
  kind?: FileChangeKind;
  binary?: boolean;
  tracked?: boolean;
  conflict?: boolean;
}

export type FileOriginal =
  | { type: "text"; text: string | null }
  | { type: "patch"; diff: string }
  | { type: "edits"; edits: Array<{ before: string; after: string }> };

export interface UserMessageItem {
  t: "user";
  text: string;
  queued?: boolean;
  images?: ImageAttachment[];
  /** Elapsed turn duration in milliseconds. */
  worked?: number;
  stopped?: boolean;
  /** Epoch milliseconds when sent. */
  at?: number;
  /** Epoch milliseconds when finished. */
  finishedAt?: number;
  agent?: string;
  agentSession?: string;
  usage?: TurnUsage;
}

export interface AssistantTextItem {
  t: "text";
  text: string;
  /** Epoch milliseconds. */
  at?: number;
  suggest?: string[];
  final?: boolean;
  /** Elapsed duration in milliseconds. */
  worked?: number;
  usage?: TurnUsage;
}

export interface ThinkingItem {
  t: "thinking";
  text: string;
  tokens?: number;
  seconds?: number;
  /** Epoch milliseconds. */
  startedAt?: number;
}

export interface ToolCallItem {
  t: "tool";
  kind: ToolKind;
  target: string;
  detail?: string;
  path?: string;
  results?: string[];
  label?: string;
  status?: ToolStatus;
  output?: string;
  tool?: string;
  callId?: string;
  input?: Record<string, unknown>;
  images?: ImageAttachment[];
  imageFiles?: string[];
}

export interface AgentItem {
  t: "agent";
  description: string;
  id?: string;
  agentType?: string;
  prompt?: string;
  status?: CommandStatus;
  tokens?: number;
  toolUses?: number;
  lastTool?: string;
  activity?: string;
  /** Epoch milliseconds. */
  startedAt?: number;
  /** Duration in milliseconds. */
  duration?: number;
  /** Prior accumulated duration in milliseconds. */
  ranBefore?: number;
  model?: string;
  children?: ChatItem[];
  result?: string;
  background?: boolean;
}

export interface CompactionNote {
  auto?: boolean;
  tooLong?: boolean;
  before?: number;
  after?: number;
  window?: number;
}

export interface NoticeItem {
  t: "notice";
  kind: NoticeKind;
  text: string;
  compaction?: CompactionNote;
}

export interface PlanItem {
  t: "plan";
  path: string;
  round?: number;
  title?: string;
  text?: string;
  status?: PlanStatus;
  writes?: number;
  feedback?: string;
}

export interface TerminalItem {
  t: "terminal";
  command: string;
  output: string;
  description?: string;
  status?: CommandStatus;
  background?: boolean;
  /** Epoch milliseconds. */
  startedAt?: number;
}

export interface CodeDiffItem {
  t: "diff";
  fileName: string;
  directory: string;
  lines: DiffLine[];
  added?: number;
  removed?: number;
}

export interface LiveStatusItem {
  t: "live";
  label: string;
  whimsical?: boolean;
  visible?: boolean;
  /** Epoch milliseconds. */
  startedAt?: number;
  tokens?: number;
  speed?: number;
  estimatedSpeed?: number;
}

export type ChatItem =
  | UserMessageItem
  | AssistantTextItem
  | ThinkingItem
  | ToolCallItem
  | AgentItem
  | NoticeItem
  | PlanItem
  | TerminalItem
  | CodeDiffItem
  | LiveStatusItem;

// --- Interactions ------------------------------------------------------------

export type ApprovalPreview =
  | { type: "command"; command: string; description?: string }
  | { type: "diff"; path: string; lines: DiffLine[] }
  | { type: "text"; text: string };

export interface ApprovalRequest {
  type: "approval";
  id: string;
  title: string;
  toolName: string;
  reason?: string;
  preview?: ApprovalPreview;
  alwaysAllowLabel?: string;
}

export interface QuestionOption {
  label: string;
  description?: string;
  preview?: string;
}

export interface Question {
  prompt: string;
  header?: string;
  options: QuestionOption[];
  allowMultiple?: boolean;
  allowOther?: boolean;
  otherLabel?: string;
}

export interface QuestionRequest {
  type: "question";
  id: string;
  title: string;
  questions: Question[];
}

export type InteractionRequest = ApprovalRequest | QuestionRequest;

export type ApprovalDecision = "allowOnce" | "allowAlways" | "deny";

export type InteractionAnswer =
  | { type: "approval"; decision: ApprovalDecision; message?: string }
  | { type: "question"; picks: string[][]; skipped?: boolean };

// --- Sessions & Catalog ------------------------------------------------------

export interface SessionRecord {
  id: string;
  title: string;
  /** Epoch milliseconds. */
  updatedAt: number;
  cwd: string;
  path?: string;
}

export interface ProjectRecord {
  path: string;
  sessions: SessionRecord[];
}

export interface KernelWorkspace {
  folders: string[];
  instructions?: string;
  ownPrompt?: boolean;
  tools?: string[] | null;
  userServers?: boolean;
  allowedTools?: string[];
  approvesAll?: boolean;
  reaches?: string[];
  queuedMessages?: string | null;
  queuedInPlace?: boolean;
}

export interface KernelTurn {
  id: string;
  text: string;
  mentions?: string[];
  images?: ImageAttachment[];
  now?: boolean;
  notes?: string[];
}

// --- Events & State Patch ----------------------------------------------------

export type KernelActivityKind = "waiting" | "compacting";

export type KernelEvent =
  | {
      type: "turnStarted";
      turnId: string;
      unprompted?: boolean;
      continuesTurnId?: string;
    }
  | {
      type: "turnEnded";
      turnId: string;
      interrupted?: boolean;
      workedMs?: number;
      usage?: TurnUsage;
      finishedAt?: number;
    }
  | {
      type: "activity";
      kind: KernelActivityKind | null;
      since?: number;
    }
  | {
      type: "itemUpserted";
      id: string;
      item: ChatItem;
      streaming?: boolean;
    }
  | {
      type: "itemCompleted";
      id: string;
      item?: ChatItem;
    }
  | {
      type: "itemRemoved";
      id: string;
    }
  | {
      type: "textDelta";
      id: string;
      offset: number;
      text: string;
      tokens?: number;
    }
  | {
      type: "historyPrepended";
      items: Array<{ id: string; item: ChatItem }>;
    }
  | {
      type: "queueReordered";
      ids: string[];
    }
  | {
      type: "interactionRequested";
      request: InteractionRequest;
    }
  | {
      type: "interactionResolved";
      requestId: string;
    }
  | {
      type: "fileEdited";
      change: FileChange;
      turnId?: string;
      original?: FileOriginal;
    }
  | {
      type: "planWritten";
      path: string;
    }
  | {
      type: "sessionRenamed";
      title: string;
      automatic?: boolean;
    }
  | {
      type: "changesReverted";
    }
  | {
      type: "rewound";
      itemId?: string;
      index?: number;
    }
  | {
      type: "output";
      output: TurnOutput;
    }
  | {
      type: "usage";
      usage: ContextUsage;
    }
  | {
      type: "tasks";
      tasks: KernelTask[];
    }
  | {
      type: "stats";
      stats: UsageStats;
    }
  | {
      type: "swarmReported";
      swarm: Record<string, unknown> | null;
    }
  | {
      type: "accountSwitched";
      account?: string | null;
      fromAccount?: string | null;
      name?: string | null;
      /** True when the plugin invalidated its remote thread/session id and wants the host to reset sync pointers. */
      resetThread?: boolean;
    }
  | {
      type: "compactionRecorded";
      trigger?: "manual" | "auto";
      beforeUsed?: number;
      summary?: string | null;
    };

export interface KernelStatePatch {
  health?: KernelHealth;
  sessionId?: string | null;
  capabilities?: KernelCapability[];
  model?: ChoiceState;
  mode?: ChoiceState;
  permission?: ChoiceState;
  effort?: ModelSettingState;
  contextSize?: ModelSettingState;
  fast?: ModelSettingState;
  commands?: KernelCommand[];
  contextWindow?: number;
  fallbackModel?: string | null;
  restartModels?: string[];
  switchRestarts?: boolean;
  canFork?: boolean;
  loadingHistory?: boolean;
  hasEarlierHistory?: boolean;
  loadingEarlier?: boolean;
  mcpServers?: McpServer[] | null;
  accountLimits?: RateLimitWindow[];
  usageAccount?: string | null;
  usageLimitResetsAt?: number | null;
  usageLimitApplies?: boolean;
}

// --- Emitter -----------------------------------------------------------------

export interface TurnStartedOptions {
  unprompted?: boolean;
  continuesTurnId?: string;
}

export interface TurnEndedOptions {
  interrupted?: boolean;
  workedMs?: number;
  usage?: TurnUsage;
  finishedAt?: number;
}

export interface FileEditedOptions {
  turnId?: string;
  original?: FileOriginal;
}

export interface AssistantDoneOptions {
  at?: number;
  suggest?: string[];
  final?: boolean;
  worked?: number;
  usage?: TurnUsage;
}

export interface SessionEmitter {
  turnStarted(turnId: string, opts?: TurnStartedOptions): void;
  turnEnded(turnId: string, opts?: TurnEndedOptions): void;
  activity(kind: KernelActivityKind | null, since?: number): void;
  itemUpserted(id: string, item: ChatItem, streaming?: boolean): void;
  itemCompleted(id: string, item?: ChatItem): void;
  itemRemoved(id: string): void;
  textDelta(id: string, offset: number, text: string, tokens?: number): void;
  historyPrepended(items: Array<{ id: string; item: ChatItem }>): void;
  queueReordered(ids: string[]): void;
  interactionRequested(request: InteractionRequest): void;
  interactionResolved(requestId: string): void;
  fileEdited(change: FileChange, opts?: FileEditedOptions): void;
  planWritten(path: string): void;
  sessionRenamed(title: string, automatic?: boolean): void;
  changesReverted(): void;
  rewound(opts: { itemId?: string; index?: number }): void;
  output(output: TurnOutput): void;
  usage(usage: ContextUsage): void;
  tasks(tasks: KernelTask[]): void;
  stats(stats: UsageStats): void;
  swarmReported(swarm: Record<string, unknown> | null): void;
  accountSwitched(info: {
    account?: string | null;
    fromAccount?: string | null;
    name?: string | null;
    resetThread?: boolean;
  }): void;
  compactionRecorded(info: {
    trigger?: "manual" | "auto";
    beforeUsed?: number;
    summary?: string | null;
  }): void;
  /** Emits a raw `session/stream` message for `claude-stream` plugins. */
  stream(message: Record<string, unknown>): void;
  state(patch: KernelStatePatch): void;

  // Convenience shortcuts
  userMessage(id: string, turn: KernelTurn): void;
  assistantStart(id: string): void;
  assistantDone(id: string, text?: string, opts?: AssistantDoneOptions): void;
  thinkingStart(id: string): void;
  thinkingDone(id: string, text: string, seconds?: number): void;
  tool(id: string, item: Omit<ToolCallItem, "t"> | ToolCallItem): void;
  terminal(id: string, item: Omit<TerminalItem, "t"> | TerminalItem): void;
  diff(id: string, item: Omit<CodeDiffItem, "t"> | CodeDiffItem): void;
  notice(id: string, kind: NoticeKind, text: string): void;
  plan(id: string, item: Omit<PlanItem, "t"> | PlanItem): void;
  agent(id: string, item: Omit<AgentItem, "t"> | AgentItem): void;
  health(health: KernelHealth): void;
}

// --- Wire Protocol v2: Host Info, MCP, Brief, Status, Quota, Actions ---------

export interface McpHttpServerConfig {
  name: string;
  type: "http";
  url: string;
  headers?: Record<string, string>;
}

export interface ForeignBriefFile {
  path: string;
  type: string;
  text: string;
}

export interface ForeignBriefSkill {
  name: string;
  description?: string;
  text: string;
  path?: string;
}

export interface ForeignBriefCommand {
  name: string;
  description?: string;
  path: string;
  argumentHint?: string;
  isSkill?: boolean;
  pluginRoot?: string;
}

export interface ForeignBrief {
  systemPrompt?: string;
  instructions?: string;
  ownPrompt?: boolean;
  appendedSystemPrompt?: string;
  text?: string;
  autoMemoryDir?: string;
  files: ForeignBriefFile[];
  skills: ForeignBriefSkill[];
  commands?: ForeignBriefCommand[];
  skillsDirectory?: string;
  directories?: string[];
  readable?: string[];
  folderInstructions?: boolean;
}

export interface PluginHostInfo {
  isRemote: boolean;
  hostName?: string;
  platform: string;
  arch: string;
}

export interface PluginActionSpec {
  id: string;
  label: LocalizedText;
  icon?: string;
  style?: "default" | "primary" | "danger";
  confirm?: LocalizedText;
  disabled?: boolean;
  busyLabel?: LocalizedText;
}

export interface PluginQuotaBucket {
  id: string;
  window: string;
  name: LocalizedText;
  remainingFraction: number;
  resetTime?: string | null;
  description?: LocalizedText | null;
}

export interface PluginQuotaGroup {
  name: LocalizedText;
  description?: LocalizedText | null;
  buckets: PluginQuotaBucket[];
}

export interface PluginQuotaSnapshot {
  account?: string | null;
  updatedAt?: number;
  groups: PluginQuotaGroup[];
}

// --- Multi-Account & Load Balancing Protocol ---------------------------------

export type BuiltinAccountBalanceStrategy =
  | "manual"
  | "round-robin"
  | "fill-first"
  | "most-remaining";

export interface PluginAccountBalanceOption {
  id: string;
  label: LocalizedText;
  description?: LocalizedText;
  custom?: boolean;
}

export interface PluginAccountsManifest {
  /** Built-in declarative strategies supported (defaults to `["manual"]`). */
  strategies?: BuiltinAccountBalanceStrategy[];
  /** Optional plugin-defined custom load-balancing strategies. */
  customStrategies?: PluginAccountBalanceOption[];
  /** Default strategy id when not configured by the user. */
  defaultStrategy?: string;
  /** Whether accounts can be individually enabled/disabled (default true). */
  canToggle?: boolean;
  /** Whether an account can be manually activated as the default (default true). */
  canActivate?: boolean;
  /** Whether accounts can be renamed by the user (default false). */
  canRename?: boolean;
  /** Whether accounts can be reordered (default false). */
  canReorder?: boolean;
  /** Whether concurrent sessions on different accounts are supported (default false). */
  supportsConcurrent?: boolean;
}

export type PluginAccountStatus = "ready" | "limited" | "signedOut" | "error";

export interface PluginAccountInfo {
  id: string;
  label: string;
  email?: string | null;
  plan?: string | null;
  enabled: boolean;
  active?: boolean;
  quotaGroups?: PluginQuotaGroup[];
  quotaUpdatedAt?: number | null;
  limitedUntil?: number | null;
  error?: string | null;
  status?: PluginAccountStatus;
  metadata?: Record<string, unknown>;
}

export interface PluginAccountsSnapshot {
  accounts: PluginAccountInfo[];
  activeAccountId?: string | null;
  balanceStrategy: string;
  balanceOptions?: PluginAccountBalanceOption[];
  canToggle?: boolean;
  canActivate?: boolean;
  canRename?: boolean;
  canReorder?: boolean;
  supportsConcurrent?: boolean;
  updatedAt?: number;
}

export type PluginAccountActionKind =
  | "add"
  | "activate"
  | "remove"
  | "setEnabled"
  | "rename"
  | "reorder"
  | "refreshQuota"
  | "setBalance";

export interface PluginAccountActionParams {
  action: PluginAccountActionKind;
  accountId?: string;
  enabled?: boolean;
  label?: string;
  order?: string[];
  strategy?: string;
  params?: Record<string, unknown>;
}

export interface PluginAccountActionResult extends PluginActionResult {
  accounts?: PluginAccountsSnapshot;
}

export interface PluginAccountSelectParams {
  sessionId?: string;
  model?: string;
  strategy: string;
  accounts: PluginAccountInfo[];
  activeAccountId?: string | null;
  exclude?: string[];
}

export interface PluginAccountSelectResult {
  accountId: string | null;
  strategy?: string;
  reason?: string;
}

export interface PluginStatusBadge {
  label: LocalizedText;
  tone?: "neutral" | "success" | "warning" | "error" | "accent";
}

export interface PluginStatusRow {
  label: LocalizedText;
  value: LocalizedText;
  badge?: PluginStatusBadge;
  monospace?: boolean;
  copyValue?: string;
  action?: PluginActionSpec;
}

export interface PluginStatusBanner {
  tone: "info" | "success" | "warning" | "error";
  title?: LocalizedText;
  message: LocalizedText;
  actions?: PluginActionSpec[];
}

export interface PluginStatusCard {
  id: string;
  title: LocalizedText;
  subtitle?: LocalizedText;
  badge?: PluginStatusBadge;
  rows?: PluginStatusRow[];
  quotaGroups?: PluginQuotaGroup[];
  progress?: { value?: number | null; label?: LocalizedText };
  actions?: PluginActionSpec[];
  banner?: PluginStatusBanner;
}

export interface PluginStatusPanel {
  setupStage?:
    | "idle"
    | "checking"
    | "needsInstall"
    | "installing"
    | "needsSignIn"
    | "signingIn"
    | "ready"
    | "error";
  setupMessage?: LocalizedText;
  cards: PluginStatusCard[];
  account?: string | null;
  version?: string | null;
  latestVersion?: string | null;
}

export interface PluginActionResult {
  ok: boolean;
  message?: LocalizedText;
  openUrl?: string;
  refreshStatus?: boolean;
  refreshModels?: boolean;
  refreshQuota?: boolean;
  data?: unknown;
}

export interface PromptInputOptions {
  title: LocalizedText;
  message?: LocalizedText;
  placeholder?: LocalizedText;
  defaultValue?: string;
  secret?: boolean;
  confirmLabel?: LocalizedText;
  cancelLabel?: LocalizedText;
}

export type PromptFormValue = string | number | boolean;

export type PromptFormValues = Record<string, PromptFormValue>;

export interface PromptFormEnumOption {
  value: string;
  label: LocalizedText;
}

export interface PromptFormStringField {
  key: string;
  type: "string";
  label: LocalizedText;
  description?: LocalizedText;
  placeholder?: LocalizedText;
  defaultValue?: string;
  required?: boolean;
  secret?: boolean;
  multiline?: boolean;
}

export interface PromptFormNumberField {
  key: string;
  type: "number";
  label: LocalizedText;
  description?: LocalizedText;
  placeholder?: LocalizedText;
  defaultValue?: number;
  required?: boolean;
  min?: number;
  max?: number;
  integer?: boolean;
}

export interface PromptFormBooleanField {
  key: string;
  type: "boolean";
  label: LocalizedText;
  description?: LocalizedText;
  defaultValue?: boolean;
}

export interface PromptFormEnumField {
  key: string;
  type: "enum";
  label: LocalizedText;
  description?: LocalizedText;
  options: PromptFormEnumOption[];
  defaultValue?: string;
  required?: boolean;
}

export type PromptFormField =
  | PromptFormStringField
  | PromptFormNumberField
  | PromptFormBooleanField
  | PromptFormEnumField;

export interface PromptFormOptions {
  title: LocalizedText;
  message?: LocalizedText;
  fields: PromptFormField[];
  confirmLabel?: LocalizedText;
  cancelLabel?: LocalizedText;
}

export interface DownloadAssetOptions {
  url: string;
  destPath: string;
  sha256?: string;
  sha512?: string;
  allowedPrefixes?: string[];
}

export interface AuxiliaryPromptParams {
  prompt: string;
  systemPrompt?: string;
  model?: string;
  effort?: string;
  maxTokens?: number;
  cwd?: string;
}

export interface CredentialSyncResult {
  changed: boolean;
  switched?: boolean;
  account?: string | null;
  fingerprint?: string | null;
}

export interface ModelListResult {
  models: KernelOption[];
  effortsByModel?: Record<string, KernelOption[]>;
  defaultEfforts?: KernelOption[];
  contextsByModel?: Record<string, KernelOption[]>;
  defaultContexts?: KernelOption[];
  fastByModel?: Record<string, KernelOption[]>;
  defaultFast?: KernelOption[];
  account?: string | null;
}

export interface InitializeParams {
  protocolVersion: 1 | 2;
  appVersion: string;
  platform: string;
  arch: string;
  dataDir: string;
  pluginDataDir: string;
  locale: string;
  config: Record<string, unknown>;
  secrets: Record<string, string>;
  proxyEnv: Record<string, string>;
  hostInfo?: PluginHostInfo;
}

// --- Host, Catalog, Session, Definition --------------------------------------

export type LogLevel = "debug" | "info" | "warn" | "error";

export interface ConfigUpdateEvent {
  config: Record<string, unknown>;
  secrets: Record<string, string>;
  proxyEnv: Record<string, string>;
}

export interface ModelProxyModelDetail {
  id: string;
  label?: string;
  contextWindow?: number;
  efforts?: string[];
  images?: boolean;
}

export interface ModelProxyProvider {
  id: string;
  name: string;
  protocol: string;
  baseUrl: string;
  models: string[];
  modelDetails?: ModelProxyModelDetail[];
  mainModel?: string | null;
  connected?: boolean;
}

export interface ModelProxyDefault {
  providerId: string;
  model: string;
  baseUrl: string;
}

export interface ModelProxyInfo {
  baseUrl: string;
  token: string;
  default?: ModelProxyDefault;
  providers: ModelProxyProvider[];
}

export interface KernelHostContext {
  protocolVersion: number;
  appVersion: string;
  platform: string;
  arch: string;
  dataDir: string;
  pluginDataDir: string;
  locale: string;
  config: Record<string, unknown>;
  secrets: Record<string, string>;
  proxyEnv: Record<string, string>;
  /** Merged `process.env` and `proxyEnv`. */
  env: Record<string, string | undefined>;
  hostInfo: PluginHostInfo;
  log(level: LogLevel, message: string, data?: unknown): void;
  openUrl(url: string): Promise<boolean>;
  beforeEdit(instanceId: string, path: string): Promise<void>;
  afterEdit(instanceId: string, path: string): Promise<void>;
  onConfigUpdated(cb: (update: ConfigUpdateEvent) => void): () => void;
  reportActionProgress(
    actionId: string,
    progress: number | null,
    message?: LocalizedText,
  ): void;
  reportQuotaUpdated(quota: PluginQuotaSnapshot | null): void;
  reportAccountsUpdated(accounts: PluginAccountsSnapshot | null): void;
  reportStatusUpdated(status: PluginStatusPanel): void;
  reportModelsUpdated(result: ModelListResult): void;
  promptInput(opts: PromptInputOptions): Promise<string | null>;
  promptForm(opts: PromptFormOptions): Promise<PromptFormValues | null>;
  downloadAsset(
    opts: DownloadAssetOptions,
  ): Promise<{ path: string; size?: number }>;
  forwardLoopback(
    remotePort: number,
  ): Promise<{ localPort: number; id: string }>;
  closeLoopback(id: string): Promise<void>;
  modelProxy?(options?: { prompt?: boolean }): Promise<ModelProxyInfo | null>;
  readLocalCredentials(): Promise<Record<string, unknown> | null>;
  mcpCall(
    server: string,
    message: Record<string, unknown>,
    instanceId?: string,
  ): Promise<Record<string, unknown> | null>;
  storeNote(
    instanceId: string,
    note: Record<string, unknown>,
    op?: "note" | "append",
  ): void;
  readStoreChain(
    instanceId: string,
    options?: {
      knownLeaf?: string | null;
      knownLength?: number;
    },
  ): Promise<{
    chain: Record<string, unknown>[];
    unchanged?: boolean;
    extras?: Record<string, unknown>[];
    file?: string | null;
    sessionId?: string | null;
    leaf?: string | null;
  }>;
  getSecret(key: string): Promise<string | null>;
  setSecret(key: string, value: string): Promise<void>;
  deleteSecret(key: string): Promise<void>;
}

export interface KernelCatalog {
  projects(ctx: KernelHostContext): Promise<ProjectRecord[]>;
  sessionsIn?(cwd: string, ctx: KernelHostContext): Promise<SessionRecord[]>;
  delete?(id: string, ctx: KernelHostContext, cwd?: string): Promise<void>;
  moveSessions?(
    from: string,
    to: string,
    ctx: KernelHostContext,
  ): Promise<number>;
}

export interface KernelSessionContext {
  instanceId: string;
  cwd?: string;
  resume?: SessionRecord;
  settings: Record<string, string>;
  workspace?: KernelWorkspace;
  mcpServers: McpHttpServerConfig[];
  sdkServers: string[];
  brief?: ForeignBrief;
  switches?: Record<string, unknown>;
  persist?: boolean;
  approvesAll?: boolean;
  autocompact?: number;
  permissionMode?: string;
  effort?: string;
  fast?: string;
  thinking?: boolean;
  model?: string;
  /** Account id selected for this session when multi-account is enabled. */
  accountId?: string;
  /** Shared BaoCode `SessionStore` session identifier. */
  sessionId?: string;
  handoffDir?: string;
  hostInfo: PluginHostInfo;
  host: KernelHostContext;
  emit: SessionEmitter;
  /** Sends a `session/stream` notification for `claude-stream` plugins. */
  emitStream(message: Record<string, unknown>): void;
  beforeEdit(path: string): Promise<void>;
  afterEdit(path: string): Promise<void>;
}

export interface McpActionParams {
  action: "refresh" | "setEnabled" | "reconnect" | "authenticate";
  name?: string;
  enabled?: boolean;
}

export interface KernelSession {
  prepare?(emit: SessionEmitter): Promise<void> | void;
  release?(): Promise<void> | void;
  restart?(): Promise<void> | void;
  send(turn: KernelTurn, emit: SessionEmitter): Promise<void> | void;
  cancel?(): Promise<void> | void;
  answer?(
    requestId: string,
    answer: InteractionAnswer,
  ): Promise<void> | void;
  select?(
    kind: KernelChoiceKind | string,
    id: string,
    model?: string,
  ): Promise<void> | void;
  suggestFiles?(query: string): Promise<Array<string | { path: string }>>;
  loadEarlier?(): Promise<void> | void;
  rename?(title: string): Promise<void> | void;
  rewind?(params: {
    itemId: string;
    index: number;
    turns: number;
    lastSeen?: string;
  }): Promise<boolean> | boolean;
  fork?(params: {
    before?: string;
    title: string;
  }): Promise<SessionRecord | null> | SessionRecord | null;
  revertChanges?(sinceTurn: string): Promise<void> | void;
  stopTask?(taskId: string): Promise<void> | void;
  moveToBackground?(toolUseId: string): Promise<void> | void;
  cancelQueued?(turnId: string): Promise<boolean> | boolean;
  sendQueuedNow?(turnId: string): Promise<void> | void;
  moveQueued?(turnId: string, index: number): Promise<void> | void;
  startBuilding?(): Promise<void> | void;
  refreshUsage?(force?: boolean): Promise<void> | void;
  mcp?(params: McpActionParams): Promise<unknown> | unknown;
  contextUsage?(): Promise<Record<string, unknown> | null>;
  rawControl?(
    subtype: string,
    request: Record<string, unknown>,
    requestId?: string,
  ): Promise<Record<string, unknown> | void>;
  rawMessage?(message: Record<string, unknown>): Promise<void> | void;
  setConfig?(key: string, value: unknown): Promise<void> | void;
  dispose?(): Promise<void> | void;
}

export interface InitializeResult {
  capabilities?: KernelCapability[];
  descriptorOverrides?: {
    label?: LocalizedText;
    description?: LocalizedText;
  };
}

export interface KernelAccountsHandler {
  list(
    ctx: KernelHostContext,
    opts?: { refresh?: boolean },
  ): Promise<PluginAccountsSnapshot>;
  add?(
    ctx: KernelHostContext,
    params: Record<string, unknown>,
    signal: AbortSignal,
  ): Promise<PluginAccountActionResult>;
  remove?(
    ctx: KernelHostContext,
    accountId: string,
    signal: AbortSignal,
  ): Promise<PluginAccountActionResult>;
  activate?(
    ctx: KernelHostContext,
    accountId: string,
    signal: AbortSignal,
  ): Promise<PluginAccountActionResult>;
  setEnabled?(
    ctx: KernelHostContext,
    accountId: string,
    enabled: boolean,
  ): Promise<PluginAccountActionResult>;
  rename?(
    ctx: KernelHostContext,
    accountId: string,
    label: string,
  ): Promise<PluginAccountActionResult>;
  reorder?(
    ctx: KernelHostContext,
    order: string[],
  ): Promise<PluginAccountActionResult>;
  refreshQuota?(
    ctx: KernelHostContext,
    accountId?: string,
    signal?: AbortSignal,
  ): Promise<PluginAccountActionResult>;
  setBalance?(
    ctx: KernelHostContext,
    strategy: string,
  ): Promise<PluginAccountActionResult>;
  /**
   * Optional plugin-custom load-balancing hook. Invoked before `createSession`
   * and on `plugin/selectAccount`. Returning `undefined` delegates selection to
   * the runner's built-in declarative `AccountBalancer`.
   */
  selectAccount?(
    ctx: KernelHostContext,
    params: PluginAccountSelectParams,
  ): Promise<PluginAccountSelectResult | string | null | undefined>;
}

export interface KernelDefinition {
  capabilities?: KernelCapability[];
  accounts?: KernelAccountsHandler;
  initialize?(
    ctx: KernelHostContext,
  ): Promise<void | InitializeResult> | void | InitializeResult;
  shutdown?(): Promise<void> | void;
  checkHealth?(ctx: KernelHostContext): Promise<HealthCheckResult>;
  getStatus?(
    ctx: KernelHostContext,
    opts?: { refresh?: boolean },
  ): Promise<PluginStatusPanel>;
  runAction?(
    ctx: KernelHostContext,
    actionId: string,
    params: Record<string, unknown>,
    signal: AbortSignal,
  ): Promise<PluginActionResult>;
  getModels?(
    ctx: KernelHostContext,
    opts?: { refresh?: boolean },
  ): Promise<ModelListResult>;
  getQuota?(
    ctx: KernelHostContext,
    opts?: { refresh?: boolean },
  ): Promise<PluginQuotaSnapshot>;
  auxiliaryPrompt?(
    ctx: KernelHostContext,
    params: AuxiliaryPromptParams,
    signal: AbortSignal,
  ): Promise<{ text: string; usage?: Record<string, unknown> }>;
  forgetSession?(
    ctx: KernelHostContext,
    params: { sessionId: string; remoteSessionId?: string },
  ): Promise<void>;
  syncCredentials?(ctx: KernelHostContext): Promise<CredentialSyncResult>;
  warm?(ctx: KernelHostContext): Promise<void> | void;
  restoreSwarm?(
    ctx: KernelHostContext,
    params: { sessionId: string; remoteSessionId?: string },
  ): Promise<Record<string, unknown> | null>;
  readSwarmTranscript?(
    ctx: KernelHostContext,
    params: { conversationId: string },
  ): Promise<Record<string, unknown>[]>;
  exportLocalCredentials?(
    ctx: KernelHostContext,
  ): Promise<Record<string, unknown> | null>;
  catalog?: KernelCatalog;
  createSession(
    ctx: KernelSessionContext,
  ): Promise<KernelSession> | KernelSession;
}
