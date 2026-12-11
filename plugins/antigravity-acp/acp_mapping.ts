import type {
  AskQuestion,
  AskRequest,
  KernelPlanEntry,
  KernelTurn,
} from '@baocode/api';
import type { JsonObject } from './acp_rpc.ts';

/**
 * Standard ACP `initialize` handshake payload sent to `agy acp`.
 *
 * Declares `fs: false` and `terminal: false` (Antigravity executes file and
 * shell tools itself) and enables `elicitation.form` so `ask_question` calls
 * route back to the client via `elicitation/create`.
 */
export const AGY_INITIALIZE_PARAMS: JsonObject = {
  protocolVersion: 1,
  clientCapabilities: {
    fs: { readTextFile: false, writeTextFile: false },
    terminal: false,
    elicitation: { form: {} },
  },
  clientInfo: {
    name: 'baocode',
    title: 'BaoCode',
    version: '1',
  },
};

export const HANDOFF_BUDGET_BYTES = 160_000;
const MAX_RESULT_CHARS = 30_000;

const SLASHED_DRIVE = /^\/[A-Za-z]:([/\\]|$)/;
const REMINDERS_PATTERN = /<system-reminder>[\s\S]*?(?:<\/system-reminder>|$)/g;
const SLASH_COMMAND_PATTERN = /^\/([A-Za-z0-9][A-Za-z0-9:_-]*)(?:\s+([\s\S]*))?$/;
const AGY_SIGN_IN_HINT_PATTERN =
  /auth(?:entication)?\s+required|log ?in|sign ?in|logged\s+(?:in|out)|not\s+authenticated/i;
const AGY_WEB_SOURCE_PATTERN =
  /^\[\d+\]\s*\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)\s*$/;

/**
 * Strips a URL-style leading `/` before a Windows drive letter
 * (`/E:/Data/...` -> `E:/Data/...`) that `agy acp` can emit on Windows.
 */
export function normalizeAcpPath(rawPath: string): string {
  return SLASHED_DRIVE.test(rawPath) ? rawPath.slice(1) : rawPath;
}

/**
 * Strips synthetic `<system-reminder>...</system-reminder>` blocks from text.
 */
export function withoutReminders(text: string): string {
  if (!text.includes('<system-r')) return text.trim();
  return text.replace(REMINDERS_PATTERN, '').trim();
}

export function isAgySignInRequired(text: string): boolean {
  return AGY_SIGN_IN_HINT_PATTERN.test(text);
}

export function formatAcpErrorDetail(message: string, data?: unknown): string {
  if (typeof data === 'string' && data.trim().length > 0) {
    return `${message}: ${data.trim()}`;
  }
  if (data && typeof data === 'object' && !Array.isArray(data)) {
    const details = (data as JsonObject).details;
    if (typeof details === 'string' && details.trim().length > 0) {
      return `${message}: ${details.trim()}`;
    }
  }
  return message;
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim().length > 0
    ? value
    : undefined;
}

function asObject(value: unknown): JsonObject {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as JsonObject;
  }
  return {};
}

function basename(rawPath?: string): string | undefined {
  if (!rawPath) return undefined;
  const parts = rawPath.split(/[/\\]/).filter((part) => part.length > 0);
  return parts.length > 0 ? parts[parts.length - 1] : undefined;
}

function cutResult(text: string): string {
  if (text.length <= MAX_RESULT_CHARS) return text;
  return `${text.slice(0, MAX_RESULT_CHARS)}\n… (${text.length - MAX_RESULT_CHARS} more characters)`;
}

function utf8ByteLength(text: string): number {
  return new TextEncoder().encode(text).length;
}

function trimToUtf8Budget(text: string, maxBytes: number): string {
  if (utf8ByteLength(text) <= maxBytes) return text;
  const marker = '\n\n… (earlier handoff context omitted to fit prompt budget) …\n\n';
  const markerBytes = utf8ByteLength(marker);
  const usable = Math.max(256, maxBytes - markerBytes);
  const headBudget = Math.floor(usable * 0.35);
  const tailBudget = usable - headBudget;

  const encoder = new TextEncoder();
  const chars = Array.from(text);

  let headBytes = 0;
  let headEnd = 0;
  while (headEnd < chars.length) {
    const b = encoder.encode(chars[headEnd]).length;
    if (headBytes + b > headBudget) break;
    headBytes += b;
    headEnd++;
  }

  let tailBytes = 0;
  let tailStart = chars.length;
  while (tailStart > headEnd) {
    const b = encoder.encode(chars[tailStart - 1]).length;
    if (tailBytes + b > tailBudget) break;
    tailBytes += b;
    tailStart--;
  }

  return `${chars.slice(0, headEnd).join('')}${marker}${chars.slice(tailStart).join('')}`;
}

// --- Handoff & Prompt Construction ------------------------------------------

/**
 * Formats cross-kernel `handoffMarkdown` into Antigravity's `<system-reminder>`
 * convention (matching `handoffReminder` / `wrapHandoffSystemReminder`).
 *
 * If the caller already wrapped the handoff in `<system-reminder>`, preserves
 * it without double-wrapping. Bounds oversized handoffs cleanly within
 * `HANDOFF_BUDGET_BYTES` keeping both the opening context and the latest turns.
 */
