import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  defineKernel,
  findExecutable,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  parseCliArgs,
  type ForeignBrief,
  type HealthCheckResult,
  type ImageAttachment,
  type KernelCapability,
  type KernelCommand,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelTurn,
  type SessionEmitter,
  type ToolKind,
  type TurnUsage,
} from "@baocode/kernel-sdk";
import { preparePiMcpBridge, type PiMcpBridgeConfig } from "./mcp-bridge.ts";

const BINARY = "pi";
const INSTALL_COMMAND =
  "npm install -g --ignore-scripts @earendil-works/pi-coding-agent";
const LOGIN_HINT =
  "Run `pi` in a terminal to configure a provider/API key, or export your provider's API key env var.";
const VERSION_TIMEOUT_MS = 3000;
const REQUEST_TIMEOUT_MS = 15_000;
const SHUTDOWN_GRACE_MS = 1500;
const MAX_STDERR_CHARS = 16 * 1024;
const MAX_OUTPUT_CHARS = 64 * 1024;
const SLASH_COMMAND_PATTERN = /^\/[A-Za-z0-9:_-]+(?:\s|$)/;

interface SessionResources {
  tempDir: string | null;
  mcpBridge: PiMcpBridgeConfig | null;
  closePromise: Promise<void> | null;
}

export const PI_CAPABILITIES: readonly KernelCapability[] = [
  "model",
  "effort",
  "commands",
  "context",
  "usage",
  "images",
  "rename",
];

const THINKING_LABELS: Record<string, string> = {
  off: "Off",
  minimal: "Minimal",
  low: "Low",
  medium: "Medium",
  high: "High",
  xhigh: "Extra High",
  max: "Max",
};

