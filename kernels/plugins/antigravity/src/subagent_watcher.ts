import {
  closeSync,
  lstatSync,
  openSync,
  readSync,
  realpathSync,
  statSync,
  type BigIntStats,
} from "node:fs";
import { open, stat } from "node:fs/promises";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import {
  WorkerTranscriptAccumulator,
  type MemberTranscriptSummary,
  type SwarmWorkerStep,
  type WorkerUsageEntry,
} from "./swarm_model.ts";
import { normalizeAcpPath } from "./translator.ts";

/** Matches a subagent conversation UUID in tool output or transcript text. */
export const SUBAGENT_CONV_ID_PATTERN =
  /conversation_?id["\s:=]+([0-9a-f-]{36})/i;

/** Matches a child-conversation prefix (`<uuid>[:/_]`) on forwarded ACP tool call IDs. */
export const CHILD_CALL_CONV_PREFIX =
  /^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})[:/_]/;

/** Matches Antigravity's background command task ID line. */
export const BG_TASK_ID_PATTERN =
  /background task with task id:\s*([^\s"]+)/i;

/** Matches Antigravity's background command log file URI line. */
export const BG_TASK_LOG_PATTERN =
  /Task logs are available at:\s*(file:\/\/[^\s]+)/i;

const TIMESTAMP_HEADER_LINE =
  /^(?:Created|Completed) At:\s*\d{4}-\d{2}-\d{2}T.*$/;

const SEARCH_WEB_SUMMARY_HEADER_PATTERN =
  /^The search for "(.+)" returned the following summary:/;

/** Tools whose results `agy acp` may omit over ACP and require main-transcript fallback. */
export const MAIN_TRANSCRIPT_FALLBACK_TOOLS = new Set<string>([
  "search_web",
  "manage_task",
  "manage_subagents",
  "define_subagent",
  "schedule",
  "invoke_subagent",
  "start_subagent",
  "list_resources",
  "read_resource",
]);

const utf8Lossy = new TextDecoder("utf-8", { fatal: false });
const utf8Strict = new TextDecoder("utf-8", { fatal: true });

/** Splits text into lines matching Dart's `LineSplitter().convert`. */
export function splitLines(text: string): string[] {
  if (text.length === 0) return [];
  const lines: string[] = [];
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text.charCodeAt(i);
    if (ch === 0x0a) {
      lines.push(text.slice(start, i));
      start = i + 1;
    } else if (ch === 0x0d) {
      lines.push(text.slice(start, i));
      if (i + 1 < text.length && text.charCodeAt(i + 1) === 0x0a) {
        i++;
      }
      start = i + 1;
    }
  }
  if (start < text.length) {
    lines.push(text.slice(start));
  }
  return lines;
}

/** Extracts a subagent conversation UUID from free-form tool output text. */
export function extractSubagentConvIdFromText(text: string): string | null {
  if (!text) return null;
  return SUBAGENT_CONV_ID_PATTERN.exec(text)?.[1] ?? null;
}

/** Decodes a `file://` URI into a normalized local filesystem path, or `null` if invalid. */
export function decodeFileUri(rawUri: string): string | null {
  try {
    return normalizeAcpPath(fileURLToPath(rawUri));
  } catch {
    return null;
  }
}

/** Decodes JSON-encoded string argument values stored in Antigravity transcripts. */
export function decodeTranscriptArg(value: unknown): unknown {
  if (typeof value !== "string") return value;
  const trimmed = value.trim();
  if (!trimmed) return value;
  if (
    (trimmed.startsWith('"') && trimmed.endsWith('"')) ||
    (trimmed.startsWith("{") && trimmed.endsWith("}")) ||
    (trimmed.startsWith("[") && trimmed.endsWith("]")) ||
    trimmed === "true" ||
    trimmed === "false"
  ) {
    try {
      return JSON.parse(trimmed);
    } catch {
      return value;
    }
  }
  return value;
}

const TRUNCATED_ARG_SUFFIX = /\n<truncated \d+ bytes>$/;

/**
 * Decodes a truncated JSON string prefix (without its closing quote, after
 * stripping `\n<truncated N bytes>`). Drops any incomplete trailing escape
 * sequence so `JSON.parse` yields the exact decoded prefix of the original
 * string.
 */
function decodeTruncatedJsonStringPrefix(rawPrefix: string): string | null {
  if (!rawPrefix.startsWith('"')) return null;
  let body = rawPrefix.slice(1);
  const partialUnicode = /\\u[0-9a-fA-F]{0,3}$/.exec(body);
  if (partialUnicode) {
    let bs = 0;
    for (let i = partialUnicode.index - 1; i >= 0 && body[i] === "\\"; i--) {
      bs++;
    }
    if (bs % 2 === 0) {
      body = body.slice(0, partialUnicode.index);
    }
  }
  let trailingBs = 0;
  for (let i = body.length - 1; i >= 0 && body[i] === "\\"; i--) {
    trailingBs++;
  }
  if (trailingBs % 2 === 1) {
    body = body.slice(0, -1);
  }
  try {
    const parsed: unknown = JSON.parse(`"${body}"`);
    return typeof parsed === "string" ? parsed : null;
  } catch {
    return null;
  }
}

/**
 * Compares an untruncated ACP tool argument against a transcript tool argument
 * that may have been truncated with `\n<truncated N bytes>` in compact
 * `transcript.jsonl`.
 */
export function transcriptArgMatches(
  expected: string,
  actual: unknown,
): boolean {
  const exp = expected.trim();
  if (!exp) return true;
  if (typeof actual !== "string") {
    const act = String(actual ?? "").trim();
    return !act || exp === act;
  }
  if (!TRUNCATED_ARG_SUFFIX.test(actual)) {
    const act = actual.trim();
    return !act || exp === act;
  }
  const rawPrefix = actual.replace(TRUNCATED_ARG_SUFFIX, "");
  const decodedPrefix = decodeTruncatedJsonStringPrefix(rawPrefix);
  const candidates =
    decodedPrefix !== null ? [decodedPrefix, rawPrefix] : [rawPrefix];
  for (const prefix of candidates) {
    if (!prefix) continue;
    if (expected.startsWith(prefix)) return true;
    const trimmedPrefix = prefix.trimStart();
    if (trimmedPrefix.length > 0 && exp.startsWith(trimmedPrefix)) return true;
  }
  return false;
}

/** Strips leading `Created At:` / `Completed At:` headers from transcript content. */
export function stripTranscriptTimestamps(raw: string): string {
  const lines = splitLines(raw);
  let start = 0;
  while (
    start < lines.length &&
    (lines[start].trim().length === 0 ||
      TIMESTAMP_HEADER_LINE.test(lines[start].trim()))
  ) {
    start++;
  }
  return lines.slice(start).join("\n").trim();
}

/** Extracts the original search query from a `search_web` transcript summary header. */
export function searchWebQueryFromContent(cleanContent: string): string | null {
  const nl = cleanContent.indexOf("\n");
  const firstLine = nl >= 0 ? cleanContent.slice(0, nl) : cleanContent;
  return (
    SEARCH_WEB_SUMMARY_HEADER_PATTERN.exec(firstLine.trim())?.[1]?.trim() ??
    null
  );
}

const DRIVE_PREFIX = /^[A-Za-z]:/;

/**
 * Returns true when `segment` is a single non-traversing path component
 * (matching `swarm_watcher.ts`).
 */
export function isSafeSegment(segment: string): boolean {
  if (segment.length === 0 || segment === "." || segment === "..") return false;
  if (
    segment.includes("/") ||
    segment.includes("\\") ||
    segment.includes("\0")
  ) {
    return false;
  }
  if (DRIVE_PREFIX.test(segment)) return false;
  return true;
}

function isWithinDir(root: string, candidate: string): boolean {
  const rel = relative(root, candidate);
  return (
    rel === "" ||
    (rel !== ".." &&
      !rel.startsWith(`..${sep}`) &&
      !rel.startsWith("../") &&
      !rel.startsWith("..\\") &&
      !isAbsolute(rel))
  );
}

function resolveBrainRootSync(brainDir: string): string | null {
  if (!brainDir || brainDir.includes("\0")) return null;
  try {
    const resolved = realpathSync(resolve(brainDir));
    return statSync(resolved).isDirectory() ? resolved : null;
  } catch {
    return null;
  }
}

/**
 * Resolves `<brainDir>/<firstSegment>/<...rest>` while verifying that every
 * segment passes {@link isSafeSegment} and every existing path prefix (including
 * symlinks) resolves inside the canonical `brainDir`. Dangling symlinks,
 * escaping symlinks, and missing/non-directory `brainDir` roots fail closed
 * (`null`).
 */
export function resolveContainedBrainPath(
  brainDir: string | null | undefined,
  firstSegment: string | null | undefined,
  ...rest: string[]
): string | null {
  if (!brainDir || !firstSegment || !isSafeSegment(firstSegment)) return null;
  for (const segment of rest) {
    if (!isSafeSegment(segment)) return null;
  }
  const realRoot = resolveBrainRootSync(brainDir);
  if (!realRoot) return null;

  const segments = [firstSegment, ...rest];
  let current = realRoot;
  for (const segment of segments) {
    current = join(current, segment);
    try {
      lstatSync(current);
    } catch (err) {
      if (isEnoent(err)) {
        // Remaining segments do not exist yet; safe because every segment was
        // validated and every existing ancestor resolved inside `realRoot`.
        return join(realRoot, ...segments);
      }
      return null;
    }
    try {
      const resolved = realpathSync(current);
      if (!isWithinDir(realRoot, resolved)) return null;
    } catch {
      // Dangling symlink or unreadable target: fail closed.
      return null;
    }
  }
  return join(realRoot, ...segments);
}

/** Returns `<brainDir>/<sessionId>/.system_generated/logs/transcript.jsonl` or `null`. */
export function mainTranscriptFilePath(
  brainDir: string | null | undefined,
  sessionId: string | null | undefined,
): string | null {
  return resolveContainedBrainPath(
    brainDir,
    sessionId,
    ".system_generated",
    "logs",
    "transcript.jsonl",
  );
}

/** Returns `<brainDir>/<sessionId>/.system_generated/steps/<stepIndex>/output.txt` or `null`. */
export function stepOutputFilePath(
  brainDir: string | null | undefined,
  sessionId: string | null | undefined,
  stepIndex: number,
): string | null {
  if (!Number.isInteger(stepIndex) || stepIndex < 0) return null;
  return resolveContainedBrainPath(
    brainDir,
    sessionId,
    ".system_generated",
    "steps",
    String(stepIndex),
    "output.txt",
  );
}

/** Returns `<brainDir>/<convId>/.system_generated/logs/transcript.jsonl` or `null`. */
export function subagentTranscriptFilePath(
  brainDir: string | null | undefined,
  convId: string | null | undefined,
): string | null {
  return resolveContainedBrainPath(
    brainDir,
    convId,
    ".system_generated",
    "logs",
    "transcript.jsonl",
  );
}

/** Formats a `<task-notification>` XML user entry for a completed background command. */
export function formatBgTaskNotificationXml(params: {
  taskId: string;
  toolUseId: string;
  status: string;
  summary?: string | null;
}): string {
  const safeResult = (params.summary ?? "").replaceAll(
    "</result>",
    "<\\/result>",
  );
  const lines = [
    "<task-notification>",
    `<task-id>${params.taskId}</task-id>`,
    `<tool-use-id>${params.toolUseId}</tool-use-id>`,
    `<status>${params.status}</status>`,
  ];
  if (safeResult.length > 0) {
    lines.push(`<result>${safeResult}</result>`);
  }
  lines.push("</task-notification>");
  return lines.join("\n");
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isEnoent(err: unknown): boolean {
  return (
    err !== null &&
    typeof err === "object" &&
    (err as { code?: string }).code === "ENOENT"
  );
}

function safeStatBigIntSync(filePath: string): BigIntStats | null {
  try {
    return statSync(filePath, { bigint: true });
  } catch (err) {
    if (isEnoent(err)) return null;
    throw err;
  }
}

async function safeStatBigInt(filePath: string): Promise<BigIntStats | null> {
  try {
    return await stat(filePath, { bigint: true });
  } catch (err) {
    if (isEnoent(err)) return null;
    throw err;
  }
}

function readRangeSync(
  filePath: string,
  offset: number,
  length: number,
): Uint8Array | null {
  if (length <= 0) return new Uint8Array(0);
  let fd: number | undefined;
  try {
    fd = openSync(filePath, "r");
    const buf = Buffer.allocUnsafe(length);
    let total = 0;
    while (total < length) {
      const n = readSync(fd, buf, total, length - total, offset + total);
      if (n <= 0) break;
      total += n;
    }
    return total === length ? buf : buf.subarray(0, total);
  } catch {
    return null;
  } finally {
    if (fd !== undefined) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close errors.
      }
    }
  }
}

