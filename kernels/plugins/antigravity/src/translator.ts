/**
 * Translates what `agy acp` reports of its tool calls and elicitation forms
 * into Claude Code's tool schema (`Bash`, `Edit`, `Read`, `TodoWrite`,
 * `AskUserQuestion`, `mcp__<server>__<tool>`, …).
 *
 * 1:1 port of `packages/bao_remote/lib/src/acp/acp_to_claude.dart`.
 */

import { fileURLToPath } from "node:url";

/** Prefix for Antigravity-synthesized Claude assistant message ids. */
export const AGY_MESSAGE_ID_PREFIX = "msg_agy_";

/** Prefix for Antigravity-synthesized Claude tool-use ids. */
export const AGY_TOOL_ID_PREFIX = "toolu_agy_";

/** What a tool's output keeps in the conversation, at most. */
export const maxResultChars = 30000;

/** Fallback answer text for free-form elicitation fields in unattended mode. */
export const autoElicitFallbackAnswer = "你来决定";

export interface AcpToolDiff {
  path: string;
  oldText: string | null;
  newText: string;
}

export interface AgyMcpTarget {
  server: string;
  tool: string;
}

export type ClaudeTodoStatus =
  | "pending"
  | "in_progress"
  | "completed"
  | "skipped"
  | "failed";

export interface ClaudeTodo {
  content: string;
  status: ClaudeTodoStatus;
  activeForm: string;
}

export interface ClaudeTodosInput {
  [key: string]: unknown;
  todos: ClaudeTodo[];
}

export interface ClaudeToolUse {
  name: string;
  input: Record<string, unknown>;
}

export type ClaudeToolResultBlock =
  | { type: "text"; text: string }
  | {
      type: "image";
      source: { type: "base64"; media_type: string; data: string };
    };

export interface ClaudeToolResult {
  content: string | ClaudeToolResultBlock[];
  isError: boolean;
  structured: Record<string, unknown> | null;
}

export interface ClaudeToolUseOptions {
  servers?: readonly string[];
}

export interface ClaudeToolResultOptions {
  fileText?: string | null;
  answers?: Readonly<Record<string, string>> | null;
  mcpResult?: Readonly<Record<string, unknown>> | null;
  fallbackOutput?: string | null;
}

export interface AskUserQuestionOption {
  label: string;
  description: string;
}

export interface AskUserQuestionItem {
  question: string;
  header: string;
  options: AskUserQuestionOption[];
  multiSelect: boolean;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function hasOwn(obj: object, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(obj, key);
}

function nonEmptyString(value: unknown): string | null {
  return typeof value === "string" && value.trim().length > 0 ? value : null;
}

function stringify(value: unknown): string {
  return value == null ? "" : String(value);
}

function cut(text: string): string {
  return text.length <= maxResultChars
    ? text
    : `${text.slice(0, maxResultChars)}\n… (${text.length - maxResultChars} more characters)`;
}

function splitLines(text: string): string[] {
  if (text.length === 0) return [];
  const lines = text.split(/\r\n|\r|\n/);
  if (lines.length > 0 && lines[lines.length - 1] === "") {
    lines.pop();
  }
  return lines;
}

const SLASHED_DRIVE = /^\/[A-Za-z]:([/\\]|$)/;
const FILE_URL_PREFIX = /^file:\/\//i;
const PATH_SEP = /[/\\]/;

/**
 * Normalizes an ACP file path or `file://` URI safely across Windows and Unix,
 * stripping a URL-style leading `/` before a Windows drive letter
 * (`/E:/Data/...` -> `E:/Data/...`) that `agy acp` can emit on Windows.
 */
export function normalizeAcpPath(rawPath: string): string {
  let candidate = rawPath;
  if (FILE_URL_PREFIX.test(rawPath)) {
    try {
      candidate = fileURLToPath(rawPath);
    } catch {
      // Leave malformed, non-local, or cross-platform file URLs untouched
      // rather than throwing during tool translation.
      return rawPath;
    }
  }
  return SLASHED_DRIVE.test(candidate) ? candidate.slice(1) : candidate;
}

function basenameOf(filePath: string | null): string | null {
  if (filePath == null) return null;
  const parts = filePath.split(PATH_SEP).filter((part) => part.length > 0);
  return parts.length === 0 ? null : parts[parts.length - 1]!;
}

/** A tool call as agy reported it so far: `tool_call`, then its updates. */
export class AcpToolCall {
  readonly id: string;
  name: string | null = null;
  kind: string | null = null;
  title: string | null = null;
  status: string | null = null;
  input: Record<string, unknown> = {};
  rawOutput: unknown = null;
  content: unknown[] = [];
  location: string | null = null;

