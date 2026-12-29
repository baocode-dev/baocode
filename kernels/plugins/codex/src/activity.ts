import type {
  AgentItem,
  CommandStatus,
  ImageAttachment,
  KernelTask,
  SessionEmitter,
  ToolCallItem,
} from "@baocode/kernel-sdk";

import {
  allocateSwarmSeq,
  assignUniqueWorkerName,
  snapshot,
  type SwarmMessagePayload,
  type Worker,
} from "./swarm.ts";
import { visibleMessage } from "./items.ts";

type RecordValue = Record<string, unknown>;
type Tool = Omit<ToolCallItem, "t">;

export interface ThreadImageReadRequest {
  threadId: string;
  turnId: string;
  itemId: string;
  index: number;
}

export type ReadThreadImageFn = (
  params: ThreadImageReadRequest,
) => Promise<{ url?: string; result?: string } | null | undefined>;

function record(value: unknown): RecordValue | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as RecordValue)
    : undefined;
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value : undefined;
}

function list(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function short(value: string): string {
  return value.length > 30_000 ? value.slice(0, 30_000) + "…" : value;
}

function webTool(item: RecordValue): Tool {
  const action = record(item.action);
  const pattern = text(action?.pattern);
  const url = text(action?.url);
  const fetch = action?.type === "openPage" || action?.type === "findInPage";
  const queries = list(action?.queries).map(text).filter(Boolean);
  const query = text(action?.query) ?? (queries.join(", ") || text(item.query) || "");
  // The desktop and phone both read site icons from a Results: [...] line.
  const results = list(item.results);
  return {
    kind: "web",
    tool: fetch ? "WebFetch" : "WebSearch",
    target: fetch ? (url ?? query) : query,
    input: fetch ? { url: url ?? query, ...(pattern ? { prompt: pattern } : {}) } : { query },
    ...(pattern ? { detail: pattern } : {}),
    ...(results.length ? { output: short(`Results: ${JSON.stringify(results)}`) } : {}),
  };
}

/** Only inline image data travels over the wire. Never fetch URLs or open files here. */
function inlineImage(value: unknown, raw = false): ImageAttachment[] {
  if (typeof value !== "string" || !value) return [];
  const header = /^data:(image\/(?:png|jpeg|gif|webp));base64,/i.exec(value);
  if (!header && !raw) return [];
  const data = value.slice(header?.[0].length ?? 0);
  if (!data || data.length % 4 === 1 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data)) return [];
  const mediaType =
    header?.[1] ??
    (data.startsWith("/9j/")
      ? "image/jpeg"
      : data.startsWith("UklGR")
        ? "image/webp"
        : data.startsWith("R0lGOD")
          ? "image/gif"
          : "image/png");
  return [{ data, mediaType }];
}

function otherTool(item: RecordValue): Tool | undefined {
  switch (item.type) {
    case "webSearch":
      return webTool(item);
    case "imageView": {
      const path = text(item.path) ?? "";
      return { kind: "read", tool: "Read", target: path, path, input: { file_path: path } };
    }
    case "imageGeneration": {
      const prompt = text(item.revisedPrompt) ?? "";
      const file = text(item.savedPath);
      return {
        kind: "image",
        target: prompt,
        tool: "mcp__baocode__generate_image",
        input: { prompt, ...(file ? { path: file } : {}) },
        images: inlineImage(item.result, true),
        ...(file ? { imageFiles: [file] } : {}),
        output: text(record(item.failure)?.type) ?? file ?? text(item.fileId),
      };
    }
    case "dynamicToolCall":
    case "functionCallOutput": {
      const name = [text(item.namespace), text(item.tool ?? item.name)].filter(Boolean).join(".");
      const output = item.contentItems ?? item.output;
      const parts = list(output).map(record);
      const lines = parts.flatMap((part) =>
        (part?.type === "inputText" || part?.type === "input_text") && typeof part.text === "string"
          ? [part.text]
          : [],
      );
      return {
        kind: "other",
        target: name,
        tool: name || "CodexTool",
        input: record(item.arguments),
        output: short(text(output) ?? lines.join("\n")),
        images: parts.flatMap((part) => inlineImage(part?.imageUrl ?? part?.image_url)),
      };
    }
    case "sleep": {
      const ms = typeof item.durationMs === "number" ? item.durationMs : 0;
      return { kind: "other", tool: "Sleep", target: `${ms} ms`, input: { durationMs: ms } };
    }
  }
}

