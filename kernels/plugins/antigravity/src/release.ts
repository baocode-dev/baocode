import { createHash } from "node:crypto";
import {
  chmodSync,
  copyFileSync,
  createReadStream,
  createWriteStream,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import {
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  unlink,
  writeFile,
} from "node:fs/promises";
import path from "node:path";
import {
  killProcessTreeBestEffort,
  spawnProcessTree,
} from "@baocode/kernel-sdk";

/** Official Google Antigravity CLI release manifest feed base URL. */
export const DEFAULT_RELEASE_FEED =
  "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests";

/** Only allowed download URL prefix in production. */
export const DEFAULT_DOWNLOADS_PREFIX =
  "https://storage.googleapis.com/antigravity-public/antigravity-cli/";

/** Default fast probe timeout (ms) for direct remote downloads before falling back to desktop upload. */
export const DEFAULT_REMOTE_PROBE_TIMEOUT_MS = 4_000;

/** Default retry and stall-detection settings for package downloads. */
export const DEFAULT_DOWNLOAD_MAX_RETRIES = 5;
export const DEFAULT_DOWNLOAD_RETRY_BASE_MS = 1_000;
export const DEFAULT_DOWNLOAD_RETRY_MAX_MS = 16_000;
export const DEFAULT_DOWNLOAD_IDLE_TIMEOUT_MS = 30_000;

export const AGY_VERSION_PATTERN = /^\d+\.\d+\.\d+$/;
export const AGY_SHA512_PATTERN = /^[a-fA-F0-9]{128}$/;

/** Handshake payload sent to `antigravity acp` on `initialize`. */
export const AGY_HELLO = {
  protocolVersion: 1,
  clientCapabilities: {
    fs: { readTextFile: false, writeTextFile: false },
    terminal: false,
    elicitation: { form: {} },
  },
  clientInfo: { name: "baocode", title: "BaoCode", version: "1" },
} as const;

/** Thinking levels `agy` names its models with, least first. */
export const AGY_EFFORTS = ["minimal", "low", "medium", "high", "xhigh"] as const;

/** Matches CLI / ACP error text saying Antigravity is not signed in. */
export const AGY_SIGN_IN_HINT_PATTERN =
  /auth(?:entication)?\s+required|log ?in|sign ?in|logged\s+(?:in|out)|not\s+authenticated/i;

export function isAgySignInRequired(text: string): boolean {
  return AGY_SIGN_IN_HINT_PATTERN.test(text);
}

export interface AgyUnavailableOptions {
  notInstalled?: boolean;
  signIn?: boolean;
  detail?: string;
  cancelled?: boolean;
  checksumMismatch?: boolean;
  invalidFeed?: boolean;
  cause?: unknown;
}

/** Raised when `agy` is unavailable: not installed, not signed in, or failing. */
export class AgyUnavailable extends Error {
  readonly notInstalled: boolean;
  readonly signIn: boolean;
  readonly detail?: string;
  readonly cancelled: boolean;
  readonly checksumMismatch: boolean;
  readonly invalidFeed: boolean;

  constructor(message: string, opts?: AgyUnavailableOptions) {
    super(message, opts?.cause !== undefined ? { cause: opts.cause } : undefined);
    this.name = "AgyUnavailable";
    this.notInstalled = opts?.notInstalled ?? false;
    this.signIn = opts?.signIn ?? false;
    this.detail = opts?.detail;
    this.cancelled = opts?.cancelled ?? false;
    this.checksumMismatch = opts?.checksumMismatch ?? false;
    this.invalidFeed = opts?.invalidFeed ?? false;
  }

  override toString(): string {
    return this.detail ? `${this.message}\n${this.detail}` : this.message;
  }
}

export function isWindowsPlatform(platform: string = process.platform): boolean {
  return platform === "win32" || platform === "win" || platform === "windows";
}

export function isMacPlatform(platform: string = process.platform): boolean {
  return platform === "darwin" || platform === "macos";
}

export function isLinuxPlatform(platform: string = process.platform): boolean {
  return platform === "linux";
}

/** Filters `undefined` values from an environment map. */
export function toRecordEnv(
  env: Record<string, string | undefined>,
): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(env)) {
    if (v !== undefined) out[k] = v;
  }
  return out;
}

/** User home directory from `environment` (never reads global `os.homedir()`). */
export function appHome(
  environment: Record<string, string | undefined>,
  isWindows: boolean = isWindowsPlatform(),
): string {
  const keys = isWindows ? ["USERPROFILE", "HOME"] : ["HOME", "USERPROFILE"];
  for (const key of keys) {
    const value = environment[key];
    if (value && value.length > 0) return value;
  }
  return "";
}

/** Platform default BaoCode GUI data directory matching `AppPaths.dataDir`. */
export function appDataDir(
  environment: Record<string, string | undefined>,
  platform: string = process.platform,
): string {
  const win = isWindowsPlatform(platform);
  const home = appHome(environment, win);
  if (win) {
    const appData = environment.APPDATA ?? "";
    return path.join(appData.length === 0 ? home : appData, "baocode");
  }
  return isMacPlatform(platform)
    ? path.join(home, "Library", "Application Support", "baocode")
    : path.join(home, ".config", "baocode");
}

/** One native build of Google's Antigravity CLI (`agy`). */
export interface AgyBuild {
  version: string;
  /** `<os>_<arch>`, e.g. `linux_amd64`, `darwin_arm64`, `windows_amd64`. */
  target: string;
  /** Download URL for the binary, `.tar.gz`, or `.zip` archive. */
  url: string;
  /** Expected lowercase SHA-512 checksum in hex (128 chars). */
  sha512: string;
}