  constructor(id: string) {
    this.id = id;
  }

  get running(): boolean {
    return (
      this.status === null ||
      this.status === "pending" ||
      this.status === "in_progress"
    );
  }

  get failed(): boolean {
    return this.status === "failed";
  }

  merge(update: Record<string, unknown>): void {
    if (typeof update.name === "string") this.name = update.name;
    if (typeof update.kind === "string") this.kind = update.kind;
    if (typeof update.title === "string") this.title = update.title;
    if (typeof update.status === "string") this.status = update.status;
    if (isRecord(update.rawInput)) {
      this.input = update.rawInput;
    } else if (isRecord(update.args)) {
      this.input = update.args;
    }
    if (hasOwn(update, "rawOutput")) {
      this.rawOutput = update.rawOutput;
    }
    if (Array.isArray(update.content)) {
      this.content = update.content;
    }
    if (Array.isArray(update.locations) && update.locations.length > 0) {
      const first = update.locations[0];
      if (isRecord(first) && typeof first.path === "string") {
        this.location = normalizeAcpPath(first.path);
      }
    }
  }

  /** What it returned: its text content, else its raw output's. */
  get output(): string | null {
    const texts: string[] = [];
    for (const block of this.content) {
      if (
        isRecord(block) &&
        block.type === "content" &&
        isRecord(block.content) &&
        typeof block.content.text === "string"
      ) {
        texts.push(block.content.text);
      }
    }
    if (texts.length > 0) return texts.join("\n");

    const raw = this.rawOutput;
    if (isRecord(raw)) {
      if (typeof raw.output === "string" && raw.output.length > 0) {
        return raw.output;
      }
      if (typeof raw.result === "string" && raw.result.length > 0) {
        return raw.result;
      }
      if (typeof raw.text === "string" && raw.text.length > 0) {
        return raw.text;
      }
      if (typeof raw.message === "string" && raw.message.length > 0) {
        return raw.message;
      }
      if (AcpToolCall.hasMeaningfulOutputMap(raw)) {
        return JSON.stringify(raw, null, 2);
      }
      return null;
    }
    if (typeof raw === "string") {
      return raw.length > 0 ? raw : null;
    }
    if (Array.isArray(raw) && raw.length > 0) {
      return JSON.stringify(raw, null, 2);
    }
    return null;
  }

  private static hasMeaningfulOutputMap(map: Record<string, unknown>): boolean {
    for (const [key, value] of Object.entries(map)) {
      if (key === "exit_code" || key === "exitCode") continue;
      if (value != null && String(value).length > 0) return true;
    }
    return false;
  }

  /**
   * Its edit, as reported: the file, what was there (none for a new file) and
   * what is now.
   */
  get diff(): AcpToolDiff | null {
    for (const block of this.content) {
      if (
        isRecord(block) &&
        block.type === "diff" &&
        typeof block.path === "string" &&
        typeof block.newText === "string"
      ) {
        return {
          path: normalizeAcpPath(block.path),
          oldText: typeof block.oldText === "string" ? block.oldText : null,
          newText: block.newText,
        };
      }
    }
    return null;
  }

  /** The file it is about, as its input or its locations name it. */
  get path(): string | null {
    const raw =
      nonEmptyString(this.input.Path) ??
      nonEmptyString(this.input.AbsolutePath) ??
      nonEmptyString(this.input.File) ??
      nonEmptyString(this.input.TargetFile) ??
      this.location;
    return raw == null ? null : normalizeAcpPath(raw);
  }