async function readRangeAsync(
  filePath: string,
  offset: number,
  length: number,
): Promise<Uint8Array | null> {
  if (length <= 0) return new Uint8Array(0);
  let handle: Awaited<ReturnType<typeof open>> | undefined;
  try {
    handle = await open(filePath, "r");
    const buf = Buffer.allocUnsafe(length);
    let total = 0;
    while (total < length) {
      const { bytesRead } = await handle.read(
        buf,
        total,
        length - total,
        offset + total,
      );
      if (bytesRead <= 0) break;
      total += bytesRead;
    }
    return total === length ? buf : buf.subarray(0, total);
  } catch {
    return null;
  } finally {
    if (handle !== undefined) {
      await handle.close().catch(() => {});
    }
  }
}

function splitCommittedAndTail(bytes: Uint8Array): {
  committedBytes: number;
  committedText: string | null;
  trailingLine: string | null;
} {
  let lastNl = -1;
  for (let i = bytes.length - 1; i >= 0; i--) {
    if (bytes[i] === 0x0a) {
      lastNl = i;
      break;
    }
  }
  const committedBytes = lastNl >= 0 ? lastNl + 1 : 0;
  const committedText =
    lastNl >= 0 ? utf8Lossy.decode(bytes.subarray(0, committedBytes)) : null;
  const tailStart = lastNl + 1;
  let trailingLine: string | null = null;
  if (tailStart < bytes.length) {
    try {
      trailingLine = utf8Strict.decode(bytes.subarray(tailStart));
    } catch {
      // Incomplete multi-byte UTF-8 sequence at EOF; retry on next read.
      trailingLine = null;
    }
  }
  return { committedBytes, committedText, trailingLine };
}

