import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import {
  formatForeignBriefBody,
  type ForeignBrief,
  type KernelHostContext,
} from "@baocode/kernel-sdk";
import type { CodexClient } from "./client.ts";
import { collectHostSecrets, redactDiagnostics } from "./connection.ts";
import { normalizeComparePath } from "./shared_contracts.ts";
import { isUnsupportedRpcMethodError, nonEmptyCodexString } from "./tokens.ts";

export interface ProjectRuleSection {
  file: string;
  section: string;
}

export interface ResolvedThreadRules {
  body: string | null;
  ownPrompt: boolean;
  projectRules: ProjectRuleSection[];
}

export interface PendingRuleSync {
  body: string;
  missing: string;
  update: string;
  resumed: boolean;
  digest: string;
  cache?: string;
}

export interface RuleFingerprintMeta {
  digest: string;
  cache?: string;
}

export function ruleFingerprintPath(
  pluginDataDir: string | undefined,
  threadId: string | undefined,
): string | undefined {
  if (!pluginDataDir || !threadId || !/^[\w-]+$/.test(threadId)) return undefined;
  return join(pluginDataDir, "rules", threadId);
}

export function deleteRuleFingerprint(
  pluginDataDir: string | undefined,
  threadId: string | undefined,
): void {
  const filePath = ruleFingerprintPath(pluginDataDir, threadId);
  if (!filePath) return;
  try {
    if (existsSync(filePath)) rmSync(filePath, { force: true });
  } catch {
    // Ignore cleanup errors for stale rule fingerprints.
  }
}

export function writeRuleFingerprint(
  host: KernelHostContext,
  meta: RuleFingerprintMeta | null | undefined,
): void {
  if (!meta?.cache) return;
  try {
    mkdirSync(dirname(meta.cache), { recursive: true });
    writeFileSync(meta.cache, meta.digest, "utf8");
  } catch {
    host.log?.("warn", "Could not save the BaoCode rules fingerprint");
  }
}

/**
 * Separates workspace `CLAUDE.md` / `AGENTS.md` rule sections from the brief body
 * so Codex does not receive duplicate ~12KB instructions when it already loaded
 * them natively via `instructionSources`.
 */
export function resolveThreadRules(
  brief: ForeignBrief | null,
  cwd: string | undefined,
  isRemote: boolean,
): ResolvedThreadRules {
  const body = formatForeignBriefBody(brief);
  const ownPrompt = brief?.ownPrompt === true;
  if (!body || ownPrompt || !cwd || isRemote) {
    return { body, ownPrompt, projectRules: [] };
  }

  const cwdNorm = normalizeComparePath(cwd);
  const targetFiles = new Map<string, string>();
  for (const fileName of ["CLAUDE.md", "AGENTS.md"]) {
    const candidate = join(cwd, fileName);
    targetFiles.set(normalizeComparePath(candidate), candidate);
  }

  let remaining = body.replaceAll("\r\n", "\n");
  const projectRules: ProjectRuleSection[] = [];
  const matchedNormPaths = new Set<string>();

  // First match sections produced by `brief.files` (supports any type label or none).
  if (Array.isArray(brief?.files)) {
    for (const fileEntry of brief.files) {
      const filePath = nonEmptyCodexString(fileEntry?.path);
      const fileText =
        typeof fileEntry?.text === "string" ? fileEntry.text.replaceAll("\r\n", "\n").trim() : "";
      if (!filePath || !fileText) continue;
      const normPath = normalizeComparePath(filePath);
      if (!targetFiles.has(normPath) || matchedNormPaths.has(normPath)) continue;
      const headerCandidates = [
        fileEntry.type ? `## ${filePath} (${fileEntry.type})\n\n` : "",
        `## ${filePath} (the project's, kept in its repository)\n\n`,
        `## ${filePath}\n\n`,
      ].filter(Boolean);
      for (const header of headerCandidates) {
        const section = header + fileText;
        if (remaining.endsWith(section) || remaining.includes(section + "\n\n")) {
          remaining = remaining
            .replace(section + "\n\n", "")
            .replace("\n\n" + section, "")
            .replace(section, "")
            .trim();
          projectRules.push({ file: filePath, section });
          matchedNormPaths.add(normPath);
          break;
        }
      }
    }
  }

  // Also match pre-formatted project rule sections directly from disk for CLAUDE.md / AGENTS.md.
  for (const [normPath, filePath] of targetFiles) {
    if (matchedNormPaths.has(normPath)) continue;
    if (normalizeComparePath(dirname(filePath)) !== cwdNorm) continue;
    const headerCandidates = [
      `## ${filePath} (the project's, kept in its repository)\n\n`,
      `## ${filePath}\n\n`,
    ];
    for (const header of headerCandidates) {
      if (!remaining.includes(header)) continue;
      try {
        const doc = readFileSync(filePath, "utf8").replaceAll("\r\n", "\n").trim();
        const section = header + doc;
        if (doc && (remaining.endsWith(section) || remaining.includes(section + "\n\n"))) {
          remaining = remaining
            .replace(section + "\n\n", "")
            .replace("\n\n" + section, "")
            .replace(section, "")
            .trim();
          projectRules.push({ file: filePath, section });
          matchedNormPaths.add(normPath);
          break;
        }
      } catch {
        // Ignore unreadable files on disk.
      }
    }
  }

  return {
    body: remaining || null,
    ownPrompt,
    projectRules,
  };
}

