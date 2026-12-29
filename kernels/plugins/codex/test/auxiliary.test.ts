import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";
import { codexAccountStoreFor } from "../src/accounts.ts";
import { auxiliaryPrompt } from "../src/auxiliary.ts";
import {
  BAOCODE_API_KEY_ENV,
  BAOCODE_CUSTOM_PROVIDER_ID,
  DEFAULT_OPENAI_API_BASE_URL,
} from "../src/shared_contracts.ts";

const dirs: string[] = [];

afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function makeFakeJwt(email: string, plan = "plus"): string {
  const header = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
  const payload = Buffer.from(
    JSON.stringify({
      email,
      "https://api.openai.com/auth": { chatgpt_plan_type: plan },
    }),
  ).toString("base64url");
  return `${header}.${payload}.sig`;
}

function fakeServer(
  onTurn: string,
  isolated = true,
  completeAfterId = 105,
  opts?: {
    threadStartExtra?: Record<string, unknown>;
    threadStartError?: string;
    rejectModelProviderParam?: boolean;
    configReadHandler?: string;
    modelProviderListHandler?: string;
    effectiveBaseUrl?: string;
    hostOverrides?: Partial<KernelHostContext>;
  },
) {
  const cwd = mkdtempSync(join(tmpdir(), "baocode-aux-"));
  dirs.push(cwd);
  const startPayload = JSON.stringify({
    thread: { id: "aux" },
    isolatedDynamicTools: isolated,
    ...(opts?.threadStartExtra ?? {}),
  });
  const rejectModelProviderGuard = opts?.rejectModelProviderParam
    ? `if (params && "modelProvider" in params) { send({ id, error: { code: -32602, message: "unknown field \`modelProvider\`" } }); continue; }`
    : "";
  const startHandler = opts?.threadStartError
    ? `${rejectModelProviderGuard} send({ id, error: { code: -32603, message: ${JSON.stringify(opts.threadStartError)} } });`
    : `${rejectModelProviderGuard} send({ id, result: ${startPayload} });`;
  const effectiveBaseUrl = opts?.effectiveBaseUrl ?? DEFAULT_OPENAI_API_BASE_URL;
  const defaultConfigRead = JSON.stringify({
    config: {
      model_provider: BAOCODE_CUSTOM_PROVIDER_ID,
      model_providers: {
        [BAOCODE_CUSTOM_PROVIDER_ID]: {
          base_url: effectiveBaseUrl,
          env_key: BAOCODE_API_KEY_ENV,
          requires_openai_auth: false,
        },
      },
    },
  });
  const configReadHandler =
    opts?.configReadHandler ?? `send({ id, result: ${defaultConfigRead} });`;
  const modelProviderListHandler =
    opts?.modelProviderListHandler ??
    `send({ id, error: { code: -32601, message: "Method not found: modelProvider/list" } });`;
  writeFileSync(
    join(cwd, "app-server.ts"),
    `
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
    writeFileSync("codex-home.txt", process.env.CODEX_HOME || "");
    for await (const line of createInterface({ input: process.stdin })) {
      const { id, method, params } = JSON.parse(line);
      appendFileSync("log", line + "\\n");
      if (method === "initialize") send({ id, result: {} });
      if (method === "config/read") {
        ${configReadHandler}
      }
      if (method === "modelProvider/list") {
        ${modelProviderListHandler}
      }
      if (method === "thread/start") {
        ${startHandler}
      }
      if (method === "turn/start") {
        send({ id, result: { turn: { id: "turn" } } });
        notify("turn/started", { turn: { id: "turn" } });
        ${onTurn}
      }
      if (id === ${completeAfterId}) complete();
    }
  `,
  );
  const host = {
    protocolVersion: 2,
    appVersion: "2.0.19",
    platform: process.platform,
    arch: process.arch,
    dataDir: cwd,
    pluginDataDir: cwd,
    locale: "en",
    config: { binaryPath: process.execPath },
    secrets: {},
    proxyEnv: {},
    env: { PATH: process.env.PATH, HOME: cwd, CODEX_HOME: cwd },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    ...opts?.hostOverrides,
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
    cwd,
    host,
    run: (timeoutMs?: number) => auxiliaryPrompt(host, params, controller.signal, timeoutMs),
    abort: () => controller.abort(),
    seenCodexHome: () =>
      existsSync(join(cwd, "codex-home.txt")) ? readFileSync(join(cwd, "codex-home.txt"), "utf8") : "",
    log: () =>
      existsSync(join(cwd, "log"))
        ? readFileSync(join(cwd, "log"), "utf8")
            .trim()
            .split("\n")
            .map((line) => JSON.parse(line))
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
      ephemeral: true,
      sandbox: "read-only",
      approvalPolicy: "never",
      model: "model-x",
      dynamicTools: [],
      environments: [],
      isolatedDynamicTools: true,
    });
    expect(log[2].params.developerInstructions).toContain("Be brief");
    expect(log[2].params.developerInstructions).toContain("10 tokens");
    expect(log[3].params).toMatchObject({
      threadId: "aux",
      effort: "low",
      input: [{ type: "text", text: "Summarize", text_elements: [] }],
      sandboxPolicy: { type: "readOnly", networkAccess: false },
    });
    expect(log.slice(4).map((m) => m.result ?? m.error.code)).toEqual([
      { decision: "decline" },
      { permissions: {}, scope: "turn" },
      { action: "decline", content: null, _meta: null },
      { answers: {} },
      { success: false, contentItems: [] },
      -32601,
    ]);
    server.assertClosed();
  });

  test("never sends a turn unless the server confirms isolation", async () => {
    const server = fakeServer("complete()", false);
    await expect(server.run()).rejects.toThrow(/isolated/);
    expect(server.log().some((m) => m.method === "turn/start")).toBe(false);
    server.assertClosed();
  });

  test("declines legacy applyPatchApproval and execCommandApproval matched by conversationId or threadId", async () => {
    const server = fakeServer(
      `
      notify("item/completed", { item: { type: "agentMessage", id: "1", phase: "final_answer", text: "Clean title" } });
      send({ id: 201, method: "applyPatchApproval", params: { conversationId: "aux", callId: "c1", fileChanges: {} } });
      send({ id: 202, method: "execCommandApproval", params: { conversationId: "aux", callId: "c2", command: ["ls"], cwd: "." } });
      send({ id: 203, method: "applyPatchApproval", params: { threadId: "aux", callId: "c3", fileChanges: {} } });
      send({ id: 204, method: "execCommandApproval", params: { conversationId: "foreign-thread", callId: "c4", command: ["rm"] } });
      `,
      true,
      204,
    );
    const result = await server.run();
    expect(result.text).toBe("Clean title");
    const replies = server
      .log()
      .filter((m) => typeof m.id === "number" && m.id >= 201 && m.id <= 204)
      .map((m) => m.result ?? m.error.code);
    expect(replies).toEqual([
      { decision: "abort" },
      { decision: "abort" },
      { decision: "abort" },
      -32601,
    ]);
    server.assertClosed();
  });

  test("distinguishes partial_answer from final_answer and returns only the final answer", async () => {
    // 1. partial_answer + final_answer -> only final_answer
    const withFinal = fakeServer(`
      notify("item/started", { item: { type: "agentMessage", id: "p1", phase: "partial_answer" } });
      notify("item/agentMessage/delta", { itemId: "p1", delta: "Interim draft" });
      notify("item/completed", { item: { type: "agentMessage", id: "p1", phase: "partial_answer", text: "Interim draft" } });
      notify("item/agentMessage/delta", { itemId: "p2", delta: "Late partial" });
      notify("item/completed", { item: { type: "agentMessage", id: "p2", phase: "partial_answer", text: "Late partial" } });
      notify("item/completed", { item: { type: "agentMessage", id: "hidden", text: "Secret blocked", moderation: { display: { mode: "hide", version: 1, replacement: { kind: "wellbeingPromptHelpline" } } } } });
      notify("item/agentMessage/delta", { itemId: "f1", delta: "Final" });
      notify("item/completed", { item: { type: "agentMessage", id: "f1", phase: "final_answer", text: "Final answer" } });
      complete();
    `);
    expect((await withFinal.run()).text).toBe("Final answer");
    withFinal.assertClosed();

    // 2. partial_answer + unphased -> only unphased (never mixes partial_answer)
    const partialThenUnphased = fakeServer(`
      notify("item/completed", { item: { type: "agentMessage", id: "p1", phase: "partial_answer", text: "Draft" } });
      notify("item/completed", { item: { type: "agentMessage", id: "u1", text: "Unphased final" } });
      complete();
    `);
    expect((await partialThenUnphased.run()).text).toBe("Unphased final");
    partialThenUnphased.assertClosed();

    // 3. partial_answer ONLY -> fails closed with no answer
    const partialOnly = fakeServer(`
      notify("item/agentMessage/delta", { itemId: "p1", delta: "Only partial" });
      notify("item/completed", { item: { type: "agentMessage", id: "p1", phase: "partial_answer", text: "Only partial" } });
      complete();
    `);
    await expect(partialOnly.run()).rejects.toThrow(/no answer/);
    partialOnly.assertClosed();
  });

  test("never leaks hidden or blocked original text from moderation.display", async () => {
    // 1. Single final_answer with moderation.display.mode === "hide" must fail closed and never leak raw text.
    const hiddenOnly = fakeServer(`
      notify("item/agentMessage/delta", { itemId: "h1", delta: "SENSITIVE_HIDDEN_ORIGINAL" });
      notify("item/completed", {
        item: {
          type: "agentMessage",
          id: "h1",
          phase: "final_answer",
          text: "SENSITIVE_HIDDEN_ORIGINAL",
          moderation: {
            display: {
              mode: "hide",
              version: 1,
              replacement: { kind: "wellbeingPromptHelpline", text: "Support guidance" }
            }
          }
        }
      });
      complete();
    `);
    let hideErr: unknown;
    try {
      await hiddenOnly.run();
    } catch (err) {
      hideErr = err;
    }
    expect(hideErr).toBeInstanceOf(Error);
    expect((hideErr as Error).message).toMatch(/no answer/i);
    expect((hideErr as Error).message).not.toContain("SENSITIVE_HIDDEN_ORIGINAL");
    hiddenOnly.assertClosed();

    // 2. Single final_answer with moderation.display.mode === "block" must fail closed and never leak raw text.
    const blockedOnly = fakeServer(`
      notify("item/agentMessage/delta", { itemId: "b1", delta: "SENSITIVE_BLOCKED_ORIGINAL" });
      notify("item/completed", {
        item: {
          type: "agentMessage",
          id: "b1",
          phase: "final_answer",
          text: "SENSITIVE_BLOCKED_ORIGINAL",
          moderation: {
            display: {
              mode: "block",
              version: 1,
              reason: { kind: "cyber", trustedAccess: true }
            }
          }
        }
      });
      complete();
    `);
    let blockErr: unknown;
    try {
      await blockedOnly.run();
    } catch (err) {
      blockErr = err;
    }
    expect(blockErr).toBeInstanceOf(Error);
    expect((blockErr as Error).message).toMatch(/no answer/i);
    expect((blockErr as Error).message).not.toContain("SENSITIVE_BLOCKED_ORIGINAL");
    blockedOnly.assertClosed();
  });

  test("enforces OAuth account pool usability and apiKey modelProvider verification", async () => {
    // 1. OAuth pool with all accounts disabled fails closed BEFORE spawning CLI.
    const disabledServer = fakeServer("complete()");
    const disabledStore = codexAccountStoreFor(disabledServer.host);
    const stageA = join(disabledServer.cwd, "stage-a");
    mkdirSync(stageA, { recursive: true });
    writeFileSync(
      join(stageA, "auth.json"),
      JSON.stringify({
        tokens: { id_token: makeFakeJwt("disabled@example.com"), access_token: "a", refresh_token: "r" },
      }),
    );
    const slotA = disabledStore.upsertFromCodexHome(stageA, { makeActive: true })!;
    disabledStore.setEnabled(slotA.id, false);
    await expect(disabledServer.run()).rejects.toThrow(/No usable Codex OAuth account/);
    expect(disabledServer.log()).toHaveLength(0);

    // 2. OAuth fill-first with disabled active slot routes auxiliary prompt to the usable slot's CODEX_HOME.
    const routedServer = fakeServer(`
      notify("item/completed", { item: { type: "agentMessage", id: "1", phase: "final_answer", text: "Routed OK" } });
      complete();
    `);
    const routedStore = codexAccountStoreFor(routedServer.host);
    const s1 = join(routedServer.cwd, "s1");
    const s2 = join(routedServer.cwd, "s2");
    mkdirSync(s1, { recursive: true });
    mkdirSync(s2, { recursive: true });
    writeFileSync(
      join(s1, "auth.json"),
      JSON.stringify({
        tokens: { id_token: makeFakeJwt("slot1@example.com"), access_token: "a1", refresh_token: "r1" },
      }),
    );
    writeFileSync(
      join(s2, "auth.json"),
      JSON.stringify({
        tokens: { id_token: makeFakeJwt("slot2@example.com"), access_token: "a2", refresh_token: "r2" },
      }),
    );
    const firstSlot = routedStore.upsertFromCodexHome(s1, { makeActive: true })!;
    const secondSlot = routedStore.upsertFromCodexHome(s2, { makeActive: false })!;
    routedStore.setBalanceStrategy("fill-first");
    routedStore.setEnabled(firstSlot.id, false);
    expect((await routedServer.run()).text).toBe("Routed OK");
    expect(routedServer.seenCodexHome()).toBe(routedStore.slotCodexHome(secondSlot.id));
    routedServer.assertClosed();

    // 3. apiKey mode rejects missing, empty, or mismatched modelProvider BEFORE sending turn/start.
    for (const badProvider of [undefined, "", "openai"]) {
      const badServer = fakeServer("complete()", true, 105, {
        threadStartExtra: badProvider === undefined ? {} : { modelProvider: badProvider },
        hostOverrides: {
          config: { binaryPath: process.execPath, authMode: "apiKey" },
          secrets: { apiKey: "gw-test-key-1234567890" },
        },
      });
      await expect(badServer.run()).rejects.toThrow(/provider mismatch/i);
      expect(badServer.log().some((m) => m.method === "turn/start")).toBe(false);
      badServer.assertClosed();
    }

    // 4. apiKey mode sends modelProvider, verifies config/read base_url, and accepts exact BAOCODE_CUSTOM_PROVIDER_ID.
    const goodApiServer = fakeServer(
      `
      notify("item/completed", { item: { type: "agentMessage", id: "1", phase: "final_answer", text: "API OK" } });
      complete();
      `,
      true,
      105,
      {
        threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID },
        effectiveBaseUrl: "https://gateway.example.com/v1",
        hostOverrides: {
          config: {
            binaryPath: process.execPath,
            authMode: "apiKey",
            apiBaseUrl: "https://gateway.example.com/v1",
          },
          secrets: { apiKey: "gw-test-key-1234567890" },
        },
      },
    );
    expect((await goodApiServer.run()).text).toBe("API OK");
    const goodLog = goodApiServer.log();
    const startReq = goodLog.find((m) => m.method === "thread/start");
    expect(startReq?.params?.modelProvider).toBe(BAOCODE_CUSTOM_PROVIDER_ID);
    const configReqIndex = goodLog.findIndex((m) => m.method === "config/read");
    const turnReqIndex = goodLog.findIndex((m) => m.method === "turn/start");
    expect(configReqIndex).toBeGreaterThan(-1);
    expect(turnReqIndex).toBeGreaterThan(configReqIndex);
    goodApiServer.assertClosed();

    // 5. Legacy CLI rejecting thread/start.modelProvider with -32602 retries without modelProvider
    // and still verifies start.thread.modelProvider + config/read before turn/start.
    const legacyFallbackServer = fakeServer(
      `
      notify("item/completed", { item: { type: "agentMessage", id: "1", phase: "final_answer", text: "Legacy OK" } });
      complete();
      `,
      true,
      105,
      {
        rejectModelProviderParam: true,
        threadStartExtra: { thread: { id: "aux", modelProvider: BAOCODE_CUSTOM_PROVIDER_ID } },
        hostOverrides: {
          config: { binaryPath: process.execPath, authMode: "apiKey" },
          secrets: { apiKey: "gw-test-key-1234567890" },
        },
      },
    );
    expect((await legacyFallbackServer.run()).text).toBe("Legacy OK");
    const startReqs = legacyFallbackServer.log().filter((m) => m.method === "thread/start");
    expect(startReqs).toHaveLength(2);
    expect(startReqs[0]?.params?.modelProvider).toBe(BAOCODE_CUSTOM_PROVIDER_ID);
    expect("modelProvider" in (startReqs[1]?.params ?? {})).toBe(false);
    legacyFallbackServer.assertClosed();

    // 6. apiKey mode fails closed BEFORE turn/start when config/read reports a drifted base_url.
    const driftedServer = fakeServer("complete()", true, 105, {
      threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID },
      effectiveBaseUrl: "https://drifted-endpoint.example.com/v1",
      hostOverrides: {
        config: {
          binaryPath: process.execPath,
          authMode: "apiKey",
          apiBaseUrl: "https://expected-gateway.example.com/v1",
        },
        secrets: { apiKey: "gw-test-key-1234567890" },
      },
    });
    await expect(driftedServer.run()).rejects.toThrow(/base_url mismatch/i);
    expect(driftedServer.log().some((m) => m.method === "turn/start")).toBe(false);
    driftedServer.assertClosed();

    // 7. apiKey mode fails closed BEFORE turn/start when both config/read and modelProvider/list return -32601.
    const dualUnsupportedServer = fakeServer("complete()", true, 105, {
      threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID },
      configReadHandler: `send({ id, error: { code: -32601, message: "Method not found: config/read" } });`,
      modelProviderListHandler: `send({ id, error: { code: -32601, message: "Method not found: modelProvider/list" } });`,
      hostOverrides: {
        config: {
          binaryPath: process.execPath,
          authMode: "apiKey",
          apiBaseUrl: "https://expected-gateway.example.com/v1",
        },
        secrets: { apiKey: "gw-test-key-1234567890" },
      },
    });
    await expect(dualUnsupportedServer.run()).rejects.toThrow(/base_url|verify|endpoint|provider/i);
    expect(dualUnsupportedServer.log().some((m) => m.method === "turn/start")).toBe(false);
    dualUnsupportedServer.assertClosed();

    // 8. apiKey mode fails closed BEFORE turn/start when config/read returns -32601 and modelProvider/list has baseUrl: null.
    const nullBaseUrlServer = fakeServer("complete()", true, 105, {
      threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID },
      configReadHandler: `send({ id, error: { code: -32601, message: "Method not found: config/read" } });`,
      modelProviderListHandler: `send({ id, result: { defaultProviderId: ${JSON.stringify(BAOCODE_CUSTOM_PROVIDER_ID)}, data: [{ id: ${JSON.stringify(BAOCODE_CUSTOM_PROVIDER_ID)}, baseUrl: null }] } });`,
      hostOverrides: {
        config: {
          binaryPath: process.execPath,
          authMode: "apiKey",
          apiBaseUrl: "https://expected-gateway.example.com/v1",
        },
        secrets: { apiKey: "gw-test-key-1234567890" },
      },
    });
    await expect(nullBaseUrlServer.run()).rejects.toThrow(/base_url|baseUrl|verify|endpoint|provider/i);
    expect(nullBaseUrlServer.log().some((m) => m.method === "turn/start")).toBe(false);
    nullBaseUrlServer.assertClosed();
  });

  test("redacts secrets, tokens and emails across all auxiliary error paths", async () => {
    const secretVal = "gw-aux-super-secret-xyz987";
    const apiOverrides: Partial<KernelHostContext> = {
      config: { binaryPath: process.execPath, authMode: "apiKey" },
      secrets: { apiKey: secretVal },
    };

    // 1. Error notification path
    const errNotif = fakeServer(
      `notify("error", { willRetry: false, error: { message: "Authorization: Bearer secret_tok_999999 ${secretVal} leak@example.org" } });`,
      true,
      105,
      { threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID }, hostOverrides: apiOverrides },
    );
    let msg1 = "";
    try {
      await errNotif.run();
    } catch (e) {
      msg1 = e instanceof Error ? e.message : String(e);
    }
    expect(msg1).toContain("[REDACTED]");
    expect(msg1).not.toContain(secretVal);
    expect(msg1).not.toContain("secret_tok_999999");
    expect(msg1).not.toContain("leak@example.org");
    errNotif.assertClosed();

    // 2. turn/completed failed path
    const turnFail = fakeServer(
      `complete({ status: "failed", error: { message: "sk-auxleak123456789012 ${secretVal}" } });`,
      true,
      105,
      { threadStartExtra: { modelProvider: BAOCODE_CUSTOM_PROVIDER_ID }, hostOverrides: apiOverrides },
    );
    let msg2 = "";
    try {
      await turnFail.run();
    } catch (e) {
      msg2 = e instanceof Error ? e.message : String(e);
    }
    expect(msg2).toContain("[REDACTED]");
    expect(msg2).not.toContain(secretVal);
    expect(msg2).not.toContain("sk-auxleak123456789012");
    turnFail.assertClosed();

    // 3. RPC exception path (thread/start error)
    const rpcFail = fakeServer("", true, 105, {
      threadStartError: `refresh_token=rt_secret_abc999 ${secretVal}`,
      hostOverrides: apiOverrides,
    });
    let msg3 = "";
    try {
      await rpcFail.run();
    } catch (e) {
      msg3 = e instanceof Error ? e.message : String(e);
    }
    expect(msg3).toContain("[REDACTED]");
    expect(msg3).not.toContain(secretVal);
    expect(msg3).not.toContain("rt_secret_abc999");
    rpcFail.assertClosed();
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
    await expect(
      fakeServer(`
      complete({ status: "failed", error: { message: "No quota" } });
    `).run(),
    ).rejects.toThrow(/No quota/);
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
