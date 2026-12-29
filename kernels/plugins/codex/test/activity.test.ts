import { describe, expect, test } from "bun:test";
import { createSessionEmitter, type KernelEvent } from "@baocode/kernel-sdk";
import {
  CodexActivity,
  type ReadThreadImageFn,
  type ThreadImageReadRequest,
} from "../src/activity.ts";

function harness(readThreadImage?: ReadThreadImageFn) {
  const events: KernelEvent[] = [];
  const emit = createSessionEmitter(
    (event) => events.push(event),
    () => {},
  );
  const activity = new CodexActivity(
    () => emit,
    () => "main",
    (tasks) => emit.tasks(tasks),
    readThreadImage,
  );
  const notify = (method: string, params: Record<string, unknown>) =>
    activity.notification(method, { threadId: "main", ...params });
  const item = (payload: Record<string, unknown>, phase = "completed", extra: Record<string, unknown> = {}) =>
    notify(`item/${phase}`, { item: payload, ...extra });
  const cards = () => events.flatMap((e) => (e.type === "itemUpserted" ? [e] : []));
  const agents = () => cards().flatMap((e) => (e.item.t === "agent" ? [e.item] : []));
  const tools = () => cards().flatMap((e) => (e.item.t === "tool" ? [e.item] : []));
  const swarms = () =>
    events.flatMap((e) =>
      e.type === "swarmReported" && e.swarm
        ? [
            e.swarm as {
              swarmId: string;
              members: Array<{
                name: string;
                role: string;
                conversationId: string;
                status: string;
                model?: string;
                brief?: string;
                currentActivity?: string;
                failure?: string;
                stepsCount?: number;
                totalTokens?: number;
                postsCount?: number;
                lastPostSeq?: number;
              }>;
              messages: Array<{ agent: string; text: string; seq: number }>;
            },
          ]
        : [],
    );
  const workers = () =>
    swarms()
      .at(-1)
      ?.members.filter((m) => m.role === "worker") ?? [];
  return { events, activity, notify, item, cards, agents, tools, swarms, workers };
}

