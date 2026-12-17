import { existsSync } from "node:fs";
import type { RpcId } from "@baocode/kernel-sdk";

export interface CodexRpcMessage {
  jsonrpc?: string;
  id?: RpcId;
  method?: string;
  params?: Record<string, unknown>;
  result?: unknown;
  error?: { code?: number; message?: string; data?: unknown };
}

export interface CodexClientOptions {
  executable: string;
  extraArgs?: string[];
  cwd?: string;
  env?: Record<string, string | undefined>;
  requestTimeoutMs?: number;
  onNotification?: (method: string, params: Record<string, unknown>) => void;
  onRequest?: (id: RpcId, method: string, params: Record<string, unknown>) => void;
  onExit?: (code: number | null, stderrTail: string) => void;
  onLog?: (line: string) => void;
}

interface PendingRequest {
  method: string;
  resolve: (value: unknown) => void;
  reject: (reason: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

const DEFAULT_TIMEOUT_MS = 60_000;
const MAX_STDERR_LINES = 200;

function cleanEnv(
  env: Record<string, string | undefined> | undefined,
): Record<string, string> | undefined {
  if (!env) return undefined;
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(env)) {
    if (value !== undefined) out[key] = value;
  }
  return out;
}

/**
 * Bidirectional newline-delimited JSON-RPC client for `codex app-server --stdio`.
 *
 * Accepts incoming frames both with and without `"jsonrpc": "2.0"` because
 * `codex app-server` omits the envelope field on responses and notifications.
 */
export class CodexClient {
  private readonly proc: Bun.Subprocess<"pipe", "pipe", "pipe">;
  private readonly pending = new Map<RpcId, PendingRequest>();
  private readonly stderrLines: string[] = [];
  private readonly requestTimeoutMs: number;
  private readonly opts: CodexClientOptions;
  private nextId = 0;
  private closed = false;
  private exitNotified = false;

  constructor(opts: CodexClientOptions) {
    this.opts = opts;
    this.requestTimeoutMs = opts.requestTimeoutMs ?? DEFAULT_TIMEOUT_MS;
    const args = [opts.executable, "app-server", "--stdio", ...(opts.extraArgs ?? [])];
    this.proc = Bun.spawn(args, {
      ...(opts.cwd && existsSync(opts.cwd) ? { cwd: opts.cwd } : {}),
      env: cleanEnv(opts.env),
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
    });
    void this.readStdout();
    void this.readStderr();
    void this.proc.exited.then((code) => this.handleExit(code));
  }

  get isClosed(): boolean {
    return this.closed;
  }

  get stderrTail(): string {
    return this.stderrLines.join("\n").trim();
  }

