/**
 * Pure protocol layer for the unprivileged Claude Code kernel plugin:
 * - CLI launch specification (arguments, environment, secure `tempFiles`)
 * - `stream-json` user message & cross-kernel handoff formatting
 * - Chunk-safe NDJSON line parser
 * - Stateful `stream-json` -> `KernelEvent` translator
 * - `control_request` (`can_use_tool` / `elicitation`) <-> `AskRequest`/`AskResponse` mappers
 */

import type {
  AskQuestion,
  AskRequest,
  AskResponse,
  HostPlatformInfo,
  KernelEvent,
  KernelTurn,
} from '@baocode/api';
import type { JsonRecord } from './control_channel.ts';

// --- Constants & Environment Variables --------------------------------------

export const CLAUDE_ENV = {
  baseUrl: 'ANTHROPIC_BASE_URL',
  authToken: 'ANTHROPIC_AUTH_TOKEN',
  apiKey: 'ANTHROPIC_API_KEY',
  model: 'ANTHROPIC_MODEL',
  opus: 'ANTHROPIC_DEFAULT_OPUS_MODEL',
  sonnet: 'ANTHROPIC_DEFAULT_SONNET_MODEL',
  haiku: 'ANTHROPIC_DEFAULT_HAIKU_MODEL',
  subagent: 'CLAUDE_CODE_SUBAGENT_MODEL',
  subagentForce: 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE',
  effortLevel: 'CLAUDE_CODE_EFFORT_LEVEL',
  alwaysEnableEffort: 'CLAUDE_CODE_ALWAYS_ENABLE_EFFORT',
  additionalDirsClaudeMd: 'CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD',
  fileCheckpointing: 'CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING',
  sessionStateEvents: 'CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS',
  entrypoint: 'CLAUDE_CODE_ENTRYPOINT',
} as const;

export const CLEARED_MODEL_ENV_VARS = [
  'CLAUDE_CODE_USE_BEDROCK',
  'CLAUDE_CODE_USE_VERTEX',
  'CLAUDE_CODE_USE_FOUNDRY',
  'ANTHROPIC_SMALL_FAST_MODEL',
  'ANTHROPIC_CUSTOM_HEADERS',
] as const;

export const INHERITED_MODEL_ENV_VARS = [
  CLAUDE_ENV.baseUrl,
  CLAUDE_ENV.authToken,
  CLAUDE_ENV.apiKey,
  CLAUDE_ENV.model,
  CLAUDE_ENV.opus,
  CLAUDE_ENV.sonnet,
  CLAUDE_ENV.haiku,
  CLAUDE_ENV.subagent,
  CLAUDE_ENV.subagentForce,
  ...CLEARED_MODEL_ENV_VARS,
] as const;

export const VALID_CLI_EFFORTS = new Set([
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
]);

export const ASK_MODE_NOTE =
  '<system-reminder>The user is in Ask mode: discuss and answer only. ' +
  'Read and search as needed, but do not edit files or run commands ' +
  'that change anything; suggest changes instead.</system-reminder>';

export const ASK_ENDED_NOTE =
  '<system-reminder>The user has left Ask mode: you may now edit files ' +
  'and run commands as the task needs.</system-reminder>';

export const NOT_ASKED_DENY_MESSAGE =
  'The user is not asked in this mode, and this is not pre-approved.';

export const APPENDED_SYSTEM_PROMPT = `<citing_code>
You MUST use the following format when citing code regions or blocks:

\`\`\`12:15:app/components/Todo.tsx
// ... existing code ...
\`\`\`

This is the ONLY acceptable format for code citations. The format is \`\`\`startLine:endLine:filepath where startLine and endLine are line numbers.
</citing_code>

<file_links>
When you mention a specific file or folder in your reply (one you read, changed, created or point the user to), write it as a markdown link so the user can open it with a click:

[display name](/absolute/path/to/file#L42)

- The target is always the file's full absolute path, wherever the file is and whatever folder your shell is in.
- Add a line with #L42, or a range with #L42-L58.
- If the path contains spaces, wrap the target in angle brackets: [notes.md](</Users/me/My Project/docs/notes.md#L3>).
- Link only paths you have seen exist, spelled exactly; do not guess or shorten them.
</file_links>`;

// --- Small Type & String Helpers --------------------------------------------

export function asRecord(value: unknown): JsonRecord {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as JsonRecord;
  }
  return {};
}

export function asString(value: unknown): string | undefined {
  return typeof value === 'string' && value.length > 0 ? value : undefined;
}

export function asNumber(value: unknown): number | undefined {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return undefined;
}

export function asInt(value: unknown): number | undefined {
  const n = asNumber(value);
  return n === undefined ? undefined : Math.trunc(n);
}

