import { expect, test } from "bun:test";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fixture } from "./harness.ts";
import plugin from "../src/index.ts";

// Real Codex CLI (0.180.0), real SQLite history and real stdio; the model endpoint alone is local.
function resolveNativeCodexBinary(): string {
  const fromEnv = process.env.BAOCODE_CODEX_TEST_BINARY?.trim();
  if (fromEnv) return fromEnv;
  const appData = process.env.APPDATA ?? join(homedir(), "AppData", "Roaming");
  const candidates = [
    join(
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
    ),
    Bun.which("codex") ?? "",
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(
    "Real codex binary not found. Set BAOCODE_CODEX_TEST_BINARY or ensure codex.exe is installed under BaoCode kernels/data/codex.",
  );
}

const binary = resolveNativeCodexBinary();

test(
  "native app-server round trip, resume, fork and rewind",
  async () => {
    const { dir, create, emit, states, host, events } = fixture();
    const home = join(dir, "home");
    const cwd = join(dir, "project");
    mkdirSync(home);
    mkdirSync(cwd);
    const requests: string[] = [];
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(req) {
        if (req.method !== "POST" || new URL(req.url).pathname !== "/v1/responses") {
          return new Response(null, { status: 404 });
        }
        const body = (await req.json()) as { model: string };
        const n = requests.push(body.model);
        const response = {
          id: "resp_" + n,
          model: "gpt-5.5",
          object: "response",
          created_at: 1700000000,
        };
        const item = { type: "message", role: "assistant", id: "msg_" + n, phase: "final_answer" };
        const text = "fixture reply " + n;
        const done = {
          ...item,
          status: "completed",
          content: [{ type: "output_text", text, annotations: [] }],
        };
        const events = [
          {
            type: "response.created",
            response: { ...response, status: "in_progress", output: [] },
          },
          {
            type: "response.output_item.added",
            output_index: 0,
            item: { ...item, status: "in_progress", content: [] },
          },
          {
            type: "response.output_text.delta",
            item_id: item.id,
            output_index: 0,
            content_index: 0,
            delta: text,
          },
          { type: "response.output_item.done", output_index: 0, item: done },
          {
            type: "response.completed",
            response: {
              ...response,
              status: "completed",
              output: [done],
              usage: {
                input_tokens: 125,
                output_tokens: 6,
                total_tokens: 131,
                input_tokens_details: { cached_tokens: 0 },
                output_tokens_details: { reasoning_tokens: 0 },
              },
            },
          },
        ];
        return new Response(
          events
            .map(
              (e, i) =>
                "event: " +
                e.type +
                "\ndata: " +
                JSON.stringify({ ...e, sequence_number: i + 1 }) +
                "\n\n",
            )
            .join(""),
          { headers: { "content-type": "text/event-stream" } },
        );
      },
    });
    try {
      host.config = { binaryPath: binary };
      host.env = {
        PATH: process.env.PATH,
        HOME: dir,
        USERPROFILE: dir,
        TEMP: dir,
        TMP: dir,
        ...(process.platform === "win32" ? { SystemRoot: process.env.SystemRoot } : {}),
        CODEX_HOME: home,
        NO_PROXY: "127.0.0.1",
        RUST_LOG: "error",
      };
      writeFileSync(
        join(home, "config.toml"),
        `model_provider = "local_fixture"
model = "gpt-5.5"
cli_auth_credentials_store = "file"
[model_providers.local_fixture]
name = "Fixture"
base_url = "http://127.0.0.1:${server.port}/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
[analytics]
enabled = false
`,
      );
      const session = await create({ cwd, settings: { model: "gpt-5.5", mode: "ask" } });
      await session.send({ id: "one", text: "First" }, emit);
      const failures = () =>
        events.filter((e) => e.type === "itemUpserted" && e.item.t === "notice");
      expect(failures()).toEqual([]);
      expect(
        events.some(
          (e) =>
            e.type === "itemCompleted" && e.item?.t === "text" && e.item.text === "fixture reply 1",
        ),
      ).toBe(true);
      const thread = states.find((s) => s.sessionId)?.sessionId!;
      expect(thread).toBeTruthy();
      await session.send({ id: "two", text: "Second" }, emit);
      await session.rename!("Native test");
      const copy = await session.fork!({ before: "two", title: "Branch" });
      expect(failures()).toEqual([]);
      expect(copy?.id).toBeTruthy();
      expect(copy?.id).not.toBe(thread);
      expect(await session.rewind!({ itemId: "two", turns: 1, index: 2, lastSeen: "two" })).toBe(
        true,
      );
      await session.dispose!();
      const catalog = await plugin.catalog!.sessionsIn!(cwd, host);
      const resume = catalog.find((r) => r.id === thread);
      expect(resume?.title).toBe("Native test");
      const reopened = await create({ cwd, resume });
      await reopened.prepare!(emit);
      expect(failures()).toEqual([]);
      const history = events.filter((e) => e.type === "historyPrepended").flatMap((e) => e.items);
      expect(history.flatMap((r) => (r.item.t === "user" ? [r.item.text] : []))).toEqual(["First"]);
      await reopened.send({ id: "three", text: "Continue" }, emit);
      expect(failures()).toEqual([]);
      expect(requests).toEqual(["gpt-5.5", "gpt-5.5", "gpt-5.5"]);
      const aux = await plugin.auxiliaryPrompt!(
        host,
        { cwd, model: "gpt-5.5", prompt: "Title", systemPrompt: "Short title" },
        new AbortController().signal,
      );
      expect(aux.text).toBe("fixture reply 4");
      expect((await plugin.catalog!.sessionsIn!(cwd, host)).map((r) => r.id).sort()).toEqual(
        catalog.map((r) => r.id).sort(),
      );
      expect(states.filter((s) => s.sessionId).every((s) => s.sessionId === thread)).toBe(true);
    } finally {
      await server.stop(true);
    }
  },
  45_000,
);

