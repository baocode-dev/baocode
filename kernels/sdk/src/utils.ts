import { accessSync, constants as fsConstants, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, join, resolve } from "node:path";
import type { DiffLine, LocalizedText } from "./types.ts";

export interface FindExecutableOptions {
  configuredPath?: string;
  alternates?: string[];
  env?: Record<string, string | undefined>;
  extraDirs?: string[];
  /** Override platform detection (primarily for tests). */
  platform?: NodeJS.Platform;
  /** Override home directory (primarily for tests). */
  homeDir?: string;
}

const DEFAULT_WINDOWS_EXTS = [".exe", ".cmd", ".bat", ".com"];

function hasPathSeparator(value: string): boolean {
  return value.includes("/") || value.includes("\\");
}

function expandHome(value: string, home: string): string {
  if (value === "~") return home;
  if (value.startsWith("~/") || value.startsWith("~\\")) {
    return join(home, value.slice(2));
  }
  return value;
}

function isExecutableFile(filePath: string, isWindows: boolean): boolean {
  try {
    const stats = statSync(filePath);
    if (!stats.isFile()) return false;
    if (isWindows) return true;
    accessSync(filePath, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function windowsExtensions(
  env: Record<string, string | undefined>,
): string[] {
  const raw = env.PATHEXT ?? env.Pathext;
  if (!raw) return DEFAULT_WINDOWS_EXTS;
  const seen = new Set<string>();
  const exts: string[] = [];
  for (const part of raw.split(";")) {
    const trimmed = part.trim();
    if (!trimmed) continue;
    const lower = trimmed.startsWith(".")
      ? trimmed.toLowerCase()
      : `.${trimmed.toLowerCase()}`;
    if (!seen.has(lower)) {
      seen.add(lower);
      exts.push(lower);
    }
    if (trimmed !== lower && !seen.has(trimmed)) {
      seen.add(trimmed);
      exts.push(trimmed);
    }
  }
  return exts.length > 0 ? exts : DEFAULT_WINDOWS_EXTS;
}

function probeCandidatePath(
  candidate: string,
  isWindows: boolean,
  winExts: string[],
): string | null {
  if (isExecutableFile(candidate, isWindows)) {
    return resolve(candidate);
  }
  if (isWindows && !extname(candidate)) {
    for (const ext of winExts) {
      const withExt = `${candidate}${ext}`;
      if (isExecutableFile(withExt, true)) {
        return resolve(withExt);
      }
    }
  }
  return null;
}

function fallbackDirs(
  home: string,
  isWindows: boolean,
  env: Record<string, string | undefined>,
): string[] {
  if (isWindows) {
    const dirs = [
      join(home, ".bun", "bin"),
      join(home, ".local", "bin"),
      join(home, ".cargo", "bin"),
    ];
    const appData = env.APPDATA;
    if (appData) dirs.push(join(appData, "npm"));
    const localAppData = env.LOCALAPPDATA;
    if (localAppData) {
      dirs.push(join(localAppData, "Microsoft", "WinGet", "Links"));
      dirs.push(join(localAppData, "Programs"));
    }
    return dirs;
  }
  return [
    join(home, ".local", "bin"),
    join(home, ".bun", "bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    join(home, ".npm-global", "bin"),
    join(home, ".cargo", "bin"),
    join(home, "bin"),
    "/usr/bin",
    "/bin",
  ];
}

/**
 * Locates a CLI executable using an optional explicit path, `PATH`, extra
 * directories, and standard platform fallback directories.
 *
 * When `configuredPath` contains a path separator, it is checked directly and
 * `null` is returned if it does not exist or is not executable (so an invalid
 * user override fails loudly instead of silently using another binary).
 */
export function findExecutable(
  binary: string,
  opts?: FindExecutableOptions,
): string | null {
  const platform = opts?.platform ?? process.platform;
  const isWindows = platform === "win32";
  const pathSep = isWindows ? ";" : ":";
  const env = opts?.env ?? (process.env as Record<string, string | undefined>);
  const home = opts?.homeDir ?? env.HOME ?? env.USERPROFILE ?? homedir();
  const winExts = isWindows ? windowsExtensions(env) : [];

  const candidates: string[] = [];
  const configured = opts?.configuredPath?.trim();
  if (configured) {
    const expanded = expandHome(configured, home);
    if (hasPathSeparator(expanded)) {
      return probeCandidatePath(expanded, isWindows, winExts);
    }
    candidates.push(expanded);
  }

  for (const name of [binary, ...(opts?.alternates ?? [])]) {
    const trimmed = name.trim();
    if (trimmed && !candidates.includes(trimmed)) {
      candidates.push(trimmed);
    }
  }

  if (candidates.length === 0) return null;

  const rawPath = env.PATH ?? env.Path ?? "";
  const pathDirs = rawPath
    .split(pathSep)
    .map((dir) => dir.trim().replace(/^"(.*)"$/, "$1"))
    .filter((dir) => dir.length > 0);

  const searchDirs: string[] = [];
  const seenDirs = new Set<string>();
  const addDir = (dir: string) => {
    const expanded = expandHome(dir, home);
    const key = isWindows ? expanded.toLowerCase() : expanded;
    if (expanded && !seenDirs.has(key)) {
      seenDirs.add(key);
      searchDirs.push(expanded);
    }
  };

  for (const dir of pathDirs) addDir(dir);
  for (const dir of opts?.extraDirs ?? []) addDir(dir);
  for (const dir of fallbackDirs(home, isWindows, env)) addDir(dir);

  for (const candidate of candidates) {
    const expanded = expandHome(candidate, home);
    if (hasPathSeparator(expanded)) {
      const hit = probeCandidatePath(expanded, isWindows, winExts);
      if (hit) return hit;
      continue;
    }
    for (const dir of searchDirs) {
      const hit = probeCandidatePath(join(dir, expanded), isWindows, winExts);
      if (hit) return hit;
    }
  }

  return null;
}

export interface ResolveSpawnCommandOptions {
  env?: Record<string, string | undefined>;
  /** Override platform detection (primarily for tests). */
  platform?: NodeJS.Platform;
  /** Override runtime fallback when `node` is not found on PATH (primarily for tests). */
  runtimeFallback?: string;
}

export interface ResolvedSpawnCommand {
  command: string;
  args: string[];
  /** Target script path when unwrapped from a Windows `.cmd`/`.bat` shim. */
  scriptPath?: string;
}

const WINDOWS_CMD_EXT = /\.(?:cmd|bat)$/i;
const WINDOWS_SHIM_MAX_BYTES = 16 * 1024;
const WINDOWS_SHIM_RUNTIME_EXES = new Set([
  "node.exe",
  "bun.exe",
  "deno.exe",
  "cmd.exe",
  "pwsh.exe",
  "powershell.exe",
]);

function resolveShimRelativePath(shimDir: string, rawPath: string): string {
  const cleaned = rawPath.replace(/^"+|"+$/g, "").trim();
  const normalized = cleaned
    .replace(/^(?:%~dp0|%dp0%|%!dp0!|!dp0!)[\\/]?/i, "")
    .replaceAll("\\", "/");
  if (/^(?:%~dp0|%dp0%|%!dp0!|!dp0!)/i.test(cleaned)) {
    return resolve(shimDir, normalized);
  }
  return cleaned.replaceAll("\\", "/");
}

function extractShimTargets(content: string, shimDir: string): {
  exes: string[];
  scripts: string[];
} {
  const exes: string[] = [];
  const scripts: string[] = [];
  const seen = new Set<string>();
  const lines = content.split(/\r?\n/);

  // Prioritize command lines forwarding `%*` (npm/pnpm/yarn/bun shims), then fall
  // back to remaining non-conditional lines.
  const ordered = [
    ...lines.filter((line) => line.includes("%*")),
    ...lines.filter((line) => !line.includes("%*")),
  ];

  const tokenPattern = /"([^"\r\n]+)"|([^\s"\r\n]+)/g;
  for (const rawLine of ordered) {
    const trimmed = rawLine.trim();
    if (
      !trimmed ||
      trimmed.startsWith("::") ||
      /^rem\b/i.test(trimmed) ||
      /^@?echo\b/i.test(trimmed) ||
      /^if\s+(?:not\s+)?exist\b/i.test(trimmed) ||
      /^set\s+/i.test(trimmed)
    ) {
      continue;
    }
    for (const match of trimmed.matchAll(tokenPattern)) {
      const token = (match[1] ?? match[2] ?? "").trim();
      if (!token) continue;
      const lower = token.toLowerCase();
      if (lower.endsWith(".js") || lower.endsWith(".mjs") || lower.endsWith(".cjs")) {
        const candidate = resolveShimRelativePath(shimDir, token);
        if (!seen.has(candidate)) {
          seen.add(candidate);
          scripts.push(candidate);
        }
      } else if (lower.endsWith(".exe")) {
        const candidate = resolveShimRelativePath(shimDir, token);
        const name = basename(candidate).toLowerCase();
        if (!WINDOWS_SHIM_RUNTIME_EXES.has(name) && !seen.has(candidate)) {
          seen.add(candidate);
          exes.push(candidate);
        }
      }
    }
  }
  return { exes, scripts };
}

