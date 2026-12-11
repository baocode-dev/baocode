import {
  PluginError,
  type AskRequest,
  type AskResponse,
  type CreateKernelSessionInput,
  type HostOs,
  type KernelEvent,
  type KernelHostEnv,
  type KernelSession,
  type KernelTurn,
  type LoggerNamespace,
} from '@baocode/api';
import {
  AGY_INITIALIZE_PARAMS,
  AcpToolCallState,
  buildApprovalAskRequest,
  buildAutoElicitContent,
  buildAcpPromptBlocks,
  buildUnifiedDiff,
  extractAcpUsage,
  formatAcpErrorDetail,
  formatAcpToolResult,
  formatHandoffReminder,
  isAgySignInRequired,
  mapAcpPlanUpdate,
  mapAcpToolUse,
  mapQuestionPicksToElicitationContent,
  mapStepsToPlanEntries,
  parseAgyQuestionForm,
  parsePermissionOptions,
  parseSlashCommand,
  permissionOutcome,
  pickPermissionOptionId,
  withoutReminders,
  type AcpUsageSnapshot,
} from './acp_mapping.ts';
import { AcpConnection, AcpError, type JsonObject } from './acp_rpc.ts';

export interface AntigravityAcpConfig {
  executable?: string;
  geminiDir?: string;
  extraArgs?: string[];
  disableTelemetry?: boolean;
  cancelGraceMs?: number;
  approvesAll?: boolean;
}

const DEFAULT_CANCEL_GRACE_MS = 15_000;

const APPENDED_SYSTEM_PROMPT =
  "Notes from BaoCode, the app you run in, come in <system-reminder> tags in the user's messages: take them in, without mentioning them to the user. One may tell you what was said and done in this conversation with another model while you were not in it.";

// --- Location-Transparent Path Helpers --------------------------------------

export function joinTargetPath(os: HostOs, ...segments: string[]): string {
  const sep = os === 'windows' ? '\\' : '/';
  const cleaned: string[] = [];
  for (let i = 0; i < segments.length; i++) {
    const seg = segments[i];
    if (!seg) continue;
    if (cleaned.length === 0) {
      cleaned.push(seg.replace(/[/\\]+$/, '') || (seg.startsWith('/') ? '/' : ''));
    } else {
      const stripped = seg.replace(/^[/\\]+/, '').replace(/[/\\]+$/, '');
      if (stripped) cleaned.push(stripped);
    }
  }
  if (cleaned.length === 0) return '';
  if (cleaned[0] === '/') {
    return `/${cleaned.slice(1).join('/')}`;
  }
  return cleaned.join(sep);
}

function normalizePathCompare(p: string): string {
  return p.replace(/\\/g, '/').replace(/\/+$/, '');
}

export interface ResolvedAgyTarget {
  readonly executable: string;
  readonly geminiDir?: string;
}

function managedRootsFor(host: KernelHostEnv): string[] {
  const home = host.platform.homeDir?.trim();
  if (!home) return [];
  const os = host.platform.os;
  const roots: string[] = [];

  if (host.platform.isRemote) {
    roots.push(joinTargetPath(os, home, '.baocode-server', 'data', 'antigravity'));
  }

  if (os === 'macos') {
    roots.push(
      joinTargetPath(
        os,
        home,
        'Library',
        'Application Support',
        'baocode',
        'antigravity',
      ),
    );
  } else if (os === 'windows') {
    roots.push(
      joinTargetPath(os, home, 'AppData', 'Roaming', 'baocode', 'antigravity'),
    );
  } else {
    roots.push(
      joinTargetPath(os, home, '.local', 'share', 'baocode', 'antigravity'),
    );
  }

  if (!host.platform.isRemote) {
    roots.push(joinTargetPath(os, home, '.baocode-server', 'data', 'antigravity'));
  }

  return roots;
}

async function resolveManagedBinary(
  host: KernelHostEnv,
  root: string,
): Promise<ResolvedAgyTarget | undefined> {
  const os = host.platform.os;
  const exeSuffix = os === 'windows' ? '.exe' : '';
  const currentFile = joinTargetPath(os, root, 'bin', 'current');
  if (!(await host.fs.exists(currentFile))) return undefined;

  let version: string;
  try {
    version = (await host.fs.readText(currentFile)).trim();
  } catch {
    return undefined;
  }
  if (!version || /[/\\]/.test(version) || version.includes('..')) {
    return undefined;
  }

  const binPath = joinTargetPath(
    os,
    root,
    'bin',
    version,
    `antigravity${exeSuffix}`,
  );
  if (!(await host.fs.exists(binPath))) return undefined;

  return {
    executable: binPath,
    geminiDir: joinTargetPath(os, root, 'home'),
  };
}

function standardBinaryCandidates(host: KernelHostEnv): string[] {
  const os = host.platform.os;
  const home = host.platform.homeDir?.trim();
  const names =
    os === 'windows' ? ['antigravity.exe', 'agy.exe'] : ['antigravity', 'agy'];
  const dirs: string[] = [];

  if (home) {
    if (os === 'windows') {
      dirs.push(
        joinTargetPath(os, home, '.antigravity', 'bin'),
        joinTargetPath(os, home, '.local', 'bin'),
      );
    } else {
      dirs.push(
        joinTargetPath(os, home, '.local', 'bin'),
        joinTargetPath(os, home, '.antigravity', 'bin'),
        joinTargetPath(os, home, '.gemini', 'antigravity-cli', 'bin'),
      );
    }
  }

  if (os !== 'windows') {
    dirs.push('/usr/local/bin');
    if (os === 'macos') dirs.push('/opt/homebrew/bin');
  }

  const candidates: string[] = [];
  for (const dir of dirs) {
    for (const name of names) {
      candidates.push(joinTargetPath(os, dir, name));
    }
  }
  return candidates;
}

/**
 * Locates the Antigravity CLI executable (`antigravity` / `agy`) and optional
 * managed `--gemini-dir` strictly via `host.which` and `host.fs` so local and
 * SSH remote hosts behave identically without touching local OS APIs.
 */
