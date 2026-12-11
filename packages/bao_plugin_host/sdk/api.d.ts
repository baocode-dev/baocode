/**
 * Public TypeScript API for BaoCode plugins (`@baocode/api`).
 *
 * Plugins export `activate(ctx: PluginContext)` (and optionally `deactivate()`).
 * Every registration made through `ctx` is automatically owned by that plugin
 * context and cleaned up on unload — zero `subscriptions.push` boilerplate.
 */

export type Disposer = () => void;

export interface PluginErrorOptions {
  statusCode?: number;
  retryable?: boolean;
  details?: Record<string, unknown>;
}

export declare class PluginError extends Error {
  readonly code: string;
  readonly statusCode?: number;
  readonly retryable: boolean;
  readonly details?: Record<string, unknown>;

  constructor(code: string, message: string, options?: PluginErrorOptions);
}

export declare function isAbortError(error: unknown): boolean;

// --- Model Provider & Interceptor API ---------------------------------------

export interface ModelInfo {
  id: string;
  label?: string;
  contextWindow?: number;
  efforts?: string[];
  contexts?: number[];
  supportsImages?: boolean;
  kind?: 'chat' | 'image' | 'image-chat';
  metadata?: Record<string, unknown>;
}

export interface AuthResult {
  accountId: string;
  email?: string;
  plan?: string;
  accessToken?: string;
  refreshToken?: string;
  expiresAt?: string | number;
  metadata?: Record<string, unknown>;
}

export interface QuotaWindow {
  usedPercent: number;
  windowMinutes?: number;
  resetsAt?: string | number;
  label?: string;
  models?: string[];
}

export interface QuotaInfo {
  fetchedAt?: string | number;
  plan?: string;
  limitReached?: boolean;
  credits?: string;
  windows?: QuotaWindow[];
  metadata?: Record<string, unknown>;
}

export interface ModelRequest {
  providerId: string;
  model: string;
  body: Record<string, unknown>;
  headers?: Record<string, string>;
  stream?: boolean;
  effort?: string;
  fast?: boolean;
  sessionId?: string;
  accountId?: string;
  apiKey?: string;
  baseUrl?: string;
}

export interface AnthropicSseEvent {
  event: string;
  data: Record<string, unknown>;
}

export interface CallContext {
  readonly signal: AbortSignal;
}

export interface ModelAuthSpec {
  kind?: 'oauth' | 'api_key' | 'custom';
  login(
    params: Record<string, unknown>,
    ctx: CallContext,
  ): Promise<AuthResult>;
  refresh?(
    params: {
      accountId: string;
      refreshToken?: string;
      params?: Record<string, unknown>;
    },
    ctx: CallContext,
  ): Promise<AuthResult>;
}

export interface ModelProviderSpec {
  label: string;
  icon?: string;
  defaultBaseUrl?: string;
  metadata?: Record<string, unknown>;
  auth?: ModelAuthSpec;
  listModels?(
    params: { accountId?: string; apiKey?: string; baseUrl?: string },
    ctx: CallContext,
  ): Promise<ModelInfo[]>;
  getQuota?(
    params: { accountId?: string; apiKey?: string },
    ctx: CallContext,
  ): Promise<QuotaInfo | null>;
  messages(
    req: ModelRequest,
    ctx: CallContext,
  ): AsyncIterable<AnthropicSseEvent> | Promise<AsyncIterable<AnthropicSseEvent>>;
}

export type ModelNextFn = (
  req?: ModelRequest,
) => Promise<AsyncIterable<AnthropicSseEvent>>;

export type ModelInterceptorHandler = (
  req: ModelRequest,
  next: ModelNextFn,
  ctx: CallContext,
) => AsyncIterable<AnthropicSseEvent> | Promise<AsyncIterable<AnthropicSseEvent>>;

export interface ModelInterceptorOptions {
  /** Higher priority runs outermost in the onion chain (default: 0). */
  priority?: number;
}

