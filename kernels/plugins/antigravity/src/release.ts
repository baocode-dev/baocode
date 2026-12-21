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

/** Official Google Antigravity CLI release manifest feed base URL. */
export const DEFAULT_RELEASE_FEED =
  "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests";

/** Only allowed download URL prefix in production. */
export const DEFAULT_DOWNLOADS_PREFIX =
  "https://storage.googleapis.com/antigravity-public/antigravity-cli/";

/** Default fast probe timeout (ms) for direct remote downloads before falling back to desktop upload. */
export const DEFAULT_REMOTE_PROBE_TIMEOUT_MS = 4_000;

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
}

export interface AgyDownloadOptions {
  onProgress?: (received: number, total: number) => void;
  signal?: AbortSignal;
  probeTimeoutMs?: number;
}

/** Resolves an HTTP(S) proxy URL from environment variables, matching `findProxyForEnvironment`. */
export function resolveProxyUrl(
  environment: Record<string, string | undefined>,
): string | undefined {
  const first = (keys: readonly string[]): string | undefined => {
    for (const key of keys) {
      const value = environment[key]?.trim();
      if (value) return value;
    }
    return undefined;
  };
  const httpsProxy = first(["HTTPS_PROXY", "https_proxy"]);
  const httpProxy = first(["HTTP_PROXY", "http_proxy"]);
  const allProxy = first(["ALL_PROXY", "all_proxy"]);
  const candidate = httpsProxy ?? httpProxy ?? allProxy;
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
      throw this.classifyNetworkError(error, opts?.signal);
    }
    return parseReleaseManifest(text, target, this.allowedPrefixes);
  }

  /**
   * Downloads `build` to `destPath` while verifying its SHA-512 checksum in a
   * single streaming pass. Reports `(received, total)` (`total` is `-1` when
   * `Content-Length` is absent). Removes `destPath` on failure, cancellation,
   * or checksum mismatch.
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

    try {
      const response = await this.fetchWithTimeout(build.url, {
        signal: opts?.signal,
        timeoutMs,
        allowedPrefixes: this.allowedPrefixes,
      });

      if (opts?.signal?.aborted) {
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        });
      }
      if (response.status !== 200) {
        try {
          await response.body?.cancel();
        } catch {
          // Ignore cancel errors.
        }
        throw new AgyUnavailable(
          `Antigravity could not be downloaded (${response.status})`,
        );
      }

      const rawLength = response.headers.get("content-length");
      const parsedLength = rawLength ? Number.parseInt(rawLength, 10) : -1;
      const total =
        Number.isFinite(parsedLength) && parsedLength >= 0 ? parsedLength : -1;
      let received = 0;

      const hasher = createHash("sha512");
      const sink = createWriteStream(destPath);
      const sinkError = new Promise<never>((_, reject) => {
        sink.once("error", reject);
      });
      sinkError.catch(() => {});
      const onAbort = () => {
        sink.destroy(new Error("aborted"));
      };
      opts?.signal?.addEventListener("abort", onAbort, { once: true });

      try {
        if (response.body) {
          const reader = response.body.getReader();
          try {
            while (true) {
              if (opts?.signal?.aborted) {
                throw new AgyUnavailable(
                  "Installing Antigravity was cancelled",
                  { cancelled: true },
                );
              }
              const { done, value } = await Promise.race([
                reader.read(),
                sinkError,
              ]);
              if (done) break;
              if (!value || value.byteLength === 0) continue;
              hasher.update(value);
              const ok = sink.write(value);
              if (!ok) {
                await Promise.race([
                  new Promise<void>((resolve) => sink.once("drain", resolve)),
                  sinkError,
                ]);
              }
              received += value.byteLength;
              opts?.onProgress?.(received, total);
            }
          } finally {
            reader.releaseLock();
          }
        }
        await Promise.race([
          new Promise<void>((resolve, reject) => {
            sink.end((err?: Error | null) => (err ? reject(err) : resolve()));
          }),
          sinkError,
        ]);
      } finally {
        opts?.signal?.removeEventListener("abort", onAbort);
        if (!sink.closed) {
          sink.destroy();
        }
      }

      if (opts?.signal?.aborted) {
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        });
      }

      const actual = hasher.digest("hex").toLowerCase();
      if (actual !== build.sha512.toLowerCase()) {
        await unlinkQuietly(destPath);
        throw new AgyUnavailable(
          "Antigravity’s download did not match its checksum",
          { checksumMismatch: true },
        );
      }
    } catch (error) {
      await unlinkQuietly(destPath);
      if (opts?.signal?.aborted) {
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
          cause: error,
        });
      }
      if (error instanceof AgyUnavailable) throw error;
      throw this.classifyNetworkError(error, opts?.signal);
    }
  }

  private async fetchWithTimeout(
    url: string,
    opts: {
      signal?: AbortSignal;
      timeoutMs?: number;
      allowedPrefixes: readonly string[];
      allowSameOriginRedirect?: boolean;
    },
  ): Promise<Response> {
    let current = url;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      if (opts.signal?.aborted) {
        throw new AgyUnavailable("Installing Antigravity was cancelled", {
          cancelled: true,
        });
      }
      const controller = new AbortController();
      let timedOut = false;
      let timer: ReturnType<typeof setTimeout> | undefined;
      const onAbort = () => controller.abort();
      opts.signal?.addEventListener("abort", onAbort, { once: true });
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
        };
        if (this.proxyUrl) {
          init.proxy = this.proxyUrl;
        }
        response = await this.fetchFn(current, init);
      } catch (error) {
        if (timedOut) {
          throw new AgyUnavailable("Antigravity’s release feed timed out", {
            cause: error,
          });
        }
        throw this.classifyNetworkError(error, opts.signal);
      } finally {
        if (timer !== undefined) clearTimeout(timer);
        opts.signal?.removeEventListener("abort", onAbort);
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
          `Antigravity’s release feed answered ${response.status}`,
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
    throw new AgyUnavailable("Antigravity’s release feed could not be reached");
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
  ): AgyUnavailable {
    if (error instanceof AgyUnavailable) return error;
    if (signal?.aborted) {
      return new AgyUnavailable("Installing Antigravity was cancelled", {
        cancelled: true,
        cause: error,
      });
    }
    if (error instanceof Error && error.name === "TimeoutError") {
      return new AgyUnavailable("Antigravity’s release feed timed out", {
        cause: error,
      });
    }
    return new AgyUnavailable("Antigravity’s release feed could not be reached", {
      detail: error instanceof Error ? error.message : String(error),
      cause: error,
    });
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
  const proc = Bun.spawn(cmd, {
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
  });
  let timer: ReturnType<typeof setTimeout> | undefined;
  let timedOut = false;
  if (timeoutMs > 0) {
    timer = setTimeout(() => {
      timedOut = true;
      try {
        proc.kill("SIGKILL");
      } catch {
        // Ignore.
      }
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
    const proc = Bun.spawn([executable, "--version"], {
      env: { ...environment, AGY_CLI_DISABLE_AUTO_UPDATE: "true" },
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    });
    let timer: ReturnType<typeof setTimeout> | undefined;
    let timedOut = false;
    timer = setTimeout(() => {
      timedOut = true;
      try {
        proc.kill("SIGKILL");
      } catch {
        // Ignore.
      }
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
   * Installs a verified `filePath` (`.tar.gz`, `.zip`, or raw binary) for
   * `build` into `<root>/bin/<version>/antigravity[.exe]` using a staging
   * directory, path-traversal validation, `0o755` permissions on POSIX, and
   * atomic `bin/current` update.
   */
  async installArchive(
    build: AgyBuild,
    filePath: string,
    opts?: { prunePrevious?: boolean },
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
    const before = await this.version();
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

    if (
      prunePrevious &&
      before !== null &&
      before !== build.version &&
      isSafeVersionSegment(before)
    ) {
      await rm(path.join(this.binDir, before), {
        recursive: true,
        force: true,
      }).catch(() => {});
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
        dirs.push(path.join(localAppData, "Programs", "antigravity"));
        dirs.push(path.join(localAppData, "antigravity", "bin"));
      }
      dirs.push(path.join(home, ".antigravity", "bin"));
      dirs.push(path.join(home, ".local", "bin"));
    } else {
      dirs.push(
        path.join(home, ".local", "bin"),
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
