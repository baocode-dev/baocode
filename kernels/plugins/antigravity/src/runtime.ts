import { createHash } from "node:crypto";
import { existsSync, statSync } from "node:fs";
import {
  chmod,
  mkdir,
  mkdtemp,
  readFile,
  rename,
  rm,
  unlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import {
  ACP_CLOSED_CODE,
  ACP_INTERNAL_ERROR,
  ACP_METHOD_NOT_FOUND,
  ACP_TIMEOUT_CODE,
  AcpError,
} from "@baocode/kernel-acp";
import {
  spawnProcessTree,
  terminateProcessTree,
} from "@baocode/kernel-sdk";
import type {
  AccountBalanceCustomResolver,
  DownloadAssetOptions,
  KernelHostContext,
  LocalizedText,
  PluginAccountSelectParams,
  PluginAccountSelectResult,
  PluginAccountsManifest,
  PluginAccountsSnapshot,
  PluginQuotaSnapshot,
  PluginStatusPanel,
  PromptInputOptions,
} from "@baocode/kernel-sdk";
import {
  AgyAccountStore,
  type AgyFailoverErrorKind,
  DEFAULT_QUOTA_COOLDOWN_MS,
  type StoredAgyAccount,
  readGeminiDirTokenIdentity,
} from "./accounts.ts";
import {
  AgyAccountCache,
  type AgyModel,
  type AgyModelsCache,
  AgyOnboardingLogWatcher,
  type AgyQuota,
  AgyQuotaCache,
  AgySignInBrowserShim,
  isAgyQuotaEmpty,
  isAgyWebSocketOnboardingRegression,
  killProcessBestEffort,
  runAgyModels,
  runAgyQuota,
  runHeadlessRemoteSignIn,
} from "./cli.ts";
import {
  type AgyCredentialSyncResult,
  type LocalAgyCredential,
  type LocalCliCredentialSnapshot,
  UNCHANGED_CREDENTIAL_SYNC,
  applyRemoteLocalCredentials,
  buildProcessEnvironment,
  clearSignedOut,
  ensurePrimaryFileToken,
  exportLocalCredentials,
  hasSignedOutMarker,
  isKeychainSignedOutBlocked,
  isLocalCredentialBlockedBySignedOut,
  markSignedOut,
  probeLocalAgyCredential,
  readLocalCliAgyCredential,
  readMacOsKeychainAgyMetadata,
  readTargetTokenMeta,
  syncUserFileTokens,
  usesFileTokenStorage,
} from "./credentials.ts";
import {
  AGY_HELLO,
  AGY_VERSION_PATTERN,
  type AgyBuild,
  AgyRelease,
  AgyUnavailable,
  DEFAULT_DOWNLOADS_PREFIX,
  DEFAULT_RELEASE_FEED,
  DEFAULT_REMOTE_PROBE_TIMEOUT_MS,
  ManagedAgy,
  adoptLegacyAgyRoot,
  appHome,
  expandLeadingTilde,
  isAllowedDownloadUrl,
  isLinuxPlatform,
  isMacPlatform,
  isRunnableFile,
  isTarGzPath,
  isWindowsPlatform,
  isZipPath,
  parseReleaseManifest,
  resolveGuiDataDir,
  resolveProxyUrl,
  resolveSharedAgyRoot,
  runVersionCommand,
  targetOf,
  toRecordEnv,
  verifySha512,
} from "./release.ts";
import {
  type AgyCliSource,
  type AgyStatusState,
  buildAgyQuotaSnapshot,
  buildAgyStatusPanel,
  toModelListResult,
} from "./status.ts";

// Re-export core types & helpers for sibling modules (`transport.ts`, `index.ts`).
export {
  AGY_EFFORTS,
  AGY_HELLO,
  AgyUnavailable,
  isAgySignInRequired,
} from "./release.ts";
export {
  type AgyCredentialSyncResult,
  exportLocalCredentials,
  extractJwtEmail,
  maskEmail,
} from "./credentials.ts";
export type { AgyModel, AgyQuota } from "./cli.ts";
export type { AgyBuild } from "./release.ts";
export type {
  AgyFailoverClassification,
  AgyFailoverErrorKind,
} from "./accounts.ts";

export interface AgyAccountFailoverResult {
  readonly switched: boolean;
  readonly fromAccountId: string | null;
  readonly fromAccount: string | null;
  readonly toAccountId: string | null;
  readonly toAccount: string | null;
  readonly toFingerprint: string | null;
  readonly reason?:
    | "manual"
    | "api_key_mode"
    | "no_available_account"
    | "already_healthy";
  readonly nextRecoveryMs?: number | null;
}

// --- Detachable ACP Process Transport & Connection ---------------------------

export interface AcpExit {
  code: number;
  stderr: string;
}

export type AcpRequestHandler = (
  method: string,
  params: Record<string, unknown>,
) => Promise<unknown> | unknown;

export type AcpNotificationHandler = (
  method: string,
  params: Record<string, unknown>,
) => void;

export interface AgyAcpConnectionHandlers {
  onRequest?: AcpRequestHandler;
  onNotification?: AcpNotificationHandler;
  defaultTimeoutMs?: number;
}

/**
 * Scrubs BaoCode scheduler tokens, API keys, and Authorization Bearer headers
 * before surfacing Antigravity process stderr or launch diagnostics.
 */
export function redactAgyDiagnostics(
  raw: string,
  extraSecrets?: readonly (string | undefined | null)[],
): string {
  let scrubbed = raw;
  if (extraSecrets && extraSecrets.length > 0) {
    const candidates = new Set<string>();
    for (const item of extraSecrets) {
      if (typeof item !== "string") continue;
      const trimmed = item.trim();
      if (trimmed.length < 3) continue;
      candidates.add(trimmed);
      try {
        const encoded = encodeURIComponent(trimmed);
        if (encoded && encoded !== trimmed) candidates.add(encoded);
      } catch {
        // Ignore encoding error.
      }
    }
    const ordered = [...candidates].sort((a, b) => b.length - a.length);
    for (const secret of ordered) {
      if (scrubbed.includes(secret)) {
        scrubbed = scrubbed.split(secret).join("[REDACTED]");
      }
    }
  }
  return scrubbed
    .replace(/(Authorization:\s*(?:Bearer|Basic)\s+)[^\s"',]+/gi, "$1[REDACTED]")
    .replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/g, "$1 [REDACTED]")
    .replace(
      /(\b(?:BAOCODE_SCHEDULE_TOKEN|GEMINI_API_KEY|BAOCODE_MCP_TOKEN_[A-Za-z0-9_]+)["']?\s*[:=]\s*["']?)[^\s"',;}{]+/gi,
      "$1[REDACTED]",
    );
}

/**
 * Broadcast NDJSON stdio transport wrapping one `antigravity acp` subprocess.
 * Matches Dart's `AcpProcessTransport` so {@link AgyRuntimeManager.warm} can
 * initialize a spare process, detach its temporary {@link AgyAcpConnection},
 * and hand the live transport to the next {@link AgyRuntimeManager.start} call.
 */
export class AgyProcessTransport {
  private readonly proc: ReturnType<typeof Bun.spawn>;
  private readonly stdin: {
    write(data: string | Uint8Array): number | Promise<number>;
    flush?(): void | Promise<void>;
    end?(): void | Promise<void>;
  };
  private readonly messageListeners = new Set<
    (message: Record<string, unknown>) => void
  >();
  private readonly doneListeners = new Set<() => void>();
  private readonly stderrRing: string[] = [];
  private readonly redact?: (line: string) => string;
  private exitCode: number | null = null;
  private stdoutClosed = false;
  private closing = false;
  private finished = false;
  private closePromise: Promise<void> | null = null;
  private resolveExited!: (exit: AcpExit) => void;

  readonly exited: Promise<AcpExit>;
  lastUsed: number = Date.now();
  idle = false;

  constructor(
    proc: ReturnType<typeof Bun.spawn>,
    opts?: { onExit?: (code: number) => void; redact?: (line: string) => string },
  ) {
    this.proc = proc;
    this.redact = opts?.redact;
    if (!proc.stdin || typeof proc.stdin === "number") {
      throw new Error("Failed to open piped stdin for Antigravity process");
    }
    this.stdin = proc.stdin;
    this.exited = new Promise<AcpExit>((resolve) => {
      this.resolveExited = resolve;
    });

    if (proc.stdout && typeof proc.stdout !== "number") {
      void this.readStdout(proc.stdout);
    } else {
      this.stdoutClosed = true;
    }
    if (proc.stderr && typeof proc.stderr !== "number") {
      void this.readStderr(proc.stderr);
    }
    void proc.exited.then((code) => {
      this.exitCode = code;
      try {
        opts?.onExit?.(code);
      } catch {
        // Ignore callback errors on exit.
      }
      this.tryFinish();
    });
  }

  get pid(): number {
    return this.proc.pid;
  }

  get ended(): boolean {
    return this.exitCode !== null || this.closing;
  }

  get closed(): boolean {
    return this.ended;
  }

  getStderrLines(): string[] {
    return [...this.stderrRing];
  }

  getStderr(): string {
    return this.stderrRing.join("\n").trim();
  }

  stderrTail(maxLines = 40): string {
    if (maxLines <= 0) return "";
    return this.stderrRing.slice(-maxLines).join("\n").trim();
  }

  touch(): void {
    this.lastUsed = Date.now();
  }

  onMessage(cb: (message: Record<string, unknown>) => void): () => void {
    if (this.finished) return () => {};
    this.messageListeners.add(cb);
    return () => {
      this.messageListeners.delete(cb);
    };
  }

  onDone(cb: () => void): () => void {
    if (this.finished) {
      cb();
      return () => {};
    }
    this.doneListeners.add(cb);
    return () => {
      this.doneListeners.delete(cb);
    };
  }

  write(message: Record<string, unknown>): void {
    if (this.exitCode !== null) return;
    try {
      this.stdin.write(`${JSON.stringify(message)}\n`);
      this.stdin.flush?.();
    } catch {
      // Closed under us; exit follows.
    }
  }

  connect(handlers?: AgyAcpConnectionHandlers): AgyAcpConnection {
    return new AgyAcpConnection(this, handlers);
  }

  close(graceMs = 1_500): Promise<void> {
    if (this.closePromise) return this.closePromise;
    this.closing = true;
    this.closePromise = (async () => {
      if (this.exitCode !== null) {
        if (process.platform !== "win32") {
          await terminateProcessTree(this.proc, {
            graceMs: Math.min(graceMs, 400),
          });
        }
        return;
      }
      await terminateProcessTree(this.proc, {
        graceMs,
        closeStdin: () => this.stdin.end?.(),
      });
    })();
    return this.closePromise;
  }

  private pushStderr(line: string): void {
    const raw = line.endsWith("\r") ? line.slice(0, -1) : line;
    if (!raw) return;
    const clean = this.redact ? this.redact(raw) : raw;
    this.stderrRing.push(clean);
    if (this.stderrRing.length > 30) {
      this.stderrRing.shift();
    }
  }

  private handleLine(rawLine: string): void {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    const trimmed = line.trim();
    if (!trimmed) return;
    if (trimmed.startsWith("{")) {
      try {
        const parsed = JSON.parse(trimmed) as unknown;
        if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
          const msg = parsed as Record<string, unknown>;
          for (const listener of [...this.messageListeners]) {
            try {
              listener(msg);
            } catch {
              // Keep transport alive on handler failure.
            }
          }
          return;
        }
      } catch {
        // Non-JSON line recorded below.
      }
    }
    this.pushStderr(line);
  }

  private async readStreamLines(
    stream: ReadableStream<Uint8Array>,
    onLine: (line: string) => void,
  ): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder("utf-8", { fatal: false });
    const parts: string[] = [];
    const flush = (tail: string) => {
      if (parts.length === 0) return onLine(tail);
      if (tail.length > 0) parts.push(tail);
      onLine(parts.splice(0).join(""));
    };
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        const text = decoder.decode(value, { stream: true });
        let start = 0;
        let idx = text.indexOf("\n");
        while (idx !== -1) {
          flush(text.slice(start, idx));
          start = idx + 1;
          idx = text.indexOf("\n", start);
        }
        if (start < text.length) parts.push(text.slice(start));
      }
      const tail = decoder.decode();
      if (parts.length > 0 || tail.length > 0) flush(tail);
    } catch {
      // Stream cancelled on kill.
    } finally {
      reader.releaseLock();
    }
  }

  private async readStdout(stream: ReadableStream<Uint8Array>): Promise<void> {
    try {
      await this.readStreamLines(stream, (line) => this.handleLine(line));
    } finally {
      this.stdoutClosed = true;
      this.tryFinish();
    }
  }

  private async readStderr(stream: ReadableStream<Uint8Array>): Promise<void> {
    await this.readStreamLines(stream, (line) => this.pushStderr(line));
  }

  private tryFinish(): void {
    if (this.finished || this.exitCode === null || !this.stdoutClosed) return;
    this.finished = true;
    const exit: AcpExit = {
      code: this.exitCode,
      stderr: this.stderrRing.join("\n"),
    };
    this.resolveExited(exit);
    for (const listener of [...this.doneListeners]) {
      try {
        listener();
      } catch {
        // Ignore.
      }
    }
    this.doneListeners.clear();
    this.messageListeners.clear();
  }
}

interface PendingRpc {
  resolve: (value: Record<string, unknown>) => void;
  reject: (err: unknown) => void;
  timer?: ReturnType<typeof setTimeout>;
}

/**
 * JSON-RPC 2.0 ACP connection attached to an {@link AgyProcessTransport}.
 * Supports {@link detach} so a warmed process can be handed off cleanly.
 */
export class AgyAcpConnection {
  readonly transport: AgyProcessTransport;
  private onRequestHandler?: AcpRequestHandler;
  private onNotificationHandler?: AcpNotificationHandler;
  private readonly rawNotificationListeners = new Set<AcpNotificationHandler>();
  private readonly defaultTimeoutMs: number;
  private readonly pending = new Map<number, PendingRpc>();
  private readonly unsubMessage: () => void;
  private readonly unsubDone: () => void;
  private nextId = 0;
  private _done = false;

  constructor(
    transport: AgyProcessTransport,
    handlers?: AgyAcpConnectionHandlers,
  ) {
    this.transport = transport;
    this.onRequestHandler = handlers?.onRequest;
    this.onNotificationHandler = handlers?.onNotification;
    this.defaultTimeoutMs = handlers?.defaultTimeoutMs ?? 0;
    this.unsubMessage = transport.onMessage((msg) => this.receive(msg));
    this.unsubDone = transport.onDone(() => this.handleClosed());
  }

  get done(): boolean {
    return this._done;
  }

  get closed(): boolean {
    return this._done;
  }

  get isClosed(): boolean {
    return this._done;
  }

  get exited(): Promise<AcpExit> {
    return this.transport.exited;
  }

  getStderr(): string {
    return this.transport.getStderr();
  }

  stderrTail(maxLines = 40): string {
    return this.transport.stderrTail(maxLines);
  }

  setHandlers(handlers: {
    onRequest?: AcpRequestHandler;
    onNotification?: AcpNotificationHandler;
  }): void {
    if ("onRequest" in handlers) this.onRequestHandler = handlers.onRequest;
    if ("onNotification" in handlers) {
      this.onNotificationHandler = handlers.onNotification;
    }
  }

