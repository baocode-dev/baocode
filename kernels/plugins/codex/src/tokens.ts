import { isAbsolute } from "node:path";
import type { ImageAttachment, KernelHostContext } from "@baocode/kernel-sdk";
import { CodexRpcError } from "./client.ts";
import { collectHostSecrets, redactDiagnostics } from "./connection.ts";
import { DEFAULT_CONTEXTS } from "./models.ts";

export const DEFAULT_CONTEXT_WINDOW = 272_000;
export const SLASH_COMMAND_PATTERN = /^\/[^\s/]+(?:\s|$)/;

export const UNSUPPORTED_INSTRUCTIONS_PATTERN =
  /unknown field|unrecognized field|invalid param|baseInstructions|developerInstructions/i;
export const UNSUPPORTED_CONFIG_PATTERN =
  /unknown field|unrecognized field|invalid param|\bconfig\b|model_context_window|default_mode_request_user_input/i;
export const MODEL_CONTEXT_WINDOW_FIELD_PATTERN = /model_context_window/i;
export const DEFAULT_MODE_FEATURE_FIELD_PATTERN = /default_mode_request_user_input/i;
export const SERVICE_TIER_FIELD_PATTERN = /serviceTier|service_tier/i;
export const UNSUPPORTED_SERVICE_TIER_PATTERN =
  /unknown field|unrecognized field|invalid param|serviceTier|service_tier/i;
export const APPROVALS_REVIEWER_FIELD_PATTERN = /approvalsReviewer|approvals_reviewer/i;
export const RUNTIME_WORKSPACE_ROOTS_FIELD_PATTERN = /runtimeWorkspaceRoots|runtime_workspace_roots/i;
export const MODEL_PROVIDER_FIELD_PATTERN = /modelProvider|model_provider/i;
export const UNSUPPORTED_SKILL_INPUT_PATTERN =
  /unknown variant|unknown field|invalid.*skill|unsupported.*skill|UserInput/i;
export const UNSUPPORTED_ISOLATION_PATTERN =
  /unknown field|unrecognized field|invalid param|isolatedDynamicTools|dynamicTools|environments/i;
export const APPROVAL_POLICY_FIELD_PATTERN =
  /approvalPolicy|approval_policy|granular|sandbox_approval|skill_approval|request_permissions|mcp_elicitations|AskForApproval/i;
export const UNSUPPORTED_APPROVAL_POLICY_PATTERN =
  /unknown variant|unknown field|unrecognized field|invalid type|expected a string|invalid param|approvalPolicy|approval_policy|granular|AskForApproval/i;
export const UNSUPPORTED_REMOTE_APPROVAL_MODE_PATTERN =
  /default_tools_approval_mode|unknown configuration field[^\n]*mcp_servers|unknown field[^\n]*mcp_servers/i;
const UNSUPPORTED_METHOD_MESSAGE_PATTERN =
  /unknown variant|unknown method|method not found|unimplemented|not supported/i;

export function isUnsupportedRpcMethodError(err: unknown): boolean {
  if (!(err instanceof CodexRpcError)) return false;
  if (err.code === -32601) return true;
  if (
    (err.code === -32600 || err.code === -32602) &&
    UNSUPPORTED_METHOD_MESSAGE_PATTERN.test(err.message)
  ) {
    return true;
  }
  return false;
}

export function normalizeFastSelection(value: string | undefined): "fast" | "ultrafast" | "standard" {
  const lower = value?.trim().toLowerCase();
  if (lower === "ultrafast" || lower === "ultra_fast" || lower === "ultra-fast") {
    return "ultrafast";
  }
  return lower === "fast" || lower === "priority" ? "fast" : "standard";
}

export function isFastServiceTier(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const lower = value.trim().toLowerCase();
  return (
    lower === "fast" ||
    lower === "priority" ||
    lower === "ultrafast" ||
    lower === "ultra_fast" ||
    lower === "ultra-fast"
  );
}

