import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
} from "@baocode/kernel-sdk";
import plugin, { parseEnvJson } from "../src/index.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-acp-generic-test-"));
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
  const scriptPath = join(dir, "fake-acp");
  const code = `#!${process.execPath}
import { appendFileSync } from "node:fs";

const args = process.argv.slice(2);
const logFile = ${JSON.stringify(logFile)};

if (args.includes("--version")) {
  console.log("custom-acp 0.5.0");
  process.exit(0);
}

appendFileSync(logFile, JSON.stringify({ argv: args, customVar: process.env.CUSTOM_ACP_VAR }) + "\\n");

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
      send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "gen-1" } });
    } else if (msg.method === "session/prompt") {
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: {
          sessionId: "gen-1",
          update: {
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: "Echo: " + (process.env.CUSTOM_ACP_VAR ?? "") },
          },
        },
      });
      send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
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

describe("@baocode/kernel-acp-generic", () => {
  test("manifest is valid and omits empty cli.binary", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-acp-generic");
    expect(pkg.type).toBe("module");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("acp-generic");
    expect(pkg.baocode.cli).toBeUndefined();
    expect(pkg.baocode.configSchema.command.required).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.icon.svg))).toBe(true);
  });

  test("parseEnvJson validates JSON objects and string values", () => {
    expect(parseEnvJson(undefined)).toEqual({ ok: true, env: {} });
    expect(parseEnvJson("")).toEqual({ ok: true, env: {} });
    expect(parseEnvJson('{"A":"1"}')).toEqual({ ok: true, env: { A: "1" } });
    expect(parseEnvJson("[]").ok).toBe(false);
    expect(parseEnvJson("{bad").ok).toBe(false);
    expect(parseEnvJson('{"A":123}').ok).toBe(false);
    expect(parseEnvJson('{"A=B":"1"}').ok).toBe(false);
  });

  test("checkHealth handles empty command, invalid envJson, missing command, and fake executable", async () => {
    const empty = await plugin.checkHealth!(makeHost({ config: {} }));
    expect(empty.status).toBe("failed");
    expect(empty.message).toBe("Configure the ACP command in Customize → Plugins");

    const badEnv = await plugin.checkHealth!(
      makeHost({ config: { command: process.execPath, envJson: "not-json" } }),
    );
    expect(badEnv.status).toBe("failed");
    expect(badEnv.message).toContain("envJson");

    const missing = await plugin.checkHealth!(
      makeHost({ config: { command: "/nonexistent/custom-acp-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.message).toContain("not found");

    const dir = makeTempDir();
    const fake = writeFakeAcp(dir, join(dir, "log.jsonl"));
    const ready = await plugin.checkHealth!(makeHost({ config: { command: fake } }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("0.5.0");
  });

  test("runs full turn with parsed args and envJson", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeAcp(dir, logFile);
    const host = makeHost({
      config: {
        command: fake,
        args: '--mode "acp stdio" --verbose',
        envJson: '{"CUSTOM_ACP_VAR":"hello-env"}',
      },
    });
    const events: KernelEvent[] = [];
    const emit = createSessionEmitter(
      (event) => events.push(event),
      () => {},
    );

    const session = await plugin.createSession({
      instanceId: "gen-inst",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.send({ id: "t-1", text: "ping" }, emit);
    await session.dispose!();

    const text = events
      .filter((e) => e.type === "textDelta")
      .map((e) => (e.type === "textDelta" ? e.text : ""))
      .join("");
    expect(text).toBe("Echo: hello-env");

    const logged = JSON.parse(readFileSync(logFile, "utf8").trim());
    expect(logged.argv).toEqual(["--mode", "acp stdio", "--verbose"]);
    expect(logged.customVar).toBe("hello-env");
  });
});
