import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
  findExecutable,
  parseCliArgs,
  type HealthCheckResult,
  type KernelHostContext,
} from "@baocode/kernel-sdk";
import { CodexClient, resolveCodexSpawnCommand, type CodexClientOptions } from "./client.ts";

export const BINARY = "codex";
export const INSTALL_COMMAND = "npm install -g @openai/codex";
export const LOGIN_HINT = "Run `codex login` in a terminal.";
const VERSION_TIMEOUT_MS = 3_000;
export const CATALOG_TIMEOUT_MS = 10_000;

/** Scrubs tokens, credentials, OAuth query secrets, and emails before logging diagnostics. */
export function redactDiagnostics(raw: string): string {
  return raw
    .replace(/(Authorization:\s*(?:Bearer|Basic)\s+)[^\s"',]+/gi, "$1[REDACTED]")
    .replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/g, "$1 [REDACTED]")
    .replace(/\bsk-[A-Za-z0-9_-]{12,}\b/g, "sk-[REDACTED]")
    .replace(/(https?:\/\/)[^/\s@]+@/gi, "$1[REDACTED]@")
    .replace(
      /([?&](?:code|token|access_token|refresh_token|id_token|key|api_key|signature)=)[^&#\s]+/gi,
      "$1[REDACTED]",
    )
    .replace(
      /((?:api[_-]?key|access[_-]?token|refresh[_-]?token|password|passphrase|secret|token)\s*[:=]\s*["']?)[^\s"',;}{]+/gi,
      "$1[REDACTED]",
    )
    .replace(/\b([^@\s])[^@\s]*(@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b/g, "$1***$2");
}

function configuredString(config: Record<string, unknown>, key: string): string | undefined {
  const value = config[key];
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

export function managedBinaryPath(
  host: KernelHostContext,
  root = join(host.pluginDataDir, "codex-cli"),
): string {
  const native = join(root, "bin", process.platform === "win32" ? "codex.exe" : BINARY);
  if (existsSync(native)) return native;
  return join(root, "node_modules", ".bin", process.platform === "win32" ? "codex.cmd" : BINARY);
}

export function resolveCodexBinary(host: KernelHostContext): string | null {
  const configuredPath = configuredString(host.config, "binaryPath");
  const executable = findExecutable(configuredPath ?? BINARY, { configuredPath, env: host.env });
  // Never ignore a broken explicit override and silently switch accounts.
  if (configuredPath || executable) return executable;
  if (host.pluginDataDir) {
    const managed = findExecutable(BINARY, {
      configuredPath: managedBinaryPath(host),
      env: host.env,
    });
    if (managed) return managed;
  }
  if (process.platform !== "darwin") return null;
  return findExecutable(BINARY, {
    env: host.env,
    extraDirs: [
      "/Applications/Codex.app/Contents/Resources",
      "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin",
    ],
  });
}

export function resolveExtraArgs(host: KernelHostContext): string[] {
  return parseCliArgs(configuredString(host.config, "extraArgs"));
}

function cleanSpawnEnv(env: Record<string, string | undefined>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(env)) {
    if (value !== undefined) out[key] = value;
  }
  return out;
}

export async function checkCodexHealth(ctx: KernelHostContext): Promise<HealthCheckResult> {
  const executable = resolveCodexBinary(ctx);
  if (!executable) {
    return {
      status: "failed",
      message: `${BINARY} not found`,
      installCommand: INSTALL_COMMAND,
      loginHint: LOGIN_HINT,
    };
  }
  let proc: Bun.Subprocess<"ignore", "pipe", "pipe">;
  try {
    const spawnSpec = resolveCodexSpawnCommand(executable, ["--version"], { env: ctx.env });
    const mergedEnv = spawnSpec.env ? { ...ctx.env, ...spawnSpec.env } : ctx.env;
    proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
      env: cleanSpawnEnv(mergedEnv),
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      windowsHide: true,
    });
  } catch (err) {
    return {
      status: "failed",
      message: `Failed to execute ${BINARY}`,
      detail: err instanceof Error ? err.message : String(err),
      installCommand: INSTALL_COMMAND,
      loginHint: LOGIN_HINT,
    };
  }

  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    try {
      proc.kill();
    } catch {
      // Ignore already-exited process.
    }
  }, VERSION_TIMEOUT_MS);

  try {
    const [stdout, stderr, code] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]);
    if (timedOut) {
      return {
        status: "failed",
        message: `${BINARY} --version timed out`,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    const output = (stdout || stderr).trim();
    if (code !== 0) {
      return {
        status: "failed",
        message: `${BINARY} exited with code ${code}`,
        detail: output || undefined,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    return {
      status: "ready",
      version: output || undefined,
      loginHint: LOGIN_HINT,
    };
  } finally {
    clearTimeout(timer);
  }
}

export async function initializeCodex(client: CodexClient, ctx: KernelHostContext): Promise<void> {
  await client.request(
    "initialize",
    {
      clientInfo: { name: "baocode", title: "BaoCode", version: ctx.appVersion || "0.1.0" },
      capabilities: { experimentalApi: true },
    },
    CATALOG_TIMEOUT_MS,
  );
  client.notify("initialized");
}

export interface ParsedCodexAuthFile {
  email: string | null;
  plan: string | null;
  fingerprint: string;
  authType: "chatgpt" | "apiKey" | null;
}

function extractJwtPayload(token: unknown): Record<string, unknown> | null {
  if (typeof token !== "string") return null;
  const parts = token.trim().split(".");
  if (parts.length < 2 || !parts[1]) return null;
  try {
    const raw = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const padded = raw.padEnd(Math.ceil(raw.length / 4) * 4, "=");
    const parsed = JSON.parse(Buffer.from(padded, "base64").toString("utf8"));
    return parsed && typeof parsed === "object" && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

export function extractJwtEmail(token: unknown): string | null {
  const parsed = extractJwtPayload(token);
  if (!parsed) return null;
  if (typeof parsed.email === "string" && parsed.email.trim()) {
    return parsed.email.trim();
  }
  const profile = parsed["https://api.openai.com/profile"];
  if (profile && typeof profile === "object" && !Array.isArray(profile)) {
    const email = (profile as Record<string, unknown>).email;
    if (typeof email === "string" && email.trim()) return email.trim();
  }
  return null;
}

export function extractJwtPlan(token: unknown): string | null {
  const parsed = extractJwtPayload(token);
  if (!parsed) return null;
  const auth = parsed["https://api.openai.com/auth"];
  if (auth && typeof auth === "object" && !Array.isArray(auth)) {
    const plan = (auth as Record<string, unknown>).chatgpt_plan_type;
    if (typeof plan === "string" && plan.trim()) return plan.trim();
  }
  return null;
}

export function parseCodexAuthFile(authFile: string): ParsedCodexAuthFile | null {
  try {
    if (!existsSync(authFile)) return null;
    const bytes = readFileSync(authFile);
    if (bytes.byteLength === 0) return null;
    const decoded = JSON.parse(bytes.toString("utf8")) as Record<string, unknown>;
    const tokens =
      decoded.tokens && typeof decoded.tokens === "object" && !Array.isArray(decoded.tokens)
        ? (decoded.tokens as Record<string, unknown>)
        : null;
    const hasTokens =
      (typeof tokens?.id_token === "string" && tokens.id_token.trim().length > 0) ||
      (typeof tokens?.access_token === "string" && tokens.access_token.trim().length > 0) ||
      (typeof tokens?.refresh_token === "string" && tokens.refresh_token.trim().length > 0);
    const apiKey =
      typeof decoded.OPENAI_API_KEY === "string" ? decoded.OPENAI_API_KEY.trim() : "";
    const authType: "chatgpt" | "apiKey" | null = hasTokens
      ? "chatgpt"
      : apiKey
        ? "apiKey"
        : null;
    const email = extractJwtEmail(tokens?.id_token);
    const plan = extractJwtPlan(tokens?.id_token);
    const seed =
      (email ? email.toLowerCase() : "") ||
      (typeof tokens?.account_id === "string" ? tokens.account_id.trim() : "") ||
      (typeof tokens?.refresh_token === "string" ? tokens.refresh_token.trim() : "") ||
      apiKey;
    const fingerprint = createHash("sha256")
      .update(seed || bytes)
      .digest("hex");
    return { email, plan, fingerprint, authType };
  } catch {
    return null;
  }
}

export function readActiveCodexHomeSync(pluginDataDir: string | undefined): string | undefined {
  if (!pluginDataDir) return undefined;
  const indexPath = join(pluginDataDir, "accounts.json");
  if (!existsSync(indexPath)) return undefined;
  try {
    const raw = JSON.parse(readFileSync(indexPath, "utf8")) as Record<string, unknown>;
    const activeId =
      typeof raw.activeAccountId === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(raw.activeAccountId)
        ? raw.activeAccountId
        : null;
    if (!activeId) return undefined;
    const dir = join(pluginDataDir, "accounts", activeId, "codex-home");
    return existsSync(dir) ? dir : undefined;
  } catch {
    return undefined;
  }
}

export function resolveEffectiveCodexHome(
  ctx: KernelHostContext,
  codexHome?: string,
): string | undefined {
  if (codexHome) return codexHome;
  const active = readActiveCodexHomeSync(ctx.pluginDataDir);
  if (active) return active;
  const fromEnv = (ctx.env.CODEX_HOME ?? "").trim();
  if (fromEnv) return fromEnv;
  const userHome = (ctx.env.HOME ?? ctx.env.USERPROFILE ?? homedir()).trim();
  return userHome ? join(userHome, ".codex") : undefined;
}

export class CodexHomeError extends Error {
  constructor() {
    super("CODEX_HOME must point to an existing directory on this host.");
  }
}

export function codexEnvironment(ctx: KernelHostContext, home?: string) {
  const env = home ? { ...ctx.env, CODEX_HOME: home } : ctx.env;
  if (env.CODEX_HOME && !statSync(env.CODEX_HOME, { throwIfNoEntry: false })?.isDirectory()) {
    throw new CodexHomeError();
  }
  return env;
}

/** Short-lived connections for host requests, never shared with a chat. */
export async function openCodex(
  ctx: KernelHostContext,
  signal?: AbortSignal,
  hooks: Pick<CodexClientOptions, "onNotification" | "onExit" | "onRequest" | "cwd"> & {
    codexHome?: string;
  } = {},
): Promise<CodexClient> {
  const executable = resolveCodexBinary(ctx);
  if (!executable) throw new Error(`Codex not found. Install with: ${INSTALL_COMMAND}`);
  const { codexHome, ...clientHooks } = hooks;
  const effectiveHome = codexHome ?? readActiveCodexHomeSync(ctx.pluginDataDir);
  const env = codexEnvironment(ctx, effectiveHome);
  const client = new CodexClient({
    executable,
    signal,
    env,
    extraArgs: resolveExtraArgs(ctx),
    requestTimeoutMs: CATALOG_TIMEOUT_MS,
    onRequest: (id, method) => client.respondError(id, -32601, `Unsupported request: ${method}`),
    ...clientHooks,
  });
  try {
    await initializeCodex(client, ctx);
    return client;
  } catch (error) {
    await client.close();
    throw error;
  }
}