function isContentTruncated(decoded: Record<string, unknown>): boolean {
  const fields = decoded.truncated_fields;
  return Array.isArray(fields) && fields.includes("content");
}

function toInt(value: unknown, fallback: number): number {
  return typeof value === "number" && Number.isFinite(value)
    ? Math.trunc(value)
    : fallback;
}

export interface MainTranscriptEntry {
  readonly stepIndex: number;
  readonly status: string;
  readonly toolName: string;
  readonly args: Record<string, unknown>;
  readonly cleanContent: string;
  readonly truncated: boolean;
  readonly media?: readonly unknown[];
}

export interface BgCommandTask {
  readonly taskId: string;
  readonly toolUseId: string;
  readonly description: string;
  agyTaskId: string | null;
  outputFile: string | null;
  readonly isDaemon: boolean;
}

export interface SubagentTaskState {
  readonly toolUseId: string;
  readonly convId: string;
  readonly description: string;
  readonly agentType?: string;
  readonly task?: string;
  toolUses: number;
  tokens: number;
  lastReply?: string;
}

/**
 * Incremental byte-offset reader and parser state for the main session's
 * append-only `transcript.jsonl`, keeping parsed tool-result entries, the
 * pending `PLANNER_RESPONSE` tool-call queue, and `CHECKPOINT` summaries so
 * steady-state reads only decode newly appended bytes.
 */
