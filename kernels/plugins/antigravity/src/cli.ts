import {
  chmodSync,
  existsSync,
  readFileSync,
} from "node:fs";
import {
  mkdir,
  mkdtemp,
  readFile,
  rename,
  rm,
  symlink,
  unlink,
  writeFile,
} from "node:fs/promises";
import http from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import type { PromptInputOptions } from "@baocode/kernel-sdk";
import { ensurePrimaryFileToken, usesFileTokenStorage } from "./credentials.ts";
import {
  AGY_EFFORTS,
  AgyUnavailable,
  isAgySignInRequired,
  isLinuxPlatform,
  isMacPlatform,
  isWindowsPlatform,
  toRecordEnv,
} from "./release.ts";

// --- Models ------------------------------------------------------------------

/** A model reported by `agy models`, grouping thinking-level variants together. */
export interface AgyModel {
  id: string;
  label: string;
  /** Thinking levels, least first; empty when the model has no choice. */
  efforts: string[];
}

export function agyModelFromJson(json: Record<string, unknown>): AgyModel {
  const rawEfforts = Array.isArray(json.efforts) ? json.efforts : [];
  return {
    id: String(json.id ?? ""),
    label: String(json.label ?? ""),
    efforts: rawEfforts.map((e) => String(e)),
  };
}

export function agyModelToJson(model: AgyModel): Record<string, unknown> {
  return {
    id: model.id,
    label: model.label,
    ...(model.efforts.length > 0 ? { efforts: [...model.efforts] } : {}),
  };
}

/** Cached result of `agy models` (`<root>/account_cache.json`). */
export interface AgyModelsCache {
  models: AgyModel[];
  account: string | null;
}

const AGY_EFFORT_ID_SUFFIX = new RegExp(`-(${AGY_EFFORTS.join("|")})$`);
const AGY_EFFORT_LABEL_SUFFIX =
  /\s*\((Minimal|Extra Low|Low|Medium|High|Extra High|XHigh)\)$/i;

function sortAgyEfforts(efforts: Iterable<string>): string[] {
  const seen = new Set<string>();
  const extras: string[] = [];
  for (const effort of efforts) {
    if (!effort || seen.has(effort)) continue;
    seen.add(effort);
    if (!(AGY_EFFORTS as readonly string[]).includes(effort)) {
      extras.push(effort);
    }
  }
  return [
    ...AGY_EFFORTS.filter((level) => seen.has(level)),
    ...extras,
  ];
}

/**
 * Collapses thinking-level variants (`-minimal`, `-low`, `-medium`, `-high`,
 * `-xhigh`) into their base model entry. Handles both raw `agy models` entries
 * and legacy `account_cache.json` files where newer levels (such as `-xhigh`)
 * were cached separately from an already-collapsed base model.
 */
export function normalizeAgyModels(models: readonly AgyModel[]): AgyModel[] {
  const baseModels = new Map<string, AgyModel>();
  const variantsByBase = new Map<string, Array<{ model: AgyModel; level: string }>>();

  for (const model of models) {
    const match = AGY_EFFORT_ID_SUFFIX.exec(model.id);
    if (match?.[1]) {
      const base = model.id.slice(0, match.index);
      const list = variantsByBase.get(base) ?? [];
      list.push({ model, level: match[1] });
      variantsByBase.set(base, list);
    } else if (!baseModels.has(model.id)) {
      baseModels.set(model.id, model);
    }
  }

  const out: AgyModel[] = [];
  const done = new Set<string>();

  const emitFamily = (base: string, fallbackLabel: string): void => {
    if (done.has(base)) return;
    done.add(base);
    const primary = baseModels.get(base);
    const variants = variantsByBase.get(base) ?? [];
    const efforts = sortAgyEfforts([
      ...(primary?.efforts ?? []),
      ...variants.flatMap((v) => [v.level, ...v.model.efforts]),
    ]);
    const rawLabel = primary?.label || fallbackLabel;
    out.push({
      id: base,
      label: rawLabel.replace(AGY_EFFORT_LABEL_SUFFIX, ""),
      efforts,
    });
  };

  for (const model of models) {
    const match = AGY_EFFORT_ID_SUFFIX.exec(model.id);
    if (match?.[1]) {
      const base = model.id.slice(0, match.index);
      const variants = variantsByBase.get(base) ?? [];
      if (baseModels.has(base) || variants.length > 1) {
        emitFamily(base, model.label);
        continue;
      }
      if (!done.has(model.id)) {
        done.add(model.id);
        out.push({
          id: model.id,
          label: model.label,
          efforts: sortAgyEfforts(model.efforts),
        });
      }
      continue;
    }

    if ((variantsByBase.get(model.id)?.length ?? 0) > 0) {
      emitFamily(model.id, model.label);
      continue;
    }
    if (!done.has(model.id)) {
      done.add(model.id);
      out.push({
        id: model.id,
        label: model.label,
        efforts: sortAgyEfforts(model.efforts),
      });
    }
  }

  return out;
}

export function agyModelsCacheFromJson(
  json: Record<string, unknown>,
): AgyModelsCache {
  const rawModels = Array.isArray(json.models) ? json.models : [];
  const models: AgyModel[] = [];
  for (const item of rawModels) {
    if (item && typeof item === "object" && !Array.isArray(item)) {
      models.push(agyModelFromJson(item as Record<string, unknown>));
    }
  }
  const rawAccount = json.account;
  const account =
    typeof rawAccount === "string" && rawAccount.trim().length > 0
      ? rawAccount.trim()
      : null;
  return { models: normalizeAgyModels(models), account };
}

export function agyModelsCacheToJson(
  cache: AgyModelsCache,
): Record<string, unknown> {
  return {
    version: 1,
    models: cache.models.map(agyModelToJson),
    ...(cache.account && cache.account.length > 0
      ? { account: cache.account }
      : {}),
  };
}

/**
 * Parses `agy models` lines (`<id>\t<label>`), collapsing models that differ
 * only by a thinking-level suffix (`-minimal`, `-low`, `-medium`, `-high`,
 * `-xhigh`) into one entry.
 */
export function parseAgyModels(output: string): AgyModel[] {
  const rows: AgyModel[] = [];
  for (const line of output.split("\n")) {
    const parts = line.split("\t");
    if (parts.length < 2) continue;
    const id = parts[0]!.trim();
    if (!id || id.includes(" ")) continue;
    rows.push({
      id,
      label: parts.slice(1).join("\t").trim(),
      efforts: [],
    });
  }
  return normalizeAgyModels(rows);
}

const APPLY_AUTH_EMAIL_PATTERN = /applyAuthResult:\s*email=([^,\s]+)/g;
const OAUTH_AUTHENTICATED_PATTERN = /authenticated successfully as\s+(\S+)/g;
const TRAILING_EMAIL_PUNCTUATION = /[.,;:]+$/;
const EMAIL_SHAPE = /^[^@\s]+@[^@\s]+$/;

/**
 * Extracts the signed-in Google account email from an `agy --log-file` log,
 * returning the last valid match from `applyAuthResult` or OAuth auth lines.
 */
