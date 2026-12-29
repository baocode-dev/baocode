import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import type { KernelHostContext, KernelOption, ModelListResult } from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "./client.ts";
import {
  collectHostSecrets,
  openCodex,
  redactDiagnostics,
  resolveCodexBinary,
  resolveEffectiveCodexHome,
  resolveExtraArgs,
  safeResolveCodexAuthConfig,
} from "./connection.ts";
import { normalizeComparePath } from "./shared_contracts.ts";

export const MODEL_DISCOVERY_TIMEOUT_MS = 12_000;

export const DEFAULT_MODELS: KernelOption[] = [
  {
    id: "gpt-5.5-codex",
    label: "GPT-5.5 Codex",
    description: "Tuned for coding",
    brand: "openai",
  },
  {
    id: "gpt-5.5",
    label: "GPT-5.5",
    description: "General purpose",
    brand: "openai",
  },
  {
    id: "gpt-5.5-mini",
    label: "GPT-5.5 mini",
    description: "Fastest",
    brand: "openai",
  },
];

export const DEFAULT_EFFORTS: KernelOption[] = [
  { id: "low", label: "Low", description: "Faster responses with lighter reasoning" },
  { id: "medium", label: "Medium", description: "Balanced reasoning and speed" },
  { id: "high", label: "High", description: "Deeper reasoning for harder tasks" },
];

export const DEFAULT_CONTEXTS: KernelOption[] = [
  { id: "default", label: "Default", description: "Use Codex default context window" },
  { id: "272000", label: "272K", description: "272,000 tokens" },
  { id: "400000", label: "400K", description: "400,000 tokens" },
  { id: "872000", label: "872K", description: "872,000 tokens" },
  { id: "1000000", label: "1M", description: "1,000,000 tokens" },
];

export const DEFAULT_FAST: KernelOption[] = [
  {
    id: "fast",
    label: "Fast",
    description: "Faster responses with priority service tier",
    icon: "fast",
  },
];

const DEFAULT_ULTRAFAST: KernelOption = {
  id: "ultrafast",
  label: "Ultrafast",
  description: "Ultra-fast responses with highest priority tier",
  icon: "fast",
};

export type CodexInputModality = "text" | "image" | "audio";

export interface CodexModelUpgradeInfo {
  model: string;
  upgradeCopy?: string;
  modelLink?: string;
  migrationMarkdown?: string;
  retirementAt?: number;
}

export interface CodexModelList {
  models: KernelOption[];
  effortsByModel: Record<string, KernelOption[]>;
  fastByModel: Record<string, KernelOption[]>;
  fastWireTierByModel: Record<string, string>;
  defaults: Record<string, string>;
  defaultModel?: string;
  defaultServiceTierByModel?: Record<string, string>;
  inputModalitiesByModel?: Record<string, CodexInputModality[]>;
  upgradeInfoByModel?: Record<string, CodexModelUpgradeInfo>;
  serviceTierWireByModel?: Record<string, Record<string, string>>;
}

export interface LastModelsScope {
  accountId?: string;
  codexHome?: string;
  /** Optional auth fingerprint guard; skips writing if live config changed mid-flight. */
  expectedAuthFingerprint?: string;
}

/** Default waits between retry attempts when a session cannot load the model catalog. */
export const DEFAULT_MODEL_RETRY_DELAYS_MS: readonly number[] = Object.freeze([
  2_000, 5_000, 15_000, 30_000, 60_000,
]);

let activeModelRetryDelaysMs: readonly number[] = DEFAULT_MODEL_RETRY_DELAYS_MS;
let activeModelDiscoveryTimeoutMs = MODEL_DISCOVERY_TIMEOUT_MS;

const inFlightGetModels = new Map<string, Promise<ModelListResult>>();

export function getModelRetryDelaysMs(): readonly number[] {
  return activeModelRetryDelaysMs;
}

/** Test hook to override retry backoff delays without sleeping for seconds. */
export function setModelRetryDelaysForTest(delays?: readonly number[]): void {
  activeModelRetryDelaysMs = delays ? [...delays] : DEFAULT_MODEL_RETRY_DELAYS_MS;
}

