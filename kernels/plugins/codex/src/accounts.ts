import { createHash } from "node:crypto";
import {
  chmodSync,
  closeSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import path from "node:path";
import {
  buildBalanceOptions,
  defaultAccountUsedFraction,
  isAccountAvailable,
  type BuiltinAccountBalanceStrategy,
  type CredentialSyncResult,
  type KernelAccountsHandler,
  type KernelHostContext,
  type LocalizedText,
  type PluginAccountActionResult,
  type PluginAccountInfo,
  type PluginAccountSelectParams,
  type PluginAccountSelectResult,
  type PluginAccountStatus,
  type PluginAccountsManifest,
  type PluginAccountsSnapshot,
  type PluginQuotaGroup,
} from "@baocode/kernel-sdk";
import {
  collectHostSecrets,
  openCodex,
  parseCodexAuthFile,
  redactDiagnostics,
} from "./connection.ts";
import {
  codexClientRegistry,
  resolveCodexAuthConfig,
  type CodexAuthConfig,
} from "./shared_contracts.ts";
import { parseCodexQuotaGroups, signInCodexHome } from "./status.ts";

export const CODEX_ACCOUNTS_MANIFEST: PluginAccountsManifest = Object.freeze({
  strategies: [
    "manual",
    "fill-first",
    "round-robin",
    "most-remaining",
  ] satisfies BuiltinAccountBalanceStrategy[],
  defaultStrategy: "manual",
  canToggle: true,
  canActivate: true,
  canRename: true,
  canReorder: true,
  supportsConcurrent: true,
});

const SAFE_ACCOUNT_ID = /^[A-Za-z0-9_-]{1,64}$/;
const CODEX_CREDENTIAL_FORMAT = "codex-oauth-auth-v1";
const MAX_CREDENTIAL_BYTES = 256 * 1024;
const MAX_STICKY_SESSIONS = 2_000;

function t(en: string, zh: string, vi: string): LocalizedText {
  return { en, zh, vi };
}

export function maskEmail(email: string): string {
  const trimmed = email.trim();
  const at = trimmed.indexOf("@");
  if (at <= 0 || at >= trimmed.length - 1) return trimmed;
  const local = trimmed.slice(0, at);
  const domain = trimmed.slice(at);
  if (/\s/.test(local) || /\s/.test(domain)) return trimmed;
  if (local.length <= 3) return `${local[0]}***${domain}`;
  if (local.length === 4) return `${local[0]}***${local[3]}${domain}`;
  return `${local.slice(0, 2)}***${local.slice(local.length - 2)}${domain}`;
}

const ACCOUNT_READ_TIMEOUT_MS = 10_000;
const RATE_LIMITS_TIMEOUT_MS = 10_000;
export const MIN_CODEX_COOLDOWN_MS = 10_000;
export const DEFAULT_CODEX_COOLDOWN_MS = 5 * 60_000;
const QUOTA_BACKOFF_BASE_MS = 5_000;
const QUOTA_BACKOFF_MAX_MS = 60_000;

const SIGNED_OUT_ERROR =
  /your access token could not be refreshed|please log out and sign in again|not logged in|authentication required|sign in required/i;
const CODEX_QUOTA_ERROR =
  /usage_limit_reached|usageLimitExceeded|usage[\s_-]*limit|rate_limit_exceeded|rate[\s_-]*limit|too many requests|http\s*429|\b(?:status|code|error)\s*[:=]?\s*429\b|\b429\s+too\s+many\s+requests\b/i;

export type CodexFailoverClassification =
  | { kind: "quota"; resetUntilMs: number }
  | { kind: "auth" };

export type CodexAccountChangeReason =
  | "activate"
  | "add"
  | "remove"
  | "setEnabled"
  | "setBalance"
  | "signOut"
  | "sync";

export interface CodexAccountChangeEvent {
  reason: CodexAccountChangeReason;
  accountId?: string | null;
  activeAccountId: string | null;
  balanceStrategy: string;
}

export interface SelectCodexAccountOptions {
  strategy?: string;
  exclude?: ReadonlySet<string> | readonly string[];
  model?: string;
  nowMs?: number;
  peek?: boolean;
}

export interface ResolveCodexAccountOptions {
  sessionId?: string;
  model?: string;
  strategy?: string;
  exclude?: ReadonlySet<string> | readonly string[];
  requestedAccountId?: string | null;
  nowMs?: number;
}

export type ResolvedCodexAccountSelection = PluginAccountSelectResult;

export interface ParsedCodexAccountInfo {
  type: string;
  email: string | null;
  plan: string | null;
  workspaceName: string | null;
  usesCodexManagedCredentials?: boolean;
  signedOut: boolean;
}

export interface CodexSpendControlLimit {
  unit: "credit" | "usd";
  limit: string;
  used: string;
  remainingPercent: number;
  resetsAt: number | null;
  unlimited: boolean;
}

export interface CodexRateLimitMetadata {
  ordinaryUsageAllowed: boolean | null;
  spendControlReached: boolean | null;
  individualLimit: CodexSpendControlLimit | null;
  rateLimitReachedType: string | null;
  accountId: string | null;
}

function resolveAuthConfigSafe(ctx: KernelHostContext): CodexAuthConfig {
  if (ctx.config && ctx.secrets) return resolveCodexAuthConfig(ctx);
  return resolveCodexAuthConfig({
    ...ctx,
    config: ctx.config ?? {},
    secrets: ctx.secrets ?? {},
  });
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function asTrimmedString(value: unknown): string | null {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : null;
}

function normalizeModelKey(model?: string | null): string | null {
  if (typeof model !== "string") return null;
  const trimmed = model.trim().toLowerCase();
  return trimmed.length > 0 ? trimmed : null;
}

function epochSecondsToMs(raw: unknown): number | null {
  if (typeof raw !== "number" || !Number.isFinite(raw) || raw <= 0) return null;
  const ms = raw > 1e12 ? raw : raw * 1000;
  return Number.isFinite(new Date(ms).getTime()) ? ms : null;
}

export function parseCodexAccountResponse(result: Record<string, unknown>): ParsedCodexAccountInfo {
  const acct = asRecord(result.account);
  const type = asTrimmedString(acct?.type) ?? "";
  if (!type) {
    return {
      type: "",
      email: null,
      plan: null,
      workspaceName: null,
      signedOut: result.requiresOpenaiAuth !== false,
    };
  }
  if (type === "chatgpt") {
    return {
      type,
      email: asTrimmedString(acct?.email),
      plan: asTrimmedString(acct?.planType),
      workspaceName: asTrimmedString(acct?.workspaceName),
      signedOut: false,
    };
  }
  if (type === "amazonBedrock") {
    return {
      type,
      email: null,
      plan: null,
      workspaceName: null,
      usesCodexManagedCredentials: acct?.usesCodexManagedCredentials === true,
      signedOut: false,
    };
  }
  if (type === "gcp" || type === "apiKey") {
    return {
      type,
      email: null,
      plan: null,
      workspaceName: null,
      signedOut: false,
    };
  }
  return {
    type,
    email: asTrimmedString(acct?.email),
    plan: asTrimmedString(acct?.planType),
    workspaceName: asTrimmedString(acct?.workspaceName),
    signedOut: false,
  };
}

function parseSpendControlLimit(raw: unknown): CodexSpendControlLimit | null {
  const rec = asRecord(raw);
  if (!rec) return null;
  const limit = asTrimmedString(rec.limit);
  const used = asTrimmedString(rec.used);
  if (!limit || !used) return null;
  const unit: "credit" | "usd" = rec.unit === "usd" ? "usd" : "credit";
  const unlimited = limit.toLowerCase() === "unlimited";
  const remainingPercent =
    typeof rec.remainingPercent === "number" && Number.isFinite(rec.remainingPercent)
      ? Math.max(0, Math.min(100, rec.remainingPercent))
      : unlimited
        ? 100
        : 0;
  return {
    unit,
    limit,
    used,
    remainingPercent,
    resetsAt: epochSecondsToMs(rec.resetsAt),
    unlimited,
  };
}

export function parseCodexRateLimitMetadata(
  result: Record<string, unknown>,
): CodexRateLimitMetadata {
  const ordinaryUsageAllowed =
    typeof result.ordinaryUsageAllowed === "boolean" ? result.ordinaryUsageAllowed : null;
  const accountId = asTrimmedString(result.accountId);
  const snapshots: Record<string, unknown>[] = [];
  const primarySnap = asRecord(result.rateLimits);
  if (primarySnap) snapshots.push(primarySnap);
  const byId = asRecord(result.rateLimitsByLimitId);
  if (byId) {
    for (const value of Object.values(byId)) {
      const rec = asRecord(value);
      if (rec) snapshots.push(rec);
    }
  }

  let spendControlReached: boolean | null = null;
  let individualLimit: CodexSpendControlLimit | null = null;
  let rateLimitReachedType: string | null = null;

  for (const snap of snapshots) {
    if (typeof snap.spendControlReached === "boolean") {
      if (spendControlReached === null || snap.spendControlReached) {
        spendControlReached = snap.spendControlReached;
      }
    }
    if (!individualLimit) {
      const parsed = parseSpendControlLimit(snap.individualLimit);
      if (parsed) individualLimit = parsed;
    }
    if (!rateLimitReachedType) {
      const reached = asTrimmedString(snap.rateLimitReachedType);
      if (reached) rateLimitReachedType = reached;
    }
  }

  return {
    ordinaryUsageAllowed,
    spendControlReached,
    individualLimit,
    rateLimitReachedType,
    accountId,
  };
}

function mergeSparseObject(
  prev: Record<string, unknown> | null,
  next: Record<string, unknown> | null,
): Record<string, unknown> | null {
  if (!prev && !next) return null;
  if (!prev) return { ...next };
  if (!next) return { ...prev };
  const merged: Record<string, unknown> = { ...prev };
  for (const [key, value] of Object.entries(next)) {
    if (value !== undefined && value !== null) {
      merged[key] = value;
    }
  }
  return merged;
}

const SPARSE_NESTED_SNAPSHOT_KEYS = new Set([
  "primary",
  "secondary",
  "credits",
  "individualLimit",
]);

function mergeRateLimitSnapshot(
  prev: Record<string, unknown> | null,
  next: Record<string, unknown> | null,
): Record<string, unknown> {
  if (!prev && !next) return {};
  if (!prev) return { ...next };
  if (!next) return { ...prev };
  const out: Record<string, unknown> = { ...prev };
  for (const [key, value] of Object.entries(next)) {
    if (value === undefined || value === null) continue;
    if (SPARSE_NESTED_SNAPSHOT_KEYS.has(key)) {
      const prevSub = asRecord(out[key]);
      const nextSub = asRecord(value);
      out[key] = nextSub ? mergeSparseObject(prevSub, nextSub) : value;
    } else {
      out[key] = value;
    }
  }
  return out;
}

function isRateLimitsEnvelope(rec: Record<string, unknown> | null): boolean {
  if (!rec) return false;
  return (
    "rateLimits" in rec ||
    "rateLimitsByLimitId" in rec ||
    "ordinaryUsageAllowed" in rec ||
    "rateLimitResetCredits" in rec
  );
}

/**
 * Merges a sparse `account/rateLimits/updated` payload (either a raw
 * `RateLimitSnapshot` or a full response/notification envelope) into a
 * previously captured snapshot without clearing nullable metadata fields.
 */
export function mergeSparseRateLimits(
  prev: Record<string, unknown> | null | undefined,
  next: Record<string, unknown> | null | undefined,
): Record<string, unknown> {
  const prevRec = asRecord(prev);
  const nextRec = asRecord(next);
  if (!prevRec && !nextRec) return {};
  if (!prevRec) return { ...nextRec };
  if (!nextRec) return { ...prevRec };

  const envelopeMode = isRateLimitsEnvelope(prevRec) || isRateLimitsEnvelope(nextRec);
  if (!envelopeMode) {
    return mergeRateLimitSnapshot(prevRec, nextRec);
  }

  const prevEnv: Record<string, unknown> = isRateLimitsEnvelope(prevRec)
    ? prevRec
    : { rateLimits: prevRec };
  const nextEnv: Record<string, unknown> = isRateLimitsEnvelope(nextRec)
    ? nextRec
    : { rateLimits: nextRec };

  const out: Record<string, unknown> = { ...prevEnv };
  for (const [key, value] of Object.entries(nextEnv)) {
    if (key === "rateLimits" || key === "rateLimitsByLimitId") continue;
    if (value !== undefined && value !== null) {
      out[key] = value;
    }
  }

  const prevMap = asRecord(prevEnv.rateLimitsByLimitId);
  const nextMap = asRecord(nextEnv.rateLimitsByLimitId);
  const mergedById: Record<string, unknown> = prevMap ? { ...prevMap } : {};

  if (nextMap) {
    for (const [key, value] of Object.entries(nextMap)) {
      const nextSnap = asRecord(value);
      if (!nextSnap) continue;
      const prevSnap = asRecord(mergedById[key]);
      mergedById[key] = mergeRateLimitSnapshot(prevSnap, nextSnap);
    }
  }

  const prevSingle = asRecord(prevEnv.rateLimits);
  const nextSingle = asRecord(nextEnv.rateLimits);
  if (nextSingle) {
    const prevId = asTrimmedString(prevSingle?.limitId) ?? "codex";
    const nextId = asTrimmedString(nextSingle.limitId) ?? prevId;
    const sameBucket = !prevSingle || nextId === prevId;
    if (sameBucket) {
      const mergedSingle = mergeRateLimitSnapshot(prevSingle, nextSingle);
      out.rateLimits = mergedSingle;
      if (Object.keys(mergedById).length > 0 || prevMap || nextMap) {
        const existingInMap = asRecord(mergedById[nextId]);
        mergedById[nextId] = mergeRateLimitSnapshot(existingInMap ?? prevSingle, nextSingle);
      }
    } else {
      out.rateLimits = prevSingle;
      const existingInMap = asRecord(mergedById[nextId]);
      mergedById[nextId] = mergeRateLimitSnapshot(existingInMap, nextSingle);
    }
  } else if (prevSingle) {
    out.rateLimits = prevSingle;
  }

  if (Object.keys(mergedById).length > 0) {
    out.rateLimitsByLimitId = mergedById;
  }

  return out;
}

function parseDurationMs(clause: string): number {
  let totalMs = 0;
  const re =
    /(\d+(?:\.\d+)?)\s*(d|days?|h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?)\b/gi;
  let match: RegExpExecArray | null;
  while ((match = re.exec(clause)) !== null) {
    const value = Number(match[1]);
    if (!Number.isFinite(value) || value <= 0) continue;
    const unit = match[2]!.toLowerCase();
    if (unit.startsWith("d")) totalMs += value * 86_400_000;
    else if (unit.startsWith("h")) totalMs += value * 3_600_000;
    else if (unit.startsWith("m")) totalMs += value * 60_000;
    else if (unit.startsWith("s")) totalMs += value * 1_000;
  }
  return Math.round(totalMs);
}

/**
 * Extracts a quota reset timestamp from common Codex CLI error messages such as
 * `"Try again at 2:58 PM."`, `"Try again at Jan 1st, 2027 2:58 PM."`, or
 * `"try again in 15m"`. Returns `null` when no reset hint is present.
 */
export function parseCodexResetUntilMs(
  message: string,
  nowMs: number = Date.now(),
): number | null {
  const inMatch = /\btry again in\s+([^,;\n]+?)(?=\.\s|\.$|[,;\n]|$)/i.exec(message);
  if (inMatch?.[1]) {
    const ms = parseDurationMs(inMatch[1]);
    if (ms > 0) {
      return nowMs + Math.max(MIN_CODEX_COOLDOWN_MS, ms);
    }
  }

  const atMatch = /\btry again at\s+([^;\n]+?)(?=\.\s|\.$|,\s+(?!\d)|[;\n]|$)/i.exec(message);
  if (atMatch?.[1]) {
    const raw = atMatch[1].trim().replace(/[.,!]+$/, "").trim();
    // 1. Time-only form: "2:58 PM" or "14:58" or "2:58:30 PM"
    const timeOnly = /^(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(am|pm)?$/i.exec(raw);
    if (timeOnly) {
      let hours = Number(timeOnly[1]);
      const minutes = Number(timeOnly[2]);
      const seconds = timeOnly[3] ? Number(timeOnly[3]) : 0;
      const meridiem = timeOnly[4]?.toLowerCase();
      if (meridiem === "pm" && hours < 12) hours += 12;
      if (meridiem === "am" && hours === 12) hours = 0;
      if (hours >= 0 && hours < 24 && minutes >= 0 && minutes < 60 && seconds >= 0 && seconds < 60) {
        const candidate = new Date(nowMs);
        candidate.setHours(hours, minutes, seconds, 0);
        if (candidate.getTime() <= nowMs) {
          candidate.setDate(candidate.getDate() + 1);
        }
        return Math.max(nowMs + MIN_CODEX_COOLDOWN_MS, candidate.getTime());
      }
    }

    // 2. Date + optional time form: strip ordinal suffixes ("1st", "2nd", "3rd", "4th")
    const cleaned = raw.replace(/\b(\d{1,2})(?:st|nd|rd|th)\b/gi, "$1");
    let parsed = Date.parse(cleaned);
    if (!Number.isFinite(parsed) || parsed <= nowMs) {
      const hasYear = /\b\d{4}\b/.test(cleaned);
      if (!hasYear) {
        const withYear = (y: number) =>
          /\d{1,2}:\d{2}/.test(cleaned)
            ? cleaned.replace(/,?\s+(\d{1,2}:\d{2})/, `, ${y} $1`)
            : `${cleaned} ${y}`;
        const year = new Date(nowMs).getFullYear();
        const thisYear = Date.parse(withYear(year));
        if (Number.isFinite(thisYear) && thisYear > nowMs) {
          parsed = thisYear;
        } else {
          const nextYear = Date.parse(withYear(year + 1));
          if (Number.isFinite(nextYear) && nextYear > nowMs) {
            parsed = nextYear;
          }
        }
      }
    }
    if (Number.isFinite(parsed) && parsed > nowMs) {
      return Math.max(nowMs + MIN_CODEX_COOLDOWN_MS, parsed);
    }
  }

  return null;
}

/**
 * Classifies a Codex turn or RPC error to determine whether automatic account
 * failover should be attempted.
 */
export function classifyCodexFailoverError(
  message: string,
  nowMs: number = Date.now(),
): CodexFailoverClassification | null {
  const trimmed = message.trim();
  if (!trimmed) return null;
  if (SIGNED_OUT_ERROR.test(trimmed)) {
    return { kind: "auth" };
  }
  if (!CODEX_QUOTA_ERROR.test(trimmed)) {
    return null;
  }
  const resetUntilMs =
    parseCodexResetUntilMs(trimmed, nowMs) ?? nowMs + DEFAULT_CODEX_COOLDOWN_MS;
  return { kind: "quota", resetUntilMs };
}

export function formatCodexAccountDisplay(
  slot: Pick<StoredCodexAccount, "email" | "label"> | null | undefined,
): string | null {
  if (!slot) return null;
  return slot.email ? maskEmail(slot.email) : slot.label;
}

function writePrivateBytes(targetPath: string, bytes: Buffer): void {
  const isWin = process.platform === "win32";
  mkdirSync(path.dirname(targetPath), { recursive: true });
  const tempPath = `${targetPath}.tmp.${process.pid}.${Date.now()}.${Math.random()
    .toString(36)
    .slice(2, 8)}`;
  try {
    // Older Windows hosts misinterpret numeric O_CREAT and O_EXCL flags.
    const fd = openSync(tempPath, "wx", isWin ? 0o666 : 0o600);
    try {
      if (!isWin) chmodSync(tempPath, 0o600);
      let offset = 0;
      while (offset < bytes.byteLength) {
        offset += writeSync(fd, bytes, offset, bytes.byteLength - offset);
      }
    } finally {
      closeSync(fd);
    }
    renameSync(tempPath, targetPath);
  } catch (err) {
    try {
      if (existsSync(tempPath)) unlinkSync(tempPath);
    } catch {
      // Ignore cleanup error.
    }
    throw err;
  }
}

function writePrivateJson(targetPath: string, payload: unknown): void {
  writePrivateBytes(targetPath, Buffer.from(`${JSON.stringify(payload, null, 2)}\n`, "utf8"));
}

function computeLimitedUntil(
  groups: readonly PluginQuotaGroup[],
  nowMs: number,
): number | null {
  let latest: number | null = null;
  for (const group of groups) {
    for (const bucket of group.buckets) {
      if (bucket.remainingFraction > 0) continue;
      if (!bucket.resetTime) continue;
      const ms = Date.parse(bucket.resetTime);
      if (Number.isFinite(ms) && ms > nowMs) {
        if (latest === null || ms > latest) latest = ms;
      }
    }
  }
  return latest;
}

function mergeLimitedUntil(
  existingLimitedUntil: number | null | undefined,
  quotaGroups: readonly PluginQuotaGroup[],
  nowMs: number,
): number | null {
  const quotaLimited = computeLimitedUntil(quotaGroups, nowMs);
  const runtimeLimited =
    typeof existingLimitedUntil === "number" &&
    Number.isFinite(existingLimitedUntil) &&
    existingLimitedUntil > nowMs
      ? existingLimitedUntil
      : null;
  if (quotaLimited !== null && runtimeLimited !== null) {
    return Math.max(quotaLimited, runtimeLimited);
  }
  return quotaLimited ?? runtimeLimited;
}

function pruneModelLimitedUntil(
  map: Record<string, number> | undefined,
  nowMs: number,
): Record<string, number> | undefined {
  if (!map) return undefined;
  const active: Record<string, number> = {};
  let count = 0;
  for (const [key, until] of Object.entries(map)) {
    const norm = normalizeModelKey(key);
    if (!norm) continue;
    if (typeof until === "number" && Number.isFinite(until) && until > nowMs) {
      active[norm] = until;
      count++;
    }
  }
  return count > 0 ? active : undefined;
}

function parseModelLimitedUntil(raw: unknown): Record<string, number> | undefined {
  const rec = asRecord(raw);
  if (!rec) return undefined;
  const out: Record<string, number> = {};
  let count = 0;
  for (const [key, value] of Object.entries(rec)) {
    const norm = normalizeModelKey(key);
    if (!norm) continue;
    if (typeof value === "number" && Number.isFinite(value) && value > 0) {
      out[norm] = value;
      count++;
    }
  }
  return count > 0 ? out : undefined;
}

function modelUsedFraction(
  account: PluginAccountInfo,
  model: string | undefined,
  nowMs: number,
): number {
  const norm = normalizeModelKey(model);
  if (norm && account.quotaGroups && account.quotaGroups.length > 0) {
    const spaced = norm.replaceAll("-", " ");
    let maxUsed: number | null = null;
    for (const group of account.quotaGroups) {
      const desc =
        typeof group.description === "string" ? group.description.trim().toLowerCase() : "";
      const name = typeof group.name === "string" ? group.name.trim().toLowerCase() : "";
      if (desc !== spaced && desc !== norm && name !== norm && name !== spaced) continue;
      for (const bucket of group.buckets) {
        if (!Number.isFinite(bucket.remainingFraction)) continue;
        let used = Math.max(0, Math.min(1, 1 - bucket.remainingFraction));
        if (bucket.resetTime) {
          const resetMs = Date.parse(bucket.resetTime);
          if (Number.isFinite(resetMs) && resetMs <= nowMs) used = 0;
        }
        if (maxUsed === null || used > maxUsed) maxUsed = used;
      }
    }
    if (maxUsed !== null) return maxUsed;
  }
  return defaultAccountUsedFraction(account, nowMs) ?? 0;
}

export interface StoredCodexAccount {
  id: string;
  label: string;
  email: string | null;
  plan: string | null;
  workspaceName?: string | null;
  fingerprint: string | null;
  enabled: boolean;
  quotaGroups: PluginQuotaGroup[];
  quotaUpdatedAt: number | null;
  limitedUntil: number | null;
  modelLimitedUntil?: Record<string, number>;
  limitedError?: boolean;
  error: string | null;
  status: PluginAccountStatus;
  createdAt: number;
  updatedAt: number;
}

interface StoredCodexAccountsFile {
  version: 1;
  activeAccountId: string | null;
  balanceStrategy: string;
  accounts: StoredCodexAccount[];
}

interface FileSignature {
  exists: boolean;
  mtimeNs: bigint;
  ctimeNs: bigint;
  size: bigint;
  ino: bigint;
}

function readFileSignature(filePath: string): FileSignature {
  try {
    const st = statSync(filePath, { throwIfNoEntry: false, bigint: true });
    if (!st) {
      return { exists: false, mtimeNs: 0n, ctimeNs: 0n, size: 0n, ino: 0n };
    }
    return {
      exists: true,
      mtimeNs: st.mtimeNs,
      ctimeNs: st.ctimeNs,
      size: st.size,
      ino: st.ino,
    };
  } catch {
    return { exists: false, mtimeNs: 0n, ctimeNs: 0n, size: 0n, ino: 0n };
  }
}

function signaturesEqual(a: FileSignature | null, b: FileSignature): boolean {
  if (!a) return false;
  return (
    a.exists === b.exists &&
    a.mtimeNs === b.mtimeNs &&
    a.ctimeNs === b.ctimeNs &&
    a.size === b.size &&
    a.ino === b.ino
  );
}

/**
 * Per-account isolated `CODEX_HOME` store under `<pluginDataDir>/accounts/`.
 * Each slot owns its own `codex-home/auth.json`, allowing concurrent sessions
 * across multiple Codex accounts without clobbering `~/.codex/auth.json`.
 */
export class CodexAccountStore {
  readonly root: string;
  readonly manifest: PluginAccountsManifest;
  private loaded = false;
  private loadedSig: FileSignature | null = null;
  private rrCursor = 0;
  private readonly stickySessions = new Map<string, string>();
  private readonly listeners = new Set<(event: CodexAccountChangeEvent) => void>();
  private state: StoredCodexAccountsFile = {
    version: 1,
    activeAccountId: null,
    balanceStrategy: "manual",
    accounts: [],
  };

  constructor(root: string, manifest: PluginAccountsManifest = CODEX_ACCOUNTS_MANIFEST) {
    this.root = root;
    this.manifest = manifest;
    this.state.balanceStrategy = manifest.defaultStrategy ?? "manual";
  }

  onAccountChanged(listener: (event: CodexAccountChangeEvent) => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  emitAccountChanged(
    event: Omit<CodexAccountChangeEvent, "activeAccountId" | "balanceStrategy">,
  ): void {
    this.ensureLoaded();
    const payload: CodexAccountChangeEvent = {
      ...event,
      activeAccountId: this.state.activeAccountId,
      balanceStrategy: this.state.balanceStrategy,
    };
    for (const listener of [...this.listeners]) {
      try {
        listener(payload);
      } catch {
        // Isolate listener failures so account updates never break.
      }
    }
  }

  get indexFile(): string {
    return path.join(this.root, "accounts.json");
  }

  slotDir(accountId: string): string {
    if (!SAFE_ACCOUNT_ID.test(accountId)) {
      throw new Error(`Invalid Codex account id: "${accountId}"`);
    }
    return path.join(this.root, "accounts", accountId);
  }

  slotCodexHome(accountId: string): string {
    return path.join(this.slotDir(accountId), "codex-home");
  }

  private assertSlotDirOwnership(accountId: string): string {
    const dir = this.slotDir(accountId);
    const accountsRoot = path.resolve(this.root, "accounts");
    const resolvedDir = path.resolve(dir);
    const prefix = accountsRoot.endsWith(path.sep) ? accountsRoot : `${accountsRoot}${path.sep}`;
    const cmpDir = process.platform === "win32" ? resolvedDir.toLowerCase() : resolvedDir;
    const cmpPrefix = process.platform === "win32" ? prefix.toLowerCase() : prefix;
    if (!cmpDir.startsWith(cmpPrefix) || cmpDir === cmpPrefix) {
      throw new Error(`Refusing to modify path outside Codex accounts directory for "${accountId}".`);
    }
    return resolvedDir;
  }

  resetBalancerState(): void {
    this.stickySessions.clear();
    this.rrCursor = 0;
  }

  forgetAccountBinding(accountId: string): void {
    for (const [sessionId, bound] of this.stickySessions) {
      if (bound === accountId) this.stickySessions.delete(sessionId);
    }
  }

  forgetSessionBinding(sessionId: string): void {
    this.stickySessions.delete(sessionId);
  }

  private rememberSticky(sessionId: string, accountId: string): void {
    this.stickySessions.delete(sessionId);
    this.stickySessions.set(sessionId, accountId);
    if (this.stickySessions.size > MAX_STICKY_SESSIONS) {
      const oldest = this.stickySessions.keys().next().value;
      if (oldest !== undefined) this.stickySessions.delete(oldest);
    }
  }

  reloadIfChanged(): boolean {
    const sig = readFileSignature(this.indexFile);
    if (this.loaded && signaturesEqual(this.loadedSig, sig)) {
      return false;
    }
    const wasLoaded = this.loaded;
    this.loaded = true;
    this.loadedSig = sig;
    if (!sig.exists) {
      if (wasLoaded && this.state.accounts.length > 0) {
        this.state = {
          version: 1,
          activeAccountId: null,
          balanceStrategy: this.manifest.defaultStrategy ?? "manual",
          accounts: [],
        };
        this.resetBalancerState();
        return true;
      }
      return false;
    }
    try {
      const raw = JSON.parse(readFileSync(this.indexFile, "utf8")) as Record<string, unknown>;
      const accounts: StoredCodexAccount[] = [];
      if (Array.isArray(raw.accounts)) {
        for (const item of raw.accounts) {
          if (!item || typeof item !== "object" || Array.isArray(item)) continue;
          const rec = item as Record<string, unknown>;
          const id = typeof rec.id === "string" ? rec.id.trim() : "";
          if (!SAFE_ACCOUNT_ID.test(id)) continue;
          const email =
            typeof rec.email === "string" && rec.email.trim() ? rec.email.trim() : null;
          const label =
            typeof rec.label === "string" && rec.label.trim()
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
          const workspaceName = asTrimmedString(rec.workspaceName);
          const modelLimitedUntil = parseModelLimitedUntil(rec.modelLimitedUntil);
          accounts.push({
            id,
            label,
            email,
            plan: typeof rec.plan === "string" && rec.plan.trim() ? rec.plan.trim() : null,
            ...(workspaceName ? { workspaceName } : {}),
            fingerprint:
              typeof rec.fingerprint === "string" && rec.fingerprint.trim()
                ? rec.fingerprint.trim()
                : null,
            enabled: rec.enabled !== false,
            quotaGroups: Array.isArray(rec.quotaGroups)
              ? (rec.quotaGroups as PluginQuotaGroup[])
              : [],
            quotaUpdatedAt:
              typeof rec.quotaUpdatedAt === "number" && Number.isFinite(rec.quotaUpdatedAt)
                ? rec.quotaUpdatedAt
                : null,
            limitedUntil:
              typeof rec.limitedUntil === "number" && Number.isFinite(rec.limitedUntil)
                ? rec.limitedUntil
                : null,
            ...(modelLimitedUntil ? { modelLimitedUntil } : {}),
            limitedError:
              rec.limitedError === true ||
              (status === "limited" && typeof rec.limitedUntil === "number"),
            error: typeof rec.error === "string" && rec.error.trim() ? rec.error.trim() : null,
            status,
            createdAt: typeof rec.createdAt === "number" ? rec.createdAt : Date.now(),
            updatedAt: typeof rec.updatedAt === "number" ? rec.updatedAt : Date.now(),
          });
        }
      }
      const rawActive =
        typeof raw.activeAccountId === "string" && raw.activeAccountId.trim()
          ? raw.activeAccountId.trim()
          : null;
      const activeAccountId =
        rawActive && accounts.some((a) => a.id === rawActive)
          ? rawActive
          : (accounts[0]?.id ?? null);
      const balanceStrategy =
        typeof raw.balanceStrategy === "string" && raw.balanceStrategy.trim()
          ? raw.balanceStrategy.trim()
          : (this.manifest.defaultStrategy ?? "manual");
      const prevActive = this.state.activeAccountId;
      const prevStrategy = this.state.balanceStrategy;
      this.state = { version: 1, activeAccountId, balanceStrategy, accounts };
      if (wasLoaded) {
        if (prevActive !== activeAccountId || prevStrategy !== balanceStrategy) {
          this.resetBalancerState();
        } else {
          const validIds = new Set(
            accounts.filter((a) => a.enabled && a.status !== "signedOut").map((a) => a.id),
          );
          for (const [sessionId, bound] of this.stickySessions) {
            if (!validIds.has(bound)) this.stickySessions.delete(sessionId);
          }
        }
      }
      return true;
    } catch {
      // Keep prior in-memory state if a concurrent external write is mid-flush.
      return false;
    }
  }

  private ensureLoaded(): void {
    this.reloadIfChanged();
  }

  private persist(): void {
    const nowMs = Date.now();
    for (const slot of this.state.accounts) {
      const activeModels = pruneModelLimitedUntil(slot.modelLimitedUntil, nowMs);
      if (activeModels) slot.modelLimitedUntil = activeModels;
      else delete slot.modelLimitedUntil;
      if (!slot.workspaceName) delete slot.workspaceName;
    }
    writePrivateJson(this.indexFile, this.state);
    this.loaded = true;
    this.loadedSig = readFileSignature(this.indexFile);
  }

  get accounts(): readonly StoredCodexAccount[] {
    this.ensureLoaded();
    return this.state.accounts;
  }

  get activeAccountId(): string | null {
    this.ensureLoaded();
    return this.state.activeAccountId;
  }

  get balanceStrategy(): string {
    this.ensureLoaded();
    return this.state.balanceStrategy;
  }

  find(accountId: string): StoredCodexAccount | undefined {
    this.ensureLoaded();
    return this.state.accounts.find((a) => a.id === accountId);
  }

  getModelLimitedUntil(
    accountId: string,
    model?: string,
    nowMs: number = Date.now(),
  ): number | null {
    this.ensureLoaded();
    const norm = normalizeModelKey(model);
    if (!norm) return null;
    const slot = this.find(accountId);
    if (!slot?.modelLimitedUntil) return null;
    const until = slot.modelLimitedUntil[norm];
    return typeof until === "number" && Number.isFinite(until) && until > nowMs ? until : null;
  }

  isSlotAvailable(
    slot: StoredCodexAccount,
    model?: string,
    nowMs: number = Date.now(),
  ): boolean {
    if (!slot.enabled) return false;
    if (slot.status === "signedOut") return false;
    const globalLimited = mergeLimitedUntil(slot.limitedUntil, slot.quotaGroups, nowMs);
    if (globalLimited !== null && globalLimited > nowMs) return false;
    const norm = normalizeModelKey(model);
    if (norm && slot.modelLimitedUntil) {
      const modelUntil = slot.modelLimitedUntil[norm];
      if (typeof modelUntil === "number" && Number.isFinite(modelUntil) && modelUntil > nowMs) {
        return false;
      }
    }
    return true;
  }

  /**
   * Resolves the `CODEX_HOME` for `accountId` (or active account), or returns
   * `undefined` when no vault accounts have been configured yet or the target
   * slot is disabled/unavailable (never falling back to an unusable active slot).
   */
  resolveCodexHome(
    accountId?: string,
    opts?: { model?: string; nowMs?: number; allowInactive?: boolean },
  ): string | undefined {
    this.ensureLoaded();
    const nowMs = opts?.nowMs ?? Date.now();
    if (accountId !== undefined) {
      const slot = this.find(accountId);
      if (!slot) return undefined;
      if (!opts?.allowInactive && !this.isSlotAvailable(slot, opts?.model, nowMs)) {
        return undefined;
      }
      const dir = this.slotCodexHome(slot.id);
      return existsSync(dir) ? dir : undefined;
    }
    if (this.state.accounts.length === 0) return undefined;
    const targetId = this.state.activeAccountId;
    if (!targetId) return undefined;
    const slot = this.find(targetId);
    if (!slot) return undefined;
    if (!opts?.allowInactive && !this.isSlotAvailable(slot, opts?.model, nowMs)) {
      return undefined;
    }
    const dir = this.slotCodexHome(slot.id);
    return existsSync(dir) ? dir : undefined;
  }

  /**
   * Adopts an existing ambient `$CODEX_HOME/auth.json` (or `~/.codex/auth.json`)
   * into slot #1 when no vault accounts exist yet.
   */
  adoptAmbientIfNeeded(env: Record<string, string | undefined>): StoredCodexAccount | null {
    this.ensureLoaded();
    if (this.state.accounts.length > 0) return null;
    const userHome = (env.HOME ?? env.USERPROFILE ?? homedir()).trim();
    const sourceHome =
      (env.CODEX_HOME ?? "").trim() || (userHome ? path.join(userHome, ".codex") : "");
    if (!sourceHome) return null;
    const authFile = path.join(sourceHome, "auth.json");
    if (!existsSync(authFile)) return null;
    try {
      if (statSync(authFile).size === 0) return null;
    } catch {
      return null;
    }
    return this.upsertFromCodexHome(sourceHome, { makeActive: true });
  }

  upsertFromCodexHome(
    sourceCodexHome: string,
    opts?: {
      email?: string | null;
      plan?: string | null;
      workspaceName?: string | null;
      label?: string | null;
      quotaGroups?: PluginQuotaGroup[];
      quotaUpdatedAt?: number | null;
      makeActive?: boolean;
    },
  ): StoredCodexAccount | null {
    this.ensureLoaded();
    const authSrc = path.join(sourceCodexHome, "auth.json");
    const parsed = parseCodexAuthFile(authSrc);
    const email = (opts?.email?.trim() || parsed?.email || "").trim() || null;
    const plan = (opts?.plan?.trim() || parsed?.plan || "").trim() || null;
    const workspaceName = asTrimmedString(opts?.workspaceName);
    const fingerprint =
      parsed?.fingerprint ??
      (email ? createHash("sha256").update(email.toLowerCase()).digest("hex") : null);
    if (!parsed && !email) return null;

    const nowMs = Date.now();
    let existing = email
      ? this.state.accounts.find((a) => a.email?.toLowerCase() === email.toLowerCase())
      : undefined;
    if (!existing && fingerprint) {
      existing = this.state.accounts.find((a) => a.fingerprint === fingerprint);
    }

    const syncFiles = (targetHome: string) => {
      mkdirSync(targetHome, { recursive: true });
      if (existsSync(authSrc)) {
        const dstAuth = path.join(targetHome, "auth.json");
        copyFileSync(authSrc, dstAuth);
        if (process.platform !== "win32") chmodSync(dstAuth, 0o600);
      }
      const cfgSrc = path.join(sourceCodexHome, "config.toml");
      const cfgDst = path.join(targetHome, "config.toml");
      if (existsSync(cfgSrc) && !existsSync(cfgDst)) {
        copyFileSync(cfgSrc, cfgDst);
      }
    };

    if (existing) {
      syncFiles(this.slotCodexHome(existing.id));
      if (email) existing.email = email;
      if (plan) existing.plan = plan;
      if (workspaceName) existing.workspaceName = workspaceName;
      if (opts?.label?.trim()) existing.label = opts.label.trim();
      if (fingerprint) existing.fingerprint = fingerprint;
      if (opts?.quotaGroups) {
        existing.quotaGroups = opts.quotaGroups;
        existing.quotaUpdatedAt = opts.quotaUpdatedAt ?? nowMs;
        existing.limitedUntil = mergeLimitedUntil(existing.limitedUntil, opts.quotaGroups, nowMs);
      }
      const stillLimited =
        typeof existing.limitedUntil === "number" &&
        Number.isFinite(existing.limitedUntil) &&
        existing.limitedUntil > nowMs;
      if (!stillLimited) {
        existing.error = null;
        existing.limitedError = false;
      } else if (!existing.limitedError) {
        existing.error = null;
      }
      existing.status = stillLimited ? "limited" : "ready";
      existing.updatedAt = nowMs;
      if (opts?.makeActive || !this.state.activeAccountId) {
        this.state.activeAccountId = existing.id;
        this.resetBalancerState();
      }
      this.persist();
      return existing;
    }

    const seed = email?.toLowerCase() ?? fingerprint ?? `${nowMs}`;
    const baseId = `codex_${createHash("sha256").update(seed).digest("hex").slice(0, 12)}`;
    let id = baseId;
    let n = 2;
    while (this.state.accounts.some((a) => a.id === id)) {
      id = `${baseId}_${n++}`;
    }

    syncFiles(this.slotCodexHome(id));
    const quotaGroups = opts?.quotaGroups ?? [];
    const limitedUntil = computeLimitedUntil(quotaGroups, nowMs);
    const created: StoredCodexAccount = {
      id,
      label:
        opts?.label?.trim() ||
        (email ? maskEmail(email) : `Account ${this.state.accounts.length + 1}`),
      email,
      plan,
      ...(workspaceName ? { workspaceName } : {}),
      fingerprint,
      enabled: true,
      quotaGroups,
      quotaUpdatedAt: quotaGroups.length > 0 ? (opts?.quotaUpdatedAt ?? nowMs) : null,
      limitedUntil,
      error: null,
      status: limitedUntil !== null ? "limited" : "ready",
      createdAt: nowMs,
      updatedAt: nowMs,
    };
    this.state.accounts.push(created);
    if (opts?.makeActive || !this.state.activeAccountId) {
      this.state.activeAccountId = created.id;
      this.resetBalancerState();
    }
    this.persist();
    return created;
  }

  activate(accountId: string): StoredCodexAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    this.state.activeAccountId = target.id;
    this.resetBalancerState();
    this.persist();
    return target;
  }

  remove(accountId: string): { removed: StoredCodexAccount; nextActive: StoredCodexAccount | null } {
    this.ensureLoaded();
    const idx = this.state.accounts.findIndex((a) => a.id === accountId);
    if (idx < 0) throw new Error(`Unknown Codex account: "${accountId}"`);
    const targetDir = this.assertSlotDirOwnership(accountId);
    if (existsSync(targetDir)) {
      try {
        rmSync(targetDir, { recursive: true, force: true, maxRetries: 2, retryDelay: 25 });
      } catch (err) {
        const detail = redactDiagnostics(err instanceof Error ? err.message : String(err));
        throw new Error(`Failed to remove Codex account directory for "${accountId}": ${detail}`);
      }
    }
    const [removed] = this.state.accounts.splice(idx, 1);
    this.forgetAccountBinding(accountId);
    if (this.state.activeAccountId === accountId) {
      this.state.activeAccountId =
        this.state.accounts.find((a) => a.enabled)?.id ??
        this.state.accounts[0]?.id ??
        null;
      this.resetBalancerState();
    }
    const nextActive = this.state.activeAccountId
      ? (this.find(this.state.activeAccountId) ?? null)
      : null;
    this.persist();
    return { removed: removed!, nextActive };
  }

  async removeWithLock(
    accountId: string,
  ): Promise<{ removed: StoredCodexAccount; nextActive: StoredCodexAccount | null }> {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    const slotHome = this.slotCodexHome(accountId);
    return codexClientRegistry.withMaintenanceLock({ codexHome: slotHome }, async () => {
      return this.remove(accountId);
    });
  }

  setEnabled(accountId: string, enabled: boolean): StoredCodexAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    target.enabled = enabled;
    target.updatedAt = Date.now();
    if (!enabled) this.forgetAccountBinding(accountId);
    this.persist();
    return target;
  }

  rename(accountId: string, label: string): StoredCodexAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    const trimmed = label.trim();
    if (!trimmed) throw new Error("Account label must not be empty.");
    target.label = trimmed;
    target.updatedAt = Date.now();
    this.persist();
    return target;
  }

  reorder(order: readonly string[]): void {
    this.ensureLoaded();
    const byId = new Map(this.state.accounts.map((a) => [a.id, a]));
    const next: StoredCodexAccount[] = [];
    for (const id of order) {
      const hit = byId.get(id);
      if (hit) {
        next.push(hit);
        byId.delete(id);
      }
    }
    for (const rest of byId.values()) next.push(rest);
    this.state.accounts = next;
    this.persist();
  }

  setBalanceStrategy(strategy: string): string {
    this.ensureLoaded();
    const trimmed = strategy.trim();
    const allowed = new Set(buildBalanceOptions(this.manifest).map((o) => o.id));
    if (!trimmed || !allowed.has(trimmed)) {
      throw new Error(`Unsupported balance strategy: "${strategy}"`);
    }
    this.state.balanceStrategy = trimmed;
    this.resetBalancerState();
    this.persist();
    return trimmed;
  }

  updateSlotQuota(
    accountId: string,
    update: {
      email?: string | null;
      plan?: string | null;
      workspaceName?: string | null;
      quotaGroups?: PluginQuotaGroup[];
      spendControlReached?: boolean | null;
      individualLimitResetAt?: number | null;
      error?: string | null;
      signedOut?: boolean;
      extraSecrets?: readonly (string | undefined | null)[];
    },
  ): void {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return;
    const nowMs = Date.now();
    if (update.email) slot.email = update.email;
    if (update.plan) slot.plan = update.plan;
    if (update.workspaceName) slot.workspaceName = update.workspaceName;
    if (update.quotaGroups) {
      slot.quotaGroups = update.quotaGroups;
      slot.quotaUpdatedAt = nowMs;
      slot.limitedUntil = mergeLimitedUntil(slot.limitedUntil, update.quotaGroups, nowMs);
    }
    if (update.spendControlReached === true) {
      const spendReset =
        typeof update.individualLimitResetAt === "number" &&
        Number.isFinite(update.individualLimitResetAt) &&
        update.individualLimitResetAt > nowMs
          ? update.individualLimitResetAt
          : nowMs + DEFAULT_CODEX_COOLDOWN_MS;
      slot.limitedUntil =
        slot.limitedUntil !== null && slot.limitedUntil > nowMs
          ? Math.max(slot.limitedUntil, spendReset)
          : spendReset;
    }
    const activeCooldown =
      typeof slot.limitedUntil === "number" &&
      Number.isFinite(slot.limitedUntil) &&
      slot.limitedUntil > nowMs;
    if (update.error && update.error.trim()) {
      slot.error = redactDiagnostics(update.error.trim(), update.extraSecrets);
      slot.limitedError = false;
    } else if (activeCooldown && slot.limitedError) {
      // Preserve the runtime limit message while its cooldown is still active.
    } else {
      slot.error = null;
      slot.limitedError = false;
    }
    slot.status = update.signedOut
      ? "signedOut"
      : activeCooldown
        ? "limited"
        : slot.error
          ? "error"
          : "ready";
    if (slot.status === "signedOut" || activeCooldown) {
      this.forgetAccountBinding(accountId);
    }
    slot.updatedAt = nowMs;
    this.persist();
  }

  markSlotLimited(
    accountId: string,
    resetUntilMs: number,
    error?: string | null,
    model?: string | null,
    extraSecrets?: readonly (string | undefined | null)[],
  ): StoredCodexAccount | null {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return null;
    const nowMs = Date.now();
    const nextUntil =
      Number.isFinite(resetUntilMs) && resetUntilMs > nowMs
        ? resetUntilMs
        : nowMs + DEFAULT_CODEX_COOLDOWN_MS;
    const normModel = normalizeModelKey(model);
    if (normModel) {
      const existing = pruneModelLimitedUntil(slot.modelLimitedUntil, nowMs) ?? {};
      const prev = existing[normModel];
      existing[normModel] =
        typeof prev === "number" && Number.isFinite(prev) ? Math.max(prev, nextUntil) : nextUntil;
      slot.modelLimitedUntil = existing;
      slot.updatedAt = nowMs;
      this.persist();
      return slot;
    }

    const prevUntil =
      typeof slot.limitedUntil === "number" &&
      Number.isFinite(slot.limitedUntil) &&
      slot.limitedUntil > nowMs
        ? slot.limitedUntil
        : null;
    slot.limitedUntil = prevUntil !== null ? Math.max(prevUntil, nextUntil) : nextUntil;
    if (error !== undefined) {
      slot.error = error && error.trim() ? redactDiagnostics(error.trim(), extraSecrets) : null;
      slot.limitedError = Boolean(slot.error);
    }
    if (slot.status !== "signedOut") {
      slot.status = "limited";
    }
    this.forgetAccountBinding(accountId);
    slot.updatedAt = nowMs;
    this.persist();
    return slot;
  }

  recordAccountLimited(
    accountId: string,
    resetUntilMs: number,
    model?: string | null,
    error?: string | null,
    extraSecrets?: readonly (string | undefined | null)[],
  ): StoredCodexAccount | null {
    return this.markSlotLimited(accountId, resetUntilMs, error, model, extraSecrets);
  }

  markSlotSignedOut(
    accountId: string,
    error: string,
    extraSecrets?: readonly (string | undefined | null)[],
  ): StoredCodexAccount | null {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return null;
    const nowMs = Date.now();
    slot.status = "signedOut";
    const trimmed = error.trim();
    slot.error = trimmed ? redactDiagnostics(trimmed, extraSecrets) : "Sign in required";
    slot.limitedError = false;
    this.forgetAccountBinding(accountId);
    slot.updatedAt = nowMs;
    this.persist();
    return slot;
  }

  private classifyUnavailableReason(
    excluded: ReadonlySet<string>,
    model: string | undefined,
    nowMs: number,
  ): string {
    const candidates = this.state.accounts.filter((s) => !excluded.has(s.id));
    if (candidates.length === 0) return "no_available_account";
    if (candidates.every((s) => !s.enabled)) return "all_accounts_disabled";
    if (candidates.every((s) => !s.enabled || s.status === "signedOut")) {
      return "all_accounts_signed_out";
    }
    const normModel = normalizeModelKey(model);
    if (
      normModel &&
      candidates.some(
        (s) =>
          s.enabled &&
          s.status !== "signedOut" &&
          (s.modelLimitedUntil?.[normModel] ?? 0) > nowMs,
      )
    ) {
      return "all_accounts_model_limited";
    }
    return "all_accounts_limited";
  }

  /**
   * Pure, idempotent account selection that never advances round-robin state
   * or mutates sticky bindings. Call `commitAccountUse` when a session actually
   * starts using the selected account.
   */
  resolveSelection(opts?: ResolveCodexAccountOptions): ResolvedCodexAccountSelection {
    this.ensureLoaded();
    const nowMs = opts?.nowMs ?? Date.now();
    const strategy =
      asTrimmedString(opts?.strategy) ??
      asTrimmedString(this.state.balanceStrategy) ??
      "manual";
    const excluded =
      opts?.exclude instanceof Set ? opts.exclude : new Set(opts?.exclude ?? []);
    const model = opts?.model;

    const requested = asTrimmedString(opts?.requestedAccountId);
    if (requested) {
      const slot = this.find(requested);
      if (!slot) {
        throw new Error(`Codex account "${requested}" does not exist or was removed.`);
      }
      if (!slot.enabled) {
        throw new Error(`Codex account "${slot.label}" (${slot.id}) is disabled.`);
      }
      if (slot.status === "signedOut") {
        throw new Error(`Codex account "${slot.label}" (${slot.id}) is signed out.`);
      }
      if (!this.isSlotAvailable(slot, model, nowMs)) {
        throw new Error(
          `Codex account "${slot.label}" (${slot.id}) is currently rate-limited${
            model ? ` for model ${model}` : ""
          }.`,
        );
      }
      if (excluded.has(slot.id)) {
        throw new Error(`Codex account "${slot.label}" (${slot.id}) is excluded.`);
      }
      return { accountId: slot.id, strategy, reason: "explicit" };
    }

    if (this.state.accounts.length === 0) {
      return { accountId: null, strategy, reason: "no_accounts" };
    }

    const snapshot = this.toSnapshot(nowMs);
    const slotById = new Map(this.state.accounts.map((s) => [s.id, s]));
    const available = snapshot.accounts.filter((account) => {
      if (excluded.has(account.id)) return false;
      if (!isAccountAvailable(account, nowMs)) return false;
      const slot = slotById.get(account.id);
      return slot ? this.isSlotAvailable(slot, model, nowMs) : false;
    });

    if (available.length === 0) {
      return {
        accountId: null,
        strategy,
        reason: this.classifyUnavailableReason(excluded, model, nowMs),
      };
    }

    if (strategy === "manual") {
      const activeId = snapshot.activeAccountId;
      if (activeId) {
        if (excluded.has(activeId)) {
          return { accountId: null, strategy, reason: "active_account_excluded" };
        }
        const hit = available.find((account) => account.id === activeId);
        if (hit) return { accountId: hit.id, strategy };
        const activeSlot = slotById.get(activeId);
        const reason = !activeSlot?.enabled
          ? "active_account_disabled"
          : activeSlot.status === "signedOut"
            ? "active_account_signed_out"
            : "active_account_limited";
        return { accountId: null, strategy, reason };
      }
      return { accountId: available[0]!.id, strategy };
    }

    if (strategy === "fill-first") {
      return { accountId: available[0]!.id, strategy };
    }

    if (opts?.sessionId) {
      const kept = this.stickySessions.get(opts.sessionId);
      if (kept && available.some((account) => account.id === kept)) {
        return { accountId: kept, strategy, reason: "sticky" };
      }
    }

    if (strategy === "most-remaining") {
      const picked = available.reduce((best, next) => {
        const bestUsed = modelUsedFraction(best, model, nowMs);
        const nextUsed = modelUsedFraction(next, model, nowMs);
        return nextUsed < bestUsed ? next : best;
      });
      return { accountId: picked.id, strategy };
    }

    // `round-robin` (and fallback for unknown declarative strategy names) — read-only!
    const picked = available[this.rrCursor % available.length]!;
    return { accountId: picked.id, strategy };
  }

  /**
   * Commits actual account usage by a session: binds sticky session ownership
   * and advances the round-robin cursor when a new assignment is taken.
   */
  commitAccountUse(
    accountId: string,
    opts?: { sessionId?: string; model?: string; nowMs?: number },
  ): void {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return;
    const nowMs = opts?.nowMs ?? Date.now();
    const alreadySticky = opts?.sessionId
      ? this.stickySessions.get(opts.sessionId) === accountId
      : false;
    if (opts?.sessionId) {
      this.rememberSticky(opts.sessionId, accountId);
    }
    if (alreadySticky) return;
    const available = this.state.accounts.filter((s) =>
      this.isSlotAvailable(s, opts?.model, nowMs),
    );
    if (available.length === 0) return;
    const idx = available.findIndex((s) => s.id === accountId);
    if (idx >= 0) {
      this.rrCursor = (idx + 1) % available.length;
    } else {
      this.rrCursor = (this.rrCursor + 1) % available.length;
    }
  }

  selectNextAvailable(opts?: SelectCodexAccountOptions): StoredCodexAccount | null {
    const res = this.resolveSelection({
      strategy: opts?.strategy,
      exclude: opts?.exclude,
      model: opts?.model,
      nowMs: opts?.nowMs,
    });
    if (!res.accountId) return null;
    if (!opts?.peek) {
      this.commitAccountUse(res.accountId, {
        model: opts?.model,
        nowMs: opts?.nowMs,
      });
    }
    return this.find(res.accountId) ?? null;
  }

  toSnapshot(nowMs: number = Date.now()): PluginAccountsSnapshot {
    this.ensureLoaded();
    const activeId = this.state.activeAccountId;
    const accounts: PluginAccountInfo[] = this.state.accounts.map((slot) => {
      const limited = mergeLimitedUntil(slot.limitedUntil, slot.quotaGroups, nowMs);
      const effectiveError =
        limited === null &&
        (slot.limitedError === true ||
          (slot.limitedError === undefined && slot.status === "limited"))
          ? null
          : slot.error;
      const status: PluginAccountStatus =
        slot.status === "signedOut"
          ? "signedOut"
          : limited !== null
            ? "limited"
            : effectiveError
              ? "error"
              : "ready";
      const activeModelLimits = pruneModelLimitedUntil(slot.modelLimitedUntil, nowMs);
      const metadata: Record<string, unknown> = {};
      if (slot.workspaceName) metadata.workspaceName = slot.workspaceName;
      if (activeModelLimits) metadata.modelLimitedUntil = activeModelLimits;
      return {
        id: slot.id,
        label: slot.label,
        email: slot.email ? maskEmail(slot.email) : null,
        plan: slot.plan,
        enabled: slot.enabled,
        active: slot.id === activeId,
        ...(slot.quotaGroups.length > 0 ? { quotaGroups: slot.quotaGroups } : {}),
        quotaUpdatedAt: slot.quotaUpdatedAt,
        limitedUntil: limited,
        error: effectiveError,
        status,
        ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
      };
    });
    return {
      accounts,
      activeAccountId: activeId,
      balanceStrategy: this.state.balanceStrategy,
      balanceOptions: buildBalanceOptions(this.manifest),
      canToggle: this.manifest.canToggle ?? true,
      canActivate: this.manifest.canActivate ?? true,
      canRename: this.manifest.canRename ?? true,
      canReorder: this.manifest.canReorder ?? true,
      supportsConcurrent: this.manifest.supportsConcurrent ?? true,
      updatedAt: nowMs,
    };
  }
}

const stores = new Map<string, CodexAccountStore>();

interface InFlightQuotaRefresh {
  config: object | undefined;
  env: object | undefined;
  secrets: object | undefined;
  promise: Promise<PluginAccountActionResult>;
}

interface QuotaBackoffEntry {
  failures: number;
  nextAllowedAt: number;
  config: object | undefined;
  env: object | undefined;
}

const inFlightQuotaRefreshes = new Map<string, InFlightQuotaRefresh>();
const slotQuotaBackoffs = new Map<string, QuotaBackoffEntry>();

export function resetQuotaRefreshStateForTest(): void {
  inFlightQuotaRefreshes.clear();
  slotQuotaBackoffs.clear();
}

function emptyApiKeyAccountsSnapshot(nowMs: number = Date.now()): PluginAccountsSnapshot {
  return {
    accounts: [],
    activeAccountId: null,
    balanceStrategy: CODEX_ACCOUNTS_MANIFEST.defaultStrategy ?? "manual",
    balanceOptions: buildBalanceOptions(CODEX_ACCOUNTS_MANIFEST),
    canToggle: CODEX_ACCOUNTS_MANIFEST.canToggle ?? true,
    canActivate: CODEX_ACCOUNTS_MANIFEST.canActivate ?? true,
    canRename: CODEX_ACCOUNTS_MANIFEST.canRename ?? true,
    canReorder: CODEX_ACCOUNTS_MANIFEST.canReorder ?? true,
    supportsConcurrent: CODEX_ACCOUNTS_MANIFEST.supportsConcurrent ?? true,
    updatedAt: nowMs,
  };
}

function apiKeyModeActionError(): PluginAccountActionResult {
  return {
    ok: false,
    message: t(
      "Switch Authentication mode to Codex Account (OAuth) to manage OAuth accounts.",
      "请先将认证方式切回「Codex 账号（OAuth）」再管理 OAuth 账号。",
      "Chuyển chế độ xác thực sang Tài khoản Codex (OAuth) để quản lý tài khoản OAuth.",
    ),
    accounts: emptyApiKeyAccountsSnapshot(),
  };
}

function clearSlotBackoff(storeRoot: string, accountId?: string): void {
  if (accountId) {
    slotQuotaBackoffs.delete(`${storeRoot}:${accountId}`);
    return;
  }
  const prefix = `${storeRoot}:`;
  for (const key of slotQuotaBackoffs.keys()) {
    if (key.startsWith(prefix)) slotQuotaBackoffs.delete(key);
  }
}

export function codexAccountStoreFor(ctx: KernelHostContext): CodexAccountStore {
  const pluginDataDir = ctx.pluginDataDir?.trim();
  const dataDir = ctx.dataDir?.trim();
  if (!pluginDataDir && !dataDir) {
    throw new Error(
      "Codex plugin is not initialized yet: missing pluginDataDir and dataDir.",
    );
  }
  const root = pluginDataDir || path.join(dataDir!, "kernels", "data", "codex");
  let store = stores.get(root);
  if (!store) {
    store = new CodexAccountStore(root);
    stores.set(root, store);
  }
  return store;
}

export function resolveCodexHomeForAccount(
  ctx: KernelHostContext,
  accountId?: string,
  opts?: { model?: string; nowMs?: number; allowInactive?: boolean },
): string | undefined {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") return undefined;
  if (!ctx.pluginDataDir?.trim()) return undefined;
  return codexAccountStoreFor(ctx).resolveCodexHome(accountId, opts);
}

export function resolveCodexAccountSelection(
  ctx: KernelHostContext,
  opts?: ResolveCodexAccountOptions,
): ResolvedCodexAccountSelection {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
    return {
      accountId: null,
      strategy: opts?.strategy ?? "manual",
      reason: "api_key_mode",
    };
  }
  const store = codexAccountStoreFor(ctx);
  return store.resolveSelection(opts);
}

