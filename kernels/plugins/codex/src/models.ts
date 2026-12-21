import type { KernelHostContext, KernelOption, ModelListResult } from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "./client.ts";
import { CATALOG_TIMEOUT_MS, openCodex, redactDiagnostics } from "./connection.ts";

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

interface CodexModelList {
  models: KernelOption[];
  effortsByModel: Record<string, KernelOption[]>;
  fastByModel: Record<string, KernelOption[]>;
  fastWireTierByModel: Record<string, string>;
  defaults: Record<string, string>;
  defaultModel?: string;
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

/** Read the picker without creating a thread. The host allows five seconds,
 * including up to ~1 second for terminating an unresponsive CLI. */
export async function getModels(ctx: KernelHostContext): Promise<ModelListResult> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3_500);
  let client: CodexClient | undefined;
  try {
    client = await openCodex(ctx, controller.signal);
    const { models, effortsByModel, fastByModel, defaultModel } = await listModels(client);
    // plugin/models has no selected field; put the server default first.
    const index = models.findIndex((option) => option.id === defaultModel);
    if (index > 0) models.unshift(...models.splice(index, 1));
    return {
      models,
      effortsByModel,
      defaultContexts: [...DEFAULT_CONTEXTS],
      ...(Object.keys(fastByModel).length > 0 ? { fastByModel } : {}),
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
