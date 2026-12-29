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
} from "@baocode/kernel-sdk";
import { codexAccountStoreFor, codexAccountsHandler } from "../src/accounts.ts";
import { redactDiagnostics } from "../src/connection.ts";
import plugin from "../src/index.ts";
import { DEFAULT_MODELS, setModelRetryDelaysForTest } from "../src/models.ts";

const cleanup: Array<() => Promise<void>> = [];
afterEach(async () => {
  setModelRetryDelaysForTest();
  for (const dispose of cleanup.splice(0)) await dispose();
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
for await (const line of createInterface({ input: process.stdin })) {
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
      if (process.env.DELAY_START) await Bun.sleep(90);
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
        await Bun.sleep(80);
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
  const binaryPath = join(dir, "app-server.ts");
  const log = join(dir, "requests.jsonl");
  writeFileSync(binaryPath, "#!" + process.execPath + "\n" + fixtureScript(), { mode: 0o755 });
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
    rmSync(dir, { recursive: true, force: true });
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

  test("Plan mode omits collaborationMode instead of sending a placeholder model when catalog fails", async () => {
    const { send, requests } = await make({ permissionMode: "plan" }, false, {
      FAIL_MODEL_LIST: "1",
    });
    await send("plan");
    const [params] = requests("turn/start").map((m) => m.params);
    expect(params.model).toBeUndefined();
    expect(params.collaborationMode).toBeUndefined();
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
    expect(requests("thread/start")[0].params.config).toEqual({ model_context_window: 872_000 });

    await session.select!("context", "1000000");
    expect(states.at(-1)?.contextSize?.selected).toBe("1000000");
    expect(states.at(-1)?.contextWindow).toBe(1_000_000);

    await send("second");
    expect(requests("thread/unsubscribe")).toHaveLength(1);
    expect(requests("thread/unsubscribe")[0].params).toEqual({ threadId: "thread-1" });
    expect(requests("thread/resume")).toHaveLength(1);
    expect(requests("thread/resume")[0].params).toMatchObject({
      threadId: "thread-1",
      config: { model_context_window: 1_000_000 },
    });

    await session.select!("context", "default");
    await send("third");
    expect(requests("thread/unsubscribe")).toHaveLength(2);
    expect(requests("thread/resume")).toHaveLength(2);
    expect(requests("thread/resume")[1].params.config).toBeUndefined();
  });

  test("uses host config contextWindow fallback, retries when server rejects config, and skips unsubscribe on ephemeral threads", async () => {
    const fallback = await make({}, false, { REJECT_CONFIG: "1" });
    fallback.host.config.contextWindow = 872_000;
    await fallback.send("first");
    expect(fallback.requests("thread/start")).toHaveLength(2);
    expect(fallback.requests("thread/start")[0].params.config).toEqual({
      model_context_window: 872_000,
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
  function makeAccountFixture() {
    const dir = mkdtempSync(join(tmpdir(), "codex-acct-switch-"));
    const pluginDataDir = join(dir, "plugin-data");
    const logPath = join(dir, "rpc.jsonl");
    const script = join(dir, "fake-codex.mjs");
    writeFileSync(
      script,
      String.raw`
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
const log = (entry) => appendFileSync(process.env.TEST_LOG, JSON.stringify({ codexHome: process.env.CODEX_HOME, pid: process.pid, ...entry }) + "\n");
let tid;
let counter = 0;
const finishTimers = new Map();
for await (const line of createInterface({ input: process.stdin })) {
  const { method, params, id } = JSON.parse(line);
  if (id == null) continue;
  log({ method, params });
  const reply = (result) => send({ id, result });
  switch (method) {
    case "initialize":
      if (process.env.DELAY_INIT_HOME && (process.env.CODEX_HOME ?? "").includes(process.env.DELAY_INIT_HOME)) {
        await Bun.sleep(100);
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
    default: reply({}); break;
  }
}
`,
      "utf8",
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
    const host = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir,
      locale: "en",
      config: {
        binaryPath: process.execPath,
        extraArgs: script,
      },
      secrets: {},
      proxyEnv: {},
      env: hostEnv,
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
      log() {},
      async openUrl() { return true; },
      async beforeEdit() {},
      async afterEdit() {},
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

    // Wrap script in a tiny executable shim since extraArgs are appended after `app-server --stdio`.
    const shim = join(dir, "codex-shim");
    writeFileSync(
      shim,
      `#!${process.execPath}\nawait import(${JSON.stringify(script)});\n`,
      { mode: 0o755 },
    );
    host.config = { binaryPath: shim };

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
    const session = plugin.createSession({
      instanceId: "inst-acct",
      sessionId: "shared-acct",
      cwd: dir,
      accountId: slotA.id,
      settings: {},
      host,
      emit,
    } as unknown as KernelSessionContext);

    cleanup.push(async () => {
      await session.dispose?.();
      rmSync(dir, { recursive: true, force: true });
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

    return { dir, host, hostEnv, store, slotA, slotB, session, emit, events, states, reportedAccounts, readLogs, send };
  }

  test("manual activate on idle connected session restarts on new CODEX_HOME without thread/resume and emits accountSwitched", async () => {
    const f = makeAccountFixture();
    await f.send("hello on A", "t1");
    const homeA = f.store.slotCodexHome(f.slotA.id);
    const homeB = f.store.slotCodexHome(f.slotB.id);
    expect(f.readLogs().filter((l) => l.method === "turn/start")[0]?.codexHome).toBe(homeA);

    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    await Bun.sleep(40);

    expect(f.events.some((e) => e.type === "accountSwitched" && e.name === "Codex")).toBe(true);
    expect(f.states.some((s) => s.sessionId === null)).toBe(true);

    await f.send("hello on B", "t2");
    const logs = f.readLogs();
    const turnStarts = logs.filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[1]?.codexHome).toBe(homeB);
    expect(logs.filter((l) => l.method === "thread/resume")).toHaveLength(0);
  });

  test("manual activate on pre-warmed session switches CODEX_HOME before the first message", async () => {
    const f = makeAccountFixture();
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
    const f = makeAccountFixture();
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

  test("auto-failover switches account on usage limit with handoff context in non-manual strategy", async () => {
    const f = makeAccountFixture();
    f.store.setBalanceStrategy("fill-first");
    f.hostEnv.FAIL_HOME_SUBSTR = f.slotA.id;
    const homeB = f.store.slotCodexHome(f.slotB.id);

    await f.send("run task", "t1");

    const ended = f.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(ended?.type === "turnEnded" ? ended.interrupted : true).toBe(false);
    expect(f.store.toSnapshot().accounts.find((a) => a.id === f.slotA.id)?.status).toBe("limited");
    expect(f.store.activeAccountId).toBe(f.slotB.id);
    expect(f.events.some((e) => e.type === "accountSwitched")).toBe(true);

    const retryTurn = f.readLogs().filter((l) => l.method === "turn/start").at(-1);
    expect(retryTurn?.codexHome).toBe(homeB);
    const inputText = String((retryTurn?.params?.input as Array<{ text?: string }> | undefined)?.[0]?.text ?? "");
    expect(inputText).toContain("earlier question");
    expect(inputText).toContain("earlier answer");
  });

  test("manual strategy and exhausted pools surface the error without looping", async () => {
    // Manual strategy: marks A limited, does not auto-switch to B.
    const manual = makeAccountFixture();
    manual.store.setBalanceStrategy("manual");
    manual.hostEnv.FAIL_HOME_SUBSTR = manual.slotA.id;
    await manual.send("run task", "t1");
    const manualEnded = manual.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(manualEnded?.type === "turnEnded" ? manualEnded.interrupted : false).toBe(true);
    expect(manual.store.toSnapshot().accounts.find((a) => a.id === manual.slotA.id)?.status).toBe("limited");
    expect(manual.store.activeAccountId).toBe(manual.slotA.id);
    expect(manual.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(1);

    // Exhausted pool under fill-first: tries A and B once each, then stops cleanly.
    const exhausted = makeAccountFixture();
    exhausted.store.setBalanceStrategy("fill-first");
    exhausted.hostEnv.FAIL_HOME_SUBSTR = "accounts";
    await exhausted.send("run task", "t1");
    const exhaustedEnded = exhausted.events.find((e) => e.type === "turnEnded" && e.turnId === "t1");
    expect(exhaustedEnded?.type === "turnEnded" ? exhaustedEnded.interrupted : false).toBe(true);
    expect(exhausted.readLogs().filter((l) => l.method === "turn/start")).toHaveLength(2);
    expect(exhausted.store.toSnapshot().accounts.every((a) => a.status === "limited")).toBe(true);
  });

  test("consecutive mid-turn failover (A -> B -> C) preserves progress and marks in-flight commands as not completed", async () => {
    const f = makeAccountFixture();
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

    await f.send("run multi-step", "t1");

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
  });

  test("syncAccountBeforeTurn injects full handoff and replaces stale incremental Dart handoff", async () => {
    const f = makeAccountFixture();
    await f.send("first on A", "t1");
    f.store.setBalanceStrategy("fill-first");
    f.store.markSlotLimited(f.slotA.id, Date.now() + 60_000, "usage limit");

    const staleIncremental =
      "<system-reminder>\nThis conversation went on with another model since you last took part in it. What was said and done since follows, as JSON, for you to take it up from.\n</system-reminder>";
    await f.send("follow up", "t2", [staleIncremental]);

    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotB.id));
    const texts = ((turnStarts[1]?.params?.input as Array<{ text?: string }> | undefined) ?? []).map(
      (i) => i.text ?? "",
    );
    const joined = texts.join("\n");
    expect(joined).toContain("earlier question");
    expect(joined).toContain("earlier answer");
    expect(joined).not.toContain("This conversation went on with another model");
  });

  test("streaming switch A -> B -> A clears pendingAccountSwitch and keeps session on A", async () => {
    const f = makeAccountFixture();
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
    const f = makeAccountFixture();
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
    const f = makeAccountFixture();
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
    const f = makeAccountFixture();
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
    const f = makeAccountFixture();
    const turnPromise = f.send("HOLD_STREAM", "t1");
    await Bun.sleep(20);
    await codexAccountsHandler.activate!(f.host, f.slotB.id, new AbortController().signal);
    // Disable B before turn 1 finishes.
    await codexAccountsHandler.setEnabled!(f.host, f.slotB.id, false, new AbortController().signal);
    await turnPromise;
    await Bun.sleep(40);

    await f.send("next turn", "t2");
    const turnStarts = f.readLogs().filter((l) => l.method === "turn/start");
    expect(turnStarts).toHaveLength(2);
    expect(turnStarts[0]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
    expect(turnStarts[1]?.codexHome).toBe(f.store.slotCodexHome(f.slotA.id));
  });
});
