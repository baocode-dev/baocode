import type {
  AskQuestion,
  AskRequest,
  AskResponse,
  KernelEvent,
  KernelPlanEntry,
  KernelTurn,
} from '@baocode/api';

import {
  DEFAULT_CODEX_CONTEXT_WINDOW,
  DEFAULT_CODEX_MODEL,
  type CodexApprovalPolicy,
  type CodexCommandAction,
  type CodexFileChangeEntry,
  type CodexPlanStep,
  type CodexSandboxMode,
  type CodexSandboxPolicy,
  type CodexThreadItem,
  type CodexTokenBreakdown,
  type CodexTokenUsagePayload,
  type CodexTurnInputItem,
  type CodexTurnSummary,
} from './types.ts';

export interface ResolvedTurnPolicies {
  model: string;
  mode: 'agent' | 'ask';
  approvalPolicy: CodexApprovalPolicy;
  sandboxPolicy: CodexSandboxPolicy;
  sandbox: CodexSandboxMode;
}

export interface UsageSummary {
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens?: number;
  contextWindow?: number;
}

export interface NotificationResult {
  events: KernelEvent[];
  turnCompleted?: {
    turnId: string;
    interrupted: boolean;
    failedMessage?: string;
  };
}

export interface MappedServerRequest {
  askRequest: AskRequest;
  formatResponse: (answer: AskResponse) => Record<string, unknown>;
}

const VALID_APPROVAL_POLICIES = new Set<CodexApprovalPolicy>([
  'on-request',
  'untrusted',
  'on-failure',
  'never',
]);

function asRecord(value: unknown): Record<string, unknown> {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

function asString(value: unknown): string | undefined {
  return typeof value === 'string' && value.length > 0 ? value : undefined;
}

function asNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined;
}

function basenameOf(filePath: string): string {
  const parts = filePath.split(/[/\\]/);
  return parts[parts.length - 1] || filePath;
}

export function formatCodexCommand(command: unknown): string {
  if (typeof command === 'string') return command;
  if (Array.isArray(command)) {
    return command.map((part) => String(part)).join(' ');
  }
  return command != null ? String(command) : '';
}

