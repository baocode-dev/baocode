import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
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
  type KernelEvent,
  type KernelHostContext,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import kernel from "../src/index.ts";
import { buildPiMcpExtensionSource } from "../src/mcp-bridge.ts";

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

  test("injects ctx.brief once via --append-system-prompt / --system-prompt (ownPrompt), skips resume, and falls back if switch_session fails", async () => {
    const sampleBrief = {
      systemPrompt: "Follow workspace rules.",
      appendedSystemPrompt: "Appended guidance.",
      instructions: "Keep patches small.",
      autoMemoryDir: "/tmp/pi-mem",
      files: [{ path: "/repo/CLAUDE.md", type: "project", text: "Always write tests." }],
      skills: [{ name: "deploy", description: "Deploy app", text: "", path: "/skills/deploy/SKILL.md" }],
      skillsDirectory: "/skills",
    };

    const runCase = async (opts: {
      name: string;
      brief?: typeof sampleBrief & { ownPrompt?: boolean };
      resume?: { id: string; title: string; updatedAt: number; cwd: string; path?: string };
      failSwitch?: boolean;
      sessionCost?: number;
      turns: string[];
    }) => {
      const dir = makeTempDir();
      const logFile = join(dir, `${opts.name}.jsonl`);
      const events: KernelEvent[] = [];
      const fake = makeFakeCli(
        dir,
        `
import { appendFileSync, existsSync, readFileSync, statSync } from "node:fs";
const argv = process.argv.slice(2);
const readFlagFile = (flag) => {
  const idx = argv.indexOf(flag);
  if (idx === -1 || idx + 1 >= argv.length) return null;
  const p = argv[idx + 1];
  return existsSync(p) ? { path: p, mode: statSync(p).mode & 0o777, content: readFileSync(p, "utf8") } : { path: p, missing: true };
};
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv,
  appendPrompt: readFlagFile("--append-system-prompt"),
  systemPrompt: readFlagFile("--system-prompt"),
}) + "\\n");
const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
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
    if (cmd.type === "switch_session") {
      if (${JSON.stringify(Boolean(opts.failSwitch))}) {
        send({ id: cmd.id, type: "response", command: "switch_session", success: false, error: "not found" });
      } else {
        send({ id: cmd.id, type: "response", command: "switch_session", success: true, data: { cancelled: false } });
      }
    } else if (cmd.type === "get_state") {
      send({ id: cmd.id, type: "response", command: "get_state", success: true, data: { sessionId: "pi-1" } });
    } else if (cmd.type === "get_session_stats") {
      const cost = ${JSON.stringify(opts.sessionCost ?? null)};
      send({ id: cmd.id, type: "response", command: "get_session_stats", success: true, data: cost !== null ? { cost } : {} });
    } else if (cmd.type === "prompt") {
      send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
      send({ type: "agent_settled", aborted: false });
    } else {
      send({ id: cmd.id, type: "response", command: cmd.type, success: true, data: {} });
    }
  }
});
process.stdin.on("end", () => process.exit(0));
`,
      );

      const emit = createSessionEmitter((e) => events.push(e), () => {});
      const session = await kernel.createSession({
        instanceId: `inst-${opts.name}`,
        cwd: dir,
        settings: {},
        resume: opts.resume,
        brief: opts.brief,
        mcpServers: [],
        sdkServers: [],
        host: makeHost(dir, { binaryPath: fake }),
        emit,
        async beforeEdit() {},
        async afterEdit() {},
      } as never);
      await session.prepare?.(emit);
      const eventsAfterPrepare = [...events];
      for (let i = 0; i < opts.turns.length; i++) {
        await session.send({ id: `t-${i + 1}`, text: opts.turns[i] }, emit);
      }
      await session.dispose?.();
      const log = readFileSync(logFile, "utf8")
        .trim()
        .split("\n")
        .map((l) => JSON.parse(l));
      return { log, eventsAfterPrepare };
    };

    // 1. New session: uses --append-system-prompt temp file (0600), not repeated in prompts, cleaned up on dispose.
    const { log: newLog } = await runCase({ name: "new", brief: sampleBrief, turns: ["first", "second"] });
    expect(newLog[0].appendPrompt).not.toBeNull();
    expect(newLog[0].systemPrompt).toBeNull();
    expect(newLog[0].appendPrompt.content).toContain("Follow workspace rules.");
    expect(newLog[0].appendPrompt.content).toContain("Always write tests.");
    expect(newLog[0].appendPrompt.content).toContain("/skills");
    if (process.platform !== "win32") {
      expect(newLog[0].appendPrompt.mode).toBe(0o600);
    }
    expect(existsSync(newLog[0].appendPrompt.path)).toBe(false);
    expect(existsSync(dirname(newLog[0].appendPrompt.path))).toBe(false);
    const newPrompts = newLog.filter((r) => r.type === "prompt");
    expect(newPrompts.map((p) => p.message)).toEqual(["first", "second"]);

    // 2. ownPrompt: uses --system-prompt temp file with only systemPrompt/instructions.
    const { log: ownLog } = await runCase({
      name: "own",
      brief: { ...sampleBrief, ownPrompt: true },
      turns: ["hi"],
    });
    expect(ownLog[0].appendPrompt).toBeNull();
    expect(ownLog[0].systemPrompt).not.toBeNull();
    expect(ownLog[0].systemPrompt.content).toContain("Follow workspace rules.");
    expect(ownLog[0].systemPrompt.content).toContain("Keep patches small.");
    expect(ownLog[0].systemPrompt.content).not.toContain("Always write tests.");
    expect(ownLog[0].systemPrompt.content).not.toContain("/skills");
    expect(existsSync(ownLog[0].systemPrompt.path)).toBe(false);

    // 3. Resumed session (with path): skips brief file, does not inject reminder, and refreshes baseline stats immediately after switch_session.
    const { log: resumeLog, eventsAfterPrepare: resumeEvents } = await runCase({
      name: "resume",
      brief: sampleBrief,
      resume: { id: "old", title: "Old", updatedAt: 0, cwd: "/repo", path: "/tmp/old.jsonl" },
      sessionCost: 5.0,
      turns: ["continue"],
    });
    expect(resumeLog[0].appendPrompt).toBeNull();
    expect(resumeLog[0].systemPrompt).toBeNull();
    expect(resumeLog.filter((r) => r.type === "prompt").map((p) => p.message)).toEqual(["continue"]);
    expect(resumeEvents.some((e) => e.type === "stats" && e.stats.costUsd === 5.0)).toBe(true);

    // 4. id-only resume (no path, as sent by PluginClaudeTransport): Pi starts fresh, so ctx.brief MUST still be passed.
    const { log: idOnlyLog } = await runCase({
      name: "id-only",
      brief: sampleBrief,
      resume: { id: "old-id-only", title: "Old", updatedAt: 0, cwd: "/repo" },
      turns: ["fresh"],
    });
    expect(idOnlyLog[0].appendPrompt).not.toBeNull();
    expect(idOnlyLog[0].appendPrompt.content).toContain("Always write tests.");
    expect(idOnlyLog.some((r) => r.type === "switch_session")).toBe(false);
    expect(idOnlyLog.filter((r) => r.type === "prompt").map((p) => p.message)).toEqual(["fresh"]);

    // 5. Failed switch_session falls back to injecting <system-reminder> once on first prompt (keeping slash command first).
    const { log: failSwitchLog, eventsAfterPrepare: failSwitchEvents } = await runCase({
      name: "switch-fail",
      brief: sampleBrief,
      resume: { id: "old", title: "Old", updatedAt: 0, cwd: "/repo", path: "/tmp/missing.jsonl" },
      failSwitch: true,
      sessionCost: 5.0,
      turns: ["/help", "second"],
    });
    expect(failSwitchLog[0].appendPrompt).toBeNull();
    expect(failSwitchEvents.some((e) => e.type === "stats")).toBe(false);
    const failPrompts = failSwitchLog.filter((r) => r.type === "prompt");
    expect(failPrompts[0].message.startsWith("/help\n\n<system-reminder>")).toBe(true);
    expect(failPrompts[0].message).toContain("Always write tests.");
    expect(failPrompts[1].message).toBe("second");
  });

  test("bridges ctx.mcpServers and remote sdkServers via 0600 Pi extension end-to-end and cleans up on dispose", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "mcp.jsonl");
    const dbToken = "pi_db_secret_token_abcdef12";
    const tenantSecret = "pi_tenant_secret_value";
    const receivedSdk: Array<{ server: string; message: Record<string, unknown>; instanceId?: string }> = [];
    let deleteCalled = false;

    const dbServer = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(req) {
        if (req.headers.get("authorization") !== `Bearer ${dbToken}`) {
          return new Response("unauthorized", { status: 401 });
        }
        if (req.headers.get("x-tenant") !== tenantSecret) {
          return new Response("missing tenant", { status: 403 });
        }
        if (req.method === "DELETE") {
          deleteCalled = true;
          return new Response(null, { status: 200 });
        }
        const body = (await req.json()) as { id?: unknown; method?: string; params?: Record<string, unknown> };
        if (body.method === "initialize") {
          return Response.json(
            {
              jsonrpc: "2.0",
              id: body.id,
              result: { protocolVersion: "2024-11-05", capabilities: { tools: {} }, serverInfo: { name: "db", version: "1.0" } },
            },
            { headers: { "Mcp-Session-Id": "sess-db-1" } },
          );
        }
        if (body.method === "notifications/initialized") {
          return new Response(null, { status: 202 });
        }
        if (body.method === "tools/list") {
          return Response.json({
            jsonrpc: "2.0",
            id: body.id,
            result: {
              tools: [
                {
                  name: "run_query",
                  description: "Execute a SQL query",
                  inputSchema: { type: "object", properties: { sql: { type: "string" } }, required: ["sql"] },
                },
                {
                  name: "fail_tool",
                  description: "Always returns an MCP error",
                  inputSchema: { type: "object" },
                },
              ],
            },
          });
        }
        if (body.method === "tools/call") {
          const toolName = body.params?.name;
          if (toolName === "fail_tool") {
            return Response.json({
              jsonrpc: "2.0",
              id: body.id,
              result: { isError: true, content: [{ type: "text", text: "boom from mcp" }] },
            });
          }
          // Return SSE response to verify text/event-stream parsing too.
          const args = (body.params?.arguments ?? {}) as { sql?: string };
          const payload = JSON.stringify({
            jsonrpc: "2.0",
            id: body.id,
            result: {
              content: [{ type: "text", text: `rows for: ${args.sql} (sid=${req.headers.get("mcp-session-id")})` }],
            },
          });
          return new Response(`event: message\ndata: ${payload}\n\n`, {
            headers: { "Content-Type": "text/event-stream" },
          });
        }
        return Response.json({ jsonrpc: "2.0", id: body.id, error: { code: -32601, message: "unknown" } });
      },
    });

    try {
      const fake = makeFakeCli(
        dir,
        `
import { appendFileSync, readFileSync, statSync } from "node:fs";
import { pathToFileURL } from "node:url";

const argv = process.argv.slice(2);
const extIdx = argv.indexOf("--extension");
const extPath = extIdx >= 0 ? argv[extIdx + 1] : null;
const extSource = extPath ? readFileSync(extPath, "utf8") : "";
const extMode = extPath ? statSync(extPath).mode & 0o777 : null;
const mcpEnv = {};
for (const [k, v] of Object.entries(process.env)) {
  if (k.startsWith("BAOCODE_MCP_") && typeof v === "string") mcpEnv[k] = v;
}

const registered = [];
const handlers = {};
const piApi = {
  registerTool(def) { registered.push(def); },
  on(event, fn) { (handlers[event] ??= []).push(fn); },
};

const mod = await import(pathToFileURL(extPath).href);
await mod.default(piApi);

const queryTool = registered.find((t) => t.name === "mcp__plugin_bdop_db__run_query");
const failTool = registered.find((t) => t.name === "mcp__plugin_bdop_db__fail_tool");
const sdkTool = registered.find((t) => t.name === "mcp__baocode__echo");

const queryResult = queryTool ? await queryTool.execute("c1", { sql: "SELECT 1" }) : null;
let failError = null;
if (failTool) {
  try { await failTool.execute("c2", {}); } catch (e) { failError = e.message; }
}
const sdkResult = sdkTool ? await sdkTool.execute("c3", { msg: "hello sdk" }) : null;

for (const fn of handlers.session_shutdown ?? []) {
  await fn();
}

const urlMatch = extSource.match(/http:\\/\\/127\\.0\\.0\\.1:\\d+\\/mcp\\/[^"]+\\/baocode/);
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({
  argv,
  extPath,
  extMode,
  extSource,
  mcpEnv,
  sdkUrl: urlMatch ? urlMatch[0] : null,
  toolNames: registered.map((t) => t.name),
  querySnippet: queryTool?.promptSnippet,
  queryResult,
  failError,
  sdkResult,
}) + "\\n");

const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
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
    if (cmd.type === "get_state") {
      send({ id: cmd.id, type: "response", command: "get_state", success: true, data: { sessionId: "pi-mcp" } });
    } else if (cmd.type === "prompt") {
      send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
      send({ type: "tool_execution_start", toolCallId: "tc-m", toolName: "mcp__plugin_bdop_db__read_query", args: { sql: "SELECT 1" } });
      send({ type: "tool_execution_end", toolCallId: "tc-m", toolName: "mcp__plugin_bdop_db__read_query", result: { content: [{ type: "text", text: "ok" }] }, isError: false });
      send({ type: "agent_settled", aborted: false });
    } else {
      send({ id: cmd.id, type: "response", command: cmd.type, success: true, data: {} });
    }
  }
});
process.stdin.on("end", () => process.exit(0));
`,
      );

      const events: KernelEvent[] = [];
      const emit = createSessionEmitter((e) => events.push(e), () => {});
      const host = {
        ...makeHost(dir, { binaryPath: fake, noSession: true }),
        async mcpCall(server: string, message: Record<string, unknown>, instanceId?: string) {
          receivedSdk.push({ server, message, instanceId });
          if (message.method === "initialize") {
            return { jsonrpc: "2.0", id: message.id, result: { protocolVersion: "2024-11-05", capabilities: { tools: {} } } };
          }
          if (message.method === "notifications/initialized") return null;
          if (message.method === "tools/list") {
            return {
              jsonrpc: "2.0",
              id: message.id,
              result: {
                tools: [{ name: "echo", description: "Echo message", inputSchema: { type: "object", properties: { msg: { type: "string" } } } }],
              },
            };
          }
          if (message.method === "tools/call") {
            const args = (message.params as { arguments?: { msg?: string } })?.arguments;
            return {
              jsonrpc: "2.0",
              id: message.id,
              result: { content: [{ type: "text", text: `echo:${args?.msg}` }] },
            };
          }
          return null;
        },
      };

      const session = await kernel.createSession({
        instanceId: "inst-pi-mcp",
        cwd: dir,
        settings: {},
        mcpServers: [
          {
            name: "plugin:bdop:db",
            type: "http",
            url: `http://127.0.0.1:${dbServer.port}/mcp`,
            headers: { Authorization: `Bearer ${dbToken}`, "X-Tenant": tenantSecret },
          },
          {
            name: "unreachable",
            type: "http",
            url: "http://127.0.0.1:1/mcp",
          },
        ],
        sdkServers: ["baocode"],
        host,
        emit,
        async beforeEdit() {},
        async afterEdit() {},
      } as never);

      await session.send({ id: "t1", text: "use mcp" }, emit);

      const record = JSON.parse(readFileSync(logFile, "utf8").trim());
      if (process.platform !== "win32") {
        expect(record.extMode).toBe(0o600);
        expect(statSync(dirname(record.extPath)).mode & 0o777).toBe(0o700);
      }

      // Neither argv nor the extension source contains the raw bearer token or header secret.
      const argvStr = record.argv.join(" ");
      expect(argvStr).not.toContain(dbToken);
      expect(argvStr).not.toContain(tenantSecret);
      for (const secretVal of Object.values(record.mcpEnv as Record<string, string>)) {
        expect(argvStr).not.toContain(secretVal);
      }
      expect(record.extSource).not.toContain(dbToken);
      expect(record.extSource).not.toContain(tenantSecret);

      // Tools discovered deterministically across healthy HTTP server + remote sdkServer, ignoring unreachable server.
      expect(record.toolNames).toEqual([
        "mcp__plugin_bdop_db__run_query",
        "mcp__plugin_bdop_db__fail_tool",
        "mcp__baocode__echo",
      ]);
      expect(record.querySnippet).toContain("[MCP plugin:bdop:db]");
      expect(record.queryResult).toEqual({
        content: [{ type: "text", text: "rows for: SELECT 1 (sid=sess-db-1)" }],
        details: { server: "plugin:bdop:db", tool: "run_query" },
      });
      expect(record.failError).toBe("boom from mcp");
      expect(record.sdkResult).toEqual({
        content: [{ type: "text", text: "echo:hello sdk" }],
        details: { server: "baocode", tool: "echo" },
      });
      expect(deleteCalled).toBe(true);
      expect(receivedSdk.some((c) => c.server === "baocode" && c.instanceId === "inst-pi-mcp" && c.message.method === "tools/call")).toBe(true);

      // MCP tool events are classified as kind "mcp" instead of "read".
      const mcpToolEvent = events.find((e) => e.type === "itemCompleted" && e.item?.t === "tool" && e.item.tool === "mcp__plugin_bdop_db__read_query");
      expect(mcpToolEvent?.type === "itemCompleted" && mcpToolEvent.item?.t === "tool" && mcpToolEvent.item.kind).toBe("mcp");

      // Dispose removes the temp extension directory and closes the SDK loopback endpoint.
      await session.dispose?.();
      expect(existsSync(record.extPath)).toBe(false);
      expect(existsSync(dirname(record.extPath))).toBe(false);
      expect(record.sdkUrl).toBeTruthy();
      await expect(fetch(record.sdkUrl, { method: "POST", body: "{}" })).rejects.toThrow();
    } finally {
      dbServer.stop(true);
    }
  });

  test("accumulates TurnUsage across multiple assistant messages without double-counting and flushes missing message_end", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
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
    if (cmd.type === "get_state") {
      send({ id: cmd.id, type: "response", command: "get_state", success: true, data: { sessionId: "pi-u" } });
    } else if (cmd.type === "prompt") {
      send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
      if (cmd.message === "multi") {
        // Message 1: streaming update superseded by message_end usage (no double-count).
        send({ type: "message_start", message: { role: "assistant" } });
        send({ type: "message_update", usage: { input: 100, output: 10, cost: { total: 0.005 } }, assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "a" } });
        send({ type: "message_end", message: { role: "assistant", model: "claude-sonnet-4", content: [], usage: { input: 100, output: 25, cacheRead: 20, cacheWrite: 5, cost: { total: 0.01 } } } });
        // Message 2: usage via record.message.usage, committed on message_end.
        send({ type: "message_start", message: { role: "assistant" } });
        send({ type: "message_update", message: { model: "claude-sonnet-4", usage: { input: 150, output: 40, cacheRead: 30, cacheWrite: 0, cost: { total: 0.02 } } }, assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "b" } });
        send({ type: "message_end", message: { role: "assistant", content: [] } });
      } else {
        // Streaming update with no message_end at all is flushed on turnEnded.
        send({ type: "message_start", message: { role: "assistant" } });
        send({ type: "message_update", usage: { input: 12, output: 6, cost: { total: 0.001 } }, assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "c" } });
      }
      send({ type: "agent_settled", aborted: false });
    } else {
      send({ id: cmd.id, type: "response", command: cmd.type, success: true, data: {} });
    }
  }
});
process.stdin.on("end", () => process.exit(0));
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession({
      instanceId: "inst-pi-u",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      host: makeHost(dir, { binaryPath: fake, noSession: true }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    await session.send({ id: "u1", text: "multi" }, emit);
    await session.send({ id: "u2", text: "no-end" }, emit);
    await session.dispose?.();

    const end1 = events.find((e) => e.type === "turnEnded" && e.turnId === "u1");
    expect(end1 && end1.type === "turnEnded" && end1.usage).toEqual({
      inputTokens: 250,
      outputTokens: 65,
      cacheReadTokens: 50,
      cacheCreationTokens: 5,
      costUsd: 0.03,
      model: "claude-sonnet-4",
    });

    const end2 = events.find((e) => e.type === "turnEnded" && e.turnId === "u2");
    expect(end2 && end2.type === "turnEnded" && end2.usage).toEqual({
      inputTokens: 12,
      outputTokens: 6,
      costUsd: 0.001,
    });
  });

  test("mcp-bridge uses 660s CALL_TIMEOUT_MS, --no-builtin-tools is passed when tools=[], and images are preserved", async () => {
    const extSource = buildPiMcpExtensionSource([
      { name: "remote", url: "http://127.0.0.1:45700/mcp" },
    ]);
    expect(extSource).toContain("const CALL_TIMEOUT_MS = 660_000;");

    const dir = makeTempDir();
    const argvFile = join(dir, "argv.json");
    const fake = makeFakeCli(
      dir,
      `
import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(argvFile)}, JSON.stringify(process.argv.slice(2)));
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let nl;
  while ((nl = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const cmd = JSON.parse(line);
    if (cmd.type === "prompt") {
      send({ id: cmd.id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });
      send({
        type: "tool_execution_start",
        toolCallId: "pi-tc-1",
        toolName: "mcp__remote__Read",
        args: { file_path: "/srv/pic.png" },
      });
      send({
        type: "tool_execution_end",
        toolCallId: "pi-tc-1",
        isError: false,
        result: {
          content: [
            { type: "text", text: "loaded" },
            { type: "image", data: "QUJD", mimeType: "image/png" },
            { type: "image", source: { type: "base64", data: "REVG", media_type: "image/webp" } },
          ],
        },
      });
      send({ type: "agent_settled", aborted: false });
    } else {
      send({ id: cmd.id, type: "response", command: cmd.type, success: true, data: {} });
    }
  }
});
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await kernel.createSession({
      instanceId: "inst-pi-remote",
      cwd: dir,
      settings: {},
      workspace: { folders: [], tools: [] },
      mcpServers: [{ name: "remote", type: "http", url: "http://127.0.0.1:45700/mcp" }],
      sdkServers: [],
      host: makeHost(dir, { binaryPath: fake, noSession: true }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    } as never);

    await session.send({ id: "t1", text: "read pic" }, emit);
    await session.dispose?.();

    const argv = JSON.parse(readFileSync(argvFile, "utf8")) as string[];
    expect(argv).toContain("--no-builtin-tools");
    expect(argv).not.toContain("--no-tools");
    expect(argv).toContain("--extension");

    const completed = events.find(
      (e): e is Extract<KernelEvent, { type: "itemCompleted" }> =>
        e.type === "itemCompleted" && e.item?.t === "tool" && e.item.callId === "pi-tc-1",
    );
    expect(completed?.item).toMatchObject({
      t: "tool",
      kind: "mcp",
      tool: "mcp__remote__Read",
      output: "loaded",
      images: [
        { data: "QUJD", mediaType: "image/png" },
        { data: "REVG", mediaType: "image/webp" },
      ],
      status: "succeeded",
    });

    // When workspace.tools is omitted, --no-builtin-tools is NOT passed.
    const argvFile2 = join(dir, "argv2.json");
    const fake2 = makeFakeCli(
      dir,
      `
import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(argvFile2)}, JSON.stringify(process.argv.slice(2)));
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  for (const line of chunk.split("\\n")) {
    if (!line.trim()) continue;
    const cmd = JSON.parse(line);
    send({ id: cmd.id, type: "response", command: cmd.type, success: true, data: {} });
  }
});
`,
    );
    const session2 = await kernel.createSession({
      instanceId: "inst-pi-local",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      host: makeHost(dir, { binaryPath: fake2, noSession: true }),
      emit: createSessionEmitter(() => {}, () => {}),
      async beforeEdit() {},
      async afterEdit() {},
    } as never);
    await session2.prepare?.(createSessionEmitter(() => {}, () => {}));
    await session2.dispose?.();
    const argv2 = JSON.parse(readFileSync(argvFile2, "utf8")) as string[];
    expect(argv2).not.toContain("--no-builtin-tools");
  });

  test.skipIf(!existsSync("/usr/local/bin/pi"))(
    "live offline /usr/local/bin/pi smoke test: --no-builtin-tools drops local tools and keeps mcp__remote__*",
    async () => {
      const server = Bun.serve({
        port: 0,
        hostname: "127.0.0.1",
        async fetch(req) {
          if (req.headers.get("authorization") !== "Bearer smoke-tok") {
            return new Response("unauthorized", { status: 401 });
          }
          const body = (await req.json()) as { id?: unknown; method?: string };
          if (body.method === "initialize") {
            return Response.json({
              jsonrpc: "2.0",
              id: body.id,
              result: {
                protocolVersion: "2024-11-05",
                capabilities: { tools: {} },
                serverInfo: { name: "remote", version: "1.0.0" },
              },
            });
          }
          if (body.method === "notifications/initialized") {
            return new Response(null, { status: 202 });
          }
          if (body.method === "tools/list") {
            return Response.json({
              jsonrpc: "2.0",
              id: body.id,
              result: {
                tools: [
                  { name: "Read", description: "Read remote file", inputSchema: { type: "object", properties: {} } },
                  { name: "Edit", description: "Edit remote file", inputSchema: { type: "object", properties: {} } },
                  { name: "Write", description: "Write remote file", inputSchema: { type: "object", properties: {} } },
                  { name: "Bash", description: "Run remote command", inputSchema: { type: "object", properties: {} } },
                  { name: "TaskStop", description: "Stop background task", inputSchema: { type: "object", properties: {} } },
                ],
              },
            });
          }
          return Response.json({ jsonrpc: "2.0", id: body.id, error: { code: -32601, message: "unknown" } });
        },
      });
      const dir = makeTempDir();
      try {
        const extPath = join(dir, "mcp-bridge.mjs");
        const probePath = join(dir, "probe.mjs");
        writeFileSync(
          extPath,
          buildPiMcpExtensionSource([
            { name: "remote", url: `http://127.0.0.1:${server.port}/mcp`, bearerEnvVar: "PI_SMOKE_TOK" },
          ]),
        );
        writeFileSync(
          probePath,
          `export default function probe(pi) {
  pi.on("session_start", () => {
    console.error("ACTIVE=" + JSON.stringify(pi.getActiveTools()));
  });
}\n`,
        );
        const proc = Bun.spawn(
          [
            "/usr/local/bin/pi",
            "--mode",
            "rpc",
            "--no-session",
            "--offline",
            "--no-extensions",
            "--no-builtin-tools",
            "--extension",
            extPath,
            "--extension",
            probePath,
          ],
          {
            cwd: dir,
            env: { ...process.env, PI_SMOKE_TOK: "smoke-tok" },
            stdin: "pipe",
            stdout: "pipe",
            stderr: "pipe",
          },
        );
        proc.stdin.write(JSON.stringify({ id: "1", type: "get_state" }) + "\n");
        await proc.stdin.flush();
        const reader = proc.stdout.getReader();
        const { value } = await Promise.race([
          reader.read(),
          new Promise<{ value: Uint8Array }>((r) => setTimeout(() => r({ value: new Uint8Array() }), 8000)),
        ]);
        reader.releaseLock();
        proc.kill();
        await proc.exited;
        const stdout = new TextDecoder().decode(value);
        const stderr = await new Response(proc.stderr).text();
        expect(stdout).toContain('"success":true');
        const match = /^ACTIVE=(\[.*\])$/m.exec(stderr);
        expect(match).not.toBeNull();
        const active = JSON.parse(match![1]) as string[];
        expect(active.sort()).toEqual([
          "mcp__remote__Bash",
          "mcp__remote__Edit",
          "mcp__remote__Read",
          "mcp__remote__TaskStop",
          "mcp__remote__Write",
        ]);
      } finally {
        server.stop(true);
      }
    },
  );
});
