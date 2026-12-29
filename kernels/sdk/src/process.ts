import { dlopen, FFIType } from "bun:ffi";

const WIN32_TASKKILL_TIMEOUT_MS = 4_000;
const DEFAULT_GRACE_MS = 1_500;
const FORCE_EXIT_WAIT_MS = 500;

interface TrackedProcessRecord {
  readonly pid: number;
  readonly proc: ReturnType<typeof Bun.spawn>;
  readonly detached: boolean;
  exited: boolean;
}

const TRACKED_PROCESSES_KEY = Symbol.for("baocode.kernel.trackedProcesses");

// Share the active subprocess registry across `runner.js` and any official
// plugin that inlined `@baocode/kernel-sdk` into its own bundle.
const trackedProcesses: Map<number, TrackedProcessRecord> = (() => {
  const g = globalThis as Record<PropertyKey, unknown>;
  const existing = g[TRACKED_PROCESSES_KEY];
  if (existing instanceof Map) {
    return existing as Map<number, TrackedProcessRecord>;
  }
  const map = new Map<number, TrackedProcessRecord>();
  g[TRACKED_PROCESSES_KEY] = map;
  return map;
})();

interface PosixPgrpLib {
  setpgid(pid: number, pgid: number): number;
  getpgrp(): number;
}

let posixPgrpAttempted = false;
let posixPgrpLib: PosixPgrpLib | null = null;
let cachedOwnPgid: number | null = null;

function loadPosixPgrpLib(): PosixPgrpLib | null {
  if (process.platform === "win32") return null;
  if (posixPgrpAttempted) return posixPgrpLib;
  posixPgrpAttempted = true;

  const candidates: Array<string | null> =
    process.platform === "darwin"
      ? ["libSystem.B.dylib"]
      : ["libc.so.6", "libc.musl-x86_64.so.1", "libc.musl-aarch64.so.1", null];

  for (const name of candidates) {
    try {
      const lib = dlopen(name as string, {
        setpgid: { args: [FFIType.i32, FFIType.i32], returns: FFIType.i32 },
        getpgrp: { args: [], returns: FFIType.i32 },
      });
      posixPgrpLib = {
        setpgid: (p: number, g: number) => lib.symbols.setpgid(p, g),
        getpgrp: () => lib.symbols.getpgrp(),
      };
      return posixPgrpLib;
    } catch {
      // Try next libc candidate.
    }
  }
  return null;
}

/**
 * Returns the current process's POSIX process group ID, or `null` on Windows
 * or when libc FFI is unavailable.
 */
export function getOwnProcessGroupId(): number | null {
  if (process.platform === "win32") return null;
  const lib = loadPosixPgrpLib();
  if (!lib) return cachedOwnPgid;
  try {
    const pgid = lib.getpgrp();
    if (pgid > 1) {
      cachedOwnPgid = pgid;
      return pgid;
    }
  } catch {
    // Ignore FFI errors.
  }
  return cachedOwnPgid;
}

/**
 * Places the current process in its own POSIX process group (`setpgid(0, 0)`)
 * so BaoCode can safely terminate the entire plugin host tree (including any
 * third-party plugin subprocesses spawned without `detached: true`) without
 * ever signaling BaoCode's own process group.
 *
 * No-op returning `null` on Windows.
 */
export function enterOwnProcessGroup(): number | null {
  if (process.platform === "win32") return null;
  const lib = loadPosixPgrpLib();
  if (!lib) return null;
  try {
    const before = lib.getpgrp();
    if (before === process.pid) {
      cachedOwnPgid = before;
      return before;
    }
    const rc = lib.setpgid(0, 0);
    const after = lib.getpgrp();
    if (rc === 0 || after === process.pid) {
      cachedOwnPgid = after > 1 ? after : process.pid;
      return cachedOwnPgid;
    }
    if (before > 1) cachedOwnPgid = before;
  } catch {
    // Best effort: fall back to descendant killing when setpgid is disallowed
    // (for example, if already a session leader).
  }
  return null;
}

