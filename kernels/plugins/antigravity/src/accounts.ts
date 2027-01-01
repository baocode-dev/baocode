import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  statSync,
  unlinkSync,
} from "node:fs";
import path from "node:path";
import {
  AccountBalancer,
  buildBalanceOptions,
  defaultAccountUsedFraction,
  isAccountAvailable,
  type AccountBalanceCustomResolver,
  type BuiltinAccountBalanceStrategy,
  type PluginAccountBalanceOption,
  type PluginAccountInfo,
  type PluginAccountSelectParams,
  type PluginAccountSelectResult,
  type PluginAccountStatus,
  type PluginAccountsManifest,
  type PluginAccountsSnapshot,
} from "@baocode/kernel-sdk";
import {
  AgyAccountCache,
  AgyQuotaCache,
  type AgyModel,
  type AgyModelsCache,
  type AgyQuota,
  groupsForModel,
  isAgyQuotaEmpty,
  splitAntigravityId,
} from "./cli.ts";
import {
  COMPANION_TOKEN_RELATIVE,
  PRIMARY_TOKEN_RELATIVE,
  UNIFIED_SESSION_RELATIVE,
  UNIFIED_TOKEN_RELATIVE,
  maskEmail,
  parseAgyCredentialJson,
  writePrivateFile,
} from "./credentials.ts";
import { isAgySignInRequired } from "./release.ts";
import { buildAgyQuotaSnapshot } from "./status.ts";

/** Built-in declarative balance strategies supported by Antigravity. */
export const AGY_ACCOUNTS_MANIFEST: PluginAccountsManifest = Object.freeze({
  strategies: [
    "manual",
    "fill-first",
    "round-robin",
    "most-remaining",
  ] satisfies BuiltinAccountBalanceStrategy[],
  defaultStrategy: "fill-first",
  canToggle: true,
  canActivate: true,
  canRename: true,
  canReorder: true,
  supportsConcurrent: false,
});

/** All token files managed inside each Antigravity `--gemini-dir`. */
export const ACCOUNT_TOKEN_RELATIVES = [
  PRIMARY_TOKEN_RELATIVE,
  UNIFIED_TOKEN_RELATIVE,
  UNIFIED_SESSION_RELATIVE,
  COMPANION_TOKEN_RELATIVE,
] as const;

const SAFE_ACCOUNT_ID = /^[A-Za-z0-9_-]{1,64}$/;

/** Default cooldown applied when a quota error gives no explicit reset delay. */
export const DEFAULT_QUOTA_COOLDOWN_MS = 5 * 60_000;
/** Minimum cooldown applied so failover does not immediately bounce back. */
export const MIN_QUOTA_COOLDOWN_MS = 30_000;

/**
 * Remaining-fraction threshold below which an active quota bucket is treated
 * as still near-exhausted when reconciling runtime model-level limits.
 * Antigravity CLI can enforce `Individual quota reached` while `usage --json`
 * still reports a tiny non-zero `remaining_fraction` (e.g. `0.0057`).
 */
export const NEAR_ZERO_QUOTA_FRACTION = 0.05;

export type AgyFailoverErrorKind = "quota" | "auth";

export interface AgyFailoverClassification {
  readonly kind: AgyFailoverErrorKind;
  readonly resetUntilMs?: number;
}

export interface InlineAgyQuotaNotice {
  /** Trimmed inline quota warning emitted by `agy acp` as assistant text. */
  readonly notice: string;
  /** Substantive assistant text preceding the warning in the same block (empty when standalone). */
  readonly precedingText: string;
  readonly classification: AgyFailoverClassification;
}

const GO_DURATION_PART = /([0-9]+(?:\.[0-9]+)?)(ms|d|h|m|s)/gi;
const RESET_AFTER_PATTERN =
  /(?:reset(?:s)?\s+(?:after|in)|try\s+again\s+in|retry\s+(?:after|in))\s+([0-9dhms.\s]+?)(?=[.,;)\]\n]|$)/i;
const ISO_RESET_TIME_PATTERN =
  /(?:reset(?:s|\s+time)?(?:\s+at)?|until)\s*[:=]?\s*"?(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2}))"?/i;

/** Parses Go/protobuf duration strings such as `2d1h`, `1h43m56s`, `3600s`, `479.4ms`. */
export function parseGoDurationMs(raw: unknown): number | null {
  if (typeof raw !== "string") return null;
  const cleaned = raw.trim().replace(/\.$/, "").replace(/\s+/g, "");
  if (!cleaned) return null;
  GO_DURATION_PART.lastIndex = 0;
  let matchedLen = 0;
  let totalMs = 0;
  let match: RegExpExecArray | null;
  while ((match = GO_DURATION_PART.exec(cleaned)) !== null) {
    if (match.index !== matchedLen) return null;
    matchedLen += match[0].length;
    const value = Number.parseFloat(match[1]!);
    if (!Number.isFinite(value) || value < 0) return null;
    const unit = match[2]!.toLowerCase();
    totalMs +=
      unit === "d"
        ? value * 86_400_000
        : unit === "h"
          ? value * 3_600_000
          : unit === "m"
            ? value * 60_000
            : unit === "s"
              ? value * 1_000
              : value;
  }
  if (matchedLen !== cleaned.length || matchedLen === 0) return null;
  return Math.round(totalMs);
}

function extractDelayFromObject(value: unknown, depth = 0): number | null {
  if (depth > 6 || !value || typeof value !== "object") return null;
  if (Array.isArray(value)) {
    for (const item of value) {
      const hit = extractDelayFromObject(item, depth + 1);
      if (hit !== null) return hit;
    }
    return null;
  }
  const obj = value as Record<string, unknown>;
  for (const key of ["quotaResetDelay", "retryDelay", "retryAfter"]) {
    const raw = obj[key];
    if (typeof raw === "number" && Number.isFinite(raw) && raw > 0) {
      return Math.round(raw * 1_000);
    }
    const parsed = parseGoDurationMs(raw);
    if (parsed !== null) return parsed;
  }
  for (const key of ["quotaResetTimeStamp", "resetTime", "reset_time"]) {
    const raw = obj[key];
    if (typeof raw === "string") {
      const ts = Date.parse(raw);
      if (Number.isFinite(ts)) {
        const delta = ts - Date.now();
        if (delta > 0) return delta;
      }
    }
  }
  for (const child of Object.values(obj)) {
    if (child && typeof child === "object") {
      const hit = extractDelayFromObject(child, depth + 1);
      if (hit !== null) return hit;
    }
  }
  return null;
}

/**
 * Extracts a future quota reset timestamp (epoch ms) from an Antigravity error
 * message or structured RPC error payload, or `null` when none is reported.
 */
export function parseQuotaResetUntilMs(
  text: string,
  opts?: { data?: unknown; nowMs?: number },
): number | null {
  const nowMs = opts?.nowMs ?? Date.now();

  if (opts?.data !== undefined) {
    const fromData = extractDelayFromObject(opts.data);
    if (fromData !== null && fromData > 0) {
      return nowMs + Math.max(MIN_QUOTA_COOLDOWN_MS, fromData);
    }
  }

  const trimmed = text.trim();
  if (trimmed.startsWith("{")) {
    try {
      const decoded = JSON.parse(trimmed) as unknown;
      const fromJson = extractDelayFromObject(decoded);
      if (fromJson !== null && fromJson > 0) {
        return nowMs + Math.max(MIN_QUOTA_COOLDOWN_MS, fromJson);
      }
    } catch {
      // Not pure JSON; fall through to regex extraction.
    }
  }

  // Embedded JSON fields such as `"quotaResetDelay": "1h43m56s"`.
  const jsonField = /"(?:quotaResetDelay|retryDelay)"\s*:\s*"([^"]+)"/i.exec(text);
  if (jsonField?.[1]) {
    const ms = parseGoDurationMs(jsonField[1]);
    if (ms !== null && ms > 0) {
      return nowMs + Math.max(MIN_QUOTA_COOLDOWN_MS, ms);
    }
  }

  const words = RESET_AFTER_PATTERN.exec(text);
  if (words?.[1]) {
    const ms = parseGoDurationMs(words[1]);
    if (ms !== null && ms > 0) {
      return nowMs + Math.max(MIN_QUOTA_COOLDOWN_MS, ms);
    }
  }

  const iso = ISO_RESET_TIME_PATTERN.exec(text);
  if (iso?.[1]) {
    const ts = Date.parse(iso[1]);
    if (Number.isFinite(ts) && ts > nowMs) {
      return Math.max(nowMs + MIN_QUOTA_COOLDOWN_MS, ts);
    }
  }

  return null;
}