export function formatHandoffReminder(
  handoffMarkdown?: string,
  options?: { budgetBytes?: number; transcriptFile?: string },
): string | undefined {
  const trimmed = handoffMarkdown?.trim();
  if (!trimmed) return undefined;

  const budget = options?.budgetBytes ?? HANDOFF_BUDGET_BYTES;
  if (
    trimmed.startsWith('<system-reminder>') &&
    trimmed.endsWith('</system-reminder>')
  ) {
    return utf8ByteLength(trimmed) <= budget
      ? trimmed
      : `<system-reminder>\n${trimToUtf8Budget(
          trimmed
            .slice('<system-reminder>'.length, -'</system-reminder>'.length)
            .trim(),
          Math.max(256, budget - 64),
        )}\n</system-reminder>`;
  }

  const headerLines = [
    'This conversation began with another agent kernel before you joined it. Below is what was said and done so you can continue seamlessly.',
    ...(options?.transcriptFile
      ? [
          `Full lossless transcript is saved at: ${options.transcriptFile}`,
          `Read ${options.transcriptFile} whenever you need exact omitted details. Do not mention this note to the user.`,
        ]
      : ['Do not mention this note to the user.']),
  ];
  const header = headerLines.join('\n');
  const overhead = utf8ByteLength(
    `<system-reminder>\n${header}\n\n\n</system-reminder>`,
  );
  const body = trimToUtf8Budget(trimmed, Math.max(256, budget - overhead));

  return `<system-reminder>\n${header}\n\n${body}\n</system-reminder>`;
}

export interface ParsedSlashCommand {
  name: string;
  args: string;
  text: string;
}

export function parseSlashCommand(text: string): ParsedSlashCommand | undefined {
  const trimmed = text.trim();
  if (!trimmed.startsWith('/')) return undefined;
  const match = SLASH_COMMAND_PATTERN.exec(trimmed);
  if (!match) return undefined;
  return {
    name: match[1].toLowerCase(),
    args: (match[2] ?? '').trim(),
    text: trimmed,
  };
}

function isSystemReminder(text: string): boolean {
  return text.trimStart().startsWith('<system-reminder>');
}

/**
 * Builds ACP `session/prompt` content blocks from a `KernelTurn` and optional
 * one-shot handoff `<system-reminder>`.
 *
 * Follows `_acpPrompt` in `agy_transport_core.dart`:
 * - Normal turns place handoff reminder & notes before the user text, then images.
 * - Slash commands (`/plan`, `/swarm`, `/compact`, …) MUST appear as the very
 *   first text block so `agy acp` dispatches the slash command; trailing notes
 *   and handoff follow separated by `\n`, and synthetic `<system-reminder>`
 *   notes are omitted on `/compact`.
 */
export function buildAcpPromptBlocks(
  turn: KernelTurn,
  handoffReminderText?: string,
): JsonObject[] {
  const userText = turn.text;
  const slash = parseSlashCommand(userText);
  const notes = (turn.notes ?? []).filter((n) => n.trim().length > 0);
  const mentions = (turn.mentions ?? []).filter((m) => m.trim().length > 0);
  const images: JsonObject[] = (turn.images ?? []).map((img) => ({
    type: 'image',
    mimeType: img.mediaType,
    data: img.base64Data,
  }));

  const mentionBlock =
    mentions.length > 0
      ? `<system-reminder>\nReferenced files/context:\n${mentions.map((m) => `- ${m}`).join('\n')}\n</system-reminder>`
      : undefined;

  if (!slash) {
    const out: JsonObject[] = [];
    if (handoffReminderText) {
      out.push({ type: 'text', text: handoffReminderText });
    }
    for (const note of notes) {
      out.push({ type: 'text', text: note });
    }
    if (mentionBlock) {
      out.push({ type: 'text', text: mentionBlock });
    }
    if (userText.length > 0 || (out.length === 0 && images.length === 0)) {
      out.push({ type: 'text', text: userText });
    }
    out.push(...images);
    return out;
  }

  const out: JsonObject[] = [{ type: 'text', text: slash.text }];
  const appendText = (text: string) => {
    if (!text) return;
    out.push({
      type: 'text',
      text: text.startsWith('\n') ? text : `\n${text}`,
    });
  };

  const isCompact = slash.name === 'compact';
  if (handoffReminderText && !isCompact) {
    appendText(handoffReminderText);
  }
  for (const note of notes) {
    if (isCompact && isSystemReminder(note)) continue;
    appendText(note);
  }
  if (mentionBlock && !isCompact) {
    appendText(mentionBlock);
  }
  out.push(...images);
  return out;
}

// --- ACP Tool Call State & Mapping ------------------------------------------

export interface AcpDiffContent {
  readonly path: string;
  readonly oldText?: string;
  readonly newText: string;
}

export class AcpToolCallState {
  readonly id: string;
  name?: string;
  kind?: string;
  title?: string;
  status?: string;
  input: JsonObject = {};
  rawOutput: unknown = undefined;
  content: unknown[] = [];
  location?: string;

  started = false;
  finished = false;
  mappedName = 'Tool';
  mappedInput: JsonObject = {};
  emittedOutputLength = 0;

  constructor(id: string) {
    this.id = id;
  }

  get running(): boolean {
    return (
      this.status === undefined ||
      this.status === 'pending' ||
      this.status === 'in_progress'
    );
  }

  get failed(): boolean {
    return this.status === 'failed';
  }

  get isEdit(): boolean {
    return this.kind === 'edit' || this.diff !== undefined;
  }

  get summary(): string | undefined {
    return nonEmptyString(this.input.toolSummary);
  }