export async function resolveAgyTarget(
  host: KernelHostEnv,
  config: AntigravityAcpConfig,
): Promise<ResolvedAgyTarget> {
  const explicitGeminiDir = config.geminiDir?.trim() || undefined;
  const explicitExe = config.executable?.trim();

  if (explicitExe) {
    if (explicitExe.includes('/') || explicitExe.includes('\\')) {
      if (await host.fs.exists(explicitExe)) {
        return { executable: explicitExe, geminiDir: explicitGeminiDir };
      }
      throw new PluginError(
        'AGY_NOT_INSTALLED',
        `Configured Antigravity executable does not exist on target host: ${explicitExe}`,
        {
          details: {
            executable: explicitExe,
            isRemote: host.platform.isRemote,
            hostId: host.platform.hostId,
          },
        },
      );
    }
    const found = await host.which(explicitExe);
    if (found) {
      return { executable: found, geminiDir: explicitGeminiDir };
    }
    throw new PluginError(
      'AGY_NOT_INSTALLED',
      `Configured Antigravity executable "${explicitExe}" was not found on PATH.`,
      {
        details: {
          executable: explicitExe,
          isRemote: host.platform.isRemote,
          hostId: host.platform.hostId,
        },
      },
    );
  }

  const managedRoots = managedRootsFor(host);

  const resolveDefaultGeminiDir = async (): Promise<string | undefined> => {
    if (explicitGeminiDir) return explicitGeminiDir;
    for (const root of managedRoots) {
      const homeDir = joinTargetPath(host.platform.os, root, 'home');
      if (await host.fs.exists(homeDir)) {
        return homeDir;
      }
    }
    return undefined;
  };

  // 1. Prefer PATH discovery via host.which (handles system-installed binaries
  //    on both local and SSH remote hosts).
  for (const name of ['antigravity', 'agy']) {
    const resolved = await host.which(name);
    if (resolved) {
      return {
        executable: resolved,
        geminiDir: await resolveDefaultGeminiDir(),
      };
    }
  }

  // 2. Check BaoCode's managed Antigravity installation on target host.
  for (const root of managedRoots) {
    const managed = await resolveManagedBinary(host, root);
    if (managed) {
      return {
        executable: managed.executable,
        geminiDir: explicitGeminiDir ?? managed.geminiDir,
      };
    }
  }

  // 3. Probe standard user install directories via host.fs.
  for (const candidate of standardBinaryCandidates(host)) {
    if (await host.fs.exists(candidate)) {
      return {
        executable: candidate,
        geminiDir: await resolveDefaultGeminiDir(),
      };
    }
  }

  const targetDesc = host.platform.isRemote
    ? `remote host "${host.platform.hostId ?? 'ssh'}"`
    : 'this machine';
  throw new PluginError(
    'AGY_NOT_INSTALLED',
    `Antigravity CLI (antigravity / agy) is not installed on ${targetDesc}.`,
    {
      details: {
        isRemote: host.platform.isRemote,
        hostId: host.platform.hostId,
        os: host.platform.os,
      },
    },
  );
}

// --- Async Event Queue ------------------------------------------------------

class AsyncEventQueue<T> implements AsyncIterable<T> {
  private readonly buffer: T[] = [];
  private readonly waiters: Array<{
    resolve: (result: IteratorResult<T>) => void;
    reject: (error: unknown) => void;
  }> = [];
  private ended = false;
  private failure: unknown = undefined;
  private hasFailure = false;

  push(item: T): void {
    if (this.ended) return;
    const waiter = this.waiters.shift();
    if (waiter) {
      waiter.resolve({ value: item, done: false });
    } else {
      this.buffer.push(item);
    }
  }

  end(): void {
    if (this.ended) return;
    this.ended = true;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.resolve({ value: undefined as unknown as T, done: true });
    }
  }

  fail(error: unknown): void {
    if (this.ended) return;
    this.ended = true;
    this.failure = error;
    this.hasFailure = true;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.reject(error);
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<T> {
    return {
      next: (): Promise<IteratorResult<T>> => {
        if (this.buffer.length > 0) {
          return Promise.resolve({ value: this.buffer.shift()!, done: false });
        }
        if (this.ended) {
          if (this.hasFailure) {
            return Promise.reject(this.failure);
          }
          return Promise.resolve({ value: undefined as unknown as T, done: true });
        }
        return new Promise((resolve, reject) => {
          this.waiters.push({ resolve, reject });
        });
      },
      return: (): Promise<IteratorResult<T>> => {
        this.end();
        return Promise.resolve({ value: undefined as unknown as T, done: true });
      },
    };
  }
}

// --- Active Turn State ------------------------------------------------------

interface AllowRule {
  toolName: string;
  command?: string;
}

interface ActiveTurnState {
  readonly turnId: string;
  readonly startedAt: number;
  readonly signal: AbortSignal;
  readonly queue: AsyncEventQueue<KernelEvent>;
  readonly calls: Map<string, AcpToolCallState>;
  readonly deniedCallIds: Set<string>;
  cancelled: boolean;
  blockCounter: number;
  activeBlockKind: 'text' | 'thinking' | null;
  activeItemId?: string;
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens: number;
  cacheWriteTokens: number;
  thoughtTokens: number;
  costUsd?: number;
}

// --- Antigravity ACP Kernel Session -----------------------------------------

export class AntigravityAcpSession implements KernelSession {
  private readonly host: KernelHostEnv;
  private readonly sessionBridge: CreateKernelSessionInput['session'];
  private readonly cwd?: string;
  private readonly workspaceFolders: string[];
  private readonly log?: LoggerNamespace;
  private readonly config: AntigravityAcpConfig;

  private settings: Record<string, unknown>;
  private handoffMarkdown?: string;
  private handoffConsumed = false;

  private connection: AcpConnection | null = null;
  private startingFlight: Promise<string> | null = null;
  private agySessionId?: string;
  private lastReportedSessionId?: string;
  private resumeSessionId?: string;
  private isOpen = false;
  private disposed = false;

