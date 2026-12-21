import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";
import { auxiliaryPrompt } from "../src/auxiliary.ts";

const dirs: string[] = [];

afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function fakeServer(onTurn: string, isolated = true) {
  const cwd = mkdtempSync(join(tmpdir(), "baocode-aux-"));
  dirs.push(cwd);
  writeFileSync(join(cwd, "app-server.ts"), `
    import { appendFileSync, writeFileSync, writeSync } from "node:fs";
    import { createInterface } from "node:readline";
    const send = (data) => writeSync(1, JSON.stringify(data) + "\\n");
    const notify = (method, params) => send({
      method, params: { threadId: "aux", turnId: "turn", ...params },
    });
    const complete = (turn = {}) => notify("turn/completed", {
      turn: { id: "turn", status: "completed", ...turn },
    });
    writeFileSync("pid", String(process.pid));
    for await (const line of createInterface({ input: process.stdin })) {
      const { id, method, params } = JSON.parse(line);
      appendFileSync("log", line + "\\n");
      if (method === "initialize") send({ id, result: {} });
      if (method === "thread/start") {
        send({ id, result: { thread: { id: "aux" }, isolatedDynamicTools: ${isolated} } });
      }
      if (method === "turn/start") {
        send({ id, result: { turn: { id: "turn" } } });
        notify("turn/started", { turn: { id: "turn" } });
        ${onTurn}
      }
      if (id === 105) complete();
    }
  `);
  const host = {
    config: { binaryPath: process.execPath },
    env: { PATH: process.env.PATH, HOME: cwd, CODEX_HOME: cwd },
    appVersion: "2.0.0",
  } as unknown as KernelHostContext;
  const controller = new AbortController();
  const params = {
    prompt: "Summarize",
    systemPrompt: "Be brief",
    maxTokens: 10,
    model: "model-x",
    effort: "low",
    cwd,
  };
  return {
    run: (timeoutMs?: number) => auxiliaryPrompt(host, params, controller.signal, timeoutMs),
    abort: () => controller.abort(),
    log: () => existsSync(join(cwd, "log"))
      ? readFileSync(join(cwd, "log"), "utf8").trim().split("\n").map((line) => JSON.parse(line))
      : [],
    assertClosed() {
      const pid = Number(readFileSync(join(cwd, "pid"), "utf8"));
      expect(() => process.kill(pid, 0)).toThrow();
    },
  };
}

describe("Codex auxiliary prompts", () => {
  test("isolates the prompt, rejects all interaction, and reports only final text and usage", async () => {
    const server = fakeServer(`
      notify("turn/completed", { threadId: "foreign", turn: { status: "failed" } });
      notify("error", { willRetry: true });
      notify("item/agentMessage/delta", { itemId: "1", delta: "Progress" });
      notify("item/completed", { item: { type: "agentMessage", id: "1", phase: "commentary", text: "Progress" } });
      notify("item/agentMessage/delta", { itemId: "2", delta: "Short" });
      notify("item/completed", { item: { type: "agentMessage", id: "2", phase: "final_answer", text: "Short title" } });
      notify("thread/tokenUsage/updated", { tokenUsage: { total: { inputTokens: 11, outputTokens: 2 } } });
      for (const [index, method] of [
        "item/commandExecution/requestApproval", "item/permissions/requestApproval",
        "mcpServer/elicitation/request", "item/tool/requestUserInput", "item/tool/call", "unknown",
      ].entries()) send({ id: index + 100, method });
    `);
    const result = await server.run();
    expect(result.text).toBe("Short title");
    expect(result.usage).toMatchObject({ outputTokens: 2, output_tokens: 2, inputTokens: 11 });
    expect(result.usage.firstTextMs).toBeNumber();
    const log = server.log();
    expect(log[0].params.capabilities.experimentalApi).toBe(true);
    expect(log[2].params).toMatchObject({
      ephemeral: true, sandbox: "read-only", approvalPolicy: "never", model: "model-x",
      dynamicTools: [], environments: [], isolatedDynamicTools: true,
    });
    expect(log[2].params.developerInstructions).toContain("Be brief");
    expect(log[2].params.developerInstructions).toContain("10 tokens");
    expect(log[3].params).toMatchObject({
      threadId: "aux", effort: "low", input: [{ type: "text", text: "Summarize", text_elements: [] }],
      sandboxPolicy: { type: "readOnly", networkAccess: false },
    });
    expect(log.slice(4).map((m) => m.result ?? m.error.code)).toEqual([
      { decision: "decline" }, { permissions: {}, scope: "turn" },
      { action: "decline", content: null, _meta: null }, { answers: {} },
      { success: false, contentItems: [] }, -32601,
    ]);
    server.assertClosed();
  });

  test("never sends a turn unless the server confirms isolation", async () => {
    const server = fakeServer("complete()", false);
    await expect(server.run()).rejects.toThrow(/isolated/);
    expect(server.log().some((m) => m.method === "turn/start")).toBe(false);
    server.assertClosed();
  });

  test("accepts delta-only output or a terminal snapshot without repeating either", async () => {
    const streamed = fakeServer(`
      notify("item/agentMessage/delta", { itemId: "1", delta: "测" });
      notify("item/agentMessage/delta", { itemId: "1", delta: "试" });
      complete();
    `);
    expect((await streamed.run()).text).toBe("测试");
    const snapshot = fakeServer(`
      complete({items: [{type:"agentMessage", id:"snapshot", text:"Done"}]});
    `);
    expect((await snapshot.run()).text).toBe("Done");
  });

  test("propagates empty, failed and abruptly terminated turns", async () => {
    await expect(fakeServer("complete()").run()).rejects.toThrow(/no answer/);
    await expect(fakeServer(`
      complete({ status: "failed", error: { message: "No quota" } });
    `).run()).rejects.toThrow(/No quota/);
    await expect(fakeServer("process.exit(17)").run()).rejects.toThrow(/17/);
  });

  test("cancellation and timeouts close a stalled process", async () => {
    const before = fakeServer("");
    before.abort();
    await expect(before.run()).rejects.toThrow(/cancelled/);
    expect(before.log()).toHaveLength(0);
    const during = fakeServer("");
    const pending = during.run();
    const deadline = Date.now() + 2000;
    while (during.log().length < 4 && Date.now() < deadline) await Bun.sleep(10);
    during.abort();
    await expect(pending).rejects.toThrow(/cancelled/);
    during.assertClosed();
    const timeout = fakeServer("");
    await expect(timeout.run(500)).rejects.toThrow(/timed out/);
    timeout.assertClosed();
  });
});
