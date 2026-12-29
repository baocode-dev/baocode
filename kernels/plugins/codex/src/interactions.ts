import {
  parseUnifiedDiff,
  type ApprovalPreview,
  type ApprovalRequest,
  type InteractionAnswer,
  type Question,
  type QuestionRequest,
  type RpcId,
  type SessionEmitter,
} from "@baocode/kernel-sdk";
import type { CodexClient } from "./client.ts";

type Params = Record<string, unknown>;
type Prompt = Omit<ApprovalRequest, "id"> | Omit<QuestionRequest, "id">;
type Reply = (answer?: InteractionAnswer) => Params;

export interface McpItemMatchContext {
  itemId: string;
  threadId: string;
  turnId: string;
}

export interface McpElicitationMatchContext {
  threadId: string | null;
  turnId: string | null;
  serverName?: string;
  environmentId: string | null;
  /** True only when `environmentId` was explicitly present (non-empty string or null) on the request. */
  hasEnvironmentId?: boolean;
  toolName?: string;
  itemId?: string;
}

export interface InFlightMcpCall {
  server: string;
  tool?: string | null;
  environmentId: string | null;
  threadId: string | null;
  turnId?: string | null;
}

export interface ActiveMcpTurnContext {
  activeTurnId: string | null;
  threadId: string | null;
  serverTurnId: string | null;
}

export interface CodexInteractionsOptions {
  /** Initial connection generation (defaults to 1). */
  connectionGeneration?: number;
  /**
   * Canonical verifier for `item/tool/requestUserInput` MCP auto-approval receiving
   * full `{ itemId, threadId, turnId }` context. Preferred over legacy `isInFlightMcpItemId`.
   */
  isInFlightMcpItem?: (ctx: McpItemMatchContext) => boolean;
  /**
   * Backwards-compatible verifier for `item/tool/requestUserInput` MCP auto-approval.
   * Always receives `(itemId, { itemId, threadId, turnId })` after `threadId`/`turnId` non-empty checks.
   */
  isInFlightMcpItemId?: (itemId: string, ctx?: McpItemMatchContext) => boolean;
  /** Verifies an elicitation belongs to an active same-thread, same-turn, same-environment MCP tool call. */
  isInFlightMcpElicitation?: (ctx: McpElicitationMatchContext) => boolean;
  /** Maps sanitized Codex MCP server keys back to original display names. */
  resolveMcpDisplayName?: (codexKey: string) => string;
  /** Indicates whether the host session has broad auto-approval enabled (never bypasses humanCommand). */
  approvesAll?: () => boolean;
}

/**
 * Canonical fail-closed verifier for `item/tool/requestUserInput` MCP auto-approval.
 * Requires active turn, exact same `threadId`, exact same `serverTurnId`, and an active
 * in-flight MCP tool call registered under `itemId` on that exact thread and turn.
 */
export function matchInFlightMcpItemCall(
  inFlightCalls: ReadonlyMap<string, InFlightMcpCall>,
  active: ActiveMcpTurnContext,
  req: { itemId: string; threadId: string | null; turnId: string | null },
): boolean {
  if (!active.activeTurnId || !active.threadId || !active.serverTurnId) return false;
  if (!req.itemId || !req.threadId || !req.turnId) return false;
  if (req.threadId !== active.threadId || req.turnId !== active.serverTurnId) return false;
  const entry = inFlightCalls.get(req.itemId);
  if (!entry) return false;
  if (!entry.threadId || entry.threadId !== req.threadId) return false;
  if (!entry.turnId || entry.turnId !== req.turnId) return false;
  return true;
}

/**
 * Canonical fail-closed verifier for `mcpServer/elicitation/request` MCP auto-approval.
 * Enforces strict case-sensitive equality on wire `serverName`, `threadId`, `turnId`
 * (matching `serverTurnId`), `environmentId` (`null` only matches `null`; non-null only
 * matches identical non-null; omitted fails closed), and `toolName` when supplied.
 * Display names are strictly for UI presentation and are never used for authorization.
 */
export function matchInFlightMcpElicitationCall(
  inFlightCalls: ReadonlyMap<string, InFlightMcpCall>,
  active: ActiveMcpTurnContext,
  matchCtx: McpElicitationMatchContext,
  _ignoredDisplayNameResolver?: (codexKey: string) => string,
): boolean {
  if (!active.activeTurnId || !active.threadId || !active.serverTurnId) return false;
  if (!matchCtx.threadId || matchCtx.threadId !== active.threadId) return false;
  if (!matchCtx.turnId || matchCtx.turnId !== active.serverTurnId) return false;
  if (matchCtx.hasEnvironmentId === false) return false;
  if (!matchCtx.serverName) return false;

  const requestedServer = matchCtx.serverName;
  const requestedTool = matchCtx.toolName?.trim();

  const matchesEntry = (entry: InFlightMcpCall): boolean => {
    if (!entry.threadId || entry.threadId !== matchCtx.threadId) return false;
    if (!entry.turnId || entry.turnId !== matchCtx.turnId) return false;
    // Strict equality: null === null, "env-a" === "env-a", null !== "env-a", "env-a" !== "env-b".
    if (entry.environmentId !== matchCtx.environmentId) return false;
    // Strict case-sensitive wire key equality: never cross-authorize via display names or case folding.
    if (entry.server !== requestedServer) return false;
    if (requestedTool) {
      const entryTool = entry.tool?.trim();
      if (!entryTool || entryTool !== requestedTool) return false;
    }
    return true;
  };

  if (matchCtx.itemId) {
    const entry = inFlightCalls.get(matchCtx.itemId);
    if (!entry) return false;
    return matchesEntry(entry);
  }
  for (const entry of inFlightCalls.values()) {
    if (matchesEntry(entry)) return true;
  }
  return false;
}

export type CommandExecutionApprovalDecisionPayload =
  | "accept"
  | "acceptForSession"
  | { acceptWithExecpolicyAmendment: { execpolicy_amendment: unknown } }
  | { applyNetworkPolicyAmendment: { network_policy_amendment: unknown } }
  | "decline"
  | "cancel";

export interface AsyncQuestionBatchResult {
  text: string | null;
  skipped: boolean;
}

interface Pending {
  rpcId: RpcId;
  rpcKey: string;
  generation: number;
  isBlocking: boolean;
  isHumanCommand?: boolean;
  requiresGrant?: boolean;
  availableDecisions?: unknown[];
  deniedDecision?: Params;
  elicitationId?: string;
  reply: Reply;
  url?: string;
  opening?: boolean;
}

interface AsyncPending {
  questions: Question[];
  locale: string;
  cleanupAbort?: () => void;
  resolve: (result: AsyncQuestionBatchResult) => void;
}

