import type {
  KernelCatalog,
  KernelHostContext,
  ProjectRecord,
  SessionRecord,
} from "@baocode/kernel-sdk";
import { CodexRpcError, type CodexClient } from "./client.ts";
import { collectHostSecrets, openCodex, redactDiagnostics } from "./connection.ts";
import type { HistoryTurn } from "./history.ts";
import { deleteRuleFingerprint } from "./rules.ts";
import { CodexSessionStateStore } from "./shared_contracts.ts";
import { isUnsupportedRpcMethodError } from "./tokens.ts";

const MAX_CATALOG_PAGES = 5;

export interface CodexThreadEntry {
  id?: string;
  name?: string | null;
  preview?: string | null;
  cwd?: string;
  path?: string | null;
  createdAt?: number;
  updatedAt?: number;
}

export function toSessionRecord(thread: CodexThreadEntry): SessionRecord | null {
  if (!thread.id || !thread.cwd) return null;
  const firstLine = thread.preview?.trim().split(/\r?\n/, 1)[0]?.trim() ?? "";
  const title = (thread.name?.trim() || firstLine || "Codex session").slice(0, 120);
  const seconds = thread.updatedAt ?? thread.createdAt ?? 0;
  return {
    id: thread.id,
    title,
    updatedAt: Math.round(seconds * 1000),
    cwd: thread.cwd,
    ...(thread.path ? { path: thread.path } : {}),
  };
}

export function groupThreadItemEntries(
  entries: ReadonlyArray<{
    turnId?: string;
    item?: Record<string, unknown>;
    startedAtMs?: number | null;
    completedAtMs?: number | null;
  }>,
): HistoryTurn[] {
  const ordered: HistoryTurn[] = [];
  const byTurn = new Map<string, HistoryTurn>();
  for (const entry of entries) {
    if (!entry || typeof entry.turnId !== "string" || !entry.turnId || !entry.item) continue;
    let turn = byTurn.get(entry.turnId);
    if (!turn) {
      // HistoryTurn.startedAt / completedAt are Unix seconds (renderHistoryTurn multiplies by 1000).
      // ThreadListEntry.startedAtMs / completedAtMs are Unix milliseconds.
      const startedAt =
        typeof entry.startedAtMs === "number"
          ? entry.startedAtMs > 1e11
            ? Math.floor(entry.startedAtMs / 1000)
            : entry.startedAtMs
          : undefined;
      const completedAt =
        typeof entry.completedAtMs === "number"
          ? entry.completedAtMs > 1e11
            ? Math.floor(entry.completedAtMs / 1000)
            : entry.completedAtMs
          : undefined;
      turn = {
        id: entry.turnId,
        ...(startedAt !== undefined ? { startedAt } : {}),
        ...(completedAt !== undefined ? { completedAt } : {}),
        items: [],
      };
      byTurn.set(entry.turnId, turn);
      ordered.push(turn);
    }
    turn.items!.push(entry.item);
  }
  return ordered;
}

export async function listCodexThreads(
  ctx: KernelHostContext,
  cwd?: string,
): Promise<SessionRecord[]> {
  let client: CodexClient | undefined;
  try {
    client = await openCodex(ctx);
    const records: SessionRecord[] = [];
    const cursors = new Set<string>();
    const ids = new Set<string>();
    let cursor: string | null | undefined = null;
    let supportsSortKey = true;
    for (let page = 0; page < MAX_CATALOG_PAGES; page++) {
      const params: Record<string, unknown> = { archived: false, limit: 100 };
      if (supportsSortKey) params.sortKey = "updated_at";
      if (cwd) params.cwd = cwd;
      if (cursor) params.cursor = cursor;
      let response: {
        data?: CodexThreadEntry[];
        nextCursor?: string | null;
      };
      try {
        response =
          (await client.request<{
            data?: CodexThreadEntry[];
            nextCursor?: string | null;
          }>("thread/list", params)) ?? {};
      } catch (err) {
        if (supportsSortKey && err instanceof CodexRpcError && err.code === -32602) {
          supportsSortKey = false;
          delete params.sortKey;
          response =
            (await client.request<{
              data?: CodexThreadEntry[];
              nextCursor?: string | null;
            }>("thread/list", params)) ?? {};
        } else {
          throw err;
        }
      }
      for (const thread of response.data ?? []) {
        const record = toSessionRecord(thread);
        if (record && !ids.has(record.id)) {
          ids.add(record.id);
          records.push(record);
        }
      }
      if (!response.nextCursor || cursors.has(response.nextCursor)) break;
      cursors.add(response.nextCursor);
      cursor = response.nextCursor;
    }

    records.sort((a, b) => b.updatedAt - a.updatedAt);
    return records;
  } catch (err) {
    ctx.log("warn", "Failed to list Codex threads", {
      error: redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(ctx),
      ),
    });
    return [];
  } finally {
    await client?.close();
  }
}

export async function deleteCodexThread(id: string, ctx: KernelHostContext): Promise<void> {
  const client = await openCodex(ctx);
  try {
    try {
      await client.request("thread/delete", { threadId: id });
    } catch (err) {
      if (
        isUnsupportedRpcMethodError(err) ||
        (err instanceof CodexRpcError && err.code === -32602)
      ) {
        await client.request("thread/archive", { threadId: id });
      } else {
        throw err;
      }
    }
  } finally {
    await client.close();
  }
  deleteRuleFingerprint(ctx.pluginDataDir, id);
  if (ctx.pluginDataDir) {
    new CodexSessionStateStore(ctx.pluginDataDir).deleteThread(id);
  }
}

export const codexCatalog: KernelCatalog = {
  delete: deleteCodexThread,
  async projects(ctx: KernelHostContext): Promise<ProjectRecord[]> {
    const sessions = await listCodexThreads(ctx);
    const byPath = new Map<string, SessionRecord[]>();
    for (const session of sessions) {
      const list = byPath.get(session.cwd) ?? [];
      list.push(session);
      byPath.set(session.cwd, list);
    }
    return [...byPath.entries()].map(([path, list]) => ({
      path,
      sessions: list.sort((a, b) => b.updatedAt - a.updatedAt),
    }));
  },
  async sessionsIn(cwd: string, ctx: KernelHostContext): Promise<SessionRecord[]> {
    return listCodexThreads(ctx, cwd);
  },
};