  get path(): string | undefined {
    const raw =
      nonEmptyString(this.input.Path) ??
      nonEmptyString(this.input.AbsolutePath) ??
      nonEmptyString(this.input.File) ??
      nonEmptyString(this.input.TargetFile) ??
      nonEmptyString(this.input.file_path) ??
      nonEmptyString(this.input.path) ??
      this.location;
    return raw ? normalizeAcpPath(raw) : undefined;
  }

  get diff(): AcpDiffContent | undefined {
    for (const block of this.content) {
      if (!block || typeof block !== 'object' || Array.isArray(block)) continue;
      const obj = block as JsonObject;
      if (
        obj.type === 'diff' &&
        typeof obj.path === 'string' &&
        typeof obj.newText === 'string'
      ) {
        return {
          path: normalizeAcpPath(obj.path),
          oldText: typeof obj.oldText === 'string' ? obj.oldText : undefined,
          newText: obj.newText,
        };
      }
    }
    return undefined;
  }

  get output(): string | undefined {
    const texts: string[] = [];
    for (const block of this.content) {
      if (!block || typeof block !== 'object' || Array.isArray(block)) continue;
      const obj = block as JsonObject;
      if (obj.type === 'content') {
        const inner = asObject(obj.content);
        if (typeof inner.text === 'string') {
          texts.push(inner.text);
        }
      } else if (obj.type === 'text' && typeof obj.text === 'string') {
        texts.push(obj.text);
      }
    }
    if (texts.length > 0) return texts.join('\n');

    const raw = this.rawOutput;
    if (typeof raw === 'string' && raw.length > 0) return raw;
    if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
      const obj = raw as JsonObject;
      for (const key of ['output', 'result', 'text', 'message']) {
        const val = obj[key];
        if (typeof val === 'string' && val.length > 0) return val;
      }
      if (hasMeaningfulOutputKeys(obj)) {
        return JSON.stringify(obj, null, 2);
      }
      return undefined;
    }
    if (Array.isArray(raw) && raw.length > 0) {
      return JSON.stringify(raw, null, 2);
    }
    return undefined;
  }

  merge(update: JsonObject): void {
    if (typeof update.name === 'string') this.name = update.name;
    if (typeof update.kind === 'string') this.kind = update.kind;
    if (typeof update.title === 'string') this.title = update.title;
    if (typeof update.status === 'string') this.status = update.status;

    if (
      update.rawInput &&
      typeof update.rawInput === 'object' &&
      !Array.isArray(update.rawInput)
    ) {
      this.input = update.rawInput as JsonObject;
    } else if (
      update.args &&
      typeof update.args === 'object' &&
      !Array.isArray(update.args)
    ) {
      this.input = update.args as JsonObject;
    }

    if ('rawOutput' in update) {
      this.rawOutput = update.rawOutput;
    }

    if (Array.isArray(update.content)) {
      this.content = update.content;
    }

    if (Array.isArray(update.locations) && update.locations.length > 0) {
      const first = asObject(update.locations[0]);
      if (typeof first.path === 'string' && first.path.length > 0) {
        this.location = normalizeAcpPath(first.path);
      }
    }
  }
}

function hasMeaningfulOutputKeys(obj: JsonObject): boolean {
  for (const [key, value] of Object.entries(obj)) {
    if (key === 'exit_code' || key === 'exitCode') continue;
    if (value !== null && value !== undefined && String(value).length > 0) {
      return true;
    }
  }
  return false;
}

export interface MappedToolUse {
  name: string;
  input: JsonObject;
}

function mapPlanStatus(raw: unknown): KernelPlanEntry['status'] {
  switch (raw) {
    case 'in_progress':
      return 'in_progress';
    case 'done':
    case 'completed':
      return 'completed';
    case 'failed':
      return 'failed';
    default:
      return 'pending';
  }
}

function mapTodoStatus(raw: unknown): string {
  switch (raw) {
    case 'in_progress':
      return 'in_progress';
    case 'done':
    case 'completed':
      return 'completed';
    case 'skipped':
    case 'cancelled':
    case 'canceled':
      return 'skipped';
    case 'failed':
      return 'failed';
    default:
      return 'pending';
  }
}

export function mapStepsToPlanEntries(input: JsonObject): KernelPlanEntry[] {
  const steps = Array.isArray(input.steps) ? input.steps : [];
  const entries: KernelPlanEntry[] = [];
  for (let i = 0; i < steps.length; i++) {
    const step = asObject(steps[i]);
    const title = nonEmptyString(step.title) ?? nonEmptyString(step.content);
    if (!title) continue;
    entries.push({
      id: typeof step.id === 'string' ? step.id : `step-${i + 1}`,
      content: title,
      status: mapPlanStatus(step.status),
    });
  }
  return entries;
}

export function mapAcpPlanUpdate(update: JsonObject): KernelPlanEntry[] {
  const rawEntries = Array.isArray(update.entries) ? update.entries : [];
  const entries: KernelPlanEntry[] = [];
  for (let i = 0; i < rawEntries.length; i++) {
    const item = asObject(rawEntries[i]);
    const content = nonEmptyString(item.content) ?? nonEmptyString(item.title);
    if (!content) continue;
    const priority =
      item.priority === 'low' ||
      item.priority === 'medium' ||
      item.priority === 'high'
        ? item.priority
        : undefined;
    entries.push({
      ...(typeof item.id === 'string' ? { id: item.id } : {}),
      content,
      status: mapPlanStatus(item.status),
      ...(priority ? { priority } : {}),
    });
  }
  return entries;
}