const ALWAYS = "Approve for this session";
const TYPE_HERE = "Type here";
const BLANK = "Leave blank";
const CANCEL = { action: "cancel", content: null, _meta: null };
const LOOPBACK_HOSTS = new Set(["localhost", "127.0.0.1", "[::1]", "::1"]);
const MCP_SINGLE_ALLOW_LABELS = new Set([
  "Approve Once",
  "Approve once",
  "Allow Once",
  "Allow once",
]);

function typedRpcKey(generation: number, rpcId: RpcId): string {
  const kind = typeof rpcId === "number" ? "n" : "s";
  return `${generation}:${kind}:${String(rpcId)}`;
}

function record(value: unknown): Params | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Params)
    : undefined;
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value : undefined;
}

function show(value: unknown): string {
  return typeof value === "string" ? value : JSON.stringify(value, null, 2);
}

function formatCommandArgv(argv: readonly unknown[]): string {
  return argv
    .map((part) => {
      const s = String(part);
      if (!s) return '""';
      if (/[\s"'\\]/.test(s)) {
        return `"${s.replace(/["\\]/g, "\\$&")}"`;
      }
      return s;
    })
    .join(" ");
}

function formatCommandActionsSummary(actions: unknown): string | undefined {
  if (!Array.isArray(actions) || !actions.length) return undefined;
  const lines: string[] = [];
  for (const raw of actions) {
    const action = record(raw);
    if (!action) continue;
    const type = text(action.type);
    if (type === "read") {
      const target = text(action.path) ?? text(action.name) ?? text(action.command);
      if (target) lines.push(`read ${target}`);
    } else if (type === "search") {
      const query = text(action.query);
      const path = text(action.path);
      if (query || path) {
        lines.push(`search ${query ?? "*"}${path ? ` in ${path}` : ""}`);
      }
    } else if (type === "listFiles") {
      lines.push(`listFiles ${text(action.path) ?? "."}`);
    } else if (type === "unknown") {
      const cmd = text(action.command);
      if (cmd) lines.push(cmd);
    }
  }
  return lines.length ? `Actions: ${lines.join("; ")}` : undefined;
}

function formatProposedAmendments(params: Params): string[] {
  const out: string[] = [];
  if (params.proposedExecpolicyAmendment != null) {
    const raw = params.proposedExecpolicyAmendment;
    const formatted = Array.isArray(raw) ? formatCommandArgv(raw) : show(raw);
    if (formatted.trim()) out.push(`Proposed exec policy: ${formatted}`);
  }
  if (Array.isArray(params.proposedNetworkPolicyAmendments) && params.proposedNetworkPolicyAmendments.length) {
    out.push(`Proposed network policy: ${show(params.proposedNetworkPolicyAmendments)}`);
  }
  return out;
}

function filePreview(params: Params, changes: unknown): ApprovalPreview | undefined {
  const files = Array.isArray(changes) ? changes : [];
  const file = files.length === 1 ? record(files[0]) : undefined;
  const kind = record(file?.kind);
  const path = text(file?.path);
  const diff = text(file?.diff);
  const root = text(params.grantRoot);
  // The SDK has one path per diff. Keep all paths and the scope visible
  // for renames, multi-file patches and requests covering a directory.
  if (!root && path && diff && !kind?.move_path && !kind?.movePath) {
    if ((kind?.type === "add" || kind?.type === "delete") && !diff.startsWith("@@")) {
      const type = kind.type === "add" ? "added" : "removed";
      return {
        type: "diff",
        path,
        lines: diff
          .replace(/\r?\n$/, "")
          .split(/\r?\n/)
          .map((line, index) => ({
            type,
            lineNumber: index + 1,
            text: line,
          })),
      };
    }
    return { type: "diff", path, lines: parseUnifiedDiff(diff).lines };
  }
  const details = [
    root && `Allow writes under ${root}`,
    ...files.map((entry) => {
      const change = record(entry);
      const op = record(change?.kind);
      const target = text(op?.move_path ?? op?.movePath);
      return `${text(op?.type) ?? "update"} ${text(change?.path) ?? ""}${target ? ` → ${target}` : ""}\n${text(change?.diff) ?? ""}`;
    }),
    params.fileChanges && show(params.fileChanges),
  ]
    .filter(Boolean)
    .join("\n");
  return details ? { type: "text", text: details } : undefined;
}

function approved(answer?: InteractionAnswer): boolean {
  return (
    answer?.type === "approval" &&
    (answer.decision === "allowOnce" || answer.decision === "allowAlways")
  );
}

function sessionGrant(answer?: InteractionAnswer): boolean {
  return answer?.type === "approval" && answer.decision === "allowAlways";
}

function picksFor(answer: InteractionAnswer | undefined, index: number): string[] {
  if (answer?.type !== "question" || answer.skipped) return [];
  const picks = answer.picks?.[index];
  return Array.isArray(picks) && picks.every((s) => typeof s === "string") ? picks : [];
}

/**
 * Ensures every prompt string in a question batch is unique by appending ` (2)`, ` (3)`, etc.
 * Prevents `PluginClaudeTransport` from conflating answers keyed by question prompt text.
 */
export function deduplicateQuestionPrompts(prompts: readonly string[]): string[] {
  const used = new Set<string>();
  const out: string[] = [];
  for (const raw of prompts) {
    const base = raw.trim();
    if (!used.has(base)) {
      used.add(base);
      out.push(base);
      continue;
    }
    let suffix = 2;
    let candidate = `${base} (${suffix})`;
    while (used.has(candidate)) {
      suffix++;
      candidate = `${base} (${suffix})`;
    }
    used.add(candidate);
    out.push(candidate);
  }
  return out;
}

/**
 * Validates and normalizes Codex `AsyncUserInputQuestion[]` into BaoCode `Question[]`.
 * Supports `options: null` / `[]` as pure free-text input with `allowOther: true`
 * and deduplicates repeated prompts within a batch.
 */
export function normalizeAsyncQuestions(rawQuestions: unknown): Question[] {
  if (!Array.isArray(rawQuestions) || rawQuestions.length === 0) return [];
  const valid: Array<{ prompt: string; header?: string; options: Array<{ label: string; description?: string }> }> = [];
  for (const entry of rawQuestions) {
    const q = record(entry);
    if (!q) continue;
    const prompt = text(q.title) ?? text(q.question);
    if (!prompt) continue;
    const options: Array<{ label: string; description?: string }> = [];
    if (Array.isArray(q.options)) {
      for (const opt of q.options) {
        if (typeof opt === "string") {
          const label = opt.trim();
          if (label) options.push({ label });
        } else {
          const rec = record(opt);
          const label = text(rec?.label);
          if (label) {
            const desc = text(rec?.description);
            options.push({ label, ...(desc ? { description: desc } : {}) });
          }
        }
      }
    }
    const header = text(q.header);
    valid.push({ prompt: prompt.trim(), ...(header ? { header } : {}), options });
  }
  if (!valid.length) return [];
  const uniquePrompts = deduplicateQuestionPrompts(valid.map((v) => v.prompt));
  return valid.map((item, i) => ({
    prompt: uniquePrompts[i]!,
    ...(item.header ? { header: item.header } : {}),
    options: item.options,
    allowOther: true,
    otherLabel: TYPE_HERE,
  }));
}

/** Formats user answers to an async question batch according to host locale (`zh`/`en`/`vi`). */
export function formatAsyncQuestionReply(
  pairs: ReadonlyArray<{ prompt: string; answers: string[] }>,
  locale = "en",
): string {
  const lang = locale.trim().toLowerCase();
  if (lang.startsWith("zh")) {
    const lines = pairs.map(({ prompt, answers }) => `- ${prompt}：${answers.join("、")}`);
    return `以下是我对上述问题的回复：\n${lines.join("\n")}`;
  }
  if (lang.startsWith("vi")) {
    const lines = pairs.map(({ prompt, answers }) => `- ${prompt}: ${answers.join(", ")}`);
    return `Đây là câu trả lời của tôi cho các câu hỏi trên:\n${lines.join("\n")}`;
  }
  const lines = pairs.map(({ prompt, answers }) => `- ${prompt}: ${answers.join(", ")}`);
  return `Here are my answers to your questions:\n${lines.join("\n")}`;
}

function validateStringFormat(raw: string, format: unknown): boolean {
  if (typeof format !== "string" || !format) return true;
  switch (format) {
    case "email":
      return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(raw);
    case "uri":
      return !/\s/.test(raw) && URL.canParse(raw);
    case "date": {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(raw)) return false;
      const parsed = new Date(`${raw}T00:00:00.000Z`);
      return !Number.isNaN(parsed.getTime()) && parsed.toISOString().startsWith(raw);
    }
    case "date-time": {
      if (!/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:\d{2})$/i.test(raw)) {
        return false;
      }
      return !Number.isNaN(Date.parse(raw));
    }
    default:
      return true;
  }
}