export function isValidAbsoluteRootPath(raw: string): boolean {
  const trimmed = raw.trim();
  if (!trimmed) return false;
  return isAbsolute(trimmed) || /^[A-Za-z]:[\\/]/.test(trimmed) || trimmed.startsWith("/");
}

export function parseContextTokens(value: unknown): number | undefined {
  if (typeof value === "number") {
    return Number.isFinite(value) && value > 0 ? Math.trunc(value) : undefined;
  }
  if (typeof value !== "string") return undefined;
  const normalized = value.trim().toLowerCase().replaceAll("_", "").replaceAll(",", "");
  if (!normalized || normalized === "default") return undefined;
  const match = /^(\d+(?:\.\d+)?)\s*([km])?$/.exec(normalized);
  if (!match) return undefined;
  const num = Number(match[1]);
  if (!Number.isFinite(num) || num <= 0) return undefined;
  const unit = match[2];
  const mult = unit === "m" ? 1_000_000 : unit === "k" ? 1_000 : 1;
  const tokens = Math.round(num * mult);
  return tokens > 0 ? tokens : undefined;
}

export function normalizeContextSelection(value: string | undefined): string {
  if (!value) return "default";
  const trimmed = value.trim();
  if (!trimmed || trimmed.toLowerCase() === "default") return "default";
  if (DEFAULT_CONTEXTS.some((o) => o.id === trimmed)) return trimmed;
  const tokens = parseContextTokens(trimmed);
  return tokens !== undefined ? String(tokens) : "default";
}

export type SandboxMode = "read-only" | "workspace-write" | "danger-full-access";
export type ApprovalPolicy = "untrusted" | "on-request" | "never";
export interface GranularApprovalPolicy {
  granular: {
    sandbox_approval: boolean;
    rules: boolean;
    skill_approval: boolean;
    request_permissions: boolean;
    mcp_elicitations: boolean;
  };
}
export type CodexApprovalPolicy = ApprovalPolicy | GranularApprovalPolicy;

export const GRANULAR_MCP_ONLY_APPROVAL: GranularApprovalPolicy = {
  granular: {
    sandbox_approval: false,
    rules: false,
    skill_approval: false,
    request_permissions: false,
    mcp_elicitations: true,
  },
};

export function isGranularApprovalPolicy(value: unknown): value is GranularApprovalPolicy {
  return typeof value === "object" && value !== null && "granular" in value;
}

export function toSandboxPolicy(
  mode: SandboxMode,
  writableRoots: readonly string[] = [],
): Record<string, unknown> {
  if (mode === "read-only") {
    return { type: "readOnly", networkAccess: false };
  }
  if (mode === "danger-full-access") {
    return { type: "dangerFullAccess" };
  }
  return {
    type: "workspaceWrite",
    writableRoots: [...writableRoots],
    networkAccess: false,
    excludeTmpdirEnvVar: false,
    excludeSlashTmp: false,
  };
}

export function asCodexRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

export function nonEmptyCodexString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

export function extractCodexImages(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) extractCodexImages(entry, out);
    return;
  }
  const rec = asCodexRecord(value);
  if (!rec || rec.type !== "image") return;
  const name = nonEmptyCodexString(rec.name);
  const flatData = nonEmptyCodexString(rec.data);
  if (flatData) {
    const mediaType =
      nonEmptyCodexString(rec.mediaType ?? rec.mimeType ?? rec.media_type) ?? "image/png";
    out.push({ data: flatData, mediaType, ...(name ? { name } : {}) });
    return;
  }
  const src = asCodexRecord(rec.source);
  if (!src) return;
  const srcType = nonEmptyCodexString(src.type);
  if (srcType && srcType !== "base64") return;
  const srcData = nonEmptyCodexString(src.data);
  if (!srcData) return;
  const mediaType =
    nonEmptyCodexString(
      src.media_type ?? src.mediaType ?? src.mimeType ?? rec.mediaType ?? rec.mimeType,
    ) ?? "image/png";
  out.push({ data: srcData, mediaType, ...(name ? { name } : {}) });
}