  /** What agy said it does (`toolSummary`), if it did. */
  get summary(): string | null {
    return nonEmptyString(this.input.toolSummary);
  }
}

/**
 * A call's id as Claude's API takes one (`toolu_…`, letters, digits, `_` and
 * `-`): agy's own, made to fit.
 */
export function claudeToolId(acpId: string): string {
  return `${AGY_TOOL_ID_PREFIX}${acpId.replace(/[^A-Za-z0-9_-]/g, "_")}`;
}

/**
 * Formats an Antigravity assistant message id (`msg_agy_<session8>_<us>_<seq>`).
 */
export function claudeMessageId(
  sessionId: string,
  seq: number,
  nowMicros: number = Date.now() * 1000,
): string {
  return `${AGY_MESSAGE_ID_PREFIX}${sessionId.slice(0, 8)}_${nowMicros}_${seq}`;
}

/** The MCP tool `call` reaches through `call_mcp_tool`, if it is one. */
export function agyMcpCall(call: AcpToolCall): AgyMcpTarget | null {
  if (
    call.name !== "call_mcp_tool" &&
    !(call.title?.startsWith("MCP Tool ") ?? false)
  ) {
    return null;
  }
  const server = call.input.ServerName;
  const tool = call.input.ToolName;
  if (
    typeof server === "string" &&
    server.length > 0 &&
    typeof tool === "string" &&
    tool.length > 0
  ) {
    return { server, tool };
  }
  return null;
}

function mapTodo(content: string, status: unknown): ClaudeTodo {
  let mapped: ClaudeTodoStatus;
  switch (status) {
    case "in_progress":
      mapped = "in_progress";
      break;
    case "done":
    case "completed":
      mapped = "completed";
      break;
    case "skipped":
    case "cancelled":
    case "canceled":
      mapped = "skipped";
      break;
    case "failed":
      mapped = "failed";
      break;
    default:
      mapped = "pending";
      break;
  }
  return { content, status: mapped, activeForm: content };
}

function mapSteps(input: Record<string, unknown>): ClaudeTodosInput {
  const todos: ClaudeTodo[] = [];
  if (Array.isArray(input.steps)) {
    for (const step of input.steps) {
      if (isRecord(step) && typeof step.title === "string") {
        todos.push(mapTodo(step.title, step.status));
      }
    }
  }
  return { todos };
}

function omitToolSummary(
  input: Record<string, unknown>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(input)) {
    if (key !== "toolSummary") out[key] = value;
  }
  return out;
}

function setIfNonNull<T>(
  target: Record<string, unknown>,
  key: string,
  value: T | null | undefined,
): void {
  if (value != null) target[key] = value;
}

/**
 * `call` as Claude Code's tool: its name and input. `options.servers` are the
 * app's own MCP servers agy was given, whose tools agy names
 * `mcp_<server>_<tool>` (Claude Code `mcp__<server>__<tool>`).
 */