// BaoCode sends the displayed labels back. Keep the corresponding wire values
// separately, including legacy enumNames and titled MCP oneOf/anyOf options.
function choicesOf(schema: Params): Map<string, string | boolean> | undefined {
  const choices = new Map<string, string | boolean>();
  if (schema.type === "boolean") return new Map([["Yes", true], ["No", false]]);
  const variants = schema.oneOf ?? schema.anyOf ?? schema.enum;
  if (variants === undefined) return choices;
  if (!Array.isArray(variants) || !variants.length) return;
  for (const [i, option] of variants.entries()) {
    const value = text(option) ?? text(record(option)?.const);
    const label =
      text(record(option)?.title) ??
      (Array.isArray(schema.enumNames) ? text(schema.enumNames[i]) : undefined) ??
      value;
    if (!label || !value || choices.has(label)) return;
    choices.set(label, value);
  }
  return choices;
}

interface FormField {
  name: string;
  question: Question;
  // undefined omits an optional field, null cancels an invalid response.
  parse(picks: string[]): unknown;
}

function defaultLabelForChoices(
  choices: Map<string, string | boolean>,
  defaultVal: unknown,
): string | undefined {
  for (const [label, wire] of choices.entries()) {
    if (wire === defaultVal) return label;
  }
  return undefined;
}

function formField(name: string, schema: Params, required: boolean): FormField | undefined {
  // The host question UI is plain text and may retain answers. It cannot
  // safely collect credentials. A server can request an external URL instead.
  if (
    schema.writeOnly ||
    schema.isSecret ||
    schema.format === "password" ||
    /password|passphrase|secret|access[_ -]?token|api[_ -]?key|^token$/i.test(name)
  )
    return;
  const kind = schema.type;
  if (
    kind !== "boolean" &&
    kind !== "string" &&
    kind !== "number" &&
    kind !== "integer" &&
    kind !== "array"
  )
    return;
  const multiple = kind === "array";
  const choices = choicesOf(multiple ? record(schema.items) ?? {} : schema);
  if (!choices || (multiple && !choices.size) || (!required && choices.has(BLANK))) return;

  const hasDefault = schema.default !== undefined;
  const format = typeof schema.format === "string" && schema.format ? schema.format : undefined;
  let validDefault: unknown = undefined;
  let defaultDisplay: string | undefined;

  if (hasDefault) {
    if (kind === "boolean" && typeof schema.default === "boolean") {
      validDefault = schema.default;
      defaultDisplay = schema.default ? "Yes" : "No";
    } else if (kind === "string" && typeof schema.default === "string") {
      if (choices.size) {
        const lbl = defaultLabelForChoices(choices, schema.default);
        if (lbl) {
          validDefault = schema.default;
          defaultDisplay = lbl;
        }
      } else if (validateStringFormat(schema.default, format)) {
        validDefault = schema.default;
        defaultDisplay = schema.default;
      }
    } else if (
      (kind === "number" || kind === "integer") &&
      typeof schema.default === "number" &&
      Number.isFinite(schema.default) &&
      (kind !== "integer" || Number.isSafeInteger(schema.default))
    ) {
      validDefault = schema.default;
      defaultDisplay = String(schema.default);
    } else if (multiple && Array.isArray(schema.default)) {
      const labels = schema.default
        .map((v) => defaultLabelForChoices(choices, v))
        .filter((l): l is string => Boolean(l));
      if (labels.length === schema.default.length) {
        validDefault = schema.default;
        defaultDisplay = labels.join(", ");
      }
    }
  }

  const options = [...choices.keys()].map((label) => ({
    label,
    ...(defaultDisplay && label === defaultDisplay && !multiple ? { description: "Default" } : {}),
  }));
  if (!choices.size && defaultDisplay !== undefined) {
    options.push({ label: defaultDisplay, description: "Default" });
  }
  if (!required && choices.size) options.push({ label: BLANK });
  const title = text(schema.title) ?? name;
  const hints = [
    format ? `format: ${format}` : undefined,
    defaultDisplay !== undefined ? `default: ${defaultDisplay}` : undefined,
  ].filter(Boolean);
  const basePrompt = [name, text(schema.description) ?? title]
    .filter((s, i) => !i || s !== name)
    .join("\n");
  const prompt = hints.length ? `${basePrompt} (${hints.join(", ")})` : basePrompt;

  return {
    name,
    question: {
      header: required ? `${title} *` : title,
      prompt,
      options,
      allowMultiple: multiple,
      allowOther: !choices.size,
      ...(!choices.size ? { otherLabel: TYPE_HERE } : {}),
    },
    parse(picks) {
      const explicitBlank =
        picks.length === 1 && choices.size > 0 && !required && picks[0] === BLANK;
      if (explicitBlank) return undefined;

      const isEmptyInput =
        !picks.length ||
        (picks.length === 1 && !choices.size && (picks[0] === TYPE_HERE || !text(picks[0])));
      if (isEmptyInput) {
        if (validDefault !== undefined) return validDefault;
        return required ? null : undefined;
      }
      if (!multiple && picks.length !== 1) return null;
      if (choices.size) {
        if (picks.some((pick) => !choices.has(pick))) return null;
        if (!multiple) return choices.get(picks[0]);
        if (
          new Set(picks).size !== picks.length ||
          (typeof schema.minItems === "number" && picks.length < schema.minItems) ||
          (typeof schema.maxItems === "number" && picks.length > schema.maxItems)
        )
          return null;
        return picks.map((pick) => choices.get(pick));
      }
      const raw = picks[0].trim();
      if (kind === "string") {
        const length = [...raw].length;
        if (
          (typeof schema.minLength === "number" && length < schema.minLength) ||
          (typeof schema.maxLength === "number" && length > schema.maxLength) ||
          !validateStringFormat(raw, format)
        )
          return null;
        return raw;
      }
      if (!/^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(raw)) return null;
      const value = Number(raw);
      if (
        !Number.isFinite(value) ||
        (kind === "integer" && !Number.isSafeInteger(value)) ||
        (typeof schema.minimum === "number" && value < schema.minimum) ||
        (typeof schema.maximum === "number" && value > schema.maximum)
      )
        return null;
      return value;
    },
  };
}

