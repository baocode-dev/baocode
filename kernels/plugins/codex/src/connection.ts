import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import {
  findExecutable,
  parseCliArgs,
  resolveSpawnCommand,
  type HealthCheckResult,
  type KernelHostContext,
} from "@baocode/kernel-sdk";
import {
  CodexClient,
  CodexRpcError,
  killWindowsProcessTree,
  resolveCodexSpawnCommand,
  type CodexClientOptions,
  type CodexInitializeResponse,
} from "./client.ts";
import {
  BAOCODE_API_KEY_ENV,
  BAOCODE_CUSTOM_PROVIDER_ID,
  buildApiKeyProviderOverrides,
  hasConflictingProviderExtraArgs,
  normalizeComparePath,
  resolveCodexAuthConfig,
  type CodexAuthConfig,
} from "./shared_contracts.ts";

export const BINARY = "codex";
export const INSTALL_COMMAND = "npm install -g @openai/codex";
export const LOGIN_HINT = "Run `codex login` in a terminal.";
export const VERSION_TIMEOUT_MS = 8_000;
export const CATALOG_TIMEOUT_MS = 10_000;

export const DEFAULT_MODE_REQUEST_USER_INPUT_ARGS: readonly string[] = Object.freeze([
  "-c",
  "features.default_mode_request_user_input=true",
]);

const WINDOWS_CMD_EXT = /\.(?:cmd|bat)$/i;
const WINDOWS_SHIM_RUNTIME_EXES = new Set([
  "node.exe",
  "bun.exe",
  "deno.exe",
  "cmd.exe",
  "pwsh.exe",
  "powershell.exe",
]);

/** Collects non-empty secret values from host secrets and known API key env vars for redaction. */
export function collectHostSecrets(ctx: KernelHostContext | undefined): string[] {
  if (!ctx) return [];
  const out = new Set<string>();
  const add = (value: unknown) => {
    if (typeof value === "string") {
      const trimmed = value.trim();
      if (trimmed.length >= 3) out.add(trimmed);
    }
  };
  if (ctx.secrets && typeof ctx.secrets === "object") {
    for (const value of Object.values(ctx.secrets)) add(value);
  }
  if (ctx.env && typeof ctx.env === "object") {
    add(ctx.env[BAOCODE_API_KEY_ENV]);
    add(ctx.env.OPENAI_API_KEY);
    add(ctx.env.CODEX_API_KEY);
    add(ctx.env.BAOCODE_SCHEDULE_TOKEN);
  }
  return [...out];
}

/**
 * Scrubs tokens, credentials, `BAOCODE_CODEX_API_KEY`, arbitrary injected secrets,
 * OAuth query secrets, and emails before logging diagnostics.
 */