export function extractCodexMcpContent(result: unknown): {
  output?: string;
  images: ImageAttachment[];
  isError: boolean;
} {
  const images: ImageAttachment[] = [];
  if (typeof result === "string") {
    return { output: result, images, isError: false };
  }
  const rec = asCodexRecord(result);
  if (!rec) {
    if (Array.isArray(result)) {
      extractCodexImages(result, images);
      const parts: string[] = [];
      for (const block of result) {
        if (typeof block === "string") parts.push(block);
        else {
          const b = asCodexRecord(block);
          if (b && typeof b.text === "string") parts.push(b.text);
        }
      }
      return {
        output: parts.length > 0 ? parts.join("\n") : undefined,
        images,
        isError: false,
      };
    }
    return { images, isError: false };
  }

  const isError = rec.isError === true;
  const parts: string[] = [];
  if (Array.isArray(rec.content)) {
    extractCodexImages(rec.content, images);
    for (const block of rec.content) {
      if (typeof block === "string") {
        parts.push(block);
        continue;
      }
      const b = asCodexRecord(block);
      if (!b) continue;
      if (typeof b.text === "string") {
        parts.push(b.text);
      } else if (b.type === "resource") {
        const resource = asCodexRecord(b.resource);
        if (resource && typeof resource.text === "string") {
          parts.push(resource.text);
        } else if (resource) {
          parts.push(JSON.stringify(resource));
        }
      }
    }
  }
  if (parts.length > 0) {
    return { output: parts.join("\n"), images, isError };
  }
  if (
    images.length === 0 &&
    rec.structuredContent !== undefined &&
    rec.structuredContent !== null
  ) {
    return {
      output:
        typeof rec.structuredContent === "string"
          ? rec.structuredContent
          : JSON.stringify(rec.structuredContent, null, 2),
      images,
      isError,
    };
  }
  return { images, isError };
}

export interface CodexFileUpdateChange {
  path?: string;
  diff?: string;
  kind?: { type?: string };
}

export interface CodexTokenCounts {
  inputTokens?: number;
  cachedInputTokens?: number;
  cacheWriteInputTokens?: number;
  outputTokens?: number;
  reasoningOutputTokens?: number;
  totalTokens?: number;
}

export interface CodexTokenBreakdown {
  input: number;
  cachedInput: number;
  cacheWriteInput: number;
  output: number;
  reasoningOutput: number;
  hasCached: boolean;
  hasCacheWrite: boolean;
  hasReasoning: boolean;
}

function asFiniteNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

export function parseCodexBreakdown(
  counts: CodexTokenCounts | undefined,
): CodexTokenBreakdown | null {
  if (!counts || typeof counts !== "object") return null;
  const input = asFiniteNumber(counts.inputTokens);
  const cachedInput = asFiniteNumber(counts.cachedInputTokens);
  const cacheWriteInput = asFiniteNumber(counts.cacheWriteInputTokens);
  const output = asFiniteNumber(counts.outputTokens);
  const reasoningOutput = asFiniteNumber(counts.reasoningOutputTokens);
  if (
    input === undefined &&
    cachedInput === undefined &&
    cacheWriteInput === undefined &&
    output === undefined &&
    reasoningOutput === undefined
  ) {
    return null;
  }
  return {
    input: input ?? 0,
    cachedInput: cachedInput ?? 0,
    cacheWriteInput: cacheWriteInput ?? 0,
    output: output ?? 0,
    reasoningOutput: reasoningOutput ?? 0,
    hasCached: cachedInput !== undefined,
    hasCacheWrite: cacheWriteInput !== undefined,
    hasReasoning: reasoningOutput !== undefined,
  };
}

