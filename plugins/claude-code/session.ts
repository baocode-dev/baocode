/**
 * Stateful Claude Code kernel session backed 100% by `KernelHostEnv`
 * (`host.which`, `host.spawn`, `host.fs`) — zero direct local process or
 * filesystem APIs, so local and SSH remote workspaces work identically.
 */

import {
  PluginError,
  type CreateKernelSessionInput,
  type HostProcess,
  type KernelEvent,
  type KernelHostEnv,
  type KernelSession,
  type KernelSessionHostBridge,
  type KernelTurn,
  type PluginContext,
} from '@baocode/api';
import { ControlChannel, type JsonRecord } from './control_channel.ts';
import {
  ClaudeStreamTranslator,
  NOT_ASKED_DENY_MESSAGE,
  NdjsonLineParser,
  VALID_CLI_EFFORTS,
  asRecord,
  asString,
  buildApprovalAskRequest,
  buildCanUseToolResponse,
  buildClaudeLaunchSpec,
  buildElicitationAskRequest,
  buildElicitationResponse,
  buildQuestionAskRequest,
  buildUserMessage,
  cliPermissionMode,
  formatMissingCliMessage,
  formatProcessExitMessage,
  isExplicitPath,
  normalizeApprovalMode,
  normalizeWorkMode,
  shouldAutoAllowInFullAccess,
  type ApprovalMode,
  type WorkMode,
} from './protocol.ts';

// --- Minimal Async Event Queue ----------------------------------------------

class AsyncQueue<T> {
  private readonly items: T[] = [];
  private readonly waiters: Array<{
    resolve: (res: IteratorResult<T>) => void;
    reject: (err: unknown) => void;
  }> = [];
  private closed = false;
  private failure: unknown = undefined;
  private hasFailure = false;

  push(item: T): void {
    if (this.closed) return;
    const waiter = this.waiters.shift();
    if (waiter) {
      waiter.resolve({ value: item, done: false });
    } else {
      this.items.push(item);
    }
  }

  finish(): void {
    if (this.closed) return;
    this.closed = true;
    while (this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      waiter.resolve({ value: undefined as unknown as T, done: true });
    }
  }

  fail(error: unknown): void {
    if (this.closed) return;
    this.closed = true;
    this.hasFailure = true;
    this.failure = error;
    while (this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      waiter.reject(error);
    }
  }

  next(): Promise<IteratorResult<T>> {
    if (this.items.length > 0) {
      const value = this.items.shift()!;
      return Promise.resolve({ value, done: false });
    }
    if (this.hasFailure) {
      return Promise.reject(this.failure);
    }
    if (this.closed) {
      return Promise.resolve({ value: undefined as unknown as T, done: true });
    }
    return new Promise<IteratorResult<T>>((resolve, reject) => {
      this.waiters.push({ resolve, reject });
    });
  }
}

// --- Session Configuration --------------------------------------------------

export interface ClaudeSessionConfig {
  executable: string;
  appendSystemPrompt: boolean;
  persist: boolean;
  interruptTimeoutMs: number;
  initializeTimeoutMs: number;
  disposeKillTimeoutMs: number;
}

const DEFAULT_SESSION_CONFIG: ClaudeSessionConfig = {
  executable: 'claude',
  appendSystemPrompt: true,
  persist: true,
  interruptTimeoutMs: 5_000,
  initializeTimeoutMs: 30_000,
  disposeKillTimeoutMs: 1_500,
};

interface ActiveTurnState {
  readonly id: string;
  readonly startedAt: number;
  readonly queue: AsyncQueue<KernelEvent>;
  finished: boolean;
  interrupted: boolean;
  interruptSent: boolean;
  consumerDetached: boolean;
}

interface InterruptWatchdog {
  readonly proc: HostProcess;
  readonly timer: ReturnType<typeof setTimeout>;
}

const MAX_STDERR_LINES = 30;

// --- ClaudeCodeSession ------------------------------------------------------

export class ClaudeCodeSession implements KernelSession {
  private readonly ctx: PluginContext;
  private readonly host: KernelHostEnv;
  private readonly session: KernelSessionHostBridge;
  private readonly cwd?: string;
  private readonly proxyUrl?: string;
  private readonly proxyToken?: string;
  private readonly workspaceFolders: string[];
  private readonly configOverrides?: Partial<ClaudeSessionConfig>;