export function parseAgyAccountFromLog(log: string): string | null {
  for (const pattern of [
    APPLY_AUTH_EMAIL_PATTERN,
    OAUTH_AUTHENTICATED_PATTERN,
  ]) {
    pattern.lastIndex = 0;
    let found: string | null = null;
    let match: RegExpExecArray | null;
    while ((match = pattern.exec(log)) !== null) {
      const candidate = (match[1] ?? "").replace(TRAILING_EMAIL_PUNCTUATION, "");
      if (EMAIL_SHAPE.test(candidate)) found = candidate;
    }
    if (found !== null) return found;
  }
  return null;
}

const NETWORK_AUTH_ERROR_PATTERN =
  /token (?:refresh|validation) failed due to network error/i;

/**
 * Whether an `agy --log-file` log recorded a transient network failure while
 * refreshing or validating the cached OAuth token (so a generic sign-in prompt
 * on stderr or stdout does not clear the signed-in state).
 */
export function hasAgyNetworkAuthError(log: string): boolean {
  return NETWORK_AUTH_ERROR_PATTERN.test(log);
}

async function logHasNetworkAuthError(logFile: string): Promise<boolean> {
  try {
    if (!existsSync(logFile)) return false;
    return hasAgyNetworkAuthError(await readFile(logFile, "utf8"));
  } catch {
    return false;
  }
}

/**
 * Runs `action` with a temporary `HOME` whose `.gemini` symlinks to `geminiDir`
 * only when file-based OAuth token storage is active (`usesFileTokenStorage`:
 * `AGY_CLI_FORCE_FILE_TOKEN_STORAGE` or a POSIX SSH session). Leaving `HOME`
 * untouched on native-keychain hosts avoids breaking macOS default-keychain
 * lookup when a stray fallback `antigravity-oauth-token` file exists.
 */
export async function withAgyGeminiHome<T>(opts: {
  environment: Record<string, string | undefined>;
  geminiDir?: string | null;
  isWindows?: boolean;
  action: (environment: Record<string, string>) => Promise<T>;
}): Promise<T> {
  const baseEnv = toRecordEnv(opts.environment);
  const win = opts.isWindows ?? isWindowsPlatform();
  const target = opts.geminiDir?.trim();

  if (!target || !usesFileTokenStorage(baseEnv, win)) {
    return opts.action(baseEnv);
  }

  let tempHome: string | null = null;
  let geminiLink: string | null = null;
  try {
    await mkdir(target, { recursive: true });
    if (!baseEnv.GEMINI_API_KEY) ensurePrimaryFileToken(target, win);
    tempHome = await mkdtemp(path.join(tmpdir(), "baocode-agy-home-"));
    geminiLink = path.join(tempHome, ".gemini");
    await symlink(target, geminiLink, win ? "junction" : undefined);
    const adjusted: Record<string, string> = {};
    for (const [k, v] of Object.entries(baseEnv)) {
      if (win) {
        const upper = k.toUpperCase();
        if (upper === "HOME" || upper === "USERPROFILE") continue;
      }
      adjusted[k] = v;
    }
    if (!win) {
      const origHome = (baseEnv.HOME ?? "").trim();
      if (origHome) {
        if (!adjusted.XDG_CONFIG_HOME) {
          adjusted.XDG_CONFIG_HOME = path.join(origHome, ".config");
        }
        if (!adjusted.XDG_CACHE_HOME) {
          adjusted.XDG_CACHE_HOME = path.join(origHome, ".cache");
        }
        if (!adjusted.XDG_DATA_HOME) {
          adjusted.XDG_DATA_HOME = path.join(origHome, ".local", "share");
        }
      }
    }
    adjusted.HOME = tempHome;
    if (win) {
      adjusted.USERPROFILE = tempHome;
    }
    return await opts.action(adjusted);
  } finally {
    if (geminiLink) {
      await unlink(geminiLink).catch(() => {});
    }
    if (tempHome) {
      await rm(tempHome, { recursive: true, force: true }).catch(() => {});
    }
  }
}

async function execCli(opts: {
  executable: string;
  args: string[];
  environment: Record<string, string>;
  timeoutMs: number;
  timeoutMessage: string;
}): Promise<{ stdout: string; stderr: string; exitCode: number }> {
  let proc: ReturnType<typeof Bun.spawn>;
  try {
    proc = Bun.spawn([opts.executable, ...opts.args], {
      env: {
        ...opts.environment,
        AGY_CLI_DISABLE_AUTO_UPDATE: "true",
      },
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      windowsHide: true,
    });
  } catch (error) {
    throw new AgyUnavailable("Antigravity could not start", {
      detail: error instanceof Error ? error.message : String(error),
      cause: error,
    });
  }

  let timedOut = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  if (opts.timeoutMs > 0) {
    timer = setTimeout(() => {
      timedOut = true;
      killProcessBestEffort(proc);
    }, opts.timeoutMs);
    timer.unref?.();
  }
  try {
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(proc.stdout as ReadableStream<Uint8Array>).text(),
      new Response(proc.stderr as ReadableStream<Uint8Array>).text(),
      proc.exited,
    ]);
    if (timedOut) {
      throw new AgyUnavailable(opts.timeoutMessage);
    }
    return { stdout, stderr, exitCode };
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

export interface RunAgyModelsResult {
  models: AgyModel[];
  account: string | null;
}

/**
 * Runs `agy --log-file <temp> models` and parses the models and signed-in
 * account email. Retries once with plain `['models']` if `--log-file` is
 * unsupported (no log file created and no sign-in error).
 */
export async function runAgyModels(opts: {
  executable: string;
  environment: Record<string, string | undefined>;
  geminiDir?: string | null;
  timeoutMs?: number;
  isWindows?: boolean;
}): Promise<RunAgyModelsResult> {
  const timeoutMs = opts.timeoutMs ?? 60_000;
  return withAgyGeminiHome({
    environment: opts.environment,
    geminiDir: opts.geminiDir,
    isWindows: opts.isWindows,
    action: async (effectiveEnv) => {
      let tempDir: string | null = null;
      try {
        tempDir = await mkdtemp(path.join(tmpdir(), "baocode-agy-models-"));
        const logFile = path.join(tempDir, "models.log");

        let result = await execCli({
          executable: opts.executable,
          args: ["--log-file", logFile, "models"],
          environment: effectiveEnv,
          timeoutMs,
          timeoutMessage: "Antigravity did not list its models",
        });
        let output = result.stdout;
        let models = parseAgyModels(output);
        if (models.length > 0) {
          let account: string | null = null;
          try {
            if (existsSync(logFile)) {
              const logText = await readFile(logFile, "utf8");
              account = parseAgyAccountFromLog(logText);
            }
          } catch {
            // Best-effort account extraction.
          }
          return { models, account };
        }

        let said = `${output}\n${result.stderr}`.trim();
        if (!isAgySignInRequired(said) && !existsSync(logFile)) {
          result = await execCli({
            executable: opts.executable,
            args: ["models"],
            environment: effectiveEnv,
            timeoutMs,
            timeoutMessage: "Antigravity did not list its models",
          });
          output = result.stdout;
          models = parseAgyModels(output);
          if (models.length > 0) return { models, account: null };
          said = `${output}\n${result.stderr}`.trim();
        }

        if (isAgySignInRequired(said) && !(await logHasNetworkAuthError(logFile))) {
          throw new AgyUnavailable("Sign in to Antigravity", {
            signIn: true,
            detail: said,
          });
        }
        throw new AgyUnavailable("Antigravity listed no models", {
          detail: said,
        });
      } finally {
        if (tempDir) {
          await rm(tempDir, { recursive: true, force: true }).catch(() => {});
        }
      }
    },
  });
}