export function redactDiagnostics(
  raw: string,
  extraSecrets?: readonly (string | undefined | null)[],
): string {
  let scrubbed = raw;
  if (extraSecrets && extraSecrets.length > 0) {
    const candidates = new Set<string>();
    for (const item of extraSecrets) {
      if (typeof item !== "string") continue;
      const trimmed = item.trim();
      if (trimmed.length < 3) continue;
      candidates.add(trimmed);
      try {
        const encoded = encodeURIComponent(trimmed);
        if (encoded && encoded !== trimmed) candidates.add(encoded);
      } catch {
        // Ignore encoding error.
      }
    }
    const ordered = [...candidates].sort((a, b) => b.length - a.length);
    for (const secret of ordered) {
      if (scrubbed.includes(secret)) {
        scrubbed = scrubbed.split(secret).join("[REDACTED]");
      }
    }
  }
  return scrubbed
    .replace(/(Authorization:\s*(?:Bearer|Basic)\s+)[^\s"',]+/gi, "$1[REDACTED]")
    .replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/g, "$1 [REDACTED]")
    .replace(/\bsk-[A-Za-z0-9_-]{12,}\b/g, "sk-[REDACTED]")
    .replace(/(https?:\/\/)[^/\s@]+@/gi, "$1[REDACTED]@")
    .replace(
      /([?&](?:code|token|access_token|refresh_token|id_token|key|api_key|signature)=)[^&#\s]+/gi,
      "$1[REDACTED]",
    )
    .replace(
      /(\b(?:BAOCODE_CODEX_API_KEY|BAOCODE_SCHEDULE_TOKEN|OPENAI_API_KEY|CODEX_API_KEY|BAOCODE_MCP_TOKEN_[A-Za-z0-9_]+)["']?\s*[:=]\s*["']?)[^\s"',;}{]+/gi,
      "$1[REDACTED]",
    )
    .replace(
      /((?:api[_-]?key|access[_-]?token|refresh[_-]?token|password|passphrase|secret|token)["']?\s*[:=]\s*["']?)[^\s"',;}{]+/gi,
      "$1[REDACTED]",
    )
    .replace(/\b([^@\s])[^@\s]*(@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b/g, "$1***$2");
}

function configuredString(config: Record<string, unknown> | undefined, key: string): string | undefined {
  const value = config?.[key];
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

function readEnvCaseInsensitive(
  env: Record<string, string | undefined> | undefined,
  name: string,
): string | undefined {
  if (!env) return undefined;
  if (env[name] !== undefined) return env[name];
  const lower = name.toLowerCase();
  for (const [k, v] of Object.entries(env)) {
    if (k.toLowerCase() === lower && v !== undefined) return v;
  }
  return undefined;
}

/** Tolerates partial test host contexts that omit `config` or `secrets`. */
export function safeResolveCodexAuthConfig(host: KernelHostContext): CodexAuthConfig {
  const normalized =
    host.config && host.secrets
      ? host
      : ({
          ...host,
          config: host.config ?? {},
          secrets: host.secrets ?? {},
        } as KernelHostContext);
  return resolveCodexAuthConfig(normalized);
}

export function managedBinaryPath(
  host: KernelHostContext,
  root?: string,
): string {
  const resolvedRoot =
    root?.trim() ||
    (host.pluginDataDir?.trim() ? join(host.pluginDataDir.trim(), "codex-cli") : "");
  if (!resolvedRoot) {
    throw new Error("Codex managed CLI path requires a non-empty pluginDataDir.");
  }
  const native = join(resolvedRoot, "bin", process.platform === "win32" ? "codex.exe" : BINARY);
  const st = statSync(native, { throwIfNoEntry: false });
  if (st?.isFile() && st.size > 0) return native;
  return join(
    resolvedRoot,
    "node_modules",
    ".bin",
    process.platform === "win32" ? "codex.cmd" : BINARY,
  );
}

function isUsableManagedExecutable(
  candidate: string,
  env: Record<string, string | undefined> | undefined,
): string | null {
  const found = findExecutable(BINARY, { configuredPath: candidate, env });
  if (!found) return null;
  const st = statSync(found, { throwIfNoEntry: false });
  if (!st?.isFile() || st.size === 0) return null;

  if (process.platform === "win32") {
    if (WINDOWS_CMD_EXT.test(found)) {
      if (st.size > 64 * 1024) return found;
      let content: string;
      try {
        content = readFileSync(found, "utf8");
      } catch {
        return null;
      }
      if (!content.trim()) return null;
      const resolved = resolveSpawnCommand(found, [], { env, platform: "win32" });
      if (resolved.scriptPath) {
        const scriptStat = statSync(resolved.scriptPath, { throwIfNoEntry: false });
        return scriptStat?.isFile() && scriptStat.size > 0 ? found : null;
      }
      if (resolved.command !== found) {
        const exeStat = statSync(resolved.command, { throwIfNoEntry: false });
        return exeStat?.isFile() && exeStat.size > 0 ? found : null;
      }
      // If a `.cmd` shim references a JS/EXE entrypoint that `resolveSpawnCommand`
      // could not locate on disk, treat it as a broken/partial managed installation.
      const refs = content.matchAll(/"([^"\r\n]+)"|([^\s"\r\n]+)/g);
      for (const match of refs) {
        const token = (match[1] ?? match[2] ?? "").replace(/^"+|"+$/g, "").trim();
        if (!token) continue;
        const lower = token.toLowerCase();
        if (lower.endsWith(".js") || lower.endsWith(".mjs") || lower.endsWith(".cjs")) {
          return null;
        }
        if (lower.endsWith(".exe")) {
          const base = token.split(/[\\/]/).pop()?.toLowerCase() ?? "";
          if (!WINDOWS_SHIM_RUNTIME_EXES.has(base)) return null;
        }
      }
      return found;
    }
    return found;
  }

  // POSIX: reject broken text shims in `node_modules/.bin/` whose relative JS entry is missing.
  if (st.size <= 16 * 1024) {
    try {
      const head = readFileSync(found, "utf8");
      if (head.startsWith("#!")) {
        const match = /(?:\$basedir|\$\(dirname[^)]*\))\/([^\s"'`]+\.(?:js|mjs|cjs))/i.exec(head);
        if (match?.[1]) {
          const target = resolve(dirname(found), match[1]);
          const targetStat = statSync(target, { throwIfNoEntry: false });
          if (!targetStat?.isFile() || targetStat.size === 0) return null;
        }
      }
    } catch {
      // Binary executable or unreadable text; stat check already passed.
    }
  }
  return found;
}

function resolveManagedBinary(host: KernelHostContext): string | null {
  const pluginDataDir = host.pluginDataDir?.trim();
  if (!pluginDataDir) return null;
  const root = join(pluginDataDir, "codex-cli");
  const candidates = [
    join(root, "bin", process.platform === "win32" ? "codex.exe" : BINARY),
    join(root, "node_modules", ".bin", process.platform === "win32" ? "codex.cmd" : BINARY),
  ];
  for (const candidate of candidates) {
    const usable = isUsableManagedExecutable(candidate, host.env);
    if (usable) return usable;
  }
  return null;
}

function resolvePathBinary(host: KernelHostContext): string | null {
  return findExecutable(BINARY, { env: host.env });
}

function windowsDesktopExtraDirs(env: Record<string, string | undefined> | undefined): string[] {
  const dirs: string[] = [];
  const localAppData = readEnvCaseInsensitive(env, "LOCALAPPDATA")?.trim();
  if (localAppData) {
    dirs.push(
      join(localAppData, "Microsoft", "WindowsApps"),
      join(localAppData, "Programs", "Codex"),
      join(localAppData, "Programs", "ChatGPT", "resources", "codex-cli", "bin"),
    );
  }
  const programFiles = readEnvCaseInsensitive(env, "ProgramFiles")?.trim();
  if (programFiles) {
    const windowsApps = join(programFiles, "WindowsApps");
    try {
      const entries = readdirSync(windowsApps)
        .filter((name) => /^OpenAI\.(?:Codex|ChatGPT)_/i.test(name))
        .sort()
        .reverse();
      for (const entry of entries) {
        const pkgDir = join(windowsApps, entry);
        dirs.push(
          join(pkgDir, "app", "resources"),
          join(pkgDir, "resources"),
          join(pkgDir, "resources", "codex-cli", "bin"),
        );
      }
    } catch {
      // WindowsApps can deny directory listing without elevation.
    }
  }
  return dirs;
}

function resolveDesktopAppBinary(host: KernelHostContext): string | null {
  if (process.platform === "darwin") {
    return findExecutable(BINARY, {
      env: host.env,
      extraDirs: [
        "/Applications/Codex.app/Contents/Resources",
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin",
      ],
    });
  }
  if (process.platform === "win32") {
    const extraDirs = windowsDesktopExtraDirs(host.env);
    if (extraDirs.length === 0) return null;
    return findExecutable(BINARY, {
      env: host.env,
      extraDirs,
    });
  }
  return null;
}

export function resolveCodexBinary(host: KernelHostContext): string | null {
  const configuredPath = configuredString(host.config, "binaryPath");
  if (configuredPath) {
    // Never ignore a broken explicit override and silently switch binaries.
    return findExecutable(configuredPath, { configuredPath, env: host.env });
  }
  const preferSystemCli = host.config?.preferSystemCli === true;
  if (preferSystemCli) {
    return (
      resolvePathBinary(host) ??
      resolveManagedBinary(host) ??
      resolveDesktopAppBinary(host)
    );
  }
  return (
    resolveManagedBinary(host) ??
    resolvePathBinary(host) ??
    resolveDesktopAppBinary(host)
  );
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

// --- Default-mode `request_user_input` feature config & failure cache --------

function stripTomlComment(line: string): string {
  let quote: "'" | '"' | null = null;
  let escaped = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i]!;
    if (quote === '"') {
      if (escaped) {
        escaped = false;
      } else if (ch === "\\") {
        escaped = true;
      } else if (ch === '"') {
        quote = null;
      }
      continue;
    }
    if (quote === "'") {
      if (ch === "'") quote = null;
      continue;
    }
    if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === "#") {
      return line.slice(0, i);
    }
  }
  return line;
}

function readDefaultModeRequestUserInputFromToml(content: string): boolean | undefined {
  let section = "";
  let explicit: boolean | undefined;
  for (const rawLine of content.split(/\r?\n/)) {
    const cleaned = stripTomlComment(rawLine).trim();
    if (!cleaned) continue;
    const sectionMatch = /^\[([^\[\]]+)\]$/.exec(cleaned);
    if (sectionMatch) {
      section = sectionMatch[1]!.trim();
      continue;
    }
    if (section === "") {
      const dotted = /^features\.default_mode_request_user_input\s*=\s*(true|false)\b/i.exec(
        cleaned,
      );
      if (dotted) {
        explicit = dotted[1]!.toLowerCase() === "true";
        continue;
      }
      const inline = /^features\s*=\s*\{([^}]*)\}/.exec(cleaned);
      if (inline) {
        const inner = /\bdefault_mode_request_user_input\s*=\s*(true|false)\b/i.exec(inline[1]!);
        if (inner) explicit = inner[1]!.toLowerCase() === "true";
      }
    } else if (section === "features") {
      const entry = /^default_mode_request_user_input\s*=\s*(true|false)\b/i.exec(cleaned);
      if (entry) {
        explicit = entry[1]!.toLowerCase() === "true";
      }
    }
  }
  return explicit;
}