export function commitAccountUse(
  ctx: KernelHostContext,
  accountId: string,
  opts?: { sessionId?: string; model?: string; nowMs?: number },
): void {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") return;
  codexAccountStoreFor(ctx).commitAccountUse(accountId, opts);
}

export function recordAccountLimited(
  ctx: KernelHostContext,
  accountId: string,
  resetUntilMs: number,
  model?: string | null,
  error?: string | null,
): StoredCodexAccount | null {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") return null;
  const store = codexAccountStoreFor(ctx);
  const updated = store.recordAccountLimited(
    accountId,
    resetUntilMs,
    model,
    error,
    collectHostSecrets(ctx),
  );
  if (updated) {
    ctx.reportAccountsUpdated?.(store.toSnapshot());
  }
  return updated;
}

/**
 * Secondary guard for session connection (`ensureConnected`): because BaoCode
 * `runner.js` swallows errors thrown by `selectAccount` and still proceeds to
 * `createSession`, sessions MUST validate pool usability before spawning.
 */
export function assertAccountPoolUsable(
  ctx: KernelHostContext,
  requestedAccountId?: string | null,
  model?: string,
  nowMs: number = Date.now(),
): StoredCodexAccount | null {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
    return null;
  }
  const store = codexAccountStoreFor(ctx);
  const requested = asTrimmedString(requestedAccountId);
  if (requested) {
    const selected = store.resolveSelection({
      requestedAccountId: requested,
      model,
      nowMs,
    });
    return selected.accountId ? (store.find(selected.accountId) ?? null) : null;
  }
  if (store.accounts.length === 0) {
    // Empty vault: allow ambient ~/.codex setup untouched.
    return null;
  }
  const selected = store.resolveSelection({ model, nowMs });
  if (!selected.accountId) {
    throw new Error(
      `No usable Codex OAuth account is available (${selected.reason ?? "unavailable"}${
        model ? `, model=${model}` : ""
      }). Enable or sign in to an account, or wait for cooldown to expire.`,
    );
  }
  return store.find(selected.accountId) ?? null;
}