/** Disk persistence for `<root>/account_cache.json` (identical format to Dart). */
export class AgyAccountCache {
  readonly root: string;

  constructor(root: string) {
    this.root = root;
  }

  get filePath(): string {
    return path.join(this.root, "account_cache.json");
  }

  readSync(): AgyModelsCache | null {
    try {
      if (!existsSync(this.filePath)) return null;
      const decoded = JSON.parse(readFileSync(this.filePath, "utf8")) as unknown;
      if (!decoded || typeof decoded !== "object" || Array.isArray(decoded)) {
        return null;
      }
      const parsed = agyModelsCacheFromJson(decoded as Record<string, unknown>);
      return parsed.models.length === 0 ? null : parsed;
    } catch {
      return null;
    }
  }

  async write(cache: AgyModelsCache): Promise<void> {
    try {
      if (!existsSync(this.root)) await mkdir(this.root, { recursive: true });
      const temp = `${this.filePath}.tmp.${process.pid}`;
      await writeFile(temp, JSON.stringify(agyModelsCacheToJson(cache)), "utf8");
      await rename(temp, this.filePath);
    } catch {
      // Best-effort persistence.
    }
  }

  async clear(): Promise<void> {
    try {
      if (existsSync(this.filePath)) await unlink(this.filePath);
    } catch {
      // Best-effort cleanup.
    }
  }
}

// --- Quota -------------------------------------------------------------------

export interface AgyQuotaBucket {
  id: string;
  /** Canonical window identifier (`5h`, `weekly`, `daily`, etc.). */
  window: string;
  name: string;
  /** Remaining fraction in `[0, 1]`. */
  remainingFraction: number;
  resetTime: Date | null;
  description: string | null;
}

export function bucketUsedFraction(bucket: AgyQuotaBucket): number {
  return clamp01(1 - bucket.remainingFraction);
}

export interface AgyQuotaGroup {
  name: string;
  description: string | null;
  buckets: AgyQuotaBucket[];
}

export interface AgyQuota {
  groups: AgyQuotaGroup[];
  fetchedAt: Date;
  description: string | null;
}

export function isAgyQuotaEmpty(quota: AgyQuota): boolean {
  return quota.groups.every((g) => g.buckets.length === 0);
}

function clamp01(n: number): number {
  if (!Number.isFinite(n)) return 0;
  return Math.max(0, Math.min(1, n));
}

function parseResetTime(raw: unknown): Date | null {
  if (typeof raw !== "string" || !raw.trim()) return null;
  const ms = Date.parse(raw.trim());
  if (!Number.isFinite(ms) || ms <= 0) return null;
  return new Date(ms);
}

function windowRank(window: string): number {
  switch (window.toLowerCase()) {
    case "5h":
    case "five_hour":
      return 0;
    case "daily":
    case "24h":
    case "1d":
      return 1;
    case "weekly":
    case "7d":
      return 2;
    default:
      return 3;
  }
}

export function compareQuotaBuckets(a: AgyQuotaBucket, b: AgyQuotaBucket): number {
  const rank = windowRank(a.window) - windowRank(b.window);
  if (rank !== 0) return rank;
  if (a.id < b.id) return -1;
  if (a.id > b.id) return 1;
  return 0;
}

export function agyQuotaBucketFromJson(
  json: Record<string, unknown>,
): AgyQuotaBucket {
  const rawFrac = json.remaining_fraction;
  const remainingFraction = typeof rawFrac === "number" ? clamp01(rawFrac) : 0;
  const rawDesc = json.description;
  const description =
    typeof rawDesc === "string" && rawDesc.trim().length > 0
      ? rawDesc.trim()
      : null;
  return {
    id: String(json.id ?? ""),
    window: String(json.window ?? ""),
    name: String(json.name ?? ""),
    remainingFraction,
    resetTime: parseResetTime(json.reset_time),
    description,
  };
}

export function agyQuotaBucketToJson(
  bucket: AgyQuotaBucket,
): Record<string, unknown> {
  return {
    id: bucket.id,
    window: bucket.window,
    name: bucket.name,
    remaining_fraction: bucket.remainingFraction,
    ...(bucket.resetTime
      ? { reset_time: bucket.resetTime.toISOString() }
      : {}),
    ...(bucket.description !== null ? { description: bucket.description } : {}),
  };
}

export function agyQuotaGroupFromJson(
  json: Record<string, unknown>,
): AgyQuotaGroup {
  const rawBuckets = Array.isArray(json.buckets) ? json.buckets : [];
  const buckets: AgyQuotaBucket[] = [];
  for (const item of rawBuckets) {
    if (item && typeof item === "object" && !Array.isArray(item)) {
      buckets.push(agyQuotaBucketFromJson(item as Record<string, unknown>));
    }
  }
  buckets.sort(compareQuotaBuckets);
  const rawDesc = json.description;
  return {
    name: String(json.name ?? "").trim(),
    description:
      typeof rawDesc === "string" && rawDesc.trim().length > 0
        ? rawDesc.trim()
        : null,
    buckets,
  };
}

export function agyQuotaGroupToJson(
  group: AgyQuotaGroup,
): Record<string, unknown> {
  return {
    name: group.name,
    ...(group.description !== null ? { description: group.description } : {}),
    buckets: group.buckets.map(agyQuotaBucketToJson),
  };
}

export function agyQuotaFromJson(json: Record<string, unknown>): AgyQuota {
  const rawGroups = Array.isArray(json.groups) ? json.groups : [];
  const groups: AgyQuotaGroup[] = [];
  for (const item of rawGroups) {
    if (item && typeof item === "object" && !Array.isArray(item)) {
      groups.push(agyQuotaGroupFromJson(item as Record<string, unknown>));
    }
  }
  let fetchedAt = new Date();
  const rawFetched = json.fetched_at;
  if (typeof rawFetched === "string") {
    const ms = Date.parse(rawFetched);
    if (Number.isFinite(ms)) fetchedAt = new Date(ms);
  } else if (typeof rawFetched === "number" && Number.isFinite(rawFetched)) {
    fetchedAt = new Date(rawFetched);
  }
  const rawDesc = json.description;
  return {
    groups,
    fetchedAt,
    description:
      typeof rawDesc === "string" && rawDesc.trim().length > 0
        ? rawDesc.trim()
        : null,
  };
}

export function agyQuotaToJson(quota: AgyQuota): Record<string, unknown> {
  return {
    version: 1,
    fetched_at: quota.fetchedAt.toISOString(),
    ...(quota.description !== null ? { description: quota.description } : {}),
    groups: quota.groups.map(agyQuotaGroupToJson),
  };
}

function decodeJsonEnvelope(stdout: string): Record<string, unknown> | null {
  const trimmed = stdout.trim();
  if (!trimmed) return null;
  try {
    const direct = JSON.parse(trimmed) as unknown;
    if (direct && typeof direct === "object" && !Array.isArray(direct)) {
      return direct as Record<string, unknown>;
    }
  } catch {
    // Fall back to scanning trailing lines.
  }
  const lines = trimmed.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i]!.trim();
    if (!line.startsWith("{")) continue;
    try {
      const parsed = JSON.parse(line) as unknown;
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        return parsed as Record<string, unknown>;
      }
    } catch {
      continue;
    }
  }
  return null;
}