function agentStatus(status: unknown): CommandStatus {
  switch (status) {
    case "completed":
      return "succeeded";
    case "failed":
    case "interrupted":
    case "errored":
    case "shutdown":
    case "notFound":
      return "failed";
    default:
      return "running";
  }
}

interface AgentRun {
  id: string;
  childId: string;
  nickname?: string;
  card: AgentItem;
  launchId?: string;
  turnId?: string;
  message?: string;
}

/**
 * Projects Codex-specific items onto the generic SDK. The Dart transport creates
 * a Claude tool_use only once per id, so each new plan and each follow-up run
 * needs a fresh id. Child threads are published consistently via swarm snapshots
 * with strictly monotonic board sequence numbers.
 */
export class CodexActivity {
  private sequence = 0;
  private epoch = 0;
  private previousPlan?: string;
  private readonly runs = new Map<string, AgentRun>();
  private readonly workerNicknames = new Map<string, string>();
  private readonly workerPostSeqs = new Map<string, { text: string; seq: number }>();
  private readonly openTools = new Map<string, Tool>();
  private readonly deferred = new Map<string, AgentRun>();
  private readonly streamingItems = new Set<string>();

  constructor(
    private readonly emit: () => SessionEmitter,
    private readonly mainThread: () => string | null = () => null,
    private readonly publishTasks: (tasks: KernelTask[]) => void = (tasks) =>
      this.emit().tasks(tasks),
    private readonly readThreadImage?: ReadThreadImageFn,
  ) {}