/** Test hook to override `getModels` discovery timeout without waiting 12 seconds. */
export function setModelDiscoveryTimeoutForTest(timeoutMs?: number): void {
  activeModelDiscoveryTimeoutMs =
    typeof timeoutMs === "number" && Number.isFinite(timeoutMs) && timeoutMs > 0
      ? timeoutMs
      : MODEL_DISCOVERY_TIMEOUT_MS;
}

function field(value: unknown): string | undefined {
  return typeof value === "string" ? value.trim() || undefined : undefined;
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function effortOptions(entries: unknown[]): KernelOption[] {
  const result = new Map<string, KernelOption>();
  for (const entry of entries) {
    const option = record(entry);
    const id =
      field(entry) ??
      field(option.reasoningEffort ?? option.reasoning_effort ?? option.effort ?? option.id);
    if (!id || result.has(id)) continue;
    const description = field(option.description);
    const label =
      field(option.label) ?? (id === "xhigh" ? "Extra high" : id[0]!.toUpperCase() + id.slice(1));
    result.set(id, { id, label, ...(description ? { description } : {}) });
  }
  return [...result.values()];
}

function classifySpeedTier(
  rawId: string | undefined,
  rawName?: string,
): "fast" | "ultrafast" | undefined {
  const lowerId = rawId?.toLowerCase();
  const lowerName = rawName?.toLowerCase();
  if (
    lowerId === "ultrafast" ||
    lowerId === "ultra_fast" ||
    lowerId === "ultra-fast" ||
    lowerName === "ultrafast" ||
    lowerName === "ultra fast"
  ) {
    return "ultrafast";
  }
  if (lowerId === "priority" || lowerId === "fast" || lowerName === "fast") {
    return "fast";
  }
  return undefined;
}

function fastTierOf(row: Record<string, unknown>):
  | {
      options: KernelOption[];
      wireTier?: string;
      wireByOption: Record<string, string>;
    }
  | undefined {
  const rawServiceTiers = row.serviceTiers ?? row.service_tiers;
  const rawSpeedTiers = row.additionalSpeedTiers ?? row.additional_speed_tiers;
  if (!Array.isArray(rawServiceTiers) && !Array.isArray(rawSpeedTiers)) {
    return undefined;
  }

  const optionsById = new Map<string, KernelOption>();
  const wireByOption: Record<string, string> = Object.create(null);

  if (Array.isArray(rawServiceTiers)) {
    for (const entry of rawServiceTiers) {
      const tier = record(entry);
      const id = field(entry) ?? field(tier.id ?? tier.tier);
      const name = field(tier.name ?? tier.label);
      const kind = classifySpeedTier(id, name);
      if (!kind || optionsById.has(kind)) continue;
      const description = field(tier.description);
      if (kind === "ultrafast") {
        optionsById.set(kind, {
          id: "ultrafast",
          label: name ?? DEFAULT_ULTRAFAST.label,
          description: description ?? DEFAULT_ULTRAFAST.description,
          icon: "fast",
        });
        wireByOption.ultrafast = id ?? "ultrafast";
      } else {
        optionsById.set(kind, {
          id: "fast",
          label: name ?? "Fast",
          description: description ?? DEFAULT_FAST[0]!.description,
          icon: "fast",
        });
        wireByOption.fast = id ?? "fast";
      }
    }
  }

  if (Array.isArray(rawSpeedTiers)) {
    for (const entry of rawSpeedTiers) {
      const tier = record(entry);
      const raw = field(entry) ?? field(tier.id ?? tier.tier ?? tier.name);
      const kind = classifySpeedTier(raw);
      if (!kind || optionsById.has(kind)) continue;
      const lower = raw!.toLowerCase();
      if (kind === "ultrafast") {
        optionsById.set(kind, { ...DEFAULT_ULTRAFAST });
        wireByOption.ultrafast = lower === "ultrafast" ? "ultrafast" : raw!;
      } else {
        optionsById.set(kind, { ...DEFAULT_FAST[0]! });
        wireByOption.fast = lower === "priority" ? "priority" : "fast";
      }
    }
  }

  const options = [...optionsById.values()];
  const wireTier = wireByOption.fast ?? wireByOption.ultrafast;
  return { options, wireTier, wireByOption };
}

function parseInputModalities(raw: unknown): CodexInputModality[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const seen = new Set<CodexInputModality>();
  for (const item of raw) {
    const value = field(item)?.toLowerCase();
    if (value === "text" || value === "image" || value === "audio") {
      seen.add(value);
    }
  }
  return seen.size > 0 ? [...seen] : [];
}

function parseUpgradeInfo(row: Record<string, unknown>): CodexModelUpgradeInfo | undefined {
  const rawInfo = row.upgradeInfo ?? row.upgrade_info;
  const upgradeSlug = field(row.upgrade);
  if (rawInfo && typeof rawInfo === "object" && !Array.isArray(rawInfo)) {
    const info = record(rawInfo);
    const target = field(info.model) ?? upgradeSlug;
    if (!target) return undefined;
    const upgradeCopy = field(info.upgradeCopy ?? info.upgrade_copy);
    const modelLink = field(info.modelLink ?? info.model_link);
    const migrationMarkdown = field(info.migrationMarkdown ?? info.migration_markdown);
    const rawRetirement = info.retirementAt ?? info.retirement_at;
    const retirementAt =
      typeof rawRetirement === "number" && Number.isFinite(rawRetirement)
        ? rawRetirement
        : undefined;
    return {
      model: target,
      ...(upgradeCopy ? { upgradeCopy } : {}),
      ...(modelLink ? { modelLink } : {}),
      ...(migrationMarkdown ? { migrationMarkdown } : {}),
      ...(retirementAt !== undefined ? { retirementAt } : {}),
    };
  }
  if (upgradeSlug) {
    return { model: upgradeSlug };
  }
  return undefined;
}

/** Both a chat session and plugin/models use the same native model/effort catalog. */
export async function listModels(
  client: CodexClient,
  timeoutMs = activeModelDiscoveryTimeoutMs,
): Promise<CodexModelList> {
  const models = new Map<string, KernelOption>();
  const effortsByModel: Record<string, KernelOption[]> = Object.create(null);
  const fastByModel: Record<string, KernelOption[]> = Object.create(null);
  const fastWireTierByModel: Record<string, string> = Object.create(null);
  const serviceTierWireByModel: Record<string, Record<string, string>> = Object.create(null);
  const defaultServiceTierByModel: Record<string, string> = Object.create(null);
  const inputModalitiesByModel: Record<string, CodexInputModality[]> = Object.create(null);
  const upgradeInfoByModel: Record<string, CodexModelUpgradeInfo> = Object.create(null);
  const defaults: Record<string, string> = Object.create(null);
  const cursors = new Set<string>();
  const deadline = Date.now() + timeoutMs;
  let cursor: string | undefined;
  let defaultModel: string | undefined;

  // A broken server may return an endless stream of cursors. Bound the whole
  // query, including pagination, without closing a session's shared transport.
  for (let page = 0; page < 20; page++) {
    const remaining = deadline - Date.now();
    if (remaining <= 0) throw new Error("Codex model/list timed out");
    const response = await client.request<unknown>(
      "model/list",
      { limit: 100, ...(cursor ? { cursor } : {}) },
      remaining,
    );
    const data = record(response);
    const entries = Array.isArray(response) ? response : (data.data ?? data.models);
    if (!Array.isArray(entries)) throw new Error("Invalid Codex model/list response");
    for (const entry of entries) {
      const row = record(entry);
      if (row.hidden === true || row.visibility === "hide") continue;
      // Codex accepts the model slug in turn/start. id can identify a catalog
      // entry instead, and '*' is reserved for default efforts by BaoCode.
      const id = field(row.model) ?? field(row.id) ?? field(row.slug) ?? field(entry);
      if (!id || id === "*" || Object.hasOwn(Object.prototype, id)) continue;
      if (!defaultModel && (row.isDefault === true || row.is_default === true)) defaultModel = id;
      if (models.has(id)) continue;
      const description = field(row.description);
      models.set(id, {
        id,
        label: field(row.displayName ?? row.display_name ?? row.label) ?? id,
        ...(description ? { description } : {}),
        brand: "openai",
      });
      const raw =
        row.supportedReasoningEfforts ??
        row.supported_reasoning_efforts ??
        row.supportedReasoningLevels ??
        row.supported_reasoning_levels;
      const efforts = Array.isArray(raw) ? effortOptions(raw) : undefined;
      if (efforts) effortsByModel[id] = efforts;
      const preferred = field(row.defaultReasoningEffort ?? row.default_reasoning_effort);
      if (preferred && (!efforts || efforts.some((o) => o.id === preferred))) {
        defaults[id] = preferred;
      } else if (efforts?.length) {
        defaults[id] = efforts.find((o) => o.id === "medium")?.id ?? efforts[0]!.id;
      }
      const fastTier = fastTierOf(row);
      if (fastTier) {
        fastByModel[id] = fastTier.options;
        if (fastTier.wireTier) fastWireTierByModel[id] = fastTier.wireTier;
        if (Object.keys(fastTier.wireByOption).length > 0) {
          serviceTierWireByModel[id] = fastTier.wireByOption;
        }
      }
      const defaultTier = field(row.defaultServiceTier ?? row.default_service_tier);
      if (defaultTier) defaultServiceTierByModel[id] = defaultTier;
      const modalities = parseInputModalities(row.inputModalities ?? row.input_modalities);
      if (modalities !== undefined) inputModalitiesByModel[id] = modalities;
      const upgradeInfo = parseUpgradeInfo(row);
      if (upgradeInfo) upgradeInfoByModel[id] = upgradeInfo;
    }
    const next = data.nextCursor ?? data.next_cursor;
    if (typeof next !== "string" || !next || cursors.has(next)) break;
    cursor = next;
    cursors.add(cursor);
  }
  return {
    models: [...models.values()],
    effortsByModel,
    fastByModel,
    fastWireTierByModel,
    defaults,
    defaultModel: defaultModel ?? models.keys().next().value,
    ...(Object.keys(defaultServiceTierByModel).length > 0 ? { defaultServiceTierByModel } : {}),
    ...(Object.keys(inputModalitiesByModel).length > 0 ? { inputModalitiesByModel } : {}),
    ...(Object.keys(upgradeInfoByModel).length > 0 ? { upgradeInfoByModel } : {}),
    ...(Object.keys(serviceTierWireByModel).length > 0 ? { serviceTierWireByModel } : {}),
  };
}

const LAST_MODELS_FILE = "last-models.json";

function lastModelsCachePathForParts(
  pluginDataDir: string | undefined,
  authMode: "oauth" | "apiKey",
  authFingerprint: string,
  codexHome: string | undefined,
  explicitHome: string | undefined,
  explicitAccount: string | undefined,
): string | undefined {
  const trimmedDir = pluginDataDir?.trim();
  if (!trimmedDir) return undefined;
  if (authMode === "apiKey") {
    return join(trimmedDir, `last-models-apikey-${authFingerprint}.json`);
  }
  let scopeKey: string | undefined;
  if (explicitHome) {
    scopeKey = `home:${resolve(explicitHome)}`;
  } else if (explicitAccount) {
    scopeKey = `account:${explicitAccount}`;
  } else if (codexHome) {
    scopeKey = `home:${resolve(codexHome)}`;
  }
  if (!scopeKey) return join(trimmedDir, LAST_MODELS_FILE);
  const digest = createHash("sha256").update(scopeKey).digest("hex").slice(0, 12);
  return join(trimmedDir, `last-models-${digest}.json`);
}

function lastModelsCachePath(
  host: KernelHostContext,
  scope?: LastModelsScope,
): string | undefined {
  const auth = safeResolveCodexAuthConfig(host);
  const explicitHome = scope?.codexHome?.trim() || undefined;
  const explicitAccount = scope?.accountId?.trim() || undefined;
  const scopedHome =
    auth.authMode === "apiKey"
      ? auth.isolatedHomeDir
      : (explicitHome || resolveEffectiveCodexHome(host));
  return lastModelsCachePathForParts(
    host.pluginDataDir,
    auth.authMode,
    auth.configFingerprint,
    scopedHome,
    explicitHome,
    explicitAccount,
  );
}

interface ModelDiscoverySnapshot {
  authMode: "oauth" | "apiKey";
  authFingerprint: string;
  codexHome?: string;
  pluginDataDir: string;
  cachePath?: string;
  cacheKey: string;
  extraSecrets: string[];
  frozenCtx: KernelHostContext;
}

function computeModelScopeParts(host: KernelHostContext, scope?: LastModelsScope) {
  const auth = safeResolveCodexAuthConfig(host);
  const explicitHome = scope?.codexHome?.trim() || undefined;
  const explicitAccount = scope?.accountId?.trim() || undefined;
  const codexHome =
    auth.authMode === "apiKey"
      ? auth.isolatedHomeDir
      : (explicitHome || resolveEffectiveCodexHome(host));
  const bin = normalizeComparePath(resolveCodexBinary(host) ?? "");
  const extra = resolveExtraArgs(host).join("\0");
  const dataDir = normalizeComparePath(host.pluginDataDir);
  const cacheKey =
    auth.authMode === "apiKey"
      ? `apikey:${auth.configFingerprint}|bin:${bin}|args:${extra}|data:${dataDir}`
      : `oauth:${explicitAccount ?? ""}|home:${normalizeComparePath(codexHome ?? "")}|bin:${bin}|args:${extra}|data:${dataDir}`;
  return {
    authMode: auth.authMode,
    authFingerprint: auth.configFingerprint,
    codexHome,
    explicitHome,
    explicitAccount,
    cacheKey,
  };
}

function captureModelDiscoverySnapshot(
  host: KernelHostContext,
  scope?: LastModelsScope,
): ModelDiscoverySnapshot {
  const parts = computeModelScopeParts(host, scope);
  const cachePath = lastModelsCachePathForParts(
    host.pluginDataDir,
    parts.authMode,
    parts.authFingerprint,
    parts.codexHome,
    parts.explicitHome,
    parts.explicitAccount,
  );
  const frozenCtx: KernelHostContext = {
    ...host,
    config: { ...(host.config ?? {}) },
    secrets: { ...(host.secrets ?? {}) },
    proxyEnv: { ...(host.proxyEnv ?? {}) },
    env: { ...(host.env ?? {}) },
  };
  return {
    authMode: parts.authMode,
    authFingerprint: parts.authFingerprint,
    codexHome: parts.codexHome,
    pluginDataDir: host.pluginDataDir,
    cachePath,
    cacheKey: parts.cacheKey,
    extraSecrets: collectHostSecrets(host),
    frozenCtx,
  };
}

function isLiveContextMatchingSnapshot(
  liveCtx: KernelHostContext,
  snapshot: ModelDiscoverySnapshot,
): boolean {
  return computeModelScopeParts(liveCtx).cacheKey === snapshot.cacheKey;
}

function readLastModelsAtPath(file: string | undefined): CodexModelList | undefined {
  if (!file) return undefined;
  try {
    const decoded: unknown = JSON.parse(readFileSync(file, "utf8"));
    return parseCachedModelList(decoded);
  } catch {
    return undefined;
  }
}

function writeLastModelsAtPath(
  pluginDataDir: string,
  file: string | undefined,
  catalog: CodexModelList,
): void {
  if (!catalog.models.length || !file) return;
  const defaultModel = catalog.defaultModel;
  const ordered = defaultModel
    ? [
        ...catalog.models.filter((m) => m.id === defaultModel),
        ...catalog.models.filter((m) => m.id !== defaultModel),
      ]
    : [...catalog.models];
  const payload = {
    version: 1,
    models: ordered,
    effortsByModel: catalog.effortsByModel,
    fastByModel: catalog.fastByModel,
    fastWireTierByModel: catalog.fastWireTierByModel,
    defaults: catalog.defaults,
    ...(defaultModel ? { defaultModel } : {}),
    ...(catalog.defaultServiceTierByModel
      ? { defaultServiceTierByModel: catalog.defaultServiceTierByModel }
      : {}),
    ...(catalog.inputModalitiesByModel
      ? { inputModalitiesByModel: catalog.inputModalitiesByModel }
      : {}),
    ...(catalog.upgradeInfoByModel ? { upgradeInfoByModel: catalog.upgradeInfoByModel } : {}),
    ...(catalog.serviceTierWireByModel
      ? { serviceTierWireByModel: catalog.serviceTierWireByModel }
      : {}),
  };
  const temp = `${file}.${process.pid}.${Date.now()}.${Math.random().toString(36).slice(2, 8)}.tmp`;
  try {
    mkdirSync(pluginDataDir, { recursive: true });
    writeFileSync(temp, JSON.stringify(payload));
    renameSync(temp, file);
  } catch {
    try {
      unlinkSync(temp);
    } catch {
      // Ignore cleanup error.
    }
  }
}

function sanitizeCachedOption(raw: unknown): KernelOption | undefined {
  const row = record(raw);
  const id = field(row.id);
  const label = field(row.label);
  if (!id || !label || id === "*" || Object.hasOwn(Object.prototype, id)) return undefined;
  const description = field(row.description);
  const brand = field(row.brand);
  const icon = field(row.icon);
  return {
    id,
    label,
    ...(description ? { description } : {}),
    ...(brand ? { brand } : {}),
    ...(icon ? { icon } : {}),
  };
}

function sanitizeCachedOptionMap(
  raw: unknown,
  allowedModels: Set<string>,
): Record<string, KernelOption[]> {
  const out: Record<string, KernelOption[]> = Object.create(null);
  const map = record(raw);
  for (const [key, value] of Object.entries(map)) {
    if (!allowedModels.has(key) || !Array.isArray(value)) continue;
    const seen = new Set<string>();
    const options: KernelOption[] = [];
    for (const item of value) {
      const option = sanitizeCachedOption(item);
      if (!option || seen.has(option.id)) continue;
      seen.add(option.id);
      options.push(option);
    }
    out[key] = options;
  }
  return out;
}

function sanitizeCachedStringMap(
  raw: unknown,
  allowedModels: Set<string>,
): Record<string, string> {
  const out: Record<string, string> = Object.create(null);
  const map = record(raw);
  for (const [key, value] of Object.entries(map)) {
    if (!allowedModels.has(key)) continue;
    const text = field(value);
    if (text) out[key] = text;
  }
  return out;
}

function sanitizeCachedNestedStringMap(
  raw: unknown,
  allowedModels: Set<string>,
): Record<string, Record<string, string>> {
  const out: Record<string, Record<string, string>> = Object.create(null);
  const map = record(raw);
  for (const [key, value] of Object.entries(map)) {
    if (!allowedModels.has(key)) continue;
    const inner = record(value);
    const cleaned: Record<string, string> = Object.create(null);
    let count = 0;
    for (const [k, v] of Object.entries(inner)) {
      if (Object.hasOwn(Object.prototype, k)) continue;
      const text = field(v);
      if (text) {
        cleaned[k] = text;
        count++;
      }
    }
    if (count > 0) out[key] = cleaned;
  }
  return out;
}

function sanitizeCachedModalitiesMap(
  raw: unknown,
  allowedModels: Set<string>,
): Record<string, CodexInputModality[]> {
  const out: Record<string, CodexInputModality[]> = Object.create(null);
  const map = record(raw);
  for (const [key, value] of Object.entries(map)) {
    if (!allowedModels.has(key)) continue;
    const parsed = parseInputModalities(value);
    if (parsed !== undefined) out[key] = parsed;
  }
  return out;
}

function sanitizeCachedUpgradeInfoMap(
  raw: unknown,
  allowedModels: Set<string>,
): Record<string, CodexModelUpgradeInfo> {
  const out: Record<string, CodexModelUpgradeInfo> = Object.create(null);
  const map = record(raw);
  for (const [key, value] of Object.entries(map)) {
    if (!allowedModels.has(key)) continue;
    const parsed = parseUpgradeInfo({ upgradeInfo: value });
    if (parsed) out[key] = parsed;
  }
  return out;
}

function parseCachedModelList(raw: unknown): CodexModelList | undefined {
  // Accept both the full v1 snapshot object and a bare KernelOption[] array.
  const rows = Array.isArray(raw) ? raw : record(raw).models;
  if (!Array.isArray(rows)) return undefined;
  const seen = new Set<string>();
  const models: KernelOption[] = [];
  for (const row of rows) {
    const option = sanitizeCachedOption(row);
    if (!option || seen.has(option.id)) continue;
    seen.add(option.id);
    models.push({ ...option, brand: option.brand ?? "openai" });
  }
  if (!models.length) return undefined;
  if (Array.isArray(raw)) {
    return {
      models,
      effortsByModel: Object.create(null),
      fastByModel: Object.create(null),
      fastWireTierByModel: Object.create(null),
      defaults: Object.create(null),
      defaultModel: models[0]!.id,
    };
  }
  const obj = record(raw);
  const rawDefault = field(obj.defaultModel);
  const defaultModel = rawDefault && seen.has(rawDefault) ? rawDefault : models[0]!.id;
  const defaultServiceTierByModel = sanitizeCachedStringMap(obj.defaultServiceTierByModel, seen);
  const inputModalitiesByModel = sanitizeCachedModalitiesMap(obj.inputModalitiesByModel, seen);
  const upgradeInfoByModel = sanitizeCachedUpgradeInfoMap(obj.upgradeInfoByModel, seen);
  const serviceTierWireByModel = sanitizeCachedNestedStringMap(obj.serviceTierWireByModel, seen);
  return {
    models,
    effortsByModel: sanitizeCachedOptionMap(obj.effortsByModel, seen),
    fastByModel: sanitizeCachedOptionMap(obj.fastByModel, seen),
    fastWireTierByModel: sanitizeCachedStringMap(obj.fastWireTierByModel, seen),
    defaults: sanitizeCachedStringMap(obj.defaults, seen),
    defaultModel,
    ...(Object.keys(defaultServiceTierByModel).length > 0 ? { defaultServiceTierByModel } : {}),
    ...(Object.keys(inputModalitiesByModel).length > 0 ? { inputModalitiesByModel } : {}),
    ...(Object.keys(upgradeInfoByModel).length > 0 ? { upgradeInfoByModel } : {}),
    ...(Object.keys(serviceTierWireByModel).length > 0 ? { serviceTierWireByModel } : {}),
  };
}

/**
 * Reads the last full model catalog returned by Codex for this host/account
 * (or API-key gateway fingerprint) scope, with the server default placed first.
 */
export function readLastModels(
  host: KernelHostContext,
  scope?: LastModelsScope,
): CodexModelList | undefined {
  return readLastModelsAtPath(lastModelsCachePath(host, scope));
}

/**
 * Convenience reader for session connect to populate cached models immediately
 * without blocking `ready` on a live `model/list` RPC.
 */
export function readCachedModels(
  ctx: KernelHostContext,
  codexHome?: string | LastModelsScope,
): CodexModelList | undefined {
  const scope: LastModelsScope | undefined =
    typeof codexHome === "string"
      ? codexHome.trim()
        ? { codexHome }
        : undefined
      : codexHome;
  return readLastModels(ctx, scope);
}

/**
 * Atomically persists the full model catalog (models, per-model efforts, fast
 * service-tier metadata, 0.180.0 metadata, and defaults) scoped to the active
 * account / CODEX_HOME or API-key gateway fingerprint.
 */
export function saveLastModels(
  host: KernelHostContext,
  catalog: CodexModelList,
  scope?: LastModelsScope,
): void {
  if (!catalog.models.length) return;
  if (scope?.expectedAuthFingerprint) {
    const liveAuth = safeResolveCodexAuthConfig(host);
    if (liveAuth.configFingerprint !== scope.expectedAuthFingerprint) return;
  }
  writeLastModelsAtPath(host.pluginDataDir, lastModelsCachePath(host, scope), catalog);
}

export function toModelListResult(catalog: CodexModelList): ModelListResult {
  const models = [...catalog.models];
  const index = models.findIndex((option) => option.id === catalog.defaultModel);
  if (index > 0) models.unshift(...models.splice(index, 1));
  return {
    models,
    effortsByModel: catalog.effortsByModel,
    defaultContexts: [...DEFAULT_CONTEXTS],
    ...(Object.keys(catalog.fastByModel).length > 0 ? { fastByModel: catalog.fastByModel } : {}),
  };
}

async function discoverModelsLive(
  liveCtx: KernelHostContext,
  snapshot: ModelDiscoverySnapshot,
): Promise<ModelListResult> {
  const timeoutMs = activeModelDiscoveryTimeoutMs;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  let client: CodexClient | undefined;
  try {
    client = await openCodex(snapshot.frozenCtx, controller.signal);
    const catalog = await listModels(client, timeoutMs);
    const result = toModelListResult(catalog);
    // Re-check live host context before persisting so a slow gateway-A response
    // never writes into gateway-B's bucket after an in-place config mutation.
    if (result.models.length > 0 && isLiveContextMatchingSnapshot(liveCtx, snapshot)) {
      writeLastModelsAtPath(snapshot.pluginDataDir, snapshot.cachePath, {
        ...catalog,
        models: result.models,
      });
    }
    return result;
  } catch (error) {
    if (client && error instanceof CodexRpcError && error.code === -32601) {
      return {
        models: [...DEFAULT_MODELS],
        defaultEfforts: [...DEFAULT_EFFORTS],
        defaultContexts: [...DEFAULT_CONTEXTS],
        defaultFast: [...DEFAULT_FAST],
      };
    }
    liveCtx.log?.("warn", "Codex model discovery failed", {
      error: redactDiagnostics(
        error instanceof Error ? error.message : String(error),
        snapshot.extraSecrets,
      ),
    });
    if (isLiveContextMatchingSnapshot(liveCtx, snapshot)) {
      const cached = readLastModelsAtPath(snapshot.cachePath);
      if (cached && cached.models.length > 0) {
        return toModelListResult(cached);
      }
    }
    if (controller.signal.aborted) throw new Error("Codex model discovery timed out");
    // Don't send server diagnostics (possibly provider secrets) to the picker.
    throw new Error("Could not load Codex models. Check the Codex CLI and sign-in status.");
  } finally {
    clearTimeout(timer);
    await client?.close();
  }
}

const MAX_DRIFT_RETRIES = 1;

async function getModelsWithRetry(
  ctx: KernelHostContext,
  opts: { refresh?: boolean } | undefined,
  attempt: number,
): Promise<ModelListResult> {
  const snapshot = captureModelDiscoverySnapshot(ctx);

  if (opts?.refresh === false) {
    const cached = readLastModelsAtPath(snapshot.cachePath);
    if (cached && cached.models.length > 0) {
      return toModelListResult(cached);
    }
  }

  const key = snapshot.cacheKey;
  let task = inFlightGetModels.get(key);
  if (!task) {
    task = discoverModelsLive(ctx, snapshot).finally(() => {
      if (inFlightGetModels.get(key) === task) {
        inFlightGetModels.delete(key);
      }
    });
    inFlightGetModels.set(key, task);
  }

  try {
    const result = await task;
    if (!isLiveContextMatchingSnapshot(ctx, snapshot)) {
      // Host config/gateway/CLI/extraArgs switched mid-flight; discard stale response
      // and re-read/refresh against the current live scope so runner never receives stale data.
      if (attempt < MAX_DRIFT_RETRIES) {
        return getModelsWithRetry(ctx, opts, attempt + 1);
      }
      throw new Error("Codex configuration changed while loading models.");
    }
    return result;
  } catch (error) {
    if (!isLiveContextMatchingSnapshot(ctx, snapshot)) {
      if (attempt < MAX_DRIFT_RETRIES) {
        return getModelsWithRetry(ctx, opts, attempt + 1);
      }
      throw new Error("Codex configuration changed while loading models.");
    }
    throw error;
  }
}

/**
 * Read the picker without creating a thread.
 * Supports `opts.refresh === false` instant disk-cache reads, 12s live discovery
 * timeout, single-flight deduplication per cache scope, stale-write & stale-return
 * protection across in-place gateway/config switches, and cached fallback on failure.
 */
export async function getModels(
  ctx: KernelHostContext,
  opts?: { refresh?: boolean },
): Promise<ModelListResult> {
  return getModelsWithRetry(ctx, opts, 0);
}