/** Parses stdout from `agy usage --json`. */
export function parseAgyUsageOutput(
  stdout: string,
  now?: Date,
): AgyQuota | null {
  const decoded = decodeJsonEnvelope(stdout);
  if (!decoded) return null;

  const status = String(decoded.status ?? "").toUpperCase();
  if (status === "ERROR") {
    const message = String(decoded.error ?? decoded.response ?? "").trim();
    if (isAgySignInRequired(message)) {
      throw new AgyUnavailable("Sign in to Antigravity", {
        signIn: true,
        detail: message,
      });
    }
    throw new AgyUnavailable("Antigravity did not report quota", {
      detail: message || undefined,
    });
  }

  const command = decoded.command;
  if (!command || typeof command !== "object" || Array.isArray(command)) {
    return null;
  }
  const data = (command as Record<string, unknown>).data;
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return null;
  }
  const dataObj = data as Record<string, unknown>;
  const rawGroups = dataObj.groups;
  if (!Array.isArray(rawGroups)) return null;

  const groups: AgyQuotaGroup[] = [];
  for (const item of rawGroups) {
    if (item && typeof item === "object" && !Array.isArray(item)) {
      const group = agyQuotaGroupFromJson(item as Record<string, unknown>);
      if (group.name.length > 0 && group.buckets.length > 0) {
        groups.push(group);
      }
    }
  }

  const rawDesc = dataObj.description;
  return {
    groups,
    fetchedAt: now ?? new Date(),
    description:
      typeof rawDesc === "string" && rawDesc.trim().length > 0
        ? rawDesc.trim()
        : null,
  };
}

/**
 * Runs `agy --log-file <temp> usage --json` and returns the quota snapshot.
 * Uses the dedicated `usage` subcommand instead of `--print /usage`, because
 * `--print` launches an interactive browser OAuth flow when silent token
 * refresh fails. Retries once with `['usage', '--json']` if `--log-file` is
 * unsupported (no log file created and no sign-in error).
 */
export async function runAgyQuota(opts: {
  executable: string;
  environment: Record<string, string | undefined>;
  geminiDir?: string | null;
  timeoutMs?: number;
  isWindows?: boolean;
}): Promise<AgyQuota> {
  const timeoutMs = opts.timeoutMs ?? 60_000;
  return withAgyGeminiHome({
    environment: opts.environment,
    geminiDir: opts.geminiDir,
    isWindows: opts.isWindows,
    action: async (effectiveEnv) => {
      let tempDir: string | null = null;
      try {
        tempDir = await mkdtemp(path.join(tmpdir(), "baocode-agy-quota-"));
        const logFile = path.join(tempDir, "usage.log");
        const invoke = async (args: string[]) => {
          const result = await execCli({
            executable: opts.executable,
            args,
            environment: effectiveEnv,
            timeoutMs,
            timeoutMessage: "Antigravity did not report its quota in time",
          });
          try {
            const parsed = parseAgyUsageOutput(result.stdout);
            if (parsed && !isAgyQuotaEmpty(parsed)) {
              return { quota: parsed, said: "" };
            }
          } catch (error) {
            if (
              error instanceof AgyUnavailable &&
              error.signIn &&
              (await logHasNetworkAuthError(logFile))
            ) {
              throw new AgyUnavailable("Antigravity did not report quota", {
                detail: error.detail,
                cause: error,
              });
            }
            throw error;
          }
          return {
            quota: null,
            said: `${result.stdout}\n${result.stderr}`.trim(),
          };
        };

        let outcome = await invoke(["--log-file", logFile, "usage", "--json"]);
        if (outcome.quota) return outcome.quota;

        let said = outcome.said;
        if (!isAgySignInRequired(said) && !existsSync(logFile)) {
          outcome = await invoke(["usage", "--json"]);
          if (outcome.quota) return outcome.quota;
          said = outcome.said;
        }

        if (isAgySignInRequired(said)) {
          if (await logHasNetworkAuthError(logFile)) {
            throw new AgyUnavailable("Antigravity did not report quota", {
              detail: said || undefined,
            });
          }
          throw new AgyUnavailable("Sign in to Antigravity", {
            signIn: true,
            detail: said,
          });
        }
        throw new AgyUnavailable("Antigravity reported no quota", {
          detail: said || undefined,
        });
      } finally {
        if (tempDir) {
          await rm(tempDir, { recursive: true, force: true }).catch(() => {});
        }
      }
    },
  });
}

/** Disk persistence for `<root>/quota_cache.json` (identical format to Dart). */
export class AgyQuotaCache {
  readonly root: string;

  constructor(root: string) {
    this.root = root;
  }

  get filePath(): string {
    return path.join(this.root, "quota_cache.json");
  }

  readSync(): AgyQuota | null {
    try {
      if (!existsSync(this.filePath)) return null;
      const decoded = JSON.parse(readFileSync(this.filePath, "utf8")) as unknown;
      if (!decoded || typeof decoded !== "object" || Array.isArray(decoded)) {
        return null;
      }
      const parsed = agyQuotaFromJson(decoded as Record<string, unknown>);
      return isAgyQuotaEmpty(parsed) ? null : parsed;
    } catch {
      return null;
    }
  }

  async write(quota: AgyQuota): Promise<void> {
    try {
      if (!existsSync(this.root)) await mkdir(this.root, { recursive: true });
      const temp = `${this.filePath}.tmp.${process.pid}`;
      await writeFile(temp, JSON.stringify(agyQuotaToJson(quota)), "utf8");
      await rename(temp, this.filePath);
    } catch {
      // Best-effort persistence.
    }
  }

  async clear(): Promise<void> {
    try {
      if (existsSync(this.filePath)) await unlink(this.filePath);
    } catch {
      // Best-effort cleanup.
    }
  }
}

// --- Quota Windows (agy_quota_windows.dart + antigravity_api.dart) -----------

const EFFORT_WORDS: ReadonlyArray<readonly [string, string]> = [
  ["extra-high", "xhigh"],
  ["extra-low", "minimal"],
  ["xhigh", "xhigh"],
  ["minimal", "minimal"],
  ["low", "low"],
  ["medium", "medium"],
  ["high", "high"],
];

export function splitAntigravityId(id: string): [string, string | null] {
  for (const [word, level] of EFFORT_WORDS) {
    if (id.endsWith(`-${word}`) && id.length > word.length + 1) {
      return [id.slice(0, id.length - word.length - 1), level];
    }
  }
  return [id, null];
}

/** Normalizes a group display name ("Gemini Models" -> "Gemini", "Claude and GPT models" -> "Claude & GPT"). */
export function antigravityPoolName(name: string): string {
  let text = name.trim();
  if (text.toLowerCase().endsWith(" models")) {
    text = text.slice(0, text.length - " models".length).trim();
  }
  return text.replace(/ and /g, " & ");
}

export interface AgyQuotaWindow {
  usedPercent: number;
  minutes: number | null;
  resetsAt: Date | null;
  name: string | null;
}

function toQuotaWindow(
  group: AgyQuotaGroup,
  bucket: AgyQuotaBucket,
): AgyQuotaWindow {
  const pool = group.name.trim() ? antigravityPoolName(group.name) : "";
  const w = bucket.window.toLowerCase().trim();
  const minutes =
    w === "5h" || w === "five_hour"
      ? 300
      : w === "daily" || w === "24h" || w === "1d"
        ? 1440
        : w === "weekly" || w === "7d"
          ? 10080
          : null;
  let label: string | null;
  if (minutes === null) {
    const parts = [pool, bucket.name.trim()].filter((s) => s.length > 0);
    label = parts.join(" ");
  } else {
    label = pool || null;
  }
  return {
    usedPercent: Math.max(0, Math.min(100, bucketUsedFraction(bucket) * 100)),
    minutes,
    resetsAt: bucket.resetTime,
    name: label && label.length > 0 ? label : null,
  };
}