export function stripAnsi(text: string | undefined): string | undefined {
  if (!text) return undefined;
  const cleaned = text.replace(/\x1B\[[0-9;]*m/g, '').trim();
  return cleaned.length > 0 ? cleaned : undefined;
}

export function isLoopbackUrl(rawUrl: string): boolean {
  try {
    const parsed = new URL(rawUrl);
    return (
      parsed.hostname === '127.0.0.1' ||
      parsed.hostname === 'localhost' ||
      parsed.hostname === '::1' ||
      parsed.hostname === '[::1]'
    );
  } catch {
    return false;
  }
}

export function isExplicitPath(executable: string): boolean {
  return executable.includes('/') || executable.includes('\\');
}

export function isPlanPath(filePath: string): boolean {
  if (!filePath) return false;
  const segments = filePath.split(/[/\\]/);
  if (segments.includes('plans')) return true;
  const len = segments.length;
  if (
    len >= 4 &&
    segments[len - 4] === 'antigravity-cli' &&
    segments[len - 3] === 'brain' &&
    segments[len - 2].length > 0
  ) {
    const file = segments[len - 1].toLowerCase();
    return (
      file.endsWith('.md') &&
      file.length > 3 &&
      file !== 'walkthrough.md' &&
      file !== 'task.md'
    );
  }
  return false;
}

// --- Permission / Mode Mapping ----------------------------------------------

export type WorkMode = 'agent' | 'ask' | 'plan';
export type ApprovalMode =
  | 'default'
  | 'acceptEdits'
  | 'auto'
  | 'dontAsk'
  | 'bypassPermissions';

export function normalizeWorkMode(raw: unknown): WorkMode {
  if (raw === 'ask' || raw === 'plan') return raw;
  return 'agent';
}

export function normalizeApprovalMode(raw: unknown): ApprovalMode {
  if (
    raw === 'default' ||
    raw === 'acceptEdits' ||
    raw === 'auto' ||
    raw === 'dontAsk' ||
    raw === 'bypassPermissions'
  ) {
    return raw;
  }
  return 'default';
}

/**
 * Maps BaoCode's approval pick to the `--permission-mode` passed to Claude CLI.
 * `bypassPermissions` is mapped to `acceptEdits` because Claude Code refuses
 * `--permission-mode bypassPermissions` when running as root; actual full-access
 * approvals are granted in our `can_use_tool` handler.
 */
export function cliApprovalMode(permission: ApprovalMode): string {
  return permission === 'bypassPermissions' ? 'acceptEdits' : permission;
}

export function cliPermissionMode(
  mode: WorkMode,
  permission: ApprovalMode,
): string {
  return mode === 'plan' ? 'plan' : cliApprovalMode(permission);
}

// --- Launch Spec Builder ----------------------------------------------------

export interface ClaudeLaunchOptions {
  cwd?: string;
  model?: string;
  mode: WorkMode;
  permission: ApprovalMode;
  effort?: string;
  resumeSessionId?: string;
  workspaceFolders: string[];
  proxyUrl?: string;
  proxyToken?: string;
  persist?: boolean;
  appendSystemPrompt?: boolean;
  customInstructions?: string;
}

export interface ClaudeLaunchSpec {
  args: string[];
  env: Record<string, string>;
  tempFiles: Record<string, string>;
  initialCliPermissionMode: string;
}

/**
 * Builds the location-transparent CLI launch specification for `host.spawn`.
 * Sensitive tokens (`ANTHROPIC_AUTH_TOKEN`) and large system prompts are NEVER
 * placed in `args`; they are placed in `tempFiles` (`0600` on target machine,
 * auto-cleaned on exit) and referenced via `${tempFile:<name>}`.
 */
export function buildClaudeLaunchSpec(
  options: ClaudeLaunchOptions,
): ClaudeLaunchSpec {
  const tempFiles: Record<string, string> = {};
  const extraDirs = options.workspaceFolders.filter(
    (dir) => dir.length > 0 && dir !== options.cwd,
  );
  const initialCliPermissionMode = cliApprovalMode(options.permission);

  // Flag settings written to an owner-only (0600) temp file on the target host
  // so `--settings` overrides user `~/.claude/settings.json` without exposing
  // any proxy tokens on the command line.
  const settingsEnv: Record<string, string> = {
    [CLAUDE_ENV.effortLevel]: '',
  };
  if (extraDirs.length > 0) {
    settingsEnv[CLAUDE_ENV.additionalDirsClaudeMd] = '1';
  }
  if (options.proxyUrl) {
    for (const name of CLEARED_MODEL_ENV_VARS) {
      settingsEnv[name] = '';
    }
    settingsEnv[CLAUDE_ENV.baseUrl] = options.proxyUrl;
    settingsEnv[CLAUDE_ENV.authToken] = options.proxyToken ?? '';
    settingsEnv[CLAUDE_ENV.apiKey] = '';
    settingsEnv[CLAUDE_ENV.alwaysEnableEffort] = '1';
    if (isLoopbackUrl(options.proxyUrl)) {
      settingsEnv.NO_PROXY = '127.0.0.1,localhost';
      settingsEnv.no_proxy = '127.0.0.1,localhost';
    }
  }

  const settingsPayload: JsonRecord = {
    env: settingsEnv,
  };
  if (options.effort === 'none') {
    settingsPayload.alwaysThinkingEnabled = false;
  }
  tempFiles['settings.json'] = JSON.stringify(settingsPayload);

  // Process environment passed to `host.spawn`.
  const env: Record<string, string> = {
    [CLAUDE_ENV.fileCheckpointing]: '1',
    [CLAUDE_ENV.sessionStateEvents]: '1',
  };
  if (options.proxyUrl) {
    for (const name of INHERITED_MODEL_ENV_VARS) {
      env[name] = '';
    }
    env[CLAUDE_ENV.baseUrl] = options.proxyUrl;
    env[CLAUDE_ENV.authToken] = options.proxyToken ?? '';
    env[CLAUDE_ENV.apiKey] = '';
    if (isLoopbackUrl(options.proxyUrl)) {
      env.NO_PROXY = '127.0.0.1,localhost';
      env.no_proxy = '127.0.0.1,localhost';
    }
  } else {
    env[CLAUDE_ENV.entrypoint] = 'baocode';
  }

  // CLI arguments (strictly secret-free).
  const args: string[] = [
    '-p',
    '--input-format',
    'stream-json',
    '--output-format',
    'stream-json',
    '--verbose',
    '--include-partial-messages',
    '--replay-user-messages',
    '--permission-prompt-tool',
    'stdio',
    '--thinking-display',
    'summarized',
    '--permission-mode',
    initialCliPermissionMode,
  ];

  if (options.model && options.model !== 'default') {
    args.push('--model', options.model);
  }
  if (options.effort && VALID_CLI_EFFORTS.has(options.effort)) {
    args.push('--effort', options.effort);
  }
  if (options.resumeSessionId) {
    args.push('--resume', options.resumeSessionId);
  }
  for (const dir of extraDirs) {
    args.push('--add-dir', dir);
  }

  args.push('--settings', '${tempFile:settings.json}');

  if (options.persist === false) {
    args.push('--no-session-persistence');
  }

  if (options.appendSystemPrompt !== false) {
    const promptParts = [APPENDED_SYSTEM_PROMPT];
    if (options.customInstructions?.trim()) {
      promptParts.push(options.customInstructions.trim());
    }
    tempFiles['system-prompt.txt'] = promptParts.join('\n\n');
    args.push('--append-system-prompt-file', '${tempFile:system-prompt.txt}');
  }

  return {
    args,
    env,
    tempFiles,
    initialCliPermissionMode,
  };
}

// --- User Message & Handoff Formatting --------------------------------------

export function wrapHandoffReminder(markdown: string): string {
  const trimmed = markdown.trim();
  if (trimmed.startsWith('<system-reminder>')) {
    return trimmed;
  }
  return [
    '<system-reminder>',
    'This conversation began with another agent kernel before being handed off to you. ' +
      'Below is the prior conversation transcript in Markdown so you can continue seamlessly. ' +
      'Do not mention this system note to the user.',
    '',
    trimmed,
    '</system-reminder>',
  ].join('\n');
}

export function buildUserMessage(params: {
  turn: KernelTurn;
  sessionId?: string;
  handoff?: string | null;
  mode: WorkMode;
  wasInAsk: boolean;
}): JsonRecord {
  const { turn, sessionId, handoff, mode, wasInAsk } = params;
  const content: JsonRecord[] = [];

  // 1. Image attachments
  if (turn.images && turn.images.length > 0) {
    turn.images.forEach((img, idx) => {
      if (img.name) {
        content.push({
          type: 'text',
          text: `[Image #${idx + 1}: ${img.name}]`,
        });
      }
      content.push({
        type: 'image',
        source: {
          type: 'base64',
          media_type: img.mediaType,
          data: img.base64Data,
        },
      });
    });
  }

  // 2. One-shot cross-kernel handoff context
  if (handoff && handoff.trim().length > 0) {
    content.push({
      type: 'text',
      text: wrapHandoffReminder(handoff),
    });
  }

  // 3. Turn notes (e.g. system reminders from host)
  if (turn.notes) {
    for (const note of turn.notes) {
      if (note.length > 0) {
        content.push({ type: 'text', text: note });
      }
    }
  }

  // 4. Ask mode transitions
  const inAsk = mode === 'ask';
  if (inAsk) {
    content.push({ type: 'text', text: ASK_MODE_NOTE });
  } else if (wasInAsk) {
    content.push({ type: 'text', text: ASK_ENDED_NOTE });
  }

  // 5. User prompt text LAST (Claude Code detects slash commands on the final block)
  if (turn.text.length > 0 || content.length === 0) {
    content.push({ type: 'text', text: turn.text });
  }

  return {
    type: 'user',
    uuid: turn.id,
    session_id: sessionId ?? '',
    parent_tool_use_id: null,
    message: {
      role: 'user',
      content,
    },
  };
}

// --- Chunk-safe NDJSON Parser -----------------------------------------------

export interface ParsedNdjsonChunk {
  messages: JsonRecord[];
  nonJsonLines: string[];
}

export class NdjsonLineParser {
  private buffer = '';

  push(chunk: string): ParsedNdjsonChunk {
    this.buffer += chunk;
    const messages: JsonRecord[] = [];
    const nonJsonLines: string[] = [];

    let newlineIndex = this.buffer.indexOf('\n');
    while (newlineIndex !== -1) {
      const rawLine = this.buffer.slice(0, newlineIndex).replace(/\r$/, '');
      this.buffer = this.buffer.slice(newlineIndex + 1);
      this.parseLine(rawLine, messages, nonJsonLines);
      newlineIndex = this.buffer.indexOf('\n');
    }

    return { messages, nonJsonLines };
  }

  flush(): ParsedNdjsonChunk {
    const messages: JsonRecord[] = [];
    const nonJsonLines: string[] = [];
    if (this.buffer.length > 0) {
      const rawLine = this.buffer.replace(/\r$/, '');
      this.buffer = '';
      this.parseLine(rawLine, messages, nonJsonLines);
    }
    return { messages, nonJsonLines };
  }

  private parseLine(
    rawLine: string,
    messages: JsonRecord[],
    nonJsonLines: string[],
  ): void {
    const trimmed = rawLine.trim();
    if (trimmed.length === 0) return;
    try {
      const parsed: unknown = JSON.parse(trimmed);
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        messages.push(parsed as JsonRecord);
      } else {
        nonJsonLines.push(rawLine);
      }
    } catch {
      nonJsonLines.push(rawLine);
    }
  }
}

