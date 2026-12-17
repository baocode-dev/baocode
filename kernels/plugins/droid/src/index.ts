import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  defineKernel,
  findExecutable,
  formatForeignBriefReminder,
  parseCliArgs,
  resolveSessionMcpServers,
  type HealthCheckResult,
  type ImageAttachment,
  type KernelCapability,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelTurn,
  type McpHttpServerConfig,
  type ResolvedMcpEndpoints,
  type SessionEmitter,
  type ToolKind,
  type TurnUsage,
} from "@baocode/kernel-sdk";

const BINARY = "droid";
const INSTALL_COMMAND = "curl -fsSL https://app.factory.ai/cli | sh";
const LOGIN_HINT =
  "Run `droid` in a terminal to sign in via browser, or set FACTORY_API_KEY.";
const VERSION_TIMEOUT_MS = 3000;
const KILL_GRACE_MS = 1500;
const MAX_STDERR_CHARS = 16 * 1024;
const MAX_OUTPUT_CHARS = 64 * 1024;

export const DROID_CAPABILITIES: readonly KernelCapability[] = [
  "model",
  "permission",
  "effort",
  "usage",
];

// Non-deprecated models reported by `droid exec --help` (v0.164.0).
const MODEL_OPTIONS: KernelOption[] = [
  { id: "claude-opus-4-7", label: "Claude Opus 4.7", description: "Default", brand: "anthropic" },
  { id: "claude-opus-4-7-fast", label: "Claude Opus 4.7 Fast", brand: "anthropic" },
  { id: "claude-opus-4-6", label: "Claude Opus 4.6", brand: "anthropic" },
  { id: "claude-sonnet-4-6", label: "Claude Sonnet 4.6", brand: "anthropic" },
  { id: "claude-haiku-4-5-20251001", label: "Claude Haiku 4.5", brand: "anthropic" },
  { id: "gpt-5.5", label: "GPT-5.5", brand: "openai" },
  { id: "gpt-5.5-fast", label: "GPT-5.5 Fast", brand: "openai" },
  { id: "gpt-5.5-pro", label: "GPT-5.5 Pro", brand: "openai" },
  { id: "gpt-5.4", label: "GPT-5.4", brand: "openai" },
  { id: "gpt-5.4-mini", label: "GPT-5.4 Mini", brand: "openai" },
  { id: "gpt-5.3-codex", label: "GPT-5.3-Codex", brand: "openai" },
  { id: "gemini-3.1-pro-preview", label: "Gemini 3.1 Pro", brand: "gemini" },
  { id: "gemini-3-flash-preview", label: "Gemini 3 Flash", brand: "gemini" },
  { id: "glm-5.1", label: "Droid Core (GLM-5.1)", brand: "zhipu" },
  { id: "kimi-k2.6", label: "Droid Core (Kimi K2.6)", brand: "kimi" },
  { id: "deepseek-v4-pro", label: "Droid Core (DeepSeek V4 Pro)", brand: "deepseek" },
  { id: "minimax-m2.7", label: "Droid Core (MiniMax M2.7)", brand: "minimax" },
];

const AUTONOMY_OPTIONS: KernelOption[] = [
  { id: "readonly", label: "Read-only", description: "Default; no file or system modifications" },
  { id: "low", label: "Auto: Low", description: "Basic file edits; no system changes" },
  { id: "medium", label: "Auto: Medium", description: "Dev tasks, builds, local git, installs" },
  { id: "high", label: "Auto: High", description: "Production ops and git push", caution: true },
  {
    id: "unsafe",
    label: "Skip permissions (unsafe)",
    description: "Pass --skip-permissions-unsafe (cannot combine with --auto)",
    caution: true,
  },
];

const EFFORT_OPTIONS: KernelOption[] = [
  { id: "default", label: "Default", description: "Use model default" },
  { id: "off", label: "Off" },
  { id: "low", label: "Low" },
  { id: "medium", label: "Medium" },
  { id: "high", label: "High" },
  { id: "xhigh", label: "Extra High" },
  { id: "max", label: "Max" },
];

interface TrackedTool {
  itemId: string;
  isTerminal: boolean;
  name: string;
  kind: ToolKind;
  target: string;
  command: string;
  input: Record<string, unknown>;
}

function asString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function asNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function normalizeModel(value: unknown): string | undefined {
  const model = asString(value)?.trim();
  if (!model || model === "<synthetic>" || model === "default") return undefined;
  return model;
}

