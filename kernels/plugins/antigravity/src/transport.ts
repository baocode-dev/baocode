import { randomUUID } from "node:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  writeFileSync,
} from "node:fs";
import { readFile, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import {
  basename,
  dirname,
  isAbsolute,
  join,
  normalize,
  relative,
  resolve,
  sep,
} from "node:path";
import {
  ACP_CLOSED_CODE,
  ACP_INTERNAL_ERROR,
  ACP_METHOD_NOT_FOUND,
  ACP_TIMEOUT_CODE,
  AcpError,
  formatAcpMcpServers,
} from "@baocode/kernel-acp";
import { startLocalMcpEndpoint } from "@baocode/kernel-sdk";
import type {
  AuxiliaryPromptParams,
  CredentialSyncResult,
  ForeignBrief,
  ForeignBriefCommand,
  KernelHostContext,
  KernelSession,
  KernelSessionContext,
  KernelTurn,
  LocalMcpEndpoint,
  McpHttpServerConfig,
  SessionEmitter,
} from "@baocode/kernel-sdk";
import {
  classifyAgyFailoverError,
  detectInlineAgyQuotaNotice,
  type AgyFailoverClassification,
  type AgyFailoverErrorKind,
} from "./accounts.ts";
import { agyContextUsage, agyTokens } from "./context.ts";
import { maskEmail } from "./credentials.ts";
import {
  AgyUnavailable,
  isAgySignInRequired,
  type AgyAccountFailoverResult,
  type AgyRuntimeManager,
} from "./runtime.ts";
import {
  BG_TASK_ID_PATTERN,
  BG_TASK_LOG_PATTERN,
  CHILD_CALL_CONV_PREFIX,
  MAIN_TRANSCRIPT_FALLBACK_TOOLS,
  MainTranscriptState,
  SubagentTranscriptWatch,
  decodeFileUri,
  extractSubagentConvIdFromText,
  formatBgTaskNotificationXml,
  isSafeSegment,
  mainTranscriptFilePath,
  resolveContainedBrainPath,
  searchWebQueryFromContent,
  splitLines,
  stepOutputFilePath,
  stripTranscriptTimestamps,
  subagentTranscriptFilePath,
  transcriptArgMatches,
  type BgCommandTask,
  type MainTranscriptEntry,
  type SubagentTaskState,
} from "./subagent_watcher.ts";
import type {
  SwarmSnapshot,
  SwarmWorkerStep,
  WorkerUsageEntry,
} from "./swarm_model.ts";
import { SwarmWatcher } from "./swarm_watcher.ts";
import {
  AcpToolCall,
  AgyQuestionForm,
  agyMcpCall,
  autoElicitContent,
  claudeTodos,
  claudeToolId,
  claudeToolResult,
  claudeToolUse,
  normalizeAcpPath,
} from "./translator.ts";

// --- Constants ---------------------------------------------------------------

/** How the session is noted beside the conversation JSONL. */
export const AGY_SYNC_TYPE = "antigravity-session";
const KERNEL_SYNC_TYPE = "kernel-session";
const KERNEL_ID_LEGACY = "antigravity-acp";
const KERNEL_ID = "antigravity";

/**
 * ACP `initialize` handshake payload sent to `agy acp`: no client-side fs or
 * terminal (agy runs its own), and `elicitation.form` enabled so `ask_question`
 * prompts are forwarded to the user.
 */
export const AGY_HELLO: Record<string, unknown> = {
  protocolVersion: 1,
  clientCapabilities: {
    fs: { readTextFile: false, writeTextFile: false },
    terminal: false,
    elicitation: { form: {} },
  },
  clientInfo: { name: "baocode", title: "BaoCode", version: "1" },
};

const CITING_CODE = `<citing_code>
You MUST use the following format when citing code regions or blocks:

\`\`\`12:15:app/components/Todo.tsx
// ... existing code ...
\`\`\`

This is the ONLY acceptable format for code citations. The format is \`\`\`startLine:endLine:filepath where startLine and endLine are line numbers.
</citing_code>`;

const FILE_LINKS = `<file_links>
When you mention a specific file or folder in your reply (one you read, changed, created or point the user to), write it as a markdown link so the user can open it with a click:

[display name](/absolute/path/to/file#L42)

- The target is always the file's full absolute path, wherever the file is and whatever folder your shell is in. Never a relative path (not lib/a.dart, ./a.dart or ../a.dart), never ~/, file://, vscode://, http:// or https:// for local files.
- On Windows the path starts with its drive, no slash before it: [Program.cs](C:/Users/me/app/Program.cs#L12).
- That path is the one on the machine your tools run on. For a file on another machine you reach from there over SSH (with ssh, scp or rsync), write ssh://<host>/<its absolute path there>, the host as you reached it: [app.log](ssh://devbox/var/log/app.log#L120).
- Add a line with #L42, or a range with #L42-L58; not :42 in the target.
- If the path contains spaces, wrap the target in angle brackets: [notes.md](</Users/me/My Project/docs/notes.md#L3>).
- The display name is usually the file name, optionally with the line: [chat_screen.dart:42](/Users/me/app/lib/chat/chat_screen.dart#L42).
- Link only paths you have seen exist, spelled exactly; do not guess or shorten them.
- Write each path as a link, not as bare text or in backticks; links do not work inside inline code or code blocks, which keep the format of <citing_code>.
</file_links>`;

const FORMATTING = `<formatting>
The chat renders GitHub-flavored Markdown, and also:
- Math (TeX): inline $E=mc^2$ or \\(...\\); display $$...$$ or \\[...\\] on lines of their own. Not in a \`\`\`math fence, which shows as code.
- Mermaid: a \`\`\`mermaid block is drawn as a diagram (flowchart, sequence, class, state, ER, gantt, pie, mindmap, timeline, gitGraph…). Prefer flowchart LR to TD: the chat is wider than it is tall. Keep it under about 100 nodes and 200 lines, and quote labels with symbols: A["load (cached)"]; a larger or invalid one shows as its source.
- Images: ![alt](path/to/shot.png) shows a local image inline. If the path contains spaces, wrap it in angle brackets: ![alt](</Users/me/My Project/shot.png>).
- Folding: <details><summary>Title</summary> … </details>, the tags on lines of their own, folds long logs or output away.
Use them where they make the answer clearer (a diagram for a flow or a structure, math for a formula), not as decoration. Other HTML shows as text.

Writing style:
- Keep lists flat (at most one level; never nest bullet or numbered lists). To group items, use a heading (###) or a short bold lead-in followed by a flat list—never put sub-bullets under a bullet or use filenames as parent list items.
- Use inline code (backticks) sparingly: only for commands, config keys, or exact identifiers that need to be distinguished, not for every term or full function signatures with parameter lists.
- Summarize changes by user-visible behavior and outcome, not a file-by-file inventory of internal helpers or private symbols. Attach file links naturally at the end of a point, and mention internal function names only when the user asks for implementation details.
</formatting>`;

/** Default BaoCode chat formatting/citation prompt appended when omitted. */
export const DEFAULT_APPENDED_SYSTEM_PROMPT = `${CITING_CODE}\n\n${FILE_LINKS}\n\n${FORMATTING}`;

const PLAN_PRESENTED_FALLBACK =
  "Your plan is now shown to the user, who will start it or say what " +
  "should change in their next message. End your turn here without " +
  "repeating the plan: do not start implementing it, and do not call " +
  "ExitPlanMode again. Approval does not go through this tool: the user " +
  "starts the plan in the app, and their message then tells you plan " +
  "mode is over.";

const DEFAULT_BUILTIN_COMMANDS: ReadonlyArray<Record<string, unknown>> = [
  {
    name: "swarm",
    description: "Coordinate a swarm of parallel agents on a shared board",
  },
  {
    name: "plan",
    description: "Create a step-by-step plan before implementing",
  },
  {
    name: "goal",
    description: "Run autonomously until the stated goal is verified",
  },
  {
    name: "compact",
    description: "Summarize conversation history to free context window",
  },
  {
    name: "schedule",
    description: "Run a recurring cron task or one-shot timer",
  },
  {
    name: "browser",
    description: "Browse the web or interact with shared browser tabs",
  },
  {
    name: "grill-me",
    description: "Align on design decisions through a short interview",
  },
  {
    name: "teamwork",
    description: "Run a coordinated team of subagents on a larger task",
  },
  {
    name: "learn",
    description: "Save a correction or workflow pattern for future tasks",
  },
  {
    name: "boost",
    description: "Deep planning, multiple perspectives, and rigorous checks",
  },
];

const SLASH_COMMAND_PATTERN =
  /^\/([A-Za-z0-9_][A-Za-z0-9_:.\-]*)(?:\s+([\s\S]*))?$/;

const BRAIN_ARTIFACT_PATTERN =
  /[/\\]antigravity-cli[/\\]brain[/\\]([^/\\]+)[/\\](.+)$/;

const REMINDERS_PATTERN = /<system-reminder>[\s\S]*?(?:<\/system-reminder>|$)/g;

/** Inline handoff budget in UTF-8 bytes (~40k-55k tokens). */
export const HANDOFF_BUDGET = 160_000;
const MAX_HANDOFF_TEXT = 16_000;
const MAX_HANDOFF_VALUE = 600;

/** Configurable timing and threshold constants for `AgyTransport`. */
export interface AgyTransportTimings {
  idleForMs?: number;
  botIdleForMs?: number;
  maxLiveProcesses?: number;
  cancelGraceMs?: number;
  mcpRequestTimeoutMs?: number;
  mcpBodyTimeoutMs?: number;
  bgTaskPollIntervalMs?: number;
  bgBlockIdleFlushDelayMs?: number;
  subagentPollIntervalMs?: number;
  subagentIsolateThresholdBytes?: number;
  mainTranscriptIsolateThresholdBytes?: number;
  maxFinishReadBytes?: number;
  maxSearchStepOutputBytes?: number;
  fallbackTranscriptRetryDelayMs?: number;
  subagentIdlePollsToStop?: number;
  subagentMissingPollsToStop?: number;
  swarmPollIntervalMs?: number;
}

export interface ResolvedAgyTransportTimings {
  idleForMs: number;
  botIdleForMs: number;
  maxLiveProcesses: number;
  cancelGraceMs: number;
  mcpRequestTimeoutMs: number;
  mcpBodyTimeoutMs: number;
  bgTaskPollIntervalMs: number;
  bgBlockIdleFlushDelayMs: number;
  subagentPollIntervalMs: number;
  subagentIsolateThresholdBytes: number;
  mainTranscriptIsolateThresholdBytes: number;
  maxFinishReadBytes: number;
  maxSearchStepOutputBytes: number;
  fallbackTranscriptRetryDelayMs: number;
  subagentIdlePollsToStop: number;
  subagentMissingPollsToStop: number;
  swarmPollIntervalMs: number;
}

export const DEFAULT_AGY_TIMINGS: ResolvedAgyTransportTimings = {
  idleForMs: 10 * 60 * 1000,
  botIdleForMs: 3 * 60 * 1000,
  maxLiveProcesses: 4,
  cancelGraceMs: 15 * 1000,
  mcpRequestTimeoutMs: 5 * 60 * 1000,
  mcpBodyTimeoutMs: 30 * 1000,
  bgTaskPollIntervalMs: 600,
  bgBlockIdleFlushDelayMs: 1500,
  subagentPollIntervalMs: 1200,
  subagentIsolateThresholdBytes: 64 * 1024,
  mainTranscriptIsolateThresholdBytes: 128 * 1024,
  maxFinishReadBytes: 512 * 1024,
  maxSearchStepOutputBytes: 128 * 1024,
  fallbackTranscriptRetryDelayMs: 40,
  subagentIdlePollsToStop: 4,
  subagentMissingPollsToStop: 25,
  swarmPollIntervalMs: 1200,
};

// --- Small helpers -----------------------------------------------------------

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function asRecord(value: unknown): Record<string, unknown> {
  return isRecord(value) ? value : {};
}

function nonEmptyString(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function trimmedString(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const t = value.trim();
  return t.length > 0 ? t : null;
}

function toIntOrNull(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value)
    ? Math.trunc(value)
    : null;
}

const OFFLOADED_RESOURCE_LINE =
  /^\[Resource offloaded to (file:\/\/[^\]]+)\]\s*$/;
const OFFLOADED_IMAGE_MIME: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".gif": "image/gif",
};
const MAX_OFFLOADED_IMAGE_BYTES = 10 * 1024 * 1024;
const MAX_PENDING_MCP_RESULTS = 32;

function canonicalizeValue(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonicalizeValue);
  if (isRecord(value)) {
    const out: Record<string, unknown> = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = canonicalizeValue(value[key]);
    }
    return out;
  }
  return value;
}

function stableCanonicalJson(value: unknown): string | null {
  try {
    return JSON.stringify(canonicalizeValue(value));
  } catch {
    return null;
  }
}

function offloadedImageMime(filePath: string): string | null {
  const dot = filePath.lastIndexOf(".");
  if (dot < 0) return null;
  return OFFLOADED_IMAGE_MIME[filePath.slice(dot).toLowerCase()] ?? null;
}

function isWithinDir(parent: string, target: string): boolean {
  const rel = relative(parent, target);
  if (!rel || rel === ".") return false;
  return !rel.startsWith("..") && !isAbsolute(rel);
}

function safeRealPath(filePath: string): string {
  try {
    return realpathSync(filePath);
  } catch {
    try {
      const parent = realpathSync(dirname(filePath));
      return join(parent, basename(filePath));
    } catch {
      return filePath;
    }
  }
}

function floorUtcSecond(date: Date): Date {
  return new Date(Math.floor(date.getTime() / 1000) * 1000);
}

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

interface Deferred<T> {
  readonly promise: Promise<T>;
  resolve(value: T): void;
  reject(err: unknown): void;
  readonly settled: boolean;
}

function createDeferred<T>(): Deferred<T> {
  let _resolve!: (value: T) => void;
  let _reject!: (err: unknown) => void;
  let _settled = false;
  const promise = new Promise<T>((resolve, reject) => {
    _resolve = (value) => {
      if (_settled) return;
      _settled = true;
      resolve(value);
    };
    _reject = (err) => {
      if (_settled) return;
      _settled = true;
      reject(err);
    };
  });
  return {
    promise,
    resolve: _resolve,
    reject: _reject,
    get settled() {
      return _settled;
    },
  };
}

function withTimeout<T>(
  promise: Promise<T>,
  ms: number,
  onTimeout: () => Error,
): Promise<T> {
  if (ms <= 0) return promise;
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(onTimeout()), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (err) => {
        clearTimeout(timer);
        reject(err);
      },
    );
  });
}

function saidError(message: string, data: unknown): string {
  if (typeof data === "string" && data.length > 0) {
    return `${message}: ${data}`;
  }
  if (
    isRecord(data) &&
    typeof data.details === "string" &&
    data.details.length > 0
  ) {
    return `${message}: ${data.details}`;
  }
  return message;
}

// --- Handoff helpers (1:1 port of handoff.dart) ------------------------------

/** Strips `<system-reminder>...</system-reminder>` blocks from `text`. */
export function withoutReminders(text: string): string {
  if (!text.includes("<system-r")) return text.trim();
  return text.replace(REMINDERS_PATTERN, "").trim();
}

function cutChars(text: string, most: number): string {
  return text.length <= most ? text : `${text.slice(0, most)}…`;
}

function runeUtf8Bytes(cp: number): number {
  if (cp <= 0x7f) return 1;
  if (cp <= 0x7ff) return 2;
  if (cp <= 0xffff) return 3;
  return 4;
}

function cutUtf8(text: string, maxBytes: number, keepTail = false): string {
  if (Buffer.byteLength(text, "utf8") <= maxBytes) return text;
  const limit = maxBytes - 3; // '…' is 3 UTF-8 bytes.
  if (limit <= 0) return "";
  const runes = Array.from(text);
  let used = 0;
  if (keepTail) {
    let start = runes.length;
    for (let i = runes.length - 1; i >= 0; i--) {
      const b = runeUtf8Bytes(runes[i].codePointAt(0)!);
      if (used + b > limit) break;
      used += b;
      start = i;
    }
    return `…${runes.slice(start).join("")}`;
  }
  let end = 0;
  for (let i = 0; i < runes.length; i++) {
    const b = runeUtf8Bytes(runes[i].codePointAt(0)!);
    if (used + b > limit) break;
    used += b;
    end = i + 1;
  }
  return `${runes.slice(0, end).join("")}…`;
}

function unseenEntries(
  chain: ReadonlyArray<Record<string, unknown>>,
  syncedUuid: string | null | undefined,
): Record<string, unknown>[] {
  let start = 0;
  if (syncedUuid) {
    const at = chain.findIndex((entry) => entry.uuid === syncedUuid);
    if (at >= 0) start = at + 1;
  }
  for (let i = chain.length - 1; i >= start; i--) {
    if (
      chain[i].type === "system" &&
      chain[i].subtype === "compact_boundary"
    ) {
      start = i + 1;
      break;
    }
  }
  return chain.slice(start);
}

function slimInput(input: unknown): unknown {
  if (typeof input === "string") return cutChars(input, MAX_HANDOFF_VALUE);
  if (Array.isArray(input)) return input.slice(0, 20).map(slimInput);
  if (isRecord(input)) {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(input)) {
      out[k] = slimInput(v);
    }
    return out;
  }
  return input;
}

function stripBinaryBlobs(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(stripBinaryBlobs);
  if (isRecord(value)) {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value)) {
      out[k] =
        k === "data" && typeof v === "string" && v.length > 1024
          ? `[base64 data omitted: ${v.length} chars]`
          : stripBinaryBlobs(v);
    }
    return out;
  }
  return value;
}

function formatLosslessJson(value: unknown): string {
  try {
    return JSON.stringify(stripBinaryBlobs(value));
  } catch {
    return String(value);
  }
}

function formatToolResultContent(content: unknown): string {
  if (content === null || content === undefined) return "(empty)";
  if (typeof content === "string") return content.length === 0 ? "(empty)" : content;
  if (Array.isArray(content)) {
    const parts: string[] = [];
    for (const item of content) {
      if (isRecord(item)) {
        if (item.type === "text") {
          const text = String(item.text ?? "");
          if (text.length > 0) parts.push(text);
        } else if (item.type === "image") {
          parts.push("[image]");
        } else {
          parts.push(formatLosslessJson(item));
        }
      } else if (item !== null && item !== undefined) {
        parts.push(String(item));
      }
    }
    return parts.length === 0 ? "(empty)" : parts.join("\n");
  }
  return formatLosslessJson(content);
}

/** Converts chain entries into slim `{ role, text?, tools? }` objects. */
export function slimMessages(
  entries: ReadonlyArray<Record<string, unknown>>,
): Record<string, unknown>[] {
  const messages: Record<string, unknown>[] = [];
  for (const entry of entries) {
    const type = entry.type;
    if (type !== "user" && type !== "assistant") continue;
    if (entry.isMeta === true || entry.isApiErrorMessage === true) continue;
    if (!isRecord(entry.message)) continue;
    const texts: string[] = [];
    const tools: Record<string, unknown>[] = [];
    const content = entry.message.content;
    const blocks: unknown[] =
      typeof content === "string"
        ? [{ type: "text", text: content }]
        : Array.isArray(content)
          ? content
          : [];
    for (const block of blocks) {
      if (!isRecord(block)) continue;
      if (block.type === "text") {
        const text = withoutReminders(String(block.text ?? ""));
        if (text.length > 0) texts.push(cutChars(text, MAX_HANDOFF_TEXT));
      } else if (block.type === "image") {
        texts.push("[image]");
      } else if (block.type === "tool_use") {
        tools.push({
          name: String(block.name),
          input: slimInput(block.input),
        });
      }
    }
    if (texts.length === 0 && tools.length === 0) continue;
    const role =
      type === "user"
        ? entry.isCompactSummary === true
          ? "summary"
          : "user"
        : "assistant";
    const last = messages.length > 0 ? messages[messages.length - 1] : null;
    if (role === "assistant" && last !== null && last.role === "assistant") {
      if (texts.length > 0) {
        const prev = typeof last.text === "string" ? [last.text] : [];
        last.text = [...prev, ...texts].join("\n\n");
      }
      if (tools.length > 0) {
        const prev = Array.isArray(last.tools) ? last.tools : [];
        last.tools = [...prev, ...tools];
      }
      continue;
    }
    const item: Record<string, unknown> = { role };
    if (texts.length > 0) item.text = texts.join("\n\n");
    if (tools.length > 0) item.tools = tools;
    messages.push(item);
  }
  return messages;
}

function encodedBytes(message: Record<string, unknown>): number {
  return Buffer.byteLength(JSON.stringify(message), "utf8") + 1;
}

function compactTools(message: Record<string, unknown>): Record<string, unknown> {
  const tools = message.tools;
  if (!Array.isArray(tools) || tools.length === 0) return message;
  const counts: Record<string, number> = {};
  for (const tool of tools) {
    if (isRecord(tool)) {
      const name = String(tool.name ?? "tool");
      counts[name] = (counts[name] ?? 0) + 1;
    }
  }
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(message)) {
    if (k !== "tools") out[k] = v;
  }
  if (Object.keys(counts).length > 0) out.tools_summary = counts;
  return out;
}

function fitSingleMessage(
  message: Record<string, unknown>,
  maxBytes: number,
  keepTail = false,
): Record<string, unknown> {
  let candidate = message;
  if (encodedBytes(candidate) <= maxBytes) return candidate;
  candidate = compactTools(candidate);
  if (encodedBytes(candidate) <= maxBytes) return candidate;
  const text = candidate.text;
  if (typeof text !== "string" || text.length === 0) {
    return { role: candidate.role };
  }
  const shell: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(candidate)) {
    if (k !== "text") shell[k] = v;
  }
  const available = maxBytes - encodedBytes({ ...shell, text: "" });
  if (available <= 8) return { role: candidate.role };
  const truncated = cutUtf8(text, available, keepTail);
  const result = { ...shell, text: truncated };
  if (encodedBytes(result) <= maxBytes) return result;
  const runes = Array.from(text);
  let lo = 0;
  let hi = runes.length;
  let best = "";
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const slice = keepTail
      ? `…${runes.slice(runes.length - mid).join("")}`
      : `${runes.slice(0, mid).join("")}…`;
    if (encodedBytes({ ...shell, text: slice }) <= maxBytes) {
      best = slice;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return { ...shell, text: best };
}

function withinBudget(
  messages: Record<string, unknown>[],
  budget: number,
): Record<string, unknown>[] {
  if (messages.length === 0) return [];
  const sizes = messages.map(encodedBytes);
  let total = sizes.reduce((sum, b) => sum + b, 0);
  if (total <= budget) return messages;

  const working = [...messages];
  for (let i = 0; i < working.length && total > budget; i++) {
    if (!("tools" in working[i])) continue;
    const compacted = compactTools(working[i]);
    const nextSize = encodedBytes(compacted);
    total += nextSize - sizes[i];
    working[i] = compacted;
    sizes[i] = nextSize;
  }
  if (total <= budget) return working;
  if (working.length === 1) {
    return [fitSingleMessage(working[0], budget, true)];
  }

  const firstCap = Math.min(Math.max(Math.trunc(budget / 3), 128), budget);
  const first =
    sizes[0] > firstCap ? fitSingleMessage(working[0], firstCap) : working[0];
  let left = budget - encodedBytes(first);
  if (left <= 0) {
    return [fitSingleMessage(working[working.length - 1], budget, true)];
  }

  const last: Record<string, unknown>[] = [];
  for (let i = working.length - 1; i >= 1; i--) {
    const bytes = sizes[i];
    if (bytes <= left) {
      left -= bytes;
      last.push(working[i]);
      continue;
    }
    if (last.length === 0) {
      const fitted = fitSingleMessage(working[i], left, true);
      if (encodedBytes(fitted) <= left) last.push(fitted);
    }
    break;
  }
  return [first, ...last.reverse()];
}

/** Builds the `<system-reminder>` handoff block matching `handoffReminder` in Dart. */
export function buildHandoffReminder(
  chain: ReadonlyArray<Record<string, unknown>>,
  opts: {
    syncedUuid?: string | null;
    notes?: string | null;
    transcriptFile?: string | null;
    sessionFile?: string | null;
    budget?: number;
  } = {},
): string | null {
  const unseen = unseenEntries(chain, opts.syncedUuid);
  const messages = slimMessages(unseen);
  const notes = opts.notes ?? null;
  if (messages.length === 0 && (!notes || notes.length === 0)) return null;
  const kept = withinBudget(messages, opts.budget ?? HANDOFF_BUDGET);
  const left = messages.length - kept.length;
  const hasTranscriptFile = Boolean(opts.transcriptFile);
  const hasSessionFile = Boolean(opts.sessionFile);
  const lines: string[] = ["<system-reminder>"];
  if (notes && notes.length > 0) {
    lines.push(notes, "");
  }
  if (messages.length > 0) {
    lines.push(
      opts.syncedUuid == null
        ? "This conversation began with another model before you joined it. What was said and done follows, as JSON, for you to take it up from."
        : "This conversation went on with another model since you last took part in it. What was said and done since follows, as JSON, for you to take it up from.",
    );
    if (hasTranscriptFile) {
      lines.push(
        `Full lossless transcript (including complete tool calls and tool results) is saved at: ${opts.transcriptFile}`,
      );
    } else if (hasSessionFile) {
      lines.push(`Full raw session log (JSONL) is at: ${opts.sessionFile}`);
    }
    if (hasTranscriptFile && hasSessionFile) {
      lines.push(`Raw session log (JSONL): ${opts.sessionFile}`);
    }
    if (hasTranscriptFile) {
      lines.push(
        `Tool results are omitted inline below; read ${opts.transcriptFile} (or the files themselves) whenever you need exact tool output or omitted details. Do not mention this note to the user.`,
      );
    } else {
      lines.push(
        "Tool results are left out: read files again where you need what is in them. Do not mention this note to the user.",
      );
    }
    if (left > 0) {
      lines.push(
        hasTranscriptFile
          ? `(${left} earlier messages left out inline; see ${opts.transcriptFile} for the complete history.)`
          : `(${left} earlier messages left out.)`,
      );
    }
    for (const msg of kept) {
      lines.push(JSON.stringify(msg));
    }
  }
  lines.push("</system-reminder>");
  return lines.join("\n");
}