function formReply(fields: FormField[], answer?: InteractionAnswer): Params {
  if (answer?.type !== "question" || answer.skipped) return CANCEL;
  const content: [string, unknown][] = [];
  for (const [i, field] of fields.entries()) {
    const value = field.parse(picksFor(answer, i));
    if (value === null) return CANCEL;
    if (value !== undefined) content.push([field.name, value]);
  }
  return { action: "accept", content: Object.fromEntries(content), _meta: null };
}

interface ParsedAmendmentOption {
  label: string;
  description: string;
  decision: CommandExecutionApprovalDecisionPayload;
}

function isValidExecPolicyAmendment(value: unknown): value is string[] {
  return (
    Array.isArray(value) &&
    value.length > 0 &&
    value.every((s) => typeof s === "string" && s.trim().length > 0)
  );
}

function isValidNetworkPolicyAmendment(
  value: unknown,
): value is { host: string; action: "allow" | "deny" } {
  const rec = record(value);
  return Boolean(
    rec &&
      text(rec.host) !== undefined &&
      (rec.action === "allow" || rec.action === "deny"),
  );
}

function parseProposedCommandAmendment(
  entry: unknown,
  params: Params,
): ParsedAmendmentOption | undefined {
  const rec = record(entry);
  if (!rec) return undefined;
  const execWrap = record(rec.acceptWithExecpolicyAmendment);
  if (execWrap) {
    const amendment = execWrap.execpolicy_amendment;
    const proposed = params.proposedExecpolicyAmendment;
    if (
      isValidExecPolicyAmendment(amendment) &&
      isValidExecPolicyAmendment(proposed) &&
      JSON.stringify(amendment) === JSON.stringify(proposed)
    ) {
      const ruleText = formatCommandArgv(amendment);
      return {
        label: `Allow and save rule: ${ruleText}`,
        description: "Run command and persist this execpolicy amendment",
        decision: { acceptWithExecpolicyAmendment: { execpolicy_amendment: [...amendment] } },
      };
    }
    return undefined;
  }
  const netWrap = record(rec.applyNetworkPolicyAmendment);
  if (netWrap) {
    const amendment = netWrap.network_policy_amendment;
    const proposedList = Array.isArray(params.proposedNetworkPolicyAmendments)
      ? params.proposedNetworkPolicyAmendments
      : [];
    if (isValidNetworkPolicyAmendment(amendment)) {
      const host = amendment.host.trim();
      const action = amendment.action;
      const matchesProposed = proposedList.some(
        (candidate) =>
          isValidNetworkPolicyAmendment(candidate) &&
          candidate.host.trim() === host &&
          candidate.action === action,
      );
      if (matchesProposed) {
        return {
          label: action === "allow" ? `Allow network host: ${host}` : `Deny network host: ${host}`,
          description: "Persist this network policy amendment",
          decision: {
            applyNetworkPolicyAmendment: {
              network_policy_amendment: { host, action },
            },
          },
        };
      }
    }
    return undefined;
  }
  return undefined;
}

function buildCommandAmendmentChoices(
  choices: readonly unknown[],
  params: Params,
): {
  options: Array<{ label: string; description: string }>;
  decisionByLabel: Map<string, CommandExecutionApprovalDecisionPayload>;
  amendments: ParsedAmendmentOption[];
} {
  const rawEntries: Array<{
    label: string;
    description: string;
    decision: CommandExecutionApprovalDecisionPayload;
  }> = [];
  const amendments: ParsedAmendmentOption[] = [];

  for (const entry of choices) {
    if (entry === "accept") {
      rawEntries.push({
        label: "Allow once",
        description: "Run this command once without changing saved policies",
        decision: "accept",
      });
    } else if (entry === "acceptForSession") {
      rawEntries.push({
        label: ALWAYS,
        description: "Allow similar commands for this session",
        decision: "acceptForSession",
      });
    } else if (entry === "decline") {
      rawEntries.push({
        label: "Decline",
        description: "Reject this command",
        decision: "decline",
      });
    } else if (entry === "cancel") {
      rawEntries.push({
        label: "Cancel",
        description: "Cancel this approval request",
        decision: "cancel",
      });
    } else {
      const parsed = parseProposedCommandAmendment(entry, params);
      if (parsed) {
        amendments.push(parsed);
        rawEntries.push(parsed);
      }
    }
  }

  const uniqueLabels = deduplicateQuestionPrompts(rawEntries.map((e) => e.label));
  const decisionByLabel = new Map<string, CommandExecutionApprovalDecisionPayload>();
  const options = rawEntries.map((e, i) => {
    const label = uniqueLabels[i]!;
    decisionByLabel.set(label, e.decision);
    return { label, description: e.description };
  });

  return { options, decisionByLabel, amendments };
}