export function agyQuotaWindows(quota: AgyQuota): AgyQuotaWindow[] {
  const out: AgyQuotaWindow[] = [];
  for (const group of quota.groups) {
    for (const bucket of group.buckets) {
      out.push(toQuotaWindow(group, bucket));
    }
  }
  return out;
}

export function agyQuotaWindowsFor(
  quota: AgyQuota,
  model?: string | null,
  models: ReadonlyArray<{ id: string; label?: string | null }> = [],
): AgyQuotaWindow[] {
  if (!model) return agyQuotaWindows(quota);
  const matched = groupsForModel(quota.groups, model, models);
  const out: AgyQuotaWindow[] = [];
  for (const group of matched) {
    for (const bucket of group.buckets) {
      out.push(toQuotaWindow(group, bucket));
    }
  }
  return out;
}

export function agyQuotaLimitedUntil(
  windows: readonly AgyQuotaWindow[],
  now: Date = new Date(),
): Date | null {
  let latest: Date | null = null;
  const nowMs = now.getTime();
  for (const win of windows) {
    if (win.usedPercent < 100 || !win.resetsAt) continue;
    const ms = win.resetsAt.getTime();
    if (ms <= nowMs) continue;
    if (!latest || ms > latest.getTime()) latest = win.resetsAt;
  }
  return latest;
}

export function groupsForModel(
  groups: readonly AgyQuotaGroup[],
  model: string,
  models: ReadonlyArray<{ id: string; label?: string | null }>,
): AgyQuotaGroup[] {
  const [baseId] = splitAntigravityId(model);
  const label =
    models.find((m) => (m.id === model || m.id === baseId) && m.label)?.label ??
    null;
  const candidates = modelCandidates(model, label);

  const explicit = groups.filter((g) => listsModel(g, candidates));
  if (explicit.length > 0) return explicit;

  const owned = groups.filter((g) => ownsModel(g, candidates));
  if (owned.length > 0) return owned;

  const vendor = vendorOf(model);
  return groups.filter(
    (g) =>
      !isVersionedGroup(g) &&
      `${g.name} ${g.description ?? ""}`.toLowerCase().includes(vendor),
  );
}

function isVersionedGroup(group: AgyQuotaGroup): boolean {
  return /[0-9]/.test(antigravityPoolName(group.name));
}

function listsModel(group: AgyQuotaGroup, candidates: readonly string[]): boolean {
  if (!group.description) return false;
  const colon = group.description.indexOf(":");
  const tail = colon >= 0 ? group.description.slice(colon + 1) : group.description;
  for (const raw of tail.split(",")) {
    const listed = raw.trim().toLowerCase();
    if (!listed) continue;
    for (const candidate of candidates) {
      if (
        candidate === listed ||
        candidate.startsWith(`${listed} `) ||
        candidate.startsWith(`${listed}(`)
      ) {
        return true;
      }
    }
  }
  return false;
}

function ownsModel(group: AgyQuotaGroup, candidates: readonly string[]): boolean {
  const pool = antigravityPoolName(group.name);
  if (!/[0-9]/.test(pool)) return false;
  const lower = pool.toLowerCase();
  for (const candidate of candidates) {
    if (
      candidate === lower ||
      candidate.startsWith(`${lower} `) ||
      candidate.startsWith(`${lower}(`)
    ) {
      return true;
    }
  }
  return false;
}

function modelCandidates(modelId: string, modelLabel: string | null): string[] {
  const [baseId] = splitAntigravityId(modelId);
  const out: string[] = [];
  const add = (value: string | null | undefined) => {
    const clean = value?.trim().toLowerCase();
    if (clean && !out.includes(clean)) out.push(clean);
  };
  if (modelLabel) {
    add(modelLabel);
    add(modelLabel.replace(/\s*\([^)]+\)$/, ""));
  }
  add(baseId.replace(/-/g, " "));
  add(modelId.replace(/-/g, " "));
  return out;
}

function vendorOf(id: string): string {
  const lower = id.toLowerCase();
  if (lower.startsWith("gemini")) return "gemini";
  if (lower.startsWith("claude")) return "claude";
  if (lower.startsWith("gpt")) return "gpt";
  return lower.split("-", 1)[0] ?? lower;
}

// --- OAuth URL Parsing & Browser Shim ----------------------------------------

export interface AgyOAuthUrl {
  url: string;
  callbackPort: number | null;
  needsCode: boolean;
}

// eslint-disable-next-line no-control-regex
const ANSI_ESCAPES = /\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g;
const HTTPS_URL_PATTERN = /https:\/\/[^\s<>"'`]+/g;
const TRAILING_URL_PUNCTUATION = /[.,;:!?)\]}>'"]+$/;

function isLoopbackHost(host: string): boolean {
  let normalized = host.trim().toLowerCase();
  if (normalized.startsWith("[") && normalized.endsWith("]")) {
    normalized = normalized.slice(1, -1);
  }
  return (
    normalized === "127.0.0.1" ||
    normalized === "localhost" ||
    normalized === "::1"
  );
}

function extractCallbackPort(oauthUri: URL): number | null {
  const raw = oauthUri.searchParams.get("redirect_uri");
  if (!raw) return null;
  let redirect: URL;
  try {
    redirect = new URL(raw);
  } catch {
    return null;
  }
  if (redirect.protocol !== "http:") return null;
  if (!isLoopbackHost(redirect.hostname)) return null;
  if (!redirect.port) return null;
  const port = Number.parseInt(redirect.port, 10);
  if (!Number.isInteger(port) || port <= 0 || port > 65535) return null;
  return port;
}

/**
 * Extracts a Google or generic OAuth URL from a CLI output line (stripping
 * terminal ANSI escapes and trailing punctuation) along with any loopback
 * callback port from `redirect_uri`.
 */
export function parseAgyOAuthUrl(line: string): AgyOAuthUrl | null {
  const plain = line.replace(ANSI_ESCAPES, "");
  HTTPS_URL_PATTERN.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = HTTPS_URL_PATTERN.exec(plain)) !== null) {
    const cleaned = match[0].replace(TRAILING_URL_PUNCTUATION, "");
    let uri: URL;
    try {
      uri = new URL(cleaned);
    } catch {
      continue;
    }
    if (uri.protocol !== "https:" || !uri.hostname) continue;
    const isOAuth =
      uri.hostname.toLowerCase() === "accounts.google.com" ||
      uri.searchParams.has("redirect_uri") ||
      uri.searchParams.has("client_id");
    if (!isOAuth) continue;
    const callbackPort = extractCallbackPort(uri);
    return {
      url: cleaned,
      callbackPort,
      needsCode: callbackPort === null,
    };
  }
  return null;
}

/**
 * Rewrites the `redirect_uri` query parameter of an OAuth URL to point at
 * `http://127.0.0.1:<localPort>` when `localPort` differs from the original
 * loopback callback port. Leaves `oauthUrl` unchanged when the port already
 * matches or when `redirect_uri` is not an HTTP loopback URL.
 */