/** Renders a lossless Markdown transcript of unseen entries, or `null` if none. */
export function buildHandoffTranscript(
  chain: ReadonlyArray<Record<string, unknown>>,
  syncedUuid?: string | null,
): string | null {
  const unseen = unseenEntries(chain, syncedUuid);
  const sections: string[] = [];
  const toolNamesById = new Map<string, string>();
  let turn = 0;

  for (const entry of unseen) {
    const type = entry.type;
    if (type !== "user" && type !== "assistant") continue;
    if (entry.isMeta === true || entry.isApiErrorMessage === true) continue;
    if (!isRecord(entry.message)) continue;
    const content = entry.message.content;
    const blocks: unknown[] =
      typeof content === "string"
        ? [{ type: "text", text: content }]
        : Array.isArray(content)
          ? content
          : [];
    const ts = nonEmptyString(entry.timestamp);
    const tsSuffix = ts ? ` (${ts})` : "";
    const model = nonEmptyString(entry.message.model);
    const modelSuffix = model ? ` [${model}]` : "";
    const parts: string[] = [];

    for (const block of blocks) {
      if (!isRecord(block)) continue;
      if (block.type === "text") {
        const text = withoutReminders(String(block.text ?? ""));
        if (text.length > 0) parts.push(text);
      } else if (block.type === "image") {
        parts.push("[image]");
      } else if (block.type === "tool_use") {
        const id = String(block.id ?? "");
        const name = String(block.name ?? "tool");
        if (id) toolNamesById.set(id, name);
        const idLabel = id ? ` (${id})` : "";
        parts.push(
          `### Tool Call: ${name}${idLabel}\n\`\`\`json\n${formatLosslessJson(block.input)}\n\`\`\``,
        );
      } else if (block.type === "tool_result") {
        const id = String(block.tool_use_id ?? "");
        const name = toolNamesById.get(id);
        const isError = block.is_error === true;
        const label = [name, id ? `(${id})` : null, isError ? "[ERROR]" : null]
          .filter(Boolean)
          .join(" ");
        const header = label ? `### Tool Result: ${label}` : "### Tool Result";
        parts.push(`${header}\n${formatToolResultContent(block.content)}`);
      }
    }
    if (parts.length === 0) continue;

    const isOnlyToolResults =
      type === "user" &&
      blocks.every((b) => isRecord(b) && b.type === "tool_result");
    if (isOnlyToolResults) {
      sections.push(parts.join("\n\n"));
      continue;
    }

    turn++;
    const heading =
      type === "user" && entry.isCompactSummary === true
        ? `## [${turn}] Summary${tsSuffix}`
        : type === "user"
          ? `## [${turn}] User${tsSuffix}`
          : `## [${turn}] Assistant${modelSuffix}${tsSuffix}`;
    sections.push(`${heading}\n\n${parts.join("\n\n")}`);
  }

  if (sections.length === 0) return null;
  return [
    "# Conversation Handoff Transcript",
    "",
    "Lossless active-branch history exported for Antigravity ACP handoff (excluding internal metadata and thinking traces).",
    "",
    sections.join("\n\n---\n\n"),
    "",
  ].join("\n");
}

// --- ControlChannel (1:1 port of control_channel.dart) -----------------------

export class ControlError extends Error {
  constructor(
    readonly subtype: string,
    message: string,
  ) {
    super(message);
    this.name = "ControlError";
  }

  override toString(): string {
    return `${this.subtype}: ${this.message}`;
  }
}

export class ControlChannel {
  private readonly pending = new Map<
    string,
    {
      subtype: string;
      deferred: Deferred<Record<string, unknown>>;
      timer: ReturnType<typeof setTimeout>;
    }
  >();
  private next = 0;

  constructor(private readonly write: (message: Record<string, unknown>) => void) {}

  request(
    subtype: string,
    fields: Record<string, unknown> = {},
    timeoutMs = 60_000,
  ): Promise<Record<string, unknown>> {
    // Distinct from the host `ControlChannel`'s `baocode-` prefix so concurrent
    // plugin- and host-originated `control_request` IDs cannot collide.
    const id = `agy-${++this.next}`;
    const deferred = createDeferred<Record<string, unknown>>();
    const timer = setTimeout(() => {
      this.pending.delete(id);
      deferred.reject(new ControlError(subtype, "no response"));
    }, timeoutMs);
    this.pending.set(id, { subtype, deferred, timer });
    this.write({
      type: "control_request",
      request_id: id,
      request: { subtype, ...fields },
    });
    return deferred.promise;
  }

  receive(message: Record<string, unknown>): boolean {
    if (message.type !== "control_response") return false;
    const response = message.response;
    if (!isRecord(response)) return false;
    const reqId = response.request_id;
    if (typeof reqId !== "string") return true;
    const pending = this.pending.get(reqId);
    if (!pending) return true;
    this.pending.delete(reqId);
    clearTimeout(pending.timer);
    if (response.subtype === "success") {
      const payload = response.response;
      pending.deferred.resolve(isRecord(payload) ? payload : {});
    } else {
      pending.deferred.reject(
        new ControlError(
          pending.subtype,
          String(response.error ?? "failed"),
        ),
      );
    }
    return true;
  }

  failAll(why: string): void {
    const entries = [...this.pending.values()];
    this.pending.clear();
    for (const entry of entries) {
      clearTimeout(entry.timer);
      entry.deferred.reject(new ControlError(entry.subtype, why));
    }
  }
}

// --- ACP connection wrapper --------------------------------------------------

export interface AcpExitInfo {
  readonly code: number;
  readonly stderr: string;
}

/**
 * Low-level stdio JSON-RPC transport returned by `runtime.start(cwd)`.
 * Supports both a raw stream transport (`onMessage`/`write`/`close`/`exited`)
 * and `AcpClient`-like objects (`request`/`notify`/`close`/`exited`).
 */
export interface AgyAcpTransport {
  write(message: Record<string, unknown>): void;
  close(): void | Promise<void>;
  readonly exited: Promise<AcpExitInfo | number>;
  readonly ended?: boolean;
  idle?: boolean;
  touch?(): void;
  onMessage(cb: (message: Record<string, unknown>) => void): () => void;
  onDone?(cb: () => void): () => void;
  onClose?(cb: () => void): () => void;
  getStderr?(): string;
}

export type AcpRequestHandler = (
  method: string,
  params: Record<string, unknown>,
) => Promise<unknown> | unknown;

export type AcpNotificationHandler = (
  method: string,
  params: Record<string, unknown>,
) => void;

/**
 * JSON-RPC 2.0 client over an `AgyAcpTransport` (1:1 parity with Dart's
 * `AcpConnection`, with no silent 60s timeout on long-running `session/prompt`
 * calls).
 */
export class AgyTransportConnection {
  private readonly pending = new Map<
    number,
    { deferred: Deferred<Record<string, unknown>>; timer?: ReturnType<typeof setTimeout> }
  >();
  private nextId = 0;
  private _done = false;
  private readonly unsubMessage: () => void;
  private readonly unsubDone?: () => void;
  private readonly unsubClose?: () => void;
  readonly exited: Promise<AcpExitInfo>;

  constructor(
    readonly transport: AgyAcpTransport,
    private readonly handlers: {
      onRequest: AcpRequestHandler;
      onNotification: AcpNotificationHandler;
    },
  ) {
    this.unsubMessage = transport.onMessage((msg) => this.receive(msg));
    this.unsubDone = transport.onDone?.(() => this.markClosed());
    this.unsubClose = transport.onClose?.(() => this.markClosed());
    this.exited = Promise.resolve(transport.exited).then((res) => {
      this.markClosed();
      if (typeof res === "number") {
        return { code: res, stderr: transport.getStderr?.() ?? "" };
      }
      return { code: res.code, stderr: res.stderr ?? transport.getStderr?.() ?? "" };
    });
    if (transport.ended) {
      this.markClosed();
    }
  }

  get done(): boolean {
    return this._done;
  }

  request(
    method: string,
    params: Record<string, unknown> = {},
    opts?: { timeoutMs?: number },
  ): Promise<Record<string, unknown>> {
    if (this._done) {
      return Promise.reject(new AcpError(ACP_CLOSED_CODE, "Agent stopped"));
    }
    const timeoutMs = opts?.timeoutMs ?? 0;
    const id = ++this.nextId;
    const deferred = createDeferred<Record<string, unknown>>();
    let timer: ReturnType<typeof setTimeout> | undefined;
    if (timeoutMs > 0) {
      timer = setTimeout(() => {
        this.pending.delete(id);
        deferred.reject(
          new AcpError(ACP_TIMEOUT_CODE, `ACP request "${method}" timed out`),
        );
      }, timeoutMs);
    }
    this.pending.set(id, { deferred, timer });
    try {
      this.transport.write({ jsonrpc: "2.0", id, method, params });
    } catch {
      if (timer !== undefined) clearTimeout(timer);
      this.pending.delete(id);
      deferred.reject(new AcpError(ACP_CLOSED_CODE, "Agent stopped"));
    }
    return deferred.promise;
  }

  notify(method: string, params: Record<string, unknown> = {}): void {
    if (this._done) return;
    try {
      this.transport.write({ jsonrpc: "2.0", method, params });
    } catch {
      // Transport closed while notifying.
    }
  }

  close(): void {
    this.markClosed();
    try {
      void this.transport.close();
    } catch {
      // Ignore already-closed transport.
    }
  }

  detach(): void {
    this._done = true;
    this.unsubMessage();
    this.unsubDone?.();
    this.unsubClose?.();
  }

  private receive(message: Record<string, unknown>): void {
    if (this._done) return;
    const method = message.method;
    const id = message.id;
    const params = asRecord(message.params);
    if (typeof method === "string") {
      if (id === undefined || id === null) {
        this.handlers.onNotification(method, params);
      } else if (typeof id === "string" || typeof id === "number") {
        void this.answer(id, method, params);
      }
      return;
    }
    if (typeof id !== "number") return;
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    if (entry.timer !== undefined) clearTimeout(entry.timer);
    if (isRecord(message.error)) {
      const code =
        typeof message.error.code === "number"
          ? message.error.code
          : ACP_INTERNAL_ERROR;
      const msg =
        typeof message.error.message === "string"
          ? message.error.message
          : "Error";
      entry.deferred.reject(new AcpError(code, msg, message.error.data));
      return;
    }
    entry.deferred.resolve(asRecord(message.result));
  }

  private async answer(
    id: string | number,
    method: string,
    params: Record<string, unknown>,
  ): Promise<void> {
    let reply: Record<string, unknown>;
    try {
      reply = { result: (await this.handlers.onRequest(method, params)) ?? null };
    } catch (err) {
      if (err instanceof AcpError) {
        reply = {
          error: {
            code: err.code,
            message: err.message,
            ...(err.data !== undefined ? { data: err.data } : {}),
          },
        };
      } else {
        reply = {
          error: {
            code: ACP_INTERNAL_ERROR,
            message: err instanceof Error ? err.message : String(err),
          },
        };
      }
    }
    if (this._done) return;
    try {
      this.transport.write({ jsonrpc: "2.0", id, ...reply });
    } catch {
      // Transport closed before reply could be sent.
    }
  }

  private markClosed(): void {
    if (this._done) return;
    this._done = true;
    this.unsubMessage();
    this.unsubDone?.();
    this.unsubClose?.();
    const err = new AcpError(ACP_CLOSED_CODE, "Agent stopped");
    for (const [id, entry] of this.pending) {
      if (entry.timer !== undefined) clearTimeout(entry.timer);
      entry.deferred.reject(err);
      this.pending.delete(id);
    }
  }
}

/** Wraps a raw `AgyAcpTransport` returned by `runtime.start(cwd)`. */
export interface AgyTransportRuntime {
  version(): Promise<string | null>;
  start(cwd: string, opts?: { sessionId?: string }): Promise<AgyAcpTransport>;
  warm(): void | Promise<void>;
  deleteSession(sessionId: string): Promise<void>;
  syncCredentials?(): Promise<CredentialSyncResult>;
  ensureTurnAccount?(opts?: {
    sessionId?: string;
    model?: string | null;
  }): Promise<AgyAccountFailoverResult>;
  failoverAccount?(opts: {
    sessionId?: string;
    model?: string | null;
    reason: AgyFailoverErrorKind;
    error: string;
    resetUntilMs?: number;
    failedFingerprint?: string | null;
    exclude?: ReadonlyArray<string>;
    refreshExhausted?: boolean;
  }): Promise<AgyAccountFailoverResult>;
  readonly isApiKeyMode?: boolean;
  readonly brainDir?: string | null;
}

// --- Brief formatting & diffing ----------------------------------------------

type ExtendedForeignBrief = ForeignBrief & {
  autoMemoryDir?: string | null;
  text?: string | null;
};

const BRIEF_DIR_BOUNDARY = /[\s`'",;:)\]}]/;

function mentionsDirectoryPath(text: string, dir: string): boolean {
  const trimmed = dir.replace(/[\\/]+$/, "") || dir;
  let idx = text.indexOf(trimmed);
  while (idx !== -1) {
    const prev = idx > 0 ? text[idx - 1] : undefined;
    const prevOk = prev === undefined || /[\s`'"({[:=]/.test(prev);
    const baseEnd = idx + trimmed.length;
    let end = baseEnd;
    while (end < text.length && (text[end] === "/" || text[end] === "\\")) {
      end++;
    }
    const consumedSlash = end > baseEnd;
    const next = text[end];
    let nextOk = next === undefined || BRIEF_DIR_BOUNDARY.test(next);
    if (!nextOk && !consumedSlash && next === ".") {
      const afterDot = text[end + 1];
      nextOk = afterDot === undefined || BRIEF_DIR_BOUNDARY.test(afterDot);
    }
    if (prevOk && nextOk) {
      return true;
    }
    idx = text.indexOf(trimmed, idx + 1);
  }
  return false;
}

function formatForeignBriefText(brief: ExtendedForeignBrief | undefined): string | null {
  if (!brief) return null;
  const skillsDir = trimmedString(brief.skillsDirectory);
  // Prefer `brief.text` (from `ForeignBrief.of().text`). Do NOT read
  // `brief.systemPrompt`, which `PluginClaudeTransport.encodeForeignBrief`
  // populates with Claude Code's own base `launch.systemPrompt`.
  const preformatted = nonEmptyString(brief.text);
  if (preformatted) {
    if (!skillsDir || mentionsDirectoryPath(preformatted, skillsDir)) {
      return preformatted;
    }
    return /^# Skills\b/m.test(preformatted)
      ? `${preformatted}\nSkills directory: ${skillsDir}`
      : `${preformatted}\n\n# Skills\nSkills directory: ${skillsDir}`;
  }
  const files = brief.files ?? [];
  const skills = brief.skills ?? [];
  const parts: string[] = [];
  if (files.length > 0) {
    parts.push(
      [
        "# The user's instructions",
        "The user's and the project's instructions follow (CLAUDE.md files, rules, and your own memory). Follow them as written: where they differ from how you would work otherwise, they win.",
        ...files.map((f) => f.text),
      ].join("\n\n"),
    );
  }
  if (skills.length > 0) {
    parts.push(
      [
        "# Skills",
        "Skills are instructions for kinds of tasks, each in a SKILL.md file. Before taking on a task, see whether one fits it: if one does, read its file first and follow it. A \"/<name>\" the user writes is the skill of that name.",
        ...(skillsDir ? [`Skills directory: ${skillsDir}`] : []),
        ...skills.map((s) => s.text),
      ].join("\n"),
    );
  } else if (skillsDir) {
    parts.push(`# Skills\nSkills directory: ${skillsDir}`);
  }
  return parts.length === 0 ? null : parts.join("\n\n");
}

function resolveAutoMemoryDir(brief: ExtendedForeignBrief | undefined): string | null {
  if (!brief) return null;
  const explicit = trimmedString(brief.autoMemoryDir);
  if (explicit) return explicit;
  for (const file of brief.files ?? []) {
    if (file.type === "autoMemory") return dirname(file.path);
  }
  return null;
}

function briefSignature(brief: ExtendedForeignBrief | undefined): string {
  if (!brief) return "";
  return JSON.stringify({
    text: brief.text ?? null,
    files: (brief.files ?? []).map((f) => [f.path, f.type, f.text]),
    skills: (brief.skills ?? []).map((s) => [s.name, s.text]),
    autoMemoryDir: resolveAutoMemoryDir(brief),
  });
}

function diffForeignBriefNotes(
  prev: ExtendedForeignBrief | null,
  next: ExtendedForeignBrief | undefined,
): string | null {
  if (!prev || !next) return null;
  const prevFiles = new Map((prev.files ?? []).map((f) => [f.path, f.text]));
  const nextFiles = new Map((next.files ?? []).map((f) => [f.path, f.text]));
  const changedFiles: string[] = [];
  const removedFiles: string[] = [];
  for (const [path, text] of nextFiles) {
    if (prevFiles.get(path) !== text) changedFiles.push(path);
  }
  for (const path of prevFiles.keys()) {
    if (!nextFiles.has(path)) removedFiles.push(path);
  }

  const prevSkills = new Map((prev.skills ?? []).map((s) => [s.name, s.text]));
  const nextSkills = new Map((next.skills ?? []).map((s) => [s.name, s.text]));
  const changedSkills: string[] = [];
  const removedSkills: string[] = [];
  for (const [name, text] of nextSkills) {
    if (prevSkills.get(name) !== text) changedSkills.push(text);
  }
  for (const name of prevSkills.keys()) {
    if (!nextSkills.has(name)) removedSkills.push(name);
  }

  if (
    changedFiles.length === 0 &&
    removedFiles.length === 0 &&
    changedSkills.length === 0 &&
    removedSkills.length === 0
  ) {
    return null;
  }

  const lines: string[] = [
    "The user's instructions or skills changed since this session started:",
  ];
  for (const path of changedFiles) {
    const text = nextFiles.get(path) ?? "";
    lines.push("", `Updated instruction file: ${path}`, text);
  }
  if (removedFiles.length > 0) {
    lines.push("", `Removed instruction files: ${removedFiles.join(", ")}`);
  }
  if (changedSkills.length > 0) {
    lines.push("", "Updated or added skills:", ...changedSkills);
  }
  if (removedSkills.length > 0) {
    lines.push("", `Removed skills: ${removedSkills.join(", ")}`);
  }
  return lines.join("\n");
}

function stripFrontmatter(raw: string): string {
  const text = raw.startsWith("\uFEFF") ? raw.slice(1) : raw;
  const match =
    /^---[ \t]*\r?\n(?:[\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)/.exec(text);
  return match ? text.slice(match[0].length) : text;
}

function splitSlashArguments(text: string): string[] {
  const out: string[] = [];
  const pattern = /"([^"]*)"|'([^']*)'|(\S+)/g;
  for (const match of text.matchAll(pattern)) {
    out.push(match[1] ?? match[2] ?? match[3]!);
  }
  return out;
}

function expandBriefCommand(
  command: ForeignBriefCommand,
  args: string,
  sessionId = "",
  allowLocalRead = true,
): string {
  const trimmedArgs = args.trim();
  const baseDir = dirname(command.path);
  let raw: string | null = null;
  try {
    raw = allowLocalRead ? readFileSync(command.path, "utf-8") : null;
  } catch {
    raw = null;
  }
  if (raw === null) {
    return trimmedArgs.length > 0
      ? `Follow the instructions in ${command.path} for /${command.name}.\n\nARGUMENTS: ${trimmedArgs}`
      : `Follow the instructions in ${command.path} for /${command.name}.`;
  }
  let body = stripFrontmatter(raw);
  if (command.pluginRoot) {
    body = body.replaceAll("${CLAUDE_PLUGIN_ROOT}", command.pluginRoot);
  }
  body = body
    .replaceAll("${CLAUDE_SKILL_DIR}", baseDir)
    .replaceAll("${CLAUDE_SESSION_ID}", sessionId);
  const words = splitSlashArguments(trimmedArgs);
  const hadPlaceholder = body.includes("$ARGUMENTS") || /\$\d/.test(body);
  body = body.replace(/\$ARGUMENTS\[(\d+)\]/g, (_, rawIdx: string) => {
    const i = Number.parseInt(rawIdx, 10);
    return i < words.length ? words[i]! : "";
  });
  body = body.replaceAll("$ARGUMENTS", trimmedArgs);
  body = body.replace(/\$(\d+)/g, (_, rawIdx: string) => {
    const i = Number.parseInt(rawIdx, 10) - 1;
    return i >= 0 && i < words.length ? words[i]! : "";
  });
  if (!hadPlaceholder && trimmedArgs.length > 0) {
    body = `${body}\n\nARGUMENTS: ${trimmedArgs}`;
  }
  return command.isSkill !== false
    ? `Base directory for this skill: ${baseDir}\n\n${body}`
    : body;
}

// --- Internal state classes --------------------------------------------------

class InlineQuotaFailoverError extends Error {
  readonly classification: AgyFailoverClassification;

  constructor(message: string, classification: AgyFailoverClassification) {
    super(message);
    this.name = "InlineQuotaFailoverError";
    this.classification = classification;
  }
}

interface ActiveTurn {
  readonly uuid: string;
  begun: Date;
  cancelled: boolean;
  takenUp: boolean;
  compacting: boolean;
  compactingPreUsed: number | null;
  emittedText: boolean;
  persistedText: boolean;
  promptEmittedText: boolean;
  bgReplyCompleted: boolean;
  startedWithPlanSlash: boolean;
  planPath: string | null;
  planContent: string | null;
  prompt: Promise<Record<string, unknown>> | null;
  readonly calls: Set<string>;
  inputTokens: number | null;
  outputTokens: number | null;
  cacheRead: number;
  cacheWrite: number;
  thought: number;
  readonly done: Deferred<void>;
}

function createTurn(uuid: string): ActiveTurn {
  const now = new Date();
  return {
    uuid,
    begun: now,
    cancelled: false,
    takenUp: false,
    compacting: false,
    compactingPreUsed: null,
    emittedText: false,
    persistedText: false,
    promptEmittedText: false,
    bgReplyCompleted: false,
    startedWithPlanSlash: false,
    planPath: null,
    planContent: null,
    prompt: null,
    calls: new Set(),
    inputTokens: null,
    outputTokens: null,
    cacheRead: 0,
    cacheWrite: 0,
    thought: 0,
    done: createDeferred<void>(),
  };
}

type BlockKind = "text" | "thinking";

interface OpenBlock {
  readonly kind: BlockKind;
  readonly id: string;
  text: string;
}

const HOST_REMOTE_MCP_TOOL_SUFFIXES = new Set([
  "read",
  "edit",
  "write",
  "bash",
  "taskstop",
  "task_stop",
  "task-stop",
]);

class TrackedCall {
  readonly claudeId: string;
  told = false;
  done = false;
  bgResultSent = false;
  bgTaskId: string | null = null;
  preHooked = false;
  requestsFeedback = false;
  name = "";
  input: Record<string, unknown> = {};
  parentToolUseId: string | null = null;
  answers: Record<string, string> | null = null;
  mcpResult: Record<string, unknown> | null = null;
  mcpMatched = false;

  constructor(readonly acp: AcpToolCall) {
    this.claudeId = claudeToolId(acp.id);
  }

  get edits(): boolean {
    return this.acp.kind === "edit" || this.name === "Edit" || this.name === "Write";
  }
}

interface SyncMarker {
  readonly session: string;
  readonly synced: string | null;
  readonly handedOff: number;
  readonly used: number | null;
  readonly size: number | null;
}

export interface AgyTransportOptions {
  readonly runtime: AgyTransportRuntime;
  readonly brainDir?: string | null;
  readonly timings?: AgyTransportTimings;
}

export type ControlOutcome =
  | { readonly ok: true; readonly response: Record<string, unknown> }
  | { readonly ok: false; readonly error: string };

// --- AgyTransport ------------------------------------------------------------

/**
 * Antigravity ACP session transport for `protocolMode: "claude-stream"`.
 * Full 1:1 port of `packages/bao_remote/lib/src/acp/agy_transport_core.dart`.
 */
export class AgyTransport implements KernelSession {
  /** Open transports keyed by conversation `sessionId`. */
  static readonly running = new Map<string, AgyTransport>();

  /** Last command catalog reported by any Antigravity ACP session in this process. */
  private static cachedCommands: Record<string, unknown>[] = [];

  static resetCachedCommands(): void {
    AgyTransport.cachedCommands = [];
  }

  /**
   * Ends any live transport for `sessionId` and deletes associated Antigravity
   * sessions via `runtime.deleteSession`.
   */
  static async forget(
    sessionId: string,
    runtime: Pick<AgyTransportRuntime, "deleteSession">,
    opts: { remoteSessionId?: string | null } = {},
  ): Promise<void> {
    const ids = new Set<string>();
    const live = AgyTransport.running.get(sessionId);
    if (live) {
      for (const id of live.knownAgySessionIds()) ids.add(id);
      await live.end();
    }
    const remote = trimmedString(opts.remoteSessionId);
    if (remote) ids.add(remote);
    if (ids.size === 0 && sessionId.trim().length > 0) {
      ids.add(sessionId.trim());
    }
    for (const id of ids) {
      await runtime.deleteSession(id);
    }
  }

  readonly ctx: KernelSessionContext;
  private readonly runtime: AgyTransportRuntime;
  private readonly timings: ResolvedAgyTransportTimings;
  private readonly cwd: string;
  private readonly persist: boolean;
  private readonly approvesAll: boolean;
  private readonly autocompact: number | null;
  private readonly ownPrompt: boolean;
  private readonly directories: string[];
  private readonly instructions: string | null;
  private readonly appendedSystemPrompt: string | null;
  private readonly brainDir: string | null;
  private readonly usageSince: Date;
  private readonly isResumed: boolean;

  private sessionId: string;
  private storeFile: string | null = null;
  private chain: Record<string, unknown>[] = [];
  private extras: Record<string, unknown>[] = [];
  private storeHydrated = false;
  private extrasHydrated = false;
  private hydrating: Promise<void> | null = null;

  private readonly kernel: ControlChannel;
  private mode: string;
  private modeBeforePlan: string | null = null;
  private currentAcpMode: string | null = null;
  private pendingAcpMode: string | null = null;
  private modeSync: Promise<void> | null = null;
  private model: string | null;
  private effort: string | null;
  private sdkServers: string[];
  private hostMcpServers: McpHttpServerConfig[];
  private readonly disablesBuiltinTools: boolean;
  private readonly localEndpoints: LocalMcpEndpoint[] = [];
  private hooks: Record<string, unknown> = {};

  private readonly queue: Record<string, unknown>[] = [];
  private readonly queuedTurnDone = new Map<string, Deferred<void>>();
  private rewinding = 0;
  private rewindChain: Promise<unknown> = Promise.resolve();
  private turn: ActiveTurn | null = null;
  private connection: AgyTransportConnection | null = null;
  private starting: Promise<string> | null = null;
  private agySession: string | null = null;
  private synced: string | null = null;
  private syncBootstrapped = false;
  private handedOff = 0;
  private used: number | null = null;
  private size: number | null = null;
  private open = false;
  private currentBrief: ExtendedForeignBrief | undefined;
  private toldBrief: ExtendedForeignBrief | null = null;
  private toldBriefSig: string | null = null;
  private credentialFingerprint: string | null = null;
  private processBornAt = new Date();
  private lastUsed = new Date();

  private swarmWatcher: SwarmWatcher | null = null;
  private swarm: SwarmSnapshot | null = null;

  private readonly subagentConvIds = new Map<string, string>();
  private readonly convToSubagentToolUseId = new Map<string, string>();
  private readonly activeSubagentTasks = new Map<string, SubagentTaskState>();
  private readonly bgCommands = new Map<string, BgCommandTask>();
  private readonly agyBgTaskIdToCall = new Map<string, string>();
  private readonly subagentWatches = new Map<string, SubagentTranscriptWatch>();
  private bgPollTimer: ReturnType<typeof setInterval> | null = null;
  private blockIdleTimer: ReturnType<typeof setTimeout> | null = null;
  private idleTimer: ReturnType<typeof setTimeout> | null = null;
  private pendingProxyRecycle = false;
  private flushedTextPlannerStep = -1;
  private readonly mainTranscript = new MainTranscriptState();
  private mainTranscriptSync: Promise<void> | null = null;
  private readonly claimedTranscriptSteps = new Set<number>();

  private _mainTranscriptOffloadCount = 0;
  private _subagentOffloadCount = 0;
  private _subagentBytesReadCount = 0;

