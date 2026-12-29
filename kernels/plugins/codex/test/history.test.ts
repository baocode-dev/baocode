import { test, expect, describe } from "bun:test";
import { fixture, until } from "./harness.ts";
import plugin from "../src/index.ts";
import {
  commandDisplay,
  parseSearchResults,
  renderHistoryTurn,
  unwrapShellCommand,
  type Row,
} from "../src/history.ts";
import { extractAgentMessageDisplay, visibleMessage } from "../src/items.ts";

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

test("turn/steer multiple userMessages in one turn still allow rewind and reject stale lastSeen", async () => {
  const { create, emit, frames } = fixture(`
    if (method==="thread/resume") {
      ok({thread:{id:threadId,historyMode:"paginated",turns:[
        {id:"server-1",status:"completed",items:[
          {type:"userMessage",id:"m-1",clientId:"u-1",content:[{type:"text",text:"one"}]},
          {type:"agentMessage",id:"a-1",text:"r1"},
        ]},
        {id:"server-2",status:"completed",items:[
          {type:"userMessage",id:"m-2a",clientId:"u-2a",content:[{type:"text",text:"two"}]},
          {type:"userMessage",id:"m-2b",clientId:"u-2b",content:[{type:"text",text:"steer"}]},
          {type:"agentMessage",id:"a-2",text:"r2"},
        ]},
      ]}}); continue;
    }
    if (method==="thread/revert") {ok();continue;}
  `);
  const s = await create({ resume: { id: "s", cwd: "/tmp", updatedAt: 0, title: "steered" } });
  await s.prepare!(emit);
  // Stale lastSeen from earlier turn must still be rejected.
  expect(await s.rewind!({ itemId: "u-2a", index: 2, turns: 1, lastSeen: "u-1" })).toBe(false);
  // Steered user message inside the latest turn must be accepted.
  expect(await s.rewind!({ itemId: "u-2a", index: 2, turns: 1, lastSeen: "u-2b" })).toBe(true);
  expect(frames("thread/revert").map((m) => m.params)).toEqual([
    { threadId: "s", beforeTurnId: "server-2" },
  ]);
});

test("prependHistory preserves chronological order when pages overlap existing turns", async () => {
  const { create, emit, frames } = fixture(`
    if (method==="thread/resume") {
      ok({thread:{id:threadId,historyMode:"legacy",turns:[
        {id:"server-B",status:"completed",items:[
          {type:"userMessage",id:"m-B",clientId:"user-B",content:[{type:"text",text:"B"}]},
        ]},
      ]},turnsBackwardsCursor:"p1"}); continue;
    }
    if (method==="thread/turns/list") {
      ok({data:[
        {id:"server-B",status:"completed",items:[
          {type:"userMessage",id:"m-B",clientId:"user-B",content:[{type:"text",text:"B"}]},
        ]},
        {id:"server-A",status:"completed",items:[
          {type:"userMessage",id:"m-A",clientId:"user-A",content:[{type:"text",text:"A"}]},
        ]},
      ],nextCursor:null}); continue;
    }
    if (method==="thread/rollback") {ok();continue;}
  `);
  const s = await create({ resume: { id: "s", cwd: "/tmp", updatedAt: 0, title: "overlap" } });
  await s.prepare!(emit);
  await s.loadEarlier!();
  // user-B must remain the latest turn (index 1, turns=1), not moved ahead of user-A.
  expect(await s.rewind!({ itemId: "user-B", index: 1, turns: 1, lastSeen: "user-B" })).toBe(true);
  expect(frames("thread/rollback").map((m) => m.params)).toEqual([{ threadId: "s", numTurns: 1 }]);
});

test("loadEarlier finally does not clear loadingHistory after a thread switch", async () => {
  const { create, emit, states, frames } = fixture(`
    if (method==="thread/resume") {
      ok({thread:{id:threadId,historyMode:"paginated",turns:[]},turnsBackwardsCursor:"old"}); continue;
    }
    if (method==="thread/turns/list") {
      setTimeout(() => ok({data:[],nextCursor:null}), 120);
      continue;
    }
  `);
  const s = await create({ resume: { id: "s1", cwd: "/tmp", updatedAt: 0, title: "one" } });
  await s.prepare!(emit);
  const inFlight = s.loadEarlier!();
  await until(() => frames("thread/turns/list").length === 1);
  states.length = 0;
  await s.release!();
  // Re-open on a different client; the stale page returning later must not clobber state.
  await s.send({ id: "t1", text: "/new" }, emit);
  await inFlight;
  const resetAfterRelease = states.filter((st) => st.loadingHistory === false);
  // The only false emission came from release(), not from the stale thread/turns/list finally.
  expect(resetAfterRelease.length).toBeLessThanOrEqual(1);
});