interface PendingRequest {
  resolve: (resp: Record<string, unknown>) => void;
  reject: (err: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

interface TextBlockState {
  itemId: string;
  offset: number;
  text: string;
  closed: boolean;
}

interface ThinkingBlockState {
  itemId: string;
  offset: number;
  text: string;
  startedAt: number;
  closed: boolean;
}

interface ToolState {
  itemId: string;
  isTerminal: boolean;
  name: string;
  kind: ToolKind;
  target: string;
  command: string;
  input: Record<string, unknown>;
}

interface ActiveTurn {
  turnId: string;
  emit: SessionEmitter;
  startedAt: number;
  messageSeq: number;
  noticeSeq: number;
  textBlocks: Map<number, TextBlockState>;
  thinkingBlocks: Map<number, ThinkingBlockState>;
  tools: Map<string, ToolState>;
  usage?: TurnUsage;
  currentMessageUsage?: TurnUsage;
  expectSettled: boolean;
  promptAccepted: boolean;
  sawAgentEnd: boolean;
  hasTextInCurrentMessage: boolean;
  settled: boolean;
  resolve: (aborted: boolean) => void;
}

function asString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function asNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value)
    ? value
    : undefined;
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function truncate(text: string, max: number): string {
  return text.length > max ? text.slice(0, max) : text;
}

function parsePiUsage(raw: Record<string, unknown>, model?: string): TurnUsage | undefined {
  const inputTokens = asNumber(raw.input);
  const outputTokens = asNumber(raw.output);
  const cacheReadTokens = asNumber(raw.cacheRead);
  const cacheCreationTokens = asNumber(raw.cacheWrite);
  const costRec = asRecord(raw.cost);
  const costUsd = asNumber(costRec?.total);
  if (
    inputTokens === undefined &&
    outputTokens === undefined &&
    cacheReadTokens === undefined &&
    cacheCreationTokens === undefined &&
    costUsd === undefined
  ) {
    return undefined;
  }
  const usage: TurnUsage = {};
  if (inputTokens !== undefined) usage.inputTokens = inputTokens;
  if (outputTokens !== undefined) usage.outputTokens = outputTokens;
  if (cacheReadTokens !== undefined) usage.cacheReadTokens = cacheReadTokens;
  if (cacheCreationTokens !== undefined) usage.cacheCreationTokens = cacheCreationTokens;
  if (costUsd !== undefined) usage.costUsd = costUsd;
  const trimmedModel = model?.trim();
  if (trimmedModel && trimmedModel !== "<synthetic>" && trimmedModel !== "default") {
    usage.model = trimmedModel;
  }
  return usage;
}

function sumOptional(a: number | undefined, b: number | undefined): number | undefined {
  if (a === undefined) return b;
  if (b === undefined) return a;
  return a + b;
}

function addTurnUsage(base: TurnUsage | undefined, delta: TurnUsage): TurnUsage {
  const next: TurnUsage = {};
  const inputTokens = sumOptional(base?.inputTokens, delta.inputTokens);
  const outputTokens = sumOptional(base?.outputTokens, delta.outputTokens);
  const cacheReadTokens = sumOptional(base?.cacheReadTokens, delta.cacheReadTokens);
  const cacheCreationTokens = sumOptional(base?.cacheCreationTokens, delta.cacheCreationTokens);
  const costUsd = sumOptional(base?.costUsd, delta.costUsd);
  const model = delta.model ?? base?.model;
  if (inputTokens !== undefined) next.inputTokens = inputTokens;
  if (outputTokens !== undefined) next.outputTokens = outputTokens;
  if (cacheReadTokens !== undefined) next.cacheReadTokens = cacheReadTokens;
  if (cacheCreationTokens !== undefined) next.cacheCreationTokens = cacheCreationTokens;
  if (costUsd !== undefined) next.costUsd = costUsd;
  if (model !== undefined) next.model = model;
  return next;
}

function commitMessageUsage(turn: ActiveTurn, finalUsage?: TurnUsage): void {
  const pendingUsage = turn.currentMessageUsage;
  turn.currentMessageUsage = undefined;
  let entry = finalUsage ?? pendingUsage;
  if (finalUsage && !finalUsage.model && pendingUsage?.model) {
    entry = { ...finalUsage, model: pendingUsage.model };
  }
  if (entry) {
    turn.usage = addTurnUsage(turn.usage, entry);
  }
}

function resolveBinary(ctx: KernelHostContext): string | null {
  const configuredPath = asString(ctx.config.binaryPath);
  return findExecutable(BINARY, { configuredPath, env: ctx.env });
}

function writePrivateFile(filePath: string, content: string): void {
  writeFileSync(filePath, content, { encoding: "utf8", mode: 0o600 });
  if (process.platform !== "win32") {
    chmodSync(filePath, 0o600);
  }
}

function cleanupResources(resources: SessionResources | null): Promise<void> {
  if (!resources) return Promise.resolve();
  if (resources.closePromise) return resources.closePromise;
  const bridge = resources.mcpBridge;
  resources.mcpBridge = null;
  const dir = resources.tempDir;
  resources.tempDir = null;
  resources.closePromise = (async () => {
    try {
      if (bridge) await bridge.close();
    } catch {
      // ignore cleanup failures
    } finally {
      if (dir) {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch {
          // ignore cleanup failures
        }
      }
    }
  })();
  return resources.closePromise;
}

function formatPrompt(turn: KernelTurn, briefReminder?: string | null): string {
  const trimmedReminder = briefReminder?.trim() ?? "";
  const isSlashCommand =
    trimmedReminder.length > 0 && SLASH_COMMAND_PATTERN.test(turn.text.trimStart());
  const parts: string[] = [];
  if (trimmedReminder && !isSlashCommand) {
    parts.push(trimmedReminder);
  }
  if (turn.notes && turn.notes.length > 0) {
    for (const note of turn.notes) {
      if (note.trim()) parts.push(note.trim());
    }
  }
  if (isSlashCommand) {
    parts.unshift(turn.text);
    parts.push(trimmedReminder);
  } else {
    parts.push(turn.text);
  }
  return parts.join("\n\n");
}

function modelKey(provider: string | undefined, id: string | undefined): string | null {
  if (!id) return null;
  return provider ? `${provider}/${id}` : id;
}

function parseModelOption(raw: unknown): KernelOption | null {
  const rec = asRecord(raw);
  if (!rec) return null;
  const id = asString(rec.id)?.trim();
  if (!id) return null;
  const provider = asString(rec.provider)?.trim();
  const key = modelKey(provider, id);
  if (!key) return null;
  const name = asString(rec.name)?.trim() || id;
  return {
    id: key,
    label: name,
    description: provider,
    group: provider ? { id: provider, label: provider } : undefined,
  };
}

function parseThinkingOptions(levels: unknown): KernelOption[] {
  if (!Array.isArray(levels)) return [];
  const options: KernelOption[] = [];
  for (const entry of levels) {
    const id = asString(entry)?.trim();
    if (!id) continue;
    options.push({
      id,
      label: THINKING_LABELS[id] ?? id,
    });
  }
  return options;
}

function classifyTool(
  name: string,
  input: Record<string, unknown>,
): { kind: ToolKind; isTerminal: boolean; target: string; command: string } {
  const lower = name.toLowerCase();
  const command = asString(input.command) ?? asString(input.cmd) ?? "";
  const filePath =
    asString(input.path) ??
    asString(input.file_path) ??
    asString(input.filePath) ??
    "";

  if (lower.startsWith("mcp__")) {
    return { kind: "mcp", isTerminal: false, target: name, command: "" };
  }
  if (lower === "bash" || lower === "shell" || lower === "exec") {
    return {
      kind: "command",
      isTerminal: true,
      target: command || name,
      command: command || name,
    };
  }
  if (lower === "read" || lower.includes("read")) {
    return { kind: "read", isTerminal: false, target: filePath || name, command };
  }
  if (lower === "edit" || lower === "write" || lower.includes("patch") || lower.includes("delete")) {
    return { kind: "edit", isTerminal: false, target: filePath || name, command };
  }
  if (lower === "grep" || lower === "rg") {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return { kind: "grep", isTerminal: false, target: pattern || filePath || name, command };
  }
  if (lower === "find" || lower === "glob" || lower.includes("search")) {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return { kind: "search", isTerminal: false, target: pattern || filePath || name, command };
  }
  if (lower === "ls" || lower.includes("list")) {
    return { kind: "listDir", isTerminal: false, target: filePath || ".", command };
  }
  return {
    kind: "other",
    isTerminal: false,
    target: filePath || command || name,
    command,
  };
}

function extractResultText(result: unknown): string {
  if (typeof result === "string") return result;
  const rec = asRecord(result);
  if (rec && Array.isArray(rec.content)) {
    const parts: string[] = [];
    for (const block of rec.content) {
      if (typeof block === "string") parts.push(block);
      else {
        const b = asRecord(block);
        const text = b ? asString(b.text) : undefined;
        if (text) parts.push(text);
      }
    }
    return parts.join("\n");
  }
  if (result == null) return "";
  try {
    return JSON.stringify(result, null, 2);
  } catch {
    return String(result);
  }
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function collectResultImages(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) collectResultImages(entry, out);
    return;
  }
  const rec = asRecord(value);
  if (!rec) return;
  if (rec.type !== "image") {
    if (Array.isArray(rec.content)) collectResultImages(rec.content, out);
    return;
  }
  const name = nonEmptyString(rec.name);
  const flatData = nonEmptyString(rec.data);
  if (flatData) {
    const mediaType =
      nonEmptyString(rec.mediaType ?? rec.mimeType ?? rec.media_type) ??
      "image/png";
    out.push({ data: flatData, mediaType, ...(name ? { name } : {}) });
    return;
  }
  const src = asRecord(rec.source);
  if (!src) return;
  const srcType = nonEmptyString(src.type);
  if (srcType && srcType !== "base64") return;
  const srcData = nonEmptyString(src.data);
  if (!srcData) return;
  const mediaType =
    nonEmptyString(
      src.media_type ??
        src.mediaType ??
        src.mimeType ??
        rec.mediaType ??
        rec.mimeType,
    ) ?? "image/png";
  out.push({ data: srcData, mediaType, ...(name ? { name } : {}) });
}

