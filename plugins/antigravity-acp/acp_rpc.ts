import type { HostProcess } from '@baocode/api';

export type JsonObject = Record<string, unknown>;

/**
 * Structured error returned by an ACP agent over JSON-RPC 2.0, or synthesized
 * locally when the ACP transport closes while requests are still pending.
 */
export class AcpError extends Error {
  static readonly CLOSED_CODE = -32099;
  static readonly METHOD_NOT_FOUND = -32601;
  static readonly INTERNAL_ERROR = -32603;

  readonly code: number;
  readonly data?: unknown;

  constructor(code: number, message: string, data?: unknown) {
    super(message);
    this.name = 'AcpError';
    this.code = code;
    this.data = data;
  }

  get closed(): boolean {
    return this.code === AcpError.CLOSED_CODE;
  }

  override toString(): string {
    return `AcpError(${this.code}): ${this.message}`;
  }
}

export interface AcpExit {
  readonly code: number;
  readonly stderr: string;
}

export type AcpRequestHandler = (
  method: string,
  params: JsonObject,
) => Promise<unknown>;

export type AcpNotificationHandler = (
  method: string,
  params: JsonObject,
) => void;

interface PendingRequest {
  resolve: (result: JsonObject) => void;
  reject: (error: AcpError) => void;
}

const MAX_STDERR_LINES = 30;

function asJsonObject(value: unknown): JsonObject {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as JsonObject;
  }
  return {};
}

/**
 * Bidirectional JSON-RPC 2.0 client over a host-spawned `HostProcess` stdio
 * pipe (one JSON object per newline-delimited line).
 *
 * Mirrors `AcpConnection` + `AcpProcessTransport` from `bao_remote`, but works
 * 100% through `HostProcess` so local and SSH remote executions are identical.
 */
export class AcpConnection {
  private readonly pending = new Map<number, PendingRequest>();
  private readonly stderrLines: string[] = [];
  private nextId = 0;
  private isDone = false;
  private isClosing = false;
  private writeChain: Promise<void> = Promise.resolve();

  private resolveExited!: (exit: AcpExit) => void;
  readonly exited: Promise<AcpExit>;

  constructor(
    private readonly proc: HostProcess,
    private readonly handlers: {
      onRequest: AcpRequestHandler;
      onNotification: AcpNotificationHandler;
    },
  ) {
    this.exited = new Promise<AcpExit>((resolve) => {
      this.resolveExited = resolve;
    });
    this.startPumps();
  }

  get done(): boolean {
    return this.isDone;
  }

  get recentStderr(): string {
    return this.stderrLines.join('\n');
  }

  request(method: string, params: JsonObject = {}): Promise<JsonObject> {
    if (this.isDone) {
      return Promise.reject(
        new AcpError(AcpError.CLOSED_CODE, 'Agent stopped'),
      );
    }
    const id = ++this.nextId;
    return new Promise<JsonObject>((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.sendRaw({
        jsonrpc: '2.0',
        id,
        method,
        params,
      });
    });
  }

  notify(method: string, params: JsonObject = {}): void {
    if (this.isDone) return;
    this.sendRaw({
      jsonrpc: '2.0',
      method,
      params,
    });
  }

  async close(options?: { force?: boolean }): Promise<void> {
    if (this.isClosing) return;
    this.isClosing = true;
    this.markClosed();
    try {
      await this.proc.closeStdin();
    } catch {
      // Process may already have exited or closed stdin.
    }
    try {
      await this.proc.kill(options?.force ? 'SIGKILL' : 'SIGTERM');
    } catch {
      // Process may already be gone.
    }
  }

  private sendRaw(message: JsonObject): void {
    if (this.isDone) return;
    let payload: string;
    try {
      payload = `${JSON.stringify(message)}\n`;
    } catch (error) {
      const id = message.id;
      if (typeof id === 'number') {
        const entry = this.pending.get(id);
        if (entry) {
          this.pending.delete(id);
          entry.reject(
            new AcpError(
              AcpError.INTERNAL_ERROR,
              `Failed to serialize ACP message: ${error instanceof Error ? error.message : String(error)}`,
            ),
          );
        }
      }
      return;
    }

    this.writeChain = this.writeChain
      .then(async () => {
        if (this.isDone) return;
        await this.proc.write(payload);
      })
      .catch(() => {
        // Stdin closed under us; exit pump will close pending requests.
      });
  }