/**
 * Returns `false` when target `config.toml` or `extraArgs` explicitly disables
 * `default_mode_request_user_input`; returns `true` otherwise.
 */
export function shouldEnableDefaultModeRequestUserInput(
  codexHome?: string,
  extraArgs: readonly string[] = [],
): boolean {
  let explicit: boolean | undefined;

  if (codexHome) {
    const configPath = join(codexHome, "config.toml");
    if (existsSync(configPath)) {
      try {
        explicit = readDefaultModeRequestUserInputFromToml(readFileSync(configPath, "utf8"));
      } catch {
        // Ignore unreadable config.toml; fall through to extraArgs.
      }
    }
  }

  for (let i = 0; i < extraArgs.length; i++) {
    const arg = extraArgs[i] ?? "";
    if (arg === "--disable" && extraArgs[i + 1]?.trim() === "default_mode_request_user_input") {
      explicit = false;
      i++;
      continue;
    }
    if (arg === "--disable=default_mode_request_user_input") {
      explicit = false;
      continue;
    }
    if (arg === "--enable" && extraArgs[i + 1]?.trim() === "default_mode_request_user_input") {
      explicit = true;
      i++;
      continue;
    }
    if (arg === "--enable=default_mode_request_user_input") {
      explicit = true;
      continue;
    }

    let candidate = "";
    if (arg === "-c" || arg === "--config") {
      candidate = extraArgs[i + 1] ?? "";
      if (candidate) i++;
    } else if (arg.startsWith("-c=")) {
      candidate = arg.slice(3);
    } else if (arg.startsWith("--config=")) {
      candidate = arg.slice(9);
    }
    if (!candidate) continue;

    const trimmed = candidate.trim();
    const direct = /^features\.default_mode_request_user_input\s*=\s*(true|false)$/i.exec(trimmed);
    if (direct) {
      explicit = direct[1]!.toLowerCase() === "true";
      continue;
    }
    const inline = /^features\s*=\s*\{([^}]*)\}$/.exec(trimmed);
    if (inline) {
      const inner = /\bdefault_mode_request_user_input\s*=\s*(true|false)\b/i.exec(inline[1]!);
      if (inner) explicit = inner[1]!.toLowerCase() === "true";
    }
  }

  return explicit !== false;
}