  private resumeSessionId?: string;
  private pendingHandoff: string | null;

  private model?: string;
  private mode: WorkMode;
  private permission: ApprovalMode;
  private effort?: string;
  private appliedCliPermissionMode?: string;
  private wasInAsk = false;

  private proc: HostProcess | null = null;
  private control: ControlChannel | null = null;
  private starting: Promise<void> | null = null;
  private disposed = false;

  private readonly translator = new ClaudeStreamTranslator();
  private readonly stderrRing: string[] = [];
  private readonly cancelledControlRequests = new Set<string>();
  private readonly emittedPlanPaths = new Set<string>();

  private activeTurn: ActiveTurnState | null = null;
  private interruptWatchdog: InterruptWatchdog | null = null;
  private resolvedConfig: ClaudeSessionConfig = { ...DEFAULT_SESSION_CONFIG };

  constructor(
    ctx: PluginContext,
    input: CreateKernelSessionInput,
    configOverrides?: Partial<ClaudeSessionConfig>,
  ) {
    this.ctx = ctx;
    this.host = input.host;
    this.session = input.session;
    this.cwd = input.cwd;
    this.proxyUrl = input.proxyUrl;
    this.proxyToken = input.proxyToken;
    this.workspaceFolders = [...(input.workspaceFolders ?? [])];
    this.resumeSessionId = input.resumeSessionId;
    this.pendingHandoff = input.handoff?.trim() ? input.handoff.trim() : null;
    this.configOverrides = configOverrides;

    this.model = asString(input.settings?.model);
    this.mode = normalizeWorkMode(input.settings?.mode);
    this.permission = normalizeApprovalMode(input.settings?.permission);
    this.effort = asString(input.settings?.effort);
  }

  get externalSessionId(): string | undefined {
    return this.observedSessionId;
  }

  get observedSessionId(): string | undefined {
    return this.translator.observedSessionId ?? this.resumeSessionId;
  }

  async *send(
    turn: KernelTurn,
    signal: AbortSignal,
  ): AsyncGenerator<KernelEvent, void, void> {
    if (this.disposed) {
      throw new PluginError('DISPOSED', 'Claude Code session has been disposed.');
    }
    if (signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(signal.reason ?? 'Turn cancelled before execution'),
      );
    }

    // Apply per-turn settings before process launch or turn dispatch.
    if (turn.settings && Object.keys(turn.settings).length > 0) {
      await this.updateSettings(turn.settings);
    }

    await this.ensureStarted(signal);

