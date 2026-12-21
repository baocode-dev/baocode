import { test, expect } from "bun:test";
import { fixture } from "./harness.ts";

test("paged history, fork boundaries, rename and revert use Codex turn IDs without replaying side effects", async () => {
  const { create, emit, events, states, frames } = fixture(`
    if (method==="thread/resume") {
      ok({thread:{id:threadId,historyMode:"paginated",turns:[]},turnsBackwardsCursor:"last"}); continue;
    }
    if (method==="thread/turns/list") {
      const recent = params.cursor==="last";
      const key = recent ? "B" : "A";
      ok({data:[{id:"server-"+key,status:"completed",items:[
        {type:"userMessage",id:"m-"+key,clientId:"user-"+key,content:[{type:"text",text:key}]},
        {type:"fileChange",id:"file-"+key,status:"completed",changes:[{path:"x",diff:"new",kind:{type:"add"}}]},
        {type:"agentMessage",id:"reply-"+key,text:"done"}
      ]}],nextCursor:recent?"old":null}); continue;
    }
    if (method==="thread/fork") {ok({thread:{id:"copy",cwd:"/tmp",updatedAt:1234}});continue;}
    if (method==="thread/name/set" || method==="thread/revert") {ok();continue;}
  `);
  const session = await create({ resume: { id: "s", cwd: "/tmp", updatedAt: 0, title: "prev" } });
  await session.prepare!(emit);
  expect(states.some((s) => s.hasEarlierHistory)).toBe(true);
  await Promise.all([session.loadEarlier!(), session.loadEarlier!()]);
  expect(frames("thread/turns/list")).toHaveLength(2);
  const pages = events.filter((e) => e.type === "historyPrepended");
  expect(pages.map((p) => p.items[0].id)).toEqual(["user-B", "user-A"]);
  expect(events.some((e) => e.type === "fileEdited" || e.type === "turnStarted")).toBe(false);
  await session.rename!("Mine");
  expect(await session.fork!({ title: "Side", before: "user-B" })).toMatchObject({
    id: "copy",
    title: "Side",
  });
  expect(frames("thread/fork")[0].params).toMatchObject({
    threadId: "s",
    beforeTurnId: "server-B",
  });
  expect(frames("thread/name/set").map((m) => m.params.name)).toEqual(["Mine", "Side"]);
  expect(await session.rewind!({ itemId: "user-B", index: 3, turns: 1, lastSeen: "user-A" })).toBe(
    false,
  );
  expect(await session.rewind!({ itemId: "user-B", index: 3, turns: 1, lastSeen: "user-B" })).toBe(
    true,
  );
  expect(frames("thread/revert").map((m) => m.params)).toEqual([
    { threadId: "s", beforeTurnId: "server-B" },
  ]);
  expect(frames("thread/rollback")).toHaveLength(0);
});

test("shared chats and process releases never replay or rebill saved history", async () => {
  const { create, frames, emit, events } = fixture(`
    if(method==="thread/resume") {
      ok({model:"previous",thread:{id:threadId,historyMode:"paginated"},turnsBackwardsCursor:"last"});
      continue;
    }
  `);
  const s = await create({
    sessionId: "shared",
    resume: { id: "original", title: "chat", cwd: "/tmp", updatedAt: 0 },
  });
  await s.send({ id: "a", text: "hello" }, emit);
  await s.release!();
  await s.send({ id: "b", text: "again" }, emit);
  expect(frames("thread/resume").map((r) => r.params.excludeTurns)).toEqual([true, true]);
  expect(frames("turn/start").map((r) => r.params.model)).toEqual(["previous", "previous"]);
  expect(frames("thread/turns/list")).toHaveLength(0);
  expect(events.some((e) => e.type === "historyPrepended")).toBe(false);
});

test("a failed native revert never sends a second mutation or removes an item", async () => {
  const { create, emit, events, frames } = fixture(`
    if(method==="thread/start"){ok({thread:{id:threadId,historyMode:"paginated"}});continue;}
    if(method==="thread/revert"){fail("busy");continue;}
  `);
  const s = await create();
  await s.send({ id: "a", text: "first" }, emit);
  expect(await s.rewind!({ itemId: "a", turns: 1, index: 0 })).toBe(false);
  expect(frames("thread/revert")).toHaveLength(1);
  expect(frames("thread/rollback")).toHaveLength(0);
  expect(events.some((e) => e.type === "rewound")).toBe(false);
});