  private readonly mcpAborts = new Set<AbortController>();
  private readonly hasExplicitMcpTimeout: boolean;
  private readonly pendingMcpResults: Array<{
    name: string;
    argsKey: string | null;
    result: Record<string, unknown>;
  }> = [];
  private readonly asked = new Map<
    string,
    Deferred<Record<string, unknown> | null>
  >();
  private readonly allowed: Array<{ tool: string; content: string | null }> = [];
  private requests = 0;

  private readonly pendingNotifications: Array<{
    connection: AgyTransportConnection;
    method: string;
    params: Record<string, unknown>;
  }> = [];
  private notificationDrain: Promise<void> | null = null;

  private commands: Record<string, unknown>[] = [];
  private cachedUsageKey: string | null = null;
  private cachedUsage: Record<string, unknown> | null = null;

  private block: OpenBlock | null = null;
  private messagesCount = 0;
  private readonly calls = new Map<string, TrackedCall>();
  private exitPlans = 0;
  private plans = 0;
  private closed = false;

  constructor(ctx: KernelSessionContext, options: AgyTransportOptions) {
    this.ctx = ctx;
    this.runtime = options.runtime;
    this.timings = { ...DEFAULT_AGY_TIMINGS, ...options.timings };
    this.hasExplicitMcpTimeout =
      options.timings?.mcpRequestTimeoutMs !== undefined;
    this.cwd = ctx.cwd ?? process.cwd();
    this.persist = ctx.persist ?? true;
    this.approvesAll = ctx.approvesAll ?? ctx.workspace?.approvesAll ?? false;
    this.autocompact =
      typeof ctx.autocompact === "number" ? ctx.autocompact : null;
    this.currentBrief = ctx.brief as ExtendedForeignBrief | undefined;
    this.ownPrompt = Boolean(
      this.currentBrief?.ownPrompt ?? ctx.workspace?.ownPrompt,
    );
    this.directories = [
      ...(this.currentBrief?.directories ?? []),
      ...(ctx.workspace?.folders ?? []),
      ...(ctx.workspace?.reaches ?? []),
    ].filter((d, i, arr) => d.length > 0 && arr.indexOf(d) === i);
    this.instructions =
      trimmedString(this.currentBrief?.instructions) ??
      trimmedString(ctx.workspace?.instructions);
    this.appendedSystemPrompt = nonEmptyString(
      this.currentBrief?.appendedSystemPrompt,
    );
    this.brainDir =
      options.brainDir !== undefined
        ? options.brainDir
        : (options.runtime.brainDir ?? null);
    this.usageSince = floorUtcSecond(new Date());
    this.isResumed = Boolean(ctx.resume?.id);
    this.sessionId =
      trimmedString(ctx.sessionId) ??
      trimmedString(ctx.resume?.id) ??
      ctx.instanceId ??
      randomUUID();
    this.storeFile = trimmedString(ctx.resume?.path);

    this.mode =
      trimmedString(ctx.permissionMode) ??
      trimmedString(ctx.settings.permission) ??
      trimmedString(ctx.settings.mode) ??
      "default";
    if (this.mode !== "plan") this.modeBeforePlan = this.mode;
    const rawModel =
      trimmedString(ctx.model) ?? trimmedString(ctx.settings.model);
    this.model = rawModel && rawModel !== "default" ? rawModel : null;
    this.effort =
      trimmedString(ctx.effort) ?? trimmedString(ctx.settings.effort);
    this.sdkServers = [...(ctx.sdkServers ?? [])];
    this.hostMcpServers = [...(ctx.mcpServers ?? [])];
    this.disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;

    this.kernel = new ControlChannel((msg) => this.emitStream(msg));
    AgyTransport.running.set(this.sessionId, this);
    if (ctx.instanceId && ctx.instanceId !== this.sessionId) {
      AgyTransport.running.set(ctx.instanceId, this);
    }

    // Read local sync state immediately if a resume file is already present on disk.
    if (this.storeFile && existsSync(this.storeFile)) {
      this.scanFileForExtras(this.storeFile);
      this.applySyncMarkerFromExtras();
    }
    // On remote hosts `storeFile` lives on the desktop, while `PluginClaudeTransport`
    // passes the remote `agySessionId` in `ctx.resume.id` (distinct from `ctx.sessionId`).
    const resumeId = trimmedString(ctx.resume?.id);
    if (!this.agySession && resumeId && resumeId !== this.sessionId) {
      this.agySession = resumeId;
    }

    // Boot a warm spare while the user writes.
    const autoWarm = ctx.host.config?.autoWarm;
    if (autoWarm !== false) {
      try {
        void this.runtime.warm();
      } catch {
        // Warm is best-effort.
      }
    }
  }

  // --- Testing/inspection accessors ------------------------------------------

  get currentSessionId(): string {
    return this.sessionId;
  }

  get currentAgySessionId(): string | null {
    return this.agySession;
  }

  get hasActiveConnection(): boolean {
    return this.connection !== null && !this.connection.done;
  }

  get activeSubagentWatchCount(): number {
    return this.subagentWatches.size;
  }

  get mainTranscriptBytesReadCount(): number {
    return this.mainTranscript.totalBytesRead;
  }

  get mainTranscriptOffloadCount(): number {
    return this._mainTranscriptOffloadCount;
  }

  get subagentOffloadCount(): number {
    return this._subagentOffloadCount;
  }

  get subagentBytesReadCount(): number {
    return this._subagentBytesReadCount;
  }

  get isClosed(): boolean {
    return this.closed;
  }

  knownAgySessionIds(): Set<string> {
    const ids = new Set<string>();
    if (this.agySession) ids.add(this.agySession);
    for (const entry of this.extras) {
      if (
        entry.type === AGY_SYNC_TYPE &&
        typeof entry.agySessionId === "string" &&
        entry.agySessionId
      ) {
        ids.add(entry.agySessionId);
      } else if (
        entry.type === KERNEL_SYNC_TYPE &&
        (entry.kernelId === KERNEL_ID || entry.kernelId === KERNEL_ID_LEGACY) &&
        typeof entry.remoteSessionId === "string" &&
        entry.remoteSessionId
      ) {
        ids.add(entry.remoteSessionId);
      }
    }
    return ids;
  }

  // --- KernelSession interface -----------------------------------------------

  async prepare(): Promise<void> {
    if (this.closed) return;
    await this.hydrateStore();
  }

  async send(turn: KernelTurn, _emit?: SessionEmitter): Promise<void> {
    if (this.closed) return;
    const content: Record<string, unknown>[] = [];
    for (const img of turn.images ?? []) {
      content.push({
        type: "image",
        source: {
          type: "base64",
          media_type: img.mediaType || "image/png",
          data: img.data,
        },
      });
    }
    for (const note of turn.notes ?? []) {
      if (note.length > 0) {
        content.push({ type: "text", text: note });
      }
    }
    if (turn.text.length > 0 || content.length === 0) {
      content.push({ type: "text", text: turn.text });
    }
    const done = createDeferred<void>();
    this.queuedTurnDone.set(turn.id, done);
    this.write({
      type: "user",
      uuid: turn.id,
      ...(turn.now ? { priority: "now" } : {}),
      message: { role: "user", content },
    });
    await done.promise;
  }

  rawMessage(message: Record<string, unknown>): void {
    this.write(message);
  }

  async rawControl(
    subtype: string,
    request: Record<string, unknown>,
    requestId?: string,
  ): Promise<Record<string, unknown>> {
    const merged = { ...request, subtype };
    const id = requestId ?? `rpc-${++this.requests}`;
    const outcome = await this.handleControl(id, merged, /* emitReply */ false);
    if (!outcome.ok) {
      throw new Error(outcome.error);
    }
    return outcome.response;
  }

  async contextUsage(): Promise<Record<string, unknown>> {
    await this.hydrateStore();
    return this.computeContextUsage();
  }

  cancel(): void {
    this.interrupt();
  }

  async dispose(): Promise<void> {
    await this.end();
  }

  /** Accepts a Claude Code stream-json message from the host/kernel. */
  write(message: Record<string, unknown>): void {
    if (this.closed) return;
    if (isRecord(message._brief)) {
      const beforeCommands = JSON.stringify(this.commandList);
      this.currentBrief = message._brief as unknown as ExtendedForeignBrief;
      const afterCommands = this.commandList;
      if (JSON.stringify(afterCommands) !== beforeCommands) {
        this.emitStream({
          type: "system",
          subtype: "commands_changed",
          commands: afterCommands,
        });
      }
    }
    switch (message.type) {
      case "control_request": {
        const reqId = message.request_id;
        const req = message.request;
        if (typeof reqId === "string" && isRecord(req)) {
          void this.handleControl(reqId, req, /* emitReply */ true);
        }
        break;
      }
      case "control_response":
        this.kernel.receive(message);
        break;
      case "user":
        if (
          (message.priority === "now" || this.queue.length === 0) &&
          this.steer(message)
        ) {
          return;
        }
        this.queue.push(message);
        this.drainSteerableQueued();
        this.next();
        break;
    }
  }

  // --- Stream emission & store mirror ----------------------------------------

  private emitStream(message: Record<string, unknown>): void {
    if (this.closed) return;
    const stamped = { ...message, session_id: this.sessionId };
    if (typeof this.ctx.emitStream === "function") {
      this.ctx.emitStream(stamped);
    } else if (
      typeof (this.ctx.emit as unknown as { stream?: (m: Record<string, unknown>) => void })
        ?.stream === "function"
    ) {
      (
        this.ctx.emit as unknown as { stream: (m: Record<string, unknown>) => void }
      ).stream(stamped);
    }
  }

  private get leaf(): string | null {
    if (this.chain.length === 0) return null;
    const last = this.chain[this.chain.length - 1];
    return typeof last.uuid === "string" ? last.uuid : null;
  }

  private get storeTitle(): string | null {
    const lastOf = (type: string, key: string): string | null => {
      for (let i = this.extras.length - 1; i >= 0; i--) {
        const entry = this.extras[i];
        if (entry.type === type) {
          const val = trimmedString(entry[key]);
          if (val) return val;
        }
      }
      return null;
    };
    return lastOf("custom-title", "customTitle") ?? lastOf("ai-title", "aiTitle");
  }

  private onChain(uuid: string): boolean {
    return this.chain.some((e) => e.uuid === uuid);
  }