export class MainTranscriptState {
  path: string | null = null;
  mtimeNs: bigint | null = null;
  size = -1;
  offset = 0;
  trailingLine: string | null = null;
  totalBytesRead = 0;
  entries: MainTranscriptEntry[] = [];
  pending: Array<{ name: string; args: Record<string, unknown> }> = [];
  checkpoints: string[] = [];
  lastStepIndex = -1;
  completedTextPlannerStep = -1;
  completedTextPlannerContent: string | null = null;

  reset(newPath: string | null = null): void {
    this.path = newPath;
    this.mtimeNs = null;
    this.size = -1;
    this.offset = 0;
    this.trailingLine = null;
    this.entries = [];
    this.pending = [];
    this.checkpoints = [];
    this.lastStepIndex = -1;
    this.completedTextPlannerStep = -1;
    this.completedTextPlannerContent = null;
  }

  /** Estimates how many bytes a sync against `filePath` with `st` would read. */
  pendingBytesForStat(filePath: string, st: BigIntStats | null): number {
    if (st === null) return 0;
    const fileSize = Number(st.size);
    if (this.path !== filePath) return fileSize;
    if (this.mtimeNs === st.mtimeNs && this.size === fileSize) return 0;
    if (
      fileSize < this.offset ||
      (fileSize === this.offset && this.trailingLine === null)
    ) {
      return fileSize;
    }
    return fileSize > this.offset ? fileSize - this.offset : 0;
  }

  /** Estimates how many bytes `syncFromFile` would read from disk. */
  pendingBytesFor(filePath: string): number {
    try {
      return this.pendingBytesForStat(filePath, safeStatBigIntSync(filePath));
    } catch {
      return 0;
    }
  }

  private ingestBytes(bytes: Uint8Array): void {
    this.totalBytesRead += bytes.length;
    const { committedBytes, committedText, trailingLine } =
      splitCommittedAndTail(bytes);
    if (committedText !== null) {
      this.offset += committedBytes;
      for (const rawLine of splitLines(committedText)) {
        this.ingestLine(rawLine);
      }
    }
    this.trailingLine = trailingLine;
  }