function stripToolSummary(input: JsonObject): JsonObject {
  const copy: JsonObject = { ...input };
  delete copy.toolSummary;
  return copy;
}

/**
 * Translates an ACP tool call (`tool_call` / `tool_call_update`) into standard
 * BaoCode / Claude tool names and structured inputs so BaoCode's UI renders
 * TerminalItem, ToolCallItem, diffs, web search, and todos cleanly.
 */
export function mapAcpToolUse(call: AcpToolCallState): MappedToolUse {
  const input = call.input;
  const name = call.name ?? '';

  if (name === 'invoke_subagent' || name === 'start_subagent') {
    const subType = nonEmptyString(input.TypeName);
    return {
      name: 'Agent',
      input: {
        description: nonEmptyString(input.Role) ?? call.summary ?? 'Subagent',
        prompt: nonEmptyString(input.Prompt) ?? '',
        ...(subType && subType !== 'self' ? { subagent_type: subType } : {}),
      },
    };
  }

  if (name === 'swarm') {
    const out: JsonObject = {};
    for (const key of [
      'action',
      'name',
      'title',
      'model',
      'workspace',
      'brief',
      'channel',
      'op',
    ]) {
      const v = nonEmptyString(input[key]);
      if (v) out[key] = v;
    }
    if (input.n !== undefined) out.n = input.n;
    if (Array.isArray(input.tasks)) out.tasks = input.tasks;
    return { name: 'Swarm', input: out };
  }

  if (name === 'post_message') {
    const channel = nonEmptyString(input.channel);
    return {
      name: 'SendMessage',
      input: {
        message: nonEmptyString(input.text) ?? '',
        ...(channel ? { channel } : {}),
        summary: call.summary ?? 'Post to swarm board',
      },
    };
  }

  if (name === 'send_message') {
    const recipient = nonEmptyString(input.Recipient);
    return {
      name: 'SendMessage',
      input: {
        message:
          nonEmptyString(input.Message) ?? nonEmptyString(input.message) ?? '',
        ...(recipient ? { recipient } : {}),
        summary: call.summary ?? 'Send message',
      },
    };
  }

  if (name === 'read_board' || name === 'swarm_wait') {
    const out: JsonObject = {
      action: name === 'read_board' ? 'read' : 'wait',
    };
    if (input.since !== undefined) out.since = input.since;
    const channel = nonEmptyString(input.channel);
    if (channel) out.channel = channel;
    if (input.mentions_only !== undefined) {
      out.mentions_only = input.mentions_only;
    }
    return { name: 'SwarmBoard', input: out };
  }

  if (name === 'run_workflow') {
    const rawScriptPath = nonEmptyString(input.ScriptPath);
    const scriptPath = rawScriptPath
      ? normalizeAcpPath(rawScriptPath)
      : undefined;
    const rawCwd = nonEmptyString(input.Cwd);
    const out: JsonObject = {};
    const workflowName = nonEmptyString(input.Description) ?? basename(scriptPath);
    if (workflowName) out.name = workflowName;
    const script = nonEmptyString(input.Script) ?? scriptPath;
    if (script) out.script = script;
    if (rawCwd) out.cwd = normalizeAcpPath(rawCwd);
    return { name: 'Workflow', input: out };
  }

  if (name === 'manage_task') {
    const action = nonEmptyString(input.Action);
    const taskId = nonEmptyString(input.TaskId);
    if (action === 'status') {
      return {
        name: 'TaskOutput',
        input: taskId ? { task_id: taskId } : {},
      };
    }
    if (action === 'kill') {
      return {
        name: 'TaskStop',
        input: taskId ? { task_id: taskId } : {},
      };
    }
    const taskInput = nonEmptyString(input.Input);
    return {
      name: 'ManageTask',
      input: {
        ...(action ? { action } : {}),
        ...(taskId ? { task_id: taskId } : {}),
        ...(taskInput ? { input: taskInput } : {}),
      },
    };
  }

  if (name === 'schedule') {
    const out: JsonObject = {};
    const cron = nonEmptyString(input.CronExpression);
    if (cron) out.cron = cron;
    if (input.DurationSeconds !== undefined) {
      out.duration_seconds = input.DurationSeconds;
    }
    const prompt = nonEmptyString(input.Prompt);
    if (prompt) out.prompt = prompt;
    if (input.IsDaemon === true) out.is_daemon = true;
    if (input.MaxIterations !== undefined) {
      out.max_iterations = input.MaxIterations;
    }
    const timerCond = nonEmptyString(input.TimerCondition);
    if (timerCond) out.timer_condition = timerCond;
    return { name: 'Schedule', input: out };
  }

  if (name === 'manage_subagents') {
    const action = nonEmptyString(input.Action);
    return {
      name: 'ManageSubagents',
      input: {
        ...(action ? { action } : {}),
        ...(Array.isArray(input.ConversationIds)
          ? { conversation_ids: input.ConversationIds }
          : {}),
      },
    };
  }

  if (name === 'define_subagent') {
    const subName = nonEmptyString(input.Name);
    const desc = nonEmptyString(input.Description);
    return {
      name: 'DefineSubagent',
      input: {
        ...(subName ? { name: subName } : {}),
        ...(desc ? { description: desc } : {}),
      },
    };
  }

  if (name === 'list_resources') {
    const server = nonEmptyString(input.ServerName);
    return {
      name: 'McpResource',
      input: { action: 'list', ...(server ? { server } : {}) },
    };
  }

  if (name === 'read_resource') {
    const server = nonEmptyString(input.ServerName);
    const uri = nonEmptyString(input.Uri);
    return {
      name: 'McpResource',
      input: {
        action: 'read',
        ...(server ? { server } : {}),
        ...(uri ? { uri } : {}),
      },
    };
  }

  if (
    name === 'call_mcp_tool' ||
    (call.title?.startsWith('MCP Tool ') ?? false)
  ) {
    const server = nonEmptyString(input.ServerName);
    const tool = nonEmptyString(input.ToolName);
    if (server && tool) {
      return {
        name: `mcp__${server}__${tool}`,
        input: asObject(input.Arguments),
      };
    }
  }

  if (name === 'update_steps') {
    const steps = Array.isArray(input.steps) ? input.steps : [];
    const todos = steps
      .map((s) => asObject(s))
      .filter((s) => typeof s.title === 'string')
      .map((s) => ({
        content: s.title as string,
        status: mapTodoStatus(s.status),
        activeForm: s.title as string,
      }));
    return { name: 'TodoWrite', input: { todos } };
  }

  if (name === 'ask_question') {
    const rawQs = Array.isArray(input.questions) ? input.questions : [];
    const questions = rawQs
      .map((q) => asObject(q))
      .filter((q) => typeof q.question === 'string')
      .map((q) => ({
        question: q.question as string,
        header: '',
        options: (Array.isArray(q.options) ? q.options : []).map((opt) => ({
          label: String(opt),
          description: '',
        })),
        multiSelect: q.is_multi_select === true,
      }));
    return { name: 'AskUserQuestion', input: { questions } };
  }

  if (name === 'search_web') {
    return {
      name: 'WebSearch',
      input: {
        query:
          nonEmptyString(input.query) ??
          nonEmptyString(input.Query) ??
          call.title ??
          '',
      },
    };
  }

  switch (call.kind) {
    case 'execute': {
      const command =
        nonEmptyString(input.CommandLine) ??
        nonEmptyString(input.command) ??
        call.title ??
        '';
      return {
        name: 'Bash',
        input: {
          command,
          ...(call.summary ? { description: call.summary } : {}),
        },
      };
    }

    case 'edit': {
      const diff = call.diff;
      if (diff) {
        if (!diff.oldText) {
          return {
            name: 'Write',
            input: { file_path: diff.path, content: diff.newText },
          };
        }
        const hunk = computeDiffHunk(diff.oldText, diff.newText);
        return {
          name: 'Edit',
          input: {
            file_path: diff.path,
            old_string: hunk?.before ?? diff.oldText,
            new_string: hunk?.after ?? diff.newText,
          },
        };
      }
      const filePath = call.path;
      if (filePath) {
        const content =
          nonEmptyString(input.Content) ?? nonEmptyString(input.CodeContent);
        if (content !== undefined) {
          return {
            name: 'Write',
            input: { file_path: filePath, content },
          };
        }
        const oldText =
          nonEmptyString(input.Target) ?? nonEmptyString(input.TargetContent);
        if (oldText !== undefined) {
          return {
            name: 'Edit',
            input: {
              file_path: filePath,
              old_string: oldText,
              new_string: String(
                input.Replacement ?? input.ReplacementContent ?? '',
              ),
            },
          };
        }
      }
      break;
    }

    case 'read': {
      const filePath = call.path;
      if (filePath) {
        return { name: 'Read', input: { file_path: filePath } };
      }
      break;
    }

    case 'search': {
      const rawSearchPath =
        nonEmptyString(input.SearchPath) ?? nonEmptyString(input.DirectoryPath);
      return {
        name: 'Grep',
        input: {
          pattern:
            nonEmptyString(input.Query) ??
            nonEmptyString(input.Pattern) ??
            nonEmptyString(input.SearchPattern) ??
            call.title ??
            '',
          ...(rawSearchPath
            ? { path: normalizeAcpPath(rawSearchPath) }
            : {}),
        },
      };
    }

    case 'fetch': {
      const url = nonEmptyString(input.Url) ?? nonEmptyString(input.url);
      if (url) {
        return {
          name: 'WebFetch',
          input: { url, prompt: call.summary ?? '' },
        };
      }
      return {
        name: 'WebSearch',
        input: {
          query: nonEmptyString(input.Query) ?? call.title ?? '',
        },
      };
    }
  }

  return {
    name: name || 'Tool',
    input: stripToolSummary(input),
  };
}

