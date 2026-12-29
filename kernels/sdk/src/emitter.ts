import type {
  AgentItem,
  AssistantDoneOptions,
  AssistantTextItem,
  ChatItem,
  CodeDiffItem,
  ContextUsage,
  FileChange,
  FileEditedOptions,
  InteractionRequest,
  KernelActivityKind,
  KernelEvent,
  KernelHealth,
  KernelStatePatch,
  KernelTask,
  KernelTurn,
  NoticeKind,
  PlanItem,
  SessionEmitter,
  TerminalItem,
  ToolCallItem,
  TurnEndedOptions,
  TurnOutput,
  TurnStartedOptions,
  UsageStats,
  UserMessageItem,
} from "./types.ts";

/** Removes keys whose value is `undefined` so emitted JSON objects stay compact. */
function compact<T extends Record<string, unknown>>(obj: T): T {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(obj)) {
    if (value !== undefined) out[key] = value;
  }
  return out as T;
}

/**
 * Creates a typed {@link SessionEmitter} backed by raw event, state, and
 * optional stream callbacks.
 */
export function createSessionEmitter(
  sendEvent: (event: KernelEvent) => void,
  sendState: (patch: KernelStatePatch) => void,
  sendStream?: (message: Record<string, unknown>) => void,
): SessionEmitter {
  const emitter: SessionEmitter = {
    turnStarted(turnId: string, opts?: TurnStartedOptions) {
      sendEvent(
        compact({
          type: "turnStarted",
          turnId,
          unprompted: opts?.unprompted,
          continuesTurnId: opts?.continuesTurnId,
        }) as KernelEvent,
      );
    },

    turnEnded(turnId: string, opts?: TurnEndedOptions) {
      sendEvent(
        compact({
          type: "turnEnded",
          turnId,
          interrupted: opts?.interrupted,
          workedMs: opts?.workedMs,
          usage: opts?.usage,
          finishedAt: opts?.finishedAt,
        }) as KernelEvent,
      );
    },

    activity(kind: KernelActivityKind | null, since?: number) {
      if (kind === null) {
        sendEvent({ type: "activity", kind: null });
      } else {
        sendEvent({
          type: "activity",
          kind,
          since: since ?? Date.now(),
        });
      }
    },

    itemUpserted(id: string, item: ChatItem, streaming?: boolean) {
      sendEvent(
        compact({
          type: "itemUpserted",
          id,
          item,
          streaming,
        }) as KernelEvent,
      );
    },

    itemCompleted(id: string, item?: ChatItem) {
      sendEvent(
        compact({
          type: "itemCompleted",
          id,
          item,
        }) as KernelEvent,
      );
    },

    itemRemoved(id: string) {
      sendEvent({ type: "itemRemoved", id });
    },

    textDelta(id: string, offset: number, text: string, tokens?: number) {
      sendEvent(
        compact({
          type: "textDelta",
          id,
          offset,
          text,
          tokens,
        }) as KernelEvent,
      );
    },

    historyPrepended(items: Array<{ id: string; item: ChatItem }>) {
      sendEvent({ type: "historyPrepended", items });
    },

    queueReordered(ids: string[]) {
      sendEvent({ type: "queueReordered", ids });
    },

    interactionRequested(request: InteractionRequest) {
      sendEvent({ type: "interactionRequested", request });
    },

    interactionResolved(requestId: string) {
      sendEvent({ type: "interactionResolved", requestId });
    },

    fileEdited(change: FileChange, opts?: FileEditedOptions) {
      sendEvent(
        compact({
          type: "fileEdited",
          change,
          turnId: opts?.turnId,
          original: opts?.original,
        }) as KernelEvent,
      );
    },

    planWritten(path: string) {
      sendEvent({ type: "planWritten", path });
    },

    sessionRenamed(title: string, automatic?: boolean) {
      sendEvent(
        compact({
          type: "sessionRenamed",
          title,
          automatic,
        }) as KernelEvent,
      );
    },

    changesReverted() {
      sendEvent({ type: "changesReverted" });
    },

    rewound(opts: { itemId?: string; index?: number }) {
      sendEvent(
        compact({
          type: "rewound",
          itemId: opts.itemId,
          index: opts.index,
        }) as KernelEvent,
      );
    },

    output(output: TurnOutput) {
      sendEvent({ type: "output", output });
    },

    usage(usage: ContextUsage) {
      sendEvent({ type: "usage", usage });
    },

    tasks(tasks: KernelTask[]) {
      sendEvent({ type: "tasks", tasks });
    },

    stats(stats: UsageStats) {
      sendEvent({ type: "stats", stats });
    },

    swarmReported(swarm: Record<string, unknown> | null) {
      sendEvent({ type: "swarmReported", swarm });
    },

    accountSwitched(info: {
      account?: string | null;
      fromAccount?: string | null;
      name?: string | null;
      resetThread?: boolean;
    }) {
      sendEvent(
        compact({
          type: "accountSwitched",
          account: info.account,
          fromAccount: info.fromAccount,
          name: info.name,
          resetThread: info.resetThread,
        }) as KernelEvent,
      );
    },

    compactionRecorded(info: {
      trigger?: "manual" | "auto";
      beforeUsed?: number;
      summary?: string | null;
    }) {
      sendEvent(
        compact({
          type: "compactionRecorded",
          trigger: info.trigger,
          beforeUsed: info.beforeUsed,
          summary: info.summary,
        }) as KernelEvent,
      );
    },

    stream(message: Record<string, unknown>) {
      sendStream?.(message);
    },

    state(patch: KernelStatePatch) {
      sendState(compact({ ...patch }));
    },

    userMessage(id: string, turn: KernelTurn) {
      const item: UserMessageItem = compact({
        t: "user" as const,
        text: turn.text,
        images: turn.images && turn.images.length > 0 ? turn.images : undefined,
        at: Date.now(),
      });
      emitter.itemUpserted(id, item);
    },

    assistantStart(id: string) {
      emitter.itemUpserted(id, { t: "text", text: "" }, true);
    },

    assistantDone(id: string, text?: string, opts?: AssistantDoneOptions) {
      if (text === undefined) {
        emitter.itemCompleted(id);
        return;
      }
      const item: AssistantTextItem = compact({
        t: "text" as const,
        text,
        at: opts?.at ?? Date.now(),
        suggest: opts?.suggest,
        final: opts?.final,
        worked: opts?.worked,
        usage: opts?.usage,
      });
      emitter.itemCompleted(id, item);
    },

    thinkingStart(id: string) {
      emitter.itemUpserted(
        id,
        { t: "thinking", text: "", tokens: 0, startedAt: Date.now() },
        true,
      );
    },

    thinkingDone(id: string, text: string, seconds?: number) {
      emitter.itemCompleted(id, {
        t: "thinking",
        text,
        tokens: text.length,
        seconds: seconds ?? 1,
      });
    },

    tool(id: string, item: Omit<ToolCallItem, "t"> | ToolCallItem) {
      emitter.itemUpserted(id, { ...item, t: "tool" });
    },

    terminal(id: string, item: Omit<TerminalItem, "t"> | TerminalItem) {
      emitter.itemUpserted(id, { ...item, t: "terminal" });
    },

    diff(id: string, item: Omit<CodeDiffItem, "t"> | CodeDiffItem) {
      emitter.itemUpserted(id, { ...item, t: "diff" });
    },

    notice(id: string, kind: NoticeKind, text: string) {
      emitter.itemUpserted(id, { t: "notice", kind, text });
    },

    plan(id: string, item: Omit<PlanItem, "t"> | PlanItem) {
      emitter.itemUpserted(id, { ...item, t: "plan" });
    },

    agent(id: string, item: Omit<AgentItem, "t"> | AgentItem) {
      emitter.itemUpserted(id, { ...item, t: "agent" });
    },

    health(health: KernelHealth) {
      emitter.state({ health });
    },
  };

  return emitter;
}
