// Opt in with `bun test/live.ts [--codex /path/to/codex] [--plugin /unpacked/codex]`.
// Exercise the BaoCode runner and a real app-server, without a signed-in account.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { delimiter, dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { parseArgs } from "node:util";
import type { KernelEvent, KernelStatePatch } from "@baocode/kernel-sdk";

const { values } = parseArgs({
  args: process.argv.slice(2),
  options: {
    codex: { type: "string" },
    plugin: { type: "string" },
    runtime: { type: "string" },
    replay: { type: "boolean" },
  },
});
const pluginDir = resolve(values.plugin ?? join(import.meta.dir, ".."));
const appData = process.env.APPDATA ?? join(homedir(), "AppData", "Roaming");
const host = resolve(
  values.runtime ??
    process.env.BAOCODE_RUNTIME_DIR ??
    join(appData, "baocode", "kernels", ".runtime", "769f45e6774502af"),
);
const manifest = JSON.parse(readFileSync(join(pluginDir, "package.json"), "utf8")).baocode;
assert.equal(manifest.id, "codex");
const defaultLocalCodex = join(
  appData,
  "baocode",
  "kernels",
  "data",
  "codex",
  "codex-cli",
  "node_modules",
  "@openai",
  "codex-win32-x64",
  "vendor",
  "x86_64-pc-windows-msvc",
  "bin",
  "codex.exe",
);
const binary = values.replay
  ? join(import.meta.dir, "fixtures/replay.ts")
  : values.codex
    ? resolve(values.codex)
    : (existsSync(defaultLocalCodex) ? defaultLocalCodex : undefined) ??
      Bun.which("codex") ??
      (process.platform === "darwin" &&
        [
          "/Applications/Codex.app/Contents/Resources/codex",
          "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        ].find((path) => existsSync(path)));
assert(binary && existsSync(binary), "Specify the Codex CLI with --codex <path>.");

const home = mkdtempSync(join(tmpdir(), "baocode-codex-live-"));
const cwd = join(home, "project");
const codexHome = join(home, ".codex");
const instanceId = "baocode-smoke";

async function smoke(binaryPath: string) {
  mkdirSync(cwd);
  mkdirSync(codexHome);
  // Use a file-only auth store and an unreachable loopback provider. Port 0
  // cannot be assigned to a listening TCP endpoint. There is no model charge.
  writeFileSync(
    join(codexHome, "config.toml"),
    `
cli_auth_credentials_store = "file"
model_provider = "offline"
[model_providers.offline]
name = "Offline smoke test"
base_url = "http://127.0.0.1:0/v1"
wire_api = "responses"
requires_openai_auth = false
request_max_retries = 0
`,
  );
  const acpPath = join(host, "acp.js");
  const proc = spawn(
    process.execPath,
    [
      "--no-env-file",
      join(host, "runner.js"),
      "--plugin",
      pluginDir,
      "--entry",
      manifest.entry,
      "--sdk",
      join(host, "sdk.js"),
      ...(existsSync(acpPath) ? ["--acp", acpPath] : []),
    ],
    {
      cwd,
      // Explicit allowlist: never forward API keys, session ids, or user config.
      env: {
        PATH: values.replay
          ? dirname(process.execPath) + delimiter + (process.env.PATH ?? "")
          : process.env.PATH,
        HOME: home,
        USERPROFILE: home,
        CODEX_HOME: codexHome,
        XDG_CONFIG_HOME: home,
        XDG_DATA_HOME: home,
        XDG_CACHE_HOME: home,
        APPDATA: home,
        LOCALAPPDATA: home,
        TMPDIR: home,
        TEMP: home,
        TMP: home,
        ...(process.platform === "win32" ? { SystemRoot: process.env.SystemRoot } : {}),
      },
      stdio: ["pipe", "pipe", "inherit"],
    },
  );
  const closed = once(proc, "close");
  const lines = createInterface({ input: proc.stdout });
  const events: KernelEvent[] = [];
  const state: KernelStatePatch = {};
  let seq = 0;
  let current = "";
  const responders = new Map<
    number,
    { resolve: (data: any) => void; reject: (e: Error) => void }
  >();
  function rpc(method: string, params: Record<string, unknown> = {}): Promise<any> {
    const id = ++seq;
    current = method;
    return new Promise((resolve, reject) => {
      responders.set(id, { resolve, reject });
      proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    });
  }
  let retry!: () => void;
  const retrying = new Promise<void>((resolve) => {
    retry = resolve;
  });
  lines.on("line", (line) => {
    const { method, params, result, error, id } = JSON.parse(line);
    if (method === "session/state") Object.assign(state, params.state);
    if (method === "session/event") {
      const event: KernelEvent = params.event;
      events.push(event);
      if (event.type === "itemUpserted" && event.item.t === "notice" && event.item.kind === "retry")
        retry();
    }
    if (id == null) return;
    if (method) {
      proc.stdin.write(
        JSON.stringify({ jsonrpc: "2.0", id, error: { code: -32601, message: "Disabled" } }) + "\n",
      );
      return;
    }
    const reply = responders.get(id);
    responders.delete(id);
    if (error) reply?.reject(new Error(error.message));
    else reply?.resolve(result);
  });
  lines.on("close", () => {
    for (const reply of responders.values())
      reply.reject(new Error(`Runner closed during ${current}`));
    responders.clear();
  });
  const timer = setTimeout(() => {
    console.error(`Timed out during ${current}`);
    proc.kill("SIGKILL");
  }, 45_000);
  try {
    const init = await rpc("initialize", {
      protocolVersion: 2,
      appVersion: "2.0.0",
      platform: process.platform,
      arch: process.arch,
      locale: "en",
      dataDir: home,
      pluginDataDir: home,
      secrets: {},
      proxyEnv: {},
      config: { binaryPath },
    });
    assert.equal(init.protocolVersion, 2);
    assert.equal(init.hasCatalog, true);
    assert.deepEqual([...init.capabilities].sort(), [...manifest.capabilities].sort());
    const health = await rpc("plugin/checkHealth");
    assert.equal(health.status, "ready");
    assert.match(health.version, /codex/i);
    if (!values.replay) {
      const status = await rpc("plugin/status", { refresh: true });
      assert.equal(status.setupStage, "ready");
      assert(!status.account);
      assert(status.cards.some((card: { id: string }) => card.id === "account"));
      assert.deepEqual((await rpc("plugin/quota")).groups, []);
    }
    const { models } = await rpc("plugin/models", { refresh: true });
    assert(models.length && models[0].id);
    assert.deepEqual((await rpc("catalog/projects")).projects, []);
    assert.deepEqual((await rpc("catalog/sessionsIn", { cwd })).sessions, []);
    console.log(
      `PASS  ${health.version}, ${init.capabilities.length} capabilities, ${models.length} models, catalog`,
    );

    const session = (name: string, args = {}) => rpc("session/" + name, { instanceId, ...args });
    assert(
      (
        await session("create", {
          cwd,
          persist: false,
          settings: { model: models[0].id, mode: "ask" },
          workspace: { folders: [cwd] },
          mcpServers: [],
          sdkServers: [],
        })
      ).ok,
    );
    assert((await session("prepare")).ok);
    assert.equal(state.health?.status, "ready");
    assert.equal(state.model?.selected, models[0].id);
    assert.equal(state.mode?.selected, "ask");
    assert(Array.isArray((await session("mcp", { action: "refresh" })).servers));
    const { usage } = await session("contextUsage");
    assert(usage.maxTokens > 0 && usage.totalTokens === 0 && Array.isArray(usage.categories));
    console.log("PASS  session create, prepare, model, ask mode, MCP refresh, context");

    if (values.replay) {
      const turn = { id: "replay", text: "Replay" };
      assert((await session("send", { turn })).ok);
      const streamed = events.flatMap((e) => (e.type === "textDelta" ? [e.text] : [])).join("");
      assert.equal(streamed, "BaoCode 流式验证成功");
      const replies = events.flatMap((e) =>
        e.type === "itemCompleted" && e.item?.t === "text" ? [e.item.text] : [],
      );
      assert.deepEqual(replies, [streamed]);
      const ends = events.filter((e) => e.type === "turnEnded");
      assert(ends.length === 1 && ends[0].type === "turnEnded" && !ends[0].interrupted);
      assert.deepEqual(ends[0].usage, {
        inputTokens: 39,
        cacheReadTokens: 3,
        outputTokens: 7,
        reasoningTokens: 1,
        model: "fixture",
      });
      const context = (await session("contextUsage")).usage;
      assert.equal(context.totalTokens, 49);
      assert.equal(context.maxTokens, 65536);
      console.log(
        "PASS  scripted reply, UTF-8 deltas, final message, usage deduplication, completion",
      );
    } else {
      // A retry event confirms that a real turn reached the offline provider.
      // Merely waiting for turnStarted would test only BaoCode's local event.
      const turn = { id: "offline-turn", text: "Offline smoke test" };
      const sending = session("send", { turn });
      const reached = await Promise.race([retrying.then(() => true), sending.then(() => false)]);
      assert(reached && state.sessionId, "Native turn did not reach offline provider retry.");
      assert((await session("cancel")).ok);
      assert((await sending).ok);
      assert.equal(
        events.filter((e) => e.type === "turnStarted" && e.turnId === turn.id).length,
        1,
      );
      const ended = events.filter((e) => e.type === "turnEnded" && e.turnId === turn.id);
      assert.equal(ended.length, 1);
      assert(ended[0].type === "turnEnded" && ended[0].interrupted);
      console.log("PASS  turn start, offline retry, cancel");
    }
    assert((await session("release")).ok);
    assert((await session("dispose")).ok);
    assert((await rpc("shutdown")).ok);
    assert.equal((await closed)[0], 0);
    console.log("PASS  release, dispose, shutdown");
  } finally {
    clearTimeout(timer);
    proc.stdin.end();
    if (proc.exitCode === null && !proc.signalCode) proc.kill();
    await closed;
  }
}

try {
  await smoke(binary);
} finally {
  rmSync(home, { recursive: true, force: true });
}
