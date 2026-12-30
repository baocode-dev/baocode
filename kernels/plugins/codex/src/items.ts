import { parseUnifiedDiff } from "@baocode/kernel-sdk";

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function nonEmptyText(value: unknown): string | undefined {
  return typeof value === "string" && value.trim().length > 0 ? value : undefined;
}

export type ExtractedAgentMessageDisplay =
  | { mode: "show"; text?: string }
  | { mode: "hide"; replacementKind?: string; noticeText: string }
  | {
      mode: "block";
      reasonKind?: string;
      protectionType?: string;
      trustedAccess?: boolean;
      noticeText: string;
    };

export function fileDiff(diff: string, kind?: string) {
  // Codex sends the raw file contents for a creation or deletion.
  const raw =
    (kind === "add" || kind === "delete") &&
    !diff.startsWith("@@") &&
    !diff.startsWith("diff --git ");
  const source =
    raw && diff
      ? diff
          .replace(/\r?\n$/, "")
          .split(/\r?\n/)
          .map((line) => (kind === "add" ? "+" : "-") + line)
          .join("\n")
      : diff;
  return parseUnifiedDiff(raw ? "@@ -1 +1 @@\n" + source : source);
}

/**
 * Parses `AgentMessageModeration.display` (`show` / `hide` / `block`).
 * Never returns the original hidden or blocked text when `mode` is `hide` or `block`.
 */
export function extractAgentMessageDisplay(
  item: Record<string, unknown> | undefined,
): ExtractedAgentMessageDisplay | undefined {
  if (item?.type !== "agentMessage") return undefined;
  const moderation = asRecord(item.moderation);
  const display = asRecord(moderation?.display);
  const mode = typeof display?.mode === "string" ? display.mode : undefined;

  if (mode === "hide") {
    const replacement = asRecord(display?.replacement);
    const replacementKind = nonEmptyText(replacement?.kind);
    const noticeText =
      replacementKind === "wellbeingPromptHelpline"
        ? "This response was replaced with wellbeing support guidance."
        : "This response was hidden by moderation.";
    return {
      mode: "hide",
      ...(replacementKind ? { replacementKind } : {}),
      noticeText,
    };
  }

  if (mode === "block") {
    const reason = asRecord(display?.reason);
    const reasonKind = nonEmptyText(reason?.kind);
    const protectionType = nonEmptyText(reason?.protectionType);
    const trustedAccess =
      typeof reason?.trustedAccess === "boolean" ? reason.trustedAccess : undefined;
    let noticeText = "This response was blocked by moderation.";
    if (reasonKind === "cyber") {
      noticeText =
        trustedAccess === true
          ? "This response was blocked by cybersecurity policy (trusted access required)."
          : "This response was blocked by cybersecurity policy.";
    } else if (reasonKind === "protection") {
      noticeText = protectionType
        ? `This response was blocked by safety policy (${protectionType}).`
        : "This response was blocked by safety policy.";
    }
    return {
      mode: "block",
      ...(reasonKind ? { reasonKind } : {}),
      ...(protectionType ? { protectionType } : {}),
      ...(trustedAccess !== undefined ? { trustedAccess } : {}),
      noticeText,
    };
  }

  const text = nonEmptyText(item.text);
  return {
    mode: "show",
    ...(text !== undefined ? { text } : {}),
  };
}

export function visibleMessage(item: Record<string, unknown> | undefined): string | undefined {
  const extracted = extractAgentMessageDisplay(item);
  if (!extracted || extracted.mode !== "show") return undefined;
  return extracted.text;
}