function matchesOfferedDecision(
  offeredList: readonly unknown[] | undefined,
  decision: CommandExecutionApprovalDecisionPayload,
): boolean {
  if (!Array.isArray(offeredList)) {
    return typeof decision === "string";
  }
  if (typeof decision === "string") {
    return offeredList.includes(decision);
  }
  if ("acceptWithExecpolicyAmendment" in decision) {
    const wanted = decision.acceptWithExecpolicyAmendment?.execpolicy_amendment;
    if (wanted === undefined || wanted === null) return false;
    const wantedJson = JSON.stringify(wanted);
    return offeredList.some((entry) => {
      const rec = record(entry);
      const inner = record(rec?.acceptWithExecpolicyAmendment);
      return (
        inner?.execpolicy_amendment !== undefined &&
        JSON.stringify(inner.execpolicy_amendment) === wantedJson
      );
    });
  }
  if ("applyNetworkPolicyAmendment" in decision) {
    const wanted = decision.applyNetworkPolicyAmendment?.network_policy_amendment;
    if (wanted === undefined || wanted === null) return false;
    const wantedJson = JSON.stringify(wanted);
    return offeredList.some((entry) => {
      const rec = record(entry);
      const inner = record(rec?.applyNetworkPolicyAmendment);
      return (
        inner?.network_policy_amendment !== undefined &&
        JSON.stringify(inner.network_policy_amendment) === wantedJson
      );
    });
  }
  return false;
}

// A new process can reuse the same RPC ids. Late UI answers must never authorize
// a request from another process, or confuse numeric 1 with string "1".
let nextInteraction = 0;

export class CodexInteractions {
  private readonly pending = new Map<string, Pending>();
  private readonly byRpcKey = new Map<string, string>();
  private readonly asyncPending = new Map<string, AsyncPending>();
  private readonly patches = new Map<string, unknown[]>();
  private connectionGeneration: number;
  private readonly options: CodexInteractionsOptions;

  constructor(
    private readonly client: Pick<CodexClient, "respond" | "respondError">,
    private readonly emit: () => SessionEmitter,
    private readonly canGrantPermissions: () => boolean = () => true,
    private readonly openUrl?: (url: string) => Promise<boolean>,
    private readonly autoApproveMcp: () => boolean = () => false,
    options: CodexInteractionsOptions = {},
  ) {
    this.options = options;
    this.connectionGeneration = options.connectionGeneration ?? 1;
  }

  /** Updates the active connection generation so recycled RPC IDs cannot collide across reconnects. */
  setConnectionGeneration(generation: number): void {
    this.connectionGeneration = generation;
  }

  getConnectionGeneration(): number {
    return this.connectionGeneration;
  }

  /** Whether any sync RPC or async question interaction is currently awaiting the user. */
  get hasPending(): boolean {
    return this.pending.size > 0 || this.asyncPending.size > 0;
  }

  /** v2 approval requests refer to the proposed patch only by itemId. */
  trackChanges(itemId: string, changes: unknown): void {
    if (Array.isArray(changes)) this.patches.set(itemId, changes);
  }

  private displayServerName(server: string | undefined): string | undefined {
    if (!server) return undefined;
    return this.options.resolveMcpDisplayName?.(server) ?? server;
  }

