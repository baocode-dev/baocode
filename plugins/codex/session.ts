import {
  PluginError,
  type CreateKernelSessionInput,
  type KernelEvent,
  type KernelHostEnv,
  type KernelSession,
  type KernelSessionHostBridge,
  type KernelTurn,
  type LoggerNamespace,
} from '@baocode/api';

import {
  CodexTurnMapper,
  buildTurnInput,
  mapServerRequest,
  resolveTurnPolicies,
} from './mapper.ts';
import { CodexRpcClient } from './rpc.ts';
import {
  DEFAULT_CODEX_CONFIG,
  DEFAULT_CODEX_CONTEXT_WINDOW,
  type CodexPluginConfig,
  type JsonRpcId,
} from './types.ts';

class AsyncEventQueue<T> implements AsyncIterable<T> {
  private readonly buffer: T[] = [];
  private readonly waiters: Array<{
    resolve: (res: IteratorResult<T>) => void;
    reject: (err: Error) => void;
  }> = [];
  private closed = false;
  private failure: Error | null = null;

  push(item: T): void {
    if (this.closed) return;
    if (this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      waiter.resolve({ value: item, done: false });
    } else {
      this.buffer.push(item);
    }
  }

  finish(): void {
    if (this.closed) return;
    this.closed = true;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.resolve({ value: undefined, done: true });
    }
  }

  fail(error: Error): void {
    if (this.closed) return;
    this.closed = true;
    this.failure = error;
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
        if (this.closed) {
          if (this.failure) {
            const err = this.failure;
            this.failure = null;
            return Promise.reject(err);
          }
          return Promise.resolve({ value: undefined, done: true });
        }
        return new Promise<IteratorResult<T>>((resolve, reject) => {
          this.waiters.push({ resolve, reject });
        });
      },
      return: (): Promise<IteratorResult<T>> => {
        this.finish();
        return Promise.resolve({ value: undefined, done: true });
      },
    };
  }
}

interface ActiveTurnState {
  readonly turnId: string;
  readonly startedAt: number;
  readonly mapper: CodexTurnMapper;
  readonly queue: AsyncEventQueue<KernelEvent>;
  completed: boolean;
  serverTurnCompleted: boolean;
  interruptSent: boolean;
  aborted: boolean;
  graceTimer?: ReturnType<typeof setTimeout>;
}

