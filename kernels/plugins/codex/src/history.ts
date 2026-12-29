import {
  splitPath,
  type ChatItem,
  type CommandStatus,
  type ImageAttachment,
  type ToolCallItem,
  type ToolStatus,
} from "@baocode/kernel-sdk";
import { extractAgentMessageDisplay, fileDiff } from "./items.ts";

export interface HistoryTurn {
  id: string;
  startedAt?: number;
  completedAt?: number;
  status?: string;
  items?: Record<string, unknown>[];
}

export interface ThreadResult {
  model?: string;
  serviceTier?: string | null;
  reasoningEffort?: string | null;
  thread?: {
    id?: string;
    historyMode?: string;
    turns?: HistoryTurn[];
  };
  turnsBackwardsCursor?: string | null;
}

export interface TurnRef {
  itemId: string;
  turnId: string;
  /** All userMessage item IDs in this turn (including steered follow-ups). */
  userItemIds: string[];
}

export type Row = { id: string; item: ChatItem };

type RecordValue = Record<string, unknown>;

interface ParsedCommandAction {
  type: "read" | "search" | "listFiles" | "unknown";
  path?: string;
  query?: string;
  name?: string;
  command?: string;
}

function asRecord(value: unknown): RecordValue | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as RecordValue)
    : undefined;
}

function nonEmptyText(value: unknown): string | undefined {
  return typeof value === "string" && value.trim().length > 0 ? value : undefined;
}

function listOf(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function shortText(value: string, limit = 30_000): string {
  return value.length > limit ? value.slice(0, limit) + "…" : value;
}

function formatDurationMs(ms: unknown): string | undefined {
  if (typeof ms !== "number" || !Number.isFinite(ms) || ms < 0) return undefined;
  if (ms < 1000) return `${Math.round(ms)}ms`;
  return `${(ms / 1000).toFixed(1)}s`;
}

function dedupeStrings(values: readonly string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const v of values) {
    if (!v || seen.has(v)) continue;
    seen.add(v);
    out.push(v);
  }
  return out;
}

function inlineImages(value: unknown, allowRaw = false): ImageAttachment[] {
  if (typeof value !== "string" || !value) return [];
  const header = /^data:(image\/(?:png|jpeg|gif|webp));base64,/i.exec(value);
  if (!header && !allowRaw) return [];
  const data = value.slice(header?.[0].length ?? 0);
  if (!data || data.length % 4 === 1 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data)) return [];
  const mediaType =
    header?.[1] ??
    (data.startsWith("/9j/")
      ? "image/jpeg"
      : data.startsWith("UklGR")
        ? "image/webp"
        : data.startsWith("R0lGOD")
          ? "image/gif"
          : "image/png");
  return [{ data, mediaType }];
}

/**
 * Unwraps a single outer quote pair (`'...'` or `"..."`) ONLY when the opening
 * quote stays balanced through the very last character. Multi-segment quoted
 * strings such as `'a' 'b'` or `"a" "b"` are left untouched.
 */