  private currentModel?: string;
  private currentEffort?: string;
  private permissionMode = 'default';
  private currentAcpMode?: string;
  private lastContextWindow?: number;
  private lastContextUsed?: number;

  private readonly allowRules: AllowRule[] = [];
  private activeTurn: ActiveTurnState | null = null;
  private readonly activeAskCancels = new Set<() => void>();

  constructor(
    input: CreateKernelSessionInput,
    config: AntigravityAcpConfig = {},
    log?: LoggerNamespace,
  ) {
    this.host = input.host;
    this.sessionBridge = input.session;
    this.cwd = input.cwd;
    this.workspaceFolders = [...input.workspaceFolders];
    this.handoffMarkdown = input.handoff;
    this.resumeSessionId = input.resumeSessionId;
    this.settings = { ...input.settings };
    this.config = config;
    this.log = log;

    this.applyLocalSettings(this.settings);
  }

  get externalSessionId(): string | undefined {
    return this.agySessionId ?? this.resumeSessionId;
  }

  get currentAgySessionId(): string | undefined {
    return this.agySessionId;
  }

  async *send(
    turn: KernelTurn,
    signal: AbortSignal,
  ): AsyncGenerator<KernelEvent, void, void> {
    const startedAt = Date.now();
    if (this.disposed || signal.aborted) {
      yield {
        type: 'done',
        interrupted: true,
        durationMs: Date.now() - startedAt,
      };
      return;
    }

    if (turn.settings && Object.keys(turn.settings).length > 0) {
      await this.updateSettings(turn.settings);
    }

    const queue = new AsyncEventQueue<KernelEvent>();
    const turnState: ActiveTurnState = {
      turnId: turn.id,
      startedAt,
      signal,
      queue,
      calls: new Map(),
      deniedCallIds: new Set(),
      cancelled: false,
      blockCounter: 0,
      activeBlockKind: null,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      thoughtTokens: 0,
    };
    this.activeTurn = turnState;

    const slash = parseSlashCommand(turn.text);
    const isCompact = slash?.name === 'compact';

    let cancelGraceTimer: ReturnType<typeof setTimeout> | undefined;
    const clearCancelGrace = () => {
      if (cancelGraceTimer !== undefined) {
        clearTimeout(cancelGraceTimer);
        cancelGraceTimer = undefined;
      }
    };

    const onAbort = () => {
      if (turnState.cancelled) return;
      turnState.cancelled = true;
      this.cancelAllPendingAsks();
      if (this.connection && this.agySessionId) {
        this.connection.notify('session/cancel', {
          sessionId: this.agySessionId,
        });
      }
      const graceMs =
        typeof this.config.cancelGraceMs === 'number' &&
        this.config.cancelGraceMs >= 0
          ? this.config.cancelGraceMs
          : DEFAULT_CANCEL_GRACE_MS;
      clearCancelGrace();
      cancelGraceTimer = setTimeout(() => {
        if (this.activeTurn === turnState) {
          void this.dropConnection({ force: false });
        }
      }, graceMs);
    };

    signal.addEventListener('abort', onAbort, { once: true });

    const runPromise = this.executeTurn(turn, turnState, isCompact).finally(
      () => {
        clearCancelGrace();
        signal.removeEventListener('abort', onAbort);
        if (this.activeTurn === turnState) {
          this.activeTurn = null;
        }
        queue.end();
      },
    );

    try {
      for await (const event of queue) {
        yield event;
      }
    } finally {
      if (!turnState.cancelled && this.activeTurn === turnState) {
        // Consumer exited the async generator early.
        onAbort();
      }
      await runPromise.catch(() => {});
    }
  }

  async updateSettings(nextSettings: Record<string, unknown>): Promise<void> {
    if (this.disposed) return;
    const prevModel = this.currentModel;
    const prevEffort = this.currentEffort;
    const prevAcpMode = this.desiredAcpMode();

    this.settings = { ...this.settings, ...nextSettings };
    this.applyLocalSettings(this.settings);

    if (!this.isOpen || !this.connection || !this.agySessionId) return;

    if (this.currentModel !== prevModel && this.currentModel) {
      await this.applyConfigOption('model', this.currentModel);
    }
    if (this.currentEffort !== prevEffort && this.currentEffort) {
      await this.applyConfigOption('thought_level', this.currentEffort);
    }
    const nextAcpMode = this.desiredAcpMode();
    if (nextAcpMode !== prevAcpMode) {
      await this.syncAcpMode();
    }
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    if (this.activeTurn) {
      this.activeTurn.cancelled = true;
      if (this.connection && this.agySessionId) {
        this.connection.notify('session/cancel', {
          sessionId: this.agySessionId,
        });
      }
    }
    this.cancelAllPendingAsks();
    await this.dropConnection({ force: false });
  }

  // --- Turn Execution -------------------------------------------------------