export function claudeToolUse(
  call: AcpToolCall,
  options?: ClaudeToolUseOptions,
): ClaudeToolUse {
  const servers = options?.servers ?? [];
  const input = call.input;
  const name = call.name ?? "";

  if (name === "invoke_subagent" || name === "start_subagent") {
    const out: Record<string, unknown> = {
      description: nonEmptyString(input.Role) ?? call.summary ?? "Subagent",
      prompt: nonEmptyString(input.Prompt) ?? "",
    };
    const type = nonEmptyString(input.TypeName);
    if (type !== null && type !== "self") {
      out.subagent_type = type;
    }
    return { name: "Agent", input: out };
  }

  if (name === "swarm") {
    const out: Record<string, unknown> = {};
    setIfNonNull(out, "action", nonEmptyString(input.action));
    setIfNonNull(out, "name", nonEmptyString(input.name));
    setIfNonNull(out, "title", nonEmptyString(input.title));
    setIfNonNull(out, "model", nonEmptyString(input.model));
    setIfNonNull(out, "workspace", nonEmptyString(input.workspace));
    setIfNonNull(out, "brief", nonEmptyString(input.brief));
    setIfNonNull(out, "n", input.n);
    if (Array.isArray(input.tasks)) out.tasks = input.tasks;
    setIfNonNull(out, "channel", nonEmptyString(input.channel));
    setIfNonNull(out, "op", nonEmptyString(input.op));
    return { name: "Swarm", input: out };
  }

  if (name === "post_message") {
    const text = nonEmptyString(input.text) ?? "";
    const out: Record<string, unknown> = { message: text };
    setIfNonNull(out, "channel", nonEmptyString(input.channel));
    out.summary = call.summary ?? "Post to swarm board";
    return { name: "SendMessage", input: out };
  }

  if (name === "send_message") {
    const text =
      nonEmptyString(input.Message) ?? nonEmptyString(input.message) ?? "";
    const out: Record<string, unknown> = { message: text };
    setIfNonNull(out, "recipient", nonEmptyString(input.Recipient));
    out.summary = call.summary ?? "Send message";
    return { name: "SendMessage", input: out };
  }

  if (name === "read_board" || name === "swarm_wait") {
    const out: Record<string, unknown> = {
      action: name === "read_board" ? "read" : "wait",
    };
    setIfNonNull(out, "since", input.since);
    setIfNonNull(out, "channel", nonEmptyString(input.channel));
    setIfNonNull(out, "mentions_only", input.mentions_only);
    return { name: "SwarmBoard", input: out };
  }

  if (name === "run_workflow") {
    const rawScriptPath = nonEmptyString(input.ScriptPath);
    const scriptPath =
      rawScriptPath === null ? null : normalizeAcpPath(rawScriptPath);
    const rawCwd = nonEmptyString(input.Cwd);
    const out: Record<string, unknown> = {};
    setIfNonNull(
      out,
      "name",
      nonEmptyString(input.Description) ?? basenameOf(scriptPath),
    );
    setIfNonNull(out, "script", nonEmptyString(input.Script) ?? scriptPath);
    setIfNonNull(
      out,
      "cwd",
      rawCwd === null ? null : normalizeAcpPath(rawCwd),
    );
    return { name: "Workflow", input: out };
  }

  if (name === "manage_task") {
    const action = nonEmptyString(input.Action);
    if (action === "status") {
      const out: Record<string, unknown> = {};
      setIfNonNull(out, "task_id", nonEmptyString(input.TaskId));
      return { name: "TaskOutput", input: out };
    }
    if (action === "kill") {
      const out: Record<string, unknown> = {};
      setIfNonNull(out, "task_id", nonEmptyString(input.TaskId));
      return { name: "TaskStop", input: out };
    }
    const out: Record<string, unknown> = {};
    setIfNonNull(out, "action", action);
    setIfNonNull(out, "task_id", nonEmptyString(input.TaskId));
    setIfNonNull(out, "input", nonEmptyString(input.Input));
    return { name: "ManageTask", input: out };
  }

  if (name === "schedule") {
    const out: Record<string, unknown> = {};
    setIfNonNull(out, "cron", nonEmptyString(input.CronExpression));
    setIfNonNull(out, "duration_seconds", input.DurationSeconds);
    setIfNonNull(out, "prompt", nonEmptyString(input.Prompt));
    if (input.IsDaemon === true) out.is_daemon = true;
    setIfNonNull(out, "max_iterations", input.MaxIterations);
    setIfNonNull(out, "timer_condition", nonEmptyString(input.TimerCondition));
    return { name: "Schedule", input: out };
  }

  if (name === "manage_subagents") {
    const out: Record<string, unknown> = {};
    setIfNonNull(out, "action", nonEmptyString(input.Action));
    if (Array.isArray(input.ConversationIds)) {
      out.conversation_ids = input.ConversationIds;
    }
    return { name: "ManageSubagents", input: out };
  }

  if (name === "define_subagent") {
    const out: Record<string, unknown> = {};
    setIfNonNull(out, "name", nonEmptyString(input.Name));
    setIfNonNull(out, "description", nonEmptyString(input.Description));
    return { name: "DefineSubagent", input: out };
  }

  if (name === "list_resources") {
    const out: Record<string, unknown> = { action: "list" };
    setIfNonNull(out, "server", nonEmptyString(input.ServerName));
    return { name: "McpResource", input: out };
  }

  if (name === "read_resource") {
    const out: Record<string, unknown> = { action: "read" };
    setIfNonNull(out, "server", nonEmptyString(input.ServerName));
    setIfNonNull(out, "uri", nonEmptyString(input.Uri));
    return { name: "McpResource", input: out };
  }

  const orderedServers =
    servers.length > 1
      ? [...servers].sort((a, b) => b.length - a.length)
      : servers;
  for (const server of orderedServers) {
    const prefix = `mcp_${server}_`;
    if (name.startsWith(prefix)) {
      return {
        name: `mcp__${server}__${name.slice(prefix.length)}`,
        input: omitToolSummary(input),
      };
    }
  }

  // An MCP tool reached through call_mcp_tool, as agy calls those its context
  // has no room to list: of kind `execute`, yet not a command.
  const mcp = agyMcpCall(call);
  if (mcp !== null) {
    return {
      name: `mcp__${mcp.server}__${mcp.tool}`,
      input: isRecord(input.Arguments) ? { ...input.Arguments } : {},
    };
  }

  // Its steps, as Claude Code's todos.
  if (name === "update_steps") {
    return { name: "TodoWrite", input: mapSteps(input) };
  }

  // A question to the user, as Claude Code asks one.
  if (name === "ask_question") {
    const questions: AskUserQuestionItem[] = [];
    if (Array.isArray(input.questions)) {
      for (const question of input.questions) {
        if (isRecord(question) && typeof question.question === "string") {
          const options: AskUserQuestionOption[] = [];
          if (Array.isArray(question.options)) {
            for (const option of question.options) {
              options.push({
                label: option == null ? "null" : String(option),
                description: "",
              });
            }
          }
          questions.push({
            question: question.question,
            header: "",
            options,
            multiSelect: question.is_multi_select === true,
          });
        }
      }
    }
    return { name: "AskUserQuestion", input: { questions } };
  }

  // A search of the web is of kind `search` too.
  if (name === "search_web") {
    return {
      name: "WebSearch",
      input: {
        query:
          nonEmptyString(input.query) ??
          nonEmptyString(input.Query) ??
          call.title,
      },
    };
  }

  switch (call.kind) {
    case "execute": {
      const out: Record<string, unknown> = {
        command:
          nonEmptyString(input.CommandLine) ??
          nonEmptyString(input.command) ??
          call.title ??
          "",
      };
      setIfNonNull(out, "description", call.summary);
      return { name: "Bash", input: out };
    }
    case "edit": {
      const diff = call.diff;
      if (diff !== null) {
        if (diff.oldText === null || diff.oldText.length === 0) {
          return {
            name: "Write",
            input: { file_path: diff.path, content: diff.newText },
          };
        }
        const hunk = computeHunk(diff.oldText, diff.newText, 0);
        return {
          name: "Edit",
          input: {
            file_path: diff.path,
            old_string: hunk?.before ?? diff.oldText,
            new_string: hunk?.after ?? diff.newText,
          },
        };
      }
      const filePath = call.path;
      if (filePath !== null) {
        const content =
          nonEmptyString(input.Content) ?? nonEmptyString(input.CodeContent);
        if (content !== null) {
          return {
            name: "Write",
            input: { file_path: filePath, content },
          };
        }
        const oldText =
          nonEmptyString(input.Target) ?? nonEmptyString(input.TargetContent);
        if (oldText !== null) {
          return {
            name: "Edit",
            input: {
              file_path: filePath,
              old_string: oldText,
              new_string: stringify(
                input.Replacement ?? input.ReplacementContent ?? "",
              ),
            },
          };
        }
      }
      break;
    }
    case "read": {
      const filePath = call.path;
      if (filePath !== null) {
        return { name: "Read", input: { file_path: filePath } };
      }
      break;
    }
    case "search": {
      const rawSearchPath =
        nonEmptyString(input.SearchPath) ?? nonEmptyString(input.DirectoryPath);
      const out: Record<string, unknown> = {
        pattern:
          nonEmptyString(input.Query) ??
          nonEmptyString(input.Pattern) ??
          nonEmptyString(input.SearchPattern) ??
          call.title ??
          "",
      };
      if (rawSearchPath !== null) {
        out.path = normalizeAcpPath(rawSearchPath);
      }
      return { name: "Grep", input: out };
    }
    case "fetch": {
      const url = nonEmptyString(input.Url);
      if (url !== null) {
        return {
          name: "WebFetch",
          input: { url, prompt: call.summary ?? "" },
        };
      }
      return {
        name: "WebSearch",
        input: { query: nonEmptyString(input.Query) ?? call.title ?? "" },
      };
    }
  }

  return {
    name: name.length === 0 ? "Tool" : name,
    input: omitToolSummary(input),
  };
}