  private startPumps(): void {
    const stdoutPump = this.pumpStdout();
    const stderrPump = this.pumpStderr();
    const exitPromise = this.proc.exitCode.catch(() => -1);

    void Promise.all([stdoutPump, stderrPump, exitPromise]).then(
      ([, , code]) => {
        this.markClosed();
        this.resolveExited({ code, stderr: this.recentStderr });
      },
    );
  }

  private async pumpStdout(): Promise<void> {
    let buffer = '';
    try {
      for await (const chunk of this.proc.stdout) {
        if (!chunk) continue;
        buffer += chunk;
        let nl = buffer.indexOf('\n');
        while (nl >= 0) {
          const line = buffer.slice(0, nl).replace(/\r$/, '');
          buffer = buffer.slice(nl + 1);
          this.handleLine(line);
          nl = buffer.indexOf('\n');
        }
      }
      const tail = buffer.replace(/\r$/, '');
      if (tail.trim().length > 0) {
        this.handleLine(tail);
      }
    } catch {
      // Stream terminated or aborted.
    } finally {
      this.markClosed();
    }
  }

  private async pumpStderr(): Promise<void> {
    let buffer = '';
    try {
      for await (const chunk of this.proc.stderr) {
        if (!chunk) continue;
        buffer += chunk;
        let nl = buffer.indexOf('\n');
        while (nl >= 0) {
          const line = buffer.slice(0, nl).replace(/\r$/, '');
          buffer = buffer.slice(nl + 1);
          this.recordStderr(line);
          nl = buffer.indexOf('\n');
        }
      }
      const tail = buffer.replace(/\r$/, '');
      if (tail.length > 0) {
        this.recordStderr(tail);
      }
    } catch {
      // Ignore stderr termination errors.
    }
  }

  private recordStderr(line: string): void {
    if (!line.trim()) return;
    this.stderrLines.push(line);
    if (this.stderrLines.length > MAX_STDERR_LINES) {
      this.stderrLines.shift();
    }
  }

  private handleLine(line: string): void {
    const trimmed = line.trim();
    if (!trimmed) return;
    let decoded: unknown;
    try {
      decoded = JSON.parse(trimmed);
    } catch {
      // Non-protocol output on stdout is retained as diagnostic stderr context.
      this.recordStderr(trimmed);
      return;
    }
    if (!decoded || typeof decoded !== 'object' || Array.isArray(decoded)) {
      this.recordStderr(trimmed);
      return;
    }
    this.receiveMessage(decoded as JsonObject);
  }

  private receiveMessage(message: JsonObject): void {
    const method = message.method;
    const id = message.id;

    if (typeof method === 'string') {
      const params = asJsonObject(message.params);
      if (id === undefined || id === null) {
        try {
          this.handlers.onNotification(method, params);
        } catch {
          // Notification listeners must never crash the stdout pump.
        }
      } else {
        void this.answerReverseRequest(id, method, params);
      }
      return;
    }

    if (typeof id !== 'number') return;
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);

    const err = message.error;
    if (err && typeof err === 'object' && !Array.isArray(err)) {
      const errObj = err as JsonObject;
      const code =
        typeof errObj.code === 'number'
          ? errObj.code
          : AcpError.INTERNAL_ERROR;
      const msg =
        typeof errObj.message === 'string' ? errObj.message : 'ACP Error';
      entry.reject(new AcpError(code, msg, errObj.data));
      return;
    }

    entry.resolve(asJsonObject(message.result));
  }

  private async answerReverseRequest(
    id: unknown,
    method: string,
    params: JsonObject,
  ): Promise<void> {
    let reply: JsonObject;
    try {
      const result = await this.handlers.onRequest(method, params);
      reply = { result: result ?? {} };
    } catch (error) {
      if (error instanceof AcpError) {
        reply = {
          error: {
            code: error.code,
            message: error.message,
            ...(error.data !== undefined ? { data: error.data } : {}),
          },
        };
      } else {
        reply = {
          error: {
            code: AcpError.INTERNAL_ERROR,
            message: error instanceof Error ? error.message : String(error),
          },
        };
      }
    }
    if (this.isDone) return;
    this.sendRaw({ jsonrpc: '2.0', id, ...reply });
  }

  private markClosed(): void {
    if (this.isDone) return;
    this.isDone = true;
    const pendingEntries = Array.from(this.pending.values());
    this.pending.clear();
    const detail = this.recentStderr;
    const message = detail ? `Agent stopped\n${detail}` : 'Agent stopped';
    for (const entry of pendingEntries) {
      entry.reject(new AcpError(AcpError.CLOSED_CODE, message));
    }
  }
}
