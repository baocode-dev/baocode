import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import type { KernelHostContext, KernelOption, ModelListResult } from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "./client.ts";
import {
  CATALOG_TIMEOUT_MS,
  openCodex,
  redactDiagnostics,
  resolveEffectiveCodexHome,
} from "./connection.ts";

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

export interface CodexModelList {
  models: KernelOption[];
  effortsByModel: Record<string, KernelOption[]>;
  fastByModel: Record<string, KernelOption[]>;
  fastWireTierByModel: Record<string, string>;
  defaults: Record<string, string>;
  defaultModel?: string;
}

export interface LastModelsScope {
  accountId?: string;
  codexHome?: string;
}

/** Default waits between retry attempts when a session cannot load the model catalog. */
export const DEFAULT_MODEL_RETRY_DELAYS_MS: readonly number[] = Object.freeze([
  2_000, 5_000, 15_000, 30_000, 60_000,
]);

let activeModelRetryDelaysMs: readonly number[] = DEFAULT_MODEL_RETRY_DELAYS_MS;

export function getModelRetryDelaysMs(): readonly number[] {
  return activeModelRetryDelaysMs;
}

/** Test hook to override retry backoff delays without sleeping for seconds. */
export function setModelRetryDelaysForTest(delays?: readonly number[]): void {
  activeModelRetryDelaysMs = delays ? [...delays] : DEFAULT_MODEL_RETRY_DELAYS_MS;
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

function fastTierOf(row: Record<string, unknown>):
  | { options: KernelOption[]; wireTier?: string }
  | undefined {
  const rawServiceTiers = row.serviceTiers ?? row.service_tiers;
  if (Array.isArray(rawServiceTiers)) {
    for (const entry of rawServiceTiers) {
      const tier = record(entry);
      const id = field(entry) ?? field(tier.id ?? tier.tier);
      const name = field(tier.name ?? tier.label);
      const lowerId = id?.toLowerCase();
      const lowerName = name?.toLowerCase();
      if (lowerId === "priority" || lowerId === "fast" || lowerName === "fast") {
        const description = field(tier.description);
        return {
          options: [
            {
              id: "fast",
              label: name ?? "Fast",
              description: description ?? DEFAULT_FAST[0]!.description,
              icon: "fast",
            },
          ],
          wireTier: id ?? "fast",
        };
      }
    }
  }
  const rawSpeedTiers = row.additionalSpeedTiers ?? row.additional_speed_tiers;
  if (Array.isArray(rawSpeedTiers)) {
    for (const entry of rawSpeedTiers) {
      const tier = record(entry);
      const raw = field(entry) ?? field(tier.id ?? tier.tier ?? tier.name);
      const lower = raw?.toLowerCase();
      if (lower === "fast" || lower === "priority") {
        return {
          options: [...DEFAULT_FAST],
          wireTier: lower === "priority" ? "priority" : "fast",
        };
      }
    }
  }
  if (Array.isArray(rawServiceTiers) || Array.isArray(rawSpeedTiers)) {
    return { options: [] };
  }
  return undefined;
}

/** Both a chat session and plugin/models use the same native model/effort catalog. */
export async function listModels(client: CodexClient): Promise<CodexModelList> {
  const models = new Map<string, KernelOption>();
  const effortsByModel: Record<string, KernelOption[]> = Object.create(null);
  const fastByModel: Record<string, KernelOption[]> = Object.create(null);
  const fastWireTierByModel: Record<string, string> = Object.create(null);
  const defaults: Record<string, string> = Object.create(null);
  const cursors = new Set<string>();
  const deadline = Date.now() + CATALOG_TIMEOUT_MS;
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
      }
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
  };
}

const LAST_MODELS_FILE = "last-models.json";