export interface ModelsNamespace {
  provide(id: string, spec: ModelProviderSpec): Disposer;
  intercept(
    pattern: string,
    handler: ModelInterceptorHandler,
    options?: ModelInterceptorOptions,
  ): Disposer;
}

// --- Agent Kernel API -------------------------------------------------------

export interface KernelOption {
  id: string;
  label: string;
  description?: string;
  caution?: boolean;
}

export interface KernelCommand {
  name: string;
  description?: string;
  argumentHint?: string;
}

export interface KernelCapabilities {
  supportsImages?: boolean;
  supportsThinking?: boolean;
  supportsTools?: boolean;
  supportsApproval?: boolean;
  supportsQuestions?: boolean;
  supportsHandoff?: boolean;
  supportsCancel?: boolean;
  supportsModelSelection?: boolean;
  supportsModeSelection?: boolean;
  supportsPermissionSelection?: boolean;
  supportsFileEdits?: boolean;
  contextWindow?: number;
  models?: KernelOption[];
  modes?: KernelOption[];
  permissions?: KernelOption[];
  commands?: KernelCommand[];
}

export interface AskQuestionOption {
  label: string;
  description?: string;
}

export interface AskQuestion {
  prompt: string;
  header?: string;
  options: AskQuestionOption[];
  allowMultiple?: boolean;
  allowOther?: boolean;
}

export interface AskRequest {
  kind?: 'approval' | 'question';
  title: string;
  toolName?: string;
  reason?: string;
  command?: string;
  diffPath?: string;
  previewText?: string;
  alwaysAllowLabel?: string;
  questions?: AskQuestion[];
  metadata?: Record<string, unknown>;
}

export interface AskResponse {
  kind: 'approval' | 'question';
  decision?: 'allow_once' | 'allow_always' | 'deny';
  approved?: boolean;
  message?: string;
  picks?: string[][];
  skipped?: boolean;
}

export interface KernelSessionHostBridge {
  readonly id: string;
  /** Suspends the turn and waits for the host user to answer or approve. */
  ask(req: AskRequest): Promise<AskResponse>;
}

// --- Location-Transparent Execution Environment (Local / SSH Remote) --------

export type HostOs = 'macos' | 'linux' | 'windows';

export interface HostPlatformInfo {
  readonly os: HostOs;
  readonly isRemote: boolean;
  /** SSH / WSL host identifier when `isRemote` is true (e.g. `'devbox'`). */
  readonly hostId?: string;
  /** User home directory on the target execution machine, when known. */
  readonly homeDir?: string;
}

export interface HostSpawnOptions {
  /**
   * Working directory on the target execution machine (native target path).
   * Defaults to the session's `cwd` when omitted.
   */
  cwd?: string;
  /**
   * Environment overrides merged on top of the target machine's login-shell
   * environment. Set a value to `''` to clear an inherited variable.
   */
  env?: Record<string, string>;
  /**
   * Logical name -> UTF-8 content written by the host into owner-only (0600)
   * temporary files on the target machine BEFORE spawning the process.
   *
   * Reference paths in `args` or `env` values using `${tempFile:<name>}`
   * (e.g. `args: ['--settings', '${tempFile:settings.json}']`). Actual paths
   * are also returned on `proc.tempFilePaths[name]`. Logical names must be
   * plain filenames (no `/`, `\`, or `..`).
   *
   * Every created temporary file is automatically deleted by the host when the
   * process exits, fails to spawn, is killed, or the session is disposed.
   */
  tempFiles?: Record<string, string>;
}

export interface HostProcess {
  readonly pid?: number;
  /** Actual target-machine paths created for each key in `opts.tempFiles`. */
  readonly tempFilePaths: Readonly<Record<string, string>>;
  /** Write UTF-8 text data to child stdin. */
  write(data: string): Promise<void>;
  /** Close child stdin pipe (EOF). */
  closeStdin(): Promise<void>;
  /** UTF-8 text chunks streamed from child stdout (not guaranteed line-aligned). */
  readonly stdout: AsyncIterable<string>;
  /** UTF-8 text chunks streamed from child stderr (not guaranteed line-aligned). */
  readonly stderr: AsyncIterable<string>;
  /** Resolves with the child exit code once the process terminates. */
  readonly exitCode: Promise<number>;
  /**
   * Terminate the child process. Default `'SIGTERM'`; pass `'SIGKILL'` (or
   * `'KILL'`) to force-kill.
   */
  kill(signal?: string): Promise<void>;
}

