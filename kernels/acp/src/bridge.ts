import {
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  writeFileSync,
} from "node:fs";
import {
  basename,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve,
  sep,
} from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

import {
  findExecutable,
  formatForeignBriefReminder,
  parseCliArgs,
  parseUnifiedDiff,
  resolveSessionMcpServers,
  resolveSpawnCommand,
  splitPath,
} from "@baocode/kernel-sdk";
import type {
  ApprovalPreview,
  CommandStatus,
  DiffLine,
  ForeignBrief,
  HealthCheckResult,
  ImageAttachment,
  InteractionAnswer,
  KernelCatalog,
  KernelCommand,
  KernelDefinition,
  KernelHostContext,
  KernelOption,
  KernelSession,
  KernelSessionContext,
  KernelStatePatch,
  KernelTurn,
  McpActionParams,
  McpHttpServerConfig,
  McpServer,
  ProjectRecord,
  ResolvedMcpEndpoints,
  SessionRecord,
  ToolKind,
  ToolStatus,
  TurnUsage,
} from "@baocode/kernel-sdk";

import {
  ACP_INTERNAL_ERROR,
  ACP_INVALID_PARAMS,
  ACP_METHOD_NOT_FOUND,
  ACP_TIMEOUT_CODE,
  AcpClient,
  AcpError,
} from "./client.ts";
import type {
  AcpKernelOptions,
  AcpLaunchPurpose,
  AcpLaunchSpec,
  AcpPermissionOption,
} from "./types.ts";

const DEFAULT_VERSION_TIMEOUT_MS = 3_000;
const DEFAULT_INIT_TIMEOUT_MS = 60_000;
const DEFAULT_TERMINAL_OUTPUT_LIMIT = 256 * 1024;
const DEFAULT_STALL_AFTER_MS = 5 * 60_000;
const DEFAULT_TOOL_STALL_AFTER_MS = 12 * 60_000;
const DEFAULT_STALL_CHECK_EVERY_MS = 15_000;
const DEFAULT_SLEEP_TOLERANCE_MS = 10_000;
const DEFAULT_CANCEL_GRACE_MS = 10_000;
const MAX_LCS_CELLS = 250_000;
const MAX_SYMLINK_DEPTH = 40;
const ACP_PATH_FORBIDDEN = -32001;
const DISABLED_LOCAL_TOOL_MESSAGE =
  "Local filesystem/terminal tools are disabled for this remote session; use the remote MCP server tools (Read, Edit, Write, Bash, TaskStop) instead.";
const SLASH_COMMAND_PATTERN = /^\/[A-Za-z0-9][A-Za-z0-9:_-]*(?:\s|$)/;

/**
 * Converts Wire Protocol v2 HTTP MCP server configs into ACP `McpServerHttp`
 * entries (`headers` encoded as `{ name, value }[]`).
 */
export function formatAcpMcpServers(
  servers: McpHttpServerConfig[],
): Record<string, unknown>[] {
  if (!Array.isArray(servers) || servers.length === 0) return [];
  const out: Record<string, unknown>[] = [];
  for (const server of servers) {
    if (!server || typeof server !== "object") continue;
    if (
      typeof server.name !== "string" ||
      server.name.length === 0 ||
      typeof server.url !== "string" ||
      server.url.length === 0
    ) {
      continue;
    }
    const headers =
      server.headers && typeof server.headers === "object"
        ? Object.entries(server.headers)
            .filter(
              ([k, v]) => typeof k === "string" && typeof v === "string",
            )
            .map(([name, value]) => ({ name, value }))
        : [];
    out.push({
      type: server.type ?? "http",
      name: server.name,
      url: server.url,
      headers,
    });
  }
  return out;
}

function isMcpUnsupportedError(err: unknown): boolean {
  if (!(err instanceof AcpError)) return false;
  if (err.closed || err.code === -32000 || err.code === ACP_TIMEOUT_CODE) {
    return false;
  }
  if (err.code === ACP_INVALID_PARAMS) return true;
  const msg = `${err.message} ${typeof err.data === "string" ? err.data : ""}`.toLowerCase();
  if (!msg.includes("mcp")) return false;
  return (
    msg.includes("unsupported") ||
    msg.includes("not supported") ||
    msg.includes("invalid") ||
    msg.includes("unknown") ||
    msg.includes("http") ||
    msg.includes("transport") ||
    msg.includes("not allowed") ||
    msg.includes("disabled")
  );
}

// --- Helpers -----------------------------------------------------------------

function asRecord(value: unknown): Record<string, unknown> {
  if (value && typeof value === "object" && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

function asString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function asNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value)
    ? value
    : undefined;
}

function errnoCode(err: unknown): string | undefined {
  return err && typeof err === "object" && "code" in err
    ? String((err as { code?: unknown }).code)
    : undefined;
}

function normalizeAcpPath(raw: string): string {
  if (raw.startsWith("file://")) {
    try {
      return fileURLToPath(raw);
    } catch {
      return raw;
    }
  }
  return raw;
}

/**
 * Resolves `target` canonically even when trailing path components do not
 * exist yet, including dangling symlinks (following symlink targets via
 * `lstatSync` + `readlinkSync` up to `MAX_SYMLINK_DEPTH`). Fails closed with
 * `AcpError(ACP_PATH_FORBIDDEN, ...)` on symlink loops, permission errors, or
 * unexpected filesystem failures.
 */
function realpathWithMissingTail(target: string, depth = 0): string {
  if (depth > MAX_SYMLINK_DEPTH) {
    throw new AcpError(
      ACP_PATH_FORBIDDEN,
      `Too many symbolic links while resolving "${target}"`,
    );
  }
  const abs = resolve(target);
  const missing: string[] = [];
  let cursor = abs;

  while (true) {
    let stats: ReturnType<typeof lstatSync>;
    try {
      stats = lstatSync(cursor);
    } catch (err) {
      const code = errnoCode(err);
      if (code === "ENOENT" || code === "ENOTDIR") {
        const parent = dirname(cursor);
        if (parent === cursor) break;
        const segment = basename(cursor);
        if (segment) missing.unshift(segment);
        cursor = parent;
        continue;
      }
      throw new AcpError(
        ACP_PATH_FORBIDDEN,
        `Cannot inspect path "${cursor}": ${String(err)}`,
      );
    }

    if (stats.isSymbolicLink()) {
      let linkTarget: string;
      try {
        linkTarget = readlinkSync(cursor);
      } catch (err) {
        throw new AcpError(
          ACP_PATH_FORBIDDEN,
          `Cannot read symbolic link "${cursor}": ${String(err)}`,
        );
      }
      const nextTarget = isAbsolute(linkTarget)
        ? linkTarget
        : resolve(dirname(cursor), linkTarget);
      const resolvedLink = realpathWithMissingTail(nextTarget, depth + 1);
      return missing.length > 0 ? join(resolvedLink, ...missing) : resolvedLink;
    }

    try {
      const base = realpathSync(cursor);
      return missing.length > 0 ? join(base, ...missing) : base;
    } catch (err) {
      throw new AcpError(
        ACP_PATH_FORBIDDEN,
        `Cannot resolve canonical path "${cursor}": ${String(err)}`,
      );
    }
  }

  return missing.length > 0 ? join(cursor, ...missing) : cursor;
}

function parseAcpFilePath(rawPath: string): string {
  if (rawPath.startsWith("file://")) {
    try {
      return fileURLToPath(rawPath);
    } catch {
      throw new AcpError(ACP_PATH_FORBIDDEN, `Invalid file URL: "${rawPath}"`);
    }
  }
  return rawPath;
}

function isFilesystemRoot(filePath: string): boolean {
  return dirname(filePath) === filePath;
}

function isWithinCanonicalDir(rootReal: string, candidateReal: string): boolean {
  const rel = relative(rootReal, candidateReal);
  return (
    rel === "" ||
    (!rel.startsWith(`..${sep}`) && rel !== ".." && !isAbsolute(rel))
  );
}

function resolveWorkspacePath(workspaceRoot: string, rawPath: string): string {
  const normalized = parseAcpFilePath(rawPath);
  const rootReal = realpathWithMissingTail(workspaceRoot);
  const candidate = isAbsolute(normalized)
    ? normalized
    : resolve(workspaceRoot, normalized);
  const candidateReal = realpathWithMissingTail(candidate);
  if (!isWithinCanonicalDir(rootReal, candidateReal)) {
    throw new AcpError(
      ACP_PATH_FORBIDDEN,
      `Path "${rawPath}" escapes workspace "${workspaceRoot}"`,
    );
  }
  return candidateReal;
}

/**
 * Resolves `rawPath` for read-only access (`fs/read_text_file`): allows the
 * workspace root plus canonicalized read-only files/directories declared in
 * `brief` (individual instruction files, skill files and their parent folders,
 * `skillsDirectory`, `readable`, `directories`, `autoMemoryDir`) and
 * `handoffDir`. Always fails closed on symlink escapes outside allowed roots.
 */
function resolveReadablePath(
  workspaceRoot: string,
  rawPath: string,
  brief?: ForeignBrief,
  handoffDir?: string,
): string {
  const normalized = parseAcpFilePath(rawPath);
  const candidate = isAbsolute(normalized)
    ? normalized
    : resolve(workspaceRoot, normalized);
  const candidateReal = realpathWithMissingTail(candidate);

  const rootReal = realpathWithMissingTail(workspaceRoot);
  if (isWithinCanonicalDir(rootReal, candidateReal)) {
    return candidateReal;
  }

  const allowedDirs: string[] = [];
  const allowedFiles = new Set<string>();
  const tryCanonical = (value: unknown): string | null => {
    if (typeof value !== "string") return null;
    const trimmed = value.trim();
    if (!trimmed) return null;
    try {
      const parsed = parseAcpFilePath(trimmed);
      const abs = isAbsolute(parsed) ? parsed : resolve(workspaceRoot, parsed);
      return realpathWithMissingTail(abs);
    } catch {
      return null;
    }
  };
  const addDir = (value: unknown): void => {
    const canonical = tryCanonical(value);
    if (canonical && !isFilesystemRoot(canonical)) {
      allowedDirs.push(canonical);
    }
  };
  const addFile = (value: unknown): void => {
    const canonical = tryCanonical(value);
    if (canonical) allowedFiles.add(canonical);
  };

  if (brief && typeof brief === "object") {
    if (brief.ownPrompt !== true) {
      if (Array.isArray(brief.files)) {
        for (const file of brief.files) {
          if (file && typeof file === "object") addFile(file.path);
        }
      }
      if (Array.isArray(brief.skills)) {
        for (const skill of brief.skills) {
          if (!skill || typeof skill !== "object") continue;
          if (typeof skill.path !== "string" || !skill.path.trim()) continue;
          const canonicalSkill = tryCanonical(skill.path);
          if (canonicalSkill) {
            allowedFiles.add(canonicalSkill);
            const canonicalParent = dirname(canonicalSkill);
            if (!isFilesystemRoot(canonicalParent)) {
              allowedDirs.push(canonicalParent);
            }
          }
          try {
            const parsed = parseAcpFilePath(skill.path.trim());
            const abs = isAbsolute(parsed)
              ? parsed
              : resolve(workspaceRoot, parsed);
            const rawParent = dirname(abs);
            if (!isFilesystemRoot(rawParent)) {
              const parentReal = realpathWithMissingTail(rawParent);
              if (!isFilesystemRoot(parentReal)) {
                allowedDirs.push(parentReal);
              }
            }
          } catch {
            // Fail closed on unresolvable parent directory.
          }
        }
      }
      if (Array.isArray(brief.commands)) {
        for (const cmd of brief.commands) {
          if (!cmd || typeof cmd !== "object") continue;
          if (typeof cmd.path !== "string" || !cmd.path.trim()) continue;
          const canonicalCmd = tryCanonical(cmd.path);
          if (canonicalCmd) {
            allowedFiles.add(canonicalCmd);
            if (cmd.isSkill !== false) {
              const canonicalParent = dirname(canonicalCmd);
              if (!isFilesystemRoot(canonicalParent)) {
                allowedDirs.push(canonicalParent);
              }
            }
          }
          if (cmd.isSkill !== false) {
            try {
              const parsed = parseAcpFilePath(cmd.path.trim());
              const abs = isAbsolute(parsed)
                ? parsed
                : resolve(workspaceRoot, parsed);
              const rawParent = dirname(abs);
              if (!isFilesystemRoot(rawParent)) {
                const parentReal = realpathWithMissingTail(rawParent);
                if (!isFilesystemRoot(parentReal)) {
                  allowedDirs.push(parentReal);
                }
              }
            } catch {
              // Fail closed on unresolvable parent directory.
            }
          }
        }
      }
      addDir(brief.skillsDirectory);
      addDir(brief.autoMemoryDir);
    }
    if (Array.isArray(brief.readable)) {
      for (const entry of brief.readable) addDir(entry);
    }
    if (Array.isArray(brief.directories)) {
      for (const entry of brief.directories) addDir(entry);
    }
  }
  addDir(handoffDir);

  if (allowedFiles.has(candidateReal)) {
    return candidateReal;
  }
  for (const dirReal of allowedDirs) {
    if (isWithinCanonicalDir(dirReal, candidateReal)) {
      return candidateReal;
    }
  }

  throw new AcpError(
    ACP_PATH_FORBIDDEN,
    `Path "${rawPath}" escapes workspace "${workspaceRoot}"`,
  );
}