  private async executeTurn(
    turn: KernelTurn,
    turnState: ActiveTurnState,
    isCompact: boolean,
  ): Promise<void> {
    const emit = (event: KernelEvent) => turnState.queue.push(event);
    emit({
      type: 'activity',
      activity: isCompact ? 'compacting' : 'waiting',
    });

    let errorMessage: string | undefined;
    let errorCode: string | undefined;
    let recoverable = true;
    let stopReason: string | undefined;

    try {
      const sessionId = await this.ensureSession(turnState.signal);
      if (this.disposed || turnState.cancelled || turnState.signal.aborted) {
        throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
      }

      if (sessionId !== this.lastReportedSessionId) {
        this.lastReportedSessionId = sessionId;
        emit({ type: 'session_id', sessionId });
      }

      await this.syncAcpMode();
      if (this.disposed || turnState.cancelled || turnState.signal.aborted) {
        throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
      }

      const connection = this.connection;
      if (!connection || connection.done) {
        throw new AcpError(AcpError.CLOSED_CODE, 'Antigravity stopped');
      }

      let handoffText: string | undefined;
      if (this.handoffMarkdown && !this.handoffConsumed) {
        handoffText = formatHandoffReminder(this.handoffMarkdown);
      }

      const promptBlocks = buildAcpPromptBlocks(turn, handoffText);
      const response = await connection.request('session/prompt', {
        sessionId,
        prompt: promptBlocks,
      });

      if (handoffText) {
        this.handoffConsumed = true;
      }

      const respUsage = extractAcpUsage(response.usage);
      if (respUsage) {
        this.recordUsage(respUsage, turnState, true);
      }

      if (typeof response.stopReason === 'string') {
        stopReason = response.stopReason;
      }
    } catch (error) {
      if (error instanceof PluginError) {
        errorMessage = error.message;
        errorCode = error.code;
        recoverable = error.code !== 'AGY_NOT_INSTALLED';
      } else if (error instanceof AcpError) {
        if (error.closed && (turnState.cancelled || turnState.signal.aborted)) {
          // Clean abort-triggered shutdown.
        } else {
          const detail = formatAcpErrorDetail(error.message, error.data);
          if (isAgySignInRequired(detail)) {
            errorMessage =
              'Sign in to Antigravity in Settings → Models → Antigravity.';
            errorCode = 'AGY_SIGN_IN_REQUIRED';
            recoverable = true;
            await this.dropConnection({ force: false });
          } else {
            errorMessage = detail;
            errorCode = error.closed ? 'ACP_CLOSED' : `ACP_${error.code}`;
            recoverable = true;
            if (error.closed) {
              await this.dropConnection({ force: false });
            }
          }
        }
      } else {
        errorMessage = error instanceof Error ? error.message : String(error);
        errorCode = 'ACP_ERROR';
        recoverable = true;
      }
    }

    const interrupted =
      turnState.cancelled ||
      turnState.signal.aborted ||
      stopReason === 'cancelled';

    // Settle any tool calls that were still running when the turn ended,
    // was denied without a follow-up update, was interrupted, or failed.
    for (const call of turnState.calls.values()) {
      if (call.started && !call.finished) {
        call.finished = true;
        const wasDenied = turnState.deniedCallIds.has(call.id);
        if (wasDenied) {
          emit({
            type: 'tool_end',
            toolCallId: call.id,
            output: 'Permission denied',
            isError: true,
            metadata: { denied: true },
          });
        } else if (interrupted || errorMessage) {
          emit({
            type: 'tool_end',
            toolCallId: call.id,
            output: interrupted ? 'Interrupted' : (errorMessage ?? 'Failed'),
            isError: true,
          });
        } else {
          const formatted = formatAcpToolResult(call, call.mappedName);
          emit({
            type: 'tool_end',
            toolCallId: call.id,
            output: formatted.output,
            isError: formatted.isError,
            ...(formatted.metadata ? { metadata: formatted.metadata } : {}),
          });
        }
      }
    }

    if (errorMessage) {
      emit({
        type: 'error',
        message: errorMessage,
        ...(errorCode ? { code: errorCode } : {}),
        recoverable,
      });
    }

    emit({ type: 'activity', activity: null });

    const finalUsage = this.buildFinalUsage(turnState);
    emit({
      type: 'done',
      interrupted: interrupted || Boolean(errorMessage),
      durationMs: Date.now() - turnState.startedAt,
      ...(finalUsage ? { usage: finalUsage } : {}),
    });
  }

  // --- ACP Connection & Handshake -------------------------------------------

  private async ensureSession(signal: AbortSignal): Promise<string> {
    if (
      this.isOpen &&
      this.connection &&
      !this.connection.done &&
      this.agySessionId
    ) {
      return this.agySessionId;
    }
    if (this.startingFlight) {
      return this.startingFlight;
    }
    const flight = this.startSession(signal).finally(() => {
      if (this.startingFlight === flight) {
        this.startingFlight = null;
      }
    });
    this.startingFlight = flight;
    return flight;
  }