/**
 * Resolves a command and argv for `Bun.spawn`, unwrapping Windows `.cmd`/`.bat`
 * shims (such as npm/pnpm/yarn/bun CLI wrappers) into a direct native `.exe` or
 * `[node, scriptPath, ...args]` invocation.
 *
 * Bun rejects spawning `.cmd`/`.bat` files when any argument contains `cmd.exe`
 * metacharacters (such as quotes in `-c mcp_servers.baocode={url = "..."}`).
 * Bypassing the batch shim avoids `cmd.exe` argument restrictions and orphan
 * subprocesses while remaining a no-op on POSIX and for native `.exe` binaries.
 */
export function resolveSpawnCommand(
  executable: string,
  args: readonly string[],
  opts?: ResolveSpawnCommandOptions,
): ResolvedSpawnCommand {
  const platform = opts?.platform ?? process.platform;
  if (platform !== "win32" || !WINDOWS_CMD_EXT.test(executable)) {
    return { command: executable, args: [...args] };
  }

  const shimDir = dirname(executable);
  const siblingExe = executable.replace(WINDOWS_CMD_EXT, ".exe");
  if (isExecutableFile(siblingExe, true)) {
    return { command: siblingExe, args: [...args] };
  }

  let content: string;
  try {
    const stats = statSync(executable);
    if (!stats.isFile() || stats.size > WINDOWS_SHIM_MAX_BYTES) {
      return { command: executable, args: [...args] };
    }
    content = readFileSync(executable, "utf8");
  } catch {
    return { command: executable, args: [...args] };
  }

  const { exes, scripts } = extractShimTargets(content, shimDir);
  for (const exePath of exes) {
    if (isExecutableFile(exePath, true)) {
      return { command: exePath, args: [...args] };
    }
  }

  for (const scriptPath of scripts) {
    if (!isExecutableFile(scriptPath, true)) continue;
    const localNode = join(shimDir, "node.exe");
    const runtime =
      (isExecutableFile(localNode, true) ? localNode : null) ??
      findExecutable("node", { env: opts?.env, platform }) ??
      opts?.runtimeFallback ??
      process.execPath;
    if (runtime) {
      return {
        command: runtime,
        args: [scriptPath, ...args],
        scriptPath,
      };
    }
  }

  return { command: executable, args: [...args] };
}