function extractContentText(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((item) => extractContentText(item))
      .filter((s) => s.length > 0)
      .join("");
  }
  if (content && typeof content === "object") {
    const rec = content as Record<string, unknown>;
    if (typeof rec.text === "string") return rec.text;
    if (rec.content !== undefined) return extractContentText(rec.content);
  }
  return "";
}

function computeLineDiff(
  oldText: string | null | undefined,
  newText: string,
): { lines: DiffLine[]; added: number; removed: number } {
  const oldLines =
    oldText == null || oldText.length === 0 ? [] : oldText.split("\n");
  const newLines = newText.length === 0 ? [] : newText.split("\n");

  if (oldLines.length === 0) {
    const lines: DiffLine[] = newLines.map((text, idx) => ({
      type: "added",
      lineNumber: idx + 1,
      text,
    }));
    return { lines, added: lines.length, removed: 0 };
  }
  if (newLines.length === 0) {
    const lines: DiffLine[] = oldLines.map((text, idx) => ({
      type: "removed",
      lineNumber: idx + 1,
      text,
    }));
    return { lines, added: 0, removed: lines.length };
  }

  // Trim shared prefix & suffix first to keep LCS tiny for typical edits.
  let prefix = 0;
  while (
    prefix < oldLines.length &&
    prefix < newLines.length &&
    oldLines[prefix] === newLines[prefix]
  ) {
    prefix++;
  }
  let suffix = 0;
  while (
    suffix < oldLines.length - prefix &&
    suffix < newLines.length - prefix &&
    oldLines[oldLines.length - 1 - suffix] ===
      newLines[newLines.length - 1 - suffix]
  ) {
    suffix++;
  }

  const lines: DiffLine[] = [];
  let added = 0;
  let removed = 0;

  const contextStart = Math.max(0, prefix - 3);
  for (let i = contextStart; i < prefix; i++) {
    lines.push({ type: "context", lineNumber: i + 1, text: newLines[i] });
  }

  const oldMid = oldLines.slice(prefix, oldLines.length - suffix);
  const newMid = newLines.slice(prefix, newLines.length - suffix);
  const n = oldMid.length;
  const m = newMid.length;

  if (n * m > MAX_LCS_CELLS) {
    for (let i = 0; i < n; i++) {
      lines.push({
        type: "removed",
        lineNumber: prefix + i + 1,
        text: oldMid[i],
      });
      removed++;
    }
    for (let j = 0; j < m; j++) {
      lines.push({
        type: "added",
        lineNumber: prefix + j + 1,
        text: newMid[j],
      });
      added++;
    }
  } else {
    const dp = new Uint32Array((n + 1) * (m + 1));
    const width = m + 1;
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) {
        if (oldMid[i] === newMid[j]) {
          dp[i * width + j] = dp[(i + 1) * width + (j + 1)] + 1;
        } else {
          const down = dp[(i + 1) * width + j];
          const right = dp[i * width + (j + 1)];
          dp[i * width + j] = down >= right ? down : right;
        }
      }
    }
    let i = 0;
    let j = 0;
    while (i < n || j < m) {
      if (i < n && j < m && oldMid[i] === newMid[j]) {
        lines.push({
          type: "context",
          lineNumber: prefix + j + 1,
          text: newMid[j],
        });
        i++;
        j++;
      } else if (
        j < m &&
        (i === n || dp[i * width + (j + 1)] >= dp[(i + 1) * width + j])
      ) {
        lines.push({
          type: "added",
          lineNumber: prefix + j + 1,
          text: newMid[j],
        });
        added++;
        j++;
      } else {
        lines.push({
          type: "removed",
          lineNumber: prefix + i + 1,
          text: oldMid[i],
        });
        removed++;
        i++;
      }
    }
  }

  const suffixCount = Math.min(3, suffix);
  for (let k = 0; k < suffixCount; k++) {
    const newIdx = newLines.length - suffix + k;
    lines.push({
      type: "context",
      lineNumber: newIdx + 1,
      text: newLines[newIdx],
    });
  }

  return { lines, added, removed };
}

function mapToolKind(kind: string | undefined): ToolKind {
  switch (kind) {
    case "read":
      return "read";
    case "edit":
    case "delete":
    case "move":
      return "edit";
    case "search":
      return "search";
    case "execute":
      return "command";
    case "fetch":
      return "web";
    case "think":
    case "other":
    default:
      return "other";
  }
}

function mapToolStatus(status: string | undefined): ToolStatus {
  switch (status) {
    case "completed":
      return "succeeded";
    case "failed":
      return "failed";
    case "cancelled":
    case "canceled":
    case "denied":
      return "denied";
    case "pending":
    case "in_progress":
    default:
      return "running";
  }
}

function mapCommandStatus(status: string | undefined): CommandStatus {
  switch (status) {
    case "completed":
      return "succeeded";
    case "failed":
    case "cancelled":
    case "canceled":
    case "denied":
      return "failed";
    case "pending":
    case "in_progress":
    default:
      return "running";
  }
}

function parseTimestampMs(raw: unknown): number {
  if (typeof raw === "number" && Number.isFinite(raw)) {
    return raw < 1e12 ? Math.round(raw * 1000) : Math.round(raw);
  }
  if (typeof raw === "string") {
    const parsed = Date.parse(raw);
    if (!Number.isNaN(parsed)) return parsed;
  }
  return Date.now();
}

function parseUsdCost(raw: unknown): number | undefined {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return undefined;
  const rec = raw as Record<string, unknown>;
  const amount = asNumber(rec.amount);
  if (amount === undefined) return undefined;
  const currency = asString(rec.currency)?.trim();
  if (currency && currency.toUpperCase() !== "USD") return undefined;
  return amount;
}

function normalizeUsageModel(raw: unknown): string | undefined {
  const model = asString(raw)?.trim();
  if (!model || model === "<synthetic>" || model === "default") {
    return undefined;
  }
  return model;
}

function hasTokenFields(usage: TurnUsage | undefined): boolean {
  if (!usage) return false;
  return (
    usage.inputTokens !== undefined ||
    usage.outputTokens !== undefined ||
    usage.cacheReadTokens !== undefined ||
    usage.cacheCreationTokens !== undefined ||
    usage.reasoningTokens !== undefined ||
    usage.totalTokens !== undefined
  );
}

function accumulateUsage(acc: TurnUsage | null, next: TurnUsage): TurnUsage {
  const out: TurnUsage = acc ? { ...acc } : {};
  const keys = [
    "inputTokens",
    "outputTokens",
    "cacheReadTokens",
    "cacheCreationTokens",
    "reasoningTokens",
    "totalTokens",
  ] as const;
  for (const key of keys) {
    const val = next[key];
    if (val !== undefined) out[key] = (out[key] ?? 0) + val;
  }
  if (next.tokensPerSecond !== undefined) {
    out.tokensPerSecond = next.tokensPerSecond;
  }
  if (next.model !== undefined) {
    out.model = next.model;
  }
  return out;
}

function parseUsage(raw: unknown): TurnUsage | undefined {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return undefined;
  const u = raw as Record<string, unknown>;
  const inputTokens = asNumber(u.inputTokens ?? u.input_tokens);
  const outputTokens = asNumber(u.outputTokens ?? u.output_tokens);
  const cacheReadTokens = asNumber(
    u.cachedReadTokens ??
      u.cacheReadTokens ??
      u.cache_read_tokens ??
      u.cache_read_input_tokens,
  );
  const cacheCreationTokens = asNumber(
    u.cachedWriteTokens ??
      u.cacheCreationTokens ??
      u.cacheWriteTokens ??
      u.cache_creation_tokens ??
      u.cache_creation_input_tokens,
  );
  const reasoningTokens = asNumber(
    u.thoughtTokens ??
      u.reasoningTokens ??
      u.thought_tokens ??
      u.reasoning_tokens,
  );
  const totalTokens = asNumber(u.totalTokens ?? u.total_tokens);
  const tokensPerSecond = asNumber(u.tokensPerSecond ?? u.tokens_per_second);
  const costUsd =
    asNumber(u.costUsd ?? u.cost_usd ?? u.totalCostUsd) ??
    parseUsdCost(u.cost);
  const model = normalizeUsageModel(u.model);
  if (
    inputTokens === undefined &&
    outputTokens === undefined &&
    cacheReadTokens === undefined &&
    cacheCreationTokens === undefined &&
    reasoningTokens === undefined &&
    totalTokens === undefined &&
    tokensPerSecond === undefined &&
    costUsd === undefined &&
    model === undefined
  ) {
    return undefined;
  }
  return {
    ...(inputTokens !== undefined ? { inputTokens } : {}),
    ...(outputTokens !== undefined ? { outputTokens } : {}),
    ...(cacheReadTokens !== undefined ? { cacheReadTokens } : {}),
    ...(cacheCreationTokens !== undefined ? { cacheCreationTokens } : {}),
    ...(reasoningTokens !== undefined ? { reasoningTokens } : {}),
    ...(totalTokens !== undefined ? { totalTokens } : {}),
    ...(tokensPerSecond !== undefined ? { tokensPerSecond } : {}),
    ...(costUsd !== undefined ? { costUsd } : {}),
    ...(model !== undefined ? { model } : {}),
  };
}

function parseOptionsList(raw: unknown): KernelOption[] {
  if (!Array.isArray(raw)) return [];
  const out: KernelOption[] = [];
  for (const entry of raw) {
    if (!entry || typeof entry !== "object") continue;
    const rec = entry as Record<string, unknown>;
    const id = asString(rec.value ?? rec.id ?? rec.modelId ?? rec.modeId);
    if (!id) continue;
    const label = asString(rec.name ?? rec.label) ?? id;
    const description = asString(rec.description);
    const brand = asString(rec.brand);
    const option: KernelOption = {
      id,
      label,
      ...(description ? { description } : {}),
      ...(brand ? { brand } : {}),
      ...(rec.caution === true ? { caution: true } : {}),
    };
    if (rec.group && typeof rec.group === "object") {
      const g = rec.group as Record<string, unknown>;
      const gid = asString(g.id) ?? asString(g.name);
      const glabel = asString(g.label) ?? asString(g.name);
      if (gid && glabel) {
        option.group = {
          id: gid,
          label: glabel,
          ...(asString(g.warning) ? { warning: asString(g.warning) } : {}),
          ...(asString(g.brand) ? { brand: asString(g.brand) } : {}),
        };
      }
    }
    out.push(option);
  }
  return out;
}