function unwrapSingleOuterQuotes(raw: string): string {
  const s = raw.trim();
  if (s.length < 2) return s;

  if (s[0] === "'" && s[s.length - 1] === "'") {
    for (let i = 1; i < s.length - 1; i++) {
      if (s[i] === "'") {
        // PowerShell escapes literal single quotes inside '...' by doubling them ('').
        if (i + 1 < s.length - 1 && s[i + 1] === "'") {
          i++;
          continue;
        }
        return s;
      }
    }
    return s.slice(1, -1).replace(/''/g, "'");
  }

  if (s[0] === '"' && s[s.length - 1] === '"') {
    for (let i = 1; i < s.length - 1; i++) {
      const ch = s[i];
      if ((ch === "\\" || ch === "`") && i + 1 < s.length - 1) {
        if (s[i + 1] === '"' || s[i + 1] === "\\" || s[i + 1] === "`") {
          i++;
          continue;
        }
      }
      if (ch === '"') {
        if (i + 1 < s.length - 1 && s[i + 1] === '"') {
          i++;
          continue;
        }
        return s;
      }
    }
    return s
      .slice(1, -1)
      .replace(/\\"/g, '"')
      .replace(/`"/g, '"')
      .replace(/""/g, '"');
  }

  return s;
}

const POWERSHELL_WRAPPER_RE =
  /^(?:"[^"]*(?:pwsh|powershell)(?:\.exe)?"|'[^']*(?:pwsh|powershell)(?:\.exe)?'|[^\s]*(?:pwsh|powershell)(?:\.exe)?)\s+(?:(?:-(?:NoLogo|NoProfile|NonInteractive|NoExit|STA|MTA|NoNewWindow|Bypass)|-(?:ExecutionPolicy|WindowStyle|InputFormat|OutputFormat)\s+\S+)\s+)*-(?:Command|c)\s+([\s\S]+)$/i;

const POSIX_SHELL_WRAPPER_RE =
  /^(?:"[^"]*(?:bash|sh|zsh|dash)(?:\.exe)?"|'[^']*(?:bash|sh|zsh|dash)(?:\.exe)?'|(?:[^\s]*[\\/])?(?:bash|sh|zsh|dash)(?:\.exe)?)\s+(?:-[a-zA-Z]*c)\s+([\s\S]+)$/i;

const CMD_WRAPPER_RE =
  /^(?:"[^"]*cmd(?:\.exe)?"|'[^']*cmd(?:\.exe)?'|(?:[^\s]*[\\/])?cmd(?:\.exe)?)\s+(?:\/[a-zA-Z]\s+)*\/c\s+([\s\S]+)$/i;

/**
 * Safely unwraps PowerShell `-Command`, POSIX `-c`/`-lc`, and `cmd /c` wrappers
 * without stripping outer quotes from multi-segment quoted expressions like `'a' 'b'`.
 */
export function unwrapShellCommand(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) return "";

  const ps = POWERSHELL_WRAPPER_RE.exec(trimmed);
  if (ps?.[1]) {
    return unwrapSingleOuterQuotes(ps[1]);
  }
  const sh = POSIX_SHELL_WRAPPER_RE.exec(trimmed);
  if (sh?.[1]) {
    return unwrapSingleOuterQuotes(sh[1]);
  }
  const cmd = CMD_WRAPPER_RE.exec(trimmed);
  if (cmd?.[1]) {
    return unwrapSingleOuterQuotes(cmd[1]);
  }
  return trimmed;
}

/**
 * Quote-aware shell tokenizer. Keeps `|` inside `"a|b"` or `'a|b'` intact
 * and records unquoted shell operators (`|`, `&&`, `||`, `;`, `>`, `>>`).
 */
function tokenizeShell(command: string): { tokens: string[]; operators: string[] } {
  const tokens: string[] = [];
  const operators: string[] = [];
  let current = "";
  let inToken = false;
  let quote: "'" | '"' | null = null;

  const flush = () => {
    if (inToken) {
      tokens.push(current);
      current = "";
      inToken = false;
    }
  };

  for (let i = 0; i < command.length; i++) {
    const ch = command[i]!;
    if (quote === "'") {
      if (ch === "'") {
        if (command[i + 1] === "'") {
          current += "'";
          i++;
        } else {
          quote = null;
        }
      } else {
        current += ch;
      }
      inToken = true;
      continue;
    }
    if (quote === '"') {
      if ((ch === "\\" || ch === "`") && i + 1 < command.length) {
        const next = command[i + 1]!;
        if (next === '"' || next === "\\" || next === "`") {
          current += next;
          i++;
          inToken = true;
          continue;
        }
      }
      if (ch === '"') {
        quote = null;
      } else {
        current += ch;
      }
      inToken = true;
      continue;
    }

    if (ch === "'" || ch === '"') {
      quote = ch;
      inToken = true;
      continue;
    }
    if (/\s/.test(ch)) {
      flush();
      continue;
    }
    if (ch === "|" || ch === "&" || ch === ";" || ch === ">") {
      flush();
      const two = command.slice(i, i + 2);
      if (two === "||" || two === "&&" || two === ">>") {
        operators.push(two);
        i++;
      } else {
        operators.push(ch);
      }
      continue;
    }
    current += ch;
    inToken = true;
  }
  flush();
  return { tokens, operators };
}

const RG_VALUE_FLAGS = new Set([
  "-e",
  "--regexp",
  "-f",
  "--file",
  "-g",
  "--glob",
  "--iglob",
  "-t",
  "--type",
  "-T",
  "--type-not",
  "-m",
  "--max-count",
  "-A",
  "--after-context",
  "-B",
  "--before-context",
  "-C",
  "--context",
  "--max-depth",
  "--color",
  "--sort",
  "--sortr",
  "--encoding",
]);