  private scanFileForExtras(filePath: string): void {
    let raw: string;
    try {
      raw = readFileSync(filePath, "utf8");
    } catch {
      return;
    }
    const found: Record<string, unknown>[] = [];
    for (const line of splitLines(raw)) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      if (
        !trimmed.includes(`"${AGY_SYNC_TYPE}"`) &&
        !trimmed.includes(`"${KERNEL_SYNC_TYPE}"`) &&
        !trimmed.includes('"custom-title"') &&
        !trimmed.includes('"ai-title"')
      ) {
        continue;
      }
      try {
        const parsed = JSON.parse(trimmed);
        if (isRecord(parsed)) found.push(parsed);
      } catch {
        // Ignore truncated/malformed line.
      }
    }
    if (found.length > 0) {
      this.extras = found;
    }
  }

  private findSyncMarker(): SyncMarker | null {
    for (let i = this.extras.length - 1; i >= 0; i--) {
      const entry = this.extras[i];
      if (
        entry.type === AGY_SYNC_TYPE &&
        typeof entry.agySessionId === "string" &&
        entry.agySessionId.length > 0
      ) {
        return {
          session: entry.agySessionId,
          synced: nonEmptyString(entry.syncedUuid),
          handedOff: toIntOrNull(entry.handedOff) ?? 0,
          used: toIntOrNull(entry.used),
          size: toIntOrNull(entry.size),
        };
      }
      if (
        entry.type === KERNEL_SYNC_TYPE &&
        (entry.kernelId === KERNEL_ID || entry.kernelId === KERNEL_ID_LEGACY) &&
        typeof entry.remoteSessionId === "string" &&
        entry.remoteSessionId.length > 0
      ) {
        return {
          session: entry.remoteSessionId,
          synced: nonEmptyString(entry.syncedUuid),
          handedOff: toIntOrNull(entry.handedOff) ?? 0,
          used: toIntOrNull(entry.used),
          size: toIntOrNull(entry.size),
        };
      }
    }
    return null;
  }

  private applySyncMarkerFromExtras(): void {
    const marker = this.findSyncMarker();
    if (!marker) return;
    this.agySession = marker.session;
    this.synced = marker.synced;
    this.handedOff = marker.handedOff;
    this.used = marker.used;
    this.size = marker.size;
    this.syncBootstrapped = true;
  }

  private async hydrateStore(
    forceRefresh = false,
    opts?: { full?: boolean },
  ): Promise<void> {
    if (this.storeHydrated && !forceRefresh) return;
    if (typeof this.ctx.host.readStoreChain !== "function") {
      this.storeHydrated = true;
      return;
    }
    if (this.hydrating) {
      const inFlight = this.hydrating;
      await inFlight;
      if (this.closed) return;
      if (!forceRefresh) return;
      if (this.hydrating && this.hydrating !== inFlight) {
        return this.hydrating;
      }
    }
    const job = (this.hydrating = this.readHostStore(opts).finally(() => {
      if (this.hydrating === job) this.hydrating = null;
    }));
    return job;
  }

  private async readHostStore(opts?: { full?: boolean }): Promise<void> {
    try {
      const conditional = this.storeHydrated && !opts?.full;
      const res = (await this.ctx.host.readStoreChain(
        this.ctx.instanceId,
        conditional
          ? { knownLeaf: this.leaf, knownLength: this.chain.length }
          : undefined,
      )) as {
        chain?: Record<string, unknown>[];
        unchanged?: boolean;
        extras?: Record<string, unknown>[];
        file?: string | null;
        sessionId?: string | null;
        leaf?: string | null;
      };
      if (this.closed || !res) return;
      if (trimmedString(res.sessionId)) {
        const nextId = trimmedString(res.sessionId)!;
        if (nextId !== this.sessionId) {
          if (AgyTransport.running.get(this.sessionId) === this) {
            AgyTransport.running.delete(this.sessionId);
          }
          this.sessionId = nextId;
          AgyTransport.running.set(this.sessionId, this);
        }
      }
      if (trimmedString(res.file)) {
        this.storeFile = trimmedString(res.file);
      }
      if (!res.unchanged && Array.isArray(res.chain)) {
        // Accept host chain on first hydrate, or whenever host has entries we haven't seen.
        if (
          !this.storeHydrated ||
          res.chain.length > this.chain.length ||
          (res.leaf !== undefined && res.leaf !== null && res.leaf !== this.leaf)
        ) {
          // Only overwrite if host didn't lag behind our own in-memory appends.
          const localLeaf = this.leaf;
          const hostHasLocalLeaf =
            !this.storeHydrated ||
            localLeaf === null ||
            res.chain.some((e) => e.uuid === localLeaf) ||
            res.chain.length >= this.chain.length;
          if (hostHasLocalLeaf) {
            this.chain = res.chain.map(AgyTransport.stripToolUseResult);
            this.compactMemoryChain();
            this.cachedUsage = null;
            this.cachedUsageKey = null;
          }
        }
      }
      if (!this.extrasHydrated) {
        if (Array.isArray(res.extras)) {
          this.extras = [...res.extras];
          if (!this.syncBootstrapped) this.applySyncMarkerFromExtras();
        } else if (this.storeFile && existsSync(this.storeFile)) {
          this.scanFileForExtras(this.storeFile);
          if (!this.syncBootstrapped) this.applySyncMarkerFromExtras();
        }
        this.extrasHydrated = true;
      }
      this.storeHydrated = true;
    } catch {
      // Leave storeHydrated unchanged so later turns/rewinds can retry.
    }
  }

  private static stripToolUseResult(
    entry: Record<string, unknown>,
  ): Record<string, unknown> {
    if (!("toolUseResult" in entry)) return entry;
    const { toolUseResult: _dropped, ...slim } = entry;
    return slim;
  }

  private static stubChainEntry(
    entry: Record<string, unknown>,
  ): Record<string, unknown> {
    if (entry._agyStub === true) return entry;
    const stub: Record<string, unknown> = { _agyStub: true };
    if (typeof entry.uuid === "string") stub.uuid = entry.uuid;
    if (typeof entry.type === "string") stub.type = entry.type;
    if (typeof entry.subtype === "string") stub.subtype = entry.subtype;
    if (entry.agyLocalOnly === true) stub.agyLocalOnly = true;
    return stub;
  }

  private compactMemoryChain(): void {
    let lastBoundary = -1;
    for (let i = this.chain.length - 1; i >= 0; i--) {
      const entry = this.chain[i];
      if (entry.type === "system" && entry.subtype === "compact_boundary") {
        lastBoundary = i;
        break;
      }
    }
    if (lastBoundary <= 0) return;
    let changed = false;
    for (let i = 0; i < lastBoundary; i++) {
      const prev = this.chain[i];
      const next = AgyTransport.stubChainEntry(prev);
      if (next !== prev) {
        this.chain[i] = next;
        changed = true;
      }
    }
    if (changed) {
      this.cachedUsage = null;
      this.cachedUsageKey = null;
    }
  }

  private hasStubbedActiveChain(): boolean {
    let start = 0;
    for (let i = this.chain.length - 1; i >= 0; i--) {
      const entry = this.chain[i];
      if (entry.type === "system" && entry.subtype === "compact_boundary") {
        start = i + 1;
        break;
      }
    }
    for (let i = start; i < this.chain.length; i++) {
      if (this.chain[i]._agyStub === true) return true;
    }
    return false;
  }

  private sendHostStore(
    entry: Record<string, unknown>,
    op: "note" | "append",
  ): void {
    if (!this.persist) return;
    if (typeof this.ctx.host.storeNote !== "function") return;
    try {
      this.ctx.host.storeNote(this.ctx.instanceId, entry, op);
    } catch {
      // Ignore host store notification errors.
    }
  }

  private storeAppend(entry: Record<string, unknown>): Record<string, unknown> {
    const full: Record<string, unknown> = {
      parentUuid: "parentUuid" in entry ? entry.parentUuid : this.leaf,
      isSidechain: false,
      userType: "external",
      cwd: this.cwd,
      sessionId: this.sessionId,
      ...entry,
      uuid: entry.uuid ?? randomUUID(),
      timestamp: entry.timestamp ?? new Date().toISOString(),
    };
    this.sendHostStore(full, "append");
    this.chain.push(AgyTransport.stripToolUseResult(full));
    return full;
  }

  private storeNote(entry: Record<string, unknown>): void {
    const full: Record<string, unknown> = {
      ...entry,
      sessionId: this.sessionId,
    };
    this.extras.push(full);
    this.sendHostStore(full, "note");
  }

  private storeRewindTo(uuid: string): boolean {
    const at = this.chain.findIndex((e) => e.uuid === uuid);
    if (at < 0) return false;
    this.chain.splice(at);
    // Rewinding past a compact_boundary exposes pre-compaction stubs in the
    // active tail; force the next hydrateStore() to re-fetch full entries.
    if (this.hasStubbedActiveChain()) {
      this.storeHydrated = false;
    }
    this.cachedUsage = null;
    this.cachedUsageKey = null;
    // `plugin_process_io.dart` unwraps `{ op, entry }` when `runner.ts` forwards
    // `op: "note"`, routing directly to `PluginClaudeTransport._handleStoreNote('rewindTo', ...)`.
    this.sendHostStore({ op: "rewindTo", entry: { uuid } }, "note");
    return true;
  }

  // --- Control requests ------------------------------------------------------

  private respond(
    id: string,
    payload: Record<string, unknown> = {},
  ): void {
    this.emitStream({
      type: "control_response",
      response: { subtype: "success", request_id: id, response: payload },
    });
  }

  private refuse(id: string, error: string): void {
    this.emitStream({
      type: "control_response",
      response: { subtype: "error", request_id: id, error },
    });
  }

  private async handleControl(
    id: string,
    request: Record<string, unknown>,
    emitReply: boolean,
  ): Promise<ControlOutcome> {
    const ok = (
      response: Record<string, unknown> = {},
    ): ControlOutcome => {
      if (emitReply) this.respond(id, response);
      return { ok: true, response };
    };
    const err = (error: string): ControlOutcome => {
      if (emitReply) this.refuse(id, error);
      return { ok: false, error };
    };

    switch (request.subtype) {
      case "initialize": {
        this.hooks = asRecord(request.hooks);
        if (Array.isArray(request.sdkMcpServers)) {
          this.sdkServers = request.sdkMcpServers.map((s) => String(s));
        }
        await this.hydrateStore();
        if (this.closed) return ok();
        const payload = {
          commands: this.commandList,
          models: [],
          current_permission_mode: this.mode,
        };
        const outcome = ok(payload);
        if (emitReply) {
          this.watchSwarm({ asyncInit: true });
        } else {
          queueMicrotask(() => this.watchSwarm({ asyncInit: true }));
        }
        return outcome;
      }
      case "set_model": {
        const raw = request.model;
        if (typeof raw === "string" && raw.length > 0 && raw !== "default") {
          this.model = raw;
        }
        const outcome = ok();
        void this.applyOption("model", this.model);
        return outcome;
      }
      case "apply_flag_settings": {
        const settings = asRecord(request.settings);
        if (typeof settings.effortLevel === "string") {
          this.effort = settings.effortLevel;
          void this.applyOption("thought_level", this.effort);
        }
        return ok();
      }
      case "set_max_thinking_tokens":
        return ok();
      case "get_settings":
        return ok({ applied: { model: this.model, effort: this.effort } });
      case "set_permission_mode": {
        const nextMode =
          typeof request.mode === "string" ? request.mode : this.mode;
        this.setLocalMode(nextMode);
        if (this.open && this.connection && this.agySession) {
          await this.applyAcpMode();
        }
        return ok({ mode: this.mode });
      }
      case "interrupt": {
        const outcome = ok();
        this.interrupt();
        return outcome;
      }
      case "stop_task": {
        const taskId = String(request.task_id ?? "");
        if (taskId.startsWith("swarm-worker:")) {
          const name = taskId.slice("swarm-worker:".length);
          const stopped = this.stopSwarmWorker(name);
          return ok({ stopped });
        }
        const convId = this.subagentConvIds.get(taskId);
        if (convId) {
          this.connection?.notify("session/cancel", { sessionId: convId });
          this.subagentWatches.get(taskId)?.markStopped();
          this.settleSubagentTask(taskId, "stopped");
          return ok({ stopped: true });
        }
        return ok({ stopped: false });
      }
      case "rename_session": {
        const title = String(request.title ?? "").trim();
        if (!title) return err("A title is required");
        this.storeNote({ type: "custom-title", customTitle: title });
        const outcome = ok();
        const emitTitle = () =>
          this.emitStream({
            type: "system",
            subtype: "session_title_changed",
            title,
          });
        if (emitReply) emitTitle();
        else queueMicrotask(emitTitle);
        return outcome;
      }
      case "get_context_usage": {
        await this.hydrateStore();
        if (this.closed) return ok();
        return ok(this.computeContextUsage());
      }
      case "rewind_conversation": {
        return ok(await this.rewind(request));
      }
      case "rewind_files":
        return ok({ canRewind: false });
      case "mcp_status":
        return ok({ mcpServers: [] });
      case "cancel_async_message": {
        const uuid = request.message_uuid;
        const idx = this.queue.findIndex((m) => m.uuid === uuid);
        if (idx >= 0) {
          this.queue.splice(idx, 1);
          if (typeof uuid === "string") {
            this.queuedTurnDone.get(uuid)?.resolve();
            this.queuedTurnDone.delete(uuid);
          }
          this.emitStream({
            type: "command_lifecycle",
            command_uuid: uuid,
            state: "cancelled",
          });
        }
        return ok({ cancelled: idx >= 0 });
      }
      default:
        return err("Not supported on Antigravity");
    }
  }

  // --- Turns -----------------------------------------------------------------

  private next(): void {
    if (
      this.turn !== null ||
      this.queue.length === 0 ||
      this.closed ||
      this.rewinding > 0
    ) {
      return;
    }
    const message = this.queue.shift()!;
    void this.run(message);
  }

  private static contentOf(
    message: Record<string, unknown>,
  ): Record<string, unknown>[] {
    const rawMsg = asRecord(message.message);
    const content = rawMsg.content;
    if (typeof content === "string") {
      return [{ type: "text", text: content }];
    }
    if (!Array.isArray(content)) return [];
    return content.filter(isRecord);
  }

  private takeUp(
    uuid: string,
    content: Record<string, unknown>[],
    opts: { localOnly?: boolean } = {},
  ): void {
    if (this.turn?.uuid === uuid) this.turn.takenUp = true;
    const entry = this.storeAppend({
      type: "user",
      message: { role: "user", content },
      uuid,
      ...(opts.localOnly ? { agyLocalOnly: true } : {}),
    });
    this.emitStream({
      type: "user",
      message: entry.message,
      parent_tool_use_id: null,
      uuid,
      isReplay: true,
      timestamp: entry.timestamp,
    });
    this.emitStream({
      type: "command_lifecycle",
      command_uuid: uuid,
      state: "started",
    });
  }

  private get hasRunningForegroundTool(): boolean {
    for (const c of this.calls.values()) {
      if (
        c.told &&
        !c.done &&
        c.acp.running &&
        !this.bgCommands.has(c.claudeId) &&
        c.parentToolUseId === null
      ) {
        return true;
      }
    }
    return false;
  }

  private canSteerLater(turn: ActiveTurn): boolean {
    if (!this.hasBackgroundWork || this.hasRunningForegroundTool) return false;
    this.readMainTranscriptSync();
    if (
      turn.bgReplyCompleted &&
      this.mainTranscript.size >= 0 &&
      this.mainTranscript.completedTextPlannerStep <
        this.mainTranscript.lastStepIndex
    ) {
      turn.bgReplyCompleted = false;
      turn.promptEmittedText = false;
    }
    if (!turn.bgReplyCompleted) {
      this.flushCompletedPlannerBlock({ drain: false });
    }
    return turn.bgReplyCompleted && this.block === null;
  }

  private steer(message: Record<string, unknown>): boolean {
    const turn = this.turn;
    const connection = this.connection;
    const session = this.agySession;
    const priority = message.priority;
    const isLater = priority === "later" || priority === undefined;
    if (priority !== "next" && priority !== "now" && !isLater) return false;
    if (priority === "next" && this.hasRunningForegroundTool) return false;
    if (
      turn === null ||
      turn.cancelled ||
      turn.prompt === null ||
      !this.open ||
      connection === null ||
      session === null ||
      this.asked.size > 0 ||
      this.notificationDrain !== null
    ) {
      return false;
    }
    if (isLater && !this.canSteerLater(turn)) return false;
    const uuid =
      typeof message.uuid === "string" ? message.uuid : randomUUID();
    const content = AgyTransport.contentOf(message);
    const slashName = AgyTransport.slashCommandIn(content)?.name;
    if (
      slashName === "compact" ||
      slashName === "plan" ||
      (slashName === "swarm" && this.mode === "plan")
    ) {
      return false;
    }
    this.closeOpen();
    this.takeUp(uuid, content);
    const steeredDone = this.queuedTurnDone.get(uuid);
    if (steeredDone) {
      this.queuedTurnDone.delete(uuid);
      void turn.done.promise.then(() => steeredDone.resolve());
    }
    turn.bgReplyCompleted = false;
    turn.promptEmittedText = false;
    this.flushedTextPlannerStep = Math.max(
      this.flushedTextPlannerStep,
      this.mainTranscript.completedTextPlannerStep,
    );
    turn.begun = new Date();
    const nextPrompt = connection.request(
      "session/prompt",
      {
        sessionId: session,
        prompt: this.buildAcpPrompt(content),
      },
      { timeoutMs: 0 },
    );
    // Avoid unhandledRejection if this steered prompt rejects before `run()`
    // finishes awaiting the previous prompt; `run()` still observes it on await.
    nextPrompt.catch(() => {});
    turn.prompt = nextPrompt;
    return true;
  }

  private drainSteerableQueued(): void {
    if (this.queue.length === 0) return;
    const next = this.queue[0];
    if (this.steer(next)) {
      this.queue.shift();
    }
  }

  private async run(message: Record<string, unknown>): Promise<void> {
    const uuid =
      typeof message.uuid === "string" ? message.uuid : randomUUID();
    const turn = (this.turn = createTurn(uuid));
    const callerDone = this.queuedTurnDone.get(uuid);
    if (callerDone) this.queuedTurnDone.delete(uuid);
    const resolveTurn = () => {
      turn.done.resolve();
      callerDone?.resolve();
    };

    let touchedIdle = false;
    let modeChanged = false;
    const prevMode = this.mode;
    const prevModeBeforePlan = this.modeBeforePlan;

    const abortEarly = (): void => {
      if (modeChanged) {
        this.mode = prevMode;
        this.modeBeforePlan = prevModeBeforePlan;
      }
      this.turn = null;
      if (!this.closed) {
        this.emitStream({
          type: "result",
          subtype: "error_during_execution",
          is_error: false,
          duration_ms: Date.now() - turn.begun.getTime(),
        });
        this.emitStream({ type: "system", subtype: "session_state_changed", state: "idle" });
      }
      resolveTurn();
      if (touchedIdle && !this.closed) this.idleSoon();
      this.next();
    };

    await this.hydrateStore(/* forceRefresh */ true);
    if (this.closed || turn.cancelled) return abortEarly();

    this.lastUsed = new Date();
    touchedIdle = true;
    if (this.connection) {
      this.connection.transport.idle = false;
      this.connection.transport.touch?.();
    }
    if (this.idleTimer !== null) {
      clearTimeout(this.idleTimer);
      this.idleTimer = null;
    }

    const content = AgyTransport.contentOf(message);
    const slash = AgyTransport.slashCommandIn(content);
    const isCompact = slash?.name === "compact";
    const isPlanSlash = slash?.name === "plan";
    const isSwarmSlash = slash?.name === "swarm";
    const hasImages = content.some((b) => b.type === "image");
    const isBarePlan = isPlanSlash && slash!.args.length === 0 && !hasImages;
    turn.compacting = isCompact;
    turn.startedWithPlanSlash = isPlanSlash;

    const enteredPlanBySlash = isPlanSlash && this.mode !== "plan";
    const exitedPlanBySwarm = isSwarmSlash && this.mode === "plan";
    if (enteredPlanBySlash) {
      this.setLocalMode("plan");
      modeChanged = true;
    } else if (exitedPlanBySwarm) {
      this.setLocalMode(this.modeBeforePlan ?? "default");
      modeChanged = true;
    }

    const preCompactUsed = this.used;
    this.emitStream({
      type: "system",
      subtype: "init",
      cwd: this.cwd,
      model: this.model,
      effort: this.effort,
      permissionMode: this.mode,
      tools: [],
    });
    this.emitStream({
      type: "system",
      subtype: "session_state_changed",
      state: "running",
    });

    const before = this.chain.filter((e) => e.agyLocalOnly !== true);
    // Bootstrap remote session/sync state from `PluginClaudeTransport`'s `_handoff`
    // envelope when resuming without local access to the JSONL file (e.g. over SSH).
    const rawHandoff = message._handoff;
    const handoffObj = isRecord(rawHandoff) ? rawHandoff : null;
    if (handoffObj && !this.syncBootstrapped) {
      const remoteId = trimmedString(handoffObj.remoteSessionId);
      const syncedId = trimmedString(handoffObj.syncedUuid);
      if (remoteId && (!this.agySession || this.agySession === remoteId)) {
        this.agySession = remoteId;
        if (syncedId && !this.synced) this.synced = syncedId;
      }
    }
    this.syncBootstrapped = true;

    const syncedBeforeTurn = this.synced;
    if (!isBarePlan) {
      await this.syncCredentials({ hasHistory: before.length > 0 });
      if (this.closed || turn.cancelled) return abortEarly();
      await this.ensureAvailableAccountForTurn({ hasHistory: before.length > 0 });
    }
    if (this.closed || turn.cancelled) return abortEarly();
    this.takeUp(uuid, content, { localOnly: isBarePlan });

    if (enteredPlanBySlash || isBarePlan || exitedPlanBySwarm) {
      this.emitStream({
        type: "system",
        subtype: "status",
        permissionMode: this.mode,
      });
    }

    if (isBarePlan) {
      if (this.open && this.connection && this.agySession) {
        await this.applyAcpMode();
      }
      this.turn = null;
      this.emitStream({
        type: "result",
        subtype: "success",
        is_error: false,
        duration_ms: Date.now() - turn.begun.getTime(),
        usage: {
          input_tokens: 0,
          output_tokens: 0,
          cache_read_input_tokens: 0,
          cache_creation_input_tokens: 0,
          reasoning_tokens: 0,
        },
        ...(this.model !== null
          ? {
              modelUsage: {
                [this.model]:
                  this.size !== null ? { contextWindow: this.size } : {},
              },
            }
          : {}),
      });
      this.emitStream({
        type: "system",
        subtype: "session_state_changed",
        state: "idle",
      });
      resolveTurn();
      this.idleSoon();
      this.next();
      return;
    }

    if (isCompact) {
      this.emitStream({
        type: "system",
        subtype: "status",
        status: "compacting",
      });
    }

    let error: string | null = null;
    let stopReason: string | null = null;
    let preCheckpoints = 0;

    const MAX_FAILOVER_ATTEMPTS = 16;
    const triedAccounts = new Set<string>();
    let refreshedExhausted = false;
    let resumeMidTurn = false;

    try {
      for (let attempt = 0; ; attempt++) {
        error = null;
        stopReason = null;
        try {
          const session = await this.ensureSession();
          if (this.closed || turn.cancelled) break;
          await this.applyAcpMode();
          preCheckpoints = (await this.readMainCheckpointsAsync()).length;
          this.flushedTextPlannerStep = Math.max(
            this.flushedTextPlannerStep,
            this.mainTranscript.completedTextPlannerStep,
          );
          if (this.closed || turn.cancelled) break;
          if (this.connection === null) {
            throw new AcpError(ACP_CLOSED_CODE, "Antigravity stopped");
          }

          // Compute brief-change notes if rules/skills changed on a running session.
          let briefNotes: string | null = null;
          if (!this.ownPrompt) {
            const nextSig = briefSignature(this.currentBrief);
            if (this.toldBrief !== null && this.toldBriefSig !== nextSig) {
              briefNotes = diffForeignBriefNotes(this.toldBrief, this.currentBrief);
              this.toldBrief = this.currentBrief ?? { files: [], skills: [] };
              this.toldBriefSig = nextSig;
            }
          }

          let handoff: string | null = null;
          let promptContent: ReadonlyArray<Record<string, unknown>> = content;
          if (resumeMidTurn) {
            const currentHistory = this.chain.filter(
              (e) => e.agyLocalOnly !== true,
            );
            const transcriptFile = this.writeHandoffTranscript(
              session,
              currentHistory,
            );
            const sessionFile =
              (this.storeFile && existsSync(this.storeFile)
                ? this.storeFile
                : null) ?? trimmedString(handoffObj?.sessionFile);
            const resumeNote =
              "The previous account hit its quota limit mid-turn after the progress recorded above. Continue seamlessly from where it stopped to complete the user's request without repeating already completed steps or mentioning the account switch.";
            const combinedNotes = briefNotes
              ? `${briefNotes}\n\n${resumeNote}`
              : resumeNote;
            handoff = buildHandoffReminder(currentHistory, {
              syncedUuid: null,
              notes: combinedNotes,
              transcriptFile,
              sessionFile,
            });
            promptContent = [{ type: "text", text: "Continue." }];
          } else {
            // Use host-provided `_handoff` (object from `PluginClaudeTransport` or plain
            // string) when sync point wasn't reset by account switch/failed resume and
            // matches our current `synced` marker; otherwise build it locally.
            const hostHandoffReminder = handoffObj
              ? nonEmptyString(handoffObj.reminder)
              : nonEmptyString(rawHandoff);
            const hostHandoffSynced = handoffObj
              ? (trimmedString(handoffObj.syncedUuid) ?? null)
              : undefined;
            const syncWasReset =
              this.synced === null && syncedBeforeTurn !== null;
            const hostSyncedMatches =
              hostHandoffSynced === undefined ||
              hostHandoffSynced === this.synced;
            if (
              attempt === 0 &&
              hostHandoffReminder &&
              !syncWasReset &&
              hostSyncedMatches
            ) {
              handoff = briefNotes
                ? `<system-reminder>\n${briefNotes}\n</system-reminder>\n${hostHandoffReminder}`
                : hostHandoffReminder;
            } else {
              const transcriptFile = this.writeHandoffTranscript(
                session,
                before,
              );
              const sessionFile =
                (this.storeFile && existsSync(this.storeFile)
                  ? this.storeFile
                  : null) ?? trimmedString(handoffObj?.sessionFile);
              handoff = buildHandoffReminder(before, {
                syncedUuid: this.synced,
                notes: briefNotes,
                transcriptFile,
                sessionFile,
              });
            }
          }
          if (handoff !== null) {
            this.handedOff += agyTokens(handoff);
          }

          turn.prompt = this.connection.request(
            "session/prompt",
            {
              sessionId: session,
              prompt: this.buildAcpPrompt(promptContent, handoff),
            },
            { timeoutMs: 0 },
          );

          // Steered prompts replace `turn.prompt`; wait until the final one completes.
          while (true) {
            const prompt = turn.prompt!;
            const response = await prompt;
            this.applyUsage(response.usage);
            if (prompt !== turn.prompt) continue;
            stopReason =
              typeof response.stopReason === "string"
                ? response.stopReason
                : null;
            break;
          }

          // `agy acp` reports quota exhaustion as an inline `agent_message_chunk`
          // (`⚠ Individual quota reached...`) and resolves `session/prompt`
          // cleanly without throwing an RPC error. Intercept it before `closeOpen()`
          // persists the warning so account failover can retry transparently.
          if (!this.closed && !turn.cancelled && stopReason !== "cancelled") {
            await this.drainNotifications();
            if (
              !this.closed &&
              !turn.cancelled &&
              this.block?.kind === "text" &&
              !this.runtime.isApiKeyMode &&
              typeof this.runtime.failoverAccount === "function"
            ) {
              const inlineNotice = detectInlineAgyQuotaNotice(this.block.text);
              if (inlineNotice) {
                if (inlineNotice.precedingText.trim().length > 0) {
                  this.replaceOpenTextBlock(inlineNotice.precedingText);
                } else {
                  this.discardOpenBlock();
                  if (!turn.persistedText) {
                    turn.emittedText = false;
                    turn.promptEmittedText = false;
                  }
                }
                throw new InlineQuotaFailoverError(
                  inlineNotice.notice,
                  inlineNotice.classification,
                );
              }
            }
          }
          break;
        } catch (caught) {
          if (caught instanceof InlineQuotaFailoverError) {
            error = caught.message;
          } else if (caught instanceof AgyUnavailable) {
            error = caught.signIn
              ? "Sign in to Antigravity in Plugins → Antigravity."
              : caught.toString();
          } else if (caught instanceof AcpError) {
            error =
              caught.closed && turn.cancelled
                ? null
                : saidError(caught.message, caught.data);
            if (
              caught.closed ||
              (error !== null && isAgySignInRequired(error))
            ) {
              this.dropConnection();
            }
          } else {
            error = caught instanceof Error ? caught.message : String(caught);
            if (isAgySignInRequired(error)) {
              this.dropConnection();
            }
          }

          if (turn.cancelled) {
            error = null;
            break;
          }

          const canFailover =
            error !== null &&
            !turn.cancelled &&
            !this.closed &&
            !this.runtime.isApiKeyMode &&
            typeof this.runtime.failoverAccount === "function" &&
            attempt < MAX_FAILOVER_ATTEMPTS;
          const classified = canFailover
            ? caught instanceof InlineQuotaFailoverError
              ? caught.classification
              : classifyAgyFailoverError(error!, {
                  data: caught instanceof AcpError ? caught.data : undefined,
                  code: caught instanceof AcpError ? caught.code : undefined,
                  signInRequired:
                    caught instanceof AgyUnavailable ? caught.signIn : undefined,
                })
            : null;
          if (!classified) break;

          await this.drainNotifications();
          if (this.closed || turn.cancelled) {
            if (turn.cancelled) error = null;
            break;
          }
          this.closeOpen();
          const hadPartialProgress =
            turn.persistedText || turn.emittedText || turn.calls.size > 0;
          if (hadPartialProgress) {
            this.settleCalls(
              true,
              "Account quota limit reached; switching account to continue.",
            );
          }

          let failover: AgyAccountFailoverResult;
          try {
            failover = await this.runtime.failoverAccount!({
              sessionId: this.sessionId,
              model: this.model,
              reason: classified.kind,
              error: error!,
              resetUntilMs: classified.resetUntilMs,
              failedFingerprint: this.credentialFingerprint,
              exclude: [...triedAccounts],
              refreshExhausted: !refreshedExhausted,
            });
            if (failover.reason === "no_available_account") {
              refreshedExhausted = true;
            }
          } catch {
            if (turn.cancelled) error = null;
            break;
          }
          if (failover.fromAccountId) {
            triedAccounts.add(failover.fromAccountId);
          }
          if (failover.switched) {
            if (hadPartialProgress) resumeMidTurn = true;
            this.applyAccountSwitch({
              toAccount: failover.toAccount,
              fromAccount: failover.fromAccount,
              toFingerprint: failover.toFingerprint,
              hasHistory: true,
            });
            if (this.closed || turn.cancelled) {
              if (turn.cancelled) error = null;
              break;
            }
            continue;
          }
          if (this.closed || turn.cancelled) {
            if (turn.cancelled) error = null;
            break;
          }

          if (
            failover.reason === "no_available_account" &&
            triedAccounts.size > 1 &&
            failover.nextRecoveryMs
          ) {
            const resetAt = new Date(failover.nextRecoveryMs).toLocaleTimeString(
              [],
              { hour: "2-digit", minute: "2-digit" },
            );
            error = `All enabled Antigravity accounts are out of quota (next reset around ${resetAt}): ${error}`;
          }
          break;
        }
      }
    } finally {
      if (isCompact) {
        this.emitStream({
          type: "system",
          subtype: "status",
          status: null,
        });
      }
    }

    await this.drainNotifications();
    if (this.closed) {
      this.turn = null;
      resolveTurn();
      return;
    }

    this.closeOpen();
    const interrupted = turn.cancelled || stopReason === "cancelled";
    this.settleCalls(interrupted || error !== null);
    if (interrupted) {
      this.appendUser("[Request interrupted by user]");
    }

    let compacted = false;
    if (error === null && !interrupted) {
      await this.presentPlan(turn);
      const postCheckpoints = await this.readMainCheckpointsAsync();
      if (this.closed) {
        this.turn = null;
        resolveTurn();
        return;
      }
      const newCheckpoint =
        postCheckpoints.length > preCheckpoints
          ? postCheckpoints[postCheckpoints.length - 1]
          : null;
      if (
        newCheckpoint !== null ||
        (isCompact && (this.brainDir === null || !turn.emittedText))
      ) {
        compacted = true;
        this.recordCompaction({
          trigger: isCompact ? "manual" : "auto",
          beforeUsed: preCompactUsed ?? turn.compactingPreUsed,
          summary: newCheckpoint,
        });
      }
    }

    // Record sync marker only on clean non-error, non-interrupted turns when agySession is known.
    if (error === null && !interrupted && this.agySession !== null) {
      this.synced = this.leaf;
      const syncNote: Record<string, unknown> = {
        type: AGY_SYNC_TYPE,
        agySessionId: this.agySession,
        syncedUuid: this.synced,
        handedOff: this.handedOff,
      };
      if (this.used !== null) syncNote.used = this.used;
      if (this.size !== null) syncNote.size = this.size;
      this.storeNote(syncNote);
    }

    this.swarmWatcher?.checkNow();
    for (const watch of [...this.subagentWatches.values()]) {
      watch.poll();
    }

    this.turn = null;
    const compactedOnly = isCompact && compacted && !turn.emittedText;
    const resultMsg: Record<string, unknown> = {
      type: "result",
      subtype: interrupted || error !== null ? "error_during_execution" : "success",
      is_error: error !== null,
      duration_ms: Date.now() - turn.begun.getTime(),
      usage: compactedOnly
        ? {
            input_tokens: 0,
            output_tokens: 0,
            cache_read_input_tokens: 0,
            cache_creation_input_tokens: 0,
            reasoning_tokens: 0,
          }
        : {
            input_tokens: turn.inputTokens ?? 0,
            output_tokens: turn.outputTokens ?? 0,
            cache_read_input_tokens: turn.cacheRead,
            cache_creation_input_tokens: turn.cacheWrite,
            reasoning_tokens: turn.thought,
          },
    };
    if (error !== null) resultMsg.result = error;
    if (this.model !== null) {
      resultMsg.modelUsage = {
        [this.model]: this.size !== null ? { contextWindow: this.size } : {},
      };
    }
    this.emitStream(resultMsg);
    this.emitStream({
      type: "system",
      subtype: "session_state_changed",
      state: "idle",
    });
    resolveTurn();
    this.idleSoon();
    this.next();
  }

  private static isSystemReminderText(text: string): boolean {
    return text.trimStart().startsWith("<system-reminder>");
  }

  static parseSlashCommand(
    text: string,
  ): { name: string; args: string } | null {
    const trimmed = text.trimStart();
    if (!trimmed.startsWith("/")) return null;
    const match = SLASH_COMMAND_PATTERN.exec(trimmed);
    if (!match) return null;
    return {
      name: match[1].toLowerCase(),
      args: (match[2] ?? "").trim(),
    };
  }

  static slashCommandIn(
    content: ReadonlyArray<Record<string, unknown>>,
  ): { index: number; name: string; args: string; text: string } | null {
    for (let i = content.length - 1; i >= 0; i--) {
      const block = content[i];
      if (block.type !== "text") continue;
      if (typeof block.text !== "string") continue;
      const trimmed = block.text.trim();
      if (!trimmed) continue;
      if (AgyTransport.isSystemReminderText(trimmed)) continue;
      const parsed = AgyTransport.parseSlashCommand(trimmed);
      if (!parsed) return null;
      return { index: i, name: parsed.name, args: parsed.args, text: trimmed };
    }
    return null;
  }

  private static acpBlock(
    block: Record<string, unknown>,
  ): Record<string, unknown> | null {
    if (block.type === "text" && typeof block.text === "string") {
      return { type: "text", text: block.text };
    }
    if (block.type === "image" && isRecord(block.source)) {
      const src = block.source;
      if (
        src.type === "base64" &&
        typeof src.media_type === "string" &&
        typeof src.data === "string"
      ) {
        return { type: "image", mimeType: src.media_type, data: src.data };
      }
    }
    return null;
  }

  /** Translates Claude content blocks into ACP prompt blocks, preserving slash-command ordering. */
  static acpPrompt(
    content: ReadonlyArray<Record<string, unknown>>,
    handoff?: string | null,
    skipSlash = false,
  ): Record<string, unknown>[] {
    const slash = skipSlash ? null : AgyTransport.slashCommandIn(content);
    if (!slash) {
      const out: Record<string, unknown>[] = [];
      if (handoff) out.push({ type: "text", text: handoff });
      for (const block of content) {
        const mapped = AgyTransport.acpBlock(block);
        if (mapped) out.push(mapped);
      }
      return out;
    }

    const out: Record<string, unknown>[] = [{ type: "text", text: slash.text }];
    const appendText = (text: string) => {
      if (!text) return;
      out.push({ type: "text", text: text.startsWith("\n") ? text : `\n${text}` });
    };
    if (handoff) appendText(handoff);
    const isCompact = slash.name === "compact";
    for (let i = 0; i < content.length; i++) {
      if (i === slash.index) continue;
      const block = content[i];
      if (block.type === "text") {
        if (typeof block.text !== "string" || !block.text) continue;
        if (isCompact && AgyTransport.isSystemReminderText(block.text)) continue;
        appendText(block.text);
      } else {
        const mapped = AgyTransport.acpBlock(block);
        if (mapped) out.push(mapped);
      }
    }
    return out;
  }

  private writeHandoffTranscript(
    agySessionId: string,
    before: ReadonlyArray<Record<string, unknown>>,
  ): string | null {
    if (!this.brainDir || !isSafeSegment(agySessionId)) return null;
    const markdown = buildHandoffTranscript(before, this.synced);
    if (markdown === null) return null;
    try {
      mkdirSync(this.brainDir, { recursive: true });
      const scratch = resolveContainedBrainPath(
        this.brainDir,
        agySessionId,
        "scratch",
      );
      if (!scratch) return null;
      mkdirSync(scratch, { recursive: true });
      const realRoot = realpathSync(resolve(this.brainDir));
      const realScratch = realpathSync(scratch);
      if (!isWithinDir(realRoot, realScratch)) return null;
      let index = 1;
      while (true) {
        try {
          lstatSync(join(realScratch, `handoff-${index}.md`));
          index++;
        } catch (err) {
          if ((err as NodeJS.ErrnoException).code === "ENOENT") break;
          return null;
        }
      }
      const filePath = join(realScratch, `handoff-${index}.md`);
      writeFileSync(filePath, markdown, { encoding: "utf8", flag: "wx" });
      return filePath;
    } catch {
      return null;
    }
  }

  // --- Main transcript & compaction ------------------------------------------

  private mainTranscriptFile(): string | null {
    return mainTranscriptFilePath(this.brainDir, this.agySession);
  }

  private syncMainTranscriptAsync(): Promise<void> {
    const prev = this.mainTranscriptSync ?? Promise.resolve();
    let current!: Promise<void>;
    current = prev
      .catch(() => {})
      .then(() => this.doSyncMainTranscriptAsync())
      .finally(() => {
        if (this.mainTranscriptSync === current) {
          this.mainTranscriptSync = null;
        }
      });
    this.mainTranscriptSync = current;
    return current;
  }

  private async doSyncMainTranscriptAsync(): Promise<void> {
    if (this.closed) return;
    const filePath = this.mainTranscriptFile();
    if (!filePath) return;
    let st: Awaited<ReturnType<typeof stat>> | null;
    try {
      st = await stat(filePath, { bigint: true });
    } catch (err) {
      if ((err as { code?: string })?.code === "ENOENT") {
        st = null;
      } else {
        return;
      }
    }
    if (this.closed || this.mainTranscriptFile() !== filePath) return;
    const pendingBytes = this.mainTranscript.pendingBytesForStat(filePath, st);
    if (pendingBytes >= this.timings.mainTranscriptIsolateThresholdBytes) {
      this._mainTranscriptOffloadCount++;
    }
    if (await this.mainTranscript.syncFromFileAsync(filePath, st)) {
      this.claimedTranscriptSteps.clear();
      this.flushedTextPlannerStep = -1;
    }
  }

  private async readMainCheckpointsAsync(): Promise<string[]> {
    await this.syncMainTranscriptAsync();
    if (this.closed) return [];
    return this.mainTranscript.effectiveCheckpoints();
  }

  private readMainTranscriptSync(): MainTranscriptEntry[] {
    const filePath = this.mainTranscriptFile();
    if (!filePath) return [];
    if (this.mainTranscript.syncFromFile(filePath)) {
      this.claimedTranscriptSteps.clear();
      this.flushedTextPlannerStep = -1;
    }
    return this.mainTranscript.effectiveEntries();
  }

  private recordCompaction(params: {
    trigger: "manual" | "auto";
    beforeUsed: number | null;
    summary: string | null;
  }): void {
    const { trigger, beforeUsed, summary } = params;
    let afterUsed: number | null = null;
    if (beforeUsed !== null && beforeUsed > 0 && summary !== null) {
      const breakdown = this.computeContextUsage(beforeUsed);
      const categories = Array.isArray(breakdown.categories)
        ? breakdown.categories
        : [];
      let base = 0;
      for (const cat of categories) {
        if (
          isRecord(cat) &&
          cat.kind === "used" &&
          typeof cat.name === "string" &&
          cat.name !== "Messages" &&
          typeof cat.tokens === "number"
        ) {
          base += Math.trunc(cat.tokens);
        }
      }
      const estimated = base + agyTokens(summary);
      if (estimated > 0 && estimated < beforeUsed) {
        afterUsed = estimated;
      }
    }
    this.handedOff = 0;
    if (afterUsed !== null) {
      this.used = afterUsed;
    }

    let boundaryUuid: string | null = null;
    if (summary !== null) {
      const compactMetadata: Record<string, unknown> = { trigger };
      if (beforeUsed !== null && beforeUsed > 0) {
        compactMetadata.preTokens = beforeUsed;
      }
      if (this.size !== null && this.size > 0) {
        compactMetadata.contextWindow = this.size;
      }
      const boundary = this.storeAppend({
        type: "system",
        subtype: "compact_boundary",
        content: "Conversation compacted",
        isMeta: false,
        level: "info",
        parentUuid: null,
        logicalParentUuid: this.leaf,
        compactMetadata,
      });
      boundaryUuid =
        typeof boundary.uuid === "string" ? boundary.uuid : null;
      this.storeAppend({
        type: "user",
        message: { role: "user", content: summary },
        isCompactSummary: true,
        isVisibleInTranscriptOnly: true,
      });
      this.compactMemoryChain();
    }

    const compactMeta: Record<string, unknown> = { trigger };
    if (beforeUsed !== null && beforeUsed > 0) {
      compactMeta.pre_tokens = beforeUsed;
    }
    if (afterUsed !== null) {
      compactMeta.post_tokens = afterUsed;
    }
    if (this.size !== null && this.size > 0) {
      compactMeta.context_window = this.size;
    }
    this.emitStream({
      type: "system",
      subtype: "compact_boundary",
      compact_metadata: compactMeta,
      uuid: boundaryUuid ?? randomUUID(),
    });
    if (afterUsed !== null) {
      this.emitStream({
        type: "system",
        subtype: "context_usage",
        usage: this.computeContextUsage(),
      });
    }
  }

  // --- Interrupt & MCP abort -------------------------------------------------

  private abortInFlightMcp(): void {
    for (const controller of [...this.mcpAborts]) {
      try {
        controller.abort();
      } catch {
        // Ignore abort errors.
      }
    }
    this.mcpAborts.clear();
  }

  private mcpTimeoutFor(server: string): number {
    if (this.hasExplicitMcpTimeout) return this.timings.mcpRequestTimeoutMs;
    if (server === "remote") {
      return Math.max(this.timings.mcpRequestTimeoutMs, 11 * 60 * 1000);
    }
    return this.timings.mcpRequestTimeoutMs;
  }

  private get hasBackgroundWork(): boolean {
    return this.bgCommands.size > 0 || this.activeSubagentTasks.size > 0;
  }

  private interrupt(): void {
    this.stopAllActiveSwarmWorkers();
    const turn = this.turn;
    if (turn === null || turn.cancelled) return;
    turn.cancelled = true;
    for (const deferred of [...this.asked.values()]) {
      deferred.resolve(null);
    }
    this.asked.clear();
    this.abortInFlightMcp();
    if (!this.open && this.starting !== null) {
      this.dropConnection();
    } else if (this.agySession !== null) {
      this.connection?.notify("session/cancel", { sessionId: this.agySession });
    }
    setTimeout(() => {
      if (this.turn === turn) this.dropConnection();
    }, this.timings.cancelGraceMs);
  }

  // --- Background commands & subagents ---------------------------------------

  private scheduleBgBlockIdleFlush(): void {
    if (this.blockIdleTimer !== null) {
      clearTimeout(this.blockIdleTimer);
      this.blockIdleTimer = null;
    }
    if (this.closed || this.block === null || !this.hasBackgroundWork) return;
    this.blockIdleTimer = setTimeout(() => {
      this.blockIdleTimer = null;
      if (!this.closed && this.block !== null && this.hasBackgroundWork) {
        if (
          this.block.kind === "text" &&
          detectInlineAgyQuotaNotice(this.block.text) !== null
        ) {
          return;
        }
        const wasText = this.block.kind === "text";
        this.closeOpen();
        if (wasText && this.turn && !this.hasRunningForegroundTool) {
          this.readMainTranscriptSync();
          this.flushCompletedPlannerBlock({ drain: false });
          if (!this.turn.bgReplyCompleted && this.mainTranscript.size < 0) {
            this.turn.bgReplyCompleted = true;
          }
          if (this.turn.bgReplyCompleted) {
            this.drainSteerableQueued();
          }
        }
      }
    }, this.timings.bgBlockIdleFlushDelayMs);
  }

  private flushCompletedPlannerBlock(
    opts: { drain?: boolean } = {},
  ): void {
    const turn = this.turn;
    if (!this.hasBackgroundWork || turn === null) return;
    const step = this.mainTranscript.completedTextPlannerStep;
    const content = this.mainTranscript.completedTextPlannerContent;
    if (
      this.mainTranscript.size >= 0 &&
      step < this.mainTranscript.lastStepIndex
    ) {
      if (turn.bgReplyCompleted) {
        turn.bgReplyCompleted = false;
        turn.promptEmittedText = false;
      }
      return;
    }
    if (step <= this.flushedTextPlannerStep || content === null) {
      return;
    }
    const block = this.block;
    if (block !== null) {
      if (block.kind !== "text") return;
      const buffered = block.text.trim();
      if (!buffered) return;
      if (content.trim() !== buffered && !content.includes(buffered)) return;
      this.flushedTextPlannerStep = step;
      this.closeOpen();
    } else {
      if (!turn.promptEmittedText) return;
      this.flushedTextPlannerStep = step;
    }
    if (!this.hasRunningForegroundTool) {
      turn.bgReplyCompleted = true;
      if (opts.drain !== false) {
        this.drainSteerableQueued();
      }
    }
  }

  private isChildCallId(acpCallId: string | null | undefined): boolean {
    if (!acpCallId) return false;
    const match = CHILD_CALL_CONV_PREFIX.exec(acpCallId);
    if (!match) return false;
    return match[1] !== this.agySession;
  }

  private static extractSubagentConvId(call: TrackedCall): string | null {
    const fromOut = extractSubagentConvIdFromText(call.acp.output ?? "");
    if (fromOut) return fromOut;
    if (isRecord(call.acp.rawOutput)) {
      for (const key of ["conversationId", "conversation_id"]) {
        const val = trimmedString(call.acp.rawOutput[key]);
        if (val) return val;
      }
    }
    return null;
  }

  private static entryMatchesCall(
    entry: MainTranscriptEntry,
    call: TrackedCall,
  ): boolean {
    const acpName = call.acp.name ?? "";
    if (!acpName || entry.toolName !== acpName) return false;
    switch (acpName) {
      case "search_web": {
        const expected = String(
          call.acp.input.query ?? call.acp.input.Query ?? "",
        );
        const fromContent = searchWebQueryFromContent(entry.cleanContent);
        if (fromContent !== null) {
          return transcriptArgMatches(expected, fromContent);
        }
        return transcriptArgMatches(
          expected,
          entry.args.query ?? entry.args.Query ?? "",
        );
      }
      case "run_command": {
        const expected = String(
          call.acp.input.CommandLine ?? call.acp.input.command ?? "",
        );
        return transcriptArgMatches(
          expected,
          entry.args.CommandLine ?? entry.args.command ?? "",
        );
      }
      case "manage_task": {
        const action = String(call.acp.input.Action ?? "");
        if (!transcriptArgMatches(action, entry.args.Action ?? "")) return false;
        const taskId = String(call.acp.input.TaskId ?? "");
        if (!transcriptArgMatches(taskId, entry.args.TaskId ?? "")) return false;
        return true;
      }
      case "manage_subagents": {
        const action = String(call.acp.input.Action ?? "");
        return transcriptArgMatches(action, entry.args.Action ?? "");
      }
      case "invoke_subagent":
      case "start_subagent": {
        const role = String(call.acp.input.Role ?? "");
        return transcriptArgMatches(role, entry.args.Role ?? "");
      }
      case "define_subagent": {
        const name = String(call.acp.input.Name ?? "");
        return transcriptArgMatches(name, entry.args.Name ?? "");
      }
      default:
        return true;
    }
  }

  private needsMainTranscriptFallback(call: TrackedCall): boolean {
    return (
      call.parentToolUseId === null &&
      !(call.acp.output ?? "") &&
      MAIN_TRANSCRIPT_FALLBACK_TOOLS.has(call.acp.name ?? "") &&
      this.mainTranscriptFile() !== null
    );
  }

  private claimMainTranscriptEntryFrom(
    entries: ReadonlyArray<MainTranscriptEntry>,
    call: TrackedCall,
    requireNonEmpty = true,
  ): MainTranscriptEntry | null {
    for (let i = entries.length - 1; i >= 0; i--) {
      const entry = entries[i];
      if (
        entry.stepIndex >= 0 &&
        this.claimedTranscriptSteps.has(entry.stepIndex)
      ) {
        continue;
      }
      if (!AgyTransport.entryMatchesCall(entry, call)) continue;
      if (requireNonEmpty && !entry.cleanContent) continue;
      if (entry.stepIndex >= 0) this.claimedTranscriptSteps.add(entry.stepIndex);
      return entry;
    }
    return null;
  }

  private async readSearchStepOutputAsync(
    stepIndex: number,
  ): Promise<string | null> {
    const filePath = stepOutputFilePath(this.brainDir, this.agySession, stepIndex);
    if (!filePath) return null;
    try {
      const st = await stat(filePath);
      if (
        !st.isFile() ||
        st.size === 0 ||
        st.size > this.timings.maxSearchStepOutputBytes
      ) {
        return null;
      }
      const raw = await readFile(filePath, "utf8");
      const cleaned = stripTranscriptTimestamps(raw);
      return cleaned || null;
    } catch {
      return null;
    }
  }

  private async fallbackOutputFromMainTranscriptAsync(
    call: TrackedCall,
    connection: AgyTransportConnection | null,
    preClaimed?: MainTranscriptEntry | null,
  ): Promise<string | null> {
    let entry = preClaimed ?? null;
    if (entry === null) {
      if (!this.needsMainTranscriptFallback(call)) return null;
      await this.syncMainTranscriptAsync();
      if (this.closed || this.connection !== connection) return null;
      entry = this.claimMainTranscriptEntryFrom(
        this.mainTranscript.effectiveEntries(),
        call,
      );
      if (
        entry === null &&
        this.mainTranscript.size >= 0 &&
        this.timings.fallbackTranscriptRetryDelayMs > 0 &&
        this.turn?.cancelled !== true
      ) {
        await delay(this.timings.fallbackTranscriptRetryDelayMs);
        if (this.closed || this.connection !== connection) return null;
        await this.syncMainTranscriptAsync();
        if (this.closed || this.connection !== connection) return null;
        entry = this.claimMainTranscriptEntryFrom(
          this.mainTranscript.effectiveEntries(),
          call,
        );
      }
    }
    if (entry === null) return null;
    if (call.acp.name === "search_web" && entry.truncated && entry.stepIndex >= 0) {
      const full = await this.readSearchStepOutputAsync(entry.stepIndex);
      if (this.closed || this.connection !== connection) return null;
      if (full !== null) return full;
    }
    return entry.cleanContent;
  }

  private async readFinishFileAsync(readPath: string): Promise<string | null> {
    try {
      const st = await stat(readPath);
      if (st.isFile() && st.size <= this.timings.maxFinishReadBytes) {
        return await readFile(readPath, "utf8");
      }
    } catch {
      // Gone, oversized, or unreadable: patch numbered from start.
    }
    return null;
  }

  private parentToolUseIdFor(acpCallId: string): string | null {
    const match = CHILD_CALL_CONV_PREFIX.exec(acpCallId);
    if (!match) return null;
    const convId = match[1];
    if (convId === this.agySession) return null;
    const existing = this.convToSubagentToolUseId.get(convId);
    if (existing) return existing;

    const swarmParent = (): string | null => {
      if (!this.swarm) return null;
      for (const member of this.swarm.members) {
        if (member.conversationId === convId) {
          return `swarm-worker:${member.name}`;
        }
      }
      return null;
    };
    const sp1 = swarmParent();
    if (sp1) return sp1;
    this.swarmWatcher?.checkNow();
    const sp2 = swarmParent();
    if (sp2) return sp2;

    const entries = this.readMainTranscriptSync();
    for (const entry of entries) {
      if (
        entry.toolName !== "invoke_subagent" &&
        entry.toolName !== "start_subagent"
      ) {
        continue;
      }
      if (extractSubagentConvIdFromText(entry.cleanContent) === convId) {
        for (const candidate of this.calls.values()) {
          if (
            (candidate.acp.name === "invoke_subagent" ||
              candidate.acp.name === "start_subagent") &&
            !this.subagentConvIds.has(candidate.claudeId) &&
            AgyTransport.entryMatchesCall(entry, candidate)
          ) {
            this.bindSubagentConv(candidate, convId);
            return candidate.claudeId;
          }
        }
      }
    }

    const unbound = [...this.calls.values()].filter(
      (c) =>
        (c.acp.name === "invoke_subagent" || c.acp.name === "start_subagent") &&
        c.told &&
        !this.subagentConvIds.has(c.claudeId),
    );
    if (unbound.length === 1) {
      this.bindSubagentConv(unbound[0], convId);
      return unbound[0].claudeId;
    }
    return `subagent:${convId}`;
  }

  private bindSubagentConv(call: TrackedCall, convId: string): void {
    if (!convId) return;
    this.subagentConvIds.set(call.claudeId, convId);
    this.convToSubagentToolUseId.set(convId, call.claudeId);
    if (!call.acp.failed && !this.activeSubagentTasks.has(call.claudeId)) {
      const desc = String(
        call.input.description ?? call.acp.summary ?? "Subagent",
      );
      const agentType = trimmedString(call.input.subagent_type) ?? desc;
      const prompt = trimmedString(call.input.prompt) ?? desc;
      this.activeSubagentTasks.set(call.claudeId, {
        toolUseId: call.claudeId,
        convId,
        description: desc,
        agentType,
        task: prompt,
        toolUses: 0,
        tokens: 0,
      });
      this.emitStream({
        type: "system",
        subtype: "task_started",
        task_id: call.claudeId,
        tool_use_id: call.claudeId,
        task_type: "local_agent",
        description: desc,
        is_backgrounded: true,
      });
    }
    this.watchSubagentTranscript(call.claudeId, convId);
    this.ensureBgCommandPolling();
    this.scheduleBgBlockIdleFlush();
  }

  private settleSubagentTask(
    toolUseId: string,
    status: string,
    summary?: string | null,
  ): void {
    const state = this.activeSubagentTasks.get(toolUseId);
    if (!state) return;
    this.activeSubagentTasks.delete(toolUseId);
    if (this.turn && status !== "stopped" && this.hasBackgroundWork) {
      this.turn.bgReplyCompleted = false;
      this.turn.promptEmittedText = false;
    }
    const text = summary && summary.length > 0 ? summary : state.lastReply;
    const event: Record<string, unknown> = {
      type: "system",
      subtype: "task_notification",
      task_id: toolUseId,
      tool_use_id: toolUseId,
      status,
    };
    if (text && text.length > 0) event.summary = text;
    if (state.tokens > 0 || state.toolUses > 0) {
      const usage: Record<string, number> = {};
      if (state.tokens > 0) usage.total_tokens = state.tokens;
      if (state.toolUses > 0) usage.tool_uses = state.toolUses;
      event.usage = usage;
    }
    this.emitStream(event);
    this.ensureBgCommandPolling();
  }

  private ensureBgCommandPolling(): void {
    const hasRunningBash = [...this.calls.values()].some(
      (c) => c.told && !c.done && c.parentToolUseId === null && c.name === "Bash",
    );
    if (!hasRunningBash && !this.hasBackgroundWork) {
      if (this.bgPollTimer !== null) {
        clearInterval(this.bgPollTimer);
        this.bgPollTimer = null;
      }
      return;
    }
    if (this.bgPollTimer !== null || this.closed) return;
    this.bgPollTimer = setInterval(
      () => this.syncBackgroundCommands(),
      this.timings.bgTaskPollIntervalMs,
    );
  }

  private syncBackgroundCommands(): void {
    if (this.closed) {
      if (this.bgPollTimer !== null) {
        clearInterval(this.bgPollTimer);
        this.bgPollTimer = null;
      }
      return;
    }
    const runningBash = [...this.calls.values()].filter(
      (c) => c.told && !c.done && c.parentToolUseId === null && c.name === "Bash",
    );
    if (runningBash.length === 0 && !this.hasBackgroundWork) {
      if (this.bgPollTimer !== null) {
        clearInterval(this.bgPollTimer);
        this.bgPollTimer = null;
      }
      return;
    }
    const entries = this.readMainTranscriptSync();
    for (const call of runningBash) {
      let agyTaskId: string | null = null;
      let logPath: string | null = null;
      const directOut = call.acp.output ?? "";
      const idMatch = BG_TASK_ID_PATTERN.exec(directOut);
      if (idMatch) agyTaskId = idMatch[1];
      const logMatch = BG_TASK_LOG_PATTERN.exec(directOut);
      if (logMatch) logPath = decodeFileUri(logMatch[1]);
      if (agyTaskId === null || logPath === null) {
        for (let i = entries.length - 1; i >= 0; i--) {
          const entry = entries[i];
          if (!AgyTransport.entryMatchesCall(entry, call)) continue;
          const tid = BG_TASK_ID_PATTERN.exec(entry.cleanContent)?.[1];
          if (!tid) continue;
          agyTaskId ??= tid;
          const rawLog = BG_TASK_LOG_PATTERN.exec(entry.cleanContent)?.[1];
          if (rawLog) logPath ??= decodeFileUri(rawLog);
          break;
        }
      }
      const isDaemon = call.acp.input.IsDaemon === true;
      if (agyTaskId === null && !isDaemon) continue;
      this.registerBgCommand(call, agyTaskId, logPath);
    }
    this.flushCompletedPlannerBlock();
  }

  private registerBgCommand(
    call: TrackedCall,
    agyTaskId: string | null,
    logPath: string | null,
  ): void {
    const existing = this.bgCommands.get(call.claudeId);
    if (existing) {
      if (agyTaskId !== null && existing.agyTaskId === null) {
        existing.agyTaskId = agyTaskId;
        this.agyBgTaskIdToCall.set(agyTaskId, call.claudeId);
      }
      if (logPath !== null && existing.outputFile !== logPath) {
        existing.outputFile = logPath;
        this.emitStream({
          type: "system",
          subtype: "task_updated",
          task_id: existing.taskId,
          patch: { output_file: logPath },
        });
      }
      return;
    }
    const taskId = agyTaskId ?? call.claudeId;
    const desc =
      call.acp.summary ??
      String(
        call.input.description ?? call.input.command ?? "Background command",
      );
    const bg: BgCommandTask = {
      taskId,
      toolUseId: call.claudeId,
      description: desc,
      agyTaskId,
      outputFile: logPath,
      isDaemon: call.acp.input.IsDaemon === true,
    };
    this.bgCommands.set(call.claudeId, bg);
    if (agyTaskId !== null) this.agyBgTaskIdToCall.set(agyTaskId, call.claudeId);
    if (!call.done && !call.bgResultSent) {
      call.bgResultSent = true;
      call.bgTaskId = taskId;
      const bgContent =
        logPath !== null
          ? `Command running in background with ID: ${taskId}. Output is being written to: ${logPath}`
          : `Command running in background with ID: ${taskId}.`;
      this.emitToolResult(call, bgContent, {
        structured: {
          backgroundTaskId: taskId,
          ...(logPath !== null ? { outputFile: logPath } : {}),
        },
      });
    }
    const started: Record<string, unknown> = {
      type: "system",
      subtype: "task_started",
      task_id: taskId,
      tool_use_id: call.claudeId,
      task_type: "local_bash",
      description: desc,
      is_backgrounded: true,
      stoppable: false,
    };
    if (logPath !== null) started.output_file = logPath;
    this.emitStream(started);
    this.scheduleBgBlockIdleFlush();
    this.drainSteerableQueued();
  }

  private persistBgTaskNotification(params: {
    taskId: string;
    toolUseId: string;
    status: string;
    summary?: string | null;
  }): void {
    this.appendUser(formatBgTaskNotificationXml(params));
  }

  private settleBgCommand(
    toolUseId: string,
    status: string,
    summary?: string | null,
  ): void {
    const bg = this.bgCommands.get(toolUseId);
    if (!bg) return;
    this.bgCommands.delete(toolUseId);
    if (
      this.turn &&
      !bg.isDaemon &&
      status !== "stopped" &&
      this.hasBackgroundWork
    ) {
      this.turn.bgReplyCompleted = false;
      this.turn.promptEmittedText = false;
    }
    if (bg.agyTaskId !== null) this.agyBgTaskIdToCall.delete(bg.agyTaskId);
    const event: Record<string, unknown> = {
      type: "system",
      subtype: "task_notification",
      task_id: bg.taskId,
      tool_use_id: toolUseId,
      status,
    };
    if (summary && summary.length > 0) event.summary = summary;
    if (bg.outputFile !== null) event.output_file = bg.outputFile;
    this.emitStream(event);
    this.ensureBgCommandPolling();
  }

  private settleAllBgTasks(status: string): void {
    if (this.bgPollTimer !== null) {
      clearInterval(this.bgPollTimer);
      this.bgPollTimer = null;
    }
    for (const toolUseId of [...this.bgCommands.keys()]) {
      this.settleBgCommand(toolUseId, status);
    }
    for (const toolUseId of [...this.activeSubagentTasks.keys()]) {
      this.settleSubagentTask(toolUseId, status);
    }
  }

  private watchSubagentTranscript(toolUseId: string, convId: string): void {
    if (this.closed || !this.brainDir || !convId) return;
    const existing = this.subagentWatches.get(toolUseId);
    if (existing) {
      if (existing.convId === convId) {
        existing.poll();
        return;
      }
      existing.dispose();
      this.subagentWatches.delete(toolUseId);
    }
    const filePath = subagentTranscriptFilePath(this.brainDir, convId);
    if (!filePath) return;
    const watch = new SubagentTranscriptWatch({
      toolUseId,
      convId,
      filePath,
      brainDir: this.brainDir,
      pollIntervalMs: this.timings.subagentPollIntervalMs,
      idlePollsToStop: this.timings.subagentIdlePollsToStop,
      missingPollsToStop: this.timings.subagentMissingPollsToStop,
      isolateThresholdBytes: this.timings.subagentIsolateThresholdBytes,
      onIsolateOffload: () => {
        this._subagentOffloadCount++;
      },
      onBytesRead: (bytes) => {
        this._subagentBytesReadCount += bytes;
      },
      onUsage: (entries) => {
        if (this.closed) return;
        const state = this.activeSubagentTasks.get(toolUseId);
        for (const entry of entries) {
          this.emitSubagentUsage({
            source: "subagent",
            convId,
            agentId: toolUseId,
            agentType: state?.agentType ?? null,
            task: state?.task ?? state?.description ?? null,
            usage: entry,
          });
        }
      },
      onSteps: (
        steps: readonly SwarmWorkerStep[],
        totalTokens: number,
        isWorking: boolean,
      ) => {
        if (this.closed) return;
        this.emitStream({
          type: "system",
          subtype: "subagent_transcript",
          tool_use_id: toolUseId,
          steps: steps.map((s) =>
            typeof (s as { toJson?: () => Record<string, unknown> }).toJson === "function"
              ? (s as { toJson: () => Record<string, unknown> }).toJson()
              : s,
          ),
        });
        const state = this.activeSubagentTasks.get(toolUseId);
        if (state) {
          let toolUses = 0;
          let lastReply: string | undefined;
          for (const s of steps) {
            if (s.kind === "tool") toolUses++;
            if (s.kind === "reply") {
              const text = (s.detail ?? s.title).trim();
              if (text.length > 0) lastReply = text;
            }
          }
          state.toolUses = toolUses;
          state.tokens = totalTokens;
          if (lastReply !== undefined) state.lastReply = lastReply;
          if (isWorking && steps.length > 0) {
            const last = steps[steps.length - 1];
            this.emitStream({
              type: "system",
              subtype: "task_progress",
              task_id: toolUseId,
              tool_use_id: toolUseId,
              description: last.title,
              ...(last.toolName !== undefined && last.toolName !== null
                ? { last_tool_name: last.toolName }
                : {}),
              usage: { total_tokens: totalTokens, tool_uses: toolUses },
            });
          } else if (!isWorking) {
            const failed = steps.length > 0 && steps[steps.length - 1].kind === "error";
            this.settleSubagentTask(
              toolUseId,
              failed ? "failed" : "completed",
              lastReply,
            );
          }
        }
      },
      onDone: (forcedStopped) => {
        if (this.subagentWatches.get(toolUseId) === watch) {
          this.subagentWatches.delete(toolUseId);
        }
        if (!this.closed && this.activeSubagentTasks.has(toolUseId)) {
          this.settleSubagentTask(
            toolUseId,
            forcedStopped ? "stopped" : "completed",
          );
        }
      },
    });
    this.subagentWatches.set(toolUseId, watch);
    watch.start();
  }

  private stopAllSubagentWatches(): void {
    for (const watch of [...this.subagentWatches.values()]) {
      watch.dispose();
    }
    this.subagentWatches.clear();
  }

  // --- Swarm worker control & watcher ----------------------------------------

  private stopSwarmWorker(name: string): boolean {
    const swarm = this.swarm;
    if (!swarm) return false;
    const member = swarm.members.find((m) => m.name === name);
    if (!member) return false;
    if (member.conversationId) {
      this.connection?.notify("session/cancel", {
        sessionId: member.conversationId,
      });
    }
    this.swarmWatcher?.markStopped(name);
    this.swarmWatcher?.checkNow();
    return true;
  }

  private stopAllActiveSwarmWorkers(): void {
    const swarm = this.swarm;
    if (!swarm) return;
    let any = false;
    for (const m of swarm.members) {
      if (m.role === "coordinator" || !m.isWorking) continue;
      if (m.conversationId) {
        this.connection?.notify("session/cancel", {
          sessionId: m.conversationId,
        });
      }
      this.swarmWatcher?.markStopped(m.name);
      any = true;
    }
    if (any) this.swarmWatcher?.checkNow();
  }

  private watchSwarm(opts: { asyncInit?: boolean } = {}): void {
    if (this.closed || !this.brainDir || !this.agySession) return;
    const session = this.agySession;
    if (this.swarmWatcher && this.swarmWatcher.swarmId === session) {
      this.swarmWatcher.updateActiveSince(this.processBornAt);
      this.swarmWatcher.checkNow();
      return;
    }
    this.swarmWatcher?.dispose();
    const watcher = new SwarmWatcher({
      brainDir: this.brainDir,
      swarmId: session,
      activeSince: this.processBornAt,
      recordUsageSince: this.isResumed ? this.usageSince : null,
      pollIntervalMs: this.timings.swarmPollIntervalMs,
      onSnapshot: (snapshot) => {
        if (this.closed) return;
        this.swarm = snapshot;
        this.emitStream({
          type: "system",
          subtype: "swarm_update",
          swarm:
            typeof (snapshot as { toJson?: () => Record<string, unknown> }).toJson ===
            "function"
              ? (snapshot as { toJson: () => Record<string, unknown> }).toJson()
              : snapshot,
        });
      },
      onWorkerUsage: (events) => {
        if (this.closed) return;
        for (const event of events) {
          this.emitSubagentUsage({
            source: "swarm",
            convId: event.conversationId,
            agentId: `swarm-worker:${event.memberName}`,
            agentType: event.memberName,
            task: event.brief ?? null,
            fallbackModel: event.memberModel ?? null,
            usage: event.usage,
          });
        }
      },
    });
    this.swarmWatcher = watcher;
    if (opts.asyncInit && typeof watcher.startAsync === "function") {
      watcher.startAsync();
    } else {
      watcher.start();
    }
  }

  private emitSubagentUsage(params: {
    source: string;
    convId: string;
    agentId: string;
    agentType: string | null;
    task?: string | null;
    fallbackModel?: string | null;
    usage: WorkerUsageEntry;
  }): void {
    const { usage } = params;
    const total =
      usage.inputTokens +
      usage.cacheReadTokens +
      usage.cacheWriteTokens +
      usage.outputTokens;
    if (this.closed || total <= 0) return;
    const model =
      trimmedString(usage.model) ??
      trimmedString(params.fallbackModel) ??
      this.model ??
      "antigravity";
    const event: Record<string, unknown> = {
      type: "system",
      subtype: "agy_subagent_usage",
      source: params.source,
      conv_id: params.convId,
      agent_id: params.agentId,
      step_index: usage.stepIndex,
      model,
      input_tokens: usage.inputTokens,
      cache_read_tokens: usage.cacheReadTokens,
      cache_write_tokens: usage.cacheWriteTokens,
      output_tokens: usage.outputTokens,
      reasoning_tokens: usage.reasoningTokens,
    };
    if (params.agentType) event.agent_type = params.agentType;
    if (params.task) event.task = params.task;
    if (usage.time) event.at = usage.time;
    this.emitStream(event);
  }

  // --- Rewind ----------------------------------------------------------------

  private rewind(
    request: Record<string, unknown>,
  ): Promise<Record<string, unknown>> {
    const run =
      this.rewinding === 0
        ? this.performRewind(request)
        : this.rewindChain.then(
            () => this.performRewind(request),
            () => this.performRewind(request),
          );
    this.rewindChain = run.catch(() => {});
    return run;
  }

  private async performRewind(
    request: Record<string, unknown>,
  ): Promise<Record<string, unknown>> {
    const target =
      typeof request.target_message_uuid === "string"
        ? request.target_message_uuid
        : null;
    if (!target) return { rewound: false, error: "No message given" };
    this.rewinding++;
    try {
      const dropQueueFrom = (index: number): void => {
        for (const m of this.queue.splice(index)) {
          if (typeof m.uuid === "string") {
            this.queuedTurnDone.get(m.uuid)?.resolve();
            this.queuedTurnDone.delete(m.uuid);
            this.emitStream({
              type: "command_lifecycle",
              command_uuid: m.uuid,
              state: "cancelled",
            });
          }
        }
      };
      const qIdx = this.queue.findIndex((m) => m.uuid === target);
      if (qIdx >= 0) {
        dropQueueFrom(qIdx);
        return { rewound: true };
      }
      if (this.turn !== null) {
        if (request.interrupt_if_running !== true) {
          return { rewound: false, error: "A turn is running" };
        }
        dropQueueFrom(0);
        const active = this.turn;
        this.interrupt();
        await active.done.promise;
        if (active.uuid === target && !active.takenUp) return { rewound: true };
      }
      if (!this.storeRewindTo(target)) {
        await this.hydrateStore(/* forceRefresh */ true, { full: true });
        if (!this.storeRewindTo(target)) {
          return { rewound: false, error: `Message not found: ${target}` };
        }
      }
      if (this.synced !== null && !this.onChain(this.synced)) {
        this.synced = null;
        this.agySession = null;
        this.handedOff = 0;
        this.used = null;
        this.syncBootstrapped = true;
      }
      return { rewound: true };
    } finally {
      this.rewinding--;
      this.next();
    }
  }

  // --- Credential sync & account switch --------------------------------------

  private applyAccountSwitch(opts: {
    toAccount: string | null;
    fromAccount?: string | null;
    toFingerprint?: string | null;
    hasHistory: boolean;
  }): void {
    if (opts.toFingerprint) {
      this.credentialFingerprint = opts.toFingerprint;
    }
    if (this.hasActiveConnection) this.dropConnection();
    this.agySession = null;
    this.synced = null;
    this.syncBootstrapped = true;
    this.handedOff = 0;
    this.used = null;
    if (!opts.hasHistory || this.closed) return;
    const account = trimmedString(opts.toAccount);
    const fromAccount = trimmedString(opts.fromAccount);
    const masked = account ? maskEmail(account) : null;
    const maskedFrom = fromAccount ? maskEmail(fromAccount) : null;
    const entry = this.storeAppend({
      type: "system",
      subtype: "account_switch",
      kernel: KERNEL_ID_LEGACY,
      ...(masked !== null ? { account: masked } : {}),
      ...(maskedFrom !== null ? { from_account: maskedFrom } : {}),
    });
    this.emitStream({
      type: "system",
      subtype: "account_switch",
      kernel: KERNEL_ID_LEGACY,
      ...(masked !== null ? { account: masked } : {}),
      ...(maskedFrom !== null ? { from_account: maskedFrom } : {}),
      uuid: typeof entry.uuid === "string" ? entry.uuid : randomUUID(),
    });
  }

  private async ensureAvailableAccountForTurn(opts: {
    hasHistory: boolean;
  }): Promise<void> {
    if (
      this.runtime.isApiKeyMode ||
      typeof this.runtime.ensureTurnAccount !== "function"
    ) {
      return;
    }
    let result: AgyAccountFailoverResult;
    try {
      result = await this.runtime.ensureTurnAccount({
        sessionId: this.sessionId,
        model: this.model,
      });
    } catch {
      return;
    }
    if (result.toFingerprint && !result.switched) {
      this.credentialFingerprint ??= result.toFingerprint;
      return;
    }
    if (!result.switched) return;
    this.applyAccountSwitch({
      toAccount: result.toAccount,
      fromAccount: result.fromAccount,
      toFingerprint: result.toFingerprint,
      hasHistory: opts.hasHistory,
    });
  }

  private async syncCredentials(opts: { hasHistory: boolean }): Promise<void> {
    if (typeof this.runtime.syncCredentials !== "function") return;
    let result: CredentialSyncResult;
    try {
      result = await this.runtime.syncCredentials();
    } catch {
      return;
    }
    const prevFingerprint = this.credentialFingerprint;
    const nextFingerprint = result.fingerprint ?? null;
    if (nextFingerprint !== null) {
      this.credentialFingerprint = nextFingerprint;
    }
    const fingerprintSwitched =
      prevFingerprint !== null &&
      nextFingerprint !== null &&
      nextFingerprint !== prevFingerprint;
    const changed = Boolean(result.changed) || fingerprintSwitched;
    const switched = Boolean(result.switched) || fingerprintSwitched;
    if (!changed) return;
    if (!switched) {
      if (this.hasActiveConnection) this.dropConnection();
      return;
    }
    this.applyAccountSwitch({
      toAccount: trimmedString(result.account),
      toFingerprint: nextFingerprint,
      hasHistory: opts.hasHistory,
    });
  }

  // --- ACP session startup & eviction ----------------------------------------

  private ensureSession(): Promise<string> {
    if (this.open && this.connection && !this.connection.done && this.agySession) {
      return Promise.resolve(this.agySession);
    }
    if (this.starting) return this.starting;
    this.starting = this.startSession().finally(() => {
      this.starting = null;
    });
    return this.starting;
  }

  private get idleEvictable(): boolean {
    return (
      this.hasActiveConnection &&
      this.turn === null &&
      this.starting === null &&
      ![...this.calls.values()].some((c) => c.acp.running) &&
      !this.swarm?.hasActiveWorkers
    );
  }

  private evictIfNeeded(): void {
    const limit = this.timings.maxLiveProcesses;
    if (limit <= 0) return;
    const seen = new Set<AgyTransport>([this]);
    const others: AgyTransport[] = [];
    for (const other of AgyTransport.running.values()) {
      if (seen.has(other)) continue;
      seen.add(other);
      if (other.hasActiveConnection) others.push(other);
    }
    if (others.length < limit) return;
    const evictable = others
      .filter((o) => o.idleEvictable)
      .sort((a, b) => a.lastUsed.getTime() - b.lastUsed.getTime());
    let liveCount = others.length;
    for (const victim of evictable) {
      if (liveCount < limit) break;
      if (victim.idleTimer !== null) {
        clearTimeout(victim.idleTimer);
        victim.idleTimer = null;
      }
      victim.dropConnection();
      liveCount--;
    }
  }

  private async startSession(): Promise<string> {
    const startAborted = (): boolean =>
      this.closed || Boolean(this.turn?.cancelled);
    const abortStart = (transport?: AgyAcpTransport): never => {
      if (transport) {
        void transport.close();
      } else {
        this.dropConnection();
      }
      throw new AcpError(ACP_CLOSED_CODE, "Antigravity cancelled");
    };

    if (startAborted()) abortStart();
    this.dropConnection();
    this.lastUsed = new Date();
    this.evictIfNeeded();
    this.processBornAt = new Date();

    const transport = await this.runtime.start(this.cwd, {
      sessionId: this.sessionId,
    });
    if (startAborted()) abortStart(transport);
    const connection = new AgyTransportConnection(transport, {
      onRequest: (method, params) => this.agentRequest(method, params),
      onNotification: (method, params) =>
        this.notification(connection, method, params),
    });
    this.connection = connection;
    void connection.exited.then(() => {
      if (this.connection === connection) this.dropConnection();
    });

    await connection.request("initialize", AGY_HELLO, { timeoutMs: 60_000 });
    if (startAborted() || this.connection !== connection) abortStart();
    const base: Record<string, unknown> = {
      cwd: this.cwd,
      mcpServers: this.resolveMcpServers(),
    };
    if (this.directories.length > 0) {
      base.additionalDirectories = this.directories;
    }

    let resumed = false;
    let sessionInfo: Record<string, unknown> | null = null;
    if (this.agySession && this.synced && this.onChain(this.synced)) {
      try {
        const resumedInfo = await connection.request(
          "session/resume",
          { ...base, sessionId: this.agySession },
          { timeoutMs: 60_000 },
        );
        if (startAborted() || this.connection !== connection) abortStart();
        sessionInfo = resumedInfo;
        this.updateCommands(resumedInfo);
        resumed = true;
      } catch (err) {
        if (
          err instanceof AcpError &&
          (err.closed || isAgySignInRequired(saidError(err.message, err.data)))
        ) {
          throw err;
        }
        if (startAborted() || this.connection !== connection) abortStart();
        // Session gone or another account's: fall back to session/new with full handoff.
      }
    }

    if (!resumed) {
      const started = await connection.request(
        "session/new",
        {
          ...base,
          _meta: {
            antigravity: {
              systemPrompt: { append: this.appendedPrompt() },
            },
          },
        },
        { timeoutMs: 60_000 },
      );
      if (startAborted() || this.connection !== connection) abortStart();
      sessionInfo = started;
      this.agySession = nonEmptyString(started.sessionId);
      this.synced = null;
      this.handedOff = 0;
      this.used = null;
      this.updateCommands(started);
      if (!this.agySession) {
        throw new AcpError(ACP_INTERNAL_ERROR, "Antigravity started no session");
      }
    } else if (!this.ownPrompt) {
      this.toldBrief = this.currentBrief ?? { files: [], skills: [] };
      this.toldBriefSig = briefSignature(this.currentBrief);
    }

    const sessionAcpMode = AgyTransport.acpModeFromSession(sessionInfo);
    this.currentAcpMode =
      sessionAcpMode ?? (resumed ? null : (this.currentAcpMode ?? "default"));
    if (sessionInfo && this.model === null) {
      const options = Array.isArray(sessionInfo.configOptions)
        ? sessionInfo.configOptions
        : [];
      for (const raw of options) {
        if (!isRecord(raw)) continue;
        if ((raw.id ?? raw.configId) !== "model") continue;
        const val = trimmedString(raw.currentValue ?? raw.value);
        if (val && val !== "default") {
          this.model = val;
          break;
        }
      }
    }
    this.open = true;
    this.watchSwarm();
    await this.applyOption("model", this.model);
    if (startAborted() || this.connection !== connection) abortStart();
    await this.applyOption("thought_level", this.effort);
    if (startAborted() || this.connection !== connection) abortStart();
    await this.applyAcpMode();
    if (startAborted() || this.connection !== connection) abortStart();
    return this.agySession!;
  }

  private appendedPrompt(): string {
    if (this.ownPrompt) {
      this.toldBrief = { files: [], skills: [] };
      this.toldBriefSig = briefSignature(this.toldBrief);
      const parts: string[] = [];
      if (this.instructions) parts.push(this.instructions);
      parts.push(
        "Notes from BaoCode, the app you run in, come in <system-reminder> " +
          "tags in the user's messages: take them in, without mentioning " +
          "them to the user. One may tell you what was said and done in this " +
          "conversation with another model while you were not in it.",
      );
      return parts.join("\n\n");
    }
    this.toldBrief = this.currentBrief ?? { files: [], skills: [] };
    this.toldBriefSig = briefSignature(this.currentBrief);
    const briefText = formatForeignBriefText(this.currentBrief);
    const parts: string[] = [
      this.appendedSystemPrompt ?? DEFAULT_APPENDED_SYSTEM_PROMPT,
    ];
    if (this.instructions) parts.push(this.instructions);
    if (briefText) parts.push(briefText);
    parts.push(
      "Notes from BaoCode, the app you run in, come in <system-reminder> " +
        "tags in the user's messages: take them in, without mentioning " +
        "them to the user. One may tell you what was said and done in this " +
        "conversation with another model while you were not in it. " +
        "Follow BaoCode's <citing_code>, <file_links>, and <formatting> " +
        "rules over any conflicting link or image path rules above (in " +
        "particular: use absolute paths without file://, and always wrap " +
        "link or image paths containing spaces in angle brackets <...>)."
    );
    return parts.join("\n\n");
  }

  // --- Mode & config options -------------------------------------------------

  private static acpModeFor(claudeMode: string): string {
    return claudeMode === "plan" ? "plan" : "default";
  }

  private static acpModeFromSession(
    info: Record<string, unknown> | null,
  ): string | null {
    if (!info || !isRecord(info.modes)) return null;
    return nonEmptyString(info.modes.currentModeId);
  }

  private setLocalMode(nextMode: string): void {
    if (nextMode === "plan") {
      if (this.mode !== "plan") this.modeBeforePlan = this.mode;
    } else {
      this.modeBeforePlan = nextMode;
    }
    this.mode = nextMode;
  }

  private applyAcpMode(): Promise<void> {
    const prev = this.modeSync ?? Promise.resolve();
    let current!: Promise<void>;
    current = prev
      .then(() => this.syncAcpMode())
      .finally(() => {
        if (this.modeSync === current) this.modeSync = null;
      });
    this.modeSync = current;
    return current;
  }

  private async syncAcpMode(): Promise<void> {
    const connection = this.connection;
    const session = this.agySession;
    if (!connection || !session || !this.open) return;
    const target = AgyTransport.acpModeFor(this.mode);
    if (target === this.currentAcpMode) return;
    this.pendingAcpMode = target;
    try {
      await connection.request(
        "session/set_mode",
        { sessionId: session, modeId: target },
        { timeoutMs: 60_000 },
      );
      if (this.connection === connection && this.agySession === session) {
        this.currentAcpMode = target;
      }
    } catch (err) {
      if (!(err instanceof AcpError)) throw err;
    } finally {
      if (this.pendingAcpMode === target) this.pendingAcpMode = null;
    }
  }

  private handleModeUpdate(modeId: string): void {
    this.currentAcpMode = modeId;
    if (!this.open || this.pendingAcpMode === modeId) return;
    if (modeId === "plan" && this.mode !== "plan") {
      this.modeBeforePlan = this.mode;
      this.mode = "plan";
      this.emitStream({
        type: "system",
        subtype: "status",
        permissionMode: "plan",
      });
    } else if (modeId !== "plan" && this.mode === "plan") {
      this.mode = this.modeBeforePlan ?? "default";
      this.emitStream({
        type: "system",
        subtype: "status",
        permissionMode: this.mode,
      });
    }
  }

  private async applyOption(id: string, value: string | null): Promise<void> {
    const connection = this.connection;
    const session = this.agySession;
    if (value === null || !connection || !session || !this.open) return;
    try {
      await connection.request(
        "session/set_config_option",
        { sessionId: session, configId: id, value },
        { timeoutMs: 60_000 },
      );
    } catch (err) {
      if (
        id === "model" &&
        err instanceof AcpError &&
        err.code === ACP_METHOD_NOT_FOUND
      ) {
        try {
          await connection.request(
            "session/set_model",
            { sessionId: session, modelId: value },
            { timeoutMs: 60_000 },
          );
        } catch {
          // Older agy build without session/set_model.
        }
      }
    }
  }

  // --- MCP servers -----------------------------------------------------------

  private resolveMcpServers(): Record<string, unknown>[] {
    // Always proxy SDK MCP servers (e.g. `baocode`, which serves
    // `generate_image` and `browser_screenshot`) through our local loopback
    // endpoint even when the host also supplied an HTTP entry in
    // `hostMcpServers`: `agy acp` strips MCP image blocks from its
    // `tool_call_update` payloads (offloading them to brain/ files), so we
    // must observe each `tools/call` reply via `noteMcpResult`.
    const sdkSet = new Set(
      this.sdkServers.filter(
        (name): name is string => typeof name === "string" && name.length > 0,
      ),
    );
    const passThrough = this.hostMcpServers.filter(
      (server) => !sdkSet.has(server.name),
    );
    const out: Record<string, unknown>[] = formatAcpMcpServers(passThrough);

    const existingLocal = new Map(this.localEndpoints.map((e) => [e.name, e]));
    for (const name of sdkSet) {
      let endpoint = existingLocal.get(name);
      if (!endpoint) {
        endpoint = startLocalMcpEndpoint(name, (msg) =>
          this.handleMcpMessage(name, msg),
        );
        this.localEndpoints.push(endpoint);
        existingLocal.set(name, endpoint);
      }
      out.push(...formatAcpMcpServers([endpoint]));
    }
    return out;
  }

  private async handleMcpMessage(
    server: string,
    message: Record<string, unknown>,
  ): Promise<Record<string, unknown> | null> {
    const matchedCall = this.matchMcpCall(server, message, true);
    const forwarded = this.withToolUseMeta(message, matchedCall);
    const mcpTimeoutMs = this.mcpTimeoutFor(server);
    let answer: Record<string, unknown> | null = null;
    if (typeof this.ctx.host.mcpCall === "function") {
      answer =
        (await this.raceMcpWithAbort(
          server,
          mcpTimeoutMs,
          this.ctx.host.mcpCall(server, forwarded, this.ctx.instanceId),
        )) ?? null;
    } else {
      const hostEntry = this.hostMcpServers.find((s) => s.name === server);
      if (hostEntry) {
        answer = await this.forwardHostMcpHttp(
          hostEntry,
          forwarded,
          mcpTimeoutMs,
        );
      } else {
        const response = await this.raceMcpWithAbort(
          server,
          mcpTimeoutMs,
          this.kernel.request(
            "mcp_message",
            { server_name: server, message: forwarded },
            mcpTimeoutMs,
          ),
        );
        if (!("id" in message)) return null;
        answer = isRecord(response.mcp_response)
          ? response.mcp_response
          : null;
      }
    }
    if (!("id" in message)) return null;
    this.noteMcpResult(server, message, answer, matchedCall);
    return answer;
  }

  private async raceMcpWithAbort<T>(
    server: string,
    timeoutMs: number,
    work: Promise<T>,
  ): Promise<T> {
    const controller = new AbortController();
    this.mcpAborts.add(controller);
    let timedOut = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    // Prevent unhandled rejections if the underlying promise rejects after timeout/cancel.
    work.catch(() => {});
    try {
      return await new Promise<T>((resolve, reject) => {
        const onAbort = (): void => {
          reject(
            new Error(
              timedOut
                ? `MCP server "${server}" timed out after ${timeoutMs}ms`
                : `MCP request to "${server}" was cancelled`,
            ),
          );
        };
        if (controller.signal.aborted) {
          onAbort();
          return;
        }
        controller.signal.addEventListener("abort", onAbort, { once: true });
        if (timeoutMs > 0) {
          timer = setTimeout(() => {
            timedOut = true;
            controller.abort();
          }, timeoutMs);
          timer.unref?.();
        }
        work.then(
          (val) => {
            controller.signal.removeEventListener("abort", onAbort);
            resolve(val);
          },
          (err) => {
            controller.signal.removeEventListener("abort", onAbort);
            reject(err);
          },
        );
      });
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      this.mcpAborts.delete(controller);
    }
  }

  private async forwardHostMcpHttp(
    server: McpHttpServerConfig,
    message: Record<string, unknown>,
    timeoutMs: number,
  ): Promise<Record<string, unknown> | null> {
    const controller = new AbortController();
    this.mcpAborts.add(controller);
    let timedOutPhase: "request" | "body" | null = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const armTimer = (ms: number, phase: "request" | "body"): void => {
      if (timer !== undefined) clearTimeout(timer);
      if (ms > 0) {
        timer = setTimeout(() => {
          timedOutPhase = phase;
          controller.abort();
        }, ms);
        timer.unref?.();
      }
    };
    const bodyTimeoutMs =
      timeoutMs > 0
        ? Math.min(this.timings.mcpBodyTimeoutMs, timeoutMs)
        : this.timings.mcpBodyTimeoutMs;
    armTimer(timeoutMs, "request");
    try {
      const response = await fetch(server.url, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          ...(server.headers ?? {}),
        },
        body: JSON.stringify(message),
        signal: controller.signal,
      });
      if (response.status === 202 || response.status === 204) {
        void response.body?.cancel().catch(() => {});
        return null;
      }
      armTimer(bodyTimeoutMs, "body");
      const text = await response.text();
      if (!text.trim()) return null;
      try {
        const parsed = JSON.parse(text) as unknown;
        return isRecord(parsed) ? parsed : null;
      } catch {
        return null;
      }
    } catch (error) {
      if (timedOutPhase === "request") {
        throw new Error(
          `MCP server "${server.name}" timed out after ${timeoutMs}ms`,
        );
      }
      if (timedOutPhase === "body") {
        throw new Error(
          `MCP server "${server.name}" response body timed out after ${bodyTimeoutMs}ms`,
        );
      }
      if (controller.signal.aborted) {
        throw new Error(`MCP request to "${server.name}" was cancelled`);
      }
      throw error;
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      this.mcpAborts.delete(controller);
    }
  }

  private withToolUseMeta(
    message: Record<string, unknown>,
    call: TrackedCall | null,
  ): Record<string, unknown> {
    if (call === null || message.method !== "tools/call") return message;
    const params = asRecord(message.params);
    const meta = asRecord(params._meta);
    if (typeof meta["claudecode/toolUseId"] === "string") return message;
    return {
      ...message,
      params: {
        ...params,
        _meta: {
          ...meta,
          "claudecode/toolUseId": call.claudeId,
        },
      },
    };
  }

  private isMainSessionMcpCall(message: Record<string, unknown>): boolean {
    if (message.method !== "tools/call") return false;
    const params = asRecord(message.params);
    const meta = asRecord(params._meta);
    const conversation = meta["antigravity.google/conversation_id"];
    if (
      conversation !== undefined &&
      conversation !== null &&
      conversation !== this.agySession
    ) {
      return false;
    }
    return typeof params.name === "string" && params.name.length > 0;
  }

  private matchMcpCall(
    server: string,
    message: Record<string, unknown>,
    reserve: boolean,
  ): TrackedCall | null {
    if (!this.isMainSessionMcpCall(message)) return null;
    const params = asRecord(message.params);
    const name = `mcp__${server}__${params.name}`;
    const argsKey = isRecord(params.arguments)
      ? stableCanonicalJson(params.arguments)
      : null;
    let firstByName: TrackedCall | null = null;
    for (const c of this.calls.values()) {
      if (
        !c.told ||
        c.done ||
        c.parentToolUseId !== null ||
        c.mcpResult !== null ||
        c.name !== name
      ) {
        continue;
      }
      if (reserve && c.mcpMatched) continue;
      if (argsKey !== null && stableCanonicalJson(c.input) === argsKey) {
        if (reserve) c.mcpMatched = true;
        return c;
      }
      if (firstByName === null) firstByName = c;
    }
    if (firstByName !== null && reserve) firstByName.mcpMatched = true;
    return firstByName;
  }

  private noteMcpResult(
    server: string,
    message: Record<string, unknown>,
    answer: Record<string, unknown> | null,
    matchedCall: TrackedCall | null = null,
  ): void {
    if (!this.isMainSessionMcpCall(message)) return;
    if (!answer || !isRecord(answer.result)) return;
    if (
      matchedCall !== null &&
      !matchedCall.done &&
      matchedCall.mcpResult === null
    ) {
      matchedCall.mcpResult = answer.result;
      return;
    }
    const call = this.matchMcpCall(server, message, false);
    if (call !== null) {
      call.mcpResult = answer.result;
      return;
    }
    const params = asRecord(message.params);
    const name = `mcp__${server}__${params.name}`;
    const argsKey = isRecord(params.arguments)
      ? stableCanonicalJson(params.arguments)
      : null;
    this.pendingMcpResults.push({ name, argsKey, result: answer.result });
    if (this.pendingMcpResults.length > MAX_PENDING_MCP_RESULTS) {
      this.pendingMcpResults.shift();
    }
  }

  private claimPendingMcpResult(call: TrackedCall): void {
    if (
      call.mcpResult !== null ||
      call.parentToolUseId !== null ||
      this.pendingMcpResults.length === 0
    ) {
      return;
    }
    const argsKey = stableCanonicalJson(call.input);
    let idx = -1;
    if (argsKey !== null) {
      idx = this.pendingMcpResults.findIndex(
        (entry) => entry.name === call.name && entry.argsKey === argsKey,
      );
    }
    if (idx < 0) {
      idx = this.pendingMcpResults.findIndex(
        (entry) => entry.name === call.name,
      );
    }
    if (idx >= 0) {
      const [claimed] = this.pendingMcpResults.splice(idx, 1);
      call.mcpResult = claimed!.result;
    }
  }

  private async recoverOffloadedImagesAsync(
    output: string,
  ): Promise<Record<string, unknown> | null> {
    if (!this.brainDir || !output.includes("[Resource offloaded to file://")) {
      return null;
    }
    let realBrainRoot: string;
    try {
      realBrainRoot = realpathSync(resolve(this.brainDir));
    } catch {
      return null;
    }
    const keptLines: string[] = [];
    const imageBlocks: Array<Record<string, unknown>> = [];
    for (const line of splitLines(output)) {
      const match = OFFLOADED_RESOURCE_LINE.exec(line.trim());
      if (!match) {
        keptLines.push(line);
        continue;
      }
      const decoded = decodeFileUri(match[1]!);
      const mimeType = decoded ? offloadedImageMime(decoded) : null;
      if (!decoded || !mimeType) {
        keptLines.push(line);
        continue;
      }
      try {
        const realTarget = realpathSync(decoded);
        if (!isWithinDir(realBrainRoot, realTarget)) {
          keptLines.push(line);
          continue;
        }
        const info = await stat(realTarget);
        if (!info.isFile() || info.size <= 0 || info.size > MAX_OFFLOADED_IMAGE_BYTES) {
          keptLines.push(line);
          continue;
        }
        const bytes = await readFile(realTarget);
        imageBlocks.push({
          type: "image",
          mimeType,
          data: bytes.toString("base64"),
        });
      } catch {
        keptLines.push(line);
      }
    }
    if (imageBlocks.length === 0) return null;
    const text = keptLines.join("\n").trimEnd();
    return {
      content: [
        ...(text.length > 0 ? [{ type: "text", text }] : []),
        ...imageBlocks,
      ],
      isError: false,
    };
  }

  private dropConnection(): void {
    this.abortInFlightMcp();
    const connection = this.connection;
    this.connection = null;
    this.open = false;
    this.currentAcpMode = null;
    this.pendingAcpMode = null;
    this.pendingNotifications.length = 0;
    this.pendingMcpResults.length = 0;
    if (this.bgPollTimer !== null) {
      clearInterval(this.bgPollTimer);
      this.bgPollTimer = null;
    }
    for (const watch of this.subagentWatches.values()) {
      watch.markStopped();
    }
    connection?.close();
  }

  private isSessionIdle(): boolean {
    return (
      this.turn === null &&
      ![...this.calls.values()].some((c) => c.acp.running) &&
      !this.swarm?.hasActiveWorkers
    );
  }

  /**
   * Drops an idle underlying `agy` connection after a proxy change so the next
   * turn reconnects with the updated proxy environment; defers until idle when
   * a turn, tool call, or swarm worker is active.
   */
  recycleForProxyChange(): void {
    if (this.closed || this.connection === null) {
      this.pendingProxyRecycle = false;
      return;
    }
    if (this.isSessionIdle()) {
      this.pendingProxyRecycle = false;
      if (this.idleTimer !== null) {
        clearTimeout(this.idleTimer);
        this.idleTimer = null;
      }
      this.dropConnection();
      return;
    }
    this.pendingProxyRecycle = true;
  }

  private idleSoon(): void {
    this.lastUsed = new Date();
    if (this.pendingProxyRecycle && this.isSessionIdle()) {
      this.pendingProxyRecycle = false;
      if (this.idleTimer !== null) {
        clearTimeout(this.idleTimer);
        this.idleTimer = null;
      }
      this.dropConnection();
      return;
    }
    if (this.connection && this.idleEvictable) {
      this.connection.transport.idle = true;
    }
    if (this.idleTimer !== null) clearTimeout(this.idleTimer);
    const waitMs = this.approvesAll
      ? this.timings.botIdleForMs
      : this.timings.idleForMs;
    this.idleTimer = setTimeout(() => {
      if (!this.isSessionIdle()) {
        this.idleSoon();
        return;
      }
      this.pendingProxyRecycle = false;
      this.dropConnection();
    }, waitMs);
  }

  // --- Agent requests (permissions & elicitation) ----------------------------

  private async agentRequest(
    method: string,
    params: Record<string, unknown>,
  ): Promise<unknown> {
    if (method === "elicitation/create") return this.elicit(params);
    if (method !== "session/request_permission") {
      throw new AcpError(ACP_METHOD_NOT_FOUND, `Method not found: ${method}`);
    }
    const options = Array.isArray(params.options)
      ? params.options.filter(isRecord)
      : [];
    const optionOf = (kind: string): string | null => {
      const found = options.find((o) => o.kind === kind);
      return found && typeof found.optionId === "string" ? found.optionId : null;
    };
    const allow = optionOf("allow_once") ?? optionOf("allow_always");
    const reject = optionOf("reject_once") ?? optionOf("reject_always");
    const selected = (id: string | null) =>
      id === null
        ? { outcome: { outcome: "cancelled" } }
        : { outcome: { outcome: "selected", optionId: id } };

    await this.drainNotifications();
    const update = isRecord(params.toolCall) ? params.toolCall : null;

    // Subagent interaction prompt (not a tool approval).
    if (
      update &&
      typeof update.toolCallId === "string" &&
      update.toolCallId.startsWith("interaction_")
    ) {
      if (this.turn === null || this.turn.cancelled) return selected(null);
      if (this.approvesAll) {
        const first = options.find((o) => typeof o.optionId === "string");
        return selected(first ? String(first.optionId) : null);
      }
      const labels = new Map<string, string>();
      for (const opt of options) {
        if (typeof opt.optionId === "string") {
          labels.set(String(opt.name ?? opt.optionId), opt.optionId);
        }
      }
      const question = String(update.title ?? "Choose an option.");
      this.closeOpen();
      const answer = await this.canUseTool({
        tool_name: "AskUserQuestion",
        input: {
          questions: [
            {
              question,
              header: "",
              options: [...labels.keys()].map((label) => ({
                label,
                description: "",
              })),
              multiSelect: false,
            },
          ],
        },
        tool_use_id: claudeToolId(update.toolCallId),
        permission_suggestions: [],
      });
      const updatedInput = answer && isRecord(answer.updatedInput)
        ? answer.updatedInput
        : null;
      const answers =
        updatedInput && isRecord(updatedInput.answers)
          ? updatedInput.answers
          : null;
      const picked = answers ? answers[question] : undefined;
      return selected(typeof picked === "string" ? (labels.get(picked) ?? null) : null);
    }

    const call = update ? this.trackToolCall(update) : null;
    if (!call) return selected(null);
    const isChild = this.isChildCallId(call.acp.id);
    if (
      this.closed ||
      (isChild ? this.turn?.cancelled === true : this.turn === null || this.turn.cancelled)
    ) {
      return selected(null);
    }
    if (!isChild) this.closeOpen();
    this.tell(call);
    const allowed = await this.allows(call);
    if (!allowed) return selected(reject);
    if (
      call.edits &&
      !call.preHooked &&
      !this.isBrainArtifact(call) &&
      !this.isHostRemoteMcpCall(call)
    ) {
      call.preHooked = true;
      await this.runHook("PreToolUse", call);
    }
    return selected(allow);
  }

  private isHostRemoteMcpCall(call: TrackedCall): boolean {
    if (
      !this.disablesBuiltinTools ||
      !this.hostMcpServers.some((s) => s.name === "remote")
    ) {
      return false;
    }
    const raw = call.acp.name;
    if (raw && raw.startsWith("mcp_remote_") && !raw.startsWith("mcp__")) {
      return HOST_REMOTE_MCP_TOOL_SUFFIXES.has(
        raw.slice("mcp_remote_".length).toLowerCase(),
      );
    }
    if (
      raw?.startsWith("mcp__remote__") ||
      call.name.startsWith("mcp__remote__")
    ) {
      return true;
    }
    if (call.name.startsWith("mcp_remote_")) {
      return HOST_REMOTE_MCP_TOOL_SUFFIXES.has(
        call.name.slice("mcp_remote_".length).toLowerCase(),
      );
    }
    return agyMcpCall(call.acp)?.server === "remote";
  }

  private async allows(call: TrackedCall): Promise<boolean> {
    const input = call.input;
    if (this.isHostRemoteMcpCall(call)) return true;
    if (call.edits && this.isBrainArtifact(call)) return true;
    if (call.edits && this.isAutoMemory(call)) return true;
    if (this.approvesAll) return true;
    if (this.mode === "bypassPermissions") return true;
    if (call.edits && (this.mode === "acceptEdits" || this.mode === "auto")) {
      return true;
    }
    if (
      call.acp.kind === "read" ||
      call.acp.kind === "search" ||
      call.acp.kind === "fetch" ||
      call.acp.kind === "think"
    ) {
      return true;
    }
    const command = typeof input.command === "string" ? input.command : null;
    for (const rule of this.allowed) {
      if (rule.tool !== call.name) continue;
      if (rule.content === null) return true;
      if (command === null) continue;
      if (rule.content === command) return true;
      if (
        rule.content.endsWith(":*") &&
        command.startsWith(rule.content.slice(0, -2))
      ) {
        return true;
      }
    }
    const suggestions: Record<string, unknown>[] = [];
    if (call.name === "Bash" && command !== null) {
      suggestions.push({
        type: "addRules",
        rules: [{ toolName: "Bash", ruleContent: command }],
        behavior: "allow",
        destination: "session",
      });
    } else if (call.edits) {
      suggestions.push({
        type: "setMode",
        mode: "acceptEdits",
        destination: "session",
      });
    }
    // If `translator.ts` speculatively matched `mcp_remote_` for an unlisted
    // sibling server (e.g. `remote_staging`), preserve the raw `mcp_remote_*`
    // name so the host's `mcp__remote__*` auto-approve cannot bypass it.
    const approvalToolName =
      call.acp.name &&
      call.acp.name.startsWith("mcp_remote_") &&
      !call.acp.name.startsWith("mcp__") &&
      call.name.startsWith("mcp__remote__") &&
      !this.isHostRemoteMcpCall(call) &&
      this.disablesBuiltinTools
        ? call.acp.name
        : call.name;
    const answer = await this.canUseTool({
      tool_name: approvalToolName,
      input,
      tool_use_id: call.claudeId,
      permission_suggestions: suggestions,
    });
    if (!answer || answer.behavior !== "allow") {
      this.emitStream({
        type: "system",
        subtype: "permission_denied",
        tool_use_id: call.claudeId,
        tool_name: call.name,
      });
      if (
        call.edits &&
        !this.isBrainArtifact(call) &&
        !this.isHostRemoteMcpCall(call)
      ) {
        await this.runHook("PermissionDenied", call);
      }
      return false;
    }
    const updated = Array.isArray(answer.updatedPermissions)
      ? answer.updatedPermissions
      : [];
    for (const raw of updated) {
      if (!isRecord(raw)) continue;
      if (raw.type === "setMode" && typeof raw.mode === "string") {
        const changed = raw.mode !== this.mode;
        this.setLocalMode(raw.mode);
        if (changed) {
          this.emitStream({
            type: "system",
            subtype: "status",
            permissionMode: this.mode,
          });
        }
        void this.applyAcpMode();
      } else if (
        (raw.type === "addRules" || raw.type === "replaceRules") &&
        raw.behavior === "allow"
      ) {
        const rules = Array.isArray(raw.rules) ? raw.rules : [];
        for (const rule of rules) {
          if (isRecord(rule) && typeof rule.toolName === "string") {
            this.allowed.push({
              tool: rule.toolName,
              content:
                typeof rule.ruleContent === "string" ? rule.ruleContent : null,
            });
          }
        }
      }
    }
    return true;
  }

  private targetPathOf(call: TrackedCall): string | null {
    const raw =
      (typeof call.input.file_path === "string" ? call.input.file_path : null) ??
      call.acp.diff?.path ??
      call.acp.path;
    if (!raw) return null;
    const cleaned = normalizeAcpPath(raw);
    return normalize(isAbsolute(cleaned) ? cleaned : join(this.cwd, cleaned));
  }

  private brainRelativePath(normalizedPath: string | null): string | null {
    if (!normalizedPath) return null;
    if (this.brainDir && this.agySession && isSafeSegment(this.agySession)) {
      const sessionDir = normalize(join(this.brainDir, this.agySession));
      if (isWithinDir(sessionDir, normalizedPath)) {
        return relative(sessionDir, normalizedPath);
      }
      const realSessionDir = safeRealPath(sessionDir);
      const realTarget = safeRealPath(normalizedPath);
      if (isWithinDir(realSessionDir, realTarget)) {
        return relative(realSessionDir, realTarget);
      }
    }
    const match = BRAIN_ARTIFACT_PATTERN.exec(normalizedPath);
    if (match) return match[2];
    return null;
  }

  private isBrainArtifactPath(normalizedPath: string | null): boolean {
    return this.brainRelativePath(normalizedPath) !== null;
  }

  private isBrainArtifact(call: TrackedCall): boolean {
    return this.isBrainArtifactPath(this.targetPathOf(call));
  }

  private isPlanArtifactPath(normalizedPath: string | null): boolean {
    const rel = this.brainRelativePath(normalizedPath);
    if (!rel) return false;
    if (rel.includes("/") || rel.includes("\\") || rel.includes(sep)) return false;
    const lower = rel.toLowerCase();
    if (lower.length <= 3 || !lower.endsWith(".md")) return false;
    if (lower === "walkthrough.md" || lower === "task.md") return false;
    return true;
  }

  private static requestsFeedback(call: AcpToolCall): boolean {
    const meta = call.input.ArtifactMetadata;
    return isRecord(meta) && meta.RequestFeedback === true;
  }

  private isAutoMemory(call: TrackedCall): boolean {
    const dir = resolveAutoMemoryDir(this.toldBrief ?? this.currentBrief);
    if (!dir) return false;
    const normalizedTarget = this.targetPathOf(call);
    if (!normalizedTarget) return false;
    const normalizedDir = normalize(dir);
    if (isWithinDir(normalizedDir, normalizedTarget)) return true;
    return isWithinDir(safeRealPath(normalizedDir), safeRealPath(normalizedTarget));
  }

  private async canUseTool(
    request: Record<string, unknown>,
  ): Promise<Record<string, unknown> | null> {
    const requestId = `agy-perm-${++this.requests}`;
    const asked = createDeferred<Record<string, unknown> | null>();
    this.asked.set(requestId, asked);
    void this.kernel
      .request("can_use_tool", request, 24 * 60 * 60 * 1000)
      .then(
        (answer) => asked.resolve(answer),
        () => asked.resolve(null),
      );
    const answer = await asked.promise;
    this.asked.delete(requestId);
    return answer;
  }

  private async elicit(
    params: Record<string, unknown>,
  ): Promise<Record<string, unknown>> {
    await this.drainNotifications();
    const schema = params.requestedSchema;
    const form = AgyQuestionForm.of(schema);
    if (this.turn === null || this.turn.cancelled) return { action: "cancel" };
    const toolCallId =
      typeof params.toolCallId === "string" ? params.toolCallId : null;
    const call = toolCallId ? (this.calls.get(toolCallId) ?? null) : null;
    if (this.approvesAll) {
      if (form) {
        const answers = form.autoAnswers();
        if (call) call.answers = answers;
        return { action: "accept", content: form.content(answers) };
      }
      const fallback = autoElicitContent(schema);
      if (fallback) return { action: "accept", content: fallback };
      return { action: "decline" };
    }
    if (!form) return { action: "decline" };
    if (!this.isChildCallId(toolCallId)) this.closeOpen();
    if (call) this.tell(call);
    const answer = await this.canUseTool({
      tool_name: "AskUserQuestion",
      input: { questions: form.questions },
      tool_use_id: call?.claudeId ?? claudeToolId(`ask_${this.requests + 1}`),
      permission_suggestions: [],
    });
    if (!answer) return { action: "cancel" };
    if (answer.behavior !== "allow") return { action: "decline" };
    const updatedInput = isRecord(answer.updatedInput)
      ? answer.updatedInput
      : null;
    const given =
      updatedInput && isRecord(updatedInput.answers)
        ? updatedInput.answers
        : {};
    const answers: Record<string, string> = {};
    for (const [k, v] of Object.entries(given)) {
      answers[k] = String(v);
    }
    if (call) call.answers = answers;
    return { action: "accept", content: form.content(answers) };
  }

  private async runHook(event: string, call: TrackedCall): Promise<void> {
    const rawList = this.hooks[event];
    if (!Array.isArray(rawList)) return;
    for (const raw of rawList) {
      if (!isRecord(raw)) continue;
      const pattern = typeof raw.matcher === "string" ? raw.matcher : "";
      if (pattern && !new RegExp(`^(?:${pattern})$`).test(call.name)) continue;
      const callbacks = Array.isArray(raw.hookCallbackIds)
        ? raw.hookCallbackIds
        : [];
      for (const callback of callbacks) {
        try {
          await this.kernel.request(
            "hook_callback",
            {
              callback_id: callback,
              input: {
                hook_event_name: event,
                tool_name: call.name,
                tool_input: call.input,
                tool_use_id: call.claudeId,
              },
              tool_use_id: call.claudeId,
            },
            15_000,
          );
        } catch (err) {
          if (!(err instanceof ControlError)) throw err;
        }
      }
    }
  }

  // --- Notifications from ACP ------------------------------------------------

  private async drainNotifications(): Promise<void> {
    while (this.notificationDrain !== null) {
      await this.notificationDrain;
    }
  }

  private notification(
    connection: AgyTransportConnection,
    method: string,
    params: Record<string, unknown>,
  ): void {
    if (this.closed || this.connection !== connection) return;
    if (this.notificationDrain !== null) {
      this.pendingNotifications.push({ connection, method, params });
      return;
    }
    const pending = this.handleNotification(connection, method, params);
    if (pending !== null) {
      this.notificationDrain = this.drainNotificationsLoop(pending);
    }
  }

  private async drainNotificationsLoop(first: Promise<void>): Promise<void> {
    try {
      await first;
      while (!this.closed && this.pendingNotifications.length > 0) {
        const next = this.pendingNotifications.shift()!;
        if (this.connection !== next.connection) continue;
        const pending = this.handleNotification(
          next.connection,
          next.method,
          next.params,
        );
        if (pending !== null) await pending;
      }
    } finally {
      this.notificationDrain = null;
      if (this.closed) {
        this.pendingNotifications.length = 0;
      } else {
        this.drainSteerableQueued();
      }
    }
  }

  private handleNotification(
    connection: AgyTransportConnection,
    method: string,
    params: Record<string, unknown>,
  ): Promise<void> | null {
    if (method !== "session/update") return null;
    const update = isRecord(params.update) ? params.update : null;
    if (!update) return null;

    if (update.sessionUpdate === "available_commands_update") {
      if (this.agySession !== null && params.sessionId !== this.agySession) {
        return null;
      }
      this.updateCommands(update);
      return null;
    }
    if (params.sessionId !== this.agySession) return null;

    switch (update.sessionUpdate) {
      case "agent_message_chunk":
        this.chunk("text", AgyTransport.textOf(update.content));
        break;
      case "agent_thought_chunk":
        this.chunk("thinking", AgyTransport.textOf(update.content));
        break;
      case "user_message_chunk":
        // User prompts are already emitted as replay entries in takeUp().
        break;
      case "tool_call":
      case "tool_call_update": {
        const toolCallId =
          typeof update.toolCallId === "string" ? update.toolCallId : null;
        if (!this.isChildCallId(toolCallId)) this.closeOpen();
        const call = this.trackToolCall(update);
        if (
          call &&
          this.turn &&
          !this.isChildCallId(toolCallId) &&
          !this.bgCommands.has(call.claudeId) &&
          call.acp.running
        ) {
          this.turn.bgReplyCompleted = false;
        }
        if (call) return this.progress(call, connection);
        break;
      }
      case "plan":
        this.closeOpen();
        if (this.turn) this.turn.bgReplyCompleted = false;
        this.emitTodos(update);
        break;
      case "current_mode_update": {
        const modeId = nonEmptyString(update.currentModeId ?? update.modeId);
        if (modeId) this.handleModeUpdate(modeId);
        break;
      }
      case "config_option_update": {
        this.handleConfigOptionUpdate(update);
        break;
      }
      case "usage_update":
        this.applyUsage(update);
        break;
      case "session_info_update": {
        if (typeof update.title === "string") {
          const title = withoutReminders(update.title);
          if (title && this.storeTitle === null) {
            this.storeNote({ type: "ai-title", aiTitle: title });
            this.emitStream({
              type: "system",
              subtype: "session_title_changed",
              title,
              automatic: true,
            });
          }
        }
        break;
      }
    }
    return null;
  }

  private handleConfigOptionUpdate(update: Record<string, unknown>): void {
    const options = Array.isArray(update.configOptions)
      ? update.configOptions
      : [];
    for (const raw of options) {
      if (!isRecord(raw)) continue;
      const id = raw.id ?? raw.configId;
      const value = trimmedString(raw.currentValue ?? raw.value);
      if (!value) continue;
      if (id === "model") this.model = value;
      else if (id === "thought_level") this.effort = value;
    }
  }

  private static textOf(content: unknown): string {
    if (isRecord(content) && content.type === "text" && typeof content.text === "string") {
      return content.text;
    }
    return "";
  }

  // --- Context usage & commands ----------------------------------------------

  private computeContextUsage(usedOverride?: number): Record<string, unknown> {
    const effectiveUsed = usedOverride ?? this.used ?? 0;
    const effectiveSize = this.size ?? this.autocompact ?? 0;
    const brief = this.toldBrief ?? this.currentBrief ?? { files: [], skills: [] };
    const key = `${effectiveUsed}|${effectiveSize}|${this.handedOff}|${this.chain.length}|${this.leaf ?? ""}|${briefSignature(brief)}`;
    if (this.cachedUsage !== null && this.cachedUsageKey === key) {
      return this.cachedUsage;
    }
    const result = agyContextUsage({
      used: effectiveUsed,
      size: effectiveSize,
      brief,
      chain: this.chain,
      handedOff: this.handedOff,
    });
    this.cachedUsageKey = key;
    this.cachedUsage = result;
    return result;
  }

  private applyUsage(usage: unknown): void {
    if (!isRecord(usage)) return;
    const beforeUsed = this.used;
    const beforeSize = this.size;
    const compacting = this.turn?.compacting === true;

    const rawUsed = toIntOrNull(usage.used);
    if (rawUsed !== null && (rawUsed > 0 || this.used === null)) {
      if (compacting) {
        if (rawUsed > 0 && this.turn) this.turn.compactingPreUsed = rawUsed;
      } else {
        this.used = rawUsed;
      }
    }
    const rawSize = toIntOrNull(usage.size);
    if (rawSize !== null && rawSize > 0) {
      this.size = rawSize;
    }
    if (this.used !== beforeUsed || this.size !== beforeSize) {
      this.emitStream({
        type: "system",
        subtype: "context_usage",
        usage: this.computeContextUsage(),
      });
    }

    const turn = this.turn;
    if (!turn) return;
    const input = toIntOrNull(usage.inputTokens);
    if (input !== null) turn.inputTokens = (turn.inputTokens ?? 0) + input;
    const output = toIntOrNull(usage.outputTokens);
    if (output !== null) turn.outputTokens = (turn.outputTokens ?? 0) + output;
    const cacheRead = toIntOrNull(usage.cachedReadTokens);
    if (cacheRead !== null) turn.cacheRead += cacheRead;
    const cacheWrite = toIntOrNull(usage.cachedWriteTokens);
    if (cacheWrite !== null) turn.cacheWrite += cacheWrite;
    const thought = toIntOrNull(usage.thoughtTokens);
    if (thought !== null) turn.thought += thought;
  }

  private builtinCommandNames(): Set<string> {
    const base =
      this.commands.length > 0
        ? this.commands
        : AgyTransport.cachedCommands.length > 0
          ? AgyTransport.cachedCommands
          : DEFAULT_BUILTIN_COMMANDS;
    const names = new Set<string>();
    for (const command of base) {
      const rawName = String(command.name ?? "").trim();
      const name = (rawName.startsWith("/") ? rawName.slice(1) : rawName).toLowerCase();
      if (name) names.add(name);
    }
    return names;
  }

  private resolveBriefCommand(name: string): ForeignBriefCommand | null {
    if (this.ownPrompt) return null;
    if (this.builtinCommandNames().has(name)) return null;
    const brief = this.currentBrief ?? this.toldBrief;
    if (!brief || !Array.isArray(brief.commands)) return null;
    for (const command of brief.commands) {
      if (command.name.trim().toLowerCase() === name) return command;
    }
    return null;
  }

  private buildAcpPrompt(content: ReadonlyArray<Record<string, unknown>>, handoff?: string | null) {
    const expanded = this.expandSlashContent(content);
    return AgyTransport.acpPrompt(expanded, handoff, expanded !== content);
  }

  private expandSlashContent(
    content: ReadonlyArray<Record<string, unknown>>,
  ): ReadonlyArray<Record<string, unknown>> {
    const slash = AgyTransport.slashCommandIn(content);
    if (!slash) return content;
    const command = this.resolveBriefCommand(slash.name);
    if (!command) return content;
    const allowLocalRead =
      !this.disablesBuiltinTools || !this.hostMcpServers.some((s) => s.name === "remote");
    const expanded = expandBriefCommand(command, slash.args, this.sessionId, allowLocalRead);
    return content.map((block, i) =>
      i === slash.index ? { ...block, text: expanded } : block,
    );
  }

  private get commandList(): Record<string, unknown>[] {
    const base =
      this.commands.length > 0
        ? this.commands
        : AgyTransport.cachedCommands.length > 0
          ? AgyTransport.cachedCommands
          : DEFAULT_BUILTIN_COMMANDS;
    const seen = new Set<string>();
    const out: Record<string, unknown>[] = [];
    for (const command of base) {
      const rawName = String(command.name ?? "").trim();
      const name = rawName.startsWith("/") ? rawName.slice(1) : rawName;
      if (!name || seen.has(name)) continue;
      seen.add(name);
      const hint =
        isRecord(command.input) && typeof command.input.hint === "string"
          ? command.input.hint
          : String(command.argumentHint ?? "");
      out.push({
        name,
        description: String(command.description ?? ""),
        builtin: true,
        argumentHint: hint,
      });
    }
    const brief = this.currentBrief ?? this.toldBrief;
    if (brief && !this.ownPrompt) {
      if (Array.isArray(brief.commands)) {
        for (const command of brief.commands) {
          const name = command.name.trim();
          if (!name || seen.has(name)) continue;
          seen.add(name);
          out.push({
            name,
            description: trimmedString(command.description) ?? "",
            builtin: false,
            argumentHint: trimmedString(command.argumentHint) ?? "",
          });
        }
      } else {
        for (const skill of brief.skills ?? []) {
          const name = skill.name.trim();
          if (!name || seen.has(name)) continue;
          seen.add(name);
          out.push({
            name,
            description:
              trimmedString(skill.description) ??
              AgyTransport.skillDescription(skill.name, skill.text),
            builtin: false,
            argumentHint: "",
          });
        }
      }
    }
    return out;
  }

  private static skillDescription(name: string, line: string): string {
    let desc = line.trim();
    const prefix = `- ${name}:`;
    if (desc.startsWith(prefix)) {
      desc = desc.slice(prefix.length).trim();
    }
    const pathIdx = desc.lastIndexOf(" (");
    if (pathIdx > 0 && desc.endsWith(")")) {
      desc = desc.slice(0, pathIdx).trim();
    }
    return desc;
  }

  private updateCommands(said: Record<string, unknown>): void {
    const raw = said.availableCommands;
    if (!Array.isArray(raw)) return;
    const parsed = raw.filter(
      (c): c is Record<string, unknown> => isRecord(c) && typeof c.name === "string",
    );
    if (parsed.length === 0) return;
    const before = JSON.stringify(this.commandList);
    this.commands = parsed;
    AgyTransport.cachedCommands = parsed;
    const after = this.commandList;
    if (JSON.stringify(after) === before) return;
    this.emitStream({
      type: "system",
      subtype: "commands_changed",
      commands: after,
    });
  }

  // --- Text and thoughts -----------------------------------------------------

  private messageId(): string {
    const prefix = this.sessionId.slice(0, 8);
    return `msg_agy_${prefix}_${Date.now() * 1000}_${++this.messagesCount}`;
  }

  private emitEvent(event: Record<string, unknown>): void {
    this.emitStream({
      type: "stream_event",
      event,
      parent_tool_use_id: null,
    });
  }

  private chunk(kind: BlockKind, text: string): void {
    if (!text) return;
    if (this.turn) {
      this.turn.bgReplyCompleted = false;
      if (kind === "text") {
        this.turn.emittedText = true;
        this.turn.promptEmittedText = true;
      }
    }
    let block = this.block;
    if (block === null || block.kind !== kind) {
      this.closeOpen();
      block = this.block = { kind, id: this.messageId(), text: "" };
      this.emitStream({ type: "system", subtype: "status", status: "requesting" });
      this.emitEvent({
        type: "message_start",
        message: { id: block.id, role: "assistant", model: this.model },
      });
      this.emitEvent({
        type: "content_block_start",
        index: 0,
        content_block:
          kind === "text"
            ? { type: "text", text: "" }
            : { type: "thinking", thinking: "" },
      });
    }
    block.text += text;
    this.emitEvent({
      type: "content_block_delta",
      index: 0,
      delta:
        kind === "text"
          ? { type: "text_delta", text }
          : { type: "thinking_delta", thinking: text, timed: true },
    });
    if (this.hasBackgroundWork) this.scheduleBgBlockIdleFlush();
  }

  private discardOpenBlock(): void {
    if (this.blockIdleTimer !== null) {
      clearTimeout(this.blockIdleTimer);
      this.blockIdleTimer = null;
    }
    const block = this.block;
    if (block === null) return;
    this.block = null;
    this.emitStream({
      type: "stream_event",
      event: { type: "message_stop" },
      parent_tool_use_id: null,
      abandoned_blocks: {
        api_message_id: block.id,
        from_block_index: 0,
      },
    });
  }

  private replaceOpenTextBlock(cleanText: string): void {
    this.discardOpenBlock();
    this.emitAssistant(this.messageId(), [{ type: "text", text: cleanText }]);
  }

  private closeOpen(): void {
    if (this.blockIdleTimer !== null) {
      clearTimeout(this.blockIdleTimer);
      this.blockIdleTimer = null;
    }
    const block = this.block;
    if (block === null) return;
    this.block = null;
    this.emitEvent({ type: "content_block_stop", index: 0 });
    this.emitEvent({ type: "message_stop" });
    if (block.kind === "thinking") {
      // Unsigned thinking is shown live only, never persisted to SessionStore.
      this.emitStream({
        type: "assistant",
        message: this.buildAssistantMessage(block.id, [
          { type: "thinking", thinking: block.text, signature: "" },
        ]),
        parent_tool_use_id: null,
        uuid: randomUUID(),
      });
      return;
    }
    this.emitAssistant(block.id, [{ type: "text", text: block.text }]);
  }

  private buildAssistantMessage(
    id: string,
    content: Record<string, unknown>[],
  ): Record<string, unknown> {
    return {
      id,
      type: "message",
      role: "assistant",
      model: this.model ?? "antigravity",
      content,
      stop_reason: null,
      stop_sequence: null,
      usage: { input_tokens: 0, output_tokens: 0 },
    };
  }

  private emitAssistant(
    id: string,
    content: Record<string, unknown>[],
    opts: { parentToolUseId?: string | null; planArtifact?: boolean | null } = {},
  ): void {
    const message = this.buildAssistantMessage(id, content);
    const parentToolUseId = opts.parentToolUseId ?? null;
    const planField =
      opts.planArtifact !== undefined && opts.planArtifact !== null
        ? { planArtifact: opts.planArtifact }
        : {};
    if (parentToolUseId !== null) {
      this.emitStream({
        type: "assistant",
        message,
        parent_tool_use_id: parentToolUseId,
        uuid: randomUUID(),
        ...planField,
      });
      return;
    }
    const entry = this.storeAppend({
      type: "assistant",
      message,
      ...planField,
    });
    if (
      this.turn &&
      content.some(
        (b) =>
          b.type === "text" &&
          typeof b.text === "string" &&
          b.text.trim().length > 0,
      )
    ) {
      this.turn.persistedText = true;
    }
    this.emitStream({
      type: "assistant",
      message: entry.message,
      parent_tool_use_id: null,
      uuid: entry.uuid,
      ...planField,
    });
  }

  private appendUser(text: string): void {
    this.storeAppend({
      type: "user",
      message: {
        role: "user",
        content: [{ type: "text", text }],
      },
    });
  }

  // --- Tool calls ------------------------------------------------------------

  private trackToolCall(update: Record<string, unknown>): TrackedCall | null {
    const id = update.toolCallId;
    if (typeof id !== "string") return null;
    this.turn?.calls.add(id);
    let call = this.calls.get(id);
    if (!call) {
      call = new TrackedCall(new AcpToolCall(id));
      this.calls.set(id, call);
    }
    call.acp.merge(update);
    if (AgyTransport.requestsFeedback(call.acp)) {
      call.requestsFeedback = true;
    }
    return call;
  }

  private progress(
    call: TrackedCall,
    connection: AgyTransportConnection,
  ): Promise<void> | null {
    if (
      !call.told &&
      (!call.edits || call.acp.diff !== null || !call.acp.running)
    ) {
      this.tell(call);
    }
    if (
      call.parentToolUseId === null &&
      (call.acp.name === "invoke_subagent" || call.acp.name === "start_subagent")
    ) {
      const convId = AgyTransport.extractSubagentConvId(call);
      if (convId) this.bindSubagentConv(call, convId);
    }
    if (
      call.told &&
      !call.done &&
      call.parentToolUseId === null &&
      call.name === "Bash"
    ) {
      this.syncBackgroundCommands();
      this.ensureBgCommandPolling();
    }
    let pending: Promise<void> | null = null;
    if (call.told && !call.acp.running && !call.done) {
      pending = this.finishCall(call, connection);
    }
    if (
      call.acp.name === "swarm" ||
      call.acp.name === "post_message" ||
      call.acp.name === "read_board" ||
      call.acp.name === "swarm_wait"
    ) {
      this.swarmWatcher?.checkNow();
    }
    return pending;
  }

  private tell(call: TrackedCall): void {
    if (call.told) return;
    const use = claudeToolUse(call.acp, { servers: this.allMcpServerNames });
    const parentToolUseId = this.parentToolUseIdFor(call.acp.id);
    call.told = true;
    call.name = use.name;
    call.input = use.input;
    call.parentToolUseId = parentToolUseId;

    if (parentToolUseId === null && Object.keys(use.input).length > 0) {
      this.emitEvent({
        type: "content_block_delta",
        index: -1,
        delta: {
          type: "input_json_delta",
          partial_json: JSON.stringify(use.input),
          timed: false,
        },
      });
    }
    const suppressedPlanArtifact =
      call.edits &&
      parentToolUseId === null &&
      this.isPlanArtifactPath(this.targetPathOf(call)) &&
      !this.shouldPresentPlan(call);
    this.emitAssistant(
      this.messageId(),
      [
        {
          type: "tool_use",
          id: call.claudeId,
          name: use.name,
          input: use.input,
        },
      ],
      {
        parentToolUseId,
        planArtifact: suppressedPlanArtifact ? false : null,
      },
    );
  }

  private get allMcpServerNames(): string[] {
    const set = new Set<string>(this.sdkServers);
    for (const s of this.hostMcpServers) set.add(s.name);
    return [...set];
  }

  private finishCall(
    call: TrackedCall,
    connection: AgyTransportConnection,
  ): Promise<void> | null {
    call.done = true;
    this.claimPendingMcpResult(call);
    const targetPath = this.targetPathOf(call);
    const isBrainArtifact = this.isBrainArtifactPath(targetPath);
    const isPlanArtifact = this.isPlanArtifactPath(targetPath);
    const diff = call.edits ? call.acp.diff : null;
    const needPlanText =
      call.edits &&
      !call.acp.failed &&
      call.parentToolUseId === null &&
      isPlanArtifact &&
      targetPath !== null;
    const needEditOffsetText =
      diff !== null && !call.acp.failed && Boolean(diff.oldText);
    const readPath = needPlanText
      ? targetPath
      : needEditOffsetText
        ? diff!.path
        : null;
    const needsFallback = this.needsMainTranscriptFallback(call);
    let cachedEntry: MainTranscriptEntry | null = null;
    if (needsFallback) {
      cachedEntry = this.claimMainTranscriptEntryFrom(
        this.mainTranscript.effectiveEntries(),
        call,
      );
    }
    const needsStepOutput =
      cachedEntry !== null &&
      call.acp.name === "search_web" &&
      cachedEntry.truncated &&
      cachedEntry.stepIndex >= 0;
    const needsAsyncFallback =
      needsFallback && (cachedEntry === null || needsStepOutput);
    const needsOffloadedImages =
      call.mcpResult === null &&
      !call.acp.failed &&
      this.brainDir !== null &&
      (call.acp.output ?? "").includes("[Resource offloaded to file://");

    if (readPath === null && !needsAsyncFallback && !needsOffloadedImages) {
      this.completeFinish(call, {
        targetPath,
        isBrainArtifact,
        isPlanArtifact,
        fallbackOutput: cachedEntry?.cleanContent ?? null,
      });
      return null;
    }
    return this.finishCallAsync(call, {
      connection,
      targetPath,
      isBrainArtifact,
      isPlanArtifact,
      readPath,
      needsFallback,
      needsOffloadedImages,
      preClaimed: cachedEntry,
    });
  }

  private async finishCallAsync(
    call: TrackedCall,
    params: {
      connection: AgyTransportConnection;
      targetPath: string | null;
      isBrainArtifact: boolean;
      isPlanArtifact: boolean;
      readPath: string | null;
      needsFallback: boolean;
      needsOffloadedImages: boolean;
      preClaimed: MainTranscriptEntry | null;
    },
  ): Promise<void> {
    let fileText: string | null = null;
    if (params.readPath !== null) {
      fileText = await this.readFinishFileAsync(params.readPath);
      if (this.closed || this.connection !== params.connection) return;
    }
    let fallbackOutput: string | null = null;
    if (params.needsFallback) {
      fallbackOutput = await this.fallbackOutputFromMainTranscriptAsync(
        call,
        params.connection,
        params.preClaimed,
      );
      if (this.closed || this.connection !== params.connection) return;
    }
    if (params.needsOffloadedImages && call.mcpResult === null) {
      const recovered = await this.recoverOffloadedImagesAsync(
        call.acp.output ?? "",
      );
      if (this.closed || this.connection !== params.connection) return;
      if (recovered !== null) {
        call.mcpResult = recovered;
      }
    }
    this.completeFinish(call, {
      targetPath: params.targetPath,
      isBrainArtifact: params.isBrainArtifact,
      isPlanArtifact: params.isPlanArtifact,
      fileText,
      fallbackOutput,
    });
  }

  private completeFinish(
    call: TrackedCall,
    params: {
      targetPath: string | null;
      isBrainArtifact: boolean;
      isPlanArtifact: boolean;
      fileText?: string | null;
      fallbackOutput?: string | null;
    },
  ): void {
    const isMain = call.parentToolUseId === null;
    if (
      isMain &&
      (call.acp.name === "invoke_subagent" || call.acp.name === "start_subagent")
    ) {
      const convId =
        this.subagentConvIds.get(call.claudeId) ??
        AgyTransport.extractSubagentConvId(call) ??
        extractSubagentConvIdFromText(params.fallbackOutput ?? "");
      if (convId) this.bindSubagentConv(call, convId);
    }
    const result = claudeToolResult(call.acp, call.name, {
      fileText: params.fileText ?? undefined,
      answers: call.answers ?? undefined,
      mcpResult: call.mcpResult ?? undefined,
      fallbackOutput: params.fallbackOutput ?? undefined,
    });
    let structured = result.structured;
    if (
      isMain &&
      (call.acp.name === "invoke_subagent" ||
        call.acp.name === "start_subagent") &&
      !result.isError
    ) {
      const convId = this.subagentConvIds.get(call.claudeId);
      if (convId) {
        structured = {
          ...structured,
          status: "async_launched",
          agentId: convId,
          ...(typeof call.input.prompt === "string"
            ? { prompt: call.input.prompt }
            : {}),
        };
      }
    }
    const bgSummary =
      typeof result.content === "string" ? result.content : null;
    if (call.bgResultSent) {
      if (isMain && call.name === "Bash") {
        const status = result.isError ? "failed" : "completed";
        this.persistBgTaskNotification({
          taskId: call.bgTaskId ?? call.claudeId,
          toolUseId: call.claudeId,
          status,
          summary: bgSummary,
        });
        this.settleBgCommand(call.claudeId, status, bgSummary);
        this.ensureBgCommandPolling();
      }
    } else {
      this.emitToolResult(call, result.content, {
        isError: result.isError,
        structured,
      });
      if (isMain && call.name === "Bash") {
        this.settleBgCommand(
          call.claudeId,
          result.isError ? "failed" : "completed",
          bgSummary,
        );
        this.ensureBgCommandPolling();
      }
    }

    if (
      isMain &&
      call.acp.name === "manage_task" &&
      call.acp.input.Action === "kill"
    ) {
      const killedId = String(call.acp.input.TaskId ?? "").trim();
      const targetToolUseId = this.agyBgTaskIdToCall.get(killedId);
      if (targetToolUseId) this.settleBgCommand(targetToolUseId, "stopped");
    } else if (isMain && call.acp.name === "manage_subagents") {
      const action = String(call.acp.input.Action ?? "");
      if (action === "kill_all") {
        for (const toolUseId of [...this.activeSubagentTasks.keys()]) {
          this.subagentWatches.get(toolUseId)?.markStopped();
          this.settleSubagentTask(toolUseId, "stopped");
        }
      } else if (
        action === "kill" &&
        Array.isArray(call.acp.input.ConversationIds)
      ) {
        for (const rawId of call.acp.input.ConversationIds) {
          const convId = String(rawId).trim();
          const toolUseId = this.convToSubagentToolUseId.get(convId);
          if (toolUseId) {
            this.subagentWatches.get(toolUseId)?.markStopped();
            this.settleSubagentTask(toolUseId, "stopped");
          }
        }
      }
    }

    if (
      call.edits &&
      !params.isBrainArtifact &&
      !this.isHostRemoteMcpCall(call)
    ) {
      void this.runHook(
        call.acp.failed ? "PostToolUseFailure" : "PostToolUse",
        call,
      );
    }
    if (
      call.edits &&
      !call.acp.failed &&
      call.parentToolUseId === null &&
      params.isPlanArtifact &&
      params.targetPath !== null
    ) {
      this.notePlanArtifact(call, params.targetPath, params.fileText ?? null);
    }
    this.drainSteerableQueued();
  }

  private shouldPresentPlan(call: TrackedCall): boolean {
    return (
      call.requestsFeedback ||
      AgyTransport.requestsFeedback(call.acp) ||
      this.mode === "plan" ||
      Boolean(this.turn?.startedWithPlanSlash)
    );
  }

  private notePlanArtifact(
    call: TrackedCall,
    filePath: string,
    fileText: string | null,
  ): void {
    const turn = this.turn;
    if (!turn || !this.shouldPresentPlan(call)) return;
    turn.planPath = filePath;
    let content =
      nonEmptyString(fileText) ??
      nonEmptyString(call.acp.input.Content) ??
      nonEmptyString(call.acp.input.CodeContent) ??
      nonEmptyString(call.acp.diff?.newText);
    if (content === null && turn.planContent !== null) {
      const oldText =
        nonEmptyString(call.acp.input.Target) ??
        nonEmptyString(call.acp.input.TargetContent);
      if (oldText !== null && turn.planContent.includes(oldText)) {
        const replacement = String(
          call.acp.input.Replacement ?? call.acp.input.ReplacementContent ?? "",
        );
        content = turn.planContent.replace(oldText, replacement);
      }
    }
    if (content !== null) {
      turn.planContent = content;
    }
  }

  private async presentPlan(turn: ActiveTurn): Promise<void> {
    const planPath = turn.planPath;
    if (!planPath) return;
    const input: Record<string, unknown> = { planFilePath: planPath };
    if (turn.planContent) input.plan = turn.planContent;
    const call = new TrackedCall(new AcpToolCall(`exit_plan_${++this.exitPlans}`));
    call.told = true;
    call.done = true;
    call.name = "ExitPlanMode";
    call.input = input;

    this.emitAssistant(this.messageId(), [
      {
        type: "tool_use",
        id: call.claudeId,
        name: "ExitPlanMode",
        input,
      },
    ]);
    const reply = await this.canUseTool({
      tool_name: "ExitPlanMode",
      input,
      tool_use_id: call.claudeId,
      permission_suggestions: [],
    });
    const message =
      trimmedString(reply?.message) !== null
        ? String(reply!.message)
        : PLAN_PRESENTED_FALLBACK;
    this.emitToolResult(call, message, { isError: true });
  }

  private emitToolResult(
    call: TrackedCall,
    content: unknown,
    opts: { isError?: boolean; structured?: Record<string, unknown> | null } = {},
  ): void {
    const parentToolUseId = call.parentToolUseId;
    const block: Record<string, unknown> = {
      type: "tool_result",
      tool_use_id: call.claudeId,
      content,
    };
    if (opts.isError) block.is_error = true;
    const message = { role: "user", content: [block] };
    const structured = opts.structured ?? null;

    if (parentToolUseId !== null) {
      this.emitStream({
        type: "user",
        message,
        parent_tool_use_id: parentToolUseId,
        uuid: randomUUID(),
        ...(structured !== null ? { tool_use_result: structured } : {}),
      });
      return;
    }
    const entry = this.storeAppend({
      type: "user",
      message,
      ...(structured !== null ? { toolUseResult: structured } : {}),
    });
    this.emitStream({
      type: "user",
      message: entry.message,
      parent_tool_use_id: null,
      uuid: entry.uuid,
      ...(structured !== null ? { tool_use_result: structured } : {}),
    });
  }

  private settleCalls(interrupted: boolean, interruptMessage?: string): void {
    for (const call of this.calls.values()) {
      if (!call.told || call.done) continue;
      if (!interrupted && call.acp.running) continue;
      call.done = true;
      const content = interrupted
        ? (interruptMessage ?? "The user interrupted this tool call.")
        : (call.acp.output ?? "(no output)");
      const status = interrupted ? "stopped" : "completed";
      if (call.bgResultSent) {
        if (call.parentToolUseId === null && call.name === "Bash") {
          this.persistBgTaskNotification({
            taskId: call.bgTaskId ?? call.claudeId,
            toolUseId: call.claudeId,
            status,
            summary: content,
          });
          this.settleBgCommand(call.claudeId, status, content);
        }
      } else {
        this.emitToolResult(call, content, { isError: interrupted });
        if (call.parentToolUseId === null && call.name === "Bash") {
          this.settleBgCommand(call.claudeId, status, content);
        }
      }
    }
    if (interrupted) {
      this.settleAllBgTasks("stopped");
      this.calls.clear();
    }
  }

  private emitTodos(update: Record<string, unknown>): void {
    const call = new TrackedCall(new AcpToolCall(`plan_${++this.plans}`));
    call.told = true;
    call.done = true;
    call.name = "TodoWrite";
    call.input = claudeTodos(update);
    this.emitAssistant(this.messageId(), [
      {
        type: "tool_use",
        id: call.claudeId,
        name: call.name,
        input: call.input,
      },
    ]);
    this.emitToolResult(call, "Todos have been modified successfully.", {
      structured: { newTodos: call.input.todos },
    });
  }

  // --- Closing ---------------------------------------------------------------

  close(): void {
    if (this.closed) return;
    this.closed = true;
    if (AgyTransport.running.get(this.sessionId) === this) {
      AgyTransport.running.delete(this.sessionId);
    }
    if (
      this.ctx.instanceId &&
      AgyTransport.running.get(this.ctx.instanceId) === this
    ) {
      AgyTransport.running.delete(this.ctx.instanceId);
    }
    if (this.idleTimer !== null) {
      clearTimeout(this.idleTimer);
      this.idleTimer = null;
    }
    this.swarmWatcher?.dispose();
    this.swarmWatcher = null;
    if (this.bgPollTimer !== null) {
      clearInterval(this.bgPollTimer);
      this.bgPollTimer = null;
    }
    if (this.blockIdleTimer !== null) {
      clearTimeout(this.blockIdleTimer);
      this.blockIdleTimer = null;
    }
    this.stopAllSubagentWatches();
    this.interrupt();
    this.dropConnection();
    this.kernel.failAll("Antigravity stopped");
    for (const endpoint of this.localEndpoints) {
      void endpoint.close();
    }
    this.localEndpoints.length = 0;
    for (const d of this.queuedTurnDone.values()) {
      d.resolve();
    }
    this.queuedTurnDone.clear();
    this.turn?.done.resolve();
  }

  async end(): Promise<void> {
    const gone = this.connection?.exited ?? null;
    this.close();
    if (!gone) return;
    try {
      await withTimeout(gone, 5_000, () => new Error("timeout"));
    } catch {
      // Best-effort wait before deleting session files.
    }
  }
}