function parseConfigOptions(
  raw: unknown,
  configOptionIds: Map<string, string>,
  customParser?: (raw: unknown) => Partial<KernelStatePatch>,
): KernelStatePatch {
  const patch: KernelStatePatch = {};
  if (Array.isArray(raw)) {
    for (const item of raw) {
      if (!item || typeof item !== "object") continue;
      const opt = item as Record<string, unknown>;
      const optId = asString(opt.id);
      if (!optId) continue;
      const category = (asString(opt.category) ?? "").toLowerCase();
      const lowerId = optId.toLowerCase();
      const selected = asString(opt.currentValue ?? opt.value) ?? null;
      const rawChoices = Array.isArray(opt.options)
        ? opt.options.flatMap((entry) => {
            if (
              entry &&
              typeof entry === "object" &&
              Array.isArray((entry as Record<string, unknown>).options)
            ) {
              const groupRec = entry as Record<string, unknown>;
              const group = {
                id: asString(groupRec.group) ?? asString(groupRec.id) ?? "group",
                label: asString(groupRec.name) ?? asString(groupRec.label) ?? "Group",
              };
              return (groupRec.options as unknown[]).map((sub) =>
                sub && typeof sub === "object"
                  ? { ...(sub as Record<string, unknown>), group }
                  : sub,
              );
            }
            return [entry];
          })
        : [];
      const options = parseOptionsList(rawChoices);

      if (category === "model" || lowerId === "model" || lowerId.endsWith("_model")) {
        configOptionIds.set("model", optId);
        patch.model = {
          ...(options.length > 0 ? { options } : {}),
          selected,
        };
      } else if (category === "mode" || lowerId === "mode") {
        configOptionIds.set("mode", optId);
        patch.mode = {
          ...(options.length > 0 ? { options } : {}),
          selected,
        };
      } else if (
        category === "thought_level" ||
        category === "reasoning_effort" ||
        category === "effort" ||
        lowerId.includes("thought") ||
        lowerId.includes("effort") ||
        lowerId.includes("reasoning")
      ) {
        configOptionIds.set("effort", optId);
        patch.effort = {
          ...(options.length > 0 ? { options } : {}),
          selected,
        };
      }
    }
  }
  if (customParser) {
    Object.assign(patch, customParser(raw));
  }
  return patch;
}

function parseSessionMetadata(
  res: Record<string, unknown>,
  configOptionIds: Map<string, string>,
  customParser?: (raw: unknown) => Partial<KernelStatePatch>,
): KernelStatePatch {
  const patch: KernelStatePatch = {};
  if (res.modes && typeof res.modes === "object") {
    const modes = asRecord(res.modes);
    const options = parseOptionsList(modes.availableModes ?? modes.options);
    const selected = asString(modes.currentModeId ?? modes.selected);
    patch.mode = {
      ...(options.length > 0 ? { options } : {}),
      ...(selected !== undefined ? { selected } : {}),
    };
  }
  if (res.models && typeof res.models === "object") {
    const models = asRecord(res.models);
    const options = parseOptionsList(models.availableModels ?? models.options);
    const selected = asString(models.currentModelId ?? models.selected);
    patch.model = {
      ...(options.length > 0 ? { options } : {}),
      ...(selected !== undefined ? { selected } : {}),
    };
  }
  if (res.configOptions !== undefined) {
    Object.assign(
      patch,
      parseConfigOptions(res.configOptions, configOptionIds, customParser),
    );
  }
  return patch;
}

async function probeVersion(
  executable: string,
  versionArgs: string[],
  env: Record<string, string | undefined>,
): Promise<{ version?: string; exitCode: number | null }> {
  const clean: Record<string, string> = {};
  for (const [k, v] of Object.entries(env)) {
    if (v !== undefined) clean[k] = v;
  }
  try {
    const spawnSpec = resolveSpawnCommand(executable, versionArgs, { env });
    const proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
      stdout: "pipe",
      stderr: "pipe",
      stdin: "ignore",
      env: clean,
      windowsHide: true,
    });
    const timer = setTimeout(() => {
      try {
        proc.kill("SIGKILL");
      } catch {
        // Ignore already exited.
      }
    }, DEFAULT_VERSION_TIMEOUT_MS);
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(proc.stdout).text().catch(() => ""),
      new Response(proc.stderr).text().catch(() => ""),
      proc.exited.catch(() => null),
    ]);
    clearTimeout(timer);
    if (exitCode !== 0) {
      return { exitCode };
    }
    const combined = `${stdout}\n${stderr}`;
    const firstLine = combined
      .split(/\r?\n/)
      .map((l) => l.trim())
      .find((l) => l.length > 0);
    return { version: firstLine, exitCode };
  } catch {
    return { exitCode: null };
  }
}

function buildDiffFromBlock(
  block: Record<string, unknown>,
  fallbackPath: string,
): {
  path: string;
  lines: DiffLine[];
  added: number;
  removed: number;
  isNew: boolean;
  unifiedDiff?: string;
  oldText?: string | null;
} {
  const path = normalizeAcpPath(asString(block.path) ?? fallbackPath);
  if (typeof block.diff === "string") {
    const parsed = parseUnifiedDiff(block.diff);
    return {
      path,
      ...parsed,
      isNew: block.oldText === null,
      unifiedDiff: block.diff,
    };
  }
  const oldText =
    typeof block.oldText === "string"
      ? block.oldText
      : block.oldText === null
        ? null
        : undefined;
  const newText = typeof block.newText === "string" ? block.newText : "";
  const parsed = computeLineDiff(oldText, newText);
  return {
    path,
    ...parsed,
    isNew: oldText === null || oldText === undefined,
    oldText: oldText ?? null,
  };
}

function selectPermissionOption(
  options: AcpPermissionOption[],
  decision: "allowOnce" | "allowAlways" | "deny",
): { outcome: "selected"; optionId: string } | { outcome: "cancelled" } {
  const byKind = (kind: string) => options.find((o) => o.kind === kind);
  if (decision === "allowAlways") {
    const pick = byKind("allow_always") ?? byKind("allow_once") ?? options[0];
    return pick
      ? { outcome: "selected", optionId: pick.optionId }
      : { outcome: "cancelled" };
  }
  if (decision === "allowOnce") {
    const pick = byKind("allow_once") ?? byKind("allow_always") ?? options[0];
    return pick
      ? { outcome: "selected", optionId: pick.optionId }
      : { outcome: "cancelled" };
  }
  const denyPick = byKind("reject_once") ?? byKind("reject_always");
  return denyPick
    ? { outcome: "selected", optionId: denyPick.optionId }
    : { outcome: "cancelled" };
}

function buildMergedEnv(
  host: KernelHostContext,
  opts: AcpKernelOptions,
  extra?: Record<string, string | undefined>,
): Record<string, string | undefined> {
  return {
    ...host.env,
    ...(opts.env ? opts.env(host) : undefined),
    ...extra,
  };
}

// --- Managed Terminals -------------------------------------------------------

interface ManagedTerminal {
  id: string;
  proc: ReturnType<typeof Bun.spawn>;
  outputBytes: Uint8Array;
  outputLimit: number;
  truncated: boolean;
  exitStatus: { exitCode: number | null; signal: string | null } | null;
  done: Promise<{ exitCode: number | null; signal: string | null }>;
}

const textDecoder = new TextDecoder("utf-8");
const textEncoder = new TextEncoder();

function appendBounded(term: ManagedTerminal, chunk: Uint8Array): void {
  if (chunk.byteLength === 0) return;
  const combined = new Uint8Array(term.outputBytes.byteLength + chunk.byteLength);
  combined.set(term.outputBytes, 0);
  combined.set(chunk, term.outputBytes.byteLength);
  if (combined.byteLength > term.outputLimit) {
    term.outputBytes = combined.slice(combined.byteLength - term.outputLimit);
    term.truncated = true;
  } else {
    term.outputBytes = combined;
  }
}

async function pumpStream(
  stream: ReadableStream<Uint8Array> | number | null | undefined,
  onChunk: (chunk: Uint8Array) => void,
): Promise<void> {
  if (!stream || typeof stream === "number") return;
  const reader = stream.getReader();
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value) onChunk(value);
    }
  } catch {
    // Ignore stream cancellation on kill.
  } finally {
    reader.releaseLock();
  }
}