  private handleMissing(filePath: string, wasReset: boolean): boolean {
    if (
      this.size >= 0 ||
      this.offset > 0 ||
      this.entries.length > 0 ||
      this.checkpoints.length > 0
    ) {
      this.reset(filePath);
      return true;
    }
    return wasReset;
  }

  /**
   * Synchronizes with `filePath` incrementally from `offset`, resetting only if
   * the file path changed, disappeared, was truncated, or was rewritten in
   * place. Returns `true` when state was reset.
   */
  syncFromFile(filePath: string): boolean {
    let wasReset = false;
    if (this.path !== filePath) {
      this.reset(filePath);
      wasReset = true;
    }
    let st: BigIntStats | null;
    try {
      st = safeStatBigIntSync(filePath);
    } catch {
      return wasReset;
    }
    if (st === null) {
      return this.handleMissing(filePath, wasReset);
    }
    const fileSize = Number(st.size);
    if (this.mtimeNs === st.mtimeNs && this.size === fileSize) {
      return wasReset;
    }
    // Truncated or overwritten in place with identical byte length.
    if (
      fileSize < this.offset ||
      (fileSize === this.offset && this.trailingLine === null)
    ) {
      this.reset(filePath);
      wasReset = true;
    }
    if (fileSize > this.offset) {
      const bytes = readRangeSync(filePath, this.offset, fileSize - this.offset);
      if (bytes === null) return wasReset;
      this.ingestBytes(bytes);
    } else {
      this.trailingLine = null;
    }
    this.mtimeNs = st.mtimeNs;
    this.size = fileSize;
    return wasReset;
  }

  /** Asynchronous counterpart of `syncFromFile`. */
  async syncFromFileAsync(
    filePath: string,
    providedStat?: BigIntStats | null,
  ): Promise<boolean> {
    let wasReset = false;
    if (this.path !== filePath) {
      this.reset(filePath);
      wasReset = true;
    }
    let st: BigIntStats | null;
    if (providedStat !== undefined) {
      st = providedStat;
    } else {
      try {
        st = await safeStatBigInt(filePath);
      } catch {
        return wasReset;
      }
    }
    if (st === null) {
      return this.handleMissing(filePath, wasReset);
    }
    const fileSize = Number(st.size);
    if (this.mtimeNs === st.mtimeNs && this.size === fileSize) {
      return wasReset;
    }
    if (
      fileSize < this.offset ||
      (fileSize === this.offset && this.trailingLine === null)
    ) {
      this.reset(filePath);
      wasReset = true;
    }
    if (fileSize > this.offset) {
      const bytes = await readRangeAsync(
        filePath,
        this.offset,
        fileSize - this.offset,
      );
      if (bytes === null) return wasReset;
      this.ingestBytes(bytes);
    } else {
      this.trailingLine = null;
    }
    this.mtimeNs = st.mtimeNs;
    this.size = fileSize;
    return wasReset;
  }

  /** Parse an already bounded, safely opened log without reopening its path. */
  static fromSnapshot(bytes: Uint8Array): MainTranscriptState {
    const state = new MainTranscriptState();
    for (const line of splitLines(utf8Strict.decode(bytes))) state.ingestLine(line);
    return state;
  }

  private ingestLine(rawLine: string): void {
    const line = rawLine.trim();
    if (!line) return;
    if (
      !line.includes('"PLANNER_RESPONSE"') &&
      !line.includes('"GENERIC"') &&
      !line.includes('"CHECKPOINT"') &&
      !line.includes('"USER_INPUT"') &&
      !line.includes('"SYSTEM_MESSAGE"') &&
      !line.includes('"ERROR_MESSAGE"')
    ) {
      return;
    }
    let decoded: unknown;
    try {
      decoded = JSON.parse(line);
    } catch {
      return;
    }
    if (!isRecord(decoded)) return;
    const stepIndex = toInt(decoded.step_index, -1);
    if (stepIndex > this.lastStepIndex) {
      this.lastStepIndex = stepIndex;
    }
    const type = typeof decoded.type === "string" ? decoded.type : "";
    if (type === "PLANNER_RESPONSE") {
      const calls = decoded.tool_calls;
      if (Array.isArray(calls) && calls.length > 0) {
        for (const rawCall of calls) {
          if (!isRecord(rawCall)) continue;
          const name = typeof rawCall.name === "string" ? rawCall.name : "";
          const rawArgs = rawCall.args;
          const args: Record<string, unknown> = {};
          if (isRecord(rawArgs)) {
            for (const [k, v] of Object.entries(rawArgs)) {
              args[k] = decodeTranscriptArg(v);
            }
          }
          this.pending.push({ name, args });
        }
      } else if (decoded.status === "DONE") {
        const content = decoded.content;
        const step = toInt(decoded.step_index, -1);
        if (
          typeof content === "string" &&
          content.trim().length > 0 &&
          step > this.completedTextPlannerStep
        ) {
          this.completedTextPlannerStep = step;
          this.completedTextPlannerContent = content;
        }
      }
    } else if (type === "GENERIC") {
      const paired = this.pending.length > 0 ? this.pending.shift() : undefined;
      const stepIndex = toInt(decoded.step_index, -1);
      const status = typeof decoded.status === "string" ? decoded.status : "";
      const rawText = typeof decoded.content === "string" ? decoded.content : "";
      this.entries.push({
        stepIndex,
        status,
        toolName: paired?.name ?? "",
        args: paired?.args ?? {},
        cleanContent: stripTranscriptTimestamps(rawText),
        truncated: isContentTruncated(decoded),
        ...(paired?.name === "generate_image" && Array.isArray(decoded.media)
          ? { media: decoded.media }
          : {}),
      });
    } else if (type === "CHECKPOINT") {
      const text = decoded.content;
      if (typeof text === "string" && text.trim().length > 0) {
        this.checkpoints.push(text);
      }
    }
  }