export function isTarGzPath(fileOrUrl: string): boolean {
  const clean = fileOrUrl.split(/[?#]/, 1)[0] ?? fileOrUrl;
  return clean.endsWith(".tar.gz") || clean.endsWith(".tgz");
}

export function isZipPath(fileOrUrl: string): boolean {
  const clean = fileOrUrl.split(/[?#]/, 1)[0] ?? fileOrUrl;
  return clean.endsWith(".zip");
}

export function isArchiveUrl(url: string): boolean {
  return isTarGzPath(url) || isZipPath(url);
}

/**
 * Maps `(platform, arch)` to Antigravity's manifest target name:
 * - `linux` + `x64` -> `linux_amd64`
 * - `linux` + `arm64` -> `linux_arm64`
 * - `darwin`/`macos` + `arm64` -> `darwin_arm64`
 * - `darwin`/`macos` + `x64` -> `darwin_amd64`
 * - `win`/`win32`/`windows` + `x64` -> `windows_amd64`
 * - `win`/`win32`/`windows` + `arm64` -> `windows_arm64`
 */
export function targetOf(platform: string, arch: string): string {
  const normOs = platform.toLowerCase();
  const os =
    normOs === "darwin" || normOs === "macos"
      ? "darwin"
      : normOs === "win" || normOs === "win32" || normOs === "windows"
        ? "windows"
        : normOs === "linux"
          ? "linux"
          : normOs;

  const normArch = arch.toLowerCase();
  const mappedArch =
    normArch === "x64" || normArch === "amd64" || normArch === "x86_64"
      ? "amd64"
      : normArch === "arm64" || normArch === "aarch64"
        ? "arm64"
        : normArch;

  return `${os}_${mappedArch}`;
}

export function currentTarget(): string {
  return targetOf(process.platform, process.arch);
}

/** Checks that `url` is a valid URL strictly under at least one allowed prefix (no `..` escape). */
export function isAllowedDownloadUrl(
  url: string,
  allowedPrefixes: readonly string[],
): boolean {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return false;
  }
  if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
    return false;
  }
  const normalized = parsed.toString();
  for (const prefix of allowedPrefixes) {
    if (!prefix) continue;
    let parsedPrefix: URL;
    try {
      parsedPrefix = new URL(prefix);
    } catch {
      continue;
    }
    const normPrefix = parsedPrefix.toString();
    if (
      parsed.origin === parsedPrefix.origin &&
      normalized.startsWith(normPrefix) &&
      url.startsWith(prefix) &&
      !url.includes("..")
    ) {
      return true;
    }
  }
  return false;
}

/** Validates and parses a release manifest JSON string for `target`. */
export function parseReleaseManifest(
  text: string,
  target: string,
  allowedPrefixes: readonly string[],
): AgyBuild {
  let decoded: unknown;
  try {
    decoded = JSON.parse(text);
  } catch (error) {
    throw new AgyUnavailable("Antigravity’s release feed said nothing", {
      detail: error instanceof Error ? error.message : String(error),
      invalidFeed: true,
      cause: error,
    });
  }
  if (decoded !== null && typeof decoded === "object" && !Array.isArray(decoded)) {
    const obj = decoded as Record<string, unknown>;
    const version = obj.version;
    const url = obj.url;
    const sha = obj.sha512;
    if (
      typeof version === "string" &&
      typeof url === "string" &&
      typeof sha === "string" &&
      AGY_VERSION_PATTERN.test(version) &&
      isAllowedDownloadUrl(url, allowedPrefixes) &&
      AGY_SHA512_PATTERN.test(sha)
    ) {
      return {
        version,
        target,
        url,
        sha512: sha.toLowerCase(),
      };
    }
  }
  throw new AgyUnavailable("Antigravity’s release feed said nothing", {
    invalidFeed: true,
  });
}

export type FetchLike = (
  input: string | URL,
  init?: RequestInit,
) => Promise<Response>;

export interface AgyReleaseOptions {
  /** Override release feed base URL (tests only). */
  feed?: string;
  /** Override allowed downloads URL prefix (tests only). */
  downloadsPrefix?: string;
  /** Additional or replacement allowed download prefixes (tests only). */
  allowedPrefixes?: readonly string[];
  /** Custom `fetch` implementation (tests only). */
  fetchFn?: FetchLike;
  /** Optional connection/header probe timeout in milliseconds. */
  probeTimeoutMs?: number;
  /** Optional proxy URL forwarded to Bun's `fetch` when configured. */
  proxyUrl?: string;
  /** Optional proxy environment variables (supports per-URL protocol & NO_PROXY). */
  proxyEnv?: Record<string, string | undefined>;
  /** Default max consecutive download retries (default 5). */
  downloadMaxRetries?: number;
  /** Default base backoff delay in ms for download retries (default 1000). */
  downloadRetryBaseDelayMs?: number;
  /** Default max backoff delay in ms for download retries (default 16000). */
  downloadRetryMaxDelayMs?: number;
  /** Default stream idle timeout in ms for downloads (default 30000). */
  downloadIdleTimeoutMs?: number;
}

export interface AgyDownloadOptions {
  onProgress?: (received: number, total: number) => void;
  signal?: AbortSignal;
  probeTimeoutMs?: number;
  /** Maximum consecutive retry attempts when a download stalls or fails with no progress (default 5). */
  maxRetries?: number;
  /** Base exponential-backoff delay in milliseconds (default 1000). */
  retryBaseDelayMs?: number;
  /** Maximum exponential-backoff delay in milliseconds (default 16000). */
  retryMaxDelayMs?: number;
  /** Abort a stalled stream when no bytes arrive for this duration in milliseconds (default 30000). */
  idleTimeoutMs?: number;
  /** Fail immediately without retrying if an error occurs before any bytes have been received. */
  failFastBeforeFirstByte?: boolean;
}

type ReleaseFetchPhase = "manifest" | "download";

interface ContentRangeInfo {
  start: number;
  end: number;
  total: number | null;
}

function parseContentRange(header: string | null): ContentRangeInfo | null {
  if (!header) return null;
  const match = /^bytes\s+(\d+)-(\d+)\/(\d+|\*)$/i.exec(header.trim());
  if (!match) return null;
  const start = Number.parseInt(match[1]!, 10);
  const end = Number.parseInt(match[2]!, 10);
  const total = match[3] === "*" ? null : Number.parseInt(match[3]!, 10);
  if (
    !Number.isFinite(start) ||
    !Number.isFinite(end) ||
    end < start ||
    (total !== null && (!Number.isFinite(total) || total <= end))
  ) {
    return null;
  }
  return { start, end, total };
}

function isRetryableHttpStatus(status: number): boolean {
  return (
    status === 408 ||
    status === 429 ||
    status === 500 ||
    status === 502 ||
    status === 503 ||
    status === 504
  );
}

function fileSizeOrZero(filePath: string): number {
  try {
    const st = statSync(filePath);
    return st.isFile() && st.size > 0 ? st.size : 0;
  } catch {
    return 0;
  }
}

async function closeWriteStream(
  sink: ReturnType<typeof createWriteStream>,
  graceful: boolean,
): Promise<void> {
  if (sink.closed) return;
  const closed = new Promise<void>((resolve) => {
    if (sink.closed) {
      resolve();
      return;
    }
    sink.once("close", () => resolve());
  });
  if (graceful && !sink.destroyed) {
    await new Promise<void>((resolve, reject) => {
      sink.end((err?: Error | null) => (err ? reject(err) : resolve()));
    }).catch(() => {
      if (!sink.closed) sink.destroy();
    });
  } else if (!sink.destroyed) {
    sink.destroy();
  }
  await closed;
}

async function sleepWithSignal(
  ms: number,
  signal?: AbortSignal,
): Promise<void> {
  if (signal?.aborted) {
    throw new AgyUnavailable("Installing Antigravity was cancelled", {
      cancelled: true,
    });
  }
  if (ms <= 0) return;
  await new Promise<void>((resolve, reject) => {
    const onAbort = () => {
      clearTimeout(timer);
      reject(
        new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        }),
      );
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    timer.unref?.();
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

function computeBackoffDelay(
  failureCount: number,
  baseMs: number,
  maxMs: number,
): number {
  if (baseMs <= 0) return 0;
  const exp = Math.min(maxMs, baseMs * 2 ** Math.max(0, failureCount - 1));
  const jitter = 0.8 + Math.random() * 0.4;
  return Math.max(0, Math.round(exp * jitter));
}

class RetryableDownloadError extends Error {
  readonly unavailable: AgyUnavailable;
  constructor(unavailable: AgyUnavailable) {
    super(unavailable.message);
    this.name = "RetryableDownloadError";
    this.unavailable = unavailable;
  }
}

function parseIpv4Bytes(text: string): number[] | null {
  const parts = text.split(".");
  if (parts.length !== 4) return null;
  const out: number[] = [];
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part)) return null;
    const n = Number(part);
    if (n < 0 || n > 255) return null;
    out.push(n);
  }
  return out;
}

function parseIpv6Bytes(raw: string): number[] | null {
  if (!raw.includes(":")) return null;
  const text = raw.replace(/^\[|\]$/g, "").toLowerCase();
  const doubleColon = text.indexOf("::");
  if (doubleColon !== -1 && text.indexOf("::", doubleColon + 2) !== -1) {
    return null;
  }
  const parseSide = (side: string): number[] | null => {
    if (!side) return [];
    const tokens = side.split(":");
    const groups: number[] = [];
    for (let i = 0; i < tokens.length; i++) {
      const tok = tokens[i]!;
      if (tok.includes(".")) {
        if (i !== tokens.length - 1) return null;
        const v4 = parseIpv4Bytes(tok);
        if (!v4) return null;
        groups.push((v4[0]! << 8) | v4[1]!, (v4[2]! << 8) | v4[3]!);
      } else {
        if (!/^[0-9a-f]{1,4}$/.test(tok)) return null;
        groups.push(Number.parseInt(tok, 16));
      }
    }
    return groups;
  };
  let groups: number[];
  if (doubleColon !== -1) {
    const left = parseSide(text.slice(0, doubleColon));
    const right = parseSide(text.slice(doubleColon + 2));
    if (!left || !right) return null;
    const missing = 8 - (left.length + right.length);
    if (missing < 1) return null;
    groups = [...left, ...new Array<number>(missing).fill(0), ...right];
  } else {
    const full = parseSide(text);
    if (!full || full.length !== 8) return null;
    groups = full;
  }
  const bytes: number[] = [];
  for (const g of groups) {
    bytes.push((g >> 8) & 0xff, g & 0xff);
  }
  return bytes;
}

function parseIpBytes(text: string): number[] | null {
  return text.includes(":") ? parseIpv6Bytes(text) : parseIpv4Bytes(text);
}

function hostInCidr(host: string, cidr: string): boolean {
  const slash = cidr.indexOf("/");
  if (slash < 0) return false;
  const prefix = parseIpBytes(cidr.slice(0, slash));
  const bits = Number.parseInt(cidr.slice(slash + 1), 10);
  const address = parseIpBytes(host);
  if (!prefix || !address || prefix.length !== address.length) return false;
  if (!Number.isInteger(bits) || bits < 0 || bits > prefix.length * 8) {
    return false;
  }
  for (let bit = 0; bit < bits; bit++) {
    const mask = 0x80 >> (bit % 8);
    const idx = bit >> 3;
    if ((prefix[idx]! & mask) !== (address[idx]! & mask)) return false;
  }
  return true;
}

function matchesNoProxyEntry(host: string, entry: string): boolean {
  let pattern = entry.trim().toLowerCase();
  if (!pattern) return false;
  if (pattern === "*") return true;
  if (pattern.includes("/")) return hostInCidr(host, pattern);
  if (pattern.startsWith("[") && pattern.includes("]")) {
    pattern = pattern.slice(1, pattern.indexOf("]"));
  } else if (pattern.split(":").length === 2) {
    pattern = pattern.slice(0, pattern.indexOf(":"));
  }
  if (pattern.startsWith("*.")) pattern = pattern.slice(1);
  if (pattern.includes("*")) {
    const escaped = pattern
      .split("*")
      .map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
      .join(".*");
    return new RegExp(`^${escaped}$`).test(host);
  }
  if (pattern.startsWith(".")) {
    return host.endsWith(pattern) || host === pattern.slice(1);
  }
  return host === pattern || host.endsWith(`.${pattern}`);
}

function shouldBypassProxy(hostname: string, noProxyRaw?: string): boolean {
  let host = hostname.trim().toLowerCase();
  if (host.startsWith("[") && host.endsWith("]")) {
    host = host.slice(1, -1);
  }
  if (
    !host ||
    host === "localhost" ||
    host === "::1" ||
    host === "127.0.0.1" ||
    host.startsWith("127.")
  ) {
    return true;
  }
  if (!noProxyRaw) return false;
  for (const entry of noProxyRaw.split(",")) {
    if (matchesNoProxyEntry(host, entry)) return true;
  }
  return false;
}

/**
 * Resolves an HTTP(S) proxy URL from environment variables. When `targetUrl` is
 * supplied, honors loopback bypass, `NO_PROXY` / `no_proxy`, and selects the
 * protocol-appropriate proxy (`HTTP_PROXY` for `http:`, `HTTPS_PROXY` for `https:`).
 */
export function resolveProxyUrl(
  environment: Record<string, string | undefined>,
  targetUrl?: string,
): string | undefined {
  const first = (keys: readonly string[]): string | undefined => {
    for (const key of keys) {
      const value = environment[key]?.trim();
      if (value) return value;
    }
    return undefined;
  };
  let scheme: string | null = null;
  if (targetUrl) {
    try {
      const parsedTarget = new URL(targetUrl);
      const noProxy = first(["NO_PROXY", "no_proxy"]);
      if (shouldBypassProxy(parsedTarget.hostname, noProxy)) {
        return undefined;
      }
      scheme = parsedTarget.protocol.toLowerCase();
    } catch {
      return undefined;
    }
  }
  const httpsProxy = first(["HTTPS_PROXY", "https_proxy"]);
  const httpProxy = first(["HTTP_PROXY", "http_proxy"]);
  const allProxy = first(["ALL_PROXY", "all_proxy"]);
  let candidate: string | undefined;
  if (scheme === "http:" || scheme === "ws:") {
    candidate = httpProxy ?? allProxy;
  } else if (scheme === "https:" || scheme === "wss:") {
    candidate = httpsProxy ?? httpProxy ?? allProxy;
  } else if (scheme !== null) {
    return undefined;
  } else {
    candidate = httpsProxy ?? httpProxy ?? allProxy;
  }
  if (!candidate) return undefined;
  const withScheme = candidate.includes("://") ? candidate : `http://${candidate}`;
  try {
    const parsed = new URL(withScheme);
    if (!parsed.host) return undefined;
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
      return undefined;
    }
    return withScheme;
  } catch {
    return undefined;
  }
}