function serializeErrorData(data: unknown): string {
  if (data === undefined || data === null) return "";
  if (typeof data === "string") return data;
  try {
    return JSON.stringify(data);
  } catch {
    return String(data);
  }
}

/**
 * Classifies an Antigravity turn/RPC error to decide whether the runtime
 * should fail over to another enabled Google account.
 */
export function classifyAgyFailoverError(
  errorText: string,
  opts?: {
    data?: unknown;
    code?: number;
    signInRequired?: boolean;
    nowMs?: number;
  },
): AgyFailoverClassification | null {
  const nowMs = opts?.nowMs ?? Date.now();
  const dataText = serializeErrorData(opts?.data);
  const combined = dataText ? `${errorText}\n${dataText}` : errorText;
  const lower = combined.toLowerCase();

  if (opts?.signInRequired || isAgySignInRequired(combined)) {
    return { kind: "auth" };
  }

  const hasExplicitQuotaHint =
    lower.includes("quota_exhausted") ||
    lower.includes("exhausted your capacity") ||
    lower.includes("quota will reset") ||
    lower.includes("quota reached") ||
    lower.includes("insufficient_g1_credits_balance") ||
    lower.includes("out of quota") ||
    lower.includes("quota exceeded") ||
    lower.includes("quota limit") ||
    lower.includes("usage limit") ||
    lower.includes("weekly limit reached") ||
    lower.includes("5-hour limit reached") ||
    lower.includes("model quota") ||
    lower.includes("rate_limit_exceeded") ||
    lower.includes("rate limit") ||
    lower.includes("too many requests") ||
    /\b429\b/.test(combined) ||
    opts?.code === 429;

  // Match `antigravityRefuses` in Dart: plain "resource has been exhausted"
  // without quota/capacity/429 markers can indicate prompt refusal rather than
  // an exhausted account quota.
  const isBareRefusal =
    lower.includes("resource has been exhausted") && !hasExplicitQuotaHint;
  const hasResourceExhausted =
    !isBareRefusal &&
    (combined.includes("RESOURCE_EXHAUSTED") ||
      lower.includes("resource_exhausted"));

  if (!hasExplicitQuotaHint && !hasResourceExhausted) {
    return null;
  }

  const resetUntilMs =
    parseQuotaResetUntilMs(combined, { data: opts?.data, nowMs }) ??
    nowMs + DEFAULT_QUOTA_COOLDOWN_MS;
  return { kind: "quota", resetUntilMs };
}

const STANDALONE_WARNING_PREFIX = /^⚠️?\s+/;
const TRAILING_WARNING_LINE = /(?:\r?\n)(⚠️?\s+[^\r\n]{10,400})\s*$/;

/**
 * Detects an inline quota-exhausted notice emitted by `agy acp` as a normal
 * `agent_message_chunk` (e.g. `\n⚠ Individual quota reached. Please upgrade
 * your subscription to increase your limits. Resets in 41h22m33s.\n`) when
 * `session/prompt` resolves without throwing a JSON-RPC error.
 */
