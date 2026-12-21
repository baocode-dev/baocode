import { resolveSpawnCommand } from "@baocode/kernel-sdk";
import type { AcpClientOptions, AcpRequestOptions } from "./types.ts";

export const ACP_CLOSED_CODE = -32099;
export const ACP_TIMEOUT_CODE = -32098;
export const ACP_METHOD_NOT_FOUND = -32601;
export const ACP_INVALID_PARAMS = -32602;
export const ACP_INTERNAL_ERROR = -32603;

/** Error returned by an ACP agent or raised when the ACP transport closes. */
export class AcpError extends Error {
  constructor(
    readonly code: number,
    message: string,
    readonly data?: unknown,
  ) {
    super(message);
    this.name = "AcpError";
  }

  get closed(): boolean {
    return this.code === ACP_CLOSED_CODE;
  }
}

interface PendingRequest {
  method: string;
  resolve: (value: Record<string, unknown>) => void;
  reject: (err: unknown) => void;
  timer?: ReturnType<typeof setTimeout>;
}

function cleanEnv(
  env?: Record<string, string | undefined>,
): Record<string, string> | undefined {
  if (!env) return undefined;
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(env)) {
    if (v !== undefined) out[k] = v;
  }
  return out;
}

function asRecord(value: unknown): Record<string, unknown> {
  if (value && typeof value === "object" && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

/**
 * Stdio JSON-RPC 2.0 (NDJSON) client for an ACP agent subprocess spawned via
 * `Bun.spawn`.
 */
export class AcpClient {
  private readonly proc: ReturnType<typeof Bun.spawn>;
  private readonly stdin: {
    write(data: string | Uint8Array): number | Promise<number>;
    flush?(): void | Promise<void>;
    end?(): void | Promise<void>;
  };
  private readonly pending = new Map<number, PendingRequest>();
  private readonly stderrLines: string[] = [];
  private readonly maxStderrLines: number;
  private readonly defaultTimeoutMs: number;
  private readonly onRequest?: AcpClientOptions["onRequest"];
  private readonly onNotification?: AcpClientOptions["onNotification"];
  private readonly rawNotificationListeners = new Set<
    (method: string, params: Record<string, unknown>) => void
  >();
  private readonly onLog?: AcpClientOptions["onLog"];
  private readonly exitListeners = new Set<
    (code: number, stderr: string) => void
  >();

  private nextId = 0;
  private _closed = false;
  private _exitCode: number | null = null;
  private closePromise: Promise<void> | null = null;
  readonly exited: Promise<number>;

  constructor(options: AcpClientOptions) {
    this.maxStderrLines = options.maxStderrLines ?? 200;
    this.defaultTimeoutMs = options.defaultTimeoutMs ?? 60_000;
    this.onRequest = options.onRequest;
    this.onNotification = options.onNotification;
    if (options.onRawNotification) {
      this.rawNotificationListeners.add(options.onRawNotification);
    }
    this.onLog = options.onLog;

    const spawnSpec = resolveSpawnCommand(options.command, options.args, {
      env: options.env,
    });
    this.proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
      cwd: options.cwd,
      env: cleanEnv(options.env),
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
    });

    if (!this.proc.stdin || typeof this.proc.stdin === "number") {
      throw new Error("Failed to open piped stdin for ACP process");
    }
    this.stdin = this.proc.stdin;

    const stdoutDone =
      this.proc.stdout && typeof this.proc.stdout !== "number"
        ? this.readStdout(this.proc.stdout)
        : Promise.resolve();
    const stderrDone =
      this.proc.stderr && typeof this.proc.stderr !== "number"
        ? this.readStderr(this.proc.stderr)
        : Promise.resolve();

    this.exited = this.proc.exited.then(async (code) => {
      await Promise.allSettled([stdoutDone, stderrDone]);
      this._exitCode = code;
      this.markClosed(`ACP process exited with code ${code}`);
      const tail = this.getStderr();
      for (const listener of [...this.exitListeners]) {
        try {
          listener(code, tail);
        } catch {
          // Ignore listener errors during shutdown.
        }
      }
      this.exitListeners.clear();
      return code;
    });
  }

  get closed(): boolean {
    return this._closed;
  }

  get isClosed(): boolean {
    return this._closed;
  }

  get pid(): number {
    return this.proc.pid;
  }

  onRawNotification(
    cb: (method: string, params: Record<string, unknown>) => void,
  ): () => void {
    this.rawNotificationListeners.add(cb);
    return () => {
      this.rawNotificationListeners.delete(cb);
    };
  }

  onExit(cb: (code: number, stderr: string) => void): () => void {
    if (this._exitCode !== null) {
      cb(this._exitCode, this.getStderr());
      return () => {};
    }
    this.exitListeners.add(cb);
    return () => {
      this.exitListeners.delete(cb);
    };
  }

  getStderrLines(): string[] {
    return [...this.stderrLines];
  }

  getStderr(): string {
    return this.stderrLines.join("\n").trim();
  }

  stderrTail(maxLines = 40): string {
    if (maxLines <= 0 || this.stderrLines.length === 0) return "";
    return this.stderrLines.slice(-maxLines).join("\n").trim();
  }

  request<T extends Record<string, unknown> = Record<string, unknown>>(
    method: string,
    params: Record<string, unknown> = {},
    opts?: AcpRequestOptions,
  ): Promise<T> {
    if (this._closed) {
      return Promise.reject(
        new AcpError(ACP_CLOSED_CODE, "ACP process is closed"),
      );
    }
    const id = ++this.nextId;
    const timeoutMs =
      opts?.timeoutMs !== undefined ? opts.timeoutMs : this.defaultTimeoutMs;

    return new Promise<T>((resolvePromise, rejectPromise) => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      if (timeoutMs > 0) {
        timer = setTimeout(() => {
          this.pending.delete(id);
          rejectPromise(
            new AcpError(
              ACP_TIMEOUT_CODE,
              `ACP request "${method}" timed out after ${timeoutMs}ms`,
            ),
          );
        }, timeoutMs);
      }
      this.pending.set(id, {
        method,
        resolve: resolvePromise as (value: Record<string, unknown>) => void,
        reject: rejectPromise,
        timer,
      });
      try {
        this.writeFrame({ jsonrpc: "2.0", id, method, params });
      } catch (err) {
        if (timer) clearTimeout(timer);
        this.pending.delete(id);
        rejectPromise(
          new AcpError(ACP_CLOSED_CODE, `Failed to send "${method}": ${String(err)}`),
        );
      }
    });
  }

  notify(method: string, params: Record<string, unknown> = {}): void {
    if (this._closed) return;
    try {
      this.writeFrame({ jsonrpc: "2.0", method, params });
    } catch {
      // Transport closed while notifying.
    }
  }

  close(graceMs = 1500): Promise<void> {
    if (this.closePromise) return this.closePromise;
    this.markClosed("ACP client closed");
    this.closePromise = (async () => {
      try {
        await this.stdin.end?.();
      } catch {
        // Ignore already-closed stdin.
      }
      if (this._exitCode !== null) return;
      try {
        this.proc.kill("SIGTERM");
      } catch {
        // Process may already have exited.
      }
      const waitWithTimeout = async (ms: number): Promise<boolean> => {
        let timer: ReturnType<typeof setTimeout> | undefined;
        try {
          return await Promise.race([
            this.exited.then(() => true),
            new Promise<boolean>((r) => {
              timer = setTimeout(() => r(false), ms);
            }),
          ]);
        } finally {
          if (timer !== undefined) clearTimeout(timer);
        }
      };
      const exitedInTime = await waitWithTimeout(graceMs);
      if (!exitedInTime && this._exitCode === null) {
        try {
          this.proc.kill("SIGKILL");
        } catch {
          // Process may have exited between timer and kill.
        }
        await waitWithTimeout(500);
      }
    })();
    return this.closePromise;
  }

  private writeFrame(message: Record<string, unknown>): void {
    const line = `${JSON.stringify(message)}\n`;
    this.stdin.write(line);
    this.stdin.flush?.();
  }

  private pushStderr(line: string): void {
    const clean = line.endsWith("\r") ? line.slice(0, -1) : line;
    if (clean.length === 0) return;
    this.stderrLines.push(clean);
    if (this.stderrLines.length > this.maxStderrLines) {
      this.stderrLines.splice(0, this.stderrLines.length - this.maxStderrLines);
    }
  }

  private async readStderr(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder("utf-8");
    let buffer = "";
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let idx = buffer.indexOf("\n");
        while (idx !== -1) {
          this.pushStderr(buffer.slice(0, idx));
          buffer = buffer.slice(idx + 1);
          idx = buffer.indexOf("\n");
        }
      }
      buffer += decoder.decode();
      if (buffer.length > 0) this.pushStderr(buffer);
    } catch {
      // Ignore stream cancellation on kill.
    } finally {
      reader.releaseLock();
    }
  }

  private async readStdout(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder("utf-8");
    let buffer = "";
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let idx = buffer.indexOf("\n");
        while (idx !== -1) {
          this.handleLine(buffer.slice(0, idx));
          buffer = buffer.slice(idx + 1);
          idx = buffer.indexOf("\n");
        }
      }
      buffer += decoder.decode();
      if (buffer.length > 0) this.handleLine(buffer);
    } catch {
      // Ignore stream cancellation on kill.
    } finally {
      reader.releaseLock();
    }
  }

  private handleLine(rawLine: string): void {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    const trimmed = line.trim();
    if (!trimmed) return;
    if (!trimmed.startsWith("{")) {
      // Ignore non-JSON banner output and record it for diagnostics.
      this.pushStderr(trimmed);
      this.onLog?.("debug", `[acp stdout] ${trimmed}`);
      return;
    }

    let parsed: unknown;
    try {
      parsed = JSON.parse(trimmed);
    } catch {
      this.pushStderr(trimmed);
      this.onLog?.("debug", `[acp stdout malformed] ${trimmed}`);
      return;
    }

    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return;
    const msg = parsed as Record<string, unknown>;
    const method = msg.method;
    const id = msg.id;

    if (typeof method === "string") {
      const params = asRecord(msg.params);
      if (id === undefined || id === null) {
        try {
          this.onNotification?.(method, params);
        } catch (err) {
          this.onLog?.(
            "warn",
            `ACP notification handler failed for "${method}": ${String(err)}`,
          );
        }
        for (const listener of [...this.rawNotificationListeners]) {
          try {
            listener(method, params);
          } catch (err) {
            this.onLog?.(
              "warn",
              `ACP raw notification listener failed for "${method}": ${String(err)}`,
            );
          }
        }
      } else if (typeof id === "string" || typeof id === "number") {
        void this.answerServerRequest(id, method, params);
      }
      return;
    }

    if (typeof id !== "number") return;
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    if (entry.timer) clearTimeout(entry.timer);

    if (msg.error && typeof msg.error === "object") {
      const errObj = asRecord(msg.error);
      const code =
        typeof errObj.code === "number" ? errObj.code : ACP_INTERNAL_ERROR;
      const message =
        typeof errObj.message === "string" ? errObj.message : "ACP error";
      entry.reject(new AcpError(code, message, errObj.data));
      return;
    }
    entry.resolve(asRecord(msg.result));
  }

  private async answerServerRequest(
    id: string | number,
    method: string,
    params: Record<string, unknown>,
  ): Promise<void> {
    let reply: Record<string, unknown>;
    if (!this.onRequest) {
      reply = {
        error: {
          code: ACP_METHOD_NOT_FOUND,
          message: `Unsupported client method: ${method}`,
        },
      };
    } else {
      try {
        const result = await this.onRequest(method, params);
        reply = { result: result ?? null };
      } catch (err) {
        if (err instanceof AcpError) {
          reply = {
            error: {
              code: err.code,
              message: err.message,
              ...(err.data !== undefined ? { data: err.data } : {}),
            },
          };
        } else {
          reply = {
            error: {
              code: ACP_INTERNAL_ERROR,
              message: err instanceof Error ? err.message : String(err),
            },
          };
        }
      }
    }
    if (this._closed) return;
    try {
      this.writeFrame({ jsonrpc: "2.0", id, ...reply });
    } catch {
      // Transport closed before reply could be sent.
    }
  }

  private markClosed(reason: string): void {
    if (this._closed) return;
    this._closed = true;
    const error = new AcpError(ACP_CLOSED_CODE, reason);
    for (const [id, entry] of this.pending) {
      if (entry.timer) clearTimeout(entry.timer);
      entry.reject(error);
      this.pending.delete(id);
    }
  }
}