function isSafeExternalPgid(pgid: number): boolean {
  if (process.platform === "win32") return false;
  if (!Number.isInteger(pgid) || pgid <= 1) return false;
  if (pgid === process.pid) return false;
  if (process.ppid > 1 && pgid === process.ppid) return false;
  const ownPgid = getOwnProcessGroupId();
  if (ownPgid !== null && pgid === ownPgid) return false;
  return true;
}

/**
 * Sends a signal to POSIX process group `-pgid` with strict guards preventing
 * signals to `pgid <= 1`, the current PID, parent PID, or the current process
 * group.
 */
export function killProcessGroupSafe(
  pgid: number,
  signal: NodeJS.Signals | number = "SIGTERM",
): boolean {
  if (!isSafeExternalPgid(pgid)) return false;
  try {
    process.kill(-pgid, signal);
    return true;
  } catch {
    return false;
  }
}

/**
 * Returns whether any live process remains in POSIX process group `pgid`.
 */
export function isProcessGroupAlive(pgid: number): boolean {
  if (!isSafeExternalPgid(pgid)) return false;
  try {
    process.kill(-pgid, 0);
    return true;
  } catch (err) {
    const code = (err as { code?: unknown } | null)?.code;
    return code === "EPERM";
  }
}

async function settledWithin(
  promise: Promise<unknown>,
  ms: number,
): Promise<boolean> {
  if (ms <= 0) return false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise.then(
        () => true,
        () => true,
      ),
      new Promise<boolean>((resolve) => {
        timer = setTimeout(() => resolve(false), ms);
        timer.unref?.();
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

/**
 * Terminates a Windows process tree via `taskkill /pid <pid> /T /F` without
 * flashing a console window.
 */
export async function killWindowsProcessTree(
  pid: number,
  timeoutMs = WIN32_TASKKILL_TIMEOUT_MS,
): Promise<boolean> {
  if (process.platform !== "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    const killer = Bun.spawn(["taskkill", "/pid", String(pid), "/T", "/F"], {
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
      windowsHide: true,
    });
    const settled = await settledWithin(killer.exited, timeoutMs);
    if (!settled) {
      try {
        killer.kill();
      } catch {
        // Ignore already-exited killer.
      }
      return false;
    }
    return (await killer.exited.catch(() => -1)) === 0;
  } catch {
    return false;
  }
}

/**
 * Registers a spawned child process with the runner-wide cleanup tracker so
 * teardown / `SIGTERM` / `stdin` EOF / `exit` can reap any subprocess tree
 * left behind by a plugin.
 */
export function trackManagedProcess(
  proc: ReturnType<typeof Bun.spawn>,
  opts?: { detached?: boolean },
): () => void {
  const pid = proc.pid;
  if (!Number.isInteger(pid) || pid <= 1) return () => {};
  const detached = opts?.detached ?? process.platform !== "win32";
  const record: TrackedProcessRecord = {
    pid,
    proc,
    detached,
    exited: false,
  };
  trackedProcesses.set(pid, record);
  void proc.exited
    .catch(() => -1)
    .finally(() => {
      record.exited = true;
      const current = trackedProcesses.get(pid);
      if (current !== record) return;
      // If a POSIX detached child exited cleanly without leaving group
      // survivors, unregister immediately; if reparented grandchildren remain
      // in its process group, keep the record so teardown/exit sweeps them.
      if (!detached || !isProcessGroupAlive(pid)) {
        trackedProcesses.delete(pid);
      }
    });
  return () => {
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
  };
}

/** Number of currently tracked managed subprocesses (including live orphan groups). */
export function getTrackedProcessCount(): number {
  return trackedProcesses.size;
}

/**
 * Spawns a child process via `Bun.spawn` with cross-platform process-tree
 * isolation:
 * - POSIX: defaults `detached: true` so the child leads its own process group
 *   (`pgid == child.pid`) while keeping piped stdio working normally, enabling
 *   atomic `-pgid` group cleanup of grandchildren (MCP servers, browsers, etc.).
 * - Windows: forces `windowsHide: true` and omits `detached` so the child
 *   never flashes a console and stays inside BaoCode's Win32 Job Object.
 * - Automatically registers the child with the runner-wide cleanup tracker.
 */
export function spawnProcessTree<
  T extends Parameters<typeof Bun.spawn>[1],
>(
  cmd: Parameters<typeof Bun.spawn>[0],
  options?: T,
): ReturnType<typeof Bun.spawn> {
  const isWindows = process.platform === "win32";
  const spawnOptions: Record<string, unknown> = {
    ...(options as Record<string, unknown> | undefined),
    windowsHide: (options as { windowsHide?: boolean } | undefined)?.windowsHide ?? true,
  };
  let detached = false;
  if (!isWindows) {
    detached = (options as { detached?: boolean } | undefined)?.detached ?? true;
    spawnOptions.detached = detached;
  } else {
    // Never pass `detached: true` on Windows: it can allocate/detach consoles
    // or interfere with Win32 Job Object inheritance.
    delete spawnOptions.detached;
  }

  // Call `Bun.spawn` directly through the global namespace so test harnesses
  // that stub `Bun.spawn` continue to observe every invocation.
  const proc = Bun.spawn(
    cmd,
    spawnOptions as Parameters<typeof Bun.spawn>[1],
  );
  trackManagedProcess(proc, { detached });
  return proc;
}

function listPosixDescendantsSync(rootPid: number): number[] {
  if (process.platform === "win32" || !Number.isInteger(rootPid) || rootPid <= 1) {
    return [];
  }
  try {
    const res = Bun.spawnSync(["ps", "-eo", "pid=,ppid="], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "ignore",
    });
    if (res.exitCode !== 0) return [];
    const text = new TextDecoder().decode(res.stdout);
    const childrenByParent = new Map<number, number[]>();
    for (const rawLine of text.split("\n")) {
      const line = rawLine.trim();
      if (!line) continue;
      const parts = line.split(/\s+/);
      if (parts.length < 2) continue;
      const child = Number.parseInt(parts[0], 10);
      const parent = Number.parseInt(parts[1], 10);
      if (
        !Number.isInteger(child) ||
        !Number.isInteger(parent) ||
        child <= 1 ||
        child === process.pid
      ) {
        continue;
      }
      const list = childrenByParent.get(parent);
      if (list) list.push(child);
      else childrenByParent.set(parent, [child]);
    }
    const out: number[] = [];
    const visited = new Set<number>([rootPid]);
    const queue = [rootPid];
    for (let head = 0; head < queue.length; head++) {
      const cur = queue[head];
      const children = childrenByParent.get(cur);
      if (!children) continue;
      for (const child of children) {
        if (!visited.has(child)) {
          visited.add(child);
          out.push(child);
          queue.push(child);
        }
      }
    }
    return out;
  } catch {
    return [];
  }
}