const MAX_REDIRECTS = 5;

function isRedirectStatus(status: number): boolean {
  return (
    status === 301 ||
    status === 302 ||
    status === 303 ||
    status === 307 ||
    status === 308
  );
}

/**
 * Fetches Antigravity CLI release manifests and downloads native builds with
 * strict URL prefix allowlist checks and streaming SHA-512 verification.
 */
export class AgyRelease {
  readonly feed: string;
  readonly downloadsPrefix: string;
  readonly allowedPrefixes: readonly string[];
  readonly probeTimeoutMs?: number;
  private readonly fetchFn: FetchLike;
  private readonly proxyUrl?: string;
  private readonly proxyEnv?: Record<string, string | undefined>;
  private readonly downloadMaxRetries?: number;
  private readonly downloadRetryBaseDelayMs?: number;
  private readonly downloadRetryMaxDelayMs?: number;
  private readonly downloadIdleTimeoutMs?: number;

  constructor(options?: AgyReleaseOptions) {
    this.feed = (options?.feed ?? DEFAULT_RELEASE_FEED).replace(/\/+$/, "");
    this.downloadsPrefix = options?.downloadsPrefix ?? DEFAULT_DOWNLOADS_PREFIX;
    this.allowedPrefixes =
      options?.allowedPrefixes && options.allowedPrefixes.length > 0
        ? [...options.allowedPrefixes]
        : [this.downloadsPrefix];
    this.probeTimeoutMs = options?.probeTimeoutMs;
    this.fetchFn = options?.fetchFn ?? ((input, init) => fetch(input, init));
    this.proxyUrl = options?.proxyUrl;
    this.proxyEnv = options?.proxyEnv;
    this.downloadMaxRetries = options?.downloadMaxRetries;
    this.downloadRetryBaseDelayMs = options?.downloadRetryBaseDelayMs;
    this.downloadRetryMaxDelayMs = options?.downloadRetryMaxDelayMs;
    this.downloadIdleTimeoutMs = options?.downloadIdleTimeoutMs;
  }

  manifestUrl(target: string): string {
    return `${this.feed}/${target}.json`;
  }

  manifestAllowedPrefix(): string {
    return `${this.feed}/`;
  }

  /** Fetches the latest {@link AgyBuild} for `target` (e.g. `linux_amd64`). */
  async latest(
    target: string,
    opts?: { signal?: AbortSignal; probeTimeoutMs?: number },
  ): Promise<AgyBuild> {
    if (!target || /[/\\]/.test(target) || target === "." || target === "..") {
      throw new AgyUnavailable(`Invalid Antigravity target: ${target}`);
    }
    const url = this.manifestUrl(target);
    const timeoutMs = opts?.probeTimeoutMs ?? this.probeTimeoutMs;
    const response = await this.fetchWithTimeout(url, {
      phase: "manifest",
      signal: opts?.signal,
      timeoutMs,
      allowedPrefixes: [this.manifestAllowedPrefix()],
      allowSameOriginRedirect: true,
    });
    if (response.status !== 200) {
      throw new AgyUnavailable(
        `Antigravity’s release feed answered ${response.status}`,
      );
    }
    let text: string;
    try {
      text = await this.withDeadline(
        response.text(),
        timeoutMs,
        opts?.signal,
      );
    } catch (error) {
      throw this.classifyNetworkError(error, opts?.signal, "manifest");
    }
    return parseReleaseManifest(text, target, this.allowedPrefixes);
  }

  /**
   * Downloads `build` to `destPath` with HTTP `Range` resumption, exponential
   * backoff retries, stream idle-timeout detection, and SHA-512 verification.
   *
   * Reports `(received, total)` (`total` is `-1` when unknown). Keeps any
   * partial file at `destPath` on transient network failure so a subsequent
   * attempt can resume, and deletes `destPath` on cancellation or checksum
   * mismatch.
   */
  async download(
    build: AgyBuild,
    destPath: string,
    opts?: AgyDownloadOptions,
  ): Promise<void> {
    if (!isAllowedDownloadUrl(build.url, this.allowedPrefixes)) {
      throw new AgyUnavailable("Antigravity’s release feed said nothing", {
        invalidFeed: true,
      });
    }
    if (!AGY_SHA512_PATTERN.test(build.sha512)) {
      throw new AgyUnavailable("Antigravity’s release feed said nothing", {
        invalidFeed: true,
      });
    }
    if (opts?.signal?.aborted) {
      throw new AgyUnavailable("Installing Antigravity was cancelled", {
        cancelled: true,
      });
    }

    await mkdir(path.dirname(destPath), { recursive: true });
    const timeoutMs = opts?.probeTimeoutMs ?? this.probeTimeoutMs;
    const maxRetries = Math.max(
      0,
      opts?.maxRetries ??
        this.downloadMaxRetries ??
        DEFAULT_DOWNLOAD_MAX_RETRIES,
    );
    const retryBaseDelayMs = Math.max(
      0,
      opts?.retryBaseDelayMs ??
        this.downloadRetryBaseDelayMs ??
        DEFAULT_DOWNLOAD_RETRY_BASE_MS,
    );
    const retryMaxDelayMs = Math.max(
      retryBaseDelayMs,
      opts?.retryMaxDelayMs ??
        this.downloadRetryMaxDelayMs ??
        DEFAULT_DOWNLOAD_RETRY_MAX_MS,
    );
    const idleTimeoutMs =
      opts?.idleTimeoutMs ??
      this.downloadIdleTimeoutMs ??
      DEFAULT_DOWNLOAD_IDLE_TIMEOUT_MS;
    const failFastBeforeFirstByte = opts?.failFastBeforeFirstByte === true;
    const maxSegments = 64;

    let usedPreexistingPart = fileSizeOrZero(destPath) > 0;
    let restartedAfterReset = false;
    let everReceivedBytes = false;
    let etag: string | null = null;
    let knownTotal = -1;
    let consecutiveFailures = 0;
    let segments = 0;

    while (true) {
      if (opts?.signal?.aborted) {
        await unlinkQuietly(destPath);
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        });
      }

      const existingSize = fileSizeOrZero(destPath);
      const headers: Record<string, string> = {};
      if (existingSize > 0) {
        headers.Range = `bytes=${existingSize}-`;
        if (etag && !etag.startsWith("W/")) {
          headers["If-Range"] = etag;
        }
      }

      const attemptController = new AbortController();
      const onUserAbort = () => attemptController.abort();
      opts?.signal?.addEventListener("abort", onUserAbort, { once: true });

