import type { KernelTask } from "@baocode/kernel-sdk";
import { type CodexClient, CodexRpcError } from "./client.ts";

const RPC_TIMEOUT_MS = 3_000;
type Terminal = { processId: string; task: KernelTask };

function unsupported(error: unknown): boolean {
  return (
    error instanceof CodexRpcError &&
    (error.code === -32601 ||
      (error.code === -32600 &&
        /unknown variant|unknown method|method not found/i.test(error.message)))
  );
}

/**
 * A PTY id in commandExecution does not imply background execution. Only
 * Codex's thread-scoped list may introduce a stoppable task. Never signal the
 * OS pid: the CLI may be remote, and its process handles are opaque strings.
 */
export class CodexTerminals {
  private readonly starts = new Map<string, number>();
  private readonly stopping = new Map<string, Promise<void>>();
  private live = new Map<string, Terminal>();
  private timer?: ReturnType<typeof setTimeout>;
  private pending?: Promise<boolean>;
  private thread: string | null = null;
  private epoch = 0;
  private disabled = false;
  private dirty = false;
  private failures = 0;

  constructor(
    private readonly client: CodexClient,
    private readonly threadId: () => string | null,
    private readonly publish: (tasks: KernelTask[]) => void,
    private readonly pollMs = 3_000,
  ) {}

  private reset(thread: string | null): void {
    this.epoch++;
    clearTimeout(this.timer);
    this.thread = thread;
    this.starts.clear();
    this.dirty = false;
    this.pending = undefined;
    this.stopping.clear();
    this.failures = 0;
    if (this.live.size) {
      this.live.clear();
      this.publish([]);
    }
  }

  private current(): string | null {
    if (this.disabled || this.client.isClosed) return null;
    const thread = this.threadId();
    if (thread !== this.thread) this.reset(thread);
    return thread;
  }