function inferCommandActionFromShell(command: string): ParsedCommandAction | undefined {
  const { tokens, operators } = tokenizeShell(command);
  if (!tokens.length || operators.length > 0) return undefined;

  const head = tokens[0]!.replace(/^.*[\\/]/, "").toLowerCase().replace(/\.exe$/, "");
  if (head === "rg" || head === "ripgrep") {
    let filesOnly = false;
    let regexp: string | undefined;
    const positional: string[] = [];
    let endOfFlags = false;
    for (let i = 1; i < tokens.length; i++) {
      const tok = tokens[i]!;
      if (!endOfFlags && tok === "--") {
        endOfFlags = true;
        continue;
      }
      if (!endOfFlags && tok.startsWith("-")) {
        if (tok === "--files") {
          filesOnly = true;
          continue;
        }
        if (tok === "-e" || tok === "--regexp") {
          regexp = tokens[++i];
          continue;
        }
        if (tok.startsWith("--regexp=")) {
          regexp = tok.slice("--regexp=".length);
          continue;
        }
        if (RG_VALUE_FLAGS.has(tok)) {
          i++;
          continue;
        }
        continue;
      }
      positional.push(tok);
    }
    if (filesOnly) {
      return { type: "listFiles", path: positional[0], command };
    }
    const query = regexp ?? positional[0];
    const searchPath = regexp ? positional[0] : positional[1];
    if (query) {
      return { type: "search", query, ...(searchPath ? { path: searchPath } : {}), command };
    }
  }

  return undefined;
}

/**
 * Parses `rg` / `grep` output lines while preserving Windows drive letters (`C:\...`, `D:/...`)
 * and line numbers (`file:line`), stripping trailing `\r`.
 */
export function parseSearchResults(output: string): string[] {
  if (!output) return [];
  const out: string[] = [];
  for (const rawLine of output.replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n")) {
    const line = rawLine.replace(/\r$/, "");
    if (!line.trim()) continue;
    if (/^[A-Za-z]:[\\/]/.test(line)) {
      // Windows drive-letter path: keep drive colon intact; only split on colons after the path.
      const withLine = /^([A-Za-z]:[^:\r\n]+):(\d+)(?::\d+)?(?::.*)?$/.exec(line);
      if (withLine) {
        out.push(`${withLine[1]}:${withLine[2]}`);
        continue;
      }
      const withColon = /^([A-Za-z]:[^:\r\n]+):(.*)$/.exec(line);
      if (withColon) {
        out.push(withColon[1]!);
        continue;
      }
      out.push(line);
      continue;
    }
    const withLine = /^([^:\r\n]+):(\d+)(?::\d+)?(?::.*)?$/.exec(line);
    if (withLine) {
      out.push(`${withLine[1]}:${withLine[2]}`);
      continue;
    }
    const withColon = /^([^:\r\n]+):(.*)$/.exec(line);
    if (withColon) {
      out.push(withColon[1]!);
      continue;
    }
    out.push(line);
  }
  return out;
}

function normalizeCommandActions(raw: unknown): ParsedCommandAction[] {
  const out: ParsedCommandAction[] = [];
  for (const entry of listOf(raw)) {
    const rec = asRecord(entry);
    if (!rec) continue;
    const type = rec.type;
    if (type === "read") {
      const path = nonEmptyText(rec.path);
      if (path) {
        out.push({
          type: "read",
          path,
          name: nonEmptyText(rec.name),
          command: nonEmptyText(rec.command),
        });
      }
    } else if (type === "search") {
      out.push({
        type: "search",
        query: nonEmptyText(rec.query),
        path: nonEmptyText(rec.path),
        command: nonEmptyText(rec.command),
      });
    } else if (type === "listFiles") {
      out.push({
        type: "listFiles",
        path: nonEmptyText(rec.path),
        command: nonEmptyText(rec.command),
      });
    } else if (type === "unknown") {
      out.push({
        type: "unknown",
        command: nonEmptyText(rec.command),
      });
    }
  }
  return out;
}

/**
 * Formats a Codex `commandExecution` item for both live rendering (`history = false`)
 * and thread history replay (`history = true`).
 */