export type HostFsEntryType = 'file' | 'directory' | 'symlink' | 'other';

export interface HostDirEntry {
  name: string;
  path: string;
  type: HostFsEntryType;
}

export interface HostFileStat {
  exists: boolean;
  type?: HostFsEntryType;
  size?: number;
  mtimeMs?: number;
}

export interface HostFs {
  readText(path: string): Promise<string>;
  writeText(path: string, content: string): Promise<void>;
  exists(path: string): Promise<boolean>;
  listDir(path: string): Promise<HostDirEntry[]>;
  stat(path: string): Promise<HostFileStat>;
  mkdir(path: string, opts?: { recursive?: boolean }): Promise<void>;
  remove(path: string, opts?: { recursive?: boolean }): Promise<void>;
}

export interface KernelHostEnv {
  readonly platform: HostPlatformInfo;
  /** Locate an executable on the target machine's login-shell PATH, or null if missing. */
  which(executable: string): Promise<string | null>;
  /** Spawn a child process on the target machine (local or SSH remote). */
  spawn(
    executable: string,
    args: string[],
    opts?: HostSpawnOptions,
  ): Promise<HostProcess>;
  /** Filesystem operations on the target machine (local or SSH remote). */
  readonly fs: HostFs;
}

export interface CreateKernelSessionInput {
  /**
   * Working directory in the target machine's native path format (already
   * stripped of `ssh://<host>` when `host.platform.isRemote` is true).
   */
  cwd?: string;
  handoff?: string;
  /**
   * Loopback URL of BaoCode's ModelProxy reachable FROM the target machine
   * (automatically reverse-forwarded over SSH onto `127.0.0.1:<remotePort>`
   * when `host.platform.isRemote` is true).
   */
  proxyUrl?: string;
  proxyToken?: string;
  settings: Record<string, unknown>;
  workspaceFolders: string[];
  resumeSessionId?: string;
  session: KernelSessionHostBridge;
  /** Location-transparent execution environment (local or SSH remote). */
  host: KernelHostEnv;
}

export interface KernelImageAttachment {
  mediaType: string;
  base64Data: string;
  name?: string;
}

export interface KernelTurn {
  id: string;
  text: string;
  mentions?: string[];
  notes?: string[];
  images?: KernelImageAttachment[];
  settings?: Record<string, unknown>;
}

export interface KernelPlanEntry {
  id?: string;
  content: string;
  status: 'pending' | 'in_progress' | 'completed' | 'failed';
  priority?: 'low' | 'medium' | 'high';
}

export type KernelEvent =
  | { type: 'text'; text: string; itemId?: string }
  | { type: 'thinking'; text: string; itemId?: string; tokens?: number }
  | {
      type: 'tool_start';
      toolCallId: string;
      name: string;
      input?: Record<string, unknown>;
      title?: string;
    }
  | {
      type: 'tool_input_delta';
      toolCallId: string;
      /** Incremental JSON fragment (e.g. Claude `input_json_delta`). */
      partialJson?: string;
      /** Updated/merged structured input (e.g. ACP `tool_call_update`). */
      input?: Record<string, unknown>;
      /** Updated display title. */
      title?: string;
      /** Incremental streaming output chunk (e.g. Codex command output or ACP tool output). */
      outputDelta?: string;
    }
  | {
      type: 'tool_end';
      toolCallId: string;
      output?: unknown;
      isError?: boolean;
      metadata?: Record<string, unknown>;
    }
  | {
      type: 'file_edit';
      path: string;
      kind?: 'created' | 'modified' | 'deleted';
      diff?: string;
      originalContent?: string;
    }
  | {
      type: 'plan_written';
      /** Path to the written plan file on the target machine, when file-backed. */
      path?: string;
      /** Structured plan steps (e.g. ACP `plan` update). */
      entries?: KernelPlanEntry[];
    }
  | {
      type: 'usage';
      inputTokens?: number;
      outputTokens?: number;
      cacheReadTokens?: number;
      cacheWriteTokens?: number;
      costUsd?: number;
      contextWindow?: number;
    }
  | { type: 'activity'; activity: 'waiting' | 'compacting' | null }
  | { type: 'session_id'; sessionId: string }
  | { type: 'session_renamed'; title: string; automatic?: boolean }
  | { type: 'error'; message: string; code?: string; recoverable?: boolean }
  | {
      type: 'done';
      interrupted?: boolean;
      durationMs?: number;
      usage?: {
        inputTokens?: number;
        outputTokens?: number;
        cacheReadTokens?: number;
        cacheWriteTokens?: number;
        costUsd?: number;
        contextWindow?: number;
      };
    };

