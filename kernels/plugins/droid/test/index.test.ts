import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  lstatSync,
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

  test("injects ctx.brief once on new session, skips turn 2 and resumed, respects ownPrompt", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "brief-calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
const stdinText = await new Response(Bun.stdin.stream()).text();
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ stdin: stdinText }) + "\\n");
process.stdout.write(JSON.stringify({ type: "completion", session_id: "dr-brief", finalText: "ok" }) + "\\n");
`,
    );

    const brief: ForeignBrief = {
      systemPrompt: "SYS_DROID",
      instructions: "INST_DROID",
      appendedSystemPrompt: "APPEND_DROID",
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "RULE_DROID" }],
      skills: [{ name: "s", text: "SKILL_DROID" }],
    };

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake });

    const s1 = await kernel.createSession(makeSessionCtx(dir, host, emit, { brief }));
    await s1.send({ id: "t1", text: "first", notes: ["NOTE_DROID"] }, emit);
    await s1.send({ id: "t2", text: "second" }, emit);
    await s1.dispose?.();

    const s2 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        brief,
        resume: { id: "dr-existing", title: "old", updatedAt: 0, cwd: dir },
      }),
    );
    await s2.send({ id: "t3", text: "resumed" }, emit);
    await s2.dispose?.();

    const s3 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { brief: { ...brief, ownPrompt: true } }),
    );
    await s3.send({ id: "t4", text: "own" }, emit);
    await s3.dispose?.();

    const calls = readFileSync(logFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(calls).toHaveLength(4);
    expect(calls[0].stdin).toContain("<system-reminder>");
    expect(calls[0].stdin).toContain("RULE_DROID");
    expect(calls[0].stdin.indexOf("</system-reminder>")).toBeLessThan(calls[0].stdin.indexOf("NOTE_DROID"));
    expect(calls[1].stdin).toBe("second");
    expect(calls[2].stdin).toBe("resumed");
    expect(calls[3].stdin).toContain("SYS_DROID");
    expect(calls[3].stdin).not.toContain("RULE_DROID");
    expect(calls[3].stdin).not.toContain("APPEND_DROID");
  });

  test("builds 0o700 HOME overlay with merged 0o600 .factory/mcp.json, preserves XDG and dotfiles, deletes on dispose", async () => {
    const dir = makeTempDir();
    const origHome = join(dir, "real-home");
    mkdirSync(join(origHome, ".factory", "sessions"), { recursive: true });
    writeFileSync(join(origHome, ".gitconfig"), "[user]\nname = test\n", "utf8");
    writeFileSync(join(origHome, ".factory", "settings.json"), JSON.stringify({ model: "custom:foo" }), "utf8");
    writeFileSync(join(origHome, ".factory", "sessions", "s1.json"), "{}", "utf8");
    const origMcp = JSON.stringify({
      mcpServers: {
        linear: { type: "http", url: "https://mcp.linear.app/mcp", disabled: false },
      },
    });
    writeFileSync(join(origHome, ".factory", "mcp.json"), origMcp, "utf8");

    const recordFile = join(dir, "mcp-record.json");
    const fake = makeFakeCli(
      dir,
      `
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const home = process.env.HOME;
const factoryDir = join(home, ".factory");
const mcpPath = join(factoryDir, "mcp.json");
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  argv: process.argv.slice(2),
  home,
  xdgConfig: process.env.XDG_CONFIG_HOME,
  xdgCache: process.env.XDG_CACHE_HOME,
  xdgData: process.env.XDG_DATA_HOME,
  homeMode: statSync(home).mode & 0o777,
  factoryMode: statSync(factoryDir).mode & 0o777,
  fileMode: statSync(mcpPath).mode & 0o777,
  hasGitconfig: existsSync(join(home, ".gitconfig")),
  hasSettings: existsSync(join(factoryDir, "settings.json")),
  hasSessions: existsSync(join(factoryDir, "sessions", "s1.json")),
  content: JSON.parse(readFileSync(mcpPath, "utf8")),
}));
process.stdout.write(JSON.stringify({ type: "completion", session_id: "dr-mcp", finalText: "ok" }) + "\\n");
`,
    );

    const token = "droid-secret-tok-77";
    const mcpServers: McpHttpServerConfig[] = [
      {
        name: "plugin:bdop:db",
        type: "http",
        url: `http://127.0.0.1:43000/mcp/${token}/plugin%3Abdop%3Adb`,
        headers: { Authorization: `Bearer ${token}` },
      },
    ];

    const customCache = join(dir, "custom-cache");
    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {}, {
      env: { PATH: process.env.PATH, HOME: origHome, XDG_CACHE_HOME: customCache },
    });
    const session = await kernel.createSession(makeSessionCtx(dir, host, emit, { mcpServers }));
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.home).not.toBe(origHome);
    expect(rec.home.startsWith(tmpdir())).toBe(true);
    expect(rec.xdgConfig).toBe(join(origHome, ".config"));
    expect(rec.xdgCache).toBe(customCache);
    expect(rec.xdgData).toBe(join(origHome, ".local", "share"));
    expect(rec.argv.join(" ")).not.toContain(token);
    expect(rec.hasGitconfig).toBe(true);
    expect(rec.hasSettings).toBe(true);
    expect(rec.hasSessions).toBe(true);
    if (process.platform !== "win32") {
      expect(rec.homeMode).toBe(0o700);
      expect(rec.factoryMode).toBe(0o700);
      expect(rec.fileMode).toBe(0o600);
      expect(lstatSync(join(rec.home, ".gitconfig")).isSymbolicLink()).toBe(true);
      expect(lstatSync(join(rec.home, ".factory", "settings.json")).isSymbolicLink()).toBe(true);
      expect(lstatSync(join(rec.home, ".factory", "mcp.json")).isSymbolicLink()).toBe(false);
    }
    expect(rec.content.mcpServers.linear).toEqual({
      type: "http",
      url: "https://mcp.linear.app/mcp",
      disabled: false,
    });
    expect(rec.content.mcpServers["plugin:bdop:db"]).toEqual({
      type: "http",
      url: mcpServers[0].url,
      headers: { Authorization: `Bearer ${token}` },
      disabled: false,
      oauth: false,
    });
    expect(readFileSync(join(origHome, ".factory", "mcp.json"), "utf8")).toBe(origMcp);

    await session.dispose?.();
    expect(existsSync(rec.home)).toBe(false);
    // Real home contents must remain intact after removing symlinks.
    expect(existsSync(join(origHome, ".gitconfig"))).toBe(true);
    expect(existsSync(join(origHome, ".factory", "sessions", "s1.json"))).toBe(true);
    expect(existsSync(join(origHome, ".factory", "settings.json"))).toBe(true);
  });

  test("handles missing HOME gracefully and leaves HOME untouched when no MCP servers exist", async () => {
    const dir = makeTempDir();
    const recordFile = join(dir, "home-check.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync, existsSync } from "node:fs";
import { join } from "node:path";
appendFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  home: process.env.HOME ?? null,
  hasMcp: process.env.HOME ? existsSync(join(process.env.HOME, ".factory", "mcp.json")) : false,
}) + "\\n");
process.stdout.write(JSON.stringify({ type: "completion", finalText: "ok" }) + "\\n");
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});

    // No MCP servers: HOME unchanged.
    const h1 = makeHost(dir, { binaryPath: fake });
    const s1 = await kernel.createSession(makeSessionCtx(dir, h1, emit));
    await s1.send({ id: "t1", text: "hi" }, emit);
    await s1.dispose?.();

    // Missing origHome with MCP servers: overlay still created cleanly.
    const missingHome = join(dir, "does-not-exist");
    const h2 = makeHost(dir, { binaryPath: fake }, {}, {
      env: { PATH: process.env.PATH, HOME: missingHome },
    });
    const s2 = await kernel.createSession(
      makeSessionCtx(dir, h2, emit, {
        mcpServers: [{ name: "s", type: "http", url: "http://127.0.0.1:43100/mcp" }],
      }),
    );
    await s2.send({ id: "t2", text: "hi" }, emit);
    await s2.dispose?.();

    const rows = readFileSync(recordFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(rows[0]).toEqual({ home: dir, hasMcp: false });
    expect(rows[1].home).not.toBe(missingHome);
    expect(rows[1].hasMcp).toBe(true);
    expect(existsSync(rows[1].home)).toBe(false);
  });

  test("bridges remote sdkServers through host.mcpCall and closes endpoint on dispose", async () => {
    const dir = makeTempDir();
    const recordFile = join(dir, "rpc.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const cfg = JSON.parse(readFileSync(join(process.env.HOME, ".factory", "mcp.json"), "utf8"));
const srv = cfg.mcpServers.baocode;
const res = await fetch(srv.url, {
  method: "POST",
  headers: { ...srv.headers, "content-type": "application/json" },
  body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "tools/list", params: {} }),
});
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  argv: process.argv.slice(2),
  url: srv.url,
  headers: srv.headers,
  oauth: srv.oauth,
  status: res.status,
  body: await res.json(),
}));
process.stdout.write(JSON.stringify({ type: "completion", finalText: "ok" }) + "\\n");
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {}, {
      async mcpCall(server, message) {
        return { jsonrpc: "2.0", id: message.id, result: { server } };
      },
    });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { mcpServers: [], sdkServers: ["baocode"] }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.status).toBe(200);
    expect(rec.oauth).toBe(false);
    expect(rec.body).toEqual({ jsonrpc: "2.0", id: 9, result: { server: "baocode" } });
    const rawToken = String(rec.headers.Authorization).replace(/^Bearer\s+/i, "");
    expect(rec.argv.join(" ")).not.toContain(rawToken);

    await session.dispose?.();
    await expect(
      fetch(rec.url, { method: "POST", headers: rec.headers, body: "{}" }),
    ).rejects.toThrow();
  });

  test("maps extended usage fields (camelCase/snake_case), accumulates session cost, and classifies MCP tools", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
const out = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
if (process.argv.includes("-s")) {
  out({
    type: "result",
    session_id: "dr-u",
    model: "gpt-5.4",
    usage: {
      input_tokens: 5,
      output_tokens: 6,
      cache_read_input_tokens: 12,
      cache_creation_input_tokens: 3,
      thinking_tokens: 4,
    },
    cost_usd: 0.03,
  });
  process.exit(0);
}
out({ type: "system", session_id: "dr-u", model: "claude-opus-4-7" });
out({ type: "tool_call", id: "m1", toolName: "MCP:baocode/ping", parameters: {} });
out({ type: "tool_result", id: "m1", value: "pong", isError: false });
out({
  type: "completion",
  session_id: "dr-u",
  usage: {
    inputTokens: 10,
    outputTokens: 20,
    cacheReadTokens: 40,
    cacheCreationTokens: 8,
    reasoningTokens: 5,
    costUsd: 0.01,
  },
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

    const mcpTool = events.find((e) => e.type === "itemCompleted" && e.item?.t === "tool");
    expect(mcpTool?.type === "itemCompleted" && mcpTool.item?.t === "tool" && mcpTool.item.kind).toBe("mcp");

    const e1 = events.find((e) => e.type === "turnEnded" && e.turnId === "u1");
    expect(e1?.type === "turnEnded" && e1.usage).toEqual({
      inputTokens: 10,
      outputTokens: 20,
      cacheReadTokens: 40,
      cacheCreationTokens: 8,
      reasoningTokens: 5,
      costUsd: 0.01,
      model: "claude-opus-4-7",
    });
    const e2 = events.find((e) => e.type === "turnEnded" && e.turnId === "u2");
    expect(e2?.type === "turnEnded" && e2.usage).toEqual({
      inputTokens: 5,
      outputTokens: 6,
      cacheReadTokens: 12,
      cacheCreationTokens: 3,
      reasoningTokens: 4,
      costUsd: 0.03,
      model: "gpt-5.4",
    });
    const stats = events
      .filter((e): e is Extract<KernelEvent, { type: "stats" }> => e.type === "stats")
      .map((e) => e.stats.costUsd);
    expect(stats).toHaveLength(2);
    expect(stats[0]).toBeCloseTo(0.01, 6);
    expect(stats[1]).toBeCloseTo(0.04, 6);
  });

  test("creates HOME overlay lazily on first send and cleans up on spawn failure", async () => {
    const dir = makeTempDir();
    const badBin = join(dir, "droid-bad");
    writeFileSync(badBin, "#!/nonexistent-baocode-interpreter\n", "utf8");
    chmodSync(badBin, 0o755);

    const listDirs = () =>
      readdirSync(tmpdir()).filter((n) => n.startsWith("baocode-droid-home-"));
    const before = new Set(listDirs());

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: badBin });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        mcpServers: [{ name: "s", type: "http", url: "http://127.0.0.1:43200/mcp" }],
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

  test("writes clean remote MCP config without fragile tool flags and preserves tool_result images", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "droid-remote.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const argv = process.argv.slice(2);
const mcp = JSON.parse(readFileSync(join(process.env.HOME, ".factory", "mcp.json"), "utf8"));
writeFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv, mcp }));
const emit = (o) => console.log(JSON.stringify(o));
emit({ type: "system", subtype: "init", session_id: "dr-rem-1" });
emit({ type: "tool_call", id: "dc-1", toolName: "mcp__remote__Read", parameters: { file_path: "/srv/x.png" } });
emit({
  type: "tool_result",
  id: "dc-1",
  isError: false,
  value: {
    content: [
      { type: "text", text: "img" },
      { type: "image", data: "QUJD", mimeType: "image/png" },
      { type: "image", source: { type: "base64", data: "REVG", media_type: "image/jpeg" } },
    ],
  },
});
emit({ type: "completion", finalText: "done" });
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        workspace: { folders: [], tools: [] },
        mcpServers: [
          {
            name: "remote",
            type: "http",
            url: "http://127.0.0.1:45920/mcp/tok/remote",
            headers: { Authorization: "Bearer tok" },
          },
        ],
      }),
    );
    await session.send({ id: "t1", text: "read" }, emit);
    await session.dispose?.();

    const logged = JSON.parse(readFileSync(logFile, "utf8")) as {
      argv: string[];
      mcp: Record<string, any>;
    };
    expect(logged.argv).not.toContain("--disabled-tools");
    expect(logged.argv).not.toContain("--remove-tools");
    expect(logged.argv).not.toContain("--only-tools");
    expect(logged.mcp.mcpServers.remote).toEqual({
      type: "http",
      url: "http://127.0.0.1:45920/mcp/tok/remote",
      disabled: false,
      oauth: false,
      headers: { Authorization: "Bearer tok" },
    });

    const completed = events.find(
      (e): e is Extract<KernelEvent, { type: "itemCompleted" }> =>
        e.type === "itemCompleted" && e.item?.t === "tool" && e.item.callId === "dc-1",
    );
    expect(completed?.item).toMatchObject({
      t: "tool",
      tool: "mcp__remote__Read",
      output: "img",
      images: [
        { data: "QUJD", mediaType: "image/png" },
        { data: "REVG", mediaType: "image/jpeg" },
      ],
      status: "succeeded",
    });
  });
});
