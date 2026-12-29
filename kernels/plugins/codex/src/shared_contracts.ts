import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  writeFileSync,
} from "node:fs";
import { dirname, join, normalize } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";

// --- 1. Global CodexClient Registry & Mutually Exclusive Maintenance Lock ----

export interface RegisteredCodexClient {
  id: string;
  codexHome?: string;
  binaryPath?: string;
  stop: (reason?: string) => Promise<void>;
}

export interface ClientMaintenanceFilter {
  codexHome?: string;
  binaryPath?: string;
}

interface MaintenanceBarrier {
  filter: ClientMaintenanceFilter;
  promise: Promise<void>;
  release: () => void;
}

export function normalizeComparePath(value?: string | null): string {
  if (!value) return "";
  let cleaned = value.trim();
  if (!cleaned) return "";
  if (cleaned.startsWith("\\\\?\\")) cleaned = cleaned.slice(4);
  cleaned = normalize(cleaned);
  try {
    if (existsSync(cleaned)) {
      cleaned = realpathSync(cleaned);
    }
  } catch {
    // Keep lexical normalized path when realpath fails.
  }
  cleaned = cleaned.replace(/[\\/]+$/, "");
  return process.platform === "win32" ? cleaned.toLowerCase() : cleaned;
}

function pathMatchesFilter(target: string | undefined, filterPath: string | undefined): boolean {
  if (!filterPath) return true;
  if (!target) return false;
  const normTarget = normalizeComparePath(target);
  const normFilter = normalizeComparePath(filterPath);
  if (!normTarget || !normFilter) return false;
  if (normTarget === normFilter) return true;
  const sep = process.platform === "win32" ? "\\" : "/";
  return normTarget.startsWith(normFilter + sep) || normFilter.startsWith(normTarget + sep);
}

function matchesFilter(
  entry: { codexHome?: string; binaryPath?: string },
  filter: ClientMaintenanceFilter,
): boolean {
  if (!filter.codexHome && !filter.binaryPath) return true;
  if (filter.codexHome && pathMatchesFilter(entry.codexHome, filter.codexHome)) return true;
  if (filter.binaryPath && pathMatchesFilter(entry.binaryPath, filter.binaryPath)) return true;
  return false;
}

function filtersOverlap(a: ClientMaintenanceFilter, b: ClientMaintenanceFilter): boolean {
  if (!a.codexHome && !a.binaryPath) return true;
  if (!b.codexHome && !b.binaryPath) return true;
  if (a.codexHome && b.codexHome && pathMatchesFilter(a.codexHome, b.codexHome)) return true;
  if (a.binaryPath && b.binaryPath && pathMatchesFilter(a.binaryPath, b.binaryPath)) return true;
  return false;
}

class CodexClientRegistryImpl {
  private readonly entries = new Map<string, RegisteredCodexClient>();
  private readonly barriers = new Set<MaintenanceBarrier>();

  /**
   * Returns true if a maintenance barrier currently blocks the target home/binary.
   */
  isMaintenanceActive(codexHome?: string, binaryPath?: string): boolean {
    for (const barrier of this.barriers) {
      if (matchesFilter({ codexHome, binaryPath }, barrier.filter)) return true;
    }
    return false;
  }

  /**
   * Registers an active client. If a maintenance barrier is currently active
   * for this client's home/binary, refuses registration (`null`) so callers
   * never slip a live process into an in-flight maintenance window.
   */
  tryRegister(entry: RegisteredCodexClient): (() => void) | null {
    if (this.isMaintenanceActive(entry.codexHome, entry.binaryPath)) {
      return null;
    }
    this.entries.set(entry.id, entry);
    return () => {
      const current = this.entries.get(entry.id);
      if (current === entry) this.entries.delete(entry.id);
    };
  }

  register(entry: RegisteredCodexClient): () => void {
    const unregister = this.tryRegister(entry);
    if (!unregister) {
      throw new Error(
        `Cannot register Codex client "${entry.id}" while a maintenance lock is active.`,
      );
    }
    return unregister;
  }

  activeCount(): number {
    return this.entries.size;
  }