export function commandDisplay(item: Record<string, unknown>, history = false): ChatItem {
  const rawCommand = typeof item.command === "string" ? item.command : "";
  const displayCommand = unwrapShellCommand(rawCommand);
  const rawOutput = typeof item.aggregatedOutput === "string" ? item.aggregatedOutput : "";
  const statusRaw = typeof item.status === "string" ? item.status : undefined;
  const done =
    history || statusRaw === "completed" || statusRaw === "failed" || statusRaw === "declined";
  const exitCode = typeof item.exitCode === "number" ? item.exitCode : undefined;
  const durationLabel = formatDurationMs(item.durationMs);
  const startedAt =
    typeof item.startedAtMs === "number" && Number.isFinite(item.startedAtMs)
      ? item.startedAtMs
      : undefined;

  const toolStatus: ToolStatus = !done
    ? "running"
    : statusRaw === "declined"
      ? "denied"
      : statusRaw === "failed" || (exitCode !== undefined && exitCode !== 0)
        ? "failed"
        : "succeeded";

  const terminalStatus: CommandStatus = !done
    ? "running"
    : statusRaw === "completed" && (exitCode === undefined || exitCode === 0)
      ? "succeeded"
      : "failed";

  let actions = normalizeCommandActions(item.commandActions);
  if (actions.length === 0 || actions.every((a) => a.type === "unknown")) {
    const inferred = inferCommandActionFromShell(displayCommand);
    if (inferred) actions = [inferred];
  }

  const knownActions = actions.filter((a) => a.type !== "unknown");
  const allKnown = actions.length > 0 && knownActions.length === actions.length;

  if (allKnown && actions.every((a) => a.type === "read" && a.path)) {
    const paths = dedupeStrings(actions.map((a) => a.path!));
    const firstPath = paths[0]!;
    const { fileName } = splitPath(firstPath);
    const baseName = fileName || firstPath;
    const target = paths.length > 1 ? `${baseName} (+${paths.length - 1})` : baseName;
    const detail = [
      paths.length > 1 ? `${paths.length} files` : undefined,
      durationLabel,
    ]
      .filter(Boolean)
      .join(" · ");
    // Never attach 128KB raw file text `output` onto `read` cards.
    return {
      t: "tool",
      kind: "read",
      target,
      path: firstPath,
      ...(detail ? { detail } : {}),
      ...(paths.length > 1 ? { results: paths } : {}),
      status: toolStatus,
    };
  }

  if (allKnown && actions.every((a) => a.type === "search")) {
    const queries = dedupeStrings(
      actions.map((a) => a.query).filter((q): q is string => Boolean(q)),
    );
    const paths = dedupeStrings(
      actions.map((a) => a.path).filter((p): p is string => Boolean(p)),
    );
    const target = queries.length ? queries.join(", ") : (paths[0] ?? displayCommand);
    const matches = parseSearchResults(rawOutput);
    const detail = [
      done ? `${matches.length} results` : undefined,
      durationLabel,
    ]
      .filter(Boolean)
      .join(" · ");
    return {
      t: "tool",
      kind: "grep",
      target,
      ...(paths.length === 1 ? { path: paths[0] } : {}),
      ...(detail ? { detail } : {}),
      results: matches,
      status: toolStatus,
    };
  }

  if (allKnown && actions.every((a) => a.type === "listFiles")) {
    const paths = dedupeStrings(
      actions.map((a) => a.path).filter((p): p is string => Boolean(p)),
    );
    const target = paths.length ? paths.join(", ") : ".";
    const entries = rawOutput
      .replace(/\r\n/g, "\n")
      .replace(/\r/g, "\n")
      .split("\n")
      .map((line) => line.trim())
      .filter(Boolean);
    const detail = [
      done && entries.length > 0 ? `${entries.length} entries` : undefined,
      durationLabel,
    ]
      .filter(Boolean)
      .join(" · ");
    return {
      t: "tool",
      kind: "listDir",
      target,
      ...(paths.length === 1 ? { path: paths[0] } : {}),
      ...(detail ? { detail } : {}),
      ...(entries.length ? { results: entries.slice(0, 200) } : {}),
      status: toolStatus,
    };
  }

  // Mixed read-only commandActions (e.g., search + read or listFiles + search).
  if (allKnown) {
    const searches = actions.filter((a) => a.type === "search");
    if (searches.length > 0) {
      const queries = dedupeStrings(
        searches.map((a) => a.query).filter((q): q is string => Boolean(q)),
      );
      const paths = dedupeStrings(
        actions.map((a) => a.path).filter((p): p is string => Boolean(p)),
      );
      const matches = parseSearchResults(rawOutput);
      const detail = [
        done ? `${matches.length} results` : undefined,
        durationLabel,
      ]
        .filter(Boolean)
        .join(" · ");
      return {
        t: "tool",
        kind: "grep",
        target: queries.length ? queries.join(", ") : (paths[0] ?? displayCommand),
        ...(paths.length === 1 ? { path: paths[0] } : {}),
        ...(detail ? { detail } : {}),
        results: matches,
        status: toolStatus,
      };
    }
    const paths = dedupeStrings(
      actions.map((a) => a.path).filter((p): p is string => Boolean(p)),
    );
    const firstPath = paths[0] ?? ".";
    const { fileName } = splitPath(firstPath);
    const detail = [
      paths.length > 1 ? `${paths.length} paths` : undefined,
      durationLabel,
    ]
      .filter(Boolean)
      .join(" · ");
    return {
      t: "tool",
      kind: "read",
      target:
        paths.length > 1
          ? `${fileName || firstPath} (+${paths.length - 1})`
          : (fileName || firstPath),
      path: firstPath,
      ...(detail ? { detail } : {}),
      ...(paths.length > 1 ? { results: paths } : {}),
      status: toolStatus,
    };
  }

  return {
    t: "terminal",
    command: displayCommand,
    output: rawOutput.replace(/\r\n/g, "\n"),
    status: terminalStatus,
    ...(durationLabel ? { description: durationLabel } : {}),
    ...(startedAt !== undefined ? { startedAt } : {}),
  };
}