  onRawNotification(cb: AcpNotificationHandler): () => void {
    this.rawNotificationListeners.add(cb);
    return () => {
      this.rawNotificationListeners.delete(cb);
    };
  }

  request<T extends Record<string, unknown> = Record<string, unknown>>(
    method: string,
    params: Record<string, unknown> = {},
    opts?: { timeoutMs?: number },
  ): Promise<T> {
    if (this._done) {
      return Promise.reject(new AcpError(ACP_CLOSED_CODE, "Agent stopped"));
    }
    this.transport.touch();
    const id = ++this.nextId;
    const timeoutMs =
      opts?.timeoutMs !== undefined ? opts.timeoutMs : this.defaultTimeoutMs;
    return new Promise<T>((resolve, reject) => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      if (timeoutMs > 0) {
        timer = setTimeout(() => {
          this.pending.delete(id);
          reject(
            new AcpError(
              ACP_TIMEOUT_CODE,
              `ACP request "${method}" timed out after ${timeoutMs}ms`,
            ),
          );
        }, timeoutMs);
        timer.unref?.();
      }
      this.pending.set(id, {
        resolve: resolve as (value: Record<string, unknown>) => void,
        reject,
        timer,
      });
      this.transport.write({ jsonrpc: "2.0", id, method, params });
    });
  }

  notify(method: string, params: Record<string, unknown> = {}): void {
    if (this._done) return;
    this.transport.touch();
    this.transport.write({ jsonrpc: "2.0", method, params });
  }

  /** Detaches from `transport` without closing the underlying subprocess. */
  detach(): void {
    if (this._done) return;
    this._done = true;
    this.unsubMessage();
    this.unsubDone();
    this.rawNotificationListeners.clear();
    const err = new AcpError(ACP_CLOSED_CODE, "Connection detached");
    for (const entry of this.pending.values()) {
      if (entry.timer !== undefined) clearTimeout(entry.timer);
      entry.reject(err);
    }
    this.pending.clear();
  }

  close(graceMs?: number): Promise<void> {
    this.handleClosed();
    return this.transport.close(graceMs);
  }

  private receive(message: Record<string, unknown>): void {
    const method = message.method;
    const id = message.id;
    const rawParams = message.params;
    const params =
      rawParams && typeof rawParams === "object" && !Array.isArray(rawParams)
        ? (rawParams as Record<string, unknown>)
        : {};
    if (typeof method === "string") {
      if (id === undefined || id === null) {
        this.onNotificationHandler?.(method, params);
        for (const listener of [...this.rawNotificationListeners]) {
          listener(method, params);
        }
      } else if (typeof id === "string" || typeof id === "number") {
        void this.answer(id, method, params);
      }
      return;
    }
    if (typeof id !== "number") return;
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    if (entry.timer !== undefined) clearTimeout(entry.timer);
    const rawError = message.error;
    if (rawError && typeof rawError === "object" && !Array.isArray(rawError)) {
      const errObj = rawError as Record<string, unknown>;
      const code =
        typeof errObj.code === "number" ? errObj.code : ACP_INTERNAL_ERROR;
      const msg =
        typeof errObj.message === "string" ? errObj.message : "Error";
      entry.reject(new AcpError(code, msg, errObj.data));
      return;
    }
    const rawResult = message.result;
    entry.resolve(
      rawResult && typeof rawResult === "object" && !Array.isArray(rawResult)
        ? (rawResult as Record<string, unknown>)
        : {},
    );
  }

  private async answer(
    id: string | number,
    method: string,
    params: Record<string, unknown>,
  ): Promise<void> {
    let reply: Record<string, unknown>;
    if (!this.onRequestHandler) {
      reply = {
        error: {
          code: ACP_METHOD_NOT_FOUND,
          message: `Method not found: ${method}`,
        },
      };
    } else {
      try {
        reply = { result: (await this.onRequestHandler(method, params)) ?? null };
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
              code: ACP_INTERNAL_ERROR,
              message: error instanceof Error ? error.message : String(error),
            },
          };
        }
      }
    }
    if (this._done) return;
    this.transport.write({ jsonrpc: "2.0", id, ...reply });
  }

  private handleClosed(): void {
    if (this._done) return;
    this._done = true;
    this.unsubMessage();
    this.unsubDone();
    this.rawNotificationListeners.clear();
    const err = new AcpError(ACP_CLOSED_CODE, "Agent stopped");
    for (const entry of this.pending.values()) {
      if (entry.timer !== undefined) clearTimeout(entry.timer);
      entry.reject(err);
    }
    this.pending.clear();
  }
}

// --- Runtime Manager ---------------------------------------------------------

export type AgyAuthMode = "oauth" | "apiKey";

export type RunModelsFn = typeof runAgyModels;
export type RunQuotaFn = typeof runAgyQuota;
export type ProbeCredentialFn = (opts: {
  environment: Record<string, string>;
  geminiDir: string;
}) => Promise<LocalAgyCredential | null>;
export type FetchGatewayModelsFn = (opts: {
  apiBaseUrl: string;
  apiKey: string;
  proxyUrl?: string;
  timeoutMs?: number;
}) => Promise<string[]>;