  private async startSession(signal: AbortSignal): Promise<string> {
    await this.dropConnection({ force: false });
    if (this.disposed || signal.aborted) {
      throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
    }

    const resolved = await resolveAgyTarget(this.host, this.config);
    if (this.disposed || signal.aborted) {
      throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
    }

    if (resolved.geminiDir) {
      try {
        await this.host.fs.mkdir(resolved.geminiDir, { recursive: true });
      } catch {
        // Best-effort creation; agy itself creates directories if permitted.
      }
    }

    const args: string[] = ['acp'];
    if (this.config.disableTelemetry !== false) {
      args.push('--disable-telemetry');
    }
    if (resolved.geminiDir) {
      args.push('--gemini-dir', resolved.geminiDir);
    }
    if (Array.isArray(this.config.extraArgs)) {
      for (const arg of this.config.extraArgs) {
        if (typeof arg === 'string' && arg.length > 0) {
          args.push(arg);
        }
      }
    }

    const effectiveCwd = this.cwd ?? this.host.platform.homeDir ?? '.';
    const proc = await this.host.spawn(resolved.executable, args, {
      cwd: this.cwd,
      env: {
        // Disables agy's background auto-updater (`'true'`, not `'1'`).
        AGY_CLI_DISABLE_AUTO_UPDATE: 'true',
      },
    });

    const connection = new AcpConnection(proc, {
      onRequest: (method, params) => this.handleAgentRequest(method, params),
      onNotification: (method, params) =>
        this.handleNotification(connection, method, params),
    });
    this.connection = connection;

    void connection.exited.then((exit) => {
      if (this.connection === connection) {
        this.connection = null;
        this.isOpen = false;
        this.currentAcpMode = undefined;
      }
      if (exit.code !== 0 && !this.disposed) {
        this.log?.warn('Antigravity ACP process exited', {
          code: exit.code,
          isRemote: this.host.platform.isRemote,
        });
      }
    });

    const onStartAbort = () => {
      void connection.close({ force: false });
    };
    signal.addEventListener('abort', onStartAbort, { once: true });

    try {
      if (this.disposed || signal.aborted) {
        throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
      }

      await connection.request('initialize', AGY_INITIALIZE_PARAMS);

      if (this.disposed || signal.aborted) {
        throw new AcpError(AcpError.CLOSED_CODE, 'Turn cancelled');
      }

      const normCwd = normalizePathCompare(effectiveCwd);
      const additionalDirectories = this.workspaceFolders.filter(
        (folder) => normalizePathCompare(folder) !== normCwd,
      );

      const baseParams: JsonObject = {
        cwd: effectiveCwd,
        mcpServers: [],
        ...(additionalDirectories.length > 0
          ? { additionalDirectories }
          : {}),
      };

      const candidateResumeId = this.agySessionId ?? this.resumeSessionId;
      let sessionInfo: JsonObject | undefined;
      let resumed = false;

      if (candidateResumeId) {
        const resumeResult = await this.tryResumeOrLoad(
          connection,
          baseParams,
          candidateResumeId,
        );
        if (resumeResult) {
          sessionInfo = resumeResult;
          this.agySessionId =
            (typeof resumeResult.sessionId === 'string' &&
              resumeResult.sessionId) ||
            candidateResumeId;
          resumed = true;
        }
      }

      if (!resumed) {
        const started = await connection.request('session/new', {
          ...baseParams,
          _meta: {
            antigravity: {
              systemPrompt: { append: APPENDED_SYSTEM_PROMPT },
            },
          },
        });
        sessionInfo = started;
        const newSessionId =
          typeof started.sessionId === 'string' && started.sessionId.length > 0
            ? started.sessionId
            : undefined;
        if (!newSessionId) {
          throw new AcpError(
            AcpError.INTERNAL_ERROR,
            'Antigravity started no session',
          );
        }
        this.agySessionId = newSessionId;
      }

      this.currentAcpMode =
        extractSessionMode(sessionInfo) ?? this.currentAcpMode ?? 'default';
      this.isOpen = true;

      if (this.currentModel) {
        await this.applyConfigOption('model', this.currentModel);
      }
      if (this.currentEffort) {
        await this.applyConfigOption('thought_level', this.currentEffort);
      }
      await this.syncAcpMode();

      return this.agySessionId!;
    } catch (error) {
      if (this.connection === connection) {
        await this.dropConnection({ force: false });
      } else {
        await connection.close({ force: false });
      }
      throw error;
    } finally {
      signal.removeEventListener('abort', onStartAbort);
    }
  }

  private async tryResumeOrLoad(
    connection: AcpConnection,
    baseParams: JsonObject,
    sessionId: string,
  ): Promise<JsonObject | undefined> {
    const params = { ...baseParams, sessionId };
    try {
      return await connection.request('session/resume', params);
    } catch (error) {
      if (!(error instanceof AcpError)) throw error;
      if (
        error.closed ||
        isAgySignInRequired(formatAcpErrorDetail(error.message, error.data))
      ) {
        throw error;
      }
      if (error.code === AcpError.METHOD_NOT_FOUND) {
        // Standard ACP fallback: try `session/load` if agent does not implement `session/resume`.
        try {
          return await connection.request('session/load', params);
        } catch (loadError) {
          if (loadError instanceof AcpError) {
            if (
              loadError.closed ||
              isAgySignInRequired(
                formatAcpErrorDetail(loadError.message, loadError.data),
              )
            ) {
              throw loadError;
            }
          }
          return undefined;
        }
      }
      // Recoverable failure (deleted session, other account, etc.) -> fall back to session/new.
      return undefined;
    }
  }

  private async applyConfigOption(
    configId: string,
    value: string,
  ): Promise<void> {
    if (!this.connection || !this.agySessionId || !this.isOpen) return;
    try {
      await this.connection.request('session/set_config_option', {
        sessionId: this.agySessionId,
        configId,
        value,
      });
    } catch {
      // Agent may not support this option or value; keep session running.
    }
  }

  private desiredAcpMode(): 'plan' | 'default' {
    if (this.settings.mode === 'plan' || this.permissionMode === 'plan') {
      return 'plan';
    }
    return 'default';
  }

  private async syncAcpMode(): Promise<void> {
    if (!this.connection || !this.agySessionId || !this.isOpen) return;
    const target = this.desiredAcpMode();
    if (target === this.currentAcpMode) return;
    try {
      await this.connection.request('session/set_mode', {
        sessionId: this.agySessionId,
        modeId: target,
      });
      this.currentAcpMode = target;
    } catch {
      // Older agy builds or agents without modes support ignore cleanly.
    }
  }

  private async dropConnection(options: { force: boolean }): Promise<void> {
    const conn = this.connection;
    this.connection = null;
    this.isOpen = false;
    this.currentAcpMode = undefined;
    if (conn) {
      await conn.close(options);
    }
  }

  // --- Settings Management --------------------------------------------------

  private applyLocalSettings(settings: Record<string, unknown>): void {
    const rawModel = settings.model;
    if (
      typeof rawModel === 'string' &&
      rawModel.trim().length > 0 &&
      rawModel !== 'default'
    ) {
      this.currentModel = rawModel.trim();
    } else if (rawModel === 'default' || rawModel === null) {
      this.currentModel = undefined;
    }

    const rawEffort = settings.effort ?? settings.thought_level;
    if (typeof rawEffort === 'string' && rawEffort.trim().length > 0) {
      this.currentEffort = rawEffort.trim();
    }

    const rawPerm = settings.permission ?? settings.permissionMode;
    if (typeof rawPerm === 'string' && rawPerm.trim().length > 0) {
      this.permissionMode = rawPerm.trim();
    }
  }

  // --- Incoming ACP Notifications (`session/update`) ------------------------