export function zeroCodexBreakdown(): CodexTokenBreakdown {
  return {
    input: 0,
    cachedInput: 0,
    cacheWriteInput: 0,
    output: 0,
    reasoningOutput: 0,
    hasCached: false,
    hasCacheWrite: false,
    hasReasoning: false,
  };
}

export function diffCodexBreakdown(
  current: CodexTokenBreakdown,
  baseline: CodexTokenBreakdown,
): CodexTokenBreakdown | null {
  if (
    current.input < baseline.input ||
    current.cachedInput < baseline.cachedInput ||
    current.cacheWriteInput < baseline.cacheWriteInput ||
    current.output < baseline.output ||
    current.reasoningOutput < baseline.reasoningOutput
  ) {
    return null;
  }
  return {
    input: current.input - baseline.input,
    cachedInput: current.cachedInput - baseline.cachedInput,
    cacheWriteInput: current.cacheWriteInput - baseline.cacheWriteInput,
    output: current.output - baseline.output,
    reasoningOutput: current.reasoningOutput - baseline.reasoningOutput,
    hasCached: current.hasCached || baseline.hasCached,
    hasCacheWrite: current.hasCacheWrite || baseline.hasCacheWrite,
    hasReasoning: current.hasReasoning || baseline.hasReasoning,
  };
}

export function addCodexBreakdown(
  base: CodexTokenBreakdown | null,
  step: CodexTokenBreakdown,
): CodexTokenBreakdown {
  if (!base) return { ...step };
  return {
    input: base.input + step.input,
    cachedInput: base.cachedInput + step.cachedInput,
    cacheWriteInput: base.cacheWriteInput + step.cacheWriteInput,
    output: base.output + step.output,
    reasoningOutput: base.reasoningOutput + step.reasoningOutput,
    hasCached: base.hasCached || step.hasCached,
    hasCacheWrite: base.hasCacheWrite || step.hasCacheWrite,
    hasReasoning: base.hasReasoning || step.hasReasoning,
  };
}

export function codexBreakdownKey(b: CodexTokenBreakdown, totalTokens?: number): string {
  return `${b.input}:${b.cachedInput}:${b.cacheWriteInput}:${b.output}:${b.reasoningOutput}:${totalTokens ?? ""}`;
}

export interface ReasoningBuffer {
  startedAt: number;
  summaryParts: Map<number, string>;
  contentParts: Map<number, string>;
  emittedText: string;
}

export function renderReasoningBuffer(buf: ReasoningBuffer): string {
  const orderedParts = (map: Map<number, string>): string[] =>
    [...map.entries()]
      .sort(([a], [b]) => a - b)
      .map(([, text]) => text)
      .filter((text) => text.length > 0);
  const summaryText = orderedParts(buf.summaryParts).join("\n\n");
  const contentText = orderedParts(buf.contentParts).join("\n\n");
  if (summaryText && contentText) return `${summaryText}\n\n${contentText}`;
  return summaryText || contentText;
}

export function formatWarningNotice(
  host: KernelHostContext,
  params: Record<string, unknown>,
  fallback: string,
): string {
  const parts: string[] = [];
  const summary = nonEmptyCodexString(params.summary);
  const message =
    nonEmptyCodexString(params.message) ??
    nonEmptyCodexString(params.detail) ??
    nonEmptyCodexString(params.details) ??
    nonEmptyCodexString(params.warning);
  if (summary) parts.push(summary);
  if (message && message !== summary) parts.push(message);
  if (Array.isArray(params.paths) && params.paths.length > 0) {
    const sample = params.paths
      .filter((p): p is string => typeof p === "string" && p.length > 0)
      .slice(0, 3);
    if (sample.length > 0) parts.push(`Paths: ${sample.join(", ")}`);
  }
  const raw = parts.join(" — ") || fallback;
  return redactDiagnostics(raw, collectHostSecrets(host));
}
