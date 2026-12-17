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
  const dir = mkdtempSync(join(tmpdir(), "baocode-droid-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string): string {
  const jsPath = join(dir, "droid.mjs");
  const binPath = join(dir, "droid");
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

describe("@baocode/kernel-droid", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-droid");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBeUndefined();
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("droid");
    expect(pkg.baocode.configSchema.apiKey.secret).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth reports missing binary and fake executable", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-droid") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("factory.ai/cli");

    const fake = makeFakeCli(dir, `console.log("0.164.0");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toBe("0.164.0");
  });

  test("runs stream-json turns, tracks session_id, tools, and enforces --auto vs unsafe", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
if (process.argv.includes("--version")) { console.log("0.164.0"); process.exit(0); }
const stdinText = await new Response(Bun.stdin.stream()).text();
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv: process.argv.slice(2),
  stdin: stdinText,
  key: process.env.FACTORY_API_KEY,
}) + "\\n");

const out = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
if (process.argv.includes("-s")) {
  out({ type: "completion", session_id: "dr-99", finalText: "Resumed!", durationMs: 42 });
  process.exit(0);
}
out({ type: "system", session_id: "dr-99", model: "claude-opus-4-7" });
out({ type: "thinking", delta: "Checking files" });
out({ type: "tool_call", id: "c1", toolName: "Execute", parameters: { command: "ls" } });
out({ type: "tool_result", id: "c1", value: "a.ts", isError: false });
out({ type: "tool_call", id: "c2", toolName: "Read", parameters: { file_path: "a.ts" } });
out({ type: "tool_result", id: "c2", value: "export const x = 1;", isError: false });
out({ type: "message", role: "user", text: "ignore me" });
out({ type: "message", id: "m1", role: "assistant", delta: "Found " });
out({ type: "message", id: "m1", role: "assistant", delta: "a.ts" });
out({ type: "completion", session_id: "dr-99", finalText: "Found a.ts", usage: { inputTokens: 20, outputTokens: 8 } });
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(dir, { binaryPath: fake, useSpec: true }, { apiKey: "fk-123" });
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
    await session.send({ id: "t1", text: "Inspect repo" }, emit);

    expect(states.some((s) => s.sessionId === "dr-99")).toBe(true);
    expect(
      events.some((e) => e.type === "itemCompleted" && e.item?.t === "terminal" && e.item.output === "a.ts"),
    ).toBe(true);
    expect(
      events.some((e) => e.type === "itemCompleted" && e.item?.t === "tool" && e.item.kind === "read"),
    ).toBe(true);
    const t1Text = events
      .filter((e) => e.type === "itemCompleted" && e.item?.t === "text")
      .map((e) => (e.type === "itemCompleted" && e.item?.t === "text" ? e.item.text : ""))
      .join("");
    expect(t1Text).toBe("Found a.ts");

    await session.select?.("model", "gpt-5.4");
    await session.select?.("permission", "medium");
    await session.select?.("effort", "high");
    await session.send({ id: "t2", text: "Continue" }, emit);

    await session.select?.("permission", "unsafe");
    await session.send({ id: "t3", text: "Unsafe check" }, emit);
    await session.dispose?.();

    const calls = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    expect(calls[0].key).toBe("fk-123");
    expect(calls[0].stdin).toBe("Inspect repo");
    expect(calls[0].argv).toContain("exec");
    expect(calls[0].argv).toContain("--output-format");
    expect(calls[0].argv).toContain("stream-json");
    expect(calls[0].argv).toContain("--use-spec");
    expect(calls[0].argv).not.toContain("--auto");
    expect(calls[0].argv).not.toContain("--skip-permissions-unsafe");

    expect(calls[1].argv).toContain("-s");
    expect(calls[1].argv).toContain("dr-99");
    expect(calls[1].argv).toContain("gpt-5.4");
    expect(calls[1].argv).toContain("--auto");
    expect(calls[1].argv).toContain("medium");
    expect(calls[1].argv).toContain("--reasoning-effort");
    expect(calls[1].argv).toContain("high");

    expect(calls[2].argv).toContain("--skip-permissions-unsafe");
    expect(calls[2].argv).not.toContain("--auto");
  });

  test("cancel kills running droid exec subprocess", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
process.stdout.write(JSON.stringify({ type: "system", session_id: "dr-slow" }) + "\\n");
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

    const p = session.send({ id: "t-stop", text: "hang" }, emit);
    await new Promise((r) => setTimeout(r, 120));
    await session.cancel?.();
    await p;
    await session.dispose?.();

    const ended = events.find((e) => e.type === "turnEnded" && e.turnId === "t-stop");
    expect(ended?.type === "turnEnded" && ended.interrupted).toBe(true);
  });
});