  private handleNotification(
    connection: AcpConnection,
    method: string,
    params: JsonObject,
  ): void {
    if (this.disposed || this.connection !== connection) return;
    if (method !== 'session/update') return;

    const rawUpdate = params.update;
    if (!rawUpdate || typeof rawUpdate !== 'object' || Array.isArray(rawUpdate)) {
      return;
    }
    const update = rawUpdate as JsonObject;
    const kind = update.sessionUpdate;

    if (kind === 'available_commands_update') {
      return;
    }

    if (
      this.agySessionId &&
      typeof params.sessionId === 'string' &&
      params.sessionId !== this.agySessionId
    ) {
      return;
    }

    const turnState = this.activeTurn;

    switch (kind) {
      case 'agent_message_chunk': {
        if (!turnState) return;
        const text = extractChunkText(update.content);
        if (!text) return;
        if (turnState.activeBlockKind !== 'text' || !turnState.activeItemId) {
          turnState.activeBlockKind = 'text';
          turnState.activeItemId = `${turnState.turnId}:text:${++turnState.blockCounter}`;
        }
        turnState.queue.push({
          type: 'text',
          itemId: turnState.activeItemId,
          text,
        });
        break;
      }

      case 'agent_thought_chunk': {
        if (!turnState) return;
        const text = extractChunkText(update.content);
        if (!text) return;
        if (
          turnState.activeBlockKind !== 'thinking' ||
          !turnState.activeItemId
        ) {
          turnState.activeBlockKind = 'thinking';
          turnState.activeItemId = `${turnState.turnId}:thinking:${++turnState.blockCounter}`;
        }
        turnState.queue.push({
          type: 'thinking',
          itemId: turnState.activeItemId,
          text,
        });
        break;
      }

      case 'tool_call':
      case 'tool_call_update': {
        if (!turnState) return;
        this.resetOpenTextBlock(turnState);
        this.handleToolCallUpdate(turnState, update);
        break;
      }

      case 'plan': {
        if (!turnState) return;
        this.resetOpenTextBlock(turnState);
        const entries = mapAcpPlanUpdate(update);
        if (entries.length > 0) {
          turnState.queue.push({
            type: 'plan_written',
            entries,
          });
        }
        break;
      }

      case 'current_mode_update': {
        const modeId =
          typeof update.currentModeId === 'string'
            ? update.currentModeId
            : typeof update.modeId === 'string'
              ? update.modeId
              : undefined;
        if (modeId) {
          this.currentAcpMode = modeId;
        }
        break;
      }

      case 'usage_update': {
        const snapshot = extractAcpUsage(update);
        if (snapshot && turnState) {
          this.recordUsage(snapshot, turnState, false);
        }
        break;
      }

      case 'session_info_update': {
        if (!turnState) return;
        if (typeof update.title === 'string') {
          const cleanTitle = withoutReminders(update.title);
          if (cleanTitle.length > 0) {
            turnState.queue.push({
              type: 'session_renamed',
              title: cleanTitle,
              automatic: true,
            });
          }
        }
        break;
      }
    }
  }

  private resetOpenTextBlock(turnState: ActiveTurnState): void {
    turnState.activeBlockKind = null;
    turnState.activeItemId = undefined;
  }

  private handleToolCallUpdate(
    turnState: ActiveTurnState,
    update: JsonObject,
  ): AcpToolCallState | undefined {
    const id = update.toolCallId;
    if (typeof id !== 'string' || id.length === 0) return undefined;

    let call = turnState.calls.get(id);
    if (!call) {
      call = new AcpToolCallState(id);
      turnState.calls.set(id, call);
    }

    const prevTitle = call.title;
    const prevInputJson = JSON.stringify(call.mappedInput);
    call.merge(update);

    const shouldStartNow =
      !call.started &&
      (!call.isEdit ||
        call.diff !== undefined ||
        call.path !== undefined ||
        !call.running);

    if (shouldStartNow) {
      this.emitToolStart(turnState, call);
    } else if (call.started && !call.finished && call.running) {
      const remapped = mapAcpToolUse(call);
      call.mappedName = remapped.name;
      call.mappedInput = remapped.input;
      const nextInputJson = JSON.stringify(call.mappedInput);
      const currentOutput = call.output ?? '';
      let outputDelta: string | undefined;
      if (currentOutput.length > call.emittedOutputLength) {
        outputDelta = currentOutput.slice(call.emittedOutputLength);
        call.emittedOutputLength = currentOutput.length;
      }
      const titleChanged = call.title !== prevTitle && call.title !== undefined;
      const inputChanged = nextInputJson !== prevInputJson;

      if (titleChanged || inputChanged || outputDelta) {
        turnState.queue.push({
          type: 'tool_input_delta',
          toolCallId: call.id,
          ...(inputChanged ? { input: call.mappedInput } : {}),
          ...(titleChanged ? { title: call.title } : {}),
          ...(outputDelta ? { outputDelta } : {}),
        });
      }
    }

    if (call.started && !call.running && !call.finished) {
      this.emitToolFinish(turnState, call);
    }

    return call;
  }

  private emitToolStart(
    turnState: ActiveTurnState,
    call: AcpToolCallState,
  ): void {
    if (call.started) return;
    const mapped = mapAcpToolUse(call);
    call.started = true;
    call.mappedName = mapped.name;
    call.mappedInput = mapped.input;
    turnState.queue.push({
      type: 'tool_start',
      toolCallId: call.id,
      name: mapped.name,
      input: mapped.input,
      ...(call.title ? { title: call.title } : {}),
    });
  }

  private emitToolFinish(
    turnState: ActiveTurnState,
    call: AcpToolCallState,
  ): void {
    if (call.finished) return;
    call.finished = true;

    const remapped = mapAcpToolUse(call);
    call.mappedName = remapped.name;
    call.mappedInput = remapped.input;

    if (call.isEdit && !call.failed && call.diff) {
      const diffPayload = buildUnifiedDiff(call.diff);
      turnState.queue.push({
        type: 'file_edit',
        path: call.diff.path,
        kind: diffPayload.kind,
        ...(diffPayload.unified ? { diff: diffPayload.unified } : {}),
        ...(diffPayload.originalContent !== undefined
          ? { originalContent: diffPayload.originalContent }
          : {}),
      });
    }

    if (call.name === 'update_steps' && !call.failed) {
      const entries = mapStepsToPlanEntries(call.input);
      if (entries.length > 0) {
        turnState.queue.push({
          type: 'plan_written',
          entries,
        });
      }
    }

    const formatted = formatAcpToolResult(call, call.mappedName);
    const metadata: JsonObject = {
      ...(formatted.metadata ?? {}),
      ...(turnState.deniedCallIds.has(call.id) ? { denied: true } : {}),
    };

    turnState.queue.push({
      type: 'tool_end',
      toolCallId: call.id,
      output: formatted.output,
      isError: formatted.isError,
      ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
    });
  }