      let attemptBytes = 0;
      let idleTimedOut = false;
      try {
        const response = await this.fetchWithTimeout(build.url, {
          phase: "download",
          signal: opts?.signal,
          attemptController,
          timeoutMs,
          allowedPrefixes: this.allowedPrefixes,
          headers,
        });

        if (opts?.signal?.aborted) {
          try {
            await response.body?.cancel();
          } catch {
            // Ignore cancel errors.
          }
          await unlinkQuietly(destPath);
          throw new AgyUnavailable("Installing Antigravity was cancelled", {
            cancelled: true,
          });
        }

        if (response.status === 416 && existingSize > 0) {
          try {
            await response.body?.cancel();
          } catch {
            // Ignore cancel errors.
          }
          if (await verifySha512(destPath, build.sha512)) {
            opts?.onProgress?.(
              existingSize,
              knownTotal > 0 ? knownTotal : existingSize,
            );
            return;
          }
          await unlinkQuietly(destPath);
          etag = null;
          knownTotal = -1;
          usedPreexistingPart = false;
          if (!restartedAfterReset) {
            restartedAfterReset = true;
            consecutiveFailures = 0;
            continue;
          }
          throw new AgyUnavailable(
            "Antigravity could not be downloaded (416)",
          );
        }

        if (isRetryableHttpStatus(response.status)) {
          try {
            await response.body?.cancel();
          } catch {
            // Ignore cancel errors.
          }
          throw new RetryableDownloadError(
            new AgyUnavailable(
              `Antigravity could not be downloaded (${response.status})`,
            ),
          );
        }

        let appendMode = false;
        let expectedSegmentBytes = -1;
        if (response.status === 206 && existingSize > 0) {
          const range = parseContentRange(response.headers.get("content-range"));
          if (!range || range.start !== existingSize) {
            try {
              await response.body?.cancel();
            } catch {
              // Ignore cancel errors.
            }
            await unlinkQuietly(destPath);
            etag = null;
            knownTotal = -1;
            usedPreexistingPart = false;
            if (!restartedAfterReset) {
              restartedAfterReset = true;
              consecutiveFailures = 0;
              continue;
            }
            throw new AgyUnavailable(
              "Antigravity download returned an invalid byte range",
            );
          }
          appendMode = true;
          expectedSegmentBytes = range.end - range.start + 1;
          if (range.total !== null) {
            knownTotal = range.total;
          }
        } else if (response.status === 200) {
          appendMode = false;
          usedPreexistingPart = false;
          const rawLength = response.headers.get("content-length");
          const parsedLength = rawLength ? Number.parseInt(rawLength, 10) : -1;
          if (Number.isFinite(parsedLength) && parsedLength >= 0) {
            expectedSegmentBytes = parsedLength;
            knownTotal = parsedLength;
          } else {
            expectedSegmentBytes = -1;
          }
        } else {
          try {
            await response.body?.cancel();
          } catch {
            // Ignore cancel errors.
          }
          throw new AgyUnavailable(
            `Antigravity could not be downloaded (${response.status})`,
          );
        }

        const respEtag = response.headers.get("etag")?.trim();
        if (respEtag) {
          etag = respEtag;
        }

        let received = appendMode ? existingSize : 0;
        const total = knownTotal;
        if (appendMode && received > 0) {
          opts?.onProgress?.(received, total);
        }

        const hasher = appendMode ? null : createHash("sha512");
        const sink = createWriteStream(destPath, {
          flags: appendMode ? "a" : "w",
        });
        let sinkFailed = false;
        const sinkError = new Promise<never>((_, reject) => {
          sink.once("error", (err) => {
            sinkFailed = true;
            reject(err);
          });
        });
        sinkError.catch(() => {});
        const onSinkAbort = () => {
          sink.destroy(new Error("aborted"));
        };
        opts?.signal?.addEventListener("abort", onSinkAbort, { once: true });

        let readError: unknown = null;
        try {
          if (response.body) {
            const reader = response.body.getReader();
            let streamEnded = false;
            try {
              while (true) {
                if (opts?.signal?.aborted) {
                  throw new AgyUnavailable(
                    "Installing Antigravity was cancelled",
                    { cancelled: true },
                  );
                }
                let idleTimer: ReturnType<typeof setTimeout> | undefined;
                let chunk: ReadableStreamReadResult<Uint8Array>;
                try {
                  if (idleTimeoutMs > 0) {
                    const idlePromise = new Promise<never>((_, reject) => {
                      idleTimer = setTimeout(() => {
                        idleTimedOut = true;
                        attemptController.abort();
                        reject(new Error("Download stream stalled"));
                      }, idleTimeoutMs);
                      idleTimer.unref?.();
                    });
                    chunk = await Promise.race([
                      reader.read(),
                      sinkError,
                      idlePromise,
                    ]);
                  } else {
                    chunk = await Promise.race([reader.read(), sinkError]);
                  }
                } finally {
                  if (idleTimer !== undefined) clearTimeout(idleTimer);
                }
                if (chunk.done) {
                  streamEnded = true;
                  break;
                }
                const value = chunk.value;
                if (!value || value.byteLength === 0) continue;
                hasher?.update(value);
                const ok = sink.write(value);
                if (!ok) {
                  await Promise.race([
                    new Promise<void>((resolve) => sink.once("drain", resolve)),
                    sinkError,
                  ]);
                }
                attemptBytes += value.byteLength;
                everReceivedBytes = true;
                received += value.byteLength;
                opts?.onProgress?.(received, total);
              }
            } finally {
              if (!streamEnded) {
                await reader.cancel().catch(() => {});
              }
              reader.releaseLock();
            }
          }
        } catch (err) {
          readError = err;
        } finally {
          opts?.signal?.removeEventListener("abort", onSinkAbort);
          const gracefulFlush = !sinkFailed && !opts?.signal?.aborted;
          await closeWriteStream(sink, gracefulFlush);
        }

        if (opts?.signal?.aborted) {
          await unlinkQuietly(destPath);
          throw new AgyUnavailable("Installing Antigravity was cancelled", {
            cancelled: true,
            cause: readError ?? undefined,
          });
        }

        if (readError !== null) {
          if (sinkFailed) {
            await unlinkQuietly(destPath);
            throw new AgyUnavailable("Antigravity could not be written to disk", {
              detail:
                readError instanceof Error
                  ? readError.message
                  : String(readError),
              cause: readError,
            });
          }
          if (idleTimedOut) {
            throw new RetryableDownloadError(
              new AgyUnavailable("Antigravity download timed out", {
                detail: `No data received for ${Math.round(idleTimeoutMs / 1000)}s`,
                cause: readError,
              }),
            );
          }
          throw new RetryableDownloadError(
            this.classifyNetworkError(readError, opts?.signal, "download"),
          );
        }

        const truncatedSegment =
          expectedSegmentBytes >= 0 && attemptBytes < expectedSegmentBytes;
        const incompleteTotal = knownTotal > 0 && received < knownTotal;
        if (truncatedSegment || incompleteTotal) {
          throw new RetryableDownloadError(
            new AgyUnavailable("Antigravity download was interrupted", {
              detail:
                knownTotal > 0
                  ? `Received ${received} of ${knownTotal} bytes`
                  : `Received ${attemptBytes} of ${expectedSegmentBytes} bytes`,
            }),
          );
        }

        const matched =
          hasher !== null
            ? hasher.digest("hex").toLowerCase() === build.sha512.toLowerCase()
            : await verifySha512(destPath, build.sha512);
        if (!matched) {
          await unlinkQuietly(destPath);
          if (usedPreexistingPart && !restartedAfterReset) {
            restartedAfterReset = true;
            usedPreexistingPart = false;
            etag = null;
            knownTotal = -1;
            consecutiveFailures = 0;
            continue;
          }
          throw new AgyUnavailable(
            "Antigravity’s download did not match its checksum",
            { checksumMismatch: true },
          );
        }
        return;
      } catch (error) {
        if (opts?.signal?.aborted) {
          await unlinkQuietly(destPath);
          throw new AgyUnavailable("Installing Antigravity was cancelled", {
            cancelled: true,
            cause: error,
          });
        }

        let retryable: AgyUnavailable | null = null;
        if (error instanceof RetryableDownloadError) {
          retryable = error.unavailable;
        } else if (error instanceof AgyUnavailable) {
          if (error.cancelled || error.checksumMismatch || error.invalidFeed) {
            if (error.cancelled || error.checksumMismatch) {
              await unlinkQuietly(destPath);
            }
            throw error;
          }
          // Network/timeout errors raised inside fetchWithTimeout are retryable.
          const msg = error.message.toLowerCase();
          if (
            msg.includes("timed out") ||
            msg.includes("interrupted") ||
            msg.includes("could not be reached")
          ) {
            retryable = error;
          } else {
            throw error;
          }
        } else {
          retryable = this.classifyNetworkError(error, opts?.signal, "download");
        }

        if (
          failFastBeforeFirstByte &&
          !everReceivedBytes &&
          !usedPreexistingPart
        ) {
          throw retryable;
        }

        if (attemptBytes > 0) {
          segments++;
          consecutiveFailures = 0;
          if (segments >= maxSegments) {
            throw retryable;
          }
          const shortDelay = Math.min(retryBaseDelayMs, 500);
          await sleepWithSignal(shortDelay, opts?.signal);
          continue;
        }

        consecutiveFailures++;
        if (consecutiveFailures > maxRetries) {
          throw retryable;
        }
        const delayMs = computeBackoffDelay(
          consecutiveFailures,
          retryBaseDelayMs,
          retryMaxDelayMs,
        );
        await sleepWithSignal(delayMs, opts?.signal);
      } finally {
        opts?.signal?.removeEventListener("abort", onUserAbort);
      }
    }
  }

  private async fetchWithTimeout(
    url: string,
    opts: {
      phase: ReleaseFetchPhase;
      signal?: AbortSignal;
      attemptController?: AbortController;
      timeoutMs?: number;
      allowedPrefixes: readonly string[];
      allowSameOriginRedirect?: boolean;
      headers?: Record<string, string>;
    },
  ): Promise<Response> {
    let current = url;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      if (opts.signal?.aborted) {
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        });
      }
      const controller = opts.attemptController ?? new AbortController();
      let timedOut = false;
      let timer: ReturnType<typeof setTimeout> | undefined;
      const onAbort = () => controller.abort();
      if (!opts.attemptController) {
        opts.signal?.addEventListener("abort", onAbort, { once: true });
      }
      if (opts.timeoutMs !== undefined && opts.timeoutMs > 0) {
        timer = setTimeout(() => {
          timedOut = true;
          controller.abort();
        }, opts.timeoutMs);
        timer.unref?.();
      }

      let response: Response;
      try {
        const init: RequestInit & { proxy?: string } = {
          method: "GET",
          redirect: "manual",
          signal: controller.signal,
          ...(opts.headers && Object.keys(opts.headers).length > 0
            ? { headers: opts.headers }
            : {}),
        };
        const proxy = this.proxyEnv
          ? resolveProxyUrl(this.proxyEnv, current)
          : this.proxyUrl;
        if (proxy) {
          init.proxy = proxy;
        }
        response = await this.fetchFn(current, init);
      } catch (error) {
        if (timedOut) {
          throw new AgyUnavailable(
            opts.phase === "download"
              ? "Antigravity download timed out"
              : "Antigravity’s release feed timed out",
            { cause: error },
          );
        }
        throw this.classifyNetworkError(error, opts.signal, opts.phase);
      } finally {
        if (timer !== undefined) clearTimeout(timer);
        if (!opts.attemptController) {
          opts.signal?.removeEventListener("abort", onAbort);
        }
      }

      if (!isRedirectStatus(response.status)) {
        return response;
      }

      const location = response.headers.get("location");
      try {
        await response.body?.cancel();
      } catch {
        // Ignore body cancel errors.
      }
      if (!location || hop === MAX_REDIRECTS) {
        throw new AgyUnavailable(
          opts.phase === "download"
            ? `Antigravity could not be downloaded (${response.status})`
            : `Antigravity’s release feed answered ${response.status}`,
        );
      }
      let nextUrl: string;
      try {
        nextUrl = new URL(location, current).toString();
      } catch {
        throw new AgyUnavailable("Antigravity’s release feed said nothing", {
          invalidFeed: true,
        });
      }
      const allowed =
        isAllowedDownloadUrl(nextUrl, opts.allowedPrefixes) ||
        (opts.allowSameOriginRedirect === true &&
          new URL(nextUrl).origin === new URL(current).origin &&
          !nextUrl.includes(".."));
      if (!allowed) {
        throw new AgyUnavailable("Antigravity’s release feed said nothing", {
          invalidFeed: true,
        });
      }
      current = nextUrl;
    }
    throw new AgyUnavailable(
      opts.phase === "download"
        ? "Antigravity download was interrupted"
        : "Antigravity’s release feed could not be reached",
    );
  }

  private async withDeadline<T>(
    promise: Promise<T>,
    timeoutMs: number | undefined,
    signal?: AbortSignal,
  ): Promise<T> {
    if ((timeoutMs === undefined || timeoutMs <= 0) && !signal) {
      return promise;
    }
    let timer: ReturnType<typeof setTimeout> | undefined;
    let onAbort: (() => void) | undefined;
    try {
      return await Promise.race([
        promise,
        new Promise<never>((_, reject) => {
          if (signal?.aborted) {
            reject(
              new AgyUnavailable("Installing Antigravity was cancelled", {
                cancelled: true,
              }),
            );
            return;
          }
          if (signal) {
            onAbort = () =>
              reject(
                new AgyUnavailable("Installing Antigravity was cancelled", {
                  cancelled: true,
                }),
              );
            signal.addEventListener("abort", onAbort, { once: true });
          }
          if (timeoutMs !== undefined && timeoutMs > 0) {
            timer = setTimeout(() => {
              reject(
                new AgyUnavailable("Antigravity’s release feed timed out"),
              );
            }, timeoutMs);
            timer.unref?.();
          }
        }),
      ]);
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      if (signal && onAbort) signal.removeEventListener("abort", onAbort);
    }
  }

  private classifyNetworkError(
    error: unknown,
    signal?: AbortSignal,
    phase: ReleaseFetchPhase = "manifest",
  ): AgyUnavailable {
    if (error instanceof AgyUnavailable) return error;
    if (signal?.aborted) {
      return new AgyUnavailable("Installing Antigravity was cancelled", {
        cancelled: true,
        cause: error,
      });
    }
    if (error instanceof Error && error.name === "TimeoutError") {
      return new AgyUnavailable(
        phase === "download"
          ? "Antigravity download timed out"
          : "Antigravity’s release feed timed out",
        { cause: error },
      );
    }
    return new AgyUnavailable(
      phase === "download"
        ? "Antigravity download was interrupted"
        : "Antigravity’s release feed could not be reached",
      {
        detail: error instanceof Error ? error.message : String(error),
        cause: error,
      },
    );
  }
}

