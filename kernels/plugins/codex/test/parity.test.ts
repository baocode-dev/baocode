import { test, expect } from "bun:test";
import { fixture } from "./harness.ts";
import plugin from "../src/index.ts";

test("explicit skill commands expand once, preserve quoted arguments and never leak their body into the user bubble", async () => {
  const { dir, create, frames, events, states, emit } = fixture();
  const path = dir + "/SKILL.md";
  await Bun.write(
    path,
    "---\nname: translate\ndisable-model-invocation: true\n---\nDo $1 / $ARGUMENTS[1] for ${CLAUDE_SESSION_ID} in ${CLAUDE_SKILL_DIR}",
  );
  const brief = {
    files: [],
    skills: [],
    commands: [
      { name: "translate", path, isSkill: true, description: "Translate" },
      { name: "review", path },
    ],
  };
  const s = await create({ brief });
  await s.send({ id: "command", text: '/translate "two words" $1' }, emit);
  expect(states[0].commands?.map((c) => c.name).filter((n) => n === "review")).toHaveLength(1);
  expect(states[0].commands?.some((c) => c.name === "translate")).toBe(true);
  const request = frames("turn/start")[0].params.input[0].text;
  expect(request).toContain("Do two words / $1 for primary in " + dir);
  expect(request).not.toContain("disable-model-invocation");
  expect(JSON.stringify(events)).not.toContain("Do two words");
  const isolated = await create({ brief: { ...brief, ownPrompt: true } });
  await isolated.send({ id: "private", text: "/translate hi" }, emit);
  expect(frames("turn/start")[1].params.input[0].text).toBe("/translate hi");
});

test("Codex workers publish a single swarm representation with monotonic seq and consistent naming", async () => {
  const { host, create, emit, events } = fixture(`
    if(method==="turn/start") {
      start();
      const spawn={id:"sp",type:"collabAgentToolCall",tool:"spawnAgent",status:"completed",receiverThreadIds:["child"],
        prompt:"Check this",model:"worker-model",agentsStates:{child:{status:"running"}}};
      event("item/completed",{threadId,turnId,item:spawn});
      event("item/started",{threadId:"child",turnId:"work",item:{type:"commandExecution",id:"cmd1",command:"ls"}});
      event("item/completed",{threadId:"child",turnId:"work",item:{type:"agentMessage",text:"worker-only",id:"c1"}});
      event("turn/completed",{threadId:"child",turn:{id:"work",status:"completed"}});
      event("item/completed",{threadId,turnId,item:{...spawn,id:"w",tool:"wait",agentsStates:{child:{status:"completed",message:"all done"}}}});
      finish();continue;
    }
    if(method==="thread/list") {ok({data:[{id:"child",parentThreadId:"primary",model:"worker-model",status:{type:"idle"}}]});continue;}
    if(method==="thread/read") {ok({thread:{id:threadId,parentThreadId:"primary"}});continue;}
    if(method==="thread/turns/list") {ok({data:[{id:"work",items:[
      {id:"cmd-bad",type:"commandExecution",command:"echo hi",aggregatedOutput:{nested:true},status:"completed"},
      {id:"c1",type:"agentMessage",text:"worker-only"}
    ]}]});continue;}
  `);
  const s = await create();
  await s.send({ id: "root", text: "use worker" }, emit);
  // No duplicate itemUpserted agent cards alongside swarmReported.
  expect(events.filter((e) => e.type === "itemUpserted" && e.item.t === "agent")).toHaveLength(0);
  expect(events.filter((e) => e.type === "turnEnded")).toHaveLength(1);
  expect(JSON.stringify(events.filter((e) => e.type === "itemCompleted"))).not.toContain(
    "worker-only",
  );
  const swarmEvents = events.filter((e) => e.type === "swarmReported");
  const lastSwarm = swarmEvents.at(-1)?.swarm as {
    swarmId: string;
    members: Array<{ name: string; role: string; conversationId: string; status: string }>;
    messages: Array<{ agent: string; text: string; seq: number }>;
  };
  expect(lastSwarm).toMatchObject({
    swarmId: "primary",
    members: [
      { role: "coordinator" },
      { role: "worker", name: "worker-child", conversationId: "child", status: "stopped" },
    ],
  });
  // Tool activity ("ls") must never leak into swarm board messages.
  expect(lastSwarm.messages.some((m) => m.text === "ls")).toBe(false);
  expect(lastSwarm.messages.map((m) => m.text)).toContain("worker-only");
  const firstSeq = lastSwarm.messages[0]!.seq;
  expect(firstSeq).toBeGreaterThanOrEqual(1);

  // Restore uses the exact same canonical worker name.
  const restored = await plugin.restoreSwarm!(host, {
    sessionId: "local",
    remoteSessionId: "primary",
  });
  expect(restored).toMatchObject({
    swarmId: "primary",
    members: [{ role: "coordinator" }, { name: "worker-child", conversationId: "child" }],
  });

  // Non-string aggregatedOutput must not be forwarded as detail.
  const steps = await plugin.readSwarmTranscript!(host, { conversationId: "child" });
  expect(steps[0]).toMatchObject({ kind: "tool", title: "echo hi" });
  expect("detail" in steps[0]!).toBe(false);
  expect(steps[1]).toMatchObject({ kind: "reply", detail: "worker-only" });

  // A second turn must allocate a strictly higher seq.
  await s.send({ id: "root2", text: "use worker again" }, emit);
  const nextSwarm = events.filter((e) => e.type === "swarmReported").at(-1)?.swarm as {
    messages: Array<{ seq: number }>;
  };
  expect(nextSwarm.messages.length).toBeGreaterThan(0);
  expect(nextSwarm.messages[0]!.seq).toBeGreaterThan(firstSeq);
});