export function detectInlineAgyQuotaNotice(
  text: string,
  opts?: { nowMs?: number },
): InlineAgyQuotaNotice | null {
  if (!text) return null;
  const trimmed = text.trim();
  if (!trimmed) return null;

  if (
    STANDALONE_WARNING_PREFIX.test(trimmed) &&
    trimmed.length <= 500 &&
    !trimmed.includes("\n\n") &&
    !trimmed.includes("```")
  ) {
    const classification = classifyAgyFailoverError(trimmed, {
      nowMs: opts?.nowMs,
    });
    if (classification?.kind === "quota") {
      return {
        notice: trimmed,
        precedingText: "",
        classification,
      };
    }
    return null;
  }

  const trailing = TRAILING_WARNING_LINE.exec(text);
  if (!trailing?.[1]) return null;
  const line = trailing[1].trim();
  if (!line || line.includes("`")) return null;
  const preceding = text.slice(0, trailing.index);
  const fenceCount = preceding.match(/```/g)?.length ?? 0;
  if (fenceCount % 2 === 1) return null;
  const classification = classifyAgyFailoverError(line, {
    nowMs: opts?.nowMs,
  });
  if (classification?.kind !== "quota") return null;
  return {
    notice: line,
    precedingText: preceding.trimEnd(),
    classification,
  };
}

function stripPluginModelPrefix(
  model: string | null | undefined,
): string | undefined {
  let trimmed = model?.trim();
  if (!trimmed) return undefined;
  if (trimmed.startsWith("@plugin:")) {
    const slash = trimmed.indexOf("/");
    if (slash > 0 && slash < trimmed.length - 1) {
      trimmed = trimmed.slice(slash + 1).trim();
    }
  }
  return trimmed.length > 0 ? trimmed : undefined;
}

export function normalizeModelLimitKey(
  model: string | null | undefined,
): string {
  const trimmed = stripPluginModelPrefix(model);
  if (!trimmed || trimmed === "default") return "*";
  return splitAntigravityId(trimmed)[0].toLowerCase();
}

export interface StoredAgyAccount {
  id: string;
  label: string;
  email: string | null;
  plan: string | null;
  fingerprint: string | null;
  enabled: boolean;
  error: string | null;
  limitedUntil: number | null;
  modelLimitedUntil?: Record<string, number>;
  status: PluginAccountStatus;
  createdAt: number;
  updatedAt: number;
}

export interface StoredAgyAccountsState {
  version: 1;
  activeAccountId: string | null;
  balanceStrategy: string;
  balanceStrategyExplicit?: boolean;
  accounts: StoredAgyAccount[];
}

export function isValidAccountId(id: string): boolean {
  return SAFE_ACCOUNT_ID.test(id);
}

/** Reads the active OAuth token identity from an Antigravity `geminiDir`. */
export function readGeminiDirTokenIdentity(
  geminiDir: string,
): { fingerprint: string; email: string | null; isUnified: boolean } | null {
  const unifiedSession = path.join(
    geminiDir,
    ...UNIFIED_SESSION_RELATIVE.split("/"),
  );
  const unifiedToken = path.join(
    geminiDir,
    ...UNIFIED_TOKEN_RELATIVE.split("/"),
  );
  if (existsSync(unifiedSession) && existsSync(unifiedToken)) {
    try {
      const bytes = readFileSync(unifiedToken);
      if (bytes.byteLength > 0) {
        const meta = parseAgyCredentialJson(bytes);
        return { ...meta, isUnified: true };
      }
    } catch {
      // Fall through to legacy token.
    }
  }
  const primary = path.join(geminiDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
  if (existsSync(primary)) {
    try {
      const bytes = readFileSync(primary);
      if (bytes.byteLength > 0) {
        const meta = parseAgyCredentialJson(bytes);
        return { ...meta, isUnified: false };
      }
    } catch {
      // Fall through to companion token.
    }
  }
  const companion = path.join(geminiDir, COMPANION_TOKEN_RELATIVE);
  if (existsSync(companion)) {
    try {
      const bytes = readFileSync(companion);
      if (bytes.byteLength > 0) {
        const meta = parseAgyCredentialJson(bytes);
        return { ...meta, isUnified: false };
      }
    } catch {
      // Ignore unreadable companion.
    }
  }
  return null;
}

/** Whether `geminiDir` contains at least one non-empty OAuth token file. */
export function hasGeminiDirTokens(geminiDir: string): boolean {
  return readGeminiDirTokenIdentity(geminiDir) !== null;
}

/**
 * Copies all present token files from `srcDir` into `dstDir` atomically, and
 * removes stale opposite-format token files from `dstDir`.
 */
export function copyTokensBetweenDirs(
  srcDir: string,
  dstDir: string,
  opts?: { isWindows?: boolean },
): boolean {
  const win = opts?.isWindows;
  const present = new Set<string>();
  let copiedAny = false;

  // Write token payloads before the unified session marker so `agy` never
  // observes a marker pointing to a missing unified token.
  const writeOrder = [
    PRIMARY_TOKEN_RELATIVE,
    UNIFIED_TOKEN_RELATIVE,
    COMPANION_TOKEN_RELATIVE,
    UNIFIED_SESSION_RELATIVE,
  ] as const;

  for (const rel of writeOrder) {
    const src = path.join(srcDir, ...rel.split("/"));
    if (!existsSync(src)) continue;
    let bytes: Buffer;
    let mtimeMs: number;
    try {
      const st = statSync(src);
      if (!st.isFile()) continue;
      bytes = readFileSync(src);
      // Session marker can be empty; token files must be non-empty.
      if (rel !== UNIFIED_SESSION_RELATIVE && bytes.byteLength === 0) continue;
      mtimeMs = st.mtimeMs;
    } catch {
      continue;
    }
    const dst = path.join(dstDir, ...rel.split("/"));
    writePrivateFile(dst, bytes, { minModifiedMs: mtimeMs, isWindows: win });
    present.add(rel);
    if (rel !== UNIFIED_SESSION_RELATIVE) copiedAny = true;
  }

  // Remove stale token files not present in `srcDir` (marker first).
  const removeOrder = [
    UNIFIED_SESSION_RELATIVE,
    UNIFIED_TOKEN_RELATIVE,
    PRIMARY_TOKEN_RELATIVE,
    COMPANION_TOKEN_RELATIVE,
  ] as const;
  for (const rel of removeOrder) {
    if (present.has(rel)) continue;
    const dst = path.join(dstDir, ...rel.split("/"));
    try {
      if (existsSync(dst)) unlinkSync(dst);
    } catch {
      // Best-effort cleanup.
    }
  }

  return copiedAny;
}

/** Removes all Antigravity OAuth token files from `geminiDir`. */
export function clearGeminiDirTokens(geminiDir: string): void {
  const removeOrder = [
    UNIFIED_SESSION_RELATIVE,
    UNIFIED_TOKEN_RELATIVE,
    PRIMARY_TOKEN_RELATIVE,
    COMPANION_TOKEN_RELATIVE,
  ] as const;
  for (const rel of removeOrder) {
    const target = path.join(geminiDir, ...rel.split("/"));
    try {
      if (existsSync(target)) unlinkSync(target);
    } catch {
      // Best-effort cleanup.
    }
  }
}

function computeQuotaLimitedUntil(
  quota: AgyQuota | null,
  nowMs: number,
): number | null {
  if (!quota || isAgyQuotaEmpty(quota)) return null;
  let allGroupsExhausted = true;
  let earliestGroupRecovery: number | null = null;
  for (const group of quota.groups) {
    if (group.buckets.length === 0) continue;
    let groupExhaustedUntil: number | null = null;
    for (const bucket of group.buckets) {
      if (bucket.remainingFraction > 0) continue;
      const resetMs = bucket.resetTime?.getTime() ?? null;
      if (resetMs !== null && resetMs > nowMs) {
        if (groupExhaustedUntil === null || resetMs > groupExhaustedUntil) {
          groupExhaustedUntil = resetMs;
        }
      }
    }
    if (groupExhaustedUntil === null) {
      allGroupsExhausted = false;
    } else if (
      earliestGroupRecovery === null ||
      groupExhaustedUntil < earliestGroupRecovery
    ) {
      earliestGroupRecovery = groupExhaustedUntil;
    }
  }
  return allGroupsExhausted ? earliestGroupRecovery : null;
}

function modelLimitedUntil(
  quota: AgyQuota | null,
  models: readonly AgyModel[],
  model: string | undefined,
  nowMs: number,
): number | null {
  if (!quota || isAgyQuotaEmpty(quota)) return null;
  const cleanModel = stripPluginModelPrefix(model);
  const groups = cleanModel
    ? groupsForModel(quota.groups, cleanModel, models)
    : quota.groups;
  if (groups.length === 0) return computeQuotaLimitedUntil(quota, nowMs);
  let latest: number | null = null;
  for (const group of groups) {
    for (const bucket of group.buckets) {
      if (bucket.remainingFraction > 0) continue;
      const resetMs = bucket.resetTime?.getTime() ?? null;
      if (resetMs !== null && resetMs > nowMs) {
        if (latest === null || resetMs > latest) latest = resetMs;
      }
    }
  }
  return latest;
}

function hasNearZeroActiveBucket(
  group: AgyQuota["groups"][number],
  nowMs: number,
): boolean {
  for (const bucket of group.buckets) {
    if (!Number.isFinite(bucket.remainingFraction)) continue;
    const resetMs = bucket.resetTime?.getTime() ?? null;
    if (resetMs !== null && resetMs <= nowMs) continue;
    if (bucket.remainingFraction <= NEAR_ZERO_QUOTA_FRACTION) {
      return true;
    }
  }
  return false;
}

function nearZeroPoolLimitedUntil(
  quota: AgyQuota | null,
  models: readonly AgyModel[],
  model: string | undefined,
  nowMs: number,
): { nearZero: boolean; resetUntilMs: number | null } {
  if (!quota || isAgyQuotaEmpty(quota)) {
    return { nearZero: false, resetUntilMs: null };
  }
  const cleanModel = stripPluginModelPrefix(model);
  const groups = cleanModel
    ? groupsForModel(quota.groups, cleanModel, models)
    : quota.groups;
  let nearZero = false;
  let latest: number | null = null;
  for (const group of groups) {
    for (const bucket of group.buckets) {
      if (!Number.isFinite(bucket.remainingFraction)) continue;
      const resetMs = bucket.resetTime?.getTime() ?? null;
      if (resetMs !== null && resetMs <= nowMs) continue;
      if (bucket.remainingFraction <= NEAR_ZERO_QUOTA_FRACTION) {
        nearZero = true;
        if (resetMs !== null && (latest === null || resetMs > latest)) {
          latest = resetMs;
        }
      }
    }
  }
  return { nearZero, resetUntilMs: latest };
}

function slotRuntimeModelLimitedUntil(
  slot: StoredAgyAccount,
  quota: AgyQuota | null,
  models: readonly AgyModel[],
  model: string | undefined,
  nowMs: number,
): number | null {
  const cleanModel = stripPluginModelPrefix(model);
  let latest = modelLimitedUntil(quota, models, cleanModel, nowMs);
  const bump = (ts: number | null | undefined) => {
    if (typeof ts !== "number" || !Number.isFinite(ts) || ts <= nowMs) return;
    if (latest === null || ts > latest) latest = ts;
  };

  const map = slot.modelLimitedUntil;
  if (map) {
    bump(map["*"]);
    if (cleanModel) {
      const exactKey = cleanModel.toLowerCase();
      const baseKey = normalizeModelLimitKey(cleanModel);
      bump(map[exactKey]);
      bump(map[baseKey]);

      // Propagate runtime limit across models sharing the same Antigravity quota pool.
      if (quota && !isAgyQuotaEmpty(quota)) {
        const targetGroups = groupsForModel(quota.groups, cleanModel, models);
        if (targetGroups.length > 0) {
          const targetNames = new Set(targetGroups.map((g) => g.name));
          for (const [limitedKey, ts] of Object.entries(map)) {
            if (limitedKey === "*" || !Number.isFinite(ts) || ts <= nowMs) continue;
            const limitedGroups = groupsForModel(quota.groups, limitedKey, models);
            if (limitedGroups.some((g) => targetNames.has(g.name))) {
              bump(ts);
            }
          }
        }
      }
    }
  }
  return latest;
}

function computeEffectiveSlotLimitedUntil(
  slot: StoredAgyAccount,
  quota: AgyQuota | null,
  models: readonly AgyModel[],
  nowMs: number,
): number | null {
  let computed = computeQuotaLimitedUntil(quota, nowMs);
  const map = slot.modelLimitedUntil;
  if (map) {
    const wildcard = map["*"];
    if (typeof wildcard === "number" && Number.isFinite(wildcard) && wildcard > nowMs) {
      if (computed === null || wildcard > computed) computed = wildcard;
    }
    if (quota && !isAgyQuotaEmpty(quota)) {
      const nonEmptyGroups = quota.groups.filter((g) => g.buckets.length > 0);
      if (nonEmptyGroups.length > 0) {
        let allGroupsCovered = true;
        let earliestRecovery: number | null = null;
        for (const group of nonEmptyGroups) {
          let groupUntil: number | null = null;
          for (const bucket of group.buckets) {
            if (bucket.remainingFraction > 0) continue;
            const resetMs = bucket.resetTime?.getTime() ?? null;
            if (resetMs !== null && resetMs > nowMs) {
              if (groupUntil === null || resetMs > groupUntil) {
                groupUntil = resetMs;
              }
            }
          }
          for (const [limitedKey, ts] of Object.entries(map)) {
            if (!Number.isFinite(ts) || ts <= nowMs) continue;
            if (
              limitedKey === "*" ||
              groupsForModel(quota.groups, limitedKey, models).some(
                (g) => g.name === group.name,
              )
            ) {
              if (groupUntil === null || ts > groupUntil) groupUntil = ts;
            }
          }
          if (groupUntil === null) {
            allGroupsCovered = false;
            break;
          }
          if (earliestRecovery === null || groupUntil < earliestRecovery) {
            earliestRecovery = groupUntil;
          }
        }
        if (
          allGroupsCovered &&
          earliestRecovery !== null &&
          (computed === null || earliestRecovery > computed)
        ) {
          computed = earliestRecovery;
        }
      }
    }
  }
  if (slot.limitedUntil !== null && slot.limitedUntil > nowMs) {
    return computed !== null && computed > slot.limitedUntil
      ? computed
      : slot.limitedUntil;
  }
  return computed;
}

function pruneExpiredModelLimits(
  map: Record<string, number> | undefined,
  nowMs: number,
): Record<string, number> | undefined {
  if (!map) return undefined;
  const next: Record<string, number> = {};
  let count = 0;
  for (const [k, v] of Object.entries(map)) {
    if (typeof v === "number" && Number.isFinite(v) && v > nowMs) {
      next[k] = v;
      count++;
    }
  }
  return count > 0 ? next : undefined;
}

function modelUsedFraction(
  quota: AgyQuota | null,
  models: readonly AgyModel[],
  model: string | undefined,
  nowMs: number,
): number | null {
  if (!quota || isAgyQuotaEmpty(quota)) return null;
  const groups = model
    ? groupsForModel(quota.groups, model, models)
    : quota.groups;
  const targetGroups = groups.length > 0 ? groups : quota.groups;
  let maxUsed: number | null = null;
  for (const group of targetGroups) {
    for (const bucket of group.buckets) {
      if (!Number.isFinite(bucket.remainingFraction)) continue;
      let used = Math.max(0, Math.min(1, 1 - bucket.remainingFraction));
      const resetMs = bucket.resetTime?.getTime();
      if (resetMs !== undefined && resetMs <= nowMs) {
        used = 0;
      }
      if (maxUsed === null || used > maxUsed) {
        maxUsed = used;
      }
    }
  }
  return maxUsed;
}

export interface AgyAccountStoreOptions {
  isWindows?: boolean;
  now?: () => Date;
  manifest?: PluginAccountsManifest;
  customBalanceResolvers?: Record<string, AccountBalanceCustomResolver>;
}

/**
 * Disk-backed multi-account token vault and model-aware load balancer for
 * `@baocode/kernel-antigravity`.
 *
 * Layout under `<root>`:
 * - `<root>/accounts.json` — account registry, active id, and balance strategy
 * - `<root>/accounts/<id>/gemini/` — isolated OAuth token snapshot
 * - `<root>/accounts/<id>/account_cache.json` — per-account models cache
 * - `<root>/accounts/<id>/quota_cache.json` — per-account quota cache
 */
export class AgyAccountStore {
  readonly root: string;
  readonly isWindows: boolean;
  readonly manifest: PluginAccountsManifest;
  readonly balancer: AccountBalancer;
  private readonly nowFn: () => Date;

  private loaded = false;
  private state: StoredAgyAccountsState = {
    version: 1,
    activeAccountId: null,
    balanceStrategy: "fill-first",
    accounts: [],
  };

  constructor(root: string, opts: AgyAccountStoreOptions = {}) {
    this.root = root;
    this.isWindows = opts.isWindows ?? false;
    this.manifest = opts.manifest ?? AGY_ACCOUNTS_MANIFEST;
    this.nowFn = opts.now ?? (() => new Date());
    this.balancer = new AccountBalancer(opts.customBalanceResolvers);
    this.state.balanceStrategy = this.manifest.defaultStrategy ?? "fill-first";
  }

  get indexFile(): string {
    return path.join(this.root, "accounts.json");
  }

  get accountsDir(): string {
    return path.join(this.root, "accounts");
  }

  slotDir(accountId: string): string {
    if (!isValidAccountId(accountId)) {
      throw new Error(`Invalid Antigravity account id: "${accountId}"`);
    }
    return path.join(this.accountsDir, accountId);
  }

  slotGeminiDir(accountId: string): string {
    return path.join(this.slotDir(accountId), "gemini");
  }

  private ensureLoaded(): void {
    if (this.loaded) return;
    this.loaded = true;
    try {
      if (!existsSync(this.indexFile)) return;
      const raw = JSON.parse(readFileSync(this.indexFile, "utf8")) as unknown;
      if (!raw || typeof raw !== "object" || Array.isArray(raw)) return;
      const obj = raw as Record<string, unknown>;
      const accounts: StoredAgyAccount[] = [];
      if (Array.isArray(obj.accounts)) {
        for (const item of obj.accounts) {
          if (!item || typeof item !== "object" || Array.isArray(item)) continue;
          const rec = item as Record<string, unknown>;
          const id = typeof rec.id === "string" ? rec.id.trim() : "";
          if (!isValidAccountId(id)) continue;
          const email =
            typeof rec.email === "string" && rec.email.trim().length > 0
              ? rec.email.trim()
              : null;
          const label =
            typeof rec.label === "string" && rec.label.trim().length > 0
              ? rec.label.trim()
              : email
                ? maskEmail(email)
                : id;
          const status =
            rec.status === "ready" ||
            rec.status === "limited" ||
            rec.status === "signedOut" ||
            rec.status === "error"
              ? rec.status
              : "ready";
          const rawModelLimits = rec.modelLimitedUntil;
          let modelLimitedUntilMap: Record<string, number> | undefined;
          if (
            rawModelLimits &&
            typeof rawModelLimits === "object" &&
            !Array.isArray(rawModelLimits)
          ) {
            const parsed: Record<string, number> = {};
            let count = 0;
            for (const [k, v] of Object.entries(
              rawModelLimits as Record<string, unknown>,
            )) {
              const key = k.trim().toLowerCase();
              if (key && typeof v === "number" && Number.isFinite(v)) {
                parsed[key] = v;
                count++;
              }
            }
            if (count > 0) modelLimitedUntilMap = parsed;
          }
          accounts.push({
            id,
            label,
            email,
            plan:
              typeof rec.plan === "string" && rec.plan.trim().length > 0
                ? rec.plan.trim()
                : null,
            fingerprint:
              typeof rec.fingerprint === "string" &&
              rec.fingerprint.trim().length > 0
                ? rec.fingerprint.trim()
                : null,
            enabled: rec.enabled !== false,
            error:
              typeof rec.error === "string" && rec.error.trim().length > 0
                ? rec.error.trim()
                : null,
            limitedUntil:
              typeof rec.limitedUntil === "number" &&
              Number.isFinite(rec.limitedUntil)
                ? rec.limitedUntil
                : null,
            ...(modelLimitedUntilMap
              ? { modelLimitedUntil: modelLimitedUntilMap }
              : {}),
            status,
            createdAt:
              typeof rec.createdAt === "number" && Number.isFinite(rec.createdAt)
                ? rec.createdAt
                : this.nowFn().getTime(),
            updatedAt:
              typeof rec.updatedAt === "number" && Number.isFinite(rec.updatedAt)
                ? rec.updatedAt
                : this.nowFn().getTime(),
          });
        }
      }
      const rawActive =
        typeof obj.activeAccountId === "string" &&
        obj.activeAccountId.trim().length > 0
          ? obj.activeAccountId.trim()
          : null;
      const activeAccountId =
        rawActive && accounts.some((a) => a.id === rawActive)
          ? rawActive
          : (accounts[0]?.id ?? null);
      const defaultStrategy = this.manifest.defaultStrategy ?? "fill-first";
      const balanceStrategyExplicit = obj.balanceStrategyExplicit === true;
      let rawStrategy =
        typeof obj.balanceStrategy === "string" &&
        obj.balanceStrategy.trim().length > 0
          ? obj.balanceStrategy.trim()
          : defaultStrategy;
      // Migrate pre-0.1.3 default `"manual"` files (where the user never
      // explicitly picked manual mode) to the current default (`fill-first`)
      // so quota failover works out of the box after upgrading.
      if (
        rawStrategy === "manual" &&
        !balanceStrategyExplicit &&
        defaultStrategy !== "manual"
      ) {
        rawStrategy = defaultStrategy;
      }
      this.state = {
        version: 1,
        activeAccountId,
        balanceStrategy: rawStrategy,
        ...(balanceStrategyExplicit ? { balanceStrategyExplicit: true } : {}),
        accounts,
      };
    } catch {
      // Corrupt index starts empty and will be rebuilt on next write/adoption.
    }
  }

  private persist(): void {
    const payload = Buffer.from(
      `${JSON.stringify(this.state, null, 2)}\n`,
      "utf8",
    );
    writePrivateFile(this.indexFile, payload, { isWindows: this.isWindows });
  }

  get balanceStrategy(): string {
    this.ensureLoaded();
    return this.state.balanceStrategy;
  }

  get activeAccountId(): string | null {
    this.ensureLoaded();
    return this.state.activeAccountId;
  }

  get accounts(): readonly StoredAgyAccount[] {
    this.ensureLoaded();
    return this.state.accounts;
  }

  get balanceOptions(): PluginAccountBalanceOption[] {
    return buildBalanceOptions(this.manifest);
  }

  find(accountId: string): StoredAgyAccount | undefined {
    this.ensureLoaded();
    return this.state.accounts.find((a) => a.id === accountId);
  }

  activeAccount(): StoredAgyAccount | undefined {
    this.ensureLoaded();
    if (!this.state.activeAccountId) return undefined;
    return this.find(this.state.activeAccountId);
  }

  /** Whether `accountId`'s isolated slot directory currently contains token files. */
  hasSlotTokens(accountId: string): boolean {
    if (!isValidAccountId(accountId)) return false;
    return hasGeminiDirTokens(this.slotGeminiDir(accountId));
  }

  /**
   * Whether BaoCode's isolated vault currently holds at least one real token
   * file (either in `homeDir` or inside any account slot directory).
   */
  hasAnyStoredTokens(homeDir?: string): boolean {
    this.ensureLoaded();
    if (homeDir && hasGeminiDirTokens(homeDir)) return true;
    return this.state.accounts.some((account) =>
      hasGeminiDirTokens(this.slotGeminiDir(account.id)),
    );
  }

  /**
   * One-time adoption of a legacy single-account `<root>/home` token (and its
   * cached models/quota) into slot #1 when `accounts.json` has no accounts yet.
   */
  adoptExistingHomeIfNeeded(homeDir: string): StoredAgyAccount | null {
    this.ensureLoaded();
    if (this.state.accounts.length > 0) return null;
    const identity = readGeminiDirTokenIdentity(homeDir);
    if (!identity) return null;

    const legacyModels = new AgyAccountCache(this.root).readSync();
    const legacyQuota = new AgyQuotaCache(this.root).readSync();
    const email = identity.email ?? legacyModels?.account ?? null;
    const slot = this.upsertFromGeminiDir(homeDir, {
      email,
      makeActive: true,
    });
    if (slot) {
      if (legacyModels && legacyModels.models.length > 0) {
        void new AgyAccountCache(this.slotDir(slot.id)).write(legacyModels);
      }
      if (legacyQuota && !isAgyQuotaEmpty(legacyQuota)) {
        void new AgyQuotaCache(this.slotDir(slot.id)).write(legacyQuota);
      }
    }
    return slot;
  }

  /**
   * One-time migration of a Windows Credential Manager token payload into slot
   * #1 when neither `accounts.json` nor `<root>/home` has file tokens yet.
   */
  adoptRawTokenBytesIfNeeded(
    tokenBytes: Uint8Array,
    homeDir: string,
    opts?: { companionBytes?: Uint8Array },
  ): StoredAgyAccount | null {
    this.ensureLoaded();
    if (this.state.accounts.length > 0 || tokenBytes.byteLength === 0) {
      return null;
    }
    const slot = this.upsertFromTokenBytes(tokenBytes, {
      companionBytes: opts?.companionBytes,
      makeActive: true,
    });
    if (slot) {
      this.applySlotToHome(slot.id, homeDir);
    }
    return slot;
  }

  private upsertAccountRecord(
    identity: { fingerprint: string; email: string | null },
    writeTokens: (targetGeminiDir: string) => void,
    opts?: {
      email?: string | null;
      label?: string | null;
      plan?: string | null;
      makeActive?: boolean;
    },
  ): StoredAgyAccount {
    this.ensureLoaded();
    const email = (opts?.email?.trim() || identity.email || "").trim() || null;
    const normalizedEmail = email?.toLowerCase() ?? null;
    const nowMs = this.nowFn().getTime();

    let existing = normalizedEmail
      ? this.state.accounts.find(
          (a) => a.email?.toLowerCase() === normalizedEmail,
        )
      : undefined;
    if (!existing) {
      existing = this.state.accounts.find(
        (a) => a.fingerprint === identity.fingerprint,
      );
    }

    if (existing) {
      const targetGemini = this.slotGeminiDir(existing.id);
      mkdirSync(targetGemini, { recursive: true });
      writeTokens(targetGemini);
      if (email) existing.email = email;
      if (opts?.label?.trim()) {
        existing.label = opts.label.trim();
      } else if (email && (!existing.label || existing.label === existing.id)) {
        existing.label = maskEmail(email);
      }
      if (opts?.plan?.trim()) existing.plan = opts.plan.trim();
      existing.fingerprint = identity.fingerprint;
      existing.status = "ready";
      existing.error = null;
      existing.updatedAt = nowMs;
      if (opts?.makeActive || !this.state.activeAccountId) {
        this.state.activeAccountId = existing.id;
      }
      this.persist();
      return existing;
    }

    const seed = normalizedEmail ?? identity.fingerprint;
    const baseId = `acc_${createHash("sha256").update(seed).digest("hex").slice(0, 12)}`;
    let id = baseId;
    let suffix = 2;
    while (this.state.accounts.some((a) => a.id === id)) {
      id = `${baseId}_${suffix++}`;
    }

    const targetGemini = this.slotGeminiDir(id);
    mkdirSync(targetGemini, { recursive: true });
    writeTokens(targetGemini);

    const defaultLabel =
      opts?.label?.trim() ||
      (email ? maskEmail(email) : `Account ${this.state.accounts.length + 1}`);
    const created: StoredAgyAccount = {
      id,
      label: defaultLabel,
      email,
      plan: opts?.plan?.trim() || null,
      fingerprint: identity.fingerprint,
      enabled: true,
      error: null,
      limitedUntil: null,
      status: "ready",
      createdAt: nowMs,
      updatedAt: nowMs,
    };
    this.state.accounts.push(created);
    if (opts?.makeActive || !this.state.activeAccountId) {
      this.state.activeAccountId = created.id;
    }
    this.persist();
    return created;
  }

  /**
   * Saves or updates an account slot from `sourceGeminiDir`. Deduplicates by
   * normalized email (or token fingerprint when email is unavailable).
   */
  upsertFromGeminiDir(
    sourceGeminiDir: string,
    opts?: {
      email?: string | null;
      label?: string | null;
      plan?: string | null;
      makeActive?: boolean;
    },
  ): StoredAgyAccount | null {
    this.ensureLoaded();
    const identity = readGeminiDirTokenIdentity(sourceGeminiDir);
    if (!identity) return null;
    return this.upsertAccountRecord(
      identity,
      (targetGemini) => {
        copyTokensBetweenDirs(sourceGeminiDir, targetGemini, {
          isWindows: this.isWindows,
        });
      },
      opts,
    );
  }

  /**
   * Saves or updates an account slot from raw primary OAuth JSON bytes (e.g.
   * Windows Credential Manager). Deduplicates by normalized email (or token
   * fingerprint when email is unavailable) without touching unrelated slots.
   */
  upsertFromTokenBytes(
    tokenBytes: Uint8Array,
    opts?: {
      companionBytes?: Uint8Array;
      email?: string | null;
      label?: string | null;
      plan?: string | null;
      makeActive?: boolean;
    },
  ): StoredAgyAccount | null {
    this.ensureLoaded();
    if (tokenBytes.byteLength === 0) return null;
    const identity = parseAgyCredentialJson(tokenBytes);
    return this.upsertAccountRecord(
      identity,
      (targetGemini) => {
        clearGeminiDirTokens(targetGemini);
        writePrivateFile(
          path.join(targetGemini, ...PRIMARY_TOKEN_RELATIVE.split("/")),
          tokenBytes,
          { isWindows: this.isWindows },
        );
        if (opts?.companionBytes && opts.companionBytes.byteLength > 0) {
          writePrivateFile(
            path.join(targetGemini, COMPANION_TOKEN_RELATIVE),
            opts.companionBytes,
            { isWindows: this.isWindows },
          );
        }
      },
      opts,
    );
  }

  /**
   * Copies the latest refreshed tokens from live `homeDir` back into the
   * active account's vault slot before switching away or polling quota.
   * Refuses to overwrite the active slot when `homeDir`'s token belongs to a
   * different account (e.g. an older process sharing `homeDir` refreshed its
   * own token), returning it to its owning slot instead.
   */
  syncActiveToVault(homeDir: string): boolean {
    this.ensureLoaded();
    const active = this.activeAccount();
    if (!active) return false;
    const identity = readGeminiDirTokenIdentity(homeDir);
    if (!identity) return false;

    const activeEmail = active.email?.trim().toLowerCase() || null;
    const homeEmail = identity.email?.trim().toLowerCase() || null;
    const otherOwnerByEmail = homeEmail
      ? this.state.accounts.find(
          (a) =>
            a.id !== active.id && a.email?.trim().toLowerCase() === homeEmail,
        )
      : undefined;
    const activeGemini = this.slotGeminiDir(active.id);
    const activeTokenEmail =
      readGeminiDirTokenIdentity(activeGemini)?.email?.trim().toLowerCase() ||
      null;
    const emailMismatch =
      (activeEmail !== null && homeEmail !== null && activeEmail !== homeEmail) ||
      (activeEmail === null && otherOwnerByEmail !== undefined);
    // Only reject an email-less token when the active slot's own token file
    // actually embeds an email; probed-email accounts rotate refresh tokens
    // without an embedded email claim.
    const emailMissingMismatch =
      activeTokenEmail !== null &&
      homeEmail === null &&
      identity.fingerprint !== active.fingerprint;
    const otherOwnerByFingerprint =
      !emailMismatch &&
      !homeEmail &&
      identity.fingerprint !== active.fingerprint
        ? this.state.accounts.find(
            (a) => a.id !== active.id && a.fingerprint === identity.fingerprint,
          )
        : undefined;

    if (emailMismatch || emailMissingMismatch || otherOwnerByFingerprint) {
      const owner = otherOwnerByEmail ?? otherOwnerByFingerprint;
      if (owner) {
        const ownerGemini = this.slotGeminiDir(owner.id);
        mkdirSync(ownerGemini, { recursive: true });
        if (
          copyTokensBetweenDirs(homeDir, ownerGemini, {
            isWindows: this.isWindows,
          })
        ) {
          owner.fingerprint = identity.fingerprint;
          owner.updatedAt = this.nowFn().getTime();
          this.persist();
        }
      }
      // Restore the active slot's credentials into `homeDir` so the stale
      // foreign token does not linger for subsequent calls.
      if (hasGeminiDirTokens(activeGemini)) {
        copyTokensBetweenDirs(activeGemini, homeDir, {
          isWindows: this.isWindows,
        });
      }
      return false;
    }

    const targetGemini = activeGemini;
    mkdirSync(targetGemini, { recursive: true });
    const copied = copyTokensBetweenDirs(homeDir, targetGemini, {
      isWindows: this.isWindows,
    });
    if (copied) {
      active.fingerprint = identity.fingerprint;
      if (identity.email && !active.email) {
        active.email = identity.email;
        if (active.label === active.id) {
          active.label = maskEmail(identity.email);
        }
      }
      active.updatedAt = this.nowFn().getTime();
      this.persist();
    }
    return copied;
  }

  /** Copies `accountId`'s stored token files into live `homeDir`. */
  applySlotToHome(accountId: string, homeDir: string): boolean {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return false;
    const srcGemini = this.slotGeminiDir(slot.id);
    if (!hasGeminiDirTokens(srcGemini)) return false;
    mkdirSync(homeDir, { recursive: true });
    const copied = copyTokensBetweenDirs(srcGemini, homeDir, {
      isWindows: this.isWindows,
    });
    if (copied) {
      this.state.activeAccountId = slot.id;
      this.persist();
    }
    return copied;
  }

  /** Sets `activeAccountId` and swaps tokens into `homeDir`. */
  activate(accountId: string, homeDir: string): StoredAgyAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) {
      throw new Error(`Unknown Antigravity account: "${accountId}"`);
    }
    if (this.state.activeAccountId && this.state.activeAccountId !== target.id) {
      this.syncActiveToVault(homeDir);
    }
    if (!this.applySlotToHome(target.id, homeDir)) {
      throw new Error(
        `Stored credentials for account "${target.label}" are missing. Please sign in again.`,
      );
    }
    return target;
  }

  /** Deletes an account slot and falls back to the next available account. */
  remove(
    accountId: string,
    homeDir: string,
  ): { removed: StoredAgyAccount; nextActive: StoredAgyAccount | null } {
    this.ensureLoaded();
    const idx = this.state.accounts.findIndex((a) => a.id === accountId);
    if (idx < 0) {
      throw new Error(`Unknown Antigravity account: "${accountId}"`);
    }
    const [removed] = this.state.accounts.splice(idx, 1);
    this.balancer.forgetAccount(accountId);
    try {
      rmSync(this.slotDir(accountId), { recursive: true, force: true });
    } catch {
      // Best-effort cleanup.
    }

    let nextActive: StoredAgyAccount | null = null;
    if (this.state.activeAccountId === accountId) {
      const candidate =
        this.state.accounts.find((a) => a.enabled) ??
        this.state.accounts[0] ??
        null;
      if (candidate && this.applySlotToHome(candidate.id, homeDir)) {
        nextActive = candidate;
      } else {
        this.state.activeAccountId = null;
        clearGeminiDirTokens(homeDir);
      }
    } else if (this.state.activeAccountId) {
      nextActive = this.find(this.state.activeAccountId) ?? null;
    }

    this.persist();
    return { removed: removed!, nextActive };
  }

  setEnabled(accountId: string, enabled: boolean): StoredAgyAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) {
      throw new Error(`Unknown Antigravity account: "${accountId}"`);
    }
    target.enabled = enabled;
    target.updatedAt = this.nowFn().getTime();
    if (!enabled) this.balancer.forgetAccount(accountId);
    this.persist();
    return target;
  }

  rename(accountId: string, label: string): StoredAgyAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) {
      throw new Error(`Unknown Antigravity account: "${accountId}"`);
    }
    const trimmed = label.trim();
    if (!trimmed) {
      throw new Error("Account label must not be empty.");
    }
    target.label = trimmed;
    target.updatedAt = this.nowFn().getTime();
    this.persist();
    return target;
  }

  reorder(order: readonly string[]): void {
    this.ensureLoaded();
    if (order.length === 0) return;
    const byId = new Map(this.state.accounts.map((a) => [a.id, a]));
    const next: StoredAgyAccount[] = [];
    for (const id of order) {
      const hit = byId.get(id);
      if (hit) {
        next.push(hit);
        byId.delete(id);
      }
    }
    for (const rest of byId.values()) {
      next.push(rest);
    }
    this.state.accounts = next;
    this.persist();
  }

  setBalanceStrategy(strategy: string): string {
    this.ensureLoaded();
    const trimmed = strategy.trim();
    const allowed = new Set(this.balanceOptions.map((o) => o.id));
    if (!trimmed || !allowed.has(trimmed)) {
      throw new Error(`Unsupported balance strategy: "${strategy}"`);
    }
    this.state.balanceStrategy = trimmed;
    this.state.balanceStrategyExplicit = true;
    this.persist();
    return trimmed;
  }

  readSlotModels(accountId: string): AgyModelsCache | null {
    if (!this.find(accountId)) return null;
    return new AgyAccountCache(this.slotDir(accountId)).readSync();
  }

  async writeSlotModels(
    accountId: string,
    cache: AgyModelsCache,
  ): Promise<void> {
    const slot = this.find(accountId);
    if (!slot) return;
    await new AgyAccountCache(this.slotDir(accountId)).write(cache);
    if (cache.account && !slot.email) {
      slot.email = cache.account;
      if (slot.label === slot.id) {
        slot.label = maskEmail(cache.account);
      }
      slot.updatedAt = this.nowFn().getTime();
      this.persist();
    }
  }

  readSlotQuota(accountId: string): AgyQuota | null {
    if (!this.find(accountId)) return null;
    return new AgyQuotaCache(this.slotDir(accountId)).readSync();
  }

  async writeSlotQuota(accountId: string, quota: AgyQuota): Promise<void> {
    const slot = this.find(accountId);
    if (!slot) return;
    await new AgyQuotaCache(this.slotDir(accountId)).write(quota);
    const nowMs = this.nowFn().getTime();
    const models = this.readSlotModels(slot.id)?.models ?? constEmptyModels;

    // Reconcile runtime model-level limits with authoritative quota response:
    // drop limits whose pool now reports healthy remaining capacity, tighten
    // estimated cooldowns to the real reset time when exhausted, and preserve
    // runtime limits while a pool bucket remains near zero (Antigravity can
    // enforce `Individual quota reached` at ~0.5% remaining).
    const pruned = pruneExpiredModelLimits(slot.modelLimitedUntil, nowMs);
    if (pruned && !isAgyQuotaEmpty(quota)) {
      const reconciled: Record<string, number> = {};
      for (const [key, ts] of Object.entries(pruned)) {
        if (key === "*") {
          const allUntil = computeQuotaLimitedUntil(quota, nowMs);
          if (allUntil !== null) {
            reconciled[key] = allUntil;
          } else {
            const nonEmpty = quota.groups.filter((g) => g.buckets.length > 0);
            if (
              nonEmpty.length > 0 &&
              nonEmpty.every((g) => hasNearZeroActiveBucket(g, nowMs))
            ) {
              reconciled[key] = ts;
            }
          }
          continue;
        }
        const matchedGroups = groupsForModel(quota.groups, key, models);
        if (matchedGroups.length === 0) {
          reconciled[key] = ts;
          continue;
        }
        const realLimit = modelLimitedUntil(quota, models, key, nowMs);
        if (realLimit !== null) {
          reconciled[key] = realLimit;
          continue;
        }
        const nearZero = nearZeroPoolLimitedUntil(quota, models, key, nowMs);
        if (nearZero.nearZero) {
          reconciled[key] = nearZero.resetUntilMs ?? ts;
        }
      }
      slot.modelLimitedUntil =
        Object.keys(reconciled).length > 0 ? reconciled : undefined;
    } else {
      slot.modelLimitedUntil = pruned;
    }

    const limitedUntil = computeEffectiveSlotLimitedUntil(
      { ...slot, limitedUntil: null },
      quota,
      models,
      nowMs,
    );
    slot.limitedUntil = limitedUntil;
    slot.error = null;
    slot.status = limitedUntil !== null ? "limited" : "ready";
    slot.updatedAt = nowMs;
    this.persist();
  }

  /**
   * Records a runtime quota/rate-limit cooldown for `accountId` on `model`
   * (or across all models when `model` is omitted), drops sticky bindings for
   * that account, and updates `limitedUntil` when all known pools are covered.
   */
  markModelLimited(
    accountId: string,
    model: string | null | undefined,
    untilMs: number,
  ): void {
    const slot = this.find(accountId);
    if (!slot || !Number.isFinite(untilMs)) return;
    const nowMs = this.nowFn().getTime();
    if (untilMs <= nowMs) return;

    const key = normalizeModelLimitKey(model);
    const nextMap = pruneExpiredModelLimits(slot.modelLimitedUntil, nowMs) ?? {};
    const prev = nextMap[key];
    nextMap[key] = prev !== undefined && prev > untilMs ? prev : untilMs;
    slot.modelLimitedUntil = nextMap;

    const quota = this.readSlotQuota(slot.id);
    const models = this.readSlotModels(slot.id)?.models ?? constEmptyModels;
    const effectiveLimited = computeEffectiveSlotLimitedUntil(
      slot,
      quota,
      models,
      nowMs,
    );
    if (key === "*") {
      slot.limitedUntil =
        effectiveLimited !== null && effectiveLimited > untilMs
          ? effectiveLimited
          : untilMs;
      slot.status = "limited";
    } else if (effectiveLimited !== null) {
      slot.limitedUntil = effectiveLimited;
      slot.status = "limited";
    }

    slot.updatedAt = nowMs;
    this.balancer.forgetAccount(accountId);
    this.persist();
  }

  /** Whether `accountId` is currently eligible to serve requests for `model`. */
  isAccountModelAvailable(
    accountId: string,
    model: string | null | undefined,
    nowMs: number = this.nowFn().getTime(),
  ): boolean {
    const slot = this.find(accountId);
    if (!slot || !slot.enabled || slot.status === "signedOut") return false;
    const quota = this.readSlotQuota(slot.id);
    const models = this.readSlotModels(slot.id)?.models ?? constEmptyModels;
    const globalLimit = computeEffectiveSlotLimitedUntil(slot, quota, models, nowMs);
    if (globalLimit !== null && globalLimit > nowMs) return false;
    const mLimit = slotRuntimeModelLimitedUntil(
      slot,
      quota,
      models,
      model ?? undefined,
      nowMs,
    );
    return mLimit === null || mLimit <= nowMs;
  }

  /**
   * Returns the earliest recovery timestamp (epoch ms) when every enabled
   * signed-in account is currently limited for `model`, or `null` when at
   * least one account is available or no recovery time is known.
   */
  nextRecoveryForModel(
    model: string | null | undefined,
    nowMs: number = this.nowFn().getTime(),
  ): number | null {
    this.ensureLoaded();
    let earliest: number | null = null;
    for (const slot of this.state.accounts) {
      if (!slot.enabled || slot.status === "signedOut") continue;
      const quota = this.readSlotQuota(slot.id);
      const models = this.readSlotModels(slot.id)?.models ?? constEmptyModels;
      const globalLimit = computeEffectiveSlotLimitedUntil(slot, quota, models, nowMs);
      const mLimit = slotRuntimeModelLimitedUntil(
        slot,
        quota,
        models,
        model ?? undefined,
        nowMs,
      );
      const until =
        globalLimit !== null && mLimit !== null
          ? Math.max(globalLimit, mLimit)
          : (globalLimit ?? mLimit);
      if (until === null || until <= nowMs) return null;
      if (earliest === null || until < earliest) earliest = until;
    }
    return earliest;
  }

  markSlotError(
    accountId: string,
    error: string | null,
    opts?: { signedOut?: boolean },
  ): void {
    const slot = this.find(accountId);
    if (!slot) return;
    slot.error = error;
    if (opts?.signedOut) {
      slot.status = "signedOut";
      this.balancer.forgetAccount(accountId);
    } else if (error) {
      slot.status = "error";
    } else if (slot.status === "error" || slot.status === "signedOut") {
      slot.status = "ready";
    }
    slot.updatedAt = this.nowFn().getTime();
    this.persist();
  }

  /** Builds the Wire Protocol v2 `PluginAccountsSnapshot`. */
  toSnapshot(): PluginAccountsSnapshot {
    this.ensureLoaded();
    const nowMs = this.nowFn().getTime();
    const activeId = this.state.activeAccountId;
    const infos: PluginAccountInfo[] = this.state.accounts.map((slot) => {
      const quota = this.readSlotQuota(slot.id);
      const models = this.readSlotModels(slot.id)?.models ?? constEmptyModels;
      const quotaSnapshot =
        quota && !isAgyQuotaEmpty(quota)
          ? buildAgyQuotaSnapshot(quota, slot.email)
          : null;
      const limitedUntil = computeEffectiveSlotLimitedUntil(
        slot,
        quota,
        models,
        nowMs,
      );
      const status: PluginAccountStatus =
        slot.status === "signedOut"
          ? "signedOut"
          : limitedUntil !== null
            ? "limited"
            : slot.error
              ? "error"
              : "ready";
      return {
        id: slot.id,
        label: slot.label,
        email: slot.email ? maskEmail(slot.email) : null,
        plan: slot.plan,
        enabled: slot.enabled,
        active: slot.id === activeId,
        ...(quotaSnapshot ? { quotaGroups: quotaSnapshot.groups } : {}),
        quotaUpdatedAt: quota ? quota.fetchedAt.getTime() : null,
        limitedUntil,
        error: slot.error,
        status,
      };
    });
    return {
      accounts: infos,
      activeAccountId: activeId,
      balanceStrategy: this.state.balanceStrategy,
      balanceOptions: this.balanceOptions,
      canToggle: this.manifest.canToggle ?? true,
      canActivate: this.manifest.canActivate ?? true,
      canRename: this.manifest.canRename ?? true,
      canReorder: this.manifest.canReorder ?? true,
      supportsConcurrent: this.manifest.supportsConcurrent ?? false,
      updatedAt: nowMs,
    };
  }

  /**
   * Model-aware account selection combining SDK declarative strategies with
   * Antigravity's per-model quota pools (Gemini vs Claude/GPT) and any
   * plugin-custom strategies registered on `this.balancer`.
   */
  selectAccount(
    params: Pick<
      PluginAccountSelectParams,
      "sessionId" | "model" | "strategy" | "exclude"
    > & { peek?: boolean },
  ): PluginAccountSelectResult {
    const snapshot = this.toSnapshot();
    const nowMs = this.nowFn().getTime();
    const strategy = (
      params.strategy ||
      snapshot.balanceStrategy ||
      this.manifest.defaultStrategy ||
      "fill-first"
    ).trim();

    const slotById = new Map<string, StoredAgyAccount>();
    const slotQuotaById = new Map<string, AgyQuota | null>();
    const slotModelsById = new Map<string, readonly AgyModel[]>();
    for (const slot of this.state.accounts) {
      slotById.set(slot.id, slot);
      slotQuotaById.set(slot.id, this.readSlotQuota(slot.id));
      slotModelsById.set(
        slot.id,
        this.readSlotModels(slot.id)?.models ?? constEmptyModels,
      );
    }

    const pickOpts = {
      accounts: snapshot.accounts,
      strategy,
      activeAccountId: snapshot.activeAccountId,
      sessionId: params.sessionId,
      model: params.model,
      exclude: params.exclude,
      nowMs,
      isAvailable: (
        account: PluginAccountInfo,
        model: string | undefined,
        now: number,
      ) => {
        if (!isAccountAvailable(account, now)) return false;
        const slot = slotById.get(account.id);
        const quota = slotQuotaById.get(account.id) ?? null;
        const models = slotModelsById.get(account.id) ?? constEmptyModels;
        const modelLimit = slot
          ? slotRuntimeModelLimitedUntil(slot, quota, models, model, now)
          : modelLimitedUntil(quota, models, model, now);
        return modelLimit === null || modelLimit <= now;
      },
      usedFraction: (
        account: PluginAccountInfo,
        model: string | undefined,
        now: number,
      ) => {
        const quota = slotQuotaById.get(account.id) ?? null;
        const models = slotModelsById.get(account.id) ?? constEmptyModels;
        const byModel = modelUsedFraction(quota, models, model, now);
        return byModel !== null
          ? byModel
          : defaultAccountUsedFraction(account, now);
      },
    };
    return params.peek
      ? this.balancer.peek(pickOpts)
      : this.balancer.pick(pickOpts);
  }
}

const constEmptyModels: readonly AgyModel[] = Object.freeze([]);