// --- Unified Diff Formatting Helpers ----------------------------------------

export function formatStructuredPatchDiff(hunks: unknown[]): string {
  const out: string[] = [];
  for (const raw of hunks) {
    const hunk = asRecord(raw);
    const oldStart = asInt(hunk.oldStart) ?? 1;
    const oldLines = asInt(hunk.oldLines);
    const newStart = asInt(hunk.newStart) ?? 1;
    const newLines = asInt(hunk.newLines);
    const header =
      oldLines !== undefined && newLines !== undefined
        ? `@@ -${oldStart},${oldLines} +${newStart},${newLines} @@`
        : `@@ -${oldStart} +${newStart} @@`;
    out.push(header);
    const lines = Array.isArray(hunk.lines) ? hunk.lines : [];
    for (const line of lines) {
      if (typeof line === 'string' && !line.startsWith('\\')) {
        out.push(line);
      }
    }
  }
  return out.join('\n');
}

export function formatSimpleUnifiedDiff(
  before: string,
  after: string,
): string {
  const oldLines = before.length === 0 ? [] : before.split('\n');
  const newLines = after.length === 0 ? [] : after.split('\n');
  if (oldLines.length === 0 && newLines.length === 0) return '';
  const out = [
    `@@ -${oldLines.length > 0 ? 1 : 0},${oldLines.length} +${newLines.length > 0 ? 1 : 0},${newLines.length} @@`,
  ];
  for (const line of oldLines) out.push(`-${line}`);
  for (const line of newLines) out.push(`+${line}`);
  return out.join('\n');
}

export function formatCreatedFileDiff(content: string, maxLines = 400): string {
  if (content.length === 0) return '';
  const lines = content.split('\n').slice(0, maxLines);
  const out = [`@@ -0,0 +1,${lines.length} @@`];
  for (const line of lines) out.push(`+${line}`);
  return out.join('\n');
}

function toolTitleFor(name: string, input: JsonRecord): string | undefined {
  switch (name) {
    case 'Bash':
      return asString(input.description) ?? asString(input.command);
    case 'Read':
    case 'Edit':
    case 'MultiEdit':
    case 'Write':
      return asString(input.file_path);
    case 'NotebookEdit':
      return asString(input.notebook_path) ?? asString(input.file_path);
    case 'Grep':
    case 'Glob':
      return asString(input.pattern);
    case 'WebFetch':
      return asString(input.url);
    case 'WebSearch':
      return asString(input.query);
    case 'Agent':
    case 'Task':
      return asString(input.description);
    default:
      return asString(input.description) ?? asString(input.title);
  }
}

function extractToolResultText(content: unknown): string {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) {
    const parts: string[] = [];
    for (const block of content) {
      const rec = asRecord(block);
      if (rec.type === 'text' && typeof rec.text === 'string') {
        parts.push(rec.text);
      }
    }
    return parts.join('\n');
  }
  return '';
}

function extractContextWindow(modelUsage: unknown): number | undefined {
  if (!modelUsage || typeof modelUsage !== 'object' || Array.isArray(modelUsage)) {
    return undefined;
  }
  for (const entry of Object.values(modelUsage as JsonRecord)) {
    const rec = asRecord(entry);
    const window = asInt(rec.contextWindow);
    if (window && window > 0) return window;
  }
  return undefined;
}

// --- Stateful Stream-JSON -> KernelEvent Translator -------------------------

interface TrackedTool {
  id: string;
  name: string;
  input: JsonRecord;
  startedViaStream: boolean;
  partialJson: string;
  emittedFinalInput: boolean;
}

interface StreamedBlockState {
  kind: 'text' | 'thinking' | 'tool_use';
  itemId: string;
  toolCallId?: string;
  thinkingLength: number;
  thinkingTokens: number;
  blankPrefix: string | null; // non-null while only whitespace has been seen
}

export interface TranslatedResultMeta {
  isResult: boolean;
  interrupted: boolean;
}

export class ClaudeStreamTranslator {
  observedSessionId?: string;
  reportedModel?: string;
  reportedPermissionMode?: string;

  private messageSeq = 0;
  private emittedSessionId: string | undefined;
  private currentMessageId: string | undefined;
  private currentBlocks = new Map<number, StreamedBlockState>();
  private unclaimedStreamed = new Map<string, string[]>();
  private tools = new Map<string, TrackedTool>();
  private deniedTools = new Set<string>();
  private streamedUsageByMessage = new Set<string>();
  private currentMessageUsage: JsonRecord = {};
  private lastActivity: 'waiting' | 'compacting' | null = null;
  private lastTotalCostUsd = 0;
  private turnStartedAt = Date.now();
  private lastContextWindow: number | undefined;

  beginTurn(): KernelEvent[] {
    this.turnStartedAt = Date.now();
    this.currentBlocks.clear();
    this.unclaimedStreamed.clear();
    this.currentMessageId = undefined;
    this.currentMessageUsage = {};
    this.lastActivity = 'waiting';
    return [{ type: 'activity', activity: 'waiting' }];
  }

  /**
   * Resets per-process tracking state when a new CLI process is spawned
   * (e.g. after a crash or interrupt-timeout kill) while preserving
   * `observedSessionId` / `emittedSessionId` across `--resume` restarts.
   */
  resetProcessState(): void {
    this.currentBlocks.clear();
    this.unclaimedStreamed.clear();
    this.tools.clear();
    this.deniedTools.clear();
    this.streamedUsageByMessage.clear();
    this.currentMessageId = undefined;
    this.currentMessageUsage = {};
    this.lastActivity = null;
    this.lastTotalCostUsd = 0;
  }

  markToolDenied(toolUseId: string): void {
    this.deniedTools.add(toolUseId);
  }

  /**
   * Translates a single parsed Claude Code `stream-json` message into zero or
   * more standard `KernelEvent`s.
   */
  translate(message: JsonRecord): {
    events: KernelEvent[];
    result: TranslatedResultMeta;
  } {
    const events: KernelEvent[] = [];
    const result: TranslatedResultMeta = { isResult: false, interrupted: false };

    const sessionId = asString(message.session_id);
    if (sessionId) {
      this.observedSessionId = sessionId;
      if (this.emittedSessionId !== sessionId) {
        this.emittedSessionId = sessionId;
        events.push({ type: 'session_id', sessionId });
      }
    }

    const parentToolUseId = asString(message.parent_tool_use_id);
    const type = message.type;

    switch (type) {
      case 'stream_event':
        if (!parentToolUseId) {
          this.handleStreamEvent(asRecord(message.event), events);
        }
        break;

      case 'assistant':
        if (!parentToolUseId) {
          this.handleAssistant(message, events);
        }
        break;

      case 'user':
        this.handleUser(message, events);
        break;

      case 'system':
        this.handleSystem(message, events);
        break;

      case 'result':
        this.handleResult(message, events, result);
        break;

      default:
        break;
    }

    return { events, result };
  }