const unsupportedDefaultModeRequestUserInputBinaries = new Set<string>();

export function isDefaultModeRequestUserInputArgUnsupported(
  binaryPath: string | null | undefined,
): boolean {
  const key = normalizeComparePath(binaryPath);
  return key ? unsupportedDefaultModeRequestUserInputBinaries.has(key) : false;
}

export function markDefaultModeRequestUserInputArgUnsupported(
  binaryPath: string | null | undefined,
): void {
  const key = normalizeComparePath(binaryPath);
  if (key) {
    unsupportedDefaultModeRequestUserInputBinaries.add(key);
  }
}

export function clearDefaultModeRequestUserInputArgCache(binaryPath?: string | null): void {
  if (!binaryPath) {
    unsupportedDefaultModeRequestUserInputBinaries.clear();
    return;
  }
  const key = normalizeComparePath(binaryPath);
  if (!key) return;
  const sep = process.platform === "win32" ? "\\" : "/";
  for (const cached of [...unsupportedDefaultModeRequestUserInputBinaries]) {
    if (cached === key || cached.startsWith(key + sep)) {
      unsupportedDefaultModeRequestUserInputBinaries.delete(cached);
    }
  }
}

export function isUnsupportedDefaultModeRequestUserInputError(message: string): boolean {
  return /default_mode_request_user_input|unknown feature|unknown configuration field[^\n]*features/i.test(
    message,
  );
}