test("older CLIs rejecting sortKey and excludeTurns with -32602 fall back cleanly", async () => {
  const { host, create, emit, frames } = fixture(`
    if (method==="thread/list" && params.sortKey !== undefined) {
      fail("unknown field sortKey"); continue;
    }
    if (method==="thread/list") {
      ok({data:[{id:"t-old",cwd:"/tmp",updatedAt:10,preview:"Legacy thread"}],nextCursor:null}); continue;
    }
    if (method==="thread/resume" && params.excludeTurns) {
      fail("unknown field excludeTurns"); continue;
    }
    if (method==="thread/resume") {
      ok({thread:{id:threadId,turns:[]}}); continue;
    }
  `);
  const sessions = await plugin.catalog!.sessionsIn!("/tmp", host);
  expect(sessions.map((s) => s.id)).toEqual(["t-old"]);
  expect(frames("thread/list").map((f) => f.params.sortKey)).toEqual(["updated_at", undefined]);

  const s = await create({
    sessionId: "shared",
    resume: { id: "t-old", cwd: "/tmp", updatedAt: 10, title: "Legacy thread" },
  });
  await s.prepare!(emit);
  expect(frames("thread/resume").map((f) => f.params.excludeTurns)).toEqual([true, undefined]);
});

describe("commandDisplay and shell/rg parsing", () => {
  test("safely unwraps single/double-quoted PowerShell -Command without mangling multi-segment quotes", () => {
    expect(unwrapShellCommand(`powershell.exe -NoProfile -Command "git status"`)).toBe("git status");
    expect(unwrapShellCommand(`pwsh -NoLogo -NoProfile -Command 'rg -n "a|b" src'`)).toBe(
      `rg -n "a|b" src`,
    );
    expect(unwrapShellCommand(`pwsh -Command 'echo ''hi'''`)).toBe(`echo 'hi'`);
    // Multi-segment quotes must NOT be stripped at the outer boundaries!
    expect(unwrapShellCommand(`pwsh -Command 'a' 'b'`)).toBe(`'a' 'b'`);
    expect(unwrapShellCommand(`pwsh -Command "a" "b"`)).toBe(`"a" "b"`);
    expect(unwrapShellCommand(`pwsh -Command "'a' 'b'"`)).toBe(`'a' 'b'`);
  });

  test("preserves Windows drive letters and line numbers in rg output while stripping CR", () => {
    const out = [
      "D:\\CodeDay\\src\\app.ts:42:10:const x = 1;\r",
      "C:/repo/lib/util.ts:7:export function foo() {}\r",
      "src/index.ts:128:return ok;\r",
      "D:\\CodeDay\\src\\only-file.ts\r",
      "",
    ].join("\n");
    expect(parseSearchResults(out)).toEqual([
      "D:\\CodeDay\\src\\app.ts:42",
      "C:/repo/lib/util.ts:7",
      "src/index.ts:128",
      "D:\\CodeDay\\src\\only-file.ts",
    ]);
  });

  test("supports rg with quoted pipe pattern, multi commandActions (read/search/listFiles), durationMs, and omits 128KB output on read cards", () => {
    // 1) Quoted pipe in rg ("a|b") wrapped in PowerShell without commandActions.
    const rgItem = commandDisplay(
      {
        type: "commandExecution",
        command: `powershell.exe -NoProfile -Command 'rg -n "a|b" src'`,
        status: "completed",
        exitCode: 0,
        durationMs: 125,
        aggregatedOutput: "D:\\CodeDay\\src\\a.ts:12:const a = 1;\r\nD:\\CodeDay\\src\\b.ts:99:const b = 2;\r\n",
      },
      true,
    );
    expect(rgItem).toEqual({
      t: "tool",
      kind: "grep",
      target: "a|b",
      path: "src",
      detail: "2 results · 125ms",
      results: ["D:\\CodeDay\\src\\a.ts:12", "D:\\CodeDay\\src\\b.ts:99"],
      status: "succeeded",
    });

    // 2) Multi-file read card omits huge 128KB raw file output.
    const hugeOutput = "x".repeat(128 * 1024);
    const readItem = commandDisplay(
      {
        type: "commandExecution",
        command: "cat a.ts b.ts",
        status: "completed",
        exitCode: 0,
        durationMs: 1400,
        aggregatedOutput: hugeOutput,
        commandActions: [
          { type: "read", path: "src/a.ts", name: "a.ts", command: "cat src/a.ts" },
          { type: "read", path: "src/b.ts", name: "b.ts", command: "cat src/b.ts" },
        ],
      },
      false,
    );
    expect(readItem).toEqual({
      t: "tool",
      kind: "read",
      target: "a.ts (+1)",
      path: "src/a.ts",
      detail: "2 files · 1.4s",
      results: ["src/a.ts", "src/b.ts"],
      status: "succeeded",
    });
    expect("output" in readItem ? readItem.output : undefined).toBeUndefined();

    // 3) listFiles action maps to listDir card.
    const listItem = commandDisplay(
      {
        type: "commandExecution",
        command: "ls src",
        status: "completed",
        exitCode: 0,
        durationMs: 40,
        aggregatedOutput: "a.ts\r\nb.ts\r\n",
        commandActions: [{ type: "listFiles", path: "src", command: "ls src" }],
      },
      true,
    );
    expect(listItem).toEqual({
      t: "tool",
      kind: "listDir",
      target: "src",
      path: "src",
      detail: "2 entries · 40ms",
      results: ["a.ts", "b.ts"],
      status: "succeeded",
    });

    // 4) Unclassified shell command unwraps PowerShell without stripping multi-segment quotes.
    const termItem = commandDisplay(
      {
        type: "commandExecution",
        command: `pwsh -NoProfile -Command 'a' 'b'`,
        status: "completed",
        exitCode: 0,
        durationMs: 50,
        aggregatedOutput: "ok\r\n",
      },
      true,
    );
    expect(termItem).toEqual({
      t: "terminal",
      command: `'a' 'b'`,
      output: "ok\n",
      status: "succeeded",
      description: "50ms",
    });
  });
});

