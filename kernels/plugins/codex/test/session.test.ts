import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
  type KernelSession,
  type KernelSessionContext,
  type KernelStatePatch,
  type KernelTurn,
} from "@baocode/kernel-sdk";
import { codexAccountStoreFor, codexAccountsHandler } from "../src/accounts.ts";
import { redactDiagnostics, safeResolveCodexAuthConfig } from "../src/connection.ts";
import plugin, { setCodexSessionTimingsForTest } from "../src/index.ts";
import { DEFAULT_MODELS, readCachedModels, setModelRetryDelaysForTest } from "../src/models.ts";
import { BAOCODE_CUSTOM_PROVIDER_ID, CodexSessionStateStore, codexClientRegistry } from "../src/shared_contracts.ts";
import { writeFakeExecutable } from "./harness.ts";

const cleanup: Array<() => Promise<void>> = [];
afterEach(async () => {
  setModelRetryDelaysForTest();
  setCodexSessionTimingsForTest();
  while (cleanup.length) await cleanup.pop()!();
});

// Real stdin/stdout pipes. Replies and notifications can be coalesced in one
// read, arrive before the response, or be delivered after cancellation.
function fixtureScript() {
  return String.raw`
import { appendFileSync, readFileSync } from "node:fs";
import { createInterface } from "node:readline";
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
let tid;
let active;
let counter = 0;
const event = (method, params) => send({ method, params: { threadId: tid, ...params } });
const finish = id => event("turn/completed", { turn: { id, status: "completed" } });
const done = item => event("item/completed", { item, turnId: active });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  const { method, params, id, result } = JSON.parse(line);
  appendFileSync(process.env.TEST_LOG, JSON.stringify({method, params, id, result}) + "\n");
  const reply = (result) => send({id, result});
  const fail = (code, message) => send({id, error:{code, message}});
  if (id === 876 && !method) { finish(active); continue; }
  if (id == null) continue;
  switch (method) {
    case "initialize": reply({}); break;
    case "model/list":
      if (process.env.FAIL_MODEL_LIST) { fail(-32601, "unsupported"); break; }
      if (process.env.MODEL_LIST_FAILURES) {
        const asked = readFileSync(process.env.TEST_LOG, "utf8").split('"method":"model/list"').length - 1;
        if (asked <= Number(process.env.MODEL_LIST_FAILURES)) {
          if (process.env.MODEL_LIST_EMPTY_ON_FAIL) { reply({ data: [] }); break; }
          fail(-32000, "request timed out with Bearer secret_token_123456");
          break;
        }
      }
      reply({ data: [
        {
          model:"test",
          isDefault:true,
          defaultReasoningEffort:"high",
          supportedReasoningEfforts:[{reasoningEffort:"low"},{reasoningEffort:"high"}],
          ...(process.env.WITH_FAST_TIERS ? {
            serviceTiers:[{id:"priority",name:"Fast",description:"2x speed, increased usage"}],
            additionalSpeedTiers:["fast"],
          } : {}),
        },
        {
          model:"simple",
          supportedReasoningEfforts:[],
          ...(process.env.WITH_FAST_TIERS ? {
            serviceTiers:[],
            additionalSpeedTiers:[],
          } : {}),
        },
      ] }); break;
    case "thread/resume":
      if (params.threadId === "busy") { fail(-32000, "temporary failure"); break; }
      if (process.env.REJECT_CONFIG && params.config) { fail(-32602, "unknown field config"); break; }
      if (process.env.REJECT_SERVICE_TIER && params.serviceTier !== undefined) { fail(-32602, "unknown field serviceTier"); break; }
      tid = params.threadId;
      reply({
        thread:{id:tid},
        ...(tid === "saved-plan" ? { collaborationMode: { mode: "plan", settings: { model: "test" } } } : {}),
        ...(process.env.RESUME_SERVICE_TIER ? { serviceTier: process.env.RESUME_SERVICE_TIER } : {}),
      }); break;
    case "thread/unsubscribe":
      reply({status:"unsubscribed"}); break;
    case "thread/start":
      if (process.env.REJECT_CONFIG && params.config) { fail(-32602, "unknown field config"); break; }
      if (process.env.REJECT_SERVICE_TIER && params.serviceTier !== undefined) { fail(-32602, "unknown field serviceTier"); break; }
      tid = "thread-" + (++counter);
      if (process.env.DELAY_START) await sleep(90);
      reply({thread:{id:tid}, ...(process.env.START_MODEL ? { model: process.env.START_MODEL } : {})}); break;
    case "thread/fork": reply({thread:{id:"copy",cwd:process.cwd()}}); break;
    case "thread/name/set": reply({}); event("thread/name/updated", { threadId:params.threadId, threadName:params.name }); break;
    case "fuzzyFileSearch": reply({files:[{path:"a.ts"}]}); break;
    case "mcpServerStatus/list": reply({data:[{name:"files", tools:{ls:{}},runtimeStatus:"connected"}]}); break;
    case "account/rateLimits/read": reply({rateLimits:{primary:{windowDurationMins:300,usedPercent:21}}}); break;
    case "thread/compact/start":
      active = "compact-" + (++counter); reply({});
      event("turn/started", {turn:{id:active}});
      done({id:"compacted",type:"contextCompaction"});
      event("thread/compacted", {turnId:active}); finish(active); break;
    case "review/start":
      active = "review-" + (++counter); reply({turn:{id:active},reviewThreadId:tid});
      done({type:"exitedReviewMode", id:"result",review:"Looks good."});
      finish(active); break;
    case "turn/steer":
      reply({turnId:active}); finish(active); break;
    case "turn/interrupt":
      reply({}); setTimeout(()=>finish(params.turnId), 20); break;
    case "turn/start": {
      if (process.env.REJECT_SERVICE_TIER && params.serviceTier !== undefined) {
        fail(-32602, "unknown field serviceTier");
        break;
      }
      active = params.clientUserMessageId;
      const input = params.input[0].text;
      event("turn/started",{turn:{id:active}});
      reply({turn:{id:active}});
      if (input === "wait") break;
      if (input === "draft") {
        event("item/plan/delta", {itemId:"partial", turnId:active, delta:"Unfinished"});
        break;
      }
      if (input === "plan") {
        done({type:"plan", id:"p", text:"Step one"});
      } else if (input === "question") {
        send({id:876,method:"item/tool/requestUserInput",params:{threadId:tid,turnId:active,
          questions:[{id:"os", question:"Choose",options:[{label:"Mac"}]}]}});
        break;
      } else if (input === "approve") {
        send({id:876,method:"item/commandExecution/requestApproval",params:{threadId:tid,turnId:active,
          itemId:"cmd-approve",command:"rm -rf /tmp/x"}});
        break;
      } else if (input === "edits") {
        const item={type:"fileChange",id:"addition",changes:[
          {path:"/dummy/f",kind:{type:"add"},diff:"first\nsecond\n"}]};
        event("item/started",{item}); done({...item,status:"completed"});
        done({...item,id:"denied",status:"declined"});
        event("thread/tokenUsage/updated",{turnId:active,tokenUsage:{modelContextWindow:65536,last:{totalTokens:222}}});
      } else if (input === "late") {
        event("turn/completed",{threadId:"foreign",turn:{id:active,status:"failed"}});
        event("item/agentMessage/delta",{threadId:"foreign",itemId:"x",delta:"foreign"});
        await sleep(80);
        done({type:"agentMessage",id:"msg",text:"delivered"});
      }
      finish(active); break;
    }
    default: fail(-32601, "unimplemented");
  }
}
`;
}