function extractResultImages(result: unknown): ImageAttachment[] {
  const images: ImageAttachment[] = [];
  collectResultImages(result, images);
  return images;
}

async function readVersion(
  executable: string,
  env: Record<string, string | undefined>,
): Promise<{ ok: boolean; version?: string; error?: string }> {
  let proc: ReturnType<typeof Bun.spawn> | undefined;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    proc = Bun.spawn([executable, "--version"], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      env,
    });
    const timeout = new Promise<"timeout">((resolve) => {
      timer = setTimeout(() => resolve("timeout"), VERSION_TIMEOUT_MS);
    });
    const exit = await Promise.race([proc.exited, timeout]);
    if (exit === "timeout") {
      try {
        proc.kill();
      } catch {
        // ignore
      }
      return { ok: false, error: `Timed out running ${BINARY} --version` };
    }
    const stdout = await new Response(proc.stdout as ReadableStream).text();
    const stderr = await new Response(proc.stderr as ReadableStream).text();
    if (exit !== 0) {
      return {
        ok: false,
        error: (stderr || stdout).trim() || `Exited with status ${exit}`,
      };
    }
    const firstLine = stdout.trim().split(/\r?\n/)[0]?.trim();
    return { ok: true, version: firstLine || undefined };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  } finally {
    if (timer) clearTimeout(timer);
  }
}

function closeOpenBlocks(turn: ActiveTurn): void {
  for (const block of turn.thinkingBlocks.values()) {
    if (!block.closed) {
      block.closed = true;
      const seconds = Math.max(
        1,
        Math.round((Date.now() - block.startedAt) / 1000),
      );
      turn.emit.thinkingDone(block.itemId, block.text, seconds);
    }
  }
  for (const block of turn.textBlocks.values()) {
    if (!block.closed) {
      block.closed = true;
      turn.emit.assistantDone(block.itemId, block.text);
    }
  }
}