const HUNK_HEADER = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/;
const DIFF_FILE_HEADER =
  /^(?:diff --git |index |--- |\+\+\+ |new file mode |deleted file mode |old mode |new mode |similarity index |rename from |rename to |Binary files )/;

/**
 * Parses a unified diff (bare hunk or full git diff) into {@link DiffLine}
 * entries and added/removed counts, matching `CodexKernel._fileChange`.
 */
export function parseUnifiedDiff(diff: string): {
  lines: DiffLine[];
  added: number;
  removed: number;
} {
  const lines: DiffLine[] = [];
  let added = 0;
  let removed = 0;
  let oldLine = 1;
  let newLine = 1;
  let seenHunk = false;

  for (const rawLine of diff.split("\n")) {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    const match = HUNK_HEADER.exec(line);
    if (match) {
      oldLine = Number.parseInt(match[1], 10);
      newLine = Number.parseInt(match[2], 10);
      seenHunk = true;
      continue;
    }
    if (line === "\\ No newline at end of file") continue;
    if (!seenHunk && DIFF_FILE_HEADER.test(line)) continue;
    if (line.length === 0) continue;

    const text = line.slice(1);
    if (line[0] === "+") {
      lines.push({ type: "added", lineNumber: newLine++, text });
      added++;
    } else if (line[0] === "-") {
      lines.push({ type: "removed", lineNumber: oldLine++, text });
      removed++;
    } else {
      lines.push({ type: "context", lineNumber: newLine++, text });
      oldLine++;
    }
  }

  return { lines, added, removed };
}