  effectiveEntries(): MainTranscriptEntry[] {
    const tail = this.trailingLine?.trim();
    if (!tail || !tail.includes('"GENERIC"')) return this.entries;
    let decoded: unknown;
    try {
      decoded = JSON.parse(tail);
    } catch {
      return this.entries;
    }
    if (!isRecord(decoded) || decoded.type !== "GENERIC") return this.entries;
    const paired = this.pending.length > 0 ? this.pending[0] : undefined;
    const stepIndex = toInt(decoded.step_index, -1);
    const status = typeof decoded.status === "string" ? decoded.status : "";
    const rawText = typeof decoded.content === "string" ? decoded.content : "";
    return [
      ...this.entries,
      {
        stepIndex,
        status,
        toolName: paired?.name ?? "",
        args: paired?.args ?? {},
        cleanContent: stripTranscriptTimestamps(rawText),
        truncated: isContentTruncated(decoded),
        ...(paired?.name === "generate_image" && Array.isArray(decoded.media)
          ? { media: decoded.media }
          : {}),
      },
    ];
  }

  effectiveCheckpoints(): string[] {
    const tail = this.trailingLine?.trim();
    if (!tail || !tail.includes('"CHECKPOINT"')) return this.checkpoints;
    let decoded: unknown;
    try {
      decoded = JSON.parse(tail);
    } catch {
      return this.checkpoints;
    }
    if (
      isRecord(decoded) &&
      decoded.type === "CHECKPOINT" &&
      typeof decoded.content === "string" &&
      decoded.content.trim().length > 0
    ) {
      return [...this.checkpoints, decoded.content];
    }
    return this.checkpoints;
  }
}

class SubagentTranscriptState {
  offset = 0;
  trailingLine: string | null = null;
  readonly accumulator = new WorkerTranscriptAccumulator();

  reset(): void {
    this.offset = 0;
    this.trailingLine = null;
    this.accumulator.reset();
  }
}

interface SubagentReadResult {
  readonly summary: MemberTranscriptSummary;
  readonly mtimeNs: bigint;
  readonly size: number;
  readonly bytesRead: number;
}

function applySubagentBytes(
  state: SubagentTranscriptState,
  bytes: Uint8Array,
): void {
  const { committedBytes, committedText, trailingLine } =
    splitCommittedAndTail(bytes);
  if (committedText !== null) {
    state.offset += committedBytes;
    state.accumulator.addContent(committedText);
  }
  state.trailingLine = trailingLine;
}

function readSubagentTranscriptIncrementalSync(
  filePath: string,
  state: SubagentTranscriptState,
  providedStat?: BigIntStats,
): SubagentReadResult | null {
  let st: BigIntStats | null;
  if (providedStat !== undefined) {
    st = providedStat;
  } else {
    try {
      st = safeStatBigIntSync(filePath);
    } catch {
      return null;
    }
  }
  if (st === null) return null;
  const fileSize = Number(st.size);

  if (
    fileSize < state.offset ||
    (fileSize === state.offset && state.trailingLine === null)
  ) {
    state.reset();
  }

  let bytesRead = 0;
  if (fileSize > state.offset) {
    const bytes = readRangeSync(filePath, state.offset, fileSize - state.offset);
    if (bytes === null) return null;
    bytesRead = bytes.length;
    applySubagentBytes(state, bytes);
  } else {
    state.trailingLine = null;
  }

  const summary = state.accumulator.buildSummary({
    trailingLine: state.trailingLine,
  });
  return { summary, mtimeNs: st.mtimeNs, size: fileSize, bytesRead };
}