function publishActiveQuota(ctx: KernelHostContext, store: CodexAccountStore): void {
  const active = store.activeAccountId ? store.find(store.activeAccountId) : undefined;
  if (!active || active.quotaGroups.length === 0) {
    ctx.reportQuotaUpdated(null);
    return;
  }
  ctx.reportQuotaUpdated({
    account: active.email ? maskEmail(active.email) : active.label,
    updatedAt: active.quotaUpdatedAt ?? Date.now(),
    groups: active.quotaGroups,
  });
}

function extractMinimalOAuthAuthJson(authFile: string): {
  bytes: Buffer;
  email: string | null;
  plan: string | null;
  fingerprint: string;
  modifiedAt: number;
} | null {
  if (!existsSync(authFile)) return null;
  const parsed = parseCodexAuthFile(authFile);
  if (!parsed || parsed.authType !== "chatgpt") return null;
  const raw = JSON.parse(readFileSync(authFile, "utf8")) as Record<string, unknown>;
  const tokens = asRecord(raw.tokens);
  if (!tokens) return null;
  const cleanTokens: Record<string, string> = {};
  for (const key of ["id_token", "access_token", "refresh_token", "account_id"] as const) {
    const val = asTrimmedString(tokens[key]);
    if (val) cleanTokens[key] = val;
  }
  if (Object.keys(cleanTokens).length === 0) return null;
  const minimal: Record<string, unknown> = { tokens: cleanTokens };
  if (typeof raw.last_refresh === "string" && raw.last_refresh.trim()) {
    minimal.last_refresh = raw.last_refresh.trim();
  }
  if (typeof raw.auth_mode === "string" && raw.auth_mode.trim()) {
    minimal.auth_mode = raw.auth_mode.trim();
  }
  const bytes = Buffer.from(JSON.stringify(minimal), "utf8");
  if (bytes.byteLength === 0 || bytes.byteLength > MAX_CREDENTIAL_BYTES) return null;
  const st = statSync(authFile, { throwIfNoEntry: false });
  return {
    bytes,
    email: parsed.email,
    plan: parsed.plan,
    fingerprint: parsed.fingerprint,
    modifiedAt: st ? st.mtimeMs : Date.now(),
  };
}

