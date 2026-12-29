import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import type { KernelHostContext, RpcId } from "@baocode/kernel-sdk";
import type { CodexAccountStore } from "./accounts.ts";
import type { CodexClient } from "./client.ts";
import { parseCodexAuthFile } from "./connection.ts";
import { extractTranscriptFromChain, formatGoalTranscript } from "./goal.ts";
import type { CodexSessionStateStore } from "./shared_contracts.ts";
import { asCodexRecord, nonEmptyCodexString } from "./tokens.ts";

export function isFullHandoffNote(note: string): boolean {
  return (
    note.includes("<system-reminder>") &&
    note.includes("This conversation began with another model before you joined it.")
  );
}

export function isStaleIncrementalHandoffNote(note: string): boolean {
  return (
    note.includes("<system-reminder>") &&
    (note.includes("This conversation went on with another model since you last took part in it.") ||
      note.includes("The conversation so far (prior turns moved from another Codex account):"))
  );
}

export function dedupeChainByLeaf(
  chain: readonly Record<string, unknown>[],
): Record<string, unknown>[] {
  const seenUuids = new Set<string>();
  const out: Record<string, unknown>[] = [];
  for (const entry of chain) {
    const uuid = nonEmptyCodexString(entry.uuid ?? entry.id);
    if (uuid) {
      if (seenUuids.has(uuid)) continue;
      seenUuids.add(uuid);
    }
    out.push(entry);
  }
  return out;
}

export async function buildFailoverHandoffText(opts: {
  host: KernelHostContext;
  instanceId: string;
  goalTranscript: readonly string[];
  midTurnProgress: boolean;
  progressSummary: readonly string[];
  currentUserText: string;
}): Promise<string | null> {
  let entries: string[] = [];
  const reader = opts.host.readStoreChain;
  if (typeof reader === "function") {
    try {
      const snapshot = await reader.call(opts.host, opts.instanceId);
      const rawChain = Array.isArray(snapshot?.chain) ? snapshot.chain : [];
      if (rawChain.length > 0) {
        entries = extractTranscriptFromChain(dedupeChainByLeaf(rawChain));
      }
    } catch {
      // Fall back to in-memory transcript.
    }
  }
  if (entries.length === 0 && opts.goalTranscript.length > 0) {
    entries = [...opts.goalTranscript];
  }
  const trimmedUser = opts.currentUserText.trim().slice(0, 4000);
  if (!opts.midTurnProgress && trimmedUser && entries.length > 0) {
    const last = entries[entries.length - 1]!;
    if (last === `User:\n${trimmedUser}`) {
      entries.pop();
    }
  }
  const parts: string[] = [];
  if (entries.length > 0) {
    parts.push(
      "The conversation so far (prior turns moved from another Codex account):\n\n" +
        formatGoalTranscript(entries),
    );
  }
  if (opts.midTurnProgress) {
    const summary =
      opts.progressSummary.length > 0
        ? `\nActions recorded before the switch:\n${opts.progressSummary
            .slice(-20)
            .map((s) => `- ${s}`)
            .join("\n")}\n`
        : "";
    parts.push(
      "The previous account hit its quota limit mid-turn after the progress recorded above." +
        summary +
        " Continue seamlessly from where it stopped to complete the user's request. Do not repeat completed actions; re-run any action marked as interrupted/failed (not completed) if it is still needed. Do not mention the account switch.",
    );
  }
  if (parts.length === 0) return null;
  return `<system-reminder>\n${parts.join("\n\n")}\n</system-reminder>`;
}