/** Streaming SHA-512 verification of a file against a 128-char hex digest. */
export async function verifySha512(
  filePath: string,
  expectedSha512: string,
): Promise<boolean> {
  const expected = expectedSha512.trim().toLowerCase();
  if (!AGY_SHA512_PATTERN.test(expected)) return false;
  if (!existsSync(filePath)) return false;
  try {
    const hash = createHash("sha512");
    await new Promise<void>((resolve, reject) => {
      const stream = createReadStream(filePath);
      stream.on("data", (chunk) => hash.update(chunk));
      stream.once("error", reject);
      stream.once("end", resolve);
    });
    return hash.digest("hex").toLowerCase() === expected;
  } catch {
    return false;
  }
}

function isPathInside(parentDir: string, candidate: string): boolean {
  const resolvedParent = path.resolve(parentDir);
  const resolvedCandidate = path.resolve(candidate);
  if (resolvedCandidate === resolvedParent) return true;
  const prefix = resolvedParent.endsWith(path.sep)
    ? resolvedParent
    : `${resolvedParent}${path.sep}`;
  return resolvedCandidate.startsWith(prefix);
}

function isSafeArchiveEntry(entry: string, destDir: string): boolean {
  const trimmed = entry.replace(/\r$/, "");
  if (trimmed.length === 0) return true;
  if (trimmed.includes("\0")) return false;
  if (trimmed.startsWith("/") || trimmed.startsWith("\\")) return false;
  if (/^[A-Za-z]:/.test(trimmed)) return false;
  const parts = trimmed.split(/[/\\]+/);
  if (parts.some((segment) => segment === "..")) return false;
  return isPathInside(destDir, path.resolve(destDir, trimmed));
}

function assertNoEscapingSymlinks(rootDir: string): void {
  const realRoot = realpathSync(rootDir);
  const walk = (dir: string) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      const st = lstatSync(full);
      if (st.isSymbolicLink()) {
        const target = readlinkSync(full);
        const resolved = path.isAbsolute(target)
          ? path.resolve(target)
          : path.resolve(path.dirname(full), target);
        if (!isPathInside(rootDir, resolved) && !isPathInside(realRoot, resolved)) {
          throw new AgyUnavailable("Antigravity archive contains an unsafe symlink");
        }
        try {
          const realTarget = realpathSync(full);
          if (!isPathInside(realRoot, realTarget)) {
            throw new AgyUnavailable("Antigravity archive contains an unsafe symlink");
          }
        } catch (error) {
          if (error instanceof AgyUnavailable) throw error;
          // Dangling symlink pointing inside rootDir is already checked above; reject dangling to be safe.
          throw new AgyUnavailable("Antigravity archive contains an unsafe symlink");
        }
      } else if (st.isDirectory()) {
        walk(full);
      }
    }
  };
  walk(rootDir);
}

async function runSimpleCommand(
  cmd: string[],
  timeoutMs = 60_000,
): Promise<{ exitCode: number; stdout: string; stderr: string }> {
  const proc = spawnProcessTree(cmd, {
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
    windowsHide: true,
  });
  let timer: ReturnType<typeof setTimeout> | undefined;
  let timedOut = false;
  if (timeoutMs > 0) {
    timer = setTimeout(() => {
      timedOut = true;
      killProcessTreeBestEffort(proc, { signal: "SIGKILL" });
    }, timeoutMs);
    timer.unref?.();
  }
  try {
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]);
    if (timedOut) {
      throw new Error(`Command timed out: ${cmd[0]}`);
    }
    return { exitCode, stdout, stderr };
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

async function runVersionCommand(
  executable: string,
  environment: Record<string, string>,
  timeoutMs = 5_000,
): Promise<string | null> {
  try {
    const proc = spawnProcessTree([executable, "--version"], {
      env: { ...environment, AGY_CLI_DISABLE_AUTO_UPDATE: "true" },
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      windowsHide: true,
    });
    let timer: ReturnType<typeof setTimeout> | undefined;
    let timedOut = false;
    timer = setTimeout(() => {
      timedOut = true;
      killProcessTreeBestEffort(proc, { signal: "SIGKILL" });
    }, timeoutMs);
    timer.unref?.();
    try {
      const [stdout, stderr] = await Promise.all([
        new Response(proc.stdout).text(),
        new Response(proc.stderr).text(),
        proc.exited,
      ]);
      if (timedOut) return null;
      const match = /\b(\d+\.\d+\.\d+)\b/.exec(`${stdout}\n${stderr}`);
      return match ? match[1] ?? null : null;
    } finally {
      clearTimeout(timer);
    }
  } catch {
    return null;
  }
}

