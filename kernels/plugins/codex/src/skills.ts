import { existsSync, openSync, closeSync, readSync, readdirSync, readFileSync, statSync } from "node:fs";
import { open as openAsync, readdir as readdirAsync, readFile as readFileAsync, stat as statAsync } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import type {
  ForeignBrief,
  ForeignBriefCommand,
  ForeignBriefSkill,
  KernelCommand,
  KernelHostContext,
} from "@baocode/kernel-sdk";

export interface CodexSkillEntry {
  name: string;
  description: string;
  path: string;
  scope?: string;
  displayName?: string;
  defaultPrompt?: string;
  source: "server" | "local";
}

export interface ResolvedSkillCatalog {
  codexSkills: CodexSkillEntry[];
  briefCommands: ForeignBriefCommand[];
  briefSkills: ForeignBriefSkill[];
}

export type ResolvedSkillTarget =
  | { kind: "codex"; skill: CodexSkillEntry }
  | { kind: "briefCommand"; command: ForeignBriefCommand }
  | { kind: "briefSkill"; skill: ForeignBriefSkill };

export type ParsedSlashInvocation =
  | { kind: "listSkills" }
  | { kind: "unknownSkill"; name: string }
  | { kind: "invoke"; target: ResolvedSkillTarget; args: string };

export interface ScanLocalCodexSkillsOptions {
  cwd?: string;
  host: KernelHostContext;
  accountCodexHome?: string;
  /**
   * For synchronous `scanLocalCodexSkills`: whether to also walk `plugins/cache` synchronously.
   * Defaults to `false` so connection startup never blocks the event loop on deep plugin caches;
   * use `scanLocalCodexSkillsAsync` for complete non-blocking scans including `plugins/cache`.
   */
  includePluginCache?: boolean;
  /** Forces a fresh async scan even if an in-flight scan already exists for this scope. */
  force?: boolean;
}

const MAX_DESCRIPTION_LEN = 160;
const FRONTMATTER_READ_BYTES = 8 * 1024;
const SKIP_DIRS = new Set([".git", "node_modules", ".plugin-appserver"]);

interface LocalSkillsCacheEntry {
  skills: CodexSkillEntry[];
  includesPluginCache: boolean;
  updatedAt: number;
}

const localSkillsCache = new Map<string, LocalSkillsCacheEntry>();
const inflightLocalScans = new Map<string, Promise<CodexSkillEntry[]>>();

