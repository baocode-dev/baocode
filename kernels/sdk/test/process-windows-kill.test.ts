import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import {
  killAllTrackedProcessesSync,
  killProcessTreeBestEffort,
  killProcessTreeSync,
  killWindowsProcessTree,
  terminateProcessTree,
  trackManagedProcess,
} from "../src/process.ts";

// On Windows, `taskkill /T` and a bare PID can reach processes that are not
// ours. Only a child's own handle (`proc.kill()`) may end it.
//
// Nothing here starts or ends a real process: `Bun.spawn`, `Bun.spawnSync` and
// `process.kill` are stubbed and never call through, and the PID exists on no
// machine.
const PID = 2_147_483_646;

const platform = Object.getOwnPropertyDescriptor(process, "platform")!;
let commands: string[][];
let pidKills: number[];
let restore: Array<() => void>;

beforeEach(() => {
  commands = [];
  pidKills = [];
  Object.defineProperty(process, "platform", { ...platform, value: "win32" });
  const spawn = spyOn(Bun, "spawn").mockImplementation(((cmd: string[]) => {
    commands.push(cmd);
    return { pid: PID, exited: Promise.resolve(0), kill() {} };
  }) as never);
  const spawnSync = spyOn(Bun, "spawnSync").mockImplementation(((cmd: string[]) => {
    commands.push(cmd);
    return { exitCode: 0 };
  }) as never);
  const kill = spyOn(process, "kill").mockImplementation(((pid: number) => {
    pidKills.push(pid);
    return true;
  }) as never);
  restore = [spawn, spawnSync, kill].map((spy) => () => spy.mockRestore());
});

afterEach(() => {
  for (const undo of restore) undo();
  Object.defineProperty(process, "platform", platform);
});

/** A child of ours that ends only through its own handle. */
function child() {
  const events: string[] = [];
  let exit!: (code: number) => void;
  const proc = {
    pid: PID,
    exitCode: null as number | null,
    signalCode: null,
    exited: new Promise<number>((resolve) => {
      exit = resolve;
    }),
    stdin: { end: () => void events.push("stdin.end") },
    kill: () => {
      events.push("kill");
      proc.exitCode = 1;
      exit(1);
    },
  };
  return { proc: proc as never, events };
}

describe("ending processes on Windows", () => {
  test("terminateProcessTree closes stdin, then ends only the child's handle", async () => {
    const { proc, events } = child();
    expect(await terminateProcessTree(proc, { graceMs: 50 })).toBe(true);
    expect(events).toEqual(["stdin.end", "kill"]);
    expect(commands).toEqual([]);
    expect(pidKills).toEqual([]);
  });

  test("killProcessTreeBestEffort ends only the child's handle", async () => {
    const { proc, events } = child();
    killProcessTreeBestEffort(proc, { signal: "SIGKILL" });
    await Bun.sleep(10);
    expect(events).toContain("kill");
    expect(commands).toEqual([]);
    expect(pidKills).toEqual([]);
  });

  test("the exit hook ends each tracked child through its handle", () => {
    const { proc, events } = child();
    trackManagedProcess(proc);
    killAllTrackedProcessesSync();
    expect(events).toEqual(["kill"]);
    expect(commands).toEqual([]);
    expect(pidKills).toEqual([]);
  });

  test("a PID that is no child of ours is never signaled", async () => {
    killProcessTreeSync(PID);
    expect(await killWindowsProcessTree(PID, 50)).toBe(false);
    expect(commands).toEqual([]);
    expect(pidKills).toEqual([]);
  });

  test("a PID of a tracked child ends that child through its handle", async () => {
    const { proc, events } = child();
    const untrack = trackManagedProcess(proc);
    expect(await killWindowsProcessTree(PID, 50)).toBe(true);
    untrack();
    expect(events).toEqual(["kill"]);
    expect(commands).toEqual([]);
    expect(pidKills).toEqual([]);
  });
});