/**
 * Exports the active local OAuth slot's minimal `auth.json` payload for remote
 * hosts. Short-circuits to `null` in `apiKey` mode and never logs secrets.
 */
export async function exportLocalCodexCredentials(
  ctx: KernelHostContext,
): Promise<Record<string, unknown> | null> {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
    return null;
  }
  const candidates: string[] = [];
  if (ctx.pluginDataDir) {
    const store = codexAccountStoreFor(ctx);
    const active = store.activeAccountId ? store.find(store.activeAccountId) : undefined;
    if (active && active.enabled && active.status !== "signedOut") {
      candidates.push(path.join(store.slotCodexHome(active.id), "auth.json"));
    }
  }
  const userHome = (ctx.env.HOME ?? ctx.env.USERPROFILE ?? homedir()).trim();
  const ambientHome =
    (ctx.env.CODEX_HOME ?? "").trim() || (userHome ? path.join(userHome, ".codex") : "");
  if (ambientHome) {
    candidates.push(path.join(ambientHome, "auth.json"));
  }

  for (const authFile of candidates) {
    try {
      const exported = extractMinimalOAuthAuthJson(authFile);
      if (!exported) continue;
      return {
        version: 1,
        format: CODEX_CREDENTIAL_FORMAT,
        authJsonBase64: exported.bytes.toString("base64"),
        account: exported.email ? maskEmail(exported.email) : null,
        plan: exported.plan,
        fingerprint: exported.fingerprint,
        modifiedAt: exported.modifiedAt,
      };
    } catch {
      // Try next candidate without logging raw credentials.
    }
  }
  return null;
}