export function cleanSkillDescription(raw: unknown): string {
  if (typeof raw !== "string") return "";
  const collapsed = raw.replace(/\s+/g, " ").trim();
  if (collapsed.length <= MAX_DESCRIPTION_LEN) return collapsed;
  return `${collapsed.slice(0, MAX_DESCRIPTION_LEN - 1).trimEnd()}…`;
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

function unquoteYamlScalar(raw: string): string {
  const trimmed = raw.trim();
  if (
    (trimmed.startsWith('"') && trimmed.endsWith('"')) ||
    (trimmed.startsWith("'") && trimmed.endsWith("'"))
  ) {
    return trimmed.slice(1, -1).trim();
  }
  return trimmed;
}

export function stripFrontmatter(raw: string): string {
  const match = raw.match(/^---\r?\n[\s\S]*?\r?\n---(?:\r?\n|$)/);
  return match ? raw.slice(match[0].length).trimStart() : raw;
}

function parseSimpleFrontmatter(raw: string): Record<string, string> {
  const match = raw.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
  if (!match) return {};
  const lines = match[1]!.split(/\r?\n/);
  const out: Record<string, string> = {};
  let currentKey: string | null = null;
  let blockMode: "folded" | "literal" | null = null;
  let blockLines: string[] = [];

  const flushBlock = () => {
    if (!currentKey || !blockMode) return;
    const text =
      blockMode === "folded"
        ? blockLines.map((l) => l.trim()).filter(Boolean).join(" ")
        : blockLines.join("\n").trim();
    if (text) out[currentKey] = text;
    currentKey = null;
    blockMode = null;
    blockLines = [];
  };

  for (const line of lines) {
    if (blockMode && currentKey) {
      if (/^[ \t]+/.test(line) || line.trim() === "") {
        blockLines.push(line.replace(/^[ \t]+/, ""));
        continue;
      }
      flushBlock();
    }
    const kv = line.match(/^([A-Za-z0-9_-]+)\s*:\s*(.*)$/);
    if (!kv) continue;
    const key = kv[1]!;
    const value = kv[2]!.trim();
    if (value === ">" || value === ">-" || value === "|" || value === "|-") {
      currentKey = key;
      blockMode = value.startsWith(">") ? "folded" : "literal";
      blockLines = [];
    } else if (value) {
      out[key] = unquoteYamlScalar(value);
    }
  }
  flushBlock();
  return out;
}

function parseOpenAiYamlText(raw: string): {
  displayName?: string;
  shortDescription?: string;
  defaultPrompt?: string;
} {
  const displayName = raw.match(/^\s*display_name\s*:\s*(.+)$/m)?.[1];
  const shortDescription = raw.match(/^\s*short_description\s*:\s*(.+)$/m)?.[1];
  const defaultPrompt = raw.match(/^\s*default_prompt\s*:\s*(.+)$/m)?.[1];
  return {
    ...(displayName ? { displayName: unquoteYamlScalar(displayName) } : {}),
    ...(shortDescription ? { shortDescription: unquoteYamlScalar(shortDescription) } : {}),
    ...(defaultPrompt ? { defaultPrompt: unquoteYamlScalar(defaultPrompt) } : {}),
  };
}

function parseOpenAiYamlInterface(skillDir: string): {
  displayName?: string;
  shortDescription?: string;
  defaultPrompt?: string;
} {
  const yamlPath = join(skillDir, "agents", "openai.yaml");
  if (!existsSync(yamlPath)) return {};
  try {
    return parseOpenAiYamlText(readFileSync(yamlPath, "utf8"));
  } catch {
    return {};
  }
}

async function parseOpenAiYamlInterfaceAsync(skillDir: string): Promise<{
  displayName?: string;
  shortDescription?: string;
  defaultPrompt?: string;
}> {
  const yamlPath = join(skillDir, "agents", "openai.yaml");
  try {
    const raw = await readFileAsync(yamlPath, "utf8");
    return parseOpenAiYamlText(raw);
  } catch {
    return {};
  }
}

function readPrefixUtf8(filePath: string, maxBytes: number): string {
  const fd = openSync(filePath, "r");
  try {
    const buf = Buffer.allocUnsafe(maxBytes);
    const bytesRead = readSync(fd, buf, 0, maxBytes, 0);
    return buf.subarray(0, bytesRead).toString("utf8");
  } finally {
    closeSync(fd);
  }
}

async function readPrefixUtf8Async(filePath: string, maxBytes: number): Promise<string> {
  const handle = await openAsync(filePath, "r");
  try {
    const buf = Buffer.allocUnsafe(maxBytes);
    const { bytesRead } = await handle.read(buf, 0, maxBytes, 0);
    return buf.subarray(0, bytesRead).toString("utf8");
  } finally {
    await handle.close();
  }
}

function resolveUserHome(host: KernelHostContext): string {
  const fromEnv = (host.env.HOME ?? host.env.USERPROFILE ?? "").trim();
  if (fromEnv) return fromEnv;
  try {
    return homedir();
  } catch {
    return "";
  }
}

function resolveAmbientCodexHome(host: KernelHostContext): string | undefined {
  const fromEnv = (host.env.CODEX_HOME ?? "").trim();
  if (fromEnv) return resolve(fromEnv);
  const userHome = resolveUserHome(host);
  return userHome ? resolve(join(userHome, ".codex")) : undefined;
}

function normalizeScopePart(value: string | undefined): string {
  if (!value) return "";
  const abs = resolve(value);
  return process.platform === "win32" ? abs.toLowerCase() : abs;
}

function buildLocalSkillsCacheKey(opts: ScanLocalCodexSkillsOptions): string {
  if (opts.host.hostInfo?.isRemote) return "remote";
  return [
    normalizeScopePart(opts.cwd),
    normalizeScopePart(opts.accountCodexHome),
    normalizeScopePart(resolveAmbientCodexHome(opts.host)),
    normalizeScopePart(resolveUserHome(opts.host)),
  ].join("|");
}

/**
 * Extra skill roots to register with `codex app-server` via `skills/extraRoots/set`.
 * Restores `~/.codex/skills` and `~/.codex/plugins/cache` when running under an
 * isolated multi-account `CODEX_HOME`, and bridges `brief.skillsDirectory`.
 */
export function resolveSkillExtraRoots(
  host: KernelHostContext,
  accountCodexHome: string | undefined,
  brief: ForeignBrief | null,
): string[] {
  if (host.hostInfo?.isRemote) return [];
  const roots: string[] = [];
  const seen = new Set<string>();
  const add = (candidate: string | undefined) => {
    if (!candidate) return;
    const abs = resolve(candidate);
    const key = process.platform === "win32" ? abs.toLowerCase() : abs;
    if (seen.has(key)) return;
    try {
      if (existsSync(abs) && statSync(abs).isDirectory()) {
        seen.add(key);
        roots.push(abs);
      }
    } catch {
      // Ignore inaccessible directories.
    }
  };

  const ambientHome = resolveAmbientCodexHome(host);
  const normalizedAccount = accountCodexHome ? resolve(accountCodexHome) : undefined;
  const isIsolated =
    Boolean(normalizedAccount && ambientHome) &&
    (process.platform === "win32"
      ? normalizedAccount!.toLowerCase() !== ambientHome!.toLowerCase()
      : normalizedAccount !== ambientHome);

  if (isIsolated && ambientHome) {
    add(join(ambientHome, "skills"));
    add(join(ambientHome, "plugins", "cache"));
  }
  if (brief && brief.ownPrompt !== true && brief.skillsDirectory) {
    add(brief.skillsDirectory);
  }
  return roots;
}

function walkSkillDir(
  dir: string,
  scope: string,
  maxDepth: number,
  out: CodexSkillEntry[],
  seenPaths: Set<string>,
): void {
  if (maxDepth < 0) return;
  let entries;
  try {
    entries = readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }

  for (const entry of entries) {
    if (entry.name === "SKILL.md" && (entry.isFile() || entry.isSymbolicLink())) {
      const skillPath = join(dir, entry.name);
      if (seenPaths.has(skillPath)) return;
      seenPaths.add(skillPath);
      try {
        const header = readPrefixUtf8(skillPath, FRONTMATTER_READ_BYTES);
        const fm = parseSimpleFrontmatter(header);
        const iface = parseOpenAiYamlInterface(dir);
        const name = nonEmptyString(fm.name) ?? basename(dir);
        const description = cleanSkillDescription(iface.shortDescription ?? fm.description ?? "");
        out.push({
          name,
          description,
          path: skillPath,
          scope,
          ...(iface.displayName ? { displayName: iface.displayName } : {}),
          ...(iface.defaultPrompt ? { defaultPrompt: iface.defaultPrompt } : {}),
          source: "local",
        });
      } catch {
        // Ignore unreadable SKILL.md files.
      }
      return;
    }
  }

  if (maxDepth === 0) return;
  for (const entry of entries) {
    if (SKIP_DIRS.has(entry.name)) continue;
    if (!entry.isDirectory() && !entry.isSymbolicLink()) continue;
    const child = join(dir, entry.name);
    if (entry.isSymbolicLink()) {
      try {
        if (!statSync(child).isDirectory()) continue;
      } catch {
        continue;
      }
    }
    walkSkillDir(child, scope, maxDepth - 1, out, seenPaths);
  }
}

async function isDirectoryAsync(target: string): Promise<boolean> {
  try {
    return (await statAsync(target)).isDirectory();
  } catch {
    return false;
  }
}

async function pathExistsAsync(target: string): Promise<boolean> {
  try {
    await statAsync(target);
    return true;
  } catch {
    return false;
  }
}

async function walkSkillDirAsync(
  dir: string,
  scope: string,
  maxDepth: number,
  out: CodexSkillEntry[],
  seenPaths: Set<string>,
): Promise<void> {
  if (maxDepth < 0) return;
  let entries;
  try {
    entries = await readdirAsync(dir, { withFileTypes: true });
  } catch {
    return;
  }

  for (const entry of entries) {
    if (entry.name === "SKILL.md" && (entry.isFile() || entry.isSymbolicLink())) {
      const skillPath = join(dir, entry.name);
      if (seenPaths.has(skillPath)) return;
      seenPaths.add(skillPath);
      try {
        const [header, iface] = await Promise.all([
          readPrefixUtf8Async(skillPath, FRONTMATTER_READ_BYTES),
          parseOpenAiYamlInterfaceAsync(dir),
        ]);
        const fm = parseSimpleFrontmatter(header);
        const name = nonEmptyString(fm.name) ?? basename(dir);
        const description = cleanSkillDescription(iface.shortDescription ?? fm.description ?? "");
        out.push({
          name,
          description,
          path: skillPath,
          scope,
          ...(iface.displayName ? { displayName: iface.displayName } : {}),
          ...(iface.defaultPrompt ? { defaultPrompt: iface.defaultPrompt } : {}),
          source: "local",
        });
      } catch {
        // Ignore unreadable SKILL.md files.
      }
      return;
    }
  }

  if (maxDepth === 0) return;
  for (const entry of entries) {
    if (SKIP_DIRS.has(entry.name)) continue;
    if (!entry.isDirectory() && !entry.isSymbolicLink()) continue;
    const child = join(dir, entry.name);
    if (entry.isSymbolicLink()) {
      if (!(await isDirectoryAsync(child))) continue;
    }
    await walkSkillDirAsync(child, scope, maxDepth - 1, out, seenPaths);
  }
}

/**
 * Synchronously returns the latest cached local skill snapshot for the given scope.
 * Never performs disk I/O; returns `[]` before the first scan finishes.
 */
export function getCachedLocalCodexSkills(opts: ScanLocalCodexSkillsOptions): CodexSkillEntry[] {
  if (opts.host.hostInfo?.isRemote) return [];
  const cached = localSkillsCache.get(buildLocalSkillsCacheKey(opts));
  return cached ? [...cached.skills] : [];
}

/**
 * Asynchronous non-blocking scan of all local Codex skill roots (including
 * deep `plugins/cache`), updating the shared in-memory snapshot cache.
 */
export async function scanLocalCodexSkillsAsync(
  opts: ScanLocalCodexSkillsOptions,
): Promise<CodexSkillEntry[]> {
  if (opts.host.hostInfo?.isRemote) return [];
  const cacheKey = buildLocalSkillsCacheKey(opts);
  if (!opts.force) {
    const existing = inflightLocalScans.get(cacheKey);
    if (existing) return existing.then((skills) => [...skills]);
  }

  const scan = (async (): Promise<CodexSkillEntry[]> => {
    const raw: CodexSkillEntry[] = [];
    const seenPaths = new Set<string>();
    const scannedRoots = new Set<string>();

    const scanRoot = async (rootDir: string, scope: string, maxDepth: number) => {
      const abs = resolve(rootDir);
      const key = process.platform === "win32" ? abs.toLowerCase() : abs;
      if (scannedRoots.has(key)) return;
      scannedRoots.add(key);
      if (!(await isDirectoryAsync(abs))) return;
      await walkSkillDirAsync(abs, scope, maxDepth, raw, seenPaths);
    };

    if (opts.cwd) {
      let cursor = resolve(opts.cwd);
      for (let depth = 0; depth < 6; depth++) {
        await scanRoot(join(cursor, ".agents", "skills"), "repo", 3);
        await scanRoot(join(cursor, ".codex", "skills"), "repo", 3);
        if (await pathExistsAsync(join(cursor, ".git"))) break;
        const parent = dirname(cursor);
        if (parent === cursor) break;
        cursor = parent;
      }
    }

    const userHome = resolveUserHome(opts.host);
    if (userHome) {
      await scanRoot(join(userHome, ".agents", "skills"), "user", 3);
    }
    const ambientHome = resolveAmbientCodexHome(opts.host);
    const homes = [opts.accountCodexHome, ambientHome].filter((h): h is string => Boolean(h));
    for (const home of homes) {
      await scanRoot(join(home, "skills"), "user", 3);
      await scanRoot(join(home, "plugins", "cache"), "user", 5);
    }

    const deduped = dedupeCodexSkills(raw);
    localSkillsCache.set(cacheKey, {
      skills: deduped,
      includesPluginCache: true,
      updatedAt: Date.now(),
    });
    return [...deduped];
  })().finally(() => {
    if (inflightLocalScans.get(cacheKey) === scan) {
      inflightLocalScans.delete(cacheKey);
    }
  });

  inflightLocalScans.set(cacheKey, scan);
  return scan;
}

/** Spec-aligned aliases for non-blocking local skill cache access & background refresh. */
export const getCachedLocalSkills = getCachedLocalCodexSkills;
export const refreshLocalSkillsAsync = scanLocalCodexSkillsAsync;

/** Clears the local skills cache (for unit tests). */
export function clearLocalCodexSkillsCacheForTest(): void {
  localSkillsCache.clear();
  inflightLocalScans.clear();
}

/**
 * Fast synchronous compatibility scan of Codex skill directories so the `/` popup
 * shows repo and user skills immediately before `app-server` connects.
 * By default skips deep `plugins/cache` traversal to avoid blocking the main loop
 * (pass `includePluginCache: true` or use `scanLocalCodexSkillsAsync` for full scans).
 */
export function scanLocalCodexSkills(opts: ScanLocalCodexSkillsOptions): CodexSkillEntry[] {
  if (opts.host.hostInfo?.isRemote) return [];
  const raw: CodexSkillEntry[] = [];
  const seenPaths = new Set<string>();
  const scannedRoots = new Set<string>();

  const scanRoot = (rootDir: string, scope: string, maxDepth: number) => {
    const abs = resolve(rootDir);
    const key = process.platform === "win32" ? abs.toLowerCase() : abs;
    if (scannedRoots.has(key)) return;
    scannedRoots.add(key);
    try {
      if (!existsSync(abs) || !statSync(abs).isDirectory()) return;
    } catch {
      return;
    }
    walkSkillDir(abs, scope, maxDepth, raw, seenPaths);
  };

  // Repo-scoped skills (walk up from cwd to git root, max 6 levels).
  if (opts.cwd) {
    let cursor = resolve(opts.cwd);
    for (let depth = 0; depth < 6; depth++) {
      scanRoot(join(cursor, ".agents", "skills"), "repo", 3);
      scanRoot(join(cursor, ".codex", "skills"), "repo", 3);
      if (existsSync(join(cursor, ".git"))) break;
      const parent = dirname(cursor);
      if (parent === cursor) break;
      cursor = parent;
    }
  }

  // User-scoped skills.
  const userHome = resolveUserHome(opts.host);
  if (userHome) {
    scanRoot(join(userHome, ".agents", "skills"), "user", 3);
  }
  const ambientHome = resolveAmbientCodexHome(opts.host);
  const homes = [opts.accountCodexHome, ambientHome].filter((h): h is string => Boolean(h));
  for (const home of homes) {
    scanRoot(join(home, "skills"), "user", 3);
    if (opts.includePluginCache === true) {
      scanRoot(join(home, "plugins", "cache"), "user", 5);
    }
  }

  const deduped = dedupeCodexSkills(raw);
  const cacheKey = buildLocalSkillsCacheKey(opts);
  const existing = localSkillsCache.get(cacheKey);
  if (!existing || !existing.includesPluginCache || opts.includePluginCache === true) {
    localSkillsCache.set(cacheKey, {
      skills: deduped,
      includesPluginCache: opts.includePluginCache === true,
      updatedAt: Date.now(),
    });
  }
  return deduped;
}

export function normalizeSkillPathKey(filePath: string): string {
  const abs = resolve(filePath);
  return process.platform === "win32" ? abs.toLowerCase() : abs;
}

export function dedupeCodexSkills(skills: readonly CodexSkillEntry[]): CodexSkillEntry[] {
  const seenNames = new Set<string>();
  const seenPaths = new Set<string>();
  const out: CodexSkillEntry[] = [];
  for (const skill of skills) {
    const nameKey = skill.name.trim().toLowerCase();
    const pathKey = skill.path ? normalizeSkillPathKey(skill.path) : "";
    if (!nameKey || seenNames.has(nameKey) || (pathKey && seenPaths.has(pathKey))) continue;
    seenNames.add(nameKey);
    if (pathKey) seenPaths.add(pathKey);
    out.push(skill);
  }
  return out;
}

export interface ParsedSkillsList {
  skills: CodexSkillEntry[];
  disabledNames: Set<string>;
  disabledPaths: Set<string>;
}

export function parseSkillsListDetails(raw: unknown): ParsedSkillsList {
  const root = asRecord(raw);
  const buckets = Array.isArray(root?.data) ? root.data : [];
  const out: CodexSkillEntry[] = [];
  const disabledNames = new Set<string>();
  const disabledPaths = new Set<string>();
  for (const bucket of buckets) {
    const rec = asRecord(bucket);
    const list = Array.isArray(rec?.skills) ? rec.skills : [];
    for (const entry of list) {
      const skill = asRecord(entry);
      if (!skill) continue;
      const name = nonEmptyString(skill.name);
      const path = nonEmptyString(skill.path);
      if (skill.enabled === false) {
        if (name) disabledNames.add(name.toLowerCase());
        if (path) disabledPaths.add(normalizeSkillPathKey(path));
        continue;
      }
      if (!name || !path) continue;
      const iface = asRecord(skill.interface);
      const displayName = nonEmptyString(iface?.displayName);
      const defaultPrompt = nonEmptyString(iface?.defaultPrompt);
      const description = cleanSkillDescription(
        nonEmptyString(iface?.shortDescription) ??
          nonEmptyString(skill.shortDescription) ??
          nonEmptyString(skill.description) ??
          "",
      );
      out.push({
        name,
        description,
        path,
        ...(nonEmptyString(skill.scope) ? { scope: nonEmptyString(skill.scope) } : {}),
        ...(displayName ? { displayName } : {}),
        ...(defaultPrompt ? { defaultPrompt } : {}),
        source: "server",
      });
    }
  }
  return { skills: dedupeCodexSkills(out), disabledNames, disabledPaths };
}

export function parseSkillsListResponse(raw: unknown): CodexSkillEntry[] {
  return parseSkillsListDetails(raw).skills;
}

function shortSkillName(name: string): string {
  const colon = name.indexOf(":");
  return colon >= 0 && colon < name.length - 1 ? name.slice(colon + 1) : name;
}

function formatCodexSkillCommandDescription(skill: CodexSkillEntry): string {
  const desc = skill.description;
  const display = skill.displayName?.trim();
  if (!display) return desc;
  const lowerDisplay = display.toLowerCase();
  const lowerName = skill.name.toLowerCase();
  const lowerShort = shortSkillName(skill.name).toLowerCase();
  if (lowerDisplay === lowerName || lowerDisplay === lowerShort) {
    return desc;
  }
  if (!desc) return display;
  if (desc.toLowerCase().startsWith(lowerDisplay)) return desc;
  return cleanSkillDescription(`${display} — ${desc}`);
}

export function buildSessionCommands(
  builtins: readonly KernelCommand[],
  catalog: ResolvedSkillCatalog,
  brief: ForeignBrief | null,
): KernelCommand[] {
  const commands: KernelCommand[] = [...builtins];
  const seen = new Set(builtins.map((c) => c.name.trim().toLowerCase()));

  for (const skill of catalog.codexSkills) {
    const key = skill.name.trim().toLowerCase();
    if (!key || seen.has(key)) continue;
    seen.add(key);
    commands.push({
      name: skill.name,
      description: formatCodexSkillCommandDescription(skill),
    });
  }

  if (brief && brief.ownPrompt !== true) {
    if (Array.isArray(brief.commands)) {
      for (const cmd of brief.commands) {
        const name = cmd.name.trim();
        const key = name.toLowerCase();
        if (!key || seen.has(key)) continue;
        seen.add(key);
        commands.push({
          name,
          description: cleanSkillDescription(cmd.description),
          ...(cmd.argumentHint?.trim() ? { argumentHint: cmd.argumentHint.trim() } : {}),
        });
      }
    } else if (Array.isArray(brief.skills)) {
      for (const skill of brief.skills) {
        const name = skill.name.trim();
        const key = name.toLowerCase();
        if (!key || seen.has(key)) continue;
        seen.add(key);
        commands.push({
          name,
          description: cleanSkillDescription(skill.description),
        });
      }
    }
  }

  return commands;
}

export function commandsSignature(commands: readonly KernelCommand[]): string {
  return JSON.stringify(
    commands.map((c) => [c.name, c.description ?? "", c.argumentHint ?? "", c.icon ?? ""]),
  );
}

function buildLookupEntries(
  catalog: ResolvedSkillCatalog,
  builtinNames: ReadonlySet<string>,
): Array<{ alias: string; aliasLower: string; target: ResolvedSkillTarget; exact: boolean }> {
  const exactEntries: Array<{
    alias: string;
    aliasLower: string;
    target: ResolvedSkillTarget;
    exact: boolean;
  }> = [];
  const exactNames = new Set<string>();

  for (const skill of catalog.codexSkills) {
    const lower = skill.name.trim().toLowerCase();
    if (!lower || builtinNames.has(lower) || exactNames.has(lower)) continue;
    exactNames.add(lower);
    exactEntries.push({
      alias: skill.name.trim(),
      aliasLower: lower,
      target: { kind: "codex", skill },
      exact: true,
    });
  }
  for (const command of catalog.briefCommands) {
    const lower = command.name.trim().toLowerCase();
    if (!lower || builtinNames.has(lower) || exactNames.has(lower)) continue;
    exactNames.add(lower);
    exactEntries.push({
      alias: command.name.trim(),
      aliasLower: lower,
      target: { kind: "briefCommand", command },
      exact: true,
    });
  }
  for (const skill of catalog.briefSkills) {
    const lower = skill.name.trim().toLowerCase();
    if (!lower || builtinNames.has(lower) || exactNames.has(lower)) continue;
    exactNames.add(lower);
    exactEntries.push({
      alias: skill.name.trim(),
      aliasLower: lower,
      target: { kind: "briefSkill", skill },
      exact: true,
    });
  }

  // Secondary unambiguous aliases: short name after `:` and displayName.
  const aliasCounts = new Map<string, number>();
  const secondaryCandidates: Array<{ alias: string; aliasLower: string; target: ResolvedSkillTarget }> =
    [];
  for (const skill of catalog.codexSkills) {
    const target: ResolvedSkillTarget = { kind: "codex", skill };
    const short = shortSkillName(skill.name).trim();
    if (short && short.toLowerCase() !== skill.name.trim().toLowerCase()) {
      const lower = short.toLowerCase();
      if (!exactNames.has(lower) && !builtinNames.has(lower)) {
        aliasCounts.set(lower, (aliasCounts.get(lower) ?? 0) + 1);
        secondaryCandidates.push({ alias: short, aliasLower: lower, target });
      }
    }
    const display = skill.displayName?.trim();
    if (display && display.toLowerCase() !== skill.name.trim().toLowerCase()) {
      const lower = display.toLowerCase();
      if (!exactNames.has(lower) && !builtinNames.has(lower)) {
        aliasCounts.set(lower, (aliasCounts.get(lower) ?? 0) + 1);
        secondaryCandidates.push({ alias: display, aliasLower: lower, target });
      }
    }
  }

  const secondaryEntries = secondaryCandidates
    .filter((c) => aliasCounts.get(c.aliasLower) === 1)
    .map((c) => ({ ...c, exact: false }));

  // Longest alias first so multi-word names like `CAASM 升级包` match cleanly.
  return [...exactEntries, ...secondaryEntries].sort(
    (a, b) => Number(b.exact) - Number(a.exact) || b.alias.length - a.alias.length,
  );
}

function matchSkillPrefix(
  rest: string,
  entries: ReadonlyArray<{ alias: string; aliasLower: string; target: ResolvedSkillTarget }>,
): { target: ResolvedSkillTarget; args: string } | null {
  const trimmed = rest.trimStart();
  if (!trimmed) return null;
  const lower = trimmed.toLowerCase();
  for (const entry of entries) {
    if (!lower.startsWith(entry.aliasLower)) continue;
    const after = trimmed.slice(entry.alias.length);
    if (after.length === 0 || /^\s/.test(after)) {
      return { target: entry.target, args: after.trim() };
    }
  }
  return null;
}

/**
 * Resolves `/skill`, `/skills`, `/skill <name> [args]`, or `/<skill-or-command> [args]`.
 * Builtin commands (other than `skill`/`skills`) are never matched here.
 */
export function resolveSlashSkillInvocation(
  text: string,
  catalog: ResolvedSkillCatalog,
  builtinNames: ReadonlySet<string>,
): ParsedSlashInvocation | null {
  const trimmed = text.trim();
  if (!trimmed.startsWith("/")) return null;
  const afterSlash = trimmed.slice(1);
  if (!afterSlash) return null;

  // Explicit `/skill` or `/skills` helper command.
  const explicit = /^(?:skills?)(?:\s+([\s\S]*))?$/i.exec(afterSlash);
  if (explicit) {
    const rest = (explicit[1] ?? "").trim();
    if (!rest) return { kind: "listSkills" };
    const entries = buildLookupEntries(catalog, new Set());
    const matched = matchSkillPrefix(rest.replace(/^[$\/]/, ""), entries);
    if (matched) return { kind: "invoke", ...matched };
    const requestedName = rest.split(/\s+/, 1)[0] ?? rest;
    return { kind: "unknownSkill", name: requestedName };
  }

  // Never shadow builtins like /goal, /review, /compact, /init, /diff, /new.
  const firstToken = afterSlash.split(/\s+/, 1)[0] ?? "";
  if (builtinNames.has(firstToken.toLowerCase())) return null;
  // Never confuse a Unix file path like `/Users/foo/bar.ts` with a slash command.
  if (firstToken.includes("/")) return null;

  const entries = buildLookupEntries(catalog, builtinNames);
  const matched = matchSkillPrefix(afterSlash, entries);
  return matched ? { kind: "invoke", ...matched } : null;
}

/**
 * Finds inline `$skillName` mentions (Codex CLI syntax) in a regular prompt and
 * returns matching Codex native skills to attach as `{ type: "skill", name, path }`.
 */
export function findDollarSkillMentions(
  text: string,
  codexSkills: readonly CodexSkillEntry[],
): CodexSkillEntry[] {
  if (!text.includes("$") || codexSkills.length === 0) return [];
  const exactMap = new Map<string, CodexSkillEntry>();
  const shortCounts = new Map<string, number>();
  const shortMap = new Map<string, CodexSkillEntry>();

  for (const skill of codexSkills) {
    exactMap.set(skill.name.toLowerCase(), skill);
    const short = shortSkillName(skill.name).toLowerCase();
    if (short && short !== skill.name.toLowerCase()) {
      shortCounts.set(short, (shortCounts.get(short) ?? 0) + 1);
      shortMap.set(short, skill);
    }
  }

  const found: CodexSkillEntry[] = [];
  const seenPaths = new Set<string>();
  const pattern = /(?:^|[\s([{"'`])\$([^\s,.;:!?()[\]{}"'`]+)/g;
  for (const match of text.matchAll(pattern)) {
    const token = match[1]?.trim();
    if (!token) continue;
    const lower = token.toLowerCase();
    const skill =
      exactMap.get(lower) ?? (shortCounts.get(lower) === 1 ? shortMap.get(lower) : undefined);
    if (!skill || seenPaths.has(skill.path)) continue;
    seenPaths.add(skill.path);
    found.push(skill);
  }
  return found;
}

export function splitSlashArguments(text: string): string[] {
  const out: string[] = [];
  const pattern = /"([^"]*)"|'([^']*)'|(\S+)/g;
  for (const match of text.matchAll(pattern)) {
    out.push(match[1] ?? match[2] ?? match[3]!);
  }
  return out;
}

export function expandBriefCommand(
  command: ForeignBriefCommand,
  args: string,
  sessionId = "",
  allowLocalRead = true,
): string {
  const trimmedArgs = args.trim();
  const baseDir = dirname(command.path);
  let raw: string | null = null;
  try {
    raw = allowLocalRead ? readFileSync(command.path, "utf8") : null;
  } catch {
    raw = null;
  }
  if (raw === null) {
    return trimmedArgs.length > 0
      ? `Follow the instructions in ${command.path} for /${command.name}.\n\nARGUMENTS: ${trimmedArgs}`
      : `Follow the instructions in ${command.path} for /${command.name}.`;
  }
  let body = stripFrontmatter(raw.replace(/^\uFEFF/, ""));
  const words = splitSlashArguments(trimmedArgs);
  // Single-pass replacement prevents literal "$1" / "$ARGUMENTS" inside user
  // arguments from being interpreted as placeholders again.
  let usedArgs = false;
  body = body.replace(
    /\$\{CLAUDE_(PLUGIN_ROOT|SKILL_DIR|SESSION_ID)\}|\$ARGUMENTS(?:\[(\d+)\])?|\$(\d+)/g,
    (token, field: string | undefined, index: string | undefined, ordinal: string | undefined) => {
      if (field === "PLUGIN_ROOT") return command.pluginRoot ?? token;
      if (field === "SKILL_DIR") return baseDir;
      if (field === "SESSION_ID") return sessionId;
      usedArgs = true;
      if (index !== undefined) return words[Number.parseInt(index, 10)] ?? "";
      if (ordinal !== undefined) return words[Number.parseInt(ordinal, 10) - 1] ?? "";
      return trimmedArgs;
    },
  );
  if (!usedArgs && trimmedArgs.length > 0) {
    body = `${body}\n\nARGUMENTS: ${trimmedArgs}`;
  }
  return command.isSkill !== false
    ? `Base directory for this skill: ${baseDir}\n\n${body}`
    : body;
}

export function expandBriefSkill(skill: ForeignBriefSkill, args: string): string {
  const trimmedArgs = args.trim();
  const baseDir = skill.path ? dirname(skill.path) : undefined;
  let body = stripFrontmatter(skill.text);
  if (baseDir) {
    body = `Base directory for this skill: ${baseDir}\n\n${body}`;
  }
  return trimmedArgs.length > 0 ? `${body}\n\nARGUMENTS: ${trimmedArgs}` : body;
}

/** Inline fallback for older Codex CLIs that reject `{ type: "skill" }` UserInput. */
export function expandCodexSkillInline(
  skill: CodexSkillEntry,
  args: string,
  allowLocalRead = true,
): string {
  const trimmedArgs = args.trim();
  const baseDir = dirname(skill.path);
  let raw: string | null = null;
  try {
    raw = allowLocalRead ? readFileSync(skill.path, "utf8") : null;
  } catch {
    raw = null;
  }
  if (raw === null) {
    const prompt = trimmedArgs || skill.defaultPrompt || `Use $${skill.name}.`;
    return `Follow the instructions in ${skill.path} for skill ${skill.name}.\n\n${prompt}`;
  }
  const body = stripFrontmatter(raw);
  const header = `Base directory for this skill: ${baseDir}\n\n${body}`;
  if (trimmedArgs) return `${header}\n\nUSER REQUEST:\n${trimmedArgs}`;
  if (skill.defaultPrompt) return `${header}\n\nUSER REQUEST:\n${skill.defaultPrompt}`;
  return header;
}

export function formatSkillsListNotice(catalog: ResolvedSkillCatalog): string {
  const lines: string[] = [];
  const seen = new Set<string>();
  const push = (name: string, description: string) => {
    const key = name.trim().toLowerCase();
    if (!key || seen.has(key)) return;
    seen.add(key);
    lines.push(description ? `/${name} — ${description}` : `/${name}`);
  };
  for (const skill of catalog.codexSkills) {
    push(skill.name, formatCodexSkillCommandDescription(skill));
  }
  for (const cmd of catalog.briefCommands) {
    push(cmd.name, cleanSkillDescription(cmd.description));
  }
  for (const skill of catalog.briefSkills) {
    push(skill.name, cleanSkillDescription(skill.description));
  }
  if (lines.length === 0) return "No skills available in this workspace.";
  return `Available skills (${lines.length}):\n${lines.join("\n")}`;
}
