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
  type KernelAccountsHandler,
  type KernelHostContext,
  type LocalizedText,
  type PluginAccountActionResult,
  type PluginAccountInfo,
  type PluginAccountStatus,
  type PluginAccountsManifest,
  type PluginAccountsSnapshot,
  type PluginQuotaGroup,
} from "@baocode/kernel-sdk";
import { openCodex, parseCodexAuthFile, redactDiagnostics } from "./connection.ts";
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

function t(en: string, zh: string, vi: string): LocalizedText {
  return { en, zh, vi };
}

function maskEmail(email: string): string {
  const trimmed = email.trim();
  const at = trimmed.indexOf("@");
  if (at <= 0 || at >= trimmed.length - 1) return trimmed;
  const local = trimmed.slice(0, at);
  const domain = trimmed.slice(at);
  if (local.length <= 3) return `${local[0]}***${domain}`;
  if (local.length === 4) return `${local[0]}***${local[3]}${domain}`;
  return `${local.slice(0, 2)}***${local.slice(local.length - 2)}${domain}`;
}

const ACCOUNT_READ_TIMEOUT_MS = 10_000;
const RATE_LIMITS_TIMEOUT_MS = 10_000;
export const MIN_CODEX_COOLDOWN_MS = 10_000;
export const DEFAULT_CODEX_COOLDOWN_MS = 5 * 60_000;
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
  | "setBalance";

export interface CodexAccountChangeEvent {
  reason: CodexAccountChangeReason;
  accountId?: string | null;
  activeAccountId: string | null;
  balanceStrategy: string;
}

