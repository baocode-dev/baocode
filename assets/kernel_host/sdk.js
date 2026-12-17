// @bun
// sdk/src/types.ts
var PROTOCOL_VERSION = 2;
// sdk/src/emitter.ts
function compact(obj) {
  const out = {};
  for (const [key, value] of Object.entries(obj)) {
    if (value !== undefined)
      out[key] = value;
  }
  return out;
}
function createSessionEmitter(sendEvent, sendState, sendStream) {
  const emitter = {
    turnStarted(turnId, opts) {
      sendEvent(compact({
        type: "turnStarted",
        turnId,
        unprompted: opts?.unprompted,
        continuesTurnId: opts?.continuesTurnId
      }));
    },
    turnEnded(turnId, opts) {
      sendEvent(compact({
        type: "turnEnded",
        turnId,
        interrupted: opts?.interrupted,
        workedMs: opts?.workedMs,
        usage: opts?.usage,
        finishedAt: opts?.finishedAt
      }));
    },
    activity(kind, since) {
      if (kind === null) {
        sendEvent({ type: "activity", kind: null });
      } else {
        sendEvent({
          type: "activity",
          kind,
          since: since ?? Date.now()
        });
      }
    },
    itemUpserted(id, item, streaming) {
      sendEvent(compact({
        type: "itemUpserted",
        id,
        item,
        streaming
      }));
    },
    itemCompleted(id, item) {
      sendEvent(compact({
        type: "itemCompleted",
        id,
        item
      }));
    },
    itemRemoved(id) {
      sendEvent({ type: "itemRemoved", id });
    },
    textDelta(id, offset, text, tokens) {
      sendEvent(compact({
        type: "textDelta",
        id,
        offset,
        text,
        tokens
      }));
    },
    historyPrepended(items) {
      sendEvent({ type: "historyPrepended", items });
    },
    queueReordered(ids) {
      sendEvent({ type: "queueReordered", ids });
    },
    interactionRequested(request) {
      sendEvent({ type: "interactionRequested", request });
    },
    interactionResolved(requestId) {
      sendEvent({ type: "interactionResolved", requestId });
    },
    fileEdited(change, opts) {
      sendEvent(compact({
        type: "fileEdited",
        change,
        turnId: opts?.turnId,
        original: opts?.original
      }));
    },
    planWritten(path) {
      sendEvent({ type: "planWritten", path });
    },
    sessionRenamed(title, automatic) {
      sendEvent(compact({
        type: "sessionRenamed",
        title,
        automatic
      }));
    },
    changesReverted() {
      sendEvent({ type: "changesReverted" });
    },
    rewound(opts) {
      sendEvent(compact({
        type: "rewound",
        itemId: opts.itemId,
        index: opts.index
      }));
    },
    output(output) {
      sendEvent({ type: "output", output });
    },
    usage(usage) {
      sendEvent({ type: "usage", usage });
    },
    tasks(tasks) {
      sendEvent({ type: "tasks", tasks });
    },
    stats(stats) {
      sendEvent({ type: "stats", stats });
    },
    swarmReported(swarm) {
      sendEvent({ type: "swarmReported", swarm });
    },
    accountSwitched(info) {
      sendEvent(compact({
        type: "accountSwitched",
        account: info.account,
        fromAccount: info.fromAccount,
        name: info.name
      }));
    },
    compactionRecorded(info) {
      sendEvent(compact({
        type: "compactionRecorded",
        trigger: info.trigger,
        beforeUsed: info.beforeUsed,
        summary: info.summary
      }));
    },
    stream(message) {
      sendStream?.(message);
    },
    state(patch) {
      sendState(compact({ ...patch }));
    },
    userMessage(id, turn) {
      const item = compact({
        t: "user",
        text: turn.text,
        images: turn.images && turn.images.length > 0 ? turn.images : undefined,
        at: Date.now()
      });
      emitter.itemUpserted(id, item);
    },
    assistantStart(id) {
      emitter.itemUpserted(id, { t: "text", text: "" }, true);
    },
    assistantDone(id, text, opts) {
      if (text === undefined) {
        emitter.itemCompleted(id);
        return;
      }
      const item = compact({
        t: "text",
        text,
        at: opts?.at ?? Date.now(),
        suggest: opts?.suggest,
        final: opts?.final,
        worked: opts?.worked,
        usage: opts?.usage
      });
      emitter.itemCompleted(id, item);
    },
    thinkingStart(id) {
      emitter.itemUpserted(id, { t: "thinking", text: "", tokens: 0, startedAt: Date.now() }, true);
    },
    thinkingDone(id, text, seconds) {
      emitter.itemCompleted(id, {
        t: "thinking",
        text,
        tokens: text.length,
        seconds: seconds ?? 1
      });
    },
    tool(id, item) {
      emitter.itemUpserted(id, { ...item, t: "tool" });
    },
    terminal(id, item) {
      emitter.itemUpserted(id, { ...item, t: "terminal" });
    },
    diff(id, item) {
      emitter.itemUpserted(id, { ...item, t: "diff" });
    },
    notice(id, kind, text) {
      emitter.itemUpserted(id, { t: "notice", kind, text });
    },
    plan(id, item) {
      emitter.itemUpserted(id, { ...item, t: "plan" });
    },
    agent(id, item) {
      emitter.itemUpserted(id, { ...item, t: "agent" });
    },
    health(health) {
      emitter.state({ health });
    }
  };
  return emitter;
}
// sdk/src/utils.ts
import { accessSync, constants as fsConstants, statSync } from "fs";
import { homedir } from "os";
import { extname, join, resolve } from "path";
var DEFAULT_WINDOWS_EXTS = [".exe", ".cmd", ".bat", ".com"];
function hasPathSeparator(value) {
  return value.includes("/") || value.includes("\\");
}
function expandHome(value, home) {
  if (value === "~")
    return home;
  if (value.startsWith("~/") || value.startsWith("~\\")) {
    return join(home, value.slice(2));
  }
  return value;
}
function isExecutableFile(filePath, isWindows) {
  try {
    const stats = statSync(filePath);
    if (!stats.isFile())
      return false;
    if (isWindows)
      return true;
    accessSync(filePath, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}
function windowsExtensions(env) {
  const raw = env.PATHEXT ?? env.Pathext;
  if (!raw)
    return DEFAULT_WINDOWS_EXTS;
  const seen = new Set;
  const exts = [];
  for (const part of raw.split(";")) {
    const trimmed = part.trim();
    if (!trimmed)
      continue;
    const lower = trimmed.startsWith(".") ? trimmed.toLowerCase() : `.${trimmed.toLowerCase()}`;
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
function probeCandidatePath(candidate, isWindows, winExts) {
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
function fallbackDirs(home, isWindows, env) {
  if (isWindows) {
    const dirs = [
      join(home, ".bun", "bin"),
      join(home, ".local", "bin"),
      join(home, ".cargo", "bin")
    ];
    const appData = env.APPDATA;
    if (appData)
      dirs.push(join(appData, "npm"));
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
    "/bin"
  ];
}
function findExecutable(binary, opts) {
  const platform = opts?.platform ?? process.platform;
  const isWindows = platform === "win32";
  const pathSep = isWindows ? ";" : ":";
  const env = opts?.env ?? process.env;
  const home = opts?.homeDir ?? env.HOME ?? env.USERPROFILE ?? homedir();
  const winExts = isWindows ? windowsExtensions(env) : [];
  const candidates = [];
  const configured = opts?.configuredPath?.trim();
  if (configured) {
    const expanded = expandHome(configured, home);
    if (hasPathSeparator(expanded)) {
      return probeCandidatePath(expanded, isWindows, winExts);
    }
    candidates.push(expanded);
  }
  for (const name of [binary, ...opts?.alternates ?? []]) {
    const trimmed = name.trim();
    if (trimmed && !candidates.includes(trimmed)) {
      candidates.push(trimmed);
    }
  }
  if (candidates.length === 0)
    return null;
  const rawPath = env.PATH ?? env.Path ?? "";
  const pathDirs = rawPath.split(pathSep).map((dir) => dir.trim().replace(/^"(.*)"$/, "$1")).filter((dir) => dir.length > 0);
  const searchDirs = [];
  const seenDirs = new Set;
  const addDir = (dir) => {
    const expanded = expandHome(dir, home);
    const key = isWindows ? expanded.toLowerCase() : expanded;
    if (expanded && !seenDirs.has(key)) {
      seenDirs.add(key);
      searchDirs.push(expanded);
    }
  };
  for (const dir of pathDirs)
    addDir(dir);
  for (const dir of opts?.extraDirs ?? [])
    addDir(dir);
  for (const dir of fallbackDirs(home, isWindows, env))
    addDir(dir);
  for (const candidate of candidates) {
    const expanded = expandHome(candidate, home);
    if (hasPathSeparator(expanded)) {
      const hit = probeCandidatePath(expanded, isWindows, winExts);
      if (hit)
        return hit;
      continue;
    }
    for (const dir of searchDirs) {
      const hit = probeCandidatePath(join(dir, expanded), isWindows, winExts);
      if (hit)
        return hit;
    }
  }
  return null;
}
var HUNK_HEADER = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/;
var DIFF_FILE_HEADER = /^(?:diff --git |index |--- |\+\+\+ |new file mode |deleted file mode |old mode |new mode |similarity index |rename from |rename to |Binary files )/;
function parseUnifiedDiff(diff) {
  const lines = [];
  let added = 0;
  let removed = 0;
  let oldLine = 1;
  let newLine = 1;
  let seenHunk = false;
  for (const rawLine of diff.split(`
`)) {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    const match = HUNK_HEADER.exec(line);
    if (match) {
      oldLine = Number.parseInt(match[1], 10);
      newLine = Number.parseInt(match[2], 10);
      seenHunk = true;
      continue;
    }
    if (line === "\\ No newline at end of file")
      continue;
    if (!seenHunk && DIFF_FILE_HEADER.test(line))
      continue;
    if (line.length === 0)
      continue;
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
function splitPath(filePath) {
  const slash = Math.max(filePath.lastIndexOf("/"), filePath.lastIndexOf("\\"));
  if (slash < 0)
    return { fileName: filePath, directory: "" };
  return {
    fileName: filePath.slice(slash + 1),
    directory: filePath.slice(0, slash)
  };
}
function parseCliArgs(input) {
  if (!input)
    return [];
  if (Array.isArray(input)) {
    return input.map((item) => String(item));
  }
  const args = [];
  let current = "";
  let inToken = false;
  let quote = null;
  for (let i = 0;i < input.length; i++) {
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
function resolveLocalized(text, locale = "en") {
  if (text == null)
    return "";
  if (typeof text === "string")
    return text;
  if (typeof text !== "object")
    return "";
  const byTag = new Map;
  let first;
  for (const [key, value] of Object.entries(text)) {
    if (typeof value !== "string" || value.length === 0)
      continue;
    const normalizedKey = key.trim().replace(/_/g, "-").toLowerCase();
    if (!normalizedKey)
      continue;
    if (!byTag.has(normalizedKey)) {
      byTag.set(normalizedKey, value);
    }
    if (first === undefined) {
      first = value;
    }
  }
  if (byTag.size === 0)
    return "";
  const normalizedLocale = typeof locale === "string" ? locale.trim().replace(/_/g, "-").toLowerCase() : "";
  if (normalizedLocale.length > 0) {
    let tag = normalizedLocale;
    while (tag.length > 0) {
      const hit = byTag.get(tag);
      if (hit !== undefined)
        return hit;
      const dash = tag.lastIndexOf("-");
      if (dash <= 0)
        break;
      tag = tag.slice(0, dash);
    }
  }
  return byTag.get("en") ?? first ?? "";
}

// sdk/src/index.ts
function defineKernel(def) {
  return def;
}
export {
  PROTOCOL_VERSION,
  createSessionEmitter,
  defineKernel,
  findExecutable,
  parseCliArgs,
  parseUnifiedDiff,
  resolveLocalized,
  splitPath
};