/**
 * `call`'s result as Claude Code's: what the model reads of it, whether it
 * failed, and its `tool_use_result` (an edit's patch, a command's output) for
 * the chat to show.
 */
export function claudeToolResult(
  call: AcpToolCall,
  name: string,
  options?: ClaudeToolResultOptions,
): ClaudeToolResult {
  const fileText = options?.fileText ?? null;
  const answers = options?.answers ?? null;
  const mcpResult = options?.mcpResult ?? null;
  const fallbackOutput = options?.fallbackOutput ?? null;

  const raw = call.output ?? "";
  const output = raw.length > 0 ? raw : (fallbackOutput ?? "");
  const content = cut(output.length === 0 ? "(no output)" : output);

  if (mcpResult !== null) {
    return {
      content: mcpContent(mcpResult.content),
      isError: mcpResult.isError === true || call.failed,
      structured: null,
    };
  }

  switch (name) {
    case "TodoWrite":
      return {
        content: "Todos have been modified successfully.",
        isError: false,
        structured: { newTodos: mapSteps(call.input).todos },
      };
    case "AskUserQuestion":
      if (answers !== null) {
        const said = Object.entries(answers)
          .map(([key, value]) => `"${key}"="${value}"`)
          .join(", ");
        return {
          content: `User has answered your questions: ${said}. You can now continue with the user's answers in mind.`,
          isError: false,
          structured: { answers },
        };
      }
      break;
    // agy omits search_web results over ACP; when recovered from its local
    // transcript/step output, convert trailing `Sources:` links into a
    // standard `Links: [...]` line so web icons parse them uniformly.
    case "WebSearch":
      if (!call.failed) {
        if (output.length === 0) {
          return { content: "", isError: false, structured: null };
        }
        return {
          content: webSearchOutput(output),
          isError: false,
          structured: null,
        };
      }
      break;
    case "Bash": {
      const text = commandOutput(output);
      const exit =
        isRecord(call.rawOutput) &&
        typeof call.rawOutput.exit_code === "number" &&
        Number.isInteger(call.rawOutput.exit_code)
          ? call.rawOutput.exit_code
          : null;
      const failed = call.failed || (exit !== null && exit !== 0);
      const parts: string[] = [];
      if (exit !== null && exit !== 0) parts.push(`Exit code ${exit}`);
      if (text.length > 0) parts.push(text);
      const shown = parts.join("\n");
      return {
        // A failed result must say something: the API refuses an empty one.
        content: cut(shown.length === 0 && failed ? "(no output)" : shown),
        isError: failed,
        structured: { stdout: cut(text), stderr: "", interrupted: false },
      };
    }
    case "Write":
    case "Edit": {
      if (call.failed) break;
      const diff = call.diff;
      if (diff === null) break;
      const before = diff.oldText ?? "";
      if (before.length === 0) {
        return {
          content: `File created successfully at: ${diff.path}`,
          isError: false,
          structured: {
            type: "create",
            filePath: diff.path,
            content: diff.newText,
          },
        };
      }
      // agy tells the region it changed, or the whole file: where in the file
      // it is, from the file as it now stands.
      const at = fileText === null ? -1 : fileText.indexOf(diff.newText);
      let offset = 0;
      if (at > 0 && fileText !== null) {
        for (let i = 0; i < at; i++) {
          if (fileText.charCodeAt(i) === 0x0a) offset++;
        }
      }
      const hunk = computeHunk(before, diff.newText, offset);
      const structured: Record<string, unknown> = {
        filePath: diff.path,
        oldString: hunk?.before ?? before,
        newString: hunk?.after ?? diff.newText,
      };
      if (fileText === diff.newText) {
        structured.originalFile = before;
      }
      structured.structuredPatch = hunk === null ? [] : [hunk.patch];
      return {
        content: `The file ${diff.path} has been updated successfully.`,
        isError: false,
        structured,
      };
    }
  }

  return { content, isError: call.failed, structured: null };
}