export interface ManagedAgyOptions {
  platform?: string;
  /** Override candidate paths for system-installed `antigravity`/`agy` (tests). */
  systemCandidates?: (environment: Record<string, string>) => string[];
}

function isSafeVersionSegment(version: string): boolean {
  if (!version || version === "." || version === "..") return false;
  if (version.startsWith("-")) return false;
  if (/[/\\\0]/.test(version)) return false;
  return true;
}

/**
 * Manages BaoCode's private installation of `agy` under `root`:
 * - `<root>/bin/<version>/antigravity[.exe]`
 * - `<root>/bin/current` (active version string)
 * - `<root>/home` (`--gemini-dir`)
 * - `<root>/home/antigravity-cli/brain` (`brainDir`)
 */
export class ManagedAgy {
  readonly root: string;
  readonly platform: string;
  private readonly systemCandidatesOverride?: (
    environment: Record<string, string>,
  ) => string[];

  private static cachedWslDrives: string[] | null = null;

  constructor(root: string, options?: ManagedAgyOptions) {
    this.root = root;
    this.platform = options?.platform ?? process.platform;
    this.systemCandidatesOverride = options?.systemCandidates;
  }

  get home(): string {
    return path.join(this.root, "home");
  }

  get binDir(): string {
    return path.join(this.root, "bin");
  }

  get brainDir(): string {
    return path.join(this.home, "antigravity-cli", "brain");
  }

  get currentFile(): string {
    return path.join(this.binDir, "current");
  }

  private get isWindows(): boolean {
    return isWindowsPlatform(this.platform);
  }

  private get exe(): string {
    return this.isWindows ? ".exe" : "";
  }

  executableOf(version: string): string {
    return path.join(this.binDir, version, `antigravity${this.exe}`);
  }

  /** Installed managed version, or `null` when none is installed. */
  async version(): Promise<string | null> {
    try {
      const v = (await readFile(this.currentFile, "utf8")).trim();
      if (!isSafeVersionSegment(v) || !existsSync(this.executableOf(v))) {
        return null;
      }
      return v;
    } catch {
      return null;
    }
  }

  /** Synchronous variant of {@link version}. */
  versionSync(): string | null {
    try {
      const v = readFileSync(this.currentFile, "utf8").trim();
      if (!isSafeVersionSegment(v) || !existsSync(this.executableOf(v))) {
        return null;
      }
      return v;
    } catch {
      return null;
    }
  }

  /** Path to the active managed binary; throws {@link AgyUnavailable} when absent. */
  async executable(): Promise<string> {
    const v = await this.version();
    if (v === null) {
      throw new AgyUnavailable("Antigravity is not installed", {
        notInstalled: true,
      });
    }
    return this.executableOf(v);
  }

  /**
   * Locates a user-installed `antigravity` or `agy` binary outside `binDir`.
   * Returns `null` when none exists or `BAOCODE_AGY_IGNORE_SYSTEM=1`.
   */
  locateSystem(environment: Record<string, string>): string | null {
    if (environment.BAOCODE_AGY_IGNORE_SYSTEM === "1") return null;
    const managedPrefix = realOrNormalized(this.binDir);
    const candidates = this.systemCandidatesOverride
      ? this.systemCandidatesOverride(environment)
      : defaultSystemCandidates(environment, this.platform);
    const seen = new Set<string>();
    const sep = this.isWindows ? "\\" : "/";
    for (const candidate of candidates) {
      if (!existsSync(candidate)) continue;
      if (!isRunnableFile(candidate, this.isWindows)) continue;
      const resolved = realOrNormalized(candidate);
      if (isLinuxPlatform(this.platform) && ManagedAgy.isOnWslWindowsDrive(resolved)) {
        continue;
      }
      if (
        resolved === managedPrefix ||
        resolved.startsWith(`${managedPrefix}${sep}`) ||
        resolved.startsWith(`${managedPrefix}${path.sep}`)
      ) {
        continue;
      }
      if (!seen.has(resolved)) {
        seen.add(resolved);
        return candidate;
      }
    }
    return null;
  }

  private static isOnWslWindowsDrive(filePath: string): boolean {
    if (ManagedAgy.cachedWslDrives === null) {
      try {
        const mounts = readFileSync("/proc/mounts", "utf8");
        const drives: string[] = [];
        for (const line of mounts.split("\n")) {
          const parts = line.split(" ");
          if (parts.length >= 4) {
            const at = parts[1]!;
            const type = parts[2]!;
            const options = parts[3]!;
            if (type === "drvfs" || options.includes("aname=drvfs")) {
              drives.push(at);
            }
          }
        }
        ManagedAgy.cachedWslDrives = drives;
      } catch {
        ManagedAgy.cachedWslDrives = [];
      }
    }
    for (const drive of ManagedAgy.cachedWslDrives) {
      if (filePath === drive || filePath.startsWith(`${drive}/`)) return true;
    }
    return false;
  }

  /** Resolves system-installed binary first, falling back to managed binary. */
  async resolveExecutable(environment: Record<string, string>): Promise<string> {
    const system = this.locateSystem(environment);
    if (system !== null) return system;
    return this.executable();
  }

  /** Resolves version of system binary (or `'system'`) or managed binary. */
  async resolvedVersion(
    environment: Record<string, string>,
  ): Promise<string | null> {
    const system = this.locateSystem(environment);
    if (system !== null) {
      const parsed = await runVersionCommand(system, environment);
      return parsed ?? "system";
    }
    return this.version();
  }

  /** Staging file path inside `binDir` for download or upload of `build`. */
  partOf(build: AgyBuild): string {
    const ext = isTarGzPath(build.url)
      ? ".tar.gz"
      : isZipPath(build.url)
        ? ".zip"
        : "";
    return path.join(this.binDir, `.part-${build.version}-${build.target}${ext}`);
  }