  request(rpcId: RpcId, method: string, params: Params): void {
    const generation = this.connectionGeneration;
    const rpcKey = typedRpcKey(generation, rpcId);
    if (this.byRpcKey.has(rpcKey)) return;

    const ask = (
      prompt: Prompt,
      reply: Reply,
      extra?: Partial<
        Pick<
          Pending,
          | "url"
          | "isBlocking"
          | "isHumanCommand"
          | "requiresGrant"
          | "availableDecisions"
          | "deniedDecision"
          | "elicitationId"
        >
      >,
    ) => {
      const id = `${prompt.type}:${++nextInteraction}`;
      this.pending.set(id, {
        rpcId,
        rpcKey,
        generation,
        isBlocking: extra?.isBlocking ?? true,
        isHumanCommand: extra?.isHumanCommand,
        requiresGrant: extra?.requiresGrant,
        availableDecisions: extra?.availableDecisions,
        deniedDecision: extra?.deniedDecision,
        elicitationId: extra?.elicitationId,
        reply,
        url: extra?.url,
      });
      this.byRpcKey.set(rpcKey, id);
      this.emit().interactionRequested({ ...prompt, id });
    };

    const unsupported = () =>
      this.client.respondError(rpcId, -32601, `Unsupported server request: ${method}`);
    const invalid = () =>
      this.client.respondError(rpcId, -32602, `Invalid params for ${method}`);
    const reason = text(params.reason);
    const rawServer = text(params.serverName ?? params.server);
    const server = this.displayServerName(rawServer);

    if (method === "attestation/generate") {
      return this.client.respondError(
        rpcId,
        -32601,
        "Attestation generation is not supported by this client",
      );
    }

    if (method === "item/tool/requestUserInput" || method === "tool/requestUserInput") {
      if (!Array.isArray(params.questions) || !params.questions.length) return invalid();
      const rawQuestions: Params[] = [];
      const questions: Question[] = [];
      const ids: string[] = [];
      for (const entry of params.questions) {
        const q = record(entry);
        const id = text(q?.id);
        const prompt = text(q?.question);
        if (!q || !prompt || !id || ids.includes(id)) return invalid();
        if (q.isSecret) return unsupported();
        const options: Array<{ label: string; description?: string }> = [];
        for (const option of Array.isArray(q.options) ? q.options : []) {
          const optRec = record(option);
          const label = text(optRec?.label);
          if (!label) return invalid();
          options.push({ label, description: text(optRec?.description) });
        }
        rawQuestions.push(q);
        ids.push(id);
        questions.push({
          prompt,
          header: text(q.header),
          options,
          allowOther: q.isOther === true || !options.length,
          otherLabel: TYPE_HERE,
        });
      }

      // Strict 6-invariant MCP requestUserInput auto-approval (no substring matching on ids):
      // 1. autoApproveMcp() is true
      // 2. itemId + threadId + turnId match an active in-flight MCP tool call verified by session callback
      // 3. params.isBlocking === true
      // 4. single non-secret question
      // 5. isOther === false
      // 6. unique exact match for a server single-use Allow option
      const itemId = text(params.itemId);
      const reqThreadId = text(params.threadId);
      const reqTurnId = text(params.turnId);
      const itemMatchCtx: McpItemMatchContext | undefined =
        itemId !== undefined && reqThreadId !== undefined && reqTurnId !== undefined
          ? { itemId, threadId: reqThreadId, turnId: reqTurnId }
          : undefined;
      const matchesInFlightItem =
        itemMatchCtx !== undefined &&
        (this.options.isInFlightMcpItem
          ? this.options.isInFlightMcpItem(itemMatchCtx) === true
          : this.options.isInFlightMcpItemId?.(itemMatchCtx.itemId, itemMatchCtx) === true);
      if (
        this.autoApproveMcp() &&
        matchesInFlightItem &&
        params.isBlocking === true &&
        questions.length === 1 &&
        rawQuestions[0]?.isOther === false
      ) {
        const allowOptions = questions[0]!.options.filter((opt) =>
          MCP_SINGLE_ALLOW_LABELS.has(opt.label),
        );
        if (allowOptions.length === 1) {
          return this.client.respond(rpcId, {
            answers: { [ids[0]!]: { answers: [allowOptions[0]!.label] } },
          });
        }
      }

      const uniquePrompts = deduplicateQuestionPrompts(questions.map((q) => q.prompt));
      const dedupedQuestions = questions.map((q, i) => ({
        ...q,
        prompt: uniquePrompts[i]!,
      }));

      return ask(
        { type: "question", title: "Codex", questions: dedupedQuestions },
        (answer) => {
          const entries = ids.map((id, i) => {
            const q = dedupedQuestions[i]!;
            const answers = picksFor(answer, i).filter(
              (pick) =>
                q.options.some(({ label }) => pick === label) ||
                (q.allowOther && pick !== TYPE_HERE && !!text(pick)),
            );
            return [id, { answers }];
          });
          return {
            answers:
              answer?.type === "question" && !answer.skipped ? Object.fromEntries(entries) : {},
          };
        },
        { isBlocking: params.isBlocking !== false },
      );
    }

    if (method === "mcpServer/elicitation/request" || method === "mcpServer/elicitation") {
      if (params.mode === "openai/userVerification") {
        return this.client.respond(rpcId, CANCEL);
      }
      const meta = record(params._meta);
      const tool = text(
        meta?.tool_name ?? meta?.toolName ?? meta?.tool ?? params.tool ?? params.toolName,
      );
      const message = text(params.message) ?? reason;
      const isUrl = params.mode === "url";
      const toolName = isUrl
        ? "openUrl"
        : server
          ? `mcp__${server}__${tool ?? "elicitation"}`
          : "mcpToolCall";
      let url: string | undefined;
      let elicitationId: string | undefined;
      let preview: ApprovalPreview | undefined;
      if (isUrl) {
        const raw = text(params.url);
        if (!raw || !URL.canParse(raw)) return invalid();
        const parsed = new URL(raw);
        const host = parsed.hostname.toLowerCase();
        const allowedProtocol =
          parsed.protocol === "https:" ||
          (parsed.protocol === "http:" && LOOPBACK_HOSTS.has(host));
        if (!allowedProtocol || parsed.username || parsed.password) return invalid();
        url = parsed.href;
        elicitationId = text(params.elicitationId);
        preview = { type: "text", text: url };
      } else {
        if (
          params.mode &&
          !["form", "openai/form", "openaiForm"].includes(String(params.mode))
        ) {
          return unsupported();
        }
        const schema = record(params.requestedSchema);
        const props = record(schema?.properties);
        if (!props || schema?.type !== "object") return invalid();
        const fields: FormField[] = [];
        const required = Array.isArray(schema.required) ? schema.required : [];
        if (required.some((key) => typeof key !== "string" || !Object.hasOwn(props, key)))
          return invalid();
        for (const [key, value] of Object.entries(props)) {
          const field = formField(key, record(value) ?? {}, required.includes(key));
          if (!field) return unsupported();
          fields.push(field);
        }
        if (fields.length) {
          const questions = fields.map((field) => field.question);
          questions[0]!.prompt = [
            message,
            meta?.tool_params != null ? show(meta.tool_params) : undefined,
            questions[0]!.prompt,
          ]
            .filter(Boolean)
            .join("\n\n");
          return ask({ type: "question", title: server ?? "MCP", questions }, (answer) =>
            formReply(fields, answer),
          );
        }
        if (meta?.tool_params != null) preview = { type: "text", text: show(meta.tool_params) };
      }

      // Never auto-approve arbitrary empty-schema elicitations, idle requests, or requests
      // missing threadId / turnId / explicit environmentId / serverName.
      // Auto-approve ONLY when autoApproveMcp() is true AND Codex tagged it as
      // `codex_approval_kind === "mcp_tool_call"` AND it matches an active in-flight
      // MCP tool call on the exact same thread, turn, environment, server, and tool.
      const elicitationTurnId = text(params.turnId) ?? null;
      const elicitationThreadId = text(params.threadId) ?? null;
      const hasExplicitEnvId =
        Object.hasOwn(params, "environmentId") &&
        (params.environmentId === null || text(params.environmentId) !== undefined);
      const elicitationEnvId =
        params.environmentId === null ? null : (text(params.environmentId) ?? null);
      if (
        !isUrl &&
        this.autoApproveMcp() &&
        meta?.codex_approval_kind === "mcp_tool_call" &&
        elicitationThreadId !== null &&
        elicitationTurnId !== null &&
        hasExplicitEnvId &&
        rawServer !== undefined &&
        this.options.isInFlightMcpElicitation?.({
          threadId: elicitationThreadId,
          turnId: elicitationTurnId,
          serverName: rawServer,
          environmentId: elicitationEnvId,
          hasEnvironmentId: true,
          toolName: tool,
          itemId: text(meta?.item_id ?? meta?.itemId ?? params.itemId),
        }) === true
      ) {
        return this.client.respond(rpcId, { action: "accept", content: {}, _meta: null });
      }

      const title = isUrl
        ? `Open URL from ${server ?? "MCP"}`
        : server && tool
          ? `Allow MCP tool ${server}/${tool}`
          : server
            ? `Allow MCP request from ${server}`
            : "Allow MCP request";
      const responseMeta = isUrl && elicitationId ? { elicitationId } : null;
      return ask(
        { type: "approval", title, toolName, reason: message, preview },
        (answer) => {
          if (!answer) return { action: "cancel", content: null, _meta: responseMeta };
          return {
            action: approved(answer) ? "accept" : "decline",
            content: approved(answer) && !isUrl ? {} : null,
            _meta: responseMeta,
          };
        },
        { url, elicitationId },
      );
    }

    if (method === "item/permissions/requestApproval") {
      const requested = record(params.permissions);
      if (!requested) return invalid();
      const permissions = Object.fromEntries(
        Object.entries(requested).filter(
          ([key, value]) => (key === "network" || key === "fileSystem") && record(value),
        ),
      );
      const deny = { permissions: {}, scope: "turn" };
      if (!Object.keys(permissions).length || !this.canGrantPermissions()) {
        return this.client.respond(rpcId, deny);
      }
      return ask(
        {
          type: "approval",
          title: "Grant additional permissions",
          toolName: "permissions",
          reason,
          preview: { type: "text", text: show({ cwd: params.cwd, ...permissions }) },
          alwaysAllowLabel: ALWAYS,
        },
        (answer) =>
          approved(answer) && this.canGrantPermissions()
            ? { permissions, scope: sessionGrant(answer) ? "session" : "turn" }
            : deny,
      );
    }

    const legacy = method === "execCommandApproval" || method === "applyPatchApproval";
    let title: string;
    let toolName: string;
    let preview: ApprovalPreview | undefined;
    let requiresGrant = false;
    let isMcpApproval = false;
    let isHumanCommand = false;

    if (method === "item/commandExecution/requestApproval" || method === "execCommandApproval") {
      isHumanCommand =
        method === "item/commandExecution/requestApproval" && params.kind === "humanCommand";
      title = isHumanCommand
        ? "Confirm command (human approval required)"
        : params.kind === "writeStdin"
          ? "Send terminal input"
          : "Run command";
      toolName = "commandExecution";
      requiresGrant = true;
      const description = [
        text(params.cwd),
        formatCommandActionsSummary(params.commandActions),
        params.networkApprovalContext && show(params.networkApprovalContext),
        params.additionalPermissions && show(params.additionalPermissions),
        ...formatProposedAmendments(params),
      ]
        .filter(Boolean)
        .join("\n");
      const commandText = Array.isArray(params.command)
        ? formatCommandArgv(params.command)
        : params.command != null
          ? show(params.command)
          : undefined;
      if (commandText !== undefined) {
        preview = {
          type: "command",
          command: commandText,
          description: description || undefined,
        };
      } else if (description) {
        preview = { type: "text", text: description };
      }
    } else if (method === "item/fileChange/requestApproval" || method === "applyPatchApproval") {
      title = "Apply changes";
      toolName = "fileChange";
      requiresGrant = true;
      preview = filePreview(params, params.changes ?? this.patches.get(String(params.itemId)));
    } else if (method === "item/mcpToolCall/requestApproval") {
      isMcpApproval = true;
      const tool = text(params.tool ?? params.toolName);
      title = server && tool ? `Run MCP tool ${server}/${tool}` : "Run MCP tool";
      toolName = server ? `mcp__${server}__${tool ?? "tool"}` : "mcpToolCall";
      if (params.arguments != null) preview = { type: "text", text: show(params.arguments) };
    } else {
      return unsupported();
    }

    const choices = Array.isArray(params.availableDecisions) ? params.availableDecisions : undefined;
    const offered = (decision: string) => !choices || choices.includes(decision);
    const denied = { decision: legacy ? "abort" : offered("decline") ? "decline" : "cancel" };
    const isModernCommand = method === "item/commandExecution/requestApproval";
    const amendmentUi =
      isModernCommand && !isHumanCommand && choices
        ? buildCommandAmendmentChoices(choices, params)
        : undefined;
    const proposedAmendments = amendmentUi?.amendments ?? [];
    const hasProposedAmendment = proposedAmendments.length > 0;

    if (
      (!offered("accept") && !hasProposedAmendment) ||
      (requiresGrant && !this.canGrantPermissions())
    ) {
      return this.client.respond(rpcId, denied);
    }
    if (isMcpApproval && this.autoApproveMcp()) {
      return this.client.respond(rpcId, { decision: "accept" });
    }

    // Standard `ApprovalRequest` path for a single explicit proposed policy amendment
    // when `"acceptForSession"` is NOT offered: display the exact rule verbatim in
    // `alwaysAllowLabel` (and `preview.description`) so standard `session/answer`
    // `{ type: "approval", decision: "allowAlways" }` unambiguously authorizes only that displayed rule.
    const singleDisplayedAmendment =
      !isHumanCommand &&
      !offered("acceptForSession") &&
      offered("accept") &&
      proposedAmendments.length === 1
        ? proposedAmendments[0]
        : undefined;

    // Multi-choice fallback: when both `"acceptForSession"` and proposed amendment(s) are offered,
    // or multiple proposed amendments are offered, or `"accept"` is absent, expose every offered
    // decision as explicit clickable choices in a `QuestionRequest` via standard `session/answer`.
    if (hasProposedAmendment && !singleDisplayedAmendment && amendmentUi) {
      const promptLines = [
        reason,
        preview?.type === "command"
          ? [preview.command, preview.description].filter(Boolean).join("\n")
          : preview?.type === "text"
            ? preview.text
            : undefined,
      ].filter(Boolean);
      const questionPrompt = promptLines.join("\n\n") || title;
      return ask(
        {
          type: "question",
          title,
          questions: [
            {
              header: title,
              prompt: questionPrompt,
              options: amendmentUi.options,
              allowMultiple: false,
              allowOther: false,
            },
          ],
        },
        (answer) => {
          if (!answer || (requiresGrant && !this.canGrantPermissions())) return denied;
          if (answer.type === "question") {
            if (answer.skipped) return denied;
            const picks = picksFor(answer, 0);
            if (picks.length !== 1) return denied;
            const chosen = amendmentUi.decisionByLabel.get(picks[0]!);
            return chosen !== undefined ? { decision: chosen } : denied;
          }
          if (approved(answer)) {
            if (sessionGrant(answer)) {
              return offered("acceptForSession") ? { decision: "acceptForSession" } : denied;
            }
            return offered("accept") ? { decision: "accept" } : denied;
          }
          return denied;
        },
        {
          isHumanCommand,
          requiresGrant,
          availableDecisions: choices,
          deniedDecision: denied,
        },
      );
    }

    // Never offer persistent session or policy grants on `humanCommand`.
    // Never infer un-displayed execpolicy or network policy amendments from generic `allowAlways`.
    const alwaysAllowLabel = isHumanCommand
      ? undefined
      : offered("acceptForSession")
        ? ALWAYS
        : singleDisplayedAmendment?.label;
    return ask(
      {
        type: "approval",
        title,
        toolName,
        reason,
        preview,
        ...(alwaysAllowLabel ? { alwaysAllowLabel } : {}),
      },
      (answer) => {
        if (!approved(answer) || (requiresGrant && !this.canGrantPermissions())) return denied;
        if (sessionGrant(answer)) {
          if (isHumanCommand) return denied;
          if (offered("acceptForSession")) {
            return { decision: legacy ? "approved_for_session" : "acceptForSession" };
          }
          if (singleDisplayedAmendment) {
            return { decision: singleDisplayedAmendment.decision };
          }
          return denied;
        }
        return { decision: legacy ? "approved" : "accept" };
      },
      {
        isHumanCommand,
        requiresGrant,
        availableDecisions: choices,
        deniedDecision: denied,
      },
    );
  }