describe("renderHistoryTurn full 19 ThreadItem variants and moderation safety", () => {
  test("extractAgentMessageDisplay handles hide/block replacements without ever leaking original text", () => {
    const hidden = {
      type: "agentMessage",
      id: "m-hide",
      text: "TOP_SECRET_ORIGINAL_HIDDEN_TEXT",
      moderation: {
        moderated: true,
        promptWellbeingResults: null,
        display: {
          mode: "hide",
          version: 1,
          replacement: { kind: "wellbeingPromptHelpline" },
        },
      },
    };
    const blockedCyber = {
      type: "agentMessage",
      id: "m-block-cyber",
      text: "TOP_SECRET_BLOCKED_CYBER_TEXT",
      moderation: {
        moderated: true,
        promptWellbeingResults: null,
        display: {
          mode: "block",
          version: 1,
          reason: { kind: "cyber", trustedAccess: true },
        },
      },
    };
    const blockedProtection = {
      type: "agentMessage",
      id: "m-block-prot",
      text: "TOP_SECRET_BLOCKED_PROTECTION_TEXT",
      moderation: {
        moderated: true,
        promptWellbeingResults: null,
        display: {
          mode: "block",
          version: 1,
          reason: { kind: "protection", protectionType: "policy_x" },
        },
      },
    };

    expect(visibleMessage(hidden)).toBeUndefined();
    expect(visibleMessage(blockedCyber)).toBeUndefined();
    expect(visibleMessage(blockedProtection)).toBeUndefined();

    const d1 = extractAgentMessageDisplay(hidden);
    expect(d1).toMatchObject({ mode: "hide", replacementKind: "wellbeingPromptHelpline" });
    expect(JSON.stringify(d1)).not.toContain("TOP_SECRET");

    const d2 = extractAgentMessageDisplay(blockedCyber);
    expect(d2).toMatchObject({ mode: "block", reasonKind: "cyber", trustedAccess: true });
    expect(JSON.stringify(d2)).not.toContain("TOP_SECRET");

    const d3 = extractAgentMessageDisplay(blockedProtection);
    expect(d3).toMatchObject({
      mode: "block",
      reasonKind: "protection",
      protectionType: "policy_x",
    });
    expect(JSON.stringify(d3)).not.toContain("TOP_SECRET");
  });

  test("renders all 19 ThreadItem variants accurately and never replays hidden moderation text", () => {
    const rows: Row[] = [];
    const ref = renderHistoryTurn(
      {
        id: "turn-all-19",
        startedAt: 1700000000,
        completedAt: 1700000010,
        status: "completed",
        items: [
          // 1. userMessage (text + image + skill + mention + localImage)
          {
            type: "userMessage",
            id: "u1",
            clientId: "client-u1",
            content: [
              { type: "text", text: "Check this", text_elements: [] },
              { type: "image", url: "data:image/png;base64,aW1n" },
              { type: "skill", name: "review", path: "/skills/review/SKILL.md" },
              { type: "mention", name: "app.ts", path: "src/app.ts" },
              { type: "localImage", path: "/tmp/shot.png" },
            ],
          },
          // 2. hookPrompt
          {
            type: "hookPrompt",
            id: "hp1",
            fragments: [{ text: "Hook reminder", hookRunId: "hr1" }],
          },
          // 3a. agentMessage (show + async questions + phase)
          {
            type: "agentMessage",
            id: "am1",
            text: "Need clarification",
            phase: "final_answer",
            delivery: "async",
            questions: [{ title: "Pick target", options: ["A", "B"] }],
            moderation: null,
          },
          // 3b. agentMessage (hide -> notice, never original text)
          {
            type: "agentMessage",
            id: "am-hidden",
            text: "DO_NOT_REPLAY_HIDDEN_BODY",
            moderation: {
              moderated: true,
              display: {
                mode: "hide",
                version: 1,
                replacement: { kind: "wellbeingPromptHelpline" },
              },
            },
          },
          // 3c. agentMessage (block -> notice, never original text)
          {
            type: "agentMessage",
            id: "am-blocked",
            text: "DO_NOT_REPLAY_BLOCKED_BODY",
            moderation: {
              moderated: true,
              display: {
                mode: "block",
                version: 1,
                reason: { kind: "cyber", trustedAccess: false },
              },
            },
          },
          // 4. functionCallOutput
          {
            type: "functionCallOutput",
            id: "fco1",
            namespace: "tools",
            name: "lookup",
            output: [{ type: "input_text", text: "found 3" }],
          },
          // 5. plan
          { type: "plan", id: "pl1", text: "1. Edit\n2. Test" },
          // 6. reasoning (summary + content)
          {
            type: "reasoning",
            id: "r1",
            summary: ["Short summary"],
            content: ["Detailed chain"],
          },
          // 7. commandExecution
          {
            type: "commandExecution",
            id: "cmd1",
            command: "echo done",
            status: "completed",
            exitCode: 0,
            durationMs: 25,
            aggregatedOutput: "done\n",
            commandActions: [],
          },
          // 8a. fileChange (completed with move_path)
          {
            type: "fileChange",
            id: "fc1",
            status: "completed",
            changes: [
              {
                path: "src/old.ts",
                diff: "@@ -1 +1 @@\n-a\n+b\n",
                kind: { type: "update", move_path: "src/new.ts" },
              },
            ],
          },
          // 8b. fileChange (non-completed: declined)
          {
            type: "fileChange",
            id: "fc2",
            status: "declined",
            changes: [{ path: "src/secret.ts", diff: "", kind: { type: "update", move_path: null } }],
          },
          // 9. mcpToolCall (with arguments + result + error)
          {
            type: "mcpToolCall",
            id: "mcp1",
            server: "docs",
            tool: "search",
            status: "failed",
            arguments: { q: "spec" },
            result: null,
            error: { message: "timeout" },
            durationMs: 300,
          },
          // 10. dynamicToolCall
          {
            type: "dynamicToolCall",
            id: "dyn1",
            namespace: "custom",
            tool: "run",
            arguments: { x: 1 },
            status: "completed",
            success: true,
            contentItems: [{ type: "inputText", text: "dyn ok" }],
          },
          // 11. collabAgentToolCall
          {
            type: "collabAgentToolCall",
            id: "col1",
            tool: "spawnAgent",
            status: "completed",
            senderThreadId: "main",
            receiverThreadIds: ["w1"],
            prompt: "Audit module",
            model: "gpt-5",
            agentsStates: { w1: { status: "completed", message: "LGTM" } },
          },
          // 12. subAgentActivity
          {
            type: "subAgentActivity",
            id: "sub1",
            kind: "completed",
            agentThreadId: "w1",
            agentPath: "/root/auditor",
            model: "gpt-5",
          },
          // 13. webSearch
          {
            type: "webSearch",
            id: "ws1",
            query: "codex protocol",
            action: { type: "search", query: "codex protocol" },
            results: [{ url: "https://openai.com", title: "OpenAI" }],
          },
          // 14. imageView
          { type: "imageView", id: "iv1", path: "docs/diagram.png" },
          // 15. sleep
          { type: "sleep", id: "sl1", durationMs: 2000 },
          // 16. imageGeneration
          {
            type: "imageGeneration",
            id: "ig1",
            status: "completed",
            revisedPrompt: "A teapot",
            savedPath: "/tmp/teapot.png",
            result: "aW1n",
            failure: null,
          },
          // 17. enteredReviewMode
          { type: "enteredReviewMode", id: "er1", review: "Reviewing uncommitted changes" },
          // 18. exitedReviewMode
          { type: "exitedReviewMode", id: "xr1", review: "All changes look clean" },
          // 19. contextCompaction
          { type: "contextCompaction", id: "cc1" },
        ],
      },
      rows,
    );

    expect(ref).toEqual({ itemId: "client-u1", turnId: "turn-all-19", userItemIds: ["client-u1"] });
    const byId = new Map(rows.map((r) => [r.id, r.item]));

    // Verify zero leakage of hidden/blocked original text.
    const serialized = JSON.stringify(rows);
    expect(serialized).not.toContain("DO_NOT_REPLAY_HIDDEN_BODY");
    expect(serialized).not.toContain("DO_NOT_REPLAY_BLOCKED_BODY");

    expect(byId.get("client-u1")).toMatchObject({
      t: "user",
      text: expect.stringContaining("$review"),
      images: [{ mediaType: "image/png", data: "aW1n" }],
    });
    expect(byId.get("hp1")).toMatchObject({ t: "notice", kind: "info", text: "Hook reminder" });
    expect(byId.get("am1")).toMatchObject({ t: "text", text: "Need clarification", final: true });
    expect(byId.get("am1:questions")).toMatchObject({
      t: "tool",
      kind: "question",
      detail: "async",
    });
    expect(byId.get("am-hidden")).toMatchObject({ t: "notice", kind: "warning" });
    expect(byId.get("am-blocked")).toMatchObject({ t: "notice", kind: "warning" });
    expect(byId.get("fco1")).toMatchObject({ t: "tool", tool: "tools.lookup", output: "found 3" });
    expect(byId.get("pl1")).toMatchObject({ t: "plan", status: "awaiting" });
    expect(byId.get("r1")).toEqual({ t: "thinking", text: "Short summary\n\nDetailed chain" });
    expect(byId.get("cmd1")).toMatchObject({ t: "terminal", command: "echo done", description: "25ms" });
    expect(byId.get("fc1:0")).toMatchObject({ t: "diff", fileName: "old.ts → new.ts" });
    expect(byId.get("fc2")).toMatchObject({ t: "notice", kind: "warning" });
    expect(byId.get("mcp1")).toMatchObject({
      t: "tool",
      kind: "mcp",
      target: "mcp__docs__search",
      input: { q: "spec" },
      output: "timeout",
      status: "failed",
    });
    expect(byId.get("dyn1")).toMatchObject({ t: "tool", tool: "custom.run", output: "dyn ok" });
    expect(byId.get("col1")).toMatchObject({ t: "tool", kind: "agent", tool: "spawnAgent" });
    expect(byId.get("sub1")).toMatchObject({ t: "agent", status: "succeeded" });
    expect(byId.get("ws1")).toMatchObject({ t: "tool", kind: "web", tool: "WebSearch" });
    expect(byId.get("iv1")).toMatchObject({ t: "tool", kind: "read", path: "docs/diagram.png" });
    expect(byId.get("sl1")).toMatchObject({ t: "tool", tool: "Sleep", target: "2000 ms" });
    expect(byId.get("ig1")).toMatchObject({
      t: "tool",
      kind: "image",
      imageFiles: ["/tmp/teapot.png"],
      images: [{ data: "aW1n", mediaType: "image/png" }],
    });
    expect(byId.get("er1")).toMatchObject({ t: "notice", kind: "info" });
    expect(byId.get("xr1")).toMatchObject({ t: "text", text: "All changes look clean", final: true });
    expect(byId.get("cc1")).toMatchObject({ t: "notice", kind: "compaction" });
  });

  test("renderHistoryTurn suppresses duplicate synthetic text for async question AgentMessage", () => {
    const rows: Row[] = [];
    renderHistoryTurn(
      {
        id: "turn-async-dup",
        status: "completed",
        items: [
          {
            type: "agentMessage",
            id: "call_q1",
            text: "What task should I take over?",
            phase: "final_answer",
            delivery: "async",
            questions: [{ title: "What task should I take over?", options: null }],
          },
          {
            type: "agentMessage",
            id: "msg_final",
            text: "What task should I take over?",
            phase: "final_answer",
          },
        ],
      },
      rows,
    );
    expect(rows).toEqual([
      {
        id: "call_q1",
        item: {
          t: "tool",
          kind: "question",
          tool: "request_user_input_async",
          target: "What task should I take over?",
          detail: "async",
          results: ["What task should I take over?"],
          status: "succeeded",
        },
      },
      {
        id: "msg_final",
        item: {
          t: "text",
          text: "What task should I take over?",
          final: true,
        },
      },
    ]);
  });
});
