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
  const dir = mkdtempSync(join(tmpdir(), "baocode-amp-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string, name = "amp"): string {
  const jsPath = join(dir, `${name}.mjs`);
  const binPath = join(dir, name);
  writeFileSync(jsPath, scriptBody, "utf8");
  writeFileSync(binPath, `#!/bin/sh\nexec "${process.execPath}" "${jsPath}" "$@"\n`, "utf8");
  chmodSync(binPath, 0o755);
  return binPath;
}

function makeHost(
  dir: string,
  config: Record<string, unknown> = {},
  secrets: Record<string, string> = {},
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
    secrets,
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

describe("@baocode/kernel-amp", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-amp");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBeUndefined();
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("amp");
    expect(pkg.baocode.configSchema.apiKey.secret).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth reports missing binary and fake executable", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-amp") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@ampcode/cli");
    expect(missing.loginHint).toContain("amp login");

    const fake = makeFakeCli(dir, `console.log("0.0.1764081384-g1961a8");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toBe("0.0.1764081384-g1961a8");
  });

  test("streams text, thinking, tools, usage, and continues thread across turns", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
if (process.argv.includes("--version")) { console.log("0.0.1764081384"); process.exit(0); }
const stdinText = await new Response(Bun.stdin.stream()).text();
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv: process.argv.slice(2),
  stdin: stdinText,
  apiKey: process.env.AMP_API_KEY,
  url: process.env.AMP_URL,
}) + "\\n");

const out = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
if (process.argv.includes("continue")) {
  out({ type: "system", subtype: "init", session_id: "T-abc-123" });
  out({ type: "result", subtype: "success", session_id: "T-abc-123", result: "Follow-up ok" });
  process.exit(0);
}

out({ type: "system", subtype: "init", session_id: "T-abc-123" });
out({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "thinking_delta", thinking: "Plan..." } } });
out({ type: "assistant", message: { content: [
  { type: "tool_use", id: "u1", name: "Bash", input: { command: "echo hi" } },
  { type: "tool_use", id: "u2", name: "Read", input: { path: "README.md" } },
] } });
out({ type: "user", message: { content: [
  { type: "tool_result", tool_use_id: "u1", content: "hi\\n", is_error: false },
  { type: "tool_result", tool_use_id: "u2", content: [{ type: "text", text: "doc" }], is_error: true },
] } });
out({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: "Hello " } } });
out({ type: "assistant", message: { content: [{ type: "text", text: "Hello Amp!" }] } });
out({ type: "result", subtype: "success", session_id: "T-abc-123", usage: { input_tokens: 12, output_tokens: 5 }, total_cost_usd: 0.01 });
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(
      dir,
      { binaryPath: fake, url: "https://amp.example", visibility: "private" },
      { apiKey: "amp-secret" },
    );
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
    await session.send({ id: "t1", text: "First prompt", notes: ["Note 1"] }, emit);

    expect(states.some((s) => s.sessionId === "T-abc-123")).toBe(true);
    const completedTerminal = events.find(
      (e) => e.type === "itemCompleted" && e.item?.t === "terminal",
    );
    expect(completedTerminal?.type === "itemCompleted" && completedTerminal.item?.t === "terminal" && completedTerminal.item.status).toBe("succeeded");
    const completedTool = events.find(
      (e) => e.type === "itemCompleted" && e.item?.t === "tool",
    );
    expect(completedTool?.type === "itemCompleted" && completedTool.item?.t === "tool" && completedTool.item.status).toBe("failed");
    const finalText = events
      .filter((e) => e.type === "itemCompleted" && e.item?.t === "text")
      .map((e) => (e.type === "itemCompleted" && e.item?.t === "text" ? e.item.text : ""))
      .join("");
    expect(finalText).toBe("Hello Amp!");
    const ended1 = events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(ended1?.type === "turnEnded" && ended1.usage).toEqual({
      inputTokens: 12,
      outputTokens: 5,
      costUsd: 0.01,
    });

    await session.select?.("mode", "rush");
    await session.select?.("permission", "allowAll");
    await session.send({ id: "t2", text: "Second prompt" }, emit);
    await session.dispose?.();

    const calls = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    expect(calls).toHaveLength(2);
    expect(calls[0].stdin).toBe("Note 1\n\nFirst prompt");
    expect(calls[0].apiKey).toBe("amp-secret");
    expect(calls[0].url).toBe("https://amp.example");
    expect(calls[0].argv).toContain("--execute");
    expect(calls[0].argv).toContain("--stream-json");
    expect(calls[0].argv).toContain("--visibility");
    expect(calls[1].argv.slice(0, 3)).toEqual(["threads", "continue", "T-abc-123"]);
    expect(calls[1].argv).toContain("rush");
    expect(calls[1].argv).toContain("--dangerously-allow-all");
    expect(calls[1].argv).not.toContain("--visibility");

    const t2Text = events
      .filter((e) => e.type === "textDelta" && e.id.startsWith("t2:"))
      .map((e) => (e.type === "textDelta" ? e.text : ""))
      .join("");
    expect(t2Text).toBe("Follow-up ok");
  });

  test("cancel terminates active amp subprocess and marks turn interrupted", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
process.stdout.write(JSON.stringify({ type: "system", subtype: "init", session_id: "T-slow" }) + "\\n");
await new Promise((r) => setTimeout(r, 15000));
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession({
      instanceId: "inst-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    const turnPromise = session.send({ id: "t-cancel", text: "wait" }, emit);
    await new Promise((r) => setTimeout(r, 120));
    await session.cancel?.();
    await turnPromise;
    await session.dispose?.();

    const ended = events.find((e) => e.type === "turnEnded" && e.turnId === "t-cancel");
    expect(ended?.type === "turnEnded" && ended.interrupted).toBe(true);
  });
});
