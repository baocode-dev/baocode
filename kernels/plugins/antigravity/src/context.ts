import type { ForeignBrief } from "@baocode/kernel-sdk";

export interface AgyContextUsageInput {
  used: number;
  size: number;
  brief?: Pick<ForeignBrief, "files" | "skills"> | null;
  chain?: readonly Record<string, unknown>[];
  handedOff?: number;
}

export interface AgyContextCategory {
  name: string;
  tokens: number;
  kind: "used" | "free";
}

export interface AgyContextMemoryFile {
  path: string;
  type: string;
  tokens: number;
}

export interface AgyContextSkill {
  name: string;
  tokens: number;
  source: "user";
}

export interface AgyContextToolBreakdown {
  name: string;
  callTokens: number;
  resultTokens: number;
}

export interface AgyContextUsage {
  categories: AgyContextCategory[];
  totalTokens: number;
  maxTokens: number;
  rawMaxTokens: number;
  percentage: number;
  memoryFiles: AgyContextMemoryFile[];
  skills: { skillFrontmatter: AgyContextSkill[] };
  messageBreakdown: {
    userMessageTokens: number;
    assistantMessageTokens: number;
    toolCallTokens: number;
    toolResultTokens: number;
    toolCallsByType: AgyContextToolBreakdown[];
  };
  isAutoCompactEnabled: false;
  [key: string]: unknown;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/**
 * Estimates what fills an Antigravity session's context in Claude Code's
 * `get_context_usage` shape. Antigravity reports only `used` and `size` (via
 * ACP `usage_update`); instructions, skills, and the conversation's `msg_agy_`
 * / `toolu_agy_` turns are estimated with {@link agyTokens}, and the remainder
 * is attributed to Antigravity's own system prompt and tools. When estimates
 * exceed `used` (e.g. after compaction), conversation estimates are scaled down
 * into the remaining room.
 */
export function agyContextUsage({
  used,
  size,
  brief,
  chain = [],
  handedOff = 0,
}: AgyContextUsageInput): AgyContextUsage {
  const files: AgyContextMemoryFile[] = (brief?.files ?? []).map((file) => ({
    path: file.path,
    type: file.type,
    tokens: agyTokens(file.text),
  }));
  const skills: AgyContextSkill[] = (brief?.skills ?? []).map((skill) => ({
    name: skill.name,
    tokens: agyTokens(skill.text),
    source: "user",
  }));

  const sumTokens = (items: ReadonlyArray<{ tokens: number }>): number => {
    let total = 0;
    for (const item of items) total += item.tokens;
    return total;
  };

  const memory = Math.min(sumTokens(files), used);
  const skillTokens = Math.min(sumTokens(skills), used - memory);

  let user = handedOff;
  let assistant = 0;
  const calls = new Map<string, number>();
  const results = new Map<string, number>();
  const names = new Map<string, string>();

  let start = 0;
  for (let i = chain.length - 1; i >= 0; i--) {
    const entry = chain[i];
    if (entry && entry.type === "system" && entry.subtype === "compact_boundary") {
      start = i + 1;
      break;
    }
  }

  for (let i = start; i < chain.length; i++) {
    const entry = chain[i];
    if (!entry) continue;
    const message = entry.message;
    if (!isRecord(message)) continue;
    const content = message.content;

    if (entry.type === "assistant" && isOfAgy(message)) {
      const blocks = Array.isArray(content) ? content : [];
      for (const block of blocks) {
        if (!isRecord(block)) continue;
        if (block.type === "text") {
          assistant += agyTokens(String(block.text ?? ""));
        } else if (block.type === "tool_use") {
          const name = String(block.name ?? "Tool");
          names.set(String(block.id), name);
          const inputJson = JSON.stringify(block.input ?? {}) ?? "{}";
          calls.set(
            name,
            (calls.get(name) ?? 0) + agyTokens(name) + agyTokens(inputJson),
          );
        }
      }
    } else if (entry.type === "user") {
      if (typeof content === "string") {
        if (answeredByAgy(chain, i)) user += agyTokens(content);
        continue;
      }
      let prompt = 0;
      const blocks = Array.isArray(content) ? content : [];
      for (const block of blocks) {
        if (!isRecord(block)) continue;
        if (
          block.type === "tool_result" &&
          String(block.tool_use_id).startsWith("toolu_agy_")
        ) {
          const name = names.get(String(block.tool_use_id)) ?? "Tool";
          results.set(
            name,
            (results.get(name) ?? 0) + agyTokens(extractBlockText(block.content)),
          );
        } else if (block.type === "text") {
          prompt += agyTokens(String(block.text ?? ""));
        } else if (block.type === "image") {
          prompt += 1600;
        }
      }
      if (prompt > 0 && answeredByAgy(chain, i)) user += prompt;
    }
  }

  const mapTotal = (tokens: Map<string, number>): number => {
    let total = 0;
    for (const value of tokens.values()) total += value;
    return total;
  };

  const totalCalls = mapTotal(calls);
  const totalResults = mapTotal(results);
  const estimated = user + assistant + totalCalls + totalResults;
  const room = Math.max(used - memory - skillTokens, 0);
  const scale = estimated > room && estimated > 0 ? room / estimated : 1.0;
  const scaled = (tokens: number): number => Math.round(tokens * scale);
  const messages = Math.min(scaled(estimated), room);
  const system = room - messages;

  const tools = new Set<string>([...calls.keys(), ...results.keys()]);
  const categories: AgyContextCategory[] = [];
  if (used > 0) {
    categories.push({ name: "System prompt", tokens: system, kind: "used" });
    if (memory > 0) {
      categories.push({ name: "Memory files", tokens: memory, kind: "used" });
    }
    if (skillTokens > 0) {
      categories.push({ name: "Skills", tokens: skillTokens, kind: "used" });
    }
    categories.push({ name: "Messages", tokens: messages, kind: "used" });
  }
  if (size > used) {
    categories.push({ name: "Free space", tokens: size - used, kind: "free" });
  }

  return {
    categories,
    totalTokens: used,
    maxTokens: size,
    rawMaxTokens: size,
    percentage: size === 0 ? 0 : Math.round((used * 100) / size),
    memoryFiles: files,
    skills: { skillFrontmatter: skills },
    messageBreakdown: {
      userMessageTokens: scaled(user),
      assistantMessageTokens: scaled(assistant),
      toolCallTokens: scaled(totalCalls),
      toolResultTokens: scaled(totalResults),
      toolCallsByType: [...tools].map((name) => ({
        name,
        callTokens: scaled(calls.get(name) ?? 0),
        resultTokens: scaled(results.get(name) ?? 0),
      })),
    },
    isAutoCompactEnabled: false,
  };
}

/**
 * Estimates Gemini token count: roughly four ASCII characters per token and
 * one token per non-ASCII Unicode scalar value (surrogate pairs count as one).
 */
export function agyTokens(text: string): number {
  let ascii = 0;
  let other = 0;
  const length = text.length;
  for (let i = 0; i < length; i++) {
    const unit = text.charCodeAt(i);
    if (unit < 0x80) {
      ascii++;
    } else {
      other++;
      if (unit >= 0xd800 && unit <= 0xdbff && i + 1 < length) {
        const next = text.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) i++;
      }
    }
  }
  return Math.round(ascii / 4 + other);
}

function isOfAgy(message: Record<string, unknown>): boolean {
  return String(message.id ?? "").startsWith("msg_agy_");
}

function answeredByAgy(
  chain: readonly Record<string, unknown>[],
  index: number,
): boolean {
  for (let i = index + 1; i < chain.length; i++) {
    const entry = chain[i];
    if (entry && entry.type === "assistant" && isRecord(entry.message)) {
      return isOfAgy(entry.message);
    }
  }
  return false;
}

function extractBlockText(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  const parts: string[] = [];
  for (const block of content) {
    if (isRecord(block) && block.type === "text" && typeof block.text === "string") {
      parts.push(block.text);
    }
  }
  return parts.join("\n");
}