/**
 * Splits a POSIX or Windows path into `{ fileName, directory }`.
 */
export function splitPath(filePath: string): {
  fileName: string;
  directory: string;
} {
  const slash = Math.max(filePath.lastIndexOf("/"), filePath.lastIndexOf("\\"));
  if (slash < 0) return { fileName: filePath, directory: "" };
  return {
    fileName: filePath.slice(slash + 1),
    directory: filePath.slice(0, slash),
  };
}

/**
 * Parses a CLI argument string (with simple POSIX-like single/double quotes
 * and backslash escapes) or passes through a string array.
 */
export function parseCliArgs(input: string | string[] | undefined): string[] {
  if (!input) return [];
  if (Array.isArray(input)) {
    return input.map((item) => String(item));
  }

  const args: string[] = [];
  let current = "";
  let inToken = false;
  let quote: "'" | '"' | null = null;

  for (let i = 0; i < input.length; i++) {
    const ch = input[i];

    if (quote === "'") {
      if (ch === "'") {
        quote = null;
      } else {
        current += ch;
      }
      continue;
    }

    if (quote === '"') {
      if (ch === '"') {
        quote = null;
      } else if (ch === "\\" && i + 1 < input.length) {
        const next = input[i + 1];
        if (next === '"' || next === "\\" || next === "$" || next === "`") {
          current += next;
          i++;
        } else {
          current += ch;
        }
      } else {
        current += ch;
      }
      continue;
    }

    if (/\s/.test(ch)) {
      if (inToken) {
        args.push(current);
        current = "";
        inToken = false;
      }
      continue;
    }

    if (ch === "'" || ch === '"') {
      quote = ch;
      inToken = true;
      continue;
    }

    if (ch === "\\" && i + 1 < input.length) {
      current += input[++i];
      inToken = true;
      continue;
    }

    current += ch;
    inToken = true;
  }

  if (inToken) {
    args.push(current);
  }

  return args;
}

/**
 * Resolves a {@link LocalizedText} value for a BCP-47 `locale` tag (e.g.
 * `"zh-Hans"`, `"zh-CN"`, `"zh_CN"`, `"en-US"`).
 *
 * Lookup order: exact normalized tag → progressively shorter language prefix
 * (e.g. `zh-hans-cn` → `zh-hans` → `zh`) → `"en"` → first non-empty entry → `""`.
 */
export function resolveLocalized(
  text: LocalizedText | null | undefined,
  locale = "en",
): string {
  if (text == null) return "";
  if (typeof text === "string") return text;
  if (typeof text !== "object") return "";

  const byTag = new Map<string, string>();
  let first: string | undefined;
  for (const [key, value] of Object.entries(text)) {
    if (typeof value !== "string" || value.length === 0) continue;
    const normalizedKey = key.trim().replace(/_/g, "-").toLowerCase();
    if (!normalizedKey) continue;
    if (!byTag.has(normalizedKey)) {
      byTag.set(normalizedKey, value);
    }
    if (first === undefined) {
      first = value;
    }
  }
  if (byTag.size === 0) return "";

  const normalizedLocale =
    typeof locale === "string"
      ? locale.trim().replace(/_/g, "-").toLowerCase()
      : "";
  if (normalizedLocale.length > 0) {
    let tag = normalizedLocale;
    while (tag.length > 0) {
      const hit = byTag.get(tag);
      if (hit !== undefined) return hit;
      const dash = tag.lastIndexOf("-");
      if (dash <= 0) break;
      tag = tag.slice(0, dash);
    }
  }

  return byTag.get("en") ?? first ?? "";
}