export function buildPendingRuleSync(opts: {
  sources: readonly string[] | null | undefined;
  rules: ResolvedThreadRules;
  resumed: boolean;
  persist: boolean;
  pluginDataDir: string | undefined;
  threadId: string | null;
}): PendingRuleSync | undefined {
  const loadedSources = new Set(
    (Array.isArray(opts.sources) ? opts.sources : [])
      .map((src) => normalizeComparePath(src))
      .filter(Boolean),
  );
  const missingSections = opts.rules.projectRules
    .filter((entry) => !loadedSources.has(normalizeComparePath(entry.file)))
    .map((entry) => entry.section);
  const missing = missingSections.join("\n\n");
  const body = [!opts.rules.ownPrompt && opts.rules.body, missing].filter(Boolean).join("\n\n");
  const update = opts.resumed ? body : missing;
  if (!body) return undefined;
  const digest = createHash("sha256").update(body).digest("hex");
  const cache = opts.persist
    ? ruleFingerprintPath(opts.pluginDataDir, opts.threadId ?? undefined)
    : undefined;
  return { body, missing, update, resumed: opts.resumed, digest, cache };
}

export interface SyncThreadRulesResult {
  status: "synced" | "fallback";
  unsupportedInjectItems?: boolean;
  fallbackText?: string;
  fallbackMeta?: RuleFingerprintMeta;
}

export async function syncThreadRulesWithFallback(opts: {
  client: CodexClient;
  threadId: string;
  pending: PendingRuleSync;
  serverRejectsInjectItems: boolean;
  host: KernelHostContext;
}): Promise<SyncThreadRulesResult> {
  const { client, threadId, pending, host } = opts;
  const { update, resumed, digest, cache } = pending;
  let previous: string | undefined;
  if (resumed && cache && existsSync(cache)) {
    try {
      previous = readFileSync(cache, "utf8").trim();
    } catch {
      // Ignore unreadable cache.
    }
  }

  if (update && previous !== digest) {
    const text = resumed
      ? "Updated BaoCode rules (supersede earlier BaoCode rules for this session).\n\n" + update
      : update;
    if (opts.serverRejectsInjectItems) {
      return {
        status: "fallback",
        fallbackText: text,
        fallbackMeta: { digest, cache },
      };
    }
    try {
      await client.request("thread/inject_items", {
        threadId,
        items: [{ type: "message", role: "developer", content: [{ type: "input_text", text }] }],
      });
    } catch (err) {
      // Do NOT write fingerprint or discard rules on failure; preserve full rules until
      // turn/start or review/start succeeds.
      host.log?.("warn", "Codex thread/inject_items failed; falling back to turn prompt", {
        error: redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(host),
        ),
      });
      return {
        status: "fallback",
        unsupportedInjectItems: isUnsupportedRpcMethodError(err),
        fallbackText: text,
        fallbackMeta: { digest, cache },
      };
    }
  }

  if (cache && previous !== digest) {
    writeRuleFingerprint(host, { digest, cache });
  }
  return { status: "synced" };
}