interface PatchHunk {
  before: string;
  after: string;
  patch: {
    oldStart: number;
    oldLines: number;
    newStart: number;
    newLines: number;
    lines: string[];
  };
}

function computeHunk(
  before: string,
  after: string,
  offset: number,
): PatchHunk | null {
  const a = before.split("\n");
  const b = after.split("\n");
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) {
    start++;
  }
  if (start === a.length && start === b.length) return null;
  let end = 0;
  while (
    end < a.length - start &&
    end < b.length - start &&
    a[a.length - 1 - end] === b[b.length - 1 - end]
  ) {
    end++;
  }
  const context = 3;
  const from = start < context ? 0 : start - context;
  const tail = end < context ? end : context;
  const oldLines = a.slice(from, a.length - end + tail);
  const newLines = b.slice(from, b.length - end + tail);
  const lines: string[] = [];
  for (const line of a.slice(from, start)) lines.push(` ${line}`);
  for (const line of a.slice(start, a.length - end)) lines.push(`-${line}`);
  for (const line of b.slice(start, b.length - end)) lines.push(`+${line}`);
  for (const line of a.slice(a.length - end, a.length - end + tail)) {
    lines.push(` ${line}`);
  }
  return {
    before: oldLines.join("\n"),
    after: newLines.join("\n"),
    patch: {
      oldStart: offset + from + 1,
      oldLines: oldLines.length,
      newStart: offset + from + 1,
      newLines: newLines.length,
      lines,
    },
  };
}

/**
 * Matches a Markdown citation line in Antigravity's `search_web` output, e.g.
 * `[1] [github.com](https://vertexaisearch.cloud.google.com/...)`.
 */
const AGY_WEB_SOURCE_PATTERN =
  /^\[\d+\]\s*\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)\s*$/;

function webSearchOutput(output: string): string {
  const lines = splitLines(output);
  if (
    lines.some((line) => {
      const trimmed = line.trimStart();
      return trimmed.startsWith("Links:") || trimmed.startsWith("Results:");
    })
  ) {
    return cut(output);
  }

  let end = lines.length;
  while (end > 0) {
    const trimmed = lines[end - 1]!.trim();
    if (
      trimmed.length === 0 ||
      trimmed.startsWith("Note: Source URLs are HTTP redirects")
    ) {
      end--;
      continue;
    }
    break;
  }

  const links: Array<{ title: string; url: string }> = [];
  let sourcesHeader: number | null = null;
  for (let i = end - 1; i >= 0; i--) {
    if (lines[i]!.trim() === "Sources:") {
      sourcesHeader = i;
      break;
    }
  }

  let bodyEnd = end;
  if (sourcesHeader !== null) {
    for (let i = sourcesHeader + 1; i < end; i++) {
      const match = AGY_WEB_SOURCE_PATTERN.exec(lines[i]!.trim());
      if (match !== null) {
        links.push({ title: match[1]!.trim(), url: match[2]! });
      }
    }
    if (links.length > 0) {
      bodyEnd = sourcesHeader;
    }
  } else {
    let start = end;
    while (start > 0) {
      const trimmed = lines[start - 1]!.trim();
      if (trimmed.length === 0 || AGY_WEB_SOURCE_PATTERN.test(trimmed)) {
        start--;
        continue;
      }
      break;
    }
    for (let i = start; i < end; i++) {
      const match = AGY_WEB_SOURCE_PATTERN.exec(lines[i]!.trim());
      if (match !== null) {
        links.push({ title: match[1]!.trim(), url: match[2]! });
      }
    }
    if (links.length > 0) {
      bodyEnd = start;
    }
  }

  if (links.length === 0) return cut(output);

  const body = lines.slice(0, bodyEnd).join("\n").trimEnd();
  const linksLine = `Links: ${JSON.stringify(links)}`;
  if (body.length === 0) return linksLine;
  const budget = maxResultChars - linksLine.length - 2;
  const keptBody =
    budget > 0 && body.length > budget
      ? `${body.slice(0, budget)}\n… (${body.length - budget} more characters)`
      : body;
  return `${keptBody}\n\n${linksLine}`;
}