/**
 * Pulls exported desktop Codex OAuth credentials via `ctx.readLocalCredentials()`,
 * installs them into an isolated `CODEX_HOME` slot, refreshes accounts, and
 * reports updates to the host.
 */
export async function syncCodexCredentials(
  ctx: KernelHostContext,
): Promise<CredentialSyncResult> {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
    return { changed: false, switched: false };
  }
  if (typeof ctx.readLocalCredentials !== "function") {
    return { changed: false, switched: false };
  }
  let payload: Record<string, unknown> | null = null;
  try {
    payload = await ctx.readLocalCredentials();
  } catch {
    return { changed: false, switched: false };
  }
  const rec = asRecord(payload);
  if (!rec || rec.format !== CODEX_CREDENTIAL_FORMAT) {
    return { changed: false, switched: false };
  }
  const b64 = asTrimmedString(rec.authJsonBase64);
  if (!b64) {
    return { changed: false, switched: false };
  }
  const decoded = Buffer.from(b64, "base64");
  if (decoded.byteLength === 0 || decoded.byteLength > MAX_CREDENTIAL_BYTES) {
    return { changed: false, switched: false };
  }

  let parsedJson: Record<string, unknown> | null = null;
  try {
    parsedJson = asRecord(JSON.parse(decoded.toString("utf8")));
  } catch {
    return { changed: false, switched: false };
  }
  const tokens = asRecord(parsedJson?.tokens);
  if (!tokens) return { changed: false, switched: false };
  const cleanTokens: Record<string, string> = {};
  for (const key of ["id_token", "access_token", "refresh_token", "account_id"] as const) {
    const val = asTrimmedString(tokens[key]);
    if (val) cleanTokens[key] = val;
  }
  if (Object.keys(cleanTokens).length === 0) {
    return { changed: false, switched: false };
  }
  const sanitizedPayload: Record<string, unknown> = { tokens: cleanTokens };
  if (typeof parsedJson?.last_refresh === "string" && parsedJson.last_refresh.trim()) {
    sanitizedPayload.last_refresh = parsedJson.last_refresh.trim();
  }
  if (typeof parsedJson?.auth_mode === "string" && parsedJson.auth_mode.trim()) {
    sanitizedPayload.auth_mode = parsedJson.auth_mode.trim();
  }
  const sanitizedBytes = Buffer.from(`${JSON.stringify(sanitizedPayload, null, 2)}\n`, "utf8");
  const incomingContentHash = createHash("sha256").update(sanitizedBytes).digest("hex");

  const store = codexAccountStoreFor(ctx);
  const stagingHome = mkdtempSync(path.join(tmpdir(), "baocode-codex-sync-"));
  try {
    const stagedAuth = path.join(stagingHome, "auth.json");
    writePrivateBytes(stagedAuth, sanitizedBytes);
    const parsedIncoming = parseCodexAuthFile(stagedAuth);
    if (!parsedIncoming || parsedIncoming.authType !== "chatgpt") {
      return { changed: false, switched: false };
    }

    const previousActiveId = store.activeAccountId;
    const existingSlot =
      (parsedIncoming.email
        ? store.accounts.find(
            (a) => a.email?.toLowerCase() === parsedIncoming.email!.toLowerCase(),
          )
        : undefined) ??
      store.accounts.find((a) => a.fingerprint === parsedIncoming.fingerprint);

    if (
      existingSlot &&
      existingSlot.id === previousActiveId &&
      existingSlot.status !== "signedOut" &&
      existingSlot.enabled
    ) {
      const existingAuthFile = path.join(store.slotCodexHome(existingSlot.id), "auth.json");
      if (existsSync(existingAuthFile)) {
        try {
          const existingBytes = readFileSync(existingAuthFile);
          const existingHash = createHash("sha256").update(existingBytes).digest("hex");
          if (existingHash === incomingContentHash) {
            return {
              changed: false,
              switched: false,
              account: existingSlot.email ? maskEmail(existingSlot.email) : existingSlot.label,
              fingerprint: existingSlot.fingerprint,
            };
          }
        } catch {
          // Proceed with update when existing file cannot be read.
        }
      }
    }

    const applyUpsert = () =>
      store.upsertFromCodexHome(stagingHome, {
        email: parsedIncoming.email,
        plan: parsedIncoming.plan ?? asTrimmedString(rec.plan),
        makeActive: true,
      });

    const slot = existingSlot
      ? await codexClientRegistry.withMaintenanceLock(
          { codexHome: store.slotCodexHome(existingSlot.id) },
          async () => applyUpsert(),
        )
      : applyUpsert();

    if (!slot) {
      return { changed: false, switched: false };
    }
    clearSlotBackoff(store.root, slot.id);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated?.(snapshot);
    publishActiveQuota(ctx, store);
    const switched = previousActiveId !== null && previousActiveId !== slot.id;
    store.emitAccountChanged({ reason: switched ? "activate" : "sync", accountId: slot.id });
    return {
      changed: true,
      switched,
      account: slot.email ? maskEmail(slot.email) : slot.label,
      fingerprint: slot.fingerprint,
    };
  } finally {
    rmSync(stagingHome, { recursive: true, force: true });
  }
}