  /**
   * Removes stale `.part-*` files left in `binDir` from previous versions or
   * targets while keeping `keepFilePath` (if provided) so in-progress downloads
   * of the current target can resume.
   */
  async pruneStaleParts(keepFilePath?: string): Promise<void> {
    if (!existsSync(this.binDir)) return;
    const keepResolved = keepFilePath ? path.resolve(keepFilePath) : null;
    let entries;
    try {
      entries = await readdir(this.binDir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (!entry.name.startsWith(".part-")) continue;
      if (!entry.isFile()) continue;
      const full = path.join(this.binDir, entry.name);
      if (keepResolved && path.resolve(full) === keepResolved) continue;
      await unlinkQuietly(full);
    }
  }

  /**
   * Removes stale version directories (non-`current`, non-active) and leftover
   * `.part-*` files inside `binDir`.
   */
  async pruneOldVersions(opts?: {
    keepVersions?: Iterable<string>;
    keepPartPath?: string;
    includeParts?: boolean;
  }): Promise<string[]> {
    if (!existsSync(this.binDir)) return [];
    const includeParts = opts?.includeParts ?? true;
    const keep = new Set<string>();
    const current = await this.version();
    if (current) keep.add(current);
    if (opts?.keepVersions) {
      for (const v of opts.keepVersions) {
        if (isSafeVersionSegment(v)) keep.add(v);
      }
    }
    const keepPartResolved = opts?.keepPartPath
      ? path.resolve(opts.keepPartPath)
      : null;

    let entries;
    try {
      entries = await readdir(this.binDir, { withFileTypes: true });
    } catch {
      return [];
    }

    const removed: string[] = [];
    for (const entry of entries) {
      if (entry.name === "current") continue;
      const full = path.join(this.binDir, entry.name);
      if (entry.name.startsWith(".part-")) {
        if (!includeParts || !entry.isFile()) continue;
        if (keepPartResolved && path.resolve(full) === keepPartResolved) continue;
        await unlinkQuietly(full);
        removed.push(entry.name);
        continue;
      }
      if (entry.name.startsWith(".stage-")) {
        if (!includeParts || !entry.isDirectory() || entry.isSymbolicLink()) continue;
        try {
          await rm(full, { recursive: true, force: true });
          removed.push(entry.name);
        } catch {
          // Locked by another process; retried later.
        }
        continue;
      }
      if (keep.size === 0) continue;
      if (!entry.isDirectory() || entry.isSymbolicLink()) continue;
      if (!AGY_VERSION_PATTERN.test(entry.name)) continue;
      if (keep.has(entry.name)) continue;
      try {
        await rm(full, { recursive: true, force: true });
        removed.push(entry.name);
      } catch {
        // Locked by another running process (e.g. Windows); retried later.
      }
    }
    return removed;
  }

  /**
   * Installs a verified `filePath` (`.tar.gz`, `.zip`, or raw binary) for
   * `build` into `<root>/bin/<version>/antigravity[.exe]` using a staging
   * directory, path-traversal validation, `0o755` permissions on POSIX, and
   * atomic `bin/current` update.
   */
  async installArchive(
    build: AgyBuild,
    filePath: string,
    opts?: { prunePrevious?: boolean; keepVersions?: Iterable<string> },
  ): Promise<string> {
    const prunePrevious = opts?.prunePrevious ?? true;
    if (!isSafeVersionSegment(build.version)) {
      throw new AgyUnavailable(`Invalid Antigravity version: ${build.version}`);
    }
    if (!isSafeVersionSegment(build.target)) {
      throw new AgyUnavailable(`Invalid Antigravity target: ${build.target}`);
    }

    const folder = path.join(this.binDir, build.version);
    const target = this.executableOf(build.version);
    await mkdir(this.binDir, { recursive: true });

    if (!existsSync(target)) {
      const stage = path.join(
        this.binDir,
        `.stage-${build.version}-${process.pid}-${Date.now()}`,
      );
      await rm(stage, { recursive: true, force: true });
      await mkdir(stage, { recursive: true });
      try {
        if (isTarGzPath(build.url) || isTarGzPath(filePath)) {
          await extractTarGzSafely(filePath, stage);
          await unlinkQuietly(filePath);
          const binary = findExtractedBinary(stage, this.exe);
          if (!binary) {
            throw new AgyUnavailable("Antigravity could not be unpacked", {
              detail: "Archive did not contain the antigravity executable",
            });
          }
          const stageTarget = path.join(stage, `antigravity${this.exe}`);
          if (binary !== stageTarget) {
            await rename(binary, stageTarget);
          }
        } else if (isZipPath(build.url) || isZipPath(filePath)) {
          await extractZipSafely(filePath, stage, this.isWindows);
          await unlinkQuietly(filePath);
          const binary = findExtractedBinary(stage, this.exe);
          if (!binary) {
            throw new AgyUnavailable("Antigravity could not be unpacked", {
              detail: "Archive did not contain the antigravity executable",
            });
          }
          const stageTarget = path.join(stage, `antigravity${this.exe}`);
          if (binary !== stageTarget) {
            await rename(binary, stageTarget);
          }
        } else {
          const stageTarget = path.join(stage, `antigravity${this.exe}`);
          await moveFile(filePath, stageTarget);
        }

        const stageTarget = path.join(stage, `antigravity${this.exe}`);
        if (!this.isWindows) {
          try {
            chmodSync(stageTarget, 0o755);
          } catch (error) {
            throw new AgyUnavailable("Antigravity could not be installed", {
              detail: error instanceof Error ? error.message : String(error),
              cause: error,
            });
          }
        }

        if (existsSync(folder)) {
          await rm(folder, { recursive: true, force: true });
        }
        await rename(stage, folder);
      } catch (error) {
        await rm(stage, { recursive: true, force: true }).catch(() => {});
        if (error instanceof AgyUnavailable) throw error;
        throw new AgyUnavailable("Antigravity could not be installed", {
          detail: error instanceof Error ? error.message : String(error),
          cause: error,
        });
      }
    } else if (existsSync(filePath)) {
      await unlinkQuietly(filePath);
    }

    const nextCurrent = path.join(
      this.binDir,
      `.current.tmp.${process.pid}.${Date.now()}`,
    );
    await writeFile(nextCurrent, build.version, "utf8");
    await rename(nextCurrent, this.currentFile);

    if (prunePrevious) {
      await this.pruneOldVersions({
        keepVersions: [build.version, ...(opts?.keepVersions ?? [])],
      });
    }
    return target;
  }

  /** Deletes what `agy` keeps of `sessionId` under `home`. */
  async deleteSession(sessionId: string): Promise<void> {
    if (sessionId.length < 8 || /[/\\.]/.test(sessionId)) return;
    const dataDir = path.join(this.home, "antigravity-cli");
    if (!existsSync(dataDir)) return;
    const doomed: string[] = [];
    const walk = async (dir: string): Promise<void> => {
      let entries;
      try {
        entries = await readdir(dir, { withFileTypes: true });
      } catch {
        return;
      }
      for (const entry of entries) {
        const full = path.join(dir, entry.name);
        if (entry.name.startsWith(sessionId)) {
          doomed.push(full);
        } else if (entry.isDirectory() && !entry.isSymbolicLink()) {
          await walk(full);
        }
      }
    };
    await walk(dataDir);
    for (const item of doomed) {
      await rm(item, { recursive: true, force: true }).catch(() => {});
    }
  }
}

async function extractTarGzSafely(
  archivePath: string,
  destDir: string,
): Promise<void> {
  const list = await runSimpleCommand(["tar", "-tzf", archivePath]);
  if (list.exitCode !== 0) {
    throw new AgyUnavailable("Antigravity could not be unpacked", {
      detail: list.stderr.trim() || `tar exited with ${list.exitCode}`,
    });
  }
  for (const line of list.stdout.split("\n")) {
    if (!isSafeArchiveEntry(line, destDir)) {
      throw new AgyUnavailable("Antigravity archive contains an unsafe path", {
        detail: line.trim(),
      });
    }
  }

  // Also check `tar -tvzf` for symlink/hardlink targets escaping destDir (fail closed).
  const verbose = await runSimpleCommand(["tar", "-tvzf", archivePath]);
  if (verbose.exitCode !== 0) {
    throw new AgyUnavailable("Antigravity could not be unpacked", {
      detail: verbose.stderr.trim() || `tar -tvzf exited with ${verbose.exitCode}`,
    });
  }
  for (const rawLine of verbose.stdout.split("\n")) {
    const line = rawLine.replace(/\r$/, "");
    if (!line) continue;
    const kind = line[0];
    if (kind === "l" || kind === "h") {
      const arrowIdx = line.indexOf(kind === "l" ? " -> " : " link to ");
      if (arrowIdx >= 0) {
        const sep = kind === "l" ? " -> " : " link to ";
        const linkTarget = line.slice(arrowIdx + sep.length).trim();
        const before = line.slice(0, arrowIdx).trim();
        const entryName = before.split(/\s+/).pop() ?? "";
        if (
          linkTarget.startsWith("/") ||
          linkTarget.startsWith("\\") ||
          /^[A-Za-z]:/.test(linkTarget) ||
          !isPathInside(
            destDir,
            path.resolve(path.dirname(path.resolve(destDir, entryName)), linkTarget),
          )
        ) {
          throw new AgyUnavailable(
            "Antigravity archive contains an unsafe symlink",
            { detail: line.trim() },
          );
        }
      }
    }
  }

  const extract = await runSimpleCommand([
    "tar",
    "-xzf",
    archivePath,
    "-C",
    destDir,
  ]);
  if (extract.exitCode !== 0) {
    throw new AgyUnavailable("Antigravity could not be unpacked", {
      detail: extract.stderr.trim() || `tar exited with ${extract.exitCode}`,
    });
  }
  assertNoEscapingSymlinks(destDir);
}

async function extractZipSafely(
  archivePath: string,
  destDir: string,
  isWindows: boolean,
): Promise<void> {
  const listEntries = async (): Promise<string[]> => {
    if (!isWindows) {
      try {
        const res = await runSimpleCommand(["unzip", "-Z1", archivePath]);
        if (res.exitCode === 0) {
          return res.stdout.split("\n");
        }
      } catch {
        // Fall through to bsdtar.
      }
    }
    const tarList = await runSimpleCommand(["tar", "-tf", archivePath]);
    if (tarList.exitCode !== 0) {
      throw new AgyUnavailable("Antigravity could not be unpacked", {
        detail: tarList.stderr.trim() || `tar exited with ${tarList.exitCode}`,
      });
    }
    return tarList.stdout.split("\n");
  };

  const entries = await listEntries();
  for (const entry of entries) {
    if (!isSafeArchiveEntry(entry, destDir)) {
      throw new AgyUnavailable("Antigravity archive contains an unsafe path", {
        detail: entry.trim(),
      });
    }
  }

  let extracted = false;
  let lastErr = "";
  if (!isWindows) {
    try {
      const res = await runSimpleCommand([
        "unzip",
        "-o",
        "-q",
        archivePath,
        "-d",
        destDir,
      ]);
      if (res.exitCode === 0) {
        extracted = true;
      } else {
        lastErr = res.stderr.trim();
      }
    } catch (error) {
      lastErr = error instanceof Error ? error.message : String(error);
    }
  }
  if (!extracted) {
    const res = await runSimpleCommand(["tar", "-xf", archivePath, "-C", destDir]);
    if (res.exitCode !== 0) {
      throw new AgyUnavailable("Antigravity could not be unpacked", {
        detail: res.stderr.trim() || lastErr || `tar exited with ${res.exitCode}`,
      });
    }
  }
  assertNoEscapingSymlinks(destDir);
}

function isRegularFile(filePath: string): boolean {
  try {
    return lstatSync(filePath).isFile();
  } catch {
    return false;
  }
}

function findExtractedBinary(folder: string, exe: string): string | null {
  const names = exe
    ? [`antigravity${exe}`, "antigravity", `agy${exe}`, "agy"]
    : ["antigravity", "agy"];
  for (const name of names) {
    const candidate = path.join(folder, name);
    if (isRegularFile(candidate)) return candidate;
  }
  // Check one nested subdirectory (e.g. `antigravity-1.0.0/antigravity`).
  try {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      if (!entry.isDirectory() || entry.isSymbolicLink()) continue;
      for (const name of names) {
        const candidate = path.join(folder, entry.name, name);
        if (isRegularFile(candidate)) return candidate;
      }
    }
  } catch {
    // Ignore.
  }
  return null;
}

