#!/usr/bin/env bun
// Scripted app-server for the opt-in runner test. No credentials or network.
import { createInterface } from "node:readline";

if (process.argv[2] === "--version") {
  console.log("codex-cli local-replay");
  process.exit(0);
}
if (process.argv[2] !== "app-server") process.exit(1);
const send = (obj: object) => process.stdout.write(JSON.stringify(obj) + "\n");
const threadId = "fixture-thread";
const turnId = "fixture-turn";
const item = { type: "agentMessage", id: "response", text: "", phase: "final_answer" };
const event = (method: string, fields: object) =>
  send({ method, params: { threadId, turnId, ...fields } });

for await (const line of createInterface({ input: process.stdin })) {
  const { method, id, params } = JSON.parse(line);
  if (id === undefined) continue;
  const reply = (result: object) => send({ id, result });
  switch (method) {
    case "initialize":
      reply({});
      break;
    case "model/list":
      reply({ data: [{ model: "fixture", isDefault: true, supportedReasoningEfforts: [] }] });
      break;
    case "mcpServerStatus/list":
    case "thread/backgroundTerminals/list":
    case "thread/list":
      reply({ data: [], nextCursor: null });
      break;
    case "thread/start":
      reply({ thread: { id: threadId }, model: "fixture" });
      break;
    case "turn/start": {
      if (
        params.threadId !== threadId ||
        params.sandboxPolicy?.type !== "readOnly" ||
        params.input?.[0]?.text !== "Replay"
      )
        throw new Error("Unexpected turn");
      const turn = { id: turnId, status: "inProgress" };
      reply({ turn });
      event("turn/started", { turn });
      event("item/started", { item });
      for (const delta of ["BaoCode ", "流式", "验证成功"]) {
        event("item/agentMessage/delta", { itemId: item.id, delta });
      }
      event("item/completed", { item: { ...item, text: "BaoCode 流式验证成功" } });
      const counts = {
        inputTokens: 42,
        cachedInputTokens: 3,
        outputTokens: 7,
        reasoningOutputTokens: 1,
        totalTokens: 49,
      };
      const tokenUsage = { modelContextWindow: 65536, last: counts, total: counts };
      event("thread/tokenUsage/updated", { tokenUsage });
      event("thread/tokenUsage/updated", { tokenUsage });
      event("turn/completed", { turn: { ...turn, status: "completed" } });
      break;
    }
    default:
      send({ id, error: { code: -32601, message: "Unsupported request" } });
  }
}
