import { afterEach } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import {
  createSessionEmitter,
  type KernelHostContext,
  type KernelSessionContext,
  type KernelEvent,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  while (cleanups.length) await cleanups.pop()!();
});

export async function until(condition: () => boolean, ms = 3500) {
  const deadline = Date.now() + ms;
  while (!condition()) {
    if (Date.now() > deadline) throw new Error("Timed out waiting for " + condition);
    await Bun.sleep(10);
  }
}

/** Publish immutable RPC records before replying, including across processes. */
export function createRpcLog<T>(dir: string) {
  const logDir = join(dir, "rpc-log");
  mkdirSync(logDir);
  return {
    script: `import { writeFileSync as writeRpcLog, renameSync as commitRpcLog } from "node:fs";
const rpcLogPrefix = ${JSON.stringify(logDir)} + "/" + crypto.randomUUID();
let rpcLogSequence = 0;
const recordRpc = (row) => {
  const rpcLogFile = rpcLogPrefix + "-" + String(++rpcLogSequence).padStart(8, "0") + ".json";
  writeRpcLog(rpcLogFile + ".tmp", JSON.stringify(row));
  commitRpcLog(rpcLogFile + ".tmp", rpcLogFile);
};
`,
    read: (): T[] => readdirSync(logDir)
      .filter((name) => name.endsWith(".json"))
      .sort()
      .map((name) => JSON.parse(readFileSync(join(logDir, name), "utf8")) as T),
  };
}

function posixShellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

/**
 * Writes a cross-platform fake executable script runnable by Bun on both POSIX
 * and Windows (using a `.cmd` shim pointing to `<name>.mjs` on Windows so
 * `resolveSpawnCommand` runs `[bun, script, ...args]` directly without `cmd.exe`,
 * and falling back to a `#!/bin/sh` wrapper on POSIX when `process.execPath`
 * contains whitespace or exceeds kernel shebang length limits).
 */
export function writeFakeExecutable(dir: string, name: string, jsBody: string): string {
  if (process.platform === "win32") {
    const scriptPath = join(dir, `${name}.mjs`);
    const shimPath = join(dir, `${name}.cmd`);
    writeFileSync(scriptPath, jsBody, "utf8");
    writeFileSync(shimPath, `@echo off\r\n"${process.execPath}" "${scriptPath}" %*\r\n`, "utf8");
    return shimPath;
  }
  const executable = join(dir, name);
  let shebangExec = process.execPath;
  if (/\s/.test(shebangExec) || shebangExec.length > 100) {
    const linkPath = join(dir, ".bun-exec");
    if (!/\s/.test(linkPath) && linkPath.length <= 100) {
      if (!existsSync(linkPath)) {
        try {
          symlinkSync(process.execPath, linkPath);
        } catch {
          // Concurrent create or unsupported filesystem; fallback below.
        }
      }
      if (existsSync(linkPath)) shebangExec = linkPath;
    }
  }
  if (/\s/.test(shebangExec) || shebangExec.length > 100) {
    const scriptPath = join(dir, `${name}.mjs`);
    writeFileSync(scriptPath, jsBody, "utf8");
    writeFileSync(
      executable,
      `#!/bin/sh\nexec ${posixShellQuote(process.execPath)} ${posixShellQuote(scriptPath)} "$@"\n`,
      "utf8",
    );
  } else {
    writeFileSync(executable, `#!${shebangExec}\n${jsBody}`, "utf8");
  }
  chmodSync(executable, 0o755);
  return executable;
}

// Only the external Codex executable is substituted. Exercise real pipes,
// framing, session callbacks, request IDs, cleanup and process lifetimes.
export function fixture(script = "", overrides: Partial<KernelHostContext> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }));
  const log = join(dir, "rpc.jsonl");
  writeFileSync(log, "");
  const executable = writeFakeExecutable(
    dir,
    "codex",
    `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) { console.log("codex-cli 0.180.0"); process.exit(0); }
const send = (msg) => process.stdout.write(JSON.stringify(msg) + "\\n");
const event = (method, params) => send({method,params});
let n = 0;
const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
for await (const line of rl) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  appendFileSync(${JSON.stringify(log)}, JSON.stringify(msg) + "\\n");
  const {method, id, params = {}} = msg;
  const ok = (result = {}) => send({id,result});
  const fail = message => send({id,error:{code:-32602,message}});
  const turnId = method === "turn/start" ? "turn-" + (++n) : params.turnId;
  const threadId = params.threadId ?? "primary";
  const start = () => {
    ok({turn:{id:turnId}});
    event("turn/started",{threadId,turn:{id:turnId}});
  };
  const finish = (status = "completed") => event("turn/completed",{threadId,turn:{id:turnId,status}});
  ${script}
  if (method === "initialize") ok({userAgent:"test"});
  else if (method === "model/list") ok({data:[{id:"local",isDefault:true}]});
  else if (method === "thread/start" || method === "thread/resume") ok({thread:{id:threadId,turns:[]}});
  else if (method === "turn/start") { start(); finish(); }
  else if (method === "turn/interrupt") { ok(); finish("interrupted"); }
  else if (method && id !== undefined) fail("Unknown method " + method);
}
`,
  );
  const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "2.0.19",
    ...hostInfo,
    hostInfo,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "zh",
    config: { binaryPath: executable },
    env: { ...process.env, CODEX_HOME: dir },
    proxyEnv: {},
    secrets: {},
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
      throw Error("Unexpected download");
    },
    async forwardLoopback() {
      throw Error("Unexpected forwarding");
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
  const events: KernelEvent[] = [];
  const states: KernelStatePatch[] = [];
  const emit = createSessionEmitter(
    (e) => events.push(e),
    (s) => states.push(s),
  );
  const frames = (method?: string) =>
    readFileSync(log, "utf8")
      .split("\n")
      .filter(Boolean)
      .map((line) => JSON.parse(line))
      .filter((msg) => !method || msg.method === method);
  const create = async (options: Partial<KernelSessionContext> = {}) => {
    const session = await plugin.createSession({
      instanceId: "test",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: host.hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
      ...options,
    });
    cleanups.push(() => session.dispose?.());
    return session;
  };
  return { dir, host, emit, frames, events, states, create };
}
