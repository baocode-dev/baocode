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

test("Codex workers are separate from the parent turn, publish typed swarm status and restore through thread history", async () => {
  const { host, create, emit, events } = fixture(`
    if(method==="turn/start") {
      start();
      const spawn={id:"sp",type:"collabAgentToolCall",tool:"spawnAgent",status:"completed",receiverThreadIds:["child"],
        prompt:"Check this",model:"worker-model",agentsStates:{child:{status:"running"}}};
      event("item/completed",{threadId,turnId,item:spawn});
      event("item/completed",{threadId:"child",turnId:"work",item:{type:"agentMessage",text:"worker-only",id:"c1"}});
      event("turn/completed",{threadId:"child",turn:{id:"work",status:"completed"}});
      event("item/completed",{threadId,turnId,item:{...spawn,id:"w",tool:"wait",agentsStates:{child:{status:"completed",message:"all done"}}}});
      finish();continue;
    }
    if(method==="thread/list") {ok({data:[{id:"child",parentThreadId:"primary",agentNickname:"Pine",model:"worker-model",status:{type:"idle"}}]});continue;}
    if(method==="thread/read") {ok({thread:{id:threadId,parentThreadId:"primary"}});continue;}
    if(method==="thread/turns/list") {ok({data:[{id:"work",items:[{id:"c1",type:"agentMessage",text:"worker-only"}]}]});continue;}
  `);
  const s = await create();
  await s.send({ id: "root", text: "use worker" }, emit);
  const agents = events.filter((e) => e.type === "itemUpserted" && e.item.t === "agent");
  expect(agents[0]).toMatchObject({
    item: { status: "running", prompt: "Check this", model: "worker-model" },
  });
  expect(agents.at(-1)).toMatchObject({ item: { status: "succeeded", result: "worker-only" } });
  expect(events.filter((e) => e.type === "turnEnded")).toHaveLength(1);
  expect(JSON.stringify(events.filter((e) => e.type === "itemCompleted"))).not.toContain(
    "worker-only",
  );
  expect(events.filter((e) => e.type === "swarmReported").at(-1)).toMatchObject({
    swarm: {
      swarmId: "primary",
      members: [
        { role: "coordinator" },
        { role: "worker", conversationId: "child", status: "stopped" },
      ],
    },
  });
  const restored = await plugin.restoreSwarm!(host, {
    sessionId: "local",
    remoteSessionId: "primary",
  });
  expect(restored).toMatchObject({
    swarmId: "primary",
    members: [{ role: "coordinator" }, { name: "Pine", conversationId: "child" }],
  });
  const steps = await plugin.readSwarmTranscript!(host, { conversationId: "child" });
  expect(steps).toMatchObject([{ kind: "reply", detail: "worker-only" }]);
});

test("remote command paths cannot cause reads from the desktop, and explicit empty command lists stay empty", async () => {
  const { dir, create, frames, states, emit } = fixture();
  const path = dir + "/SKILL.md";
  await Bun.write(path, "desktop-only");
  const brief = {
    files: [],
    skills: [{ name: "demo", text: "Summary", path }],
    commands: [{ name: "demo", path }],
  };
  const s = await create({
    brief,
    workspace: { folders: [], tools: [] },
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
