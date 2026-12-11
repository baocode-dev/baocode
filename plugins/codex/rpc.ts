import {
  PluginError,
  type HostProcess,
  type LoggerNamespace,
} from '@baocode/api';

import type { JsonRpcId, JsonRpcMessage } from './types.ts';

export interface CodexRpcCallbacks {
  onNotification?: (method: string, params: Record<string, unknown>) => void;
  onServerRequest?: (
    id: JsonRpcId,
    method: string,
    params: Record<string, unknown>,
  ) => void | Promise<void>;
  onExit?: (code: number, stderrTail: string) => void;
}

interface PendingRequest {
  method: string;
  resolve: (value: Record<string, unknown>) => void;
  reject: (error: Error) => void;
  cleanup?: () => void;
}

const MAX_STDERR_CHARS = 8192;

function asRecord(value: unknown): Record<string, unknown> {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

function isRpcId(value: unknown): value is JsonRpcId {
  return typeof value === 'number' || typeof value === 'string';
}

function waitWithCancel(ms: number): { promise: Promise<'timeout'>; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const promise = new Promise<'timeout'>((resolve) => {
    timer = setTimeout(() => resolve('timeout'), ms);
  });
  return {
    promise,
    cancel: () => {
      if (timer !== undefined) {
        clearTimeout(timer);
        timer = undefined;
      }
    },
  };
}

/**
 * Bidirectional NDJSON JSON-RPC 2.0 client over a host-managed [HostProcess].
 *
 * All I/O flows exclusively through the `HostProcess` returned by `host.spawn`,
 * keeping local and SSH remote execution 100% transparent.
 */
export class CodexRpcClient {
  private nextId = 0;
  private readonly pending = new Map<string, PendingRequest>();
  private stderrTail = '';
  private closed = false;
  private exited = false;
  private exitCodeValue: number | null = null;
  private closePromise: Promise<void> | null = null;
  private readonly stdoutDone: Promise<void>;
  private readonly stderrDone: Promise<void>;

  constructor(
    private readonly proc: HostProcess,
    private readonly callbacks: CodexRpcCallbacks = {},
    private readonly log?: LoggerNamespace,
  ) {
    this.stdoutDone = this.consumeStdout();
    this.stderrDone = this.consumeStderr();
    void this.watchExit();
  }

  get isAlive(): boolean {
    return !this.closed && !this.exited;
  }

  get lastStderr(): string {
    return this.stderrTail.trim();
  }

  request(
    method: string,
    params: Record<string, unknown> = {},
    signal?: AbortSignal,
  ): Promise<Record<string, unknown>> {
    if (this.closed) {
      return Promise.reject(
        new PluginError('CODEX_CLOSED', `Codex RPC client is closed (${method}).`),
      );
    }
    if (this.exited) {
      return Promise.reject(this.buildExitError(method));
    }
    if (signal?.aborted) {
      return Promise.reject(
        new PluginError('CANCELLED', String(signal.reason ?? 'Request cancelled')),
      );
    }

    const id = ++this.nextId;
    const key = String(id);
    const frame: JsonRpcMessage = { id, method, params };

    return new Promise<Record<string, unknown>>((resolve, reject) => {
      let settled = false;

      const onAbort = () => {
        if (settled) return;
        settled = true;
        this.pending.delete(key);
        reject(
          new PluginError(
            'CANCELLED',
            String(signal?.reason ?? `Request "${method}" cancelled`),
          ),
        );
      };
      signal?.addEventListener('abort', onAbort, { once: true });

      const entry: PendingRequest = {
        method,
        resolve: (value) => {
          if (settled) return;
          settled = true;
          signal?.removeEventListener('abort', onAbort);
          resolve(value);
        },
        reject: (err) => {
          if (settled) return;
          settled = true;
          signal?.removeEventListener('abort', onAbort);
          reject(err);
        },
        cleanup: () => signal?.removeEventListener('abort', onAbort),
      };
      this.pending.set(key, entry);

      this.writeMessage(frame).catch((err) => {
        if (settled) return;
        this.pending.delete(key);
        entry.reject(
          err instanceof Error
            ? err
            : new PluginError('CODEX_WRITE_FAILED', String(err)),
        );
      });
    });
  }

  async notify(
    method: string,
    params?: Record<string, unknown>,
  ): Promise<void> {
    if (this.closed || this.exited) return;
    const frame: JsonRpcMessage =
      params !== undefined ? { method, params } : { method };
    await this.writeMessage(frame);
  }

  async respond(id: JsonRpcId, result: Record<string, unknown>): Promise<void> {
    if (this.closed || this.exited) return;
    await this.writeMessage({ id, result });
  }

  async respondError(
    id: JsonRpcId,
    code: number,
    message: string,
    data?: unknown,
  ): Promise<void> {
    if (this.closed || this.exited) return;
    await this.writeMessage({
      id,
      error: {
        code,
        message,
        ...(data !== undefined ? { data } : {}),
      },
    });
  }

  close(graceMs = 300): Promise<void> {
    if (this.closePromise) return this.closePromise;
    this.closed = true;
    this.rejectAllPending(
      new PluginError('CANCELLED', 'Codex session closed'),
    );

    this.closePromise = (async () => {
      try {
        await this.proc.closeStdin();
      } catch {
        // Stdin may already be closed.
      }

      if (!this.exited) {
        const exitedAfterEof = await this.waitForExitOrTimeout(graceMs);
        if (!exitedAfterEof && !this.exited) {
          try {
            await this.proc.kill('SIGTERM');
          } catch {
            // Process may have exited between checks.
          }
          const exitedAfterTerm = await this.waitForExitOrTimeout(graceMs);
          if (!exitedAfterTerm && !this.exited) {
            try {
              await this.proc.kill('SIGKILL');
            } catch {
              // Ignore final kill error if already exited.
            }
          }
        }
      }

      await Promise.allSettled([this.stdoutDone, this.stderrDone]);
    })();

    return this.closePromise;
  }

  private async waitForExitOrTimeout(ms: number): Promise<boolean> {
    if (this.exited) return true;
    const timer = waitWithCancel(Math.max(10, ms));
    try {
      const winner = await Promise.race([
        this.proc.exitCode.then(() => 'exited' as const).catch(() => 'exited' as const),
        timer.promise,
      ]);
      return winner === 'exited';
    } finally {
      timer.cancel();
    }
  }

  private async writeMessage(frame: JsonRpcMessage): Promise<void> {
    const line = `${JSON.stringify(frame)}\n`;
    await this.proc.write(line);
  }

  private async consumeStdout(): Promise<void> {
    let buffer = '';
    try {
      for await (const chunk of this.proc.stdout) {
        buffer += chunk;
        let newlineIdx = buffer.indexOf('\n');
        while (newlineIdx !== -1) {
          const rawLine = buffer.slice(0, newlineIdx);
          buffer = buffer.slice(newlineIdx + 1);
          this.handleLine(rawLine);
          newlineIdx = buffer.indexOf('\n');
        }
      }
      if (buffer.trim().length > 0) {
        this.handleLine(buffer);
      }
    } catch (err) {
      if (!this.closed) {
        this.log?.warn('Codex stdout stream ended with error', {
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }
  }

  private async consumeStderr(): Promise<void> {
    try {
      for await (const chunk of this.proc.stderr) {
        if (!chunk) continue;
        this.stderrTail += chunk;
        if (this.stderrTail.length > MAX_STDERR_CHARS) {
          this.stderrTail = this.stderrTail.slice(-MAX_STDERR_CHARS);
        }
        const trimmed = chunk.trim();
        if (trimmed) {
          this.log?.debug(`codex stderr: ${trimmed}`);
        }
      }
    } catch {
      // Stderr stream closure during shutdown is expected.
    }
  }

  private async watchExit(): Promise<void> {
    let code = -1;
    try {
      code = await this.proc.exitCode;
    } catch {
      code = -1;
    }
    // Wait for stdout/stderr to finish draining before notifying exit so final
    // JSON-RPC frames (e.g. turn/completed) are always delivered first.
    await Promise.allSettled([this.stdoutDone, this.stderrDone]);
    this.exited = true;
    this.exitCodeValue = code;

    if (!this.closed) {
      this.rejectAllPending(this.buildExitError());
    }
    this.callbacks.onExit?.(code, this.lastStderr);
  }

  private handleLine(rawLine: string): void {
    const trimmed = rawLine.trim();
    if (!trimmed) return;

    let parsed: unknown;
    try {
      parsed = JSON.parse(trimmed);
    } catch {
      this.log?.debug('Ignoring non-JSON line from codex app-server stdout', {
        line: trimmed.slice(0, 200),
      });
      return;
    }

    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return;
    }

    const msg = parsed as JsonRpcMessage;
    const hasMethod = typeof msg.method === 'string' && msg.method.length > 0;
    const hasId = isRpcId(msg.id);

    // Server -> client request (expects a JSON-RPC response, e.g. approvals).
    if (hasMethod && hasId) {
      const id = msg.id as JsonRpcId;
      const method = msg.method as string;
      const params = asRecord(msg.params);
      // Run asynchronously so awaiting session.ask() never blocks stdout reads.
      Promise.resolve(this.callbacks.onServerRequest?.(id, method, params)).catch(
        (err) => {
          this.log?.warn(`Error handling Codex server request "${method}"`, {
            error: err instanceof Error ? err.message : String(err),
          });
          void this.respondError(
            id,
            -32603,
            err instanceof Error ? err.message : String(err),
          );
        },
      );
      return;
    }

    // Server -> client notification.
    if (hasMethod) {
      this.callbacks.onNotification?.(msg.method as string, asRecord(msg.params));
      return;
    }

    // Response to an earlier client request.
    if (hasId) {
      const key = String(msg.id);
      const pending = this.pending.get(key);
      if (!pending) return;
      this.pending.delete(key);

      if (msg.error) {
        const errMessage =
          typeof msg.error.message === 'string' && msg.error.message.length > 0
            ? msg.error.message
            : `Codex RPC "${pending.method}" failed`;
        pending.reject(
          new PluginError('CODEX_RPC_ERROR', errMessage, {
            details: {
              method: pending.method,
              rpcCode: msg.error.code,
              ...(msg.error.data !== undefined ? { data: msg.error.data } : {}),
            },
          }),
        );
      } else {
        pending.resolve(asRecord(msg.result));
      }
    }
  }

  private rejectAllPending(error: Error): void {
    const entries = [...this.pending.values()];
    this.pending.clear();
    for (const entry of entries) {
      entry.cleanup?.();
      entry.reject(error);
    }
  }

  private buildExitError(method?: string): PluginError {
    const suffix = this.lastStderr ? `: ${this.lastStderr}` : '';
    const detail = method ? ` during "${method}"` : '';
    return new PluginError(
      'CODEX_PROCESS_EXITED',
      `codex app-server exited (code ${this.exitCodeValue ?? -1})${detail}${suffix}`,
      {
        details: {
          exitCode: this.exitCodeValue ?? -1,
          ...(this.lastStderr ? { stderr: this.lastStderr } : {}),
        },
      },
    );
  }
}