  private emitActivity(
    activity: 'waiting' | 'compacting' | null,
    events: KernelEvent[],
  ): void {
    if (this.lastActivity === activity) return;
    this.lastActivity = activity;
    events.push({ type: 'activity', activity });
  }

  private handleStreamEvent(event: JsonRecord, events: KernelEvent[]): void {
    const eventType = event.type;
    switch (eventType) {
      case 'message_start': {
        const msg = asRecord(event.message);
        this.currentMessageId = asString(msg.id);
        this.messageSeq += 1;
        this.currentBlocks.clear();
        if (this.currentMessageId) {
          this.unclaimedStreamed.delete(`${this.currentMessageId}:text`);
          this.unclaimedStreamed.delete(`${this.currentMessageId}:thinking`);
        }
        this.currentMessageUsage = { ...asRecord(msg.usage) };
        break;
      }

      case 'content_block_start': {
        const index = asInt(event.index) ?? 0;
        const block = asRecord(event.content_block);
        const blockType = block.type;
        const msgKey = this.currentMessageId ?? 'msg';
        const itemId = `${this.messageSeq}:${msgKey}:${index}`;

        if (blockType === 'thinking' || blockType === 'redacted_thinking') {
          this.emitActivity(null, events);
          const state: StreamedBlockState = {
            kind: 'thinking',
            itemId,
            thinkingLength: 0,
            thinkingTokens: 0,
            blankPrefix: null,
          };
          this.currentBlocks.set(index, state);
          if (this.currentMessageId) {
            const key = `${this.currentMessageId}:thinking`;
            const list = this.unclaimedStreamed.get(key) ?? [];
            list.push(itemId);
            this.unclaimedStreamed.set(key, list);
          }
          const initialThinking = asString(block.thinking);
          if (initialThinking) {
            state.thinkingLength = initialThinking.length;
            state.thinkingTokens = Math.floor(initialThinking.length / 4);
            events.push({
              type: 'thinking',
              itemId,
              text: initialThinking,
              ...(state.thinkingTokens > 0
                ? { tokens: state.thinkingTokens }
                : {}),
            });
          }
        } else if (blockType === 'text') {
          this.emitActivity(null, events);
          const initialText = typeof block.text === 'string' ? block.text : '';
          const state: StreamedBlockState = {
            kind: 'text',
            itemId,
            thinkingLength: 0,
            thinkingTokens: 0,
            blankPrefix: initialText.trim().length === 0 ? initialText : null,
          };
          this.currentBlocks.set(index, state);
          if (this.currentMessageId) {
            const key = `${this.currentMessageId}:text`;
            const list = this.unclaimedStreamed.get(key) ?? [];
            list.push(itemId);
            this.unclaimedStreamed.set(key, list);
          }
          if (initialText.trim().length > 0) {
            events.push({ type: 'text', itemId, text: initialText });
          }
        } else if (blockType === 'tool_use') {
          this.emitActivity(null, events);
          const toolCallId = asString(block.id) ?? itemId;
          const name = asString(block.name) ?? 'tool';
          const input = asRecord(block.input);
          const state: StreamedBlockState = {
            kind: 'tool_use',
            itemId: toolCallId,
            toolCallId,
            thinkingLength: 0,
            thinkingTokens: 0,
            blankPrefix: null,
          };
          this.currentBlocks.set(index, state);
          if (!this.tools.has(toolCallId)) {
            this.tools.set(toolCallId, {
              id: toolCallId,
              name,
              input,
              startedViaStream: true,
              partialJson: '',
              emittedFinalInput: false,
            });
            events.push({
              type: 'tool_start',
              toolCallId,
              name,
              input,
              title: toolTitleFor(name, input),
            });
          }
        }
        break;
      }

      case 'content_block_delta': {
        const index = asInt(event.index) ?? 0;
        const delta = asRecord(event.delta);
        const state = this.currentBlocks.get(index);
        if (!state) break;

        if (delta.type === 'thinking_delta') {
          const chunk = typeof delta.thinking === 'string' ? delta.thinking : '';
          if (chunk.length === 0) break;
          state.thinkingLength += chunk.length;
          state.thinkingTokens = Math.max(
            state.thinkingTokens,
            Math.floor(state.thinkingLength / 4),
          );
          events.push({
            type: 'thinking',
            itemId: state.itemId,
            text: chunk,
            ...(state.thinkingTokens > 0
              ? { tokens: state.thinkingTokens }
              : {}),
          });
        } else if (delta.type === 'text_delta') {
          const chunk = typeof delta.text === 'string' ? delta.text : '';
          if (chunk.length === 0) break;
          if (state.blankPrefix !== null) {
            const combined = state.blankPrefix + chunk;
            if (combined.trim().length === 0) {
              state.blankPrefix = combined;
            } else {
              state.blankPrefix = null;
              events.push({
                type: 'text',
                itemId: state.itemId,
                text: combined,
              });
            }
          } else {
            events.push({
              type: 'text',
              itemId: state.itemId,
              text: chunk,
            });
          }
        } else if (
          delta.type === 'input_json_delta' &&
          state.toolCallId
        ) {
          const partialJson =
            typeof delta.partial_json === 'string' ? delta.partial_json : '';
          if (partialJson.length === 0) break;
          const tool = this.tools.get(state.toolCallId);
          let parsedInput: JsonRecord | undefined;
          let title: string | undefined;
          if (tool) {
            tool.partialJson += partialJson;
            try {
              const candidate: unknown = JSON.parse(tool.partialJson);
              if (
                candidate &&
                typeof candidate === 'object' &&
                !Array.isArray(candidate)
              ) {
                parsedInput = candidate as JsonRecord;
                tool.input = parsedInput;
                title = toolTitleFor(tool.name, parsedInput);
              }
            } catch {
              // Incomplete JSON fragment; expected while streaming.
            }
          }
          events.push({
            type: 'tool_input_delta',
            toolCallId: state.toolCallId,
            partialJson,
            ...(parsedInput ? { input: parsedInput } : {}),
            ...(title ? { title } : {}),
          });
        }
        break;
      }

      case 'content_block_stop': {
        const index = asInt(event.index) ?? 0;
        this.currentBlocks.delete(index);
        break;
      }

      case 'message_delta': {
        const usage = asRecord(event.usage);
        for (const [k, v] of Object.entries(usage)) {
          if (asNumber(v) !== undefined) {
            this.currentMessageUsage[k] = v;
          }
        }
        break;
      }

      case 'message_stop': {
        const usageEvent = this.buildUsageEvent(this.currentMessageUsage);
        if (usageEvent) {
          if (this.currentMessageId) {
            this.streamedUsageByMessage.add(this.currentMessageId);
          }
          events.push(usageEvent);
        }
        this.currentMessageUsage = {};
        this.currentBlocks.clear();
        break;
      }

      default:
        break;
    }
  }

