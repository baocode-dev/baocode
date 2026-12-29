import type { ReadableStreamDefaultReader } from "node:stream/web";
import { existsSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { resolveSpawnCommand, type RpcId } from "@baocode/kernel-sdk";
import { codexClientRegistry, type RegisteredCodexClient } from "./shared_contracts.ts";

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

export interface CodexClientCallbacks {
  onNotification?: (method: string, params: Record<string, unknown>) => void;
  onRequest?: (id: RpcId, method: string, params: Record<string, unknown>) => void;
  onExit?: (code: number | null, stderrTail: string) => void;
  onLog?: (line: string) => void;
}

export interface CodexInitializeCapabilities {
  experimentalApi: boolean;
  requiredHumanApproval?: boolean;
  requestAttestation: boolean;
  explicitGatewayOauth?: boolean;
  mcpServerOpenaiFormElicitation?: boolean;
  optOutNotificationMethods?: string[] | null;
  extensions?: Record<string, unknown> | null;
}

export interface CodexInitializeResponse {
  userAgent?: string;
  codexHome?: string;
  platformFamily?: string;
  platformOs?: string;
  [key: string]: unknown;
}

export interface CodexInitializeOptions {
  clientInfo?: { name: string; title?: string; version: string };
  capabilities?: Partial<CodexInitializeCapabilities>;
}

export interface CodexClientCloseOptions {
  /** When true, invokes `onExit` after stopping (used for maintenance/forced stops). */
  notifyExit?: boolean;
  /** Optional diagnostic reason surfaced to pending callers and `onExit`. */
  reason?: string;
}

export interface CodexClientOptions extends CodexClientCallbacks {
  executable: string;
  /** Explicit CODEX_HOME associated with this client for maintenance-lock matching. */
  codexHome?: string;
  /** Aborting also stops an already running server and cancels pending requests. */
  signal?: AbortSignal;
  extraArgs?: string[];
  cwd?: string;
  env?: Record<string, string | undefined>;
  requestTimeoutMs?: number;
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
const WIN32_TASKKILL_TIMEOUT_MS = 3_000;
const UNSUPPORTED_INIT_CAP_PATTERN =
  /requiredHumanApproval|requestAttestation|unknown field|unrecognized field/i;

let nextClientSeq = 0;

function abortError(): Error {
  const error = new Error("Codex app-server aborted");
  error.name = "AbortError";
  return error;
}

async function settledWithin(promise: Promise<unknown>, ms: number): Promise<boolean> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise.then(
        () => true,
        () => true,
      ),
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

/** Terminates a Windows process tree via `taskkill /pid <pid> /T /F` without flashing a console. */
export async function killWindowsProcessTree(pid: number): Promise<boolean> {
  if (process.platform !== "win32" || !Number.isInteger(pid) || pid <= 0) {
    return false;
  }
  try {
    const killer = Bun.spawn(["taskkill", "/pid", String(pid), "/T", "/F"], {
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
      windowsHide: true,
    });
    const settled = await settledWithin(killer.exited, WIN32_TASKKILL_TIMEOUT_MS);
    if (!settled) {
      try {
        killer.kill();
      } catch {
        // Ignore already-exited killer.
      }
      return false;
    }
    return (await killer.exited.catch(() => -1)) === 0;
  } catch {
    return false;
  }
}

/**
 * Bidirectional newline-delimited JSON-RPC client for `codex app-server --stdio`.
 *
 * Accepts incoming frames both with and without `"jsonrpc": "2.0"` because
 * `codex app-server` omits the envelope field on responses and notifications.
 */
export class CodexClient {
  private proc: Bun.Subprocess<"pipe", "pipe", "pipe"> | null = null;
  private readonly pending = new Map<RpcId, PendingRequest>();
  private readonly stderrLines: string[] = [];
  private stderrLength = 0;
  private readonly requestTimeoutMs: number;
  private readonly opts: CodexClientOptions;
  private readonly clientId: string;
  private readonly executablePath: string;
  private effectiveCodexHome: string | undefined;
  private callbacks: CodexClientCallbacks;
  private _initializeResponse?: CodexInitializeResponse;
  private registryEntry?: RegisteredCodexClient;
  private unregisterRegistry?: () => void;
  private nextId = 0;
  private closed = false;
  private exitReported = false;
  private spawnError?: Error;
  private writeChain: Promise<void> = Promise.resolve();
  private readonly startup: Promise<void>;
  private readonly exited: Promise<void>;
  private closing: Promise<void> | null = null;
  private readonly onAbort = () => {
    void this.stop(abortError());
  };

  constructor(opts: CodexClientOptions) {
    if (opts.signal?.aborted) throw abortError();
    this.opts = opts;
    this.requestTimeoutMs = opts.requestTimeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.clientId = `codex-client-${++nextClientSeq}`;
    this.executablePath = opts.executable;
    this.effectiveCodexHome = opts.codexHome ?? opts.env?.CODEX_HOME;
    this.callbacks = {
      onNotification: opts.onNotification,
      onRequest: opts.onRequest,
      onExit: opts.onExit,
      onLog: opts.onLog,
    };
    opts.signal?.addEventListener("abort", this.onAbort, { once: true });
    this.startup = this.boot();
    this.exited = this.startup.then(
      () => this.monitor(),
      () => {},
    );
  }

  /** Awaits maintenance barriers and spawns the app-server before returning the ready transport. */
  static async create(opts: CodexClientOptions): Promise<CodexClient> {
    const client = new CodexClient(opts);
    await client.startup;
    return client;
  }

  get isClosed(): boolean {
    return this.closed;
  }

  get pid(): number | undefined {
    return this.proc?.pid;
  }

  get executable(): string {
    return this.executablePath;
  }

  get codexHome(): string | undefined {
    return this.effectiveCodexHome;
  }

  get initializeResponse(): CodexInitializeResponse | undefined {
    return this._initializeResponse;
  }

  get serverCodexHome(): string | undefined {
    const raw = this._initializeResponse?.codexHome;
    return typeof raw === "string" && raw.trim() ? raw.trim() : undefined;
  }

  get stderrTail(): string {
    return this.stderrLines.join("\n").trim();
  }

  setInitializeResponse(response: CodexInitializeResponse | undefined): void {
    this._initializeResponse = response;
    const serverHome = this.serverCodexHome;
    if (serverHome && !this.effectiveCodexHome) {
      this.effectiveCodexHome = serverHome;
      if (this.registryEntry) this.registryEntry.codexHome = serverHome;
      if (!this.closed && codexClientRegistry.isMaintenanceActive(serverHome, this.executablePath)) {
        void this.close({ notifyExit: true, reason: "maintenance" });
      }
    }
  }

  /**
   * Negotiates 0.180.0 capabilities (`experimentalApi`, `requiredHumanApproval`,
   * `requestAttestation: false`), saves `InitializeResponse`, and sends `initialized`.
   */
  async initialize(
    opts?: CodexInitializeOptions,
    timeoutMs?: number,
  ): Promise<CodexInitializeResponse> {
    const clientInfo = opts?.clientInfo ?? {
      name: "baocode",
      title: "BaoCode",
      version: "0.1.0",
    };
    const capabilities: CodexInitializeCapabilities = {
      experimentalApi: true,
      requiredHumanApproval: true,
      requestAttestation: false,
      ...opts?.capabilities,
    };
    let response: CodexInitializeResponse;
    try {
      response = await this.request<CodexInitializeResponse>(
        "initialize",
        { clientInfo, capabilities },
        timeoutMs,
      );
    } catch (err) {
      if (
        err instanceof CodexRpcError &&
        err.code === -32602 &&
        UNSUPPORTED_INIT_CAP_PATTERN.test(err.message)
      ) {
        response = await this.request<CodexInitializeResponse>(
          "initialize",
          {
            clientInfo,
            capabilities: { experimentalApi: capabilities.experimentalApi },
          },
          timeoutMs,
        );
      } else {
        throw err;
      }
    }
    const normalized =
      response && typeof response === "object" && !Array.isArray(response) ? response : {};
    this.setInitializeResponse(normalized);
    this.notify("initialized");
    return normalized;
  }

  request<T = Record<string, unknown>>(
    method: string,
    params?: unknown,
    timeoutMs?: number,
  ): Promise<T> {
    if (this.closed) {
      return Promise.reject(
        this.spawnError ?? new Error(`Codex app-server is closed (calling ${method})`),
      );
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
      this.write(payload, id);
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

  close(opts?: CodexClientCloseOptions): Promise<void> {
    const reason = opts?.reason?.trim();
    const message = reason ? `Codex app-server stopped (${reason})` : "Codex app-server closed";
    return this.stop(new Error(message), {
      notifyExit: opts?.notifyExit === true,
      strictTerminate: reason === "maintenance",
      reason,
    });
  }

  private async boot(): Promise<void> {
    const rawArgs = ["app-server", "--stdio", ...(this.opts.extraArgs ?? [])];
    const spawnSpec = resolveCodexSpawnCommand(this.executablePath, rawArgs, {
      env: this.opts.env,
    });
    const mergedEnv = spawnSpec.env ? { ...this.opts.env, ...spawnSpec.env } : this.opts.env;

    while (true) {
      await codexClientRegistry.waitForMaintenance(this.effectiveCodexHome, this.executablePath);
      if (this.closed) return;
      if (this.opts.signal?.aborted) {
        const err = abortError();
        this.markClosed(err);
        throw err;
      }
      if (codexClientRegistry.isMaintenanceActive(this.effectiveCodexHome, this.executablePath)) {
        continue;
      }

      let proc: Bun.Subprocess<"pipe", "pipe", "pipe">;
      try {
        proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
          ...(this.opts.cwd && existsSync(this.opts.cwd) ? { cwd: this.opts.cwd } : {}),
          env: cleanEnv(mergedEnv),
          stdin: "pipe",
          stdout: "pipe",
          stderr: "pipe",
          windowsHide: true,
        });
      } catch (err) {
        const error = err instanceof Error ? err : new Error(String(err));
        this.spawnError = error;
        this.pushStderr(`Codex app-server spawn error: ${error.message}`);
        if (!this.closed) {
          this.markClosed(error);
          this.reportExit(null);
        }
        throw error;
      }

      if (this.closed || this.opts.signal?.aborted) {
        await this.terminateProcess(proc);
        if (!this.closed) {
          const err = abortError();
          this.markClosed(err);
          throw err;
        }
        return;
      }

      const entry: RegisteredCodexClient = {
        id: this.clientId,
        codexHome: this.effectiveCodexHome,
        binaryPath: this.executablePath,
        stop: (reason?: string) =>
          this.close({
            notifyExit: reason === "maintenance" || reason === "shutdown",
            reason: reason ?? "maintenance",
          }),
      };
      const unregister = codexClientRegistry.tryRegister(entry);
      if (!unregister) {
        // A maintenance barrier became active while spawning; force-kill immediately and wait again.
        await this.terminateProcess(proc);
        if (this.closed) return;
        if (this.opts.signal?.aborted) {
          const err = abortError();
          this.markClosed(err);
          throw err;
        }
        continue;
      }

      this.proc = proc;
      this.registryEntry = entry;
      this.unregisterRegistry = unregister;
      return;
    }
  }

  private stop(
    error: Error,
    opts?: { notifyExit?: boolean; strictTerminate?: boolean; reason?: string },
  ): Promise<void> {
    if (this.closing) {
      const existing = this.closing;
      const waitClosing = async (): Promise<void> => {
        try {
          await existing;
          if (opts?.strictTerminate && this.proc) {
            const dead = await settledWithin(this.proc.exited, EXIT_GRACE_MS);
            if (!dead) {
              throw new Error(`Codex app-server (pid ${this.proc.pid}) failed to terminate`);
            }
            this.unregisterFromRegistry();
          }
        } finally {
          if (opts?.notifyExit && !this.exitReported) {
            if (opts.reason) this.pushStderr(error.message);
            await this.reportExitAsync(null);
          }
        }
      };
      return waitClosing();
    }
    if (this.closed) {
      const waitClosed = async (): Promise<void> => {
        try {
          await this.exited;
          if (opts?.strictTerminate && this.proc) {
            const dead = await settledWithin(this.proc.exited, EXIT_GRACE_MS);
            if (!dead) {
              throw new Error(`Codex app-server (pid ${this.proc.pid}) failed to terminate`);
            }
            this.unregisterFromRegistry();
          }
        } finally {
          if (opts?.notifyExit && !this.exitReported) {
            if (opts.reason) this.pushStderr(error.message);
            await this.reportExitAsync(null);
          }
        }
      };
      return waitClosed();
    }
    if (opts?.notifyExit && opts.reason) {
      this.pushStderr(error.message);
    }
    this.markClosed(error);
    const run = async (): Promise<void> => {
      try {
        await this.terminate(opts?.strictTerminate === true);
      } finally {
        if (opts?.notifyExit) {
          await this.reportExitAsync(null);
        }
      }
    };
    this.closing = run();
    return this.closing;
  }

  private async terminateProcess(
    proc: Bun.Subprocess<"pipe", "pipe", "pipe">,
    strict = false,
  ): Promise<boolean> {
    if (process.platform === "win32") {
      // Kill the full process tree while the parent PID is still alive so grandchildren are reaped.
      const killed = await killWindowsProcessTree(proc.pid);
      try {
        void Promise.resolve(proc.stdin.end()).catch(() => {});
      } catch {
        // Already closed.
      }
      let dead = killed && (await settledWithin(proc.exited, EXIT_GRACE_MS));
      if (!dead) {
        try {
          proc.kill();
        } catch {
          // Process already exited.
        }
        dead = await settledWithin(proc.exited, EXIT_GRACE_MS);
      }
      if (!dead && strict) {
        throw new Error(`Codex app-server (pid ${proc.pid}) failed to terminate`);
      }
      return dead;
    }

    // A stuck child may never drain stdin, so never await end() before killing.
    try {
      void Promise.resolve(proc.stdin.end()).catch(() => {});
    } catch {
      // Already closed.
    }
    try {
      proc.kill("SIGTERM");
    } catch {
      // Already exited.
    }
    let dead = await settledWithin(proc.exited, EXIT_GRACE_MS);
    if (!dead) {
      try {
        proc.kill("SIGKILL");
      } catch {
        // The process exited during the grace period.
      }
      dead = await settledWithin(proc.exited, EXIT_GRACE_MS);
    }
    if (!dead && strict) {
      throw new Error(`Codex app-server (pid ${proc.pid}) failed to terminate`);
    }
    return dead;
  }

  private async terminate(strict = false): Promise<void> {
    const proc = this.proc;
    if (!proc) {
      this.unregisterFromRegistry();
      return;
    }
    // Keep the client registered until OS process exit is confirmed so maintenance
    // locks cannot enter while termination is still in flight or if termination fails.
    const dead = await this.terminateProcess(proc, strict);
    if (dead) {
      await settledWithin(this.exited, EXIT_GRACE_MS);
      this.unregisterFromRegistry();
    }
  }

  private write(message: Record<string, unknown>, requestId?: RpcId): void {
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

    // Serialize all stdin writes & flushes through a single FIFO promise chain
    // so concurrent requests cannot interleave or drop frames under backpressure.
    this.writeChain = this.writeChain.then(async () => {
      try {
        await this.startup;
      } catch {
        return;
      }
      const proc = this.proc;
      if (this.closed || !proc) return;
      // Drop requests that already timed out or were cancelled while waiting in the queue.
      if (requestId !== undefined && !this.pending.has(requestId)) return;
      try {
        await proc.stdin.write(frame);
        if (this.closed || !this.proc) return;
        await proc.stdin.flush();
      } catch (err) {
        if (this.closed) return;
        const error = new Error(`Codex app-server write error: ${String(err)}`);
        this.pushStderr(error.message);
        void this.stop(error);
        this.reportExit(null);
      }
    });
  }

  private async monitor(): Promise<void> {
    const proc = this.proc;
    if (!proc) return;
    const stdout = proc.stdout.getReader();
    const stderr = proc.stderr.getReader();
    const drained = Promise.allSettled([
      this.readLines(stdout, "stdout"),
      this.readLines(stderr, "stderr"),
    ]);
    const code = await proc.exited.catch(() => null);
    // Bun can observe process exit before the final response and diagnostics.
    // A descendant may inherit a pipe, so also bound the wait for EOF.
    if (!(await settledWithin(drained, EXIT_GRACE_MS))) {
      void stdout.cancel().catch(() => {});
      void stderr.cancel().catch(() => {});
    }
    this.unregisterFromRegistry();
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
    const onLog = this.callbacks.onLog;
    if (onLog) void observe(() => onLog(tail));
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

    const params =
      parsed.params && typeof parsed.params === "object" && !Array.isArray(parsed.params)
        ? parsed.params
        : {};
    const id = typeof parsed.id === "string" || typeof parsed.id === "number" ? parsed.id : undefined;
    void this.dispatch(method, params, id);
  }

  private async dispatch(method: string, params: Record<string, unknown>, id?: RpcId): Promise<void> {
    try {
      if (id === undefined) await this.callbacks.onNotification?.(method, params);
      else if (this.callbacks.onRequest) await this.callbacks.onRequest(id, method, params);
      else this.respondError(id, -32601, `Unsupported server request: ${method}`);
    } catch (err) {
      this.pushStderr(`Codex handler failed for ${method}: ${String(err)}`);
      if (id !== undefined) this.respondError(id, -32603, "Codex request handler failed");
    }
  }

  private reportExit(code: number | null): void {
    if (this.exitReported) return;
    this.exitReported = true;
    const tail = this.stderrTail;
    const onExit = this.callbacks.onExit;
    void observe(() => onExit?.(code, tail));
  }

  private async reportExitAsync(code: number | null): Promise<void> {
    if (this.exitReported) return;
    this.exitReported = true;
    const tail = this.stderrTail;
    const onExit = this.callbacks.onExit;
    await observe(() => onExit?.(code, tail));
  }

  private unregisterFromRegistry(): void {
    this.unregisterRegistry?.();
    this.unregisterRegistry = undefined;
    this.registryEntry = undefined;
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
