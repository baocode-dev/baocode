import {
  chmodSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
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

const BINARY = "amp";
const INSTALL_COMMAND = "npm install -g @ampcode/cli";
const LOGIN_HINT =
  "Run `amp login` in a terminal, or set AMP_API_KEY in plugin settings.";
const VERSION_TIMEOUT_MS = 3000;
const KILL_GRACE_MS = 1500;
const MAX_STDERR_CHARS = 16 * 1024;
const MAX_OUTPUT_CHARS = 64 * 1024;

export const AMP_CAPABILITIES: readonly KernelCapability[] = [
  "mode",
  "permission",
  "usage",
];

const MODE_OPTIONS: KernelOption[] = [
  { id: "smart", label: "Smart", description: "Default full-capability mode" },
  { id: "rush", label: "Rush", description: "Faster mode for simpler tasks" },
  { id: "free", label: "Free", description: "Free tier mode" },
];

const PERMISSION_OPTIONS: KernelOption[] = [
  {
    id: "default",
    label: "Default",
    description: "Use configured Amp permission rules",
  },
  {
    id: "allowAll",
    label: "Allow all",
    description: "Pass --dangerously-allow-all (no confirmation prompts)",
    caution: true,
  },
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

function stripJsonc(raw: string): string {
  let out = "";
  let inString = false;
  let escaped = false;
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    const next = raw[i + 1];
    if (inString) {
      out += ch;
      if (escaped) {
        escaped = false;
      } else if (ch === "\\") {
        escaped = true;
      } else if (ch === "\"") {
        inString = false;
      }
      continue;
    }
    if (ch === "\"") {
      inString = true;
      out += ch;
      continue;
    }
    if (ch === "/" && next === "/") {
      i += 2;
      while (i < raw.length && raw[i] !== "\n") i++;
      if (i < raw.length) out += "\n";
      continue;
    }
    if (ch === "/" && next === "*") {
      i += 2;
      while (i < raw.length && !(raw[i] === "*" && raw[i + 1] === "/")) i++;
      i++;
      continue;
    }
    out += ch;
  }
  // Remove trailing commas before closing braces/brackets outside strings.
  let cleaned = "";
  inString = false;
  escaped = false;
  for (let i = 0; i < out.length; i++) {
    const ch = out[i];
    if (inString) {
      cleaned += ch;
      if (escaped) {
        escaped = false;
      } else if (ch === "\\") {
        escaped = true;
      } else if (ch === "\"") {
        inString = false;
      }
      continue;
    }
    if (ch === "\"") {
      inString = true;
      cleaned += ch;
      continue;
    }
    if (ch === ",") {
      let j = i + 1;
      while (j < out.length && /\s/.test(out[j])) j++;
      if (out[j] === "}" || out[j] === "]") {
        continue;
      }
    }
    cleaned += ch;
  }
  return cleaned;
}

function parseJsonObject(raw: string): Record<string, unknown> | null {
  try {
    return asRecord(JSON.parse(raw)) ?? null;
  } catch {
    try {
      return asRecord(JSON.parse(stripJsonc(raw))) ?? null;
    } catch {
      return null;
    }
  }
}

function findDefaultAmpSettingsFile(
  env: Record<string, string | undefined>,
): string | null {
  const dirs: string[] = [];
  const xdg = asString(env.XDG_CONFIG_HOME)?.trim();
  if (xdg) dirs.push(join(xdg, "amp"));
  const home = asString(env.HOME)?.trim() || asString(env.USERPROFILE)?.trim();
  if (home) {
    const defaultDir = join(home, ".config", "amp");
    if (!dirs.includes(defaultDir)) dirs.push(defaultDir);
  }
  for (const dir of dirs) {
    for (const filename of ["settings.json", "settings.jsonc"]) {
      const candidate = join(dir, filename);
      if (existsSync(candidate)) return candidate;
    }
  }
  return null;
}

// Matches `httpMCPServer` in https://ampcode.com/cli-settings.schema.json
// (`additionalProperties: false`; no `type` property).
function buildAmpMcpServers(
  servers: readonly McpHttpServerConfig[],
): Record<string, Record<string, unknown>> {
  const out: Record<string, Record<string, unknown>> = {};
  for (const server of servers) {
    const entry: Record<string, unknown> = { url: server.url };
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

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  const env: Record<string, string | undefined> = { ...ctx.env };
  const apiKey = ctx.secrets.apiKey?.trim();
  if (apiKey) env.AMP_API_KEY = apiKey;
  const url = asString(ctx.config.url)?.trim();
  if (url) env.AMP_URL = url;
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
    asString(input.path) ??
    asString(input.file_path) ??
    asString(input.filePath) ??
    asString(input.file) ??
    "";

  if (
    lower === "bash" ||
    lower === "shell" ||
    lower === "run_command" ||
    lower === "execute" ||
    lower === "cmd"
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
    lower.includes("delete")
  ) {
    return { kind: "edit", isTerminal: false, target: filePath || name, command };
  }
  if (lower.includes("grep") || lower === "rg") {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return {
      kind: "grep",
      isTerminal: false,
      target: pattern || filePath || name,
      command,
    };
  }
  if (lower.includes("glob") || lower.includes("find") || lower.includes("search")) {
    const pattern = asString(input.pattern) ?? asString(input.query) ?? "";
    return {
      kind: "search",
      isTerminal: false,
      target: pattern || filePath || name,
      command,
    };
  }
  if (lower.includes("list") || lower === "ls") {
    return {
      kind: "listDir",
      isTerminal: false,
      target: filePath || ".",
      command,
    };
  }
  if (lower.includes("web") || lower.includes("fetch")) {
    const url = asString(input.url) ?? asString(input.query) ?? "";
    return { kind: "web", isTerminal: false, target: url || name, command };
  }
  if (lower.includes("mcp")) {
    return { kind: "mcp", isTerminal: false, target: filePath || name, command };
  }
  if (lower.includes("task") || lower.includes("oracle") || lower.includes("agent")) {
    const desc = asString(input.description) ?? asString(input.task) ?? "";
    return { kind: "agent", isTerminal: false, target: desc || name, command };
  }
  if (lower.includes("todo")) {
    return { kind: "todo", isTerminal: false, target: name, command };
  }
  return {
    kind: "other",
    isTerminal: false,
    target: filePath || command || name,
    command,
  };
}

function extractToolResultText(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    const parts: string[] = [];
    for (const entry of content) {
      if (typeof entry === "string") {
        parts.push(entry);
      } else {
        const rec = asRecord(entry);
        const text = rec ? asString(rec.text) : undefined;
        if (text) parts.push(text);
      }
    }
    return parts.join("\n");
  }
  if (content == null) return "";
  try {
    return JSON.stringify(content, null, 2);
  } catch {
    return String(content);
  }
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function collectToolResultImages(value: unknown, out: ImageAttachment[]): void {
  if (!value) return;
  if (Array.isArray(value)) {
    for (const entry of value) collectToolResultImages(entry, out);
    return;
  }
  const rec = asRecord(value);
  if (!rec) return;
  if (rec.type !== "image") {
    if (Array.isArray(rec.content)) collectToolResultImages(rec.content, out);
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

function extractToolResultImages(content: unknown): ImageAttachment[] {
  const images: ImageAttachment[] = [];
  collectToolResultImages(content, images);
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

export default defineKernel({
  capabilities: [...AMP_CAPABILITIES],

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
    let threadId: string | null = ctx.resume?.id ?? null;
    let selectedMode =
      ctx.settings.mode?.trim() ||
      asString(ctx.host.config.mode)?.trim() ||
      "smart";
    let selectedPermission =
      ctx.settings.permission?.trim() ||
      (ctx.host.config.dangerouslyAllowAll === true ? "allowAll" : "default");
    let activeProc: ReturnType<typeof Bun.spawn> | null = null;
    let cancelled = false;
    let disposed = false;
    let statePublished = false;
    let briefInjected = Boolean(ctx.resume?.id);
    let sessionCostUsd = 0;
    let resolvedMcp: ResolvedMcpEndpoints | null = null;
    let mcpTempDir: string | null = null;
    let mcpSettingsPath: string | null = null;

    const cleanupMcpFiles = () => {
      const dir = mcpTempDir;
      mcpTempDir = null;
      mcpSettingsPath = null;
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

    const disablesBuiltinTools =
      Array.isArray(ctx.workspace?.tools) && ctx.workspace.tools.length === 0;

    const ensureMcpSettingsFile = (): string | null => {
      if (!resolvedMcp) {
        resolvedMcp = resolveSessionMcpServers(ctx);
      }
      if (resolvedMcp.servers.length === 0 && !disablesBuiltinTools) {
        return null;
      }
      if (mcpSettingsPath && existsSync(mcpSettingsPath)) {
        return mcpSettingsPath;
      }
      const configuredSettings = asString(ctx.host.config.settingsFile)?.trim();
      const sourcePath =
        configuredSettings || findDefaultAmpSettingsFile(ctx.host.env);
      let base: Record<string, unknown> = {};
      if (sourcePath) {
        try {
          const raw = readFileSync(sourcePath, "utf8");
          const parsed = parseJsonObject(raw);
          if (parsed) {
            base = parsed;
          } else {
            ctx.host.log(
              "warn",
              "Ignoring non-object Amp settings file while merging MCP servers",
              { path: sourcePath },
            );
          }
        } catch (err) {
          const code = (err as NodeJS.ErrnoException)?.code;
          if (code !== "ENOENT" || configuredSettings) {
            ctx.host.log(
              "warn",
              "Failed to read Amp settings file while merging MCP servers",
              {
                path: sourcePath,
                error: err instanceof Error ? err.message : String(err),
              },
            );
          }
        }
      }
      const merged: Record<string, unknown> = { ...base };
      if (resolvedMcp.servers.length > 0) {
        const existingMcp = asRecord(base["amp.mcpServers"]) ?? {};
        merged["amp.mcpServers"] = {
          ...existingMcp,
          ...buildAmpMcpServers(resolvedMcp.servers),
        };
      }
      if (disablesBuiltinTools) {
        // Amp has no CLI flag to disable built-in tools; per official
        // `ampcode.com/docs/markdown/cli/settings`, `amp.tools.disable` accepts
        // `builtin:`-prefixed globs while leaving MCP tools enabled.
        const existingDisabled = Array.isArray(base["amp.tools.disable"])
          ? base["amp.tools.disable"].filter(
              (entry): entry is string => typeof entry === "string",
            )
          : [];
        if (!existingDisabled.includes("builtin:*")) {
          existingDisabled.push("builtin:*");
        }
        merged["amp.tools.disable"] = existingDisabled;
      }
      let dir: string | null = null;
      try {
        dir = mkdtempSync(join(tmpdir(), "baocode-amp-mcp-"));
        setPosixMode(dir, 0o700);
        const filePath = join(dir, "settings.json");
        writeFileSync(filePath, JSON.stringify(merged, null, 2), {
          encoding: "utf8",
          mode: 0o600,
        });
        setPosixMode(filePath, 0o600);
        mcpTempDir = dir;
        mcpSettingsPath = filePath;
        return filePath;
      } catch (err) {
        if (dir) {
          try {
            rmSync(dir, { recursive: true, force: true });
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
        sessionId: threadId,
        mode: { options: MODE_OPTIONS, selected: selectedMode },
        permission: { options: PERMISSION_OPTIONS, selected: selectedPermission },
      });
    };

    const buildArgs = (settingsFileOverride: string | null): string[] => {
      const args: string[] = threadId
        ? ["threads", "continue", threadId]
        : [];
      args.push(
        "--execute",
        "--stream-json",
        "--no-ide",
        "--no-jetbrains",
        "--no-notifications",
      );
      if (selectedMode) {
        args.push("--mode", selectedMode);
      }
      if (selectedPermission === "allowAll") {
        args.push("--dangerously-allow-all");
      }
      if (!threadId) {
        const visibility = asString(ctx.host.config.visibility)?.trim();
        if (visibility) args.push("--visibility", visibility);
      }
      const settingsFile =
        settingsFileOverride ?? asString(ctx.host.config.settingsFile)?.trim();
      if (settingsFile) args.push("--settings-file", settingsFile);
      args.push(...parseCliArgs(asString(ctx.host.config.extraArgs)));
      return args;
    };

    return {
      prepare(emit) {
        publishState(emit);
      },

      select(kind, id) {
        if (kind === "mode" && MODE_OPTIONS.some((opt) => opt.id === id)) {
          selectedMode = id;
          ctx.emit.state({
            mode: { options: MODE_OPTIONS, selected: selectedMode },
          });
        } else if (
          kind === "permission" &&
          PERMISSION_OPTIONS.some((opt) => opt.id === id)
        ) {
          selectedPermission = id;
          ctx.emit.state({
            permission: {
              options: PERMISSION_OPTIONS,
              selected: selectedPermission,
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
            `${BINARY} CLI not found. Install it with \`${INSTALL_COMMAND}\` and run \`amp login\`.`,
          );
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        emit.activity("waiting", startedAt);
        let settingsFileOverride: string | null = null;
        try {
          settingsFileOverride = ensureMcpSettingsFile();
        } catch (err) {
          await closeMcp();
          const message = err instanceof Error ? err.message : String(err);
          emit.activity(null);
          emit.notice(
            `${turn.id}:error`,
            "error",
            `Failed to prepare amp MCP settings: ${message}`,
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

        const args = buildArgs(settingsFileOverride);
        const env = buildEnv(ctx.host);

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
          emit.notice(`${turn.id}:error`, "error", `Failed to start amp: ${message}`);
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        activeProc = proc;

        // Write prompt over stdin and close it to avoid argv length/flag issues.
        const includeBrief = !briefInjected && !threadId;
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
          // Child may have exited early; surface status/stderr below.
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
        let activeThinkingId: string | null = null;
        let activeThinkingLen = 0;
        let activeThinkingBuf = "";
        let activeThinkingStart = 0;
        let emittedAnyText = false;
        let emittedError = false;
        let turnModel: string | undefined;
        let usage: TurnUsage | undefined;
        const tools = new Map<string, TrackedTool>();
        const seenToolUses = new Set<string>();

        const closeText = () => {
          if (activeTextId) {
            emit.assistantDone(activeTextId, activeTextBuf);
            activeTextId = null;
            activeTextLen = 0;
            activeTextBuf = "";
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

        const appendTextDelta = (delta: string) => {
          if (!delta) return;
          closeThinking();
          if (!activeTextId) {
            activeTextId = `${turn.id}:text:${textSeq++}`;
            activeTextLen = 0;
            activeTextBuf = "";
            emit.assistantStart(activeTextId);
          }
          emit.textDelta(activeTextId, activeTextLen, delta);
          activeTextLen += delta.length;
          activeTextBuf += delta;
          emittedAnyText = true;
        };

        const appendThinkingDelta = (delta: string) => {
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
          if (id && id !== threadId) {
            threadId = id;
            emit.state({ sessionId: threadId });
          }
        };

        const handleLine = (line: string) => {
          let parsed: unknown;
          try {
            parsed = JSON.parse(line);
          } catch {
            ctx.host.log("debug", "Ignoring non-JSON line from amp", { line });
            return;
          }
          const obj = asRecord(parsed);
          if (!obj) return;

          updateSessionId(obj.session_id ?? obj.thread_id);
          const type = asString(obj.type);

          if (type === "stream_event") {
            const inner = asRecord(obj.event);
            if (!inner) return;
            const innerType = asString(inner.type);
            if (innerType === "content_block_delta") {
              const delta = asRecord(inner.delta);
              if (!delta) return;
              const deltaType = asString(delta.type);
              if (deltaType === "text_delta") {
                appendTextDelta(asString(delta.text) ?? "");
              } else if (deltaType === "thinking_delta") {
                appendThinkingDelta(asString(delta.thinking) ?? "");
              }
            }
            return;
          }

          if (type === "system") {
            turnModel = normalizeModel(obj.model) ?? turnModel;
            return;
          }

          if (type === "assistant") {
            const message = asRecord(obj.message);
            turnModel = normalizeModel(message?.model ?? obj.model) ?? turnModel;
            const content = message?.content ?? obj.content;
            if (typeof content === "string") {
              if (activeTextId && content.startsWith(activeTextBuf)) {
                appendTextDelta(content.slice(activeTextBuf.length));
                closeText();
              } else {
                closeText();
                appendTextDelta(content);
                closeText();
              }
              return;
            }
            if (!Array.isArray(content)) return;
            for (const rawBlock of content) {
              const block = asRecord(rawBlock);
              if (!block) continue;
              const blockType = asString(block.type);
              if (blockType === "thinking") {
                const thinking = asString(block.thinking) ?? asString(block.text) ?? "";
                if (!thinking) continue;
                if (activeThinkingId && thinking.startsWith(activeThinkingBuf)) {
                  appendThinkingDelta(thinking.slice(activeThinkingBuf.length));
                  closeThinking();
                } else {
                  closeThinking();
                  appendThinkingDelta(thinking);
                  closeThinking();
                }
              } else if (blockType === "text") {
                const text = asString(block.text) ?? "";
                if (!text) continue;
                if (activeTextId && text.startsWith(activeTextBuf)) {
                  appendTextDelta(text.slice(activeTextBuf.length));
                  closeText();
                } else {
                  closeText();
                  appendTextDelta(text);
                  closeText();
                }
              } else if (blockType === "tool_use") {
                closeThinking();
                closeText();
                const callId =
                  asString(block.id) ?? `tool-${tools.size + 1}`;
                if (seenToolUses.has(callId)) continue;
                seenToolUses.add(callId);
                const name = asString(block.name) ?? "tool";
                const input = asRecord(block.input) ?? {};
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
              }
            }
            return;
          }

          if (type === "user") {
            const message = asRecord(obj.message);
            const content = message?.content ?? obj.content;
            if (!Array.isArray(content)) return;
            for (const rawBlock of content) {
              const block = asRecord(rawBlock);
              if (!block || asString(block.type) !== "tool_result") continue;
              const callId = asString(block.tool_use_id);
              if (!callId) continue;
              const tracked = tools.get(callId);
              if (!tracked) continue;
              const isError = block.is_error === true;
              const output = truncate(
                extractToolResultText(block.content),
                MAX_OUTPUT_CHARS,
              );
              const images = extractToolResultImages(block.content);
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
            }
            return;
          }

          if (type === "result") {
            closeThinking();
            closeText();
            turnModel = normalizeModel(obj.model) ?? turnModel;
            const rawUsage = asRecord(obj.usage);
            const outputDetails = asRecord(rawUsage?.output_tokens_details);
            const inputTokens = asNumber(rawUsage?.input_tokens);
            const outputTokens = asNumber(rawUsage?.output_tokens);
            const cacheReadTokens = asNumber(rawUsage?.cache_read_input_tokens);
            const cacheCreationTokens = asNumber(
              rawUsage?.cache_creation_input_tokens,
            );
            const reasoningTokens =
              asNumber(rawUsage?.reasoning_tokens) ??
              asNumber(outputDetails?.reasoning_tokens) ??
              asNumber(outputDetails?.thinking_tokens);
            const costUsd =
              asNumber(obj.total_cost_usd) ?? asNumber(obj.cost_usd);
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
              if (turnModel !== undefined) nextUsage.model = turnModel;
              usage = nextUsage;
            }
            const isError =
              obj.is_error === true || asString(obj.subtype) === "error";
            const resultText = asString(obj.result);
            if (isError) {
              emittedError = true;
              const errMsg =
                asString(obj.error) ?? resultText ?? "Amp returned an error.";
              emit.notice(`${turn.id}:notice:${noticeSeq++}`, "error", errMsg);
            } else if (!emittedAnyText && resultText && resultText.length > 0) {
              appendTextDelta(resultText);
              closeText();
            }
            return;
          }

          if (type === "error") {
            closeThinking();
            closeText();
            emittedError = true;
            const errObj = asRecord(obj.error);
            const errMsg =
              asString(errObj?.message) ??
              asString(obj.error) ??
              asString(obj.message) ??
              "Amp returned an error.";
            emit.notice(`${turn.id}:notice:${noticeSeq++}`, "error", errMsg);
          }
        };

        await Promise.all([
          readStreamLines(proc.stdout as ReadableStream<Uint8Array>, handleLine),
          stderrTask,
        ]);
        const exitCode = await proc.exited;
        if (activeProc === proc) activeProc = null;
        if (includeBrief && (exitCode === 0 || threadId !== null)) {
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
              ? `amp exited with code ${exitCode}: ${detail}`
              : `amp exited with code ${exitCode}.`,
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