export function rewriteOAuthRedirectPort(
  oauthUrl: string,
  localPort: number,
): string {
  try {
    const uri = new URL(oauthUrl);
    const rawRedirect = uri.searchParams.get("redirect_uri");
    if (!rawRedirect) return oauthUrl;
    const redirect = new URL(rawRedirect);
    if (redirect.protocol !== "http:" || !isLoopbackHost(redirect.hostname)) {
      return oauthUrl;
    }
    const existingPort = redirect.port
      ? Number.parseInt(redirect.port, 10)
      : null;
    if (existingPort === localPort && redirect.hostname === "127.0.0.1") {
      return oauthUrl;
    }
    if (existingPort === localPort) {
      // Preserve `localhost:<port>` / `[::1]:<port>` when port is unchanged so
      // Google's strict redirect_uri check continues to match the CLI's token exchange.
      return oauthUrl;
    }
    const rewritten = `http://127.0.0.1:${localPort}${redirect.pathname}${redirect.search}${redirect.hash}`;
    uri.searchParams.set("redirect_uri", rewritten);
    return uri.toString();
  } catch {
    return oauthUrl;
  }
}

const ONBOARDING_LOG_PREFIX = "Opening browser for Google sign-in: ";
const ORIG_PATH_VAR = "BAOCODE_AGY_ORIG_PATH";
const FIRST_AFFECTED_VERSION: readonly [number, number, number] = [1, 5, 32];
const SEMVER_PREFIX = /^v?(\d+)\.(\d+)\.(\d+)/;

/**
 * Appends `useWebSocket=false` to a local Antigravity ACP onboarding URL
 * (`http://<loopback>:<port>/onboarding?...` with `acpOnboarding=1`) when it
 * does not already specify `useWebSocket`. Preserves existing query encoding
 * verbatim and inserts before `#fragment`.
 */
export function patchAgyOnboardingUrl(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  let uri: URL;
  try {
    uri = new URL(trimmed);
  } catch {
    return null;
  }
  const port = uri.port ? Number.parseInt(uri.port, 10) : 0;
  if (
    uri.protocol !== "http:" ||
    port <= 0 ||
    !isLoopbackHost(uri.hostname) ||
    uri.pathname !== "/onboarding"
  ) {
    return null;
  }
  if (
    uri.searchParams.get("acpOnboarding") !== "1" ||
    uri.searchParams.has("useWebSocket")
  ) {
    return null;
  }
  const hashIndex = trimmed.indexOf("#");
  if (hashIndex < 0) return `${trimmed}&useWebSocket=false`;
  return `${trimmed.slice(0, hashIndex)}&useWebSocket=false${trimmed.slice(hashIndex)}`;
}

/** Extracts and patches the onboarding URL from an `antigravity acp` log line. */
export function extractAgyOnboardingLogUrl(line: string): string | null {
  const idx = line.indexOf(ONBOARDING_LOG_PREFIX);
  if (idx < 0) return null;
  const rest = line.slice(idx + ONBOARDING_LOG_PREFIX.length).trimStart();
  if (!rest) return null;
  const token = rest.split(/\s+/, 1)[0] ?? "";
  return patchAgyOnboardingUrl(token);
}

/**
 * Whether `version` is `>= 1.5.32` (dropped HTTP fallback in the embedded
 * onboarding Hub frontend). Unknown or missing versions return `true`.
 */
export function isAgyWebSocketOnboardingRegression(
  version: string | null | undefined,
): boolean {
  const trimmed = version?.trim() ?? "";
  if (!trimmed) return true;
  const match = SEMVER_PREFIX.exec(trimmed);
  if (!match) return true;
  const major = Number.parseInt(match[1]!, 10);
  const minor = Number.parseInt(match[2]!, 10);
  const patch = Number.parseInt(match[3]!, 10);
  const [minMajor, minMinor, minPatch] = FIRST_AFFECTED_VERSION;
  if (major !== minMajor) return major > minMajor;
  if (minor !== minMinor) return minor > minMinor;
  return patch >= minPatch;
}

/**
 * Probes `/connect-websocket` on the local `ACPOnboardingHost` (bypassing any
 * HTTP proxy) to confirm it falls through to the SPA HTML page (`200 text/html`).
 */
export function isAgyOnboardingWebSocketMissing(
  onboardingUrl: string | URL,
  opts?: { timeoutMs?: number },
): Promise<boolean> {
  const timeoutMs = opts?.timeoutMs ?? 2_000;
  let parsed: URL;
  try {
    parsed =
      onboardingUrl instanceof URL ? onboardingUrl : new URL(onboardingUrl);
  } catch {
    return Promise.resolve(false);
  }
  return new Promise<boolean>((resolve) => {
    let settled = false;
    const finish = (value: boolean) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };
    const hostname =
      parsed.hostname.startsWith("[") && parsed.hostname.endsWith("]")
        ? parsed.hostname.slice(1, -1)
        : parsed.hostname;
    const req = http.request(
      {
        protocol: "http:",
        hostname,
        port: parsed.port ? Number.parseInt(parsed.port, 10) : 80,
        path: "/connect-websocket",
        method: "GET",
        agent: false,
        timeout: timeoutMs,
        headers: {
          Connection: "Upgrade",
          Upgrade: "websocket",
        },
      },
      (res) => {
        const contentType = String(res.headers["content-type"] ?? "");
        const mime = contentType.split(";", 1)[0]?.trim().toLowerCase();
        const isHtmlFallback = res.statusCode === 200 && mime === "text/html";
        res.resume();
        res.once("end", () => finish(isHtmlFallback));
        res.once("error", () => finish(false));
      },
    );
    req.once("upgrade", (_res, socket) => {
      socket.destroy();
      finish(false);
    });
    req.once("timeout", () => {
      req.destroy();
      finish(false);
    });
    req.once("error", () => finish(false));
    req.end();
  });
}

function posixShimScript(launcher: string): string {
  return `#!/bin/sh
if [ -n "\${${ORIG_PATH_VAR}+x}" ]; then
  export PATH="\$${ORIG_PATH_VAR}"
  unset ${ORIG_PATH_VAR}
fi
if [ -z "\$PATH" ]; then
  export PATH='/usr/bin:/bin'
fi
if [ "\$#" -eq 1 ]; then
  q="\${1%%#*}"
  case "\$q" in
    http://*)
      rest="\${q#http://}"
      hp="\${rest%%/*}"
      pathq="/\${rest#*/}"
      case "\$hp" in
        127.0.0.1:*|localhost:*|'[::1]:'*)
          port="\${hp##*:}"
          case "\$port" in
            ''|0|*[!0-9]*) ;;
            *)
              case "\$pathq" in
                '/onboarding?'*)
                  case "\$pathq" in
                    *'?'useWebSocket=*|*'&'useWebSocket=*) ;;
                    *'?'acpOnboarding=1|*'&'acpOnboarding=1|*'?'acpOnboarding=1'&'*|*'&'acpOnboarding=1'&'*)
                      case "\$1" in
                        *'#'*) set -- "\$q&useWebSocket=false#\${1#*#}" ;;
                        *) set -- "\$1&useWebSocket=false" ;;
                      esac
                      ;;
                  esac
                  ;;
              esac
              ;;
          esac
          ;;
      esac
      ;;
  esac
fi
exec ${launcher} "\$@"
`;
}