function commandOutput(output: string): string {
  const marker = "Command output:\n";
  const at = output.indexOf(marker);
  if (at >= 0) return output.slice(at + marker.length).trimEnd();
  return output
    .split("\n")
    .filter(
      (line) =>
        !line.startsWith("Created At: ") && !line.startsWith("Completed At: "),
    )
    .join("\n")
    .trim();
}

function mcpContent(content: unknown): string | ClaudeToolResultBlock[] {
  const blocks: ClaudeToolResultBlock[] = [];
  if (Array.isArray(content)) {
    for (const block of content) {
      if (
        isRecord(block) &&
        block.type === "text" &&
        typeof block.text === "string"
      ) {
        blocks.push({ type: "text", text: cut(block.text) });
      } else if (
        isRecord(block) &&
        block.type === "image" &&
        typeof block.data === "string" &&
        typeof block.mimeType === "string"
      ) {
        blocks.push({
          type: "image",
          source: {
            type: "base64",
            media_type: block.mimeType,
            data: block.data,
          },
        });
      } else {
        blocks.push({ type: "text", text: cut(JSON.stringify(block)) });
      }
    }
  }
  if (blocks.some((block) => block.type === "image")) return blocks;
  const text = blocks
    .map((block) => (block.type === "text" ? block.text : ""))
    .join("\n");
  return text.length === 0 ? "(no output)" : cut(text);
}

/** An `update` of `plan` as Claude Code's `TodoWrite` input. */
export function claudeTodos(update: Record<string, unknown>): ClaudeTodosInput {
  const todos: ClaudeTodo[] = [];
  if (Array.isArray(update.entries)) {
    for (const entry of update.entries) {
      if (isRecord(entry)) {
        todos.push(mapTodo(stringify(entry.content ?? ""), entry.status));
      }
    }
  }
  return { todos };
}

interface FormField {
  key: string;
  title: string;
  choices: Array<[id: string, label: string]>;
  many: boolean;
  other: string | null;
}

/**
 * A form agy asks the user to fill in (`elicitation/create`), as its
 * `ask_question` sends one: each question a field, its title the question,
 * its choices numbered (`oneOf`; `items.anyOf` for a pick of several), and
 * beside it `<field>_other` for an answer in the user's words.
 */
export class AgyQuestionForm {
  private readonly fields: FormField[];

  private constructor(fields: FormField[]) {
    this.fields = fields;
  }

  /**
   * `schema` (its `requestedSchema`) as questions; `null` for a form that is
   * not all questions with choices.
   */
  static of(schema: unknown): AgyQuestionForm | null {
    if (!isRecord(schema) || !isRecord(schema.properties)) return null;
    const properties = schema.properties;
    const fields: FormField[] = [];
    for (const [key, value] of Object.entries(properties)) {
      if (!isRecord(value)) return null;
      if (
        key.endsWith("_other") &&
        hasOwn(properties, key.slice(0, key.length - 6))
      ) {
        continue;
      }
      const items = value.items;
      const many = value.type === "array";
      const choices: Array<[string, string]> = [];

      const rawChoiceLists: unknown[] = [];
      if (Array.isArray(value.oneOf)) rawChoiceLists.push(...value.oneOf);
      if (isRecord(items)) {
        const itemChoices = items.anyOf ?? items.oneOf;
        if (Array.isArray(itemChoices)) rawChoiceLists.push(...itemChoices);
      }
      for (const choice of rawChoiceLists) {
        if (isRecord(choice) && choice.const != null) {
          const id = String(choice.const);
          choices.push([id, choice.title == null ? id : String(choice.title)]);
        }
      }

      const rawEnums: unknown[] = [];
      if (Array.isArray(value.enum)) rawEnums.push(...value.enum);
      if (isRecord(items) && Array.isArray(items.enum)) {
        rawEnums.push(...items.enum);
      }
      for (const id of rawEnums) {
        const text = id == null ? "null" : String(id);
        choices.push([text, text]);
      }

      if (choices.length === 0) return null;
      const otherKey = `${key}_other`;
      fields.push({
        key,
        title: value.title == null ? key : String(value.title),
        choices,
        many,
        other: hasOwn(properties, otherKey) ? otherKey : null,
      });
    }
    return fields.length > 0 ? new AgyQuestionForm(fields) : null;
  }