    if (this.disposed) {
      throw new PluginError('DISPOSED', 'Claude Code session has been disposed.');
    }
    if (signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(signal.reason ?? 'Turn cancelled'),
      );
    }

    const proc = this.proc;
    if (!proc) {
      throw new PluginError(
        'CLAUDE_NOT_RUNNING',
        'Claude Code process is not running.',
      );
    }

    const turnState: ActiveTurnState = {
      id: turn.id,
      startedAt: Date.now(),
      queue: new AsyncQueue<KernelEvent>(),
      finished: false,
      interrupted: false,
      interruptSent: false,
      consumerDetached: false,
    };
    this.activeTurn = turnState;

    for (const ev of this.translator.beginTurn()) {
      turnState.queue.push(ev);
    }

    const onAbort = () => {
      this.handleTurnAbort(turnState);
    };
    signal.addEventListener('abort', onAbort, { once: true });

    try {
      const userMessage = buildUserMessage({
        turn,
        sessionId: this.observedSessionId,
        handoff: this.pendingHandoff,
        mode: this.mode,
        wasInAsk: this.wasInAsk,
      });

      await proc.write(`${JSON.stringify(userMessage)}\n`);

      // Mark handoff & ask-mode transitions committed once written to CLI stdin.
      if (this.pendingHandoff !== null) {
        this.pendingHandoff = null;
      }
      this.wasInAsk = this.mode === 'ask';

      if (signal.aborted) {
        onAbort();
      }

      while (true) {
        const next = await turnState.queue.next();
        if (next.done) break;
        yield next.value;
      }
    } catch (err) {
      if (signal.aborted && !turnState.finished && !turnState.interruptSent) {
        this.handleTurnAbort(turnState);
      }
      throw err;
    } finally {
      signal.removeEventListener('abort', onAbort);
      turnState.consumerDetached = true;
      if (signal.aborted && !turnState.finished && !turnState.interruptSent) {
        this.handleTurnAbort(turnState);
      }
      if (this.activeTurn === turnState) {
        this.activeTurn = null;
      }
    }
  }

  async updateSettings(nextSettings: Record<string, unknown>): Promise<void> {
    if (this.disposed) return;

    const prevModel = this.model;
    const prevMode = this.mode;
    const prevPermission = this.permission;
    const prevEffort = this.effort;

    if ('model' in nextSettings) {
      this.model = asString(nextSettings.model);
    }
    if ('mode' in nextSettings) {
      this.mode = normalizeWorkMode(nextSettings.mode);
    }
    if ('permission' in nextSettings) {
      this.permission = normalizeApprovalMode(nextSettings.permission);
    }
    if ('effort' in nextSettings) {
      this.effort = asString(nextSettings.effort);
    }

    const control = this.control;
    if (!control || !this.proc) return;

    const requests: Array<Promise<unknown>> = [];

    if (this.model && this.model !== prevModel) {
      requests.push(
        control
          .request('set_model', { model: this.model })
          .catch((err) =>
            this.ctx.log.warn('Failed to apply model change', {
              model: this.model,
              error: String(err),
            }),
          ),
      );
    }

    const nextCliMode = cliPermissionMode(this.mode, this.permission);
    if (
      (this.mode !== prevMode || this.permission !== prevPermission) &&
      nextCliMode !== this.appliedCliPermissionMode
    ) {
      this.appliedCliPermissionMode = nextCliMode;
      requests.push(
        control
          .request('set_permission_mode', { mode: nextCliMode })
          .catch((err) =>
            this.ctx.log.warn('Failed to apply permission mode change', {
              mode: nextCliMode,
              error: String(err),
            }),
          ),
      );
    }

    if (this.effort && this.effort !== prevEffort) {
      const flagSettings: JsonRecord = {
        alwaysThinkingEnabled: this.effort !== 'none',
        ...(VALID_CLI_EFFORTS.has(this.effort)
          ? { effortLevel: this.effort }
          : {}),
      };
      requests.push(
        control
          .request('apply_flag_settings', { settings: flagSettings })
          .catch((err) =>
            this.ctx.log.warn('Failed to apply effort setting', {
              effort: this.effort,
              error: String(err),
            }),
          ),
      );
    }

    if (requests.length > 0) {
      await Promise.all(requests);
    }
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;

    this.clearInterruptWatchdog();
    this.cancelledControlRequests.clear();

    const active = this.activeTurn;
    this.activeTurn = null;
    if (active && !active.finished) {
      active.finished = true;
      active.queue.finish();
    }

    const proc = this.proc;
    const control = this.control;
    this.proc = null;
    this.control = null;

    control?.failAll('Session disposed');

    if (proc) {
      await this.terminateProcess(proc);
    }
  }

  // --- Startup & Process Lifecycle ------------------------------------------

  private async loadConfig(): Promise<ClaudeSessionConfig> {
    const readCfg = async <T>(key: string): Promise<T | undefined> => {
      try {
        return await this.ctx.config.get<T>(key);
      } catch {
        return undefined;
      }
    };

    const [executable, appendSystemPrompt, persist, interruptTimeoutMs, initializeTimeoutMs] =
      await Promise.all([
        readCfg<string>('executable'),
        readCfg<boolean>('appendSystemPrompt'),
        readCfg<boolean>('persist'),
        readCfg<number>('interruptTimeoutMs'),
        readCfg<number>('initializeTimeoutMs'),
      ]);

    const merged: ClaudeSessionConfig = {
      executable:
        this.configOverrides?.executable ??
        (executable && executable.trim().length > 0
          ? executable.trim()
          : DEFAULT_SESSION_CONFIG.executable),
      appendSystemPrompt:
        this.configOverrides?.appendSystemPrompt ??
        appendSystemPrompt ??
        DEFAULT_SESSION_CONFIG.appendSystemPrompt,
      persist:
        this.configOverrides?.persist ??
        persist ??
        DEFAULT_SESSION_CONFIG.persist,
      interruptTimeoutMs:
        this.configOverrides?.interruptTimeoutMs ??
        (typeof interruptTimeoutMs === 'number' && interruptTimeoutMs > 0
          ? interruptTimeoutMs
          : DEFAULT_SESSION_CONFIG.interruptTimeoutMs),
      initializeTimeoutMs:
        this.configOverrides?.initializeTimeoutMs ??
        (typeof initializeTimeoutMs === 'number' && initializeTimeoutMs > 0
          ? initializeTimeoutMs
          : DEFAULT_SESSION_CONFIG.initializeTimeoutMs),
      disposeKillTimeoutMs:
        this.configOverrides?.disposeKillTimeoutMs ??
        DEFAULT_SESSION_CONFIG.disposeKillTimeoutMs,
    };

    this.resolvedConfig = merged;
    return merged;
  }

  private async ensureStarted(signal: AbortSignal): Promise<void> {
    if (this.proc && this.control) return;
    if (this.starting) {
      await this.starting;
      return;
    }

    const flight = this.startProcess(signal);
    this.starting = flight;
    try {
      await flight;
    } finally {
      if (this.starting === flight) {
        this.starting = null;
      }
    }
  }

  private async startProcess(signal: AbortSignal): Promise<void> {
    const config = await this.loadConfig();
    if (this.disposed) {
      throw new PluginError('DISPOSED', 'Session disposed during startup.');
    }
    if (signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(signal.reason ?? 'Cancelled during startup'),
      );
    }

    const executable = await this.resolveExecutable(config.executable);
    if (this.disposed) {
      throw new PluginError('DISPOSED', 'Session disposed during startup.');
    }
    if (signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(signal.reason ?? 'Cancelled during startup'),
      );
    }

    const launch = buildClaudeLaunchSpec({
      cwd: this.cwd,
      model: this.model,
      mode: this.mode,
      permission: this.permission,
      effort: this.effort,
      resumeSessionId: this.translator.observedSessionId ?? this.resumeSessionId,
      workspaceFolders: this.workspaceFolders,
      proxyUrl: this.proxyUrl,
      proxyToken: this.proxyToken,
      persist: config.persist,
      appendSystemPrompt: config.appendSystemPrompt,
    });

    this.stderrRing.length = 0;
    this.translator.resetProcessState();

    let proc: HostProcess;
    try {
      proc = await this.host.spawn(executable, launch.args, {
        ...(this.cwd ? { cwd: this.cwd } : {}),
        env: launch.env,
        tempFiles: launch.tempFiles,
      });
    } catch (err) {
      if (err instanceof PluginError) throw err;
      const target = this.host.platform.isRemote
        ? ` on ${this.host.platform.hostId ?? 'remote host'}`
        : '';
      throw new PluginError(
        'CLAUDE_SPAWN_FAILED',
        `Failed to start Claude Code${target} (${executable}): ${
          err instanceof Error ? err.message : String(err)
        }`,
      );
    }

    if (this.disposed || signal.aborted) {
      await this.terminateProcess(proc);
      throw new PluginError(
        this.disposed ? 'DISPOSED' : 'CANCELLED',
        this.disposed
          ? 'Session disposed during startup.'
          : String(signal.reason ?? 'Cancelled during startup'),
      );
    }

    const control = new ControlChannel((msg) =>
      proc.write(`${JSON.stringify(msg)}\n`),
    );

    this.proc = proc;
    this.control = control;
    this.appliedCliPermissionMode = launch.initialCliPermissionMode;

    // Start background stdout/stderr readers and exit watcher.
    const stdoutDone = this.pumpStdout(proc);
    const stderrDone = this.pumpStderr(proc);
    void this.watchExit(proc, stdoutDone, stderrDone);

    // Run `initialize` handshake (and enter Plan mode if requested).
    try {
      await control.request(
        'initialize',
        { promptSuggestions: false },
        { timeoutMs: config.initializeTimeoutMs, signal },
      );

      const targetCliMode = cliPermissionMode(this.mode, this.permission);
      if (targetCliMode !== this.appliedCliPermissionMode) {
        this.appliedCliPermissionMode = targetCliMode;
        await control.request(
          'set_permission_mode',
          { mode: targetCliMode },
          { timeoutMs: config.initializeTimeoutMs, signal },
        );
      }
    } catch (err) {
      // Detach and clean up failed startup process.
      if (this.proc === proc) {
        this.proc = null;
        this.control = null;
      }
      control.failAll('Startup failed');
      await this.terminateProcess(proc);

      if (signal.aborted) {
        throw new PluginError(
          'CANCELLED',
          String(signal.reason ?? 'Cancelled during initialization'),
        );
      }
      if (this.stderrRing.length > 0) {
        throw new PluginError(
          'CLAUDE_START_FAILED',
          formatProcessExitMessage(
            1,
            this.stderrRing.join('\n'),
            this.host.platform,
            Boolean(this.proxyUrl),
          ),
        );
      }
      if (err instanceof PluginError) throw err;
      throw new PluginError(
        'CLAUDE_START_FAILED',
        `Claude Code initialization failed: ${
          err instanceof Error ? err.message : String(err)
        }`,
      );
    }
  }

  private async resolveExecutable(configured: string): Promise<string> {
    if (isExplicitPath(configured)) {
      const exists = await this.host.fs.exists(configured);
      if (!exists) {
        throw new PluginError(
          'CLAUDE_NOT_INSTALLED',
          formatMissingCliMessage(configured, this.host.platform),
        );
      }
      return configured;
    }

    const found = await this.host.which(configured);
    if (!found) {
      throw new PluginError(
        'CLAUDE_NOT_INSTALLED',
        formatMissingCliMessage(configured, this.host.platform),
      );
    }
    return found;
  }

  private pushStderrLine(line: string): void {
    const trimmed = line.replace(/\r$/, '');
    if (trimmed.length === 0) return;
    this.stderrRing.push(trimmed);
    if (this.stderrRing.length > MAX_STDERR_LINES) {
      this.stderrRing.shift();
    }
  }

  private async pumpStdout(proc: HostProcess): Promise<void> {
    const parser = new NdjsonLineParser();
    try {
      for await (const chunk of proc.stdout) {
        if (this.proc !== proc) break;
        const { messages, nonJsonLines } = parser.push(chunk);
        for (const line of nonJsonLines) {
          this.pushStderrLine(line);
        }
        for (const message of messages) {
          if (this.proc !== proc) break;
          this.handleIncomingMessage(proc, message);
        }
      }
      if (this.proc === proc) {
        const { messages, nonJsonLines } = parser.flush();
        for (const line of nonJsonLines) {
          this.pushStderrLine(line);
        }
        for (const message of messages) {
          if (this.proc !== proc) break;
          this.handleIncomingMessage(proc, message);
        }
      }
    } catch (err) {
      this.pushStderrLine(err instanceof Error ? err.message : String(err));
    }
  }

  private async pumpStderr(proc: HostProcess): Promise<void> {
    let buffer = '';
    try {
      for await (const chunk of proc.stderr) {
        buffer += chunk;
        let idx = buffer.indexOf('\n');
        while (idx !== -1) {
          this.pushStderrLine(buffer.slice(0, idx));
          buffer = buffer.slice(idx + 1);
          idx = buffer.indexOf('\n');
        }
      }
      if (buffer.length > 0) {
        this.pushStderrLine(buffer);
      }
    } catch (err) {
      this.pushStderrLine(err instanceof Error ? err.message : String(err));
    }
  }

  private async watchExit(
    proc: HostProcess,
    stdoutDone: Promise<void>,
    stderrDone: Promise<void>,
  ): Promise<void> {
    let code = -1;
    try {
      code = await proc.exitCode;
    } catch {
      code = -1;
    }
    // Drain stdout & stderr before surfacing exit so trailing `result` or
    // stderr diagnostics are never lost.
    await Promise.allSettled([stdoutDone, stderrDone]);

    if (this.interruptWatchdog?.proc === proc) {
      this.clearInterruptWatchdog();
    }

    if (this.proc !== proc) return;
    this.proc = null;
    const control = this.control;
    this.control = null;

    const stderrTail = this.stderrRing.join('\n');
    const exitReason = formatProcessExitMessage(
      code,
      stderrTail,
      this.host.platform,
      Boolean(this.proxyUrl),
    );
    control?.failAll(exitReason);

    // Remember the last observed session ID so the next turn can `--resume`.
    if (this.translator.observedSessionId) {
      this.resumeSessionId = this.translator.observedSessionId;
    }

    const turn = this.activeTurn;
    if (turn && !turn.finished) {
      if (!turn.interrupted) {
        turn.queue.push({
          type: 'error',
          message: exitReason,
          code: 'PROCESS_EXITED',
          recoverable: false,
        });
      }
      this.finishTurn(turn, true);
    }
  }

  // --- Incoming Messages & Control Requests ---------------------------------

  private handleIncomingMessage(proc: HostProcess, message: JsonRecord): void {
    if (this.control?.receive(message)) {
      return;
    }

    if (message.type === 'control_request') {
      // Service asynchronously so stdout keeps pumping (allows
      // `control_cancel_request` or process exit while `session.ask` suspends).
      void this.handleControlRequest(proc, message);
      return;
    }

    if (message.type === 'control_cancel_request') {
      const requestId = asString(message.request_id);
      if (requestId) {
        this.cancelledControlRequests.add(requestId);
      }
      return;
    }

    const { events, result } = this.translator.translate(message);

    if (this.translator.observedSessionId) {
      this.resumeSessionId = this.translator.observedSessionId;
    }

    const turn = this.activeTurn;
    for (const ev of events) {
      if (ev.type === 'plan_written' && ev.path) {
        this.emittedPlanPaths.add(ev.path);
      }
      if (turn && !turn.finished && !turn.consumerDetached) {
        if (ev.type === 'done' && turn.interrupted && !ev.interrupted) {
          turn.queue.push({ ...ev, interrupted: true });
        } else {
          turn.queue.push(ev);
        }
      }
    }

    if (result.isResult) {
      if (this.interruptWatchdog?.proc === proc) {
        this.clearInterruptWatchdog();
      }
      if (turn && !turn.finished) {
        turn.finished = true;
        turn.queue.finish();
      }
    }
  }

  private async handleControlRequest(
    proc: HostProcess,
    message: JsonRecord,
  ): Promise<void> {
    const requestId = asString(message.request_id);
    const request = asRecord(message.request);
    const subtype = asString(request.subtype);
    const control = this.control;
    if (!requestId || !subtype || !control || this.proc !== proc) {
      return;
    }

    const stillActive = () =>
      !this.disposed &&
      this.proc === proc &&
      this.control === control &&
      !this.cancelledControlRequests.delete(requestId);

    try {
      switch (subtype) {
        case 'can_use_tool': {
          const toolName = asString(request.tool_name) ?? 'Tool';
          const input = asRecord(request.input);
          const suggestions = Array.isArray(request.permission_suggestions)
            ? request.permission_suggestions
            : [];
          const toolUseId = asString(request.tool_use_id);

          // Don't ask mode: auto-deny non-question tool requests.
          if (this.permission === 'dontAsk' && toolName !== 'AskUserQuestion') {
            if (toolUseId) this.translator.markToolDenied(toolUseId);
            await control.respond(requestId, {
              behavior: 'deny',
              message: NOT_ASKED_DENY_MESSAGE,
            });
            return;
          }

          // Full access mode: auto-allow safe/unrestricted tool requests.
          if (shouldAutoAllowInFullAccess(this.permission, request)) {
            await control.respond(requestId, {
              behavior: 'allow',
              updatedInput: input,
            });
            return;
          }

          // Interactive user question (`AskUserQuestion`).
          if (toolName === 'AskUserQuestion') {
            const { askRequest, questionPrompts } =
              buildQuestionAskRequest(input);
            const answer = await this.session.ask(askRequest);
            if (!stillActive()) return;
            const { payload, denied } = buildCanUseToolResponse({
              toolName,
              input,
              suggestions,
              answer,
              questionPrompts,
            });
            if (denied && toolUseId) this.translator.markToolDenied(toolUseId);
            await control.respond(requestId, payload);
            return;
          }

          // For `ExitPlanMode`, optionally load plan markdown from target host fs
          // via `host.fs.readText` when not inlined in tool input.
          let planContentOverride: string | undefined;
          if (toolName === 'ExitPlanMode') {
            const planFilePath = asString(input.planFilePath);
            if (planFilePath) {
              if (!this.emittedPlanPaths.has(planFilePath)) {
                this.emittedPlanPaths.add(planFilePath);
                if (this.activeTurn && !this.activeTurn.finished) {
                  this.activeTurn.queue.push({
                    type: 'plan_written',
                    path: planFilePath,
                  });
                }
              }
              if (typeof input.plan !== 'string' || input.plan.length === 0) {
                planContentOverride = await this.host.fs
                  .readText(planFilePath)
                  .catch(() => undefined);
              }
            }
          }

          const askRequest = buildApprovalAskRequest(
            toolName,
            request,
            input,
            suggestions,
            planContentOverride,
          );
          const answer = await this.session.ask(askRequest);
          if (!stillActive()) return;
          const { payload, denied } = buildCanUseToolResponse({
            toolName,
            input,
            suggestions,
            answer,
          });
          if (denied && toolUseId) this.translator.markToolDenied(toolUseId);
          await control.respond(requestId, payload);
          return;
        }

        case 'elicitation': {
          const { askRequest, fields, isUrl } =
            buildElicitationAskRequest(request);
          const answer = await this.session.ask(askRequest);
          if (!stillActive()) return;
          const payload = buildElicitationResponse(fields, isUrl, answer);
          await control.respond(requestId, payload);
          return;
        }

        case 'hook_callback': {
          await control.respond(requestId, {});
          return;
        }

        default: {
          await control.refuse(requestId, 'Not supported by this client');
          return;
        }
      }
    } catch (err) {
      if (!stillActive()) return;
      const errMsg = err instanceof Error ? err.message : String(err);
      if (subtype === 'can_use_tool') {
        const toolUseId = asString(request.tool_use_id);
        if (toolUseId) this.translator.markToolDenied(toolUseId);
        await Promise.resolve(
          control.respond(requestId, {
            behavior: 'deny',
            message: errMsg || 'Approval failed.',
          }),
        ).catch(() => {});
      } else if (subtype === 'elicitation') {
        await Promise.resolve(
          control.respond(requestId, { action: 'cancel' }),
        ).catch(() => {});
      } else {
        await Promise.resolve(control.refuse(requestId, errMsg)).catch(() => {});
      }
    }
  }

  // --- Cancellation & Termination -------------------------------------------

  private handleTurnAbort(turnState: ActiveTurnState): void {
    if (turnState.finished || turnState.interruptSent) return;
    turnState.interruptSent = true;
    turnState.interrupted = true;

    const proc = this.proc;
    const control = this.control;
    if (!proc || !control) {
      this.finishTurn(turnState, true);
      return;
    }

    // 1. Send Claude Code `interrupt` control request so cooperative CLI stops
    //    the turn cleanly while keeping the session process alive.
    void control
      .request('interrupt', {}, { timeoutMs: this.resolvedConfig.interruptTimeoutMs })
      .catch(() => {});

    // 2. Arm a watchdog: if the CLI fails to conclude the turn with `result`
    //    within `interruptTimeoutMs`, kill the process so it never hangs.
    this.clearInterruptWatchdog();
    const timer = setTimeout(() => {
      this.interruptWatchdog = null;
      void this.handleInterruptTimeout(proc, turnState);
    }, this.resolvedConfig.interruptTimeoutMs);
    this.interruptWatchdog = { proc, timer };
  }

  private async handleInterruptTimeout(
    proc: HostProcess,
    turnState: ActiveTurnState,
  ): Promise<void> {
    if (this.proc === proc) {
      this.proc = null;
      const control = this.control;
      this.control = null;
      control?.failAll('Turn interrupt timed out');
      if (this.translator.observedSessionId) {
        this.resumeSessionId = this.translator.observedSessionId;
      }
    }

    await this.terminateProcess(proc);

    if (!turnState.finished) {
      this.finishTurn(turnState, true);
    }
  }

  private finishTurn(turnState: ActiveTurnState, interrupted: boolean): void {
    if (turnState.finished) return;
    turnState.finished = true;
    if (!turnState.consumerDetached) {
      turnState.queue.push({ type: 'activity', activity: null });
      turnState.queue.push({
        type: 'done',
        interrupted,
        durationMs: Date.now() - turnState.startedAt,
      });
    }
    turnState.queue.finish();
  }

  private clearInterruptWatchdog(): void {
    if (this.interruptWatchdog) {
      clearTimeout(this.interruptWatchdog.timer);
      this.interruptWatchdog = null;
    }
  }

  private async terminateProcess(proc: HostProcess): Promise<void> {
    await proc.closeStdin().catch(() => {});
    await proc.kill('SIGTERM').catch(() => {});

    let killTimer: ReturnType<typeof setTimeout> | undefined;
    try {
      const exited = await Promise.race([
        proc.exitCode.then(() => true).catch(() => true),
        new Promise<boolean>((resolve) => {
          killTimer = setTimeout(
            () => resolve(false),
            this.resolvedConfig.disposeKillTimeoutMs,
          );
        }),
      ]);
      if (!exited) {
        await proc.kill('SIGKILL').catch(() => {});
      }
    } finally {
      if (killTimer !== undefined) {
        clearTimeout(killTimer);
      }
    }
  }
}
