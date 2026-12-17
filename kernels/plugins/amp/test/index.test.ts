import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createSessionEmitter,
  type ForeignBrief,
  type KernelEvent,
  type KernelHostContext,
  type KernelSessionContext,
  type KernelStatePatch,
  type McpHttpServerConfig,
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
  overrides: {
    env?: Record<string, string | undefined>;
    mcpCall?: KernelHostContext["mcpCall"];
  } = {},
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
    env: overrides.env ?? { PATH: process.env.PATH, HOME: dir },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    ...(overrides.mcpCall ? { mcpCall: overrides.mcpCall } : {}),
  } as KernelHostContext;
}

function makeSessionCtx(
  dir: string,
  host: KernelHostContext,
  emit: KernelSessionContext["emit"],
  extra: Partial<KernelSessionContext> = {},
): KernelSessionContext {
  return {
    instanceId: "inst-1",
    cwd: dir,
    settings: {},
    mcpServers: [],
    sdkServers: [],
    host,
    emit,
    async beforeEdit() {},
    async afterEdit() {},
    ...extra,
  } as KernelSessionContext;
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

  test("injects ctx.brief once on new session, skips turn 2 and resumed, respects ownPrompt", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "brief-calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
const stdinText = await new Response(Bun.stdin.stream()).text();
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv: process.argv.slice(2), stdin: stdinText }) + "\\n");
process.stdout.write(JSON.stringify({ type: "result", subtype: "success", session_id: "T-brief", result: "ok" }) + "\\n");
`,
    );
    const brief: ForeignBrief = {
      systemPrompt: "SYS_LINE",
      appendedSystemPrompt: "APPEND_LINE",
      instructions: "INST_LINE",
      autoMemoryDir: join(dir, "memory"),
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "RULE_BODY" }],
      skills: [{ name: "my-skill", description: "desc", text: "SKILL_LINE", path: "/repo/skills/my-skill/SKILL.md" }],
      skillsDirectory: "/repo/skills",
    };

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake });

    // New session: turn 1 gets brief before notes, turn 2 does not.
    const s1 = await kernel.createSession(makeSessionCtx(dir, host, emit, { brief }));
    await s1.send({ id: "t1", text: "hello", notes: ["HANDOFF_NOTE"] }, emit);
    await s1.send({ id: "t2", text: "again" }, emit);
    await s1.dispose?.();

    // Resumed session: never injects brief.
    const s2 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        brief,
        resume: { id: "T-existing", title: "old", updatedAt: 0, cwd: dir },
      }),
    );
    await s2.send({ id: "t3", text: "resume hello" }, emit);
    await s2.dispose?.();

    // ownPrompt: true with instructions keeps systemPrompt/instructions, omits files/skills/appended/memory.
    const s3 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { brief: { ...brief, ownPrompt: true } }),
    );
    await s3.send({ id: "t4", text: "own hello" }, emit);
    await s3.dispose?.();

    // ownPrompt: true with no systemPrompt/instructions omits system-reminder entirely.
    const s4 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        brief: { ...brief, ownPrompt: true, systemPrompt: undefined, instructions: undefined },
      }),
    );
    await s4.send({ id: "t5", text: "bare own" }, emit);
    await s4.dispose?.();

    const calls = readFileSync(logFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(calls).toHaveLength(5);
    expect(calls[0].stdin).toContain("<system-reminder>");
    expect(calls[0].stdin).toContain("RULE_BODY");
    expect(calls[0].stdin).toContain("SKILL_LINE");
    expect(calls[0].stdin.indexOf("</system-reminder>")).toBeLessThan(calls[0].stdin.indexOf("HANDOFF_NOTE"));
    expect(calls[0].stdin.indexOf("HANDOFF_NOTE")).toBeLessThan(calls[0].stdin.indexOf("hello"));
    expect(calls[1].stdin).toBe("again");
    expect(calls[2].stdin).toBe("resume hello");
    expect(calls[3].stdin).toContain("SYS_LINE");
    expect(calls[3].stdin).toContain("INST_LINE");
    expect(calls[3].stdin).not.toContain("RULE_BODY");
    expect(calls[3].stdin).not.toContain("SKILL_LINE");
    expect(calls[3].stdin).not.toContain("APPEND_LINE");
    expect(calls[4].stdin).toBe("bare own");
  });

  test("writes merged 0o600 MCP settings file without leaking token in argv and deletes on dispose", async () => {
    const dir = makeTempDir();
    const userSettings = join(dir, "user-settings.jsonc");
    const originalContent = `{
  // User comment
  "amp.showCosts": false,
  "amp.mcpServers": {
    "existing": { "command": "npx", "args": ["-y", "foo"], },
  },
}`;
    writeFileSync(userSettings, originalContent, "utf8");

    const recordFile = join(dir, "mcp-record.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, statSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
const argv = process.argv.slice(2);
const idx = argv.indexOf("--settings-file");
const settingsPath = idx >= 0 ? argv[idx + 1] : null;
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  argv,
  settingsPath,
  fileMode: settingsPath ? (statSync(settingsPath).mode & 0o777) : null,
  dirMode: settingsPath ? (statSync(dirname(settingsPath)).mode & 0o777) : null,
  content: settingsPath ? JSON.parse(readFileSync(settingsPath, "utf8")) : null,
}));
process.stdout.write(JSON.stringify({ type: "result", subtype: "success", session_id: "T-mcp", result: "ok" }) + "\\n");
`,
    );

    const token = "super-secret-amp-token-999";
    const mcpServers: McpHttpServerConfig[] = [
      {
        name: "plugin:bdop:db",
        type: "http",
        url: `http://127.0.0.1:41234/mcp/${token}/plugin%3Abdop%3Adb`,
        headers: { Authorization: `Bearer ${token}`, "X-Custom": "yes" },
      },
      {
        name: "plain-srv",
        type: "http",
        url: "http://127.0.0.1:41235/mcp",
      },
    ];

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake, settingsFile: userSettings });
    const session = await kernel.createSession(makeSessionCtx(dir, host, emit, { mcpServers }));
    await session.prepare?.(emit);
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.settingsPath).toBeTruthy();
    expect(rec.settingsPath).not.toBe(userSettings);
    expect(rec.settingsPath.startsWith(tmpdir())).toBe(true);
    expect(rec.argv.join(" ")).not.toContain(token);
    if (process.platform !== "win32") {
      expect(rec.fileMode).toBe(0o600);
      expect(rec.dirMode).toBe(0o700);
    }
    expect(rec.content["amp.showCosts"]).toBe(false);
    expect(rec.content["amp.mcpServers"].existing).toEqual({ command: "npx", args: ["-y", "foo"] });
    expect(rec.content["amp.mcpServers"]["plugin:bdop:db"]).toEqual({
      url: mcpServers[0].url,
      headers: { Authorization: `Bearer ${token}`, "X-Custom": "yes" },
    });
    expect("type" in rec.content["amp.mcpServers"]["plugin:bdop:db"]).toBe(false);
    expect(rec.content["amp.mcpServers"]["plain-srv"]).toEqual({ url: mcpServers[1].url });
    expect(readFileSync(userSettings, "utf8")).toBe(originalContent);

    await session.dispose?.();
    expect(existsSync(rec.settingsPath)).toBe(false);
    expect(existsSync(dirname(rec.settingsPath))).toBe(false);
  });

  test("merges default ~/.config/amp/settings.json when settingsFile is unset", async () => {
    const dir = makeTempDir();
    const defaultDir = join(dir, ".config", "amp");
    mkdirSync(defaultDir, { recursive: true });
    writeFileSync(join(defaultDir, "settings.json"), JSON.stringify({ "amp.updates.mode": "disabled" }), "utf8");

    const recordFile = join(dir, "default-record.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
const argv = process.argv.slice(2);
const settingsPath = argv[argv.indexOf("--settings-file") + 1];
writeFileSync(${JSON.stringify(recordFile)}, readFileSync(settingsPath, "utf8"));
process.stdout.write(JSON.stringify({ type: "result", subtype: "success", result: "ok" }) + "\\n");
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        mcpServers: [{ name: "s1", type: "http", url: "http://127.0.0.1:41000/mcp" }],
      }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);
    await session.dispose?.();

    const parsed = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(parsed["amp.updates.mode"]).toBe("disabled");
    expect(parsed["amp.mcpServers"].s1).toEqual({ url: "http://127.0.0.1:41000/mcp" });
  });

  test("bridges remote sdkServers through host.mcpCall and closes endpoint on dispose", async () => {
    const dir = makeTempDir();
    const recordFile = join(dir, "rpc.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
const argv = process.argv.slice(2);
const settingsPath = argv[argv.indexOf("--settings-file") + 1];
const cfg = JSON.parse(readFileSync(settingsPath, "utf8"));
const srv = cfg["amp.mcpServers"].baocode;
const res = await fetch(srv.url, {
  method: "POST",
  headers: { ...srv.headers, "content-type": "application/json" },
  body: JSON.stringify({ jsonrpc: "2.0", id: 7, method: "tools/list", params: {} }),
});
const body = await res.json();
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({ argv, url: srv.url, headers: srv.headers, status: res.status, body }));
process.stdout.write(JSON.stringify({ type: "result", subtype: "success", result: "ok" }) + "\\n");
`,
    );

    const rpcCalls: Array<{ server: string; message: Record<string, unknown>; instanceId?: string }> = [];
    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {}, {
      async mcpCall(server, message, instanceId) {
        rpcCalls.push({ server, message, instanceId });
        return { jsonrpc: "2.0", id: message.id, result: { tools: [{ name: "ping" }] } };
      },
    });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { mcpServers: [], sdkServers: ["baocode"] }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.status).toBe(200);
    expect(rec.body).toEqual({ jsonrpc: "2.0", id: 7, result: { tools: [{ name: "ping" }] } });
    expect(rpcCalls).toHaveLength(1);
    expect(rpcCalls[0].server).toBe("baocode");
    expect(rpcCalls[0].instanceId).toBe("inst-1");
    const rawToken = String(rec.headers.Authorization).replace(/^Bearer\s+/i, "");
    expect(rec.argv.join(" ")).not.toContain(rawToken);

    await session.dispose?.();
    await expect(
      fetch(rec.url, { method: "POST", headers: rec.headers, body: "{}" }),
    ).rejects.toThrow();
  });

  test("maps extended usage fields, ignores <synthetic> model, and accumulates session cost", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
const out = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
if (process.argv.includes("continue")) {
  out({ type: "assistant", message: { model: "<synthetic>", content: [{ type: "text", text: "b" }] } });
  out({
    type: "result",
    subtype: "success",
    session_id: "T-u",
    model: "claude-opus-4-7",
    usage: { input_tokens: 3, output_tokens: 4, output_tokens_details: { thinking_tokens: 2 } },
    cost_usd: 0.02,
  });
  process.exit(0);
}
out({ type: "system", subtype: "init", session_id: "T-u", model: "claude-sonnet-4-6" });
out({ type: "assistant", message: { model: "<synthetic>", content: [{ type: "text", text: "a" }] } });
out({
  type: "result",
  subtype: "success",
  session_id: "T-u",
  usage: {
    input_tokens: 10,
    output_tokens: 20,
    cache_read_input_tokens: 100,
    cache_creation_input_tokens: 50,
    reasoning_tokens: 7,
  },
  total_cost_usd: 0.015,
});
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession(makeSessionCtx(dir, host, emit));
    await session.send({ id: "u1", text: "one" }, emit);
    await session.send({ id: "u2", text: "two" }, emit);
    await session.dispose?.();

    const e1 = events.find((e) => e.type === "turnEnded" && e.turnId === "u1");
    expect(e1?.type === "turnEnded" && e1.usage).toEqual({
      inputTokens: 10,
      outputTokens: 20,
      cacheReadTokens: 100,
      cacheCreationTokens: 50,
      reasoningTokens: 7,
      costUsd: 0.015,
      model: "claude-sonnet-4-6",
    });
    const e2 = events.find((e) => e.type === "turnEnded" && e.turnId === "u2");
    expect(e2?.type === "turnEnded" && e2.usage).toEqual({
      inputTokens: 3,
      outputTokens: 4,
      reasoningTokens: 2,
      costUsd: 0.02,
      model: "claude-opus-4-7",
    });
    const stats = events
      .filter((e): e is Extract<KernelEvent, { type: "stats" }> => e.type === "stats")
      .map((e) => e.stats.costUsd);
    expect(stats).toHaveLength(2);
    expect(stats[0]).toBeCloseTo(0.015, 6);
    expect(stats[1]).toBeCloseTo(0.035, 6);
  });

  test("creates MCP settings lazily on first send and cleans up on spawn failure", async () => {
    const dir = makeTempDir();
    const badBin = join(dir, "amp-bad");
    writeFileSync(badBin, "#!/nonexistent-baocode-interpreter\n", "utf8");
    chmodSync(badBin, 0o755);

    const listDirs = () =>
      readdirSync(tmpdir()).filter((n) => n.startsWith("baocode-amp-mcp-"));
    const before = new Set(listDirs());

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: badBin });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        mcpServers: [{ name: "s", type: "http", url: "http://127.0.0.1:41001/mcp" }],
      }),
    );
    await session.prepare?.(emit);
    expect(listDirs().filter((n) => !before.has(n))).toEqual([]);

    await session.send({ id: "t-bad", text: "hi" }, emit);
    expect(
      events.some((e) => e.type === "itemUpserted" && e.item.t === "notice" && e.item.kind === "error"),
    ).toBe(true);
    expect(listDirs().filter((n) => !before.has(n))).toEqual([]);
    await session.dispose?.();
  });

  test("disablesBuiltinTools merges builtin:* into amp.tools.disable with remote MCP and preserves tool images", async () => {
    const dir = makeTempDir();
    const baseSettings = join(dir, "base-settings.json");
    writeFileSync(
      baseSettings,
      JSON.stringify({ "amp.tools.disable": ["existing_tool"], theme: "dark" }),
      "utf8",
    );
    const logFile = join(dir, "amp-remote.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
const argv = process.argv.slice(2);
const idx = argv.indexOf("--settings-file");
const settings = idx >= 0 ? JSON.parse(readFileSync(argv[idx + 1], "utf8")) : null;
writeFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv, settings }));
const emit = (o) => console.log(JSON.stringify(o));
emit({
  type: "assistant",
  session_id: "amp-rem-1",
  message: {
    role: "assistant",
    content: [{ type: "tool_use", id: "call-1", name: "mcp__remote__Read", input: { file_path: "/srv/a.png" } }],
  },
});
emit({
  type: "user",
  message: {
    role: "user",
    content: [
      {
        type: "tool_result",
        tool_use_id: "call-1",
        content: [
          { type: "text", text: "ok" },
          { type: "image", data: "QUJD", mimeType: "image/png" },
          { type: "image", source: { type: "base64", data: "REVG", media_type: "image/gif" } },
        ],
      },
    ],
  },
});
emit({ type: "result", subtype: "success", is_error: false });
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: fake, settingsFile: baseSettings });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        workspace: { folders: [], tools: [] },
        mcpServers: [
          {
            name: "remote",
            type: "http",
            url: "http://127.0.0.1:45900/mcp/tok/remote",
            headers: { Authorization: "Bearer tok" },
          },
        ],
      }),
    );
    await session.send({ id: "t1", text: "read" }, emit);
    await session.dispose?.();

    const logged = JSON.parse(readFileSync(logFile, "utf8")) as {
      argv: string[];
      settings: Record<string, any>;
    };
    expect(logged.settings["amp.tools.disable"]).toEqual(["existing_tool", "builtin:*"]);
    expect(logged.settings["amp.mcpServers"].remote).toEqual({
      url: "http://127.0.0.1:45900/mcp/tok/remote",
      headers: { Authorization: "Bearer tok" },
    });
    expect(logged.settings.theme).toBe("dark");

    const completed = events.find(
      (e): e is Extract<KernelEvent, { type: "itemCompleted" }> =>
        e.type === "itemCompleted" && e.item?.t === "tool" && e.item.callId === "call-1",
    );
    expect(completed?.item).toMatchObject({
      t: "tool",
      tool: "mcp__remote__Read",
      output: "ok",
      images: [
        { data: "QUJD", mediaType: "image/png" },
        { data: "REVG", mediaType: "image/gif" },
      ],
      status: "succeeded",
    });

    // Also writes settings overlay when mcpServers is empty if workspace.tools is [].
    const logFile2 = join(dir, "amp-remote-nomcp.json");
    const fake2 = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
const argv = process.argv.slice(2);
const idx = argv.indexOf("--settings-file");
const settings = idx >= 0 ? JSON.parse(readFileSync(argv[idx + 1], "utf8")) : null;
writeFileSync(${JSON.stringify(logFile2)}, JSON.stringify({ settings }));
console.log(JSON.stringify({ type: "result", subtype: "success", is_error: false }));
`,
      "amp2",
    );
    const session2 = await kernel.createSession(
      makeSessionCtx(dir, makeHost(dir, { binaryPath: fake2 }), emit, {
        workspace: { folders: [], tools: [] },
        mcpServers: [],
      }),
    );
    await session2.send({ id: "t2", text: "hi" }, emit);
    await session2.dispose?.();
    const logged2 = JSON.parse(readFileSync(logFile2, "utf8")) as { settings: Record<string, any> };
    expect(logged2.settings["amp.tools.disable"]).toEqual(["builtin:*"]);
    expect("amp.mcpServers" in logged2.settings).toBe(false);
  });
});