function setPosixMode(filePath: string, mode: number): void {
  if (process.platform !== "win32") {
    chmodSync(filePath, mode);
  }
}

function resolveOrigHome(env: Record<string, string | undefined>): string {
  if (process.platform === "win32") {
    return asString(env.USERPROFILE)?.trim() || asString(env.HOME)?.trim() || "";
  }
  return asString(env.HOME)?.trim() || asString(env.USERPROFILE)?.trim() || "";
}

function linkOrCopyEntry(
  src: string,
  dest: string,
  isDir: boolean,
  log: KernelHostContext["log"],
): void {
  const linkType = isDir
    ? process.platform === "win32"
      ? "junction"
      : "dir"
    : "file";
  try {
    symlinkSync(src, dest, linkType);
    return;
  } catch (err) {
    if (!isDir) {
      try {
        copyFileSync(src, dest);
        return;
      } catch {
        // fall through to debug log
      }
    }
    log("debug", "Skipping entry while building Droid HOME overlay", {
      src,
      error: err instanceof Error ? err.message : String(err),
    });
  }
}

function symlinkDirectoryContents(
  sourceDir: string,
  targetDir: string,
  skipName: string,
  log: KernelHostContext["log"],
  avoidPath?: string,
): void {
  const caseInsensitive =
    process.platform === "win32" || process.platform === "darwin";
  const skipLower = skipName.toLowerCase();
  let entries;
  try {
    if (!existsSync(sourceDir) || !statSync(sourceDir).isDirectory()) return;
    entries = readdirSync(sourceDir, { withFileTypes: true });
  } catch (err) {
    log("debug", "Failed to read directory while building Droid HOME overlay", {
      path: sourceDir,
      error: err instanceof Error ? err.message : String(err),
    });
    return;
  }
  for (const entry of entries) {
    if (
      caseInsensitive
        ? entry.name.toLowerCase() === skipLower
        : entry.name === skipName
    ) {
      continue;
    }
    const src = join(sourceDir, entry.name);
    if (avoidPath && src === avoidPath) continue;
    let isDir = entry.isDirectory();
    if (entry.isSymbolicLink()) {
      try {
        isDir = statSync(src).isDirectory();
      } catch {
        isDir = false;
      }
    }
    linkOrCopyEntry(src, join(targetDir, entry.name), isDir, log);
  }
}

// Matches Factory Droid `mcp.json` schema (`https://docs.factory.com/harness/mcp`).
function buildDroidMcpServers(
  servers: readonly McpHttpServerConfig[],
): Record<string, Record<string, unknown>> {
  const out: Record<string, Record<string, unknown>> = {};
  for (const server of servers) {
    const entry: Record<string, unknown> = {
      type: "http",
      url: server.url,
      disabled: false,
      oauth: false,
    };
    if (server.headers && Object.keys(server.headers).length > 0) {
      entry.headers = { ...server.headers };
    }
    out[server.name] = entry;
  }
  return out;
}

function truncate(text: string, max: number): string {
  return text.length > max ? text.slice(0, max) : text;
}

function buildEnv(
  ctx: KernelHostContext,
  mcpHomeDir?: string | null,
): Record<string, string | undefined> {
  const env: Record<string, string | undefined> = { ...ctx.env };
  const apiKey = ctx.secrets.apiKey?.trim();
  if (apiKey) env.FACTORY_API_KEY = apiKey;
  if (mcpHomeDir) {
    const origHome = resolveOrigHome(ctx.env);
    if (origHome) {
      if (!env.XDG_CONFIG_HOME) env.XDG_CONFIG_HOME = join(origHome, ".config");
      if (!env.XDG_CACHE_HOME) env.XDG_CACHE_HOME = join(origHome, ".cache");
      if (!env.XDG_DATA_HOME) {
        env.XDG_DATA_HOME = join(origHome, ".local", "share");
      }
    }
    env.HOME = mcpHomeDir;
    if (process.platform === "win32") {
      env.USERPROFILE = mcpHomeDir;
    }
  }
  return env;
}

function resolveBinary(ctx: KernelHostContext): string | null {
  const configuredPath = asString(ctx.config.binaryPath);
  return findExecutable(BINARY, { configuredPath, env: ctx.env });
}