export function defaultModeRequestUserInputLaunchArgs(
  binaryPath: string | null | undefined,
  codexHome: string | undefined,
  extraArgs: readonly string[],
): string[] {
  if (isDefaultModeRequestUserInputArgUnsupported(binaryPath)) return [];
  if (!shouldEnableDefaultModeRequestUserInput(codexHome, extraArgs)) return [];
  return [...DEFAULT_MODE_REQUEST_USER_INPUT_ARGS];
}

// --- AuthMode Launch Isolation -----------------------------------------------

export interface CodexLaunchAuthOptions {
  auth: CodexAuthConfig;
  codexHome?: string;
  args: string[];
  env: Record<string, string | undefined>;
  extraSecrets: string[];
}

/**
 * Prepares isolated launch arguments and child environment for either OAuth
 * or `apiKey` mode. In `apiKey` mode, creates `<pluginDataDir>/apikey-home`,
 * injects `baocode_custom` + `BAOCODE_CODEX_API_KEY` + ephemeral credential
 * store, rejects conflicting `extraArgs`, and never touches OAuth slots.
 */
export function prepareCodexLaunchAuth(
  ctx: KernelHostContext,
  opts?: { codexHome?: string; extraArgs?: readonly string[] },
): CodexLaunchAuthOptions {
  const auth = safeResolveCodexAuthConfig(ctx);
  const extraArgs = opts?.extraArgs ?? resolveExtraArgs(ctx);

  if (auth.authMode === "apiKey") {
    if (hasConflictingProviderExtraArgs(extraArgs)) {
      throw new Error(
        "Extra arguments conflict with API Key / Custom Gateway provider settings (model_provider, model_providers.baocode_custom, forced_login_method, or cli_auth_credentials_store).",
      );
    }
    if (!auth.isolatedHomeDir) {
      throw new Error(
        "Codex plugin is not initialized yet: missing pluginDataDir and dataDir for isolated API key home.",
      );
    }
    const overrides = buildApiKeyProviderOverrides(auth);
    mkdirSync(auth.isolatedHomeDir, { recursive: true });
    const baseEnv = { ...codexEnvironment(ctx, auth.isolatedHomeDir) };
    // Strip ambient OpenAI keys so child processes exclusively read BAOCODE_CODEX_API_KEY.
    delete baseEnv.OPENAI_API_KEY;
    delete baseEnv.CODEX_API_KEY;
    return {
      auth,
      codexHome: auth.isolatedHomeDir,
      args: overrides.args,
      env: { ...baseEnv, ...overrides.env },
      extraSecrets: auth.apiKey ? [auth.apiKey] : [],
    };
  }

  const effectiveHome = opts?.codexHome ?? readActiveCodexHomeSync(ctx.pluginDataDir);
  const env = codexEnvironment(ctx, effectiveHome);
  return {
    auth,
    codexHome: effectiveHome,
    args: [],
    env,
    extraSecrets: [],
  };
}

