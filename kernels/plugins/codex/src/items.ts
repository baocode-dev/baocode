import { parseUnifiedDiff } from "@baocode/kernel-sdk";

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

export function visibleMessage(item: Record<string, unknown> | undefined): string | undefined {
  if (item?.type !== "agentMessage") return;
  const moderation = item.moderation as { display?: { mode?: string } } | null;
  const mode = moderation?.display?.mode;
  if (mode === "hide" || mode === "block") return;
  return typeof item.text === "string" && item.text.trim() ? item.text : undefined;
}