function isRunnableFile(filePath: string, isWindows: boolean): boolean {
  try {
    const st = statSync(filePath);
    if (!st.isFile()) return false;
    if (isWindows) return true;
    return (st.mode & 0x49) !== 0;
  } catch {
    return false;
  }
}

function realOrNormalized(filePath: string): string {
  try {
    return realpathSync(filePath);
  } catch {
    return path.normalize(path.resolve(filePath));
  }
}

function defaultSystemCandidates(
  environment: Record<string, string>,
  platform: string,
): string[] {
  const win = isWindowsPlatform(platform);
  const pathSep = win ? ";" : ":";
  const names = win
    ? ["antigravity.exe", "agy.exe"]
    : ["antigravity", "agy"];
  const dirs: string[] = [];
  const pathEnv =
    environment.PATH ?? environment.Path ?? environment.path ?? "";
  for (const entry of pathEnv.split(pathSep)) {
    const trimmed = entry.trim();
    if (trimmed) dirs.push(trimmed);
  }
  const home = appHome(environment, win);
  if (home) {
    if (win) {
      const localAppData = environment.LOCALAPPDATA;
      if (localAppData) {
        dirs.push(path.join(localAppData, "agy", "bin"));
        dirs.push(path.join(localAppData, "Programs", "antigravity"));
        dirs.push(path.join(localAppData, "antigravity", "bin"));
      }
      dirs.push(path.join(home, ".agy", "bin"));
      dirs.push(path.join(home, ".antigravity", "bin"));
      dirs.push(path.join(home, ".local", "bin"));
    } else {
      dirs.push(
        path.join(home, ".local", "bin"),
        path.join(home, ".agy", "bin"),
        path.join(home, ".antigravity", "bin"),
        path.join(home, ".gemini", "antigravity-cli", "bin"),
        "/usr/local/bin",
      );
      if (isMacPlatform(platform)) {
        dirs.push("/opt/homebrew/bin");
      }
    }
  }
  const out: string[] = [];
  for (const dir of dirs) {
    for (const name of names) {
      out.push(path.join(dir, name));
    }
  }
  return out;
}

async function moveFile(source: string, destination: string): Promise<void> {
  try {
    await rename(source, destination);
  } catch {
    copyFileSync(source, destination);
    await unlinkQuietly(source);
  }
}

async function unlinkQuietly(filePath: string): Promise<void> {
  try {
    await unlink(filePath);
  } catch {
    // Ignore missing/locked files.
  }
}

export function expandLeadingTilde(value: string, home: string): string {
  if (!home) return value;
  if (value === "~") return home;
  if (value.startsWith("~/") || value.startsWith("~\\")) {
    return path.join(home, value.slice(2));
  }
  return value;
}

/**
 * Resolves the BaoCode GUI's user data directory using the same precedence as
 * `DataDirectory`: `BAOCODE_DATA_DIR`, then `~/.baocode/config-dir.json`, then
 * platform default.
 */
export function resolveGuiDataDir(
  environment: Record<string, string | undefined>,
  platform: string = process.platform,
): string {
  const home = appHome(environment, isWindowsPlatform(platform));
  const envDir = environment.BAOCODE_DATA_DIR?.trim();
  if (envDir) {
    const expanded = expandLeadingTilde(envDir, home);
    return path.normalize(path.resolve(expanded));
  }
  if (home) {
    const pointer = path.join(home, ".baocode", "config-dir.json");
    try {
      if (existsSync(pointer)) {
        const decoded = JSON.parse(readFileSync(pointer, "utf8")) as unknown;
        if (decoded && typeof decoded === "object" && !Array.isArray(decoded)) {
          const raw = (decoded as Record<string, unknown>).dataDir;
          if (typeof raw === "string" && raw.trim()) {
            const expanded = expandLeadingTilde(raw.trim(), home);
            if (path.isAbsolute(expanded)) {
              return path.normalize(expanded);
            }
          }
        }
      }
    } catch {
      // Malformed pointer falls back to platform default.
    }
  }
  return appDataDir(environment, platform);
}

/**
 * Resolves the shared `ManagedAgy` root for `baocode-server` and performs a
 * safe one-time adoption from `<serverDataDir>/antigravity` when using the
 * default server data directory.
 */
export function resolveSharedAgyRoot(opts: {
  serverDataDir: string;
  defaultServerDataDir: string;
  environment: Record<string, string | undefined>;
  guiDataDir?: string;
  platform?: string;
  adopt?: boolean;
}): string {
  if (
    path.normalize(path.resolve(opts.serverDataDir)) !==
    path.normalize(path.resolve(opts.defaultServerDataDir))
  ) {
    return path.join(opts.serverDataDir, "antigravity");
  }
  const resolvedGui =
    opts.guiDataDir ?? resolveGuiDataDir(opts.environment, opts.platform);
  if (!resolvedGui) {
    return path.join(opts.serverDataDir, "antigravity");
  }
  const sharedRoot = path.join(resolvedGui, "antigravity");
  if (opts.adopt !== false) {
    adoptLegacyAgyRoot({
      legacyRoot: path.join(opts.serverDataDir, "antigravity"),
      targetRoot: sharedRoot,
      isWindows: isWindowsPlatform(opts.platform),
    });
  }
  return sharedRoot;
}

/**
 * Safely adopts legacy `ManagedAgy` binaries (`bin/`), CLI/login state
 * (`home/`), and regular top-level metadata files from `legacyRoot` into
 * `targetRoot` without ever overwriting existing files.
 */
export function adoptLegacyAgyRoot(opts: {
  legacyRoot: string;
  targetRoot: string;
  isWindows?: boolean;
}): void {
  const win = opts.isWindows ?? isWindowsPlatform();
  try {
    if (path.normalize(opts.legacyRoot) === path.normalize(opts.targetRoot)) {
      return;
    }
    if (!existsSync(opts.legacyRoot)) return;
    const entries = readdirSync(opts.legacyRoot, { withFileTypes: true });
    if (entries.length === 0) return;

    for (const subDir of ["bin", "home"] as const) {
      const src = path.join(opts.legacyRoot, subDir);
      if (!existsSync(src) || !dirHasAnyFile(src)) continue;
      const dst = path.join(opts.targetRoot, subDir);
      if (existsSync(dst) && dirHasAnyFile(dst)) continue;
      adoptDirectory(src, dst, opts.targetRoot, win);
    }

    for (const entry of entries) {
      if (!entry.isFile()) continue;
      const srcFile = path.join(opts.legacyRoot, entry.name);
      const dstFile = path.join(opts.targetRoot, entry.name);
      if (existsSync(dstFile)) continue;
      try {
        mkdirSync(opts.targetRoot, { recursive: true });
        moveOrCopyFileSync(srcFile, dstFile, win);
      } catch {
        // Ignore individual file errors.
      }
    }
  } catch {
    // Best-effort migration only.
  }
}

function dirHasAnyFile(dir: string): boolean {
  try {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isFile() || entry.isSymbolicLink()) return true;
      if (entry.isDirectory() && dirHasAnyFile(full)) return true;
    }
  } catch {
    return false;
  }
  return false;
}

function adoptDirectory(
  src: string,
  dst: string,
  targetRoot: string,
  isWindows: boolean,
): void {
  try {
    mkdirSync(targetRoot, { recursive: true });
    if (existsSync(dst)) {
      try {
        rmSync(dst, { recursive: true, force: true });
      } catch {
        // Fall through to recursive non-overwriting copy.
      }
    }
    if (!existsSync(dst)) {
      try {
        renameSync(src, dst);
        return;
      } catch {
        // Cross-volume or locked: fall back to recursive copy.
      }
    }
    copyDirectoryNonOverwriting(src, dst, isWindows);
  } catch {
    // Ignore gracefully.
  }
}

function copyDirectoryNonOverwriting(
  src: string,
  dst: string,
  isWindows: boolean,
): void {
  mkdirSync(dst, { recursive: true });
  for (const entry of readdirSync(src, { withFileTypes: true })) {
    const srcPath = path.join(src, entry.name);
    const dstPath = path.join(dst, entry.name);
    try {
      if (entry.isDirectory()) {
        copyDirectoryNonOverwriting(srcPath, dstPath, isWindows);
      } else if (entry.isFile()) {
        if (!existsSync(dstPath)) {
          copyFileSync(srcPath, dstPath);
          preserveExecutableBits(srcPath, dstPath, isWindows);
        }
      } else if (entry.isSymbolicLink()) {
        let dstExists = false;
        try {
          lstatSync(dstPath);
          dstExists = true;
        } catch {
          dstExists = false;
        }
        if (!dstExists) {
          symlinkSync(readlinkSync(srcPath), dstPath);
        }
      }
    } catch {
      // Skip locked/unreadable entries.
    }
  }
}

function moveOrCopyFileSync(
  src: string,
  dst: string,
  isWindows: boolean,
): void {
  try {
    renameSync(src, dst);
  } catch {
    copyFileSync(src, dst);
    preserveExecutableBits(src, dst, isWindows);
  }
}

function preserveExecutableBits(
  src: string,
  dst: string,
  isWindows: boolean,
): void {
  if (isWindows) return;
  try {
    const mode = statSync(src).mode & 0o777;
    if ((mode & 0x49) !== 0) {
      chmodSync(dst, mode);
    }
  } catch {
    // Best-effort.
  }
}

export { runVersionCommand, isRunnableFile };