  /**
   * Explicitly answers a pending command approval with a concrete protocol decision
   * (including object-form policy amendments when explicitly chosen and offered by the server).
   * Enforces one-time-only decisions for `humanCommand` and rejects unoffered amendments.
   */
  answerWithCommandDecision(
    requestId: string,
    decision: CommandExecutionApprovalDecisionPayload,
  ): boolean {
    const pending = this.pending.get(requestId);
    if (!pending) return false;
    this.pending.delete(requestId);
    if (this.byRpcKey.get(pending.rpcKey) === requestId) {
      this.byRpcKey.delete(pending.rpcKey);
    }
    if (pending.generation !== this.connectionGeneration) {
      this.emit().interactionResolved(requestId);
      return false;
    }

    const denied = pending.deniedDecision ?? { decision: "decline" };
    const isOneTime = decision === "accept" || decision === "decline" || decision === "cancel";
    if (pending.isHumanCommand && !isOneTime) {
      this.client.respond(pending.rpcId, denied);
      this.emit().interactionResolved(requestId);
      return false;
    }
    if (
      decision !== "decline" &&
      decision !== "cancel" &&
      pending.requiresGrant &&
      !this.canGrantPermissions()
    ) {
      this.client.respond(pending.rpcId, denied);
      this.emit().interactionResolved(requestId);
      return false;
    }
    if (!matchesOfferedDecision(pending.availableDecisions, decision)) {
      this.client.respond(pending.rpcId, denied);
      this.emit().interactionResolved(requestId);
      return false;
    }
    this.client.respond(pending.rpcId, { decision });
    this.emit().interactionResolved(requestId);
    return true;
  }