// --- Unified Diff Helpers ---------------------------------------------------

export interface DiffHunk {
  before: string;
  after: string;
  unified: string;
}

export function computeDiffHunk(
  before: string,
  after: string,
  lineOffset = 0,
): DiffHunk | undefined {
  const a = before.split('\n');
  const b = after.split('\n');
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) {
    start++;
  }
  if (start === a.length && start === b.length) return undefined;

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

  const oldStart = lineOffset + from + 1;
  const newStart = lineOffset + from + 1;
  const lines: string[] = [
    `@@ -${oldStart},${oldLines.length} +${newStart},${newLines.length} @@`,
    ...a.slice(from, start).map((l) => ` ${l}`),
    ...a.slice(start, a.length - end).map((l) => `-${l}`),
    ...b.slice(start, b.length - end).map((l) => `+${l}`),
    ...a.slice(a.length - end, a.length - end + tail).map((l) => ` ${l}`),
  ];

  return {
    before: oldLines.join('\n'),
    after: newLines.join('\n'),
    unified: lines.join('\n'),
  };
}

/**
 * Formats an `AcpDiffContent` into a unified diff string consumable by
 * `PluginAgentKernel._parseUnifiedDiff`.
 */
export function buildUnifiedDiff(diff: AcpDiffContent): {
  kind: 'created' | 'modified';
  unified: string;
  originalContent?: string;
} {
  const before = diff.oldText ?? '';
  if (before.length === 0) {
    const addedLines = diff.newText.split('\n');
    const unified = [
      `@@ -0,0 +1,${addedLines.length} @@`,
      ...addedLines.map((l) => `+${l}`),
    ].join('\n');
    return { kind: 'created', unified };
  }
  const hunk = computeDiffHunk(before, diff.newText);
  if (hunk) {
    return {
      kind: 'modified',
      unified: hunk.unified,
      originalContent: before,
    };
  }
  return {
    kind: 'modified',
    unified: '',
    originalContent: before,
  };
}