function classifyTool(
  name: string,
  input: Record<string, unknown>,
): { kind: ToolKind; isTerminal: boolean; target: string; command: string } {
  const lower = name.toLowerCase();
  const command =
    asString(input.command) ??
    asString(input.cmd) ??
    asString(input.script) ??
    "";
  const filePath =
    asString(input.file_path) ??
    asString(input.filePath) ??
    asString(input.path) ??
    asString(input.file) ??
    "";

  if (
    lower === "execute" ||
    lower === "execute-cli" ||
    lower === "bash" ||
    lower === "shell" ||
    lower === "run_command"
  ) {
    return {
      kind: "command",
      isTerminal: true,
      target: command || name,
      command: command || name,
    };
  }
  if (lower.includes("read") || lower === "view") {
    return { kind: "read", isTerminal: false, target: filePath || name, command };
  }
  if (
    lower.includes("edit") ||
    lower.includes("write") ||
    lower.includes("create") ||
    lower.includes("patch") ||
    lower.includes("applypatch") ||
    lower.includes("delete")
  ) {
    return { kind: "edit", isTerminal: false, target: filePath || name, command };
  }
  if (lower.includes("grep")) {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return { kind: "grep", isTerminal: false, target: pattern || filePath || name, command };
  }
  if (lower.includes("glob") || lower.includes("find") || lower.includes("search")) {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return { kind: "search", isTerminal: false, target: pattern || filePath || name, command };
  }
  if (lower.includes("ls") || lower.includes("list")) {
    return { kind: "listDir", isTerminal: false, target: filePath || ".", command };
  }
  if (lower.includes("web") || lower.includes("fetch")) {
    const url = asString(input.url) ?? asString(input.query) ?? "";
    return { kind: "web", isTerminal: false, target: url || name, command };
  }
  if (lower.includes("todo")) {
    return { kind: "todo", isTerminal: false, target: name, command };
  }
  if (lower.includes("task") || lower.includes("agent") || lower.includes("droid")) {
    const desc = asString(input.description) ?? asString(input.prompt) ?? "";
    return { kind: "agent", isTerminal: false, target: desc || name, command };
  }
  if (lower.includes("mcp")) {
    return { kind: "mcp", isTerminal: false, target: filePath || name, command };
  }
  return {
    kind: "other",
    isTerminal: false,
    target: filePath || command || name,
    command,
  };
}

function flattenValue(value: unknown): string {
  if (typeof value === "string") return value;
  const rec = asRecord(value);
  if (rec && Array.isArray(rec.content)) {
    return flattenValue(rec.content);
  }
  if (Array.isArray(value)) {
    const parts: string[] = [];
    for (const item of value) {
      if (typeof item === "string") parts.push(item);
      else {
        const rec = asRecord(item);
        const text = rec ? asString(rec.text) : undefined;
        if (text) parts.push(text);
      }
    }
    return parts.join("\n");
  }
  if (value == null) return "";
  try {
    return JSON.stringify(value, null, 2);
  } catch {
    return String(value);
  }
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function collectImages(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) collectImages(entry, out);
    return;
  }
  const rec = asRecord(value);
  if (!rec) return;
  if (rec.type !== "image") {
    if (Array.isArray(rec.content)) collectImages(rec.content, out);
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

function extractResultImages(value: unknown): ImageAttachment[] {
  const images: ImageAttachment[] = [];
  collectImages(value, images);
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

function formatPrompt(turn: KernelTurn, brief?: string): string {
  const parts: string[] = [];
  if (brief && brief.trim()) {
    parts.push(brief.trim());
  }
  if (turn.notes && turn.notes.length > 0) {
    for (const note of turn.notes) {
      if (note.trim()) parts.push(note.trim());
    }
  }
  parts.push(turn.text);
  return parts.join("\n\n");
}

function terminateProcess(proc: ReturnType<typeof Bun.spawn>): void {
  try {
    proc.kill("SIGTERM");
  } catch {
    return;
  }
  const timer = setTimeout(() => {
    try {
      proc.kill("SIGKILL");
    } catch {
      // ignore
    }
  }, KILL_GRACE_MS);
  proc.exited.finally(() => clearTimeout(timer));
}

async function readStreamLines(
  stream: ReadableStream<Uint8Array>,
  onLine: (line: string) => void,
): Promise<void> {
  const reader = stream.getReader();
  const decoder = new TextDecoder("utf-8");
  let buffer = "";
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let newlineIdx = buffer.indexOf("\n");
      while (newlineIdx !== -1) {
        let line = buffer.slice(0, newlineIdx);
        buffer = buffer.slice(newlineIdx + 1);
        if (line.endsWith("\r")) line = line.slice(0, -1);
        if (line.length > 0) onLine(line);
        newlineIdx = buffer.indexOf("\n");
      }
    }
    buffer += decoder.decode();
    if (buffer.endsWith("\r")) buffer = buffer.slice(0, -1);
    if (buffer.length > 0) onLine(buffer);
  } finally {
    reader.releaseLock();
  }
}

