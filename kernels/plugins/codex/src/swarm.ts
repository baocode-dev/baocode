import type { KernelHostContext } from "@baocode/kernel-sdk";
import { openCodex } from "./connection.ts";
import { visibleMessage } from "./items.ts";

interface Worker {
  conversationId: string;
  name: string;
  role: "worker";
  model?: string;
  brief?: string;
  status: "working" | "stopped" | "killed";
  currentActivity?: string;
  startedAt: number;
}

interface ChildThread {
  id: string;
  agentNickname?: string;
  parentThreadId?: string;
  status?: { type?: string };
  model?: string;
}

export function snapshot(id: string, workers: Worker[]) {
  const status = workers.some((w) => w.status === "working") ? "working" : "stopped";
  return {
    swarmId: id,
    title: "Codex",
    updatedAt: Date.now(),
    members: [{ name: "coordinator", conversationId: id, role: "coordinator", status }, ...workers],
    messages: workers.flatMap((w, i) =>
      w.currentActivity ? [{ agent: w.name, text: w.currentActivity, seq: i + 1 }] : [],
    ),
  };
}

export async function restoreSwarm(
  ctx: KernelHostContext,
  params: { sessionId: string; remoteSessionId?: string },
) {
  const parent = params.remoteSessionId || params.sessionId;
  const client = await openCodex(ctx);
  try {
    const { data } = await client.request<{ data: ChildThread[] }>("thread/list", {
      parentThreadId: parent,
      sourceKinds: ["subAgentThreadSpawn", "subAgent"],
      archived: false,
      limit: 100,
    });
    // Older CLIs may ignore the parent filter.
    const workers = (data ?? [])
      .filter((t) => t.parentThreadId === parent)
      .map((t, i): Worker => ({
        conversationId: t.id,
        role: "worker",
        name: t.agentNickname || "worker-" + (i + 1),
        model: t.model,
        startedAt: 0,
        status: t.status?.type === "active" ? "working" : "stopped",
      }));
    return workers.length ? snapshot(parent, workers) : null;
  } finally {
    await client.close();
  }
}

export async function readSwarmTranscript(
  ctx: KernelHostContext,
  { conversationId: threadId }: { conversationId: string },
) {
  const client = await openCodex(ctx);
  try {
    const { thread } = await client.request<{ thread: ChildThread }>("thread/read", { threadId });
    if (!thread?.parentThreadId || thread.id !== threadId) return [];
    const steps: Record<string, unknown>[] = [];
    let cursor: string | undefined;
    const seen = new Set<string>();
    do {
      const page = await client.request<{
        data: { items: Record<string, unknown>[] }[];
        nextCursor?: string;
      }>("thread/turns/list", {
        threadId,
        sortDirection: "desc",
        limit: 50,
        itemsView: "full",
        ...(cursor ? { cursor } : {}),
      });
      for (const turn of page.data ?? []) {
        for (const item of (turn.items ?? []).slice().reverse()) {
          const index = steps.length;
          if (item.type === "agentMessage" && visibleMessage(item))
            steps.push({ index, kind: "reply", title: "Codex", detail: visibleMessage(item) });
          else if (
            item.type === "reasoning" &&
            Array.isArray(item.summary) &&
            item.summary.length
          ) {
            steps.push({
              index,
              kind: "thought",
              title: "Reasoning",
              detail: item.summary.join("\n"),
            });
          } else if (
            ["commandExecution", "mcpToolCall", "fileChange", "webSearch"].includes(
              String(item.type),
            )
          ) {
            steps.push({
              index,
              kind: "tool",
              title: String(item.command ?? item.tool ?? item.query ?? item.type),
              detail: item.aggregatedOutput,
              isError: item.status === "failed",
            });
          }
        }
      }
      cursor = page.nextCursor;
      if (!cursor || seen.has(cursor)) break;
      seen.add(cursor);
    } while (steps.length < 1000 && seen.size < 20);
    return steps.reverse().map((step, index) => ({ ...step, index }));
  } finally {
    await client.close();
  }
}