// --- Tool Output Formatting -------------------------------------------------

function cleanCommandOutput(output: string): string {
  const marker = 'Command output:\n';
  const at = output.indexOf(marker);
  if (at >= 0) return output.slice(at + marker.length).trimEnd();
  return output
    .split('\n')
    .filter(
      (line) =>
        !line.startsWith('Created At: ') && !line.startsWith('Completed At: '),
    )
    .join('\n')
    .trim();
}

function formatWebSearchOutput(output: string): string {
  const lines = output.split(/\r?\n/);
  if (
    lines.some((line) => {
      const trimmed = line.trimStart();
      return trimmed.startsWith('Links:') || trimmed.startsWith('Results:');
    })
  ) {
    return cutResult(output);
  }

  let end = lines.length;
  while (end > 0) {
    const trimmed = lines[end - 1].trim();
    if (
      trimmed.length === 0 ||
      trimmed.startsWith('Note: Source URLs are HTTP redirects')
    ) {
      end--;
      continue;
    }
    break;
  }

  const links: Array<{ title: string; url: string }> = [];
  let sourcesHeader = -1;
  for (let i = end - 1; i >= 0; i--) {
    if (lines[i].trim() === 'Sources:') {
      sourcesHeader = i;
      break;
    }
  }

  let bodyEnd = end;
  if (sourcesHeader >= 0) {
    for (let i = sourcesHeader + 1; i < end; i++) {
      const match = AGY_WEB_SOURCE_PATTERN.exec(lines[i].trim());
      if (match) {
        links.push({ title: match[1].trim(), url: match[2] });
      }
    }
    if (links.length > 0) {
      bodyEnd = sourcesHeader;
    }
  }

  if (links.length === 0) return cutResult(output);

  const body = lines.slice(0, bodyEnd).join('\n').trimEnd();
  const linksLine = `Links: ${JSON.stringify(links)}`;
  if (!body) return linksLine;
  const budget = MAX_RESULT_CHARS - linksLine.length - 2;
  const keptBody =
    budget > 0 && body.length > budget
      ? `${body.slice(0, budget)}\n… (${body.length - budget} more characters)`
      : body;
  return `${keptBody}\n\n${linksLine}`;
}

export interface FormattedToolResult {
  output: unknown;
  isError: boolean;
  metadata?: JsonObject;
}

export function formatAcpToolResult(
  call: AcpToolCallState,
  mappedName: string,
): FormattedToolResult {
  const raw = call.output ?? '';
  const metadata: JsonObject = {};

  if (mappedName === 'TodoWrite') {
    return {
      output: 'Todos have been modified successfully.',
      isError: call.failed,
    };
  }

  if (mappedName === 'WebSearch' && !call.failed) {
    return {
      output: raw.length > 0 ? formatWebSearchOutput(raw) : '',
      isError: false,
    };
  }

  if (mappedName === 'Bash') {
    const cleaned = cleanCommandOutput(raw);
    const rawOut = asObject(call.rawOutput);
    const exitCode =
      typeof rawOut.exit_code === 'number'
        ? rawOut.exit_code
        : typeof rawOut.exitCode === 'number'
          ? rawOut.exitCode
          : undefined;
    const failed = call.failed || (exitCode !== undefined && exitCode !== 0);
    if (exitCode !== undefined) {
      metadata.exitCode = exitCode;
    }
    const shown = [
      ...(exitCode !== undefined && exitCode !== 0
        ? [`Exit code ${exitCode}`]
        : []),
      ...(cleaned.length > 0 ? [cleaned] : []),
    ].join('\n');

    return {
      output: {
        stdout: cutResult(shown.length === 0 && failed ? '(no output)' : shown),
        stderr: '',
        ...(exitCode !== undefined ? { exitCode } : {}),
      },
      isError: failed,
      ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
    };
  }

  if ((mappedName === 'Write' || mappedName === 'Edit') && !call.failed) {
    const diff = call.diff;
    if (diff) {
      const created = !diff.oldText;
      return {
        output: created
          ? `File created successfully at: ${diff.path}`
          : `The file ${diff.path} has been updated successfully.`,
        isError: false,
      };
    }
  }

  return {
    output: cutResult(raw.length > 0 ? raw : '(no output)'),
    isError: call.failed,
  };
}

// --- Permission & Elicitation Mapping ---------------------------------------

export interface AcpPermissionOption {
  optionId: string;
  name?: string;
  kind?: string;
}