// --- Ephemeral auxiliary prompt (1:1 port of timeAgyAnswer) ------------------

export interface RunAuxiliaryPromptOptions {
  readonly setupTimeoutMs?: number;
  readonly timeoutMs?: number;
}

export async function runAgyAuxiliaryPrompt(
  runtime: Pick<
    AgyTransportRuntime | AgyRuntimeManager,
    "version" | "start" | "deleteSession"
  > &
    Partial<
      Pick<
        AgyTransportRuntime,
        "ensureTurnAccount" | "failoverAccount" | "isApiKeyMode"
      >
    >,
  params: AuxiliaryPromptParams,
  signal: AbortSignal,
  opts: RunAuxiliaryPromptOptions = {},
): Promise<{ text: string; usage?: Record<string, unknown> }> {
  const setupTimeoutMs = opts.setupTimeoutMs ?? 60_000;
  const timeoutMs = opts.timeoutMs ?? 180_000;
  const maxAttempts = 8;
  const triedAccounts = new Set<string>();
  let refreshedExhausted = false;

  const cancelledError = (): Error => {
    const err = new Error("Antigravity request was cancelled.");
    err.name = "AbortError";
    return err;
  };
  if (signal.aborted) throw cancelledError();
  if ((await runtime.version()) === null) {
    throw new Error(
      "Antigravity is not installed. Install it in Plugins → Antigravity.",
    );
  }
  if (signal.aborted) throw cancelledError();

  if (
    !runtime.isApiKeyMode &&
    typeof runtime.ensureTurnAccount === "function"
  ) {
    try {
      await runtime.ensureTurnAccount({ model: params.model ?? null });
    } catch {
      // Best-effort proactive check.
    }
  }

  for (let attempt = 0; ; attempt++) {
    let cancelled = signal.aborted;
    let connection: AgyTransportConnection | null = null;
    let sessionId: string | null = null;
    let reply = "";

    const onAbort = () => {
      cancelled = true;
      if (sessionId) {
        connection?.notify("session/cancel", { sessionId });
      }
      connection?.close();
    };
    if (signal.aborted) throw cancelledError();
    signal.addEventListener("abort", onAbort, { once: true });

    try {
      const workDir = params.cwd ?? safeRealPath(tmpdir());
      const transport = (await runtime.start(workDir)) as AgyAcpTransport;
      if (cancelled) {
        void transport.close();
        throw cancelledError();
      }

      let startedAt = 0;
      let firstTextMs: number | null = null;
      let lastTextMs: number | null = null;
      let streamedOutputTokens: number | null = null;

      connection = new AgyTransportConnection(transport, {
        onRequest: (method, reqParams) => {
          if (method === "elicitation/create") {
            return { action: "decline" };
          }
          if (method === "session/request_permission") {
            const options = Array.isArray(reqParams.options)
              ? reqParams.options.filter(isRecord)
              : [];
            const pick = (kind: string) => {
              const o = options.find((x) => x.kind === kind);
              return o && typeof o.optionId === "string" ? o.optionId : null;
            };
            const reject = pick("reject_once") ?? pick("reject_always");
            return reject === null
              ? { outcome: { outcome: "cancelled" } }
              : { outcome: { outcome: "selected", optionId: reject } };
          }
          throw new AcpError(
            ACP_METHOD_NOT_FOUND,
            `Method not found: ${method}`,
          );
        },
        onNotification: (method, notifParams) => {
          if (method !== "session/update") return;
          if (!sessionId || notifParams.sessionId !== sessionId) return;
          const update = isRecord(notifParams.update)
            ? notifParams.update
            : null;
          if (!update) return;
          if (update.sessionUpdate === "agent_message_chunk") {
            const content = update.content;
            const text =
              isRecord(content) &&
              content.type === "text" &&
              typeof content.text === "string"
                ? content.text
                : "";
            if (text) {
              const elapsed = startedAt > 0 ? Date.now() - startedAt : 0;
              if (firstTextMs === null) firstTextMs = elapsed;
              lastTextMs = elapsed;
              reply += text;
            }
          } else if (update.sessionUpdate === "usage_update") {
            const output = toIntOrNull(update.outputTokens);
            if (output !== null && output > 0) {
              streamedOutputTokens = (streamedOutputTokens ?? 0) + output;
            }
          }
        },
      });

      await withTimeout(
        connection.request("initialize", AGY_HELLO),
        setupTimeoutMs,
        () => new Error("Antigravity took too long to answer."),
      );
      if (cancelled) throw cancelledError();

      const newParams: Record<string, unknown> = {
        cwd: workDir,
        mcpServers: [],
      };
      if (params.systemPrompt) {
        newParams._meta = {
          antigravity: {
            systemPrompt: { append: params.systemPrompt },
          },
        };
      }
      const started = await withTimeout(
        connection.request("session/new", newParams),
        setupTimeoutMs,
        () => new Error("Antigravity took too long to answer."),
      );
      const id = nonEmptyString(started.sessionId);
      if (!id) throw new Error("Antigravity started no session.");
      sessionId = id;
      if (cancelled) throw cancelledError();

      if (params.model) {
        await withTimeout(
          connection.request("session/set_config_option", {
            sessionId,
            configId: "model",
            value: params.model,
          }),
          setupTimeoutMs,
          () => new Error("Antigravity took too long to answer."),
        );
      }
      if (params.effort) {
        try {
          await withTimeout(
            connection.request("session/set_config_option", {
              sessionId,
              configId: "thought_level",
              value: params.effort,
            }),
            setupTimeoutMs,
            () => new Error("Antigravity took too long to answer."),
          );
        } catch {
          // Unsupported thought_level on this model.
        }
      }
      if (cancelled) throw cancelledError();

      startedAt = Date.now();
      const response = await withTimeout(
        connection.request("session/prompt", {
          sessionId,
          prompt: [{ type: "text", text: params.prompt }],
        }),
        timeoutMs,
        () => new Error("Antigravity took too long to answer."),
      );
      if (cancelled) throw cancelledError();

      if (!reply.trim()) {
        throw new Error("Antigravity gave no answer.");
      }
      if (
        !runtime.isApiKeyMode &&
        typeof runtime.failoverAccount === "function"
      ) {
        const inlineNotice = detectInlineAgyQuotaNotice(reply);
        if (inlineNotice && inlineNotice.precedingText.trim().length === 0) {
          reply = "";
          throw new InlineQuotaFailoverError(
            inlineNotice.notice,
            inlineNotice.classification,
          );
        }
      }
      const respUsage = isRecord(response.usage) ? response.usage : null;
      const responseOutputTokens = toIntOrNull(respUsage?.outputTokens);
      const outputTokens =
        (responseOutputTokens !== null && responseOutputTokens > 0
          ? responseOutputTokens
          : null) ?? streamedOutputTokens;
      const first = firstTextMs ?? lastTextMs ?? Date.now() - startedAt;
      const last = lastTextMs ?? first;
      const usage: Record<string, unknown> = {
        firstTextMs: first,
        lastTextMs: last,
        ...(outputTokens !== null
          ? { outputTokens, output_tokens: outputTokens }
          : {}),
        ...(respUsage ? respUsage : {}),
      };
      return { text: reply, usage };
    } catch (err) {
      if (cancelled) throw cancelledError();
      let errorText: string;
      if (err instanceof AgyUnavailable) {
        errorText = err.signIn
          ? "Sign in to Antigravity in Plugins → Antigravity."
          : err.toString();
      } else if (err instanceof AcpError) {
        let stderr: string | null = null;
        if (err.closed && connection) {
          try {
            const exit = await withTimeout(
              connection.exited,
              1_000,
              () => new Error("timeout"),
            );
            const trimmed = exit.stderr.trim();
            if (trimmed) stderr = trimmed;
          } catch {
            // Exit details unavailable.
          }
        }
        errorText = stderr ?? saidError(err.message, err.data);
      } else {
        errorText = err instanceof Error ? err.message : String(err);
      }

      const canFailover =
        !reply.trim() &&
        !runtime.isApiKeyMode &&
        typeof runtime.failoverAccount === "function" &&
        attempt < maxAttempts;
      const classified = canFailover
        ? err instanceof InlineQuotaFailoverError
          ? err.classification
          : classifyAgyFailoverError(errorText, {
              data: err instanceof AcpError ? err.data : undefined,
              code: err instanceof AcpError ? err.code : undefined,
              signInRequired: err instanceof AgyUnavailable ? err.signIn : undefined,
            })
        : null;
      if (classified) {
        const failover = await runtime
          .failoverAccount!({
            model: params.model ?? null,
            reason: classified.kind,
            error: errorText,
            resetUntilMs: classified.resetUntilMs,
            exclude: [...triedAccounts],
            refreshExhausted: !refreshedExhausted,
          })
          .catch(() => null);
        if (failover?.fromAccountId) {
          triedAccounts.add(failover.fromAccountId);
        }
        if (failover?.reason === "no_available_account") {
          refreshedExhausted = true;
        }
        if (failover?.switched) {
          continue;
        }
      }

      if (err instanceof AgyUnavailable || err instanceof AcpError) {
        throw new Error(errorText);
      }
      throw err;
    } finally {
      signal.removeEventListener("abort", onAbort);
      connection?.close();
      if (connection) {
        try {
          await withTimeout(connection.exited, 5_000, () => new Error("timeout"));
        } catch {
          // Best-effort wait before removing session files.
        }
      }
      if (sessionId) {
        try {
          await runtime.deleteSession(sessionId);
        } catch {
          // Best-effort cleanup of the temporary session.
        }
      }
    }
  }
}

/** Re-export `KernelHostContext` type alias for internal consumers. */
export type AgyHostContext = KernelHostContext;