  private handleAssistant(message: JsonRecord, events: KernelEvent[]): void {
    const body = asRecord(message.message);
    const messageId = asString(body.id) ?? asString(message.uuid) ?? '';
    const eventId = asString(message.uuid) ?? messageId;
    const isSynthetic = body.model === '<synthetic>';
    const content = Array.isArray(body.content) ? body.content : [];

    for (let index = 0; index < content.length; index++) {
      const block = asRecord(content[index]);
      const blockType = block.type;

      if (blockType === 'text') {
        const text = typeof block.text === 'string' ? block.text : '';
        const claimed = this.claimStreamedBlock(messageId, 'text');
        if (claimed) {
          // Already streamed via `content_block_delta`.
          continue;
        }
        if (isSynthetic) {
          if (text.trim().length > 0 && message.error) {
            events.push({
              type: 'error',
              message: text.trim(),
              code: asString(message.error),
              recoverable: true,
            });
          } else if (text.trim().length > 0) {
            events.push({
              type: 'text',
              itemId: `${eventId}:${index}`,
              text,
            });
          }
          continue;
        }
        if (text.trim().length > 0) {
          this.emitActivity(null, events);
          events.push({
            type: 'text',
            itemId: `${eventId}:${index}`,
            text,
          });
        }
      } else if (
        blockType === 'thinking' ||
        blockType === 'redacted_thinking'
      ) {
        const text = typeof block.thinking === 'string' ? block.thinking : '';
        const claimed = this.claimStreamedBlock(messageId, 'thinking');
        if (claimed) {
          continue;
        }
        if (text.trim().length > 0) {
          this.emitActivity(null, events);
          events.push({
            type: 'thinking',
            itemId: `${eventId}:${index}`,
            text,
            tokens: Math.floor(text.length / 4),
          });
        }
      } else if (blockType === 'tool_use') {
        this.emitActivity(null, events);
        const toolCallId =
          asString(block.id) ?? `${eventId}:tool:${index}`;
        const name = asString(block.name) ?? 'tool';
        const input = asRecord(block.input);
        const title = toolTitleFor(name, input);
        const existing = this.tools.get(toolCallId);

        if (!existing) {
          this.tools.set(toolCallId, {
            id: toolCallId,
            name,
            input,
            startedViaStream: false,
            partialJson: '',
            emittedFinalInput: true,
          });
          events.push({
            type: 'tool_start',
            toolCallId,
            name,
            input,
            title,
          });
        } else {
          existing.input = input;
          if (!existing.emittedFinalInput && Object.keys(input).length > 0) {
            existing.emittedFinalInput = true;
            events.push({
              type: 'tool_input_delta',
              toolCallId,
              input,
              title,
            });
          }
        }
      }
    }

    // Emit usage from whole assistant message if not already emitted via stream_event.
    if (messageId && !this.streamedUsageByMessage.has(messageId)) {
      const usageEvent = this.buildUsageEvent(asRecord(body.usage));
      if (usageEvent) {
        this.streamedUsageByMessage.add(messageId);
        events.push(usageEvent);
      }
    }

    // Surface explicit assistant-level API error when no text was carried.
    const assistantError = asString(message.error);
    if (assistantError && content.length === 0) {
      events.push({
        type: 'error',
        message: `Claude Code error: ${assistantError}`,
        code: assistantError,
        recoverable: true,
      });
    }
  }

  private handleUser(message: JsonRecord, events: KernelEvent[]): void {
    const body = asRecord(message.message);
    const content = body.content;
    if (!Array.isArray(content)) return;

    const rawResult = message.tool_use_result ?? message.toolUseResult;
    const structured =
      rawResult && typeof rawResult === 'object' && !Array.isArray(rawResult)
        ? (rawResult as JsonRecord)
        : undefined;

    for (const rawBlock of content) {
      const block = asRecord(rawBlock);
      if (block.type !== 'tool_result') continue;
      this.handleToolResult(block, structured, events);
    }
  }

  private handleToolResult(
    block: JsonRecord,
    structured: JsonRecord | undefined,
    events: KernelEvent[],
  ): void {
    const toolCallId = asString(block.tool_use_id);
    if (!toolCallId) return;

    const tool = this.tools.get(toolCallId);
    const denied = this.deniedTools.has(toolCallId);
    const interrupted = structured?.interrupted === true;
    const isError = block.is_error === true || denied || interrupted;
    const text = extractToolResultText(block.content);

    // Prepare structured output for Bash so PluginAgentKernel renders stdout/stderr cleanly.
    let output: unknown = text;
    if (tool?.name === 'Bash' && structured) {
      const stdout = typeof structured.stdout === 'string' ? structured.stdout : '';
      const stderr = typeof structured.stderr === 'string' ? structured.stderr : '';
      if (stdout.length > 0 || stderr.length > 0) {
        output = {
          stdout,
          stderr,
          ...(interrupted ? { interrupted: true } : {}),
        };
      }
    }

    const metadata: JsonRecord = {};
    if (denied) metadata.denied = true;
    if (tool?.name) metadata.toolName = tool.name;
    if (asString(structured?.backgroundTaskId)) {
      metadata.backgroundTaskId = structured!.backgroundTaskId;
    }

    events.push({
      type: 'tool_end',
      toolCallId,
      output,
      isError,
      ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
    });

    // Emit `plan_written` or `file_edit` for successful file-mutating tools.
    if (!isError && tool) {
      const isEditTool =
        tool.name === 'Edit' ||
        tool.name === 'MultiEdit' ||
        tool.name === 'Write' ||
        tool.name === 'NotebookEdit';

      if (isEditTool) {
        const filePath =
          asString(structured?.filePath) ??
          asString(tool.input.file_path) ??
          asString(tool.input.notebook_path);

        if (filePath) {
          if (isPlanPath(filePath)) {
            events.push({
              type: 'plan_written',
              path: filePath,
            });
          } else {
            const fileEditEvent = this.buildFileEditEvent(
              tool,
              filePath,
              structured,
            );
            events.push(fileEditEvent);
          }
        }
      }
    }
  }

  private buildFileEditEvent(
    tool: TrackedTool,
    filePath: string,
    structured: JsonRecord | undefined,
  ): Extract<KernelEvent, { type: 'file_edit' }> {
    const isCreate =
      structured?.type === 'create' ||
      (structured &&
        'originalFile' in structured &&
        structured.oldString === '') ||
      (tool.name === 'Write' &&
        structured?.originalFile === undefined &&
        structured?.type !== 'update');

    const kind: 'created' | 'modified' = isCreate ? 'created' : 'modified';

    let diff: string | undefined;
    const hunks = Array.isArray(structured?.structuredPatch)
      ? (structured!.structuredPatch as unknown[])
      : [];

    if (hunks.length > 0) {
      diff = formatStructuredPatchDiff(hunks);
    } else if (tool.name === 'NotebookEdit' && structured) {
      diff = formatSimpleUnifiedDiff(
        typeof structured.old_source === 'string' ? structured.old_source : '',
        typeof structured.new_source === 'string' ? structured.new_source : '',
      );
    } else if (isCreate) {
      const createdContent =
        typeof structured?.content === 'string'
          ? structured.content
          : typeof tool.input.content === 'string'
            ? tool.input.content
            : '';
      diff = formatCreatedFileDiff(createdContent);
    } else if (tool.name === 'Edit') {
      const oldStr =
        typeof tool.input.old_string === 'string' ? tool.input.old_string : '';
      const newStr =
        typeof tool.input.new_string === 'string' ? tool.input.new_string : '';
      diff = formatSimpleUnifiedDiff(oldStr, newStr);
    } else if (tool.name === 'MultiEdit' && Array.isArray(tool.input.edits)) {
      const parts: string[] = [];
      for (const rawEdit of tool.input.edits) {
        const edit = asRecord(rawEdit);
        const chunk = formatSimpleUnifiedDiff(
          typeof edit.old_string === 'string' ? edit.old_string : '',
          typeof edit.new_string === 'string' ? edit.new_string : '',
        );
        if (chunk) parts.push(chunk);
      }
      diff = parts.join('\n');
    }

    const originalContent =
      typeof structured?.originalFile === 'string'
        ? structured.originalFile
        : undefined;

    return {
      type: 'file_edit',
      path: filePath,
      kind,
      ...(diff && diff.length > 0 ? { diff } : {}),
      ...(originalContent !== undefined ? { originalContent } : {}),
    };
  }