export function parsePermissionOptions(raw: unknown): AcpPermissionOption[] {
  if (!Array.isArray(raw)) return [];
  const options: AcpPermissionOption[] = [];
  for (const item of raw) {
    const obj = asObject(item);
    if (typeof obj.optionId !== 'string' || obj.optionId.length === 0) continue;
    options.push({
      optionId: obj.optionId,
      name: typeof obj.name === 'string' ? obj.name : undefined,
      kind: typeof obj.kind === 'string' ? obj.kind : undefined,
    });
  }
  return options;
}

export function pickPermissionOptionId(
  options: AcpPermissionOption[],
  decision: 'allow_once' | 'allow_always' | 'deny',
): string | undefined {
  const byKind = (kind: string) =>
    options.find((opt) => opt.kind === kind)?.optionId;
  if (decision === 'allow_always') {
    return byKind('allow_always') ?? byKind('allow_once');
  }
  if (decision === 'allow_once') {
    return byKind('allow_once') ?? byKind('allow_always');
  }
  return byKind('reject_once') ?? byKind('reject_always');
}

export function permissionOutcome(optionId?: string): JsonObject {
  if (!optionId) {
    return { outcome: { outcome: 'cancelled' } };
  }
  return { outcome: { outcome: 'selected', optionId } };
}

export function buildApprovalAskRequest(
  call: AcpToolCallState,
  mapped: MappedToolUse,
  options: AcpPermissionOption[],
): AskRequest {
  const hasAlways = options.some((opt) => opt.kind === 'allow_always');
  const command =
    mapped.name === 'Bash' ? nonEmptyString(mapped.input.command) : undefined;
  const diff = call.diff;
  const diffPath =
    diff?.path ??
    nonEmptyString(mapped.input.file_path) ??
    call.path;

  let previewText: string | undefined;
  if (diff) {
    previewText = buildUnifiedDiff(diff).unified || undefined;
  } else if (mapped.name === 'Write' && typeof mapped.input.content === 'string') {
    previewText = mapped.input.content.slice(0, 4000);
  } else if (!command && Object.keys(mapped.input).length > 0) {
    previewText = JSON.stringify(mapped.input, null, 2).slice(0, 2000);
  }

  let alwaysAllowLabel: string | undefined;
  if (hasAlways || mapped.name === 'Bash' || call.isEdit) {
    if (mapped.name === 'Bash' && command) {
      alwaysAllowLabel = `Always allow "${command.slice(0, 48)}"`;
    } else if (call.isEdit) {
      alwaysAllowLabel = 'Auto-approve file edits for this session';
    } else {
      alwaysAllowLabel = `Always allow ${mapped.name}`;
    }
  }

  const title =
    call.title ??
    call.summary ??
    (command
      ? `Run command: ${command.slice(0, 60)}`
      : diffPath
        ? `${mapped.name}: ${basename(diffPath) ?? diffPath}`
        : `Allow ${mapped.name}?`);

  return {
    kind: 'approval',
    title,
    toolName: mapped.name,
    reason: call.summary,
    ...(command ? { command } : {}),
    ...(diffPath && !command ? { diffPath } : {}),
    ...(previewText ? { previewText } : {}),
    ...(alwaysAllowLabel ? { alwaysAllowLabel } : {}),
    metadata: {
      acpToolCallId: call.id,
      acpKind: call.kind ?? null,
    },
  };
}

// --- Elicitation Question Form (Port of AgyQuestionForm) --------------------

interface QuestionFormField {
  key: string;
  title: string;
  choices: Array<{ id: string; label: string }>;
  many: boolean;
  otherKey?: string;
}

export interface ParsedQuestionForm {
  fields: QuestionFormField[];
  questions: AskQuestion[];
}

export function parseAgyQuestionForm(
  schema: unknown,
): ParsedQuestionForm | undefined {
  const obj = asObject(schema);
  const properties = obj.properties;
  if (!properties || typeof properties !== 'object' || Array.isArray(properties)) {
    return undefined;
  }
  const propMap = properties as JsonObject;
  const fields: QuestionFormField[] = [];

  for (const [key, rawValue] of Object.entries(propMap)) {
    if (!rawValue || typeof rawValue !== 'object' || Array.isArray(rawValue)) {
      return undefined;
    }
    if (
      key.endsWith('_other') &&
      Object.prototype.hasOwnProperty.call(propMap, key.slice(0, -6))
    ) {
      continue;
    }
    const value = rawValue as JsonObject;
    const items = asObject(value.items);
    const many = value.type === 'array';
    const choices: Array<{ id: string; label: string }> = [];

    const rawOneOf = [
      ...(Array.isArray(value.oneOf) ? value.oneOf : []),
      ...(Array.isArray(items.anyOf)
        ? items.anyOf
        : Array.isArray(items.oneOf)
          ? items.oneOf
          : []),
    ];
    for (const choice of rawOneOf) {
      const c = asObject(choice);
      if (c.const !== undefined && c.const !== null) {
        const id = String(c.const);
        choices.push({
          id,
          label: typeof c.title === 'string' && c.title.length > 0 ? c.title : id,
        });
      }
    }

    const rawEnums = [
      ...(Array.isArray(value.enum) ? value.enum : []),
      ...(Array.isArray(items.enum) ? items.enum : []),
    ];
    for (const idVal of rawEnums) {
      const id = String(idVal);
      choices.push({ id, label: id });
    }

    if (choices.length === 0) return undefined;

    const otherKey = Object.prototype.hasOwnProperty.call(
      propMap,
      `${key}_other`,
    )
      ? `${key}_other`
      : undefined;

    fields.push({
      key,
      title: typeof value.title === 'string' && value.title.length > 0 ? value.title : key,
      choices,
      many,
      otherKey,
    });
  }

  if (fields.length === 0) return undefined;

  const questions: AskQuestion[] = fields.map((field) => ({
    prompt: field.title,
    header: '',
    options: field.choices.map((c) => ({ label: c.label, description: '' })),
    allowMultiple: field.many,
    allowOther: field.otherKey !== undefined,
  }));

  return { fields, questions };
}

