export const MAX_GOAL_CHECKS = 100;
export const GOAL_CHECK_TIMEOUT_MS = 90_000;
export const MAX_GOAL_TRANSCRIPT_CHARS = 40_000;
const MAX_STORED_TRANSCRIPT_CHARS = 80_000;

export const GOAL_CHECK_SYSTEM =
  "You check whether a coding agent has met the goal its user set, from " +
  'the conversation. Answer with a JSON object only: {"ok": true, ' +
  '"reason": "the evidence"} when the goal is met, or {"ok": false, ' +
  '"reason": "what is still missing"} when it is not. Be strict: the goal ' +
  "is met only when the conversation shows it plainly.";

export function buildGoalInstruction(condition: string): string {
  return (
    "<system-reminder>\n" +
    "The user set a goal for this session. Go on working until this holds:\n\n" +
    `${condition}\n\n` +
    "When you think it holds, end your turn with a short account of what shows it. " +
    "Each time you stop it is checked; if it does not hold yet, you are told why, and you go on.\n" +
    "</system-reminder>"
  );
}

export function buildGoalInitialPrompt(condition: string): string {
  return `The user set this goal for the session; work toward it now:\n\n${condition}`;
}

export function buildGoalContinuationPrompt(condition: string, reason: string): string {
  return (
    `The session goal is not met yet: ${reason}\n\n` +
    `Keep working toward the goal:\n${condition}`
  );
}

export function buildGoalCheckPrompt(condition: string, conversation: string): string {
  return (
    `The goal:\n${condition}\n\n` +
    `The conversation (most recent last):\n\n${conversation}\n\n` +
    "Is the goal met?"
  );
}

export type ParsedGoalCommand =
  | { action: "status" }
  | { action: "clear" }
  | { action: "set"; condition: string };

export function parseGoalCommand(text: string): ParsedGoalCommand | null {
  const match = /^\/goal(?:\s+([\s\S]*))?$/.exec(text.trim());
  if (!match) return null;
  const args = (match[1] ?? "").trim();
  if (!args) return { action: "status" };
  const lower = args.toLowerCase();
  if (lower === "clear" || lower === "off" || lower === "none") {
    return { action: "clear" };
  }
  return { action: "set", condition: args };
}

export interface GoalStatusRecord {
  condition: string;
  met: boolean;
  sentinel?: boolean;
  failed?: boolean;
  reason?: string;
  iterations?: number;
  durationMs?: number;
  tokens?: number;
}

export interface ActiveGoalState {
  condition: string;
  setAt: number;
  checks: number;
  tokensAtStart: number;
}

export interface GoalVerdict {
  ok: boolean;
  reason: string;
}

export interface GoalTokenCounts {
  totalTokens?: number;
  inputTokens?: number;
  outputTokens?: number;
}

export interface GoalTokenUsageEvent {
  total?: GoalTokenCounts | null;
  last?: GoalTokenCounts | null;
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function nonNegativeFinite(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : undefined;
}

function readTokenTotal(counts: Record<string, unknown> | null): number | undefined {
  if (!counts) return undefined;
  const direct = nonNegativeFinite(counts.totalTokens);
  if (direct !== undefined) return direct;
  const input = nonNegativeFinite(counts.inputTokens);
  const output = nonNegativeFinite(counts.outputTokens);
  if (input === undefined && output === undefined) return undefined;
  return (input ?? 0) + (output ?? 0);
}

/**
 * Computes the incremental token delta from a `thread/tokenUsage/updated` payload.
 * Never double-counts cumulative `tokenUsage.total` snapshots across multiple events.
 */
export function accumulateGoalTokenUsage(
  state: { lastSeenTotal: number | null; accumulated: number },
  tokenUsage: GoalTokenUsageEvent | Record<string, unknown> | null | undefined,
): number {
  const usageRec = asRecord(tokenUsage);
  if (!usageRec) return 0;

  const totalTokens = readTokenTotal(asRecord(usageRec.total));
  const lastTokens = readTokenTotal(asRecord(usageRec.last));

  let delta = 0;
  if (totalTokens !== undefined) {
    if (state.lastSeenTotal === null) {
      delta = totalTokens;
    } else if (totalTokens >= state.lastSeenTotal) {
      delta = totalTokens - state.lastSeenTotal;
    } else {
      // Counter rolled over or restarted on a fresh thread/turn.
      delta = totalTokens;
    }
    state.lastSeenTotal = totalTokens;
  } else if (lastTokens !== undefined) {
    delta = lastTokens;
  }

  if (delta > 0) {
    state.accumulated += delta;
  }
  return delta;
}

/** Tracks cumulative goal-verification tokens without double-counting `tokenUsage.total`. */
export class GoalTokenCounter {
  private readonly state: { lastSeenTotal: number | null; accumulated: number } = {
    lastSeenTotal: null,
    accumulated: 0,
  };