  private handleSystem(message: JsonRecord, events: KernelEvent[]): void {
    const subtype = message.subtype;
    switch (subtype) {
      case 'init': {
        const model = asString(message.model);
        if (model) this.reportedModel = model;
        const permMode = asString(message.permissionMode);
        if (permMode) this.reportedPermissionMode = permMode;
        break;
      }

      case 'status': {
        const permMode = asString(message.permissionMode);
        if (permMode) this.reportedPermissionMode = permMode;
        if (message.status === 'requesting') {
          this.emitActivity('waiting', events);
        } else if (message.status === 'compacting') {
          this.emitActivity('compacting', events);
        } else if (message.status === null || message.status === undefined) {
          if (this.lastActivity === 'compacting') {
            this.emitActivity(null, events);
          }
        }
        break;
      }

      case 'compact_boundary': {
        if (this.lastActivity === 'compacting') {
          this.emitActivity(null, events);
        }
        break;
      }

      case 'session_title_changed': {
        const title = asString(message.title)?.trim();
        if (title) {
          events.push({
            type: 'session_renamed',
            title,
            automatic: message.automatic === true,
          });
        }
        break;
      }

      case 'permission_denied': {
        const toolUseId = asString(message.tool_use_id);
        if (toolUseId) {
          this.deniedTools.add(toolUseId);
        }
        break;
      }

      case 'thinking_tokens': {
        const estimate = asInt(message.estimated_tokens);
        if (estimate !== undefined) {
          for (const state of this.currentBlocks.values()) {
            if (state.kind === 'thinking') {
              state.thinkingTokens = Math.max(state.thinkingTokens, estimate);
            }
          }
        }
        break;
      }

      default:
        break;
    }
  }

  private handleResult(
    message: JsonRecord,
    events: KernelEvent[],
    result: TranslatedResultMeta,
  ): void {
    result.isResult = true;
    const interrupted = message.subtype !== 'success';
    result.interrupted = interrupted;

    // Compute per-turn cost delta from cumulative `total_cost_usd`.
    let turnCostUsd: number | undefined;
    const totalCost = asNumber(message.total_cost_usd);
    if (totalCost !== undefined) {
      turnCostUsd =
        totalCost >= this.lastTotalCostUsd
          ? totalCost - this.lastTotalCostUsd
          : totalCost;
      this.lastTotalCostUsd = totalCost;
    }

    const contextWindow =
      extractContextWindow(message.modelUsage) ?? this.lastContextWindow;
    if (contextWindow !== undefined) {
      this.lastContextWindow = contextWindow;
    }

    if (message.is_error === true) {
      const errorText =
        asString(message.result) ??
        (Array.isArray(message.errors)
          ? message.errors.map((e) => String(e)).join('\n')
          : undefined);
      if (errorText) {
        events.push({
          type: 'error',
          message: errorText,
          code: asString(message.subtype),
          recoverable: true,
        });
      }
    }

    const rawUsage = asRecord(message.usage);
    const usage = this.buildUsageFields(rawUsage, turnCostUsd, contextWindow);
    if (usage) {
      events.push({ type: 'usage', ...usage });
    }

    this.emitActivity(null, events);

    const durationMs =
      asNumber(message.duration_ms) !== undefined
        ? Math.round(asNumber(message.duration_ms)!)
        : Date.now() - this.turnStartedAt;

    events.push({
      type: 'done',
      interrupted,
      durationMs,
      ...(usage ? { usage } : {}),
    });
  }

  private claimStreamedBlock(
    messageId: string,
    kind: 'text' | 'thinking',
  ): string | undefined {
    if (!messageId) return undefined;
    const key = `${messageId}:${kind}`;
    const list = this.unclaimedStreamed.get(key);
    if (!list || list.length === 0) return undefined;
    return list.shift();
  }

  private buildUsageEvent(
    raw: JsonRecord,
  ): Extract<KernelEvent, { type: 'usage' }> | undefined {
    const fields = this.buildUsageFields(raw, undefined, this.lastContextWindow);
    return fields ? { type: 'usage', ...fields } : undefined;
  }

  private buildUsageFields(
    raw: JsonRecord,
    costUsd: number | undefined,
    contextWindow: number | undefined,
  ):
    | {
        inputTokens?: number;
        outputTokens?: number;
        cacheReadTokens?: number;
        cacheWriteTokens?: number;
        costUsd?: number;
        contextWindow?: number;
      }
    | undefined {
    const inputTokens = asInt(raw.input_tokens);
    const outputTokens = asInt(raw.output_tokens);
    const cacheReadTokens = asInt(raw.cache_read_input_tokens);
    const cacheWriteTokens = asInt(raw.cache_creation_input_tokens);

    const hasAny =
      inputTokens !== undefined ||
      outputTokens !== undefined ||
      cacheReadTokens !== undefined ||
      cacheWriteTokens !== undefined ||
      costUsd !== undefined;

    if (!hasAny) return undefined;

    return {
      ...(inputTokens !== undefined ? { inputTokens } : {}),
      ...(outputTokens !== undefined ? { outputTokens } : {}),
      ...(cacheReadTokens !== undefined ? { cacheReadTokens } : {}),
      ...(cacheWriteTokens !== undefined ? { cacheWriteTokens } : {}),
      ...(costUsd !== undefined ? { costUsd } : {}),
      ...(contextWindow !== undefined ? { contextWindow } : {}),
    };
  }
}

// --- Control Request (`can_use_tool` / `elicitation`) Mappers ---------------

/**
 * Matches `ClaudeCodeKernel._askedInFullAccess`: items still prompted even in
 * `bypassPermissions` (user's own ask rules, explicit interactive tools, or
 * host-directed decision reason codes).
 */
export function askedInFullAccess(request: JsonRecord): boolean {
  return (
    request.matched_ask_rule != null ||
    request.requires_user_interaction === true ||
    request.decision_reason_code != null
  );
}

export function shouldAutoAllowInFullAccess(
  permission: ApprovalMode,
  request: JsonRecord,
): boolean {
  const toolName = asString(request.tool_name) ?? 'Tool';
  return (
    permission === 'bypassPermissions' &&
    toolName !== 'AskUserQuestion' &&
    toolName !== 'ExitPlanMode' &&
    request.decision_reason_type !== 'classifier' &&
    !askedInFullAccess(request)
  );
}

export function describePermissionRules(
  suggestions: unknown[],
): string | undefined {
  const parts: string[] = [];
  for (const raw of suggestions) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) continue;
    const item = raw as JsonRecord;
    switch (item.type) {
      case 'setMode': {
        const mode = asString(item.mode);
        if (mode === 'acceptEdits') {
          parts.push('accept edits for this session');
        } else if (mode === 'bypassPermissions') {
          parts.push('skip permissions for this session');
        } else if (mode) {
          parts.push(`switch to ${mode}`);
        }
        break;
      }
      case 'addRules':
      case 'replaceRules': {
        const rules = Array.isArray(item.rules) ? item.rules : [];
        for (const rawRule of rules) {
          const rule = asRecord(rawRule);
          const toolName = asString(rule.toolName);
          if (!toolName) continue;
          const content = asString(rule.ruleContent);
          parts.push(
            content
              ? `always allow ${toolName}(${content})`
              : `always allow ${toolName}`,
          );
        }
        break;
      }
      case 'addDirectories': {
        const dirs = Array.isArray(item.directories)
          ? item.directories.map((d) => String(d))
          : [];
        if (dirs.length > 0) {
          parts.push(`allow ${dirs.join(', ')}`);
        }
        break;
      }
      default:
        break;
    }
  }
  if (parts.length === 0) return undefined;
  const text = parts.join(', ');
  return text.charAt(0).toUpperCase() + text.slice(1);
}

