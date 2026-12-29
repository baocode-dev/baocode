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

/**
 * Returns whether `pgid` is strictly safe to target with POSIX process-group
 * signals (`kill(-pgid, ...)`).
 *
 * Fail-closed: returns `false` when `ownPgid` is unknown (`null` / `<= 1`,
 * e.g. libc FFI unavailable) so callers degrade to per-PID descendant cleanup
 * rather than risking signaling BaoCode's own process group.
 */
export function isSafeExternalPgid(
  pgid: number,
  ownPgid: number | null = getOwnProcessGroupId(),
): boolean {
  if (process.platform === "win32") return false;
  if (!Number.isInteger(pgid) || pgid <= 1) return false;
  if (pgid === process.pid) return false;
  if (process.ppid > 1 && pgid === process.ppid) return false;
  if (
    ownPgid === null ||
    !Number.isInteger(ownPgid) ||
    ownPgid <= 1 ||
    pgid === ownPgid
  ) {
    return false;
  }
  return true;
}

function isSinglePidAlive(pid: number): boolean {
  if (process.platform === "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    const code = (err as { code?: unknown } | null)?.code;
    return code === "EPERM";
  }
}

function hasSubprocessExited(proc: ReturnType<typeof Bun.spawn>): boolean {
  return proc.exitCode !== null || proc.signalCode !== null;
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
      // Keep an exited record ONLY on POSIX when the child led an isolated
      // process group whose leader PID is dead (not reused) while reparented
      // grandchildren still remain in `-pid`.
      const hasLeaderlessOrphanGroup =
        process.platform !== "win32" &&
        detached &&
        !isSinglePidAlive(pid) &&
        isProcessGroupAlive(pid);
      if (!hasLeaderlessOrphanGroup) {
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
 * - Already-exited process guard: if `proc` already exited and has no active
 *   leaderless orphan-group record in the tracker, returns immediately without
 *   sending signals or invoking `taskkill` (preventing PID/PGID reuse kills).
 * - Windows: runs `taskkill /pid <pid> /T /F` (with `windowsHide: true`) while
 *   the parent PID is still alive so `node.exe` / MCP grandchildren are reaped,
 *   then falls back to `proc.kill()`. Never runs `taskkill` for exited procs.
 * - POSIX: signals the child's entire process group (`kill(-pid, SIGTERM)`)
 *   when `isSafeExternalPgid(pid)` holds (degrading to `ps` descendant kills
 *   if libc FFI is unavailable), waits up to `graceMs`, and escalates to
 *   `SIGKILL` while verifying a dead leader PID was not reused.
 */
export async function terminateProcessTree(
  proc: ReturnType<typeof Bun.spawn>,
  opts?: TerminateProcessTreeOptions,
): Promise<boolean> {
  const pid = proc.pid;
  const candidate = trackedProcesses.get(pid);
  const record = candidate?.proc === proc ? candidate : undefined;
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const force = opts?.force === true;
  const detached =
    opts?.detached ?? record?.detached ?? process.platform !== "win32";
  const alreadyExited = hasSubprocessExited(proc) || record?.exited === true;

  // Never signal or taskkill an already-exited process that is no longer
  // tracked (PID/PGID may have been recycled by the OS).
  if (alreadyExited && !record) {
    return true;
  }

  if (alreadyExited && record) {
    if (process.platform === "win32") {
      trackedProcesses.delete(pid);
      return true;
    }
    // POSIX leaderless orphan-group sweep: only signal `-pid` when the group
    // is safe, the leader PID itself is confirmed dead (not reused), and
    // members still exist in `-pid`.
    if (
      detached &&
      isSafeExternalPgid(pid) &&
      !isSinglePidAlive(pid) &&
      isProcessGroupAlive(pid)
    ) {
      killProcessGroupSafe(pid, force ? "SIGKILL" : "SIGTERM");
      if (!force) {
        const deadline = Date.now() + Math.min(graceMs, 400);
        while (
          Date.now() < deadline &&
          !isSinglePidAlive(pid) &&
          isProcessGroupAlive(pid)
        ) {
          await Bun.sleep(25);
        }
        if (!isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
          killProcessGroupSafe(pid, "SIGKILL");
        }
      }
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return true;
  }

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
    if (!dead && !hasSubprocessExited(proc)) {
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

  const useGroupKill = detached && isSafeExternalPgid(pid);
  const initialSignal: NodeJS.Signals = force ? "SIGKILL" : "SIGTERM";
  const preDescendants = useGroupKill ? [] : listPosixDescendantsSync(pid);
  for (let i = preDescendants.length - 1; i >= 0; i--) {
    try {
      process.kill(preDescendants[i], initialSignal);
    } catch {
      // Already exited.
    }
  }
  if (useGroupKill) {
    killProcessGroupSafe(pid, initialSignal);
  }
  try {
    proc.kill(initialSignal);
  } catch {
    // Already exited.
  }

  if (force) {
    const dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    const canKillGroup =
      useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
    if (canKillGroup) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (
      trackedProcesses.get(pid) === record &&
      (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))
    ) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }

  let dead = await settledWithin(proc.exited, graceMs);

  // Even if the root exited quickly, give signaled grandchildren in its
  // process group a brief grace window before escalating to SIGKILL, verifying
  // the dead leader PID was not reused in the interim.
  if (dead && useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
    const deadline = Date.now() + Math.min(graceMs, 400);
    while (
      Date.now() < deadline &&
      !isSinglePidAlive(pid) &&
      isProcessGroupAlive(pid)
    ) {
      await Bun.sleep(25);
    }
  }

  const groupSurvivors =
    useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
  const remainingDescendants =
    useGroupKill || dead ? [] : listPosixDescendantsSync(pid);
  if (!dead || groupSurvivors || remainingDescendants.length > 0) {
    for (let i = remainingDescendants.length - 1; i >= 0; i--) {
      try {
        process.kill(remainingDescendants[i], "SIGKILL");
      } catch {
        // Already exited.
      }
    }
    if (!dead) {
      for (let i = preDescendants.length - 1; i >= 0; i--) {
        try {
          process.kill(preDescendants[i], "SIGKILL");
        } catch {
          // Already exited.
        }
      }
    }
    if (groupSurvivors) {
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

  if (
    trackedProcesses.get(pid) === record &&
    (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))
  ) {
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
  const candidate = trackedProcesses.get(pid);
  const record = candidate?.proc === proc ? candidate : undefined;
  const signal = opts?.signal ?? "SIGTERM";
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const detached =
    opts?.detached ?? record?.detached ?? process.platform !== "win32";
  const alreadyExited = hasSubprocessExited(proc) || record?.exited === true;

  if (alreadyExited) {
    if (
      process.platform !== "win32" &&
      record &&
      detached &&
      isSafeExternalPgid(pid) &&
      !isSinglePidAlive(pid) &&
      isProcessGroupAlive(pid)
    ) {
      killProcessGroupSafe(pid, signal);
    }
    return;
  }

  if (process.platform === "win32") {
    void killWindowsProcessTree(pid).then((killed) => {
      if (!killed && !hasSubprocessExited(proc)) {
        try {
          proc.kill();
        } catch {
          // Already exited.
        }
      }
    });
    return;
  }

  const useGroupKill = detached && isSafeExternalPgid(pid);
  if (useGroupKill) {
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
      const rootExited = hasSubprocessExited(proc) || record?.exited === true;
      const groupAlive =
        useGroupKill && (!rootExited || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
      if (rootExited && !groupAlive) return;
      if (groupAlive) {
        killProcessGroupSafe(pid, "SIGKILL");
      } else if (!rootExited) {
        for (const desc of listPosixDescendantsSync(pid).reverse()) {
          try {
            process.kill(desc, "SIGKILL");
          } catch {
            // Ignore.
          }
        }
      }
      if (!rootExited) {
        try {
          proc.kill("SIGKILL");
        } catch {
          // Ignore.
        }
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
  opts?: { detached?: boolean; leaderExited?: boolean },
): void {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid) return;
  const leaderExited = opts?.leaderExited === true;
  if (process.platform === "win32") {
    if (leaderExited) return;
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
  const useGroupKill = detached && isSafeExternalPgid(pid);
  if (leaderExited) {
    if (useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    return;
  }
  if (useGroupKill) {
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
    const leaderExited = record.exited || hasSubprocessExited(record.proc);
    if (leaderExited) {
      if (
        process.platform !== "win32" &&
        record.detached &&
        !isSinglePidAlive(record.pid) &&
        isProcessGroupAlive(record.pid)
      ) {
        killProcessTreeSync(record.pid, { detached: true, leaderExited: true });
      }
      continue;
    }
    killProcessTreeSync(record.pid, { detached: record.detached });
  }
}