  record(tokenUsage: GoalTokenUsageEvent | Record<string, unknown> | null | undefined): number {
    return accumulateGoalTokenUsage(this.state, tokenUsage);
  }

  /** Resets the per-thread cumulative watermark when starting a new check thread. */
  resetThreadBaseline(): void {
    this.state.lastSeenTotal = null;
  }

  /** Resets both watermark and accumulated count (e.g. on `/new`). */
  resetAll(): void {
    this.state.lastSeenTotal = null;
    this.state.accumulated = 0;
  }

  get total(): number {
    return this.state.accumulated;
  }
}

/** Phases that represent intermediate commentary or partial answers, excluded from final goal verdicts. */
export function isIgnoredGoalMessagePhase(phase: unknown): boolean {
  return phase === "commentary" || phase === "partial_answer";
}

/** Collects goal-check assistant text while filtering out `commentary`, `partial_answer`, and moderated hidden messages. */
export class GoalCheckAnswerCollector {
  private finalText = "";
  private readonly messages = new Map<string, string>();
  private readonly ignoredIds = new Set<string>();

  onItemStarted(item: Record<string, unknown>): void {
    if (item.type !== "agentMessage" || typeof item.id !== "string") return;
    if (isIgnoredGoalMessagePhase(item.phase)) {
      this.ignoredIds.add(item.id);
      this.messages.delete(item.id);
    }
  }

  onDelta(itemId: string, delta: string): void {
    if (!itemId || !delta || this.ignoredIds.has(itemId)) return;
    this.messages.set(itemId, (this.messages.get(itemId) ?? "") + delta);
  }

  onItemCompleted(item: Record<string, unknown>): void {
    if (item.type !== "agentMessage" || typeof item.id !== "string") return;
    if (isIgnoredGoalMessagePhase(item.phase)) {
      this.ignoredIds.add(item.id);
      this.messages.delete(item.id);
      return;
    }
    const moderation = asRecord(item.moderation);
    const display = asRecord(moderation?.display);
    if (display?.mode === "hide" || display?.mode === "block") {
      this.ignoredIds.add(item.id);
      this.messages.delete(item.id);
      return;
    }
    if (typeof item.text === "string" && item.text.trim()) {
      this.messages.set(item.id, item.text);
      if (item.phase === "final_answer") this.finalText = item.text;
    }
  }

  getAnswer(): string {
    return (this.finalText || [...this.messages.values()].join("\n")).trim();
  }
}

export function extractJsonObject(raw: string): Record<string, unknown> | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  const candidates: string[] = [trimmed];
  const fence = trimmed.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fence?.[1]) candidates.unshift(fence[1].trim());

  for (const candidate of candidates) {
    try {
      const parsed = JSON.parse(candidate);
      const rec = asRecord(parsed);
      if (rec) return rec;
    } catch {
      // Try scanning for an embedded JSON object below.
    }
  }

  // Balanced-brace scan for the first valid JSON object in the output.
  for (let start = trimmed.indexOf("{"); start >= 0; start = trimmed.indexOf("{", start + 1)) {
    let depth = 0;
    let inString = false;
    let escaped = false;
    for (let i = start; i < trimmed.length; i++) {
      const ch = trimmed[i];
      if (inString) {
        if (escaped) escaped = false;
        else if (ch === "\\") escaped = true;
        else if (ch === '"') inString = false;
        continue;
      }
      if (ch === '"') inString = true;
      else if (ch === "{") depth++;
      else if (ch === "}") {
        depth--;
        if (depth === 0) {
          try {
            const parsed = JSON.parse(trimmed.slice(start, i + 1));
            const rec = asRecord(parsed);
            if (rec) return rec;
          } catch {
            // Keep scanning.
          }
          break;
        }
      }
    }
  }
  return null;
}