  private recordUsage(
    snapshot: AcpUsageSnapshot,
    turnState: ActiveTurnState,
    fromPromptResponse: boolean,
  ): void {
    if (snapshot.size !== undefined && snapshot.size > 0) {
      this.lastContextWindow = snapshot.size;
    }
    if (snapshot.used !== undefined && snapshot.used > 0) {
      this.lastContextUsed = snapshot.used;
    }
    if (snapshot.inputTokens !== undefined) {
      turnState.inputTokens = fromPromptResponse
        ? snapshot.inputTokens
        : Math.max(turnState.inputTokens ?? 0, snapshot.inputTokens);
    }
    if (snapshot.outputTokens !== undefined) {
      turnState.outputTokens = fromPromptResponse
        ? snapshot.outputTokens
        : Math.max(turnState.outputTokens ?? 0, snapshot.outputTokens);
    }
    if (snapshot.cacheReadTokens !== undefined) {
      turnState.cacheReadTokens = fromPromptResponse
        ? snapshot.cacheReadTokens
        : Math.max(turnState.cacheReadTokens, snapshot.cacheReadTokens);
    }
    if (snapshot.cacheWriteTokens !== undefined) {
      turnState.cacheWriteTokens = fromPromptResponse
        ? snapshot.cacheWriteTokens
        : Math.max(turnState.cacheWriteTokens, snapshot.cacheWriteTokens);
    }
    if (snapshot.thoughtTokens !== undefined) {
      turnState.thoughtTokens = fromPromptResponse
        ? snapshot.thoughtTokens
        : Math.max(turnState.thoughtTokens, snapshot.thoughtTokens);
    }
    if (snapshot.costUsd !== undefined) {
      turnState.costUsd = snapshot.costUsd;
    }

    const usageEvent = this.buildFinalUsage(turnState);
    if (usageEvent) {
      turnState.queue.push({ type: 'usage', ...usageEvent });
    }
  }

  private buildFinalUsage(
    turnState: ActiveTurnState,
  ):
    | {
        inputTokens?: number;
        outputTokens?: number;
        cacheReadTokens?: number;
        cacheWriteTokens?: number;
        costUsd?: number;
        contextWindow?: number;
      }
    | undefined {
    const inputTokens = turnState.inputTokens ?? this.lastContextUsed;
    const outputTokens = turnState.outputTokens;
    const contextWindow = this.lastContextWindow;

    if (
      inputTokens === undefined &&
      outputTokens === undefined &&
      turnState.cacheReadTokens === 0 &&
      turnState.cacheWriteTokens === 0 &&
      contextWindow === undefined &&
      turnState.costUsd === undefined
    ) {
      return undefined;
    }

    return {
      ...(inputTokens !== undefined ? { inputTokens } : {}),
      ...(outputTokens !== undefined ? { outputTokens } : {}),
      ...(turnState.cacheReadTokens > 0
        ? { cacheReadTokens: turnState.cacheReadTokens }
        : {}),
      ...(turnState.cacheWriteTokens > 0
        ? { cacheWriteTokens: turnState.cacheWriteTokens }
        : {}),
      ...(turnState.costUsd !== undefined ? { costUsd: turnState.costUsd } : {}),
      ...(contextWindow !== undefined ? { contextWindow } : {}),
    };
  }

  // --- Incoming ACP Reverse RPCs (`session/request_permission`, `elicitation/create`) ---

  private async handleAgentRequest(
    method: string,
    params: JsonObject,
  ): Promise<unknown> {
    if (method === 'session/request_permission') {
      return this.handlePermissionRequest(params);
    }
    if (method === 'elicitation/create') {
      return this.handleElicitationRequest(params);
    }
    throw new AcpError(
      AcpError.METHOD_NOT_FOUND,
      `Method not found: ${method}`,
    );
  }

