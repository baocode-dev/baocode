import type { KernelHostContext } from "@baocode/kernel-sdk";
import { openCodex } from "./connection.ts";
import { visibleMessage } from "./items.ts";

export interface Worker {
  conversationId: string;
  name: string;
  role: "worker";
  model?: string;
  brief?: string;
  status: "working" | "stopped" | "killed";
  currentActivity?: string;
  failure?: string;
  stepsCount?: number;
  totalTokens?: number;
  postsCount?: number;
  lastPostSeq?: number;
  startedAt: number;
}

export interface SwarmMessagePayload {
  agent: string;
  text: string;
  seq: number;
  time?: string;
}

interface ChildThread {
  id: string;
  agentNickname?: string;
  parentThreadId?: string;
  status?: { type?: string };
  model?: string;
}

const nextSeqBySwarm = new Map<string, number>();

/** Allocates a strictly monotonic board sequence number scoped to `swarmId`. */
export function allocateSwarmSeq(swarmId: string): number {
  const next = (nextSeqBySwarm.get(swarmId) ?? 0) + 1;
  nextSeqBySwarm.set(swarmId, next);
  return next;
}

/** Shared canonical worker name used by both live events and history restore. */
export function codexWorkerName(conversationId: string, nickname?: string): string {
  const sanitized = nickname
    ?.trim()
    .replace(/[^\p{L}\p{N}_-]+/gu, "-")
    .replace(/^-+|-+$/g, "");
  if (sanitized) return sanitized;
  const suffix = conversationId
    .replace(/[^a-zA-Z0-9_-]+/g, "")
    .slice(0, 8);
  return suffix ? `worker-${suffix}` : "worker";
}

/** Ensures worker names inside one snapshot never collide. */
export function assignUniqueWorkerName(
  conversationId: string,
  nickname: string | undefined,
  used: Set<string>,
): string {
  const base = codexWorkerName(conversationId, nickname);
  if (!used.has(base)) {
    used.add(base);
    return base;
  }
  const tag = conversationId.replace(/[^a-zA-Z0-9_-]+/g, "").slice(0, 8);
  if (tag) {
    const tagged = `${base}-${tag}`;
    if (!used.has(tagged)) {
      used.add(tagged);
      return tagged;
    }
  }
  let n = 2;
  while (used.has(`${base}-${n}`)) n++;
  const unique = `${base}-${n}`;
  used.add(unique);
  return unique;
}

export function snapshot(
  id: string,
  workers: Worker[],
  messages: SwarmMessagePayload[] = [],
) {
  const status = workers.some((w) => w.status === "working") ? "working" : "stopped";
  return {
    swarmId: id,
    title: "Codex",
    updatedAt: Date.now(),
    members: [
      { name: "coordinator", conversationId: id, role: "coordinator", status },
      ...workers,
    ],
    messages,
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
    const used = new Set<string>();
    const workers = (data ?? [])
      .filter((t) => t.parentThreadId === parent)
      .map(
        (t): Worker => ({
          conversationId: t.id,
          role: "worker",
          name: assignUniqueWorkerName(t.id, t.agentNickname, used),
          model: t.model,
          startedAt: 0,
          status: t.status?.type === "active" ? "working" : "stopped",
        }),
      );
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
          if (item.type === "agentMessage") {
            const visible = visibleMessage(item);
            if (visible) {
              steps.push({ index, kind: "reply", title: "Codex", detail: visible });
            }
          } else if (item.type === "reasoning") {
            const summary = Array.isArray(item.summary)
              ? item.summary.filter((s): s is string => typeof s === "string" && s.trim().length > 0)
              : [];
            const content = Array.isArray(item.content)
              ? item.content.filter((s): s is string => typeof s === "string" && s.trim().length > 0)
              : [];
            const detail = summary.length ? summary.join("\n") : content.join("\n");
            if (detail) {
              steps.push({
                index,
                kind: "thought",
                title: "Reasoning",
                detail,
              });
            }
          } else if (
            ["commandExecution", "mcpToolCall", "fileChange", "webSearch"].includes(
              String(item.type),
            )
          ) {
            const detail =
              typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : undefined;
            steps.push({
              index,
              kind: "tool",
              title: String(item.command ?? item.tool ?? item.query ?? item.type),
              ...(detail !== undefined ? { detail } : {}),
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