function asRecord(value: unknown): Record<string, unknown> {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

function asString(value: unknown): string | undefined {
  return typeof value === 'string' && value.length > 0 ? value : undefined;
}

function looksLikeExplicitPath(executable: string): boolean {
  return (
    executable.includes('/') ||
    executable.includes('\\') ||
    /^[A-Za-z]:/.test(executable)
  );
}

export function resolveCodexConfig(raw: unknown): CodexPluginConfig {
  const record = asRecord(raw);
  const executable = asString(record.executable) ?? DEFAULT_CODEX_CONFIG.executable;
  const extraArgs = Array.isArray(record.extraArgs)
    ? record.extraArgs
        .filter((arg): arg is string => typeof arg === 'string' && arg.length > 0)
    : DEFAULT_CODEX_CONFIG.extraArgs;
  const useProxy =
    typeof record.useProxy === 'boolean'
      ? record.useProxy
      : DEFAULT_CODEX_CONFIG.useProxy;
  const interruptGraceMs =
    typeof record.interruptGraceMs === 'number' &&
    Number.isFinite(record.interruptGraceMs) &&
    record.interruptGraceMs >= 0
      ? record.interruptGraceMs
      : DEFAULT_CODEX_CONFIG.interruptGraceMs;

  return {
    executable,
    extraArgs,
    useProxy,
    interruptGraceMs,
  };
}

export interface CodexSessionOptions {
  input: CreateKernelSessionInput;
  getConfig: () => Promise<CodexPluginConfig>;
  log?: LoggerNamespace;
  pluginVersion?: string;
}

/**
 * Stateless single-session Codex kernel adapter backed by `codex app-server`
 * over `host.spawn` stdio (transparently supporting both local and SSH remote
 * execution).
 */
export class CodexSession implements KernelSession {
  private readonly cwd?: string;
  private readonly handoff?: string;
  private readonly proxyUrl?: string;
  private readonly proxyToken?: string;
  private readonly sessionBridge: KernelSessionHostBridge;
  private readonly host: KernelHostEnv;
  private readonly getConfig: () => Promise<CodexPluginConfig>;
  private readonly log?: LoggerNamespace;
  private readonly pluginVersion: string;

  private currentSettings: Record<string, unknown>;
  private handoffConsumed = false;
  private pendingResumeId?: string;
  private threadId: string | null = null;
  private lastReportedThreadId: string | null = null;

  private rpc: CodexRpcClient | null = null;
  private initialized = false;
  private activeTurn: ActiveTurnState | null = null;
  private disposed = false;

  constructor(options: CodexSessionOptions) {
    const { input } = options;
    this.cwd = input.cwd;
    this.handoff = input.handoff;
    this.proxyUrl = input.proxyUrl;
    this.proxyToken = input.proxyToken;
    this.sessionBridge = input.session;
    this.host = input.host;
    this.getConfig = options.getConfig;
    this.log = options.log;
    this.pluginVersion = options.pluginVersion ?? '0.1.0';
    this.currentSettings = { ...input.settings };
    this.pendingResumeId = input.resumeSessionId;
  }

  get externalSessionId(): string | undefined {
    return this.threadId ?? this.pendingResumeId;
  }

  get metadata(): Record<string, unknown> {
    return {
      isRemote: this.host.platform.isRemote,
      ...(this.host.platform.hostId ? { hostId: this.host.platform.hostId } : {}),
      ...(this.externalSessionId
        ? { externalSessionId: this.externalSessionId }
        : {}),
    };
  }

  updateSettings(nextSettings: Record<string, unknown>): void {
    this.currentSettings = { ...this.currentSettings, ...nextSettings };
  }

  async *send(
    turn: KernelTurn,
    signal: AbortSignal,
  ): AsyncGenerator<KernelEvent, void, void> {
    if (this.disposed) {
      throw new PluginError('CODEX_DISPOSED', 'Codex session has been disposed.');
    }
    if (signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(signal.reason ?? 'Turn cancelled before start'),
      );
    }

    if (turn.settings && Object.keys(turn.settings).length > 0) {
      this.currentSettings = { ...this.currentSettings, ...turn.settings };
    }

    const startedAt = Date.now();
    const config = await this.getConfig();

    // Handle `/new` locally by resetting the Codex thread and starting fresh.
    if (turn.text.trim() === '/new') {
      this.threadId = null;
      this.lastReportedThreadId = null;
      this.pendingResumeId = undefined;
      await this.ensureReady(config, signal);
      if (this.threadId) {
        this.lastReportedThreadId = this.threadId;
        yield { type: 'session_id', sessionId: this.threadId };
      }
      yield {
        type: 'text',
        itemId: `${turn.id}:new`,
        text: 'Started a new Codex thread.',
      };
      yield {
        type: 'done',
        interrupted: false,
        durationMs: Date.now() - startedAt,
      };
      return;
    }

    await this.ensureReady(config, signal);

    if (this.threadId && this.threadId !== this.lastReportedThreadId) {
      this.lastReportedThreadId = this.threadId;
      yield { type: 'session_id', sessionId: this.threadId };
    }

    const rpc = this.rpc;
    const threadId = this.threadId;
    if (!rpc || !threadId) {
      throw new PluginError(
        'CODEX_NOT_READY',
        'Codex app-server session failed to initialize a thread.',
      );
    }

    const mapper = new CodexTurnMapper(DEFAULT_CODEX_CONTEXT_WINDOW);
    const queue = new AsyncEventQueue<KernelEvent>();
    const active: ActiveTurnState = {
      turnId: turn.id,
      startedAt,
      mapper,
      queue,
      completed: false,
      serverTurnCompleted: false,
      interruptSent: false,
      aborted: false,
    };
    this.activeTurn = active;

    const sendInterruptIfPossible = () => {
      if (active.interruptSent || active.serverTurnCompleted) return;
      if (!this.rpc?.isAlive || !this.threadId || !active.mapper.serverTurnId) {
        return;
      }
      active.interruptSent = true;
      void this.rpc
        .request('turn/interrupt', {
          threadId: this.threadId,
          turnId: active.mapper.serverTurnId,
        })
        .catch(() => {
          // Process may have exited or turn already finished.
        });
    };

    const settleCancelledNow = () => {
      if (active.completed) return;
      active.completed = true;
      if (active.graceTimer !== undefined) {
        clearTimeout(active.graceTimer);
        active.graceTimer = undefined;
      }
      for (const event of active.mapper.settleInterrupted(
        Date.now() - active.startedAt,
      )) {
        active.queue.push(event);
      }
      active.queue.finish();
    };

    const onAbort = () => {
      if (active.aborted || active.completed) return;
      active.aborted = true;
      sendInterruptIfPossible();
      const graceMs = config.interruptGraceMs;
      if (graceMs <= 0) {
        settleCancelledNow();
      } else {
        active.graceTimer = setTimeout(settleCancelledNow, graceMs);
      }
    };
    signal.addEventListener('abort', onAbort, { once: true });

    try {
      const handoffToInject =
        !this.handoffConsumed && this.handoff ? this.handoff : undefined;
      const policies = resolveTurnPolicies(this.currentSettings);
      const inputItems = buildTurnInput(turn, handoffToInject);

      const turnStartParams: Record<string, unknown> = {
        threadId,
        input: inputItems,
        model: policies.model,
        ...(this.cwd ? { cwd: this.cwd } : {}),
        approvalPolicy: policies.approvalPolicy,
        sandboxPolicy: policies.sandboxPolicy,
      };

      const startRequest = rpc.request('turn/start', turnStartParams);

      // Even if the caller cancels while `turn/start` is still in flight, wait
      // on its resolution in the background so we can send `turn/interrupt` to
      // avoid leaving an orphaned turn running on the server.
      const startResult = await this.raceWithAbort(startRequest, signal);

      if (startResult === 'aborted') {
        void startRequest
          .then((res) => {
            const serverTurnId = this.extractTurnId(res);
            if (serverTurnId && !active.mapper.serverTurnId) {
              active.mapper.serverTurnId = serverTurnId;
            }
            sendInterruptIfPossible();
          })
          .catch(() => {});
        // Drain until turn/completed or grace timer settles the cancelled turn.
        for await (const event of queue) {
          yield event;
        }
        return;
      }

      if (handoffToInject) {
        this.handoffConsumed = true;
      }

      const serverTurnId = this.extractTurnId(startResult);
      if (serverTurnId && !active.mapper.serverTurnId) {
        active.mapper.serverTurnId = serverTurnId;
      }

      if (active.aborted || signal.aborted) {
        active.aborted = true;
        sendInterruptIfPossible();
      }

      for await (const event of queue) {
        yield event;
      }
    } finally {
      signal.removeEventListener('abort', onAbort);
      if (active.graceTimer !== undefined) {
        clearTimeout(active.graceTimer);
        active.graceTimer = undefined;
      }
      if ((signal.aborted || active.aborted) && !active.completed) {
        sendInterruptIfPossible();
      }
      if (this.activeTurn === active) {
        this.activeTurn = null;
      }
      queue.finish();
    }
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;

    const active = this.activeTurn;
    this.activeTurn = null;
    if (active) {
      if (active.graceTimer !== undefined) {
        clearTimeout(active.graceTimer);
        active.graceTimer = undefined;
      }
      if (
        !active.completed &&
        !active.interruptSent &&
        this.rpc?.isAlive &&
        this.threadId &&
        active.mapper.serverTurnId
      ) {
        active.interruptSent = true;
        void this.rpc
          .request('turn/interrupt', {
            threadId: this.threadId,
            turnId: active.mapper.serverTurnId,
          })
          .catch(() => {});
      }
      active.completed = true;
      active.queue.finish();
    }

    const rpc = this.rpc;
    this.rpc = null;
    this.initialized = false;
    if (rpc) {
      await rpc.close();
    }
  }

  private async ensureReady(
    config: CodexPluginConfig,
    signal: AbortSignal,
  ): Promise<void> {
    if (!this.rpc || !this.rpc.isAlive) {
      await this.spawnProcess(config, signal);
    }
    const rpc = this.rpc!;

    if (!this.initialized) {
      await rpc.request(
        'initialize',
        {
          clientInfo: {
            name: 'baocode',
            version: this.pluginVersion,
          },
        },
        signal,
      );
      await rpc.notify('initialized');
      this.initialized = true;
    }

    if (this.threadId === null) {
      await this.ensureThread(rpc, signal);
    }
  }

  private async spawnProcess(
    config: CodexPluginConfig,
    signal: AbortSignal,
  ): Promise<void> {
    if (signal.aborted) {
      throw new PluginError('CANCELLED', 'Cancelled before spawning codex');
    }

    const resolvedExecutable = await this.resolveExecutable(config.executable);
    if (this.disposed || signal.aborted) {
      throw new PluginError('CANCELLED', 'Cancelled after locating codex');
    }

    const args = ['app-server', ...config.extraArgs];
    const env = this.buildSpawnEnv(config);

    const proc = await this.host.spawn(resolvedExecutable, args, {
      ...(this.cwd ? { cwd: this.cwd } : {}),
      ...(Object.keys(env).length > 0 ? { env } : {}),
    });

    if (this.disposed || signal.aborted) {
      try {
        await proc.kill('SIGTERM');
      } catch {
        // Best-effort cleanup if cancelled during spawn.
      }
      throw new PluginError(
        'CANCELLED',
        this.disposed
          ? 'Codex session disposed during spawn'
          : 'Turn cancelled during spawn',
      );
    }

    this.initialized = false;
    this.rpc = new CodexRpcClient(
      proc,
      {
        onNotification: (method, params) => this.handleNotification(method, params),
        onServerRequest: (id, method, params) =>
          this.handleServerRequest(id, method, params),
        onExit: (code, stderrTail) => this.handleProcessExit(code, stderrTail),
      },
      this.log,
    );
  }

  private async resolveExecutable(executable: string): Promise<string> {
    const found = await this.host.which(executable);
    if (found) return found;

    if (looksLikeExplicitPath(executable)) {
      const exists = await this.host.fs.exists(executable);
      if (exists) return executable;
    }

    const location = this.host.platform.isRemote
      ? `on remote host "${this.host.platform.hostId ?? 'ssh'}"`
      : 'on this machine';
    throw new PluginError(
      'CODEX_NOT_FOUND',
      `Could not locate "${executable}" ${location}. Install OpenAI Codex CLI (\`npm i -g @openai/codex\`) or configure \`executable\`.`,
      {
        details: {
          executable,
          isRemote: this.host.platform.isRemote,
          ...(this.host.platform.hostId
            ? { hostId: this.host.platform.hostId }
            : {}),
        },
      },
    );
  }

  private buildSpawnEnv(config: CodexPluginConfig): Record<string, string> {
    const env: Record<string, string> = {};
    const hasProxyUrl = Boolean(this.proxyUrl && this.proxyUrl.length > 0);
    const hasProxyToken = Boolean(this.proxyToken && this.proxyToken.length > 0);

    if (hasProxyUrl) {
      env.NO_PROXY = '127.0.0.1,localhost';
      env.no_proxy = '127.0.0.1,localhost';
      env.BAOCODE_PROXY_URL = this.proxyUrl!;
    }
    if (hasProxyToken) {
      env.BAOCODE_PROXY_TOKEN = this.proxyToken!;
    }

    const model = asString(this.currentSettings.model);
    const injectOpenAiProxy =
      config.useProxy ||
      this.currentSettings.useProxy === true ||
      Boolean(model && model.startsWith('@'));

    if (injectOpenAiProxy && hasProxyUrl) {
      env.OPENAI_BASE_URL = this.proxyUrl!;
      if (hasProxyToken) {
        env.OPENAI_API_KEY = this.proxyToken!;
      }
    }

    return env;
  }

  private async ensureThread(
    rpc: CodexRpcClient,
    signal: AbortSignal,
  ): Promise<void> {
    const policies = resolveTurnPolicies(this.currentSettings);
    const baseParams: Record<string, unknown> = {
      model: policies.model,
      ...(this.cwd ? { cwd: this.cwd } : {}),
      approvalPolicy: policies.approvalPolicy,
      sandbox: policies.sandbox,
    };

    const resumeId = this.pendingResumeId;
    if (resumeId) {
      this.pendingResumeId = undefined;
      try {
        const resumed = await rpc.request(
          'thread/resume',
          { threadId: resumeId, ...baseParams },
          signal,
        );
        const resumedId = this.extractThreadId(resumed) ?? resumeId;
        this.threadId = resumedId;
        return;
      } catch (err) {
        if (signal.aborted || this.disposed) throw err;
        this.log?.warn(
          `Codex thread/resume failed for "${resumeId}", falling back to thread/start`,
          { error: err instanceof Error ? err.message : String(err) },
        );
      }
    }

    const started = await rpc.request('thread/start', baseParams, signal);
    const threadId = this.extractThreadId(started);
    if (!threadId) {
      throw new PluginError(
        'CODEX_PROTOCOL_ERROR',
        'codex app-server thread/start response did not include thread.id.',
      );
    }
    this.threadId = threadId;
  }

  private extractThreadId(result: Record<string, unknown>): string | undefined {
    const thread = asRecord(result.thread);
    return asString(thread.id) ?? asString(result.threadId);
  }

  private extractTurnId(result: Record<string, unknown>): string | undefined {
    const turn = asRecord(result.turn);
    return asString(turn.id) ?? asString(result.turnId);
  }

  private handleNotification(
    method: string,
    params: Record<string, unknown>,
  ): void {
    const active = this.activeTurn;
    if (!active || active.completed) return;

    const result = active.mapper.handleNotification(method, params);
    for (const event of result.events) {
      active.queue.push(event);
    }

    if (result.turnCompleted) {
      active.serverTurnCompleted = true;
      active.completed = true;
      if (active.graceTimer !== undefined) {
        clearTimeout(active.graceTimer);
        active.graceTimer = undefined;
      }
      active.queue.push({
        type: 'done',
        interrupted: result.turnCompleted.interrupted || active.aborted,
        durationMs: Date.now() - active.startedAt,
        ...(active.mapper.lastUsage ? { usage: active.mapper.lastUsage } : {}),
      });
      active.queue.finish();
    }
  }

  private async handleServerRequest(
    id: JsonRpcId,
    method: string,
    params: Record<string, unknown>,
  ): Promise<void> {
    const rpc = this.rpc;
    if (!rpc || !rpc.isAlive || this.disposed) return;

    const mapped = mapServerRequest(method, params);
    if (!mapped) {
      await rpc.respondError(
        id,
        -32601,
        `Unsupported Codex server request "${method}"`,
      );
      return;
    }

    try {
      const answer = await this.sessionBridge.ask(mapped.askRequest);
      if (this.disposed || !rpc.isAlive) return;
      const response = mapped.formatResponse(answer);
      await rpc.respond(id, response);
    } catch (err) {
      if (this.disposed || !rpc.isAlive) return;
      this.log?.debug(
        `Codex approval/question request "${method}" interrupted`,
        { error: err instanceof Error ? err.message : String(err) },
      );
      const fallbackAnswer =
        mapped.askRequest.kind === 'question'
          ? { kind: 'question' as const, picks: [], skipped: true }
          : {
              kind: 'approval' as const,
              decision: 'deny' as const,
              approved: false,
            };
      await rpc.respond(id, mapped.formatResponse(fallbackAnswer));
    }
  }

  private handleProcessExit(code: number, stderrTail: string): void {
    const previousThread = this.threadId;
    this.rpc = null;
    this.initialized = false;
    if (previousThread) {
      this.pendingResumeId = previousThread;
      this.threadId = null;
    }

    const active = this.activeTurn;
    if (!active || active.completed || this.disposed) return;

    active.completed = true;
    if (active.graceTimer !== undefined) {
      clearTimeout(active.graceTimer);
      active.graceTimer = undefined;
    }

    const detail = stderrTail ? `: ${stderrTail}` : '';
    active.queue.push({
      type: 'error',
      message: `codex app-server exited unexpectedly (code ${code})${detail}`,
      code: 'CODEX_PROCESS_EXITED',
      recoverable: false,
    });
    for (const event of active.mapper.settleInterrupted(
      Date.now() - active.startedAt,
    )) {
      active.queue.push(event);
    }
    active.queue.finish();
  }

  private raceWithAbort<T>(
    promise: Promise<T>,
    signal: AbortSignal,
  ): Promise<T | 'aborted'> {
    if (signal.aborted) return Promise.resolve('aborted');
    return new Promise<T | 'aborted'>((resolve, reject) => {
      const onAbort = () => resolve('aborted');
      signal.addEventListener('abort', onAbort, { once: true });
      promise.then(
        (value) => {
          signal.removeEventListener('abort', onAbort);
          resolve(value);
        },
        (err) => {
          signal.removeEventListener('abort', onAbort);
          if (signal.aborted) {
            resolve('aborted');
          } else {
            reject(err);
          }
        },
      );
    });
  }
}
