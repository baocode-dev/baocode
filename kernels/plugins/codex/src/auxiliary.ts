import { tmpdir } from "node:os";
import type { AuxiliaryPromptParams, KernelHostContext, RpcId } from "@baocode/kernel-sdk";
import type { CodexClient } from "./client.ts";
import { openCodex } from "./connection.ts";

type Fields = Record<string, unknown>;

function decline(client: CodexClient, id: RpcId, method: string): void {
  switch (method) {
    case "item/commandExecution/requestApproval":
    case "item/fileChange/requestApproval":
    case "item/mcpToolCall/requestApproval":
      return client.respond(id, { decision: "decline" });
    case "item/permissions/requestApproval":
      return client.respond(id, { permissions: {}, scope: "turn" });
    case "mcpServer/elicitation/request":
    case "mcpServer/elicitation":
      return client.respond(id, { action: "decline", content: null, _meta: null });
    case "item/tool/requestUserInput":
      return client.respond(id, { answers: {} });
    case "item/tool/call":
      return client.respond(id, { success: false, contentItems: [] });
    default:
      return client.respondError(id, -32601, "Unsupported auxiliary request");
  }
}

/** One ephemeral, tool-free completion for titles, commit messages and similar jobs. */
export async function auxiliaryPrompt(
  ctx: KernelHostContext,
  params: AuxiliaryPromptParams,
  signal: AbortSignal,
  timeoutMs = 180_000,
): Promise<{ text: string; usage: Fields }> {
  const cancelled = new DOMException("Codex auxiliary prompt cancelled", "AbortError");
  if (signal.aborted) throw cancelled;
  const controller = new AbortController();
  // A terminal event may arrive before the turn/start RPC response. Resolve
  // with an error value so an early failure cannot become an unhandled rejection.
  let finish!: (error?: Error) => void;
  const done = new Promise<Error | undefined>((resolve) => { finish = resolve; });
  const stop = (error: Error) => {
    finish(error);
    controller.abort(error);
  };
  const onAbort = () => stop(cancelled);
  const timer = setTimeout(() => stop(new Error("Codex auxiliary prompt timed out")), timeoutMs);
  signal.addEventListener("abort", onAbort, { once: true });

  const cwd = params.cwd || tmpdir();
  let client: CodexClient | undefined;
  let threadId: string | undefined;
  let turnId: string | undefined;
  let startedAt = 0;
  const usage: Fields = {};
  const messages = new Map<string, string>();
  let finalText = "";
  function capture(item: Fields): void {
    if (item.type !== "agentMessage" || typeof item.id !== "string") return;
    if (item.phase === "commentary") {
      messages.delete(item.id);
      return;
    }
    if (typeof item.text === "string" && item.text) {
      messages.set(item.id, item.text);
      if (item.phase === "final_answer") finalText = item.text;
    }
  }

  function onNotification(method: string, event: Fields): void {
    if (!threadId || event.threadId !== threadId) return;
    const turn = event.turn as Fields | undefined;
    const id = event.turnId ?? turn?.id;
    if (turnId && id && id !== turnId) return;
    if (method === "turn/started" && typeof id === "string") turnId = id;
    if (method === "item/agentMessage/delta" && typeof event.itemId === "string" &&
        typeof event.delta === "string" && event.delta) {
      messages.set(event.itemId, (messages.get(event.itemId) ?? "") + event.delta);
      usage.lastTextMs = Date.now() - startedAt;
      usage.firstTextMs ??= usage.lastTextMs;
    } else if (method === "item/completed" && event.item) {
      capture(event.item as Fields);
    } else if (method === "thread/tokenUsage/updated") {
      const tokens = event.tokenUsage as { total?: Fields; last?: Fields } | undefined;
      const counts = tokens?.total ?? tokens?.last;
      for (const [key, value] of Object.entries(counts ?? {})) {
        if (typeof value === "number" && Number.isFinite(value)) usage[key] = value;
      }
      if (usage.outputTokens != null) usage.output_tokens = usage.outputTokens;
    } else if (method === "error" && !event.willRetry) {
      const error = event.error as Fields | undefined;
      finish(new Error(String(error?.message ?? "Codex auxiliary prompt failed")));
    } else if (method === "turn/completed" && turn) {
      if (turn.status !== "completed") {
        const error = turn.error as Fields | undefined;
        finish(new Error(String(error?.message ?? `Codex auxiliary prompt ${turn.status}`)));
        return;
      }
      if (Array.isArray(turn.items)) {
        for (const item of turn.items) if (item) capture(item);
      }
      finish();
    }
  }

  try {
    client = await openCodex(ctx, controller.signal, {
      cwd,
      onRequest(id, method) {
        // The client translates thrown errors into JSON-RPC failures, even
        // before openCodex has finished the initialize handshake.
        if (!client) throw new Error("Unexpected auxiliary startup request");
        decline(client, id, method);
      },
      onNotification,
      onExit(code) { finish(new Error(`Codex exited during auxiliary prompt (code ${code})`)); },
    });
    // A read-only sandbox alone still permits reading files and invoking MCP.
    // Require the server to confirm isolation before sending the user's input.
    const limit = Math.floor(params.maxTokens ?? 0);
    const start = await client.request<{
      thread?: { id?: string };
      isolatedDynamicTools?: boolean;
    }>("thread/start", {
      cwd,
      model: params.model,
      approvalPolicy: "never",
      sandbox: "read-only",
      ephemeral: true,
      isolatedDynamicTools: true,
      environments: [],
      dynamicTools: [],
      baseInstructions: "Answer the user directly using only the supplied text. Do not use tools.",
      // Codex turn/start has no hard output-token limit.
      developerInstructions: [
        params.systemPrompt,
        Number.isFinite(limit) && limit > 0 ? `Limit the answer to ${limit} tokens.` : null,
      ].filter(Boolean).join("\n") || "Return only the requested answer.",
    });
    if (start.isolatedDynamicTools !== true) {
      throw new Error("Update Codex CLI to use isolated auxiliary prompts.");
    }
    threadId = start.thread?.id;
    if (!threadId) throw new Error("Codex did not start an auxiliary thread.");
    startedAt = Date.now();
    const result = await client.request<{ turn?: { id?: string } }>("turn/start", {
      threadId,
      input: [{ type: "text", text: params.prompt, text_elements: [] }],
      model: params.model,
      effort: params.effort,
      approvalPolicy: "never",
      sandboxPolicy: { type: "readOnly", networkAccess: false },
    });
    turnId = result.turn?.id ?? turnId;
    if (!turnId) throw new Error("Codex did not start an auxiliary turn.");
    const error = await done;
    if (error) throw error;
    const text = finalText || [...messages.values()].join("\n");
    if (!text.trim()) throw new Error("Codex gave no answer.");
    usage.lastTextMs ??= Date.now() - startedAt;
    usage.firstTextMs ??= usage.lastTextMs;
    return { text, usage };
  } catch (error) {
    throw controller.signal.reason ?? error;
  } finally {
    clearTimeout(timer);
    signal.removeEventListener("abort", onAbort);
    await client?.close();
  }
}