function extractMcpHistoryContent(result: unknown): {
  output?: string;
  images: ImageAttachment[];
  isError: boolean;
} {
  const images: ImageAttachment[] = [];
  if (typeof result === "string") {
    return { output: result, images, isError: false };
  }
  const rec = asRecord(result);
  if (!rec) {
    if (Array.isArray(result)) {
      const parts: string[] = [];
      for (const block of result) {
        if (typeof block === "string") parts.push(block);
        else {
          const b = asRecord(block);
          if (b && typeof b.text === "string") parts.push(b.text);
          if (b?.type === "image" && typeof b.data === "string") {
            images.push({
              data: b.data,
              mediaType: nonEmptyText(b.mediaType ?? b.mimeType) ?? "image/png",
            });
          }
        }
      }
      return { output: parts.length ? parts.join("\n") : undefined, images, isError: false };
    }
    return { images, isError: false };
  }

  const isError = rec.isError === true;
  const parts: string[] = [];
  if (Array.isArray(rec.content)) {
    for (const block of rec.content) {
      if (typeof block === "string") {
        parts.push(block);
        continue;
      }
      const b = asRecord(block);
      if (!b) continue;
      if (typeof b.text === "string") {
        parts.push(b.text);
      } else if (b.type === "image") {
        const flatData = nonEmptyText(b.data);
        const src = asRecord(b.source);
        const srcData = nonEmptyText(src?.data);
        const data = flatData ?? srcData;
        if (data) {
          images.push({
            data,
            mediaType:
              nonEmptyText(
                b.mediaType ?? b.mimeType ?? src?.media_type ?? src?.mediaType ?? src?.mimeType,
              ) ?? "image/png",
          });
        }
      } else if (b.type === "resource") {
        const resource = asRecord(b.resource);
        if (resource && typeof resource.text === "string") parts.push(resource.text);
        else if (resource) parts.push(JSON.stringify(resource));
      }
    }
  }
  if (parts.length > 0) {
    return { output: shortText(parts.join("\n")), images, isError };
  }
  if (
    images.length === 0 &&
    rec.structuredContent !== undefined &&
    rec.structuredContent !== null
  ) {
    return {
      output: shortText(
        typeof rec.structuredContent === "string"
          ? rec.structuredContent
          : JSON.stringify(rec.structuredContent, null, 2),
      ),
      images,
      isError,
    };
  }
  return { images, isError };
}

function renderWebSearchItem(item: RecordValue): ToolCallItem {
  const action = asRecord(item.action);
  const pattern = nonEmptyText(action?.pattern);
  const url = nonEmptyText(action?.url);
  const fetch = action?.type === "openPage" || action?.type === "findInPage";
  const queries = listOf(action?.queries).map(nonEmptyText).filter(Boolean);
  const query = nonEmptyText(action?.query) ?? (queries.join(", ") || nonEmptyText(item.query) || "");
  const results = listOf(item.results);
  return {
    t: "tool",
    kind: "web",
    tool: fetch ? "WebFetch" : "WebSearch",
    target: fetch ? (url ?? query) : query,
    input: fetch ? { url: url ?? query, ...(pattern ? { prompt: pattern } : {}) } : { query },
    ...(pattern ? { detail: pattern } : {}),
    ...(results.length ? { output: shortText(`Results: ${JSON.stringify(results)}`) } : {}),
    status: "succeeded",
  };
}