  private async handlePermissionRequest(
    params: JsonObject,
  ): Promise<JsonObject> {
    const turnState = this.activeTurn;
    if (this.disposed || turnState?.cancelled || turnState?.signal.aborted) {
      return permissionOutcome(undefined);
    }

    const options = parsePermissionOptions(params.options);
    const rawToolCall = params.toolCall;
    const toolCallObj =
      rawToolCall &&
      typeof rawToolCall === 'object' &&
      !Array.isArray(rawToolCall)
        ? (rawToolCall as JsonObject)
        : undefined;

    // Special case: `interaction_*` is a subagent choice question framed as a
    // permission request, where each option is an answer.
    const toolCallId =
      typeof toolCallObj?.toolCallId === 'string'
        ? toolCallObj.toolCallId
        : undefined;

    if (toolCallId && toolCallId.startsWith('interaction_')) {
      if (this.config.approvesAll) {
        return permissionOutcome(options[0]?.optionId);
      }
      const question =
        typeof toolCallObj?.title === 'string' && toolCallObj.title.trim()
          ? toolCallObj.title.trim()
          : 'Choose an option.';
      const labelToOptionId = new Map<string, string>();
      const qOptions = options.map((opt) => {
        const label = opt.name?.trim() || opt.optionId;
        labelToOptionId.set(label, opt.optionId);
        return { label, description: '' };
      });
      if (turnState) this.resetOpenTextBlock(turnState);

      const response = await this.askWithAbort(
        {
          kind: 'question',
          title: question,
          questions: [
            {
              prompt: question,
              header: '',
              options: qOptions,
              allowMultiple: false,
              allowOther: false,
            },
          ],
        },
        turnState?.signal,
      );
      if (!response || response.skipped) {
        return permissionOutcome(undefined);
      }
      const pickedLabel = response.picks?.[0]?.[0];
      const selectedId = pickedLabel
        ? labelToOptionId.get(pickedLabel)
        : undefined;
      return permissionOutcome(selectedId);
    }

    if (!toolCallObj) {
      return permissionOutcome(undefined);
    }

    let call: AcpToolCallState;
    if (turnState && toolCallId) {
      let existing = turnState.calls.get(toolCallId);
      if (!existing) {
        existing = new AcpToolCallState(toolCallId);
        turnState.calls.set(toolCallId, existing);
      }
      existing.merge(toolCallObj);
      this.resetOpenTextBlock(turnState);
      this.emitToolStart(turnState, existing);
      call = existing;
    } else {
      call = new AcpToolCallState(toolCallId ?? 'permission-call');
      call.merge(toolCallObj);
    }

    const mapped = mapAcpToolUse(call);

    // Check auto-allow policy before suspending on user interaction.
    if (this.isAutoAllowed(call, mapped)) {
      return permissionOutcome(pickPermissionOptionId(options, 'allow_once'));
    }

    const askReq = buildApprovalAskRequest(call, mapped, options);
    const response = await this.askWithAbort(askReq, turnState?.signal);

    if (!response || this.disposed || turnState?.cancelled) {
      return permissionOutcome(undefined);
    }

    const decision =
      response.decision ?? (response.approved ? 'allow_once' : 'deny');

    if (decision === 'allow_always') {
      this.recordAllowAlwaysRule(call, mapped);
      return permissionOutcome(pickPermissionOptionId(options, 'allow_always'));
    }

    if (decision === 'allow_once' || response.approved) {
      return permissionOutcome(pickPermissionOptionId(options, 'allow_once'));
    }

    if (turnState) {
      turnState.deniedCallIds.add(call.id);
    }
    return permissionOutcome(pickPermissionOptionId(options, 'deny'));
  }

  private async handleElicitationRequest(
    params: JsonObject,
  ): Promise<JsonObject> {
    const turnState = this.activeTurn;
    if (this.disposed || turnState?.cancelled || turnState?.signal.aborted) {
      return { action: 'cancel' };
    }

    const schema = params.requestedSchema;
    if (this.config.approvesAll) {
      const autoContent = buildAutoElicitContent(schema);
      if (autoContent) {
        return { action: 'accept', content: autoContent };
      }
      return { action: 'decline' };
    }

    const form = parseAgyQuestionForm(schema);
    if (!form) {
      return { action: 'decline' };
    }

    if (turnState) this.resetOpenTextBlock(turnState);

    const response = await this.askWithAbort(
      {
        kind: 'question',
        title: form.questions[0]?.prompt ?? 'Question',
        questions: form.questions,
      },
      turnState?.signal,
    );

    if (!response || this.disposed || turnState?.cancelled) {
      return { action: 'cancel' };
    }
    if (response.skipped) {
      return { action: 'decline' };
    }

    const content = mapQuestionPicksToElicitationContent(
      form,
      response.picks ?? [],
    );
    return { action: 'accept', content };
  }

  private isAutoAllowed(
    call: AcpToolCallState,
    mapped: { name: string; input: JsonObject },
  ): boolean {
    if (this.config.approvesAll) return true;
    if (this.permissionMode === 'bypassPermissions') return true;
    if (
      call.isEdit &&
      (this.permissionMode === 'acceptEdits' || this.permissionMode === 'auto')
    ) {
      return true;
    }
    if (
      call.kind === 'read' ||
      call.kind === 'search' ||
      call.kind === 'fetch' ||
      call.kind === 'think'
    ) {
      return true;
    }

    const command =
      typeof mapped.input.command === 'string'
        ? mapped.input.command
        : undefined;
    for (const rule of this.allowRules) {
      if (rule.toolName !== mapped.name) continue;
      if (!rule.command) return true;
      if (command && command === rule.command) return true;
    }
    return false;
  }

  private recordAllowAlwaysRule(
    call: AcpToolCallState,
    mapped: { name: string; input: JsonObject },
  ): void {
    if (call.isEdit) {
      this.permissionMode = 'acceptEdits';
      return;
    }
    const command =
      mapped.name === 'Bash' && typeof mapped.input.command === 'string'
        ? mapped.input.command
        : undefined;
    this.allowRules.push({ toolName: mapped.name, command });
  }

  private askWithAbort(
    request: AskRequest,
    signal?: AbortSignal,
  ): Promise<AskResponse | null> {
    if (this.disposed || signal?.aborted) {
      return Promise.resolve(null);
    }

    return new Promise<AskResponse | null>((resolve) => {
      let settled = false;
      const cancel = () => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener('abort', cancel);
        this.activeAskCancels.delete(cancel);
        resolve(null);
      };

      this.activeAskCancels.add(cancel);
      signal?.addEventListener('abort', cancel, { once: true });

      this.sessionBridge
        .ask(request)
        .then((answer) => {
          if (settled) return;
          settled = true;
          signal?.removeEventListener('abort', cancel);
          this.activeAskCancels.delete(cancel);
          resolve(answer);
        })
        .catch(() => {
          cancel();
        });
    });
  }

  private cancelAllPendingAsks(): void {
    const cancels = Array.from(this.activeAskCancels);
    this.activeAskCancels.clear();
    for (const cancel of cancels) {
      cancel();
    }
  }
}

function extractChunkText(content: unknown): string {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) {
    return content.map(extractChunkText).join('');
  }
  if (!content || typeof content !== 'object') {
    return '';
  }
  const obj = content as JsonObject;
  if (obj.type === 'text' && typeof obj.text === 'string') {
    return obj.text;
  }
  return '';
}

function extractSessionMode(info?: JsonObject): string | undefined {
  if (!info) return undefined;
  const modes = info.modes;
  if (!modes || typeof modes !== 'object' || Array.isArray(modes)) {
    return undefined;
  }
  const current = (modes as JsonObject).currentModeId;
  return typeof current === 'string' && current.length > 0 ? current : undefined;
}