const GATEWAY_MODEL_NAME_PATTERN = /^models\/([^\s\x00-\x1f?#]+)$/;

/**
 * Fetches available model IDs from a Gemini-compatible gateway's `/v1beta/models`
 * endpoint using `x-goog-api-key`. Never logs or includes the API key in errors.
 */
export async function fetchGeminiGatewayModels(opts: {
  apiBaseUrl: string;
  apiKey: string;
  proxyUrl?: string;
  timeoutMs?: number;
}): Promise<string[]> {
  const base = opts.apiBaseUrl.trim().replace(/\/+$/, "");
  const url = `${base}/v1beta/models`;
  const timeoutMs = opts.timeoutMs ?? 15_000;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  timer.unref?.();
  try {
    const init: RequestInit & { proxy?: string } = {
      method: "GET",
      headers: {
        "x-goog-api-key": opts.apiKey,
        Accept: "application/json",
      },
      signal: controller.signal,
    };
    if (opts.proxyUrl) {
      init.proxy = opts.proxyUrl;
    }
    const response = await fetch(url, init);
    if (response.status === 401 || response.status === 403) {
      throw new AgyUnavailable(
        "API Key is invalid or unauthorized by the gateway.",
      );
    }
    if (!response.ok) {
      throw new AgyUnavailable(
        `Failed to fetch models from gateway (HTTP ${response.status}).`,
      );
    }
    const body = (await response.json()) as unknown;
    const rows =
      body &&
      typeof body === "object" &&
      !Array.isArray(body) &&
      Array.isArray((body as Record<string, unknown>).models)
        ? ((body as Record<string, unknown>).models as unknown[])
        : null;
    if (!rows) {
      throw new AgyUnavailable("Gateway returned an invalid model catalog.");
    }
    const seen = new Set<string>();
    const ids: string[] = [];
    for (const row of rows) {
      if (!row || typeof row !== "object" || Array.isArray(row)) continue;
      const name = (row as Record<string, unknown>).name;
      if (typeof name !== "string") continue;
      const match = GATEWAY_MODEL_NAME_PATTERN.exec(name);
      if (!match?.[1]) continue;
      const id = match[1];
      if (seen.has(id)) continue;
      seen.add(id);
      ids.push(id);
    }
    return ids;
  } catch (error) {
    if (error instanceof AgyUnavailable) throw error;
    if (controller.signal.aborted) {
      throw new AgyUnavailable("Timed out connecting to the API gateway.");
    }
    throw new AgyUnavailable("Could not reach the API gateway.", {
      detail: error instanceof Error ? error.message : String(error),
      cause: error,
    });
  } finally {
    clearTimeout(timer);
  }
}

export interface AgyRuntimeOptions {
  /** Override `<dataDir>/antigravity` root (primarily for tests). */
  root?: string;
  isRemote?: boolean;
  hostName?: string;
  platform?: string;
  arch?: string;
  environment?: () =>
    | Promise<Record<string, string | undefined>>
    | Record<string, string | undefined>;
  release?: AgyRelease;
  feed?: string;
  downloadsPrefix?: string;
  remoteProbeTimeoutMs?: number;
  spareForMs?: number;
  waitMs?: number;
  signInTimeoutMs?: number;
  quotaMaxAgeMs?: number;
  /** Maximum live `agy acp` processes (`0` = unlimited). */
  maxLiveProcesses?: number;
  /** Whether to adopt legacy `~/.baocode-server/data/antigravity` on first access. */
  adoptLegacy?: boolean;
  /** Override system binary candidate paths (tests). */
  systemCandidates?: (environment: Record<string, string>) => string[];
  runModels?: RunModelsFn;
  runQuota?: RunQuotaFn;
  probeCredential?: ProbeCredentialFn;
  /** Override reading local terminal `agy` credentials (primarily for tests). */
  readLocalCliCredential?: (opts: {
    environment: Record<string, string>;
    geminiDir: string;
  }) => Promise<LocalCliCredentialSnapshot | null>;
  openUrl?: (url: string) => Promise<boolean | void>;
  promptInput?: (opts: PromptInputOptions) => Promise<string | null>;
  forwardLoopback?: (
    remotePort: number,
  ) => Promise<{ localPort: number; id: string }>;
  closeLoopback?: (id: string) => Promise<void>;
  downloadAsset?: (
    opts: DownloadAssetOptions,
  ) => Promise<{ path: string; size?: number }>;
  readLocalCredentials?: () => Promise<Record<string, unknown> | null>;
  now?: () => Date;
  binaryPath?: string;
  preferSystemCli?: boolean;
  autoWarm?: boolean;
  authMode?: AgyAuthMode;
  apiKey?: string;
  apiBaseUrl?: string;
  fetchGatewayModels?: FetchGatewayModelsFn;
  /**
   * Override on-demand isolated file-based token storage (`undefined` enables
   * isolation automatically once >=2 accounts exist, any isolated vault token
   * is stored, or the user explicitly signed out of BaoCode).
   */
  forceFileTokenStorage?: boolean;
  /** Override declared multi-account manifest options (primarily for tests). */
  accountsManifest?: PluginAccountsManifest;
  /** Optional custom balance strategy resolvers registered on the store balancer. */
  customBalanceResolvers?: Record<string, AccountBalanceCustomResolver>;
}

/**
 * Unified Antigravity CLI runtime manager porting both `LocalAgyRuntime` and
 * `ServerAgyRuntime` (release download + remote 4s probe fallback, spare
 * pre-warming, LRU live-process cap, credential sync, models/quota caches,
 * local & headless remote OAuth sign-in, and status panel reporting).
 */
export class AgyRuntimeManager {
  static readonly defaultFeed = DEFAULT_RELEASE_FEED;
  static readonly defaultDownloadsPrefix = DEFAULT_DOWNLOADS_PREFIX;
  static readonly defaultQuotaMaxAgeMs = 60_000;
  static readonly defaultAccountQuotaMaxAgeMs = 180_000;
  static readonly defaultSpareForMs = 10 * 60_000;
  static readonly defaultWaitMs = 60_000;
  static readonly defaultSignInTimeoutMs = 10 * 60_000;

  private static readonly adoptedTargets = new Set<string>();

  private readonly ctx: KernelHostContext;
  private readonly options: AgyRuntimeOptions;

  readonly root: string;
  readonly managed: ManagedAgy;
  readonly accountStore: AgyAccountStore;

  private readonly live = new Set<AgyProcessTransport>();
  private readonly liveVersions = new Map<AgyProcessTransport, string>();
  private readonly pendingLaunchVersions = new Map<symbol, string>();
  private versionOpsTail: Promise<void> = Promise.resolve();
  private pendingPrune = false;
  private spare: AgyProcessTransport | null = null;
  private spareTimer: ReturnType<typeof setTimeout> | null = null;
  private spareGeneration = 0;
  private warmInFlight: Promise<void> | null = null;
  private activeRemoteSignInProc: ReturnType<typeof Bun.spawn> | null = null;

  private cacheLoaded = false;
  private modelsCache: AgyModelsCache | null = null;
  private quotaCache: AgyQuota | null = null;
  private modelsInFlight: Promise<AgyModel[]> | null = null;
  private quotaInFlight: Promise<AgyQuota> | null = null;
  private syncInFlight: Promise<AgyCredentialSyncResult> | null = null;
  private syncInFlightExplicit = false;
  private installInFlight: Promise<AgyBuild> | null = null;

  private lastCredentialFingerprint: string | null = null;
  private lastCredentialAccount: string | null = null;
  private effectiveFingerprint: string | null = null;
  private lastTokenHash: string | null = null;
  private failoverQueue: Promise<void> = Promise.resolve();
  private readonly backgroundQuotaControllers = new Set<AbortController>();
  private readonly accountQuotaInFlight = new Map<string, Promise<void>>();
  private readonly accountQuotaAttemptedAt = new Map<string, number>();
  private staleQuotaRefreshInFlight = false;

  // Status tracking for `buildAgyStatusPanel`.
  private _version: string | null = null;
  private _latestVersion: string | null = null;
  private _checked = false;
  private _installing = false;
  private _installProgress: number | null = null;
  private _installMessage: LocalizedText | null = null;
  private _signedIn: boolean | null = null;
  private _signingIn = false;
  private _refreshingModels = false;
  private _refreshingQuota = false;
  private _checkingUpdate = false;
  private _syncingCredentials = false;
  private _error: string | null = null;
  private _cliError: string | null = null;
  private _quotaError: string | null = null;
  private _cliSource: AgyCliSource = "none";
  private _resolvedExecutablePath: string | null = null;

  constructor(ctx: KernelHostContext, options: AgyRuntimeOptions = {}) {
    this.ctx = ctx;
    this.options = options;
    this.root = this.resolveRoot();
    this.managed = new ManagedAgy(this.root, {
      platform: this.platform,
      systemCandidates: options.systemCandidates,
    });
    this.accountStore = new AgyAccountStore(this.root, {
      isWindows: this.isWindows,
      now: () => this.now(),
      manifest: options.accountsManifest,
      customBalanceResolvers: options.customBalanceResolvers,
    });
  }

  private resolveRoot(): string {
    if (this.options.root) return this.options.root;
    const win = isWindowsPlatform(this.platform);
    const skipAdopt =
      this.options.adoptLegacy === false ||
      this.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT === "1" ||
      process.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT === "1" ||
      this.ctx.env.FLUTTER_TEST !== undefined ||
      process.env.FLUTTER_TEST !== undefined;
    const userHome = appHome(this.ctx.env, win).trim();
    const resolvedDataDir = path.normalize(path.resolve(this.ctx.dataDir));

    if (this.isRemote) {
      if (userHome.length > 0) {
        const defaultServerDataDir = path.normalize(
          path.resolve(path.join(userHome, ".baocode-server", "data")),
        );
        if (resolvedDataDir === defaultServerDataDir) {
          const sharedRoot = resolveSharedAgyRoot({
            serverDataDir: this.ctx.dataDir,
            defaultServerDataDir,
            environment: this.ctx.env,
            platform: this.platform,
            adopt: false,
          });
          if (!skipAdopt && !AgyRuntimeManager.adoptedTargets.has(sharedRoot)) {
            AgyRuntimeManager.adoptedTargets.add(sharedRoot);
            adoptLegacyAgyRoot({
              legacyRoot: path.join(this.ctx.dataDir, "antigravity"),
              targetRoot: sharedRoot,
              isWindows: win,
            });
          }
          return sharedRoot;
        }
      }
      return path.join(this.ctx.dataDir, "antigravity");
    }

    const dir = path.join(this.ctx.dataDir, "antigravity");
    if (
      !skipAdopt &&
      userHome.length > 0 &&
      !AgyRuntimeManager.adoptedTargets.has(dir)
    ) {
      const defaultGuiDataDir = resolveGuiDataDir(
        this.ctx.env,
        this.platform,
      ).trim();
      if (
        defaultGuiDataDir.length > 0 &&
        resolvedDataDir === path.normalize(path.resolve(defaultGuiDataDir))
      ) {
        AgyRuntimeManager.adoptedTargets.add(dir);
        adoptLegacyAgyRoot({
          legacyRoot: path.join(userHome, ".baocode-server", "data", "antigravity"),
          targetRoot: dir,
          isWindows: win,
        });
      }
    }
    return dir;
  }

  get home(): string {
    return this.managed.home;
  }

  get binDir(): string {
    return this.managed.binDir;
  }

  get brainDir(): string {
    return this.managed.brainDir;
  }

  get platform(): string {
    return (
      this.options.platform ??
      this.ctx.hostInfo?.platform ??
      this.ctx.platform ??
      process.platform
    );
  }

  get arch(): string {
    return (
      this.options.arch ??
      this.ctx.hostInfo?.arch ??
      this.ctx.arch ??
      process.arch
    );
  }

  get target(): string {
    return targetOf(this.platform, this.arch);
  }

  get isRemote(): boolean {
    return this.options.isRemote ?? this.ctx.hostInfo?.isRemote ?? false;
  }

  get hostName(): string | undefined {
    return this.options.hostName ?? this.ctx.hostInfo?.hostName;
  }

  get isWindows(): boolean {
    return isWindowsPlatform(this.platform);
  }

  get isLinux(): boolean {
    return isLinuxPlatform(this.platform);
  }

  get maxLiveProcesses(): number {
    return this.options.maxLiveProcesses ?? 0;
  }

  get autoWarm(): boolean {
    if (this.options.autoWarm !== undefined) return this.options.autoWarm;
    const raw = this.ctx.config.autoWarm;
    return raw === undefined ? true : Boolean(raw);
  }

  get binaryPathOverride(): string | null {
    const raw = this.options.binaryPath ?? this.ctx.config.binaryPath;
    if (typeof raw !== "string") return null;
    const trimmed = raw.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  get preferSystemCli(): boolean {
    if (this.options.preferSystemCli !== undefined) {
      return this.options.preferSystemCli;
    }
    return Boolean(this.ctx.config.preferSystemCli);
  }

  private get shouldUseSystemCli(): boolean {
    return this.isRemote || this.preferSystemCli;
  }

  /**
   * Called when `binaryPath` or `preferSystemCli` changes in plugin config.
   * Drops any pre-warmed process, clears CLI errors, and re-probes version/source.
   */
  handleCliConfigChanged(): void {
    this.dropSpare();
    this._cliError = null;
    this._checked = false;
    this.emitStatus();
    void this.version()
      .then(() => {
        this.emitStatus();
      })
      .catch(() => {
        this.emitStatus();
      });
  }

  get authMode(): AgyAuthMode {
    const raw = this.options.authMode ?? this.ctx.config.authMode;
    return raw === "apiKey" ? "apiKey" : "oauth";
  }

  get isApiKeyMode(): boolean {
    return this.authMode === "apiKey";
  }

  get apiKey(): string | null {
    const raw = this.options.apiKey ?? this.ctx.secrets?.apiKey;
    if (typeof raw !== "string") return null;
    const trimmed = raw.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  get apiBaseUrl(): string | null {
    const raw = this.options.apiBaseUrl ?? this.ctx.config.apiBaseUrl;
    if (typeof raw !== "string") return null;
    const trimmed = raw.trim().replace(/\/+$/, "");
    return trimmed.length > 0 ? trimmed : null;
  }

  private apiKeyAccountLabel(): string | null {
    if (!this.apiKey) return null;
    const base = this.apiBaseUrl;
    if (base) {
      try {
        const host = new URL(base).host;
        if (host) return `API Key (${host})`;
      } catch {
        // Fall through to generic label for non-URL strings.
      }
    }
    return "Gemini API Key";
  }

  private apiKeyFingerprint(): string {
    const key = this.apiKey;
    if (!key) return "apikey:missing";
    const digest = createHash("sha256")
      .update(`${this.apiBaseUrl ?? ""}\0${key}`)
      .digest("hex")
      .slice(0, 16);
    return `apikey:${digest}`;
  }

  /**
   * Synchronizes `<geminiDir>/antigravity-cli/settings.json` so `agy acp` and
   * `agy models` select `gemini-api` mode when `authMode === "apiKey"` and
   * revert to Google OAuth (`ccpa`) when switched back to `"oauth"`.
   */
  private async syncProviderSettings(geminiDir: string): Promise<void> {
    const settingsDir = path.join(geminiDir, "antigravity-cli");
    const settingsPath = path.join(settingsDir, "settings.json");
    let existing: Record<string, unknown> | null = null;
    if (existsSync(settingsPath)) {
      try {
        const parsed = JSON.parse(await readFile(settingsPath, "utf8")) as unknown;
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
          return;
        }
        existing = parsed as Record<string, unknown>;
      } catch {
        return;
      }
    }

    if (this.isApiKeyMode) {
      if (existing?.modelProvider === "gemini") return;
      const next: Record<string, unknown> = {
        ...(existing ?? {}),
        modelProvider: "gemini",
      };
      await mkdir(settingsDir, { recursive: true });
      const tmp = `${settingsPath}.tmp.${process.pid}.${Date.now()}`;
      await writeFile(tmp, `${JSON.stringify(next, null, 2)}\n`, "utf8");
      if (!this.isWindows) {
        await chmod(tmp, 0o600).catch(() => {});
      }
      await rename(tmp, settingsPath);
      return;
    }

    if (!existing || existing.modelProvider !== "gemini") return;
    const next: Record<string, unknown> = { ...existing };
    delete next.modelProvider;
    const tmp = `${settingsPath}.tmp.${process.pid}.${Date.now()}`;
    await writeFile(tmp, `${JSON.stringify(next, null, 2)}\n`, "utf8");
    if (!this.isWindows) {
      await chmod(tmp, 0o600).catch(() => {});
    }
    await rename(tmp, settingsPath);
  }

  /**
   * Called when `authMode`, `apiKey`, or `apiBaseUrl` changes in plugin config.
   * Drops pre-warmed processes, updates provider settings, and refreshes state.
   */
  handleAuthConfigChanged(): void {
    this.dropSpare();
    void this.syncProviderSettings(this.home).catch(() => {});
    if (this.isApiKeyMode) {
      this.cacheLoaded = true;
      this.modelsCache = null;
      this.quotaCache = null;
      this._signedIn = Boolean(this.apiKey);
      this._error = null;
      this._quotaError = null;
      this.ctx.reportQuotaUpdated?.(null);
      this.emitStatus();
      if (this.apiKey) {
        void this.models({ refresh: true }).catch(() => {});
      }
      return;
    }

    this.cacheLoaded = false;
    this.lastCredentialFingerprint = null;
    this._signedIn = null;
    this._error = null;
    this._quotaError = null;
    this.ensureCacheLoaded();
    if (this.modelsCache && this.modelsCache.models.length > 0) {
      this.ctx.reportModelsUpdated?.(
        toModelListResult(this.modelsCache.models, this.signedInAccount),
      );
    }
    if (this.quotaCache && !isAgyQuotaEmpty(this.quotaCache)) {
      this.ctx.reportQuotaUpdated?.(
        buildAgyQuotaSnapshot(this.quotaCache, this.signedInAccount),
      );
    } else {
      this.ctx.reportQuotaUpdated?.(null);
    }
    this.emitStatus();
  }

  get acpArguments(): string[] {
    return this.acpArgumentsFor(this.home);
  }

  acpArgumentsFor(geminiDir: string): string[] {
    return ["acp", "--disable-telemetry", "--gemini-dir", geminiDir];
  }

  get liveCount(): number {
    return this.live.size;
  }

  get hasSpare(): boolean {
    return this.spare !== null && !this.spare.ended;
  }

  private get waitMs(): number {
    return this.options.waitMs ?? AgyRuntimeManager.defaultWaitMs;
  }

  private get spareForMs(): number {
    return this.options.spareForMs ?? AgyRuntimeManager.defaultSpareForMs;
  }

  private get signInTimeoutMs(): number {
    return (
      this.options.signInTimeoutMs ?? AgyRuntimeManager.defaultSignInTimeoutMs
    );
  }

  private get quotaMaxAgeMs(): number {
    return this.options.quotaMaxAgeMs ?? AgyRuntimeManager.defaultQuotaMaxAgeMs;
  }

  private get remoteProbeTimeoutMs(): number {
    return this.options.remoteProbeTimeoutMs ?? DEFAULT_REMOTE_PROBE_TIMEOUT_MS;
  }

  private now(): Date {
    return this.options.now ? this.options.now() : new Date();
  }

  private createRelease(probeTimeoutMs?: number): AgyRelease {
    if (this.options.release) return this.options.release;
    return new AgyRelease({
      feed: this.options.feed,
      downloadsPrefix: this.options.downloadsPrefix,
      probeTimeoutMs,
      proxyEnv: this.ctx.proxyEnv,
    });
  }

  /**
   * Whether `agy` runs with forced file-based OAuth storage isolated under
   * `<root>/home` rather than reading the OS native keyring.
   *
   * Isolation activates on demand:
   * - explicit `options.forceFileTokenStorage` always wins;
   * - remote hosts and API Key mode keep their existing storage semantics;
   * - local OAuth enables isolation once >=2 accounts exist, any isolated vault
   *   token has been stored (plugin sign-in / addAccount / local CLI import),
   *   or the user explicitly signed out of BaoCode without touching the
   *   terminal keyring.
   */
  get usesIsolatedFileStorage(): boolean {
    if (this.options.forceFileTokenStorage !== undefined) {
      return this.options.forceFileTokenStorage;
    }
    if (this.isRemote || this.isApiKeyMode) {
      return false;
    }
    this.ensureCacheLoaded();
    if (this.accountStore.accounts.length >= 2) {
      return true;
    }
    if (this.accountStore.hasAnyStoredTokens(this.home)) {
      return true;
    }
    return hasSignedOutMarker(this.root);
  }

  private async rawBaseEnvironment(): Promise<Record<string, string>> {
    const base = this.options.environment
      ? await this.options.environment()
      : this.ctx.env;
    return toRecordEnv(base);
  }

  async runEnvironment(opts?: {
    forceFileTokenStorage?: boolean;
  }): Promise<Record<string, string>> {
    const base = await this.rawBaseEnvironment();
    const env = buildProcessEnvironment(base, this.ctx.proxyEnv, {
      isLinux: this.isLinux,
      forceFileTokenStorage:
        opts?.forceFileTokenStorage ?? this.usesIsolatedFileStorage,
    });
    if (this.isApiKeyMode) {
      delete env.GEMINI_API_KEY;
      delete env.GOOGLE_GEMINI_BASE_URL;
      const key = this.apiKey;
      if (key) {
        env.GEMINI_API_KEY = key;
        const baseUrl = this.apiBaseUrl;
        if (baseUrl) {
          env.GOOGLE_GEMINI_BASE_URL = baseUrl;
        }
      }
    }
    return env;
  }

  private resolveConfiguredBinary(env: Record<string, string>): string | null {
    const configured = this.binaryPathOverride;
    if (!configured) return null;
    const home = appHome(env, this.isWindows);
    const expanded = expandLeadingTilde(configured, home);
    if (expanded.includes("/") || expanded.includes("\\")) {
      return isRunnableFile(expanded, this.isWindows)
        ? path.resolve(expanded)
        : null;
    }
    const sep = this.isWindows ? ";" : ":";
    const pathEnv = env.PATH ?? env.Path ?? env.path ?? "";
    for (const dir of pathEnv.split(sep)) {
      const trimmed = dir.trim();
      if (!trimmed) continue;
      const candidate = path.join(trimmed, expanded);
      if (isRunnableFile(candidate, this.isWindows)) {
        return path.resolve(candidate);
      }
      if (this.isWindows && !path.extname(candidate)) {
        const withExe = `${candidate}.exe`;
        if (isRunnableFile(withExe, true)) return path.resolve(withExe);
      }
    }
    return null;
  }

  async resolveExecutable(env?: Record<string, string>): Promise<string> {
    const resolvedEnv = env ?? (await this.runEnvironment());
    if (this.binaryPathOverride) {
      const hit = this.resolveConfiguredBinary(resolvedEnv);
      if (!hit) {
        throw new AgyUnavailable(
          `Configured Antigravity binary was not found: ${this.binaryPathOverride}`,
          { notInstalled: true },
        );
      }
      return hit;
    }
    return this.shouldUseSystemCli
      ? this.managed.resolveExecutable(resolvedEnv)
      : this.managed.executable();
  }

  async version(): Promise<string | null> {
    const env = await this.runEnvironment();
    let result: string | null;
    let source: AgyCliSource = "none";
    let executablePath: string | null = null;

    if (this.binaryPathOverride) {
      source = "custom";
      const hit = this.resolveConfiguredBinary(env);
      if (!hit) {
        result = null;
      } else {
        executablePath = hit;
        result = (await runVersionCommand(hit, env)) ?? "custom";
      }
    } else if (this.shouldUseSystemCli) {
      const system = this.managed.locateSystem(env);
      if (system !== null) {
        source = "system";
        executablePath = system;
        result = (await runVersionCommand(system, env)) ?? "system";
      } else {
        const managedVersion = await this.managed.version();
        if (managedVersion !== null) {
          source = "managed";
          executablePath = this.managed.executableOf(managedVersion);
        }
        result = managedVersion;
      }
    } else {
      const managedVersion = await this.managed.version();
      if (managedVersion !== null) {
        source = "managed";
        executablePath = this.managed.executableOf(managedVersion);
      }
      result = managedVersion;
    }

    this._version = result;
    this._cliSource = source;
    this._resolvedExecutablePath = executablePath;
    this._checked = true;
    return result;
  }

  private get downloadAssetFn():
    | ((opts: DownloadAssetOptions) => Promise<{ path: string; size?: number }>)
    | undefined {
    if (this.options.downloadAsset) return this.options.downloadAsset;
    if (typeof this.ctx.downloadAsset === "function") {
      return (opts) => this.ctx.downloadAsset(opts);
    }
    return undefined;
  }

  private async fetchLatestBuild(
    release: AgyRelease,
    opts?: { signal?: AbortSignal; probeTimeoutMs?: number },
  ): Promise<AgyBuild> {
    try {
      return await release.latest(this.target, opts);
    } catch (error) {
      if (
        !this.isRemote ||
        opts?.signal?.aborted ||
        (error instanceof AgyUnavailable &&
          (error.cancelled || error.invalidFeed)) ||
        !this.downloadAssetFn
      ) {
        throw error;
      }
      // Remote host couldn't reach Google's manifest directly; ask desktop host.
      // Use a relative `destPath` so `ServerPlugins` confines the write under
      // `<dataDir>/kernels/assets/` even when `root` is the shared GUI dir.
      const manifestName = `manifest-${this.target}-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}.json`;
      const manifestRel = `antigravity/${manifestName}`;
      const manifestTmp = path.join(
        this.ctx.dataDir,
        "kernels",
        "assets",
        "antigravity",
        manifestName,
      );
      let downloadedPath: string | null = null;
      try {
        const dl = await this.downloadAssetFn({
          url: release.manifestUrl(this.target),
          destPath: manifestRel,
          allowedPrefixes: [release.manifestAllowedPrefix()],
        });
        downloadedPath = dl.path || manifestTmp;
        const text = await readFile(downloadedPath, "utf8");
        return parseReleaseManifest(text, this.target, release.allowedPrefixes);
      } finally {
        if (downloadedPath) {
          await unlink(downloadedPath).catch(() => {});
        }
        if (downloadedPath !== manifestTmp) {
          await unlink(manifestTmp).catch(() => {});
        }
      }
    }
  }

  async latestVersion(
    signal?: AbortSignal,
    opts?: { silent?: boolean },
  ): Promise<string> {
    this._checkingUpdate = true;
    if (!opts?.silent) {
      this._cliError = null;
    }
    this.emitStatus();
    try {
      const release = this.createRelease(
        this.isRemote ? this.remoteProbeTimeoutMs : undefined,
      );
      const build = await this.fetchLatestBuild(release, {
        signal,
        probeTimeoutMs: this.isRemote ? this.remoteProbeTimeoutMs : undefined,
      });
      this._latestVersion = build.version;
      this._cliError = null;
      return build.version;
    } catch (error) {
      if (
        !opts?.silent &&
        !(error instanceof AgyUnavailable && error.cancelled) &&
        !signal?.aborted
      ) {
        this._cliError =
          error instanceof AgyUnavailable
            ? error.toString()
            : error instanceof Error
              ? error.message
              : String(error);
      }
      throw error;
    } finally {
      this._checkingUpdate = false;
      this.emitStatus();
    }
  }

  /**
   * Downloads and installs the latest build for this host's target.
   * On remote hosts, probes a direct download with `remoteProbeTimeoutMs`
   * (default 4s) and falls back to `ctx.downloadAsset` on timeout/network error.
   */
  install(
    onProgress?: (progress: number) => void,
    signal?: AbortSignal,
  ): Promise<AgyBuild> {
    if (this.installInFlight) return this.installInFlight;
    const task = this.doInstall(onProgress, signal).finally(() => {
      this.installInFlight = null;
      if (this.pendingPrune) {
        this.pendingPrune = false;
        void this.pruneOldManagedVersions({ includeParts: false });
      }
    });
    this.installInFlight = task;
    return task;
  }

  private async doInstall(
    onProgress?: (progress: number) => void,
    signal?: AbortSignal,
  ): Promise<AgyBuild> {
    const actionId =
      this._version ?? this.managed.versionSync() ? "update" : "install";
    this._installing = true;
    this._installProgress = 0;
    this._installMessage = this.isRemote
      ? {
          en: "Checking direct connection…",
          zh: "正在探测直连下载…",
          vi: "Đang kiểm tra kết nối trực tiếp…",
        }
      : {
          en: "Downloading Antigravity CLI…",
          zh: "正在下载 Antigravity CLI…",
          vi: "Đang tải Antigravity CLI…",
        };
    this._cliError = null;
    this.ctx.reportActionProgress?.(actionId, 0, this._installMessage);
    this.emitStatus();

    const report = (value: number | null, message?: LocalizedText) => {
      this._installProgress = value;
      if (message) this._installMessage = message;
      this.ctx.reportActionProgress?.(actionId, value, this._installMessage ?? undefined);
      if (value !== null) onProgress?.(Math.max(0, Math.min(1, value)));
      this.emitStatus();
    };

    let uploadedAssetPath: string | null = null;
    let uploadedAssetTmp: string | null = null;
    try {
      const probeMs = this.isRemote ? this.remoteProbeTimeoutMs : undefined;
      const release = this.createRelease(probeMs);
      const build = await this.fetchLatestBuild(release, {
        signal,
        probeTimeoutMs: probeMs,
      });
      const targetExe = this.managed.executableOf(build.version);
      let partPath = this.managed.partOf(build);
      await this.managed.pruneStaleParts(partPath);

      if (!existsSync(targetExe)) {
        if (this.isRemote) {
          let lastPct = -1;
          try {
            await release.download(build, partPath, {
              signal,
              probeTimeoutMs: probeMs,
              failFastBeforeFirstByte: Boolean(this.downloadAssetFn),
              onProgress: (received, total) => {
                if (total > 0) {
                  const frac = Math.max(0, Math.min(1, received / total));
                  const pct = Math.round(frac * 100);
                  if (pct !== lastPct) {
                    lastPct = pct;
                    report(frac, {
                      en: `Downloading directly… ${pct}%`,
                      zh: `正在直连下载… ${pct}%`,
                      vi: `Đang tải trực tiếp… ${pct}%`,
                    });
                  }
                }
              },
            });
          } catch (error) {
            const isNonRetryable =
              signal?.aborted ||
              (error instanceof AgyUnavailable &&
                (error.cancelled || error.checksumMismatch || error.invalidFeed));
            if (
              isNonRetryable ||
              !this.downloadAssetFn ||
              !isAllowedDownloadUrl(build.url, release.allowedPrefixes)
            ) {
              throw error;
            }
            report(null, {
              en: "Downloading via desktop and transferring…",
              zh: "无法直连，正在通过本机下载并传输…",
              vi: "Không thể tải trực tiếp, đang tải qua máy chính và chuyển lên…",
            });
            const ext = isTarGzPath(build.url)
              ? ".tar.gz"
              : isZipPath(build.url)
                ? ".zip"
                : "";
            const assetName = `part-${build.version}-${build.target}-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}${ext}`;
            const assetRel = `antigravity/${assetName}`;
            uploadedAssetTmp = path.join(
              this.ctx.dataDir,
              "kernels",
              "assets",
              "antigravity",
              assetName,
            );
            const uploaded = await this.downloadAssetFn({
              url: build.url,
              destPath: assetRel,
              sha512: build.sha512,
              allowedPrefixes: [...release.allowedPrefixes],
            });
            uploadedAssetPath = uploaded.path || uploadedAssetTmp;
            partPath = uploadedAssetPath;
            const valid = await verifySha512(partPath, build.sha512);
            if (!valid) {
              throw new AgyUnavailable(
                "Antigravity’s download did not match its checksum",
                { checksumMismatch: true },
              );
            }
          }
        } else {
          let lastPct = -1;
          await release.download(build, partPath, {
            signal,
            onProgress: (received, total) => {
              if (total > 0) {
                const frac = Math.max(0, Math.min(1, received / total));
                const pct = Math.round(frac * 100);
                if (pct !== lastPct) {
                  lastPct = pct;
                  report(frac, {
                    en: `Installing… ${pct}%`,
                    zh: `正在安装… ${pct}%`,
                    vi: `Đang cài đặt… ${pct}%`,
                  });
                }
              }
            },
          });
        }
      }

      await this.runVersionOp(() =>
        this.managed.installArchive(build, partPath, {
          prunePrevious: false,
        }),
      );
      await this.dropSpareAndWait();
      this.pendingPrune = false;
      await this.pruneOldManagedVersions({ force: true });
      this._latestVersion = build.version;
      this._cliError = null;
      await this.version();
      report(1);
      return build;
    } catch (error) {
      if (!(error instanceof AgyUnavailable && error.cancelled)) {
        this._cliError =
          error instanceof AgyUnavailable
            ? error.toString()
            : error instanceof Error
              ? error.message
              : String(error);
      }
      throw error;
    } finally {
      if (uploadedAssetPath) {
        await unlink(uploadedAssetPath).catch(() => {});
      }
      if (uploadedAssetTmp && uploadedAssetTmp !== uploadedAssetPath) {
        await unlink(uploadedAssetTmp).catch(() => {});
      }
      this._installing = false;
      this._installProgress = null;
      this._installMessage = null;
      this.emitStatus();
    }
  }

  // --- Process lifecycle & warm spare ----------------------------------------

  async start(
    cwd: string,
    opts?: { sessionId?: string },
  ): Promise<AgyProcessTransport> {
    if (!existsSync(cwd) || !statSync(cwd).isDirectory()) {
      throw new AgyUnavailable(`The folder ${cwd} is gone`);
    }
    if (this.isApiKeyMode && !this.apiKey) {
      throw new AgyUnavailable(
        "Configure your Gemini API Key in Plugins → Antigravity.",
      );
    }
    let env = await this.runEnvironment();
    const syncRes = await this.syncCredentials(env);
    if (syncRes.changed) {
      env = await this.runEnvironment();
    }
    this.evictIfNeeded();
    const sessionId = opts?.sessionId?.trim();
    if (!sessionId) {
      const spare = this.takeSpare();
      if (spare) {
        spare.idle = false;
        spare.touch();
        if (this.autoWarm) this.warm();
        return spare;
      }
    }
    const launchEnv = sessionId
      ? { ...env, BAOCODE_SESSION_ID: sessionId }
      : env;
    const transport = await this.launch(cwd, { env: launchEnv, sync: false });
    if (!sessionId && this.autoWarm) this.warm();
    return transport;
  }

  private managedVersionFromExecutable(executable: string): string | null {
    const resolvedBin = path.resolve(this.managed.binDir);
    const versionDir = path.dirname(path.resolve(executable));
    const parent = path.dirname(versionDir);
    const sameParent = this.isWindows
      ? parent.toLowerCase() === resolvedBin.toLowerCase()
      : parent === resolvedBin;
    if (!sameParent) return null;
    const version = path.basename(versionDir);
    return AGY_VERSION_PATTERN.test(version) ? version : null;
  }

  private runVersionOp<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.versionOpsTail.then(fn, fn);
    this.versionOpsTail = next.then(
      () => undefined,
      () => undefined,
    );
    return next;
  }

  private async dropSpareAndWait(): Promise<void> {
    this.spareGeneration++;
    const spare = this.takeSpare();
    if (!spare) return;
    await spare.close();
    await Promise.race([spare.exited, Bun.sleep(200)]);
  }

  private activeManagedVersions(): Set<string> {
    const versions = new Set<string>(this.pendingLaunchVersions.values());
    for (const version of this.liveVersions.values()) {
      versions.add(version);
    }
    return versions;
  }

  private pruneOldManagedVersions(opts?: {
    keepPartPath?: string;
    includeParts?: boolean;
    force?: boolean;
  }): Promise<string[]> {
    return this.runVersionOp(async () => {
      if (!opts?.force && this.installInFlight) {
        this.pendingPrune = true;
        return [];
      }
      return this.managed.pruneOldVersions({
        keepVersions: this.activeManagedVersions(),
        keepPartPath: opts?.keepPartPath,
        includeParts: opts?.includeParts,
      });
    });
  }

  private evictIfNeeded(): void {
    const limit = this.maxLiveProcesses;
    if (limit <= 0) return;
    // Exclude the spare from active process count when counting live conversations.
    const active = [...this.live].filter(
      (t) => t !== this.spare && !t.ended,
    );
    if (active.length < limit) return;
    const evictable = active
      .filter((t) => t.idle)
      .sort((a, b) => a.lastUsed - b.lastUsed);
    let liveCount = active.length;
    for (const victim of evictable) {
      if (liveCount < limit) break;
      this.live.delete(victim);
      void victim.close();
      liveCount--;
    }
  }

  private async launch(
    cwd: string,
    opts?: {
      env?: Record<string, string>;
      processEnvironment?: Record<string, string>;
      extraArguments?: string[];
      sync?: boolean;
      geminiDir?: string;
    },
  ): Promise<AgyProcessTransport> {
    const resolvedEnv = opts?.env ?? (await this.runEnvironment());
    if (opts?.sync) await this.syncCredentials(resolvedEnv);
    if (this.isApiKeyMode && !this.apiKey) {
      throw new AgyUnavailable(
        "Configure your Gemini API Key in Plugins → Antigravity.",
      );
    }
    const executable = await this.resolveExecutable(resolvedEnv);
    const launchedVersion = this.managedVersionFromExecutable(executable);
    const launchToken = launchedVersion ? Symbol("launch") : null;
    if (launchedVersion && launchToken) {
      this.pendingLaunchVersions.set(launchToken, launchedVersion);
    }
    try {
      const geminiDir = opts?.geminiDir ?? this.home;
      await mkdir(geminiDir, { recursive: true });
      await this.syncProviderSettings(geminiDir);
      const processEnv = opts?.processEnvironment ?? resolvedEnv;
      const diagnosticSecrets = [
        processEnv.BAOCODE_SCHEDULE_TOKEN,
        this.ctx.env?.BAOCODE_SCHEDULE_TOKEN,
        this.apiKey,
      ];
      if (!this.isApiKeyMode && usesFileTokenStorage(processEnv, this.isWindows)) {
        ensurePrimaryFileToken(geminiDir, this.isWindows);
      }
      let proc: ReturnType<typeof Bun.spawn>;
      try {
        proc = spawnProcessTree(
          [
            executable,
            ...this.acpArgumentsFor(geminiDir),
            ...(opts?.extraArguments ?? []),
          ],
          {
            cwd,
            env: processEnv,
            stdin: "pipe",
            stdout: "pipe",
            stderr: "pipe",
            windowsHide: true,
          },
        );
      } catch (error) {
        throw new AgyUnavailable("Antigravity could not start", {
          detail: redactAgyDiagnostics(
            `${executable}\n${error instanceof Error ? error.message : String(error)}`,
            diagnosticSecrets,
          ),
          cause: error,
        });
      }
      const transport = new AgyProcessTransport(proc, {
        redact: (line) => redactAgyDiagnostics(line, diagnosticSecrets),
        onExit: () => {
          this.live.delete(transport);
          const exitedVersion = this.liveVersions.get(transport) ?? null;
          this.liveVersions.delete(transport);
          if (this.spare === transport) {
            this.spare = null;
            if (this.spareTimer) {
              clearTimeout(this.spareTimer);
              this.spareTimer = null;
            }
          }
          if (exitedVersion && exitedVersion !== this.managed.versionSync()) {
            if (this.installInFlight) {
              this.pendingPrune = true;
            } else {
              void this.pruneOldManagedVersions({ includeParts: false });
            }
          }
        },
      });
      this.live.add(transport);
      if (launchedVersion) this.liveVersions.set(transport, launchedVersion);
      return transport;
    } finally {
      if (launchToken) this.pendingLaunchVersions.delete(launchToken);
    }
  }

  private takeSpare(): AgyProcessTransport | null {
    if (this.spareTimer) {
      clearTimeout(this.spareTimer);
      this.spareTimer = null;
    }
    const spare = this.spare;
    this.spare = null;
    return spare && !spare.ended ? spare : null;
  }

  private keepSpare(transport: AgyProcessTransport): void {
    if (this.spare && !this.spare.ended) {
      void transport.close();
      return;
    }
    transport.idle = true;
    this.spare = transport;
    if (this.spareTimer) clearTimeout(this.spareTimer);
    this.spareTimer = setTimeout(() => this.dropSpare(), this.spareForMs);
    this.spareTimer.unref?.();
  }

  /** Drops any pre-warmed spare `agy acp` process. */
  dropSpare(): void {
    this.spareGeneration++;
    const spare = this.takeSpare();
    if (spare) void spare.close();
  }

  /** Boots a spare `agy acp` process in the background for the next `start`. */
  warm(): void {
    void this.warmAndWait();
  }

  /** Awaits the background warm-up (useful in tests). */
  warmAndWait(): Promise<void> {
    if (this.warmInFlight) return this.warmInFlight;
    if (this.spare && !this.spare.ended) return Promise.resolve();
    const generation = this.spareGeneration;
    this.warmInFlight = (async () => {
      try {
        if (this.isApiKeyMode && !this.apiKey) return;
        if ((await this.version()) === null) return;
        if (generation !== this.spareGeneration) return;
        await mkdir(this.home, { recursive: true });
        const transport = await this.launch(this.home, { sync: false });
        const connection = this.queryConnection(transport);
        try {
          await connection.request("initialize", AGY_HELLO, {
            timeoutMs: this.waitMs,
          });
          await connection.request("session/list", {}, {
            timeoutMs: this.waitMs,
          });
        } catch {
          await connection.close();
          return;
        }
        connection.detach();
        if (generation !== this.spareGeneration || transport.ended) {
          await transport.close();
          return;
        }
        this.keepSpare(transport);
      } catch {
        // Next start launches its own process.
      } finally {
        this.warmInFlight = null;
      }
    })();
    return this.warmInFlight;
  }

  private queryConnection(transport: AgyProcessTransport): AgyAcpConnection {
    return new AgyAcpConnection(transport, {
      onRequest: (method) => {
        throw new AcpError(ACP_METHOD_NOT_FOUND, `Method not found: ${method}`);
      },
      onNotification: () => {},
    });
  }

  private async withSession<T>(
    use: (connection: AgyAcpConnection) => Promise<T>,
    opts?: {
      sync?: boolean;
      env?: Record<string, string>;
      processEnvironment?: Record<string, string>;
      extraArguments?: string[];
      geminiDir?: string;
    },
  ): Promise<T> {
    const geminiDir = opts?.geminiDir ?? this.home;
    if (geminiDir === this.home) this.dropSpare();
    await mkdir(geminiDir, { recursive: true });
    const transport = await this.launch(geminiDir, {
      env: opts?.env,
      processEnvironment: opts?.processEnvironment,
      extraArguments: opts?.extraArguments,
      sync: opts?.sync ?? false,
      geminiDir,
    });
    const connection = this.queryConnection(transport);
    try {
      await connection.request("initialize", AGY_HELLO, {
        timeoutMs: this.waitMs,
      });
      return await use(connection);
    } finally {
      await connection.close();
    }
  }

  // --- Caches, credentials, models & quota -----------------------------------

  private ensureCacheLoaded(): void {
    if (this.cacheLoaded) return;
    this.cacheLoaded = true;
    if (this.isApiKeyMode) {
      this._signedIn = Boolean(this.apiKey);
      return;
    }
    this.accountStore.adoptExistingHomeIfNeeded(this.home);
    const active = this.accountStore.activeAccount();
    this.modelsCache =
      (active ? this.accountStore.readSlotModels(active.id) : null) ??
      new AgyAccountCache(this.root).readSync();
    this.quotaCache =
      (active ? this.accountStore.readSlotQuota(active.id) : null) ??
      new AgyQuotaCache(this.root).readSync();
    if (active?.email) {
      this.lastCredentialAccount ??= active.email;
    }
    if (this.modelsCache && this.modelsCache.models.length > 0 && this._signedIn === null) {
      this._signedIn = true;
    }
  }

  get cachedModels(): AgyModel[] | null {
    this.ensureCacheLoaded();
    const models = this.modelsCache?.models;
    return models && models.length > 0 ? models : null;
  }

  get signedInAccount(): string | null {
    this.ensureCacheLoaded();
    if (this.isApiKeyMode) return this.apiKeyAccountLabel();
    return this.modelsCache?.account ?? this.lastCredentialAccount;
  }

  get cachedQuota(): AgyQuota | null {
    this.ensureCacheLoaded();
    if (this.isApiKeyMode) return null;
    const quota = this.quotaCache;
    return quota && !isAgyQuotaEmpty(quota) ? quota : null;
  }

  private get readLocalCredentialsFn():
    | (() => Promise<Record<string, unknown> | null>)
    | undefined {
    if (this.options.readLocalCredentials) return this.options.readLocalCredentials;
    if (typeof this.ctx.readLocalCredentials === "function") {
      return () => this.ctx.readLocalCredentials();
    }
    return undefined;
  }

  syncCredentials(
    resolvedEnv?: Record<string, string>,
    opts?: { explicit?: boolean },
  ): Promise<AgyCredentialSyncResult> {
    const explicit = opts?.explicit === true;
    if (this.syncInFlight) {
      if (!explicit || this.syncInFlightExplicit) return this.syncInFlight;
      return this.syncInFlight.then(() =>
        this.syncCredentials(resolvedEnv, opts),
      );
    }
    this.syncInFlightExplicit = explicit;
    this.syncInFlight = this.doSyncCredentials(resolvedEnv, explicit).finally(
      () => {
        this.syncInFlight = null;
        this.syncInFlightExplicit = false;
      },
    );
    return this.syncInFlight;
  }

  private async doSyncCredentials(
    resolvedEnv?: Record<string, string>,
    explicit = false,
  ): Promise<AgyCredentialSyncResult> {
    this.ensureCacheLoaded();
    this._syncingCredentials = true;
    const env = resolvedEnv ?? (await this.runEnvironment());
    try {
      if (this.isApiKeyMode) {
        return this.syncApiKeyCredentials();
      }
      if (this.effectiveFingerprint?.startsWith("apikey:")) {
        this.lastCredentialFingerprint = null;
      }
      if (this.isRemote) {
        return await this.syncRemoteCredentials(env);
      }
      return await this.syncLocalCredentials(env, explicit);
    } finally {
      this._syncingCredentials = false;
    }
  }

  private syncApiKeyCredentials(): AgyCredentialSyncResult {
    const fingerprint = this.apiKeyFingerprint();
    const account = this.apiKeyAccountLabel();
    const prev = this.effectiveFingerprint;
    this._signedIn = Boolean(this.apiKey);
    if (prev === null) {
      this.effectiveFingerprint = fingerprint;
      return { changed: false, switched: false, account, fingerprint };
    }
    if (prev === fingerprint) {
      return { changed: false, switched: false, account, fingerprint };
    }
    this.dropSpare();
    this.cacheLoaded = true;
    this.modelsCache = null;
    this.quotaCache = null;
    this.effectiveFingerprint = fingerprint;
    this.ctx.reportQuotaUpdated?.(null);
    this.emitStatus();
    return { changed: true, switched: true, account, fingerprint };
  }

  private async syncRemoteCredentials(
    env: Record<string, string>,
  ): Promise<AgyCredentialSyncResult> {
    let result = syncUserFileTokens({
      environment: env,
      geminiDir: this.home,
      root: this.root,
      isWindows: this.isWindows,
    });

    if (!result.changed && this.readLocalCredentialsFn) {
      const existing = readTargetTokenMeta(this.home);
      if (!existing) {
        try {
          const payload = await this.readLocalCredentialsFn();
          const applied = applyRemoteLocalCredentials({
            payload,
            geminiDir: this.home,
            root: this.root,
            isWindows: this.isWindows,
          });
          if (applied.changed) result = applied;
        } catch {
          // Best-effort remote credential forwarding.
        }
      }
    }

    const current = readTargetTokenMeta(this.home);
    if (
      !result.changed &&
      this.lastTokenHash !== null &&
      current !== null &&
      current.fingerprint !== this.lastTokenHash
    ) {
      result = {
        changed: true,
        switched: true,
        account: current.email,
        fingerprint: current.fingerprint,
      };
    } else if (current !== null && !result.fingerprint) {
      result = {
        changed: result.changed,
        switched: result.switched,
        account: result.account ?? current.email,
        fingerprint: current.fingerprint,
      };
    }
    if (current !== null) {
      this.lastTokenHash = current.fingerprint;
      if (current.email) this.lastCredentialAccount = current.email;
    }
    if (result.changed) {
      this.dropSpare();
      this.cacheLoaded = true;
      this.modelsCache = null;
      this.quotaCache = null;
      this._signedIn = null;
      await new AgyAccountCache(this.root).clear();
      await new AgyQuotaCache(this.root).clear();
      this.ctx.reportQuotaUpdated?.(null);
      this.emitStatus();
    }
    return result;
  }

  /**
   * Imports or refreshes local terminal `agy` credentials (Windows Credential
   * Manager or `<HOME>/.gemini`) into `accountStore` and `<root>/home` without
   * mutating terminal data or clobbering unrelated vault slots.
   *
   * - `explicit: false` (background auto-recovery): only acts when the vault is
   *   empty, the active slot is missing tokens / `signedOut`, or the single
   *   vault slot matches the local account email and refreshed its token.
   * - `explicit: true` (user clicked Sync): preserves existing accounts, adds a
   *   new slot when the local email differs, or refreshes/recovers the matching
   *   slot, then activates and applies it to `this.home`.
   */
  private async importLocalCliCredential(
    rawEnv: Record<string, string>,
    opts: { explicit: boolean },
  ): Promise<AgyCredentialSyncResult | null> {
    if (this.isRemote || this.isApiKeyMode) return null;
    // When tests inject a mock `probeCredential` without `readLocalCliCredential`,
    // never read real host credentials from the developer's OS keyring.
    if (!this.options.readLocalCliCredential && this.options.probeCredential) {
      return null;
    }

    let local: LocalCliCredentialSnapshot | null;
    try {
      local = this.options.readLocalCliCredential
        ? await this.options.readLocalCliCredential({
            environment: rawEnv,
            geminiDir: this.home,
          })
        : await readLocalCliAgyCredential({
            environment: rawEnv,
            geminiDir: this.home,
            platform: this.platform,
          });
    } catch {
      return null;
    }
    if (!local) return null;

    if (
      !opts.explicit &&
      isLocalCredentialBlockedBySignedOut({
        root: this.root,
        email: local.email,
        modifiedMs: local.modifiedMs,
      })
    ) {
      return null;
    }

    const accounts = this.accountStore.accounts;
    const active = this.accountStore.activeAccount();
    const activeHasTokens = active
      ? this.accountStore.hasSlotTokens(active.id)
      : false;
    const homeIdentity = readGeminiDirTokenIdentity(this.home);

    const localEmailNorm = local.email?.trim().toLowerCase() ?? null;
    const activeEmailNorm = active?.email?.trim().toLowerCase() ?? null;
    const sameEmailAsActive =
      active !== undefined &&
      localEmailNorm !== null &&
      activeEmailNorm !== null &&
      localEmailNorm === activeEmailNorm;
    const sameFingerprintAsActive =
      active !== undefined &&
      active.fingerprint !== null &&
      active.fingerprint === local.fingerprint;
    const matchesActive = sameEmailAsActive || sameFingerprintAsActive;

    const activeHealthyWithSameCred =
      active !== undefined &&
      active.status !== "signedOut" &&
      activeHasTokens &&
      homeIdentity !== null &&
      homeIdentity.fingerprint === local.fingerprint;

    if (activeHealthyWithSameCred) {
      return {
        changed: false,
        switched: false,
        account: local.email ?? active.email,
        fingerprint: local.fingerprint,
      };
    }

    const activeMissingOrSignedOut =
      active !== undefined &&
      (!activeHasTokens ||
        active.status === "signedOut" ||
        homeIdentity === null);

    if (!opts.explicit) {
      const allowAuto =
        accounts.length === 0 ||
        (activeMissingOrSignedOut &&
          (matchesActive ||
            activeEmailNorm === null ||
            (accounts.length === 1 &&
              !activeHasTokens &&
              homeIdentity === null))) ||
        (accounts.length === 1 && matchesActive);
      if (!allowAuto) return null;
    }

    // Preserve any refreshed token in `this.home` for the previously active
    // account before upserting/activating the imported account.
    if (active && homeIdentity !== null) {
      this.accountStore.syncActiveToVault(this.home);
    }

    const prevActiveId = active?.id ?? null;
    const prevActiveWasMissingOrSignedOut = activeMissingOrSignedOut;

    let slot: StoredAgyAccount | null = null;
    if (local.source === "user-gemini-dir" && local.sourceDir) {
      slot = this.accountStore.upsertFromGeminiDir(local.sourceDir, {
        email: local.email,
        makeActive: true,
      });
    } else if (
      local.source === "windows-keyring" &&
      local.tokenBytes &&
      local.tokenBytes.byteLength > 0
    ) {
      slot = this.accountStore.upsertFromTokenBytes(local.tokenBytes, {
        companionBytes: local.companionBytes,
        email: local.email,
        makeActive: true,
      });
    }
    if (!slot) return null;

    this.accountStore.applySlotToHome(slot.id, this.home);
    clearSignedOut(this.root);

    const switched = prevActiveId !== null && prevActiveId !== slot.id;
    const account = slot.email ?? local.email;
    const cacheEmailMismatch =
      account !== null &&
      this.modelsCache?.account !== undefined &&
      this.modelsCache.account !== null &&
      this.modelsCache.account.trim().toLowerCase() !==
        account.trim().toLowerCase();

    this.dropSpare();
    this.cacheLoaded = true;
    this.lastCredentialFingerprint = local.fingerprint;
    this.lastCredentialAccount = account ?? this.lastCredentialAccount;
    this.effectiveFingerprint = local.fingerprint;
    this.lastTokenHash = local.fingerprint;
    this._error = null;
    this._quotaError = null;

    if (
      switched ||
      prevActiveWasMissingOrSignedOut ||
      !this.modelsCache ||
      cacheEmailMismatch
    ) {
      this.modelsCache = null;
      this.quotaCache = null;
      this._signedIn = null;
      await new AgyAccountCache(this.root).clear();
      await new AgyQuotaCache(this.root).clear();
      this.ctx.reportQuotaUpdated?.(null);
    }

    this.emitAccounts();
    this.emitStatus();
    return {
      changed: true,
      switched,
      account,
      fingerprint: local.fingerprint,
    };
  }

  private async syncLocalCredentials(
    env: Record<string, string>,
    explicit = false,
  ): Promise<AgyCredentialSyncResult> {
    const rawEnv = await this.rawBaseEnvironment();
    const imported = await this.importLocalCliCredential(rawEnv, { explicit });
    if (imported !== null) {
      if (imported.changed) return imported;
      if (imported.fingerprint) {
        this.lastCredentialFingerprint = imported.fingerprint;
        this.effectiveFingerprint ??= imported.fingerprint;
      }
      if (imported.account) {
        this.lastCredentialAccount = imported.account;
      }
      return imported;
    }

    // Handle explicit `.signed-out` marker when no isolated vault tokens exist
    // (e.g. macOS Keychain fallback after the user signed out of BaoCode).
    let clearedNativeSignOut = false;
    if (
      hasSignedOutMarker(this.root) &&
      !this.accountStore.hasAnyStoredTokens(this.home) &&
      this.accountStore.accounts.length < 2
    ) {
      if (explicit) {
        clearSignedOut(this.root);
        clearedNativeSignOut = true;
        this.dropSpare();
        this.cacheLoaded = true;
        this.modelsCache = null;
        this.quotaCache = null;
        this._signedIn = null;
        this._error = null;
        this._quotaError = null;
        await new AgyAccountCache(this.root).clear();
        await new AgyQuotaCache(this.root).clear();
        this.ctx.reportQuotaUpdated?.(null);
      } else if (isMacPlatform(this.platform) && !this.options.probeCredential) {
        const kc = await readMacOsKeychainAgyMetadata();
        if (kc && !isKeychainSignedOutBlocked(this.root, kc.fingerprint)) {
          clearSignedOut(this.root);
          clearedNativeSignOut = true;
          this.dropSpare();
          this.cacheLoaded = true;
          this.modelsCache = null;
          this.quotaCache = null;
          this._signedIn = null;
          this._error = null;
          this._quotaError = null;
          await new AgyAccountCache(this.root).clear();
          await new AgyQuotaCache(this.root).clear();
          this.ctx.reportQuotaUpdated?.(null);
        } else {
          return UNCHANGED_CREDENTIAL_SYNC;
        }
      } else {
        return UNCHANGED_CREDENTIAL_SYNC;
      }
    }

    const isolated = this.usesIsolatedFileStorage;
    const probeEnv =
      isolated !== usesFileTokenStorage(env, this.isWindows) ||
      clearedNativeSignOut
        ? await this.runEnvironment()
        : env;

    const probed = await (this.options.probeCredential
      ? this.options.probeCredential({
          environment: probeEnv,
          geminiDir: this.home,
        })
      : probeLocalAgyCredential({
          environment: probeEnv,
          geminiDir: this.home,
          platform: this.platform,
          isolatedVault: isolated,
        }));
    if (!probed) {
      if (clearedNativeSignOut) {
        this.emitStatus();
      }
      return UNCHANGED_CREDENTIAL_SYNC;
    }

    const prevProbe = this.lastCredentialFingerprint;
    const prevAccount = this.lastCredentialAccount ?? this.signedInAccount;
    this.lastCredentialFingerprint = probed.fingerprint;

    if (clearedNativeSignOut) {
      const account = probed.email ?? prevAccount;
      if (account) this.lastCredentialAccount = account;
      this.effectiveFingerprint = probed.email
        ? probed.fingerprint
        : account
          ? `account:${account}`
          : probed.fingerprint;
      this.emitStatus();
      return {
        changed: true,
        switched: false,
        account,
        fingerprint: this.effectiveFingerprint,
      };
    }

    if (prevProbe === null) {
      const account = probed.email ?? prevAccount;
      if (account) this.lastCredentialAccount = account;
      this.effectiveFingerprint ??= probed.email
        ? probed.fingerprint
        : account
          ? `account:${account}`
          : probed.fingerprint;
      const staleCache =
        probed.email !== null &&
        prevAccount !== null &&
        probed.email !== prevAccount;
      if (staleCache) {
        this.dropSpare();
        this.cacheLoaded = true;
        this.modelsCache = null;
        this.quotaCache = null;
        this._signedIn = null;
        await new AgyAccountCache(this.root).clear();
        await new AgyQuotaCache(this.root).clear();
        this.ctx.reportQuotaUpdated?.(null);
        this.emitStatus();
      }
      return {
        changed: staleCache,
        switched: false,
        account,
        fingerprint: this.effectiveFingerprint,
      };
    }

    if (probed.fingerprint === prevProbe) {
      return {
        changed: false,
        switched: false,
        account: probed.email ?? this.lastCredentialAccount ?? this.signedInAccount,
        fingerprint: this.effectiveFingerprint ?? probed.fingerprint,
      };
    }

    let account = probed.email;
    let refreshedModels = false;
    if (account === null) {
      // Metadata-only probe (macOS Keychain mdat without -w): refresh models
      // once to distinguish a true account switch from an access-token refresh.
      try {
        await this.fetchModelsDeduped();
        account = this.modelsCache?.account ?? null;
        refreshedModels = true;
      } catch {
        // Proceed with switch handling below.
      }
      if (prevAccount !== null && account !== null && account === prevAccount) {
        return {
          changed: false,
          switched: false,
          account,
          fingerprint: this.effectiveFingerprint,
        };
      }
    }

    this.dropSpare();
    this.cacheLoaded = true;
    if (!refreshedModels) {
      this.modelsCache = null;
      this._signedIn = null;
      await new AgyAccountCache(this.root).clear();
    }
    this.quotaCache = null;
    await new AgyQuotaCache(this.root).clear();
    this.ctx.reportQuotaUpdated?.(null);
    this.lastCredentialAccount = account;
    this.effectiveFingerprint = probed.email
      ? probed.fingerprint
      : account
        ? `account:${account}`
        : probed.fingerprint;
    this.emitStatus();
    return {
      changed: true,
      switched: true,
      account,
      fingerprint: this.effectiveFingerprint,
    };
  }

  async models(opts?: { refresh?: boolean }): Promise<AgyModel[]> {
    this.ensureCacheLoaded();
    let env = await this.runEnvironment();
    const synced = (await this.syncCredentials(env)).changed;
    if (synced) {
      env = await this.runEnvironment();
    }
    if (!opts?.refresh && !synced) {
      const cached = this.modelsCache?.models;
      if (cached && cached.length > 0) return cached;
    }
    return this.fetchModelsDeduped(env);
  }

  private fetchModelsDeduped(
    env?: Record<string, string>,
  ): Promise<AgyModel[]> {
    if (this.modelsInFlight) return this.modelsInFlight;
    this.modelsInFlight = this.fetchModels(env).finally(() => {
      this.modelsInFlight = null;
    });
    return this.modelsInFlight;
  }

  private async fetchModels(
    preResolvedEnv?: Record<string, string>,
  ): Promise<AgyModel[]> {
    const env = preResolvedEnv ?? (await this.runEnvironment());
    if (this.isApiKeyMode) {
      return this.fetchApiKeyModels(env);
    }
    await this.syncProviderSettings(this.home);
    const executable = await this.resolveExecutable(env);
    this._refreshingModels = true;
    this._error = null;
    this.emitStatus();
    try {
      const runner = this.options.runModels ?? runAgyModels;
      const result = await runner({
        executable,
        environment: env,
        geminiDir: this.home,
        timeoutMs: this.waitMs,
        isWindows: this.isWindows,
      });
      const updated: AgyModelsCache = {
        models: result.models,
        account: result.account,
      };
      this.cacheLoaded = true;
      this.modelsCache = updated;
      if (result.account) this.lastCredentialAccount = result.account;
      this._signedIn = true;
      this._error = null;
      await new AgyAccountCache(this.root).write(updated);
      const active =
        this.accountStore.activeAccount() ??
        this.accountStore.adoptExistingHomeIfNeeded(this.home);
      if (active) {
        if (
          active.status === "signedOut" &&
          (!active.email ||
            !result.account ||
            active.email.trim().toLowerCase() ===
              result.account.trim().toLowerCase())
        ) {
          this.accountStore.markSlotError(active.id, null);
        }
        await this.accountStore.writeSlotModels(active.id, updated);
        this.emitAccounts();
      }
      this.ctx.reportModelsUpdated?.(
        toModelListResult(result.models, this.signedInAccount),
      );
      this.emitStatus();
      return result.models;
    } catch (error) {
      if (error instanceof AgyUnavailable && error.signIn) {
        this.cacheLoaded = true;
        this.modelsCache = null;
        this.quotaCache = null;
        this._signedIn = false;
        this._error = null;
        this._quotaError = null;
        await new AgyAccountCache(this.root).clear();
        await new AgyQuotaCache(this.root).clear();
        this.ctx.reportQuotaUpdated?.(null);
      } else {
        this._error = error instanceof Error ? error.message : String(error);
      }
      this.emitStatus();
      throw error;
    } finally {
      this._refreshingModels = false;
      this.emitStatus();
    }
  }

  private async fetchApiKeyModels(
    env: Record<string, string>,
  ): Promise<AgyModel[]> {
    const key = this.apiKey;
    if (!key) {
      this.cacheLoaded = true;
      this.modelsCache = null;
      this._signedIn = false;
      this._error = null;
      this.emitStatus();
      throw new AgyUnavailable(
        "Configure your Gemini API Key in Plugins → Antigravity.",
      );
    }
    const executable = await this.resolveExecutable(env);
    this._refreshingModels = true;
    this._error = null;
    this.emitStatus();
    try {
      await this.syncProviderSettings(this.home);
      let gatewayModelSet: Set<string> | null = null;
      const baseUrl = this.apiBaseUrl;
      if (baseUrl) {
        const gatewayFetcher =
          this.options.fetchGatewayModels ?? fetchGeminiGatewayModels;
        const modelsEndpoint = `${baseUrl.trim().replace(/\/+$/, "")}/v1beta/models`;
        const gatewayIds = await gatewayFetcher({
          apiBaseUrl: baseUrl,
          apiKey: key,
          proxyUrl: resolveProxyUrl(this.ctx.proxyEnv, modelsEndpoint),
          timeoutMs: Math.min(this.waitMs, 20_000),
        });
        if (gatewayIds.length > 0) {
          gatewayModelSet = new Set(gatewayIds);
        }
      }

      const runner = this.options.runModels ?? runAgyModels;
      const result = await runner({
        executable,
        environment: env,
        geminiDir: this.home,
        timeoutMs: this.waitMs,
        isWindows: this.isWindows,
      });
      let models = result.models;
      if (gatewayModelSet) {
        const filtered = models.filter((m) => gatewayModelSet!.has(m.id));
        if (filtered.length > 0) {
          models = filtered;
        }
      }
      const account = this.apiKeyAccountLabel();
      this.cacheLoaded = true;
      this.modelsCache = { models, account };
      this._signedIn = true;
      this._error = null;
      this.ctx.reportModelsUpdated?.(toModelListResult(models, account));
      this.emitStatus();
      return models;
    } catch (error) {
      this.cacheLoaded = true;
      this.modelsCache = null;
      this._signedIn = false;
      this._error = error instanceof Error ? error.message : String(error);
      this.emitStatus();
      throw error;
    } finally {
      this._refreshingModels = false;
      this.emitStatus();
    }
  }

  async quota(opts?: { refresh?: boolean }): Promise<AgyQuota> {
    this.ensureCacheLoaded();
    if (this.isApiKeyMode) {
      return { groups: [], fetchedAt: this.now() };
    }
    let env = await this.runEnvironment();
    const synced = (await this.syncCredentials(env)).changed;
    if (synced) {
      env = await this.runEnvironment();
    }
    if (!opts?.refresh && !synced) {
      const cached = this.quotaCache;
      if (
        cached &&
        !isAgyQuotaEmpty(cached) &&
        this.now().getTime() - cached.fetchedAt.getTime() < this.quotaMaxAgeMs
      ) {
        return cached;
      }
    }
    if (this.quotaInFlight) return this.quotaInFlight;
    this.quotaInFlight = this.fetchQuota(env).finally(() => {
      this.quotaInFlight = null;
    });
    return this.quotaInFlight;
  }

  private async fetchQuota(env: Record<string, string>): Promise<AgyQuota> {
    const executable = await this.resolveExecutable(env);
    this._refreshingQuota = true;
    this._quotaError = null;
    this.emitStatus();
    try {
      const runner = this.options.runQuota ?? runAgyQuota;
      const fetched = await runner({
        executable,
        environment: env,
        geminiDir: this.home,
        timeoutMs: this.waitMs,
        isWindows: this.isWindows,
      });
      this.cacheLoaded = true;
      this.quotaCache = fetched;
      this._quotaError = null;
      await new AgyQuotaCache(this.root).write(fetched);
      const active =
        this.accountStore.activeAccount() ??
        this.accountStore.adoptExistingHomeIfNeeded(this.home);
      if (active) {
        await this.accountStore.writeSlotQuota(active.id, fetched);
        this.emitAccounts();
      }
      const snapshot: PluginQuotaSnapshot = buildAgyQuotaSnapshot(
        fetched,
        this.signedInAccount,
      );
      this.ctx.reportQuotaUpdated?.(snapshot);
      this.emitStatus();
      return fetched;
    } catch (error) {
      if (error instanceof AgyUnavailable && error.signIn) {
        this.cacheLoaded = true;
        this.quotaCache = null;
        this._signedIn = false;
        this._quotaError = null;
        await new AgyQuotaCache(this.root).clear();
        this.ctx.reportQuotaUpdated?.(null);
      } else {
        this._quotaError = error instanceof Error ? error.message : String(error);
      }
      this.emitStatus();
      throw error;
    } finally {
      this._refreshingQuota = false;
      this.emitStatus();
    }
  }

  // --- Sign in / sign out ----------------------------------------------------

  private async runOAuthSignIn(
    targetGeminiDir: string,
    signal?: AbortSignal,
  ): Promise<void> {
    if (signal?.aborted) {
      throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
        cancelled: true,
      });
    }
    // Always write credentials obtained via BaoCode's sign-in / add-account
    // flow into isolated file storage so the user's terminal keyring is never
    // overwritten.
    const baseEnv = await this.runEnvironment({
      forceFileTokenStorage: this.options.forceFileTokenStorage ?? true,
    });
    const openUrl =
      this.options.openUrl ?? ((url: string) => this.ctx.openUrl(url));

    if (this.isRemote) {
      const executable = await this.resolveExecutable(baseEnv);
      if (this.activeRemoteSignInProc) {
        killProcessBestEffort(this.activeRemoteSignInProc);
        this.activeRemoteSignInProc = null;
      }
      await runHeadlessRemoteSignIn({
        executable,
        geminiDir: targetGeminiDir,
        environment: baseEnv,
        openUrl,
        promptInput:
          this.options.promptInput ??
          (typeof this.ctx.promptInput === "function"
            ? (opts) => this.ctx.promptInput(opts)
            : undefined),
        forwardLoopback:
          this.options.forwardLoopback ??
          (typeof this.ctx.forwardLoopback === "function"
            ? (port) => this.ctx.forwardLoopback(port)
            : undefined),
        closeLoopback:
          this.options.closeLoopback ??
          (typeof this.ctx.closeLoopback === "function"
            ? (id) => this.ctx.closeLoopback(id)
            : undefined),
        signal,
        timeoutMs: this.signInTimeoutMs,
        hostName: this.hostName,
        onProcess: (proc) => {
          this.activeRemoteSignInProc = proc;
        },
      });
      return;
    }

    const shim = await AgySignInBrowserShim.prepare(baseEnv, {
      platform: this.platform,
    });
    let logWatcher: AgyOnboardingLogWatcher | null = null;
    if (
      !shim &&
      this.isWindows &&
      isAgyWebSocketOnboardingRegression(await this.version())
    ) {
      logWatcher = await AgyOnboardingLogWatcher.start({
        onUrl: (url) => openUrl(url),
      });
    }
    try {
      await this.withSession(
        async (connection) => {
          if (signal?.aborted) {
            await connection.close();
            throw new AgyUnavailable(
              "Signing in to Antigravity was cancelled",
              { cancelled: true },
            );
          }
          const onAbort = () => {
            void connection.close();
          };
          signal?.addEventListener("abort", onAbort, { once: true });
          try {
            await connection.request(
              "authenticate",
              { methodId: "oauth-personal" },
              { timeoutMs: this.signInTimeoutMs },
            );
          } catch (error) {
            if (signal?.aborted) {
              throw new AgyUnavailable(
                "Signing in to Antigravity was cancelled",
                { cancelled: true, cause: error },
              );
            }
            if (error instanceof AcpError && error.code === ACP_TIMEOUT_CODE) {
              throw new AgyUnavailable(
                "Signing in to Antigravity timed out",
                { cause: error },
              );
            }
            if (error instanceof AcpError) {
              throw new AgyUnavailable(
                "Signing in to Antigravity did not finish",
                { detail: error.message, cause: error },
              );
            }
            throw error;
          } finally {
            signal?.removeEventListener("abort", onAbort);
          }
        },
        {
          sync: false,
          env: baseEnv,
          processEnvironment: shim?.environment ?? baseEnv,
          extraArguments: logWatcher?.arguments ?? [],
          geminiDir: targetGeminiDir,
        },
      );
    } finally {
      await logWatcher?.dispose();
      await shim?.dispose();
    }
  }

  async signIn(signal?: AbortSignal): Promise<void> {
    if (this.isApiKeyMode) {
      throw new AgyUnavailable(
        "Currently using Gemini API Key authentication. Switch Authentication mode to Google Account (OAuth) to sign in.",
      );
    }
    if (signal?.aborted) {
      throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
        cancelled: true,
      });
    }
    this._signingIn = true;
    this._error = null;
    this.emitStatus();
    try {
      await this.runOAuthSignIn(this.home, signal);
      clearSignedOut(this.root);
      const tokenMeta =
        readGeminiDirTokenIdentity(this.home) ?? readTargetTokenMeta(this.home);
      this.lastTokenHash = tokenMeta?.fingerprint ?? null;
      if (tokenMeta?.email) this.lastCredentialAccount = tokenMeta.email;
      this.dropSpare();
      this._signedIn = true;
      this.accountStore.upsertFromGeminiDir(this.home, {
        email: tokenMeta?.email ?? null,
        makeActive: true,
      });
      await this.refreshModelsAfterSignIn(signal);
      this.emitAccounts();
    } catch (error) {
      if (!(error instanceof AgyUnavailable && error.cancelled)) {
        this._error = error instanceof Error ? error.message : String(error);
      }
      throw error;
    } finally {
      this._signingIn = false;
      this.emitStatus();
    }
  }

  // --- Multi-Account Management & Load Balancing -----------------------------

  private emitAccounts(): void {
    this.ctx.reportAccountsUpdated?.(this.accountStore.toSnapshot());
  }

  private async ensureAccountsMigrated(): Promise<void> {
    this.ensureCacheLoaded();
    if (this.isRemote || this.isApiKeyMode) return;
    const rawEnv = await this.rawBaseEnvironment();
    await this.importLocalCliCredential(rawEnv, { explicit: false });
  }

  private async syncRuntimeCachesToActiveSlot(): Promise<void> {
    const active = this.accountStore.activeAccount();
    this.cacheLoaded = true;
    if (!active) {
      this.modelsCache = null;
      this.quotaCache = null;
      this.lastCredentialAccount = null;
      this.lastTokenHash = null;
      this.lastCredentialFingerprint = null;
      this.effectiveFingerprint = null;
      this._signedIn = false;
      this._quotaError = null;
      await new AgyAccountCache(this.root).clear();
      await new AgyQuotaCache(this.root).clear();
      this.ctx.reportQuotaUpdated?.(null);
      return;
    }
    this.lastCredentialAccount = active.email;
    this.lastTokenHash = active.fingerprint;
    this.lastCredentialFingerprint = active.fingerprint;
    this.effectiveFingerprint = active.fingerprint;
    this._signedIn = active.status !== "signedOut";
    this._quotaError = active.error;
    const slotModels = this.accountStore.readSlotModels(active.id);
    this.modelsCache = slotModels;
    if (slotModels && slotModels.models.length > 0) {
      await new AgyAccountCache(this.root).write(slotModels);
      this.ctx.reportModelsUpdated?.(
        toModelListResult(slotModels.models, active.email),
      );
    } else {
      await new AgyAccountCache(this.root).clear();
    }
    const slotQuota = this.accountStore.readSlotQuota(active.id);
    this.quotaCache = slotQuota;
    if (slotQuota && !isAgyQuotaEmpty(slotQuota)) {
      await new AgyQuotaCache(this.root).write(slotQuota);
      this.ctx.reportQuotaUpdated?.(
        buildAgyQuotaSnapshot(slotQuota, active.email),
      );
    } else {
      await new AgyQuotaCache(this.root).clear();
      this.ctx.reportQuotaUpdated?.(null);
    }
  }

  private isAccountQuotaFresh(id: string, nowMs = this.now().getTime()): boolean {
    const maxAge = this.options.quotaMaxAgeMs ?? AgyRuntimeManager.defaultAccountQuotaMaxAgeMs;
    if (maxAge <= 0) return false;
    const tried = this.accountQuotaAttemptedAt.get(id);
    if (tried !== undefined && nowMs >= tried && nowMs - tried < maxAge) return true;
    const cached = this.accountStore.readSlotQuota(id);
    return Boolean(cached && !isAgyQuotaEmpty(cached) && nowMs >= cached.fetchedAt.getTime() && nowMs - cached.fetchedAt.getTime() < maxAge);
  }

  private trackAccountQuota(id: string, fn: () => Promise<void>): Promise<void> {
    this.accountQuotaAttemptedAt.set(id, this.now().getTime());
    const run = fn().finally(() => { if (this.accountQuotaInFlight.get(id) === run) this.accountQuotaInFlight.delete(id); });
    this.accountQuotaInFlight.set(id, run);
    return run;
  }

  async getAccounts(opts?: { refresh?: boolean }): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.syncActiveToVault(this.home);
    if (opts?.refresh) {
      await this.refreshAccountQuota(undefined, undefined, { force: true });
    } else if (!this.isApiKeyMode && !this.staleQuotaRefreshInFlight && this.accountStore.accounts.some(
      (a) => a.enabled && a.status !== "signedOut" && !this.accountQuotaInFlight.has(a.id) && !this.isAccountQuotaFresh(a.id),
    )) {
      this.staleQuotaRefreshInFlight = true;
      this.scheduleBackgroundQuotaRefresh(undefined, { force: false, silent: true });
    }
    return this.accountStore.toSnapshot();
  }

  async addAccount(
    signal?: AbortSignal,
    opts?: { label?: string },
  ): Promise<{ account: StoredAgyAccount | null; accounts: PluginAccountsSnapshot }> {
    await this.ensureAccountsMigrated();
    if (signal?.aborted) {
      throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
        cancelled: true,
      });
    }
    this._signingIn = true;
    this._error = null;
    this.emitStatus();

    let stagingDir: string | null = null;
    try {
      // Save latest refreshed token of the current active slot before switching.
      this.accountStore.syncActiveToVault(this.home);

      stagingDir = await mkdtemp(path.join(tmpdir(), "baocode-agy-add-"));
      await this.runOAuthSignIn(stagingDir, signal);

      // Some stub/test runtimes ignore `--gemini-dir` and write to `this.home`.
      const tokenDir = readGeminiDirTokenIdentity(stagingDir)
        ? stagingDir
        : this.home;
      const identity = readGeminiDirTokenIdentity(tokenDir);

      // Best-effort model + email probe on the newly signed-in dir when email
      // is not embedded inside the token file.
      let probedModels: AgyModelsCache | null = null;
      const env = await this.runEnvironment({
        forceFileTokenStorage: this.options.forceFileTokenStorage ?? true,
      });
      if (!identity?.email || this.accountStore.accounts.length === 0) {
        try {
          const executable = await this.resolveExecutable(env);
          const runner = this.options.runModels ?? runAgyModels;
          const res = await runner({
            executable,
            environment: env,
            geminiDir: tokenDir,
            timeoutMs: this.waitMs,
            isWindows: this.isWindows,
          });
          probedModels = { models: res.models, account: res.account };
        } catch {
          // Best-effort; sign-in still succeeds.
        }
      }

      const slot = this.accountStore.upsertFromGeminiDir(tokenDir, {
        email: identity?.email ?? probedModels?.account ?? null,
        label: opts?.label,
        makeActive: true,
      });
      if (slot) {
        if (probedModels && probedModels.models.length > 0) {
          await this.accountStore.writeSlotModels(slot.id, probedModels);
        }
        this.accountStore.applySlotToHome(slot.id, this.home);
      }
      clearSignedOut(this.root);
      this.dropSpare();
      await this.syncRuntimeCachesToActiveSlot();
      if (!probedModels) {
        await this.refreshModelsAfterSignIn(signal);
      }
      const snapshot = this.accountStore.toSnapshot();
      this.emitAccounts();
      this.emitStatus();
      return { account: slot, accounts: snapshot };
    } catch (error) {
      if (!(error instanceof AgyUnavailable && error.cancelled)) {
        this._error = error instanceof Error ? error.message : String(error);
      }
      throw error;
    } finally {
      if (stagingDir) {
        await rm(stagingDir, { recursive: true, force: true }).catch(() => {});
      }
      this._signingIn = false;
      this.emitStatus();
    }
  }

  async activateAccount(accountId: string): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    const currentId = this.accountStore.activeAccountId;
    if (currentId !== accountId) {
      this.accountStore.activate(accountId, this.home);
      clearSignedOut(this.root);
      this.dropSpare();
      await this.syncRuntimeCachesToActiveSlot();
    }
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    this.emitStatus();
    return snapshot;
  }

  async removeAccount(
    accountId: string,
  ): Promise<{ removedLabel: string; accounts: PluginAccountsSnapshot }> {
    await this.ensureAccountsMigrated();
    const { removed, nextActive } = this.accountStore.remove(
      accountId,
      this.home,
    );
    this.dropSpare();
    if (!nextActive) {
      try {
        const env = await this.runEnvironment();
        markSignedOut({
          environment: env,
          root: this.root,
          geminiDir: this.home,
          isWindows: this.isWindows,
        });
      } catch {
        // Best-effort.
      }
    }
    await this.syncRuntimeCachesToActiveSlot();
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    this.emitStatus();
    return { removedLabel: removed.label, accounts: snapshot };
  }

  async setAccountEnabled(
    accountId: string,
    enabled: boolean,
  ): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.setEnabled(accountId, enabled);
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    this.emitStatus();
    return snapshot;
  }

  async renameAccount(
    accountId: string,
    label: string,
  ): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.rename(accountId, label);
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    this.emitStatus();
    return snapshot;
  }

  async reorderAccounts(
    order: readonly string[],
  ): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.reorder(order);
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    return snapshot;
  }

  async setBalanceStrategy(strategy: string): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.setBalanceStrategy(strategy);
    const snapshot = this.accountStore.toSnapshot();
    this.emitAccounts();
    return snapshot;
  }

  async refreshAccountQuota(
    accountId?: string,
    signal?: AbortSignal,
    opts?: { force?: boolean; silent?: boolean },
  ): Promise<PluginAccountsSnapshot> {
    await this.ensureAccountsMigrated();
    this.accountStore.syncActiveToVault(this.home);
    if (signal?.aborted) return this.accountStore.toSnapshot();
    const force = opts?.force ?? false, silent = opts?.silent ?? false;
    const allTargets = accountId
      ? [this.accountStore.find(accountId)].filter(
          (a): a is StoredAgyAccount => a !== undefined,
        )
      : this.accountStore.accounts.filter((a) => a.enabled);
    const targets = allTargets.filter(
      (a) => (!silent || a.status !== "signedOut") && (force || this.accountQuotaInFlight.has(a.id) || !this.isAccountQuotaFresh(a.id)),
    );
    if (targets.length === 0) {
      const snapshot = this.accountStore.toSnapshot();
      if (!silent) { this.emitAccounts(); this.emitStatus(); }
      return snapshot;
    }
    const defaultEnv = await this.runEnvironment();
    const isolatedEnv = await this.runEnvironment({
      forceFileTokenStorage: this.options.forceFileTokenStorage ?? true,
    });
    const executable = await this.resolveExecutable(defaultEnv);
    const runner = this.options.runQuota ?? runAgyQuota;
    let updated = false;

    for (const slot of targets) {
      if (signal?.aborted) break;
      let pending = this.accountQuotaInFlight.get(slot.id);
      if (!pending && !force && this.isAccountQuotaFresh(slot.id)) continue;
      const slotGemini = this.accountStore.slotGeminiDir(slot.id);
      const slotEnv = this.accountStore.hasSlotTokens(slot.id)
        ? isolatedEnv
        : defaultEnv;
      pending ??= this.trackAccountQuota(slot.id, async () => {
        const fetched = await runner({
          executable,
          environment: slotEnv,
          geminiDir: slotGemini,
          timeoutMs: this.waitMs,
          isWindows: this.isWindows,
        });
        await this.accountStore.writeSlotQuota(slot.id, fetched);
        if (slot.id === this.accountStore.activeAccountId) {
          this.quotaCache = fetched;
          this._quotaError = null;
          await new AgyQuotaCache(this.root).write(fetched);
          this.ctx.reportQuotaUpdated?.(
            buildAgyQuotaSnapshot(fetched, slot.email),
          );
        }
      });
      try {
        await pending;
        updated = true;
      } catch (error) {
        if (silent) continue;
        if (error instanceof AgyUnavailable && error.signIn) {
          this.accountStore.markSlotError(slot.id, "Sign in required", {
            signedOut: true,
          });
        } else {
          this.accountStore.markSlotError(
            slot.id,
            error instanceof Error ? error.message : String(error),
          );
        }
      }
    }

    const snapshot = this.accountStore.toSnapshot();
    if (!silent || updated) { this.emitAccounts(); this.emitStatus(); }
    return snapshot;
  }

  async selectAccount(
    params: Pick<
      PluginAccountSelectParams,
      "sessionId" | "model" | "strategy" | "exclude"
    > & { peek?: boolean },
  ): Promise<PluginAccountSelectResult> {
    await this.ensureAccountsMigrated();
    return this.accountStore.selectAccount(params);
  }

  /**
   * Ensures the active token in `this.home` matches `accountId` before a new
   * ACP session launches.
   */
  async prepareSessionAccount(
    accountId?: string,
  ): Promise<{
    switched: boolean;
    fromAccount: string | null;
    toAccount: string | null;
  }> {
    await this.ensureAccountsMigrated();
    if (!accountId) {
      return {
        switched: false,
        fromAccount: null,
        toAccount: this.signedInAccount,
      };
    }
    const target = this.accountStore.find(accountId);
    if (!target || target.id === this.accountStore.activeAccountId) {
      return {
        switched: false,
        fromAccount: null,
        toAccount: target?.email ?? this.signedInAccount,
      };
    }
    const fromAccount = this.signedInAccount;
    await this.activateAccount(target.id);
    return {
      switched: true,
      fromAccount,
      toAccount: this.signedInAccount,
    };
  }

  private runSerializedFailover<T>(fn: () => Promise<T>): Promise<T> {
    const prev = this.failoverQueue;
    let release!: () => void;
    this.failoverQueue = new Promise<void>((resolve) => {
      release = resolve;
    });
    return prev.then(fn).finally(() => release());
  }

  private scheduleBackgroundQuotaRefresh(accountId?: string, opts?: { force?: boolean; silent?: boolean }): void {
    const controller = new AbortController();
    this.backgroundQuotaControllers.add(controller);
    void this.refreshAccountQuota(accountId, controller.signal, opts)
      .catch(() => {})
      .finally(() => {
        this.backgroundQuotaControllers.delete(controller);
        if (!accountId) this.staleQuotaRefreshInFlight = false;
      });
  }

  /**
   * Pre-turn check: if automatic balancing is active (non-`manual`) and the
   * currently active account is already known to be limited, disabled, or
   * signed out for `model`, proactively switches to the next healthy account
   * before sending the turn.
   */
  ensureTurnAccount(opts: {
    sessionId?: string;
    model?: string | null;
  } = {}): Promise<AgyAccountFailoverResult> {
    return this.runSerializedFailover(async () => {
      if (this.isApiKeyMode) {
        return {
          switched: false,
          fromAccountId: null,
          fromAccount: this.signedInAccount,
          toAccountId: null,
          toAccount: this.signedInAccount,
          toFingerprint: this.effectiveFingerprint,
          reason: "api_key_mode",
        };
      }
      await this.ensureAccountsMigrated();
      const active = this.accountStore.activeAccount();
      if (this.accountStore.balanceStrategy === "manual") {
        return {
          switched: false,
          fromAccountId: active?.id ?? null,
          fromAccount: active?.email ?? this.signedInAccount,
          toAccountId: active?.id ?? null,
          toAccount: active?.email ?? this.signedInAccount,
          toFingerprint: active?.fingerprint ?? this.effectiveFingerprint,
          reason: "manual",
        };
      }
      if (this.accountStore.accounts.length < 2) {
        return {
          switched: false,
          fromAccountId: active?.id ?? null,
          fromAccount: active?.email ?? this.signedInAccount,
          toAccountId: active?.id ?? null,
          toAccount: active?.email ?? this.signedInAccount,
          toFingerprint: active?.fingerprint ?? this.effectiveFingerprint,
          reason: "already_healthy",
        };
      }
      if (
        active &&
        this.accountStore.isAccountModelAvailable(active.id, opts.model)
      ) {
        return {
          switched: false,
          fromAccountId: active.id,
          fromAccount: active.email,
          toAccountId: active.id,
          toAccount: active.email,
          toFingerprint: active.fingerprint ?? this.effectiveFingerprint,
          reason: "already_healthy",
        };
      }

      const exclude = active ? [active.id] : [];
      const picked = this.accountStore.selectAccount({
        sessionId: opts.sessionId,
        model: opts.model ?? undefined,
        exclude,
      });
      if (!picked.accountId || picked.accountId === active?.id) {
        return {
          switched: false,
          fromAccountId: active?.id ?? null,
          fromAccount: active?.email ?? this.signedInAccount,
          toAccountId: null,
          toAccount: null,
          toFingerprint: null,
          reason: "no_available_account",
          nextRecoveryMs: this.accountStore.nextRecoveryForModel(opts.model),
        };
      }

      const fromAccount = active?.email ?? this.signedInAccount;
      await this.activateAccount(picked.accountId);
      const next = this.accountStore.activeAccount();
      return {
        switched: true,
        fromAccountId: active?.id ?? null,
        fromAccount,
        toAccountId: next?.id ?? picked.accountId,
        toAccount: next?.email ?? this.signedInAccount,
        toFingerprint: next?.fingerprint ?? this.effectiveFingerprint,
      };
    });
  }

  /**
   * Handles a runtime quota/rate-limit or auth failure on the active account:
   * marks the failing slot limited/signedOut, triggers a background quota
   * refresh for accurate reset timing, and (unless strategy is `manual`)
   * selects and activates the next available Google account so the turn can
   * retry seamlessly without interrupting the conversation.
   */
  failoverAccount(opts: {
    sessionId?: string;
    model?: string | null;
    reason: AgyFailoverErrorKind;
    error: string;
    resetUntilMs?: number;
    failedFingerprint?: string | null;
    exclude?: ReadonlyArray<string>;
    refreshExhausted?: boolean;
  }): Promise<AgyAccountFailoverResult> {
    return this.runSerializedFailover(async () => {
      if (this.isApiKeyMode) {
        return {
          switched: false,
          fromAccountId: null,
          fromAccount: this.signedInAccount,
          toAccountId: null,
          toAccount: this.signedInAccount,
          toFingerprint: this.effectiveFingerprint,
          reason: "api_key_mode",
        };
      }
      await this.ensureAccountsMigrated();

      const active = this.accountStore.activeAccount();
      const failedSlot =
        (opts.failedFingerprint
          ? this.accountStore.accounts.find(
              (a) => a.fingerprint === opts.failedFingerprint,
            )
          : undefined) ?? active;

      if (failedSlot) {
        if (opts.reason === "quota") {
          const untilMs =
            opts.resetUntilMs ??
            this.now().getTime() + DEFAULT_QUOTA_COOLDOWN_MS;
          this.accountStore.markModelLimited(
            failedSlot.id,
            opts.model,
            untilMs,
          );
          this.emitAccounts();
          this.emitStatus();
          this.scheduleBackgroundQuotaRefresh(failedSlot.id, { force: true });
        } else {
          this.accountStore.markSlotError(failedSlot.id, opts.error, {
            signedOut: true,
          });
          this.emitAccounts();
          this.emitStatus();
        }
      }

      if (this.accountStore.balanceStrategy === "manual") {
        return {
          switched: false,
          fromAccountId: failedSlot?.id ?? null,
          fromAccount: failedSlot?.email ?? this.signedInAccount,
          toAccountId: null,
          toAccount: null,
          toFingerprint: null,
          reason: "manual",
          nextRecoveryMs: this.accountStore.nextRecoveryForModel(opts.model),
        };
      }

      const excluded = new Set(opts.exclude ?? []);
      if (failedSlot) excluded.add(failedSlot.id);

      // If another concurrent session already failed over to a different
      // healthy account while we were queued, adopt it directly without
      // thrashing `this.home` again.
      if (
        active &&
        failedSlot &&
        active.id !== failedSlot.id &&
        !excluded.has(active.id) &&
        this.accountStore.isAccountModelAvailable(active.id, opts.model)
      ) {
        return {
          switched: true,
          fromAccountId: failedSlot.id,
          fromAccount: failedSlot.email,
          toAccountId: active.id,
          toAccount: active.email,
          toFingerprint: active.fingerprint ?? this.effectiveFingerprint,
        };
      }

      let picked = this.accountStore.selectAccount({
        sessionId: opts.sessionId,
        model: opts.model ?? undefined,
        exclude: [...excluded],
      });

      // All remaining enabled accounts look limited in local cache: refresh
      // those candidate slots once in case a quota window has already reset.
      if (!picked.accountId && opts.refreshExhausted !== false) {
        const candidates = this.accountStore.accounts.filter(
          (a) =>
            a.enabled &&
            a.status !== "signedOut" &&
            !excluded.has(a.id),
        );
        if (candidates.length > 0) {
          for (const candidate of candidates) {
            try {
              await this.refreshAccountQuota(candidate.id, undefined, { force: true });
            } catch {
              // Best-effort refresh.
            }
          }
          picked = this.accountStore.selectAccount({
            sessionId: opts.sessionId,
            model: opts.model ?? undefined,
            exclude: [...excluded],
          });
        }
      }

      if (!picked.accountId || picked.accountId === failedSlot?.id) {
        return {
          switched: false,
          fromAccountId: failedSlot?.id ?? null,
          fromAccount: failedSlot?.email ?? this.signedInAccount,
          toAccountId: null,
          toAccount: null,
          toFingerprint: null,
          reason: "no_available_account",
          nextRecoveryMs: this.accountStore.nextRecoveryForModel(opts.model),
        };
      }

      const fromAccount = failedSlot?.email ?? this.signedInAccount;
      await this.activateAccount(picked.accountId);
      const next = this.accountStore.activeAccount();
      return {
        switched: true,
        fromAccountId: failedSlot?.id ?? null,
        fromAccount,
        toAccountId: next?.id ?? picked.accountId,
        toAccount: next?.email ?? this.signedInAccount,
        toFingerprint: next?.fingerprint ?? this.effectiveFingerprint,
      };
    });
  }

  private async refreshModelsAfterSignIn(signal?: AbortSignal): Promise<void> {
    if (signal?.aborted) return;
    try {
      await this.models({ refresh: true });
    } catch (error) {
      if (!(error instanceof AgyUnavailable && error.signIn)) {
        this._error = null;
      }
    }
  }

  async signOut(): Promise<void> {
    if (this.isApiKeyMode) {
      throw new AgyUnavailable(
        "Currently using Gemini API Key authentication. Clear the API Key field or switch Authentication mode instead.",
      );
    }
    this.ensureCacheLoaded();
    const prevEmail = this.signedInAccount;
    const isolated = this.usesIsolatedFileStorage;
    const env = await this.runEnvironment();

    // When reusing native OS keyring credentials (e.g. macOS Keychain without
    // isolated vault tokens), do not invoke `agy logout` or the user's terminal
    // CLI login would be wiped. Record `.signed-out` and clear BaoCode state.
    if (!this.isRemote && !isolated) {
      let keychainFingerprint: string | null = null;
      if (isMacPlatform(this.platform) && !this.options.probeCredential) {
        keychainFingerprint =
          (await readMacOsKeychainAgyMetadata())?.fingerprint ?? null;
      }
      try {
        markSignedOut({
          environment: env,
          root: this.root,
          geminiDir: this.home,
          email: prevEmail,
          keychainFingerprint,
          isWindows: this.isWindows,
        });
      } catch (error) {
        throw new AgyUnavailable("Cannot save the Antigravity sign-out state", {
          detail: error instanceof Error ? error.message : String(error),
          cause: error,
        });
      }
      this.dropSpare();
      this.lastCredentialFingerprint = null;
      this.lastCredentialAccount = null;
      this.effectiveFingerprint = null;
      this.lastTokenHash = null;
      this.cacheLoaded = true;
      this.modelsCache = null;
      this.quotaCache = null;
      this._signedIn = false;
      this._error = null;
      this._quotaError = null;
      await new AgyAccountCache(this.root).clear();
      await new AgyQuotaCache(this.root).clear();
      const activeId = this.accountStore.activeAccountId;
      if (activeId) {
        this.accountStore.remove(activeId, this.home);
      }
      this.ctx.reportQuotaUpdated?.(null);
      this.emitAccounts();
      this.emitStatus();
      return;
    }

    await this.withSession(
      async (connection) => {
        if (this.isRemote) {
          try {
            markSignedOut({
              environment: env,
              root: this.root,
              geminiDir: this.home,
              email: prevEmail,
              isWindows: this.isWindows,
            });
          } catch (error) {
            throw new AgyUnavailable(
              "Cannot save the Antigravity sign-out state",
              {
                detail: error instanceof Error ? error.message : String(error),
                cause: error,
              },
            );
          }
        }
        try {
          await connection.request("logout", {}, { timeoutMs: this.waitMs });
        } catch (error) {
          if (error instanceof AcpError) {
            throw new AgyUnavailable(
              "Signing out of Antigravity did not finish",
              { detail: error.message, cause: error },
            );
          }
          throw error;
        }
        const activeId = this.accountStore.activeAccountId;
        const removed = activeId
          ? this.accountStore.remove(activeId, this.home)
          : null;
        const nextActive = removed?.nextActive ?? null;
        if (!this.isRemote && !nextActive) {
          try {
            markSignedOut({
              environment: env,
              root: this.root,
              geminiDir: this.home,
              email: prevEmail,
              isWindows: this.isWindows,
            });
          } catch {
            // Best-effort local sign-out marker.
          }
        }
        this.lastCredentialFingerprint = null;
        this.lastCredentialAccount = null;
        this.effectiveFingerprint = null;
        this.lastTokenHash = null;
        if (nextActive) {
          await this.syncRuntimeCachesToActiveSlot();
        } else {
          this.cacheLoaded = true;
          this.modelsCache = null;
          this.quotaCache = null;
          this._signedIn = false;
          this._error = null;
          this._quotaError = null;
          await new AgyAccountCache(this.root).clear();
          await new AgyQuotaCache(this.root).clear();
          this.ctx.reportQuotaUpdated?.(null);
        }
        this.emitAccounts();
        this.emitStatus();
      },
      { sync: false, env },
    );
  }

  async exportLocalCredentials(): Promise<Record<string, unknown> | null> {
    const env = await this.runEnvironment();
    return exportLocalCredentials({
      environment: env,
      geminiDir: this.home,
      platform: this.platform,
    });
  }

  async deleteSession(sessionId: string): Promise<void> {
    await this.managed.deleteSession(sessionId);
  }

  async stopAll(): Promise<void> {
    this.spareGeneration++;
    if (this.spareTimer) {
      clearTimeout(this.spareTimer);
      this.spareTimer = null;
    }
    this.spare = null;
    for (const controller of this.backgroundQuotaControllers) {
      controller.abort();
    }
    this.backgroundQuotaControllers.clear();
    if (this.activeRemoteSignInProc) {
      killProcessBestEffort(this.activeRemoteSignInProc);
      this.activeRemoteSignInProc = null;
    }
    const procs = [...this.live];
    this.live.clear();
    await Promise.allSettled(procs.map((t) => t.close()));
  }

  // --- Status panel ----------------------------------------------------------

  get statusState(): AgyStatusState {
    this.ensureCacheLoaded();
    return {
      version: this._version,
      latestVersion: this._latestVersion,
      checked: this._checked,
      installing: this._installing,
      installProgress: this._installProgress,
      installMessage: this._installMessage,
      signedIn: this.isApiKeyMode ? Boolean(this.apiKey) : this._signedIn,
      signingIn: this._signingIn,
      account: this.signedInAccount,
      modelsCount: this.modelsCache?.models.length ?? 0,
      models: this.cachedModels,
      quota: this.cachedQuota,
      refreshingModels: this._refreshingModels,
      refreshingQuota: this._refreshingQuota,
      checkingUpdate: this._checkingUpdate,
      syncingCredentials: this._syncingCredentials,
      error: this._error,
      cliError: this._cliError,
      quotaError: this._quotaError,
      isRemote: this.isRemote,
      hostName: this.hostName,
      binaryPathOverride: this.binaryPathOverride,
      cliSource: this._cliSource,
      resolvedExecutablePath: this._resolvedExecutablePath,
      preferSystemCli: this.preferSystemCli,
      authMode: this.authMode,
      apiKeyConfigured: Boolean(this.apiKey),
      apiBaseUrl: this.apiBaseUrl,
      now: this.now(),
    };
  }

  private emitStatus(): void {
    this.ctx.reportStatusUpdated?.(buildAgyStatusPanel(this.statusState));
  }

  async getStatus(opts?: { refresh?: boolean }): Promise<PluginStatusPanel> {
    this.ensureCacheLoaded();
    if (!this._checked || opts?.refresh) {
      const ver = await this.version();
      if (ver !== null) {
        if (this.isApiKeyMode) {
          this._signedIn = Boolean(this.apiKey);
        } else {
          try {
            await this.syncCredentials();
          } catch {
            // Best-effort sync before inspecting cached models.
          }
          const cached = this.cachedModels;
          if (cached && cached.length > 0) {
            this._signedIn = true;
          }
        }
      }
      if (opts?.refresh) {
        try {
          await this.latestVersion(undefined, { silent: true });
        } catch {
          // Offline: keep installed version only.
        }
      }
    }
    return buildAgyStatusPanel(this.statusState);
  }
}