async function probeSlot(
  ctx: KernelHostContext,
  codexHome: string,
  signal?: AbortSignal,
): Promise<{
  email: string | null;
  plan: string | null;
  workspaceName: string | null;
  signedOut: boolean;
  quotaGroups: PluginQuotaGroup[];
  spendControlReached: boolean | null;
  individualLimitResetAt: number | null;
}> {
  const localAuth = parseCodexAuthFile(path.join(codexHome, "auth.json"));
  if (localAuth?.authType === "apiKey") {
    return {
      email: null,
      plan: null,
      workspaceName: null,
      signedOut: false,
      quotaGroups: [],
      spendControlReached: null,
      individualLimitResetAt: null,
    };
  }

  const client = await openCodex(ctx, signal, { codexHome });
  try {
    // Newer codex-cli (0.167+) runs online workspace routing discovery inside
    // `account/read` even with `refreshToken: false`, stalling 7–15s on slow or
    // unreachable networks. When the isolated slot already has local ChatGPT
    // OAuth tokens in auth.json, query rate limits directly without blocking on
    // `account/read`.
    if (localAuth?.authType === "chatgpt") {
      try {
        const limits = await client.request(
          "account/rateLimits/read",
          undefined,
          RATE_LIMITS_TIMEOUT_MS,
        );
        const meta = parseCodexRateLimitMetadata(limits);
        return {
          email: localAuth.email,
          plan: localAuth.plan,
          workspaceName: null,
          signedOut: false,
          quotaGroups: parseCodexQuotaGroups(limits),
          spendControlReached: meta.spendControlReached,
          individualLimitResetAt: meta.individualLimit?.resetsAt ?? null,
        };
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        if (SIGNED_OUT_ERROR.test(msg)) {
          return {
            email: localAuth.email,
            plan: localAuth.plan,
            workspaceName: null,
            signedOut: true,
            quotaGroups: [],
            spendControlReached: null,
            individualLimitResetAt: null,
          };
        }
        throw err;
      }
    }

    const read = await client.request(
      "account/read",
      { refreshToken: false },
      ACCOUNT_READ_TIMEOUT_MS,
    );
    const info = parseCodexAccountResponse(read);
    if (info.signedOut || info.type !== "chatgpt") {
      return {
        email: info.email,
        plan: info.plan,
        workspaceName: info.workspaceName,
        signedOut: info.signedOut,
        quotaGroups: [],
        spendControlReached: null,
        individualLimitResetAt: null,
      };
    }
    const limits = await client.request(
      "account/rateLimits/read",
      undefined,
      RATE_LIMITS_TIMEOUT_MS,
    );
    const meta = parseCodexRateLimitMetadata(limits);
    return {
      email: info.email,
      plan: info.plan,
      workspaceName: info.workspaceName,
      signedOut: false,
      quotaGroups: parseCodexQuotaGroups(limits),
      spendControlReached: meta.spendControlReached,
      individualLimitResetAt: meta.individualLimit?.resetsAt ?? null,
    };
  } finally {
    await client.close();
  }
}