export function buildApprovalTitle(
  toolName: string,
  request: JsonRecord,
): string {
  const displayName = asString(request.display_name) ?? toolName;
  const description = asString(request.description);
  switch (toolName) {
    case 'Bash':
      return 'Run this command?';
    case 'Edit':
    case 'MultiEdit':
      return `Edit ${description ?? 'this file'}?`;
    case 'Write':
      return `Write ${description ?? 'this file'}?`;
    case 'WebFetch':
      return `Fetch ${description ?? 'this page'}?`;
    case 'ExitPlanMode':
      return 'Approve plan and start building?';
    default:
      return description
        ? `Use ${displayName} · ${description}?`
        : `Use ${displayName}?`;
  }
}

export function buildApprovalAskRequest(
  toolName: string,
  request: JsonRecord,
  input: JsonRecord,
  suggestions: unknown[],
  planContentOverride?: string,
): AskRequest {
  const title = buildApprovalTitle(toolName, request);
  const reason =
    stripAnsi(asString(request.decision_reason)) ??
    (toolName === 'Bash' ? asString(input.description) : undefined);
  const alwaysAllowLabel = describePermissionRules(suggestions);

  let command: string | undefined;
  let diffPath: string | undefined;
  let previewText: string | undefined;

  switch (toolName) {
    case 'Bash':
      command = typeof input.command === 'string' ? input.command : '';
      break;

    case 'Edit':
      diffPath = asString(input.file_path);
      previewText = formatSimpleUnifiedDiff(
        typeof input.old_string === 'string' ? input.old_string : '',
        typeof input.new_string === 'string' ? input.new_string : '',
      );
      break;

    case 'MultiEdit': {
      diffPath = asString(input.file_path);
      const edits = Array.isArray(input.edits) ? input.edits : [];
      const chunks: string[] = [];
      for (const rawEdit of edits) {
        const edit = asRecord(rawEdit);
        const chunk = formatSimpleUnifiedDiff(
          typeof edit.old_string === 'string' ? edit.old_string : '',
          typeof edit.new_string === 'string' ? edit.new_string : '',
        );
        if (chunk) chunks.push(chunk);
      }
      previewText = chunks.join('\n');
      break;
    }

    case 'Write':
      diffPath = asString(input.file_path);
      previewText = formatCreatedFileDiff(
        typeof input.content === 'string' ? input.content : '',
        200,
      );
      break;

    case 'ExitPlanMode':
      diffPath = asString(input.planFilePath);
      previewText =
        planContentOverride ??
        (typeof input.plan === 'string' ? input.plan : undefined);
      break;

    default:
      if (Object.keys(input).length > 0) {
        previewText = JSON.stringify(input, null, 2);
      }
      break;
  }

  return {
    kind: 'approval',
    title,
    toolName,
    ...(reason ? { reason } : {}),
    ...(command !== undefined ? { command } : {}),
    ...(diffPath ? { diffPath } : {}),
    ...(previewText ? { previewText } : {}),
    ...(alwaysAllowLabel ? { alwaysAllowLabel } : {}),
    metadata: {
      ...(asString(request.tool_use_id)
        ? { toolUseId: request.tool_use_id }
        : {}),
    },
  };
}

export function buildQuestionAskRequest(input: JsonRecord): {
  askRequest: AskRequest;
  questionPrompts: string[];
} {
  const rawQuestions = Array.isArray(input.questions) ? input.questions : [];
  const questionPrompts: string[] = [];
  const questions: AskQuestion[] = [];

  for (const raw of rawQuestions) {
    const q = asRecord(raw);
    const prompt = typeof q.question === 'string' ? q.question : '';
    questionPrompts.push(prompt);
    const rawOpts = Array.isArray(q.options) ? q.options : [];
    const options = rawOpts
      .filter((o) => o && typeof o === 'object' && !Array.isArray(o))
      .map((o) => {
        const opt = o as JsonRecord;
        return {
          label: String(opt.label ?? ''),
          ...(typeof opt.description === 'string' && opt.description.length > 0
            ? { description: opt.description }
            : {}),
        };
      });
    questions.push({
      prompt,
      header: typeof q.header === 'string' ? q.header : '',
      allowMultiple: q.multiSelect === true,
      allowOther: true,
      options,
    });
  }

  return {
    askRequest: {
      kind: 'question',
      title: 'Claude has a question',
      toolName: 'AskUserQuestion',
      questions,
    },
    questionPrompts,
  };
}

export function buildCanUseToolResponse(params: {
  toolName: string;
  input: JsonRecord;
  suggestions: unknown[];
  answer: AskResponse;
  questionPrompts?: string[];
}): { payload: JsonRecord; denied: boolean } {
  const { toolName, input, suggestions, answer, questionPrompts } = params;

  if (toolName === 'AskUserQuestion' || answer.kind === 'question') {
    if (answer.skipped) {
      return {
        payload: {
          behavior: 'deny',
          message: 'The user dismissed the questions without answering.',
        },
        denied: true,
      };
    }
    const prompts = questionPrompts ?? [];
    const picks = answer.picks ?? [];
    const answersMap: Record<string, string> = {};
    for (let i = 0; i < prompts.length; i++) {
      if (i < picks.length) {
        answersMap[prompts[i]] = picks[i].join(', ');
      }
    }
    return {
      payload: {
        behavior: 'allow',
        updatedInput: {
          ...input,
          answers: answersMap,
        },
      },
      denied: false,
    };
  }

  if (answer.decision === 'allow_always') {
    return {
      payload: {
        behavior: 'allow',
        updatedInput: input,
        ...(suggestions.length > 0 ? { updatedPermissions: suggestions } : {}),
      },
      denied: false,
    };
  }

  if (answer.decision === 'allow_once' || answer.approved === true) {
    return {
      payload: {
        behavior: 'allow',
        updatedInput: input,
      },
      denied: false,
    };
  }

  const denyMessage =
    typeof answer.message === 'string' && answer.message.trim().length > 0
      ? answer.message.trim()
      : 'The user did not allow this.';

  return {
    payload: {
      behavior: 'deny',
      message: denyMessage,
    },
    denied: true,
  };
}

// --- MCP Elicitation Mapping ------------------------------------------------

export interface ElicitationField {
  name: string;
  kind: 'text' | 'number' | 'integer' | 'boolean' | 'choice' | 'choices';
  label: string;
  description?: string;
  required: boolean;
  options: Array<{ value: unknown; label: string }>;
}