/**
 * Temporary `PATH` shim (`open` on macOS, `xdg-open` on Linux) scoped to a
 * single `antigravity acp` sign-in process to append `&useWebSocket=false` to
 * local `/onboarding?...&acpOnboarding=1` URLs.
 */
export class AgySignInBrowserShim {
  readonly directory: string;
  readonly environment: Record<string, string>;

  private constructor(directory: string, environment: Record<string, string>) {
    this.directory = directory;
    this.environment = environment;
  }

  static async prepare(
    baseEnvironment: Record<string, string>,
    opts?: { parent?: string; launcher?: string; platform?: string },
  ): Promise<AgySignInBrowserShim | null> {
    const platform = opts?.platform ?? process.platform;
    const name =
      opts?.launcher ??
      (isMacPlatform(platform)
        ? "open"
        : isLinuxPlatform(platform)
          ? "xdg-open"
          : null);
    if (!name) return null;

    let dir: string;
    try {
      dir = await mkdtemp(path.join(opts?.parent ?? tmpdir(), "baocode-agy-open-"));
    } catch {
      return null;
    }

    try {
      const scriptPath = path.join(dir, name);
      await writeFile(scriptPath, posixShimScript(name), "utf8");
      chmodSync(scriptPath, 0o700);
      const origPath = baseEnvironment.PATH ?? "";
      const nextEnv: Record<string, string> = {
        ...baseEnvironment,
        PATH: origPath ? `${dir}:${origPath}` : dir,
        [ORIG_PATH_VAR]: origPath,
      };
      return new AgySignInBrowserShim(dir, nextEnv);
    } catch {
      await rm(dir, { recursive: true, force: true }).catch(() => {});
      return null;
    }
  }

  async dispose(): Promise<void> {
    await rm(this.directory, { recursive: true, force: true }).catch(() => {});
  }
}

/**
 * Watches an `antigravity acp --log-file` log (used on Windows) and opens the
 * patched `useWebSocket=false` onboarding URL when `/connect-websocket` lacks
 * upgrade support.
 */
export class AgyOnboardingLogWatcher {
  readonly directory: string;
  readonly logFile: string;
  private readonly onUrl: (url: string) => Promise<void | boolean> | void;
  private readonly isWebSocketMissing: (url: string) => Promise<boolean>;
  private readonly openDelayMs: number;
  private readonly seen = new Set<string>();
  private readonly timer: ReturnType<typeof setInterval>;
  private offset = 0;
  private polling = false;
  private closed = false;

  private constructor(opts: {
    directory: string;
    logFile: string;
    onUrl: (url: string) => Promise<void | boolean> | void;
    isWebSocketMissing: (url: string) => Promise<boolean>;
    pollIntervalMs: number;
    openDelayMs: number;
  }) {
    this.directory = opts.directory;
    this.logFile = opts.logFile;
    this.onUrl = opts.onUrl;
    this.isWebSocketMissing = opts.isWebSocketMissing;
    this.openDelayMs = opts.openDelayMs;
    this.timer = setInterval(() => {
      void this.poll();
    }, opts.pollIntervalMs);
    this.timer.unref?.();
  }

  get arguments(): string[] {
    return ["--log-file", this.logFile];
  }

  static async start(opts: {
    onUrl: (url: string) => Promise<void | boolean> | void;
    isWebSocketMissing?: (url: string) => Promise<boolean>;
    pollIntervalMs?: number;
    openDelayMs?: number;
    parent?: string;
  }): Promise<AgyOnboardingLogWatcher | null> {
    let dir: string;
    try {
      dir = await mkdtemp(
        path.join(opts.parent ?? tmpdir(), "baocode-agy-signin-"),
      );
    } catch {
      return null;
    }
    return new AgyOnboardingLogWatcher({
      directory: dir,
      logFile: path.join(dir, "acp.log"),
      onUrl: opts.onUrl,
      isWebSocketMissing:
        opts.isWebSocketMissing ?? ((u) => isAgyOnboardingWebSocketMissing(u)),
      pollIntervalMs: opts.pollIntervalMs ?? 50,
      openDelayMs: opts.openDelayMs ?? 250,
    });
  }

  private async poll(): Promise<void> {
    if (this.closed || this.polling) return;
    this.polling = true;
    try {
      if (!existsSync(this.logFile)) return;
      const bytes = await readFile(this.logFile);
      if (this.closed || bytes.byteLength <= this.offset) return;
      let lastNewline = -1;
      for (let i = bytes.byteLength - 1; i >= this.offset; i--) {
        if (bytes[i] === 0x0a) {
          lastNewline = i;
          break;
        }
      }
      if (lastNewline < this.offset) return;
      const chunk = bytes.subarray(this.offset, lastNewline + 1).toString("utf8");
      this.offset = lastNewline + 1;
      for (const line of chunk.split(/\r?\n/)) {
        const patched = extractAgyOnboardingLogUrl(line);
        if (patched && !this.seen.has(patched)) {
          this.seen.add(patched);
          void this.handleUrl(patched);
        }
      }
    } catch {
      // Transient rotation/deletion.
    } finally {
      this.polling = false;
    }
  }

  private async handleUrl(patchedUrl: string): Promise<void> {
    if (this.closed) return;
    let missing = false;
    try {
      missing = await this.isWebSocketMissing(patchedUrl);
    } catch {
      missing = false;
    }
    if (!missing || this.closed) return;
    if (this.openDelayMs > 0) {
      await new Promise((r) => setTimeout(r, this.openDelayMs));
      if (this.closed) return;
    }
    try {
      await this.onUrl(patchedUrl);
    } catch {
      // Best-effort.
    }
  }

  async dispose(): Promise<void> {
    this.closed = true;
    clearInterval(this.timer);
    await rm(this.directory, { recursive: true, force: true }).catch(() => {});
  }
}

// --- Headless Remote OAuth Sign-In -------------------------------------------

export interface HeadlessRemoteSignInOptions {
  executable: string;
  geminiDir: string;
  environment: Record<string, string>;
  openUrl: (url: string) => Promise<boolean | void>;
  promptInput?: (opts: PromptInputOptions) => Promise<string | null>;
  forwardLoopback?: (
    remotePort: number,
  ) => Promise<{ localPort: number; id: string }>;
  closeLoopback?: (id: string) => Promise<void>;
  signal?: AbortSignal;
  timeoutMs?: number;
  hostName?: string;
  onProcess?: (proc: ReturnType<typeof Bun.spawn> | null) => void;
}

export function killProcessBestEffort(
  proc: ReturnType<typeof Bun.spawn>,
): void {
  try {
    if (isWindowsPlatform()) {
      Bun.spawn(["taskkill", "/pid", String(proc.pid), "/T", "/F"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
        windowsHide: true,
      });
    } else {
      proc.kill("SIGTERM");
    }
  } catch {
    try {
      proc.kill();
    } catch {
      // Ignore already exited.
    }
  }
}