  private schedule(delay: number): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.refresh(), delay);
    this.timer.unref?.();
  }

  observe(item: Record<string, unknown>): void {
    const thread = this.current();
    if (!thread || (item.threadId && item.threadId !== thread)) return;
    const id = item.id;
    if (typeof id === "string" && !this.starts.has(id)) {
      const started = item.startedAtMs;
      this.starts.set(
        id,
        typeof started === "number" && Number.isFinite(started) ? started : Date.now(),
      );
      if (this.starts.size > 256) this.starts.delete(this.starts.keys().next().value!);
    }
    if (typeof item.processId !== "string" || !item.processId) return;
    // Let foreground commands settle. A long-running command can enter the
    // background before the parent turn finishes.
    this.dirty = true;
    this.schedule(item.status === "inProgress" ? 500 : 50);
  }

  /** Handles `item/commandExecution/terminalInteraction` notifications to track interactive PTYs. */
  observeInteraction(params: Record<string, unknown>): void {
    const thread = this.current();
    if (!thread || (params.threadId && params.threadId !== thread)) return;
    const itemId = params.itemId;
    if (typeof itemId === "string" && itemId && !this.starts.has(itemId)) {
      this.starts.set(itemId, Date.now());
      if (this.starts.size > 256) this.starts.delete(this.starts.keys().next().value!);
    }
    if (typeof params.processId !== "string" || !params.processId) return;
    this.dirty = true;
    this.schedule(50);
  }

  /** Coalesce probes and keep the previous complete snapshot on partial reads. */
  async refresh(): Promise<boolean> {
    const thread = this.current();
    if (!thread) return false;
    if (this.pending) return this.pending;
    clearTimeout(this.timer);
    const epoch = this.epoch;
    this.dirty = false;
    const request = this.list(thread, epoch);
    this.pending = request;
    try {
      const ok = await request;
      if (epoch === this.epoch && thread === this.current()) {
        this.failures = ok ? 0 : this.failures + 1;
        // A command may have detached after this request began.
        if (this.dirty) this.schedule(50);
        else if (this.live.size && this.failures < 3) this.schedule(this.pollMs);
      }
      return ok;
    } finally {
      if (this.pending === request) this.pending = undefined;
    }
  }

  private async list(thread: string, epoch: number): Promise<boolean> {
    const next = new Map<string, Terminal>();
    const deadline = Date.now() + RPC_TIMEOUT_MS;
    const seen = new Set<string>();
    let cursor: string | undefined;
    for (let i = 0; i < 20; i++) {
      if (epoch !== this.epoch || thread !== this.current()) return false;
      const remaining = deadline - Date.now();
      if (remaining <= 0) return false;
      let page: { data?: Record<string, unknown>[]; nextCursor?: string | null };
      try {
        page = await this.client.request(
          "thread/backgroundTerminals/list",
          { threadId: thread, limit: 100, ...(cursor ? { cursor } : {}) },
          remaining,
        );
      } catch (error) {
        if (epoch === this.epoch && unsupported(error)) this.dispose();
        return false;
      }
      if (epoch !== this.epoch || thread !== this.current() || !Array.isArray(page?.data))
        return false;
      for (const row of page.data) {
        if (!row || (row.threadId && row.threadId !== thread)) continue;
        const { processId, command, itemId } = row;
        if (
          typeof processId !== "string" ||
          !processId ||
          typeof itemId !== "string" ||
          !itemId ||
          typeof command !== "string" ||
          !command
        )
          continue;
        const id = `terminal:${thread}:${itemId}:${processId}`;
        next.set(id, {
          processId,
          task: {
            id,
            kind: "command",
            description: command,
            status: "running",
            toolUseId: itemId,
            startedAt: this.live.get(id)?.task.startedAt ?? this.starts.get(itemId) ?? Date.now(),
            background: true,
            stoppable: true,
          },
        });
      }
      if (!page.nextCursor) {
        const changed =
          next.size !== this.live.size ||
          [...next].some(
            ([id, row]) => this.live.get(id)?.task.description !== row.task.description,
          );
        this.live = next;
        if (changed) this.publish([...next.values()].map((entry) => entry.task));
        return true;
      }
      if (typeof page.nextCursor !== "string" || seen.has(page.nextCursor)) return false;
      cursor = page.nextCursor;
      seen.add(cursor);
    }
    return false;
  }

  async stop(taskId: string): Promise<void> {
    const thread = this.current();
    if (!thread || !this.live.has(taskId)) return;
    const existing = this.stopping.get(taskId);
    if (existing) return existing;
    const job = this.terminate(thread, taskId, this.epoch);
    this.stopping.set(taskId, job);
    try {
      await job;
    } finally {
      if (this.stopping.get(taskId) === job) this.stopping.delete(taskId);
    }
  }

  /** Requests Codex to clean all background terminals on the active thread. */
  async clean(): Promise<boolean> {
    const thread = this.current();
    if (!thread) return false;
    const epoch = this.epoch;
    try {
      await this.client.request(
        "thread/backgroundTerminals/clean",
        { threadId: thread },
        RPC_TIMEOUT_MS,
      );
    } catch (error) {
      if (epoch === this.epoch && unsupported(error)) return false;
      return false;
    }
    if (epoch !== this.epoch || thread !== this.current()) return false;
    clearTimeout(this.timer);
    if (this.live.size) {
      this.live.clear();
      this.publish([]);
    }
    return true;
  }

  private async terminate(thread: string, id: string, epoch: number): Promise<void> {
    // Check the item as well as its process id immediately before termination.
    const ok = await this.refresh();
    if (epoch !== this.epoch || thread !== this.current()) return;
    if (!ok) throw new Error("Could not verify the Codex background terminal.");
    const entry = this.live.get(id);
    if (!entry) return;
    let result: { terminated: boolean };
    try {
      result = await this.client.request(
        "thread/backgroundTerminals/terminate",
        { threadId: thread, processId: entry.processId },
        RPC_TIMEOUT_MS,
      );
    } catch (error) {
      if (epoch !== this.epoch || thread !== this.current()) return;
      if (unsupported(error)) this.dispose();
      throw new Error("Could not terminate the Codex background terminal.");
    }
    if (epoch !== this.epoch || thread !== this.current()) return;
    if (this.pending) await this.pending;
    if (epoch !== this.epoch || thread !== this.current()) return;
    if (!result?.terminated) {
      await this.refresh();
      if (this.live.has(id)) throw new Error("Codex did not stop the background terminal.");
      return;
    }
    if (this.live.delete(id)) this.publish([...this.live.values()].map((row) => row.task));
    if (!this.live.size) clearTimeout(this.timer);
  }

  dispose(): void {
    this.disabled = true;
    this.reset(null);
  }
}