function spawnManagedTerminal(
  id: string,
  params: Record<string, unknown>,
  workspaceRoot: string,
  baseEnv: Record<string, string | undefined>,
): ManagedTerminal {
  const command = asString(params.command);
  if (!command) {
    throw new AcpError(ACP_INTERNAL_ERROR, "terminal/create missing command");
  }
  const hasArgs = Array.isArray(params.args);
  const args = hasArgs ? (params.args as unknown[]).map(String) : [];
  const rawCwd = asString(params.cwd);
  const termCwd = rawCwd
    ? resolveWorkspacePath(workspaceRoot, rawCwd)
    : workspaceRoot;
  const outputLimit = Math.max(
    1024,
    asNumber(params.outputByteLimit) ?? DEFAULT_TERMINAL_OUTPUT_LIMIT,
  );

  const envMap: Record<string, string> = {};
  for (const [k, v] of Object.entries(baseEnv)) {
    if (v !== undefined) envMap[k] = v;
  }
  if (Array.isArray(params.env)) {
    for (const entry of params.env) {
      if (entry && typeof entry === "object") {
        const rec = entry as Record<string, unknown>;
        const name = asString(rec.name);
        if (name && typeof rec.value === "string") envMap[name] = rec.value;
      }
    }
  } else if (params.env && typeof params.env === "object") {
    for (const [k, v] of Object.entries(params.env as Record<string, unknown>)) {
      if (typeof v === "string") envMap[k] = v;
    }
  }

  let argv: string[];
  if (!hasArgs && /[\s|&;<>()$`"']/.test(command) && !existsSync(command)) {
    argv =
      process.platform === "win32"
        ? ["cmd.exe", "/c", command]
        : ["/bin/sh", "-c", command];
  } else {
    argv = [command, ...args];
  }

  const proc = Bun.spawn(argv, {
    cwd: termCwd,
    env: envMap,
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
    windowsHide: true,
  });

  const term: ManagedTerminal = {
    id,
    proc,
    outputBytes: new Uint8Array(0),
    outputLimit,
    truncated: false,
    exitStatus: null,
    done: Promise.resolve({ exitCode: null, signal: null }),
  };

  const outDone = pumpStream(proc.stdout, (c) => appendBounded(term, c));
  const errDone = pumpStream(proc.stderr, (c) => appendBounded(term, c));

  term.done = proc.exited.then(async (exitCode) => {
    await Promise.allSettled([outDone, errDone]);
    const signal =
      typeof proc.signalCode === "string" ? proc.signalCode : null;
    term.exitStatus = { exitCode, signal };
    return term.exitStatus;
  });

  return term;
}

// --- Tracked Tool Call -------------------------------------------------------

interface TrackedToolCall {
  id: string;
  name?: string;
  kind?: string;
  title?: string;
  status?: string;
  rawInput: Record<string, unknown>;
  rawOutput?: unknown;
  content: unknown[];
  location?: string;
  startedAt: number;
}

function toolCallOutput(
  call: TrackedToolCall,
  terminals: Map<string, ManagedTerminal>,
): string | undefined {
  const parts: string[] = [];
  for (const block of call.content) {
    if (!block || typeof block !== "object") continue;
    const rec = block as Record<string, unknown>;
    if (rec.type === "content") {
      const text = extractContentText(rec.content);
      if (text) parts.push(text);
    } else if (rec.type === "terminal") {
      const termId = asString(rec.terminalId ?? rec.id);
      const term = termId ? terminals.get(termId) : undefined;
      if (term) {
        parts.push(textDecoder.decode(term.outputBytes));
      } else if (typeof rec.output === "string") {
        parts.push(rec.output);
      }
    } else if (typeof rec.text === "string" && rec.type !== "diff") {
      parts.push(rec.text);
    }
  }
  if (parts.length > 0) return parts.join("\n");

  const raw = call.rawOutput;
  if (typeof raw === "string" && raw.length > 0) return raw;
  if (raw && typeof raw === "object" && !Array.isArray(raw)) {
    const rec = raw as Record<string, unknown>;
    for (const key of ["output", "result", "text", "message", "stdout"]) {
      if (typeof rec[key] === "string" && (rec[key] as string).length > 0) {
        return rec[key] as string;
      }
    }
    const meaningful = Object.entries(rec).some(
      ([k, v]) => k !== "exit_code" && k !== "exitCode" && v != null && String(v) !== "",
    );
    if (meaningful) return JSON.stringify(rec, null, 2);
  } else if (Array.isArray(raw) && raw.length > 0) {
    return JSON.stringify(raw, null, 2);
  }
  return undefined;
}

function collectImageBlocks(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) collectImageBlocks(entry, out);
    return;
  }
  if (typeof value !== "object") return;
  const rec = value as Record<string, unknown>;
  if (rec.type === "content" && rec.content !== undefined) {
    collectImageBlocks(rec.content, out);
    return;
  }
  if (rec.type !== "image") return;
  const name = asString(rec.name);
  const flatData = asString(rec.data);
  if (flatData) {
    const mediaType =
      asString(rec.mediaType ?? rec.mimeType ?? rec.media_type) ?? "image/png";
    out.push({ data: flatData, mediaType, ...(name ? { name } : {}) });
    return;
  }
  if (rec.source && typeof rec.source === "object" && !Array.isArray(rec.source)) {
    const src = rec.source as Record<string, unknown>;
    const srcType = asString(src.type);
    if (srcType && srcType !== "base64") return;
    const srcData = asString(src.data);
    if (!srcData) return;
    const mediaType =
      asString(
        src.media_type ??
          src.mediaType ??
          src.mimeType ??
          rec.mediaType ??
          rec.mimeType,
      ) ?? "image/png";
    out.push({ data: srcData, mediaType, ...(name ? { name } : {}) });
  }
}

function toolCallImages(call: TrackedToolCall): ImageAttachment[] {
  const images: ImageAttachment[] = [];
  collectImageBlocks(call.content, images);
  if (images.length === 0 && call.rawOutput !== undefined) {
    if (Array.isArray(call.rawOutput)) {
      collectImageBlocks(call.rawOutput, images);
    } else if (call.rawOutput && typeof call.rawOutput === "object") {
      const rec = call.rawOutput as Record<string, unknown>;
      if (rec.content !== undefined) {
        collectImageBlocks(rec.content, images);
      } else if (rec.type === "image") {
        collectImageBlocks(rec, images);
      }
    }
  }
  return images;
}

// --- Factory -----------------------------------------------------------------

/**
 * Builds a complete {@link KernelDefinition} backed by any ACP-compliant
 * (Agent Client Protocol) JSON-RPC 2.0 stdio CLI.
 */
export function createAcpKernel(opts: AcpKernelOptions): KernelDefinition {
  const binaryConfigKey = opts.binaryConfigKey ?? "binaryPath";
  const argsConfigKey = opts.argsConfigKey ?? "extraArgs";
  const mcpUnsupportedClients = new WeakSet<AcpClient>();

  async function resolveLaunch(
    host: KernelHostContext,
    cwd: string,
    settings: Record<string, string>,
    purpose: AcpLaunchPurpose,
  ): Promise<AcpLaunchSpec> {
    if (opts.resolveLaunch) {
      return await opts.resolveLaunch(host, cwd, settings, purpose);
    }
    const env = buildMergedEnv(host, opts);
    const configuredPath = asString(host.config[binaryConfigKey]);
    const extraArgs = parseCliArgs(
      host.config[argsConfigKey] as string | string[] | undefined,
    );
    const executable = findExecutable(opts.binary, {
      configuredPath,
      alternates: opts.alternateBinaries,
      env,
    });
    if (!executable) {
      const hint = opts.installCommand
        ? ` Install with: ${opts.installCommand}`
        : "";
      throw new Error(`${opts.binary} not found.${hint}`);
    }
    return {
      command: executable,
      args: [...(opts.args ?? []), ...extraArgs],
      env,
      cwd,
    };
  }

  async function checkHealth(
    host: KernelHostContext,
  ): Promise<HealthCheckResult> {
    let executable: string | null = null;
    let env = buildMergedEnv(host, opts);

    if (opts.resolveLaunch) {
      let spec: AcpLaunchSpec;
      try {
        spec = await opts.resolveLaunch(host, process.cwd(), {}, "health");
      } catch (err) {
        return {
          status: "failed",
          message: err instanceof Error ? err.message : String(err),
          installCommand: opts.installCommand,
          loginHint: opts.loginHint,
        };
      }
      if (!spec.command || spec.command.trim().length === 0) {
        return {
          status: "failed",
          message: "No ACP command configured",
          installCommand: opts.installCommand,
          loginHint: opts.loginHint,
        };
      }
      env = buildMergedEnv(host, opts, spec.env);
      executable = findExecutable(spec.command, {
        configuredPath: spec.command,
        env,
      });
      if (!executable) {
        return {
          status: "failed",
          message: `${spec.command} not found`,
          installCommand: opts.installCommand,
          loginHint: opts.loginHint,
        };
      }
    } else {
      const configuredPath = asString(host.config[binaryConfigKey]);
      executable = findExecutable(opts.binary, {
        configuredPath,
        alternates: opts.alternateBinaries,
        env,
      });
      if (!executable) {
        return {
          status: "failed",
          message: `${opts.binary} not found`,
          installCommand: opts.installCommand,
          loginHint: opts.loginHint,
        };
      }
    }

    const versionProbe = await probeVersion(
      executable,
      opts.versionArgs ?? ["--version"],
      env,
    );

    if (opts.checkAuth) {
      const authResult = await opts.checkAuth(host, executable);
      if (authResult) {
        return {
          ...authResult,
          ...(versionProbe.version && !authResult.version
            ? { version: versionProbe.version }
            : {}),
        };
      }
    }

    return {
      status: "ready",
      ...(versionProbe.version ? { version: versionProbe.version } : {}),
    };
  }

  async function queryAcpSessions(
    host: KernelHostContext,
    cwd?: string,
  ): Promise<SessionRecord[]> {
    let spec: AcpLaunchSpec;
    try {
      spec = await resolveLaunch(host, cwd ?? process.cwd(), {}, "catalog");
    } catch {
      return [];
    }
    const client = new AcpClient({
      command: spec.command,
      args: spec.args,
      cwd: spec.cwd ?? cwd,
      env: buildMergedEnv(host, opts, spec.env),
      defaultTimeoutMs: 10_000,
    });
    try {
      const initRes = await client.request("initialize", {
        protocolVersion: 1,
        clientCapabilities: { fs: {}, terminal: false },
        clientInfo: opts.initClientInfo ?? {
          name: "baocode",
          version: host.appVersion || "0.1.0",
        },
      });
      const caps = asRecord(initRes.agentCapabilities);
      const sessionCaps = asRecord(caps.sessionCapabilities);
      if (
        caps.sessionCapabilities !== undefined &&
        sessionCaps.list === undefined &&
        caps.listSessions !== true
      ) {
        return [];
      }
      const res = await client.request(
        "session/list",
        cwd ? { cwd } : {},
      );
      const rawList = Array.isArray(res.sessions) ? res.sessions : [];
      const records: SessionRecord[] = [];
      for (const item of rawList) {
        if (!item || typeof item !== "object") continue;
        const rec = item as Record<string, unknown>;
        const id = asString(rec.sessionId ?? rec.id);
        if (!id) continue;
        records.push({
          id,
          title: asString(rec.title ?? rec.name) ?? "",
          updatedAt: parseTimestampMs(rec.updatedAt ?? rec.updated_at),
          cwd: normalizeAcpPath(asString(rec.cwd) ?? cwd ?? ""),
          ...(asString(rec.path) ? { path: asString(rec.path) } : {}),
        });
      }
      records.sort((a, b) => b.updatedAt - a.updatedAt);
      return records;
    } catch (err) {
      if (err instanceof AcpError && err.code === ACP_METHOD_NOT_FOUND) {
        return [];
      }
      return [];
    } finally {
      await client.close();
    }
  }

  const hasCatalog =
    Boolean(opts.listSessions) ||
    (opts.capabilities?.includes("catalog") ?? false);

  const catalog: KernelCatalog | undefined = hasCatalog
    ? {
        async projects(host: KernelHostContext): Promise<ProjectRecord[]> {
          if (opts.listSessions) {
            return await opts.listSessions(host);
          }
          const sessions = await queryAcpSessions(host);
          const byCwd = new Map<string, SessionRecord[]>();
          for (const session of sessions) {
            const key = session.cwd || "";
            const list = byCwd.get(key) ?? [];
            list.push(session);
            byCwd.set(key, list);
          }
          const projects: ProjectRecord[] = [];
          for (const [path, list] of byCwd) {
            list.sort((a, b) => b.updatedAt - a.updatedAt);
            projects.push({ path, sessions: list });
          }
          projects.sort(
            (a, b) =>
              (b.sessions[0]?.updatedAt ?? 0) - (a.sessions[0]?.updatedAt ?? 0),
          );
          return projects;
        },
        async sessionsIn(
          cwd: string,
          host: KernelHostContext,
        ): Promise<SessionRecord[]> {
          if (opts.listSessions) {
            const projects = await opts.listSessions(host, cwd);
            const exact = projects.find((p) => p.path === cwd);
            if (exact) return exact.sessions;
            return projects.flatMap((p) =>
              p.sessions.filter((s) => s.cwd === cwd),
            );
          }
          return await queryAcpSessions(host, cwd);
        },
      }
    : undefined;

  function createSession(ctx: KernelSessionContext): KernelSession {
    const workspaceRoot = ctx.cwd ? resolve(ctx.cwd) : process.cwd();
    const { emit, host } = ctx;

    let client: AcpClient | null = null;
    let startPromise: Promise<void> | null = null;
    let clientProxyKey: string | null = null;
    let pendingProxyRestart = false;
    let resolvedMcp: ResolvedMcpEndpoints | null = null;
    let lastMcpServers: McpServer[] | null = null;
    let acpSessionId: string | null = ctx.resume?.id ?? null;
    let disposed = false;
    let intentionalClose = false;
    let activeTurnId: string | null = null;
    let cancelled = false;
    let stalled = false;
    let lastActivityAt = 0;
    let stallTimer: ReturnType<typeof setInterval> | null = null;
    let cancelGraceTimer: ReturnType<typeof setTimeout> | null = null;
    let loadingHistory = false;

    const stallAfterMs = opts.stallAfterMs ?? DEFAULT_STALL_AFTER_MS;
    const toolStallAfterMs =
      opts.toolStallAfterMs ??
      (opts.stallAfterMs !== undefined
        ? Math.max(opts.stallAfterMs * 2, opts.stallAfterMs)
        : DEFAULT_TOOL_STALL_AFTER_MS);
    const stallCheckEveryMs =
      opts.stallCheckEveryMs ??
      (stallAfterMs > 0
        ? Math.min(
            DEFAULT_STALL_CHECK_EVERY_MS,
            Math.max(10, Math.floor(stallAfterMs / 4)),
          )
        : DEFAULT_STALL_CHECK_EVERY_MS);
    const sleepToleranceMs =
      opts.sleepToleranceMs ?? DEFAULT_SLEEP_TOLERANCE_MS;
    const cancelGraceMs = opts.cancelGraceMs ?? DEFAULT_CANCEL_GRACE_MS;

    function touchActivity(): void {
      lastActivityAt = Date.now();
    }

    function clearTurnTimers(): void {
      if (stallTimer !== null) {
        clearInterval(stallTimer);
        stallTimer = null;
      }
      if (cancelGraceTimer !== null) {
        clearTimeout(cancelGraceTimer);
        cancelGraceTimer = null;
      }
    }

    function hasActiveToolOrTerminal(turnStartedAt: number): boolean {
      for (const term of terminals.values()) {
        if (term.exitStatus === null) return true;
      }
      for (const call of toolCalls.values()) {
        if (
          call.startedAt >= turnStartedAt &&
          mapToolStatus(call.status) === "running"
        ) {
          return true;
        }
      }
      return false;
    }
    let lastSessionCostUsd: number | null = null;
    let turnCostDeltaUsd = 0;
    let turnUpdateUsage: TurnUsage | null = null;
    let currentModel: string | null = null;
    let serverModel: string | null = null;
    let serverMode: string | null = null;
    let startGen = 0;

    const seenTurns = new Set<string>();
    const briefInjectedSessions = new Set<string>();
    const desiredSettings: Record<string, string> = {};
    for (const [key, value] of Object.entries(ctx.settings)) {
      if (key === "endFallback") continue;
      if (key === "context") {
        if (!("contextSize" in ctx.settings)) {
          desiredSettings.contextSize = value;
        }
        continue;
      }
      desiredSettings[key] = value;
    }
    const configOptionIds = new Map<string, string>();
    const toolCalls = new Map<string, TrackedToolCall>();
    const emittedDiffs = new Set<string>();
    const terminals = new Map<string, ManagedTerminal>();
    const pendingApprovals = new Map<
      string,
      {
        options: AcpPermissionOption[];
        resolve: (outcome: {
          outcome: "selected" | "cancelled";
          optionId?: string;
        }) => void;
      }
    >();

    let itemSeq = 0;
    let permSeq = 0;
    let termSeq = 0;

    // Active streaming message trackers
    let activeAssistantId: string | null = null;
    let assistantText = "";
    let activeThoughtId: string | null = null;
    let thoughtText = "";
    let thoughtStartedAt = 0;
    let activeReplayUserId: string | null = null;
    let replayUserText = "";
    let activitySet = false;
    let currentEnv: Record<string, string | undefined> = buildMergedEnv(
      host,
      opts,
    );

    // Push initial default options/commands/health
    const initialPatch: KernelStatePatch = {
      health: { status: "idle" },
    };
    if (acpSessionId) initialPatch.sessionId = acpSessionId;
    if (opts.defaultModels?.length) {
      initialPatch.model = {
        options: opts.defaultModels,
        selected: desiredSettings.model ?? opts.defaultModels[0].id,
      };
      currentModel = initialPatch.model.selected ?? null;
    }
    if (opts.defaultModes?.length) {
      initialPatch.mode = {
        options: opts.defaultModes,
        selected: desiredSettings.mode ?? opts.defaultModes[0].id,
      };
    }
    if (opts.defaultCommands?.length) {
      initialPatch.commands = opts.defaultCommands;
    }
    emit.state(initialPatch);

    const disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
    const sdkServerSet = new Set(
      (Array.isArray(ctx.sdkServers) ? ctx.sdkServers : []).filter(
        (name): name is string => typeof name === "string" && name.length > 0,
      ),
    );

    function configuredMcpNames(): string[] {
      if (opts.skipMcpServers) return [];
      const names: string[] = [];
      const seen = new Set<string>();
      for (const server of ctx.mcpServers ?? []) {
        if (
          server &&
          typeof server.name === "string" &&
          server.name.length > 0 &&
          typeof server.url === "string" &&
          server.url.length > 0 &&
          !seen.has(server.name)
        ) {
          seen.add(server.name);
          names.push(server.name);
        }
      }
      if (typeof host?.mcpCall === "function") {
        for (const name of sdkServerSet) {
          if (!seen.has(name)) {
            seen.add(name);
            names.push(name);
          }
        }
      }
      return names;
    }

    function buildMcpServersStatus(
      status: McpServer["status"],
      error?: string,
    ): McpServer[] {
      return configuredMcpNames().map((name) => ({
        name,
        status,
        scope: sdkServerSet.has(name) ? "sdk" : "host",
        ...(error ? { error } : {}),
      }));
    }

    function getResolvedMcp(): ResolvedMcpEndpoints {
      if (!resolvedMcp) {
        resolvedMcp = resolveSessionMcpServers(ctx);
      }
      return resolvedMcp;
    }

    async function closeResolvedMcp(): Promise<void> {
      const current = resolvedMcp;
      resolvedMcp = null;
      if (current) {
        await current.close();
      }
    }

    function flushAssistant(): void {
      if (!activeAssistantId) return;
      emit.assistantDone(activeAssistantId);
      activeAssistantId = null;
      assistantText = "";
    }

    function flushThought(): void {
      if (!activeThoughtId) return;
      const elapsedSec = Math.max(
        1,
        Math.round((Date.now() - thoughtStartedAt) / 1000),
      );
      emit.thinkingDone(activeThoughtId, thoughtText, elapsedSec);
      activeThoughtId = null;
      thoughtText = "";
      thoughtStartedAt = 0;
    }

    function flushReplayUser(): void {
      if (!activeReplayUserId) return;
      activeReplayUserId = null;
      replayUserText = "";
    }

    function flushStreaming(): void {
      flushThought();
      flushAssistant();
      flushReplayUser();
    }

    function clearActivity(): void {
      if (!activitySet) return;
      activitySet = false;
      emit.activity(null);
    }

    function cancelAllApprovals(): void {
      for (const [reqId, pending] of pendingApprovals) {
        pendingApprovals.delete(reqId);
        emit.interactionResolved(reqId);
        pending.resolve({ outcome: "cancelled" });
      }
    }

    function cleanupTerminals(): void {
      for (const [id, term] of terminals) {
        terminals.delete(id);
        if (term.exitStatus === null) {
          try {
            term.proc.kill("SIGTERM");
          } catch {
            // Ignore already exited.
          }
        }
      }
    }

    function applyStatePatch(
      patch: KernelStatePatch,
      confirmed = true,
    ): void {
      if (patch.model?.selected !== undefined) {
        currentModel = patch.model.selected;
        if (confirmed) serverModel = patch.model.selected;
      }
      if (patch.mode?.selected !== undefined && confirmed) {
        serverMode = patch.mode.selected;
      }
      if (Object.keys(patch).length > 0) {
        emit.state(patch);
      }
    }

    function handleToolCallUpdate(
      update: Record<string, unknown>,
      isNew: boolean,
    ): void {
      if (isNew) {
        flushStreaming();
        clearActivity();
      }
      const toolCallId =
        asString(update.toolCallId ?? update.id) ?? `tool:${++itemSeq}`;
      let call = toolCalls.get(toolCallId);
      if (!call) {
        call = {
          id: toolCallId,
          rawInput: {},
          content: [],
          startedAt: Date.now(),
        };
        toolCalls.set(toolCallId, call);
      }
      if (typeof update.name === "string") call.name = update.name;
      if (typeof update.kind === "string") call.kind = update.kind;
      if (typeof update.title === "string") call.title = update.title;
      if (typeof update.status === "string") call.status = update.status;
      if (
        update.rawInput &&
        typeof update.rawInput === "object" &&
        !Array.isArray(update.rawInput) &&
        Object.keys(update.rawInput as Record<string, unknown>).length > 0
      ) {
        call.rawInput = {
          ...call.rawInput,
          ...(update.rawInput as Record<string, unknown>),
        };
      } else if (
        update.args &&
        typeof update.args === "object" &&
        !Array.isArray(update.args) &&
        Object.keys(update.args as Record<string, unknown>).length > 0
      ) {
        call.rawInput = {
          ...call.rawInput,
          ...(update.args as Record<string, unknown>),
        };
      }
      if ("rawOutput" in update) call.rawOutput = update.rawOutput;
      if (Array.isArray(update.content)) {
        call.content = update.content;
      }
      if (Array.isArray(update.locations) && update.locations.length > 0) {
        const firstLoc = asRecord(update.locations[0]);
        const locPath = asString(firstLoc.path);
        if (locPath) call.location = normalizeAcpPath(locPath);
      }

      const rawPath =
        asString(
          call.rawInput.path ??
            call.rawInput.file_path ??
            call.rawInput.filePath ??
            call.rawInput.Path ??
            call.rawInput.AbsolutePath,
        ) ?? call.location;
      const normalizedPath = rawPath ? normalizeAcpPath(rawPath) : undefined;
      const output = toolCallOutput(call, terminals);
      const images = toolCallImages(call);

      // Emit diff cards + fileEdited events for any diff content blocks.
      for (let i = 0; i < call.content.length; i++) {
        const block = call.content[i];
        if (!block || typeof block !== "object") continue;
        const rec = block as Record<string, unknown>;
        if (rec.type !== "diff") continue;
        const diffInfo = buildDiffFromBlock(rec, normalizedPath ?? "file");
        const { fileName, directory } = splitPath(diffInfo.path);
        emit.diff(`${toolCallId}:diff:${i}`, {
          fileName,
          directory,
          lines: diffInfo.lines,
          added: diffInfo.added,
          removed: diffInfo.removed,
        });

        const diffKey = `${toolCallId}:${i}:${diffInfo.path}`;
        const isTerminalStatus =
          call.status === "completed" ||
          (call.status === undefined && !isNew);
        if (
          !loadingHistory &&
          isTerminalStatus &&
          !emittedDiffs.has(diffKey) &&
          (diffInfo.added > 0 || diffInfo.removed > 0 || diffInfo.isNew)
        ) {
          emittedDiffs.add(diffKey);
          emit.fileEdited(
            {
              path: diffInfo.path,
              added: diffInfo.added,
              removed: diffInfo.removed,
              kind: diffInfo.isNew ? "added" : "modified",
            },
            {
              turnId: activeTurnId ?? undefined,
              original:
                diffInfo.unifiedDiff !== undefined
                  ? { type: "patch", diff: diffInfo.unifiedDiff }
                  : { type: "text", text: diffInfo.oldText ?? null },
            },
          );
        }
      }

      const command = asString(
        call.rawInput.command ??
          call.rawInput.cmd ??
          call.rawInput.CommandLine,
      );
      const hasTerminalBlock = call.content.some(
        (b) => b && typeof b === "object" && (b as Record<string, unknown>).type === "terminal",
      );

      const isMcpTool = Boolean(
        call.name &&
          (call.name.startsWith("mcp__") ||
            call.name.startsWith("mcp_remote_") ||
            call.name === "call_mcp_tool"),
      );

      if (
        !isMcpTool &&
        call.kind === "execute" &&
        (command || hasTerminalBlock || output !== undefined)
      ) {
        const cmdText = command ?? call.title ?? call.name ?? "command";
        emit.terminal(toolCallId, {
          command: cmdText,
          output: output ?? "",
          ...(call.title && call.title !== cmdText ? { description: call.title } : {}),
          status: mapCommandStatus(call.status),
          startedAt: call.startedAt,
        });
      } else {
        const mappedKind = isMcpTool ? "mcp" : mapToolKind(call.kind);
        const target =
          call.title ??
          (normalizedPath ? splitPath(normalizedPath).fileName : undefined) ??
          call.name ??
          "tool";
        emit.tool(toolCallId, {
          kind: mappedKind,
          target,
          ...(normalizedPath ? { path: normalizedPath } : {}),
          ...(call.name ? { tool: call.name, label: call.title ? undefined : call.name } : {}),
          callId: toolCallId,
          status: mapToolStatus(call.status),
          ...(output !== undefined ? { output } : {}),
          ...(images.length > 0 ? { images } : {}),
          ...(Object.keys(call.rawInput).length > 0 ? { input: call.rawInput } : {}),
        });
      }
    }

    function handleNotification(
      method: string,
      params: Record<string, unknown>,
    ): void {
      touchActivity();
      if (method !== "session/update") return;
      const update = asRecord(params.update ?? params);
      const kind = asString(update.sessionUpdate ?? update.type);
      if (!kind) return;

      switch (kind) {
        case "agent_message_chunk": {
          flushThought();
          flushReplayUser();
          clearActivity();
          const chunk = extractContentText(update.content ?? update.text);
          if (!activeAssistantId) {
            activeAssistantId = `${activeTurnId ?? "replay"}:msg:${++itemSeq}`;
            assistantText = "";
            emit.assistantStart(activeAssistantId);
          }
          if (chunk.length > 0) {
            const offset = assistantText.length;
            assistantText += chunk;
            emit.textDelta(activeAssistantId, offset, chunk);
          }
          break;
        }

        case "agent_thought_chunk": {
          flushAssistant();
          flushReplayUser();
          clearActivity();
          const chunk = extractContentText(update.content ?? update.text);
          if (!activeThoughtId) {
            activeThoughtId = `${activeTurnId ?? "replay"}:thought:${++itemSeq}`;
            thoughtText = "";
            thoughtStartedAt = Date.now();
            emit.thinkingStart(activeThoughtId);
          }
          if (chunk.length > 0) {
            const offset = thoughtText.length;
            thoughtText += chunk;
            emit.textDelta(
              activeThoughtId,
              offset,
              chunk,
              thoughtText.length,
            );
          }
          break;
        }

        case "user_message_chunk": {
          flushThought();
          flushAssistant();
          if (activeTurnId && !loadingHistory) return;
          const chunk = extractContentText(update.content ?? update.text);
          if (!activeReplayUserId) {
            activeReplayUserId = `replay:user:${++itemSeq}`;
            replayUserText = "";
          }
          replayUserText += chunk;
          emit.itemUpserted(activeReplayUserId, {
            t: "user",
            text: replayUserText,
          });
          break;
        }

        case "tool_call":
          handleToolCallUpdate(update, true);
          break;

        case "tool_call_update":
          handleToolCallUpdate(update, false);
          break;

        case "plan": {
          const entries = Array.isArray(update.entries) ? update.entries : [];
          const lines = entries
            .map((entry) => {
              if (!entry || typeof entry !== "object") return null;
              const rec = entry as Record<string, unknown>;
              const content = asString(rec.content ?? rec.title ?? rec.text);
              if (!content) return null;
              const status = asString(rec.status);
              const box =
                status === "completed" || status === "done"
                  ? "[x]"
                  : status === "in_progress"
                    ? "[-]"
                    : "[ ]";
              return `- ${box} ${content}`;
            })
            .filter((l): l is string => l !== null);
          emit.plan(`${activeTurnId ?? "session"}:plan`, {
            path: "",
            round: 1,
            title: asString(update.title) ?? "Plan",
            text: lines.join("\n"),
            status: "drafting",
          });
          break;
        }

        case "available_commands_update": {
          const rawCmds = update.availableCommands ?? update.commands;
          if (!Array.isArray(rawCmds)) break;
          const commands: KernelCommand[] = [];
          for (const entry of rawCmds) {
            if (!entry || typeof entry !== "object") continue;
            const rec = entry as Record<string, unknown>;
            const name = asString(rec.name);
            if (!name) continue;
            const input = asRecord(rec.input);
            const hint = asString(rec.argumentHint ?? input.hint);
            commands.push({
              name: name.startsWith("/") ? name.slice(1) : name,
              ...(asString(rec.description)
                ? { description: asString(rec.description) }
                : {}),
              ...(hint ? { argumentHint: hint } : {}),
            });
          }
          emit.state({ commands });
          break;
        }

        case "current_mode_update": {
          const modeId = asString(update.currentModeId ?? update.modeId) ?? null;
          applyStatePatch({ mode: { selected: modeId } });
          break;
        }

        case "config_option_update":
        case "config_options_update": {
          const raw = update.configOptions ?? update.options;
          applyStatePatch(
            parseConfigOptions(raw, configOptionIds, opts.parseConfigOptions),
          );
          break;
        }

        case "session_info_update": {
          const title = asString(update.title);
          if (title) emit.sessionRenamed(title, true);
          break;
        }

        case "usage_update": {
          const windowSize = asNumber(
            update.size ?? update.contextWindow ?? update.window,
          );
          const used = asNumber(update.used ?? update.totalTokens);
          if (used !== undefined) {
            emit.usage({ window: windowSize ?? 0, used });
          }
          const updateCost = parseUsdCost(update.cost);
          if (updateCost !== undefined) {
            const prev = lastSessionCostUsd ?? 0;
            const changed =
              lastSessionCostUsd === null || updateCost !== lastSessionCostUsd;
            if (activeTurnId !== null && !loadingHistory) {
              const delta = updateCost >= prev ? updateCost - prev : updateCost;
              if (delta > 0) turnCostDeltaUsd += delta;
            }
            lastSessionCostUsd = updateCost;
            if (changed) {
              emit.stats({ costUsd: updateCost });
            }
          }
          if (activeTurnId !== null && !loadingHistory) {
            const hasBreakdown =
              update.inputTokens !== undefined ||
              update.input_tokens !== undefined ||
              update.outputTokens !== undefined ||
              update.output_tokens !== undefined ||
              update.cachedReadTokens !== undefined ||
              update.cacheReadTokens !== undefined ||
              update.cache_read_tokens !== undefined ||
              update.cache_read_input_tokens !== undefined ||
              update.cachedWriteTokens !== undefined ||
              update.cacheCreationTokens !== undefined ||
              update.cacheWriteTokens !== undefined ||
              update.cache_creation_tokens !== undefined ||
              update.cache_creation_input_tokens !== undefined ||
              update.thoughtTokens !== undefined ||
              update.reasoningTokens !== undefined ||
              update.thought_tokens !== undefined ||
              update.reasoning_tokens !== undefined;
            const rawUpdateUsage =
              update.usage !== undefined
                ? update.usage
                : windowSize !== undefined && !hasBreakdown
                  ? undefined
                  : update;
            const parsedUpdate = parseUsage(rawUpdateUsage);
            if (parsedUpdate && hasTokenFields(parsedUpdate)) {
              const { costUsd: _ignoredCost, ...withoutCost } = parsedUpdate;
              turnUpdateUsage = accumulateUsage(turnUpdateUsage, withoutCost);
            }
          }
          break;
        }

        default:
          break;
      }
    }

    async function handleServerRequest(
      method: string,
      params: Record<string, unknown>,
    ): Promise<unknown> {
      touchActivity();
      switch (method) {
        case "session/request_permission": {
          const rawOptions = Array.isArray(params.options) ? params.options : [];
          const options: AcpPermissionOption[] = rawOptions
            .map((entry) => {
              if (!entry || typeof entry !== "object") return null;
              const rec = entry as Record<string, unknown>;
              const optionId = asString(rec.optionId ?? rec.id);
              if (!optionId) return null;
              return {
                optionId,
                name: asString(rec.name ?? rec.label) ?? optionId,
                kind: asString(rec.kind),
              };
            })
            .filter((o): o is AcpPermissionOption => o !== null);

          const toolCall = asRecord(params.toolCall);
          const rawInput = asRecord(toolCall.rawInput ?? toolCall.args);
          const title =
            asString(toolCall.title ?? params.title) ??
            "Allow tool execution";
          const toolName =
            asString(toolCall.name ?? toolCall.kind ?? params.toolName) ??
            "tool";
          const reason = asString(params.reason);

          let preview: ApprovalPreview | undefined;
          const content = Array.isArray(toolCall.content) ? toolCall.content : [];
          const diffBlock = content.find(
            (b) => b && typeof b === "object" && (b as Record<string, unknown>).type === "diff",
          ) as Record<string, unknown> | undefined;
          if (diffBlock) {
            const diffInfo = buildDiffFromBlock(diffBlock, "file");
            preview = {
              type: "diff",
              path: diffInfo.path,
              lines: diffInfo.lines,
            };
          } else {
            const cmd = asString(
              rawInput.command ?? rawInput.cmd ?? rawInput.CommandLine,
            );
            if (cmd || toolCall.kind === "execute") {
              preview = {
                type: "command",
                command: cmd ?? title,
                description: cmd && title !== cmd ? title : undefined,
              };
            } else if (Object.keys(rawInput).length > 0) {
              preview = {
                type: "text",
                text: JSON.stringify(rawInput, null, 2),
              };
            }
          }

          const alwaysOption = options.find((o) => o.kind === "allow_always");
          const requestId = `acp-perm:${++permSeq}`;

          const outcome = await new Promise<{
            outcome: "selected" | "cancelled";
            optionId?: string;
          }>((resolvePromise) => {
            pendingApprovals.set(requestId, {
              options,
              resolve: resolvePromise,
            });
            emit.interactionRequested({
              type: "approval",
              id: requestId,
              title,
              toolName,
              ...(reason ? { reason } : {}),
              ...(preview ? { preview } : {}),
              ...(alwaysOption ? { alwaysAllowLabel: alwaysOption.name } : {}),
            });
          });

          return { outcome };
        }

        case "fs/read_text_file": {
          if (disablesBuiltinTools) {
            throw new AcpError(ACP_PATH_FORBIDDEN, DISABLED_LOCAL_TOOL_MESSAGE);
          }
          const rawPath = asString(params.path);
          if (!rawPath) {
            throw new AcpError(ACP_INTERNAL_ERROR, "fs/read_text_file missing path");
          }
          const resolved = resolveReadablePath(
            workspaceRoot,
            rawPath,
            ctx.brief,
            ctx.handoffDir,
          );
          let text = readFileSync(resolved, "utf-8");
          const startLine = asNumber(params.line);
          const limit = asNumber(params.limit);
          if (startLine !== undefined || limit !== undefined) {
            const allLines = text.split("\n");
            const from = Math.max(0, (startLine ?? 1) - 1);
            const sliced =
              limit !== undefined
                ? allLines.slice(from, from + Math.max(0, limit))
                : allLines.slice(from);
            text = sliced.join("\n");
          }
          return { content: text };
        }

        case "fs/write_text_file": {
          if (disablesBuiltinTools) {
            throw new AcpError(ACP_PATH_FORBIDDEN, DISABLED_LOCAL_TOOL_MESSAGE);
          }
          const rawPath = asString(params.path);
          if (!rawPath) {
            throw new AcpError(ACP_INTERNAL_ERROR, "fs/write_text_file missing path");
          }
          const content =
            typeof params.content === "string" ? params.content : "";
          const resolved = resolveWorkspacePath(workspaceRoot, rawPath);
          await ctx.beforeEdit(resolved);
          try {
            mkdirSync(dirname(resolved), { recursive: true });
            writeFileSync(resolved, textEncoder.encode(content));
          } finally {
            await ctx.afterEdit(resolved);
          }
          return {};
        }

        case "terminal/create": {
          if (disablesBuiltinTools) {
            throw new AcpError(ACP_PATH_FORBIDDEN, DISABLED_LOCAL_TOOL_MESSAGE);
          }
          const terminalId = `acp-term:${++termSeq}`;
          const term = spawnManagedTerminal(
            terminalId,
            params,
            workspaceRoot,
            currentEnv,
          );
          terminals.set(terminalId, term);
          return { terminalId };
        }

        case "terminal/output": {
          const terminalId = asString(params.terminalId);
          const term = terminalId ? terminals.get(terminalId) : undefined;
          if (!term) {
            throw new AcpError(
              ACP_INTERNAL_ERROR,
              `Unknown terminalId "${terminalId ?? ""}"`,
            );
          }
          return {
            output: textDecoder.decode(term.outputBytes),
            truncated: term.truncated,
            exitStatus: term.exitStatus,
          };
        }

        case "terminal/wait_for_exit": {
          const terminalId = asString(params.terminalId);
          const term = terminalId ? terminals.get(terminalId) : undefined;
          if (!term) {
            throw new AcpError(
              ACP_INTERNAL_ERROR,
              `Unknown terminalId "${terminalId ?? ""}"`,
            );
          }
          return await term.done;
        }

        case "terminal/kill": {
          const terminalId = asString(params.terminalId);
          const term = terminalId ? terminals.get(terminalId) : undefined;
          if (term && term.exitStatus === null) {
            try {
              term.proc.kill("SIGTERM");
            } catch {
              // Ignore already exited.
            }
          }
          return {};
        }

        case "terminal/release": {
          const terminalId = asString(params.terminalId);
          const term = terminalId ? terminals.get(terminalId) : undefined;
          if (term) {
            terminals.delete(terminalId!);
            if (term.exitStatus === null) {
              try {
                term.proc.kill("SIGTERM");
              } catch {
                // Ignore already exited.
              }
            }
          }
          return {};
        }

        default:
          throw new AcpError(
            ACP_METHOD_NOT_FOUND,
            `Unsupported ACP client method: ${method}`,
          );
      }
    }

    async function applySettingToServer(
      activeClient: AcpClient,
      sessionId: string,
      kind: string,
      id: string,
    ): Promise<void> {
      const configId = configOptionIds.get(kind);
      if (configId) {
        const res = await activeClient.request("session/set_config_option", {
          sessionId,
          configId,
          value: id,
        });
        if (res.configOptions !== undefined) {
          applyStatePatch(
            parseConfigOptions(
              res.configOptions,
              configOptionIds,
              opts.parseConfigOptions,
            ),
          );
        }
        return;
      }
      if (kind === "mode") {
        await activeClient.request("session/set_mode", {
          sessionId,
          modeId: id,
        });
        applyStatePatch({ mode: { selected: id } });
        return;
      }
      if (kind === "model") {
        await activeClient.request("session/set_model", {
          sessionId,
          modelId: id,
        });
        applyStatePatch({ model: { selected: id } });
        return;
      }
      await activeClient.request("session/set_config_option", {
        sessionId,
        configId: kind,
        value: id,
      });
    }

    async function ensureStarted(): Promise<void> {
      if (disposed) throw new Error("Session has been disposed");
      if (client && !client.closed && acpSessionId) return;
      if (startPromise) return startPromise;

      const myGen = ++startGen;
      let spawnedClient: AcpClient | null = null;
      const assertActive = (): void => {
        if (disposed || myGen !== startGen) {
          throw new Error("Session has been stopped");
        }
      };

      startPromise = (async () => {
        emit.health({ status: "starting" });
        const spec = await resolveLaunch(
          host,
          workspaceRoot,
          desiredSettings,
          "session",
        );
        assertActive();
        clientProxyKey = JSON.stringify(host.proxyEnv ?? {});
        currentEnv = buildMergedEnv(host, opts, spec.env);
        intentionalClose = false;
        serverModel = null;
        serverMode = null;

        const nextClient = new AcpClient({
          command: spec.command,
          args: spec.args,
          cwd: spec.cwd ?? workspaceRoot,
          env: currentEnv,
          defaultTimeoutMs: DEFAULT_INIT_TIMEOUT_MS,
          onRequest: handleServerRequest,
          onNotification: handleNotification,
          onLog: (level, message) => host.log(level, `[${opts.id}] ${message}`),
        });
        spawnedClient = nextClient;
        if (disposed || myGen !== startGen) {
          await nextClient.close();
          throw new Error("Session has been stopped");
        }
        client = nextClient;

        nextClient.onExit((code, stderr) => {
          if (client === nextClient) {
            client = null;
            startPromise = null;
            lastMcpServers = null;
            lastSessionCostUsd = null;
            turnCostDeltaUsd = 0;
            turnUpdateUsage = null;
            void closeResolvedMcp();
          }
          cancelAllApprovals();
          if (!intentionalClose && !disposed) {
            emit.health({
              status: "failed",
              message: `${opts.id} exited with code ${code}`,
              ...(stderr ? { detail: stderr } : {}),
            });
          }
        });

        const initRes = await nextClient.request("initialize", {
          protocolVersion: 1,
          clientCapabilities: disablesBuiltinTools
            ? {
                fs: { readTextFile: false, writeTextFile: false },
                terminal: false,
              }
            : {
                fs: { readTextFile: true, writeTextFile: true },
                terminal: true,
              },
          clientInfo: opts.initClientInfo ?? {
            name: "baocode",
            version: host.appVersion || "0.1.0",
          },
        });
        assertActive();

        const authMethods = Array.isArray(initRes.authMethods)
          ? initRes.authMethods
              .filter((m): m is Record<string, unknown> => Boolean(m && typeof m === "object"))
          : [];
        const configuredAuth = asString(host.config.authMethodId);
        if (
          configuredAuth &&
          authMethods.some((m) => asString(m.id) === configuredAuth)
        ) {
          await nextClient.request("authenticate", { methodId: configuredAuth });
          assertActive();
        }

        const agentCaps = asRecord(initRes.agentCapabilities);
        const canLoad = agentCaps.loadSession !== false;

        const requestWithMcpFallback = async (
          method: "session/new" | "session/load",
          baseParams: Record<string, unknown>,
        ): Promise<Record<string, unknown>> => {
          assertActive();
          const allNames = configuredMcpNames();
          const requiresRemoteMcp = (ctx.mcpServers ?? []).some(
            (s) => s?.name === "remote",
          );
          if (
            requiresRemoteMcp &&
            (opts.skipMcpServers || mcpUnsupportedClients.has(nextClient))
          ) {
            const detail = opts.skipMcpServers
              ? "MCP servers are disabled for this plugin."
              : "the CLI previously reported that HTTP MCP servers are unsupported.";
            const msg = `${opts.id} rejected the required "remote" HTTP MCP server and cannot run on a remote SSH workspace without HTTP MCP support: ${detail}`;
            if (allNames.length > 0) {
              lastMcpServers = buildMcpServersStatus("failed", msg);
              emit.state({ mcpServers: lastMcpServers });
            }
            throw new AcpError(ACP_INVALID_PARAMS, msg, {
              remoteMcpRequired: true,
            });
          }
          const shouldSendMcp =
            !opts.skipMcpServers &&
            allNames.length > 0 &&
            !mcpUnsupportedClients.has(nextClient);
          const resolved = shouldSendMcp ? getResolvedMcp() : null;
          const formatted = resolved ? formatAcpMcpServers(resolved.servers) : [];
          try {
            const res = await nextClient.request(method, {
              ...baseParams,
              mcpServers: formatted,
            });
            assertActive();
            if (!opts.skipMcpServers && allNames.length > 0) {
              lastMcpServers = mcpUnsupportedClients.has(nextClient)
                ? buildMcpServersStatus(
                    "failed",
                    "Agent does not support HTTP MCP servers",
                  )
                : buildMcpServersStatus("connected");
              emit.state({ mcpServers: lastMcpServers });
            }
            return res;
          } catch (err) {
            if (formatted.length > 0 && isMcpUnsupportedError(err)) {
              const errMsg = err instanceof Error ? err.message : String(err);
              const explicitMcpError =
                err instanceof AcpError &&
                `${err.message} ${typeof err.data === "string" ? err.data : ""}`
                  .toLowerCase()
                  .includes("mcp");
              if (explicitMcpError) mcpUnsupportedClients.add(nextClient);
              const hasRemoteMcp =
                requiresRemoteMcp ||
                formatted.some((s) => s.name === "remote");
              if (hasRemoteMcp) {
                const msg = `${opts.id} rejected the required "remote" HTTP MCP server and cannot run on a remote SSH workspace without HTTP MCP support: ${errMsg}`;
                const fatal = explicitMcpError || method === "session/new";
                if (fatal && allNames.length > 0) {
                  lastMcpServers = buildMcpServersStatus("failed", errMsg);
                  emit.state({ mcpServers: lastMcpServers });
                }
                throw new AcpError(
                  err instanceof AcpError ? err.code : ACP_INVALID_PARAMS,
                  msg,
                  fatal ? { remoteMcpRequired: true } : undefined,
                );
              }
              host.log(
                "warn",
                `[${opts.id}] ${method} rejected mcpServers (${errMsg}); retrying without MCP servers`,
              );
              const retryRes = await nextClient.request(method, {
                ...baseParams,
                mcpServers: [],
              });
              assertActive();
              mcpUnsupportedClients.add(nextClient);
              if (allNames.length > 0) {
                lastMcpServers = buildMcpServersStatus("failed", errMsg);
                emit.state({ mcpServers: lastMcpServers });
              }
              return retryRes;
            }
            throw err;
          }
        };

        const openSession = async (): Promise<void> => {
          const resumeId = acpSessionId;
          if (resumeId && canLoad) {
            lastSessionCostUsd = null;
            loadingHistory = true;
            emit.state({ loadingHistory: true });
            try {
              const loadRes = await requestWithMcpFallback("session/load", {
                sessionId: resumeId,
                cwd: workspaceRoot,
              });
              flushStreaming();
              acpSessionId = asString(loadRes.sessionId) ?? resumeId;
              briefInjectedSessions.add(acpSessionId);
              const patch = parseSessionMetadata(
                loadRes,
                configOptionIds,
                opts.parseConfigOptions,
              );
              patch.sessionId = acpSessionId;
              patch.loadingHistory = false;
              applyStatePatch(patch);
              return;
            } catch (err) {
              flushStreaming();
              emit.state({ loadingHistory: false });
              assertActive();
              if (
                err instanceof AcpError &&
                (err.closed ||
                  err.code === -32000 ||
                  (err.data !== null &&
                    typeof err.data === "object" &&
                    (err.data as Record<string, unknown>).remoteMcpRequired ===
                      true))
              ) {
                throw err;
              }
              host.log(
                "warn",
                `[${opts.id}] session/load failed (${String(err)}); starting a new session`,
              );
              acpSessionId = null;
            } finally {
              loadingHistory = false;
            }
          }

          lastSessionCostUsd = null;
          const newRes = await requestWithMcpFallback("session/new", {
            cwd: workspaceRoot,
          });
          acpSessionId = asString(newRes.sessionId) ?? null;
          const patch = parseSessionMetadata(
            newRes,
            configOptionIds,
            opts.parseConfigOptions,
          );
          if (acpSessionId) patch.sessionId = acpSessionId;
          applyStatePatch(patch);
        };

        try {
          await openSession();
        } catch (err) {
          // If the server asks for authentication and exposes an auth method, try once.
          if (
            err instanceof AcpError &&
            err.code === -32000 &&
            authMethods.length === 1
          ) {
            const methodId = asString(authMethods[0].id);
            if (methodId) {
              await nextClient.request("authenticate", { methodId });
              assertActive();
              await openSession();
            } else {
              throw err;
            }
          } else {
            throw err;
          }
        }

        assertActive();

        if (acpSessionId) {
          for (const [kind, value] of Object.entries(desiredSettings)) {
            assertActive();
            if (!value || kind === "endFallback") continue;
            if (kind === "model" && value === serverModel) continue;
            if (kind === "mode" && value === serverMode) continue;
            try {
              await applySettingToServer(nextClient, acpSessionId, kind, value);
            } catch (err) {
              host.log(
                "debug",
                `[${opts.id}] Initial setting ${kind}=${value} ignored: ${String(err)}`,
              );
            }
          }
        }

        assertActive();
        if (mcpUnsupportedClients.has(nextClient)) {
          await closeResolvedMcp();
        }
        emit.health({ status: "ready" });
      })().catch(async (err) => {
        if (myGen === startGen) startPromise = null;
        const targetClient = spawnedClient ?? (myGen === startGen ? client : null);
        const detail = targetClient?.getStderr();
        const message = err instanceof Error ? err.message : String(err);
        if (targetClient && !targetClient.closed) {
          intentionalClose = true;
          await targetClient.close();
        }
        if (client === targetClient) client = null;
        if (disposed || myGen === startGen) {
          lastMcpServers = null;
          await closeResolvedMcp();
        }
        if (!disposed && myGen === startGen) {
          emit.health({
            status: "failed",
            message,
            ...(detail ? { detail } : {}),
          });
        }
        throw err;
      });

      return startPromise;
    }

    async function stopClient(): Promise<void> {
      clearTurnTimers();
      startGen++;
      intentionalClose = true;
      startPromise = null;
      clientProxyKey = null;
      pendingProxyRestart = false;
      lastMcpServers = null;
      lastSessionCostUsd = null;
      turnCostDeltaUsd = 0;
      turnUpdateUsage = null;
      serverModel = null;
      serverMode = null;
      cancelAllApprovals();
      cleanupTerminals();
      const active = client;
      client = null;
      if (active) {
        await active.close();
      }
      await closeResolvedMcp();
    }

    const unsubConfig =
      typeof host.onConfigUpdated === "function"
        ? host.onConfigUpdated((update) => {
            if (disposed) return;
            const nextProxyKey = JSON.stringify(update.proxyEnv ?? {});
            if (clientProxyKey === null || nextProxyKey === clientProxyKey) {
              return;
            }
            if (!client && !startPromise) {
              clientProxyKey = null;
              return;
            }
            if (activeTurnId !== null) {
              pendingProxyRestart = true;
              return;
            }
            pendingProxyRestart = false;
            void stopClient()
              .then(() => {
                if (!disposed) emit.health({ status: "idle" });
              })
              .catch(() => {});
          })
        : null;

    return {
      async prepare(): Promise<void> {
        await ensureStarted();
      },

      async release(): Promise<void> {
        await stopClient();
        if (!disposed) emit.health({ status: "idle" });
      },

      async restart(): Promise<void> {
        await stopClient();
        await ensureStarted();
      },

      async send(turn: KernelTurn): Promise<void> {
        if (seenTurns.has(turn.id)) return;
        seenTurns.add(turn.id);

        activeTurnId = turn.id;
        cancelled = false;
        stalled = false;
        turnCostDeltaUsd = 0;
        turnUpdateUsage = null;
        const startedAt = Date.now();
        lastActivityAt = startedAt;

        emit.turnStarted(turn.id);
        emit.userMessage(turn.id, turn);
        activitySet = true;
        emit.activity("waiting", startedAt);

        try {
          await ensureStarted();
          if (cancelled || disposed) {
            flushStreaming();
            clearActivity();
            cancelAllApprovals();
            const finishedAt = Date.now();
            if (!disposed) {
              emit.turnEnded(turn.id, {
                interrupted: true,
                workedMs: finishedAt - startedAt,
                finishedAt,
              });
            }
            return;
          }
          if (!client || !acpSessionId) {
            throw new Error("ACP session failed to initialize");
          }

          let reminder: string | null = null;
          if (
            !opts.skipBriefInjection &&
            ctx.brief &&
            !briefInjectedSessions.has(acpSessionId)
          ) {
            reminder = formatForeignBriefReminder(ctx.brief);
            briefInjectedSessions.add(acpSessionId);
          }
          const isSlashCommand = SLASH_COMMAND_PATTERN.test(
            turn.text.trimStart(),
          );
          const prompt: Array<Record<string, unknown>> = [];
          if (reminder && !isSlashCommand) {
            prompt.push({ type: "text", text: reminder });
          }
          if (turn.text.length > 0 || !turn.images?.length) {
            prompt.push({ type: "text", text: turn.text });
          }
          if (reminder && isSlashCommand) {
            prompt.push({ type: "text", text: reminder });
          }
          for (const note of turn.notes ?? []) {
            if (note.length > 0) prompt.push({ type: "text", text: note });
          }
          for (const image of turn.images ?? []) {
            prompt.push({
              type: "image",
              data: image.data,
              mimeType: image.mediaType,
            });
          }

          touchActivity();
          if (stallAfterMs > 0) {
            let lastCheckAt = Date.now();
            stallTimer = setInterval(() => {
              const now = Date.now();
              const slept =
                now - lastCheckAt > stallCheckEveryMs + sleepToleranceMs;
              lastCheckAt = now;
              if (disposed || activeTurnId !== turn.id || cancelled) return;
              if (slept || pendingApprovals.size > 0) {
                lastActivityAt = now;
                return;
              }
              const limit = hasActiveToolOrTerminal(startedAt)
                ? toolStallAfterMs
                : stallAfterMs;
              if (now - lastActivityAt < limit) return;
              stalled = true;
              cancelled = true;
              clearTurnTimers();
              cancelAllApprovals();
              if (client && !client.closed && acpSessionId) {
                client.notify("session/cancel", { sessionId: acpSessionId });
              }
              void stopClient();
            }, stallCheckEveryMs);
            stallTimer.unref?.();
          }

          const result = await client.request(
            "session/prompt",
            { sessionId: acpSessionId, prompt },
            { timeoutMs: 0 },
          );

          flushStreaming();
          clearActivity();
          cancelAllApprovals();

          const stopReason = asString(result.stopReason);
          const interrupted = cancelled || stopReason === "cancelled";
          const resultMeta = asRecord(result._meta);
          const resultUsage = parseUsage(result.usage ?? resultMeta.usage);
          const resultCostUsd =
            resultUsage?.costUsd ??
            parseUsdCost(result.cost) ??
            asNumber(result.costUsd ?? result.cost_usd);
          const resultModel =
            resultUsage?.model ?? normalizeUsageModel(result.model);

          let usage: TurnUsage | undefined;
          if (hasTokenFields(resultUsage)) {
            usage = { ...resultUsage };
          } else if (turnUpdateUsage && hasTokenFields(turnUpdateUsage)) {
            usage = { ...turnUpdateUsage };
            if (resultUsage?.tokensPerSecond !== undefined) {
              usage.tokensPerSecond = resultUsage.tokensPerSecond;
            }
          } else if (resultUsage) {
            usage = { ...resultUsage };
          }

          const finalCostUsd =
            resultCostUsd !== undefined
              ? resultCostUsd
              : turnCostDeltaUsd > 0
                ? turnCostDeltaUsd
                : undefined;
          if (finalCostUsd !== undefined) {
            usage = { ...(usage ?? {}), costUsd: finalCostUsd };
          }
          if (resultModel !== undefined) {
            usage = { ...(usage ?? {}), model: resultModel };
          }
          const finishedAt = Date.now();

          emit.turnEnded(turn.id, {
            interrupted,
            workedMs: finishedAt - startedAt,
            ...(usage ? { usage } : {}),
            finishedAt,
          });
        } catch (err) {
          flushStreaming();
          clearActivity();
          cancelAllApprovals();
          const finishedAt = Date.now();
          if (stalled && !disposed) {
            emit.notice(
              `${turn.id}:error`,
              "error",
              `${opts.id} stopped answering and was restarted.`,
            );
          } else if (!cancelled && !disposed) {
            const msg = err instanceof Error ? err.message : String(err);
            emit.notice(`${turn.id}:error`, "error", msg);
          }
          emit.turnEnded(turn.id, {
            interrupted: true,
            workedMs: finishedAt - startedAt,
            finishedAt,
          });
        } finally {
          clearTurnTimers();
          if (activeTurnId === turn.id) {
            activeTurnId = null;
            stalled = false;
            turnCostDeltaUsd = 0;
            turnUpdateUsage = null;
          }
          if (pendingProxyRestart && !disposed && activeTurnId === null) {
            pendingProxyRestart = false;
            void stopClient()
              .then(() => {
                if (!disposed) emit.health({ status: "idle" });
              })
              .catch(() => {});
          }
        }
      },

      async cancel(): Promise<void> {
        const targetTurnId = activeTurnId;
        cancelled = true;
        cancelAllApprovals();
        if (client && !client.closed && acpSessionId && targetTurnId) {
          client.notify("session/cancel", { sessionId: acpSessionId });
        }
        if (targetTurnId && cancelGraceMs > 0 && cancelGraceTimer === null) {
          cancelGraceTimer = setTimeout(() => {
            cancelGraceTimer = null;
            if (disposed || activeTurnId !== targetTurnId) return;
            void stopClient();
          }, cancelGraceMs);
          cancelGraceTimer.unref?.();
        }
      },

      answer(requestId: string, answer: InteractionAnswer): void {
        const pending = pendingApprovals.get(requestId);
        if (!pending) return;
        touchActivity();
        pendingApprovals.delete(requestId);
        emit.interactionResolved(requestId);
        if (answer.type === "approval") {
          pending.resolve(
            selectPermissionOption(pending.options, answer.decision),
          );
        } else {
          pending.resolve({ outcome: "cancelled" });
        }
      },

      async select(
        kind: string,
        id: string,
        model?: string,
      ): Promise<void> {
        if (kind === "endFallback") return;
        const normalizedKind = kind === "context" ? "contextSize" : kind;
        desiredSettings[normalizedKind] = id;
        if (model && model !== currentModel) {
          desiredSettings.model = model;
        }
        if (!client || client.closed || !acpSessionId) {
          if (normalizedKind === "model") {
            applyStatePatch({ model: { selected: id } }, false);
          }
          if (normalizedKind === "mode") {
            applyStatePatch({ mode: { selected: id } }, false);
          }
          return;
        }
        if (model && model !== serverModel) {
          await applySettingToServer(client, acpSessionId, "model", model);
        }
        await applySettingToServer(client, acpSessionId, normalizedKind, id);
      },

      mcp(params: McpActionParams): { servers: McpServer[] } | { ok: false } {
        if (params.action === "refresh") {
          const servers =
            lastMcpServers !== null
              ? lastMcpServers
              : buildMcpServersStatus("pending");
          emit.state({ mcpServers: servers });
          return { servers };
        }
        return { ok: false };
      },

      async dispose(): Promise<void> {
        disposed = true;
        unsubConfig?.();
        await stopClient();
      },
    };
  }

  return {
    ...(opts.capabilities ? { capabilities: opts.capabilities } : {}),
    checkHealth,
    ...(catalog ? { catalog } : {}),
    createSession,
  };
}