async function readSubagentTranscriptIncrementalAsync(
  filePath: string,
  state: SubagentTranscriptState,
): Promise<SubagentReadResult | null> {
  let st: BigIntStats | null;
  try {
    st = await safeStatBigInt(filePath);
  } catch {
    return null;
  }
  if (st === null) return null;
  const fileSize = Number(st.size);

  if (
    fileSize < state.offset ||
    (fileSize === state.offset && state.trailingLine === null)
  ) {
    state.reset();
  }

  let bytesRead = 0;
  if (fileSize > state.offset) {
    const bytes = await readRangeAsync(
      filePath,
      state.offset,
      fileSize - state.offset,
    );
    if (bytes === null) return null;
    bytesRead = bytes.length;
    applySubagentBytes(state, bytes);
  } else {
    state.trailingLine = null;
  }

  const summary = state.accumulator.buildSummary({
    trailingLine: state.trailingLine,
  });
  return { summary, mtimeNs: st.mtimeNs, size: fileSize, bytesRead };
}

export interface SubagentTranscriptWatchOptions {
  readonly toolUseId: string;
  readonly convId: string;
  readonly filePath: string;
  /** Optional `brainDir` root used to re-verify symlink containment on every poll. */
  readonly brainDir?: string | null;
  readonly pollIntervalMs: number;
  readonly idlePollsToStop: number;
  readonly missingPollsToStop: number;
  readonly isolateThresholdBytes?: number;
  readonly onSteps: (
    steps: readonly SwarmWorkerStep[],
    totalTokens: number,
    isWorking: boolean,
  ) => void;
  readonly onDone: (forcedStopped: boolean) => void;
  readonly onUsage?: (entries: WorkerUsageEntry[]) => void;
  readonly onIsolateOffload?: () => void;
  readonly onBytesRead?: (bytes: number) => void;
}

/**
 * Lightweight incremental byte-offset poller for a single non-swarm subagent's
 * `transcript.jsonl`. Large unread deltas are read asynchronously (since the
 * plugin host already runs outside the Flutter UI thread). Automatically
 * disposes itself once the subagent finishes and stops changing for
 * `idlePollsToStop` consecutive polls, or never produces parsed steps within
 * `missingPollsToStop` polls.
 */
export class SubagentTranscriptWatch {
  readonly toolUseId: string;
  readonly convId: string;
  readonly filePath: string;
  private readonly brainDir: string | null;
  private readonly pollIntervalMs: number;
  private readonly idlePollsToStop: number;
  private readonly missingPollsToStop: number;
  private readonly isolateThresholdBytes: number;
  private readonly onSteps: SubagentTranscriptWatchOptions["onSteps"];
  private readonly onDone: SubagentTranscriptWatchOptions["onDone"];
  private readonly onUsage?: SubagentTranscriptWatchOptions["onUsage"];
  private readonly onIsolateOffload?: () => void;
  private readonly onBytesRead?: (bytes: number) => void;

  private timer: ReturnType<typeof setInterval> | null = null;
  private lastMtimeNs: bigint | null = null;
  private lastSize: number | null = null;
  private readonly state = new SubagentTranscriptState();
  private reportedUsageCount = 0;
  private readonly reportedSteps = new Set<number>();
  private inFlight = false;
  private pendingPoll = false;
  private working = true;
  private forcedStopped = false;
  private unchangedPolls = 0;
  private missingPolls = 0;
  private _disposed = false;

  constructor(options: SubagentTranscriptWatchOptions) {
    this.toolUseId = options.toolUseId;
    this.convId = options.convId;
    this.filePath = options.filePath;
    this.brainDir = options.brainDir ?? null;
    this.pollIntervalMs = options.pollIntervalMs;
    this.idlePollsToStop = options.idlePollsToStop;
    this.missingPollsToStop = options.missingPollsToStop;
    this.isolateThresholdBytes = options.isolateThresholdBytes ?? 64 * 1024;
    this.onSteps = options.onSteps;
    this.onDone = options.onDone;
    this.onUsage = options.onUsage;
    this.onIsolateOffload = options.onIsolateOffload;
    this.onBytesRead = options.onBytesRead;
  }

  get disposed(): boolean {
    return this._disposed;
  }

  start(): void {
    if (this._disposed || this.timer !== null) return;
    this.poll();
    if (this._disposed) return;
    this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
  }

