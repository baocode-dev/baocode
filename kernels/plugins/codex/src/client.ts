import type { ReadableStreamDefaultReader } from "node:stream/web";
import { existsSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { resolveSpawnCommand, type RpcId } from "@baocode/kernel-sdk";

const CODEX_WINDOWS_PLATFORMS: Record<string, { triple: string; pkg: string }> = {
  x64: { triple: "x86_64-pc-windows-msvc", pkg: "@openai/codex-win32-x64" },
  arm64: { triple: "aarch64-pc-windows-msvc", pkg: "@openai/codex-win32-arm64" },
};

export interface CodexSpawnResolution {
  command: string;
  args: string[];
  env?: Record<string, string>;
}

/**
 * Resolves how to spawn the Codex CLI without passing arguments through a
 * Windows `.cmd`/`.bat` shim (which Bun rejects whenever arguments contain
 * `cmd.exe` metacharacters such as quotes in `-c mcp_servers.*={...}`).
 *
 * When a Windows npm/pnpm/yarn shim points at `@openai/codex/bin/codex.js`,
 * prefers invoking the packaged native `codex.exe` directly and falls back to
 * `[node, codex.js, ...args]`.
 */
export function resolveCodexSpawnCommand(
  executable: string,
  args: readonly string[],
  opts?: {
    env?: Record<string, string | undefined>;
    platform?: NodeJS.Platform;
    arch?: string;
    runtimeFallback?: string;
  },
): CodexSpawnResolution {
  const platform = opts?.platform ?? process.platform;
  const resolved = resolveSpawnCommand(executable, args, {
    env: opts?.env,
    platform,
    runtimeFallback: opts?.runtimeFallback,
  });
  if (platform !== "win32" || !resolved.scriptPath) {
    return { command: resolved.command, args: resolved.args };
  }

  const arch = opts?.arch ?? process.arch;
  const target = CODEX_WINDOWS_PLATFORMS[arch] ?? CODEX_WINDOWS_PLATFORMS.x64;
  const pkgRoot = dirname(dirname(resolved.scriptPath));
  const pkgShortName = target.pkg.split("/")[1]!;
  const candidates = [
    join(pkgRoot, "vendor", target.triple, "bin", "codex.exe"),
    join(pkgRoot, "node_modules", target.pkg, "vendor", target.triple, "bin", "codex.exe"),
    join(dirname(pkgRoot), pkgShortName, "vendor", target.triple, "bin", "codex.exe"),
  ];
  try {
    const req = createRequire(resolved.scriptPath);
    const pkgJson = req.resolve(`${target.pkg}/package.json`);
    candidates.unshift(join(dirname(pkgJson), "vendor", target.triple, "bin", "codex.exe"));
  } catch {
    // Package resolution is optional; fall through to static path probes.
  }

  for (const nativeExe of candidates) {
    if (existsSync(nativeExe)) {
      return {
        command: nativeExe,
        args: [...args],
        env: { CODEX_MANAGED_PACKAGE_ROOT: pkgRoot },
      };
    }
  }

  return { command: resolved.command, args: resolved.args };
}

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
  /** Aborting also stops an already running server and cancels pending requests. */
  signal?: AbortSignal;
  extraArgs?: string[];
  cwd?: string;
  env?: Record<string, string | undefined>;
  requestTimeoutMs?: number;
  onNotification?: (method: string, params: Record<string, unknown>) => void;
  onRequest?: (id: RpcId, method: string, params: Record<string, unknown>) => void;
  onExit?: (code: number | null, stderrTail: string) => void;
  onLog?: (line: string) => void;
}

export class CodexRpcError extends Error {
  constructor(
    readonly code: number,
    message: string,
    readonly data?: unknown,
  ) {
    super(message);
    this.name = "CodexRpcError";
  }
}