  /**
   * Suspends within the host turn to present an async `request_user_input_async` batch,
   * deduplicating duplicate prompts, consuming idempotently, and formatting the reply by locale.
   */
  promptAsyncQuestions(
    key: string,
    rawQuestions: unknown,
    locale = "en",
    signal?: AbortSignal,
  ): Promise<AsyncQuestionBatchResult> {
    if (signal?.aborted) {
      return Promise.resolve({ text: null, skipped: true });
    }
    const questions = normalizeAsyncQuestions(rawQuestions);
    if (!questions.length) {
      return Promise.resolve({ text: null, skipped: true });
    }
    const requestId = key.startsWith("asyncq:") ? key : `asyncq:${key}`;
    // Cancel any existing async card with the same key before replacing it.
    if (this.asyncPending.has(requestId)) {
      this.resolveAsyncEntry(requestId, { text: null, skipped: true });
    }

    return new Promise<AsyncQuestionBatchResult>((resolve) => {
      const onAbort = () => {
        this.resolveAsyncEntry(requestId, { text: null, skipped: true });
      };
      let cleanupAbort: (() => void) | undefined;
      if (signal) {
        signal.addEventListener("abort", onAbort, { once: true });
        cleanupAbort = () => signal.removeEventListener("abort", onAbort);
      }
      this.asyncPending.set(requestId, {
        questions,
        locale,
        cleanupAbort,
        resolve,
      });
      this.emit().interactionRequested({
        id: requestId,
        type: "question",
        title: "Codex",
        questions,
      });
    });
  }

  /** Alias matching the design spec helper name. */
  requestAsyncQuestionBatch(
    key: string,
    rawQuestions: unknown,
    locale = "en",
    signal?: AbortSignal,
  ): Promise<AsyncQuestionBatchResult> {
    return this.promptAsyncQuestions(key, rawQuestions, locale, signal);
  }

  private resolveAsyncEntry(requestId: string, result: AsyncQuestionBatchResult): void {
    const entry = this.asyncPending.get(requestId);
    if (!entry) return;
    if (!this.asyncPending.delete(requestId)) return;
    entry.cleanupAbort?.();
    this.emit().interactionResolved(requestId);
    entry.resolve(result);
  }

  async answer(requestId: string, answer?: InteractionAnswer): Promise<void> {
    const asyncEntry = this.asyncPending.get(requestId);
    if (asyncEntry) {
      if (!answer || answer.type !== "question" || answer.skipped) {
        this.resolveAsyncEntry(requestId, { text: null, skipped: true });
        return;
      }
      const pairs: Array<{ prompt: string; answers: string[] }> = [];
      for (const [i, q] of asyncEntry.questions.entries()) {
        const answers = picksFor(answer, i).filter(
          (pick) =>
            q.options.some(({ label }) => pick === label) ||
            (q.allowOther && pick !== TYPE_HERE && pick !== q.otherLabel && !!text(pick)),
        );
        if (answers.length > 0) {
          pairs.push({ prompt: q.prompt, answers });
        }
      }
      if (!pairs.length) {
        this.resolveAsyncEntry(requestId, { text: null, skipped: true });
        return;
      }
      this.resolveAsyncEntry(requestId, {
        text: formatAsyncQuestionReply(pairs, asyncEntry.locale),
        skipped: false,
      });
      return;
    }

    const pending = this.pending.get(requestId);
    if (!pending) return;
    if (pending.generation !== this.connectionGeneration) {
      this.pending.delete(requestId);
      if (this.byRpcKey.get(pending.rpcKey) === requestId) {
        this.byRpcKey.delete(pending.rpcKey);
      }
      this.emit().interactionResolved(requestId);
      return;
    }
    if (pending.url && approved(answer)) {
      if (pending.opening) return;
      pending.opening = true;
      try {
        if (!(await this.openUrl?.(pending.url))) answer = undefined;
      } catch {
        answer = undefined;
      }
    }
    // Cancellation or a server-side resolution can race the URL callback.
    if (!this.pending.delete(requestId)) return;
    if (this.byRpcKey.get(pending.rpcKey) === requestId) {
      this.byRpcKey.delete(pending.rpcKey);
    }
    if (pending.generation === this.connectionGeneration) {
      this.client.respond(pending.rpcId, pending.reply(answer));
    }
    this.emit().interactionResolved(requestId);
  }

  /** Marks a server RPC resolved for the specified (or current) connection generation. */
  resolved(rpcId: RpcId, generation = this.connectionGeneration): void {
    const rpcKey = typedRpcKey(generation, rpcId);
    const id = this.byRpcKey.get(rpcKey);
    if (!id) return;
    this.byRpcKey.delete(rpcKey);
    if (!this.pending.delete(id)) return;
    this.emit().interactionResolved(id);
  }

  /** Alias for `resolved(rpcId, generation)`. */
  resolve(rpcId: RpcId, generation = this.connectionGeneration): void {
    this.resolved(rpcId, generation);
  }

  cancelAsyncQuestions(): void {
    for (const id of [...this.asyncPending.keys()]) {
      this.resolveAsyncEntry(id, { text: null, skipped: true });
    }
  }

  cancel(): void {
    this.clear();
  }

  clear(): void {
    this.patches.clear();
    this.cancelAsyncQuestions();
    for (const id of [...this.pending.keys()]) void this.answer(id);
  }
}