function modelOptionsWith(selected: string): KernelOption[] {
  if (!selected || MODEL_OPTIONS.some((m) => m.id === selected)) {
    return MODEL_OPTIONS;
  }
  return [{ id: selected, label: selected, description: "Custom model" }, ...MODEL_OPTIONS];
}

export default defineKernel({
  capabilities: [...DROID_CAPABILITIES],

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
    const probe = await readVersion(executable, buildEnv(ctx));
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
    let sessionId: string | null = ctx.resume?.id ?? null;
    let selectedModel =
      ctx.settings.model?.trim() ||
      asString(ctx.host.config.model)?.trim() ||
      "claude-opus-4-7";
    let selectedAutonomy =
      ctx.settings.permission?.trim() ||
      asString(ctx.host.config.autonomy)?.trim() ||
      "readonly";
    let selectedEffort =
      ctx.settings.effort?.trim() ||
      asString(ctx.host.config.reasoningEffort)?.trim() ||
      "default";
    let activeProc: ReturnType<typeof Bun.spawn> | null = null;
    let cancelled = false;
    let disposed = false;
    let statePublished = false;
    let briefInjected = Boolean(ctx.resume?.id);
    let sessionCostUsd = 0;
    let resolvedMcp: ResolvedMcpEndpoints | null = null;
    let mcpHomeDir: string | null = null;

    const cleanupMcpFiles = () => {
      const dir = mcpHomeDir;
      mcpHomeDir = null;
      if (dir) {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch {
          // ignore cleanup errors
        }
      }
    };

    const closeMcp = async () => {
      cleanupMcpFiles();
      const mcp = resolvedMcp;
      resolvedMcp = null;
      if (mcp) {
        await mcp.close();
      }
    };

    // One-shot `droid exec -o stream-json` has no `--mcp-config` flag, no
    // `mcpServers` key in `--settings`, and no `FACTORY_HOME` env var; it loads
    // user MCP servers strictly from `$HOME/.factory/mcp.json`. Build a
    // session-scoped `0o700` HOME overlay only when MCP servers are present.
    const ensureMcpHomeOverlay = (): string | null => {
      if (!resolvedMcp) {
        resolvedMcp = resolveSessionMcpServers(ctx);
      }
      if (resolvedMcp.servers.length === 0) {
        return null;
      }
      if (mcpHomeDir && existsSync(join(mcpHomeDir, ".factory", "mcp.json"))) {
        return mcpHomeDir;
      }
      let tempHome: string | null = null;
      try {
        tempHome = mkdtempSync(join(tmpdir(), "baocode-droid-home-"));
        setPosixMode(tempHome, 0o700);
        const origHome = resolveOrigHome(ctx.host.env);
        if (origHome) {
          symlinkDirectoryContents(
            origHome,
            tempHome,
            ".factory",
            ctx.host.log,
            tempHome,
          );
        }
        const factoryDir = join(tempHome, ".factory");
        mkdirSync(factoryDir, { recursive: true, mode: 0o700 });
        setPosixMode(factoryDir, 0o700);

        const origFactoryDir = origHome ? join(origHome, ".factory") : "";
        let base: Record<string, unknown> = {};
        if (origFactoryDir) {
          symlinkDirectoryContents(
            origFactoryDir,
            factoryDir,
            "mcp.json",
            ctx.host.log,
          );
          const origMcpPath = join(origFactoryDir, "mcp.json");
          if (existsSync(origMcpPath)) {
            try {
              const parsed = asRecord(
                JSON.parse(readFileSync(origMcpPath, "utf8")),
              );
              if (parsed) {
                base = parsed;
              } else {
                ctx.host.log(
                  "warn",
                  "Ignoring non-object Droid mcp.json while merging MCP servers",
                  { path: origMcpPath },
                );
              }
            } catch (err) {
              ctx.host.log(
                "warn",
                "Failed to read Droid mcp.json while merging MCP servers",
                {
                  path: origMcpPath,
                  error: err instanceof Error ? err.message : String(err),
                },
              );
            }
          }
        }
        const existingServers = asRecord(base.mcpServers) ?? {};
        const merged: Record<string, unknown> = {
          ...base,
          mcpServers: {
            ...existingServers,
            ...buildDroidMcpServers(resolvedMcp.servers),
          },
        };
        const outPath = join(factoryDir, "mcp.json");
        writeFileSync(outPath, JSON.stringify(merged, null, 2), {
          encoding: "utf8",
          mode: 0o600,
        });
        setPosixMode(outPath, 0o600);
        mcpHomeDir = tempHome;
        return tempHome;
      } catch (err) {
        if (tempHome) {
          try {
            rmSync(tempHome, { recursive: true, force: true });
          } catch {
            // ignore
          }
        }
        throw err;
      }
    };

    const publishState = (emit: SessionEmitter) => {
      statePublished = true;
      emit.state({
        sessionId,
        model: {
          options: modelOptionsWith(selectedModel),
          selected: selectedModel,
        },
        permission: {
          options: AUTONOMY_OPTIONS,
          selected: selectedAutonomy,
        },
        effort: {
          options: EFFORT_OPTIONS,
          selected: selectedEffort,
        },
      });
    };

    const buildArgs = (): string[] => {
      const args: string[] = ["exec", "--output-format", "stream-json"];
      if (ctx.cwd) {
        args.push("--cwd", ctx.cwd);
      }
      if (sessionId) {
        args.push("-s", sessionId);
      }
      if (selectedModel) {
        args.push("--model", selectedModel);
      }
      // `droid exec --help`: --skip-permissions-unsafe cannot be combined with --auto.
      if (selectedAutonomy === "unsafe") {
        args.push("--skip-permissions-unsafe");
      } else if (
        selectedAutonomy === "low" ||
        selectedAutonomy === "medium" ||
        selectedAutonomy === "high"
      ) {
        args.push("--auto", selectedAutonomy);
      }
      if (selectedEffort && selectedEffort !== "default") {
        args.push("--reasoning-effort", selectedEffort);
      }
      if (ctx.host.config.useSpec === true) {
        args.push("--use-spec");
      }
      // Note: per `docs.factory.ai/cli/droid-exec/overview`, `droid exec` has
      // no `--disable-builtin-tools` flag (`--disabled-tools` was replaced by
      // `--only-tools` / `--remove-tools`, which abort before start on any
      // unknown/model-absent tool name). For `workspace.tools: []`, rely on the
      // isolated scratch `cwd`, remote prompt, and `remote` MCP server instead
      // of passing a version- or model-fragile tool flag.
      args.push(...parseCliArgs(asString(ctx.host.config.extraArgs)));
      return args;
    };

    return {
      prepare(emit) {
        publishState(emit);
      },

      select(kind, id) {
        if (kind === "model") {
          selectedModel = id;
          ctx.emit.state({
            model: {
              options: modelOptionsWith(selectedModel),
              selected: selectedModel,
            },
          });
        } else if (
          kind === "permission" &&
          AUTONOMY_OPTIONS.some((opt) => opt.id === id)
        ) {
          selectedAutonomy = id;
          ctx.emit.state({
            permission: {
              options: AUTONOMY_OPTIONS,
              selected: selectedAutonomy,
            },
          });
        } else if (
          kind === "effort" &&
          EFFORT_OPTIONS.some((opt) => opt.id === id)
        ) {
          selectedEffort = id;
          ctx.emit.state({
            effort: {
              options: EFFORT_OPTIONS,
              selected: selectedEffort,
            },
          });
        }
      },

      async send(turn, emit) {
        const startedAt = Date.now();
        cancelled = false;
        if (!statePublished) publishState(emit);

        emit.turnStarted(turn.id);
        emit.userMessage(`${turn.id}:user`, turn);

        const executable = resolveBinary(ctx.host);
        if (!executable) {
          emit.health({
            status: "failed",
            message: `${BINARY} not found. Install with: ${INSTALL_COMMAND}`,
          });
          emit.notice(
            `${turn.id}:error`,
            "error",
            `${BINARY} CLI not found. Install it with \`${INSTALL_COMMAND}\` and run \`droid\`.`,
          );
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        emit.activity("waiting", startedAt);
        let overlayHome: string | null = null;
        try {
          overlayHome = ensureMcpHomeOverlay();
        } catch (err) {
          await closeMcp();
          const message = err instanceof Error ? err.message : String(err);
          emit.activity(null);
          emit.notice(
            `${turn.id}:error`,
            "error",
            `Failed to prepare droid MCP config: ${message}`,
          );
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }
        if (disposed) {
          await closeMcp();
          emit.activity(null);
          emit.turnEnded(turn.id, {
            interrupted: true,
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        const args = buildArgs();
        const env = buildEnv(ctx.host, overlayHome);

        let proc: ReturnType<typeof Bun.spawn>;
        try {
          proc = Bun.spawn([executable, ...args], {
            cwd: ctx.cwd,
            env,
            stdin: "pipe",
            stdout: "pipe",
            stderr: "pipe",
          });
        } catch (err) {
          await closeMcp();
          const message = err instanceof Error ? err.message : String(err);
          emit.activity(null);
          emit.notice(`${turn.id}:error`, "error", `Failed to start droid: ${message}`);
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        activeProc = proc;

        // Pass prompt on stdin (supported by `droid exec` per CLI help).
        const includeBrief = !briefInjected && !sessionId;
        const briefReminder =
          includeBrief && ctx.brief
            ? formatForeignBriefReminder(ctx.brief)
            : null;
        const prompt = formatPrompt(turn, briefReminder ?? undefined);
        try {
          const stdin = proc.stdin;
          if (stdin && typeof stdin !== "number") {
            stdin.write(prompt);
            await stdin.flush();
            stdin.end();
          }
        } catch {
          // Child may have exited early; surface stderr/exit code below.
        }

        let stderrBuf = "";
        const stderrTask = (async () => {
          const reader = (proc.stderr as ReadableStream<Uint8Array>).getReader();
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

        let textSeq = 0;
        let thinkingSeq = 0;
        let noticeSeq = 0;
        let activeTextId: string | null = null;
        let activeTextLen = 0;
        let activeTextBuf = "";
        let activeMessageKey: string | null = null;
        let activeThinkingId: string | null = null;
        let activeThinkingLen = 0;
        let activeThinkingBuf = "";
        let activeThinkingStart = 0;
        let emittedAnyText = false;
        let emittedError = false;
        let usage: TurnUsage | undefined;
        const tools = new Map<string, TrackedTool>();

        const closeText = () => {
          if (activeTextId) {
            emit.assistantDone(activeTextId, activeTextBuf);
            activeTextId = null;
            activeTextLen = 0;
            activeTextBuf = "";
            activeMessageKey = null;
          }
        };

        const closeThinking = () => {
          if (activeThinkingId) {
            const seconds = Math.max(
              1,
              Math.round((Date.now() - activeThinkingStart) / 1000),
            );
            emit.thinkingDone(activeThinkingId, activeThinkingBuf, seconds);
            activeThinkingId = null;
            activeThinkingLen = 0;
            activeThinkingBuf = "";
          }
        };

        const appendText = (delta: string, messageKey?: string) => {
          if (!delta) return;
          closeThinking();
          if (activeTextId && messageKey && activeMessageKey && activeMessageKey !== messageKey) {
            closeText();
          }
          if (!activeTextId) {
            activeTextId = `${turn.id}:text:${textSeq++}`;
            activeTextLen = 0;
            activeTextBuf = "";
            activeMessageKey = messageKey ?? null;
            emit.assistantStart(activeTextId);
          }
          emit.textDelta(activeTextId, activeTextLen, delta);
          activeTextLen += delta.length;
          activeTextBuf += delta;
          emittedAnyText = true;
        };

        const appendThinking = (delta: string) => {
          if (!delta) return;
          closeText();
          if (!activeThinkingId) {
            activeThinkingId = `${turn.id}:thinking:${thinkingSeq++}`;
            activeThinkingLen = 0;
            activeThinkingBuf = "";
            activeThinkingStart = Date.now();
            emit.thinkingStart(activeThinkingId);
          }
          emit.textDelta(activeThinkingId, activeThinkingLen, delta);
          activeThinkingLen += delta.length;
          activeThinkingBuf += delta;
        };

        const updateSessionId = (raw: unknown) => {
          const id = asString(raw)?.trim();
          if (id && id !== sessionId) {
            sessionId = id;
            emit.state({ sessionId });
          }
        };

        const handleLine = (line: string) => {
          let parsed: unknown;
          try {
            parsed = JSON.parse(line);
          } catch {
            ctx.host.log("debug", "Ignoring non-JSON line from droid", { line });
            return;
          }
          const obj = asRecord(parsed);
          if (!obj) return;

          updateSessionId(obj.session_id ?? obj.sessionId);
          const type = asString(obj.type);

          if (type === "system") {
            const reportedModel = asString(obj.model)?.trim();
            if (reportedModel && reportedModel !== selectedModel) {
              selectedModel = reportedModel;
              emit.state({
                model: {
                  options: modelOptionsWith(selectedModel),
                  selected: selectedModel,
                },
              });
            }
            return;
          }

          if (type === "thinking" || type === "reasoning") {
            const delta = asString(obj.delta) ?? asString(obj.text) ?? "";
            appendThinking(delta);
            return;
          }

          if (type === "message") {
            const role = asString(obj.role) ?? "assistant";
            if (role === "user" || role === "system") return;
            if (role === "thinking" || role === "reasoning") {
              appendThinking(asString(obj.delta) ?? asString(obj.text) ?? "");
              return;
            }
            const msgKey = asString(obj.id) ?? undefined;
            const delta = asString(obj.delta);
            if (delta !== undefined) {
              appendText(delta, msgKey);
              return;
            }
            const text = asString(obj.text);
            if (text !== undefined) {
              if (activeTextId && msgKey && activeMessageKey === msgKey && text.startsWith(activeTextBuf)) {
                appendText(text.slice(activeTextBuf.length), msgKey);
              } else {
                closeText();
                appendText(text, msgKey);
              }
              if (obj.isPartial !== true) {
                closeText();
              }
              return;
            }
            if (Array.isArray(obj.content)) {
              for (const rawBlock of obj.content) {
                const block = asRecord(rawBlock);
                if (!block) continue;
                const bt = asString(block.type);
                if (bt === "thinking") {
                  appendThinking(asString(block.thinking) ?? asString(block.text) ?? "");
                } else if (bt === "text") {
                  appendText(asString(block.text) ?? "", msgKey);
                }
              }
              closeThinking();
              closeText();
            }
            return;
          }

          if (type === "tool_call") {
            closeThinking();
            closeText();
            const callId =
              asString(obj.id) ??
              asString(obj.callId) ??
              asString(obj.toolCallId) ??
              `tool-${tools.size + 1}`;
            const name =
              asString(obj.toolName) ??
              asString(obj.name) ??
              asString(obj.tool) ??
              "tool";
            const input =
              asRecord(obj.parameters) ??
              asRecord(obj.toolInput) ??
              asRecord(obj.input) ??
              asRecord(obj.args) ??
              {};
            const info = classifyTool(name, input);
            const itemId = `${turn.id}:tool:${callId}`;
            const tracked: TrackedTool = {
              itemId,
              isTerminal: info.isTerminal,
              name,
              kind: info.kind,
              target: info.target,
              command: info.command,
              input,
            };
            tools.set(callId, tracked);
            if (tracked.isTerminal) {
              emit.terminal(itemId, {
                command: tracked.command,
                output: "",
                status: "running",
                startedAt: Date.now(),
              });
            } else {
              emit.tool(itemId, {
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

          if (type === "tool_result") {
            const callId =
              asString(obj.id) ??
              asString(obj.toolCallId) ??
              asString(obj.callId) ??
              asString(obj.toolUseId);
            if (!callId) return;
            const tracked = tools.get(callId);
            if (!tracked) return;
            const isError = obj.isError === true || obj.is_error === true;
            const rawPayload =
              obj.value ?? obj.output ?? obj.result ?? obj.content;
            const output = truncate(flattenValue(rawPayload), MAX_OUTPUT_CHARS);
            const images = extractResultImages(rawPayload);
            if (tracked.isTerminal) {
              emit.itemCompleted(tracked.itemId, {
                t: "terminal",
                command: tracked.command,
                output,
                status: isError ? "failed" : "succeeded",
              });
            } else {
              emit.itemCompleted(tracked.itemId, {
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

          if (type === "completion" || type === "result") {
            closeThinking();
            closeText();
            const rawUsage = asRecord(obj.usage);
            const inputTokens =
              asNumber(rawUsage?.inputTokens) ??
              asNumber(rawUsage?.input_tokens);
            const outputTokens =
              asNumber(rawUsage?.outputTokens) ??
              asNumber(rawUsage?.output_tokens);
            const cacheReadTokens =
              asNumber(rawUsage?.cacheReadInputTokens) ??
              asNumber(rawUsage?.cacheReadTokens) ??
              asNumber(rawUsage?.cache_read_input_tokens);
            const cacheCreationTokens =
              asNumber(rawUsage?.cacheCreationInputTokens) ??
              asNumber(rawUsage?.cacheCreationTokens) ??
              asNumber(rawUsage?.cache_creation_input_tokens);
            const reasoningTokens =
              asNumber(rawUsage?.thinkingTokens) ??
              asNumber(rawUsage?.reasoningTokens) ??
              asNumber(rawUsage?.thoughtTokens) ??
              asNumber(rawUsage?.thinking_tokens) ??
              asNumber(rawUsage?.reasoning_tokens);
            const costUsd =
              asNumber(rawUsage?.costUsd) ??
              asNumber(obj.costUsd) ??
              asNumber(obj.cost_usd);
            if (
              inputTokens !== undefined ||
              outputTokens !== undefined ||
              cacheReadTokens !== undefined ||
              cacheCreationTokens !== undefined ||
              reasoningTokens !== undefined ||
              costUsd !== undefined
            ) {
              const nextUsage: TurnUsage = {};
              if (inputTokens !== undefined) nextUsage.inputTokens = inputTokens;
              if (outputTokens !== undefined) {
                nextUsage.outputTokens = outputTokens;
              }
              if (cacheReadTokens !== undefined) {
                nextUsage.cacheReadTokens = cacheReadTokens;
              }
              if (cacheCreationTokens !== undefined) {
                nextUsage.cacheCreationTokens = cacheCreationTokens;
              }
              if (reasoningTokens !== undefined) {
                nextUsage.reasoningTokens = reasoningTokens;
              }
              if (costUsd !== undefined) {
                nextUsage.costUsd = costUsd;
                sessionCostUsd += costUsd;
                emit.stats({ costUsd: sessionCostUsd });
              }
              const model =
                normalizeModel(obj.model) ?? normalizeModel(selectedModel);
              if (model !== undefined) nextUsage.model = model;
              usage = nextUsage;
            }
            const isError = obj.isError === true || obj.is_error === true;
            const finalText = asString(obj.finalText) ?? asString(obj.text);
            if (isError) {
              emittedError = true;
              emit.notice(
                `${turn.id}:notice:${noticeSeq++}`,
                "error",
                asString(obj.error) ?? finalText ?? "Factory Droid returned an error.",
              );
            } else if (!emittedAnyText && finalText && finalText.length > 0) {
              appendText(finalText);
              closeText();
            }
            return;
          }

          if (type === "error") {
            closeThinking();
            closeText();
            emittedError = true;
            emit.notice(
              `${turn.id}:notice:${noticeSeq++}`,
              "error",
              asString(obj.message) ??
                asString(obj.error) ??
                "Factory Droid returned an error.",
            );
          }
        };

        await Promise.all([
          readStreamLines(proc.stdout as ReadableStream<Uint8Array>, handleLine),
          stderrTask,
        ]);
        const exitCode = await proc.exited;
        if (activeProc === proc) activeProc = null;
        if (includeBrief && (exitCode === 0 || sessionId !== null)) {
          briefInjected = true;
        }
        if (disposed) {
          await closeMcp();
        }

        closeThinking();
        closeText();
        emit.activity(null);

        if (exitCode !== 0 && !cancelled && !emittedError) {
          const detail = stderrBuf.trim();
          emit.notice(
            `${turn.id}:notice:${noticeSeq++}`,
            "error",
            detail
              ? `droid exited with code ${exitCode}: ${detail}`
              : `droid exited with code ${exitCode}.`,
          );
        }

        const finishedAt = Date.now();
        emit.turnEnded(turn.id, {
          interrupted: cancelled || undefined,
          workedMs: finishedAt - startedAt,
          usage,
          finishedAt,
        });
      },

      cancel() {
        cancelled = true;
        if (activeProc) {
          terminateProcess(activeProc);
        }
      },

      async dispose() {
        disposed = true;
        cancelled = true;
        if (activeProc) {
          terminateProcess(activeProc);
          activeProc = null;
        }
        await closeMcp();
      },
    };
  },
});