  async waitForMaintenance(codexHome?: string, binaryPath?: string): Promise<void> {
    while (true) {
      const blocking = [...this.barriers].filter((b) =>
        matchesFilter({ codexHome, binaryPath }, b.filter),
      );
      if (blocking.length === 0) return;
      await Promise.allSettled(blocking.map((b) => b.promise));
    }
  }

  /**
   * Stops all matching registered clients. Surfaces stop failures (never
   * silently proceeding when a client fails to terminate).
   */
  async stopMatching(filter: ClientMaintenanceFilter, reason = "maintenance"): Promise<void> {
    const targets = [...this.entries.values()].filter((e) => matchesFilter(e, filter));
    const errors: Error[] = [];
    await Promise.all(
      targets.map(async (entry) => {
        try {
          await entry.stop(reason);
          if (this.entries.get(entry.id) === entry) {
            this.entries.delete(entry.id);
          }
        } catch (err) {
          errors.push(err instanceof Error ? err : new Error(String(err)));
        }
      }),
    );
    if (errors.length === 1) throw errors[0]!;
    if (errors.length > 1) {
      throw new AggregateError(
        errors,
        `Failed to stop ${errors.length} Codex client(s) during ${reason}.`,
      );
    }
  }

  async stopAll(reason = "shutdown"): Promise<void> {
    const targets = [...this.entries.values()];
    const errors: Error[] = [];
    await Promise.all(
      targets.map(async (entry) => {
        try {
          await entry.stop(reason);
          if (this.entries.get(entry.id) === entry) {
            this.entries.delete(entry.id);
          }
        } catch (err) {
          errors.push(err instanceof Error ? err : new Error(String(err)));
        }
      }),
    );
    if (errors.length === 1) throw errors[0]!;
    if (errors.length > 1) {
      throw new AggregateError(
        errors,
        `Failed to stop ${errors.length} Codex client(s) during ${reason}.`,
      );
    }
  }

  /**
   * Acquires an exclusive maintenance barrier for `filter`. Concurrent callers
   * with overlapping filters strictly serialize (no two overlapping maintenance
   * windows can interleave), stops all matching active clients (failing closed
   * if any stop fails), runs `fn`, and releases the barrier in `finally`.
   */
  async withMaintenanceLock<T>(
    filter: ClientMaintenanceFilter,
    fn: () => Promise<T>,
  ): Promise<T> {
    let barrier!: MaintenanceBarrier;
    // Wait for overlapping barriers outside any global mutex so concurrent
    // maintenance on disjoint filters (or re-entrant callers waiting on an
    // outer barrier) cannot deadlock behind a single global queue. Once no
    // overlapping barrier exists, add our barrier synchronously in the same
    // turn with zero await gaps.
    while (true) {
      const overlapping = [...this.barriers].filter((b) => filtersOverlap(filter, b.filter));
      if (overlapping.length === 0) {
        let release!: () => void;
        const promise = new Promise<void>((resolve) => {
          release = resolve;
        });
        barrier = { filter, promise, release };
        this.barriers.add(barrier);
        break;
      }
      await Promise.allSettled(overlapping.map((b) => b.promise));
    }

    try {
      await this.stopMatching(filter, "maintenance");
      return await fn();
    } finally {
      this.barriers.delete(barrier);
      barrier.release();
    }
  }

  resetForTest(): void {
    this.entries.clear();
    for (const barrier of this.barriers) barrier.release();
    this.barriers.clear();
  }
}

export const codexClientRegistry = new CodexClientRegistryImpl();

// --- 2. AuthMode / Isolated API-Key Gateway Contract -------------------------

export type CodexAuthMode = "oauth" | "apiKey";

export const DEFAULT_OPENAI_API_BASE_URL = "https://api.openai.com/v1";
export const BAOCODE_CUSTOM_PROVIDER_ID = "baocode_custom";
export const BAOCODE_API_KEY_ENV = "BAOCODE_CODEX_API_KEY";

export interface CodexAuthConfig {
  authMode: CodexAuthMode;
  apiKey?: string;
  apiBaseUrl?: string;
  effectiveBaseUrl: string;
  baseUrlError?: string;
  isolatedHomeDir: string;
  providerId: typeof BAOCODE_CUSTOM_PROVIDER_ID;
  configFingerprint: string;
}

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]", "::1"]);