// --- Health Check & Initialize -----------------------------------------------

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

  const auth = safeResolveCodexAuthConfig(ctx);
  const extraArgs = resolveExtraArgs(ctx);
  if (auth.authMode === "apiKey") {
    if (auth.baseUrlError) {
      return {
        status: "failed",
        message: auth.baseUrlError,
        detail:
          "Configure a valid HTTPS API Base URL (or loopback HTTP for local testing) in Codex settings.",
      };
    }
    if (!auth.apiKey) {
      return {
        status: "failed",
        message: "OpenAI / Gateway API Key is required when Authentication mode is API Key.",
        detail:
          "Configure the API Key in Codex plugin settings or switch Authentication mode back to OAuth.",
      };
    }
    if (hasConflictingProviderExtraArgs(extraArgs)) {
      return {
        status: "failed",
        message: "Extra arguments conflict with API Key / Custom Gateway provider settings.",
        detail:
          "Remove model_provider, model_providers.baocode_custom, forced_login_method, or cli_auth_credentials_store from extraArgs.",
      };
    }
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
      detail: redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(ctx),
      ),
      installCommand: INSTALL_COMMAND,
      loginHint: LOGIN_HINT,
    };
  }

  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    if (process.platform === "win32") {
      void killWindowsProcessTree(proc.pid).then((killed) => {
        if (!killed) {
          try {
            proc.kill();
          } catch {
            // Ignore already-exited process.
          }
        }
      });
    } else {
      try {
        proc.kill();
      } catch {
        // Ignore already-exited process.
      }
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
        detail: output ? redactDiagnostics(output, collectHostSecrets(ctx)) : undefined,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    return {
      status: "ready",
      version: output || undefined,
      ...(auth.authMode === "apiKey" ? {} : { loginHint: LOGIN_HINT }),
    };
  } finally {
    clearTimeout(timer);
  }
}

export async function initializeCodex(
  client: CodexClient,
  ctx: KernelHostContext,
): Promise<CodexInitializeResponse> {
  return client.initialize(
    {
      clientInfo: { name: "baocode", title: "BaoCode", version: ctx.appVersion || "0.1.0" },
      capabilities: {
        experimentalApi: true,
        requiredHumanApproval: true,
        requestAttestation: false,
      },
    },
    CATALOG_TIMEOUT_MS,
  );
}

export interface VerifyApiKeyProviderOptions {
  cwd?: string;
  timeoutMs?: number;
  /** Optional `modelProvider` observed in `thread/start` or `thread/resume`. */
  observedModelProvider?: unknown;
}

function asPlainRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function nonEmptyTrimmed(value: unknown): string | undefined {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

function normalizeUrlForCompare(raw: unknown): string | undefined {
  const text = nonEmptyTrimmed(raw);
  if (!text) return undefined;
  try {
    return new URL(text).toString().replace(/\/+$/, "");
  } catch {
    return text.replace(/\/+$/, "");
  }
}

function isUnsupportedRpcMethod(err: unknown): boolean {
  if (!(err instanceof CodexRpcError)) return false;
  if (err.code === -32601) return true;
  return err.code === -32602 && /unknown method|method not found|unsupported method/i.test(err.message);
}

/**
 * Verifies that an `apiKey`-mode app-server is strictly bound to `baocode_custom`
 * and positively confirms `base_url === auth.effectiveBaseUrl` (fail-closed on any
 * mismatch, missing provider, null/empty baseUrl, or unprovable endpoint).
 */
export async function verifyApiKeyProviderConfig(
  client: CodexClient,
  auth: CodexAuthConfig,
  opts?: VerifyApiKeyProviderOptions,
): Promise<void> {
  if (auth.authMode !== "apiKey") return;
  const expectedProvider = auth.providerId || BAOCODE_CUSTOM_PROVIDER_ID;
  const expectedBaseUrl = normalizeUrlForCompare(auth.effectiveBaseUrl);
  if (!expectedBaseUrl) {
    throw new Error(`Codex API Key effective base_url is empty for "${expectedProvider}".`);
  }

  if (opts && "observedModelProvider" in opts) {
    const observed = nonEmptyTrimmed(opts.observedModelProvider);
    if (observed !== expectedProvider) {
      throw new Error(
        `Codex API Key provider mismatch: expected "${expectedProvider}", got "${observed ?? "<missing>"}".`,
      );
    }
  }

  let configRes: Record<string, unknown> | undefined;
  try {
    configRes = await client.request<Record<string, unknown>>(
      "config/read",
      {
        includeLayers: false,
        excludeOrigins: true,
        ...(opts?.cwd ? { cwd: opts.cwd } : {}),
      },
      opts?.timeoutMs ?? 5_000,
    );
  } catch (err) {
    if (!isUnsupportedRpcMethod(err)) throw err;
  }

  let verifiedBaseUrl = false;
  if (configRes) {
    const cfg = asPlainRecord(configRes.config) ?? configRes;
    const effectiveProvider = nonEmptyTrimmed(cfg.model_provider ?? cfg.modelProvider);
    if (effectiveProvider !== expectedProvider) {
      throw new Error(
        `Codex effective model_provider mismatch: expected "${expectedProvider}", got "${effectiveProvider ?? "<empty>"}".`,
      );
    }
    const providers = asPlainRecord(cfg.model_providers ?? cfg.modelProviders);
    if (providers) {
      const providerCfg = asPlainRecord(providers[expectedProvider]);
      if (!providerCfg) {
        throw new Error(
          `Codex effective config is missing model_providers.${expectedProvider}.`,
        );
      }
      const effectiveBaseUrl = normalizeUrlForCompare(
        providerCfg.base_url ?? providerCfg.baseUrl,
      );
      if (!effectiveBaseUrl || effectiveBaseUrl !== expectedBaseUrl) {
        throw new Error(
          `Codex effective API base_url mismatch for "${expectedProvider}": expected "${expectedBaseUrl}", got "${effectiveBaseUrl ?? "<empty>"}".`,
        );
      }
      const envKey = nonEmptyTrimmed(providerCfg.env_key ?? providerCfg.envKey);
      if (envKey && envKey !== BAOCODE_API_KEY_ENV) {
        throw new Error(
          `Codex effective env_key mismatch for "${expectedProvider}": expected "${BAOCODE_API_KEY_ENV}", got "${envKey}".`,
        );
      }
      const requiresAuth =
        providerCfg.requires_openai_auth ?? providerCfg.requiresOpenaiAuth;
      if (requiresAuth === true) {
        throw new Error(
          `Codex provider "${expectedProvider}" unexpectedly requires OpenAI OAuth.`,
        );
      }
      verifiedBaseUrl = true;
    }
  }

  if (!verifiedBaseUrl) {
    let listRes: Record<string, unknown> | undefined;
    try {
      listRes = await client.request<Record<string, unknown>>(
        "modelProvider/list",
        undefined,
        opts?.timeoutMs ?? 5_000,
      );
    } catch (err) {
      if (!isUnsupportedRpcMethod(err)) throw err;
    }
    if (listRes) {
      const defaultId = nonEmptyTrimmed(
        listRes.defaultProviderId ?? listRes.default_provider_id,
      );
      if (defaultId !== expectedProvider) {
        throw new Error(
          `Codex default model provider mismatch: expected "${expectedProvider}", got "${defaultId ?? "<empty>"}".`,
        );
      }
      const entries = Array.isArray(listRes.data) ? listRes.data : [];
      const target = entries
        .map((row) => asPlainRecord(row))
        .find((row) => nonEmptyTrimmed(row?.id) === expectedProvider);
      if (!target) {
        throw new Error(
          `Codex modelProvider/list does not include "${expectedProvider}".`,
        );
      }
      const targetSettings = asPlainRecord(target.settings);
      const requiresAuth =
        target.requires_openai_auth ??
        target.requiresOpenaiAuth ??
        targetSettings?.requires_openai_auth ??
        targetSettings?.requiresOpenaiAuth;
      if (requiresAuth === true) {
        throw new Error(
          `Codex provider "${expectedProvider}" unexpectedly requires OpenAI OAuth.`,
        );
      }
      const listedBase = normalizeUrlForCompare(
        target.baseUrl ?? target.base_url ?? targetSettings?.baseUrl ?? targetSettings?.base_url,
      );
      if (!listedBase) {
        throw new Error(
          `Codex modelProvider/list returned an empty or null baseUrl for "${expectedProvider}"; refusing unverified API endpoint.`,
        );
      }
      if (listedBase !== expectedBaseUrl) {
        throw new Error(
          `Codex effective API base_url mismatch for "${expectedProvider}": expected "${expectedBaseUrl}", got "${listedBase}".`,
        );
      }
      verifiedBaseUrl = true;
    }
  }

  if (!verifiedBaseUrl) {
    throw new Error(
      `Unable to verify effective API base_url for "${expectedProvider}" (neither config/read nor modelProvider/list confirmed "${expectedBaseUrl}").`,
    );
  }
}

// --- Auth File & CODEX_HOME Helpers ------------------------------------------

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
  const trimmed = pluginDataDir?.trim();
  if (!trimmed) return undefined;
  const indexPath = join(trimmed, "accounts.json");
  if (!existsSync(indexPath)) return undefined;
  try {
    const raw = JSON.parse(readFileSync(indexPath, "utf8")) as Record<string, unknown>;
    const activeId =
      typeof raw.activeAccountId === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(raw.activeAccountId)
        ? raw.activeAccountId
        : null;
    if (!activeId) return undefined;
    const dir = join(trimmed, "accounts", activeId, "codex-home");
    return existsSync(dir) ? dir : undefined;
  } catch {
    return undefined;
  }
}