  notification(method: string, params: RecordValue): boolean {
    const main = this.mainThread();
    if (method === "thread/started") {
      const thread = record(params.thread);
      const spawned = record(record(record(thread?.source)?.subAgent)?.thread_spawn);
      const parent = text(thread?.parentThreadId ?? spawned?.parent_thread_id);
      const id = text(thread?.id);
      if (!thread || !id || id === main || !parent || (main && parent !== main)) return false;
      const nickname = text(thread.agentNickname ?? spawned?.agent_nickname);
      this.updateAgent(
        id,
        {
          description: nickname ?? text(spawned?.agent_path),
          agentType: text(thread.agentRole ?? spawned?.agent_role),
          prompt: text(thread.preview),
          model: text(thread.model),
        },
        undefined,
        nickname,
      );
      return true;
    }

    const thread = text(
      params.threadId ??
        params.thread_id ??
        record(params.thread)?.id ??
        record(params.item)?.threadId ??
        record(params.item)?.thread_id,
    );
    if (thread && thread !== main) {
      const run = this.runs.get(thread);
      if (run) {
        this.childNotification(run, method, params);
        return true;
      }
      if (main) return false; // Not ours. Let the session's thread filter discard it.
    }
    // An AgentItem closes the current streamed text block in the desktop
    // transport. Child updates must not split the parent's text or reasoning.
    const item = record(params.item);
    const done = method === "item/completed";
    if (
      method === "item/agentMessage/delta" ||
      method === "item/reasoning/textDelta" ||
      method === "item/reasoning/summaryTextDelta"
    ) {
      const streamId = text(params.itemId) ?? "__delta__";
      this.streamingItems.add(streamId);
      return false;
    }
    if (this.streamingItems.size === 0) this.flushAgents();
    if (item?.type === "agentMessage" || item?.type === "reasoning") {
      const streamId = text(item.id) ?? "__delta__";
      if (done) {
        this.streamingItems.delete(streamId);
        this.streamingItems.delete("__delta__");
      } else {
        this.streamingItems.add(streamId);
      }
      return false;
    }
    if (method === "turn/plan/updated") {
      this.plan(params);
      return true;
    }
    if (method === "warning" || method === "guardianWarning") {
      const message = text(params.message);
      if (message) this.emit().notice(`warning:${++this.sequence}`, "warning", message);
      return true;
    }

    if (!done && method !== "item/started") return false;
    const id = text(item?.id);
    if (!item || !id) return false;

    switch (item.type) {
      case "hookPrompt": {
        if (!done) return true;
        const fragments = list(item.fragments)
          .map((f) => text(record(f)?.text))
          .filter((s): s is string => Boolean(s));
        if (fragments.length > 0) {
          this.emit().notice(id, "info", fragments.join("\n"));
        }
        return true;
      }
      case "collabAgentToolCall":
        this.collaboration(id, item, done);
        return true;
      case "subAgentActivity": {
        const child = text(item.agentThreadId);
        if (child && child !== main && (done || item.kind === "started")) {
          this.updateAgent(
            child,
            {
              description: text(item.agentPath),
              model: text(item.model),
              status: agentStatus(item.kind),
            },
            item.kind === "started" ? id : undefined,
          );
        }
        return true;
      }
      case "enteredReviewMode":
      case "exitedReviewMode": {
        const review = text(item.review);
        if (done && review) {
          if (item.type === "enteredReviewMode") this.emit().notice(id, "info", review);
          else this.emit().assistantDone(id, review, { final: true });
        }
        return true;
      }
    }
    const tool = otherTool(item);
    if (!tool) return false;
    // Some CLI versions send an empty search until the final action is
    // available. The desktop remembers only the first tool_use's arguments.
    if (!done && tool.kind === "web" && !tool.target) return true;
    const failed =
      item.success === false ||
      !!item.failure ||
      item.status === "failed" ||
      item.status === "interrupted";
    tool.status = failed ? "failed" : done ? "succeeded" : "running";
    if (tool.status === "running") this.openTools.set(id, tool);
    else this.openTools.delete(id);
    this.emit().tool(id, tool);

    // Fetch generated image bytes via `thread/images/read` when no inline image was included.
    if (
      item.type === "imageGeneration" &&
      done &&
      !failed &&
      (!tool.images || tool.images.length === 0) &&
      this.readThreadImage
    ) {
      const targetThreadId = thread ?? main;
      const turnId = text(params.turnId ?? params.turn_id);
      if (targetThreadId && turnId) {
        const capturedEpoch = this.epoch;
        const snapshotTool: Tool = { ...tool };
        void Promise.resolve(
          this.readThreadImage({
            threadId: targetThreadId,
            turnId,
            itemId: id,
            index: 0,
          }),
        )
          .then((res) => {
            if (capturedEpoch !== this.epoch || !res) return;
            const fetched =
              typeof res.result === "string" && res.result
                ? inlineImage(res.result, true)
                : inlineImage(res.url, false);
            if (fetched.length > 0) {
              this.emit().tool(id, { ...snapshotTool, images: fetched });
            }
          })
          .catch(() => {});
      }
    }
    return true;
  }

  private plan(params: RecordValue): void {
    if (!Array.isArray(params.plan)) return;
    const todos = params.plan.flatMap((raw) => {
      const step = record(raw);
      const content = text(step?.step);
      if (!content) return [];
      const status =
        step?.status === "completed"
          ? "completed"
          : step?.status === "inProgress"
            ? "in_progress"
            : "pending";
      return [{ content, status, activeForm: content }];
    });
    if (params.plan.length && !todos.length) return;
    const explanation = text(params.explanation);
    const key = JSON.stringify([todos, explanation]);
    if (this.previousPlan === key) return;
    this.previousPlan = key;
    this.emit().tool(`todos:${++this.sequence}`, {
      kind: "todo",
      tool: "TodoWrite",
      status: "succeeded",
      input: { todos },
      target: todos.find((todo) => todo.status === "in_progress")?.content ?? "",
      output: explanation,
    });
  }

