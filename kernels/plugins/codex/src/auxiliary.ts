import { tmpdir } from "node:os";
import type { AuxiliaryPromptParams, KernelHostContext, RpcId } from "@baocode/kernel-sdk";
import { assertAccountPoolUsable, codexAccountStoreFor } from "./accounts.ts";
import { CodexRpcError, type CodexClient } from "./client.ts";
import {
  collectHostSecrets,
  openCodex,
  redactDiagnostics,
  verifyApiKeyProviderConfig,
} from "./connection.ts";
import { extractAgentMessageDisplay } from "./items.ts";
import {
  BAOCODE_CUSTOM_PROVIDER_ID,
  resolveCodexAuthConfig,
  type CodexAuthConfig,
} from "./shared_contracts.ts";

type Fields = Record<string, unknown>;

function resolveAuthConfigSafe(ctx: KernelHostContext): CodexAuthConfig {
  if (ctx.config && ctx.secrets) return resolveCodexAuthConfig(ctx);
  return resolveCodexAuthConfig({
    ...ctx,
    config: ctx.config ?? {},
    secrets: ctx.secrets ?? {},
  });
}

function redactAuxError(err: unknown, secrets: readonly string[]): Error {
  if (err instanceof DOMException && err.name === "AbortError") {
    return new DOMException(redactDiagnostics(err.message, secrets), "AbortError");
  }
  const raw = err instanceof Error ? err.message : String(err);
  return new Error(redactDiagnostics(raw, secrets));
}

function isUnsupportedModelProviderParamError(err: unknown): boolean {
  return (
    err instanceof CodexRpcError &&
    err.code === -32602 &&
    /modelProvider|model_provider|unknown field|unrecognized field|invalid param/i.test(
      err.message,
    )
  );
}

function requestThreadId(params?: Fields): string | undefined {
  if (!params) return undefined;
  if (typeof params.conversationId === "string" && params.conversationId) {
    return params.conversationId;
  }
  if (typeof params.threadId === "string" && params.threadId) {
    return params.threadId;
  }
  return undefined;
}