function lastModelsCachePath(
  host: KernelHostContext,
  scope?: LastModelsScope,
): string | undefined {
  if (!host.pluginDataDir) return undefined;
  const explicitHome = scope?.codexHome?.trim();
  const explicitAccount = scope?.accountId?.trim();
  const scopedHome = explicitHome || resolveEffectiveCodexHome(host);
  let scopeKey: string | undefined;
  if (explicitHome) {
    scopeKey = `home:${resolve(explicitHome)}`;
  } else if (explicitAccount) {
    scopeKey = `account:${explicitAccount}`;
  } else if (scopedHome) {
    scopeKey = `home:${resolve(scopedHome)}`;
  }
  if (!scopeKey) return join(host.pluginDataDir, LAST_MODELS_FILE);
  const digest = createHash("sha256").update(scopeKey).digest("hex").slice(0, 12);
  return join(host.pluginDataDir, `last-models-${digest}.json`);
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
  return {
    models,
    effortsByModel: sanitizeCachedOptionMap(obj.effortsByModel, seen),
    fastByModel: sanitizeCachedOptionMap(obj.fastByModel, seen),
    fastWireTierByModel: sanitizeCachedStringMap(obj.fastWireTierByModel, seen),
    defaults: sanitizeCachedStringMap(obj.defaults, seen),
    defaultModel,
  };
}

/**
 * Reads the last full model catalog returned by Codex for this host/account
 * scope, with the server default placed first. Shown until a live `model/list`
 * completes so transient timeouts do not overwrite the UI with placeholders.
 */
export function readLastModels(
  host: KernelHostContext,
  scope?: LastModelsScope,
): CodexModelList | undefined {
  const file = lastModelsCachePath(host, scope);
  if (!file) return undefined;
  try {
    const decoded: unknown = JSON.parse(readFileSync(file, "utf8"));
    return parseCachedModelList(decoded);
  } catch {
    return undefined;
  }
}

/**
 * Atomically persists the full model catalog (models, per-model efforts, fast
 * service-tier metadata, and defaults) scoped to the active account / CODEX_HOME.
 */
export function saveLastModels(
  host: KernelHostContext,
  catalog: CodexModelList,
  scope?: LastModelsScope,
): void {
  if (!catalog.models.length) return;
  const file = lastModelsCachePath(host, scope);
  if (!file) return;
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
  };
  const temp = `${file}.${process.pid}.${Date.now()}.${Math.random().toString(36).slice(2, 8)}.tmp`;
  try {
    mkdirSync(host.pluginDataDir, { recursive: true });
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

/** Read the picker without creating a thread. The host allows five seconds,
 * including up to ~1 second for terminating an unresponsive CLI. */
export async function getModels(ctx: KernelHostContext): Promise<ModelListResult> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3_500);
  let client: CodexClient | undefined;
  try {
    client = await openCodex(ctx, controller.signal);
    const catalog = await listModels(client);
    const models = [...catalog.models];
    // plugin/models has no selected field; put the server default first.
    const index = models.findIndex((option) => option.id === catalog.defaultModel);
    if (index > 0) models.unshift(...models.splice(index, 1));
    if (models.length > 0) {
      saveLastModels(ctx, { ...catalog, models });
    }
    return {
      models,
      effortsByModel: catalog.effortsByModel,
      defaultContexts: [...DEFAULT_CONTEXTS],
      ...(Object.keys(catalog.fastByModel).length > 0
        ? { fastByModel: catalog.fastByModel }
        : {}),
    };
  } catch (error) {
    if (controller.signal.aborted) throw new Error("Codex model discovery timed out");
    if (client && error instanceof CodexRpcError && error.code === -32601) {
      return {
        models: [...DEFAULT_MODELS],
        defaultEfforts: [...DEFAULT_EFFORTS],
        defaultContexts: [...DEFAULT_CONTEXTS],
        defaultFast: [...DEFAULT_FAST],
      };
    }
    ctx.log?.("warn", "Codex model discovery failed", {
      error: redactDiagnostics(error instanceof Error ? error.message : String(error)),
    });
    // Don't send server diagnostics (possibly provider secrets) to the picker.
    throw new Error("Could not load Codex models. Check the Codex CLI and sign-in status.");
  } finally {
    clearTimeout(timer);
    await client?.close();
  }
}