  private collaboration(id: string, item: RecordValue, done: boolean): void {
    const states = record(item.agentsStates) ?? {};
    const targets = new Set([...list(item.receiverThreadIds), ...Object.keys(states)]);
    const failed = item.status === "failed" || item.status === "interrupted";
    if (done && (failed || item.tool === "sendMessage")) {
      const target = text(item.prompt) ?? "Agent";
      this.emit().tool(id, {
        kind: item.tool === "sendMessage" ? "message" : "other",
        tool: text(item.tool),
        target,
        input: { message: target, recipients: [...targets] },
        status: failed ? "failed" : "succeeded",
        output: text(item.status),
      });
    }
    for (const child of targets) {
      if (
        typeof child !== "string" ||
        !child ||
        child === this.mainThread() ||
        child === item.senderThreadId
      )
        continue;
      const state = record(states[child]);
      const starts =
        item.tool === "spawnAgent" ||
        item.tool === "followupTask" ||
        item.tool === "resumeAgent" ||
        item.tool === "sendInput";
      if (!state && (failed || !done || (!starts && !this.runs.has(child)))) continue;
      const closed =
        done && !failed && (item.tool === "interruptAgent" || item.tool === "closeAgent");
      const status = agentStatus(state?.status ?? (closed ? "interrupted" : "running"));
      this.updateAgent(
        child,
        {
          status,
          result:
            text(state?.message) ??
            (status === "failed" ? (text(state?.status) ?? "Interrupted") : undefined),
          model: text(item.model),
          prompt: starts ? text(item.prompt) : undefined,
        },
        starts && item.tool !== "spawnAgent" && status === "running" ? id : undefined,
      );
    }
  }

  private updateAgent(
    child: string,
    fields: Partial<AgentItem>,
    launchId?: string,
    nickname?: string,
  ): void {
    if (nickname) this.workerNicknames.set(child, nickname);
    let run = this.runs.get(child);
    if (run && run.card.status !== "running") {
      // Both phases of the same launch can bracket the entire child turn.
      if (!launchId || run.launchId === launchId) return;
      run = undefined;
    }
    if (!run) {
      const id = `agent:${++this.sequence}:${child}`;
      run = {
        id,
        childId: child,
        nickname: nickname ?? this.workerNicknames.get(child),
        card: {
          t: "agent",
          id,
          status: "running",
          startedAt: Date.now(),
          description:
            fields.description ?? fields.prompt?.split("\n", 1)[0]?.slice(0, 120) ?? child,
        },
      };
      this.runs.set(child, run);
    } else if (nickname) {
      run.nickname = nickname;
    }
    if (launchId) run.launchId = launchId;
    run.card = {
      ...run.card,
      ...Object.fromEntries(Object.entries(fields).filter(([, value]) => value !== undefined)),
    };
    this.publish(run);
  }

  private childNotification(run: AgentRun, method: string, params: RecordValue): void {
    const turn = record(params.turn);
    const turnId = text(params.turnId ?? turn?.id);
    if (run.card.status !== "running" || (turnId && run.turnId && turnId !== run.turnId)) return;
    if (turnId) run.turnId = turnId;
    const item = record(params.item);
    if (method === "turn/completed") {
      run.card.status = agentStatus(turn?.status);
      const finalMessage = list(turn?.items)
        .map(record)
        .reverse()
        .find((entry) => entry?.type === "agentMessage");
      run.card.result =
        text(record(turn?.error)?.message) ??
        (finalMessage ? visibleMessage(finalMessage) : run.message) ??
        text(turn?.status);
    } else if (method === "error" && !params.willRetry) {
      run.card.status = "failed";
      run.card.result = text(record(params.error)?.message);
    } else if (method === "item/completed" && item?.type === "agentMessage") {
      run.message = visibleMessage(item);
      return;
    } else if (
      method === "item/started" &&
      item &&
      ["commandExecution", "fileChange", "mcpToolCall", "webSearch", "dynamicToolCall"].includes(
        String(item.type),
      )
    ) {
      run.card.toolUses = (run.card.toolUses ?? 0) + 1;
      run.card.lastTool = text(item.tool ?? item.type);
      run.card.activity = text(item.command ?? item.query) ?? run.card.lastTool;
    } else if (method === "thread/tokenUsage/updated") {
      const tokens = record(record(params.tokenUsage)?.total)?.totalTokens;
      if (typeof tokens !== "number" || tokens < 0) return;
      run.card.tokens = tokens;
    } else return;
    this.publish(run);
  }