export function parseGoalVerdict(raw: string): GoalVerdict {
  const parsed = extractJsonObject(raw);
  if (parsed) {
    const ok = parsed.ok === true || parsed.met === true;
    const rawReason = typeof parsed.reason === "string" ? parsed.reason.trim() : "";
    const reason = rawReason || (ok ? "The goal is met." : "The goal is not met yet.");
    return { ok, reason };
  }
  const fallback = raw.replace(/\s+/g, " ").trim().slice(0, 300);
  return {
    ok: false,
    reason: fallback || "The goal check did not return a clear verdict.",
  };
}

export function toGoalStatusStoreEntry(record: GoalStatusRecord): Record<string, unknown> {
  const attachment: Record<string, unknown> = {
    type: "goal_status",
    condition: record.condition,
    met: record.met,
  };
  if (record.sentinel) attachment.sentinel = true;
  if (record.failed) attachment.failed = true;
  if (record.reason) attachment.reason = record.reason;
  if (typeof record.iterations === "number") attachment.iterations = record.iterations;
  if (typeof record.durationMs === "number") attachment.durationMs = record.durationMs;
  if (typeof record.tokens === "number") attachment.tokens = record.tokens;
  return { type: "attachment", attachment };
}

/**
 * Replays BaoCode `goal_status` attachment records from a session store chain
 * to restore any active goal on resume (matches `claude_goal.dart` & `engine.dart`).
 */
export function extractActiveGoalFromChain(
  chain: readonly Record<string, unknown>[],
  tokensNow = 0,
): ActiveGoalState | null {
  let active: ActiveGoalState | null = null;
  for (const entry of chain) {
    if (entry.type !== "attachment") continue;
    const record = asRecord(entry.attachment);
    if (!record || record.type !== "goal_status") continue;
    const condition = typeof record.condition === "string" ? record.condition.trim() : "";
    if (!condition) continue;
    if (record.sentinel === true) {
      if (record.met === true) {
        active = null;
      } else {
        const ts = typeof entry.timestamp === "string" ? Date.parse(entry.timestamp) : NaN;
        active = {
          condition,
          setAt: Number.isFinite(ts) ? ts : Date.now(),
          checks: 0,
          tokensAtStart: tokensNow,
        };
      }
      continue;
    }
    if (record.met === true || record.failed === true) {
      active = null;
      continue;
    }
    if (active && active.condition === condition) {
      active.checks += 1;
    } else {
      active = {
        condition,
        setAt: Date.now(),
        checks: 1,
        tokensAtStart: tokensNow,
      };
    }
  }
  return active;
}

function extractMessageText(content: unknown): string {
  if (typeof content === "string") return content.trim();
  if (!Array.isArray(content)) return "";
  const parts: string[] = [];
  for (const block of content) {
    const rec = asRecord(block);
    if (!rec) continue;
    if (rec.type === "text" && typeof rec.text === "string" && rec.text.trim()) {
      parts.push(rec.text.trim());
    }
  }
  return parts.join("\n").trim();
}

export function extractTranscriptFromChain(chain: readonly Record<string, unknown>[]): string[] {
  const out: string[] = [];
  for (const entry of chain) {
    const type = entry.type;
    if (type !== "user" && type !== "assistant") continue;
    const msg = asRecord(entry.message);
    if (!msg || msg.model === "<synthetic>") continue;
    if (type === "assistant" && isIgnoredGoalMessagePhase(msg.phase ?? entry.phase)) continue;
    const text = extractMessageText(msg.content);
    if (!text) continue;
    const role = type === "user" ? "User" : "Assistant";
    out.push(`${role}:\n${text.slice(0, 4000)}`);
  }
  return trimTranscriptEntries(out, MAX_STORED_TRANSCRIPT_CHARS);
}

export function trimTranscriptEntries(
  entries: readonly string[],
  maxChars = MAX_STORED_TRANSCRIPT_CHARS,
): string[] {
  const kept: string[] = [];
  let total = 0;
  for (let i = entries.length - 1; i >= 0; i--) {
    const item = entries[i]!;
    if (total + item.length > maxChars && kept.length > 0) break;
    kept.push(item);
    total += item.length + 2;
  }
  kept.reverse();
  return kept;
}

export function formatGoalTranscript(
  entries: readonly string[],
  maxChars = MAX_GOAL_TRANSCRIPT_CHARS,
): string {
  const kept = trimTranscriptEntries(entries, maxChars);
  const joined = kept.join("\n\n");
  if (joined.length <= maxChars) return joined;
  return joined.slice(joined.length - maxChars);
}