async function readLines(
  stream: ReadableStream<Uint8Array>,
  onLine: (line: string) => void,
): Promise<void> {
  const reader = stream.getReader();
  const decoder = new TextDecoder("utf-8", { fatal: false });
  const parts: string[] = [];
  const emit = (raw: string) => {
    onLine(raw.endsWith("\r") ? raw.slice(0, -1) : raw);
  };
  const flush = (tail: string) => {
    if (parts.length === 0) return emit(tail);
    if (tail.length > 0) parts.push(tail);
    emit(parts.splice(0).join(""));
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

/**
 * Runs headless `antigravity acp --login` on a remote host:
 * - Extracts the OAuth URL from stdout/stderr via {@link parseAgyOAuthUrl}.
 * - When `callbackPort !== null`, opens a loopback tunnel via
 *   `forwardLoopback(callbackPort)` and launches the (port-rewritten when
 *   needed) URL via `openUrl`.
 * - Otherwise (or if loopback forwarding fails), opens the URL and prompts the
 *   user for the authorization code via `promptInput`, writing it to stdin.
 * - Always calls `closeLoopback` in `finally`.
 */
export async function runHeadlessRemoteSignIn(
  opts: HeadlessRemoteSignInOptions,
): Promise<void> {
  if (opts.signal?.aborted) {
    throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
      cancelled: true,
    });
  }
  await mkdir(opts.geminiDir, { recursive: true });
  if (opts.signal?.aborted) {
    throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
      cancelled: true,
    });
  }

  let proc: ReturnType<typeof Bun.spawn>;
  try {
    proc = Bun.spawn(
      [
        opts.executable,
        "acp",
        "--login",
        "--disable-telemetry",
        "--gemini-dir",
        opts.geminiDir,
      ],
      {
        env: {
          ...opts.environment,
          AGY_CLI_DISABLE_AUTO_UPDATE: "true",
        },
        stdin: "pipe",
        stdout: "pipe",
        stderr: "pipe",
        windowsHide: true,
      },
    );
  } catch (error) {
    throw new AgyUnavailable("Antigravity could not start", {
      detail: error instanceof Error ? error.message : String(error),
      cause: error,
    });
  }
  opts.onProcess?.(proc);

  let forwardId: string | null = null;
  let urlHandled = false;
  let finished = false;
  let cancelled = false;
  let timedOut = false;
  let urlError: AgyUnavailable | null = null;
  const recentLines: string[] = [];

  const cancelProc = () => {
    cancelled = true;
    killProcessBestEffort(proc);
  };
  opts.signal?.addEventListener("abort", cancelProc, { once: true });

  const timeoutMs = opts.timeoutMs ?? 10 * 60_000;
  let timer: ReturnType<typeof setTimeout> | undefined;
  if (timeoutMs > 0) {
    timer = setTimeout(() => {
      timedOut = true;
      killProcessBestEffort(proc);
    }, timeoutMs);
    timer.unref?.();
  }

  const handleOAuthUrl = async (info: AgyOAuthUrl) => {
    if (urlHandled || finished || cancelled) return;
    urlHandled = true;
    let bridgeActive = false;
    let targetUrl = info.url;
    try {
      if (info.callbackPort !== null && opts.forwardLoopback) {
        try {
          const forwarded = await opts.forwardLoopback(info.callbackPort);
          if (finished || cancelled) {
            await opts.closeLoopback?.(forwarded.id).catch(() => {});
            return;
          }
          forwardId = forwarded.id;
          bridgeActive = true;
          targetUrl = rewriteOAuthRedirectPort(info.url, forwarded.localPort);
        } catch {
          bridgeActive = false;
        }
      }

      if (finished || cancelled) return;
      await opts.openUrl(targetUrl);
      if (finished || cancelled) return;

      if (info.needsCode || !bridgeActive) {
        if (!opts.promptInput) {
          urlError = new AgyUnavailable(
            "Signing in to Antigravity requires entering an authorization code",
          );
          killProcessBestEffort(proc);
          return;
        }
        const host = opts.hostName?.trim();
        const code = await opts.promptInput({
          title: host
            ? {
                en: `Sign in to Antigravity on ${host}`,
                zh: `在 ${host} 上登录 Antigravity`,
                vi: `Đăng nhập Antigravity trên ${host}`,
              }
            : {
                en: "Sign in to Antigravity",
                zh: "登录 Antigravity",
                vi: "Đăng nhập Antigravity",
              },
          message: {
            en: "The Google sign-in page has been opened in your browser. Complete authorization, then paste the code or full callback URL below.",
            zh: "已在浏览器中打开 Google 登录页。完成授权后，请将页面显示的授权码或完整回调链接粘贴到下方。",
            vi: "Trang đăng nhập Google đã được mở trong trình duyệt. Hoàn tất xác thực rồi dán mã xác thực hoặc URL callback đầy đủ vào bên dưới.",
          },
          placeholder: {
            en: "Paste authorization code or callback URL",
            zh: "粘贴授权码或回调链接",
            vi: "Dán mã xác thực hoặc URL callback",
          },
          confirmLabel: {
            en: "Finish Sign In",
            zh: "完成登录",
            vi: "Hoàn tất đăng nhập",
          },
          secret: false,
        });
        if (finished || cancelled) return;
        const trimmed = code?.trim() ?? "";
        if (!trimmed) {
          cancelled = true;
          killProcessBestEffort(proc);
          return;
        }
        if (proc.stdin && typeof proc.stdin !== "number") {
          proc.stdin.write(`${trimmed}\n`);
          await proc.stdin.flush?.();
        }
      }
    } catch (error) {
      if (!finished && !cancelled) {
        urlError =
          error instanceof AgyUnavailable
            ? error
            : new AgyUnavailable("Signing in to Antigravity did not finish", {
                detail: error instanceof Error ? error.message : String(error),
                cause: error,
              });
        killProcessBestEffort(proc);
      }
    }
  };

  let pendingUrlTask: Promise<void> | null = null;
  const onLine = (line: string) => {
    recentLines.push(line);
    if (recentLines.length > 30) recentLines.shift();
    if (!urlHandled && !cancelled && !finished) {
      const info = parseAgyOAuthUrl(line);
      if (info) {
        pendingUrlTask = handleOAuthUrl(info);
      }
    }
  };

  try {
    const outDone =
      proc.stdout && typeof proc.stdout !== "number"
        ? readLines(proc.stdout, onLine)
        : Promise.resolve();
    const errDone =
      proc.stderr && typeof proc.stderr !== "number"
        ? readLines(proc.stderr, onLine)
        : Promise.resolve();

    const code = await proc.exited;
    finished = true;
    await Promise.race([
      Promise.allSettled([outDone, errDone]),
      new Promise((r) => setTimeout(r, 2_000)),
    ]);

    if (cancelled || opts.signal?.aborted) {
      throw new AgyUnavailable("Signing in to Antigravity was cancelled", {
        cancelled: true,
      });
    }
    if (timedOut) {
      throw new AgyUnavailable("Signing in to Antigravity timed out");
    }
    if (urlError) {
      throw urlError;
    }
    if (code !== 0) {
      const detail = recentLines.join("\n").trim();
      throw new AgyUnavailable("Signing in to Antigravity did not finish", {
        detail: detail || `Exit code ${code}`,
      });
    }
  } finally {
    finished = true;
    if (timer !== undefined) clearTimeout(timer);
    opts.signal?.removeEventListener("abort", cancelProc);
    opts.onProcess?.(null);
    if (forwardId !== null && opts.closeLoopback) {
      await opts.closeLoopback(forwardId).catch(() => {});
    }
    // Avoid unhandled rejection if the URL task was still unwinding.
    if (pendingUrlTask) {
      await Promise.race([
        (pendingUrlTask as Promise<void>).catch(() => {}),
        new Promise((r) => setTimeout(r, 100)),
      ]);
    }
  }
}

