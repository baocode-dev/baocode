import { afterEach, describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { findExecutable, type KernelHostContext } from "@baocode/kernel-sdk";
import {
  CodexClient,
  CodexRpcError,
  resolveCodexSpawnCommand,
  type CodexClientOptions,
} from "../src/client.ts";
import {
  checkCodexHealth,
  clearDefaultModeRequestUserInputArgCache,
  defaultModeRequestUserInputLaunchArgs,
  initializeCodex,
  isDefaultModeRequestUserInputArgUnsupported,
  markDefaultModeRequestUserInputArgUnsupported,
  openCodex,
  prepareCodexLaunchAuth,
  redactDiagnostics,
  resolveCodexBinary,
  shouldEnableDefaultModeRequestUserInput,
  verifyApiKeyProviderConfig,
  VERSION_TIMEOUT_MS,
} from "../src/connection.ts";
import {
  BAOCODE_API_KEY_ENV,
  BAOCODE_CUSTOM_PROVIDER_ID,
  codexClientRegistry,
  DEFAULT_OPENAI_API_BASE_URL,
  resolveCodexAuthConfig,
} from "../src/shared_contracts.ts";
import { writeFakeExecutable } from "./harness.ts";

const servers: Array<{ dir: string; client: CodexClient }> = [];
const extraDirs: string[] = [];
const extraPids: number[] = [];

afterEach(async () => {
  for (const { dir, client } of servers.splice(0)) {
    await client.close();
    rmSync(dir, { recursive: true, force: true });
  }
  await codexClientRegistry.stopAll();
  codexClientRegistry.resetForTest();
  clearDefaultModeRequestUserInputArgCache();
  for (const pid of extraPids.splice(0)) {
    try {
      process.kill(pid, "SIGKILL");
    } catch {
      // Already exited.
    }
  }
  for (const dir of extraDirs.splice(0)) {
    rmSync(dir, { recursive: true, force: true });
  }
});

// "bun app-server --stdio" runs app-server.ts in the child's working directory.
// Exercise real pipes without a shell, network, installed CLI or account.
function server(body: string, options: Partial<CodexClientOptions> = {}): CodexClient {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-rpc-"));
  writeFileSync(
    join(dir, "app-server.ts"),
    `
    import { createInterface } from "node:readline";
    import { writeSync } from "node:fs";
    const send = (obj) => writeSync(1, JSON.stringify(obj) + "\\r\\n");
    let pending;
    for await (const line of createInterface({ input: process.stdin })) {
      if (!line.trim()) continue;
      const msg = JSON.parse(line);
      const { method, id, params } = msg;
      ${body}
    }
  `,
  );
  const client = new CodexClient({
    executable: process.execPath,
    cwd: dir,
    requestTimeoutMs: 2_000,
    ...options,
  });
  servers.push({ dir, client });
  return client;
}

function makeTempDir(prefix = "baocode-conn-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  extraDirs.push(dir);
  return dir;
}

function makeHost(
  dir: string,
  overrides: Partial<KernelHostContext> = {},
): KernelHostContext {
  const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
  return {
    protocolVersion: 2,
    appVersion: "2.0.19",
    ...hostInfo,
    hostInfo,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "zh",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: {
      HOME: dir,
      USERPROFILE: dir,
      PATH: "",
      ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
    },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress() {},
    reportQuotaUpdated() {},
    reportStatusUpdated() {},
    reportAccountsUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      throw new Error("Unexpected download");
    },
    async forwardLoopback() {
      throw new Error("Unexpected forwardLoopback");
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    async mcpCall() {
      return null;
    },
    storeNote() {},
    async readStoreChain() {
      return { chain: [] };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
    ...overrides,
  };
}

describe("Codex app-server transport", () => {
  test("drains a split UTF-8 response and stderr without final newlines before reporting exit", async () => {
    const events: string[] = [];
    const client = server(
      `
      if (method === "wait") continue;
      const frame = Buffer.from(JSON.stringify({ id, result: "完毕🌍" }));
      writeSync(1, frame.subarray(0, -4));
      await Bun.sleep(10);
      writeSync(1, frame.subarray(-4));
      writeSync(2, "final diagnostic");
      process.exit(7);
    `,
      {
        onExit(code, tail) {
          events.push(`${code} ${tail}`);
          throw new Error("exit observer failed");
        },
      },
    );
    const [waiting, final] = await Promise.allSettled([
      client.request<string>("wait"),
      client.request<string>("last"),
    ]);
    expect(final).toEqual({ status: "fulfilled", value: "完毕🌍" });
    expect(waiting.status).toBe("rejected");
    if (waiting.status === "rejected") {
      expect(waiting.reason.message).toContain("code 7");
      expect(waiting.reason.message).not.toContain("final diagnostic");
    }
    expect(client.isClosed).toBe(true);
    await client.close();
    expect(events).toEqual(["7 final diagnostic"]);
  });

  test("isolates corrupt lines, rejected observers and failed request handlers", async () => {
    const seen: string[] = [];
    const client = server(
      `
      if (method === "trigger") {
        pending = id;
        writeSync(1, "banner\\n{invalid\\n");
        send({ method: "first" });
        send({ method: "second" });
        send({ method: "approval", id: "server" });
      } else if (id === "server") {
        send({ jsonrpc: "2.0", id: pending, result: msg.error.code });
      }
    `,
      {
        onLog() {
          throw new Error("log observer failed");
        },
        async onNotification(method) {
          seen.push(method);
          if (method === "first") throw new Error("notify failed");
        },
        onRequest() {
          throw new Error("request failed");
        },
      },
    );
    expect(await client.request<number>("trigger")).toBe(-32603);
    expect(seen).toEqual(["first", "second"]);
    expect(client.stderrTail).toContain("banner\n{invalid");
    expect(client.stderrTail).toContain("notify failed");
    expect(client.stderrTail).toContain("request failed");
  });

  test("answers unsupported server requests instead of leaving them pending", async () => {
    const client = server(`
      if (method) {
        pending = id;
        send({ id: 0, method: "tool" });
      } else {
        send({ id: pending, result: msg.error.code });
      }
    `);
    expect(await client.request<number>("trigger")).toBe(-32601);
  });

  test("correlates out-of-order replies and ignores stale replies after a timeout", async () => {
    const client = server(`
      if (method === "delayed") {
        pending = id;
      } else {
        if (pending) send({ id: pending, result: "late" });
        setTimeout(() => send({ id, result: params.value }), params.wait);
      }
    `);
    await expect(client.request("delayed", {}, 20)).rejects.toThrow("timed out: delayed");
    const results = await Promise.all([
      client.request<string>("echo", { value: "slow", wait: 20 }),
      client.request<string>("echo", { value: "fast", wait: 1 }),
    ]);
    expect(results).toEqual(["slow", "fast"]);
  });

  test("local serialization and remote protocol failures only reject their own requests", async () => {
    const client = server(`
      if (method === "unknown") send({ id, error: { code: -32601, message: "missing", data: 42 } });
      else if (method === "invalid") send({ id });
      else send({ id, result: params });
    `);
    const cyclic: Record<string, unknown> = {};
    cyclic.self = cyclic;
    await expect(client.request("cycle", cyclic)).rejects.toThrow("serialization failed");
    await expect(client.request("invalid")).rejects.toThrow("Malformed");
    const failure = await client.request("unknown").catch((error) => error);
    expect(failure).toBeInstanceOf(CodexRpcError);
    expect(failure).toMatchObject({ code: -32601, message: "missing", data: 42 });
    expect(await client.request("echo", { value: "ok" })).toEqual({ value: "ok" });
  });

  test("bounds retained diagnostics even for unterminated stderr", async () => {
    const client = server(`
      for (let i = 0; i < 250; i++) writeSync(2, "line-" + i + "\\n");
      writeSync(2, "a".repeat(65536) + "end");
      process.exit(1);
    `);
    await expect(client.request("noisy")).rejects.toThrow("exited");
    expect(client.stderrTail).toEndWith("end");
    expect(client.stderrTail.length).toBeLessThanOrEqual(32 * 1024);
  });

  test("rejects an already aborted signal before attempting to spawn", () => {
    const controller = new AbortController();
    controller.abort();
    expect(
      () =>
        new CodexClient({
          executable: "does-not-exist",
          signal: controller.signal,
        }),
    ).toThrow("aborted");
  });

  test("abort rejects all pending requests and intentional shutdown is idempotent", async () => {
    const controller = new AbortController();
    let unexpectedExit = false;
    const client = server(
      `
      if (method === "ready") send({ id, result: true });
    `,
      {
        signal: controller.signal,
        onExit() {
          unexpectedExit = true;
        },
      },
    );
    await client.request<boolean>("ready");
    const pending = Promise.allSettled([client.request("one"), client.request("two")]);
    controller.abort();
    expect(client.isClosed).toBe(true);
    const results = await pending;
    for (const result of results) {
      expect(result.status).toBe("rejected");
      if (result.status === "rejected") expect(result.reason.name).toBe("AbortError");
    }
    await expect(client.request("late")).rejects.toThrow("closed");
    await Promise.all([client.close(), client.close()]);
    expect(unexpectedExit).toBe(false);
  });

  test("reaps a stubborn process and its child process tree on close (cross-platform including Windows)", async () => {
    const client = server(`
      if (process.platform !== "win32") process.on("SIGTERM", () => {});
      setInterval(() => {}, 1000);
      if (method === "spawnChild") {
        const child = Bun.spawn([process.execPath, "-e", "setInterval(() => {}, 1000)"], {
          stdin: "ignore",
          stdout: "ignore",
          stderr: "ignore",
          windowsHide: true,
        });
        send({ id, result: { pid: process.pid, childPid: child.pid } });
      }
    `);
    const { pid, childPid } = await client.request<{ pid: number; childPid: number }>("spawnChild");
    extraPids.push(pid, childPid);
    expect(() => process.kill(pid, 0)).not.toThrow();
    expect(() => process.kill(childPid, 0)).not.toThrow();

    await client.close();

    expect(() => process.kill(pid, 0)).toThrow();
    if (process.platform === "win32") {
      // Windows terminate() runs `taskkill /pid <pid> /T /F`, reaping descendant processes too.
      expect(() => process.kill(childPid, 0)).toThrow();
    }
  });

  test("serializes concurrent stdin writes in strict FIFO order without frame corruption", async () => {
    const client = server(`
      if (method === "order") {
        if (!globalThis.__seq) globalThis.__seq = [];
        globalThis.__seq.push(params.seq);
        send({ id, result: { seq: params.seq, receivedAt: globalThis.__seq.length - 1, len: params.payload.length } });
      } else if (method === "dump") {
        send({ id, result: globalThis.__seq ?? [] });
      }
    `);
    const count = 40;
    const payload = "x".repeat(4096);
    const replies = await Promise.all(
      Array.from({ length: count }, (_, seq) =>
        client.request<{ seq: number; receivedAt: number; len: number }>("order", { seq, payload }),
      ),
    );
    expect(replies.map((r) => r.receivedAt)).toEqual(Array.from({ length: count }, (_, i) => i));
    expect(replies.every((r) => r.len === 4096)).toBe(true);
    expect(await client.request<number[]>("dump")).toEqual(
      Array.from({ length: count }, (_, i) => i),
    );
  });

  test("registers in codexClientRegistry, blocks spawns during maintenance lock, and unregisters on exit", async () => {
    const dir = makeTempDir("baocode-maint-");
    const spawnLog = join(dir, "spawns.txt");
    const exe = writeFakeExecutable(
      dir,
      "codex",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
appendFileSync(${JSON.stringify(spawnLog)}, "spawn:" + Date.now() + "\\n");
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "ping") process.stdout.write(JSON.stringify({ id: msg.id, result: "pong" }) + "\\n");
}
`,
    );

    const first = await CodexClient.create({ executable: exe, codexHome: dir });
    expect(await first.request<string>("ping")).toBe("pong");
    expect(codexClientRegistry.activeCount()).toBe(1);

    const timeline: string[] = [];
    let blockedCreatePromise: Promise<CodexClient> | undefined;

    await codexClientRegistry.withMaintenanceLock({ binaryPath: dir }, async () => {
      timeline.push("lock-acquired");
      // Existing matching client was stopped before fn entered.
      expect(first.isClosed).toBe(true);
      expect(codexClientRegistry.activeCount()).toBe(0);

      // Start a new client while the maintenance lock is held; it must wait.
      const beforeSpawns = readFileSync(spawnLog, "utf8").trim().split("\n").length;
      blockedCreatePromise = CodexClient.create({ executable: exe, codexHome: dir }).then((c) => {
        timeline.push("second-created");
        return c;
      });
      await Bun.sleep(60);
      const duringSpawns = readFileSync(spawnLog, "utf8").trim().split("\n").length;
      expect(duringSpawns).toBe(beforeSpawns);
      timeline.push("lock-releasing");
    });

    const second = await blockedCreatePromise!;
    expect(timeline).toEqual(["lock-acquired", "lock-releasing", "second-created"]);
    expect(await second.request<string>("ping")).toBe("pong");
    expect(codexClientRegistry.activeCount()).toBe(1);

    await second.close();
    expect(codexClientRegistry.activeCount()).toBe(0);
  });

  test("maintenance stop invokes onExit with maintenance reason to wake awaiting active sessions", async () => {
    const dir = makeTempDir("baocode-maint-exit-");
    const exe = writeFakeExecutable(
      dir,
      "codex",
      `import { createInterface } from "node:readline";
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "turn/start") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: { turn: { id: "t-1" } } }) + "\\n");
  }
}
`,
    );

    let exitCalled = false;
    let exitCode: number | null | undefined;
    let exitTail = "";
    let resolveTurnWaiter!: () => void;
    const turnWaiter = new Promise<void>((r) => {
      resolveTurnWaiter = r;
    });

    const client = await CodexClient.create({
      executable: exe,
      codexHome: dir,
      onExit(code, tail) {
        exitCalled = true;
        exitCode = code;
        exitTail = tail;
        resolveTurnWaiter();
      },
    });

    // Simulate an active turn whose turn/start already succeeded and now awaits completion/exit.
    expect(await client.request("turn/start", {})).toEqual({ turn: { id: "t-1" } });
    const inflightRpcError = client.request("hang/forever").then(
      () => null,
      (err) => err,
    );

    await codexClientRegistry.withMaintenanceLock({ binaryPath: dir }, async () => {
      expect(client.isClosed).toBe(true);
      expect(exitCalled).toBe(true);
      expect(exitCode).toBeNull();
      expect(exitTail).toContain("maintenance");
    });

    await turnWaiter;
    const err = await inflightRpcError;
    expect(err).toBeInstanceOf(Error);
    expect((err as Error).message).toContain("maintenance");
    expect(codexClientRegistry.activeCount()).toBe(0);
  });

  test("keeps client registered during close() until process exits so maintenance locks wait, and preserves registration on strictTerminate failure", async () => {
    const dir = makeTempDir("baocode-unreg-order-");
    const exe = writeFakeExecutable(
      dir,
      "codex",
      `import { createInterface } from "node:readline";
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "ping") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: process.pid }) + "\\n");
  }
}
`,
    );

    // 1. Ordinary close() in progress: activeCount() stays 1 and maintenance lock must wait for exit.
    const client = await CodexClient.create({ executable: exe, codexHome: dir });
    const pid = await client.request<number>("ping");
    expect(codexClientRegistry.activeCount()).toBe(1);

    let releaseTerminate!: () => void;
    const terminateGate = new Promise<void>((r) => {
      releaseTerminate = r;
    });
    const internal = client as unknown as {
      terminateProcess: (proc: unknown, strict?: boolean) => Promise<boolean>;
    };
    const origTerminateProcess = internal.terminateProcess.bind(client);
    internal.terminateProcess = async (proc, strict) => {
      await terminateGate;
      return origTerminateProcess(proc, strict);
    };

    const closing = client.close();
    expect(client.isClosed).toBe(true);
    // Process has not exited yet, so registry must still hold this client.
    expect(codexClientRegistry.activeCount()).toBe(1);

    let maintEntered = false;
    const maintPromise = codexClientRegistry.withMaintenanceLock({ binaryPath: dir }, async () => {
      maintEntered = true;
      expect(codexClientRegistry.activeCount()).toBe(0);
      expect(() => process.kill(pid, 0)).toThrow();
    });

    await Bun.sleep(50);
    expect(maintEntered).toBe(false);
    expect(codexClientRegistry.activeCount()).toBe(1);

    releaseTerminate();
    await Promise.all([closing, maintPromise]);
    expect(maintEntered).toBe(true);
    expect(codexClientRegistry.activeCount()).toBe(0);

    // 2. strictTerminate failure must preserve registration so maintenance fails closed and knows process is still live.
    const stuckClient = await CodexClient.create({ executable: exe, codexHome: dir });
    const stuckPid = await stuckClient.request<number>("ping");
    const stuckInternal = stuckClient as unknown as {
      terminateProcess: (proc: unknown, strict?: boolean) => Promise<boolean>;
    };
    const origStuckTerminate = stuckInternal.terminateProcess.bind(stuckClient);
    stuckInternal.terminateProcess = async (_proc, strict) => {
      if (strict) {
        throw new Error(`Codex app-server (pid ${stuckPid}) failed to terminate`);
      }
      return false;
    };

    let stuckMaintRan = false;
    await expect(
      codexClientRegistry.withMaintenanceLock({ binaryPath: dir }, async () => {
        stuckMaintRan = true;
      }),
    ).rejects.toThrow("failed to terminate");
    expect(stuckMaintRan).toBe(false);
    expect(codexClientRegistry.activeCount()).toBe(1);

    // Restore real terminateProcess and clean up the live process.
    stuckInternal.terminateProcess = origStuckTerminate;
    await origStuckTerminate((stuckClient as unknown as { proc: unknown }).proc, true);
    await Bun.sleep(20);
    expect(codexClientRegistry.activeCount()).toBe(0);
  });

  test("CodexClient.create kills slipped spawn and retries when tryRegister returns null", async () => {
    const dir = makeTempDir("baocode-tryreg-");
    const pidLog = join(dir, "pids.txt");
    const exe = writeFakeExecutable(
      dir,
      "codex",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
appendFileSync(${JSON.stringify(pidLog)}, String(process.pid) + "\\n");
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "ping") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: process.pid }) + "\\n");
  }
}
`,
    );

    const origTryRegister = codexClientRegistry.tryRegister.bind(codexClientRegistry);
    const origSpawn = Bun.spawn;
    const spawnedPids: number[] = [];
    let attempts = 0;
    codexClientRegistry.tryRegister = (entry) => {
      attempts++;
      if (attempts === 1) return null;
      return origTryRegister(entry);
    };
    (Bun as { spawn: typeof Bun.spawn }).spawn = ((...args: Parameters<typeof Bun.spawn>) => {
      const proc = origSpawn(...args);
      if (typeof proc.pid === "number") spawnedPids.push(proc.pid);
      return proc;
    }) as typeof Bun.spawn;
    try {
      const client = await CodexClient.create({ executable: exe, codexHome: dir });
      const livePid = await client.request<number>("ping");
      expect(attempts).toBe(2);
      expect(spawnedPids.length).toBe(2);
      const slippedPid = spawnedPids[0]!;
      expect(slippedPid).not.toBe(livePid);
      expect(spawnedPids[1]).toBe(livePid);
      // The first process that lost the tryRegister race must already be dead.
      expect(() => process.kill(slippedPid, 0)).toThrow();
      expect(codexClientRegistry.activeCount()).toBe(1);
      await client.close();
      expect(codexClientRegistry.activeCount()).toBe(0);
    } finally {
      codexClientRegistry.tryRegister = origTryRegister;
      (Bun as { spawn: typeof Bun.spawn }).spawn = origSpawn;
    }
  });

  test("drops timed-out queued requests instead of writing stale frames after writeChain unblocks", async () => {
    const dir = makeTempDir("baocode-stale-write-");
    const receivedLog = join(dir, "received.jsonl");
    const exe = writeFakeExecutable(
      dir,
      "codex",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  appendFileSync(${JSON.stringify(receivedLog)}, JSON.stringify(msg) + "\\n");
  if (msg.method === "turn/start") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: { tag: msg.params?.tag } }) + "\\n");
  } else if (msg.method === "dump") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: "ok" }) + "\\n");
  }
}
`,
    );

    // 1. Queued behind maintenance lock while startup is blocked: timed-out request must never hit stdin.
    let client!: CodexClient;
    let releaseLock!: () => void;
    const lockEntered = new Promise<void>((r) => {
      void codexClientRegistry.withMaintenanceLock({ binaryPath: dir }, async () => {
        r();
        await new Promise<void>((done) => {
          releaseLock = done;
        });
      });
    });
    await lockEntered;

    client = new CodexClient({ executable: exe, codexHome: dir, requestTimeoutMs: 2_000 });
    await expect(
      client.request("turn/start", { tag: "timed-out-during-startup" }, 40),
    ).rejects.toThrow("timed out: turn/start");
    releaseLock();

    // 2. Also block writeChain directly with a pending write step, time out a queued turn/start, then unblock.
    const liveResult = await client.request<{ tag: string }>("turn/start", { tag: "live-1" });
    expect(liveResult).toEqual({ tag: "live-1" });

    let releaseWriteGate!: () => void;
    const writeGate = new Promise<void>((r) => {
      releaseWriteGate = r;
    });
    const internal = client as unknown as { writeChain: Promise<void> };
    internal.writeChain = internal.writeChain.then(() => writeGate);

    const timedOutQueued = client.request("turn/start", { tag: "timed-out-in-queue" }, 40);
    await expect(timedOutQueued).rejects.toThrow("timed out: turn/start");
    releaseWriteGate();

    const afterUnblock = await client.request<{ tag: string }>("turn/start", { tag: "live-2" });
    expect(afterUnblock).toEqual({ tag: "live-2" });
    await client.request("dump");
    await client.close();

    const seenTags = readFileSync(receivedLog, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line) as { method?: string; params?: { tag?: string } })
      .filter((m) => m.method === "turn/start")
      .map((m) => m.params?.tag);
    expect(seenTags).toEqual(["live-1", "live-2"]);
  });

  test("initialize negotiates 0.180.0 capabilities and persists InitializeResponse including codexHome", async () => {
    const dir = makeTempDir("baocode-init-");
    let capturedInit: Record<string, unknown> | undefined;
    const client = server(`
      if (method === "initialize") {
        send({
          id,
          result: {
            userAgent: "codex-cli/0.180.0",
            codexHome: ${JSON.stringify(dir)},
            platformFamily: process.platform === "win32" ? "windows" : "unix",
            platformOs: process.platform,
            receivedCapabilities: params.capabilities,
          },
        });
      }
    `);
    const host = makeHost(dir);
    const res = await initializeCodex(client, host);
    capturedInit = res;
    expect(capturedInit.receivedCapabilities).toEqual({
      experimentalApi: true,
      requiredHumanApproval: true,
      requestAttestation: false,
    });
    expect(client.initializeResponse?.userAgent).toBe("codex-cli/0.180.0");
    expect(client.serverCodexHome).toBe(dir);
  });

  test("unwraps Windows codex.cmd shim directly to native codex.exe or node + codex.js", () => {
    const dir = makeTempDir("baocode-codex-win-");
    const binDir = join(dir, "npm");
    const codexPkg = join(binDir, "node_modules", "@openai", "codex");
    const codexJs = join(codexPkg, "bin", "codex.js");
    const nativeExe = join(
      binDir,
      "node_modules",
      "@openai",
      "codex-win32-x64",
      "vendor",
      "x86_64-pc-windows-msvc",
      "bin",
      "codex.exe",
    );
    const nodeExe = join(binDir, "node.exe");
    const posixShim = join(binDir, "codex");
    const cmdShim = join(binDir, "codex.cmd");

    mkdirSync(join(codexPkg, "bin"), { recursive: true });
    mkdirSync(
      join(
        binDir,
        "node_modules",
        "@openai",
        "codex-win32-x64",
        "vendor",
        "x86_64-pc-windows-msvc",
        "bin",
      ),
      { recursive: true },
    );
    writeFileSync(codexJs, "// codex launcher\n");
    writeFileSync(nodeExe, "");
    writeFileSync(posixShim, "#!/bin/sh\n");
    writeFileSync(
      cmdShim,
      '@ECHO off\r\n"%_prog%"  "%dp0%\\node_modules\\@openai\\codex\\bin\\codex.js" %*\r\n',
    );
    writeFileSync(join(binDir, "codex.ps1"), "# ps1\r\n");

    const args = [
      "app-server",
      "--stdio",
      "-c",
      'mcp_servers.baocode={url = "http://127.0.0.1:54354/mcp/0/baocode", enabled = true, required = false, bearer_token_env_var = "BAOCODE_MCP_TOKEN_BAOCODE"}',
    ];

    const discovered = findExecutable("codex", {
      platform: "win32",
      env: { PATH: binDir, PATHEXT: ".COM;.EXE;.BAT;.CMD" },
      homeDir: dir,
    });
    expect(discovered).toBe(cmdShim);

    const viaNode = resolveCodexSpawnCommand(discovered!, args, {
      platform: "win32",
      arch: "x64",
      env: { PATH: "" },
    });
    expect(viaNode.command).toBe(nodeExe);
    expect(viaNode.args).toEqual([codexJs, ...args]);

    writeFileSync(nativeExe, "");
    for (const entry of [discovered!, posixShim]) {
      const viaNative = resolveCodexSpawnCommand(entry, args, {
        platform: "win32",
        arch: "x64",
        env: { PATH: "" },
      });
      expect(viaNative.command).toBe(nativeExe);
      expect(viaNative.args).toEqual(args);
      expect(viaNative.env).toEqual({ CODEX_MANAGED_PACKAGE_ROOT: codexPkg });
    }
  });
});

describe("Codex connection & authMode isolation", () => {
  test("resolveCodexBinary honors binaryPath, preferSystemCli, and falls back past broken managed copies", () => {
    const dir = makeTempDir("baocode-resolve-");
    const pathBinDir = join(dir, "sys-bin");
    mkdirSync(pathBinDir, { recursive: true });
    const pathCodex = writeFakeExecutable(pathBinDir, "codex", "console.log('path');");

    const managedBinDir = join(dir, "codex-cli", "node_modules", ".bin");
    mkdirSync(managedBinDir, { recursive: true });
    const managedCodex = writeFakeExecutable(managedBinDir, "codex", "console.log('managed');");

    const explicitDir = join(dir, "explicit");
    mkdirSync(explicitDir, { recursive: true });
    const explicitCodex = writeFakeExecutable(explicitDir, "codex", "console.log('explicit');");

    const baseEnv = {
      HOME: dir,
      USERPROFILE: dir,
      PATH: pathBinDir,
      ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
    };

    // 1. Explicit binaryPath always takes precedence; broken explicit path does not fall back.
    expect(
      resolveCodexBinary(makeHost(dir, { config: { binaryPath: explicitCodex }, env: baseEnv })),
    ).toBe(explicitCodex);
    expect(
      resolveCodexBinary(
        makeHost(dir, { config: { binaryPath: join(dir, "missing-codex") }, env: baseEnv }),
      ),
    ).toBeNull();

    // 2. Default preferSystemCli=false picks valid managed CLI over PATH.
    expect(resolveCodexBinary(makeHost(dir, { config: {}, env: baseEnv }))).toBe(managedCodex);

    // 3. preferSystemCli=true picks PATH over managed CLI.
    expect(
      resolveCodexBinary(makeHost(dir, { config: { preferSystemCli: true }, env: baseEnv })),
    ).toBe(pathCodex);

    // 4. Broken managed copy (0-byte native exe + broken .cmd shim missing target JS) falls back to PATH.
    const brokenNativeDir = join(dir, "codex-cli", "bin");
    mkdirSync(brokenNativeDir, { recursive: true });
    writeFileSync(
      join(brokenNativeDir, process.platform === "win32" ? "codex.exe" : "codex"),
      "",
      { mode: 0o755 },
    );
    if (process.platform === "win32") {
      rmSync(join(managedBinDir, "codex.mjs"), { force: true });
      writeFileSync(
        managedCodex,
        '@echo off\r\n"%dp0%\\..\\@openai\\codex\\bin\\codex.js" %*\r\n',
        "utf8",
      );
    } else {
      writeFileSync(
        managedCodex,
        "#!/bin/sh\nexec node \"$basedir/../@openai/codex/bin/codex.js\" \"$@\"\n",
        { mode: 0o755 },
      );
    }
    expect(resolveCodexBinary(makeHost(dir, { config: {}, env: baseEnv }))).toBe(pathCodex);

    // 5. Desktop fallback (WindowsApps on win32) when managed & PATH are absent.
    if (process.platform === "win32") {
      const localAppData = join(dir, "localappdata");
      const winApps = join(localAppData, "Microsoft", "WindowsApps");
      mkdirSync(winApps, { recursive: true });
      const desktopExe = join(winApps, "codex.exe");
      writeFileSync(desktopExe, "placeholder", "utf8");
      const desktopHost = makeHost(dir, {
        pluginDataDir: join(dir, "empty-data"),
        config: {},
        env: {
          HOME: dir,
          USERPROFILE: dir,
          PATH: "",
          PATHEXT: ".COM;.EXE;.BAT;.CMD",
          LOCALAPPDATA: localAppData,
        },
      });
      expect(resolveCodexBinary(desktopHost)).toBe(desktopExe);
    }
  });

  test("shouldEnableDefaultModeRequestUserInput respects config.toml, extraArgs, and binary failure cache", () => {
    const dir = makeTempDir("baocode-dmrui-");
    expect(shouldEnableDefaultModeRequestUserInput(dir, [])).toBe(true);

    // Commented out or unrelated section does not disable.
    writeFileSync(
      join(dir, "config.toml"),
      `[other]\ndefault_mode_request_user_input = false\n[features]\n# default_mode_request_user_input = false\n`,
    );
    expect(shouldEnableDefaultModeRequestUserInput(dir, [])).toBe(true);

    // Explicit [features] false disables.
    writeFileSync(
      join(dir, "config.toml"),
      `[features]\ndefault_mode_request_user_input = false\n`,
    );
    expect(shouldEnableDefaultModeRequestUserInput(dir, [])).toBe(false);
    // Explicit extraArgs re-enable overrides config.toml.
    expect(
      shouldEnableDefaultModeRequestUserInput(dir, [
        "-c",
        "features.default_mode_request_user_input=true",
      ]),
    ).toBe(true);

    // Dotted top-level false disables.
    writeFileSync(
      join(dir, "config.toml"),
      `features.default_mode_request_user_input = false\n`,
    );
    expect(shouldEnableDefaultModeRequestUserInput(dir, [])).toBe(false);

    // Inline table false disables.
    writeFileSync(
      join(dir, "config.toml"),
      `features = { default_mode_request_user_input = false }\n`,
    );
    expect(shouldEnableDefaultModeRequestUserInput(dir, [])).toBe(false);

    // extraArgs disable forms without config.toml.
    rmSync(join(dir, "config.toml"));
    expect(
      shouldEnableDefaultModeRequestUserInput(dir, [
        "--disable",
        "default_mode_request_user_input",
      ]),
    ).toBe(false);
    expect(
      shouldEnableDefaultModeRequestUserInput(dir, [
        "--disable=default_mode_request_user_input",
      ]),
    ).toBe(false);
    expect(
      shouldEnableDefaultModeRequestUserInput(dir, [
        "-c",
        "features.default_mode_request_user_input=false",
      ]),
    ).toBe(false);

    // Per-binary unsupported failure cache.
    const binA = join(dir, "codex-a.exe");
    const binB = join(dir, "codex-b.exe");
    expect(defaultModeRequestUserInputLaunchArgs(binA, dir, [])).toEqual([
      "-c",
      "features.default_mode_request_user_input=true",
    ]);
    markDefaultModeRequestUserInputArgUnsupported(binA);
    expect(isDefaultModeRequestUserInputArgUnsupported(binA)).toBe(true);
    expect(isDefaultModeRequestUserInputArgUnsupported(binB)).toBe(false);
    expect(defaultModeRequestUserInputLaunchArgs(binA, dir, [])).toEqual([]);
    expect(defaultModeRequestUserInputLaunchArgs(binB, dir, [])).toEqual([
      "-c",
      "features.default_mode_request_user_input=true",
    ]);
    clearDefaultModeRequestUserInputArgCache(binA);
    expect(isDefaultModeRequestUserInputArgUnsupported(binA)).toBe(false);
  });

  test("authMode=apiKey isolates apikey-home, never touches OAuth slots, enforces HTTPS and rejects conflicting extraArgs", async () => {
    expect(VERSION_TIMEOUT_MS).toBe(8_000);
    const dir = makeTempDir("baocode-apikey-");
    const oauthHome = join(dir, "accounts", "acct-oauth", "codex-home");
    mkdirSync(oauthHome, { recursive: true });
    const oauthAuthPath = join(oauthHome, "auth.json");
    writeFileSync(oauthAuthPath, JSON.stringify({ tokens: { access_token: "oauth-tok" } }));
    writeFileSync(
      join(dir, "accounts.json"),
      JSON.stringify({ version: 1, activeAccountId: "acct-oauth", accounts: [] }),
    );
    const oauthHashBefore = createHash("sha256").update(readFileSync(oauthAuthPath)).digest("hex");

    const spawnRecord = join(dir, "spawn-record.json");
    const fakeBin = writeFakeExecutable(
      dir,
      "codex",
      `import { writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) {
  console.log("codex-cli 0.180.0");
  process.exit(0);
}
writeFileSync(${JSON.stringify(spawnRecord)}, JSON.stringify({
  argv: process.argv.slice(2),
  codexHome: process.env.CODEX_HOME,
  baocodeKey: process.env.${BAOCODE_API_KEY_ENV},
  openaiKey: process.env.OPENAI_API_KEY ?? null,
}));
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "initialize") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: { userAgent: "codex/0.180.0", codexHome: process.env.CODEX_HOME } }) + "\\n");
  }
}
`,
    );

    const secretKey = "sk-custom-gateway-sentinel-987654321";

    // Missing API key -> checkCodexHealth fails & openCodex rejects.
    const missingKeyHost = makeHost(dir, {
      config: { binaryPath: fakeBin, authMode: "apiKey" },
      secrets: {},
    });
    expect((await checkCodexHealth(missingKeyHost)).status).toBe("failed");
    await expect(openCodex(missingKeyHost)).rejects.toThrow("API Key is required");

    // Non-loopback HTTP -> rejected.
    const httpHost = makeHost(dir, {
      config: { binaryPath: fakeBin, authMode: "apiKey", apiBaseUrl: "http://example.com/v1" },
      secrets: { apiKey: secretKey },
    });
    expect((await checkCodexHealth(httpHost)).status).toBe("failed");
    await expect(openCodex(httpHost)).rejects.toThrow("https://");

    // Embedded credentials in URL -> rejected.
    const credUrlHost = makeHost(dir, {
      config: {
        binaryPath: fakeBin,
        authMode: "apiKey",
        apiBaseUrl: "https://user:pass@gateway.example/v1",
      },
      secrets: { apiKey: secretKey },
    });
    expect((await checkCodexHealth(credUrlHost)).status).toBe("failed");
    await expect(openCodex(credUrlHost)).rejects.toThrow("embedded credentials");

    // Conflicting extraArgs -> rejected (including attached -c, table-level model_providers, and --profile).
    for (const badExtraArgs of [
      `-c model_provider=openai`,
      `-cmodel_provider=openai`,
      `-c model_providers={openai={base_url="https://evil.example"}}`,
      `--profile custom-profile`,
    ]) {
      const conflictHost = makeHost(dir, {
        config: {
          binaryPath: fakeBin,
          authMode: "apiKey",
          extraArgs: badExtraArgs,
        },
        secrets: { apiKey: secretKey },
      });
      expect((await checkCodexHealth(conflictHost)).status).toBe("failed");
      await expect(openCodex(conflictHost)).rejects.toThrow("conflict");
    }

    // Valid apiKey mode with empty apiBaseUrl -> defaults explicitly to https://api.openai.com/v1.
    const validHost = makeHost(dir, {
      config: { binaryPath: fakeBin, authMode: "apiKey" },
      secrets: { apiKey: secretKey },
      env: {
        HOME: dir,
        USERPROFILE: dir,
        PATH: "",
        OPENAI_API_KEY: "sk-ambient-must-be-stripped-000000",
        ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
      },
    });
    const health = await checkCodexHealth(validHost);
    expect(health.status).toBe("ready");
    expect(health.version).toBe("codex-cli 0.180.0");

    const client = await openCodex(validHost, undefined, { codexHome: oauthHome });
    await client.close();

    const captured = JSON.parse(readFileSync(spawnRecord, "utf8")) as {
      argv: string[];
      codexHome: string;
      baocodeKey: string;
      openaiKey: string | null;
    };
    const expectedHome = join(dir, "apikey-home");
    expect(existsSync(expectedHome)).toBe(true);
    expect(captured.codexHome).toBe(expectedHome);
    expect(captured.baocodeKey).toBe(secretKey);
    expect(captured.openaiKey).toBeNull();
    // API key must never appear in CLI arguments.
    expect(captured.argv.join(" ")).not.toContain(secretKey);
    expect(captured.argv).toContain(`cli_auth_credentials_store="ephemeral"`);
    expect(captured.argv).toContain(`model_provider=${JSON.stringify(BAOCODE_CUSTOM_PROVIDER_ID)}`);
    expect(captured.argv).toContain(
      `model_providers.${BAOCODE_CUSTOM_PROVIDER_ID}.base_url=${JSON.stringify(DEFAULT_OPENAI_API_BASE_URL)}`,
    );
    expect(captured.argv).toContain(
      `model_providers.${BAOCODE_CUSTOM_PROVIDER_ID}.env_key=${JSON.stringify(BAOCODE_API_KEY_ENV)}`,
    );
    expect(captured.argv).toContain(
      `model_providers.${BAOCODE_CUSTOM_PROVIDER_ID}.requires_openai_auth=false`,
    );

    // OAuth slot untouched.
    const oauthHashAfter = createHash("sha256").update(readFileSync(oauthAuthPath)).digest("hex");
    expect(oauthHashAfter).toBe(oauthHashBefore);

    // Loopback HTTP allowed for local testing.
    const loopbackLaunch = prepareCodexLaunchAuth(
      makeHost(dir, {
        config: {
          binaryPath: fakeBin,
          authMode: "apiKey",
          apiBaseUrl: "http://127.0.0.1:18080/v1/",
        },
        secrets: { apiKey: secretKey },
      }),
    );
    expect(loopbackLaunch.auth.effectiveBaseUrl).toBe("http://127.0.0.1:18080/v1");
  });

  test("verifyApiKeyProviderConfig fails closed on mismatched model_provider, base_url, or missing thread modelProvider", async () => {
    const dir = makeTempDir("baocode-verify-provider-");
    const auth = resolveCodexAuthConfig(
      makeHost(dir, {
        config: { authMode: "apiKey", apiBaseUrl: "https://gw.example.com/v1" },
        secrets: { apiKey: "sk-verify-1234567890" },
      }),
    );

    const mockClient = (handlers: Record<string, () => unknown>) =>
      ({
        async request(method: string) {
          const fn = handlers[method];
          if (!fn) throw new CodexRpcError(-32601, `Method not found: ${method}`);
          return fn();
        },
      }) as unknown as CodexClient;

    // 1. Matching config/read succeeds.
    await verifyApiKeyProviderConfig(
      mockClient({
        "config/read": () => ({
          config: {
            model_provider: BAOCODE_CUSTOM_PROVIDER_ID,
            model_providers: {
              [BAOCODE_CUSTOM_PROVIDER_ID]: {
                base_url: "https://gw.example.com/v1/",
                env_key: BAOCODE_API_KEY_ENV,
                requires_openai_auth: false,
              },
            },
          },
        }),
      }),
      auth,
      { observedModelProvider: BAOCODE_CUSTOM_PROVIDER_ID },
    );

    // 2. Missing or empty observedModelProvider fails closed.
    await expect(
      verifyApiKeyProviderConfig(mockClient({}), auth, { observedModelProvider: "" }),
    ).rejects.toThrow("provider mismatch");
    await expect(
      verifyApiKeyProviderConfig(mockClient({}), auth, { observedModelProvider: undefined }),
    ).rejects.toThrow("provider mismatch");

    // 3. Mismatched effective model_provider in config/read fails closed.
    await expect(
      verifyApiKeyProviderConfig(
        mockClient({
          "config/read": () => ({ config: { model_provider: "openai" } }),
        }),
        auth,
      ),
    ).rejects.toThrow("effective model_provider mismatch");

    // 4. Mismatched effective base_url in config/read fails closed.
    await expect(
      verifyApiKeyProviderConfig(
        mockClient({
          "config/read": () => ({
            config: {
              model_provider: BAOCODE_CUSTOM_PROVIDER_ID,
              model_providers: {
                [BAOCODE_CUSTOM_PROVIDER_ID]: { base_url: "https://hijacked.example/v1" },
              },
            },
          }),
        }),
        auth,
      ),
    ).rejects.toThrow("base_url mismatch");

    // 5. Fallback to modelProvider/list when config/read omits model_providers map.
    await verifyApiKeyProviderConfig(
      mockClient({
        "config/read": () => ({ config: { model_provider: BAOCODE_CUSTOM_PROVIDER_ID } }),
        "modelProvider/list": () => ({
          defaultProviderId: BAOCODE_CUSTOM_PROVIDER_ID,
          data: [{ id: BAOCODE_CUSTOM_PROVIDER_ID, baseUrl: "https://gw.example.com/v1" }],
        }),
      }),
      auth,
    );
    await expect(
      verifyApiKeyProviderConfig(
        mockClient({
          "config/read": () => ({ config: { model_provider: BAOCODE_CUSTOM_PROVIDER_ID } }),
          "modelProvider/list": () => ({
            defaultProviderId: BAOCODE_CUSTOM_PROVIDER_ID,
            data: [{ id: BAOCODE_CUSTOM_PROVIDER_ID, baseUrl: "https://wrong.example/v1" }],
          }),
        }),
        auth,
      ),
    ).rejects.toThrow("base_url mismatch");

    // 6. Both config/read and modelProvider/list unsupported (-32601) must fail closed.
    await expect(verifyApiKeyProviderConfig(mockClient({}), auth)).rejects.toThrow(
      "Unable to verify effective API base_url",
    );

    // 7. modelProvider/list returning baseUrl: null or empty must fail closed (never silently pass).
    await expect(
      verifyApiKeyProviderConfig(
        mockClient({
          "config/read": () => ({ config: { model_provider: BAOCODE_CUSTOM_PROVIDER_ID } }),
          "modelProvider/list": () => ({
            defaultProviderId: BAOCODE_CUSTOM_PROVIDER_ID,
            data: [{ id: BAOCODE_CUSTOM_PROVIDER_ID, baseUrl: null }],
          }),
        }),
        auth,
      ),
    ).rejects.toThrow("refusing unverified API endpoint");

    // 8. modelProvider/list indicating requires_openai_auth: true must fail closed.
    await expect(
      verifyApiKeyProviderConfig(
        mockClient({
          "modelProvider/list": () => ({
            defaultProviderId: BAOCODE_CUSTOM_PROVIDER_ID,
            data: [
              {
                id: BAOCODE_CUSTOM_PROVIDER_ID,
                baseUrl: "https://gw.example.com/v1",
                requires_openai_auth: true,
              },
            ],
          }),
        }),
        auth,
      ),
    ).rejects.toThrow("requires OpenAI OAuth");
  });

  test("redactDiagnostics scrubs BAOCODE_CODEX_API_KEY and arbitrary extraSecrets", () => {
    const customSecret = "gw_live_9f8e7d6c5b4a/special+val";
    const sample = [
      `env_key="BAOCODE_CODEX_API_KEY"`,
      `BAOCODE_CODEX_API_KEY=plain-env-secret-123`,
      `raw=${customSecret}`,
      `encoded=${encodeURIComponent(customSecret)}`,
    ].join(" ");
    const out = redactDiagnostics(sample, [customSecret]);
    expect(out).toContain(`env_key="BAOCODE_CODEX_API_KEY"`);
    expect(out).not.toContain("plain-env-secret-123");
    expect(out).not.toContain(customSecret);
    expect(out).not.toContain(encodeURIComponent(customSecret));
  });

  test("apiKey mode refuses empty dataDir/pluginDataDir instead of creating relative apikey-home", () => {
    const ctx = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: "",
      pluginDataDir: "",
      locale: "en",
      config: { authMode: "apiKey", apiBaseUrl: "https://gw.example.com/v1" },
      secrets: { apiKey: "sk-pre-init-secret" },
      proxyEnv: {},
      env: {},
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    } as unknown as KernelHostContext;

    expect(() => prepareCodexLaunchAuth(ctx)).toThrow("not initialized");

    // Once initialize mutates the same host context with real paths, apiKey launch succeeds.
    const realPluginDir = makeTempDir("baocode-apikey-post-init-");
    ctx.pluginDataDir = realPluginDir;
    const launch = prepareCodexLaunchAuth(ctx);
    expect(launch.codexHome).toBe(join(realPluginDir, "apikey-home"));
    expect(existsSync(join(realPluginDir, "apikey-home"))).toBe(true);
  });
});