export interface TerminateProcessTreeOptions {
  /** Graceful wait before escalating to `SIGKILL` on POSIX (default 1500ms). */
  graceMs?: number;
  /** Skip polite `SIGTERM` and immediately send `SIGKILL`. */
  force?: boolean;
  /**
   * Whether the process owns its own POSIX process group (`pgid == pid`).
   * Defaults to the tracked metadata when available, else `true` on POSIX.
   */
  detached?: boolean;
  /** Optional non-blocking stdin close callback. */
  closeStdin?: () => unknown;
}

/**
 * Terminates a spawned child process and its entire descendant tree on all
 * platforms:
 * - Windows: runs `taskkill /pid <pid> /T /F` (with `windowsHide: true`) while
 *   the parent PID is still alive so `node.exe` / MCP grandchildren are reaped,
 *   then falls back to `proc.kill()`.
 * - POSIX: signals the child's entire process group (`kill(-pid, SIGTERM)`)
 *   and any discovered descendants, waits up to `graceMs`, and escalates to
 *   `SIGKILL` on both the process and `-pgid` whenever either the root or any
 *   reparented grandchild remains alive.
 */
export async function terminateProcessTree(
  proc: ReturnType<typeof Bun.spawn>,
  opts?: TerminateProcessTreeOptions,
): Promise<boolean> {
  const pid = proc.pid;
  const record = trackedProcesses.get(pid);
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const force = opts?.force === true;
  const detached =
    opts?.detached ?? record?.detached ?? process.platform !== "win32";

  const closeStdinQuietly = () => {
    if (opts?.closeStdin) {
      try {
        void Promise.resolve(opts.closeStdin()).catch(() => {});
      } catch {
        // Ignore already-closed stdin.
      }
      return;
    }
    const stdin = proc.stdin;
    if (stdin && typeof stdin !== "number" && typeof stdin.end === "function") {
      try {
        void Promise.resolve(stdin.end()).catch(() => {});
      } catch {
        // Ignore already-closed stdin.
      }
    }
  };

  if (process.platform === "win32") {
    // Kill the full process tree while the root PID is still alive so
    // grandchildren (`node.exe`, MCP servers) are discovered by taskkill /T.
    const killed = await killWindowsProcessTree(pid);
    closeStdinQuietly();
    let dead = killed && (await settledWithin(proc.exited, graceMs));
    if (!dead) {
      try {
        proc.kill();
      } catch {
        // Already exited.
      }
      dead = await settledWithin(proc.exited, graceMs);
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }

  closeStdinQuietly();

  const initialSignal: NodeJS.Signals = force ? "SIGKILL" : "SIGTERM";
  const preDescendants = detached ? [] : listPosixDescendantsSync(pid);
  for (let i = preDescendants.length - 1; i >= 0; i--) {
    try {
      process.kill(preDescendants[i], initialSignal);
    } catch {
      // Already exited.
    }
  }
  if (detached) {
    killProcessGroupSafe(pid, initialSignal);
  }
  try {
    proc.kill(initialSignal);
  } catch {
    // Already exited.
  }

  if (force) {
    const dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    if (detached && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (trackedProcesses.get(pid) === record && (!detached || !isProcessGroupAlive(pid))) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }

  let dead = await settledWithin(proc.exited, graceMs);

  // Even if the root exited quickly, give signaled grandchildren in its
  // process group a brief grace window before escalating to SIGKILL.
  if (dead && detached && isProcessGroupAlive(pid)) {
    const deadline = Date.now() + Math.min(graceMs, 400);
    while (Date.now() < deadline && isProcessGroupAlive(pid)) {
      await Bun.sleep(25);
    }
  }

  const groupSurvivors = detached && isProcessGroupAlive(pid);
  const remainingDescendants = detached ? [] : listPosixDescendantsSync(pid);
  if (!dead || groupSurvivors || remainingDescendants.length > 0) {
    for (let i = remainingDescendants.length - 1; i >= 0; i--) {
      try {
        process.kill(remainingDescendants[i], "SIGKILL");
      } catch {
        // Already exited.
      }
    }
    for (let i = preDescendants.length - 1; i >= 0; i--) {
      try {
        process.kill(preDescendants[i], "SIGKILL");
      } catch {
        // Already exited.
      }
    }
    if (detached) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (!dead) {
      try {
        proc.kill("SIGKILL");
      } catch {
        // Exited between check and kill.
      }
      dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    }
  }

  if (trackedProcesses.get(pid) === record && (!detached || !isProcessGroupAlive(pid))) {
    trackedProcesses.delete(pid);
  }
  return dead;
}

/**
 * Best-effort non-blocking process-tree kill for timeout/abort handlers and
 * synchronous cleanup hooks.
 */
export function killProcessTreeBestEffort(
  proc: ReturnType<typeof Bun.spawn>,
  opts?: { signal?: NodeJS.Signals; graceMs?: number; detached?: boolean },
): void {
  const pid = proc.pid;
  const record = trackedProcesses.get(pid);
  const signal = opts?.signal ?? "SIGTERM";
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const detached =
    opts?.detached ?? record?.detached ?? process.platform !== "win32";

  if (process.platform === "win32") {
    void killWindowsProcessTree(pid).then((killed) => {
      if (!killed) {
        try {
          proc.kill();
        } catch {
          // Already exited.
        }
      }
    });
    return;
  }

  if (detached) {
    killProcessGroupSafe(pid, signal);
  } else {
    const descendants = listPosixDescendantsSync(pid);
    for (let i = descendants.length - 1; i >= 0; i--) {
      try {
        process.kill(descendants[i], signal);
      } catch {
        // Already exited.
      }
    }
  }
  try {
    proc.kill(signal);
  } catch {
    // Already exited.
  }

  if (signal !== "SIGKILL" && graceMs > 0) {
    const timer = setTimeout(() => {
      const needsKill =
        (record ? !record.exited : true) ||
        (detached && isProcessGroupAlive(pid));
      if (!needsKill) return;
      if (detached) {
        killProcessGroupSafe(pid, "SIGKILL");
      } else {
        for (const desc of listPosixDescendantsSync(pid).reverse()) {
          try {
            process.kill(desc, "SIGKILL");
          } catch {
            // Ignore.
          }
        }
      }
      try {
        proc.kill("SIGKILL");
      } catch {
        // Ignore.
      }
    }, graceMs);
    timer.unref?.();
  }
}

/**
 * Synchronous hard kill of a process tree (for `process.on("exit")` last-resort
 * cleanup where async work cannot run).
 */
export function killProcessTreeSync(
  pid: number,
  opts?: { detached?: boolean },
): void {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid) return;
  if (process.platform === "win32") {
    try {
      Bun.spawnSync(["taskkill", "/pid", String(pid), "/T", "/F"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
        windowsHide: true,
      });
    } catch {
      try {
        process.kill(pid);
      } catch {
        // Already exited.
      }
    }
    return;
  }

  const detached = opts?.detached ?? true;
  if (detached) {
    killProcessGroupSafe(pid, "SIGKILL");
  } else {
    for (const desc of listPosixDescendantsSync(pid).reverse()) {
      try {
        process.kill(desc, "SIGKILL");
      } catch {
        // Already exited.
      }
    }
  }
  try {
    process.kill(pid, "SIGKILL");
  } catch {
    // Already exited.
  }
}

/**
 * Gracefully terminates every process still registered in the runner-wide
 * tracker, escalating to `SIGKILL` / `taskkill /T /F` so no plugin can leave
 * orphan subprocesses behind on shutdown.
 */
export async function terminateAllTrackedProcesses(
  graceMs = DEFAULT_GRACE_MS,
): Promise<void> {
  const records = [...trackedProcesses.values()];
  if (records.length === 0) return;
  await Promise.allSettled(
    records.map(async (record) => {
      if (record.exited) {
        if (record.detached && isProcessGroupAlive(record.pid)) {
          killProcessGroupSafe(record.pid, "SIGTERM");
          const deadline = Date.now() + Math.min(graceMs, 400);
          while (Date.now() < deadline && isProcessGroupAlive(record.pid)) {
            await Bun.sleep(25);
          }
          if (isProcessGroupAlive(record.pid)) {
            killProcessGroupSafe(record.pid, "SIGKILL");
          }
        }
        trackedProcesses.delete(record.pid);
        return;
      }
      await terminateProcessTree(record.proc, {
        graceMs,
        detached: record.detached,
      });
    }),
  );
}

/**
 * Synchronously hard-kills every process still registered in the runner-wide
 * tracker (intended for `process.on("exit")`).
 */
export function killAllTrackedProcessesSync(): void {
  const records = [...trackedProcesses.values()];
  trackedProcesses.clear();
  for (const record of records) {
    if (record.exited && (!record.detached || !isProcessGroupAlive(record.pid))) {
      continue;
    }
    killProcessTreeSync(record.pid, { detached: record.detached });
  }
}