export interface KernelSession {
  /** Optional external CLI session/thread id known eagerly upon creation. */
  readonly externalSessionId?: string;
  /** Optional session metadata surfaced on the host's session handle. */
  readonly metadata?: Record<string, unknown>;
  send(
    turn: KernelTurn,
    signal: AbortSignal,
  ): AsyncIterable<KernelEvent> | Promise<AsyncIterable<KernelEvent>>;
  updateSettings?(settings: Record<string, unknown>): void | Promise<void>;
  dispose?(): void | Promise<void>;
}

export interface KernelProviderSpec {
  label: string;
  icon?: string;
  description?: string;
  capabilities?: KernelCapabilities;
  metadata?: Record<string, unknown>;
  createSession(
    input: CreateKernelSessionInput,
  ): KernelSession | Promise<KernelSession>;
}

export interface KernelsNamespace {
  provide(id: string, spec: KernelProviderSpec): Disposer;
}

// --- Host Services API ------------------------------------------------------

export interface LoopbackAuthOptions {
  callbackPath?: string;
  port?: number;
  timeoutMs?: number;
}

export interface LoopbackAuthResult {
  callbackUrl: string;
  query: Record<string, string>;
}

export interface AuthNamespace {
  openLoopback(
    url: string,
    options?: LoopbackAuthOptions,
  ): Promise<LoopbackAuthResult>;
}

export interface SecretsNamespace {
  get(key: string): Promise<string | null>;
  set(key: string, value: string): Promise<void>;
  delete(key: string): Promise<void>;
}

export interface ConfigNamespace {
  get<T = unknown>(key?: string): Promise<T | undefined>;
}

export interface StateNamespace {
  get<T = unknown>(key: string): Promise<T | undefined>;
  set<T = unknown>(key: string, value: T | null): Promise<void>;
}

export interface LoggerNamespace {
  debug(message: string, details?: Record<string, unknown>): void;
  info(message: string, details?: Record<string, unknown>): void;
  warn(message: string, details?: Record<string, unknown>): void;
  error(message: string, details?: Record<string, unknown>): void;
}

export interface PluginContext {
  readonly pluginId: string;
  readonly version: string;
  readonly rootDir: string;
  readonly models: ModelsNamespace;
  readonly kernels: KernelsNamespace;
  readonly auth: AuthNamespace;
  readonly secrets: SecretsNamespace;
  readonly config: ConfigNamespace;
  readonly state: StateNamespace;
  readonly log: LoggerNamespace;
  onDispose(cleanup: () => void | Promise<void>): void;
}

export interface PluginModule {
  activate(ctx: PluginContext): void | Promise<void>;
  deactivate?(): void | Promise<void>;
}

// --- SSE Helpers ------------------------------------------------------------

export declare function sseEvent(
  event: string,
  data: Record<string, unknown>,
): AnthropicSseEvent;

export declare function createTextSseEvents(options: {
  id?: string;
  model: string;
  chunks: Iterable<string> | AsyncIterable<string>;
  inputTokens?: number;
  outputTokens?: number;
  stopReason?: string;
}): AsyncGenerator<AnthropicSseEvent, void, void>;