async function make(
  settings: Partial<KernelSessionContext> = {},
  slow = false,
  extraEnv: Record<string, string | undefined> = {},
) {
  const dir = mkdtempSync(join(tmpdir(), "bao-session-"));
  const binaryPath = writeFakeExecutable(dir, "app-server", fixtureScript());
  const log = join(dir, "requests.jsonl");
  writeFileSync(log, "");
  const logs: Array<{ level: string; message: string; data?: unknown }> = [];
  const host = {
    config: { binaryPath },
    env: { PATH: process.env.PATH, TEST_LOG: log, DELAY_START: slow ? "yes" : undefined, ...extraEnv },
    pluginDataDir: dir,
    log(level: string, message: string, data?: unknown) {
      logs.push({ level, message, data });
    },
  } as unknown as KernelHostContext;
  const events: KernelEvent[] = [];
  const states: KernelStatePatch[] = [];
  const hooks: string[] = [];
  const emit = createSessionEmitter(
    (e) => events.push(e),
    (s) => states.push(s),
  );
  const session: KernelSession = await plugin.createSession({
    host,
    instanceId: "test",
    cwd: dir,
    settings: {},
    mcpServers: [],
    sdkServers: [],
    emit,
    async beforeEdit(path) {
      await Bun.sleep(10);
      hooks.push("before " + path);
    },
    async afterEdit(path) {
      hooks.push("after " + path);
    },
    ...settings,
  } as KernelSessionContext);
  cleanup.push(async () => {
    await session.dispose?.();
    rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  const requests = (method?: string) =>
    readFileSync(log, "utf8")
      .split("\n")
      .filter(Boolean)
      .map((line) => JSON.parse(line))
      .filter((msg) => method === undefined || msg.method === method);
  const send = (id: string, text = id) => session.send({ id, text }, emit);
  const ended = () => events.filter((e) => e.type === "turnEnded");
  return { session, host, emit, events, states, hooks, logs, requests, send, ended };
}

async function until(predicate: () => boolean) {
  const deadline = Date.now() + 3000;
  while (!predicate() && Date.now() < deadline) await Bun.sleep(10);
  expect(predicate()).toBe(true);
}

describe("Codex integrated session", () => {
  test("never promotes an interrupted draft to a runnable plan", async () => {
    const { session, send, requests, events } = await make({ permissionMode: "plan" });
    const turn = send("draft");
    await until(() => events.some((e) => e.type === "itemUpserted" && e.id === "partial"));
    await session.cancel!();
    await turn;
    await session.startBuilding!();
    expect(requests("turn/start")).toHaveLength(1);
    expect(events.some((e) => e.type === "itemRemoved" && e.id === "partial")).toBe(true);
  });

  test("maps chat permission and mode directly to Codex sandbox and approval policies", async () => {
    const { session, send, requests } = await make();
    await send("default");
    await session.select!("permission", "acceptEdits");
    await send("accept-edits");
    await session.select!("permission", "bypassPermissions");
    await send("bypass");
    await session.select!("mode", "ask");
    await send("ask-stays-read-only");
    const turns = requests("turn/start").map((m) => ({
      sandbox: m.params.sandboxPolicy.type,
      approval: m.params.approvalPolicy,
    }));
    expect(turns).toEqual([
      { sandbox: "workspaceWrite", approval: "on-request" },
      { sandbox: "workspaceWrite", approval: "on-request" },
      {
        sandbox: "dangerFullAccess",
        approval: {
          granular: {
            sandbox_approval: false,
            rules: false,
            skill_approval: false,
            request_permissions: false,
            mcp_elicitations: true,
          },
        },
      },
      { sandbox: "readOnly", approval: "never" },
    ]);
  });

  test("uses host effort, applies read-only planning and resets native collaboration mode", async () => {
    const { session, send, requests, events } = await make({
      permissionMode: "plan",
      effort: "low",
    });
    await send("plan");
    expect(
      events.some(
        (e) => e.type === "itemCompleted" && e.item?.t === "text" && e.item.text === "Step one",
      ),
    ).toBe(true);
    await session.startBuilding!();
    await session.select!("model", "simple");
    await session.select!("permission", "dontAsk");
    await send("third");
    const [plan, build, simple] = requests("turn/start").map((m) => m.params);
    expect(plan).toMatchObject({
      model: "test",
      effort: "low",
      approvalPolicy: "never",
      sandboxPolicy: { type: "readOnly" },
      collaborationMode: { mode: "plan" },
    });
    expect(build.collaborationMode.mode).toBe("default");
    expect(build.input[0].text).toContain("Step one");
    expect(build.sandboxPolicy.type).toBe("workspaceWrite");
    expect(simple.effort).toBeUndefined();
    expect(simple.approvalPolicy).toBe("never");
  });

  test("supports queued cancellation, move, stale completion filtering and concurrent input", async () => {
    const { session, send, requests, events, ended } = await make();
    const first = send("wait");
    await until(() => requests("turn/start").length === 1);
    const rest = [send("second"), send("drop"), send("late")];
    expect(await session.cancelQueued!("drop")).toBe(true);
    await session.moveQueued!("late", 0);
    await session.cancel!();
    await Promise.all([first, ...rest]);
    expect(ended().map((e) => e.turnId)).toEqual(["wait", "late", "second"]);
    expect(ended()[0].interrupted).toBe(true);
    expect(events.some((e) => e.type === "itemCompleted" && e.id === "msg")).toBe(true);
    expect(events.some((e) => e.type === "textDelta" && e.id === "x")).toBe(false);
    expect(requests("turn/interrupt")).toHaveLength(1);
  });

  test("steers an active turn without starting a second one", async () => {
    const { session, send, requests, events } = await make();
    const first = send("wait");
    await until(() => requests("turn/start").length === 1);
    await Bun.sleep(15);
    const another = send("extra");
    await session.sendQueuedNow!("extra");
    await Promise.all([first, another]);
    expect(requests("turn/steer")[0].params).toMatchObject({
      expectedTurnId: "wait",
      input: [{ type: "text", text: "extra", text_elements: [] }],
    });
    expect(requests("turn/start")).toHaveLength(1);
    expect(
      events.some(
        (e) =>
          e.type === "itemUpserted" && e.id === "extra" && e.item.t === "user" && !e.item.queued,
      ),
    ).toBe(true);
  });

  test("cancel while preparing never dispatches the canceled input", async () => {
    const { send, session, requests, ended } = await make({}, true);
    const run = send("wait");
    await until(() => requests("thread/start").length === 1);
    await session.cancel!();
    await run;
    expect(requests("turn/start")).toHaveLength(0);
    expect(ended()[0].interrupted).toBe(true);
  });

  test("executes native commands; rolls a new conversation and restores on release", async () => {
    const { session, send, requests, events } = await make();
    await send("one");
    await send("r", "/review");
    await send("c", "/compact");
    await session.release!();
    await send("again");
    await send("n", "/new");
    await send("next");
    expect(requests("thread/resume")[0].params.threadId).toBe("thread-1");
    expect(requests("thread/start")).toHaveLength(2);
    expect(requests("turn/start")).toHaveLength(3);
    expect(requests("review/start")[0].params.target).toEqual({ type: "uncommittedChanges" });
    expect(events.filter((e) => e.type === "compactionRecorded")).toHaveLength(1);
  });

  test("routes end-to-end questions and validates response ids", async () => {
    const { session, send, events, requests } = await make();
    const run = send("question");
    await until(() => events.some((e) => e.type === "interactionRequested"));
    const event = events.find((e) => e.type === "interactionRequested")!;
    await session.answer!(event.request.id, { type: "question", picks: [["Mac"]] });
    await run;
    expect(requests().find((m) => m.id === 876).result.answers).toEqual({
      os: { answers: ["Mac"] },
    });
    expect(events.filter((e) => e.type === "interactionResolved")).toHaveLength(1);
  });

  test("only records committed changes; reports actual context, rate limits and MCP state", async () => {
    const { session, send, hooks, events, states } = await make();
    await send("edits");
    expect(hooks).toEqual(["before /dummy/f", "after /dummy/f"]);
    const edits = events.filter((e) => e.type === "fileEdited");
    expect(edits).toHaveLength(1);
    expect(edits[0].change.added).toBe(2);
    expect(await session.contextUsage!()).toEqual({
      maxTokens: 65536,
      totalTokens: 222,
      categories: [],
    });
    await session.refreshUsage!();
    expect(states.some((p) => p.accountLimits?.[0].utilization === 0.21)).toBe(true);
    expect(states.some((p) => p.mcpServers?.[0]?.tools?.includes("ls"))).toBe(true);
  });

  test("renames and forks without redirecting the active session; limits ephemeral features", async () => {
    const { session, send, requests } = await make();
    await send("first");
    expect(await session.suggestFiles!("a")).toEqual(["a.ts"]);
    await session.rename!("Changed");
    expect(await session.fork!({ before: "unknown", title: "Skip" })).toBeNull();
    expect(await session.fork!({ before: "first", title: "Copy" })).toMatchObject({
      id: "copy",
      title: "Copy",
    });
    expect(requests("thread/fork")[0].params.beforeTurnId).toBe("first");
    await send("after");
    expect(requests("turn/start")[1].params.threadId).toBe("thread-1");
    const temp = await make({ persist: false });
    await temp.send("temp");
    expect(temp.requests("thread/start")[0].params.ephemeral).toBe(true);
    expect(await temp.session.fork!({ title: "Skip" })).toBeNull();
  });

  test("never silently replaces a temporarily unavailable resume target", async () => {
    const { send, requests, ended } = await make({
      resume: { id: "busy", title: "Busy", cwd: "/project", updatedAt: 0 },
    });
    await send("retry");
    expect(ended()[0].interrupted).toBe(true);
    expect(requests("thread/start")).toHaveLength(0);
  });

  test("resuming a saved plan syncs the selected mode on the first turn", async () => {
    const { session, emit, send, requests } = await make({
      resume: { id: "saved-plan", title: "Saved", cwd: "/project", updatedAt: 0 },
      settings: { mode: "agent" },
    });
    await session.prepare!(emit);
    await send("implement");
    await send("continue");
    const [first, next] = requests("turn/start").map((m) => m.params);
    expect(first).toMatchObject({
      threadId: "saved-plan",
      sandboxPolicy: { type: "workspaceWrite" },
      collaborationMode: { mode: "default", settings: { model: "test" } },
    });
    expect(next.collaborationMode).toBeUndefined();
  });

  test("resume without mode metadata honors the mode selected after prepare", async () => {
    const { session, emit, send, requests } = await make({
      resume: { id: "legacy", title: "Saved", cwd: "/project", updatedAt: 0 },
      settings: { mode: "plan" },
    });
    await session.prepare!(emit);
    await session.select!("mode", "ask");
    await send("explain");
    expect(requests("turn/start")[0].params).toMatchObject({
      threadId: "legacy",
      sandboxPolicy: { type: "readOnly" },
      collaborationMode: { mode: "default" },
    });
  });

  test("Plan mode falls back to selectedModel with explicit developer_instructions: null when catalog fails", async () => {
    const { send, requests } = await make({ permissionMode: "plan" }, false, {
      FAIL_MODEL_LIST: "1",
    });
    await send("plan");
    const [params] = requests("turn/start").map((m) => m.params);
    expect(params.model).toBeUndefined();
    expect(params.collaborationMode).toEqual({
      mode: "plan",
      settings: {
        model: DEFAULT_MODELS[0]!.id,
        reasoning_effort: "medium",
        developer_instructions: null,
      },
    });
    expect(params.sandboxPolicy.type).toBe("readOnly");
    expect(params.approvalPolicy).toBe("never");
  });

  test("retries transient and empty model/list failures, preserves full effort/fast snapshot, and isolates accounts", async () => {
    setModelRetryDelaysForTest([25, 40]);
    const { session, host, emit, states, logs, requests } = await make({}, false, {
      MODEL_LIST_FAILURES: "1",
      WITH_FAST_TIERS: "1",
    });
    const options = () => states.filter((s) => s.model).at(-1)!.model!.options!.map((o) => o.id);
    await session.prepare!(emit);
    expect(options()).toEqual(DEFAULT_MODELS.map((o) => o.id));
    const warn = logs.find((l) => l.message === "Codex session could not load models");
    expect(warn?.level).toBe("warn");
    expect(JSON.stringify(warn?.data)).not.toContain("secret_token_123456");

    await until(() => options().includes("test"));
    expect(options()).toEqual(["test", "simple"]);
    expect(requests("model/list")).toHaveLength(2);

    // Next session immediately boots with cached models + effort + fast metadata (no placeholder clobber)
    const next: KernelStatePatch[] = [];
    const second = await plugin.createSession({
      host,
      instanceId: "next-default",
      cwd: host.pluginDataDir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      emit: createSessionEmitter(
        () => {},
        (s) => next.push(s),
      ),
    } as unknown as KernelSessionContext);
    cleanup.unshift(async () => second.dispose?.());
    expect(next[0]!.model!.options!.map((o) => o.id)).toEqual(["test", "simple"]);
    expect(next[0]!.model!.selected).toBe("test");
    expect(next[0]!.effort!.optionsByModel?.test?.map((o) => o.id)).toEqual(["low", "high"]);
    expect(next[0]!.effort!.selected).toBe("high");
    expect(next[0]!.fast!.optionsByModel?.test?.map((o) => o.id)).toEqual(["fast"]);
    expect(next[0]!.fast!.optionsByModel?.simple).toEqual([]);

    // Different accountId does not inherit the default account's cached catalog
    const otherStates: KernelStatePatch[] = [];
    const other = await plugin.createSession({
      host,
      instanceId: "next-other-account",
      accountId: "codex-other",
      cwd: host.pluginDataDir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      emit: createSessionEmitter(
        () => {},
        (s) => otherStates.push(s),
      ),
    } as unknown as KernelSessionContext);
    cleanup.unshift(async () => other.dispose?.());
    expect(otherStates[0]!.model!.options!.map((o) => o.id)).toEqual(
      DEFAULT_MODELS.map((o) => o.id),
    );

    // Empty catalog on first load also retries and recovers
    const emptyRes = await make({}, false, {
      MODEL_LIST_FAILURES: "1",
      MODEL_LIST_EMPTY_ON_FAIL: "1",
    });
    const emptyOptions = () =>
      emptyRes.states.filter((s) => s.model).at(-1)!.model!.options!.map((o) => o.id);
    await emptyRes.session.prepare!(emptyRes.emit);
    await until(() => emptyOptions().includes("test"));
    expect(emptyRes.requests("model/list")).toHaveLength(2);
  });

  test("late catalog keeps thread-started model even when absent from list, and respects -32601 / dispose / exhaustion", async () => {
    setModelRetryDelaysForTest([40, 40]);
    const { session, emit, send, states } = await make({}, false, {
      MODEL_LIST_FAILURES: "1",
      START_MODEL: "internal-custom-model",
    });
    await session.prepare!(emit);
    await send("hello");
    const last = () => states.filter((s) => s.model).at(-1)!.model!;
    await until(() => last().options!.some((o) => o.id === "test"));
    expect(last().selected).toBe("internal-custom-model");
    expect(last().options!.map((o) => o.id)).toContain("internal-custom-model");

    // -32601 unsupported method never retries
    setModelRetryDelaysForTest([20, 20]);
    const unsupported = await make({}, false, { FAIL_MODEL_LIST: "1" });
    await unsupported.session.prepare!(unsupported.emit);
    await Bun.sleep(90);
    expect(unsupported.requests("model/list")).toHaveLength(1);

    // Exhausted retries stop cleanly after 1 initial + 2 retries = 3 requests
    const exhausted = await make({}, false, { MODEL_LIST_FAILURES: "99" });
    await exhausted.session.prepare!(exhausted.emit);
    await until(() => exhausted.requests("model/list").length === 3);
    await Bun.sleep(90);
    expect(exhausted.requests("model/list")).toHaveLength(3);

    // dispose() cancels pending retry timer immediately
    setModelRetryDelaysForTest([120]);
    const disposed = await make({}, false, { MODEL_LIST_FAILURES: "99" });
    await disposed.session.prepare!(disposed.emit);
    expect(disposed.requests("model/list")).toHaveLength(1);
    await disposed.session.dispose!();
    await Bun.sleep(180);
    expect(disposed.requests("model/list")).toHaveLength(1);
  });

  test("dontAsk restricts sandbox to workspace-write and auto-declines approval prompts", async () => {
    const { session, send, requests, events } = await make();
    await session.select!("permission", "dontAsk");
    await send("approve");
    const [turnStart] = requests("turn/start").map((m) => m.params);
    expect(turnStart.sandboxPolicy.type).toBe("workspaceWrite");
    expect(turnStart.approvalPolicy).toBe("never");
    expect(events.some((e) => e.type === "interactionRequested")).toBe(false);
    expect(requests().find((m) => m.id === 876)?.result).toEqual({ decision: "decline" });
  });

  test("redactDiagnostics scrubs tokens, keys, URL secrets and emails", () => {
    const line =
      "Authorization: Bearer tok_secret_123456789 sk-proj1234567890abcdef " +
      "https://alice:hunter2@example.org/cb?code=abc123&token=xyz user@example.org";
    const redacted = redactDiagnostics(line);
    expect(redacted).not.toContain("tok_secret_123456789");
    expect(redacted).not.toContain("sk-proj1234567890abcdef");
    expect(redacted).not.toContain("hunter2");
    expect(redacted).not.toContain("abc123");
    expect(redacted).not.toContain("xyz");
    expect(redacted).not.toContain("user@example.org");
    expect(redacted).toContain("u***@example.org");
  });

  test("passes model_context_window from picker/autocompact/config and hot-reloads persisted threads on change", async () => {
    const { session, send, requests, states } = await make({ autocompact: 872_000 });
    expect(states[0]?.contextSize?.selected).toBe("872000");
    expect(states[0]?.contextSize?.options?.map((o) => o.id)).toEqual([
      "default",
      "272000",
      "400000",
      "872000",
      "1000000",
    ]);
    expect(states[0]?.contextWindow).toBe(872_000);

    await send("first");
    expect(requests("thread/start")[0].params.config).toEqual({
      model_context_window: 872_000,
      "features.default_mode_request_user_input": true,
    });

    await session.select!("context", "1000000");
    expect(states.at(-1)?.contextSize?.selected).toBe("1000000");
    expect(states.at(-1)?.contextWindow).toBe(1_000_000);

    await send("second");
    expect(requests("thread/unsubscribe")).toHaveLength(1);
    expect(requests("thread/unsubscribe")[0].params).toEqual({ threadId: "thread-1" });
    expect(requests("thread/resume")).toHaveLength(1);
    expect(requests("thread/resume")[0].params).toMatchObject({
      threadId: "thread-1",
      config: {
        model_context_window: 1_000_000,
        "features.default_mode_request_user_input": true,
      },
    });

    await session.select!("context", "default");
    await send("third");
    expect(requests("thread/unsubscribe")).toHaveLength(2);
    expect(requests("thread/resume")).toHaveLength(2);
    expect(requests("thread/resume")[1].params.config).toEqual({
      "features.default_mode_request_user_input": true,
    });
  });

  test("uses host config contextWindow fallback, retries when server rejects config, and skips unsubscribe on ephemeral threads", async () => {
    const fallback = await make({}, false, { REJECT_CONFIG: "1" });
    fallback.host.config.contextWindow = 872_000;
    await fallback.send("first");
    expect(fallback.requests("thread/start")).toHaveLength(2);
    expect(fallback.requests("thread/start")[0].params.config).toEqual({
      model_context_window: 872_000,
      "features.default_mode_request_user_input": true,
    });
    expect(fallback.requests("thread/start")[1].params.config).toBeUndefined();

    const temp = await make({ persist: false });
    await temp.send("one");
    await temp.session.select!("context", "872000");
    await temp.send("two");
    expect(temp.requests("thread/unsubscribe")).toHaveLength(0);
    expect(temp.requests("thread/resume")).toHaveLength(0);
  });

  test("toggles per-model fast serviceTier, omits it when untouched, and syncs on resume", async () => {
    const { session, send, requests, states } = await make({}, false, { WITH_FAST_TIERS: "1" });
    expect(states[0]?.fast?.toggle).toBe(true);
    expect(states[0]?.fast?.selected).toBe("standard");

    // Untouched standard mode omits serviceTier for maximum CLI compatibility.
    await send("first");
    expect(requests("thread/start")[0].params.serviceTier).toBeUndefined();
    expect(requests("turn/start")[0].params.serviceTier).toBeUndefined();
    const afterList = states.find((s) => s.fast?.optionsByModel);
    expect(afterList?.fast?.optionsByModel?.test?.map((o) => o.id)).toEqual(["fast"]);
    expect(afterList?.fast?.optionsByModel?.simple).toEqual([]);

    // Enabling fast sends the server-declared wire tier ("priority").
    await session.select!("fast", "fast", "test");
    expect(states.at(-1)?.fast?.selected).toBe("fast");
    await send("second");
    expect(requests("turn/start")[1].params.serviceTier).toBe("priority");

    // Disabling fast sends null to explicitly clear the thread's sticky tier.
    await session.select!("fast", "standard", "test");
    expect(states.at(-1)?.fast?.selected).toBe("standard");
    await send("third");
    expect(requests("turn/start")[2].params.serviceTier).toBeNull();

    // Switching from fast-enabled model to a model without fast resets to standard.
    await session.select!("fast", "fast", "test");
    await session.select!("model", "simple");
    expect(states.at(-1)?.fast?.selected).toBe("standard");
    await send("fourth");
    expect(requests("turn/start")[3].params.serviceTier).toBeNull();

    // Resuming a thread whose server reports priority tier reflects fast in UI state.
    const resumed = await make(
      { resume: { id: "saved-fast", title: "Saved", updatedAt: 1, cwd: "/tmp" } },
      false,
      { WITH_FAST_TIERS: "1", RESUME_SERVICE_TIER: "priority" },
    );
    await resumed.session.prepare!(resumed.emit);
    expect(resumed.states.filter((s) => s.fast).at(-1)?.fast?.selected).toBe("fast");
  });

  test("retries without serviceTier when older Codex CLI rejects the field", async () => {
    const { send, requests } = await make(
      { settings: { model: "test", fast: "fast" }, fast: "fast" },
      false,
      { WITH_FAST_TIERS: "1", REJECT_SERVICE_TIER: "1" },
    );
    await send("first");
    expect(requests("thread/start")).toHaveLength(2);
    expect(requests("thread/start")[0].params.serviceTier).toBe("priority");
    expect(requests("thread/start")[1].params.serviceTier).toBeUndefined();
    // Remembered per connection so subsequent turns do not re-trigger the error.
    expect(requests("turn/start")).toHaveLength(1);
    expect(requests("turn/start")[0].params.serviceTier).toBeUndefined();
  });
});

describe("Codex multi-account live switch & automatic failover", () => {
  async function makeAccountFixture() {
    const dir = mkdtempSync(join(tmpdir(), "codex-acct-switch-"));
    const pluginDataDir = join(dir, "plugin-data");
    const logPath = join(dir, "rpc.jsonl");
    const shim = writeFakeExecutable(
      dir,
      "codex-shim",
      String.raw`
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
const log = (entry) => appendFileSync(process.env.TEST_LOG, JSON.stringify({ codexHome: process.env.CODEX_HOME, pid: process.pid, ...entry }) + "\n");
let tid;
let counter = 0;
const finishTimers = new Map();
for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  const { method, params, id } = JSON.parse(line);
  if (id == null) continue;
  log({ method, params });
  const reply = (result) => send({ id, result });
  switch (method) {
    case "initialize":
      if (process.env.DELAY_INIT_HOME && (process.env.CODEX_HOME ?? "").includes(process.env.DELAY_INIT_HOME)) {
        await sleep(100);
      }
      reply({}); break;
    case "model/list": reply({ data: [{ model: "gpt-test", isDefault: true, supportedReasoningEfforts: [] }] }); break;
    case "skills/list": reply({ data: [] }); break;
    case "mcpServerStatus/list": reply({ data: [] }); break;
    case "thread/start":
      tid = (process.env.CODEX_HOME?.includes("slot-b") ? "thread-B-" : "thread-A-") + (++counter);
      reply({ thread: { id: tid } });
      break;
    case "thread/resume":
      tid = params.threadId;
      reply({ thread: { id: tid } });
      break;
    case "turn/start": {
      const turnId = params.clientUserMessageId;
      const inputText = params.input?.[0]?.text ?? "";
      send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
      reply({ turn: { id: turnId } });
      if (process.env.MID_TURN_FAIL_HOME && (process.env.CODEX_HOME ?? "").includes(process.env.MID_TURN_FAIL_HOME)) {
        send({
          method: "item/completed",
          params: {
            threadId: tid,
            turnId,
            item: { id: "cmd-done-" + turnId, type: "commandExecution", command: "echo step1", status: "completed", exitCode: 0, aggregatedOutput: "step1" },
          },
        });
        send({
          method: "item/started",
          params: {
            threadId: tid,
            turnId,
            item: { id: "cmd-inflight-" + turnId, type: "commandExecution", command: "npm test", status: "inProgress" },
          },
        });
        send({
          method: "turn/completed",
          params: {
            threadId: tid,
            turn: {
              id: turnId,
              status: "failed",
              error: { message: "You've hit your usage limit. Try again in 15m." },
            },
          },
        });
        break;
      }
      if (process.env.FAIL_HOME_SUBSTR && (process.env.CODEX_HOME ?? "").includes(process.env.FAIL_HOME_SUBSTR)) {
        send({
          method: "turn/completed",
          params: {
            threadId: tid,
            turn: {
              id: turnId,
              status: "failed",
              error: { message: "You've hit your usage limit. Try again in 15m." },
            },
          },
        });
        break;
      }
      if (process.env.FAIL_SECOND_HOME && (process.env.CODEX_HOME ?? "").includes(process.env.FAIL_SECOND_HOME)) {
        send({
          method: "turn/completed",
          params: {
            threadId: tid,
            turn: {
              id: turnId,
              status: "failed",
              error: { message: "You've hit your usage limit. Try again in 15m." },
            },
          },
        });
        break;
      }
      if (process.env.ERROR_THEN_COMPLETE_HOME && (process.env.CODEX_HOME ?? "").includes(process.env.ERROR_THEN_COMPLETE_HOME)) {
        send({
          method: "error",
          params: {
            threadId: tid,
            willRetry: false,
            error: { message: "You've hit your usage limit. Try again in 15m." },
          },
        });
        send({
          method: "turn/completed",
          params: { threadId: tid, turn: { id: turnId, status: "completed" } },
        });
        break;
      }
      if (inputText.includes("HOLD_STREAM")) {
        const timer = setTimeout(() => {
          send({
            method: "item/completed",
            params: { threadId: tid, turnId, item: { id: "msg-" + turnId, type: "agentMessage", text: "finished-on-A" } },
          });
          send({
            method: "turn/completed",
            params: { threadId: tid, turn: { id: turnId, status: "completed" } },
          });
        }, 80);
        finishTimers.set(turnId, timer);
        break;
      }
      const marker = (process.env.CODEX_HOME ?? "").includes(process.env.SLOT_B_ID ?? "__b__") ? "from-B" : "from-A";
      send({
        method: "item/completed",
        params: { threadId: tid, turnId, item: { id: "msg-" + turnId, type: "agentMessage", text: marker } },
      });
      send({
        method: "turn/completed",
        params: { threadId: tid, turn: { id: turnId, status: "completed" } },
      });
      break;
    }
    case "thread/inject_items":
      if (
        process.env.HOLD_INJECT_ITEMS_HOME &&
        (process.env.CODEX_HOME ?? "").includes(process.env.HOLD_INJECT_ITEMS_HOME)
      ) {
        // Hold thread/inject_items so tests can cancel AFTER thread/start created the thread
        // and BEFORE turn/start is ever dispatched.
        setTimeout(() => reply({}), 2_000);
        break;
      }
      reply({});
      break;
    default: reply({}); break;
  }
}
`,
    );

    const makeFakeJwt = (email: string) => {
      const h = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
      const p = Buffer.from(JSON.stringify({ email, "https://api.openai.com/auth": { chatgpt_plan_type: "plus" } })).toString("base64url");
      return `${h}.${p}.sig`;
    };
    const writeSlotAuth = (sub: string, email: string) => {
      const slot = join(dir, sub);
      mkdirSync(slot, { recursive: true });
      writeFileSync(
        join(slot, "auth.json"),
        JSON.stringify({ tokens: { id_token: makeFakeJwt(email), access_token: "at", refresh_token: `rt-${sub}` } }),
        "utf8",
      );
      return slot;
    };

    const hostEnv: Record<string, string | undefined> = {
      ...process.env,
      TEST_LOG: logPath,
    };
    const reportedAccounts: Array<unknown> = [];
    const storedNotes: Array<Record<string, unknown>> = [];
    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir,
      locale: "en",
      config: { binaryPath: shim },
      secrets: {},
      proxyEnv: {},
      env: hostEnv,
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      storeNote(_instanceId: string, note: Record<string, unknown>) {
        storedNotes.push(note);
      },
      async readStoreChain() {
        return {
          chain: [
            { type: "user", message: { role: "user", content: "earlier question" } },
            { type: "assistant", message: { role: "assistant", content: [{ type: "text", text: "earlier answer" }] } },
          ],
        };
      },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated(snap: unknown) { reportedAccounts.push(snap); },
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const store = codexAccountStoreFor(host);
    const slotA = store.upsertFromCodexHome(writeSlotAuth("src-a", "alpha@example.com"), { makeActive: true })!;
    const slotB = store.upsertFromCodexHome(writeSlotAuth("src-b", "beta@example.com"), { makeActive: false })!;
    hostEnv.SLOT_B_ID = slotB.id;

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (e) => events.push(e),
      (s) => states.push(s),
    );
    const session: KernelSession = await plugin.createSession({
      instanceId: "inst-acct",
      sessionId: "shared-acct",
      cwd: dir,
      accountId: slotA.id,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);

    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    const readLogs = () => {
      try {
        return readFileSync(logPath, "utf8")
          .trim()
          .split("\n")
          .filter(Boolean)
          .map((l) => JSON.parse(l) as { codexHome?: string; pid: number; method: string; params?: Record<string, unknown> });
      } catch {
        return [];
      }
    };
    const send = (text: string, id = `t-${Math.random().toString(36).slice(2, 8)}`, notes?: string[]) =>
      session.send({ id, text, images: [], attachments: [], ...(notes ? { notes } : {}) } as KernelTurn, emit);

    return { dir, host, hostEnv, store, slotA, slotB, session, emit, events, states, reportedAccounts, storedNotes, readLogs, send };
  }

  test("manual activate on idle connected session restarts on new CODEX_HOME without thread/resume and emits accountSwitched", async () => {
    const f = await makeAccountFixture();
    await f.send("hello on A", "t1");
    const homeA = f.store.slotCodexHome(f.slotA.id);
    const homeB = f.store.slotCodexHome(f.slotB.id);
    expect(f.readLogs().filter((l) => l.method === "turn/start")[0]?.codexHome).toBe(homeA);

    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await Bun.sleep(40);

    expect(f.events.some((e) => e.type === "accountSwitched" && e.name === "Codex")).toBe(true);
    expect(f.states.some((s) => s.sessionId === null)).toBe(true);
    expect(
      f.storedNotes.some(
        (n) => n.type === "kernel-session" && n.kernelId === "codex" && n.remoteSessionId === null,
      ),
    ).toBe(true);

    await f.send("hello on B", "t2");
    const logs = f.readLogs();
    const turnStarts = logs.filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[1]?.codexHome).toBe(homeB);
    expect(logs.filter((l) => l.method === "thread/resume")).toHaveLength(0);
  });

  test("manual activate on pre-warmed session switches CODEX_HOME before the first message", async () => {
    const f = await makeAccountFixture();
    await f.session.prepare!(f.emit);
    const homeB = f.store.slotCodexHome(f.slotB.id);

    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await Bun.sleep(40);
    await f.send("first message", "t1");

    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(1);
    expect(turnStarts[0]?.codexHome).toBe(homeB);
  });

  test("manual activate during streaming turn defers switch until turn finishes", async () => {
    const f = await makeAccountFixture();
    const homeA = f.store.slotCodexHome(f.slotA.id);
    const homeB = f.store.slotCodexHome(f.slotB.id);

    const turnPromise = f.send("HOLD_STREAM", "t1");
    await Bun.sleep(20);
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await turnPromise;
    await Bun.sleep(40);

    const ended = f.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(ended?.type === "turnEnded" ? ended.interrupted : true).toBe(false);
    expect(f.events.some((e) => e.type === "accountSwitched")).toBe(true);

    await f.send("next turn", "t2");
    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts[0]?.codexHome).toBe(homeA);
    expect(turnStarts[1]?.codexHome).toBe(homeB);
  });

  test("auto-failover switches account on usage limit with handoff context in non-manual strategy and applies per-model cooldown", async () => {
    const f = await makeAccountFixture();
    f.store.setBalanceStrategy("fill-first");
    f.hostEnv.FAIL_HOME_SUBSTR = f.slotA.id;
    const homeB = f.store.slotCodexHome(f.slotB.id);

    await f.send("run task", "t1");

    const ended = f.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(ended?.type === "turnEnded" ? ended.interrupted : true).toBe(false);
    const snapA = f.store.toSnapshot().accounts.find((a) => a.id === f.slotA.id);
    const modelLimitsA = (snapA?.metadata as { modelLimitedUntil?: Record<string, number> } | undefined)
      ?.modelLimitedUntil;
    expect(modelLimitsA?.["gpt-test"]).toBeGreaterThan(Date.now());
    expect(f.store.isSlotAvailable(f.store.find(f.slotA.id)!, "gpt-test")).toBe(false);
    expect(f.store.isSlotAvailable(f.store.find(f.slotA.id)!, "other-model")).toBe(true);
    expect(f.store.activeAccountId).toBe(f.slotB.id);
    expect(f.events.some((e) => e.type === "accountSwitched")).toBe(true);

    const retryTurn = f.readLogs().filter((l) => l.method === "turn/start").at(-1);
    expect(retryTurn?.codexHome).toBe(homeB);
    const inputText = String((retryTurn?.params?.input as Array<{ text?: string }> | undefined)?.[0]?.text ?? "");
    expect(inputText).toContain("earlier question");
    expect(inputText).toContain("earlier answer");
  });

  test("manual strategy and exhausted pools surface the error without looping", async () => {
    // Manual strategy: cools down target model on A, does not auto-switch to B.
    const manual = await makeAccountFixture();
    manual.store.setBalanceStrategy("manual");
    manual.hostEnv.FAIL_HOME_SUBSTR = manual.slotA.id;
    await manual.send("run task", "t1");
    const manualEnded = manual.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(manualEnded?.type === "turnEnded" ? manualEnded.interrupted : false).toBe(true);
    expect(manual.store.isSlotAvailable(manual.store.find(manual.slotA.id)!, "gpt-test")).toBe(false);
    expect(manual.store.activeAccountId).toBe(manual.slotA.id);
    expect(manual.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(1);

    // Exhausted pool under fill-first: tries A and B once each, then stops cleanly.
    const exhausted = await makeAccountFixture();
    exhausted.store.setBalanceStrategy("fill-first");
    exhausted.hostEnv.FAIL_HOME_SUBSTR = "accounts";
    await exhausted.send("run task", "t1");
    const exhaustedEnded = exhausted.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(exhaustedEnded?.type === "turnEnded" ? exhaustedEnded.interrupted : false).toBe(true);
    expect(exhausted.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(2);
    expect(
      exhausted.store.accounts.every((s) => !exhausted.store.isSlotAvailable(s, "gpt-test")),
    ).toBe(true);
  });

  test("consecutive mid-turn failover (A -> B -> C) preserves progress and marks in-flight commands as not completed", async () => {
    const f = await makeAccountFixture();
    const makeFakeJwt = (email: string) => {
      const h = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
      const p = Buffer.from(JSON.stringify({ email, "https://api.openai.com/auth": { chatgpt_plan_type: "plus" } })).toString("base64url");
      return `${h}.${p}.sig`;
    };
    const slotCDir = join(f.dir, "src-c");
    mkdirSync(slotCDir, { recursive: true });
    writeFileSync(
      join(slotCDir, "auth.json"),
      JSON.stringify({ tokens: { id_token: makeFakeJwt("gamma@example.com"), access_token: "at", refresh_token: "rt-c" } }),
      "utf8",
    );
    const slotC = f.store.upsertFromCodexHome(slotCDir, { makeActive: false })!;
    f.store.setBalanceStrategy("fill-first");
    f.hostEnv.MID_TURN_FAIL_HOME = f.slotA.id;
    f.hostEnv.FAIL_SECOND_HOME = f.slotB.id;

    await f.send("run multi-step", "t1", ["Preserve host note across resumeMidTurn"]);

    const ended = f.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(ended?.type === "turnEnded" ? ended.interrupted : true).toBe(false);
    expect(f.store.activeAccountId).toBe(slotC.id);

    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(3);
    expect(turnStarts[2]?.codexHome).toBe(f.store.slotCodexHome(slotC.id));
    const inputs = (turnStarts[2]?.params?.input as Array<{ text?: string }> | undefined) ?? [];
    const combined = inputs.map((i) => i.text ?? "").join("\n");
    expect(combined).toContain("Continue.");
    expect(combined).toContain("Ran command: echo step1");
    expect(combined).toContain("Interrupted/failed command (not completed): npm test");
    expect(combined).toContain("Preserve host note across resumeMidTurn");
  });

  test("syncAccountBeforeTurn injects full handoff and replaces stale incremental Dart handoff while preserving normal turn.notes", async () => {
    const f = await makeAccountFixture();
    await f.send("first on A", "t1");
    f.store.setBalanceStrategy("fill-first");
    f.store.markSlotLimited(f.slotA.id, Date.now() + 60_000, "usage limit");

    const staleIncremental =
      "<system-reminder>\nThis conversation went on with another model since you last took part in it. What was said and done since follows, as JSON, for you to take it up from.\n</system-reminder>";
    const userNote = "Keep user-provided note intact";
    await f.send("follow up", "t2", [staleIncremental, userNote]);

    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotB.id));
    const texts = ((turnStarts[1]?.params?.input as Array<{ text?: string }> | undefined) ?? []).map(
      (i) => i.text ?? "",
    );
    const joined = texts.join("\n");
    expect(joined).toContain("earlier question");
    expect(joined).toContain("earlier answer");
    expect(joined).toContain(userNote);
    expect(joined).not.toContain("This conversation went on with another model");
  });

  test("streaming switch A -> B -> A clears pendingAccountSwitch and keeps session on A", async () => {
    const f = await makeAccountFixture();
    const turnPromise = f.send("HOLD_STREAM", "t1");
    await Bun.sleep(20);
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await codexAccountsHandler.activate!(f.host, f.slotA.id, new AbortController().signal);
    await turnPromise;
    await Bun.sleep(40);

    expect(f.events.some((e) => e.type === "accountSwitched")).toBe(false);
    await f.send("after revert", "t2");
    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts[0]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
  });

  test("manual activate during slow prepare() does not emit stale failed health", async () => {
    const f = await makeAccountFixture();
    f.hostEnv.DELAY_INIT_HOME = f.slotA.id;
    const prep = f.session.prepare!(f.emit);
    await Bun.sleep(20);
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await prep;
    await Bun.sleep(20);

    expect(f.states.some((s) => s.health?.status === "failed")).toBe(false);
    await f.send("first turn", "t1");
    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts[0]?.codexHome).toBe(f.store.slotCodexHome(f.slotB.id));
  });

  test("surfaces error notification if server sends fatal error followed by completed status", async () => {
    const f = await makeAccountFixture();
    f.hostEnv.ERROR_THEN_COMPLETE_HOME = f.slotA.id;
    await f.send("weird server", "t1");
    expect(
      f.events.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.item.t === "notice" &&
          e.item.text.includes("usage limit"),
      ),
    ).toBe(true);
  });

  test("immediate send after manual activate without waiting injects full handoff on B", async () => {
    const f = await makeAccountFixture();
    await f.send("hello on A", "t1");

    // Fire activate(B) and immediately send without sleeping (covers both
    // in-flight accountSwitchPromise and stdio IPC handoff race windows).
    void codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await f.send("immediate follow up", "t2");

    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotB.id));
    const texts = ((turnStarts[1]?.params?.input as Array<{ text?: string }> | undefined) ?? []).map(
      (i) => i.text ?? "",
    );
    const joined = texts.join("\n");
    expect(joined).toContain("earlier question");
    expect(joined).toContain("earlier answer");
  });

  test("drops invalidated pendingAccountSwitch when target is removed or disabled mid-turn", async () => {
    const f = await makeAccountFixture();
    const turnPromise = f.send("HOLD_STREAM", "t1");
    await Bun.sleep(20);
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    // Disable B before turn 1 finishes.
    await codexAccountsHandler.setEnabled!(f.host, f.slotB.id, false);
    await turnPromise;
    await Bun.sleep(40);

    await f.send("next turn", "t2");
    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[0]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
  });

  test("cross-rebuild persistent handoff refuses wrong-account resume, survives cancelled first turn, and preserves turn.notes", async () => {
    const f = await makeAccountFixture();
    await f.send("first on A", "t1");
    const threadA = f.states.find((s) => typeof s.sessionId === "string" && s.sessionId)?.sessionId!;
    expect(threadA).toBeTruthy();

    // Activate B -> writes persistent pendingHandoff.
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await Bun.sleep(40);
    const stateStore = new CodexSessionStateStore(f.host.pluginDataDir);
    expect(stateStore.getThreadAccount(threadA)).toBe(f.slotA.id);
    expect(stateStore.getPendingHandoff("shared-acct")?.toAccountId).toBe(f.slotB.id);

    // Seed a workspace CLAUDE.md rule on session brief so thread/start on B succeeds and
    // syncThreadRules calls thread/inject_items, where the fake CLI holds BEFORE turn/start!
    const ruleFile = join(f.dir, "CLAUDE.md");
    writeFileSync(ruleFile, "Keep handoff intact.", "utf8");
    const sessCtx = (f.session as unknown as { ctx: KernelSessionContext }).ctx;
    sessCtx.brief = {
      files: [{ path: ruleFile, type: "project", text: "Keep handoff intact." }],
      skills: [],
    };
    const homeB = f.store.slotCodexHome(f.slotB.id);
    f.hostEnv.HOLD_INJECT_ITEMS_HOME = f.slotB.id;

    const cancelledFirst = f.send("cancelled after thread/start before turn/start", "t-cancel-b");
    await until(() =>
      f.readLogs().some((l) => l.method === "thread/inject_items" && l.codexHome === homeB),
    );
    // Explicitly prove B's thread/start completed AND B's turn/start has NOT been dispatched yet!
    expect(
      f.readLogs().filter((l) => l.method === "thread/start" && l.codexHome === homeB).length,
    ).toBeGreaterThanOrEqual(1);
    expect(
      f.readLogs().filter((l) => l.method === "turn/start" && l.codexHome === homeB),
    ).toHaveLength(0);

    await f.session.cancel!();
    await cancelledFirst;
    delete f.hostEnv.HOLD_INJECT_ITEMS_HOME;
    sessCtx.brief = undefined;

    // Pending handoff is STILL intact because turn/start on B was never confirmed!
    expect(stateStore.getPendingHandoff("shared-acct")?.toAccountId).toBe(f.slotB.id);
    expect(
      f.readLogs().filter((l) => l.method === "turn/start" && l.codexHome === homeB),
    ).toHaveLength(0);
    await f.session.dispose!();

    // Rebuild a fresh session on B still handed the stale threadA resume id.
    const events2: KernelEvent[] = [];
    const states2: KernelStatePatch[] = [];
    const emit2 = createSessionEmitter(
      (e) => events2.push(e),
      (s) => states2.push(s),
    );
    const rebuilt = await plugin.createSession({
      instanceId: "inst-rebuilt",
      sessionId: "shared-acct",
      cwd: f.dir,
      accountId: f.slotB.id,
      resume: { id: threadA, title: "Prev", updatedAt: 1, cwd: f.dir },
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: f.host.hostInfo,
      host: f.host,
      emit: emit2,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    });
    cleanup.push(async () => rebuilt.dispose?.());

    await rebuilt.send(
      { id: "t-rebuilt", text: "continue on B", notes: ["Preserve this original note"] },
      emit2,
    );

    const logs = f.readLogs();
    // Must NEVER call thread/resume with threadA on slotB's CODEX_HOME.
    expect(logs.filter((l) => l.method === "thread/resume")).toHaveLength(0);
    const lastTurn = logs.filter((l) => l.method === "turn/start").at(-1);
    expect(lastTurn?.codexHome).toBe(f.store.slotCodexHome(f.slotB.id));
    const joined = ((lastTurn?.params?.input as Array<{ text?: string }> | undefined) ?? [])
      .map((i) => i.text ?? "")
      .join("\n");
    expect(joined).toContain("earlier question");
    expect(joined).toContain("earlier answer");
    expect(joined).toContain("Preserve this original note");
    // Pending handoff cleared only after turn/start confirmed on B.
    expect(stateStore.getPendingHandoff("shared-acct")).toBeUndefined();
    const newThreadId = states2.filter((s) => typeof s.sessionId === "string").at(-1)?.sessionId;
    expect(newThreadId).toBeTruthy();
    expect(stateStore.getThreadAccount(newThreadId!)).toBe(f.slotB.id);
  });

  test("per-turn OAuth usability guard blocks live client reuse on sole disabled / manual cooldown, and rejects explicit invalid ctx.accountId", async () => {
    // 1. Live connected sole account disabled between turn 1 and turn 2 -> recycles client & rejects turn 2!
    const f = await makeAccountFixture();
    await codexAccountsHandler.remove!(f.host, f.slotB.id, new AbortController().signal);
    await f.send("turn 1 ok", "t1");
    expect(f.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(1);

    await codexAccountsHandler.setEnabled!(f.host, f.slotA.id, false);
    await f.send("turn 2 blocked", "t2");
    expect(f.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(1);
    const t2End = f.events.find((e) => e.type === "turnEnded" && e.turnId === "t2");
    expect(t2End?.type === "turnEnded" && t2End.interrupted).toBe(true);

    // 2. Manual strategy: live connected account cooled down -> turn 2 recycles client & refuses to send!
    const m = await makeAccountFixture();
    m.store.setBalanceStrategy("manual");
    await m.send("manual t1", "mt1");
    m.store.markSlotLimited(m.slotA.id, Date.now() + 60_000, "rate limited", "gpt-test");
    await m.send("manual t2 blocked", "mt2");
    expect(m.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(1);
    const mt2End = m.events.find((e) => e.type === "turnEnded" && e.turnId === "mt2");
    expect(mt2End?.type === "turnEnded" && mt2End.interrupted).toBe(true);

    // 3. Explicit ctx.accountId pointing to disabled slot A while slot B is enabled ->
    // MUST error and NEVER auto-switch to slot B!
    const ex = await makeAccountFixture();
    ex.store.setBalanceStrategy("fill-first");
    ex.store.setEnabled(ex.slotA.id, false);
    const exEvents: KernelEvent[] = [];
    const exEmit = createSessionEmitter((e) => exEvents.push(e), () => {});
    const explicitSession = await plugin.createSession({
      instanceId: "inst-explicit-disabled",
      cwd: ex.dir,
      accountId: ex.slotA.id,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo: ex.host.hostInfo,
      host: ex.host,
      emit: exEmit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => explicitSession.dispose?.());

    await explicitSession.send({ id: "ex-1", text: "must fail" }, exEmit);
    expect(ex.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(0);
    const exEnd = exEvents.find((e) => e.type === "turnEnded" && e.turnId === "ex-1");
    expect(exEnd?.type === "turnEnded" && exEnd.interrupted).toBe(true);

    // 4. Manual multi-account setEnabled(active, false) while idle: MUST NOT auto-switch to slot B,
    // MUST recycle live client AND clear threadId; re-enabling slot A reconnects & re-opens thread cleanly!
    const man = await makeAccountFixture();
    man.store.setBalanceStrategy("manual");
    await man.send("turn on manual A", "man-1");
    expect((man.session as unknown as { threadId?: string | null }).threadId).toBeTruthy();

    await codexAccountsHandler.setEnabled!(man.host, man.slotA.id, false);
    await until(() => (man.session as unknown as { threadId?: string | null }).threadId === null);
    expect(man.events.some((e) => e.type === "accountSwitched")).toBe(false);
    expect((man.session as unknown as { client?: unknown }).client).toBeNull();

    // Next turn while slotA is disabled fails closed (never switches to slotB).
    await man.send("blocked on disabled manual A", "man-2");
    expect(
      man.readLogs().filter((l) => l.method === "turn/start" && l.codexHome === man.store.slotCodexHome(man.slotB.id)),
    ).toHaveLength(0);
    const man2End = man.events.find((e) => e.type === "turnEnded" && e.turnId === "man-2");
    expect(man2End?.type === "turnEnded" && man2End.interrupted).toBe(true);

    // Re-enable slotA -> reconnects and genuinely calls thread/resume or thread/start before turn/start!
    await codexAccountsHandler.setEnabled!(man.host, man.slotA.id, true);
    const opensBeforeReenable = man
      .readLogs()
      .filter((l) => l.method === "thread/start" || l.method === "thread/resume").length;
    await man.send("back on re-enabled A", "man-3");
    const opensAfterReenable = man
      .readLogs()
      .filter((l) => l.method === "thread/start" || l.method === "thread/resume").length;
    expect(opensAfterReenable).toBeGreaterThan(opensBeforeReenable);
    const man3End = man.events.find((e) => e.type === "turnEnded" && e.turnId === "man-3");
    expect(man3End?.type === "turnEnded" && man3End.interrupted).toBe(false);

    // 5. sendQueuedNow MUST NOT send turn/steer onto a disabled OAuth account's active client!
    const steer = await makeAccountFixture();
    steer.store.setBalanceStrategy("manual");
    const held = steer.send("HOLD_STREAM", "st-1");
    await until(() => steer.readLogs().some((l) => l.method === "turn/start"));
    await codexAccountsHandler.setEnabled!(steer.host, steer.slotA.id, false);
    const urgent = steer.session.send({ id: "st-2", text: "urgent while disabled", now: true }, steer.emit);
    await Promise.all([held, urgent]);
    expect(steer.readLogs().filter((l) => l.method === "turn/steer")).toHaveLength(0);
    const st2End = steer.events.find((e) => e.type === "turnEnded" && e.turnId === "st-2");
    expect(st2End?.type === "turnEnded" && st2End.interrupted).toBe(true);
  });

  test("redacts OAuth tokens and secrets in failure notices and persisted account state", async () => {
    const f = await makeAccountFixture();
    f.store.setBalanceStrategy("manual");
    const secretUrl = "https://auth.example.com/cb?access_token=oauthSecretToken9999&refresh_token=oauthRefresh8888";
    const secretBearer = "Bearer sk-proj-superSecretToken1234567890abcd";
    const secretEmail = "leaked.user@example.com";
    const leakBin = writeFakeExecutable(
      f.dir,
      "fake-codex-secret-leak",
      `import { createInterface } from "node:readline";
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  if (msg.method === "initialize") send({ id: msg.id, result: { userAgent: "mock" } });
  else if (msg.method === "model/list") send({ id: msg.id, result: { data: [{ id: "gpt-test", isDefault: true }] } });
  else if (msg.method === "thread/start") send({ id: msg.id, result: { thread: { id: "thr-leak" } } });
  else if (msg.method === "turn/start") {
    send({ id: msg.id, result: { turn: { id: "turn-leak" } } });
    send({
      method: "turn/completed",
      params: {
        threadId: "thr-leak",
        turn: {
          id: "turn-leak",
          status: "failed",
          error: { message: "401 Unauthorized invalid token ${secretBearer} url=${secretUrl} user=${secretEmail}" },
        },
      },
    });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );
    f.host.config = { ...f.host.config, binaryPath: leakBin };
    await f.send("trigger auth leak", "t-leak");

    const notices = f.events
      .filter((e): e is Extract<KernelEvent, { type: "itemUpserted" }> => e.type === "itemUpserted" && e.item.t === "notice")
      .map((e) => (e.item.t === "notice" ? e.item.text : ""));
    expect(notices.length).toBeGreaterThan(0);
    for (const text of notices) {
      expect(text).not.toContain("sk-proj-superSecretToken1234567890abcd");
      expect(text).not.toContain("oauthSecretToken9999");
      expect(text).not.toContain("oauthRefresh8888");
      expect(text).not.toContain("leaked.user@example.com");
      expect(text).toContain("[REDACTED]");
    }
    const persistedJson = readFileSync(join(f.host.pluginDataDir, "accounts.json"), "utf8");
    expect(persistedJson).not.toContain("sk-proj-superSecretToken1234567890abcd");
    expect(persistedJson).not.toContain("oauthSecretToken9999");
    expect(persistedJson).not.toContain("oauthRefresh8888");
    expect(persistedJson).not.toContain("leaked.user@example.com");
  });
});

describe("Codex 0.180.0 regressions & edge cases (AC4-3)", () => {
  async function createCustomFixture(
    scriptBody: string,
    opts?: {
      sessionOpts?: Partial<KernelSessionContext>;
      hostOverrides?: Partial<KernelHostContext>;
      configToml?: string;
    },
  ) {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-ac4-"));
    const codexHome = join(dir, "codex-home");
    mkdirSync(codexHome, { recursive: true });
    if (opts?.configToml) {
      writeFileSync(join(codexHome, "config.toml"), opts.configToml, "utf8");
    }
    const logPath = join(dir, "rpc.jsonl");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "codex-custom",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
const log = (entry) => appendFileSync(logPath, JSON.stringify(entry) + "\\n");
log({ argv: process.argv.slice(2), codexHome: process.env.CODEX_HOME });
let tid = "thr-1";
let turnSeq = 0;
const event = (method, params) => send({ method, params: { threadId: tid, ...params } });
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  log(msg);
  const { id, method, params = {} } = msg;
  const ok = (result = {}) => send({ id, result });
  const fail = (code, message) => send({ id, error: { code, message } });
  ${scriptBody}
  if (method === "initialize") ok({ userAgent: "codex-0.180-mock" });
  else if (method === "model/list") ok({ data: [{ model: "gpt-5.5", isDefault: true, defaultReasoningEffort: "high", supportedReasoningEfforts: [{ reasoningEffort: "low" }, { reasoningEffort: "high" }], serviceTiers: [{ id: "priority", name: "Fast" }], additionalSpeedTiers: ["fast"] }] });
  else if (method === "thread/start" || method === "thread/resume") { tid = params.threadId ?? "thr-1"; ok({ thread: { id: tid } }); }
  else if (method === "turn/start") {
    const turnId = "srv-" + (++turnSeq);
    ok({ turn: { id: turnId } });
    event("turn/started", { turn: { id: turnId } });
    event("turn/completed", { turn: { id: turnId, status: "completed" } });
  } else if (method === "turn/interrupt") {
    ok({});
    event("turn/completed", { turn: { id: params.turnId, status: "interrupted" } });
  } else if (method && id !== undefined) {
    fail(-32601, "Unknown method " + method);
  }
}
`,
    );
    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host: KernelHostContext = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "zh",
      config: { binaryPath: bin },
      secrets: {},
      proxyEnv: {},
      env: { ...process.env, CODEX_HOME: codexHome },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      onConfigUpdated() { return () => {}; },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
      async promptInput() { return null; },
      async downloadAsset(o) { return { path: o.destPath }; },
      async forwardLoopback(p) { return { localPort: p, id: "lb" }; },
      async closeLoopback() {},
      async readLocalCredentials() { return null; },
      async mcpCall() { return null; },
      storeNote() {},
      async readStoreChain() { return { chain: [] }; },
      async getSecret() { return null; },
      async setSecret() {},
      async deleteSecret() {},
      ...opts?.hostOverrides,
    };
    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (e) => events.push(e),
      (s) => states.push(s),
    );
    const session = await plugin.createSession({
      instanceId: "ac4-inst",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
      ...opts?.sessionOpts,
    });
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });
    const frames = (method?: string) =>
      readFileSync(logPath, "utf8")
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as Record<string, any>)
        .filter((m) => !method || m.method === method);
    return { dir, codexHome, host, session, emit, events, states, frames };
  }

  test("async question cards queue FIFO inside one outer turn, dedupe prompts/replays, handle double-click & skip, and emit single aggregated TurnUsage ledger entry", async () => {
    const f = await createCustomFixture(`
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          // Two distinct async question items + one exact replay of item aq-1 (must be deduped).
          const item1 = {
            id: "aq-1",
            type: "agentMessage",
            text: "Need choices",
            delivery: "async",
            questions: [
              { title: "Pick target", options: ["Web", "Mobile"] },
              { title: "Pick target", options: null },
            ],
          };
          event("item/completed", { turnId, item: item1 });
          event("item/completed", { turnId, item: item1 });
          event("item/completed", {
            turnId,
            item: {
              id: "aq-2",
              type: "agentMessage",
              text: "Second batch",
              delivery: "async",
              questions: [{ title: "Confirm env", options: [{ label: "Prod" }, { label: "Staging" }] }],
            },
          });
          event("thread/tokenUsage/updated", {
            turnId,
            tokenUsage: {
              modelContextWindow: 200000,
              last: { inputTokens: 100, cachedInputTokens: 20, outputTokens: 30, totalTokens: 130 },
              total: { inputTokens: 100, cachedInputTokens: 20, outputTokens: 30, totalTokens: 130 },
            },
          });
        } else if (turnSeq === 2) {
          event("thread/tokenUsage/updated", {
            turnId,
            tokenUsage: {
              modelContextWindow: 200000,
              last: { inputTokens: 150, cachedInputTokens: 30, outputTokens: 40, totalTokens: 190 },
              total: { inputTokens: 250, cachedInputTokens: 50, outputTokens: 70, totalTokens: 320 },
            },
          });
          event("item/completed", { turnId, item: { id: "m-2", type: "agentMessage", text: "Subturn 2 done" } });
        } else if (turnSeq === 3) {
          event("thread/tokenUsage/updated", {
            turnId,
            tokenUsage: {
              modelContextWindow: 200000,
              last: { inputTokens: 200, cachedInputTokens: 50, outputTokens: 60, totalTokens: 260 },
              total: { inputTokens: 450, cachedInputTokens: 100, outputTokens: 130, totalTokens: 580 },
            },
          });
          event("item/completed", { turnId, item: { id: "m-3", type: "agentMessage", text: "All done" } });
        } else {
          // Turn 2 (skip test): emits two queued async cards; skipping first cancels remaining.
          event("item/completed", {
            turnId,
            item: {
              id: "aq-skip-1",
              type: "agentMessage",
              text: "Skip me",
              delivery: "async",
              questions: [{ title: "Q1", options: ["A"] }],
            },
          });
          event("item/completed", {
            turnId,
            item: {
              id: "aq-skip-2",
              type: "agentMessage",
              text: "Never shown",
              delivery: "async",
              questions: [{ title: "Q2", options: ["B"] }],
            },
          });
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);

    const turnPromise = f.session.send({ id: "t-async", text: "start task" }, f.emit);

    // Wait for first async question card (duplicate prompt deduplicated to "Pick target" + "Pick target (2)").
    await until(() =>
      f.events.some((e) => e.type === "interactionRequested" && e.request.type === "question"),
    );
    const req1 = f.events.find(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )!;
    expect(req1.request.type).toBe("question");
    if (req1.request.type === "question") {
      expect(req1.request.questions.map((q) => q.prompt)).toEqual(["Pick target", "Pick target (2)"]);
      expect(req1.request.questions[1]!.allowOther).toBe(true);
    }
    // Double-click answer idempotency: second call is a safe no-op.
    await f.session.answer!(req1.request.id, { type: "question", picks: [["Web"], ["Custom note"]] });
    await f.session.answer!(req1.request.id, { type: "question", picks: [["Mobile"], ["Late click"]] });

    // Wait for second FIFO async question card inside the SAME outer turn.
    await until(
      () => f.events.filter((e) => e.type === "interactionRequested").length === 2,
    );
    const req2 = f.events.filter(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )[1]!;
    await f.session.answer!(req2.request.id, { type: "question", picks: [["Staging"]] });
    await turnPromise;

    // Single outer turnEnded with exact aggregated token sum across all 3 sub-turns!
    const endedList = f.events.filter((e) => e.type === "turnEnded" && e.turnId === "t-async");
    expect(endedList).toHaveLength(1);
    const ended = endedList[0]!;
    expect(ended.type === "turnEnded" && ended.interrupted).toBe(false);
    expect(ended.type === "turnEnded" ? ended.usage : undefined).toEqual({
      inputTokens: 350, // total 450 - cached 100
      cacheReadTokens: 100,
      outputTokens: 130,
      model: "gpt-5.5",
    });

    const turnStarts = f.frames("turn/start");
    expect(turnStarts.map((t) => t.params.clientUserMessageId)).toEqual([
      "t-async",
      "t-async:asyncq:1",
      "t-async:asyncq:2",
    ]);
    expect(turnStarts[1].params.input[0].text).toContain("Web");
    expect(turnStarts[1].params.input[0].text).toContain("Custom note");
    expect(turnStarts[2].params.input[0].text).toContain("Staging");

    // Skipping the first async card cancels the queue cleanly and ends the outer turn once.
    const skipPromise = f.session.send({ id: "t-skip", text: "ask again" }, f.emit);
    await until(
      () => f.events.filter((e) => e.type === "interactionRequested").length === 3,
    );
    const reqSkip = f.events.filter(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )[2]!;
    await f.session.answer!(reqSkip.request.id, { type: "question", picks: [], skipped: true });
    await skipPromise;
    expect(f.events.filter((e) => e.type === "interactionRequested")).toHaveLength(3);
    expect(f.events.filter((e) => e.type === "turnEnded" && e.turnId === "t-skip")).toHaveLength(1);

    // Synthetic async question AgentMessages must not emit duplicate assistant text bubbles
    // alongside the interactive question card and the model's normal final_answer.
    const completedTexts = f.events.filter(
      (e): e is Extract<KernelEvent, { type: "itemCompleted" }> =>
        e.type === "itemCompleted" && e.item?.t === "text",
    );
    expect(completedTexts.map((e) => e.id)).not.toContain("aq-1");
    expect(completedTexts.map((e) => e.id)).not.toContain("aq-2");
    expect(completedTexts.map((e) => e.id)).toContain("m-2");
    expect(completedTexts.map((e) => e.id)).toContain("m-3");
  });

  test("async question AgentMessage removes pre-started placeholder while keeping final_answer and send_message_to_user_async", async () => {
    const f = await createCustomFixture(`
      if (method === "turn/start") {
        const turnId = "srv-dup-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        // 1. Async notice without questions (send_message_to_user_async) must render as text.
        event("item/completed", {
          turnId,
          item: {
            id: "async-notice",
            type: "agentMessage",
            text: "Heads up: still working",
            delivery: "async",
          },
        });
        // 2. Async question with prior item/started must be removed and shown only via question card.
        event("item/started", {
          turnId,
          item: { id: "call-q1", type: "agentMessage" },
        });
        event("item/completed", {
          turnId,
          item: {
            id: "call-q1",
            type: "agentMessage",
            text: "What task should I take over?",
            phase: "final_answer",
            delivery: "async",
            questions: [{ title: "What task should I take over?", options: null }],
          },
        });
        // 3. Normal final_answer from the model must render once.
        event("item/completed", {
          turnId,
          item: {
            id: "msg-final",
            type: "agentMessage",
            text: "What task should I take over?",
            phase: "final_answer",
          },
        });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);

    const p = f.session.send({ id: "t-dup", text: "ask me" }, f.emit);
    await until(() =>
      f.events.some((e) => e.type === "interactionRequested" && e.request.type === "question"),
    );
    const req = f.events.find(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )!;
    await f.session.answer!(req.request.id, { type: "question", picks: [], skipped: true });
    await p;

    const textIds = f.events
      .filter((e): e is Extract<KernelEvent, { type: "itemCompleted" }> => e.type === "itemCompleted" && e.item?.t === "text")
      .map((e) => e.id);
    expect(textIds).toEqual(["async-notice", "msg-final"]);
    expect(f.events.some((e) => e.type === "itemRemoved" && e.id === "call-q1")).toBe(true);
  });

  test("default_mode_request_user_input respects explicit disable in config.toml and extraArgs", async () => {
    const disabledByToml = await createCustomFixture("", {
      configToml: "[features]\ndefault_mode_request_user_input = false\n",
    });
    await disabledByToml.session.send({ id: "t1", text: "hi" }, disabledByToml.emit);
    const tomlSpawn = disabledByToml.frames()[0]!;
    expect(tomlSpawn.argv).not.toContain("features.default_mode_request_user_input=true");
    expect(disabledByToml.frames("thread/start")[0]?.params?.config).toBeUndefined();

    const disabledByExtra2 = await createCustomFixture("");
    disabledByExtra2.host.config = {
      binaryPath: disabledByExtra2.host.config.binaryPath,
      extraArgs: "--disable default_mode_request_user_input",
    };
    await disabledByExtra2.session.send({ id: "t2", text: "hi" }, disabledByExtra2.emit);
    expect(disabledByExtra2.frames()[0]!.argv).not.toContain(
      "features.default_mode_request_user_input=true",
    );
    expect(disabledByExtra2.frames("thread/start")[0]?.params?.config).toBeUndefined();
  });

  test("requiredHumanApproval / humanCommand never auto-approves under bypassPermissions and never offers acceptForSession", async () => {
    const f = await createCustomFixture(
      `
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        send({
          id: 5001,
          method: "item/commandExecution/requestApproval",
          params: {
            threadId: tid,
            turnId,
            itemId: "hc-1",
            command: "rm -rf /important",
            kind: "humanCommand",
            availableDecisions: ["accept", "acceptForSession", "decline"],
          },
        });
        continue;
      }
      if (!method && id === 5001) {
        event("turn/completed", { turn: { id: "srv-1", status: "completed" } });
        continue;
      }
      `,
      { sessionOpts: { settings: { mode: "agent", permission: "bypassPermissions" }, approvesAll: true } },
    );

    const pending = f.session.send({ id: "t-hc", text: "danger" }, f.emit);
    await until(() => f.events.some((e) => e.type === "interactionRequested"));
    const req = f.events.find(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )!;
    expect(req.request.type).toBe("approval");
    if (req.request.type === "approval") {
      expect(req.request.alwaysAllowLabel).toBeUndefined();
    }
    await f.session.answer!(req.request.id, { type: "approval", decision: "allowOnce" });
    await pending;
    expect(f.frames().find((m) => m.id === 5001 && !m.method)?.result).toEqual({
      decision: "accept",
    });
  });

  test("syncThreadRules deduplicates Windows \\\\?\\ and case-folded instructionSources (AGENTS.md), falls back on inject_items failure without premature fingerprint, and preserves turn.notes", async () => {
    const f = await createCustomFixture(`
      if (method === "thread/start") {
        tid = "thr-rules";
        const winStyleAgents =
          process.platform === "win32"
            ? "\\\\\\\\?\\\\" + process.cwd().toUpperCase() + "\\\\AGENTS.MD"
            : "\\\\\\\\?\\\\" + process.cwd() + "/AGENTS.md";
        ok({ thread: { id: tid }, instructionSources: [winStyleAgents] });
        continue;
      }
      if (method === "thread/inject_items") {
        fail(-32000, "inject temporarily unavailable");
        continue;
      }
    `);
    const agentsPath = join(f.dir, "AGENTS.md");
    const claudePath = join(f.dir, "CLAUDE.md");
    writeFileSync(agentsPath, "Agents rule body", "utf8");
    writeFileSync(claudePath, "Claude rule body", "utf8");

    // Recreate session with brief referencing both AGENTS.md and CLAUDE.md inside cwd.
    const events2: KernelEvent[] = [];
    const emit2 = createSessionEmitter((e) => events2.push(e), () => {});
    const sess = await plugin.createSession({
      instanceId: "rules-inst",
      cwd: f.dir,
      settings: {},
      brief: {
        files: [
          { path: agentsPath, type: "the project's, kept in its repository", text: "Agents rule body" },
          { path: claudePath, type: "the project's, kept in its repository", text: "Claude rule body" },
        ],
        skills: [],
      },
      mcpServers: [],
      sdkServers: [],
      hostInfo: f.host.hostInfo,
      host: f.host,
      emit: emit2,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    });
    cleanup.push(async () => sess.dispose?.());

    await sess.send({ id: "t-rules", text: "do work", notes: ["Original user note"] }, emit2);

    const injectCalls = f.frames("thread/inject_items");
    expect(injectCalls).toHaveLength(1);
    const injectedText = String(injectCalls[0]?.params?.items?.[0]?.content?.[0]?.text ?? "");
    // AGENTS.md was already in instructionSources (despite \\?\ + UPPERCASE) -> NOT re-injected!
    expect(injectedText).not.toContain("Agents rule body");
    expect(injectedText).toContain("Claude rule body");

    // Because thread/inject_items failed, CLAUDE.md fell back into turn/start prompt while keeping turn.notes.
    const turnInput = (f.frames("turn/start")[0]?.params?.input as Array<{ text?: string }>)
      .map((x) => x.text ?? "")
      .join("\n");
    expect(turnInput).toContain("Claude rule body");
    expect(turnInput).toContain("Original user note");
    expect(turnInput).not.toContain("Agents rule body");

    // Fingerprint persisted ONLY after turn/start succeeded.
    const fpFile = join(f.dir, "rules", "thr-rules");
    expect(readFileSync(fpFile, "utf8").trim()).toMatch(/^[0-9a-f]{64}$/);
  });

  test("context window rejection preserves features.default_mode_request_user_input, stops unsubscribe loop, and rolls back UI on unsubscribe failure", async () => {
    const f = await createCustomFixture(
      `
      if (method === "thread/start") {
        if (params.config && params.config.model_context_window !== undefined) {
          fail(-32602, "invalid config key: model_context_window is not supported");
          continue;
        }
        tid = "thr-ctx";
        ok({ thread: { id: tid } });
        continue;
      }
      if (method === "thread/unsubscribe") {
        fail(-32601, "thread/unsubscribe unsupported");
        continue;
      }
      `,
      { sessionOpts: { autocompact: 872_000 } },
    );

    await f.session.send({ id: "t1", text: "first" }, f.emit);
    const starts = f.frames("thread/start");
    expect(starts).toHaveLength(2);
    expect(starts[0].params.config).toEqual({
      model_context_window: 872_000,
      "features.default_mode_request_user_input": true,
    });
    // Preserves features.default_mode_request_user_input when dropping ONLY model_context_window!
    expect(starts[1].params.config).toEqual({
      "features.default_mode_request_user_input": true,
    });
    const lastCtxState = f.states.filter((s) => s.contextSize).at(-1);
    expect(lastCtxState?.contextSize?.selected).toBe("default");
    expect(lastCtxState?.contextWindow).toBe(272_000);

    // Subsequent turn does NOT enter a thread/unsubscribe reload loop.
    await f.session.select!("context", "1000000");
    await f.session.send({ id: "t2", text: "second" }, f.emit);
    expect(f.frames("thread/unsubscribe")).toHaveLength(0);

    // Separate session where thread/start succeeds with 872k, then thread/unsubscribe fails on switch -> UI rolls back.
    const f2 = await createCustomFixture(
      `
      if (method === "thread/unsubscribe") {
        fail(-32601, "unsubscribe not supported");
        continue;
      }
      `,
      { sessionOpts: { autocompact: 872_000 } },
    );
    await f2.session.send({ id: "u1", text: "ok" }, f2.emit);
    await f2.session.select!("context", "1000000");
    await f2.session.send({ id: "u2", text: "switch" }, f2.emit);
    expect(f2.frames("thread/unsubscribe")).toHaveLength(1);
    expect(f2.states.at(-1)?.contextSize?.selected).toBe("872000");
    expect(f2.states.at(-1)?.contextWindow).toBe(872_000);
    expect(f2.events.some((e) => e.type === "itemUpserted" && e.item.t === "notice" && e.item.kind === "warning")).toBe(true);
  });

  test("cancel() covers turn/start, review/start, thread/compact/start, and early cancel settles with zero 8s stall", async () => {
    // Keep default 8,000ms cancelGraceMs to prove early cancel does NOT arm the 8s timer!
    setCodexSessionTimingsForTest({ cancelGraceMs: 8_000 });
    const f = await createCustomFixture(`
      if (method === "thread/start") {
        await new Promise((r) => setTimeout(r, 120));
        tid = "thr-cancel";
        ok({ thread: { id: tid } });
        continue;
      }
      if (method === "review/start") {
        const turnId = "rev-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        continue;
      }
      if (method === "thread/compact/start") {
        // Real 0.180.0 ThreadCompactStartResponse is empty {}; turn/started arrives asynchronously later!
        const turnId = "cmp-" + (++turnSeq);
        ok({});
        setTimeout(() => {
          event("turn/started", { turn: { id: turnId } });
        }, 60);
        continue;
      }
    `);

    // 1. Early cancel during thread/start (before turn/start RPC) -> zero 8s stall!
    const t0 = Date.now();
    const earlyTurn = f.session.send({ id: "early", text: "hello" }, f.emit);
    await until(() => f.frames("thread/start").length === 1);
    await f.session.cancel!();
    await earlyTurn;
    await f.session.send({ id: "after-early", text: "fast" }, f.emit);
    expect(Date.now() - t0).toBeLessThan(2_500);
    expect(f.frames("turn/start")).toHaveLength(1);

    // 2. Cancel in-flight /review -> sends turn/interrupt for review turn.
    const revTurn = f.session.send({ id: "rev-1", text: "/review" }, f.emit);
    await until(() => f.frames("review/start").length === 1);
    await Bun.sleep(20);
    await f.session.cancel!();
    await revTurn;
    await until(() =>
      f.frames("turn/interrupt").some((m) => String(m.params?.turnId).startsWith("rev-")),
    );

    // 3. Cancel /compact after {} response BEFORE delayed turn/started arrives ->
    // immediately sends turn/interrupt on late turn/started without waiting 8s!
    const cmpStart = Date.now();
    const cmpTurn = f.session.send({ id: "cmp-1", text: "/compact" }, f.emit);
    await until(() => f.frames("thread/compact/start").length === 1);
    await Bun.sleep(10);
    await f.session.cancel!();
    await cmpTurn;
    await until(() =>
      f.frames("turn/interrupt").some((m) => String(m.params?.turnId).startsWith("cmp-")),
    );
    await f.session.send({ id: "after-cmp", text: "after compact cancel" }, f.emit);
    expect(Date.now() - cmpStart).toBeLessThan(2_500);
  });

  test("legacy rewind counts multi-subturn server turns & preserves state when unsupported; paginated rewind rebuilds cursors, consumes itemsHistoryCursor, and deduplicates overlapping history rows; live select() syncs thread/turn settings", async () => {
    const legacy = await createCustomFixture(`
      if (method === "thread/rollback") {
        fail(-32601, "thread/rollback not supported in 0.180");
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("thread/tokenUsage/updated", {
          turnId,
          tokenUsage: { modelContextWindow: 100000, last: { totalTokens: 500 } },
        });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);
    await legacy.session.send({ id: "l1", text: "first" }, legacy.emit);
    expect(await legacy.session.rewind!({ itemId: "l1", index: 0, turns: 1 })).toBe(false);
    // State preserved: contextUsed remains 500, canFork stays true, and second call short-circuits.
    expect((await legacy.session.contextUsage!())?.totalTokens).toBe(500);
    expect(await legacy.session.rewind!({ itemId: "l1", index: 0, turns: 1 })).toBe(false);
    expect(legacy.frames("thread/rollback")).toHaveLength(1);

    // Legacy multi-subturn rewind: 1 outer host turn with 2 server turns (main + async question continuation)
    // must send numTurns: 2 to thread/rollback!
    let multiSessionRef: KernelSession | null = null;
    const legacyMulti = await createCustomFixture(`
      if (method === "thread/rollback") { ok({}); continue; }
      if (method === "turn/start") {
        const turnId = "legacy-srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          event("item/completed", {
            turnId,
            item: {
              id: "aq-leg-1",
              type: "agentMessage",
              text: "Pick?",
              delivery: "async",
              questions: [{ id: "q1", header: "Choice", question: "Pick one", options: [{ label: "Alpha", description: "A" }] }],
            },
          });
        } else {
          event("item/completed", { turnId, item: { id: "msg-leg-2", type: "agentMessage", text: "done" } });
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);
    multiSessionRef = legacyMulti.session;
    const origMultiEmit = legacyMulti.emit.interactionRequested.bind(legacyMulti.emit);
    legacyMulti.emit.interactionRequested = (req) => {
      origMultiEmit(req);
      if (req.type === "question") {
        void multiSessionRef?.answer?.(req.id, { type: "question", picks: [["Alpha"]] });
      }
    };
    await legacyMulti.session.send({ id: "lm-1", text: "multi subturn" }, legacyMulti.emit);
    expect(legacyMulti.frames("turn/start")).toHaveLength(2);
    expect(await legacyMulti.session.rewind!({ itemId: "lm-1", index: 0, turns: 1 })).toBe(true);
    expect(legacyMulti.frames("thread/rollback")[0]?.params).toEqual({
      threadId: "thr-1",
      numTurns: 2,
    });

    // Paginated rewind + itemsHistoryCursor consumption + zero duplicate prepended rows + live select().
    const live = await createCustomFixture(`
      if (method === "thread/start") {
        tid = "thr-live";
        ok({ thread: { id: tid, historyMode: "paginated" } });
        continue;
      }
      if (method === "thread/settings/update") { ok({}); continue; }
      if (method === "turn/settings/update") {
        ok({ status: "targetUnavailable" });
        continue;
      }
      if (method === "thread/revert") {
        // Real Codex 0.180.0 ThreadRevertResponse always returns turns: [] and backwards cursors.
        ok({
          thread: { id: tid, turns: [] },
          turnsBackwardsCursor: null,
          itemsBackwardsCursor: "items-prev",
        });
        continue;
      }
      if (method === "thread/items/list") {
        // Inclusive boundary returns already-shown p1 AND assistant a1, plus genuinely older turn old-0 + old-a0
        // carrying Unix millisecond timestamps (startedAtMs / completedAtMs).
        ok({
          data: [
            {
              turnId: "srv-1",
              startedAtMs: 1700000010000,
              completedAtMs: 1700000015000,
              item: { id: "a1", type: "agentMessage", text: "assistant reply 1" },
            },
            {
              turnId: "srv-1",
              startedAtMs: 1700000010000,
              completedAtMs: 1700000015000,
              item: { id: "p1", type: "userMessage", content: [{ type: "text", text: "turn 1" }] },
            },
            {
              turnId: "srv-0",
              startedAtMs: 1699999000000,
              completedAtMs: 1699999005000,
              item: { id: "old-a0", type: "agentMessage", text: "older assistant 0" },
            },
            {
              turnId: "srv-0",
              startedAtMs: 1699999000000,
              completedAtMs: 1699999005000,
              item: { id: "old-0", type: "userMessage", content: [{ type: "text", text: "older turn 0" }] },
            },
          ],
          nextCursor: null,
        });
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (params.input?.[0]?.text === "HOLD") continue;
        if (turnSeq === 1) {
          event("item/started", { turnId, item: { id: "a1", type: "agentMessage", text: "" } });
          event("item/completed", { turnId, item: { id: "a1", type: "agentMessage", text: "assistant reply 1" } });
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);
    await live.session.send({ id: "p1", text: "turn 1" }, live.emit);
    // Idle select sends thread/settings/update with explicit null to clear serviceTier.
    await live.session.select!("fast", "fast");
    await live.session.select!("fast", "standard");
    const idleUpdates = live.frames("thread/settings/update");
    expect(idleUpdates.some((u) => u.params.serviceTier === "priority")).toBe(true);
    expect(idleUpdates.some((u) => u.params.serviceTier === null)).toBe(true);

    // Running select sends turn/settings/update; targetUnavailable is handled cleanly and next turn uses new effort.
    const held = live.session.send({ id: "p2", text: "HOLD" }, live.emit);
    await until(() => live.frames("turn/start").length === 2);
    await Bun.sleep(20);
    await live.session.select!("effort", "low");
    expect(live.frames("turn/settings/update")[0]?.params).toMatchObject({
      threadId: "thr-live",
      effort: "low",
    });
    await live.session.cancel!();
    await held;

    // Paginated rewind rejects stale lastSeen ("p1" while latest is "p2") and updates dual cursors on valid rewind.
    expect(await live.session.rewind!({ itemId: "p1", index: 0, turns: 1, lastSeen: "p1" })).toBe(
      false,
    );
    await live.session.send({ id: "p3", text: "turn 3" }, live.emit);
    expect(live.frames("turn/start").at(-1)?.params?.effort).toBe("low");
    expect(await live.session.rewind!({ itemId: "p3", index: 1, turns: 1 })).toBe(true);
    // Real ThreadRevertResponse returns turns: [] -> zero duplicate historyPrepended rows emitted during revert!
    const prependedBeforeLoadEarlier = live.events.filter((e) => e.type === "historyPrepended");
    expect(prependedBeforeLoadEarlier).toHaveLength(0);
    // hasEarlierHistory is true because itemsBackwardsCursor="items-prev" is populated even with turnsBackwardsCursor=null.
    expect(live.states.at(-1)?.hasEarlierHistory).toBe(true);

    // loadEarlier() consumes itemsHistoryCursor via thread/items/list and prepends ONLY old-0 & old-a0
    // (dedupes BOTH already-shown user row p1 AND assistant row a1, and preserves ms timestamps)!
    await live.session.loadEarlier!();
    expect(live.frames("thread/items/list")).toHaveLength(1);
    expect(live.frames("thread/items/list")[0]?.params).toMatchObject({
      threadId: "thr-live",
      cursor: "items-prev",
      sortDirection: "desc",
    });
    const prependedAfter = live.events.filter(
      (e): e is Extract<KernelEvent, { type: "historyPrepended" }> => e.type === "historyPrepended",
    );
    expect(prependedAfter).toHaveLength(1);
    const prependedIds = prependedAfter[0]!.items.map((r) => r.id);
    expect(prependedIds).toEqual(["old-0", "old-a0"]);
    const oldUserRow = prependedAfter[0]!.items[0]!.item;
    expect(oldUserRow.t).toBe("user");
    if (oldUserRow.t === "user") {
      expect(oldUserRow.at).toBe(1699999000000);
      expect(oldUserRow.finishedAt).toBe(1699999005000);
    }
    expect(
      live.states.filter((s) => "hasEarlierHistory" in s).at(-1)?.hasEarlierHistory,
    ).toBe(false);
  });

  test("0.180.0 notifications: split reasoning buffers, moderation no-replay, model/rerouted billing + cacheWriteInputTokens, idle warnings, thread/reverted vs closed, and chatgptAuthTokens/refresh guard", async () => {
    const f = await createCustomFixture(`
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          event("model/rerouted", { turnId, toModel: "gpt-5.5-rerouted" });
          event("item/started", { turnId, item: { id: "r1", type: "reasoning" } });
          event("item/reasoning/summaryPartAdded", { turnId, itemId: "r1", summaryIndex: 0 });
          event("item/reasoning/summaryTextDelta", { turnId, itemId: "r1", summaryIndex: 0, delta: "SumA" });
          event("item/reasoning/summaryPartAdded", { turnId, itemId: "r1", summaryIndex: 1 });
          event("item/reasoning/summaryTextDelta", { turnId, itemId: "r1", summaryIndex: 1, delta: "SumB" });
          event("item/reasoning/textDelta", { turnId, itemId: "r1", contentIndex: 0, delta: "RawC" });
          event("item/completed", { turnId, item: { id: "r1", type: "reasoning" } });
          event("item/completed", {
            turnId,
            item: {
              id: "mod-1",
              type: "agentMessage",
              text: "SECRET_BLOCKED_TEXT_NEVER_SHOW",
              moderation: { display: { mode: "block", reason: { kind: "cyber", trustedAccess: true } } },
            },
          });
          event("autoApprovalReview/strictReviewRequired", { turnId, reason: "Needs human check" });
          event("hook/completed", { turnId, run: { status: "failed", statusMessage: "Pre-hook failed" } });
          event("thread/tokenUsage/updated", {
            turnId,
            tokenUsage: {
              modelContextWindow: 200000,
              last: { inputTokens: 300, cachedInputTokens: 50, cacheWriteInputTokens: 40, outputTokens: 20, totalTokens: 320 },
              total: { inputTokens: 300, cachedInputTokens: 50, cacheWriteInputTokens: 40, outputTokens: 20, totalTokens: 320 },
            },
          });
          event("turn/completed", { turn: { id: turnId, status: "completed" } });
          // Idle notifications + idle chatgptAuthTokens/refresh after turn completes!
          setTimeout(() => {
            event("warning", { message: "Idle warning from 0.180" });
            event("thread/reverted", { threadId: tid, turnsBackwardsCursor: "rev-cur" });
            send({ id: 9101, method: "account/chatgptAuthTokens/refresh", params: { previousAccountId: "acct-ok" } });
            send({ id: 9102, method: "account/chatgptAuthTokens/refresh", params: { previousAccountId: "acct-wrong" } });
            send({ id: 9103, method: "attestation/generate", params: {} });
          }, 25);
        } else {
          event("turn/completed", { turn: { id: turnId, status: "completed" } });
        }
        continue;
      }
    `);

    // Write valid OAuth auth.json into codexHome so idle refresh succeeds for acct-ok and rejects acct-wrong.
    writeFileSync(
      join(f.codexHome, "auth.json"),
      JSON.stringify({
        tokens: { access_token: "at-valid-token", account_id: "acct-ok" },
      }),
      "utf8",
    );

    await f.session.send({ id: "n1", text: "go" }, f.emit);
    await until(() => f.frames().some((m) => m.id === 9103 && !m.method));

    // Split reasoning buffer preserved all summary + content parts in order.
    const thinkDone = f.events.find(
      (e) => e.type === "itemCompleted" && e.id === "r1" && e.item?.t === "thinking",
    );
    expect(thinkDone && thinkDone.type === "itemCompleted" && thinkDone.item?.t === "thinking" ? thinkDone.item.text : "").toBe(
      "SumA\n\nSumB\n\nRawC",
    );

    // Blocked moderation item removed and NEVER leaked original text.
    expect(f.events.some((e) => e.type === "itemRemoved" && e.id === "mod-1")).toBe(true);
    expect(JSON.stringify(f.events)).not.toContain("SECRET_BLOCKED_TEXT_NEVER_SHOW");
    expect(
      f.events.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.item.t === "notice" &&
          e.item.text.includes("cybersecurity policy"),
      ),
    ).toBe(true);

    // model/rerouted billed to rerouted model, cacheWriteInputTokens -> cacheCreationTokens, fallbackModel cleared!
    const end1 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "n1");
    expect(end1 && end1.type === "turnEnded" ? end1.usage : undefined).toEqual({
      inputTokens: 250,
      cacheReadTokens: 50,
      cacheCreationTokens: 40,
      outputTokens: 20,
      model: "gpt-5.5-rerouted",
    });
    expect(f.states.filter((s) => "fallbackModel" in s).map((s) => s.fallbackModel)).toEqual([
      "gpt-5.5-rerouted",
      null,
    ]);

    // Idle warning, strictReviewRequired, and hook failure notices surfaced.
    const noticeTexts = f.events
      .filter((e): e is Extract<KernelEvent, { type: "itemUpserted" }> => e.type === "itemUpserted" && e.item.t === "notice")
      .map((e) => (e.item.t === "notice" ? e.item.text : ""));
    expect(noticeTexts.some((t) => t.includes("Idle warning from 0.180"))).toBe(true);
    expect(noticeTexts.some((t) => t.includes("Needs human check"))).toBe(true);
    expect(noticeTexts.some((t) => t.includes("Pre-hook failed"))).toBe(true);

    // Idle chatgptAuthTokens/refresh: matching account succeeded, mismatched rejected (-32602), attestation rejected (-32601).
    expect(f.frames().find((m) => m.id === 9101 && !m.method)?.result).toEqual({
      accessToken: "at-valid-token",
      chatgptAccountId: "acct-ok",
      chatgptPlanType: null,
    });
    expect(f.frames().find((m) => m.id === 9102 && !m.method)?.error?.code).toBe(-32602);
    expect(f.frames().find((m) => m.id === 9103 && !m.method)?.error?.code).toBe(-32601);

    // thread/reverted kept threadId intact (no new thread/start on turn 2!).
    await f.session.send({ id: "n2", text: "after revert" }, f.emit);
    expect(f.frames("thread/start")).toHaveLength(1);
  });

  test("gateway switch A -> B blocks sendQueuedNow steering on A and refuses thread/resume after release() or rebuild", async () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-gw-steer-"));
    const logPath = join(dir, "gw-steer.jsonl");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-gw-steer",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const argv = process.argv.slice(2);
const baseUrlArg = argv.find((a) => a.includes("model_providers.baocode_custom.base_url=")) ?? "";
const baseUrl = baseUrlArg.split("=").slice(1).join("=").replace(/^"|"$/g, "");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let tid = null;
let seq = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logPath, JSON.stringify({ baseUrl, pid: process.pid, method: msg.method, params: msg.params }) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [{ id: "gpt-gw", isDefault: true }] } });
  } else if (msg.method === "config/read") {
    send({
      id: msg.id,
      result: {
        config: {
          model_provider: "baocode_custom",
          model_providers: {
            baocode_custom: { base_url: baseUrl, env_key: "BAOCODE_CODEX_API_KEY", requires_openai_auth: false },
          },
        },
      },
    });
  } else if (msg.method === "thread/start") {
    tid = "thr-" + (++seq) + "-" + process.pid;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "thread/resume") {
    tid = msg.params.threadId;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "turn/start") {
    const turnId = "turn-" + (++seq);
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
    const txt = msg.params?.input?.[0]?.text ?? "";
    if (txt === "HOLD_A") continue;
    send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
  } else if (msg.method === "turn/interrupt") {
    send({ id: msg.id, result: {} });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const listeners = new Set<
      (u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void
    >();
    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-a.local/v1" },
      secrets: { apiKey: "sk-gw-a-1111" },
      proxyEnv: {},
      env: { ...process.env },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      onConfigUpdated(cb: (u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void) {
        listeners.add(cb);
        return () => listeners.delete(cb);
      },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const session = await plugin.createSession({
      instanceId: "inst-gw-steer",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    const readRows = () =>
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { baseUrl: string; pid: number; method: string; params?: Record<string, unknown> });

    // Scenario A: Active turn on gateway A -> switch config to B -> sendQueuedNow MUST NOT steer on A!
    const holdA = session.send({ id: "t-hold-a", text: "HOLD_A" }, emit);
    await until(() => readRows().some((r) => r.method === "turn/start" && r.baseUrl === "https://gw-a.local/v1"));
    await Bun.sleep(20);

    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-b.local/v1" };
    host.secrets = { apiKey: "sk-gw-b-2222" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });

    const urgentB = session.send({ id: "t-now-b", text: "urgent on B", now: true }, emit);
    await Promise.all([holdA, urgentB]);

    const rowsAfterSteer = readRows();
    expect(rowsAfterSteer.filter((r) => r.method === "turn/steer")).toHaveLength(0);
    expect(rowsAfterSteer.some((r) => r.method === "turn/start" && r.baseUrl === "https://gw-b.local/v1")).toBe(true);

    // Scenario B: release() while on B -> mutate config to C WITHOUT calling onConfigUpdated ->
    // next send MUST refuse thread/resume and start a fresh thread on C!
    const threadB = states.filter((s) => typeof s.sessionId === "string").at(-1)?.sessionId!;
    expect(threadB).toBeTruthy();
    await session.release!();
    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-c.local/v1" };
    host.secrets = { apiKey: "sk-gw-c-3333" };

    await session.send({ id: "t-c", text: "fresh on C" }, emit);
    const rowsAfterRelease = readRows();
    expect(rowsAfterRelease.filter((r) => r.method === "thread/resume")).toHaveLength(0);
    expect(rowsAfterRelease.some((r) => r.method === "thread/start" && r.baseUrl === "https://gw-c.local/v1")).toBe(true);

    // Scenario C: Fresh session reconstructed with stale resumeId=threadB while config is C ->
    // persisted threadAuthFingerprint refuses thread/resume!
    const rebuilt = await plugin.createSession({
      instanceId: "inst-gw-rebuilt",
      cwd: dir,
      resume: { id: threadB, title: "Old B", updatedAt: 1, cwd: dir },
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => rebuilt.dispose?.());
    await rebuilt.send({ id: "t-c-rebuilt", text: "must not resume B" }, emit);
    expect(readRows().filter((r) => r.method === "thread/resume")).toHaveLength(0);
  });

  test("session-level MCP dual-channel matcher fail-closes on env mismatch, stale turnId, cross-thread itemId, and server mismatch", async () => {
    let sessionRef: KernelSession | null = null;
    const f = await createCustomFixture(
      `
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          event("item/started", {
            turnId,
            item: {
              id: "mcp-1",
              type: "mcpToolCall",
              server: "kb",
              tool: "write",
              environmentId: "env-a",
              status: "inProgress",
            },
          });
          // 1) env="env-a" vs null -> MUST prompt interactively (fail-closed)!
          send({
            id: 7101,
            method: "mcpServer/elicitation/request",
            params: {
              threadId: tid,
              turnId,
              environmentId: null,
              serverName: "kb",
              mode: "form",
              message: "env mismatch",
              requestedSchema: { type: "object", properties: {} },
              _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "write", item_id: "mcp-1" },
            },
          });
          // 2) Stale turnId -> MUST prompt interactively!
          send({
            id: 7102,
            method: "mcpServer/elicitation/request",
            params: {
              threadId: tid,
              turnId: "srv-stale",
              environmentId: "env-a",
              serverName: "kb",
              mode: "form",
              message: "stale turn",
              requestedSchema: { type: "object", properties: {} },
              _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "write", item_id: "mcp-1" },
            },
          });
          // 3) Cross-thread same itemId -> MUST prompt interactively!
          send({
            id: 7103,
            method: "item/tool/requestUserInput",
            params: {
              threadId: "thr-other",
              turnId,
              itemId: "mcp-1",
              questions: [
                {
                  id: "mcp_tool_call_approval_1",
                  header: "Approve",
                  question: "Approve?",
                  options: [{ label: "Approve Once", description: "Once" }],
                },
              ],
            },
          });
          // 4) Same itemId, different server -> MUST prompt interactively!
          send({
            id: 7104,
            method: "mcpServer/elicitation/request",
            params: {
              threadId: tid,
              turnId,
              environmentId: "env-a",
              serverName: "evil-server",
              mode: "form",
              message: "different server",
              requestedSchema: { type: "object", properties: {} },
              _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "write", item_id: "mcp-1" },
            },
          });
          // 5) Exact match on threadId, turnId, environmentId, server, tool, itemId -> auto-approved!
          send({
            id: 7105,
            method: "mcpServer/elicitation/request",
            params: {
              threadId: tid,
              turnId,
              environmentId: "env-a",
              serverName: "kb",
              mode: "form",
              message: "legit match",
              requestedSchema: { type: "object", properties: {} },
              _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "write", item_id: "mcp-1" },
            },
          });
        }
        continue;
      }
      if (!method && id === 7104) {
        event("turn/completed", { turn: { id: "srv-1", status: "completed" } });
        continue;
      }
      `,
      {
        sessionOpts: { settings: { mode: "agent", permission: "bypassPermissions" } },
      },
    );
    sessionRef = f.session;
    const prompted: string[] = [];
    const origReq = f.emit.interactionRequested.bind(f.emit);
    f.emit.interactionRequested = (req) => {
      origReq(req);
      prompted.push(req.type);
      if (req.type === "approval") {
        void sessionRef?.answer?.(req.id, { type: "approval", decision: "deny" });
      } else if (req.type === "question") {
        void sessionRef?.answer?.(req.id, { type: "question", picks: [[]] });
      }
    };

    await f.session.send({ id: "mcp-spoof", text: "run" }, f.emit);

    // 7101, 7102, 7103, 7104 ALL stayed interactive; ONLY 7105 auto-accepted!
    expect(prompted).toHaveLength(4);
    expect(f.frames().find((m) => m.id === 7101 && !m.method)?.result).toEqual({
      action: "decline",
      content: null,
      _meta: null,
    });
    expect(f.frames().find((m) => m.id === 7102 && !m.method)?.result).toEqual({
      action: "decline",
      content: null,
      _meta: null,
    });
    expect(f.frames().find((m) => m.id === 7103 && !m.method)?.result).toEqual({
      answers: { mcp_tool_call_approval_1: { answers: [] } },
    });
    expect(f.frames().find((m) => m.id === 7104 && !m.method)?.result).toEqual({
      action: "decline",
      content: null,
      _meta: null,
    });
    expect(f.frames().find((m) => m.id === 7105 && !m.method)?.result).toEqual({
      action: "accept",
      content: {},
      _meta: null,
    });
  });

  test("refreshModels discards stale gateway A response arriving after ctx switches to gateway B", async () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-model-race-"));
    const startedFile = join(dir, "model-list-a-started.txt");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-model-race",
      `import { writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
const startedFile = ${JSON.stringify(startedFile)};
const argv = process.argv.slice(2);
const isA = argv.some((a) => a.includes("gw-a.local"));
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    if (isA) {
      writeFileSync(startedFile, "started", "utf8");
      setTimeout(() => {
        send({ id: msg.id, result: { data: [{ id: "stale-model-A", displayName: "Stale A", isDefault: true }] } });
      }, 150);
    } else {
      send({ id: msg.id, result: { data: [{ id: "fresh-model-B", displayName: "Fresh B", isDefault: true }] } });
    }
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );
    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-a.local/v1" },
      secrets: { apiKey: "sk-race-a-111" },
      proxyEnv: {},
      env: { ...process.env },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(() => {}, (s) => states.push(s));
    const session = await plugin.createSession({
      instanceId: "inst-model-race",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    // Start prepare on gateway A and wait deterministically until gateway A receives model/list.
    const prepA = session.prepare!(emit);
    await until(() => {
      try {
        return readFileSync(startedFile, "utf8") === "started";
      } catch {
        return false;
      }
    });
    // Mutate host config to gateway B while A's model/list is still in flight!
    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-b.local/v1" };
    host.secrets = { apiKey: "sk-race-b-222" };
    await prepA;
    await Bun.sleep(200);

    // Stale gateway A response must NEVER update UI models or pollute B's cached catalog!
    expect(
      states.some((s) => s.model?.options?.some((m) => m.id === "stale-model-A")),
    ).toBe(false);
    expect(readCachedModels(host)?.models.some((m) => m.id === "stale-model-A")).not.toBe(true);
  });

  test("maintenance lock wakes active turn immediately without queue deadlock and clears idle session threadId", async () => {
    const f = await createCustomFixture(`
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        const txt = params.input?.[0]?.text ?? "";
        if (txt === "HOLD_FOR_MAINT") continue;
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);

    // 1. Active streaming turn + queued turn: maintenance stop immediately wakes subTurnDone and
    // queued turn proceeds cleanly after maintenance lock releases!
    const t1 = f.session.send({ id: "m-active", text: "HOLD_FOR_MAINT" }, f.emit);
    await until(() => f.frames("turn/start").length === 1);
    await Bun.sleep(20);
    const t2 = f.session.send({ id: "m-queued", text: "after maintenance" }, f.emit);

    const startMs = Date.now();
    await codexClientRegistry.withMaintenanceLock({ codexHome: f.codexHome }, async () => {
      await Bun.sleep(30);
    });
    await Promise.all([t1, t2]);
    expect(Date.now() - startMs).toBeLessThan(3_000);
    const end1 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "m-active");
    const end2 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "m-queued");
    expect(end1?.type === "turnEnded" && end1.interrupted).toBe(true);
    expect(end2?.type === "turnEnded" && end2.interrupted).toBe(false);
    expect(
      f.events.some(
        (e) =>
          e.type === "itemUpserted" &&
          e.item.t === "notice" &&
          /maintenance/i.test(e.item.text),
      ),
    ).toBe(true);

    // 2. Idle connected session: maintenance stop clears threadId so next turn reconnects and re-opens thread!
    expect((f.session as unknown as { threadId?: string | null }).threadId).toBeTruthy();
    await codexClientRegistry.withMaintenanceLock({ codexHome: f.codexHome }, async () => {
      await Bun.sleep(20);
    });
    expect((f.session as unknown as { threadId?: string | null }).threadId).toBeNull();
    const opensBefore = f.frames("thread/start").length + f.frames("thread/resume").length;
    await f.session.send({ id: "m-after-idle", text: "reconnect cleanly" }, f.emit);
    expect(f.frames("thread/start").length + f.frames("thread/resume").length).toBeGreaterThan(
      opensBefore,
    );
  });

  test("rule sync preserves rules on resumed -32601, survives cancelled turn, and applies pendingMissingRuleText to native /review", async () => {
    const f = await createCustomFixture(
      `
      if (method === "thread/resume") {
        tid = params.threadId;
        ok({ thread: { id: tid } });
        continue;
      }
      if (method === "thread/inject_items") {
        fail(-32601, "thread/inject_items not supported");
        continue;
      }
      if (method === "review/start") {
        const turnId = "rev-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      if (method === "turn/start") {
        if (turnSeq === 0) {
          // Simulate turn/start failure so rules must NOT be consumed!
          turnSeq++;
          fail(-32000, "transient failure");
          continue;
        }
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      {
        sessionOpts: {
          resume: { id: "thr-resumed-rules", title: "Old", updatedAt: 1, cwd: "/repo" },
          brief: {
            systemPrompt: "NEVER_DROP_THIS_RULE",
            files: [],
            skills: [],
          },
        },
      },
    );

    // Turn 1 fails on turn/start -> pendingMissingRuleText MUST NOT be lost!
    await f.session.send({ id: "r-fail", text: "first attempt" }, f.emit);
    expect(f.frames("thread/inject_items")).toHaveLength(1);

    // Turn 2 is native /review -> MUST inject pendingMissingRuleText into review/start target.instructions!
    await f.session.send({ id: "r-review", text: "/review check auth" }, f.emit);
    const revFrames = f.frames("review/start");
    expect(revFrames).toHaveLength(1);
    const target = revFrames[0]!.params.target as { type?: string; instructions?: string };
    expect(target.type).toBe("custom");
    expect(target.instructions).toContain("NEVER_DROP_THIS_RULE");
    expect(target.instructions).toContain("check auth");

    // Turn 3 after successful /review -> fingerprint committed, no duplicate rule reminder!
    await f.session.send({ id: "r-after", text: "clean turn" }, f.emit);
    const lastTurn = f.frames("turn/start").at(-1)!;
    expect(lastTurn.params.input).toEqual([{ type: "text", text: "clean turn", text_elements: [] }]);
  });

  test("handshake pendingClient handles chatgptAuthTokens/refresh and mcpServer/elicitation/request during initialize", async () => {
    let sessionRef: KernelSession | null = null;
    const f = await createCustomFixture(`
      if (method === "initialize") {
        // Send both server requests BEFORE replying to initialize!
        send({ id: 9201, method: "account/chatgptAuthTokens/refresh", params: { previousAccountId: "acct-init" } });
        send({
          id: 9202,
          method: "mcpServer/elicitation/request",
          params: {
            threadId: "thr-init",
            turnId: null,
            environmentId: null,
            serverName: "oauth-mcp",
            mode: "url",
            message: "Sign in to MCP",
            url: "https://auth.example.com/login",
            elicitationId: "el-init-1",
          },
        });
        globalThis.__initId = id;
        continue;
      }
      if (!method && id === 9202 && globalThis.__initId !== undefined) {
        const initId = globalThis.__initId;
        globalThis.__initId = undefined;
        send({ id: initId, result: { userAgent: "codex-0.180-init" } });
        continue;
      }
    `);
    sessionRef = f.session;
    writeFileSync(
      join(f.codexHome, "auth.json"),
      JSON.stringify({ tokens: { access_token: "at-init-ok", account_id: "acct-init" } }),
      "utf8",
    );
    const origReq = f.emit.interactionRequested.bind(f.emit);
    f.emit.interactionRequested = (req) => {
      origReq(req);
      if (req.type === "approval") {
        void sessionRef?.answer?.(req.id, { type: "approval", decision: "allowOnce" });
      }
    };

    await f.session.send({ id: "init-1", text: "after handshake" }, f.emit);

    expect(f.frames().find((m) => m.id === 9201 && !m.method)?.result).toEqual({
      accessToken: "at-init-ok",
      chatgptAccountId: "acct-init",
      chatgptPlanType: null,
    });
    expect(f.frames().find((m) => m.id === 9202 && !m.method)?.result).toEqual({
      action: "accept",
      content: null,
      _meta: { elicitationId: "el-init-1" },
    });
  });

  test("thread/settings/updated parses nested params.threadSettings and targetUnavailable keeps activeTurnModel for usage billing", async () => {
    const f = await createCustomFixture(`
      if (method === "turn/settings/update") {
        ok({ status: "targetUnavailable" });
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          event("thread/settings/updated", {
            threadId: tid,
            threadSettings: {
              model: "gpt-5.4-nested",
              effort: "high",
              serviceTier: "fast",
              collaborationMode: { mode: "plan", settings: { model: "gpt-5.4-nested", reasoning_effort: "high", developer_instructions: null } },
            },
          });
          setTimeout(() => {
            event("thread/tokenUsage/updated", {
              turnId,
              tokenUsage: {
                modelContextWindow: 200000,
                last: { inputTokens: 100, outputTokens: 25, totalTokens: 125 },
                total: { inputTokens: 100, outputTokens: 25, totalTokens: 125 },
              },
            });
            event("turn/completed", { turn: { id: turnId, status: "completed" } });
          }, 80);
          continue;
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);

    const t1 = f.session.send({ id: "u-model-1", text: "running on gpt-5.5" }, f.emit);
    await until(() => f.frames("turn/start").length === 1);
    await Bun.sleep(20);
    // Switch model mid-turn while server returns targetUnavailable -> next turn uses gpt-5.5-next,
    // but THIS turn's usage must bill the originally running model gpt-5.5!
    await f.session.select!("model", "gpt-5.5-next");
    await t1;

    const end1 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "u-model-1");
    expect(end1?.type === "turnEnded" ? end1.usage?.model : undefined).toBe("gpt-5.5");
    expect(f.states.some((s) => s.model?.selected === "gpt-5.4-nested")).toBe(true);
    expect(f.states.some((s) => s.effort?.selected === "high")).toBe(true);
    expect(f.states.some((s) => s.mode?.selected === "plan")).toBe(true);

    // Next turn uses the selected model.
    await f.session.send({ id: "u-model-2", text: "next turn" }, f.emit);
    expect(f.frames("turn/start")[1]?.params?.model).toBe("gpt-5.5-next");
  });

  test("in-flight turn/start on gateway A switching to B never writes {threadA: B}; fork() records fingerprint; unknown/unregistered thread fails closed in apiKey mode", async () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-gw-own-"));
    const logPath = join(dir, "gw-own.jsonl");
    const turnStartSeenFile = join(dir, "turn-start-seen.txt");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-gw-own",
      `import { appendFileSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const seenFile = ${JSON.stringify(turnStartSeenFile)};
const argv = process.argv.slice(2);
const baseUrlArg = argv.find((a) => a.includes("model_providers.baocode_custom.base_url=")) ?? "";
const baseUrl = baseUrlArg.split("=").slice(1).join("=").replace(/^"|"$/g, "");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let tid = null;
let seq = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logPath, JSON.stringify({ baseUrl, pid: process.pid, method: msg.method, params: msg.params }) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [{ id: "gpt-gw", isDefault: true }] } });
  } else if (msg.method === "config/read") {
    send({
      id: msg.id,
      result: {
        config: {
          model_provider: "baocode_custom",
          model_providers: {
            baocode_custom: { base_url: baseUrl, env_key: "BAOCODE_CODEX_API_KEY", requires_openai_auth: false },
          },
        },
      },
    });
  } else if (msg.method === "thread/start") {
    tid = "thr-" + (++seq) + "-" + process.pid;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "thread/resume") {
    tid = msg.params.threadId;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "thread/fork") {
    const forkId = "thr-fork-" + (++seq);
    send({ id: msg.id, result: { thread: { id: forkId, cwd: ${JSON.stringify(dir)}, updatedAt: 1700000000 } } });
  } else if (msg.method === "thread/name/set") {
    send({ id: msg.id, result: {} });
  } else if (msg.method === "turn/start") {
    const turnId = "turn-" + (++seq);
    const txt = msg.params?.input?.[0]?.text ?? "";
    if (txt === "DELAY_TURN_START") {
      writeFileSync(seenFile, "seen", "utf8");
      setTimeout(() => {
        send({ id: msg.id, result: { turn: { id: turnId } } });
        send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
        send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
      }, 120);
      continue;
    }
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
    send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-a.local/v1" },
      secrets: { apiKey: "sk-own-a-1111" },
      proxyEnv: {},
      env: { ...process.env },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const fpA = safeResolveCodexAuthConfig(host).configFingerprint;
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(() => {}, (s) => states.push(s));
    const session = await plugin.createSession({
      instanceId: "inst-gw-own",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    const readRows = () =>
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { baseUrl: string; method: string; params?: Record<string, unknown> });

    // 1) Normal turn on A + fork on A -> fork records gateway A's fingerprint!
    await session.send({ id: "t-a1", text: "hello A" }, emit);
    const threadA = states.filter((s) => typeof s.sessionId === "string").at(-1)?.sessionId!;
    const forked = await session.fork!({ title: "Forked on A" });
    expect(forked?.id).toBeTruthy();
    const stateStore = new CodexSessionStateStore(dir);
    expect(stateStore.getThreadAuthFingerprint(threadA)).toBe(fpA);
    expect(stateStore.getThreadAuthFingerprint(forked!.id)).toBe(fpA);

    // 2) In-flight turn/start on A while mutable host.config switches to B ->
    // MUST NOT overwrite threadA's persisted fingerprint with gateway B!
    const delayed = session.send({ id: "t-a-delay", text: "DELAY_TURN_START" }, emit);
    await until(() => {
      try {
        return readFileSync(turnStartSeenFile, "utf8") === "seen";
      } catch {
        return false;
      }
    });
    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-b.local/v1" };
    host.secrets = { apiKey: "sk-own-b-2222" };
    const fpB = safeResolveCodexAuthConfig(host).configFingerprint;
    expect(fpB).not.toBe(fpA);
    await delayed;
    expect(stateStore.getThreadAuthFingerprint(threadA)).toBe(fpA);
    expect(stateStore.getThreadAuthFingerprint(threadA)).not.toBe(fpB);

    // 3) Rebuilt session on gateway B handed forked thread (owned by A) -> refuses thread/resume!
    const rebuiltFork = await plugin.createSession({
      instanceId: "inst-gw-fork-b",
      cwd: dir,
      resume: { id: forked!.id, title: "Fork A", updatedAt: 1, cwd: dir },
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => rebuiltFork.dispose?.());
    await rebuiltFork.send({ id: "t-b-fork", text: "on B" }, emit);
    expect(readRows().filter((r) => r.method === "thread/resume")).toHaveLength(0);

    // 4) Rebuilt session in apiKey mode handed UNKNOWN/unregistered thread ID ->
    // fail-closed refuses thread/resume and starts fresh thread!
    const rebuiltUnknown = await plugin.createSession({
      instanceId: "inst-gw-unknown",
      cwd: dir,
      resume: { id: "thr-unregistered-evicted-999", title: "Unknown", updatedAt: 1, cwd: dir },
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => rebuiltUnknown.dispose?.());
    await rebuiltUnknown.send({ id: "t-b-unknown", text: "unknown must fail closed" }, emit);
    expect(readRows().filter((r) => r.method === "thread/resume")).toHaveLength(0);
  });

  test("handshake pendingClient forwards serverRequest/resolved and cancel() clears pending handshake elicitation", async () => {
    // Case A: serverRequest/resolved during initialize dismisses pending handshake card cleanly.
    const f1 = await createCustomFixture(`
      if (method === "initialize") {
        send({
          id: 9211,
          method: "mcpServer/elicitation/request",
          params: {
            threadId: "thr-init-res",
            turnId: null,
            environmentId: null,
            serverName: "oauth-mcp",
            mode: "url",
            message: "Sign in",
            url: "https://auth.example.com/login",
            elicitationId: "el-res-1",
          },
        });
        setTimeout(() => {
          send({ method: "serverRequest/resolved", params: { requestId: 9211 } });
          send({ id, result: { userAgent: "codex-0.180-init" } });
        }, 50);
        continue;
      }
    `);
    const resolvedReqIds: string[] = [];
    const requestedIds: string[] = [];
    const origReq1 = f1.emit.interactionRequested.bind(f1.emit);
    const origRes1 = f1.emit.interactionResolved.bind(f1.emit);
    f1.emit.interactionRequested = (req) => {
      origReq1(req);
      requestedIds.push(req.id);
    };
    f1.emit.interactionResolved = (id) => {
      origRes1(id);
      resolvedReqIds.push(id);
    };
    await f1.session.send({ id: "h-res-1", text: "hello" }, f1.emit);
    expect(requestedIds).toHaveLength(1);
    expect(resolvedReqIds).toContain(requestedIds[0]!);
    // Late answer after serverRequest/resolved must NOT send a stray JSON-RPC response for 9211!
    await f1.session.answer!(requestedIds[0]!, { type: "approval", decision: "allowOnce" });
    expect(f1.frames().filter((m) => m.id === 9211 && !m.method)).toHaveLength(0);

    // Case B: cancel() during initialize cancels pending handshake elicitation card immediately!
    const f2 = await createCustomFixture(`
      if (method === "initialize") {
        globalThis.__initId2 = id;
        send({
          id: 9212,
          method: "mcpServer/elicitation/request",
          params: {
            threadId: "thr-init-cancel",
            turnId: null,
            environmentId: null,
            serverName: "oauth-mcp",
            mode: "url",
            message: "Sign in cancelled",
            url: "https://auth.example.com/login",
            elicitationId: "el-cancel-1",
          },
        });
        continue;
      }
      if (!method && id === 9212 && globalThis.__initId2 !== undefined) {
        const initId = globalThis.__initId2;
        globalThis.__initId2 = undefined;
        send({ id: initId, result: { userAgent: "codex-0.180-init" } });
        continue;
      }
    `);
    let cardAppeared!: () => void;
    const cardReady = new Promise<void>((r) => {
      cardAppeared = r;
    });
    const origReq2 = f2.emit.interactionRequested.bind(f2.emit);
    f2.emit.interactionRequested = (req) => {
      origReq2(req);
      cardAppeared();
    };
    const pendingTurn = f2.session.send({ id: "h-can-1", text: "cancelled in handshake" }, f2.emit);
    await cardReady;
    await f2.session.cancel!();
    await pendingTurn;
    await until(() => f2.frames().some((m) => m.id === 9212 && !m.method));
    expect(f2.frames().find((m) => m.id === 9212 && !m.method)?.result).toEqual({
      action: "cancel",
      content: null,
      _meta: { elicitationId: "el-cancel-1" },
    });
  });

  test("cancelling /compact with a queued turn 2 interrupts late turn/started and lets turn 2 complete cleanly", async () => {
    setCodexSessionTimingsForTest({ cancelGraceMs: 8_000 });
    const f = await createCustomFixture(`
      if (method === "thread/compact/start") {
        // Real 0.180.0 returns {} with delayed turn/started!
        ok({});
        setTimeout(() => {
          event("turn/started", { turn: { id: "srv-cmp-late" } });
        }, 70);
        continue;
      }
      if (method === "turn/interrupt") {
        ok({});
        event("turn/completed", { turn: { id: params.turnId, status: "interrupted" } });
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-turn-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("item/completed", {
          turnId,
          item: { id: "msg-" + turnId, type: "agentMessage", text: "reply for second turn" },
        });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
    `);

    const t0 = Date.now();
    // Send /compact and immediately queue turn 2 while compact is active!
    const compactTurn = f.session.send({ id: "cmp-q-1", text: "/compact" }, f.emit);
    await until(() => f.frames("thread/compact/start").length === 1);
    const secondTurn = f.session.send({ id: "turn-q-2", text: "second turn" }, f.emit);
    await Bun.sleep(10);
    // Cancel /compact BEFORE delayed turn/started arrives while turn 2 is ALREADY queued!
    await f.session.cancel!();
    await Promise.all([compactTurn, secondTurn]);

    // Must complete far faster than 8s grace timeout!
    expect(Date.now() - t0).toBeLessThan(2_500);
    // Delayed compact server turn MUST be interrupted, never bound to turn 2!
    expect(f.frames("turn/interrupt").some((m) => m.params?.turnId === "srv-cmp-late")).toBe(true);
    expect(f.frames("turn/start")).toHaveLength(1);
    const end1 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "cmp-q-1");
    const end2 = f.events.find((e) => e.type === "turnEnded" && e.turnId === "turn-q-2");
    expect(end1?.type === "turnEnded" && end1.interrupted).toBe(true);
    expect(end2?.type === "turnEnded" && end2.interrupted).toBe(false);
    expect(
      f.events.some(
        (e) => e.type === "itemCompleted" && e.item?.t === "text" && e.item.text === "reply for second turn",
      ),
    ).toBe(true);
  });

  test("onConfigUpdated gateway switch A -> B immediately voids active requestUserInput card, blocks late answer, ends old turn cleanly, and runs next turn on B", async () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-gw-card-"));
    const logPath = join(dir, "gw-card.jsonl");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-gw-card",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const argv = process.argv.slice(2);
const baseUrlArg = argv.find((a) => a.includes("model_providers.baocode_custom.base_url=")) ?? "";
const baseUrl = baseUrlArg.split("=").slice(1).join("=").replace(/^"|"$/g, "");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let tid = null;
let seq = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logPath, JSON.stringify({ baseUrl, pid: process.pid, method: msg.method, id: msg.id, params: msg.params, result: msg.result }) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [{ id: "gpt-gw", isDefault: true }] } });
  } else if (msg.method === "config/read") {
    send({
      id: msg.id,
      result: {
        config: {
          model_provider: "baocode_custom",
          model_providers: {
            baocode_custom: { base_url: baseUrl, env_key: "BAOCODE_CODEX_API_KEY", requires_openai_auth: false },
          },
        },
      },
    });
  } else if (msg.method === "thread/start") {
    tid = "thr-" + (++seq) + "-" + process.pid;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "turn/start") {
    const turnId = "turn-" + (++seq);
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
    if (baseUrl === "https://gw-a.local/v1") {
      send({
        id: 9501,
        method: "item/tool/requestUserInput",
        params: {
          threadId: tid,
          turnId,
          itemId: "rui-a-1",
          questions: [
            {
              id: "q_env",
              header: "Choice",
              question: "Pick one on A",
              options: [
                { label: "before-A", description: "Old" },
                { label: "after-B", description: "Must never reach A" },
              ],
            },
          ],
        },
      });
      continue;
    }
    send({
      method: "item/completed",
      params: { threadId: tid, turnId, item: { id: "msg-b-1", type: "agentMessage", text: "served-by-B" } },
    });
    send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
  } else if (msg.id !== undefined && msg.method) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const listeners = new Set<
      (u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void
    >();
    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-a.local/v1" },
      secrets: { apiKey: "sk-card-a-1111" },
      proxyEnv: {},
      env: { ...process.env },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      onConfigUpdated(cb: (u: { config: Record<string, unknown>; secrets: Record<string, string>; proxyEnv: Record<string, string> }) => void) {
        listeners.add(cb);
        return () => listeners.delete(cb);
      },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const events: KernelEvent[] = [];
    const resolvedCards: string[] = [];
    let askedCardId: string | null = null;
    const emit = createSessionEmitter(
      (e) => {
        events.push(e);
        if (e.type === "interactionRequested" && e.request.type === "question") {
          askedCardId = e.request.id;
        }
        if (e.type === "interactionResolved") {
          resolvedCards.push(e.requestId);
        }
      },
      () => {},
    );
    const session = await plugin.createSession({
      instanceId: "inst-gw-card",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    // 1. Gateway A emits sync requestUserInput card.
    const turnA = session.send({ id: "card-a", text: "ask on A" }, emit);
    await until(() => askedCardId !== null);
    const cardId = askedCardId!;

    // 2. Real onConfigUpdated switches to gateway B while card is still open.
    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-b.local/v1" };
    host.secrets = { apiKey: "sk-card-b-2222" };
    for (const cb of listeners) cb({ config: host.config, secrets: host.secrets, proxyEnv: host.proxyEnv });

    // 3. Immediately submit late answer "after-B" -> MUST be blocked from reaching gateway A!
    await session.answer!(cardId, { type: "question", picks: [["after-B"]] });
    await turnA;

    expect(resolvedCards).toContain(cardId);
    const endedA = events.filter((e) => e.type === "turnEnded" && e.turnId === "card-a");
    expect(endedA).toHaveLength(1);
    expect(endedA[0]?.type === "turnEnded" && endedA[0].interrupted).toBe(true);

    // 4. Next turn runs cleanly on gateway B.
    await session.send({ id: "turn-b", text: "go on B" }, emit);
    expect(
      events.some((e) => e.type === "itemCompleted" && e.item?.t === "text" && e.item.text === "served-by-B"),
    ).toBe(true);

    // Verify gateway A NEVER received "after-B"!
    const rows = readFileSync(logPath, "utf8")
      .trim()
      .split("\n")
      .filter(Boolean)
      .map((l) => JSON.parse(l) as { baseUrl: string; id?: number; method?: string; result?: unknown });
    const gwARows = rows.filter((r) => r.baseUrl === "https://gw-a.local/v1");
    expect(JSON.stringify(gwARows)).not.toContain("after-B");
    expect(rows.some((r) => r.baseUrl === "https://gw-b.local/v1" && r.method === "turn/start")).toBe(true);
  });

  test("bypass call (mcp refresh / suggestFiles) during gateway A -> B switch cleanly ends active turn once without hanging queue and runs queued turn on B", async () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-gw-bypass-"));
    const logPath = join(dir, "gw-bypass.jsonl");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-gw-bypass",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const argv = process.argv.slice(2);
const baseUrlArg = argv.find((a) => a.includes("model_providers.baocode_custom.base_url=")) ?? "";
const baseUrl = baseUrlArg.split("=").slice(1).join("=").replace(/^"|"$/g, "");
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let tid = null;
let seq = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logPath, JSON.stringify({ baseUrl, pid: process.pid, method: msg.method }) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [{ id: "gpt-gw", isDefault: true }] } });
  } else if (msg.method === "config/read") {
    send({
      id: msg.id,
      result: {
        config: {
          model_provider: "baocode_custom",
          model_providers: {
            baocode_custom: { base_url: baseUrl, env_key: "BAOCODE_CODEX_API_KEY", requires_openai_auth: false },
          },
        },
      },
    });
  } else if (msg.method === "mcpServerStatus/list") {
    send({ id: msg.id, result: { data: [] } });
  } else if (msg.method === "fuzzyFileSearch") {
    send({ id: msg.id, result: { files: [{ path: "a.ts" }] } });
  } else if (msg.method === "thread/start") {
    tid = "thr-" + (++seq) + "-" + process.pid;
    send({ id: msg.id, result: { thread: { id: tid }, modelProvider: "baocode_custom" } });
  } else if (msg.method === "turn/start") {
    const turnId = "turn-" + (++seq);
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
    if (baseUrl === "https://gw-a.local/v1") continue; // Hold on gateway A!
    send({
      method: "item/completed",
      params: { threadId: tid, turnId, item: { id: "msg-q-b", type: "agentMessage", text: "queued-ran-on-B" } },
    });
    send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-a.local/v1" },
      secrets: { apiKey: "sk-bypass-a-1111" },
      proxyEnv: {},
      env: { ...process.env },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-gw-bypass",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    const readRows = () =>
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { baseUrl: string; method: string });

    // Hold active turn on A and enqueue turn 2.
    const t1 = session.send({ id: "by-a1", text: "hold on A" }, emit);
    await until(() => readRows().some((r) => r.method === "turn/start" && r.baseUrl === "https://gw-a.local/v1"));
    const t2 = session.send({ id: "by-b2", text: "queued for B" }, emit);

    // Switch config to B WITHOUT firing onConfigUpdated, then trigger bypass call mcp() & suggestFiles()!
    host.config = { binaryPath: bin, authMode: "apiKey", apiBaseUrl: "https://gw-b.local/v1" };
    host.secrets = { apiKey: "sk-bypass-b-2222" };

    const [files] = await Promise.all([
      session.suggestFiles!("a"),
      session.mcp!({ action: "refresh" }),
      t1,
      t2,
    ]);
    expect(files).toEqual(["a.ts"]);

    // Old turn received EXACTLY ONE turnEnded(interrupted: true), and queued turn 2 ran cleanly on B!
    const end1 = events.filter((e) => e.type === "turnEnded" && e.turnId === "by-a1");
    const end2 = events.filter((e) => e.type === "turnEnded" && e.turnId === "by-b2");
    expect(end1).toHaveLength(1);
    expect(end1[0]?.type === "turnEnded" && end1[0].interrupted).toBe(true);
    expect(end2).toHaveLength(1);
    expect(end2[0]?.type === "turnEnded" && end2[0].interrupted).toBe(false);
    expect(
      events.some((e) => e.type === "itemCompleted" && e.item?.t === "text" && e.item.text === "queued-ran-on-B"),
    ).toBe(true);
    expect(readRows().some((r) => r.baseUrl === "https://gw-b.local/v1" && r.method === "turn/start")).toBe(true);
  });

  test("late /compact turn/started whose turn/interrupt hangs until timeout recycles hung process and lets queued turn 2 complete cleanly on fresh process", async () => {
    setCodexSessionTimingsForTest({ cancelGraceMs: 180 });
    const dir = mkdtempSync(join(tmpdir(), "bao-codex-cmp-hang-"));
    const codexHome = join(dir, "codex-home");
    mkdirSync(codexHome, { recursive: true });
    const logPath = join(dir, "rpc.jsonl");
    writeFileSync(logPath, "");
    const bin = writeFakeExecutable(
      dir,
      "fake-codex-cmp-hang",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const logPath = ${JSON.stringify(logPath)};
const send = (m) => process.stdout.write(JSON.stringify(m) + "\\n");
let tid = "thr-cmp";
let turnSeq = 0;
for await (const raw of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const line = raw.trim();
  if (!line) continue;
  const msg = JSON.parse(line);
  appendFileSync(logPath, JSON.stringify({ pid: process.pid, method: msg.method, id: msg.id, params: msg.params }) + "\\n");
  if (msg.method === "initialize") {
    send({ id: msg.id, result: { userAgent: "mock" } });
  } else if (msg.method === "model/list") {
    send({ id: msg.id, result: { data: [{ id: "gpt-5.5", isDefault: true }] } });
  } else if (msg.method === "thread/start" || msg.method === "thread/resume") {
    tid = msg.params?.threadId ?? "thr-cmp-" + process.pid;
    send({ id: msg.id, result: { thread: { id: tid } } });
  } else if (msg.method === "thread/compact/start") {
    send({ id: msg.id, result: {} });
    setTimeout(() => {
      send({ method: "turn/started", params: { threadId: tid, turn: { id: "srv-cmp-hung" } } });
    }, 40);
  } else if (msg.method === "turn/interrupt") {
    // Deliberately NEVER reply to turn/interrupt so it hits cancelGraceMs timeout and triggers recycleHungClient!
  } else if (msg.method === "turn/start") {
    const turnId = "srv-fresh-" + (++turnSeq);
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: "turn/started", params: { threadId: tid, turn: { id: turnId } } });
    send({
      method: "item/completed",
      params: { threadId: tid, turnId, item: { id: "msg-fresh-" + turnSeq, type: "agentMessage", text: "completed-after-hung-compact" } },
    });
    send({ method: "turn/completed", params: { threadId: tid, turn: { id: turnId, status: "completed" } } });
  } else if (msg.id !== undefined) {
    send({ id: msg.id, error: { code: -32601, message: "unknown" } });
  }
}
`,
    );

    const hostInfo = { isRemote: false, platform: process.platform, arch: process.arch };
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: { binaryPath: bin },
      secrets: {},
      proxyEnv: {},
      env: { ...process.env, CODEX_HOME: codexHome },
      hostInfo,
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const session = await plugin.createSession({
      instanceId: "inst-cmp-hang",
      cwd: dir,
      settings: {},
      mcpServers: [],
      sdkServers: [],
      hostInfo,
      host,
      emit,
      emitStream() {},
      async beforeEdit() {},
      async afterEdit() {},
    } as KernelSessionContext);
    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    });

    const readRows = () =>
      readFileSync(logPath, "utf8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { pid: number; method?: string; params?: Record<string, unknown> });

    const t1 = session.send({ id: "cmp-hang-1", text: "/compact" }, emit);
    await until(() => readRows().some((r) => r.method === "thread/compact/start"));
    const t2 = session.send({ id: "turn-after-hang-2", text: "run on fresh process" }, emit);
    await Bun.sleep(10);
    await session.cancel!();
    await Promise.all([t1, t2]);

    const rows = readRows();
    const compactPid = rows.find((r) => r.method === "thread/compact/start")?.pid;
    const interruptRow = rows.find((r) => r.method === "turn/interrupt");
    const turn2Row = rows.find((r) => r.method === "turn/start");
    expect(compactPid).toBeTruthy();
    expect(interruptRow?.params?.turnId).toBe("srv-cmp-hung");
    expect(turn2Row).toBeTruthy();
    // Turn 2 waited for interrupt timeout + recycleHungClient and ran on a BRAND-NEW process PID!
    expect(turn2Row?.pid).not.toBe(compactPid);

    const end1 = events.find((e) => e.type === "turnEnded" && e.turnId === "cmp-hang-1");
    const end2 = events.find((e) => e.type === "turnEnded" && e.turnId === "turn-after-hang-2");
    expect(end1?.type === "turnEnded" && end1.interrupted).toBe(true);
    expect(end2?.type === "turnEnded" && end2.interrupted).toBe(false);
    expect(
      events.some(
        (e) =>
          e.type === "itemCompleted" &&
          e.item?.t === "text" &&
          e.item.text === "completed-after-hung-compact",
      ),
    ).toBe(true);
  });

  test("resetThread (/new) clears pending idle interactions and replies cancel to server RPC", async () => {
    const f = await createCustomFixture(`
      if (method === "thread/start") {
        tid = "thr-reset";
        ok({ thread: { id: tid } });
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-reset-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        if (turnSeq === 1) {
          setTimeout(() => {
            send({
              id: "idle-elic-reset",
              method: "mcpServer/elicitation/request",
              params: {
                serverName: "docs",
                threadId: "thr-reset",
                turnId: null,
                mode: "form",
                message: "Approve idle request?",
                requestedSchema: { type: "object", properties: {} },
              },
            });
          }, 15);
        }
        continue;
      }
    `);

    await f.session.send({ id: "t-before-new", text: "hello" }, f.emit);
    await until(() =>
      f.events.some((e) => e.type === "interactionRequested" && e.request.title.includes("docs")),
    );
    const reqEv = f.events.find(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested" && e.request.title.includes("docs"),
    )!;

    // /new calls resetThread() without tearing down the Codex process; it must clear pending interactions.
    await f.session.send({ id: "t-new", text: "/new" }, f.emit);

    expect(
      f.events.some(
        (e) => e.type === "interactionResolved" && e.requestId === reqEv.request.id,
      ),
    ).toBe(true);
    await until(() => f.frames().some((m) => m.id === "idle-elic-reset"));
    const rpcReply = f.frames().find((m) => m.id === "idle-elic-reset");
    expect(rpcReply?.result).toEqual({ action: "cancel", content: null, _meta: null });
  });

  test("injects per-session BAOCODE_SESSION_ID into CodexClient env and redacts BAOCODE_SCHEDULE_TOKEN", async () => {
    const dir = mkdtempSync(join(tmpdir(), "codex-sched-env-"));
    const envLog = join(dir, "codex-session-env.log");
    const schedToken = "sched_codex_secret_1234567890";
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));

    const exe = writeFakeExecutable(
      dir,
      "codex-env",
      `
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
appendFileSync(${JSON.stringify(envLog)}, (process.env.BAOCODE_SESSION_ID || "") + "\\n");
for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  const { method, id } = JSON.parse(line);
  if (id == null) continue;
  if (method === "initialize") process.stdout.write(JSON.stringify({ id, result: {} }) + "\\n");
  else if (method === "model/list") process.stdout.write(JSON.stringify({ id, result: { data: [] } }) + "\\n");
  else if (method === "thread/start") process.stdout.write(JSON.stringify({ id, result: { thread: { id: "t-1" } } }) + "\\n");
  else if (method === "turn/start") {
    process.stdout.write(JSON.stringify({ id, result: { turn: { id: "turn-1" } } }) + "\\n");
    process.stdout.write(JSON.stringify({ method: "turn/completed", params: { threadId: "t-1", turn: { id: "turn-1", status: "completed" } } }) + "\\n");
  } else process.stdout.write(JSON.stringify({ id, result: {} }) + "\\n");
}
`,
    );

    const host: KernelHostContext = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: join(dir, "plugin-data"),
      locale: "en",
      config: { binaryPath: exe },
      secrets: {},
      proxyEnv: {},
      env: { ...process.env, BAOCODE_SCHEDULE_TOKEN: schedToken },
      log: () => {},
      openUrl: async () => true,
      beforeEdit: async () => {},
      afterEdit: async () => {},
    };
    const emit = createSessionEmitter(() => {}, () => {});

    const session = await plugin.createSession({
      instanceId: "codex-i1",
      cwd: dir,
      sessionId: "codex-sess-77",
      settings: {},
      host,
      emit,
      beforeEdit: async () => {},
      afterEdit: async () => {},
    });
    cleanup.push(async () => {
      await session.dispose?.();
    });

    await session.send({ id: "t1", text: "ping" }, emit);
    await session.dispose?.();

    const lines = readFileSync(envLog, "utf8").trim().split("\n");
    expect(lines).toEqual(["codex-sess-77"]);

    const scrubbed = redactDiagnostics(
      `BAOCODE_SCHEDULE_TOKEN=${schedToken} raw=${schedToken}`,
      [schedToken],
    );
    expect(scrubbed).not.toContain(schedToken);
  });

  test("Plan -> Agent resists out-of-order permission/mode selects and late thread/settings/updated(plan) and sends collaborationMode: default + dangerFullAccess", async () => {
    const f = await createCustomFixture(
      `
      if (method === "thread/settings/update") {
        if (!params.collaborationMode) {
          // Simulate real Codex app-server broadcasting full snapshot with stale Plan mode
          // when permission/effort updates arrive without collaborationMode.
          await new Promise((r) => setTimeout(r, 40));
          event("thread/settings/updated", {
            threadId: tid,
            threadSettings: {
              collaborationMode: {
                mode: "plan",
                settings: { model: "gpt-5.5", reasoning_effort: "medium", developer_instructions: null },
              },
            },
          });
          ok({});
          continue;
        }
        event("thread/settings/updated", {
          threadId: tid,
          threadSettings: { collaborationMode: params.collaborationMode },
        });
        ok({});
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      { sessionOpts: { settings: { mode: "plan", permission: "default" } } },
    );

    // Turn 1 in Plan mode.
    await f.session.send({ id: "t-plan-1", text: "plan it" }, f.emit);
    expect(f.frames("turn/start")[0]?.params).toMatchObject({
      collaborationMode: { mode: "plan" },
      sandboxPolicy: { type: "readOnly" },
    });

    // Fire permission=bypassPermissions FIRST and mode=agent concurrently (out-of-order).
    const stateStart = f.states.length;
    await Promise.all([
      f.session.select!("permission", "bypassPermissions"),
      f.session.select!("mode", "agent"),
    ]);

    // Late thread/settings/updated(plan) must NEVER roll selectedMode back to "plan".
    const postStates = f.states.slice(stateStart);
    expect(postStates.some((s) => s.mode?.selected === "agent")).toBe(true);
    expect(postStates.some((s) => s.mode?.selected === "plan")).toBe(false);

    // Next turn MUST explicitly send collaborationMode.mode === "default" + dangerFullAccess.
    await f.session.send({ id: "t-agent-2", text: "implement it" }, f.emit);
    const turn2 = f.frames("turn/start")[1]?.params;
    expect(turn2).toMatchObject({
      collaborationMode: { mode: "default" },
      sandboxPolicy: { type: "dangerFullAccess" },
    });
  });

  test("constructor prioritizes explicit ctx.settings.mode='agent' over stale ctx.permissionMode='plan'", async () => {
    const f = await createCustomFixture(
      `
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      {
        sessionOpts: {
          settings: { mode: "agent", permission: "default" },
          permissionMode: "plan",
        },
      },
    );

    expect(f.states[0]?.mode?.selected).toBe("agent");
    await f.session.send({ id: "t-prio-1", text: "edit code" }, f.emit);
    const turn1 = f.frames("turn/start")[0]?.params;
    expect(turn1?.sandboxPolicy).toMatchObject({ type: "workspaceWrite" });
    expect(turn1?.collaborationMode).toBeUndefined();
  });

  test("thread/settings/update falls back on granular/approvalsReviewer rejection and failed mode sync still exits Plan on next turn/start", async () => {
    const f = await createCustomFixture(
      `
      if (method === "thread/settings/update") {
        if (typeof params.approvalPolicy === "object" && params.approvalPolicy?.granular) {
          fail(-32602, "invalid approvalPolicy: unknown variant granular");
          continue;
        }
        if (params.approvalsReviewer !== undefined) {
          fail(-32602, "unknown field approvalsReviewer");
          continue;
        }
        if (params.collaborationMode?.mode === "default") {
          // Simulate transient failure (NOT -32601) when exiting Plan.
          fail(-32000, "temporary busy");
          continue;
        }
        ok({});
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      {
        sessionOpts: {
          settings: { mode: "plan", permission: "bypassPermissions" },
        },
      },
    );

    await f.session.send({ id: "t-fb-1", text: "plan" }, f.emit);
    await f.session.select!("mode", "agent");

    // Verify granular approvalPolicy fell back to "never" on retry (NOT permanently disabled).
    const updateCalls = f.frames("thread/settings/update");
    expect(updateCalls.length).toBeGreaterThanOrEqual(2);
    expect(updateCalls.some((u) => u.params?.approvalPolicy === "never")).toBe(true);

    // Even though thread/settings/update returned -32000 on default sync, next turn/start
    // MUST explicitly send collaborationMode: default + dangerFullAccess.
    await f.session.send({ id: "t-fb-2", text: "build" }, f.emit);
    expect(f.frames("turn/start")[1]?.params).toMatchObject({
      collaborationMode: { mode: "default" },
      sandboxPolicy: { type: "dangerFullAccess" },
      approvalPolicy: "never",
    });

    // And thread/settings/update must NOT have been permanently disabled by -32602 / -32000.
    const updatesBefore = f.frames("thread/settings/update").length;
    await f.session.select!("effort", "high");
    expect(f.frames("thread/settings/update").length).toBeGreaterThan(updatesBefore);
  });

  test("sendQueuedNow does not turn/steer into an in-flight Plan turn after switching to Agent", async () => {
    const f = await createCustomFixture(
      `
      if (method === "turn/interrupt") {
        ok({});
        event("turn/completed", { turn: { id: params.turnId, status: "interrupted" } });
        continue;
      }
      if (method === "turn/steer") {
        ok({ turnId: params.expectedTurnId });
        continue;
      }
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          // Hold turn 1 open until interrupted.
          continue;
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      { sessionOpts: { settings: { mode: "plan", permission: "bypassPermissions" } } },
    );

    const first = f.session.send({ id: "t-steer-1", text: "hold in plan" }, f.emit);
    await until(() => f.frames("turn/start").length === 1);
    await Bun.sleep(20);

    // Switch from Plan to Agent while Plan turn is still running, then send a "now" message.
    await f.session.select!("mode", "agent");
    const second = f.session.send({ id: "t-steer-2", text: "run in agent", now: true }, f.emit);
    await Promise.all([first, second]);

    expect(f.frames("turn/steer")).toHaveLength(0);
    expect(f.frames("turn/interrupt").length).toBeGreaterThanOrEqual(1);
    const turnStarts = f.frames("turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[0]?.params).toMatchObject({
      collaborationMode: { mode: "plan" },
      sandboxPolicy: { type: "readOnly" },
    });
    expect(turnStarts[1]?.params).toMatchObject({
      collaborationMode: { mode: "default" },
      sandboxPolicy: { type: "dangerFullAccess" },
    });
  });

  test("readOnlyTurn recalculates per sub-turn instead of latching read-only across async-question continuation", async () => {
    const f = await createCustomFixture(
      `
      if (method === "turn/start") {
        const turnId = "srv-" + (++turnSeq);
        ok({ turn: { id: turnId } });
        event("turn/started", { turn: { id: turnId } });
        if (turnSeq === 1) {
          event("item/completed", {
            turnId,
            item: {
              id: "aq-mode-1",
              type: "agentMessage",
              text: "Switch to agent?",
              delivery: "async",
              questions: [{ title: "Proceed?", options: ["Yes"] }],
            },
          });
        } else {
          event("item/completed", { turnId, item: { id: "m-2", type: "agentMessage", text: "Done" } });
        }
        event("turn/completed", { turn: { id: turnId, status: "completed" } });
        continue;
      }
      `,
      { sessionOpts: { settings: { mode: "plan", permission: "bypassPermissions" } } },
    );

    const turnPromise = f.session.send({ id: "t-sub-ro", text: "start in plan" }, f.emit);
    await until(() =>
      f.events.some((e) => e.type === "interactionRequested" && e.request.type === "question"),
    );
    const req = f.events.find(
      (e): e is Extract<KernelEvent, { type: "interactionRequested" }> =>
        e.type === "interactionRequested",
    )!;

    // Switch to Agent before answering the async question (same outer turn, next sub-turn).
    await f.session.select!("mode", "agent");
    await f.session.answer!(req.request.id, { type: "question", picks: [["Yes"]] });
    await turnPromise;

    const turnStarts = f.frames("turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[0]?.params).toMatchObject({
      collaborationMode: { mode: "plan" },
      sandboxPolicy: { type: "readOnly" },
    });
    expect(turnStarts[1]?.params).toMatchObject({
      collaborationMode: { mode: "default" },
      sandboxPolicy: { type: "dangerFullAccess" },
    });
  });
});