export function resolveEffectiveCodexHome(
  ctx: KernelHostContext,
  codexHome?: string,
): string | undefined {
  const auth = safeResolveCodexAuthConfig(ctx);
  if (auth.authMode === "apiKey") {
    return auth.isolatedHomeDir || undefined;
  }
  if (codexHome) return codexHome;
  const active = readActiveCodexHomeSync(ctx.pluginDataDir);
  if (active) return active;
  const fromEnv = (ctx.env?.CODEX_HOME ?? "").trim();
  if (fromEnv) return fromEnv;
  const userHome = (ctx.env?.HOME ?? ctx.env?.USERPROFILE ?? homedir()).trim();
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
  hooks: Pick<CodexClientOptions, "onNotification" | "onExit" | "onRequest" | "onLog" | "cwd"> & {
    codexHome?: string;
    extraArgs?: string[];
  } = {},
): Promise<CodexClient> {
  const executable = resolveCodexBinary(ctx);
  if (!executable) throw new Error(`Codex not found. Install with: ${INSTALL_COMMAND}`);
  const { codexHome, extraArgs: hookExtraArgs, ...clientHooks } = hooks;
  const userExtraArgs = [...resolveExtraArgs(ctx), ...(hookExtraArgs ?? [])];
  const launch = prepareCodexLaunchAuth(ctx, { codexHome, extraArgs: userExtraArgs });
  const client = await CodexClient.create({
    executable,
    signal,
    codexHome: launch.codexHome,
    env: launch.env,
    extraArgs: [...userExtraArgs, ...launch.args],
    requestTimeoutMs: CATALOG_TIMEOUT_MS,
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