function renderFunctionOrDynamicTool(item: RecordValue): ToolCallItem {
  const name = [nonEmptyText(item.namespace), nonEmptyText(item.tool ?? item.name)]
    .filter(Boolean)
    .join(".");
  const rawOut = item.contentItems ?? item.output;
  const parts = listOf(rawOut).map(asRecord);
  const lines = parts.flatMap((part) =>
    (part?.type === "inputText" || part?.type === "input_text") && typeof part.text === "string"
      ? [part.text]
      : [],
  );
  const images = parts.flatMap((part) => inlineImages(part?.imageUrl ?? part?.image_url));
  const outputText = nonEmptyText(rawOut) ?? (lines.length ? lines.join("\n") : undefined);
  const failed = item.success === false || item.status === "failed";
  const status: ToolStatus =
    item.status === "inProgress" ? "running" : failed ? "failed" : "succeeded";
  const durationLabel = formatDurationMs(item.durationMs);
  return {
    t: "tool",
    kind: "other",
    target: name || "CodexTool",
    tool: name || "CodexTool",
    ...(asRecord(item.arguments) ? { input: asRecord(item.arguments) } : {}),
    ...(outputText !== undefined ? { output: shortText(outputText) } : {}),
    ...(images.length ? { images } : {}),
    ...(durationLabel ? { detail: durationLabel } : {}),
    status,
  };
}