async function runRefreshQuota(
  ctx: KernelHostContext,
  accountId: string | undefined,
  signal: AbortSignal | undefined,
): Promise<PluginAccountActionResult> {
  const store = codexAccountStoreFor(ctx);
  store.adoptAmbientIfNeeded(ctx.env);
  const targets = accountId
    ? [store.find(accountId)].filter((a): a is StoredCodexAccount => a !== undefined)
    : store.accounts.filter((a) => a.enabled);

  let succeeded = 0;
  let failed = 0;
  const nowMs = Date.now();

  for (const slot of targets) {
    if (signal?.aborted) break;
    const backoffKey = `${store.root}:${slot.id}`;
    const backoff = slotQuotaBackoffs.get(backoffKey);
    if (
      backoff &&
      backoff.config === ctx.config &&
      backoff.env === ctx.env &&
      nowMs < backoff.nextAllowedAt
    ) {
      failed++;
      continue;
    }
    const codexHome = store.slotCodexHome(slot.id);
    try {
      const res = await probeSlot(ctx, codexHome, signal);
      store.updateSlotQuota(slot.id, {
        email: res.email,
        plan: res.plan,
        workspaceName: res.workspaceName,
        quotaGroups: res.quotaGroups,
        spendControlReached: res.spendControlReached,
        individualLimitResetAt: res.individualLimitResetAt,
        signedOut: res.signedOut,
        error: res.signedOut ? "Sign in required" : null,
      });
      if (res.signedOut) {
        slotQuotaBackoffs.delete(backoffKey);
        failed++;
      } else {
        slotQuotaBackoffs.delete(backoffKey);
        succeeded++;
      }
    } catch (err) {
      const hostSecrets = collectHostSecrets(ctx);
      const message = redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        hostSecrets,
      );
      store.updateSlotQuota(slot.id, { error: message, extraSecrets: hostSecrets });
      if (!signal?.aborted) {
        const prevFailures =
          backoff && backoff.config === ctx.config && backoff.env === ctx.env
            ? backoff.failures
            : 0;
        const nextFailures = prevFailures + 1;
        const delayMs = Math.min(
          QUOTA_BACKOFF_MAX_MS,
          QUOTA_BACKOFF_BASE_MS * Math.pow(2, nextFailures - 1),
        );
        slotQuotaBackoffs.set(backoffKey, {
          failures: nextFailures,
          nextAllowedAt: Date.now() + delayMs,
          config: ctx.config,
          env: ctx.env,
        });
      }
      failed++;
    }
  }

  const snapshot = store.toSnapshot();
  ctx.reportAccountsUpdated(snapshot);
  publishActiveQuota(ctx, store);

  if (signal?.aborted) {
    return {
      ok: false,
      message: t("Cancelled.", "已取消。", "Đã hủy."),
      accounts: snapshot,
    };
  }

  if (targets.length > 0 && succeeded === 0 && failed > 0) {
    return {
      ok: false,
      message: t(
        "Could not refresh Codex usage. Check your connection or sign in again.",
        "无法刷新 Codex 用量，请检查网络或重新登录。",
        "Không thể làm mới hạn mức Codex. Kiểm tra kết nối hoặc đăng nhập lại.",
      ),
      refreshStatus: true,
      accounts: snapshot,
    };
  }

  if (failed > 0) {
    return {
      ok: true,
      message: t(
        `Usage refreshed (${succeeded}/${targets.length} succeeded).`,
        `用量已部分刷新（${succeeded}/${targets.length} 成功）。`,
        `Đã làm mới một phần hạn mức (${succeeded}/${targets.length} thành công).`,
      ),
      refreshStatus: true,
      refreshQuota: true,
      accounts: snapshot,
    };
  }

  return {
    ok: true,
    message: t("Usage refreshed.", "用量已刷新。", "Đã làm mới hạn mức."),
    refreshStatus: true,
    refreshQuota: true,
    accounts: snapshot,
  };
}

