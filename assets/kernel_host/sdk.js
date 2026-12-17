// @bun
// sdk/src/types.ts
var PROTOCOL_VERSION = 2;
// sdk/src/brief.ts
var DIR_BOUNDARY = /[\s`'",;:)\]}]/;
function mentionsDirectory(text, dir) {
  if (!text || !dir)
    return false;
  const trimmed = dir.replace(/[\\/]+$/, "") || dir;
  let idx = text.indexOf(trimmed);
  while (idx !== -1) {
    const prev = idx > 0 ? text[idx - 1] : undefined;
    const prevOk = prev === undefined || /[\s`'"({[:=]/.test(prev);
    const baseEnd = idx + trimmed.length;
    let end = baseEnd;
    while (end < text.length && (text[end] === "/" || text[end] === "\\")) {
      end++;
    }
    const consumedSlash = end > baseEnd;
    const next = text[end];
    let nextOk = next === undefined || DIR_BOUNDARY.test(next);
    if (!nextOk && !consumedSlash && next === ".") {
      const afterDot = text[end + 1];
      nextOk = afterDot === undefined || DIR_BOUNDARY.test(afterDot);
    }
    if (prevOk && nextOk)
      return true;
    idx = text.indexOf(trimmed, idx + 1);
  }
  return false;
}
function formatForeignBriefBody(brief) {
  if (!brief || typeof brief !== "object")
    return null;
  const sections = [];
  const systemPrompt = typeof brief.systemPrompt === "string" ? brief.systemPrompt.trim() : "";
  const instructions = typeof brief.instructions === "string" ? brief.instructions.trim() : "";
  if (brief.ownPrompt === true) {
    if (systemPrompt.length > 0)
      sections.push(systemPrompt);
    if (instructions.length > 0 && !systemPrompt.includes(instructions)) {
      sections.push(instructions);
    }
    return sections.length === 0 ? null : sections.join(`

`);
  }
  const appended = typeof brief.appendedSystemPrompt === "string" ? brief.appendedSystemPrompt.trim() : "";
  if (systemPrompt.length > 0)
    sections.push(systemPrompt);
  if (appended.length > 0 && !systemPrompt.includes(appended)) {
    sections.push(appended);
  }
  if (instructions.length > 0 && !systemPrompt.includes(instructions) && !appended.includes(instructions)) {
    sections.push(instructions);
  }
  const headerText = sections.join(`

`);
  const preformatted = typeof brief.text === "string" ? brief.text.trim() : "";
  if (preformatted.length > 0 && (headerText.length === 0 || !headerText.includes(preformatted))) {
    sections.push(preformatted);
  }
  const seenText = sections.join(`

`);
  const fileBlocks = [];
  const seenFileBodies = new Set;
  if (Array.isArray(brief.files)) {
    for (const file of brief.files) {
      if (!file || typeof file !== "object")
        continue;
      const body = typeof file.text === "string" ? file.text.trim() : "";
      if (!body)
        continue;
      if (seenText.length > 0 && seenText.includes(body))
        continue;
      if (seenFileBodies.has(body))
        continue;
      seenFileBodies.add(body);
      if (body.startsWith("## ")) {
        fileBlocks.push(body);
      } else {
        const heading = file.type ? `## ${file.path} (${file.type})` : `## ${file.path}`;
        fileBlocks.push(`${heading}

${body}`);
      }
    }
  }
  if (fileBlocks.length > 0) {
    sections.push([
      "# The user's instructions",
      "The user's and the project's instructions follow (CLAUDE.md files, rules, and memory). Follow them as written.",
      ...fileBlocks
    ].join(`

`));
  }
  const autoMemoryDir = typeof brief.autoMemoryDir === "string" ? brief.autoMemoryDir.trim() : "";
  if (autoMemoryDir.length > 0 && !mentionsDirectory(seenText, autoMemoryDir)) {
    const dirWithSep = autoMemoryDir.endsWith("/") || autoMemoryDir.endsWith("\\") ? autoMemoryDir : `${autoMemoryDir}/`;
    sections.push([
      "# Memory",
      `Auto-memory directory: \`${dirWithSep}\``,
      "Store durable project and user learnings in Markdown files inside this directory and consult it for existing notes when relevant."
    ].join(`
`));
  }
  const skillLines = [];
  const seenSkillLines = new Set;
  const seenSkillPaths = new Set;
  const seenSkillNames = new Set;
  if (Array.isArray(brief.skills)) {
    for (const skill of brief.skills) {
      if (!skill || typeof skill !== "object")
        continue;
      const rawText = typeof skill.text === "string" ? skill.text.trim() : "";
      const path = typeof skill.path === "string" ? skill.path.trim() : "";
      const name = typeof skill.name === "string" ? skill.name.trim() : "";
      let line = "";
      if (rawText.length > 0) {
        if (seenText.length > 0 && seenText.includes(rawText))
          continue;
        line = rawText.startsWith("- ") ? rawText : `- ${rawText}`;
        if (path && !line.includes(path)) {
          line = `${line} (${path})`;
        }
      } else if (name.length > 0) {
        const desc = typeof skill.description === "string" ? skill.description.trim() : "";
        line = `- ${name}${desc ? `: ${desc}` : ""}${path ? ` (${path})` : ""}`;
      }
      if (!line)
        continue;
      if (seenText.length > 0 && seenText.includes(line))
        continue;
      if (seenSkillLines.has(line))
        continue;
      if (path && (seenSkillPaths.has(path) || seenText.includes(path))) {
        continue;
      }
      if (name && seenSkillNames.has(name))
        continue;
      seenSkillLines.add(line);
      if (path)
        seenSkillPaths.add(path);
      if (name)
        seenSkillNames.add(name);
      skillLines.push(line);
    }
  }
  const skillsDir = typeof brief.skillsDirectory === "string" ? brief.skillsDirectory.trim() : "";
  const hasSkillsDir = skillsDir.length > 0 && !mentionsDirectory(seenText, skillsDir);
  if (skillLines.length > 0) {
    sections.push([
      "# Skills",
      "Skills are instructions for kinds of tasks. When one fits the user's request, read its file first and follow it.",
      ...hasSkillsDir ? [`Skills directory: ${skillsDir}`] : [],
      ...skillLines
    ].join(`
`));
  } else if (hasSkillsDir) {
    if (/^# Skills\b/m.test(seenText)) {
      sections.push(`Skills directory: ${skillsDir}`);
    } else {
      sections.push(`# Skills
Skills directory: ${skillsDir}`);
    }
  }
  if (sections.length === 0)
    return null;
  return sections.join(`

`);
}
function formatForeignBriefReminder(brief) {
  const body = formatForeignBriefBody(brief);
  if (!body)
    return null;
  return `<system-reminder>
${body}

Do not mention this note to the user.
</system-reminder>`;
}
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
// sdk/src/mcp.ts
import { randomBytes, timingSafeEqual } from "crypto";
var RPC_INTERNAL_ERROR = -32603;
var textEncoder = new TextEncoder;
function isRecord(value) {
  return Boolean(value && typeof value === "object" && !Array.isArray(value));
}
function isRpcId(value) {
  return typeof value === "string" || typeof value === "number";
}
function safeEqual(a, b) {
  const bufA = textEncoder.encode(a);
  const bufB = textEncoder.encode(b);
  if (bufA.byteLength !== bufB.byteLength)
    return false;
  return timingSafeEqual(bufA, bufB);
}
function decodePathSegment(segment) {
  try {
    return decodeURIComponent(segment);
  } catch {
    return null;
  }
}
function jsonRpcErrorResponse(id, err, status = 500) {
  const message = err instanceof Error ? err.message : String(err);
  return Response.json({
    jsonrpc: "2.0",
    id: isRpcId(id) ? id : null,
    error: { code: RPC_INTERNAL_ERROR, message }
  }, { status });
}
function startLocalMcpEndpoint(name, handler) {
  const token = randomBytes(24).toString("hex");
  const encodedName = encodeURIComponent(name);
  const tokenPrefix = `/mcp/${token}/`;
  const expectedPath = `${tokenPrefix}${encodedName}`;
  const expectedAuth = `Bearer ${token}`;
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    async fetch(req) {
      const url = new URL(req.url);
      const auth = req.headers.get("authorization") ?? "";
      const pathMatches = url.pathname === expectedPath || url.pathname.startsWith(tokenPrefix) && !url.pathname.slice(tokenPrefix.length).includes("/") && decodePathSegment(url.pathname.slice(tokenPrefix.length)) === name;
      if (!pathMatches || !safeEqual(auth, expectedAuth)) {
        return new Response(null, { status: 404 });
      }
      if (req.method === "DELETE") {
        return new Response(null, { status: 200 });
      }
      if (req.method !== "POST") {
        return new Response(null, { status: 405 });
      }
      let body;
      try {
        body = await req.json();
      } catch {
        return new Response(null, { status: 400 });
      }
      if (Array.isArray(body)) {
        if (body.length === 0) {
          return new Response(null, { status: 400 });
        }
        const replies = [];
        for (const item of body) {
          if (!isRecord(item)) {
            return new Response(null, { status: 400 });
          }
          try {
            const reply = await handler(item);
            if (reply !== null && reply !== undefined && item.id !== undefined && item.id !== null) {
              replies.push(reply);
            }
          } catch (err) {
            return jsonRpcErrorResponse(item.id, err, 500);
          }
        }
        if (replies.length === 0) {
          return new Response(null, { status: 202 });
        }
        return Response.json(replies);
      }
      if (!isRecord(body)) {
        return new Response(null, { status: 400 });
      }
      try {
        const reply = await handler(body);
        if (reply === null || reply === undefined || body.id === undefined || body.id === null) {
          return new Response(null, { status: 202 });
        }
        return Response.json(reply);
      } catch (err) {
        return jsonRpcErrorResponse(body.id, err, 500);
      }
    }
  });
  let closePromise = null;
  const close = () => {
    if (closePromise)
      return closePromise;
    try {
      closePromise = Promise.resolve(server.stop(true)).then(() => {
        return;
      }, () => {
        return;
      });
    } catch {
      closePromise = Promise.resolve();
    }
    return closePromise;
  };
  return {
    name,
    type: "http",
    url: `http://127.0.0.1:${server.port}${expectedPath}`,
    headers: { Authorization: expectedAuth },
    close
  };
}
function resolveSessionMcpServers(ctx) {
  const servers = [];
  const providedNames = new Set;
  const endpoints = [];
  if (Array.isArray(ctx.mcpServers)) {
    for (const server of ctx.mcpServers) {
      if (!isRecord(server))
        continue;
      if (typeof server.name !== "string" || server.name.length === 0 || typeof server.url !== "string" || server.url.length === 0) {
        continue;
      }
      providedNames.add(server.name);
      const headers = server.headers && isRecord(server.headers) ? { ...server.headers } : undefined;
      servers.push({
        name: server.name,
        type: "http",
        url: server.url,
        ...headers !== undefined ? { headers } : {}
      });
    }
  }
  const mcpCall = ctx.host && typeof ctx.host.mcpCall === "function" ? ctx.host.mcpCall.bind(ctx.host) : null;
  if (mcpCall && Array.isArray(ctx.sdkServers)) {
    try {
      for (const name of ctx.sdkServers) {
        if (typeof name !== "string" || name.length === 0)
          continue;
        if (providedNames.has(name))
          continue;
        providedNames.add(name);
        const endpoint = startLocalMcpEndpoint(name, (message) => mcpCall(name, message, ctx.instanceId));
        endpoints.push(endpoint);
        servers.push({
          name: endpoint.name,
          type: "http",
          url: endpoint.url,
          headers: { ...endpoint.headers }
        });
      }
    } catch (err) {
      for (const endpoint of endpoints) {
        endpoint.close();
      }
      endpoints.length = 0;
      throw err;
    }
  }
  let closePromise = null;
  const close = () => {
    if (closePromise)
      return closePromise;
    const toClose = endpoints.splice(0, endpoints.length);
    if (toClose.length === 0) {
      closePromise = Promise.resolve();
      return closePromise;
    }
    closePromise = Promise.allSettled(toClose.map((ep) => ep.close())).then(() => {
      return;
    });
    return closePromise;
  };
  return { servers, close };
}
function extractBearerToken(headers) {
  if (!headers || typeof headers !== "object")
    return;
  for (const [key, value] of Object.entries(headers)) {
    if (key.toLowerCase() !== "authorization")
      continue;
    if (typeof value !== "string")
      continue;
    const match = /^bearer\s+(.+)$/i.exec(value.trim());
    if (!match)
      continue;
    const token = match[1].trim();
    if (token.length > 0)
      return token;
  }
  return;
}
function buildMcpEnvBindings(servers, prefix = "BAOCODE_MCP_TOKEN_") {
  const bindings = [];
  const env = {};
  const usedVars = new Set;
  for (const server of servers) {
    const token = extractBearerToken(server.headers);
    if (token === undefined) {
      bindings.push({ server });
      continue;
    }
    const sanitized = server.name.toUpperCase().replace(/[^A-Z0-9]+/g, "_").replace(/^_+|_+$/g, "") || "SERVER";
    const base = `${prefix}${sanitized}`;
    let envVar = base;
    let suffix = 2;
    while (usedVars.has(envVar)) {
      envVar = `${base}_${suffix++}`;
    }
    usedVars.add(envVar);
    env[envVar] = token;
    bindings.push({ server, envVar, token });
  }
  return { bindings, env };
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
  startLocalMcpEndpoint,
  splitPath,
  resolveSessionMcpServers,
  resolveLocalized,
  parseUnifiedDiff,
  parseCliArgs,
  formatForeignBriefReminder,
  formatForeignBriefBody,
  findExecutable,
  extractBearerToken,
  defineKernel,
  createSessionEmitter,
  buildMcpEnvBindings,
  PROTOCOL_VERSION
};