test(
  "native MCP switch changes only the running session and leaves config.toml untouched",
  async () => {
    const { dir, create, emit, host } = fixture();
    const home = join(dir, "home");
    mkdirSync(home);
    const tool = join(dir, "mcp.ts");
    const starts = join(dir, "started.log");
    writeFileSync(starts, "");
    writeFileSync(
      tool,
      `
    require("node:fs").appendFileSync(${JSON.stringify(starts)},"started\\n");
    for await (const line of console) {
      const {id,method,params}=JSON.parse(line);
      if(id==null) continue;
      if (method!=="initialize" && method!=="tools/list") {
        console.log(JSON.stringify({jsonrpc:"2.0",id,error:{code:-32601,message:"Unknown method"}}));
        continue;
      }
      const result=method==="initialize" ? {protocolVersion:params.protocolVersion,capabilities:{tools:{}},serverInfo:{name:"fixture",version:"1"}} :
        {tools:[{name:"hello",description:"Hello",inputSchema:{type:"object",properties:{}}}]};
      console.log(JSON.stringify({jsonrpc:"2.0",id,result}));
    }
  `,
    );
    const config = join(home, "config.toml");
    const before = `cli_auth_credentials_store = "file"
[mcp_servers.fixture]
command = ${JSON.stringify(process.execPath)}
args = [${JSON.stringify(tool)}]
`;
    writeFileSync(config, before);
    host.config = { binaryPath: binary };
    host.env = {
      HOME: dir,
      USERPROFILE: dir,
      TEMP: dir,
      TMP: dir,
      ...(process.platform === "win32" ? { SystemRoot: process.env.SystemRoot } : {}),
      PATH: process.env.PATH,
      CODEX_HOME: home,
    };
    const session = await create();
    await session.prepare!(emit);
    const refresh = async () =>
      (
        (await session.mcp!({ action: "refresh" })) as {
          servers: Array<{ name: string; status: string; tools: string[] }>;
        }
      ).servers.find((s) => s.name === "fixture");
    expect(await refresh()).toMatchObject({ status: "connected", tools: ["hello"] });
    const running = await Bun.file(starts).text();
    expect(running).toContain("started");
    const toggle = (enabled: boolean) =>
      session.mcp!({ action: "setEnabled", name: "fixture", enabled });
    expect(await toggle(false)).toMatchObject({ ok: true });
    expect(await refresh()).toMatchObject({ status: "disabled" });
    expect(await Bun.file(starts).text()).toBe(running);
    expect(await toggle(true)).toMatchObject({ ok: true });
    expect(await refresh()).toMatchObject({ status: "connected", tools: ["hello"] });
    expect((await Bun.file(starts).text()).length).toBeGreaterThan(running.length);
    expect(await Bun.file(config).text()).toBe(before);
  },
  45_000,
);
