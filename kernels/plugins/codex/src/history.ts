import { splitPath, type ChatItem, type ImageAttachment } from "@baocode/kernel-sdk";
import { fileDiff, visibleMessage } from "./items.ts";

export interface HistoryTurn {
  id: string;
  startedAt?: number;
  completedAt?: number;
  status?: string;
  items?: Record<string, unknown>[];
}

export interface ThreadResult {
  model?: string;
  serviceTier?: string | null;
  reasoningEffort?: string | null;
  thread?: {
    id?: string;
    historyMode?: string;
    turns?: HistoryTurn[];
  };
  turnsBackwardsCursor?: string | null;
}

export interface TurnRef {
  itemId: string;
  turnId: string;
  /** All userMessage item IDs in this turn (including steered follow-ups). */
  userItemIds: string[];
}

export type Row = { id: string; item: ChatItem };

// Replay never performs edit hooks, opens approvals or charges usage again.
export function renderHistoryTurn(turn: HistoryTurn, rows: Row[]): TurnRef | undefined {
  let ref: TurnRef | undefined;
  for (const item of turn.items ?? []) {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) continue;
    switch (item.type) {
      case "userMessage": {
        const text: string[] = [];
        const images: ImageAttachment[] = [];
        for (const block of Array.isArray(item.content) ? item.content : []) {
          if (block?.type === "text" && typeof block.text === "string") text.push(block.text);
          if (block?.type === "image" && typeof block.url === "string") {
            const match = /^data:(image\/[\w.+-]+);base64,(.+)$/.exec(block.url);
            if (match) images.push({ mediaType: match[1], data: match[2] });
          }
        }
        const itemId = typeof item.clientId === "string" && item.clientId ? item.clientId : id;
        if (!ref) {
          ref = { itemId, turnId: turn.id, userItemIds: [itemId] };
        } else if (!ref.userItemIds.includes(itemId)) {
          ref.userItemIds.push(itemId);
        }
        rows.push({
          id: itemId,
          item: {
            t: "user",
            text: text.join("\n"),
            ...(images.length ? { images } : {}),
            ...(turn.startedAt ? { at: turn.startedAt * 1000 } : {}),
            ...(turn.completedAt ? { finishedAt: turn.completedAt * 1000 } : {}),
            ...(turn.status === "interrupted" ? { stopped: true } : {}),
          },
        });
        break;
      }
      case "agentMessage": {
        const text = visibleMessage(item);
        if (text) rows.push({ id, item: { t: "text", text, final: item.phase === "final_answer" } });
        break;
      }
      case "reasoning": {
        const summary = Array.isArray(item.summary) ? item.summary.join("\n\n") : "";
        if (summary) rows.push({ id, item: { t: "thinking", text: summary } });
        break;
      }
      case "commandExecution":
        rows.push({
          id,
          item: {
            t: "terminal",
            command: String(item.command ?? ""),
            output: typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : "",
            status: item.status === "completed" && !item.exitCode ? "succeeded" : "failed",
          },
        });
        break;
      case "fileChange":
        if (item.status !== "completed" || !Array.isArray(item.changes)) break;
        for (const [i, change] of item.changes.entries()) {
          if (typeof change?.path !== "string") continue;
          const { fileName, directory } = splitPath(change.path);
          rows.push({
            id: id + ":" + i,
            item: {
              t: "diff",
              fileName,
              directory,
              ...fileDiff(String(change.diff ?? ""), change.kind?.type),
            },
          });
        }
        break;
      case "mcpToolCall":
        rows.push({
          id,
          item: {
            t: "tool",
            kind: "mcp",
            target: "mcp__" + item.server + "__" + item.tool,
            status: item.status === "completed" ? "succeeded" : "failed",
          },
        });
        break;
      case "plan":
        rows.push({
          id,
          item: {
            t: "plan",
            path: "",
            text: String(item.text ?? ""),
            status: turn.status === "completed" ? "awaiting" : "sentBack",
          },
        });
        break;
      case "contextCompaction":
        rows.push({ id, item: { t: "notice", kind: "compaction", text: "Context compacted" } });
        break;
    }
  }
  return ref;
}