/**
 * Multi-account protocol handler for `@baocode/kernel-codex`.
 * Uses custom `selectAccount` to bypass BaoCode 2.0.19.52's sticky runner
 * balancer bug while keeping read-selection idempotent until `commitAccountUse`.
 */
export const codexAccountsHandler: KernelAccountsHandler = {
  async list(ctx, opts): Promise<PluginAccountsSnapshot> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return emptyApiKeyAccountsSnapshot();
    }
    const store = codexAccountStoreFor(ctx);
    store.adoptAmbientIfNeeded(ctx.env);
    if (opts?.refresh) {
      await codexAccountsHandler.refreshQuota?.(ctx, undefined);
    }
    return store.toSnapshot();
  },

  async selectAccount(
    ctx: KernelHostContext,
    params: PluginAccountSelectParams,
  ): Promise<PluginAccountSelectResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return {
        accountId: null,
        strategy: params.strategy || "manual",
        reason: "api_key_mode",
      };
    }
    const extended = params as PluginAccountSelectParams & {
      accountId?: string;
      requestedAccountId?: string;
    };
    return resolveCodexAccountSelection(ctx, {
      sessionId: params.sessionId,
      model: params.model,
      strategy: params.strategy,
      exclude: params.exclude,
      requestedAccountId: extended.requestedAccountId ?? extended.accountId,
    });
  },

  async add(ctx, params, signal): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    store.adoptAmbientIfNeeded(ctx.env);
    const stagingHome = mkdtempSync(path.join(tmpdir(), "baocode-codex-add-"));
    try {
      const userHome = (ctx.env.HOME ?? ctx.env.USERPROFILE ?? homedir()).trim();
      const ambientHome =
        (ctx.env.CODEX_HOME ?? "").trim() || (userHome ? path.join(userHome, ".codex") : "");
      const ambientConfig = ambientHome ? path.join(ambientHome, "config.toml") : "";
      if (ambientConfig && existsSync(ambientConfig)) {
        copyFileSync(ambientConfig, path.join(stagingHome, "config.toml"));
      }

      await signInCodexHome(ctx, stagingHome, signal, "add");
      const probed = await probeSlot(ctx, stagingHome, signal).catch(() => ({
        email: null,
        plan: null,
        workspaceName: null,
        signedOut: false,
        quotaGroups: [] as PluginQuotaGroup[],
        spendControlReached: null,
        individualLimitResetAt: null,
      }));
      const label =
        typeof params.label === "string" && params.label.trim() ? params.label.trim() : null;
      const slot = store.upsertFromCodexHome(stagingHome, {
        email: probed.email,
        plan: probed.plan,
        workspaceName: probed.workspaceName,
        label,
        quotaGroups: probed.quotaGroups,
        makeActive: true,
      });
      if (slot) clearSlotBackoff(store.root, slot.id);
      const snapshot = store.toSnapshot();
      ctx.reportAccountsUpdated(snapshot);
      publishActiveQuota(ctx, store);
      store.emitAccountChanged({ reason: "add", accountId: slot?.id ?? null });
      const display = slot?.label ?? null;
      return {
        ok: true,
        message: display
          ? t(
              `Added account ${display}.`,
              `已添加账号：${display}。`,
              `Đã thêm tài khoản ${display}.`,
            )
          : t("Added Codex account.", "已添加 Codex 账号。", "Đã thêm tài khoản Codex."),
        refreshStatus: true,
        refreshModels: true,
        refreshQuota: true,
        accounts: snapshot,
      };
    } catch (err) {
      ctx.log?.("warn", "Codex addAccount failed", {
        aborted: signal.aborted,
        error: redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(ctx),
        ),
      });
      return {
        ok: false,
        message: signal.aborted
          ? t("Cancelled.", "已取消。", "Đã hủy.")
          : t(
              "Sign-in failed. Try `codex login` on this host.",
              "登录失败。请尝试在该主机运行 codex login。",
              "Đăng nhập thất bại. Thử codex login trên máy này.",
            ),
      };
    } finally {
      rmSync(stagingHome, { recursive: true, force: true });
    }
  },

  async activate(ctx, accountId): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    const active = store.activate(accountId);
    clearSlotBackoff(store.root, active.id);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    publishActiveQuota(ctx, store);
    store.emitAccountChanged({ reason: "activate", accountId: active.id });
    return {
      ok: true,
      message: t(
        `Switched account to ${active.label}.`,
        `已切换账号至 ${active.label}。`,
        `Đã chuyển sang tài khoản ${active.label}.`,
      ),
      refreshStatus: true,
      refreshModels: true,
      refreshQuota: true,
      accounts: snapshot,
    };
  },

  async remove(ctx, accountId): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    try {
      const { removed } = await store.removeWithLock(accountId);
      clearSlotBackoff(store.root, accountId);
      const snapshot = store.toSnapshot();
      ctx.reportAccountsUpdated(snapshot);
      publishActiveQuota(ctx, store);
      store.emitAccountChanged({ reason: "remove", accountId });
      return {
        ok: true,
        message: t(
          `Removed account ${removed.label}.`,
          `已移除账号 ${removed.label}。`,
          `Đã xóa tài khoản ${removed.label}.`,
        ),
        refreshStatus: true,
        refreshModels: true,
        refreshQuota: true,
        accounts: snapshot,
      };
    } catch (err) {
      const detail = redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(ctx),
      );
      ctx.log?.("warn", "Codex removeAccount failed", { accountId, error: detail });
      return {
        ok: false,
        message: t(
          `Could not remove account: ${detail}`,
          `无法移除账号：${detail}`,
          `Không thể xóa tài khoản: ${detail}`,
        ),
        accounts: store.toSnapshot(),
      };
    }
  },

  async setEnabled(ctx, accountId, enabled): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    store.setEnabled(accountId, enabled);
    if (enabled) clearSlotBackoff(store.root, accountId);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    store.emitAccountChanged({ reason: "setEnabled", accountId });
    return { ok: true, accounts: snapshot };
  },

  async rename(ctx, accountId, label): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    store.rename(accountId, label);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    return { ok: true, accounts: snapshot };
  },

  async reorder(ctx, order): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    store.reorder(order);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    return { ok: true, accounts: snapshot };
  },

  async setBalance(ctx, strategy): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return apiKeyModeActionError();
    }
    const store = codexAccountStoreFor(ctx);
    store.setBalanceStrategy(strategy);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    store.emitAccountChanged({ reason: "setBalance" });
    return { ok: true, accounts: snapshot };
  },

  async refreshQuota(ctx, accountId, signal): Promise<PluginAccountActionResult> {
    if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
      return {
        ok: true,
        message: t(
          "API Key mode does not use OAuth account quotas.",
          "API Key 模式不查询 OAuth 账号额度。",
          "Chế độ API Key không sử dụng hạn mức tài khoản OAuth.",
        ),
        accounts: emptyApiKeyAccountsSnapshot(),
      };
    }

    const store = codexAccountStoreFor(ctx);
    const key = `${store.root}:${accountId ?? "*"}`;
    const existing = inFlightQuotaRefreshes.get(key);
    if (
      existing &&
      existing.config === ctx.config &&
      existing.env === ctx.env &&
      existing.secrets === ctx.secrets
    ) {
      if (!signal) return existing.promise;
      if (signal.aborted) {
        return {
          ok: false,
          message: t("Cancelled.", "已取消。", "Đã hủy."),
          accounts: store.toSnapshot(),
        };
      }
      return new Promise<PluginAccountActionResult>((resolve, reject) => {
        const onAbort = () =>
          resolve({
            ok: false,
            message: t("Cancelled.", "已取消。", "Đã hủy."),
            accounts: store.toSnapshot(),
          });
        signal.addEventListener("abort", onAbort, { once: true });
        existing.promise.then(
          (val) => {
            signal.removeEventListener("abort", onAbort);
            resolve(val);
          },
          (err) => {
            signal.removeEventListener("abort", onAbort);
            reject(err);
          },
        );
      });
    }

    const promise = runRefreshQuota(ctx, accountId, signal).finally(() => {
      if (inFlightQuotaRefreshes.get(key)?.promise === promise) {
        inFlightQuotaRefreshes.delete(key);
      }
    });
    inFlightQuotaRefreshes.set(key, {
      config: ctx.config,
      env: ctx.env,
      secrets: ctx.secrets,
      promise,
    });
    return promise;
  },
};