  private publish(run: AgentRun): void {
    if (run.card.status !== "running") {
      run.card.duration = Math.max(0, Date.now() - (run.card.startedAt ?? Date.now()));
      run.card.result = short(run.card.result ?? run.message ?? "");
      delete run.card.activity;
    }
    this.deferred.set(run.id, run);
    if (this.streamingItems.size === 0) this.flushAgents();
  }

  private flushAgents(): void {
    if (!this.deferred.size) return;
    const parent = this.mainThread();
    this.deferred.clear();
    if (!parent) {
      for (const run of this.runs.values()) this.emit().agent(run.id, { ...run.card });
      this.publishTasks(
        [...this.runs.values()].map(({ card, id }) => ({
          id,
          toolUseId: id,
          kind: "agent",
          description: card.description,
          status: card.status ?? "running",
          startedAt: card.startedAt!,
          stoppable: false,
          summary: card.activity ?? card.result?.slice(0, 200),
        })),
      );
      return;
    }
    const usedNames = new Set<string>();
    const workers: Worker[] = [];
    const messages: SwarmMessagePayload[] = [];
    for (const run of this.runs.values()) {
      const { card, childId } = run;
      const name = assignUniqueWorkerName(
        childId,
        run.nickname ?? this.workerNicknames.get(childId),
        usedNames,
      );
      const isRunning = card.status === "running";
      const isFailed = card.status === "failed";
      const resultText = card.result?.trim();
      let postSeq: number | undefined;
      if (!isRunning && !isFailed && resultText) {
        const previous = this.workerPostSeqs.get(run.id);
        if (previous && previous.text === resultText) {
          postSeq = previous.seq;
        } else {
          postSeq = allocateSwarmSeq(parent);
          this.workerPostSeqs.set(run.id, { text: resultText, seq: postSeq });
        }
        messages.push({ agent: name, text: resultText.slice(0, 30_000), seq: postSeq });
      }
      workers.push({
        conversationId: childId,
        role: "worker",
        name,
        ...(card.model ? { model: card.model } : {}),
        ...(card.prompt ? { brief: card.prompt } : {}),
        startedAt: card.startedAt ?? 0,
        status: isRunning ? "working" : "stopped",
        ...(isRunning && card.activity ? { currentActivity: card.activity } : {}),
        ...(isFailed ? { failure: resultText || "Failed" } : {}),
        ...(card.toolUses !== undefined ? { stepsCount: card.toolUses } : {}),
        ...(card.tokens !== undefined ? { totalTokens: card.tokens } : {}),
        ...(postSeq !== undefined ? { postsCount: 1, lastPostSeq: postSeq } : {}),
      });
    }
    this.emit().swarmReported(snapshot(parent, workers, messages));
    this.publishTasks(
      [...this.runs.values()].map(({ card, id }) => ({
        id,
        toolUseId: id,
        kind: "agent",
        description: card.description,
        status: card.status ?? "running",
        startedAt: card.startedAt!,
        stoppable: false,
        summary: card.activity ?? card.result?.slice(0, 200),
      })),
    );
  }

  /**
   * Ends an intermediate Codex sub-turn (e.g. inside `/goal` or async-question continuation).
   * Clears leaked `streamingItems` so deferred swarm updates are never permanently blocked,
   * closes dangling open tools from the finished sub-turn, and preserves running sub-agents.
   */
  endSubTurn(interrupted: boolean): void {
    this.streamingItems.clear();
    this.flushAgents();
    for (const [id, tool] of this.openTools) {
      this.emit().tool(id, {
        ...tool,
        status: "failed",
        output: interrupted ? "Interrupted" : "No tool result received",
      });
    }
    this.openTools.clear();
  }

  /** Ends the outer host turn, failing and clearing any still-running sub-agents. */
  endTurn(interrupted: boolean): void {
    this.epoch++;
    this.endSubTurn(interrupted);
    let failedAny = false;
    for (const run of this.runs.values()) {
      if (run.card.status !== "running") continue;
      run.card.status = "failed";
      run.card.result = interrupted ? "Interrupted" : "No agent result received";
      this.publish(run);
      failedAny = true;
    }
    if (failedAny) this.flushAgents();
    if (this.runs.size) this.publishTasks([]);
    this.runs.clear();
    this.previousPlan = undefined;
  }
}