export function validateApiBaseUrl(raw?: string): {
  url: string;
  error?: string;
} {
  const trimmed = typeof raw === "string" ? raw.trim() : "";
  if (!trimmed) {
    return { url: DEFAULT_OPENAI_API_BASE_URL };
  }
  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return {
      url: DEFAULT_OPENAI_API_BASE_URL,
      error: "API Base URL must be a valid URL.",
    };
  }
  if (parsed.username || parsed.password) {
    return {
      url: DEFAULT_OPENAI_API_BASE_URL,
      error: "API Base URL must not contain embedded credentials.",
    };
  }
  const protocol = parsed.protocol.toLowerCase();
  const host = parsed.hostname.toLowerCase();
  if (protocol === "https:") {
    // Allowed.
  } else if (protocol === "http:" && LOOPBACK_HOSTS.has(host)) {
    // Local loopback HTTP allowed for local proxy/testing.
  } else {
    return {
      url: DEFAULT_OPENAI_API_BASE_URL,
      error: "API Base URL must use https:// (http:// is only allowed for loopback hosts).",
    };
  }
  const normalized = parsed.toString().replace(/\/+$/, "");
  return { url: normalized };
}

function isConflictingProviderConfigKey(rawKey: string): boolean {
  const key = rawKey.trim().replace(/^["']|["']$/g, "");
  if (!key) return false;
  return (
    key === "model_provider" ||
    key === "model_providers" ||
    key === "forced_login_method" ||
    key === "cli_auth_credentials_store" ||
    key === "openai_base_url" ||
    key.startsWith("model_providers.") ||
    key.startsWith("model_providers[")
  );
}

export function hasConflictingProviderExtraArgs(extraArgs: readonly string[]): boolean {
  for (let i = 0; i < extraArgs.length; i++) {
    const arg = (extraArgs[i] ?? "").trim();
    if (!arg) continue;
    let candidate = "";
    if (arg === "-c" || arg === "--config") {
      candidate = extraArgs[i + 1] ?? "";
    } else if (arg.startsWith("-c=")) {
      candidate = arg.slice(3);
    } else if (arg.startsWith("-c") && arg.length > 2) {
      // Attached short flag: `-cmodel_provider=...`
      candidate = arg.slice(2);
    } else if (arg.startsWith("--config=")) {
      candidate = arg.slice(9);
    } else if (arg === "--forced-login-method" || arg.startsWith("--forced-login-method=")) {
      return true;
    } else if (arg === "--profile" || arg === "-p" || arg.startsWith("--profile=")) {
      return true;
    }
    if (!candidate) continue;
    const eqIndex = candidate.indexOf("=");
    const key = (eqIndex >= 0 ? candidate.slice(0, eqIndex) : candidate).trim();
    if (isConflictingProviderConfigKey(key)) {
      return true;
    }
  }
  return false;
}

export function resolveCodexAuthConfig(host: KernelHostContext): CodexAuthConfig {
  const rawMode = host.config.authMode;
  const authMode: CodexAuthMode = rawMode === "apiKey" ? "apiKey" : "oauth";
  const rawKey = typeof host.secrets.apiKey === "string" ? host.secrets.apiKey.trim() : "";
  const apiKey = rawKey.length > 0 ? rawKey : undefined;
  const rawBase = typeof host.config.apiBaseUrl === "string" ? host.config.apiBaseUrl.trim() : "";
  const validated = validateApiBaseUrl(rawBase || undefined);
  const pluginDataDir = host.pluginDataDir?.trim() || "";
  const dataDir = host.dataDir?.trim() || "";
  const isolatedHomeDir = pluginDataDir
    ? join(pluginDataDir, "apikey-home")
    : dataDir
      ? join(dataDir, "kernels", "data", "codex", "apikey-home")
      : "";
  const hashInput = [
    authMode,
    validated.url,
    validated.error ?? "",
    apiKey ? createHash("sha256").update(apiKey).digest("hex") : "nokey",
  ].join("|");
  const configFingerprint = createHash("sha256").update(hashInput).digest("hex").slice(0, 16);
  return {
    authMode,
    apiKey,
    apiBaseUrl: rawBase || undefined,
    effectiveBaseUrl: validated.url,
    baseUrlError: validated.error,
    isolatedHomeDir,
    providerId: BAOCODE_CUSTOM_PROVIDER_ID,
    configFingerprint,
  };
}

export function buildApiKeyProviderOverrides(auth: CodexAuthConfig): {
  args: string[];
  env: Record<string, string>;
} {
  if (auth.baseUrlError) {
    throw new Error(auth.baseUrlError);
  }
  if (!auth.apiKey) {
    throw new Error("OpenAI / Gateway API Key is required when Authentication mode is API Key.");
  }
  const args = [
    "-c",
    `cli_auth_credentials_store="ephemeral"`,
    "-c",
    `model_provider=${JSON.stringify(auth.providerId)}`,
    "-c",
    `model_providers.${auth.providerId}.name="BaoCode Custom"`,
    "-c",
    `model_providers.${auth.providerId}.base_url=${JSON.stringify(auth.effectiveBaseUrl)}`,
    "-c",
    `model_providers.${auth.providerId}.wire_api="responses"`,
    "-c",
    `model_providers.${auth.providerId}.env_key=${JSON.stringify(BAOCODE_API_KEY_ENV)}`,
    "-c",
    `model_providers.${auth.providerId}.requires_openai_auth=false`,
  ];
  return {
    args,
    env: {
      [BAOCODE_API_KEY_ENV]: auth.apiKey,
    },
  };
}

// --- 3. MCP Bidirectional Name Map -------------------------------------------

export interface McpNameMap {
  toDisplayName(codexKey: string): string;
  toCodexKey(displayName: string): string | undefined;
  entries(): ReadonlyArray<{ displayName: string; codexKey: string }>;
}

export function sanitizeCodexMcpKey(raw: string): string {
  const cleaned = raw
    .trim()
    .replace(/[^A-Za-z0-9_]/g, "_")
    .replace(/_+/g, "_")
    .replace(/^_+|_+$/g, "");
  return cleaned || "mcp";
}

export function createMcpNameMap(pairs: ReadonlyArray<{ displayName: string; codexKey: string }>): McpNameMap {
  const byCodex = new Map<string, string>();
  const byDisplay = new Map<string, string>();
  for (const { displayName, codexKey } of pairs) {
    byCodex.set(codexKey, displayName);
    byDisplay.set(displayName, codexKey);
  }
  return {
    toDisplayName(codexKey: string): string {
      return byCodex.get(codexKey) ?? codexKey;
    },
    toCodexKey(displayName: string): string | undefined {
      return byDisplay.get(displayName);
    },
    entries() {
      return pairs;
    },
  };
}

// --- 4. Persistent Session-Account, Auth Fingerprint & Pending Handoff State -

export interface PendingSwitchHandoffRecord {
  fromAccountId?: string | null;
  toAccountId: string;
  createdAt: number;
}

export interface PersistedSessionStateFile {
  version: 1;
  threadAccounts: Record<string, string>;
  threadAuthFingerprints?: Record<string, string>;
  pendingHandoffs: Record<string, PendingSwitchHandoffRecord>;
}

const MAX_TRACKED_THREADS = 512;
const MAX_PENDING_HANDOFFS = 128;

export class CodexSessionStateStore {
  private readonly filePath: string;

  constructor(pluginDataDir: string) {
    const trimmed = pluginDataDir?.trim();
    if (!trimmed) {
      throw new Error("CodexSessionStateStore requires a non-empty pluginDataDir.");
    }
    this.filePath = join(trimmed, "session-state.json");
  }

  private read(): PersistedSessionStateFile & { threadAuthFingerprints: Record<string, string> } {
    if (!existsSync(this.filePath)) {
      return { version: 1, threadAccounts: {}, threadAuthFingerprints: {}, pendingHandoffs: {} };
    }
    try {
      const parsed = JSON.parse(readFileSync(this.filePath, "utf8")) as Partial<PersistedSessionStateFile>;
      return {
        version: 1,
        threadAccounts:
          parsed.threadAccounts && typeof parsed.threadAccounts === "object"
            ? { ...parsed.threadAccounts }
            : {},
        threadAuthFingerprints:
          parsed.threadAuthFingerprints && typeof parsed.threadAuthFingerprints === "object"
            ? { ...parsed.threadAuthFingerprints }
            : {},
        pendingHandoffs:
          parsed.pendingHandoffs && typeof parsed.pendingHandoffs === "object"
            ? { ...parsed.pendingHandoffs }
            : {},
      };
    } catch {
      return { version: 1, threadAccounts: {}, threadAuthFingerprints: {}, pendingHandoffs: {} };
    }
  }

  private write(data: PersistedSessionStateFile): void {
    const dir = dirname(this.filePath);
    mkdirSync(dir, { recursive: true });
    const tmp = `${this.filePath}.${process.pid}.${Date.now()}.tmp`;
    writeFileSync(tmp, JSON.stringify(data, null, 2) + "\n", "utf8");
    renameSync(tmp, this.filePath);
  }

  getThreadAccount(threadId: string): string | undefined {
    return this.read().threadAccounts[threadId];
  }

  setThreadAccount(threadId: string, accountId: string): void {
    const state = this.read();
    state.threadAccounts[threadId] = accountId;
    const keys = Object.keys(state.threadAccounts);
    if (keys.length > MAX_TRACKED_THREADS) {
      for (const oldKey of keys.slice(0, keys.length - MAX_TRACKED_THREADS)) {
        delete state.threadAccounts[oldKey];
      }
    }
    this.write(state);
  }

  getThreadAuthFingerprint(threadId: string): string | undefined {
    return this.read().threadAuthFingerprints[threadId];
  }

  setThreadAuthFingerprint(threadId: string, fingerprint: string): void {
    const state = this.read();
    state.threadAuthFingerprints[threadId] = fingerprint;
    const keys = Object.keys(state.threadAuthFingerprints);
    if (keys.length > MAX_TRACKED_THREADS) {
      for (const oldKey of keys.slice(0, keys.length - MAX_TRACKED_THREADS)) {
        delete state.threadAuthFingerprints[oldKey];
      }
    }
    this.write(state);
  }

  deleteThread(threadId: string): void {
    const state = this.read();
    let changed = false;
    if (threadId in state.threadAccounts) {
      delete state.threadAccounts[threadId];
      changed = true;
    }
    if (threadId in state.threadAuthFingerprints) {
      delete state.threadAuthFingerprints[threadId];
      changed = true;
    }
    if (changed) this.write(state);
  }

  getPendingHandoff(sessionKey: string): PendingSwitchHandoffRecord | undefined {
    return this.read().pendingHandoffs[sessionKey];
  }

  setPendingHandoff(sessionKey: string, record: PendingSwitchHandoffRecord): void {
    const state = this.read();
    state.pendingHandoffs[sessionKey] = record;
    const keys = Object.keys(state.pendingHandoffs);
    if (keys.length > MAX_PENDING_HANDOFFS) {
      for (const oldKey of keys.slice(0, keys.length - MAX_PENDING_HANDOFFS)) {
        delete state.pendingHandoffs[oldKey];
      }
    }
    this.write(state);
  }

  clearPendingHandoff(sessionKey: string): void {
    const state = this.read();
    if (!(sessionKey in state.pendingHandoffs)) return;
    delete state.pendingHandoffs[sessionKey];
    this.write(state);
  }

  forgetSession(sessionKey?: string, threadId?: string): void {
    const state = this.read();
    let changed = false;
    if (sessionKey && sessionKey in state.pendingHandoffs) {
      delete state.pendingHandoffs[sessionKey];
      changed = true;
    }
    if (threadId) {
      if (threadId in state.threadAccounts) {
        delete state.threadAccounts[threadId];
        changed = true;
      }
      if (threadId in state.threadAuthFingerprints) {
        delete state.threadAuthFingerprints[threadId];
        changed = true;
      }
    }
    if (changed) this.write(state);
  }
}