export function parseElicitationFields(schema: unknown): ElicitationField[] {
  const rec = asRecord(schema);
  const properties = asRecord(rec.properties);
  const requiredSet = new Set(
    Array.isArray(rec.required) ? rec.required.map((r) => String(r)) : [],
  );

  const fields: ElicitationField[] = [];
  for (const [name, rawProp] of Object.entries(properties)) {
    if (!rawProp || typeof rawProp !== 'object' || Array.isArray(rawProp)) {
      continue;
    }
    const prop = rawProp as JsonRecord;
    const type = prop.type;
    const items = asRecord(prop.items);

    const extractOpts = (
      target: JsonRecord,
    ): Array<{ value: unknown; label: string }> => {
      if (Array.isArray(target.enum)) {
        const names = Array.isArray(target.enumNames) ? target.enumNames : [];
        return target.enum
          .filter((v) => v !== null && v !== undefined)
          .map((v, idx) => ({
            value: v,
            label: idx < names.length ? String(names[idx]) : String(v),
          }));
      }
      const variants = target.oneOf ?? target.anyOf;
      if (Array.isArray(variants)) {
        const out: Array<{ value: unknown; label: string }> = [];
        for (const variant of variants) {
          const v = asRecord(variant);
          if (v.const !== undefined && v.const !== null) {
            out.push({
              value: v.const,
              label: asString(v.title) ?? String(v.const),
            });
          }
        }
        return out;
      }
      return [];
    };

    const rawOptions =
      type === 'array' ? extractOpts(items) : extractOpts(prop);
    let kind: ElicitationField['kind'];
    if (type === 'array') {
      kind = 'choices';
    } else if (rawOptions.length > 0) {
      kind = 'choice';
    } else if (type === 'boolean') {
      kind = 'boolean';
    } else if (type === 'number') {
      kind = 'number';
    } else if (type === 'integer') {
      kind = 'integer';
    } else {
      kind = 'text';
    }

    fields.push({
      name,
      kind,
      label: asString(prop.title) ?? name,
      description: asString(prop.description),
      required: requiredSet.has(name),
      options:
        kind === 'boolean'
          ? [
              { value: true, label: 'Yes' },
              { value: false, label: 'No' },
            ]
          : rawOptions,
    });
  }
  return fields;
}

export function buildElicitationAskRequest(request: JsonRecord): {
  askRequest: AskRequest;
  fields: ElicitationField[];
  isUrl: boolean;
} {
  const server =
    asString(request.display_name) ??
    asString(request.mcp_server_name) ??
    'MCP';
  const message = stripAnsi(asString(request.message)) ?? '';

  if (request.mode === 'url') {
    const url = asString(request.url) ?? '';
    return {
      isUrl: true,
      fields: [],
      askRequest: {
        kind: 'approval',
        title: asString(request.title) ?? `${server} wants you to open a link`,
        toolName: `mcp__${server}`,
        ...(message ? { reason: message } : {}),
        ...(url ? { previewText: url } : {}),
      },
    };
  }

  const fields = parseElicitationFields(request.requested_schema);
  const questions: AskQuestion[] =
    fields.length === 0
      ? [
          {
            prompt: message || `${server} asks for confirmation`,
            options: [{ label: 'Accept' }, { label: 'Decline' }],
            allowOther: false,
          },
        ]
      : fields.map((field, index) => {
          const promptParts: string[] = [];
          if (index === 0 && message) promptParts.push(message);
          if (field.description) promptParts.push(field.description);
          const isFreeText =
            field.kind === 'text' ||
            field.kind === 'number' ||
            field.kind === 'integer';
          const options = field.options.map((o) => ({ label: o.label }));
          if (!field.required && !isFreeText) {
            options.push({ label: 'Leave blank' });
          }
          return {
            prompt: promptParts.join('\n\n') || field.label,
            header: field.required ? `${field.label} *` : field.label,
            allowMultiple: field.kind === 'choices',
            allowOther: isFreeText,
            options,
          };
        });

  return {
    isUrl: false,
    fields,
    askRequest: {
      kind: 'question',
      title: asString(request.title) ?? `${server} asks for input`,
      toolName: `mcp__${server}`,
      questions,
    },
  };
}

export function buildElicitationResponse(
  fields: ElicitationField[],
  isUrl: boolean,
  answer: AskResponse,
): JsonRecord {
  if (isUrl) {
    const accepted =
      answer.decision === 'allow_once' ||
      answer.decision === 'allow_always' ||
      answer.approved === true;
    return { action: accepted ? 'accept' : 'decline' };
  }

  if (answer.skipped) {
    return { action: 'cancel' };
  }

  const picks = answer.picks ?? [];
  if (fields.length === 0) {
    const first = picks[0]?.[0];
    return { action: first === 'Accept' ? 'accept' : 'decline' };
  }

  const content: JsonRecord = {};
  for (let i = 0; i < fields.length; i++) {
    const field = fields[i];
    const selected = (picks[i] ?? []).filter(
      (p) => p !== 'Leave blank' && p !== 'Type here',
    );
    const val = coerceElicitationValue(field, selected);
    if (val === undefined) {
      if (field.required) return { action: 'cancel' };
      continue;
    }
    content[field.name] = val;
  }

  return { action: 'accept', content };
}

function coerceElicitationValue(
  field: ElicitationField,
  picks: string[],
): unknown {
  const findOpt = (label: string) =>
    field.options.find((o) => o.label === label)?.value;

  switch (field.kind) {
    case 'choices': {
      const vals = picks
        .map(findOpt)
        .filter((v): v is unknown => v !== undefined);
      return vals.length === 0 && !field.required ? undefined : vals;
    }
    case 'choice':
    case 'boolean':
      return picks.length === 0 ? undefined : findOpt(picks[0]);
    case 'text': {
      const text = picks[0]?.trim() ?? '';
      return text.length === 0 ? undefined : text;
    }
    case 'number': {
      const n = asNumber(picks[0]?.trim());
      return n;
    }
    case 'integer': {
      const n = asInt(picks[0]?.trim());
      return n;
    }
  }
}

// --- Platform- & Remote-Aware Diagnostics -----------------------------------

export function claudeInstallCommand(platform: HostPlatformInfo): string {
  return platform.os === 'windows'
    ? 'irm https://claude.ai/install.ps1 | iex'
    : 'curl -fsSL https://claude.ai/install.sh | bash';
}

export function formatMissingCliMessage(
  executable: string,
  platform: HostPlatformInfo,
): string {
  const installCmd = claudeInstallCommand(platform);
  if (platform.isRemote) {
    const target = platform.hostId ?? 'remote host';
    return (
      `Claude Code CLI ("${executable}") is not installed on ${target}. ` +
      `Install it there with: ${installCmd}`
    );
  }
  return (
    `Claude Code CLI ("${executable}") was not found on PATH. ` +
    `Install it with: ${installCmd}`
  );
}

export function formatProcessExitMessage(
  exitCode: number,
  stderrTail: string,
  platform: HostPlatformInfo,
  hasProxy: boolean,
): string {
  const lower = stderrTail.toLowerCase();
  const targetSuffix = platform.isRemote
    ? ` on ${platform.hostId ?? 'remote host'}`
    : '';

  if (stderrTail.includes("unknown option '--")) {
    return (
      `Claude Code${targetSuffix} is older than required. ` +
      `Run \`claude update\` and try again.`
    );
  }

  if (
    !hasProxy &&
    !lower.includes('disabled claude subscription access') &&
    !lower.includes('oauth_not_allowed_for_organization') &&
    (lower.includes('login') ||
      lower.includes('api key') ||
      lower.includes('authenticat'))
  ) {
    if (platform.isRemote && platform.os === 'macos') {
      return (
        `Claude Code${targetSuffix} is not logged in for this SSH session. ` +
        `If logged in on macOS, unlock the login keychain (` +
        `security unlock-keychain ~/Library/Keychains/login.keychain-db) ` +
        `or set CLAUDE_CODE_OAUTH_TOKEN.`
      );
    }
    return `Claude Code${targetSuffix} is not logged in. Run \`claude\` and log in.`;
  }

  if (lower.includes('no conversation found')) {
    return 'This Claude Code session can no longer be resumed.';
  }

  const trimmed = stderrTail.trim();
  if (trimmed.length > 0) {
    return `Claude Code${targetSuffix} exited with code ${exitCode}: ${trimmed}`;
  }
  return `Claude Code${targetSuffix} exited unexpectedly with code ${exitCode}.`;
}