test("remote command paths cannot cause reads from the desktop even without empty workspace.tools", async () => {
  const { dir, create, frames, states, emit } = fixture();
  const path = dir + "/SKILL.md";
  await Bun.write(path, "desktop-only");
  const brief = {
    files: [],
    skills: [{ name: "demo", text: "Summary", path }],
    commands: [{ name: "demo", path }],
  };
  // Deliberately omit workspace.tools: [] — remote MCP bridge alone must block local reads.
  const s = await create({
    brief,
    mcpServers: [{ name: "remote", type: "http", url: "http://127.0.0.1:1" }],
  });
  await s.send({ id: "remote", text: "/demo help" }, emit);
  const request = frames("turn/start")[0].params.input[0].text;
  expect(request).toContain(path);
  expect(request).not.toContain("desktop-only");
  await create({ brief: { ...brief, commands: [] } });
  expect(states.at(-1)?.commands?.some((c) => c.name === "demo")).toBe(false);
});

test("interruption after the completed plan item still never offers a runnable draft", async () => {
  const { create, emit, events, frames } = fixture(`
    if (method==="turn/start") {
      start();
      event("item/completed",{threadId,turnId,item:{type:"plan",id:"p",text:"Unfinished"}});
      finish("interrupted");continue;
    }
  `);
  const s = await create({ permissionMode: "plan", switches: { planCards: true } });
  await s.send({ id: "a", text: "plan" }, emit);
  await s.startBuilding!();
  expect(
    events.some(
      (e) => e.type === "itemUpserted" && e.item.t === "plan" && e.item.status === "awaiting",
    ),
  ).toBe(false);
  expect(frames("turn/start")).toHaveLength(1);
});

test("MCP relaunch keeps the thread, waits to send and refuses active turns and host bridges", async () => {
  const { create, emit, frames, events } = fixture(`
    if(method==="mcpServerStatus/list"){
      const disabled=process.argv.includes("mcp_servers.notes.enabled=false");
      ok({data:[...(disabled?[]:[{name:"notes",runtimeStatus:"connected",tools:{find:{}}}]),{name:"remote",runtimeStatus:"connected"}]});continue;
    }
    if(method==="turn/start" && params.input[0].text==="pause"){ start();continue; }
    if(method==="thread/resume") {ok({thread:{id:threadId},model:"local"});continue;}
  `);
  const s = await create({
    mcpServers: [{ name: "remote", type: "http", url: "http://127.0.0.1:1" }],
  });
  await s.send({ id: "1", text: "first" }, emit);
  const toggle = (name: string, enabled: boolean) =>
    s.mcp!({ action: "setEnabled", name, enabled });
  await s.mcp!({ action: "refresh" });
  expect(await toggle("remote", false)).toEqual({ ok: false });
  expect(await toggle("unknown", false)).toEqual({ ok: false });
  expect(await toggle("notes", false)).toMatchObject({ ok: true });
  await s.send({ id: "2", text: "after" }, emit);
  expect(frames("thread/start")).toHaveLength(1);
  expect(frames("thread/resume").map((m) => m.params.threadId)).toEqual(["primary"]);
  expect(frames("turn/start").map((m) => m.params.threadId)).toEqual(["primary", "primary"]);
  const pending = s.send({ id: "3", text: "pause" }, emit);
  expect(await toggle("notes", true)).toEqual({ ok: false });
  await s.cancel!();
  await pending;
  expect(events.filter((e) => e.type === "turnEnded").map((e) => e.interrupted)).toEqual([
    false,
    false,
    true,
  ]);
});

test("a removed account cannot silently send using ambient CLI credentials", async () => {
  const { create, emit, events, frames } = fixture();
  const session = await create({ accountId: "gone" });
  await session.send({ id: "never", text: "private" }, emit);
  expect(frames("turn/start")).toHaveLength(0);
  expect(events.some((e) => e.type === "turnEnded" && e.interrupted)).toBe(true);
});

test("a selected account stays bound on release and resume even if the active account changes", async () => {
  const { dir, create, emit, frames, host } = fixture(`
    if(method==="thread/start" || method==="thread/resume") {
      const normalized = (process.env.CODEX_HOME || "").replaceAll("\\\\", "/");
      const expected = normalized.endsWith("/accounts/A/codex-home");
      if(!expected) {fail("Wrong account: " + normalized);continue;}
      ok({thread:{id:"first"}});continue;
    }
  `);
  const { mkdirSync, writeFileSync } = await import("node:fs");
  for (const name of ["A", "B"])
    mkdirSync(dir + "/accounts/" + name + "/codex-home", { recursive: true });
  writeFileSync(
    dir + "/accounts.json",
    JSON.stringify({ activeAccountId: "A", accounts: [{ id: "A" }, { id: "B" }] }),
  );
  const session = await create({ accountId: "A" });
  await session.send({ id: "one", text: "start" }, emit);
  await session.release!();
  const { codexAccountStoreFor } = await import("../src/accounts.ts");
  const store = codexAccountStoreFor(host);
  store.activate("B");
  await session.send({ id: "two", text: "continue" }, emit);
  expect(frames("thread/resume")).toHaveLength(1);
  expect(frames("turn/start").map((f) => f.params.threadId)).toEqual(["first", "first"]);
});

test("a missing explicit CODEX_HOME explains why the CLI cannot start", async () => {
  const { dir, host, create, emit, events, frames } = fixture();
  host.env.CODEX_HOME = dir + "/does-not-exist";
  const s = await create();
  await s.send({ id: "missing", text: "hello" }, emit);
  expect(frames("turn/start")).toHaveLength(0);
  expect(JSON.stringify(events)).toContain("CODEX_HOME");
});
