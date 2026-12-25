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
interface Pending {
  rpcId: RpcId;
  reply: Reply;
  url?: string;
  opening?: boolean;
}

const ALWAYS = "Approve for this session";
const TYPE_HERE = "Type here";
const BLANK = "Leave blank";
const CANCEL = { action: "cancel", content: null, _meta: null };

function record(value: unknown): Params | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as Params : undefined;
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value : undefined;
}

function show(value: unknown): string {
  return typeof value === "string" ? value : JSON.stringify(value, null, 2);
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
        type: "diff", path,
        lines: diff.replace(/\r?\n$/, "").split(/\r?\n/).map((line, index) => ({
          type, lineNumber: index + 1, text: line,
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
  ].filter(Boolean).join("\n");
  return details ? { type: "text", text: details } : undefined;
}

function approved(answer?: InteractionAnswer): boolean {
  return answer?.type === "approval" &&
    (answer.decision === "allowOnce" || answer.decision === "allowAlways");
}

function sessionGrant(answer?: InteractionAnswer): boolean {
  return answer?.type === "approval" && answer.decision === "allowAlways";
}

function picksFor(answer: InteractionAnswer | undefined, index: number): string[] {
  if (answer?.type !== "question" || answer.skipped) return [];
  const picks = answer.picks?.[index];
  return Array.isArray(picks) && picks.every((s) => typeof s === "string") ? picks : [];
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
    const label = text(record(option)?.title) ??
      (Array.isArray(schema.enumNames) ? text(schema.enumNames[i]) : undefined) ?? value;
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

function formField(name: string, schema: Params, required: boolean): FormField | undefined {
  // The host question UI is plain text and may retain answers. It cannot
  // safely collect credentials. A server can request an external URL instead.
  if (schema.writeOnly || schema.isSecret || schema.format === "password" ||
      /password|passphrase|secret|access[_ -]?token|api[_ -]?key|^token$/i.test(name)) return;
  const kind = schema.type;
  if (kind !== "boolean" && kind !== "string" && kind !== "number" &&
      kind !== "integer" && kind !== "array") return;
  const multiple = kind === "array";
  const choices = choicesOf(multiple ? record(schema.items) ?? {} : schema);
  if (!choices || (multiple && !choices.size) || (!required && choices.has(BLANK))) return;
  const options = [...choices.keys()].map((label) => ({ label }));
  if (!required && choices.size) options.push({ label: BLANK });
  const title = text(schema.title) ?? name;
  return {
    name,
    question: {
      header: required ? `${title} *` : title,
      prompt: [name, text(schema.description) ?? title].filter((s, i) => !i || s !== name).join("\n"),
      options,
      allowMultiple: multiple,
      allowOther: !choices.size,
      ...(!choices.size ? { otherLabel: TYPE_HERE } : {}),
    },
    parse(picks) {
      if (!picks.length || (picks.length === 1 &&
          (choices.size ? !required && picks[0] === BLANK : picks[0] === TYPE_HERE || !text(picks[0])))) {
        return required ? null : undefined;
      }
      if (!multiple && picks.length !== 1) return null;
      if (choices.size) {
        if (picks.some((pick) => !choices.has(pick))) return null;
        if (!multiple) return choices.get(picks[0]);
        if (new Set(picks).size !== picks.length ||
            (typeof schema.minItems === "number" && picks.length < schema.minItems) ||
            (typeof schema.maxItems === "number" && picks.length > schema.maxItems)) return null;
        return picks.map((pick) => choices.get(pick));
      }
      const raw = picks[0].trim();
      if (kind === "string") {
        const length = [...raw].length;
        if ((typeof schema.minLength === "number" && length < schema.minLength) ||
            (typeof schema.maxLength === "number" && length > schema.maxLength)) return null;
        return raw;
      }
      if (!/^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(raw)) return null;
      const value = Number(raw);
      if (!Number.isFinite(value) || (kind === "integer" && !Number.isSafeInteger(value)) ||
          (typeof schema.minimum === "number" && value < schema.minimum) ||
          (typeof schema.maximum === "number" && value > schema.maximum)) return null;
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

// A new process can reuse the same RPC ids. Late UI answers must never authorize
// a request from another process, or confuse numeric 1 with string "1".
let nextInteraction = 0;

export class CodexInteractions {
  private readonly pending = new Map<string, Pending>();
  private readonly patches = new Map<string, unknown[]>();

  constructor(
    private readonly client: Pick<CodexClient, "respond" | "respondError">,
    private readonly emit: () => SessionEmitter,
    private readonly canGrantPermissions: () => boolean = () => true,
    private readonly openUrl?: (url: string) => Promise<boolean>,
    private readonly autoApproveMcp: () => boolean = () => false,
  ) {}

  /** Whether any approval or question interaction is currently awaiting the user. */
  get hasPending(): boolean {
    return this.pending.size > 0;
  }

  /** v2 approval requests refer to the proposed patch only by itemId. */
  trackChanges(itemId: string, changes: unknown): void {
    if (Array.isArray(changes)) this.patches.set(itemId, changes);
  }

  request(rpcId: RpcId, method: string, params: Params): void {
    for (const pending of this.pending.values()) {
      if (pending.rpcId === rpcId) return;
    }
    const ask = (prompt: Prompt, reply: Reply, url?: string) => {
      const id = `${prompt.type}:${++nextInteraction}`;
      this.pending.set(id, { rpcId, reply, url });
      this.emit().interactionRequested({ ...prompt, id });
    };
    const unsupported = () => this.client.respondError(
      rpcId, -32601, `Unsupported server request: ${method}`,
    );
    const invalid = () => this.client.respondError(rpcId, -32602, `Invalid params for ${method}`);
    const reason = text(params.reason);
    const server = text(params.serverName ?? params.server);

    if (method === "item/tool/requestUserInput" || method === "tool/requestUserInput") {
      if (!Array.isArray(params.questions) || !params.questions.length) return invalid();
      const questions: Question[] = [];
      const ids: string[] = [];
      for (const entry of params.questions) {
        const q = record(entry);
        const id = text(q?.id);
        const prompt = text(q?.question);
        if (!q || !prompt || !id || ids.includes(id)) return invalid();
        if (q.isSecret) return unsupported();
        const options = [];
        for (const option of Array.isArray(q.options) ? q.options : []) {
          const label = text(record(option)?.label);
          if (!label) return invalid();
          options.push({ label, description: text(option.description) });
        }
        ids.push(id);
        questions.push({
          prompt, header: text(q.header), options,
          allowOther: q.isOther === true || !options.length,
          otherLabel: TYPE_HERE,
        });
      }
      return ask({ type: "question", title: "Codex", questions }, (answer) => {
        const entries = ids.map((id, i) => {
          const q = questions[i];
          const answers = picksFor(answer, i).filter((pick) =>
            q.options.some(({ label }) => pick === label) ||
            (q.allowOther && pick !== TYPE_HERE && !!text(pick)));
          return [id, { answers }];
        });
        return { answers: answer?.type === "question" && !answer.skipped ? Object.fromEntries(entries) : {} };
      });
    }

    if (method === "mcpServer/elicitation/request" || method === "mcpServer/elicitation") {
      const meta = record(params._meta);
      const tool = text(meta?.tool_name ?? meta?.toolName ?? meta?.tool ?? params.tool ?? params.toolName);
      const message = text(params.message) ?? reason;
      const isUrl = params.mode === "url";
      const toolName = isUrl ? "openUrl" : server ? `mcp__${server}__${tool ?? "elicitation"}` : "mcpToolCall";
      let url: string | undefined;
      let preview: ApprovalPreview | undefined;
      if (isUrl) {
        const raw = text(params.url);
        if (!raw || !URL.canParse(raw)) return invalid();
        const parsed = new URL(raw);
        if (parsed.protocol !== "https:" || parsed.username || parsed.password) return invalid();
        url = parsed.href;
        preview = { type: "text", text: url };
      } else {
        if (params.mode && !["form", "openai/form", "openaiForm"].includes(String(params.mode))) {
          return unsupported();
        }
        const schema = record(params.requestedSchema);
        const props = record(schema?.properties);
        if (!props || schema?.type !== "object") return invalid();
        const fields: FormField[] = [];
        const required = Array.isArray(schema.required) ? schema.required : [];
        if (required.some((key) => typeof key !== "string" || !Object.hasOwn(props, key))) return invalid();
        for (const [key, value] of Object.entries(props)) {
          const field = formField(key, record(value) ?? {}, required.includes(key));
          if (!field) return unsupported();
          fields.push(field);
        }
        if (fields.length) {
          const questions = fields.map((field) => field.question);
          questions[0].prompt = [
            message, meta?.tool_params != null ? show(meta.tool_params) : undefined, questions[0].prompt,
          ].filter(Boolean).join("\n\n");
          return ask({ type: "question", title: server ?? "MCP", questions },
            (answer) => formReply(fields, answer));
        }
        if (meta?.tool_params != null) preview = { type: "text", text: show(meta.tool_params) };
      }
      if (!isUrl && this.autoApproveMcp()) {
        return this.client.respond(rpcId, { action: "accept", content: {}, _meta: null });
      }
      const title = isUrl ? `Open URL from ${server ?? "MCP"}` :
        server && tool ? `Allow MCP tool ${server}/${tool}` :
        server ? `Allow MCP request from ${server}` : "Allow MCP request";
      return ask({ type: "approval", title, toolName, reason: message, preview }, (answer) => {
        if (!answer) return CANCEL;
        return {
          action: approved(answer) ? "accept" : "decline",
          content: approved(answer) && !isUrl ? {} : null,
          _meta: null,
        };
      }, url);
    }

    if (method === "item/permissions/requestApproval") {
      const requested = record(params.permissions);
      if (!requested) return invalid();
      const permissions = Object.fromEntries(Object.entries(requested).filter(
        ([key, value]) => (key === "network" || key === "fileSystem") && record(value),
      ));
      const deny = { permissions: {}, scope: "turn" };
      if (!Object.keys(permissions).length || !this.canGrantPermissions()) {
        return this.client.respond(rpcId, deny);
      }
      return ask({
        type: "approval", title: "Grant additional permissions", toolName: "permissions", reason,
        preview: { type: "text", text: show({ cwd: params.cwd, ...permissions }) },
        alwaysAllowLabel: ALWAYS,
      }, (answer) => approved(answer) && this.canGrantPermissions()
        ? { permissions, scope: sessionGrant(answer) ? "session" : "turn" } : deny);
    }

    const legacy = method === "execCommandApproval" || method === "applyPatchApproval";
    let title: string;
    let toolName: string;
    let preview: ApprovalPreview | undefined;
    let requiresGrant = false;
    let isMcpApproval = false;
    if (method === "item/commandExecution/requestApproval" || method === "execCommandApproval") {
      title = params.kind === "writeStdin" ? "Send terminal input" : "Run command";
      toolName = "commandExecution";
      requiresGrant = true;
      const description = [
        text(params.cwd),
        params.networkApprovalContext && show(params.networkApprovalContext),
        params.additionalPermissions && show(params.additionalPermissions),
      ].filter(Boolean).join("\n");
      if (params.command != null) {
        preview = { type: "command", command: show(params.command), description: description || undefined };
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
    const choices = params.availableDecisions;
    const offered = (decision: string) => !Array.isArray(choices) || choices.includes(decision);
    const denied = { decision: legacy ? "abort" : offered("decline") ? "decline" : "cancel" };
    if (!offered("accept") || (requiresGrant && !this.canGrantPermissions())) {
      return this.client.respond(rpcId, denied);
    }
    if (isMcpApproval && this.autoApproveMcp()) {
      return this.client.respond(rpcId, { decision: "accept" });
    }
    return ask({
      type: "approval", title, toolName, reason, preview,
      ...(offered("acceptForSession") ? { alwaysAllowLabel: ALWAYS } : {}),
    }, (answer) => {
      if (!approved(answer) || (requiresGrant && !this.canGrantPermissions())) return denied;
      if (sessionGrant(answer)) {
        if (!offered("acceptForSession")) return denied;
        return { decision: legacy ? "approved_for_session" : "acceptForSession" };
      }
      return { decision: legacy ? "approved" : "accept" };
    });
  }

  async answer(requestId: string, answer?: InteractionAnswer): Promise<void> {
    const pending = this.pending.get(requestId);
    if (!pending) return;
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
    this.client.respond(pending.rpcId, pending.reply(answer));
    this.emit().interactionResolved(requestId);
  }

  resolved(rpcId: RpcId): void {
    for (const [id, pending] of this.pending) {
      if (pending.rpcId !== rpcId) continue;
      this.pending.delete(id);
      this.emit().interactionResolved(id);
      return;
    }
  }

  clear(): void {
    this.patches.clear();
    for (const id of [...this.pending.keys()]) void this.answer(id);
  }
}