  /**
   * Marks the subagent as cancelled/disconnected so the watcher settles after
   * `idlePollsToStop` unchanged polls even if the last written line was mid-turn.
   */
  markStopped(): void {
    this.forcedStopped = true;
    this.working = false;
  }

  poll(): void {
    if (this._disposed) return;
    if (this.inFlight) {
      this.pendingPoll = true;
      return;
    }
    if (
      this.brainDir !== null &&
      subagentTranscriptFilePath(this.brainDir, this.convId) === null
    ) {
      this.finish();
      return;
    }
    let st: BigIntStats | null;
    try {
      st = safeStatBigIntSync(this.filePath);
    } catch {
      return;
    }
    if (st === null) {
      if (this.lastSize !== null || this.state.offset > 0) {
        this.state.reset();
        this.lastMtimeNs = null;
        this.lastSize = null;
      }
      this.missingPolls++;
      if (this.forcedStopped || this.missingPolls >= this.missingPollsToStop) {
        this.finish();
      }
      return;
    }
    const fileSize = Number(st.size);
    if (this.lastMtimeNs === st.mtimeNs && this.lastSize === fileSize) {
      if (!this.working) {
        this.unchangedPolls++;
        if (this.unchangedPolls >= this.idlePollsToStop) {
          this.finish();
        }
      } else if (this.missingPolls > 0) {
        // File exists but has not produced any parsed steps yet.
        this.missingPolls++;
        if (this.missingPolls >= this.missingPollsToStop) {
          this.finish();
        }
      }
      return;
    }

    const pendingBytes =
      fileSize < this.state.offset ||
      (fileSize === this.state.offset && this.state.trailingLine === null)
        ? fileSize
        : fileSize > this.state.offset
          ? fileSize - this.state.offset
          : 0;

    if (pendingBytes >= this.isolateThresholdBytes) {
      this.inFlight = true;
      this.onIsolateOffload?.();
      void readSubagentTranscriptIncrementalAsync(
        this.filePath,
        this.state,
      ).then(
        (res) => {
          this.inFlight = false;
          if (this._disposed) return;
          if (res !== null) {
            this.applyReadResult(res);
          }
          if (!this._disposed && this.pendingPoll) {
            this.pendingPoll = false;
            this.poll();
          }
        },
        () => {
          this.inFlight = false;
          if (this._disposed) return;
          if (this.pendingPoll) {
            this.pendingPoll = false;
            this.poll();
          }
        },
      );
      return;
    }

    const res = readSubagentTranscriptIncrementalSync(
      this.filePath,
      this.state,
      st,
    );
    if (res === null) return;
    this.applyReadResult(res);
  }

  private applyReadResult(res: SubagentReadResult): void {
    this.lastMtimeNs = res.mtimeNs;
    this.lastSize = res.size;
    this.unchangedPolls = 0;
    if (res.bytesRead > 0) {
      this.onBytesRead?.(res.bytesRead);
    }

    this.flushUsage();

    const { summary } = res;
    if (!summary.hasTranscript || summary.steps.length === 0) {
      this.missingPolls++;
      if (this.forcedStopped || this.missingPolls >= this.missingPollsToStop) {
        this.finish();
      }
      return;
    }
    this.missingPolls = 0;
    this.working = !this.forcedStopped && summary.isWorking;
    this.onSteps(summary.steps, summary.totalTokens, this.working);
  }

  private flushUsage(): void {
    const callback = this.onUsage;
    if (!callback || this._disposed) return;
    const { entries: committedPending, nextCursor } =
      this.state.accumulator.usageSince(this.reportedUsageCount);
    this.reportedUsageCount = nextCursor;
    const pending: WorkerUsageEntry[] = [...committedPending];
    const trailing = this.state.trailingLine;
    if (trailing !== null && trailing.trim().length > 0) {
      const probe = new WorkerTranscriptAccumulator();
      probe.addLine(trailing);
      if (probe.usageEntries.length > 0) {
        pending.push(...probe.usageEntries);
      }
    }
    if (pending.length === 0) return;
    const fresh: WorkerUsageEntry[] = [];
    for (const entry of pending) {
      if (!this.reportedSteps.has(entry.stepIndex)) {
        this.reportedSteps.add(entry.stepIndex);
        fresh.push(entry);
      }
    }
    if (fresh.length > 0) {
      callback(fresh);
    }
  }

  private finish(): void {
    if (this._disposed) return;
    this.dispose();
    this.onDone(this.forcedStopped);
  }

  dispose(): void {
    if (this._disposed) return;
    this._disposed = true;
    this.pendingPoll = false;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
}