// Replay never performs edit hooks, opens approvals or charges usage again.
export function renderHistoryTurn(turn: HistoryTurn, rows: Row[]): TurnRef | undefined {
  let ref: TurnRef | undefined;
  for (const item of turn.items ?? []) {
    const id = typeof item.id === "string" ? item.id : undefined;
    if (!id) continue;
    switch (item.type) {
      case "userMessage": {
        const textParts: string[] = [];
        const images: ImageAttachment[] = [];
        for (const rawBlock of listOf(item.content)) {
          const block = asRecord(rawBlock);
          if (!block) continue;
          if (block.type === "text" && typeof block.text === "string") {
            textParts.push(block.text);
          } else if (block.type === "image") {
            if (typeof block.url === "string") {
              const match = /^data:(image\/[\w.+-]+);base64,(.+)$/.exec(block.url);
              if (match) {
                images.push({ mediaType: match[1]!, data: match[2]! });
              }
            } else if (nonEmptyText(block.fileId)) {
              textParts.push(`[image:${block.fileId}]`);
            }
          } else if (block.type === "localImage" && nonEmptyText(block.path)) {
            textParts.push(`[image: ${block.path}]`);
          } else if (block.type === "audio") {
            textParts.push("[audio]");
          } else if (block.type === "localAudio" && nonEmptyText(block.path)) {
            textParts.push(`[audio: ${block.path}]`);
          } else if (block.type === "skill" && nonEmptyText(block.name)) {
            textParts.push(`$${block.name}`);
          } else if (block.type === "mention") {
            const label = nonEmptyText(block.name) ?? nonEmptyText(block.path);
            if (label) textParts.push(`@${label}`);
          }
        }
        const itemId = typeof item.clientId === "string" && item.clientId ? item.clientId : id;
        if (!ref) {
          ref = { itemId, turnId: turn.id, userItemIds: [itemId] };
        } else if (!ref.userItemIds.includes(itemId)) {
          ref.userItemIds.push(itemId);
        }
        rows.push({
          id: itemId,
          item: {
            t: "user",
            text: textParts.join("\n"),
            ...(images.length ? { images } : {}),
            ...(turn.startedAt ? { at: turn.startedAt * 1000 } : {}),
            ...(turn.completedAt ? { finishedAt: turn.completedAt * 1000 } : {}),
            ...(turn.status === "interrupted" ? { stopped: true } : {}),
          },
        });
        break;
      }

      case "hookPrompt": {
        const fragments = listOf(item.fragments)
          .map((f) => nonEmptyText(asRecord(f)?.text))
          .filter((s): s is string => Boolean(s));
        if (fragments.length > 0) {
          rows.push({
            id,
            item: { t: "notice", kind: "info", text: fragments.join("\n") },
          });
        }
        break;
      }

      case "agentMessage": {
        const display = extractAgentMessageDisplay(item);
        if (!display) break;
        if (display.mode === "hide" || display.mode === "block") {
          rows.push({
            id,
            item: { t: "notice", kind: "warning", text: display.noticeText },
          });
          break;
        }
        const rawQuestions = listOf(item.questions);
        const questionTitles: string[] = [];
        const summaryLines = rawQuestions
          .map((q) => {
            const rec = asRecord(q);
            const title = nonEmptyText(rec?.title);
            if (!title) return undefined;
            questionTitles.push(title);
            const opts = listOf(rec?.options)
              .map((o) => nonEmptyText(o))
              .filter((s): s is string => Boolean(s));
            return opts.length ? `${title} (${opts.join(" / ")})` : title;
          })
          .filter((s): s is string => Boolean(s));
        const normalizedDisplay = (display.text ?? "").trim();
        const isSyntheticAsyncQuestionText =
          item.delivery === "async" &&
          summaryLines.length > 0 &&
          (normalizedDisplay === questionTitles.join("\n") ||
            normalizedDisplay === questionTitles.join("\n\n") ||
            normalizedDisplay === summaryLines.join("\n"));
        if (display.text && !isSyntheticAsyncQuestionText) {
          rows.push({
            id,
            item: {
              t: "text",
              text: display.text,
              final: item.phase === "final_answer",
            },
          });
        }
        if (summaryLines.length > 0) {
          rows.push({
            id: display.text && !isSyntheticAsyncQuestionText ? `${id}:questions` : id,
            item: {
              t: "tool",
              kind: "question",
              tool: "request_user_input_async",
              target: summaryLines[0]!,
              ...(item.delivery === "async" ? { detail: "async" } : {}),
              results: summaryLines,
              status: "succeeded",
            },
          });
        }
        break;
      }

      case "functionCallOutput": {
        rows.push({ id, item: renderFunctionOrDynamicTool(item) });
        break;
      }

      case "plan": {
        rows.push({
          id,
          item: {
            t: "plan",
            path: "",
            text: String(item.text ?? ""),
            status: turn.status === "completed" ? "awaiting" : "sentBack",
          },
        });
        break;
      }

      case "reasoning": {
        const summaryParts = listOf(item.summary)
          .map((s) => (typeof s === "string" && s.trim() ? s : undefined))
          .filter((s): s is string => Boolean(s));
        const contentParts = listOf(item.content)
          .map((s) => (typeof s === "string" && s.trim() ? s : undefined))
          .filter((s): s is string => Boolean(s));
        const summaryText = summaryParts.join("\n\n");
        const contentText = contentParts.join("\n\n");
        const combined =
          summaryText && contentText && summaryText !== contentText
            ? `${summaryText}\n\n${contentText}`
            : summaryText || contentText;
        if (combined) {
          rows.push({ id, item: { t: "thinking", text: combined } });
        }
        break;
      }

      case "commandExecution": {
        rows.push({ id, item: commandDisplay(item, true) });
        break;
      }

      case "fileChange": {
        const changes = listOf(item.changes);
        if (item.status === "failed" || item.status === "declined") {
          const paths = changes
            .map((c) => nonEmptyText(asRecord(c)?.path))
            .filter((p): p is string => Boolean(p));
          const detail = paths.length ? ` (${paths.join(", ")})` : "";
          rows.push({
            id,
            item: {
              t: "notice",
              kind: "warning",
              text: `File changes ${item.status}${detail}.`,
            },
          });
          break;
        }
        if (item.status !== "completed" && item.status !== undefined) {
          rows.push({
            id,
            item: {
              t: "notice",
              kind: "info",
              text: `File changes ${String(item.status)}.`,
            },
          });
          break;
        }
        for (const [i, rawChange] of changes.entries()) {
          const change = asRecord(rawChange);
          const changePath = nonEmptyText(change?.path);
          if (!changePath) continue;
          const kind = asRecord(change?.kind);
          const movePath = nonEmptyText(kind?.move_path ?? kind?.movePath);
          const { fileName, directory } = splitPath(changePath);
          const displayFileName = movePath
            ? `${fileName} → ${splitPath(movePath).fileName || movePath}`
            : fileName;
          rows.push({
            id: `${id}:${i}`,
            item: {
              t: "diff",
              fileName: displayFileName,
              directory,
              ...fileDiff(String(change?.diff ?? ""), nonEmptyText(kind?.type)),
            },
          });
        }
        break;
      }

      case "mcpToolCall": {
        const server = nonEmptyText(item.server) ?? "mcp";
        const tool = nonEmptyText(item.tool) ?? "tool";
        const fullName = `mcp__${server}__${tool}`;
        const rawArgs = item.arguments;
        const argRec = asRecord(rawArgs);
        const input =
          argRec && Object.keys(argRec).length > 0
            ? argRec
            : rawArgs !== undefined && rawArgs !== null && !argRec
              ? { value: rawArgs }
              : undefined;
        const errRec = asRecord(item.error);
        const errorMessage =
          typeof item.error === "string"
            ? item.error
            : typeof errRec?.message === "string"
              ? errRec.message
              : undefined;
        const { output: resultOutput, images, isError } = extractMcpHistoryContent(item.result);
        const hasError = (item.error !== undefined && item.error !== null) || isError;
        const statusRaw = nonEmptyText(item.status);
        const status: ToolStatus =
          statusRaw === "failed" || hasError
            ? "failed"
            : statusRaw === "declined"
              ? "denied"
              : statusRaw === "inProgress"
                ? "running"
                : "succeeded";
        const output = errorMessage ?? resultOutput;
        const durationLabel = formatDurationMs(item.durationMs);
        rows.push({
          id,
          item: {
            t: "tool",
            kind: "mcp",
            tool: fullName,
            target: fullName,
            callId: id,
            status,
            ...(input ? { input } : {}),
            ...(output !== undefined ? { output } : {}),
            ...(images.length ? { images } : {}),
            ...(durationLabel ? { detail: durationLabel } : {}),
          },
        });
        break;
      }

      case "dynamicToolCall": {
        rows.push({ id, item: renderFunctionOrDynamicTool(item) });
        break;
      }

      case "collabAgentToolCall": {
        const toolName = nonEmptyText(item.tool) ?? "collabAgent";
        const prompt = nonEmptyText(item.prompt);
        const model = nonEmptyText(item.model);
        const receivers = listOf(item.receiverThreadIds)
          .map(nonEmptyText)
          .filter((s): s is string => Boolean(s));
        const states = asRecord(item.agentsStates);
        const stateSummary = states
          ? Object.entries(states)
              .map(([tid, rawState]) => {
                const st = asRecord(rawState);
                const msg = nonEmptyText(st?.message);
                const status = nonEmptyText(st?.status) ?? "unknown";
                return msg ? `${tid} (${status}): ${msg}` : `${tid}: ${status}`;
              })
              .join("\n")
          : undefined;
        const status: ToolStatus =
          item.status === "failed" || item.status === "interrupted"
            ? "failed"
            : item.status === "inProgress"
              ? "running"
              : "succeeded";
        rows.push({
          id,
          item: {
            t: "tool",
            kind: toolName === "sendMessage" ? "message" : "agent",
            tool: toolName,
            target: prompt ?? toolName,
            input: {
              ...(prompt ? { prompt } : {}),
              ...(model ? { model } : {}),
              ...(receivers.length ? { recipients: receivers } : {}),
            },
            ...(stateSummary ? { output: shortText(stateSummary) } : {}),
            status,
          },
        });
        break;
      }

      case "subAgentActivity": {
        const status: CommandStatus =
          item.kind === "completed"
            ? "succeeded"
            : item.kind === "interrupted"
              ? "failed"
              : "running";
        rows.push({
          id,
          item: {
            t: "agent",
            id,
            description:
              nonEmptyText(item.agentPath) ?? nonEmptyText(item.agentThreadId) ?? "Sub-agent",
            ...(nonEmptyText(item.model) ? { model: nonEmptyText(item.model) } : {}),
            status,
          },
        });
        break;
      }

      case "webSearch": {
        rows.push({ id, item: renderWebSearchItem(item) });
        break;
      }

      case "imageView": {
        const path = nonEmptyText(item.path) ?? "";
        rows.push({
          id,
          item: {
            t: "tool",
            kind: "read",
            tool: "Read",
            target: path,
            path,
            input: { file_path: path },
            status: "succeeded",
          },
        });
        break;
      }

      case "sleep": {
        const ms = typeof item.durationMs === "number" && Number.isFinite(item.durationMs)
          ? item.durationMs
          : 0;
        rows.push({
          id,
          item: {
            t: "tool",
            kind: "other",
            tool: "Sleep",
            target: `${ms} ms`,
            input: { durationMs: ms },
            status: "succeeded",
          },
        });
        break;
      }

      case "imageGeneration": {
        const prompt = nonEmptyText(item.revisedPrompt) ?? "";
        const file = nonEmptyText(item.savedPath);
        const failureType = nonEmptyText(asRecord(item.failure)?.type);
        const failed = Boolean(item.failure) || item.status === "failed";
        const images = inlineImages(item.result, true);
        rows.push({
          id,
          item: {
            t: "tool",
            kind: "image",
            tool: "mcp__baocode__generate_image",
            target: prompt,
            input: { prompt, ...(file ? { path: file } : {}) },
            images,
            ...(file ? { imageFiles: [file] } : {}),
            output: failureType ?? file ?? nonEmptyText(item.fileId),
            status: failed ? "failed" : "succeeded",
          },
        });
        break;
      }

      case "enteredReviewMode": {
        rows.push({
          id,
          item: {
            t: "notice",
            kind: "info",
            text: nonEmptyText(item.review) ?? "Entered review mode",
          },
        });
        break;
      }

      case "exitedReviewMode": {
        const review = nonEmptyText(item.review);
        if (review) {
          rows.push({ id, item: { t: "text", text: review, final: true } });
        } else {
          rows.push({ id, item: { t: "notice", kind: "info", text: "Exited review mode" } });
        }
        break;
      }

      case "contextCompaction": {
        rows.push({
          id,
          item: { t: "notice", kind: "compaction", text: "Context compacted" },
        });
        break;
      }
    }
  }
  return ref;
}
