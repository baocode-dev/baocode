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
  const dir = mkdtempSync(join(tmpdir(), "baocode-crush-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string): string {
  const jsPath = join(dir, "crush.mjs");
  const binPath = join(dir, "crush");
  writeFileSync(jsPath, scriptBody, "utf8");
  writeFileSync(binPath, `#!/bin/sh\nexec "${process.execPath}" "${jsPath}" "$@"\n`, "utf8");
  chmodSync(binPath, 0o755);
  return binPath;
}

function makeHost(
  dir: string,
  config: Record<string, unknown> = {},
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
    secrets: {},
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

describe("@baocode/kernel-crush", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-crush");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBeUndefined();
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("crush");
    expect(pkg.baocode.cli.installCommand).toContain("@charmland/crush");
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth reports missing binary and fake executable", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-crush") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@charmland/crush");

    const fake = makeFakeCli(dir, `console.log("crush version 1.0.0");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toBe("crush version 1.0.0");
  });

  test("streams `crush run --quiet`, tracks session via `session last --json`, and supports rename/catalog/error", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
const argv = process.argv.slice(2);
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(argv) + "\\n");

if (argv[0] === "--version") { console.log("crush version 1.0.0"); process.exit(0); }
if (argv[0] === "session" && argv[1] === "last") {
  console.log(JSON.stringify({ id: "abc123", uuid: "uuid-crush-1", title: "non-interactive" }));
  process.exit(0);
}
if (argv[0] === "session" && argv[1] === "list") {
  console.log(JSON.stringify([
    { id: "abc123", uuid: "uuid-crush-1", title: "Chat 1", created: "2026-12-01T00:00:00Z", modified: "2026-12-02T00:00:00Z" },
  ]));
  process.exit(0);
}
if (argv[0] === "session" && (argv[1] === "rename" || argv[1] === "delete")) {
  console.log(JSON.stringify({ id: "abc123", uuid: argv[2], renamed: argv[1] === "rename", deleted: argv[1] === "delete" }));
  process.exit(0);
}
if (argv[0] === "run") {
  const dashDash = argv.indexOf("--");
  const prompt = dashDash >= 0 ? argv[dashDash + 1] : "";
  if (prompt === "fail") {
    process.stderr.write("provider error\\n");
    process.exit(2);
  }
  process.stdout.write("\\x1b[32mHello\\x1b[0m ");
  await new Promise((r) => setTimeout(r, 20));
  process.stdout.write("Crush!");
  process.exit(0);
}
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(dir, { binaryPath: fake, model: "openai/gpt-5" });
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
    await session.send({ id: "t1", text: "-leading-dash prompt" }, emit);

    expect(states.some((s) => s.sessionId === "uuid-crush-1")).toBe(true);
    const t1Text = events
      .filter((e) => e.type === "itemCompleted" && e.item?.t === "text" && e.id.startsWith("t1:"))
      .map((e) => (e.type === "itemCompleted" && e.item?.t === "text" ? e.item.text : ""))
      .join("");
    expect(t1Text).toBe("Hello Crush!");

    await session.select?.("permission", "yolo");
    await session.select?.("effort", "high");
    await session.send({ id: "t2", text: "second" }, emit);
    await session.rename?.("Renamed Crush");
    await session.send({ id: "t3", text: "fail" }, emit);
    expect(
      events.some((e) => e.type === "itemUpserted" && e.item.t === "notice" && e.item.kind === "error" && e.item.text.includes("provider error")),
    ).toBe(true);
    await session.dispose?.();

    const listed = await kernel.catalog!.sessionsIn!(dir, host);
    expect(listed).toHaveLength(1);
    expect(listed[0].id).toBe("uuid-crush-1");
    expect(listed[0].title).toBe("Chat 1");
    await kernel.catalog!.delete!("uuid-crush-1", host, dir);

    const calls = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    expect(calls[0]).toEqual([
      "run",
      "--quiet",
      "--cwd",
      dir,
      "--model",
      "openai/gpt-5",
      "--normal",
      "--",
      "-leading-dash prompt",
    ]);
    expect(calls[2]).toContain("--session");
    expect(calls[2]).toContain("uuid-crush-1");
    expect(calls[2]).toContain("--yolo");
    expect(calls[2]).toContain("--reasoning-effort");
    expect(calls[2]).toContain("high");
    expect(calls[3].slice(0, 4)).toEqual(["session", "rename", "uuid-crush-1", "Renamed Crush"]);
  });

  test("cancel kills running crush run subprocess", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
process.stdout.write("partial");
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

  test("injects ctx.brief once on new session, skips turn 2 and resumed, respects ownPrompt, uses stdin when large", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "brief-calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
const argv = process.argv.slice(2);
if (argv[0] === "session" && argv[1] === "last") {
  console.log(JSON.stringify({ meta: { id: "h1", uuid: "uuid-nested-1", title: "ok" }, messages: [] }));
  process.exit(0);
}
const dashDash = argv.indexOf("--");
const stdinText = dashDash >= 0 ? "" : await new Response(Bun.stdin.stream()).text();
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv,
  argPrompt: dashDash >= 0 ? argv[dashDash + 1] : null,
  stdin: stdinText,
}) + "\\n");
process.stdout.write("ok");
`,
    );

    const brief: ForeignBrief = {
      systemPrompt: "SYS_CRUSH",
      instructions: "INST_CRUSH",
      appendedSystemPrompt: "APPEND_CRUSH",
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "RULE_CRUSH" }],
      skills: [{ name: "s", text: "SKILL_CRUSH" }],
    };

    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(() => {}, (s) => states.push(s));
    const host = makeHost(dir, { binaryPath: fake });

    const s1 = await kernel.createSession(makeSessionCtx(dir, host, emit, { brief }));
    await s1.send({ id: "t1", text: "first", notes: ["NOTE_CRUSH"] }, emit);
    expect(states.some((s) => s.sessionId === "uuid-nested-1")).toBe(true);
    await s1.send({ id: "t2", text: "second" }, emit);
    await s1.dispose?.();

    const s2 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        brief,
        resume: { id: "uuid-existing", title: "old", updatedAt: 0, cwd: dir },
      }),
    );
    await s2.send({ id: "t3", text: "resumed" }, emit);
    await s2.dispose?.();

    const s3 = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { brief: { ...brief, ownPrompt: true } }),
    );
    await s3.send({ id: "t4", text: "own" }, emit);
    await s3.dispose?.();

    // Large brief exceeding 8 KiB must switch to stdin.
    const bigBrief: ForeignBrief = {
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "X".repeat(9000) }],
      skills: [],
    };
    const s4 = await kernel.createSession(makeSessionCtx(dir, host, emit, { brief: bigBrief }));
    await s4.send({ id: "t5", text: "big" }, emit);
    await s4.dispose?.();

    const calls = readFileSync(logFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(calls).toHaveLength(5);
    expect(calls[0].argPrompt).toContain("<system-reminder>");
    expect(calls[0].argPrompt).toContain("RULE_CRUSH");
    expect(calls[0].argPrompt.indexOf("</system-reminder>")).toBeLessThan(calls[0].argPrompt.indexOf("NOTE_CRUSH"));
    expect(calls[1].argPrompt).toBe("second");
    expect(calls[2].argPrompt).toBe("resumed");
    expect(calls[3].argPrompt).toContain("SYS_CRUSH");
    expect(calls[3].argPrompt).not.toContain("RULE_CRUSH");
    expect(calls[3].argPrompt).not.toContain("APPEND_CRUSH");
    expect(calls[4].argPrompt).toBeNull();
    expect(calls[4].stdin).toContain("X".repeat(9000));
    expect(calls[4].stdin).toContain("big");
    expect(calls[4].argv.join(" ")).not.toContain("X".repeat(100));
  });

  test("builds 0o700/0o600 CRUSH_GLOBAL_CONFIG overlay preserving crushrc and crush.json, escapes shell chars, and deletes on dispose", async () => {
    const dir = makeTempDir();
    const userCfgDir = join(dir, ".config", "crush");
    mkdirSync(join(userCfgDir, "plugins"), { recursive: true });
    writeFileSync(join(userCfgDir, "crushrc"), "option foo bar\n", "utf8");
    writeFileSync(join(userCfgDir, "CRUSH.md"), "# global\n", "utf8");
    const origCrushJson = JSON.stringify({
      providers: { openai: { api_key: "$OPENAI_API_KEY" } },
      mcp: { existing: { type: "stdio", command: "echo" } },
    });
    writeFileSync(join(userCfgDir, "crush.json"), origCrushJson, "utf8");

    const recordFile = join(dir, "mcp-record.json");
    const fake = makeFakeCli(
      dir,
      `
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const argv = process.argv.slice(2);
if (argv[0] === "session") { console.log(JSON.stringify({ id: "1", uuid: "u1" })); process.exit(0); }
const cfgDir = process.env.CRUSH_GLOBAL_CONFIG;
const cfgPath = cfgDir ? join(cfgDir, "crush.json") : null;
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  argv,
  cfgDir,
  clientServer: process.env.CRUSH_CLIENT_SERVER,
  dirMode: cfgDir ? (statSync(cfgDir).mode & 0o777) : null,
  fileMode: cfgPath ? (statSync(cfgPath).mode & 0o777) : null,
  hasCrushrc: cfgDir ? existsSync(join(cfgDir, "crushrc")) : false,
  crushrcText: cfgDir ? readFileSync(join(cfgDir, "crushrc"), "utf8") : null,
  hasPlugins: cfgDir ? existsSync(join(cfgDir, "plugins")) : false,
  hasCrushMd: cfgDir ? existsSync(join(cfgDir, "CRUSH.md")) : false,
  content: cfgPath ? JSON.parse(readFileSync(cfgPath, "utf8")) : null,
}));
process.stdout.write("ok");
`,
    );

    const token = "crush-secret-tok-42";
    const mcpServers: McpHttpServerConfig[] = [
      {
        name: "plugin:bdop:db",
        type: "http",
        url: `http://127.0.0.1:42000/mcp/${token}/plugin%3Abdop%3Adb`,
        headers: {
          Authorization: `Bearer ${token}`,
          "X-Shell": "val$HOME`id`\\x",
        },
      },
    ];

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession(makeSessionCtx(dir, host, emit, { mcpServers }));
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.cfgDir).toBeTruthy();
    expect(rec.cfgDir).not.toBe(userCfgDir);
    expect(rec.cfgDir.startsWith(tmpdir())).toBe(true);
    expect(rec.clientServer).toBe("false");
    expect(rec.argv.join(" ")).not.toContain(token);
    expect(rec.hasCrushrc).toBe(true);
    expect(rec.crushrcText).toBe("option foo bar\n");
    expect(rec.hasPlugins).toBe(true);
    expect(rec.hasCrushMd).toBe(true);
    if (process.platform !== "win32") {
      expect(rec.dirMode).toBe(0o700);
      expect(rec.fileMode).toBe(0o600);
      expect(lstatSync(join(rec.cfgDir, "crushrc")).isSymbolicLink()).toBe(true);
    }
    expect(rec.content.providers).toEqual({ openai: { api_key: "$OPENAI_API_KEY" } });
    expect(rec.content.mcp.existing).toEqual({ type: "stdio", command: "echo" });
    expect(rec.content.mcp["plugin:bdop:db"]).toEqual({
      type: "http",
      url: mcpServers[0].url,
      sessionless: true,
      headers: {
        Authorization: `Bearer ${token}`,
        "X-Shell": "val\\$HOME\\`id\\`\\\\x",
      },
    });
    expect(readFileSync(join(userCfgDir, "crush.json"), "utf8")).toBe(origCrushJson);

    await session.dispose?.();
    expect(existsSync(rec.cfgDir)).toBe(false);
    expect(existsSync(join(userCfgDir, "crushrc"))).toBe(true);
    expect(existsSync(join(userCfgDir, "plugins"))).toBe(true);
  });

  test("does not set CRUSH_GLOBAL_CONFIG when no MCP servers are configured", async () => {
    const dir = makeTempDir();
    const recordFile = join(dir, "empty-env.json");
    const fake = makeFakeCli(
      dir,
      `
import { writeFileSync } from "node:fs";
const argv = process.argv.slice(2);
if (argv[0] === "session") { console.log("{}"); process.exit(0); }
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  cfgDir: process.env.CRUSH_GLOBAL_CONFIG ?? null,
  clientServer: process.env.CRUSH_CLIENT_SERVER ?? null,
}));
process.stdout.write("ok");
`,
    );
    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession(makeSessionCtx(dir, host, emit));
    await session.send({ id: "t1", text: "hi" }, emit);
    await session.dispose?.();

    expect(JSON.parse(readFileSync(recordFile, "utf8"))).toEqual({
      cfgDir: null,
      clientServer: null,
    });
  });

  test("bridges remote sdkServers through host.mcpCall and closes endpoint on dispose", async () => {
    const dir = makeTempDir();
    const recordFile = join(dir, "rpc.json");
    const fake = makeFakeCli(
      dir,
      `
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const argv = process.argv.slice(2);
if (argv[0] === "session") { console.log("{}"); process.exit(0); }
const cfg = JSON.parse(readFileSync(join(process.env.CRUSH_GLOBAL_CONFIG, "crush.json"), "utf8"));
const srv = cfg.mcp.baocode;
const res = await fetch(srv.url, {
  method: "POST",
  headers: { ...srv.headers, "content-type": "application/json" },
  body: JSON.stringify({ jsonrpc: "2.0", id: 3, method: "ping" }),
});
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  argv,
  url: srv.url,
  headers: srv.headers,
  status: res.status,
  body: await res.json(),
}));
process.stdout.write("ok");
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {
      async mcpCall(server, message) {
        return { jsonrpc: "2.0", id: message.id, result: { pong: server } };
      },
    });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, { mcpServers: [], sdkServers: ["baocode"] }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);

    const rec = JSON.parse(readFileSync(recordFile, "utf8"));
    expect(rec.status).toBe(200);
    expect(rec.body).toEqual({ jsonrpc: "2.0", id: 3, result: { pong: "baocode" } });
    const rawToken = String(rec.headers.Authorization).replace(/^Bearer\s+/i, "");
    expect(rec.argv.join(" ")).not.toContain(rawToken);

    await session.dispose?.();
    await expect(
      fetch(rec.url, { method: "POST", headers: rec.headers, body: "{}" }),
    ).rejects.toThrow();
  });

  test("creates MCP overlay lazily, cleans up on spawn failure, and respects explicit --host", async () => {
    const dir = makeTempDir();
    const badBin = join(dir, "crush-bad");
    writeFileSync(badBin, "#!/nonexistent-baocode-interpreter\n", "utf8");
    chmodSync(badBin, 0o755);

    const listDirs = () =>
      readdirSync(tmpdir()).filter((n) => n.startsWith("baocode-crush-mcp-"));
    const before = new Set(listDirs());

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const badHost = makeHost(dir, { binaryPath: badBin });
    const badSession = await kernel.createSession(
      makeSessionCtx(dir, badHost, emit, {
        mcpServers: [{ name: "s", type: "http", url: "http://127.0.0.1:42001/mcp" }],
      }),
    );
    await badSession.prepare?.(emit);
    expect(listDirs().filter((n) => !before.has(n))).toEqual([]);
    await badSession.send({ id: "t-bad", text: "hi" }, emit);
    expect(listDirs().filter((n) => !before.has(n))).toEqual([]);
    await badSession.dispose?.();

    const recordFile = join(dir, "host-flag.json");
    const fake = makeFakeCli(
      dir,
      `
import { writeFileSync } from "node:fs";
if (process.argv[2] === "session") { console.log("{}"); process.exit(0); }
writeFileSync(${JSON.stringify(recordFile)}, JSON.stringify({
  clientServer: process.env.CRUSH_CLIENT_SERVER ?? null,
}));
process.stdout.write("ok");
`,
    );
    const host = makeHost(dir, { binaryPath: fake, extraArgs: "--host http://127.0.0.1:9999" });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        mcpServers: [{ name: "s", type: "http", url: "http://127.0.0.1:42001/mcp" }],
      }),
    );
    await session.send({ id: "t-host", text: "hi" }, emit);
    await session.dispose?.();
    expect(JSON.parse(readFileSync(recordFile, "utf8"))).toEqual({ clientServer: null });
  });

  test("handles mixed-case Crush.json without overwriting through symlink and propagates CRUSH_CLIENT_SERVER=false to session last/rename", async () => {
    const dir = makeTempDir();
    const userCfgDir = join(dir, ".config", "crush");
    mkdirSync(userCfgDir, { recursive: true });
    const mixedCasePath = join(userCfgDir, "Crush.json");
    const origContent = JSON.stringify({
      providers: { anthropic: { api_key: "keep" } },
      mcp: { existing: { type: "stdio", command: "cat" } },
    });
    writeFileSync(mixedCasePath, origContent, "utf8");

    const logFile = join(dir, "env-calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync, lstatSync, readFileSync } from "node:fs";
import { join } from "node:path";
const argv = process.argv.slice(2);
const cfgDir = process.env.CRUSH_GLOBAL_CONFIG;
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  cmd: argv[0],
  sub: argv[1],
  clientServer: process.env.CRUSH_CLIENT_SERVER ?? null,
  cfgDir: cfgDir ?? null,
  isSymlink: cfgDir ? lstatSync(join(cfgDir, "crush.json")).isSymbolicLink() : null,
  merged: cfgDir ? JSON.parse(readFileSync(join(cfgDir, "crush.json"), "utf8")) : null,
}) + "\\n");
if (argv[0] === "session" && argv[1] === "last") {
  console.log(JSON.stringify({ meta: { id: "h1", uuid: "uuid-local-1", title: "t" }, messages: [] }));
  process.exit(0);
}
if (argv[0] === "session" && argv[1] === "rename") {
  console.log(JSON.stringify({ id: "h1", uuid: argv[2], renamed: true }));
  process.exit(0);
}
process.stdout.write("ok");
`,
    );

    const token = "crush-case-secret";
    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {
      env: { PATH: process.env.PATH, HOME: dir, CRUSH_CLIENT_SERVER: "true" },
    });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        mcpServers: [
          {
            name: "baocode",
            type: "http",
            url: `http://127.0.0.1:42010/mcp/${token}/baocode`,
            headers: { Authorization: `Bearer ${token}` },
          },
        ],
      }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);
    await session.rename?.("New title");
    await session.dispose?.();

    const rows = readFileSync(logFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(rows).toHaveLength(3);
    expect(rows[0].cmd).toBe("run");
    expect(rows[0].clientServer).toBe("false");
    expect(rows[0].isSymlink).toBe(false);
    expect(rows[0].merged.mcp.baocode.headers.Authorization).toBe(`Bearer ${token}`);
    if (process.platform === "darwin" || process.platform === "win32") {
      expect(rows[0].merged.providers).toEqual({ anthropic: { api_key: "keep" } });
      expect(rows[0].merged.mcp.existing).toEqual({ type: "stdio", command: "cat" });
    }
    expect(readFileSync(mixedCasePath, "utf8")).toBe(origContent);
    expect(readFileSync(mixedCasePath, "utf8")).not.toContain(token);

    expect(rows[1].cmd).toBe("session");
    expect(rows[1].sub).toBe("last");
    expect(rows[1].clientServer).toBe("false");

    expect(rows[2].cmd).toBe("session");
    expect(rows[2].sub).toBe("rename");
    expect(rows[2].clientServer).toBe("false");
  });

  test("disablesBuiltinTools writes options.disabled_tools in crush.json overlay alongside remote MCP without extra CLI flags", async () => {
    const dir = makeTempDir();
    const userCfgDir = join(dir, ".config", "crush");
    mkdirSync(userCfgDir, { recursive: true });
    writeFileSync(
      join(userCfgDir, "crush.json"),
      JSON.stringify({
        options: { debug: false, disabled_tools: ["sourcegraph"] },
      }),
      "utf8",
    );
    const logFile = join(dir, "crush-remote.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync, readFileSync } from "node:fs";
import { join } from "node:path";
const argv = process.argv.slice(2);
const cfgDir = process.env.CRUSH_GLOBAL_CONFIG;
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv,
  merged: cfgDir ? JSON.parse(readFileSync(join(cfgDir, "crush.json"), "utf8")) : null,
}) + "\\n");
if (argv[0] === "run") process.stdout.write("done");
`,
    );

    const emit = createSessionEmitter(() => {}, () => {});
    const host = makeHost(dir, { binaryPath: fake }, {
      env: { PATH: process.env.PATH, HOME: dir },
    });
    const session = await kernel.createSession(
      makeSessionCtx(dir, host, emit, {
        workspace: { folders: [], tools: [] },
        mcpServers: [
          {
            name: "remote",
            type: "http",
            url: "http://127.0.0.1:45910/mcp/tok/remote",
            headers: { Authorization: "Bearer tok" },
          },
        ],
      }),
    );
    await session.send({ id: "t1", text: "hi" }, emit);
    await session.dispose?.();

    const rows = readFileSync(logFile, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    const runRow = rows[0];
    expect(runRow.argv[0]).toBe("run");
    expect(runRow.argv).not.toContain("--disabled-tools");
    expect(runRow.argv).not.toContain("--no-tools");
    expect(runRow.merged.mcp.remote).toEqual({
      type: "http",
      url: "http://127.0.0.1:45910/mcp/tok/remote",
      sessionless: true,
      headers: { Authorization: "Bearer tok" },
    });
    expect(runRow.merged.options.debug).toBe(false);
    expect(runRow.merged.options.disabled_tools).toContain("sourcegraph");
    expect(runRow.merged.options.disabled_tools).toContain("bash");
    expect(runRow.merged.options.disabled_tools).toContain("view");
    expect(runRow.merged.options.disabled_tools).toContain("edit");
    expect(runRow.merged.options.disabled_tools).toContain("write");
    expect(runRow.merged.options.disabled_tools).not.toContain("list_mcp_resources");
  });
});