export default defineKernel({
  capabilities: [...PI_CAPABILITIES],

  async checkHealth(ctx: KernelHostContext): Promise<HealthCheckResult> {
    const executable = resolveBinary(ctx);
    if (!executable) {
      return {
        status: "failed",
        message: `${BINARY} not found`,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    const probe = await readVersion(executable, { ...ctx.env });
    if (!probe.ok) {
      return {
        status: "failed",
        message: `Failed to run ${BINARY}`,
        detail: probe.error,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    return {
      status: "ready",
      version: probe.version,
    };
  },

  createSession(ctx): KernelSession {
    let proc: ReturnType<typeof Bun.spawn> | null = null;
    let ready = false;
    let startPromise: Promise<void> | null = null;
    let disposed = false;
    let reqSeq = 0;
    let stderrBuf = "";
    let sessionId: string | null = ctx.resume?.id ?? null;
    let currentModelKey: string | null = ctx.settings.model?.trim() || null;
    let modelOptions: KernelOption[] = [];
    let currentThinkingLevel: string | null = ctx.settings.effort?.trim() || null;
    let thinkingOptions: KernelOption[] = [];
    let activeTurn: ActiveTurn | null = null;
    let activeResources: SessionResources | null = null;
    let pendingBriefFallback: string | null = null;
    const pending = new Map<string, PendingRequest>();

    const resolveBrief = (): ForeignBrief | null => {
      const brief = ctx.brief;
      if (!brief) return null;
      const ownPrompt = brief.ownPrompt ?? ctx.workspace?.ownPrompt;
      return ownPrompt === brief.ownPrompt ? brief : { ...brief, ownPrompt };
    };

    const writeRecord = (record: Record<string, unknown>): void => {
      const stdin = proc?.stdin;
      if (!stdin || typeof stdin === "number") {
        throw new Error("Pi RPC stdin is not available");
      }
      stdin.write(`${JSON.stringify(record)}\n`);
      void stdin.flush();
    };

    const sendCommand = (
      command: Record<string, unknown>,
      timeoutMs = REQUEST_TIMEOUT_MS,
    ): Promise<Record<string, unknown>> => {
      return new Promise((resolve, reject) => {
        if (!proc || disposed) {
          reject(new Error("Pi RPC process is not running"));
          return;
        }
        const id = `pi-${++reqSeq}`;
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(
            new Error(`Pi RPC command "${String(command.type)}" timed out`),
          );
        }, timeoutMs);
        pending.set(id, { resolve, reject, timer });
        try {
          writeRecord({ id, ...command });
        } catch (err) {
          clearTimeout(timer);
          pending.delete(id);
          reject(err instanceof Error ? err : new Error(String(err)));
        }
      });
    };

    const finishActiveTurn = (aborted: boolean, errorNotice?: string) => {
      const turn = activeTurn;
      if (!turn || turn.settled) return;
      turn.settled = true;
      activeTurn = null;
      closeOpenBlocks(turn);
      if (errorNotice) {
        turn.emit.notice(
          `${turn.turnId}:notice:${turn.noticeSeq++}`,
          "error",
          errorNotice,
        );
      }
      turn.resolve(aborted);
    };

    const handleRecord = (record: Record<string, unknown>) => {
      const type = asString(record.type);

      if (type === "response") {
        const id = asString(record.id);
        if (id && pending.has(id)) {
          const entry = pending.get(id)!;
          pending.delete(id);
          clearTimeout(entry.timer);
          entry.resolve(record);
        }
        return;
      }

      if (type === "extension_ui_request") {
        const method = asString(record.method);
        const id = asString(record.id);
        if (method === "notify") {
          const message = asString(record.message);
          if (message && activeTurn) {
            const level = asString(record.notifyType);
            const kind =
              level === "error"
                ? "error"
                : level === "warning"
                  ? "warning"
                  : "info";
            activeTurn.emit.notice(
              `${activeTurn.turnId}:notice:${activeTurn.noticeSeq++}`,
              kind,
              message,
            );
          }
          return;
        }
        // Cancel interactive modal prompts cleanly so Pi never blocks indefinitely.
        if (
          id &&
          (method === "confirm" ||
            method === "select" ||
            method === "input" ||
            method === "editor")
        ) {
          try {
            writeRecord({ type: "extension_ui_response", id, cancelled: true });
          } catch {
            // ignore
          }
        }
        return;
      }

      if (type === "session_info_changed") {
        const name = asString(record.name);
        if (name) ctx.emit.sessionRenamed(name, true);
        return;
      }

      if (type === "thinking_level_changed") {
        const level = asString(record.level);
        if (level) {
          currentThinkingLevel = level;
          ctx.emit.state({
            effort: {
              options: thinkingOptions.length > 0 ? thinkingOptions : undefined,
              selected: currentThinkingLevel,
            },
          });
        }
        return;
      }

      const turn = activeTurn;
      if (!turn) return;

      if (type === "message_start") {
        const msg = asRecord(record.message);
        if (asString(msg?.role) === "assistant") {
          commitMessageUsage(turn);
          closeOpenBlocks(turn);
          turn.messageSeq += 1;
          turn.textBlocks.clear();
          turn.thinkingBlocks.clear();
          turn.hasTextInCurrentMessage = false;
        }
        return;
      }

      if (type === "message_update") {
        const msg = asRecord(record.message);
        const rawUsage = asRecord(record.usage) ?? asRecord(msg?.usage);
        if (rawUsage) {
          const parsed = parsePiUsage(rawUsage, asString(msg?.model));
          if (parsed) {
            turn.currentMessageUsage =
              !parsed.model && turn.currentMessageUsage?.model
                ? { ...parsed, model: turn.currentMessageUsage.model }
                : parsed;
          }
        }
        const ev = asRecord(record.assistantMessageEvent);
        if (!ev) return;
        const evType = asString(ev.type);
        const contentIndex = asNumber(ev.contentIndex) ?? 0;

        if (evType === "text_start") {
          if (!turn.textBlocks.has(contentIndex)) {
            const itemId = `${turn.turnId}:m${turn.messageSeq}:t${contentIndex}`;
            turn.textBlocks.set(contentIndex, {
              itemId,
              offset: 0,
              text: "",
              closed: false,
            });
            turn.emit.assistantStart(itemId);
          }
        } else if (evType === "text_delta") {
          const delta = asString(ev.delta) ?? "";
          if (!delta) return;
          let block = turn.textBlocks.get(contentIndex);
          if (!block) {
            const itemId = `${turn.turnId}:m${turn.messageSeq}:t${contentIndex}`;
            block = { itemId, offset: 0, text: "", closed: false };
            turn.textBlocks.set(contentIndex, block);
            turn.emit.assistantStart(itemId);
          }
          turn.emit.textDelta(block.itemId, block.offset, delta);
          block.offset += delta.length;
          block.text += delta;
          turn.hasTextInCurrentMessage = true;
        } else if (evType === "text_end") {
          const content = asString(ev.content);
          let block = turn.textBlocks.get(contentIndex);
          if (!block && content && content.length > 0) {
            const itemId = `${turn.turnId}:m${turn.messageSeq}:t${contentIndex}`;
            block = { itemId, offset: 0, text: "", closed: false };
            turn.textBlocks.set(contentIndex, block);
            turn.emit.assistantStart(itemId);
          }
          if (block && !block.closed) {
            const finalText = content ?? block.text;
            block.text = finalText;
            block.closed = true;
            if (finalText.length > 0) turn.hasTextInCurrentMessage = true;
            turn.emit.assistantDone(block.itemId, finalText);
          }
        } else if (evType === "thinking_start") {
          if (!turn.thinkingBlocks.has(contentIndex)) {
            const itemId = `${turn.turnId}:m${turn.messageSeq}:k${contentIndex}`;
            turn.thinkingBlocks.set(contentIndex, {
              itemId,
              offset: 0,
              text: "",
              startedAt: Date.now(),
              closed: false,
            });
            turn.emit.thinkingStart(itemId);
          }
        } else if (evType === "thinking_delta") {
          const delta = asString(ev.delta) ?? "";
          if (!delta) return;
          let block = turn.thinkingBlocks.get(contentIndex);
          if (!block) {
            const itemId = `${turn.turnId}:m${turn.messageSeq}:k${contentIndex}`;
            block = {
              itemId,
              offset: 0,
              text: "",
              startedAt: Date.now(),
              closed: false,
            };
            turn.thinkingBlocks.set(contentIndex, block);
            turn.emit.thinkingStart(itemId);
          }
          turn.emit.textDelta(block.itemId, block.offset, delta);
          block.offset += delta.length;
          block.text += delta;
        } else if (evType === "thinking_end") {
          const content = asString(ev.content);
          const block = turn.thinkingBlocks.get(contentIndex);
          if (block && !block.closed) {
            const finalText = content ?? block.text;
            block.text = finalText;
            block.closed = true;
            const seconds = Math.max(
              1,
              Math.round((Date.now() - block.startedAt) / 1000),
            );
            turn.emit.thinkingDone(block.itemId, finalText, seconds);
          }
        } else if (evType === "error") {
          const errMsg =
            asString(ev.error) ??
            asString(asRecord(ev.error)?.message) ??
            asString(ev.reason) ??
            "Pi provider stream error.";
          turn.emit.notice(
            `${turn.turnId}:notice:${turn.noticeSeq++}`,
            "error",
            errMsg,
          );
        }
        return;
      }

      if (type === "message_end") {
        const msg = asRecord(record.message);
        if (asString(msg?.role) === "assistant") {
          if (!turn.hasTextInCurrentMessage && Array.isArray(msg?.content)) {
            let idx = 0;
            for (const rawBlock of msg.content) {
              const b = asRecord(rawBlock);
              if (b && asString(b.type) === "text") {
                const text = asString(b.text) ?? "";
                if (text.length > 0 && !turn.textBlocks.has(idx)) {
                  const itemId = `${turn.turnId}:m${turn.messageSeq}:t${idx}`;
                  turn.emit.assistantStart(itemId);
                  turn.emit.textDelta(itemId, 0, text);
                  turn.emit.assistantDone(itemId, text);
                }
              }
              idx++;
            }
          }
          closeOpenBlocks(turn);
          const rawUsage = asRecord(msg?.usage);
          commitMessageUsage(
            turn,
            rawUsage ? parsePiUsage(rawUsage, asString(msg?.model)) : undefined,
          );
          if (asString(msg?.stopReason) === "error") {
            const errMsg = asString(msg?.errorMessage) ?? "Pi assistant turn failed.";
            turn.emit.notice(
              `${turn.turnId}:notice:${turn.noticeSeq++}`,
              "error",
              errMsg,
            );
          }
        }
        return;
      }

      if (type === "tool_execution_start") {
        closeOpenBlocks(turn);
        const callId = asString(record.toolCallId) ?? `tool-${turn.tools.size + 1}`;
        const name = asString(record.toolName) ?? "tool";
        const args = asRecord(record.args) ?? {};
        const info = classifyTool(name, args);
        const itemId = `${turn.turnId}:tool:${callId}`;
        const tracked: ToolState = {
          itemId,
          isTerminal: info.isTerminal,
          name,
          kind: info.kind,
          target: info.target,
          command: info.command,
          input: args,
        };
        turn.tools.set(callId, tracked);
        if (tracked.isTerminal) {
          turn.emit.terminal(itemId, {
            command: tracked.command,
            output: "",
            status: "running",
            startedAt: Date.now(),
          });
        } else {
          turn.emit.tool(itemId, {
            kind: tracked.kind,
            target: tracked.target,
            tool: tracked.name,
            callId,
            input: tracked.input,
            status: "running",
          });
        }
        return;
      }

      if (type === "tool_execution_update") {
        const callId = asString(record.toolCallId);
        if (!callId) return;
        const tracked = turn.tools.get(callId);
        if (!tracked) return;
        const output = truncate(
          extractResultText(record.partialResult),
          MAX_OUTPUT_CHARS,
        );
        if (tracked.isTerminal) {
          turn.emit.terminal(tracked.itemId, {
            command: tracked.command,
            output,
            status: "running",
          });
        } else {
          turn.emit.tool(tracked.itemId, {
            kind: tracked.kind,
            target: tracked.target,
            tool: tracked.name,
            callId,
            input: tracked.input,
            output,
            status: "running",
          });
        }
        return;
      }

      if (type === "tool_execution_end") {
        const callId = asString(record.toolCallId);
        if (!callId) return;
        const tracked = turn.tools.get(callId);
        if (!tracked) return;
        const resultRec = asRecord(record.result);
        const isError =
          record.isError === true || resultRec?.isError === true;
        const output = truncate(
          extractResultText(record.result),
          MAX_OUTPUT_CHARS,
        );
        const images = extractResultImages(record.result);
        if (tracked.isTerminal) {
          turn.emit.itemCompleted(tracked.itemId, {
            t: "terminal",
            command: tracked.command,
            output,
            status: isError ? "failed" : "succeeded",
          });
        } else {
          turn.emit.itemCompleted(tracked.itemId, {
            t: "tool",
            kind: tracked.kind,
            target: tracked.target,
            tool: tracked.name,
            callId,
            input: tracked.input,
            output,
            ...(images.length > 0 ? { images } : {}),
            status: isError ? "failed" : "succeeded",
          });
        }
        return;
      }

      if (type === "compaction_start") {
        turn.emit.activity("compacting", Date.now());
        return;
      }

      if (type === "compaction_end") {
        turn.emit.activity("waiting", Date.now());
        const errMsg = asString(record.errorMessage);
        if (errMsg) {
          turn.emit.notice(
            `${turn.turnId}:notice:${turn.noticeSeq++}`,
            "warning",
            `Compaction failed: ${errMsg}`,
          );
        }
        return;
      }

      if (type === "auto_retry_start") {
        const attempt = asNumber(record.attempt);
        const maxAttempts = asNumber(record.maxAttempts);
        const errMsg = asString(record.errorMessage) ?? "Retrying request";
        const suffix =
          attempt !== undefined && maxAttempts !== undefined
            ? ` (${attempt}/${maxAttempts})`
            : "";
        turn.emit.notice(
          `${turn.turnId}:notice:${turn.noticeSeq++}`,
          "retry",
          `${errMsg}${suffix}`,
        );
        return;
      }

      if (type === "agent_settled") {
        finishActiveTurn(record.aborted === true);
        return;
      }

      if (type === "agent_end" && record.willRetry !== true) {
        turn.sawAgentEnd = true;
        if (turn.promptAccepted && !turn.expectSettled) {
          finishActiveTurn(false);
        }
      }
    };

    const refreshThinkingLevels = async () => {
      try {
        const resp = await sendCommand({ type: "get_available_thinking_levels" }, 5000);
        if (resp.success === true) {
          const data = asRecord(resp.data);
          thinkingOptions = parseThinkingOptions(data?.levels);
          ctx.emit.state({
            effort: {
              options: thinkingOptions,
              selected: currentThinkingLevel,
            },
          });
        }
      } catch {
        // Older Pi versions may not support get_available_thinking_levels.
      }
    };

    const refreshState = async (emit: SessionEmitter) => {
      try {
        const stateResp = await sendCommand({ type: "get_state" }, 5000);
        if (stateResp.success === true) {
          const data = asRecord(stateResp.data);
          const sid = asString(data?.sessionId);
          if (sid) sessionId = sid;
          const modelRec = asRecord(data?.model);
          const mk = modelKey(asString(modelRec?.provider), asString(modelRec?.id));
          if (mk) currentModelKey = mk;
          const tl = asString(data?.thinkingLevel);
          if (tl) currentThinkingLevel = tl;
          const sname = asString(data?.sessionName);
          if (sname) emit.sessionRenamed(sname, true);
          emit.state({ sessionId });
        }
      } catch {
        // ignore
      }

      try {
        const modelsResp = await sendCommand({ type: "get_available_models" }, 5000);
        if (modelsResp.success === true) {
          const data = asRecord(modelsResp.data);
          const rawModels = Array.isArray(data?.models) ? data.models : [];
          modelOptions = rawModels
            .map(parseModelOption)
            .filter((opt): opt is KernelOption => opt !== null);
          emit.state({
            model: { options: modelOptions, selected: currentModelKey },
          });
        }
      } catch {
        // ignore
      }

      await refreshThinkingLevels();

      try {
        const cmdsResp = await sendCommand({ type: "get_commands" }, 5000);
        if (cmdsResp.success === true) {
          const data = asRecord(cmdsResp.data);
          const rawCmds = Array.isArray(data?.commands) ? data.commands : [];
          const commands: KernelCommand[] = [];
          for (const entry of rawCmds) {
            const rec = asRecord(entry);
            const name = asString(rec?.name)?.trim();
            if (!name) continue;
            commands.push({
              name,
              description: asString(rec?.description),
            });
          }
          emit.state({ commands });
        }
      } catch {
        // ignore
      }
    };

    const refreshStats = async (emit: SessionEmitter) => {
      try {
        const resp = await sendCommand({ type: "get_session_stats" }, 5000);
        if (resp.success !== true) return;
        const data = asRecord(resp.data);
        if (!data) return;
        const cost = asNumber(data.cost);
        if (cost !== undefined) {
          emit.stats({ costUsd: cost });
        }
        const cu = asRecord(data.contextUsage);
        const used = asNumber(cu?.tokens);
        const window = asNumber(cu?.contextWindow);
        if (used !== undefined && window !== undefined && window > 0) {
          emit.usage({ used, window });
          emit.state({ contextWindow: window });
        }
      } catch {
        // ignore
      }
    };

    const startProcess = async (emit: SessionEmitter): Promise<void> => {
      const executable = resolveBinary(ctx.host);
      if (!executable) {
        emit.health({
          status: "failed",
          message: `${BINARY} not found. Install with: ${INSTALL_COMMAND}`,
        });
        throw new Error(`${BINARY} not found. Install with: ${INSTALL_COMMAND}`);
      }

      const prevResources = activeResources;
      activeResources = null;
      await cleanupResources(prevResources);

      const args: string[] = ["--mode", "rpc"];
      const disablesBuiltinTools =
        Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;
      if (disablesBuiltinTools) {
        // Verified against @earendil-works/pi-coding-agent 0.85.1: `--no-tools`
        // drops extension tools too, while `--no-builtin-tools` drops only
        // built-in local tools and keeps `--extension` MCP tools active.
        args.push("--no-builtin-tools");
      }
      const provider = asString(ctx.host.config.provider)?.trim();
      const model =
        ctx.settings.model?.trim() || asString(ctx.host.config.model)?.trim();
      if (provider) args.push("--provider", provider);
      if (model) args.push("--model", model);
      const sessionDir = asString(ctx.host.config.sessionDir)?.trim();
      if (sessionDir) args.push("--session-dir", sessionDir);
      if (ctx.host.config.noSession === true) args.push("--no-session");

      const resources: SessionResources = {
        tempDir: null,
        mcpBridge: null,
        closePromise: null,
      };
      const ensureTempDir = (): string => {
        if (!resources.tempDir) {
          resources.tempDir = mkdtempSync(join(tmpdir(), "baocode-pi-"));
          if (process.platform !== "win32") {
            chmodSync(resources.tempDir, 0o700);
          }
        }
        return resources.tempDir;
      };

      // Pi only resumes existing sessions via `switch_session` when `ctx.resume.path`
      // is provided; an `id`-only record (e.g. from PluginClaudeTransport) starts fresh.
      const isResume = Boolean(ctx.resume?.path);
      const brief = resolveBrief();
      pendingBriefFallback = null;

      let child: ReturnType<typeof Bun.spawn>;
      try {
        if (!isResume && brief) {
          const briefBody = formatForeignBriefBody(brief);
          if (briefBody) {
            const briefPath = join(ensureTempDir(), "brief.md");
            writePrivateFile(briefPath, briefBody);
            args.push(
              brief.ownPrompt === true ? "--system-prompt" : "--append-system-prompt",
              briefPath,
            );
          }
        }

        const mcpBridge = preparePiMcpBridge(ctx);
        let mcpEnv: Record<string, string> = {};
        if (mcpBridge) {
          resources.mcpBridge = mcpBridge;
          mcpEnv = mcpBridge.env;
          const extPath = join(ensureTempDir(), "mcp-bridge.mjs");
          writePrivateFile(extPath, mcpBridge.extensionSource);
          args.push("--extension", extPath);
        }

        args.push(...parseCliArgs(asString(ctx.host.config.extraArgs)));

        emit.health({ status: "starting" });
        stderrBuf = "";

        child = Bun.spawn([executable, ...args], {
          cwd: ctx.cwd,
          env: { ...ctx.host.env, ...mcpEnv },
          stdin: "pipe",
          stdout: "pipe",
          stderr: "pipe",
        });
        if (disposed) {
          try {
            child.kill();
          } catch {
            // ignore
          }
          throw new Error("Pi session disposed");
        }
        proc = child;
        activeResources = resources;
      } catch (err) {
        await cleanupResources(resources);
        if (!disposed) {
          emit.health({
            status: "failed",
            message: err instanceof Error ? err.message : String(err),
          });
        }
        throw err;
      }

      // Strict LF-only framing per Pi RPC docs (do NOT split on U+2028/U+2029).
      void (async () => {
        const reader = (child.stdout as ReadableStream<Uint8Array>).getReader();
        const decoder = new TextDecoder("utf-8");
        let buffer = "";
        try {
          while (true) {
            const { value, done } = await reader.read();
            if (done) break;
            buffer += decoder.decode(value, { stream: true });
            let nl = buffer.indexOf("\n");
            while (nl !== -1) {
              let line = buffer.slice(0, nl);
              buffer = buffer.slice(nl + 1);
              if (line.endsWith("\r")) line = line.slice(0, -1);
              if (line.length > 0) {
                try {
                  const parsed = asRecord(JSON.parse(line));
                  if (parsed) handleRecord(parsed);
                } catch {
                  ctx.host.log("debug", "Ignoring non-JSON line from pi", {
                    line,
                  });
                }
              }
              nl = buffer.indexOf("\n");
            }
          }
          buffer += decoder.decode();
          if (buffer.endsWith("\r")) buffer = buffer.slice(0, -1);
          if (buffer.length > 0) {
            try {
              const parsed = asRecord(JSON.parse(buffer));
              if (parsed) handleRecord(parsed);
            } catch {
              // ignore trailing noise
            }
          }
        } finally {
          reader.releaseLock();
        }
      })();

      void (async () => {
        const reader = (child.stderr as ReadableStream<Uint8Array>).getReader();
        const decoder = new TextDecoder("utf-8");
        try {
          while (true) {
            const { value, done } = await reader.read();
            if (done) break;
            stderrBuf += decoder.decode(value, { stream: true });
            if (stderrBuf.length > MAX_STDERR_CHARS) {
              stderrBuf = stderrBuf.slice(-MAX_STDERR_CHARS);
            }
          }
        } finally {
          reader.releaseLock();
        }
      })();

      void child.exited.then((code) => {
        if (proc === child) {
          proc = null;
          ready = false;
          startPromise = null;
        }
        if (activeResources === resources) {
          activeResources = null;
        }
        void cleanupResources(resources);
        const detail = stderrBuf.trim();
        const reason = detail
          ? `Pi RPC process exited with code ${code}: ${detail}`
          : `Pi RPC process exited with code ${code}`;
        for (const [id, entry] of pending) {
          clearTimeout(entry.timer);
          entry.reject(new Error(reason));
          pending.delete(id);
        }
        if (activeTurn) {
          finishActiveTurn(disposed, disposed ? undefined : reason);
        }
        if (!disposed) {
          ctx.emit.health({
            status: "failed",
            message: `pi exited (${code})`,
            detail: detail || undefined,
          });
        }
      });

      if (ctx.resume?.path) {
        let switched = false;
        try {
          const resp = await sendCommand(
            { type: "switch_session", sessionPath: ctx.resume.path },
            5000,
          );
          const data = asRecord(resp.data);
          switched = resp.success === true && data?.cancelled !== true;
        } catch (err) {
          ctx.host.log("warn", "Failed to switch pi session", {
            error: err instanceof Error ? err.message : String(err),
          });
        }
        if (switched) {
          // Establish baseline cumulative session cost before Turn 1 starts so a
          // later refreshStats after a failed/cancelled turn isn't billed to Turn 1.
          await refreshStats(emit);
        } else if (brief) {
          pendingBriefFallback = formatForeignBriefReminder(brief);
        }
      }

      await refreshState(emit);
      if (proc === child) ready = true;
      emit.health({ status: "ready" });
    };

    const ensureStarted = (emit: SessionEmitter): Promise<void> => {
      if (proc && ready) return Promise.resolve();
      if (!startPromise) {
        startPromise = startProcess(emit).catch((err) => {
          startPromise = null;
          throw err;
        });
      }
      return startPromise;
    };

    const shutdownProcess = async () => {
      const child = proc;
      const resources = activeResources;
      proc = null;
      activeResources = null;
      ready = false;
      startPromise = null;
      try {
        if (!child) return;
        try {
          const stdin = child.stdin;
          if (stdin && typeof stdin !== "number") {
            stdin.end();
          }
        } catch {
          // ignore
        }
        let timer: ReturnType<typeof setTimeout> | undefined;
        const raced = await Promise.race([
          child.exited,
          new Promise<"timeout">((resolve) => {
            timer = setTimeout(() => resolve("timeout"), SHUTDOWN_GRACE_MS);
          }),
        ]);
        if (timer) clearTimeout(timer);
        if (raced === "timeout") {
          try {
            child.kill("SIGTERM");
          } catch {
            return;
          }
          let killTimer: ReturnType<typeof setTimeout> | undefined;
          const raced2 = await Promise.race([
            child.exited,
            new Promise<"timeout">((resolve) => {
              killTimer = setTimeout(() => resolve("timeout"), 1000);
            }),
          ]);
          if (killTimer) clearTimeout(killTimer);
          if (raced2 === "timeout") {
            try {
              child.kill("SIGKILL");
            } catch {
              // ignore
            }
          }
        }
      } finally {
        await cleanupResources(resources);
      }
    };

    return {
      async prepare(emit) {
        try {
          await ensureStarted(emit);
        } catch {
          // Health state already emitted.
        }
      },

      async restart() {
        await shutdownProcess();
        if (!disposed) {
          await ensureStarted(ctx.emit);
        }
      },

      async select(kind, id) {
        if (kind === "model") {
          const slash = id.indexOf("/");
          const provider = slash > 0 ? id.slice(0, slash) : undefined;
          const modelId = slash > 0 ? id.slice(slash + 1) : id;
          if (proc && provider) {
            const resp = await sendCommand({
              type: "set_model",
              provider,
              modelId,
            });
            if (resp.success === true) {
              currentModelKey = id;
              ctx.emit.state({
                model: { options: modelOptions, selected: currentModelKey },
              });
              await refreshThinkingLevels();
            } else {
              throw new Error(
                asString(resp.error) ?? `Failed to switch model to ${id}`,
              );
            }
          } else {
            currentModelKey = id;
            ctx.emit.state({
              model: { options: modelOptions, selected: currentModelKey },
            });
          }
        } else if (kind === "effort") {
          if (proc) {
            const resp = await sendCommand({
              type: "set_thinking_level",
              level: id,
            });
            if (resp.success === true) {
              currentThinkingLevel = id;
              ctx.emit.state({
                effort: {
                  options: thinkingOptions,
                  selected: currentThinkingLevel,
                },
              });
            } else {
              throw new Error(
                asString(resp.error) ?? `Failed to set thinking level to ${id}`,
              );
            }
          } else {
            currentThinkingLevel = id;
            ctx.emit.state({
              effort: {
                options: thinkingOptions,
                selected: currentThinkingLevel,
              },
            });
          }
        }
      },

      async rename(title) {
        if (!proc) return;
        const resp = await sendCommand({
          type: "set_session_name",
          name: title,
        });
        if (resp.success !== true) {
          throw new Error(asString(resp.error) ?? "Failed to rename Pi session");
        }
        ctx.emit.sessionRenamed(title, false);
      },

      async send(turn, emit) {
        const startedAt = Date.now();
        emit.turnStarted(turn.id);
        emit.userMessage(`${turn.id}:user`, turn);

        try {
          await ensureStarted(emit);
        } catch (err) {
          const message = err instanceof Error ? err.message : String(err);
          emit.notice(`${turn.id}:error`, "error", message);
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        emit.activity("waiting", startedAt);

        let resolveTurn!: (aborted: boolean) => void;
        const turnDone = new Promise<boolean>((resolve) => {
          resolveTurn = resolve;
        });

        const turnState: ActiveTurn = {
          turnId: turn.id,
          emit,
          startedAt,
          messageSeq: 0,
          noticeSeq: 0,
          textBlocks: new Map(),
          thinkingBlocks: new Map(),
          tools: new Map(),
          expectSettled: true,
          promptAccepted: false,
          sawAgentEnd: false,
          hasTextInCurrentMessage: false,
          settled: false,
          resolve: resolveTurn,
        };
        // Install listener before issuing `prompt` so fast completions are never missed.
        activeTurn = turnState;

        const briefReminder = pendingBriefFallback;
        pendingBriefFallback = null;
        const payload: Record<string, unknown> = {
          type: "prompt",
          message: formatPrompt(turn, briefReminder),
        };
        if (turn.images && turn.images.length > 0) {
          payload.images = turn.images.map((img) => ({
            type: "image",
            data: img.data,
            mimeType: img.mediaType,
          }));
        }

        try {
          const resp = await sendCommand(payload);
          if (resp.success !== true) {
            const errMsg =
              asString(resp.error) ?? "Pi rejected the prompt command.";
            finishActiveTurn(false, errMsg);
          } else {
            const data = asRecord(resp.data);
            const disposition = asString(data?.disposition);
            turnState.promptAccepted = true;
            if (disposition === "handled") {
              finishActiveTurn(false);
            } else if (disposition === undefined) {
              // Older Pi 0.x releases emit `agent_end` without `agent_settled`.
              turnState.expectSettled = false;
              if (turnState.sawAgentEnd) {
                finishActiveTurn(false);
              }
            }
          }
        } catch (err) {
          const errMsg = err instanceof Error ? err.message : String(err);
          finishActiveTurn(false, errMsg);
        }

        const aborted = await turnDone;
        commitMessageUsage(turnState);
        emit.activity(null);
        if (proc && !disposed) {
          await refreshStats(emit);
        }

        const finishedAt = Date.now();
        emit.turnEnded(turn.id, {
          interrupted: aborted || undefined,
          workedMs: finishedAt - startedAt,
          ...(turnState.usage ? { usage: turnState.usage } : {}),
          finishedAt,
        });
      },

      async cancel() {
        if (!proc || !activeTurn) return;
        try {
          await sendCommand({ type: "clear_queue" }, 2000).catch(() => {});
          await sendCommand({ type: "abort" }, 3000);
        } catch {
          try {
            proc?.kill("SIGTERM");
          } catch {
            // ignore
          }
          finishActiveTurn(true);
        }
      },

      async dispose() {
        disposed = true;
        finishActiveTurn(true);
        await shutdownProcess();
      },
    };
  },
});
