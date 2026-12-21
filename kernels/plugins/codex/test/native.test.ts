import { expect, test } from "bun:test";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fixture } from "./harness.ts";
import plugin from "../src/index.ts";

// Opt in with BAOCODE_CODEX_TEST_BINARY=/absolute/path/to/codex. Real CLI,
// real SQLite history and real stdio; the model endpoint alone is local.
const binary = process.env.BAOCODE_CODEX_TEST_BINARY;
test.skipIf(!binary)(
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