interface PendingRequest {
  resolve: (value: unknown) => void;
  reject: (reason: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

const DEFAULT_TIMEOUT_MS = 60_000;
const MAX_STDERR_LINES = 200;
const MAX_STDERR_CHARS = 32 * 1024;
const EXIT_GRACE_MS = 1_000;

function abortError(): Error {
  const error = new Error("Codex app-server aborted");
  error.name = "AbortError";
  return error;
}

async function settledWithin(promise: Promise<unknown>, ms: number): Promise<boolean> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise.then(() => true, () => true),
      new Promise<boolean>((resolve) => {
        timer = setTimeout(() => resolve(false), ms);
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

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
  private stderrLength = 0;
  private readonly requestTimeoutMs: number;
  private readonly opts: CodexClientOptions;
  private nextId = 0;
  private closed = false;
  private readonly exited: Promise<void>;
  private closing: Promise<void> | null = null;
  private readonly onAbort = () => { void this.stop(abortError()); };

  constructor(opts: CodexClientOptions) {
    if (opts.signal?.aborted) throw abortError();
    this.opts = opts;
    this.requestTimeoutMs = opts.requestTimeoutMs ?? DEFAULT_TIMEOUT_MS;
    const rawArgs = ["app-server", "--stdio", ...(opts.extraArgs ?? [])];
    const spawnSpec = resolveCodexSpawnCommand(opts.executable, rawArgs, { env: opts.env });
    const mergedEnv = spawnSpec.env ? { ...opts.env, ...spawnSpec.env } : opts.env;
    this.proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
      ...(opts.cwd && existsSync(opts.cwd) ? { cwd: opts.cwd } : {}),
      env: cleanEnv(mergedEnv),
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
      windowsHide: true,
    });
    opts.signal?.addEventListener("abort", this.onAbort, { once: true });
    this.exited = this.monitor();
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
        resolve: resolve as (value: unknown) => void,
        reject,
        timer,
      });
      const payload: Record<string, unknown> = { jsonrpc: "2.0", id, method };
      if (params !== undefined) payload.params = params;
      void this.write(payload, id);
    });
  }

  notify(method: string, params?: unknown): void {
    if (this.closed) return;
    const payload: Record<string, unknown> = { jsonrpc: "2.0", method };
    if (params !== undefined) payload.params = params;
    void this.write(payload);
  }

  respond(id: RpcId, result: unknown): void {
    if (this.closed) return;
    void this.write({ jsonrpc: "2.0", id, result });
  }

  respondError(id: RpcId, code: number, message: string): void {
    if (this.closed) return;
    void this.write({ jsonrpc: "2.0", id, error: { code, message } });
  }

  close(): Promise<void> {
    return this.stop(new Error("Codex app-server closed"));
  }

  private stop(error: Error): Promise<void> {
    if (this.closing) return this.closing;
    if (this.closed) return this.exited;
    this.markClosed(error);
    this.closing = this.terminate();
    return this.closing;
  }

  private async terminate(): Promise<void> {
    // A stuck child may never drain stdin, so never await end() before killing.
    try {
      void Promise.resolve(this.proc.stdin.end()).catch(() => {});
    } catch {
      // Already closed.
    }
    try {
      this.proc.kill("SIGTERM");
    } catch {
      // Already exited.
    }
    if (!(await settledWithin(this.proc.exited, EXIT_GRACE_MS))) {
      try {
        this.proc.kill("SIGKILL");
      } catch {
        // The process exited during the grace period.
      }
    }
    await settledWithin(this.exited, EXIT_GRACE_MS);
  }

  private async write(message: Record<string, unknown>, requestId?: RpcId): Promise<void> {
    let frame: string;
    try {
      frame = JSON.stringify(message) + "\n";
    } catch (err) {
      // A non-serializable parameter affects only this request, not the pipe.
      const error = new Error(`Codex RPC serialization failed: ${String(err)}`);
      if (requestId !== undefined) this.takePending(requestId)?.reject(error);
      else this.pushStderr(error.message);
      return;
    }
    try {
      await this.proc.stdin.write(frame);
      await this.proc.stdin.flush();
    } catch (err) {
      if (this.closed) return;
      const error = new Error(`Codex app-server write error: ${String(err)}`);
      this.pushStderr(error.message);
      void this.stop(error);
      this.reportExit(null);
    }
  }

  private async monitor(): Promise<void> {
    const stdout = this.proc.stdout.getReader();
    const stderr = this.proc.stderr.getReader();
    const drained = Promise.allSettled([
      this.readLines(stdout, "stdout"),
      this.readLines(stderr, "stderr"),
    ]);
    const code = await this.proc.exited.catch(() => null);
    // Bun can observe process exit before the final response and diagnostics.
    // A descendant may inherit a pipe, so also bound the wait for EOF.
    if (!(await settledWithin(drained, EXIT_GRACE_MS))) {
      void stdout.cancel().catch(() => {});
      void stderr.cancel().catch(() => {});
    }
    if (this.closed) return;
    // Callers surface these errors in chat and status cards. Keep diagnostics
    // on the dedicated exit observer so raw CLI logs never reach those views.
    this.markClosed(new Error(`Codex app-server exited (code ${code ?? "null"})`));
    this.reportExit(code);
  }

  private async readLines(
    reader: ReadableStreamDefaultReader<Uint8Array>,
    channel: "stdout" | "stderr",
  ): Promise<void> {
    const decoder = new TextDecoder();
    const consume = (line: string) => {
      if (channel === "stderr") {
        if (line) this.pushStderr(line);
      } else if (!this.closed && line.trim()) {
        this.handleLine(line.trim());
      }
    };
    let buffer = "";
    try {
      while (true) {
        const { value, done } = await reader.read();
        const offset = buffer.length;
        buffer += decoder.decode(value, { stream: !done });
        let start = 0;
        let newline = buffer.indexOf("\n", offset);
        while (newline >= 0) {
          consume(buffer.slice(start, newline).replace(/\r$/, ""));
          start = newline + 1;
          newline = buffer.indexOf("\n", start);
        }
        buffer = buffer.slice(start);
        if (channel === "stderr" && buffer.length > MAX_STDERR_CHARS) {
          buffer = buffer.slice(-MAX_STDERR_CHARS);
        }
        if (done) {
          consume(buffer.replace(/\r$/, ""));
          break;
        }
      }
    } catch (err) {
      if (!this.closed) this.pushStderr(`${channel} read error: ${String(err)}`);
    } finally {
      reader.releaseLock();
    }
  }

  private pushStderr(line: string): void {
    const tail = line.slice(-MAX_STDERR_CHARS);
    this.stderrLines.push(tail);
    this.stderrLength += tail.length + 1;
    while (this.stderrLines.length > MAX_STDERR_LINES || this.stderrLength > MAX_STDERR_CHARS + 1) {
      this.stderrLength -= this.stderrLines.shift()!.length + 1;
    }
    if (this.opts.onLog) void observe(() => this.opts.onLog?.(tail));
  }

  private takePending(id: RpcId): PendingRequest | undefined {
    const entry = this.pending.get(id);
    if (entry) {
      this.pending.delete(id);
      clearTimeout(entry.timer);
    }
    return entry;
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
      const entry = this.takePending(parsed.id);
      if (!entry) return;
      if (parsed.error) {
        const code = parsed.error.code ?? -1;
        const message = parsed.error.message ?? `Codex RPC error (${code})`;
        entry.reject(new CodexRpcError(code, message, parsed.error.data));
      } else if ("result" in parsed) {
        entry.resolve(parsed.result ?? {});
      } else {
        entry.reject(new Error("Malformed Codex RPC response"));
      }
      return;
    }

    const params = parsed.params && typeof parsed.params === "object" && !Array.isArray(parsed.params)
      ? parsed.params
      : {};
    const id = typeof parsed.id === "string" || typeof parsed.id === "number" ? parsed.id : undefined;
    void this.dispatch(method, params, id);
  }

  private async dispatch(method: string, params: Record<string, unknown>, id?: RpcId): Promise<void> {
    try {
      if (id === undefined) await this.opts.onNotification?.(method, params);
      else if (this.opts.onRequest) await this.opts.onRequest(id, method, params);
      else this.respondError(id, -32601, `Unsupported server request: ${method}`);
    } catch (err) {
      this.pushStderr(`Codex handler failed for ${method}: ${String(err)}`);
      if (id !== undefined) this.respondError(id, -32603, "Codex request handler failed");
    }
  }

  private reportExit(code: number | null): void {
    const tail = this.stderrTail;
    void observe(() => this.opts.onExit?.(code, tail));
  }

  private markClosed(error: Error): void {
    this.closed = true;
    this.opts.signal?.removeEventListener("abort", this.onAbort);
    for (const entry of this.pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(error);
    }
    this.pending.clear();
  }
}

// Observers may throw or return a rejected promise. Neither should stop the reader.
async function observe(callback: () => void): Promise<void> {
  try {
    await callback();
  } catch {
    // Never log through a failing observer.
  }
}