  /** The questions, as `AskUserQuestion`'s input has them. */
  get questions(): AskUserQuestionItem[] {
    return this.fields.map((field) => ({
      question: field.title,
      header: "",
      options: field.choices.map(([, label]) => ({ label, description: "" })),
      multiSelect: field.many,
    }));
  }

  /**
   * Picks the first option for every question: used by unattended bots so
   * elicitation forms never block waiting for a user at the desktop.
   */
  autoAnswers(): Record<string, string> {
    const out: Record<string, string> = {};
    for (const field of this.fields) {
      if (field.choices.length > 0) {
        out[field.title] = field.choices[0]![1];
      }
    }
    return out;
  }

  /**
   * The form filled in with `answers` (`AskUserQuestion`'s: by question, the
   * choices picked joined by `, `): the choices as their numbers, what matches
   * none in the user's words.
   */
  content(answers: Readonly<Record<string, string>>): Record<string, unknown> {
    const out: Record<string, unknown> = {};
    for (const field of this.fields) {
      if (!hasOwn(answers, field.title)) continue;
      const answer = answers[field.title];
      if (answer == null) continue;
      const picked: string[] = [];
      let rest = answer.trim();
      // Labels may hold `, `: the longest that fits is taken first.
      const byLength = [...field.choices].sort(
        (a, b) => b[1].length - a[1].length,
      );
      while (rest.length > 0) {
        const match = byLength.find(
          (c) => rest === c[1] || rest.startsWith(`${c[1]}, `),
        );
        if (match === undefined || (!field.many && picked.length > 0)) break;
        picked.push(match[0]);
        rest = rest.slice(match[1].length);
        if (rest.startsWith(", ")) rest = rest.slice(2);
      }
      if (picked.length > 0) {
        out[field.key] = field.many ? picked : picked[0]!;
      }
      if (rest.length > 0 && field.other !== null) {
        out[field.other] = rest;
      }
    }
    return out;
  }
}

/**
 * Best-effort automatic answers for an arbitrary JSON Schema (`requestedSchema`)
 * that did not match `AgyQuestionForm`: picks the first choice for choice
 * fields, fills `autoElicitFallbackAnswer` for free-text string fields, and
 * `true` for boolean confirmations. Returns `null` when no fields can be
 * populated.
 */
export function autoElicitContent(
  schema: unknown,
): Record<string, unknown> | null {
  if (!isRecord(schema) || !isRecord(schema.properties)) return null;
  const properties = schema.properties;
  const entries = Object.entries(properties);
  if (entries.length === 0) return null;

  const out: Record<string, unknown> = {};
  for (const [key, value] of entries) {
    if (!isRecord(value)) continue;
    if (
      key.endsWith("_other") &&
      hasOwn(properties, key.slice(0, key.length - 6))
    ) {
      continue;
    }
    const type = value.type;
    const many = type === "array";
    const items = value.items;

    const rawChoices: unknown[] = [];
    if (Array.isArray(value.oneOf)) rawChoices.push(...value.oneOf);
    if (Array.isArray(value.anyOf)) rawChoices.push(...value.anyOf);
    if (isRecord(items)) {
      const itemChoices = items.anyOf ?? items.oneOf;
      if (Array.isArray(itemChoices)) rawChoices.push(...itemChoices);
    }

    let firstChoice: unknown = null;
    for (const choice of rawChoices) {
      if (isRecord(choice) && choice.const != null) {
        firstChoice = choice.const;
        break;
      }
    }
    if (firstChoice === null) {
      const enumValues =
        value.enum ?? (isRecord(items) ? items.enum : undefined);
      if (Array.isArray(enumValues) && enumValues.length > 0) {
        firstChoice = enumValues[0];
      }
    }
    if (firstChoice != null) {
      out[key] = many ? [firstChoice] : firstChoice;
    } else if (type === "string") {
      out[key] = autoElicitFallbackAnswer;
    } else if (type === "boolean") {
      out[key] = true;
    }
  }
  return Object.keys(out).length === 0 ? null : out;
}