export interface SelectCodexAccountOptions {
  strategy?: string;
  exclude?: ReadonlySet<string> | readonly string[];
  nowMs?: number;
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

function writePrivateJson(targetPath: string, payload: unknown): void {
  const isWin = process.platform === "win32";
  mkdirSync(path.dirname(targetPath), { recursive: true });
  const tempPath = `${targetPath}.tmp.${process.pid}.${Date.now()}.${Math.random()
    .toString(36)
    .slice(2, 8)}`;
  const bytes = Buffer.from(`${JSON.stringify(payload, null, 2)}\n`, "utf8");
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

export interface StoredCodexAccount {
  id: string;
  label: string;
  email: string | null;
  plan: string | null;
  fingerprint: string | null;
  enabled: boolean;
  quotaGroups: PluginQuotaGroup[];
  quotaUpdatedAt: number | null;
  limitedUntil: number | null;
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

/**
 * Per-account isolated `CODEX_HOME` store under `<pluginDataDir>/accounts/`.
 * Each slot owns its own `codex-home/auth.json`, allowing concurrent sessions
 * across multiple Codex accounts without clobbering `~/.codex/auth.json`.
 */
export class CodexAccountStore {
  readonly root: string;
  readonly manifest: PluginAccountsManifest;
  private loaded = false;
  private rrCursor = 0;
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

  private ensureLoaded(): void {
    if (this.loaded) return;
    this.loaded = true;
    try {
      if (!existsSync(this.indexFile)) return;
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
          accounts.push({
            id,
            label,
            email,
            plan: typeof rec.plan === "string" && rec.plan.trim() ? rec.plan.trim() : null,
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
      this.state = { version: 1, activeAccountId, balanceStrategy, accounts };
    } catch {
      // Start fresh on unreadable index.
    }
  }

  private persist(): void {
    writePrivateJson(this.indexFile, this.state);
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

  /**
   * Resolves the `CODEX_HOME` for `accountId` (or active account), or returns
   * `undefined` when no vault accounts have been configured yet so existing
   * ambient `~/.codex` setups keep working untouched.
   */
  resolveCodexHome(accountId?: string): string | undefined {
    this.ensureLoaded();
    const targetId = accountId ?? this.state.activeAccountId;
    if (!targetId) return undefined;
    const slot = this.find(targetId);
    if (!slot) return undefined;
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
    const sourceHome = (env.CODEX_HOME ?? "").trim() || (userHome ? path.join(userHome, ".codex") : "");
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
    }
    this.persist();
    return created;
  }

  activate(accountId: string): StoredCodexAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    this.state.activeAccountId = target.id;
    this.persist();
    return target;
  }

  remove(accountId: string): { removed: StoredCodexAccount; nextActive: StoredCodexAccount | null } {
    this.ensureLoaded();
    const idx = this.state.accounts.findIndex((a) => a.id === accountId);
    if (idx < 0) throw new Error(`Unknown Codex account: "${accountId}"`);
    const [removed] = this.state.accounts.splice(idx, 1);
    try {
      rmSync(this.slotDir(accountId), { recursive: true, force: true });
    } catch {
      // Ignore cleanup errors.
    }
    if (this.state.activeAccountId === accountId) {
      this.state.activeAccountId =
        this.state.accounts.find((a) => a.enabled)?.id ??
        this.state.accounts[0]?.id ??
        null;
    }
    const nextActive = this.state.activeAccountId
      ? (this.find(this.state.activeAccountId) ?? null)
      : null;
    this.persist();
    return { removed: removed!, nextActive };
  }

  setEnabled(accountId: string, enabled: boolean): StoredCodexAccount {
    this.ensureLoaded();
    const target = this.find(accountId);
    if (!target) throw new Error(`Unknown Codex account: "${accountId}"`);
    target.enabled = enabled;
    target.updatedAt = Date.now();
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
    this.persist();
    return trimmed;
  }

  updateSlotQuota(
    accountId: string,
    update: {
      email?: string | null;
      plan?: string | null;
      quotaGroups?: PluginQuotaGroup[];
      error?: string | null;
      signedOut?: boolean;
    },
  ): void {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return;
    const nowMs = Date.now();
    if (update.email) slot.email = update.email;
    if (update.plan) slot.plan = update.plan;
    if (update.quotaGroups) {
      slot.quotaGroups = update.quotaGroups;
      slot.quotaUpdatedAt = nowMs;
      slot.limitedUntil = mergeLimitedUntil(slot.limitedUntil, update.quotaGroups, nowMs);
    }
    const activeCooldown =
      typeof slot.limitedUntil === "number" &&
      Number.isFinite(slot.limitedUntil) &&
      slot.limitedUntil > nowMs;
    if (update.error) {
      slot.error = update.error;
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
    slot.updatedAt = nowMs;
    this.persist();
  }

  markSlotLimited(
    accountId: string,
    resetUntilMs: number,
    error?: string | null,
  ): StoredCodexAccount | null {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return null;
    const nowMs = Date.now();
    const nextUntil =
      Number.isFinite(resetUntilMs) && resetUntilMs > nowMs
        ? resetUntilMs
        : nowMs + DEFAULT_CODEX_COOLDOWN_MS;
    const prevUntil =
      typeof slot.limitedUntil === "number" &&
      Number.isFinite(slot.limitedUntil) &&
      slot.limitedUntil > nowMs
        ? slot.limitedUntil
        : null;
    slot.limitedUntil = prevUntil !== null ? Math.max(prevUntil, nextUntil) : nextUntil;
    if (error !== undefined) {
      slot.error = error && error.trim() ? error.trim() : null;
      slot.limitedError = Boolean(slot.error);
    }
    if (slot.status !== "signedOut") {
      slot.status = "limited";
    }
    slot.updatedAt = nowMs;
    this.persist();
    return slot;
  }

  markSlotSignedOut(accountId: string, error: string): StoredCodexAccount | null {
    this.ensureLoaded();
    const slot = this.find(accountId);
    if (!slot) return null;
    const nowMs = Date.now();
    slot.status = "signedOut";
    slot.error = error.trim() || "Sign in required";
    slot.limitedError = false;
    slot.updatedAt = nowMs;
    this.persist();
    return slot;
  }

  selectNextAvailable(opts?: SelectCodexAccountOptions): StoredCodexAccount | null {
    this.ensureLoaded();
    const nowMs = opts?.nowMs ?? Date.now();
    const strategy =
      (opts?.strategy ?? this.state.balanceStrategy ?? "manual").trim() || "manual";
    const excluded =
      opts?.exclude instanceof Set
        ? opts.exclude
        : new Set(opts?.exclude ?? []);
    const snapshot = this.toSnapshot(nowMs);
    const available = snapshot.accounts.filter(
      (account) => !excluded.has(account.id) && isAccountAvailable(account, nowMs),
    );
    if (available.length === 0) return null;

    if (strategy === "manual") {
      const activeId = snapshot.activeAccountId;
      if (!activeId || excluded.has(activeId)) return null;
      const hit = available.find((account) => account.id === activeId);
      return hit ? (this.find(hit.id) ?? null) : null;
    }

    if (strategy === "fill-first") {
      return this.find(available[0]!.id) ?? null;
    }

    if (strategy === "most-remaining") {
      const picked = available.reduce((best, next) => {
        const bestUsed = defaultAccountUsedFraction(best, nowMs) ?? 0;
        const nextUsed = defaultAccountUsedFraction(next, nowMs) ?? 0;
        return nextUsed < bestUsed ? next : best;
      });
      return this.find(picked.id) ?? null;
    }

    // `round-robin` (and fallback for unknown declarative strategy names).
    const picked = available[this.rrCursor % available.length]!;
    this.rrCursor = (this.rrCursor + 1) % available.length;
    return this.find(picked.id) ?? null;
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

export function codexAccountStoreFor(ctx: KernelHostContext): CodexAccountStore {
  const root = ctx.pluginDataDir || path.join(ctx.dataDir || tmpdir(), "kernels", "data", "codex");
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
): string | undefined {
  if (!ctx.pluginDataDir) return undefined;
  return codexAccountStoreFor(ctx).resolveCodexHome(accountId);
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

async function probeSlot(
  ctx: KernelHostContext,
  codexHome: string,
  signal?: AbortSignal,
): Promise<{
  email: string | null;
  plan: string | null;
  signedOut: boolean;
  quotaGroups: PluginQuotaGroup[];
}> {
  const localAuth = parseCodexAuthFile(path.join(codexHome, "auth.json"));
  if (localAuth?.authType === "apiKey") {
    return { email: null, plan: null, signedOut: false, quotaGroups: [] };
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
        return {
          email: localAuth.email,
          plan: localAuth.plan,
          signedOut: false,
          quotaGroups: parseCodexQuotaGroups(limits),
        };
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        if (SIGNED_OUT_ERROR.test(msg)) {
          return {
            email: localAuth.email,
            plan: localAuth.plan,
            signedOut: true,
            quotaGroups: [],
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
    const acct =
      read.account && typeof read.account === "object" && !Array.isArray(read.account)
        ? (read.account as Record<string, unknown>)
        : null;
    const type = typeof acct?.type === "string" ? acct.type.trim() : "";
    const email = typeof acct?.email === "string" && acct.email.trim() ? acct.email.trim() : null;
    const plan =
      typeof acct?.planType === "string" && acct.planType.trim() ? acct.planType.trim() : null;
    const signedOut = !type && read.requiresOpenaiAuth !== false;
    if (signedOut || type !== "chatgpt") {
      return { email, plan, signedOut, quotaGroups: [] };
    }
    const limits = await client.request(
      "account/rateLimits/read",
      undefined,
      RATE_LIMITS_TIMEOUT_MS,
    );
    return {
      email,
      plan,
      signedOut: false,
      quotaGroups: parseCodexQuotaGroups(limits),
    };
  } finally {
    await client.close();
  }
}

/**
 * Multi-account protocol handler for `@baocode/kernel-codex`.
 * Uses pure declarative load balancing (`runner.ts`'s built-in `AccountBalancer`)
 * and per-account isolated `CODEX_HOME` directories for concurrent sessions.
 */
export const codexAccountsHandler: KernelAccountsHandler = {
  async list(ctx, opts): Promise<PluginAccountsSnapshot> {
    const store = codexAccountStoreFor(ctx);
    store.adoptAmbientIfNeeded(ctx.env);
    if (opts?.refresh) {
      await codexAccountsHandler.refreshQuota?.(ctx, undefined);
    }
    return store.toSnapshot();
  },

  async add(ctx, params, signal): Promise<PluginAccountActionResult> {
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
        signedOut: false,
        quotaGroups: [] as PluginQuotaGroup[],
      }));
      const label =
        typeof params.label === "string" && params.label.trim() ? params.label.trim() : null;
      const slot = store.upsertFromCodexHome(stagingHome, {
        email: probed.email,
        plan: probed.plan,
        label,
        quotaGroups: probed.quotaGroups,
        makeActive: true,
      });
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
        error: redactDiagnostics(err instanceof Error ? err.message : String(err)),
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
    const store = codexAccountStoreFor(ctx);
    const active = store.activate(accountId);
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
    const store = codexAccountStoreFor(ctx);
    const { removed } = store.remove(accountId);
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
  },

  async setEnabled(ctx, accountId, enabled): Promise<PluginAccountActionResult> {
    const store = codexAccountStoreFor(ctx);
    store.setEnabled(accountId, enabled);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    store.emitAccountChanged({ reason: "setEnabled", accountId });
    return { ok: true, accounts: snapshot };
  },

  async rename(ctx, accountId, label): Promise<PluginAccountActionResult> {
    const store = codexAccountStoreFor(ctx);
    store.rename(accountId, label);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    return { ok: true, accounts: snapshot };
  },

  async reorder(ctx, order): Promise<PluginAccountActionResult> {
    const store = codexAccountStoreFor(ctx);
    store.reorder(order);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    return { ok: true, accounts: snapshot };
  },

  async setBalance(ctx, strategy): Promise<PluginAccountActionResult> {
    const store = codexAccountStoreFor(ctx);
    store.setBalanceStrategy(strategy);
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated(snapshot);
    store.emitAccountChanged({ reason: "setBalance" });
    return { ok: true, accounts: snapshot };
  },

  async refreshQuota(ctx, accountId, signal): Promise<PluginAccountActionResult> {
    const store = codexAccountStoreFor(ctx);
    store.adoptAmbientIfNeeded(ctx.env);
    const targets = accountId
      ? [store.find(accountId)].filter((a): a is StoredCodexAccount => a !== undefined)
      : store.accounts.filter((a) => a.enabled);

    let succeeded = 0;
    let failed = 0;

    for (const slot of targets) {
      if (signal?.aborted) break;
      const codexHome = store.slotCodexHome(slot.id);
      try {
        const res = await probeSlot(ctx, codexHome, signal);
        store.updateSlotQuota(slot.id, {
          email: res.email,
          plan: res.plan,
          quotaGroups: res.quotaGroups,
          signedOut: res.signedOut,
          error: res.signedOut ? "Sign in required" : null,
        });
        if (res.signedOut) failed++;
        else succeeded++;
      } catch (err) {
        store.updateSlotQuota(slot.id, {
          error: redactDiagnostics(err instanceof Error ? err.message : String(err)),
        });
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
  },
};