  request<T = Record<string, unknown>>(
    method: string,
    params?: unknown,
    timeoutMs?: number,
  ): Promise<T> {
    if (this.closed) {
      return Promise.reject(new Error(`Codex app-server is closed (calling ${method})`));
    }
    const id = ++this.nextId;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Codex RPC request timed out: ${method}`));
      }, timeoutMs ?? this.requestTimeoutMs);
      this.pending.set(id, {
        method,
        resolve: resolve as (value: unknown) => void,
        reject,
        timer,
      });
      const payload: Record<string, unknown> = { jsonrpc: "2.0", id, method };
      if (params !== undefined) payload.params = params;
      this.write(payload);
    });
  }

  notify(method: string, params?: unknown): void {
    if (this.closed) return;
    const payload: Record<string, unknown> = { jsonrpc: "2.0", method };
    if (params !== undefined) payload.params = params;
    this.write(payload);
  }

  respond(id: RpcId, result: unknown): void {
    if (this.closed) return;
    this.write({ jsonrpc: "2.0", id, result });
  }

  respondError(id: RpcId, code: number, message: string): void {
    if (this.closed) return;
    this.write({ jsonrpc: "2.0", id, error: { code, message } });
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    this.rejectAll(new Error("Codex app-server closed"));
    try {
      await this.proc.stdin.end();
    } catch {
      // Ignore already-closed stdin.
    }
    try {
      this.proc.kill();
    } catch {
      // Ignore already-exited process.
    }
  }

  private write(message: Record<string, unknown>): void {
    try {
      this.proc.stdin.write(`${JSON.stringify(message)}\n`);
      void this.proc.stdin.flush();
    } catch (err) {
      this.pushStderr(`write error: ${err instanceof Error ? err.message : String(err)}`);
    }
  }

  private async readStdout(): Promise<void> {
    const reader = this.proc.stdout.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let newline = buffer.indexOf("\n");
        while (newline >= 0) {
          const line = buffer.slice(0, newline).replace(/\r$/, "").trim();
          buffer = buffer.slice(newline + 1);
          if (line.length > 0) this.handleLine(line);
          newline = buffer.indexOf("\n");
        }
      }
      const trailing = (buffer + decoder.decode()).replace(/\r$/, "").trim();
      if (trailing.length > 0) this.handleLine(trailing);
    } catch (err) {
      if (!this.closed) {
        this.pushStderr(`stdout read error: ${err instanceof Error ? err.message : String(err)}`);
      }
    } finally {
      reader.releaseLock();
    }
  }

  private async readStderr(): Promise<void> {
    const reader = this.proc.stderr.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let newline = buffer.indexOf("\n");
        while (newline >= 0) {
          const line = buffer.slice(0, newline).replace(/\r$/, "");
          buffer = buffer.slice(newline + 1);
          if (line.length > 0) this.pushStderr(line);
          newline = buffer.indexOf("\n");
        }
      }
      const trailing = (buffer + decoder.decode()).replace(/\r$/, "");
      if (trailing.length > 0) this.pushStderr(trailing);
    } catch {
      // Ignore stream shutdown errors.
    } finally {
      reader.releaseLock();
    }
  }

  private pushStderr(line: string): void {
    this.stderrLines.push(line);
    if (this.stderrLines.length > MAX_STDERR_LINES) {
      this.stderrLines.shift();
    }
    this.opts.onLog?.(line);
  }

  private handleLine(line: string): void {
    if (!line.startsWith("{")) {
      this.pushStderr(line);
      return;
    }
    let parsed: CodexRpcMessage;
    try {
      parsed = JSON.parse(line) as CodexRpcMessage;
    } catch {
      this.pushStderr(line);
      return;
    }
    if (!parsed || typeof parsed !== "object") return;

    const method = typeof parsed.method === "string" ? parsed.method : undefined;
    if (!method) {
      if (parsed.id === undefined) return;
      const entry = this.pending.get(parsed.id);
      if (!entry) return;
      this.pending.delete(parsed.id);
      clearTimeout(entry.timer);
      if (parsed.error) {
        const msg = parsed.error.message ?? `Codex RPC error (${parsed.error.code ?? -1})`;
        entry.reject(new Error(msg));
      } else {
        entry.resolve(parsed.result ?? {});
      }
      return;
    }

    const params =
      parsed.params && typeof parsed.params === "object" && !Array.isArray(parsed.params)
        ? parsed.params
        : {};

    if (parsed.id !== undefined) {
      this.opts.onRequest?.(parsed.id, method, params);
      return;
    }

    this.opts.onNotification?.(method, params);
  }

  private handleExit(code: number | null): void {
    if (this.exitNotified) return;
    this.exitNotified = true;
    const wasClosed = this.closed;
    this.closed = true;
    const tail = this.stderrTail;
    const detail = tail ? `: ${tail}` : "";
    this.rejectAll(new Error(`Codex app-server exited (code ${code ?? "null"})${detail}`));
    if (!wasClosed) {
      this.opts.onExit?.(code, tail);
    }
  }

  private rejectAll(error: Error): void {
    for (const entry of this.pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(error);
    }
    this.pending.clear();
  }
}