export function buildHandoffReminder(markdown: string): string {
  const trimmed = markdown.trim();
  if (!trimmed) return '';
  if (
    trimmed.startsWith('<system-reminder>') &&
    trimmed.endsWith('</system-reminder>')
  ) {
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

export function buildTurnInput(
  turn: KernelTurn,
  handoffMarkdown?: string,
): CodexTurnInputItem[] {
  const items: CodexTurnInputItem[] = [];

  if (handoffMarkdown && handoffMarkdown.trim().length > 0) {
    items.push({
      type: 'text',
      text: buildHandoffReminder(handoffMarkdown),
    });
  }

  const images = turn.images ?? [];
  if (turn.text.length > 0 || images.length === 0) {
    items.push({ type: 'text', text: turn.text });
  }

  for (const note of turn.notes ?? []) {
    if (typeof note === 'string' && note.length > 0) {
      items.push({ type: 'text', text: note });
    }
  }

  for (const image of images) {
    if (!image.base64Data) continue;
    const mediaType = image.mediaType || 'image/png';
    items.push({
      type: 'image',
      url: `data:${mediaType};base64,${image.base64Data}`,
    });
  }

  return items;
}

export function resolveTurnPolicies(
  settings: Record<string, unknown>,
): ResolvedTurnPolicies {
  const rawModel = asString(settings.model);
  const model = rawModel ?? DEFAULT_CODEX_MODEL;
  const mode: 'agent' | 'ask' = settings.mode === 'ask' ? 'ask' : 'agent';

  if (mode === 'ask') {
    return {
      model,
      mode,
      approvalPolicy: 'never',
      sandboxPolicy: { type: 'readOnly' },
      sandbox: 'read-only',
    };
  }

  const rawPermission = asString(settings.permission);
  const approvalPolicy: CodexApprovalPolicy =
    rawPermission && VALID_APPROVAL_POLICIES.has(rawPermission as CodexApprovalPolicy)
      ? (rawPermission as CodexApprovalPolicy)
      : 'on-request';

  const rawSandbox = asString(settings.sandbox);
  if (rawSandbox === 'danger-full-access' || rawSandbox === 'dangerFullAccess') {
    return {
      model,
      mode,
      approvalPolicy,
      sandboxPolicy: { type: 'dangerFullAccess' },
      sandbox: 'danger-full-access',
    };
  }

  return {
    model,
    mode,
    approvalPolicy,
    sandboxPolicy: { type: 'workspaceWrite' },
    sandbox: 'workspace-write',
  };
}

export function mapApprovalDecision(
  answer: AskResponse,
  legacy = false,
): string {
  if (answer.decision === 'allow_always') {
    return legacy ? 'approved_for_session' : 'acceptForSession';
  }
  if (answer.decision === 'allow_once') {
    return legacy ? 'approved' : 'accept';
  }
  if (answer.decision === 'deny') {
    return legacy ? 'denied' : 'decline';
  }
  if (answer.approved === true) {
    return legacy ? 'approved' : 'accept';
  }
  return legacy ? 'denied' : 'decline';
}

export function mapServerRequest(
  method: string,
  params: Record<string, unknown>,
): MappedServerRequest | null {
  if (
    method === 'item/commandExecution/requestApproval' ||
    method === 'execCommandApproval'
  ) {
    const legacy = method === 'execCommandApproval';
    const command = formatCodexCommand(params.command);
    const reason = asString(params.reason);
    const metadata: Record<string, unknown> = {};
    if (params.itemId !== undefined) metadata.itemId = params.itemId;
    if (params.cwd !== undefined) metadata.cwd = params.cwd;
    if (params.turnId !== undefined) metadata.turnId = params.turnId;

    return {
      askRequest: {
        kind: 'approval',
        title: 'Run command',
        toolName: 'commandExecution',
        ...(command ? { command } : {}),
        ...(reason ? { reason } : {}),
        alwaysAllowLabel: 'Approve for this session',
        ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
      },
      formatResponse: (answer) => ({
        decision: mapApprovalDecision(answer, legacy),
      }),
    };
  }

  if (
    method === 'item/fileChange/requestApproval' ||
    method === 'applyPatchApproval'
  ) {
    const legacy = method === 'applyPatchApproval';
    const reason = asString(params.reason);
    const changes = Array.isArray(params.changes)
      ? (params.changes as Array<Record<string, unknown>>)
      : [];
    const firstChange = changes.length > 0 ? asRecord(changes[0]) : undefined;
    const diffPath =
      asString(params.path) ??
      asString(firstChange?.path) ??
      asString(params.grantRoot);
    const previewText =
      asString(params.diff) ?? asString(firstChange?.diff);

    const metadata: Record<string, unknown> = {};
    if (params.itemId !== undefined) metadata.itemId = params.itemId;
    if (params.grantRoot !== undefined) metadata.grantRoot = params.grantRoot;
    if (params.turnId !== undefined) metadata.turnId = params.turnId;

    return {
      askRequest: {
        kind: 'approval',
        title: 'Apply changes',
        toolName: 'fileChange',
        ...(reason ? { reason } : {}),
        ...(diffPath ? { diffPath } : {}),
        ...(previewText ? { previewText } : {}),
        alwaysAllowLabel: 'Approve for this session',
        ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
      },
      formatResponse: (answer) => ({
        decision: mapApprovalDecision(answer, legacy),
      }),
    };
  }

  if (method === 'item/tool/requestUserInput') {
    const rawQuestions = Array.isArray(params.questions)
      ? params.questions
      : [];
    const questionIds: string[] = [];
    const questions: AskQuestion[] = [];

    for (let i = 0; i < rawQuestions.length; i++) {
      const q = asRecord(rawQuestions[i]);
      const id = asString(q.id) ?? `q_${i}`;
      questionIds.push(id);
      const rawOptions = Array.isArray(q.options) ? q.options : [];
      questions.push({
        prompt: asString(q.question) ?? asString(q.prompt) ?? '',
        ...(asString(q.header) ? { header: asString(q.header) } : {}),
        options: rawOptions.map((opt) => {
          const record = asRecord(opt);
          return {
            label: asString(record.label) ?? '',
            ...(asString(record.description)
              ? { description: asString(record.description) }
              : {}),
          };
        }),
        allowMultiple: q.multiSelect === true || q.allowMultiple === true,
        allowOther: q.isOther !== false && q.allowOther !== false,
      });
    }

    return {
      askRequest: {
        kind: 'question',
        title: asString(params.title) ?? 'Input required',
        questions,
      },
      formatResponse: (answer) => {
        const answers: Record<string, { answers: string[] }> = {};
        const picks = answer.skipped ? [] : (answer.picks ?? []);
        for (let i = 0; i < questionIds.length; i++) {
          answers[questionIds[i]] = {
            answers: Array.isArray(picks[i]) ? picks[i] : [],
          };
        }
        return { answers };
      },
    };
  }

  return null;
}

function mapFileChangeKind(
  rawKind: CodexFileChangeEntry['kind'],
): 'created' | 'modified' | 'deleted' {
  const value =
    typeof rawKind === 'string'
      ? rawKind
      : typeof rawKind === 'object' && rawKind !== null
        ? rawKind.type ?? ''
        : '';
  switch (value.trim().toLowerCase()) {
    case 'add':
    case 'added':
    case 'create':
    case 'created':
      return 'created';
    case 'delete':
    case 'deleted':
    case 'remove':
    case 'removed':
      return 'deleted';
    default:
      return 'modified';
  }
}

function mapPlanStatus(
  status: string | undefined,
): KernelPlanEntry['status'] {
  switch ((status ?? '').trim().toLowerCase()) {
    case 'inprogress':
    case 'in_progress':
    case 'running':
      return 'in_progress';
    case 'completed':
    case 'done':
      return 'completed';
    case 'failed':
    case 'error':
      return 'failed';
    default:
      return 'pending';
  }
}

function mapPlanPriority(
  priority: string | undefined,
): KernelPlanEntry['priority'] | undefined {
  switch ((priority ?? '').trim().toLowerCase()) {
    case 'low':
      return 'low';
    case 'medium':
      return 'medium';
    case 'high':
      return 'high';
    default:
      return undefined;
  }
}

function normalizeTokenUsage(
  payload: CodexTokenUsagePayload,
  defaultContextWindow: number,
): UsageSummary | null {
  const breakdown: CodexTokenBreakdown | undefined =
    payload.last ?? payload.total;
  if (!breakdown) return null;

  const contextWindow =
    asNumber(payload.modelContextWindow) ?? defaultContextWindow;
  const rawInput = asNumber(breakdown.inputTokens);
  const rawOutput = asNumber(breakdown.outputTokens);
  const cached = asNumber(breakdown.cachedInputTokens) ?? 0;
  const total = asNumber(breakdown.totalTokens);

  if (rawInput !== undefined || rawOutput !== undefined) {
    const outputTokens = rawOutput ?? 0;
    const baseInput = rawInput ?? 0;
    // OpenAI usage typically includes cachedInputTokens inside inputTokens.
    // Adjust so inputTokens + cacheReadTokens + outputTokens aligns with totalTokens
    // in PluginAgentKernel._emitContextUsage.
    const cachedIncludedInInput =
      cached > 0 &&
      baseInput >= cached &&
      (total === undefined || baseInput + outputTokens === total);
    const inputTokens = cachedIncludedInInput ? baseInput - cached : baseInput;

    return {
      inputTokens,
      outputTokens,
      ...(cached > 0 ? { cacheReadTokens: cached } : {}),
      contextWindow,
    };
  }

  if (total !== undefined) {
    return {
      inputTokens: total,
      outputTokens: 0,
      contextWindow,
    };
  }

  return null;
}

interface ReasoningState {
  buffer: string;
  lastPart?: number;
  pendingSeparator: boolean;
  emittedDelta: boolean;
}

interface AgentMessageState {
  emittedDelta: boolean;
}

interface CommandState {
  kind: 'read' | 'grep' | 'list_dir' | 'shell_exec';
  command: string;
  output: string;
}

function classifyCommand(item: CodexThreadItem): {
  kind: 'read' | 'grep' | 'list_dir' | 'shell_exec';
  name: string;
  input: Record<string, unknown>;
  title?: string;
} {
  const command = formatCodexCommand(item.command);
  const actions: CodexCommandAction[] = Array.isArray(item.commandActions)
    ? item.commandActions.filter(
        (a): a is CodexCommandAction => Boolean(a && typeof a === 'object'),
      )
    : [];

  if (actions.length > 0 && actions.every((a) => a.type === 'read')) {
    const filePath = asString(actions[0].path) ?? '';
    return {
      kind: 'read',
      name: 'read',
      input: {
        ...(filePath ? { path: filePath } : {}),
        ...(command ? { command } : {}),
      },
      title: filePath ? basenameOf(filePath) : 'read',
    };
  }

  if (actions.length > 0 && actions.every((a) => a.type === 'search')) {
    const query = asString(actions[0].query) ?? '';
    const searchPath = asString(actions[0].path);
    return {
      kind: 'grep',
      name: 'grep',
      input: {
        ...(query ? { query } : {}),
        ...(searchPath ? { path: searchPath } : {}),
        ...(command ? { command } : {}),
      },
      title: query || 'search',
    };
  }

  if (
    actions.length > 0 &&
    actions.every((a) => a.type === 'listFiles' || a.type === 'list')
  ) {
    const dirPath = asString(actions[0].path) ?? '.';
    return {
      kind: 'list_dir',
      name: 'list_dir',
      input: {
        path: dirPath,
        ...(command ? { command } : {}),
      },
      title: dirPath,
    };
  }

  return {
    kind: 'shell_exec',
    name: 'shell_exec',
    input: {
      command,
      ...(asString(item.cwd) ? { cwd: asString(item.cwd) } : {}),
    },
  };
}

function buildMcpToolMeta(item: CodexThreadItem): {
  name: string;
  title: string;
  input: Record<string, unknown>;
} {
  const server = asString(item.server);
  const tool = asString(item.tool);
  const name =
    server && tool
      ? `mcp:${server}/${tool}`
      : tool
        ? `mcp:${tool}`
        : server
          ? `mcp:${server}`
          : 'mcp';
  const title = server && tool ? `${server}/${tool}` : (tool ?? server ?? 'mcp');

  let input: Record<string, unknown>;
  if (
    item.arguments &&
    typeof item.arguments === 'object' &&
    !Array.isArray(item.arguments)
  ) {
    input = item.arguments as Record<string, unknown>;
  } else if (item.arguments !== undefined) {
    input = { arguments: item.arguments };
  } else {
    input = {};
  }

  return { name, title, input };
}

function extractErrorMessage(err: unknown): string {
  if (typeof err === 'string') return err;
  if (err && typeof err === 'object') {
    const record = err as Record<string, unknown>;
    if (typeof record.message === 'string' && record.message.length > 0) {
      return record.message;
    }
    try {
      return JSON.stringify(record);
    } catch {
      return String(record);
    }
  }
  return 'Unknown Codex error';
}

/**
 * Stateful per-turn translator from `codex app-server` notifications to
 * standard `@baocode/api` `KernelEvent` items.
 */
export class CodexTurnMapper {
  serverTurnId: string | null = null;
  lastUsage: UsageSummary | null = null;

  private readonly reasoning = new Map<string, ReasoningState>();
  private readonly agentMessages = new Map<string, AgentMessageState>();
  private readonly commands = new Map<string, CommandState>();
  private readonly mcpTools = new Set<string>();
  private readonly webSearches = new Set<string>();
  private readonly fileChanges = new Map<string, string>();

  constructor(
    private readonly defaultContextWindow = DEFAULT_CODEX_CONTEXT_WINDOW,
  ) {}

  handleNotification(
    method: string,
    params: Record<string, unknown>,
  ): NotificationResult {
    const events: KernelEvent[] = [];

    switch (method) {
      case 'turn/started': {
        const turn = asRecord(params.turn) as unknown as CodexTurnSummary;
        if (asString(turn.id)) {
          this.serverTurnId = turn.id;
        }
        events.push({ type: 'activity', activity: 'waiting' });
        return { events };
      }

      case 'turn/completed': {
        const turn = asRecord(params.turn) as unknown as CodexTurnSummary;
        const turnId = asString(turn.id) ?? '';
        if (this.serverTurnId && turnId && turnId !== this.serverTurnId) {
          return { events };
        }
        const status = asString(turn.status) ?? 'completed';
        const interrupted = status === 'interrupted' || status === 'failed';
        let failedMessage: string | undefined;
        if (status === 'failed') {
          failedMessage = turn.error
            ? extractErrorMessage(turn.error)
            : 'Codex turn failed';
          events.push({
            type: 'error',
            message: failedMessage,
            code: 'CODEX_TURN_FAILED',
            recoverable: true,
          });
        }
        this.settleOpenTools(events, interrupted);
        events.push({ type: 'activity', activity: null });
        return {
          events,
          turnCompleted: {
            turnId: turnId || this.serverTurnId || '',
            interrupted,
            ...(failedMessage ? { failedMessage } : {}),
          },
        };
      }

      case 'item/started': {
        const item = asRecord(params.item) as unknown as CodexThreadItem;
        if (asString(item.id)) {
          this.handleItemStarted(item, events);
        }
        return { events };
      }

      case 'item/completed': {
        const item = asRecord(params.item) as unknown as CodexThreadItem;
        if (asString(item.id)) {
          this.handleItemCompleted(item, events);
        }
        return { events };
      }

      case 'item/reasoning/summaryPartAdded': {
        const itemId = asString(params.itemId);
        if (!itemId) return { events };
        let state = this.reasoning.get(itemId);
        if (!state) {
          state = { buffer: '', pendingSeparator: false, emittedDelta: false };
          this.reasoning.set(itemId, state);
        }
        const partIndex = asNumber(params.summaryIndex);
        if (state.buffer.length > 0 && partIndex !== state.lastPart) {
          state.pendingSeparator = true;
        }
        if (partIndex !== undefined) {
          state.lastPart = partIndex;
        }
        return { events };
      }

      case 'item/reasoning/summaryTextDelta':
      case 'item/reasoning/textDelta': {
        const itemId = asString(params.itemId);
        const rawDelta =
          typeof params.delta === 'string' ? params.delta : undefined;
        if (!itemId || rawDelta === undefined) return { events };

        let state = this.reasoning.get(itemId);
        if (!state) {
          state = { buffer: '', pendingSeparator: false, emittedDelta: false };
          this.reasoning.set(itemId, state);
        }
        const partIndex =
          asNumber(params.summaryIndex) ?? asNumber(params.contentIndex);
        const partChanged =
          partIndex !== undefined &&
          state.buffer.length > 0 &&
          state.lastPart !== undefined &&
          partIndex !== state.lastPart;
        const needsSeparator =
          state.buffer.length > 0 && (state.pendingSeparator || partChanged);
        state.pendingSeparator = false;
        if (partIndex !== undefined) {
          state.lastPart = partIndex;
        }
        const delta = `${needsSeparator ? '\n\n' : ''}${rawDelta}`;
        state.buffer += delta;
        state.emittedDelta = true;
        events.push({
          type: 'thinking',
          itemId,
          text: delta,
          tokens: state.buffer.length,
        });
        return { events };
      }

      case 'item/agentMessage/delta': {
        const itemId = asString(params.itemId);
        const delta = typeof params.delta === 'string' ? params.delta : undefined;
        if (!itemId || delta === undefined) return { events };

        let state = this.agentMessages.get(itemId);
        if (!state) {
          state = { emittedDelta: false };
          this.agentMessages.set(itemId, state);
        }
        state.emittedDelta = true;
        if (delta.length > 0) {
          events.push({ type: 'text', itemId, text: delta });
        }
        return { events };
      }

      case 'item/commandExecution/outputDelta': {
        const itemId = asString(params.itemId);
        const delta = typeof params.delta === 'string' ? params.delta : undefined;
        if (!itemId || delta === undefined || delta.length === 0) {
          return { events };
        }
        const state = this.commands.get(itemId);
        if (state) {
          state.output += delta;
        }
        events.push({
          type: 'tool_input_delta',
          toolCallId: itemId,
          outputDelta: delta,
        });
        return { events };
      }

      case 'item/fileChange/outputDelta': {
        const itemId = asString(params.itemId);
        const delta = typeof params.delta === 'string' ? params.delta : undefined;
        if (itemId && delta) {
          this.fileChanges.set(itemId, (this.fileChanges.get(itemId) ?? '') + delta);
        }
        return { events };
      }

      case 'item/mcpToolCall/progress': {
        const itemId = asString(params.itemId);
        const progressText =
          asString(params.message) ?? asString(params.progress);
        if (itemId && progressText) {
          events.push({
            type: 'tool_input_delta',
            toolCallId: itemId,
            outputDelta: `${progressText}\n`,
          });
        }
        return { events };
      }

      case 'thread/tokenUsage/updated': {
        const payload = asRecord(
          params.tokenUsage,
        ) as unknown as CodexTokenUsagePayload;
        const usage = normalizeTokenUsage(payload, this.defaultContextWindow);
        if (usage) {
          this.lastUsage = usage;
          events.push({ type: 'usage', ...usage });
        }
        return { events };
      }

      case 'thread/name/updated': {
        const title =
          asString(params.threadName) ??
          asString(params.name) ??
          asString(params.title);
        if (title) {
          events.push({
            type: 'session_renamed',
            title,
            automatic: true,
          });
        }
        return { events };
      }

      case 'thread/compacted': {
        events.push({ type: 'activity', activity: null });
        return { events };
      }

      case 'turn/plan/updated': {
        const rawSteps = Array.isArray(params.plan) ? params.plan : [];
        const entries: KernelPlanEntry[] = [];
        for (const raw of rawSteps) {
          const step = asRecord(raw) as unknown as CodexPlanStep;
          const content = asString(step.step) ?? asString(step.content);
          if (!content) continue;
          const priority = mapPlanPriority(step.priority);
          entries.push({
            ...(asString(step.id) ? { id: asString(step.id) } : {}),
            content,
            status: mapPlanStatus(step.status),
            ...(priority ? { priority } : {}),
          });
        }
        if (entries.length > 0) {
          events.push({ type: 'plan_written', entries });
        }
        return { events };
      }

      case 'error': {
        const message =
          params.error !== undefined
            ? extractErrorMessage(params.error)
            : asString(params.message) ?? 'Codex server error';
        const willRetry = params.willRetry === true;
        events.push({
          type: 'error',
          message,
          code: 'CODEX_SERVER_ERROR',
          recoverable: willRetry,
        });
        return { events };
      }

      default:
        return { events };
    }
  }

  /**
   * Produces final settlement events when a turn is aborted or interrupted
   * before `turn/completed` arrives.
   */
  settleInterrupted(durationMs: number): KernelEvent[] {
    const events: KernelEvent[] = [];
    this.settleOpenTools(events, true);
    events.push({ type: 'activity', activity: null });
    events.push({
      type: 'done',
      interrupted: true,
      durationMs,
      ...(this.lastUsage ? { usage: this.lastUsage } : {}),
    });
    return events;
  }

  private handleItemStarted(item: CodexThreadItem, events: KernelEvent[]): void {
    switch (item.type) {
      case 'reasoning':
        this.reasoning.set(item.id, {
          buffer: '',
          pendingSeparator: false,
          emittedDelta: false,
        });
        break;

      case 'agentMessage':
        this.agentMessages.set(item.id, { emittedDelta: false });
        break;

      case 'commandExecution': {
        const info = classifyCommand(item);
        this.commands.set(item.id, {
          kind: info.kind,
          command: formatCodexCommand(item.command),
          output: '',
        });
        events.push({
          type: 'tool_start',
          toolCallId: item.id,
          name: info.name,
          input: info.input,
          ...(info.title ? { title: info.title } : {}),
        });
        break;
      }

      case 'fileChange':
        this.fileChanges.set(item.id, '');
        break;

      case 'mcpToolCall': {
        const meta = buildMcpToolMeta(item);
        this.mcpTools.add(item.id);
        events.push({
          type: 'tool_start',
          toolCallId: item.id,
          name: meta.name,
          title: meta.title,
          input: meta.input,
        });
        break;
      }

      case 'webSearch': {
        const query = asString(item.query) ?? '';
        this.webSearches.add(item.id);
        events.push({
          type: 'tool_start',
          toolCallId: item.id,
          name: 'web_search',
          input: query ? { query } : {},
          ...(query ? { title: query } : {}),
        });
        break;
      }

      case 'contextCompaction':
      case 'context_compaction':
        events.push({ type: 'activity', activity: 'compacting' });
        break;

      default:
        break;
    }
  }

  private handleItemCompleted(
    item: CodexThreadItem,
    events: KernelEvent[],
  ): void {
    switch (item.type) {
      case 'reasoning': {
        const state = this.reasoning.get(item.id);
        this.reasoning.delete(item.id);
        if (!state?.emittedDelta) {
          const summaryParts = Array.isArray(item.summary)
            ? item.summary.filter((s): s is string => typeof s === 'string' && s.length > 0)
            : [];
          const contentParts = Array.isArray(item.content)
            ? item.content.filter((s): s is string => typeof s === 'string' && s.length > 0)
            : [];
          const fallback =
            summaryParts.join('\n\n') ||
            contentParts.join('\n\n') ||
            asString(item.text) ||
            '';
          if (fallback.length > 0) {
            events.push({
              type: 'thinking',
              itemId: item.id,
              text: fallback,
              tokens: fallback.length,
            });
          }
        }
        break;
      }

      case 'agentMessage': {
        const state = this.agentMessages.get(item.id);
        this.agentMessages.delete(item.id);
        if (!state?.emittedDelta && typeof item.text === 'string' && item.text.length > 0) {
          events.push({
            type: 'text',
            itemId: item.id,
            text: item.text,
          });
        }
        break;
      }

      case 'commandExecution': {
        let state = this.commands.get(item.id);
        if (!state) {
          const info = classifyCommand(item);
          state = {
            kind: info.kind,
            command: formatCodexCommand(item.command),
            output: '',
          };
          events.push({
            type: 'tool_start',
            toolCallId: item.id,
            name: info.name,
            input: info.input,
            ...(info.title ? { title: info.title } : {}),
          });
        }
        this.commands.delete(item.id);

        const aggregated =
          typeof item.aggregatedOutput === 'string' &&
          item.aggregatedOutput.length > 0
            ? item.aggregatedOutput
            : state.output;
        const status = asString(item.status) ?? 'completed';
        const exitCode = asNumber(item.exitCode);
        const declined = status === 'declined';
        const isError =
          status === 'failed' ||
          declined ||
          (exitCode !== undefined && exitCode !== 0);

        const output =
          state.kind === 'shell_exec'
            ? {
                stdout: aggregated,
                ...(exitCode !== undefined ? { exitCode } : {}),
              }
            : aggregated;

        events.push({
          type: 'tool_end',
          toolCallId: item.id,
          output,
          isError,
          metadata: {
            status,
            ...(exitCode !== undefined ? { exitCode } : {}),
            ...(declined ? { denied: true } : {}),
          },
        });
        break;
      }

      case 'fileChange': {
        const capturedOutput = this.fileChanges.get(item.id);
        this.fileChanges.delete(item.id);
        const status = asString(item.status) ?? 'completed';
        if (status === 'declined') {
          break;
        }
        if (status === 'failed') {
          events.push({
            type: 'error',
            message: capturedOutput?.trim() || 'Codex failed to apply file changes.',
            code: 'CODEX_FILE_CHANGE_FAILED',
            recoverable: true,
          });
          break;
        }
        const changes = Array.isArray(item.changes) ? item.changes : [];
        for (const raw of changes) {
          const change = asRecord(raw) as unknown as CodexFileChangeEntry;
          const filePath = asString(change.path);
          if (!filePath) continue;
          const kind = mapFileChangeKind(change.kind);
          const diff = typeof change.diff === 'string' ? change.diff : undefined;
          events.push({
            type: 'file_edit',
            path: filePath,
            kind,
            ...(diff !== undefined ? { diff } : {}),
            ...(kind === 'deleted' && diff !== undefined
              ? { originalContent: diff }
              : {}),
          });
        }
        break;
      }

      case 'mcpToolCall': {
        if (!this.mcpTools.has(item.id)) {
          const meta = buildMcpToolMeta(item);
          events.push({
            type: 'tool_start',
            toolCallId: item.id,
            name: meta.name,
            title: meta.title,
            input: meta.input,
          });
        }
        this.mcpTools.delete(item.id);

        const isError =
          item.status === 'failed' ||
          (item.error !== undefined && item.error !== null);
        const output = isError
          ? extractErrorMessage(item.error)
          : item.result ?? '';
        events.push({
          type: 'tool_end',
          toolCallId: item.id,
          output,
          isError,
          metadata: {
            ...(asString(item.server) ? { server: item.server } : {}),
            ...(asString(item.tool) ? { tool: item.tool } : {}),
            ...(asString(item.status) ? { status: item.status } : {}),
          },
        });
        break;
      }

      case 'webSearch': {
        if (!this.webSearches.has(item.id)) {
          const query = asString(item.query) ?? '';
          events.push({
            type: 'tool_start',
            toolCallId: item.id,
            name: 'web_search',
            input: query ? { query } : {},
            ...(query ? { title: query } : {}),
          });
        }
        this.webSearches.delete(item.id);
        events.push({
          type: 'tool_end',
          toolCallId: item.id,
          output: item.result ?? item.action ?? '',
          isError: item.status === 'failed',
        });
        break;
      }

      case 'contextCompaction':
      case 'context_compaction':
        events.push({ type: 'activity', activity: null });
        break;

      default:
        break;
    }
  }

  private settleOpenTools(events: KernelEvent[], interrupted: boolean): void {
    for (const [id, state] of this.commands) {
      events.push({
        type: 'tool_end',
        toolCallId: id,
        output:
          state.kind === 'shell_exec'
            ? { stdout: state.output }
            : state.output,
        isError: interrupted,
        metadata: { interrupted },
      });
    }
    this.commands.clear();

    for (const id of this.mcpTools) {
      events.push({
        type: 'tool_end',
        toolCallId: id,
        output: '',
        isError: interrupted,
        metadata: { interrupted },
      });
    }
    this.mcpTools.clear();

    for (const id of this.webSearches) {
      events.push({
        type: 'tool_end',
        toolCallId: id,
        output: '',
        isError: interrupted,
        metadata: { interrupted },
      });
    }
    this.webSearches.clear();
    this.fileChanges.clear();
    this.reasoning.clear();
    this.agentMessages.clear();
  }
}
