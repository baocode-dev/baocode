import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-opencode-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeHost(overrides: Partial<KernelHostContext> = {}): KernelHostContext {
  return {
    protocolVersion: 1,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: "/tmp/baocode-data",
    pluginDataDir: "/tmp/baocode-plugin-data",
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...process.env },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    ...overrides,
  };
}

function writeFakeAcp(dir: string, logFile: string): string {
  const scriptPath = join(dir, "fake-opencode");
  const code = `#!${process.execPath}
import { appendFileSync } from "node:fs";

const args = process.argv.slice(2);
const logFile = ${JSON.stringify(logFile)};

if (args.includes("--version")) {
  console.log("opencode 1.2.0-mock");
  process.exit(0);
}

appendFileSync(logFile, JSON.stringify({ argv: args }) + "\\n");

function send(msg: unknown) {
  process.stdout.write(JSON.stringify(msg) + "\\n");
}

const reader = Bun.stdin.stream().getReader();
const decoder = new TextDecoder();
let buf = "";

while (true) {
  const { value, done } = await reader.read();
  if (done) break;
  buf += decoder.decode(value, { stream: true });
  let nl;
  while ((nl = buf.indexOf("\\n")) >= 0) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } });
    } else if (msg.method === "session/new") {
      send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "oc-1" } });
    } else if (msg.method === "session/prompt") {
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: {
          sessionId: "oc-1",
          update: {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: "Hello from mock OpenCode" },
          },
        },
      });
      send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
    } else if (msg.id !== undefined) {
      send({ jsonrpc: "2.0", id: msg.id, result: {} });
    }
  }
}
`;
  writeFileSync(scriptPath, code, "utf8");
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-opencode", () => {
  test("manifest is valid and icon exists", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-opencode");
    expect(pkg.type).toBe("module");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("opencode");
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.icon.svg))).toBe(true);
  });

  test("checkHealth handles missing binary and fake executable", async () => {
    const missing = await plugin.checkHealth!(
      makeHost({ config: { binaryPath: "/nonexistent/opencode-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("opencode.ai/install");

    const dir = makeTempDir();
    const fake = writeFakeAcp(dir, join(dir, "log.jsonl"));
    const ready = await plugin.checkHealth!(makeHost({ config: { binaryPath: fake } }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("1.2.0-mock");
  });

  test("runs a full ACP turn against fake opencode subprocess", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeAcp(dir, logFile);
    const host = makeHost({ config: { binaryPath: fake, extraArgs: "--print-logs" } });
    const events: KernelEvent[] = [];
    const patches: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (event) => events.push(event),
      (patch) => patches.push(patch),
    );

    const session = await plugin.createSession({
      instanceId: "oc-inst",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.send({ id: "t-1", text: "hi" }, emit);
    await session.dispose!();

    const deltas = events
      .filter((e) => e.type === "textDelta")
      .map((e) => (e.type === "textDelta" ? e.text : ""))
      .join("");
    expect(deltas).toBe("Hello from mock OpenCode");
    expect(patches.some((p) => p.sessionId === "oc-1")).toBe(true);
    const ended = events.find((e) => e.type === "turnEnded" && e.turnId === "t-1");
    expect(ended && ended.type === "turnEnded" && ended.interrupted).toBe(false);

    const logged = JSON.parse(readFileSync(logFile, "utf8").trim());
    expect(logged.argv).toEqual(["acp", "--print-logs"]);
  });
});