describe("Codex activity", () => {
  test("TodoWrite uses a new id for every changed snapshot and supports clearing the board", () => {
    const { notify, cards, tools, activity } = harness();
    const params = {
      turnId: "turn",
      explanation: "Testing",
      plan: [
        { step: "Prepared", status: "completed" },
        { step: "Test", status: "inProgress" },
        { step: "Report", status: "pending" },
      ],
    };
    expect(notify("turn/plan/updated", params)).toBeTrue();
    notify("turn/plan/updated", params);
    notify("turn/plan/updated", { plan: [null, { bad: true }] });
    expect(tools()).toHaveLength(1);
    expect(tools()[0]).toMatchObject({
      kind: "todo",
      tool: "TodoWrite",
      target: "Test",
      status: "succeeded",
      output: "Testing",
      input: {
        todos: [
          { content: "Prepared", status: "completed", activeForm: "Prepared" },
          { content: "Test", status: "in_progress", activeForm: "Test" },
          { content: "Report", status: "pending", activeForm: "Report" },
        ],
      },
    });
    notify("turn/plan/updated", { plan: [] });
    expect(tools()[1]?.input).toEqual({ todos: [] });
    activity.endTurn(false);
    notify("turn/plan/updated", { plan: [] });
    expect(new Set(cards().map((e) => e.id)).size).toBe(3);
  });

  test("search results expose sites and page actions preserve the URL and pattern", () => {
    const { item, tools } = harness();
    const action = { type: "search", query: null, queries: ["alpha", "beta"] };
    item({ id: "web", type: "webSearch", action }, "started");
    const results = [{ url: "https://example.org", title: "Example" }];
    item({ id: "web", type: "webSearch", action, results });
    expect(tools()[0]).toMatchObject({ kind: "web", target: "alpha, beta", status: "running" });
    expect(tools()[1]).toMatchObject({
      tool: "WebSearch",
      input: { query: "alpha, beta" },
      status: "succeeded",
      output: "Results: " + JSON.stringify(results),
    });
    item({ id: "fetch", type: "webSearch", query: "", action: null }, "started");
    item({
      id: "fetch",
      type: "webSearch",
      action: { type: "findInPage", url: "https://example.org", pattern: "needle" },
    });
    expect(tools()[2]).toMatchObject({
      tool: "WebFetch",
      input: { url: "https://example.org", prompt: "needle" },
    });
  });

  test("interleaved child activity cannot break an open main answer or expose hidden text", () => {
    const { notify, item, agents, swarms, workers, activity } = harness();
    item(
      {
        type: "subAgentActivity",
        id: "started",
        kind: "started",
        agentThreadId: "a",
        agentPath: "/root/worker",
      },
      "started",
    );
    expect(item({ type: "agentMessage", id: "parent" }, "started")).toBeFalse();
    expect(notify("item/agentMessage/delta", { itemId: "parent", delta: "part 1" })).toBeFalse();
    notify("item/started", { threadId: "a", item: { type: "commandExecution", command: "ls" } });
    notify("turn/completed", {
      threadId: "a",
      turn: {
        status: "completed",
        items: [
          { type: "agentMessage", text: "private", moderation: { display: { mode: "hide" } } },
        ],
      },
    });
    expect(agents()).toBeEmpty();
    expect(swarms()).toHaveLength(1);
    expect(item({ type: "agentMessage", id: "parent", text: "part 1 + part 2" })).toBeFalse();
    activity.endTurn(false);
    expect(agents()).toBeEmpty();
    expect(swarms()).toHaveLength(2);
    expect(workers()[0]).toMatchObject({ status: "stopped", stepsCount: 1 });
    expect(JSON.stringify(swarms())).not.toContain("private");
  });

  test("image, hookPrompt and dynamic tools carry file references, text and inline pictures without URL fetches", () => {
    const { item, tools, events } = harness();
    item({ type: "imageView", id: "view", path: "a.png" });
    item({
      type: "hookPrompt",
      id: "hook-1",
      fragments: [{ text: "Pre-turn hook note", hookRunId: "h1" }],
    });
    item({
      type: "imageGeneration",
      id: "generated",
      status: "completed",
      revisedPrompt: "Draw",
      savedPath: "/tmp/output.png",
      result: "aW1n",
    });
    item({ type: "imageGeneration", id: "failed", failure: { type: "usageLimitExceeded" } });
    item({
      type: "dynamicToolCall",
      id: "dynamic",
      tool: "query",
      namespace: "demo",
      arguments: { q: "test" },
      success: false,
      contentItems: [
        { type: "inputText", text: "Failed" },
        { type: "inputImage", imageUrl: "data:image/jpeg;base64,aW1n" },
        { type: "inputImage", imageUrl: "https://example.org/img" },
      ],
    });
    item({
      type: "functionCallOutput",
      id: "out",
      name: "demo",
      output: [
        { type: "input_text", text: "OK" },
        { type: "encrypted_content", encrypted_content: "ignored" },
      ],
    });
    // Dead item/updated method is ignored.
    expect(item({ type: "sleep", id: "dead-upd", durationMs: 100 }, "updated")).toBeFalse();

    expect(events.some((e) => e.type === "itemUpserted" && e.item.t === "notice" && e.item.text === "Pre-turn hook note")).toBeTrue();
    expect(tools()[0]).toMatchObject({ kind: "read", input: { file_path: "a.png" } });
    expect(tools()[1]).toMatchObject({
      kind: "image",
      imageFiles: ["/tmp/output.png"],
      images: [{ data: "aW1n", mediaType: "image/png" }],
    });
    expect(tools()[2]).toMatchObject({ status: "failed", output: "usageLimitExceeded" });
    expect(tools()[3]).toMatchObject({
      tool: "demo.query",
      status: "failed",
      input: { q: "test" },
      output: "Failed",
      images: [{ data: "aW1n", mediaType: "image/jpeg" }],
    });
    expect(tools()[3]?.images).toHaveLength(1);
    expect(tools()[4]?.output).toBe("OK");
    expect(JSON.stringify(tools())).not.toContain("ignored");
  });

  test("ImageGenerationItem without inline bytes calls thread/images/read with index 0 and updates card", async () => {
    const readCalls: ThreadImageReadRequest[] = [];
    const { item, tools, activity } = harness(async (req) => {
      readCalls.push(req);
      return { result: "aW1n" };
    });

    item(
      {
        type: "imageGeneration",
        id: "img-remote-ref",
        status: "completed",
        revisedPrompt: "Tea cup",
        fileId: "file-123",
        failure: null,
      },
      "completed",
      { turnId: "turn-9" },
    );

    expect(readCalls).toEqual([
      { threadId: "main", turnId: "turn-9", itemId: "img-remote-ref", index: 0 },
    ]);
    await Bun.sleep(10);
    expect(tools().at(-1)).toMatchObject({
      kind: "image",
      target: "Tea cup",
      images: [{ data: "aW1n", mediaType: "image/png" }],
      status: "succeeded",
    });

    // Stale read resolving after endTurn must not emit an update.
    let resolveLate!: (v: { url: string }) => void;
    const lateHarness = harness(
      () =>
        new Promise((resolve) => {
          resolveLate = resolve;
        }),
    );
    lateHarness.item(
      {
        type: "imageGeneration",
        id: "img-late",
        status: "completed",
        revisedPrompt: "Late",
        fileId: "file-late",
        failure: null,
      },
      "completed",
      { turnId: "turn-10" },
    );
    const countBefore = lateHarness.tools().length;
    lateHarness.activity.endTurn(false);
    resolveLate({ url: "data:image/png;base64,aW1n" });
    await Bun.sleep(10);
    expect(lateHarness.tools()).toHaveLength(countBefore);
    activity.endTurn(false);
  });

  test("a successful spawn is not a successful agent; waits reconcile multiple receivers independently", () => {
    const { item, agents, swarms, workers } = harness();
    const spawn = {
      type: "collabAgentToolCall",
      id: "call",
      tool: "spawnAgent",
      senderThreadId: "main",
      prompt: "Check code",
      model: "codex",
    };
    item({ ...spawn, receiverThreadIds: [], status: "inProgress" }, "started");
    item({ ...spawn, receiverThreadIds: ["a"], status: "completed" });
    expect(agents()).toBeEmpty();
    expect(workers()).toMatchObject([
      {
        conversationId: "a",
        name: "worker-a",
        brief: "Check code",
        model: "codex",
        status: "working",
      },
    ]);
    item({
      type: "collabAgentToolCall",
      id: "wait",
      tool: "wait",
      status: "completed",
      receiverThreadIds: ["a", "b", "main"],
      agentsStates: {
        a: { status: "completed", message: "All clear" },
        b: { status: "errored", message: "Failed" },
      },
    });
    expect(agents()).toBeEmpty();
    expect(workers()).toMatchObject([
      { conversationId: "a", name: "worker-a", status: "stopped", postsCount: 1 },
      { conversationId: "b", name: "worker-b", status: "stopped", failure: "Failed" },
    ]);
    expect(swarms().at(-1)?.messages).toMatchObject([{ agent: "worker-a", text: "All clear" }]);
    const firstSeq = swarms().at(-1)!.messages[0]!.seq;
    expect(firstSeq).toBeGreaterThanOrEqual(1);
    item({
      type: "collabAgentToolCall",
      id: "after",
      tool: "closeAgent",
      status: "completed",
      agentsStates: { a: { status: "shutdown" } },
    });
    expect(workers()).toHaveLength(2);
    item({ ...spawn, id: "followup", tool: "followupTask", receiverThreadIds: ["a"] });
    expect(workers()[0]).toMatchObject({ conversationId: "a", status: "working" });
  });

  test("a fast child can finish before the launch item closes without creating a phantom run", () => {
    const { item, notify, agents, workers, swarms, tools } = harness();
    const launch = {
      type: "subAgentActivity",
      id: "start",
      kind: "started",
      agentThreadId: "child",
      agentPath: "/root/worker",
    };
    item(launch, "started");
    item({
      type: "collabAgentToolCall",
      id: "msg",
      tool: "sendMessage",
      prompt: "Status?",
      status: "completed",
      receiverThreadIds: ["child"],
    });
    expect(tools().at(-1)).toMatchObject({
      kind: "message",
      status: "succeeded",
      input: { recipients: ["child"], message: "Status?" },
    });
    notify("turn/completed", {
      threadId: "child",
      turn: { status: "completed", items: [{ type: "agentMessage", text: "Finished" }] },
    });
    item(launch);
    expect(agents()).toBeEmpty();
    expect(workers()).toMatchObject([{ conversationId: "child", status: "stopped" }]);
    expect(swarms().at(-1)?.messages).toMatchObject([{ agent: "worker-child", text: "Finished" }]);
  });

  test("modern lifecycle items and child notifications never terminate or bill the main turn", () => {
    const { notify, item, events, agents, workers, swarms, tools } = harness();
    const child = { threadId: "child", turnId: "child-turn" };
    item({
      type: "subAgentActivity",
      id: "agent-start",
      agentThreadId: "child",
      agentPath: "/root/review",
      kind: "started",
      model: "codex",
    });
    expect(notify("turn/started", { ...child, turn: { id: child.turnId } })).toBeTrue();
    expect(
      notify("item/started", {
        ...child,
        item: {
          type: "commandExecution",
          id: "cmd",
          command: "git status",
        },
      }),
    ).toBeTrue();
    expect(notify("turn/plan/updated", { ...child, plan: [] })).toBeTrue();
    expect(
      notify("thread/tokenUsage/updated", {
        ...child,
        tokenUsage: { total: { totalTokens: 510 } },
      }),
    ).toBeTrue();
    expect(agents()).toBeEmpty();
    expect(workers()).toMatchObject([
      {
        conversationId: "child",
        stepsCount: 1,
        totalTokens: 510,
        currentActivity: "git status",
        model: "codex",
        status: "working",
      },
    ]);
    // Tool activity must never leak into swarm board messages.
    expect(swarms().at(-1)?.messages).toBeEmpty();
    expect(
      notify("item/completed", {
        ...child,
        item: {
          type: "agentMessage",
          id: "text",
          text: "Clean tree",
        },
      }),
    ).toBeTrue();
    expect(
      notify("turn/completed", {
        threadId: "child",
        turn: { id: "stale", status: "failed" },
      }),
    ).toBeTrue();
    expect(workers()[0]?.status).toBe("working");
    expect(
      notify("turn/completed", {
        threadId: "child",
        turn: { id: child.turnId, status: "completed" },
      }),
    ).toBeTrue();
    expect(workers()[0]).toMatchObject({ status: "stopped", postsCount: 1 });
    expect(swarms().at(-1)?.messages).toMatchObject([{ agent: "worker-child", text: "Clean tree" }]);
    expect(tools()).toBeEmpty();
    expect(
      events.every(
        (e) => e.type === "itemUpserted" || e.type === "tasks" || e.type === "swarmReported",
      ),
    ).toBeTrue();
    expect(notify("turn/completed", { turn: { id: "parent-turn" } })).toBeFalse();
    expect(notify("turn/plan/updated", { threadId: "unrelated", plan: [] })).toBeFalse();
  });

  test("legacy thread spawn, errors, warnings, review output and interruption", () => {
    const { notify, item, events, agents, workers, tools, activity } = harness();
    expect(
      notify("thread/started", {
        thread: {
          id: "child",
          source: {
            subAgent: {
              thread_spawn: {
                parent_thread_id: "main",
                agent_nickname: "A",
                agent_role: "reviewer",
              },
            },
          },
        },
      }),
    ).toBeTrue();
    expect(agents()).toBeEmpty();
    expect(workers()[0]).toMatchObject({ name: "A", conversationId: "child", status: "working" });
    notify("error", { threadId: "child", willRetry: true, error: { message: "Transient" } });
    expect(workers()[0]?.status).toBe("working");
    notify("error", { threadId: "child", willRetry: false, error: { message: "Disconnected" } });
    expect(workers()[0]).toMatchObject({ status: "stopped", failure: "Disconnected" });
    item({ type: "collabAgentToolCall", id: "failure", tool: "spawnAgent", status: "failed" });
    expect(tools().at(-1)).toMatchObject({ status: "failed" });
    notify("warning", { message: "Heads up" });
    expect(events.at(-1)).toMatchObject({ item: { t: "notice", text: "Heads up" } });
    item({ type: "exitedReviewMode", id: "review", review: "No issues" });
    expect(events.at(-1)).toMatchObject({
      type: "itemCompleted",
      item: { t: "text", text: "No issues" },
    });
    item({ type: "subAgentActivity", id: "a", agentThreadId: "other", kind: "started" });
    item({ type: "sleep", id: "sleep", durationMs: 500 }, "started");
    activity.endTurn(true);
    expect(workers().find((w) => w.conversationId === "other")).toMatchObject({
      status: "stopped",
      failure: "Interrupted",
    });
    expect(tools().at(-1)).toMatchObject({ tool: "Sleep", status: "failed" });
    const count = events.length;
    activity.endTurn(true);
    expect(events.length).toBe(count);
  });

  test("keeps agent updates deferred while any concurrent text or reasoning item is still streaming", () => {
    const { notify, item, agents, swarms, workers, activity } = harness();
    item(
      {
        type: "subAgentActivity",
        id: "started",
        kind: "started",
        agentThreadId: "child-1",
        agentPath: "/root/worker",
      },
      "started",
    );
    expect(agents()).toBeEmpty();
    expect(swarms()).toHaveLength(1);

    // Two concurrent streams open: reasoning + agentMessage.
    expect(item({ type: "reasoning", id: "r1" }, "started")).toBeFalse();
    expect(item({ type: "agentMessage", id: "m1" }, "started")).toBeFalse();
    expect(notify("item/agentMessage/delta", { itemId: "m1", delta: "hello" })).toBeFalse();

    // Child completes via snake_case thread_id while both streams are open -> stays deferred.
    expect(
      activity.notification("turn/completed", {
        thread_id: "child-1",
        turn: { status: "completed", items: [{ type: "agentMessage", text: "done" }] },
      }),
    ).toBeTrue();
    expect(swarms()).toHaveLength(1);

    // Completing reasoning r1 while m1 is still streaming must NOT flush the deferred agent card.
    expect(item({ type: "reasoning", id: "r1" })).toBeFalse();
    expect(notify("item/agentMessage/delta", { itemId: "m1", delta: " world" })).toBeFalse();
    expect(swarms()).toHaveLength(1);

    // Once m1 completes and turn ends, deferred agent update flushes cleanly.
    expect(item({ type: "agentMessage", id: "m1", text: "hello world" })).toBeFalse();
    activity.endTurn(false);
    expect(swarms()).toHaveLength(2);
    expect(workers()[0]).toMatchObject({ status: "stopped", postsCount: 1 });
    expect(swarms().at(-1)?.messages).toMatchObject([{ text: "done" }]);
  });

  test("endSubTurn clears leaked streamingItems and closes open tools without killing running sub-agents across /goal sub-turns", () => {
    const { notify, item, swarms, workers, tools, activity } = harness();
    item(
      {
        type: "subAgentActivity",
        id: "s-goal-worker",
        kind: "started",
        agentThreadId: "bg-worker",
        agentPath: "/root/worker",
      },
      "started",
    );
    // Start a sleep tool and an unclosed streaming item (simulating a sub-turn ending abruptly).
    item({ type: "sleep", id: "sub-sleep", durationMs: 250 }, "started");
    item({ type: "reasoning", id: "dangling-r" }, "started");
    notify("item/started", {
      threadId: "bg-worker",
      item: { type: "commandExecution", command: "bun test" },
    });
    const swarmsBeforeSubEnd = swarms().length;

    // Intermediate sub-turn ends: must clear dangling streamingItems, flush deferred worker progress,
    // fail the unclosed tool from the sub-turn, AND keep `bg-worker` running!
    activity.endSubTurn(false);
    expect(swarms().length).toBeGreaterThan(swarmsBeforeSubEnd);
    expect(workers()[0]).toMatchObject({
      conversationId: "bg-worker",
      status: "working",
      stepsCount: 1,
    });
    expect(tools().at(-1)).toMatchObject({ tool: "Sleep", status: "failed" });

    // In the next sub-turn, bg-worker finishes cleanly and reports immediately (not stuck by leaked streamingItems).
    notify("turn/completed", {
      threadId: "bg-worker",
      turn: { status: "completed", items: [{ type: "agentMessage", text: "Worker complete" }] },
    });
    expect(workers()[0]).toMatchObject({ status: "stopped", postsCount: 1 });
    expect(swarms().at(-1)?.messages).toMatchObject([{ text: "Worker complete" }]);

    // Final outer turn end cleans up cleanly.
    activity.endTurn(false);
  });
});