export function handleChatgptAuthTokenRefreshRequest(opts: {
  client: CodexClient;
  id: RpcId;
  params: Record<string, unknown>;
  isApiKeyMode: boolean;
  activeCodexHome: string | undefined;
  accountStore: CodexAccountStore | null;
  currentAccountId: string | undefined;
}): void {
  const { client, id, params, isApiKeyMode, activeCodexHome, accountStore, currentAccountId } =
    opts;
  if (isApiKeyMode) {
    client.respondError(id, -32601, "ChatGPT OAuth token refresh is disabled in API Key mode");
    return;
  }
  if (!activeCodexHome) {
    client.respondError(id, -32601, "No OAuth Codex home is active for this session");
    return;
  }
  if (accountStore && currentAccountId) {
    const slot = accountStore.find(currentAccountId);
    if (!slot || !slot.enabled || slot.status === "signedOut") {
      client.respondError(id, -32602, "Active OAuth account is disabled or signed out");
      return;
    }
  }
  const authPath = join(activeCodexHome, "auth.json");
  if (!existsSync(authPath)) {
    client.respondError(id, -32601, "No OAuth credentials available for refresh");
    return;
  }
  try {
    const raw = JSON.parse(readFileSync(authPath, "utf8")) as Record<string, unknown>;
    const tokens = asCodexRecord(raw.tokens);
    const accessToken = nonEmptyCodexString(tokens?.access_token);
    const chatgptAccountId = nonEmptyCodexString(tokens?.account_id);
    const previousAccountId = nonEmptyCodexString(params.previousAccountId);
    if (previousAccountId && chatgptAccountId && previousAccountId !== chatgptAccountId) {
      client.respondError(
        id,
        -32602,
        "Requested OAuth account does not match the active session account",
      );
      return;
    }
    if (!accessToken || !chatgptAccountId) {
      client.respondError(id, -32601, "Active OAuth slot has no refreshable ChatGPT tokens");
      return;
    }
    const parsed = parseCodexAuthFile(authPath);
    client.respond(id, {
      accessToken,
      chatgptAccountId,
      chatgptPlanType: parsed?.plan ?? null,
    });
  } catch {
    client.respondError(id, -32601, "Failed to read active OAuth credentials");
  }
}

export interface ResumeOwnershipResult {
  resumeId: string | undefined;
  crossAccountOwner?: string;
}

/**
 * Validates that a thread being resumed belongs to the active auth/gateway
 * fingerprint and OAuth account. Fail-closed in API Key mode (unknown/evicted
 * threads never resume); rejects cross-gateway and cross-account resumes.
 */
export function checkResumeThreadOwnership(opts: {
  resumeId: string | undefined;
  isApiKey: boolean;
  openConnAuthFp: string;
  sessionAuthFingerprint: string;
  currentAccountId: string | undefined;
  stateStore: CodexSessionStateStore | null;
  host: KernelHostContext;
}): ResumeOwnershipResult {
  let { resumeId } = opts;
  if (!resumeId) return { resumeId: undefined };

  const storedAuthFp = opts.stateStore?.getThreadAuthFingerprint(resumeId);
  if (opts.isApiKey) {
    if (
      !storedAuthFp ||
      storedAuthFp !== opts.openConnAuthFp ||
      opts.sessionAuthFingerprint !== opts.openConnAuthFp
    ) {
      opts.host.log?.(
        "warn",
        "Refusing Codex thread/resume in API Key mode (missing or mismatched auth fingerprint); starting fresh thread",
        { threadId: resumeId },
      );
      return { resumeId: undefined };
    }
  } else if (storedAuthFp && storedAuthFp !== opts.openConnAuthFp) {
    opts.host.log?.(
      "warn",
      "Refusing Codex thread/resume on mismatched auth/gateway fingerprint; starting fresh thread",
      { threadId: resumeId },
    );
    return { resumeId: undefined };
  }

  if (!opts.isApiKey && opts.currentAccountId) {
    const ownerAccount = opts.stateStore?.getThreadAccount(resumeId);
    if (ownerAccount && ownerAccount !== opts.currentAccountId) {
      opts.host.log?.(
        "warn",
        "Refusing Codex thread/resume on mismatched account; starting fresh thread with handoff",
        { threadId: resumeId, ownerAccount, activeAccount: opts.currentAccountId },
      );
      return { resumeId: undefined, crossAccountOwner: ownerAccount };
    }
  }

  return { resumeId };
}