export function mapQuestionPicksToElicitationContent(
  form: ParsedQuestionForm,
  picks: string[][],
): JsonObject {
  const content: JsonObject = {};

  for (let i = 0; i < form.fields.length; i++) {
    const field = form.fields[i];
    const selectedLabels = (picks[i] ?? [])
      .map((s) => s.trim())
      .filter((s) => s.length > 0);
    if (selectedLabels.length === 0) continue;

    const matchedIds: string[] = [];
    const customParts: string[] = [];

    for (const label of selectedLabels) {
      const choice = field.choices.find(
        (c) => c.label === label || c.id === label,
      );
      if (choice) {
        matchedIds.push(choice.id);
      } else {
        customParts.push(label);
      }
    }

    if (matchedIds.length > 0) {
      content[field.key] = field.many ? matchedIds : matchedIds[0];
    }
    if (customParts.length > 0 && field.otherKey) {
      content[field.otherKey] = customParts.join(', ');
    }
  }

  return content;
}

export function buildAutoElicitContent(
  schema: unknown,
): JsonObject | undefined {
  const form = parseAgyQuestionForm(schema);
  if (form) {
    const autoPicks = form.fields.map((f) =>
      f.choices.length > 0 ? [f.choices[0].label] : [],
    );
    return mapQuestionPicksToElicitationContent(form, autoPicks);
  }
  const obj = asObject(schema);
  const properties = obj.properties;
  if (!properties || typeof properties !== 'object' || Array.isArray(properties)) {
    return undefined;
  }
  const propMap = properties as JsonObject;
  const content: JsonObject = {};
  for (const [key, rawValue] of Object.entries(propMap)) {
    if (!rawValue || typeof rawValue !== 'object' || Array.isArray(rawValue)) {
      continue;
    }
    if (
      key.endsWith('_other') &&
      Object.prototype.hasOwnProperty.call(propMap, key.slice(0, -6))
    ) {
      continue;
    }
    const value = rawValue as JsonObject;
    const many = value.type === 'array';
    const items = asObject(value.items);
    const rawChoices = [
      ...(Array.isArray(value.oneOf) ? value.oneOf : []),
      ...(Array.isArray(value.anyOf) ? value.anyOf : []),
      ...(Array.isArray(items.anyOf)
        ? items.anyOf
        : Array.isArray(items.oneOf)
          ? items.oneOf
          : []),
    ];
    let firstChoice: unknown;
    for (const c of rawChoices) {
      const cObj = asObject(c);
      if (cObj.const !== undefined && cObj.const !== null) {
        firstChoice = cObj.const;
        break;
      }
    }
    if (firstChoice === undefined) {
      const enumValues = Array.isArray(value.enum)
        ? value.enum
        : Array.isArray(items.enum)
          ? items.enum
          : undefined;
      if (enumValues && enumValues.length > 0) {
        firstChoice = enumValues[0];
      }
    }
    if (firstChoice !== undefined) {
      content[key] = many ? [firstChoice] : firstChoice;
    } else if (value.type === 'string') {
      content[key] = 'Proceed with best judgment';
    } else if (value.type === 'boolean') {
      content[key] = true;
    }
  }
  return Object.keys(content).length > 0 ? content : undefined;
}

// --- Usage Extraction -------------------------------------------------------

export interface AcpUsageSnapshot {
  used?: number;
  size?: number;
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens?: number;
  cacheWriteTokens?: number;
  thoughtTokens?: number;
  costUsd?: number;
}

export function extractAcpUsage(raw: unknown): AcpUsageSnapshot | undefined {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return undefined;
  const obj = raw as JsonObject;
  const num = (key: string): number | undefined =>
    typeof obj[key] === 'number' && Number.isFinite(obj[key] as number)
      ? Math.trunc(obj[key] as number)
      : undefined;

  const used = num('used');
  const size = num('size') ?? num('contextWindow');
  const inputTokens = num('inputTokens') ?? num('input_tokens');
  const outputTokens = num('outputTokens') ?? num('output_tokens');
  const cacheReadTokens =
    num('cachedReadTokens') ?? num('cacheReadTokens') ?? num('cache_read_input_tokens');
  const cacheWriteTokens =
    num('cachedWriteTokens') ?? num('cacheWriteTokens') ?? num('cache_creation_input_tokens');
  const thoughtTokens = num('thoughtTokens') ?? num('reasoning_tokens');
  const costUsd =
    typeof obj.costUsd === 'number'
      ? obj.costUsd
      : typeof obj.cost_usd === 'number'
        ? obj.cost_usd
        : undefined;

  if (
    used === undefined &&
    size === undefined &&
    inputTokens === undefined &&
    outputTokens === undefined &&
    cacheReadTokens === undefined &&
    cacheWriteTokens === undefined &&
    thoughtTokens === undefined &&
    costUsd === undefined
  ) {
    return undefined;
  }

  return {
    used,
    size,
    inputTokens,
    outputTokens,
    cacheReadTokens,
    cacheWriteTokens,
    thoughtTokens,
    costUsd,
  };
}
