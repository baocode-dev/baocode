import { afterEach, describe, expect, test } from "bun:test";
import { createSessionEmitter, type KernelTask } from "@baocode/kernel-sdk";
import { CodexActivity } from "../src/activity.ts";
import { CodexRpcError, type CodexClient } from "../src/client.ts";
import { CodexTerminals } from "../src/terminals.ts";

const LIST = "thread/backgroundTerminals/list";
const STOP = "thread/backgroundTerminals/terminate";
const CLEAN = "thread/backgroundTerminals/clean";
const command = { itemId: "cmd", command: "run server", processId: "process-one", osPid: 12345 };
const other = { itemId: "cmd2", command: "another", processId: "process-two" };
const active = { data: [command] };
const instances: CodexTerminals[] = [];

afterEach(() => {
  for (const instance of instances.splice(0)) instance.dispose();
});

function deferred() {
  let resolve!: (value: unknown) => void;
  const promise = new Promise<unknown>((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

function fixture(pages: unknown[], pollMs = 3000) {
  const requests: { method: string; params: unknown }[] = [];
  const updates: KernelTask[][] = [];
  const client = {
    async request(method: string, params: unknown) {
      requests.push({ method, params });
      const response = pages.shift();
      if (response instanceof Error) throw response;
      return response;
    },
  } as unknown as CodexClient;
  let thread: string | null = "main";
  const tasks = new CodexTerminals(
    client,
    () => thread,
    (value) => updates.push(value),
    pollMs,
  );
  instances.push(tasks);
  return {
    tasks,
    requests,
    updates,
    change: (newThread: string | null) => {
      thread = newThread;
    },
  };
}

describe("Codex background terminals", () => {
  test("only active terminals in the current thread are published, including later pages", async () => {
    const { tasks, updates, requests } = fixture([
      { ...active, nextCursor: "next" },
      { data: [command, other, { ...command, threadId: "child", command: "ignored" }, {}, null] },
      { data: [command, other] },
      { data: [] },
    ]);
    tasks.observe({ id: "cmd", startedAtMs: 104, processId: "process-one", status: "inProgress" });
    tasks.observe({ id: "cmd", processId: "process-one", status: "completed" });
    tasks.observe({ id: "fake", processId: "not-a-terminal", status: "inProgress" });
    expect(updates).toBeEmpty();
    await Promise.all([tasks.refresh(), tasks.refresh()]);
    expect(requests).toEqual([
      { method: LIST, params: { threadId: "main", limit: 100 } },
      { method: LIST, params: { threadId: "main", limit: 100, cursor: "next" } },
    ]);
    expect(updates).toHaveLength(1);
    expect(updates[0]).toHaveLength(2);
    expect(updates[0]![0]).toMatchObject({
      description: "run server",
      toolUseId: "cmd",
      kind: "command",
      status: "running",
      startedAt: 104,
      stoppable: true,
      background: true,
    });
    expect(updates[0]![0]!.id.startsWith("terminal:")).toBeTrue();
    await tasks.refresh();
    expect(updates).toHaveLength(1);
    await tasks.refresh();
    expect(updates.at(-1)).toEqual([]);
  });

  test("stops only a verified listed handle, never its OS pid, and coalesces duplicate clicks", async () => {
    const { tasks, updates, requests } = fixture([active, active, { terminated: true }]);
    await tasks.refresh();
    await tasks.stop("terminal:12345");
    await tasks.stop("agent:1");
    expect(requests).toHaveLength(1);
    const id = updates[0]![0]!.id;
    await Promise.all([tasks.stop(id), tasks.stop(id)]);
    expect(requests.filter((r) => r.method === STOP)).toEqual([
      { method: STOP, params: { threadId: "main", processId: "process-one" } },
    ]);
    expect(updates.at(-1)).toEqual([]);
    await tasks.stop(id);
    expect(requests).toHaveLength(3);
  });

  test("recycled process ids and stale user actions cannot stop another command", async () => {
    const { tasks, updates, requests, change } = fixture([
      active,
      { data: [{ ...command, itemId: "replacement" }] },
    ]);
    await tasks.refresh();
    await tasks.stop(updates[0]![0]!.id);
    const second = updates.at(-1)![0]!.id;
    expect(second).not.toBe(updates[0]![0]!.id);
    change("different");
    await tasks.stop(second);
    expect(requests.every((req) => req.method === LIST)).toBeTrue();
    expect(updates.at(-1)).toEqual([]);
  });

  test("failed termination and incomplete paginated reads preserve a known running command", async () => {
    const page = { data: [other], nextCursor: "repeat" };
    const { tasks, updates, requests } = fixture([
      active,
      page,
      page,
      active,
      { terminated: false },
      active,
      new Error("offline"),
    ]);
    await tasks.refresh();
    expect(await tasks.refresh()).toBeFalse();
    const id = updates[0]![0]!.id;
    await expect(tasks.stop(id)).rejects.toThrow("did not stop");
    await expect(tasks.stop(id)).rejects.toThrow("verify");
    expect(updates).toHaveLength(1);
    expect(requests.filter((req) => req.method === STOP)).toHaveLength(1);
  });

  test("polls until termination and stops probing older servers", async () => {
    const { tasks, requests, updates } = fixture([active, { data: [] }], 10);
    tasks.observe({ id: "cmd", processId: "process-one", status: "completed" });
    const deadline = Date.now() + 1500;
    while (updates.length < 2 && Date.now() < deadline) await Bun.sleep(10);
    expect(updates.at(-1)).toEqual([]);
    await Bun.sleep(30);
    expect(requests).toHaveLength(2);
    const old = fixture([new CodexRpcError(-32601, "Method not found")], 10);
    await old.tasks.refresh();
    old.tasks.observe({ id: "cmd", processId: "process-one" });
    await old.tasks.refresh();
    expect(old.requests).toHaveLength(1);
  });

  test("a detachment during an empty in-flight probe triggers a fresh read", async () => {
    const first = deferred();
    const { tasks, updates } = fixture([first.promise, active]);
    const pending = tasks.refresh();
    tasks.observe({ id: "cmd", processId: "process-one", status: "completed" });
    await Bun.sleep(80);
    first.resolve({ data: [] });
    await pending;
    const deadline = Date.now() + 1500;
    while (!updates.length && Date.now() < deadline) await Bun.sleep(10);
    expect(updates.at(-1)?.[0]?.toolUseId).toBe("cmd");
  });

  test("late responses cannot resurrect work after a thread switch or disposal", async () => {
    const first = deferred();
    const last = deferred();
    const { tasks, updates, change } = fixture([first.promise, active, last.promise]);
    const pending = tasks.refresh();
    change("new");
    await tasks.refresh();
    first.resolve({ data: [other] });
    await pending;
    expect(updates).toHaveLength(1);
    const final = tasks.refresh();
    tasks.dispose();
    last.resolve({ data: [other] });
    await final;
    expect(updates).toHaveLength(2);
    expect(updates.at(-1)).toEqual([]);
  });

  test("observeInteraction schedules refresh and clean() clears active thread terminals", async () => {
    const { tasks, updates, requests } = fixture([active, {}]);
    tasks.observeInteraction({
      threadId: "main",
      itemId: "cmd",
      processId: "process-one",
      stdin: "y\n",
    });
    const deadline = Date.now() + 1500;
    while (!updates.length && Date.now() < deadline) await Bun.sleep(10);
    expect(updates[0]).toHaveLength(1);
    expect(await tasks.clean()).toBeTrue();
    expect(requests.at(-1)).toEqual({ method: CLEAN, params: { threadId: "main" } });
    expect(updates.at(-1)).toEqual([]);
  });

  test("a custom agent publisher allows the session to merge terminal and agent snapshots", async () => {
    const emit = createSessionEmitter(
      (event) => {
        if (event.type === "tasks") throw new Error("should publish through session");
      },
      () => {},
    );
    const merged: KernelTask[][] = [];
    const { tasks, updates } = fixture([active]);
    await tasks.refresh();
    const activity = new CodexActivity(
      () => emit,
      () => "main",
      (agents) => merged.push([...updates.at(-1)!, ...agents]),
    );
    activity.notification("item/completed", {
      threadId: "main",
      item: {
        id: "agent",
        type: "subAgentActivity",
        agentThreadId: "child",
        kind: "started",
      },
    });
    expect(merged.at(-1)?.map((t) => t.kind)).toEqual(["command", "agent"]);
    activity.endTurn(true);
    expect(merged.at(-1)).toEqual(updates.at(-1)!);
  });
});
