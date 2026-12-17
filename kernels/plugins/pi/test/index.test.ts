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
import kernel from "../src/index.ts";

const PLUGIN_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-pi-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string): string {
  const jsPath = join(dir, "pi.mjs");
  const binPath = join(dir, "pi");
  writeFileSync(jsPath, scriptBody, "utf8");
  writeFileSync(binPath, `#!/bin/sh\nexec "${process.execPath}" "${jsPath}" "$@"\n`, "utf8");
  chmodSync(binPath, 0o755);
  return binPath;
}

function makeHost(
  dir: string,
  config: Record<string, unknown> = {},
): KernelHostContext {
  return {
    protocolVersion: 1,
    appVersion: "0.0.0-test",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "en",
    config,
    secrets: {},
    proxyEnv: {},
    env: { PATH: process.env.PATH, HOME: dir },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
  };
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-pi", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-pi");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBeUndefined();
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("pi");
    expect(pkg.baocode.cli.installCommand).toContain("@earendil-works/pi-coding-agent");
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth reports missing binary and fake executable", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-pi") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@earendil-works/pi-coding-agent");

    const fake = makeFakeCli(dir, `console.log("1.10.0");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toBe("1.10.0");
  });

  test("speaks Pi --mode rpc JSONL (including U+2028 framing, tools, select, rename, cancel)", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "rpc.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
if (process.argv.includes("--version")) { console.log("1.10.0"); process.exit(0); }
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv: process.argv.slice(2) }) + "\\n");

const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
let abortedTimer = null;

let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let nl;
  while ((nl = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, nl);
    buf = buf.slice(nl + 1);
    if (!line.trim()) continue;
    const cmd = JSON.parse(line);
    appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(cmd) + "\\n");
    if (cmd.type === "get_state") {
      send({ id: cmd.id, type: "response", command: "get_state", success: true, data: {
        sessionId: "pi-sess-1",
        model: { provider: "anthropic", id: "claude-sonnet-4" },
        thinkingLevel: "medium",
      } });
    } else if (cmd.type === "get_available_models") {
      send({ id: cmd.id, type: "response", command: "get_available_models", success: true, data: {
        models: [
          { provider: "anthropic", id: "claude-sonnet-4", name: "Claude Sonnet 4" },
          { provider: "openai", id: "gpt-5", name: "GPT-5" },
        ],
      } });
    } else if (cmd.type === "get_available_thinking_levels") {
      send({ id: cmd.id, type: "response", command: "get_available_thinking_levels", success: true, data: {
        levels: ["off", "medium", "high"],
      } });
    } else if (cmd.type === "get_commands") {
      send({ id: cmd.id, type: "response", command: "get_commands", success: true, data: {
        commands: [{ name: "fix-tests", description: "Fix tests" }],
      } });
    } else if (cmd.type === "get_session_stats") {
      send({ id: cmd.id, type: "response", command: "get_session_stats", success: true, data: {
        cost: 0.02,
        contextUsage: { tokens: 1200, contextWindow: 200000, percent: 0.6 },
      } });
    } else if (cmd.type === "set_model") {
      send({ id: cmd.id, type: "response", command: "set_model", success: true, data: {} });
    } else if (cmd.type === "set_thinking_level") {
      send({ id: cmd.id, type: "response", command: "set_thinking_level", success: true });
    } else if (cmd.type === "set_session_name") {
      send({ id: cmd.id, type: "response", command: "set_session_name", success: true });
    } else if (cmd.type === "clear_queue") {
      send({ id: cmd.id, type: "response", command: "clear_queue", success: true, data: { steering: [], followUp: [] } });
    } else if (cmd.type === "abort") {
      if (abortedTimer) { clearTimeout(abortedTimer); abortedTimer = null; }
      send({ type: "agent_settled", aborted: true });
      send({ id: cmd.id, type: "response", command: "abort", success: true });
    } else if (cmd.type === "prompt") {
      if (cmd.message === "slow") {
        send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
        abortedTimer = setTimeout(() => send({ type: "agent_settled", aborted: false }), 15000);
        continue;
      }
      if (cmd.message === "legacy") {
        send({ id: cmd.id, type: "response", command: "prompt", success: true });
        send({ type: "message_start", message: { role: "assistant" } });
        send({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "legacy ok" } });
        send({ type: "agent_end", messages: [] });
        continue;
      }
      send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
      send({ type: "agent_start" });
      send({ type: "message_start", message: { role: "assistant" } });
      send({ type: "message_update", assistantMessageEvent: { type: "thinking_start", contentIndex: 0 } });
      send({ type: "message_update", assistantMessageEvent: { type: "thinking_delta", contentIndex: 0, delta: "Thinking..." } });
      send({ type: "message_update", assistantMessageEvent: { type: "thinking_end", contentIndex: 0, content: "Thinking..." } });
      // Include raw U+2028 line separator inside a valid JSON string literal.
      process.stdout.write('{"type":"message_update","usage":{"input":10,"output":4,"cost":{"total":0.02}},"assistantMessageEvent":{"type":"text_delta","contentIndex":1,"delta":"Hi\\u2028Pi"}}\\n');
      send({ type: "tool_execution_start", toolCallId: "tc1", toolName: "bash", args: { command: "pwd" } });
      send({ type: "tool_execution_update", toolCallId: "tc1", toolName: "bash", partialResult: { content: [{ type: "text", text: "/tmp" }] } });
      send({ type: "tool_execution_end", toolCallId: "tc1", toolName: "bash", result: { content: [{ type: "text", text: "/tmp/work" }] }, isError: false });
      send({ type: "message_end", message: { role: "assistant", content: [] } });
      send({ type: "agent_end", messages: [], willRetry: false });
      send({ type: "agent_settled", aborted: false });
    }
  }
});
process.stdin.on("end", () => process.exit(0));
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(dir, { binaryPath: fake, noSession: true });
    const session = await kernel.createSession({
      instanceId: "inst-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.prepare?.(emit);
    expect(states.some((s) => s.sessionId === "pi-sess-1")).toBe(true);
    expect(states.some((s) => s.model?.selected === "anthropic/claude-sonnet-4")).toBe(true);
    expect(states.some((s) => s.commands?.[0]?.name === "fix-tests")).toBe(true);

    await session.send(
      {
        id: "t1",
        text: "Run pwd",
        images: [{ data: "AAAA", mediaType: "image/png" }],
      },
      emit,
    );

    const streamedText = events
      .filter((e) => e.type === "textDelta" && e.id.startsWith("t1:m1:t1"))
      .map((e) => (e.type === "textDelta" ? e.text : ""))
      .join("");
    expect(streamedText).toBe("Hi\u2028Pi");
    expect(
      events.some((e) => e.type === "itemCompleted" && e.item?.t === "terminal" && e.item.output === "/tmp/work"),
    ).toBe(true);
    expect(events.some((e) => e.type === "usage" && e.usage.used === 1200)).toBe(true);

    await session.select?.("model", "openai/gpt-5");
    await session.select?.("effort", "high");
    await session.rename?.("My Pi Thread");
    expect(events.some((e) => e.type === "sessionRenamed" && e.title === "My Pi Thread")).toBe(true);

    // Legacy 0.x fallback without `data.disposition`
    await session.send({ id: "t-legacy", text: "legacy" }, emit);
    expect(
      events
        .filter((e) => e.type === "textDelta" && e.id.startsWith("t-legacy:"))
        .map((e) => (e.type === "textDelta" ? e.text : ""))
        .join(""),
    ).toBe("legacy ok");

    // Cancel via abort RPC
    const slowPromise = session.send({ id: "t-slow", text: "slow" }, emit);
    await new Promise((r) => setTimeout(r, 100));
    await session.cancel?.();
    await slowPromise;
    const slowEnd = events.find((e) => e.type === "turnEnded" && e.turnId === "t-slow");
    expect(slowEnd?.type === "turnEnded" && slowEnd.interrupted).toBe(true);

    await session.dispose?.();

    const log = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    expect(log[0].argv).toEqual(["--mode", "rpc", "--no-session"]);
    const promptCmd = log.find((r) => r.type === "prompt" && r.message === "Run pwd");
    expect(promptCmd.images).toEqual([{ type: "image", data: "AAAA", mimeType: "image/png" }]);
    const setModelCmd = log.find((r) => r.type === "set_model");
    expect(setModelCmd).toMatchObject({ provider: "openai", modelId: "gpt-5" });
    expect(log.some((r) => r.type === "abort")).toBe(true);
  });
});