function decline(
  client: CodexClient,
  id: RpcId,
  method: string,
  params?: Fields,
  expectedThreadId?: string,
): void {
  const targetThread = requestThreadId(params);
  if (expectedThreadId && targetThread && targetThread !== expectedThreadId) {
    return client.respondError(id, -32601, "Unexpected auxiliary thread request");
  }
  switch (method) {
    case "applyPatchApproval":
    case "execCommandApproval":
      return client.respond(id, { decision: "abort" });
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
  const hostSecrets = collectHostSecrets(ctx);
  const cancelled = new DOMException("Codex auxiliary prompt cancelled", "AbortError");
  if (signal.aborted) throw cancelled;

  const auth = resolveAuthConfigSafe(ctx);
  let accountCodexHome: string | undefined;
  if (auth.authMode === "oauth") {
    try {
      const usableSlot = assertAccountPoolUsable(ctx, undefined, params.model);
      if (usableSlot) {
        accountCodexHome = codexAccountStoreFor(ctx).slotCodexHome(usableSlot.id);
      }
    } catch (err) {
      throw redactAuxError(err, hostSecrets);
    }
  }

  const controller = new AbortController();
  // A terminal event may arrive before the turn/start RPC response. Resolve
  // with an error value so an early failure cannot become an unhandled rejection.
  let finish!: (error?: Error) => void;
  const done = new Promise<Error | undefined>((resolve) => {
    finish = resolve;
  });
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
  const nonFinalItemIds = new Set<string>();
  let finalText = "";
  let finalTextItemId: string | undefined;

  function dropItem(itemId: string): void {
    nonFinalItemIds.add(itemId);
    messages.delete(itemId);
    if (finalTextItemId === itemId) {
      finalText = "";
      finalTextItemId = undefined;
    }
  }

  function capture(item: Fields): void {
    if (item.type !== "agentMessage" || typeof item.id !== "string") return;
    const extracted = extractAgentMessageDisplay(item);
    if (!extracted || extracted.mode === "hide" || extracted.mode === "block") {
      dropItem(item.id);
      return;
    }
    if (item.phase === "commentary" || item.phase === "partial_answer") {
      dropItem(item.id);
      return;
    }
    if (typeof extracted.text === "string" && extracted.text) {
      nonFinalItemIds.delete(item.id);
      messages.set(item.id, extracted.text);
      if (item.phase === "final_answer") {
        finalText = extracted.text;
        finalTextItemId = item.id;
      }
    }
  }

  function onNotification(method: string, event: Fields): void {
    const eventThread = requestThreadId(event);
    if (!threadId || eventThread !== threadId) return;
    const turn = event.turn as Fields | undefined;
    const id = event.turnId ?? turn?.id;
    if (turnId && id && id !== turnId) return;
    if (method === "turn/started" && typeof id === "string") turnId = id;
    if (method === "item/started" && event.item) {
      const started = event.item as Fields;
      if (started.type === "agentMessage" && typeof started.id === "string") {
        const startedDisplay = extractAgentMessageDisplay(started);
        if (
          startedDisplay?.mode === "hide" ||
          startedDisplay?.mode === "block" ||
          started.phase === "commentary" ||
          started.phase === "partial_answer"
        ) {
          dropItem(started.id);
        }
      }
    } else if (
      method === "item/agentMessage/delta" &&
      typeof event.itemId === "string" &&
      typeof event.delta === "string" &&
      event.delta
    ) {
      if (!nonFinalItemIds.has(event.itemId)) {
        messages.set(event.itemId, (messages.get(event.itemId) ?? "") + event.delta);
        usage.lastTextMs = Date.now() - startedAt;
        usage.firstTextMs ??= usage.lastTextMs;
      }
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
      finish(
        new Error(
          redactDiagnostics(String(error?.message ?? "Codex auxiliary prompt failed"), hostSecrets),
        ),
      );
    } else if (method === "turn/completed" && turn) {
      if (turn.status !== "completed") {
        const error = turn.error as Fields | undefined;
        finish(
          new Error(
            redactDiagnostics(
              String(error?.message ?? `Codex auxiliary prompt ${turn.status}`),
              hostSecrets,
            ),
          ),
        );
        return;
      }
      if (Array.isArray(turn.items)) {
        for (const item of turn.items) if (item) capture(item as Fields);
      }
      finish();
    }
  }

  try {
    client = await openCodex(ctx, controller.signal, {
      cwd,
      ...(accountCodexHome ? { codexHome: accountCodexHome } : {}),
      onRequest(id, method, reqParams) {
        // The client translates thrown errors into JSON-RPC failures, even
        // before openCodex has finished the initialize handshake.
        if (!client) throw new Error("Unexpected auxiliary startup request");
        decline(client, id, method, reqParams, threadId);
      },
      onNotification,
      onExit(code) {
        finish(new Error(`Codex exited during auxiliary prompt (code ${code})`));
      },
    });
    // A read-only sandbox alone still permits reading files and invoking MCP.
    // Require the server to confirm isolation before sending the user's input.
    const limit = Math.floor(params.maxTokens ?? 0);
    const baseStartParams = {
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
      developerInstructions:
        [
          params.systemPrompt,
          Number.isFinite(limit) && limit > 0 ? `Limit the answer to ${limit} tokens.` : null,
        ]
          .filter(Boolean)
          .join("\n") || "Return only the requested answer.",
    };
    type AuxiliaryThreadStartResponse = {
      thread?: { id?: string; modelProvider?: unknown };
      isolatedDynamicTools?: boolean;
      modelProvider?: unknown;
    };
    let start: AuxiliaryThreadStartResponse;
    if (auth.authMode === "apiKey") {
      try {
        start = await client.request<AuxiliaryThreadStartResponse>("thread/start", {
          ...baseStartParams,
          modelProvider: BAOCODE_CUSTOM_PROVIDER_ID,
        });
      } catch (err) {
        if (!isUnsupportedModelProviderParamError(err)) throw err;
        start = await client.request<AuxiliaryThreadStartResponse>("thread/start", baseStartParams);
      }
    } else {
      start = await client.request<AuxiliaryThreadStartResponse>("thread/start", baseStartParams);
    }
    if (start.isolatedDynamicTools !== true) {
      throw new Error("Update Codex CLI to use isolated auxiliary prompts.");
    }
    if (auth.authMode === "apiKey") {
      await verifyApiKeyProviderConfig(client, auth, {
        cwd,
        observedModelProvider: start.modelProvider ?? start.thread?.modelProvider,
      });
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
    throw redactAuxError(controller.signal.reason ?? error, hostSecrets);
  } finally {
    clearTimeout(timer);
    signal.removeEventListener("abort", onAbort);
    await client?.close();
  }
}
