// @bun
// sdk/src/types.ts
var PROTOCOL_VERSION = 2;
// sdk/src/balancer.ts
var BUILTIN_ACCOUNT_BALANCE_STRATEGIES = Object.freeze({
  manual: {
    id: "manual",
    label: {
      en: "Manual",
      zh: "\u624B\u52A8\u6307\u5B9A",
      vi: "Th\u1EE7 c\xF4ng"
    },
    description: {
      en: "Always use the selected active account without automatic switching.",
      zh: "\u59CB\u7EC8\u4F7F\u7528\u5F53\u524D\u624B\u52A8\u9009\u4E2D\u7684\u8D26\u53F7\uFF0C\u4E0D\u81EA\u52A8\u5207\u6362\u3002",
      vi: "Lu\xF4n d\xF9ng t\xE0i kho\u1EA3n \u0111ang ch\u1ECDn m\xE0 kh\xF4ng t\u1EF1 \u0111\u1ED9ng chuy\u1EC3n."
    }
  },
  "fill-first": {
    id: "fill-first",
    label: {
      en: "Fill first",
      zh: "\u4F18\u5148\u7528\u5B8C\u7B2C\u4E00\u4E2A",
      vi: "D\xF9ng h\u1EBFt t\xE0i kho\u1EA3n \u0111\u1EA7u"
    },
    description: {
      en: "Use the first available account in order until it hits its limit, then move to the next.",
      zh: "\u6309\u987A\u5E8F\u4F18\u5148\u4F7F\u7528\u7B2C\u4E00\u4E2A\u53EF\u7528\u8D26\u53F7\uFF0C\u8FBE\u5230\u9650\u989D\u540E\u518D\u5207\u6362\u5230\u4E0B\u4E00\u4E2A\u3002",
      vi: "D\xF9ng t\xE0i kho\u1EA3n kh\u1EA3 d\u1EE5ng \u0111\u1EA7u ti\xEAn theo th\u1EE9 t\u1EF1 cho t\u1EDBi khi h\u1EBFt h\u1EA1n m\u1EE9c r\u1ED3i chuy\u1EC3n sang t\xE0i kho\u1EA3n ti\u1EBFp theo."
    }
  },
  "round-robin": {
    id: "round-robin",
    label: {
      en: "Round robin",
      zh: "\u8F6E\u8BE2\u5206\u914D",
      vi: "Xoay v\xF2ng"
    },
    description: {
      en: "Assign each new conversation to the next enabled account and keep it sticky.",
      zh: "\u4E3A\u6BCF\u4E2A\u65B0\u5BF9\u8BDD\u8F6E\u6D41\u5206\u914D\u4E0B\u4E00\u4E2A\u53EF\u7528\u8D26\u53F7\uFF0C\u5E76\u5728\u540C\u4E00\u5BF9\u8BDD\u5185\u4FDD\u6301\u7C98\u6027\u3002",
      vi: "G\xE1n m\u1ED7i cu\u1ED9c tr\xF2 chuy\u1EC7n m\u1EDBi cho t\xE0i kho\u1EA3n kh\u1EA3 d\u1EE5ng ti\u1EBFp theo v\xE0 gi\u1EEF c\u1ED1 \u0111\u1ECBnh trong phi\xEAn."
    }
  },
  "most-remaining": {
    id: "most-remaining",
    label: {
      en: "Most remaining",
      zh: "\u5269\u4F59\u989D\u5EA6\u6700\u591A",
      vi: "C\xF2n nhi\u1EC1u h\u1EA1n m\u1EE9c nh\u1EA5t"
    },
    description: {
      en: "Pick the enabled account with the highest remaining quota for each new conversation.",
      zh: "\u4E3A\u6BCF\u4E2A\u65B0\u5BF9\u8BDD\u4F18\u5148\u9009\u62E9\u5F53\u524D\u5269\u4F59\u989D\u5EA6\u6700\u9AD8\u7684\u53EF\u7528\u8D26\u53F7\u3002",
      vi: "Ch\u1ECDn t\xE0i kho\u1EA3n kh\u1EA3 d\u1EE5ng c\xF2n nhi\u1EC1u h\u1EA1n m\u1EE9c nh\u1EA5t cho m\u1ED7i cu\u1ED9c tr\xF2 chuy\u1EC7n m\u1EDBi."
    }
  }
});
function isBuiltinBalanceStrategy(id) {
  return Object.prototype.hasOwnProperty.call(BUILTIN_ACCOUNT_BALANCE_STRATEGIES, id);
}
function buildBalanceOptions(manifest) {
  const seen = new Set;
  const out = [];
  const builtinIds = manifest?.strategies && manifest.strategies.length > 0 ? manifest.strategies : ["manual"];
  for (const id of builtinIds) {
    if (!isBuiltinBalanceStrategy(id) || seen.has(id))
      continue;
    seen.add(id);
    out.push(BUILTIN_ACCOUNT_BALANCE_STRATEGIES[id]);
  }
  for (const custom of manifest?.customStrategies ?? []) {
    const id = custom.id.trim();
    if (!id || seen.has(id))
      continue;
    seen.add(id);
    out.push({
      ...custom,
      id,
      custom: true
    });
  }
  return out;
}
function isAccountAvailable(account, nowMs = Date.now()) {
  if (!account.enabled)
    return false;
  if (account.status === "signedOut")
    return false;
  if (typeof account.limitedUntil === "number" && Number.isFinite(account.limitedUntil) && account.limitedUntil > nowMs) {
    return false;
  }
  return true;
}
function defaultAccountUsedFraction(account, nowMs = Date.now()) {
  const groups = account.quotaGroups;
  if (!groups || groups.length === 0)
    return null;
  let maxUsed = null;
  for (const group of groups) {
    for (const bucket of group.buckets) {
      if (!Number.isFinite(bucket.remainingFraction))
        continue;
      let used = Math.max(0, Math.min(1, 1 - bucket.remainingFraction));
      if (bucket.resetTime) {
        const resetMs = Date.parse(bucket.resetTime);
        if (Number.isFinite(resetMs) && resetMs <= nowMs) {
          used = 0;
        }
      }
      if (maxUsed === null || used > maxUsed) {
        maxUsed = used;
      }
    }
  }
  return maxUsed;
}

class AccountBalancer {
  static maxRememberedSessions = 2000;
  sticky = new Map;
  customResolvers = new Map;
  turn = 0;
  constructor(customResolvers) {
    if (customResolvers) {
      for (const [id, fn] of Object.entries(customResolvers)) {
        this.registerStrategy(id, fn);
      }
    }
  }
  registerStrategy(id, resolver) {
    const trimmed = id.trim();
    if (!trimmed)
      return;
    this.customResolvers.set(trimmed, resolver);
  }
  pick(opts) {
    return this.choose(opts, true);
  }
  peek(opts) {
    return this.choose(opts, false);
  }
  forgetAccount(accountId) {
    for (const [sessionId, bound] of this.sticky) {
      if (bound === accountId) {
        this.sticky.delete(sessionId);
      }
    }
  }
  forgetSession(sessionId) {
    this.sticky.delete(sessionId);
  }
  reset() {
    this.sticky.clear();
    this.turn = 0;
  }
  choose(opts, take) {
    const nowMs = opts.nowMs ?? Date.now();
    const excluded = opts.exclude instanceof Set ? opts.exclude : new Set(opts.exclude ?? []);
    const checkAvailable = opts.isAvailable ?? ((account, _model, now) => isAccountAvailable(account, now));
    const evalUsed = opts.usedFraction ?? ((account, _model, now) => defaultAccountUsedFraction(account, now));
    const available = opts.accounts.filter((account) => !excluded.has(account.id) && checkAvailable(account, opts.model, nowMs));
    const strategy = (opts.strategy || "manual").trim() || "manual";
    const custom = this.customResolvers.get(strategy);
    if (custom) {
      const raw = custom({
        accounts: opts.accounts,
        available,
        activeAccountId: opts.activeAccountId,
        sessionId: opts.sessionId,
        model: opts.model,
        nowMs,
        usedFraction: (account) => evalUsed(account, opts.model, nowMs)
      });
      if (raw === null) {
        return { accountId: null, strategy };
      }
      const res = typeof raw === "string" ? { accountId: raw, strategy } : { ...raw, strategy: raw.strategy ?? strategy };
      if (take && opts.sessionId && res.accountId) {
        this.remember(opts.sessionId, res.accountId);
      }
      return res;
    }
    if (available.length === 0) {
      return { accountId: null, strategy, reason: "no_available_account" };
    }
    if (strategy === "manual") {
      const active = opts.activeAccountId ? available.find((a) => a.id === opts.activeAccountId) : undefined;
      if (active) {
        return { accountId: active.id, strategy };
      }
      const explicit = opts.activeAccountId ? opts.accounts.find((a) => a.id === opts.activeAccountId && !excluded.has(a.id) && a.enabled && a.status !== "signedOut") : undefined;
      if (explicit) {
        return { accountId: explicit.id, strategy };
      }
      return { accountId: available[0].id, strategy };
    }
    if (strategy === "fill-first") {
      return { accountId: available[0].id, strategy };
    }
    if (opts.sessionId) {
      const kept = this.sticky.get(opts.sessionId);
      if (kept) {
        const hit = available.find((a) => a.id === kept);
        if (hit) {
          return { accountId: hit.id, strategy, reason: "sticky" };
        }
      }
    }
    let picked;
    if (strategy === "most-remaining") {
      picked = available.reduce((best, next) => {
        const bestUsed = evalUsed(best, opts.model, nowMs) ?? 0;
        const nextUsed = evalUsed(next, opts.model, nowMs) ?? 0;
        return nextUsed < bestUsed ? next : best;
      });
    } else {
      const idx = this.turn % available.length;
      if (take)
        this.turn++;
      picked = available[idx];
    }
    if (take && opts.sessionId) {
      this.remember(opts.sessionId, picked.id);
    }
    return { accountId: picked.id, strategy };
  }
  remember(sessionId, accountId) {
    this.sticky.delete(sessionId);
    this.sticky.set(sessionId, accountId);
    if (this.sticky.size > AccountBalancer.maxRememberedSessions) {
      const oldest = this.sticky.keys().next().value;
      if (oldest !== undefined) {
        this.sticky.delete(oldest);
      }
    }
  }
}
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
        name: info.name,
        resetThread: info.resetThread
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
// sdk/src/process.ts
import { dlopen, FFIType } from "bun:ffi";
var WIN32_TASKKILL_TIMEOUT_MS = 4000;
var DEFAULT_GRACE_MS = 1500;
var FORCE_EXIT_WAIT_MS = 500;
var TRACKED_PROCESSES_KEY = Symbol.for("baocode.kernel.trackedProcesses");
var trackedProcesses = (() => {
  const g = globalThis;
  const existing = g[TRACKED_PROCESSES_KEY];
  if (existing instanceof Map) {
    return existing;
  }
  const map = new Map;
  g[TRACKED_PROCESSES_KEY] = map;
  return map;
})();
var posixPgrpAttempted = false;
var posixPgrpLib = null;
var cachedOwnPgid = null;
function loadPosixPgrpLib() {
  if (process.platform === "win32")
    return null;
  if (posixPgrpAttempted)
    return posixPgrpLib;
  posixPgrpAttempted = true;
  const candidates = process.platform === "darwin" ? ["libSystem.B.dylib"] : ["libc.so.6", "libc.musl-x86_64.so.1", "libc.musl-aarch64.so.1", null];
  for (const name of candidates) {
    try {
      const lib = dlopen(name, {
        setpgid: { args: [FFIType.i32, FFIType.i32], returns: FFIType.i32 },
        getpgrp: { args: [], returns: FFIType.i32 }
      });
      posixPgrpLib = {
        setpgid: (p, g) => lib.symbols.setpgid(p, g),
        getpgrp: () => lib.symbols.getpgrp()
      };
      return posixPgrpLib;
    } catch {}
  }
  return null;
}
function getOwnProcessGroupId() {
  if (process.platform === "win32")
    return null;
  const lib = loadPosixPgrpLib();
  if (!lib)
    return cachedOwnPgid;
  try {
    const pgid = lib.getpgrp();
    if (pgid > 1) {
      cachedOwnPgid = pgid;
      return pgid;
    }
  } catch {}
  return cachedOwnPgid;
}
function enterOwnProcessGroup() {
  if (process.platform === "win32")
    return null;
  const lib = loadPosixPgrpLib();
  if (!lib)
    return null;
  try {
    const before = lib.getpgrp();
    if (before === process.pid) {
      cachedOwnPgid = before;
      return before;
    }
    const rc = lib.setpgid(0, 0);
    const after = lib.getpgrp();
    if (rc === 0 || after === process.pid) {
      cachedOwnPgid = after > 1 ? after : process.pid;
      return cachedOwnPgid;
    }
    if (before > 1)
      cachedOwnPgid = before;
  } catch {}
  return null;
}
function isSafeExternalPgid(pgid, ownPgid = getOwnProcessGroupId()) {
  if (process.platform === "win32")
    return false;
  if (!Number.isInteger(pgid) || pgid <= 1)
    return false;
  if (pgid === process.pid)
    return false;
  if (process.ppid > 1 && pgid === process.ppid)
    return false;
  if (ownPgid === null || !Number.isInteger(ownPgid) || ownPgid <= 1 || pgid === ownPgid) {
    return false;
  }
  return true;
}
function isSinglePidAlive(pid) {
  if (process.platform === "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    const code = err?.code;
    return code === "EPERM";
  }
}
function hasSubprocessExited(proc) {
  return proc.exitCode !== null || proc.signalCode !== null;
}
function killProcessGroupSafe(pgid, signal = "SIGTERM") {
  if (!isSafeExternalPgid(pgid))
    return false;
  try {
    process.kill(-pgid, signal);
    return true;
  } catch {
    return false;
  }
}
function isProcessGroupAlive(pgid) {
  if (!isSafeExternalPgid(pgid))
    return false;
  try {
    process.kill(-pgid, 0);
    return true;
  } catch (err) {
    const code = err?.code;
    return code === "EPERM";
  }
}
async function settledWithin(promise, ms) {
  if (ms <= 0)
    return false;
  let timer;
  try {
    return await Promise.race([
      promise.then(() => true, () => true),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve(false), ms);
        timer.unref?.();
      })
    ]);
  } finally {
    if (timer !== undefined)
      clearTimeout(timer);
  }
}
async function killWindowsProcessTree(pid, timeoutMs = WIN32_TASKKILL_TIMEOUT_MS) {
  if (process.platform !== "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    const killer = Bun.spawn(["taskkill", "/pid", String(pid), "/T", "/F"], {
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
      windowsHide: true
    });
    const settled = await settledWithin(killer.exited, timeoutMs);
    if (!settled) {
      try {
        killer.kill();
      } catch {}
      return false;
    }
    return await killer.exited.catch(() => -1) === 0;
  } catch {
    return false;
  }
}
function trackManagedProcess(proc, opts) {
  const pid = proc.pid;
  if (!Number.isInteger(pid) || pid <= 1)
    return () => {};
  const detached = opts?.detached ?? process.platform !== "win32";
  const record = {
    pid,
    proc,
    detached,
    exited: false
  };
  trackedProcesses.set(pid, record);
  proc.exited.catch(() => -1).finally(() => {
    record.exited = true;
    const current = trackedProcesses.get(pid);
    if (current !== record)
      return;
    const hasLeaderlessOrphanGroup = process.platform !== "win32" && detached && !isSinglePidAlive(pid) && isProcessGroupAlive(pid);
    if (!hasLeaderlessOrphanGroup) {
      trackedProcesses.delete(pid);
    }
  });
  return () => {
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
  };
}
function getTrackedProcessCount() {
  return trackedProcesses.size;
}
function spawnProcessTree(cmd, options) {
  const isWindows = process.platform === "win32";
  const spawnOptions = {
    ...options,
    windowsHide: options?.windowsHide ?? true
  };
  let detached = false;
  if (!isWindows) {
    detached = options?.detached ?? true;
    spawnOptions.detached = detached;
  } else {
    delete spawnOptions.detached;
  }
  const proc = Bun.spawn(cmd, spawnOptions);
  trackManagedProcess(proc, { detached });
  return proc;
}
function listPosixDescendantsSync(rootPid) {
  if (process.platform === "win32" || !Number.isInteger(rootPid) || rootPid <= 1) {
    return [];
  }
  try {
    const res = Bun.spawnSync(["ps", "-eo", "pid=,ppid="], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "ignore"
    });
    if (res.exitCode !== 0)
      return [];
    const text = new TextDecoder().decode(res.stdout);
    const childrenByParent = new Map;
    for (const rawLine of text.split(`
`)) {
      const line = rawLine.trim();
      if (!line)
        continue;
      const parts = line.split(/\s+/);
      if (parts.length < 2)
        continue;
      const child = Number.parseInt(parts[0], 10);
      const parent = Number.parseInt(parts[1], 10);
      if (!Number.isInteger(child) || !Number.isInteger(parent) || child <= 1 || child === process.pid) {
        continue;
      }
      const list = childrenByParent.get(parent);
      if (list)
        list.push(child);
      else
        childrenByParent.set(parent, [child]);
    }
    const out = [];
    const visited = new Set([rootPid]);
    const queue = [rootPid];
    for (let head = 0;head < queue.length; head++) {
      const cur = queue[head];
      const children = childrenByParent.get(cur);
      if (!children)
        continue;
      for (const child of children) {
        if (!visited.has(child)) {
          visited.add(child);
          out.push(child);
          queue.push(child);
        }
      }
    }
    return out;
  } catch {
    return [];
  }
}
async function terminateProcessTree(proc, opts) {
  const pid = proc.pid;
  const candidate = trackedProcesses.get(pid);
  const record = candidate?.proc === proc ? candidate : undefined;
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const force = opts?.force === true;
  const detached = opts?.detached ?? record?.detached ?? process.platform !== "win32";
  const alreadyExited = hasSubprocessExited(proc) || record?.exited === true;
  if (alreadyExited && !record) {
    return true;
  }
  if (alreadyExited && record) {
    if (process.platform === "win32") {
      trackedProcesses.delete(pid);
      return true;
    }
    if (detached && isSafeExternalPgid(pid) && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, force ? "SIGKILL" : "SIGTERM");
      if (!force) {
        const deadline = Date.now() + Math.min(graceMs, 400);
        while (Date.now() < deadline && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
          await Bun.sleep(25);
        }
        if (!isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
          killProcessGroupSafe(pid, "SIGKILL");
        }
      }
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return true;
  }
  const closeStdinQuietly = () => {
    if (opts?.closeStdin) {
      try {
        Promise.resolve(opts.closeStdin()).catch(() => {});
      } catch {}
      return;
    }
    const stdin = proc.stdin;
    if (stdin && typeof stdin !== "number" && typeof stdin.end === "function") {
      try {
        Promise.resolve(stdin.end()).catch(() => {});
      } catch {}
    }
  };
  if (process.platform === "win32") {
    const killed = await killWindowsProcessTree(pid);
    closeStdinQuietly();
    let dead = killed && await settledWithin(proc.exited, graceMs);
    if (!dead && !hasSubprocessExited(proc)) {
      try {
        proc.kill();
      } catch {}
      dead = await settledWithin(proc.exited, graceMs);
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }
  closeStdinQuietly();
  const useGroupKill = detached && isSafeExternalPgid(pid);
  const initialSignal = force ? "SIGKILL" : "SIGTERM";
  const preDescendants = useGroupKill ? [] : listPosixDescendantsSync(pid);
  for (let i = preDescendants.length - 1;i >= 0; i--) {
    try {
      process.kill(preDescendants[i], initialSignal);
    } catch {}
  }
  if (useGroupKill) {
    killProcessGroupSafe(pid, initialSignal);
  }
  try {
    proc.kill(initialSignal);
  } catch {}
  if (force) {
    const dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    const canKillGroup = useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
    if (canKillGroup) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (trackedProcesses.get(pid) === record && (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }
  let dead = await settledWithin(proc.exited, graceMs);
  if (dead && useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
    const deadline = Date.now() + Math.min(graceMs, 400);
    while (Date.now() < deadline && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      await Bun.sleep(25);
    }
  }
  const groupSurvivors = useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
  const remainingDescendants = useGroupKill || dead ? [] : listPosixDescendantsSync(pid);
  if (!dead || groupSurvivors || remainingDescendants.length > 0) {
    for (let i = remainingDescendants.length - 1;i >= 0; i--) {
      try {
        process.kill(remainingDescendants[i], "SIGKILL");
      } catch {}
    }
    if (!dead) {
      for (let i = preDescendants.length - 1;i >= 0; i--) {
        try {
          process.kill(preDescendants[i], "SIGKILL");
        } catch {}
      }
    }
    if (groupSurvivors) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (!dead) {
      try {
        proc.kill("SIGKILL");
      } catch {}
      dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    }
  }
  if (trackedProcesses.get(pid) === record && (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))) {
    trackedProcesses.delete(pid);
  }
  return dead;
}
function killProcessTreeBestEffort(proc, opts) {
  const pid = proc.pid;
  const candidate = trackedProcesses.get(pid);
  const record = candidate?.proc === proc ? candidate : undefined;
  const signal = opts?.signal ?? "SIGTERM";
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const detached = opts?.detached ?? record?.detached ?? process.platform !== "win32";
  const alreadyExited = hasSubprocessExited(proc) || record?.exited === true;
  if (alreadyExited) {
    if (process.platform !== "win32" && record && detached && isSafeExternalPgid(pid) && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, signal);
    }
    return;
  }
  if (process.platform === "win32") {
    killWindowsProcessTree(pid).then((killed) => {
      if (!killed && !hasSubprocessExited(proc)) {
        try {
          proc.kill();
        } catch {}
      }
    });
    return;
  }
  const useGroupKill = detached && isSafeExternalPgid(pid);
  if (useGroupKill) {
    killProcessGroupSafe(pid, signal);
  } else {
    const descendants = listPosixDescendantsSync(pid);
    for (let i = descendants.length - 1;i >= 0; i--) {
      try {
        process.kill(descendants[i], signal);
      } catch {}
    }
  }
  try {
    proc.kill(signal);
  } catch {}
  if (signal !== "SIGKILL" && graceMs > 0) {
    const timer = setTimeout(() => {
      const rootExited = hasSubprocessExited(proc) || record?.exited === true;
      const groupAlive = useGroupKill && (!rootExited || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
      if (rootExited && !groupAlive)
        return;
      if (groupAlive) {
        killProcessGroupSafe(pid, "SIGKILL");
      } else if (!rootExited) {
        for (const desc of listPosixDescendantsSync(pid).reverse()) {
          try {
            process.kill(desc, "SIGKILL");
          } catch {}
        }
      }
      if (!rootExited) {
        try {
          proc.kill("SIGKILL");
        } catch {}
      }
    }, graceMs);
    timer.unref?.();
  }
}
function killProcessTreeSync(pid, opts) {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid)
    return;
  const leaderExited = opts?.leaderExited === true;
  if (process.platform === "win32") {
    if (leaderExited)
      return;
    try {
      Bun.spawnSync(["taskkill", "/pid", String(pid), "/T", "/F"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
        windowsHide: true
      });
    } catch {
      try {
        process.kill(pid);
      } catch {}
    }
    return;
  }
  const detached = opts?.detached ?? true;
  const useGroupKill = detached && isSafeExternalPgid(pid);
  if (leaderExited) {
    if (useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    return;
  }
  if (useGroupKill) {
    killProcessGroupSafe(pid, "SIGKILL");
  } else {
    for (const desc of listPosixDescendantsSync(pid).reverse()) {
      try {
        process.kill(desc, "SIGKILL");
      } catch {}
    }
  }
  try {
    process.kill(pid, "SIGKILL");
  } catch {}
}
async function terminateAllTrackedProcesses(graceMs = DEFAULT_GRACE_MS) {
  const records = [...trackedProcesses.values()];
  if (records.length === 0)
    return;
  await Promise.allSettled(records.map(async (record) => {
    await terminateProcessTree(record.proc, {
      graceMs,
      detached: record.detached
    });
  }));
}
function killAllTrackedProcessesSync() {
  const records = [...trackedProcesses.values()];
  trackedProcesses.clear();
  for (const record of records) {
    const leaderExited = record.exited || hasSubprocessExited(record.proc);
    if (leaderExited) {
      if (process.platform !== "win32" && record.detached && !isSinglePidAlive(record.pid) && isProcessGroupAlive(record.pid)) {
        killProcessTreeSync(record.pid, { detached: true, leaderExited: true });
      }
      continue;
    }
    killProcessTreeSync(record.pid, { detached: record.detached });
  }
}
// sdk/src/utils.ts
import { accessSync, constants as fsConstants, readFileSync, statSync } from "fs";
import { homedir } from "os";
import { basename, dirname, extname, join, resolve } from "path";
var DEFAULT_WINDOWS_EXTS = [".exe", ".cmd", ".bat", ".com"];
var WINDOWS_SCRIPT_EXTS = new Set([".js", ".mjs", ".cjs"]);
function readEnvCaseInsensitive(env, name) {
  if (env[name] !== undefined)
    return env[name];
  const upper = name.toUpperCase();
  for (const [key, value] of Object.entries(env)) {
    if (key.toUpperCase() === upper && value !== undefined) {
      return value;
    }
  }
  return;
}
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
  const raw = readEnvCaseInsensitive(env, "PATHEXT");
  if (!raw)
    return DEFAULT_WINDOWS_EXTS;
  const seen = new Set;
  const exts = [];
  for (const part of raw.split(";")) {
    const trimmed = part.trim();
    if (!trimmed)
      continue;
    const withDot = trimmed.startsWith(".") ? trimmed : `.${trimmed}`;
    const lower = withDot.toLowerCase();
    if (!seen.has(lower)) {
      seen.add(lower);
      exts.push(lower);
    }
    if (withDot !== lower && !seen.has(withDot)) {
      seen.add(withDot);
      exts.push(withDot);
    }
  }
  return exts.length > 0 ? exts : DEFAULT_WINDOWS_EXTS;
}
function probeCandidatePath(candidate, isWindows, winExts) {
  if (!isWindows) {
    return isExecutableFile(candidate, false) ? resolve(candidate) : null;
  }
  const ext = extname(candidate).toLowerCase();
  const winExtSet = new Set(winExts.map((item) => item.toLowerCase()));
  if (ext && winExtSet.has(ext)) {
    return isExecutableFile(candidate, true) ? resolve(candidate) : null;
  }
  for (const winExt of winExts) {
    const withExt = `${candidate}${winExt}`;
    if (isExecutableFile(withExt, true)) {
      return resolve(withExt);
    }
  }
  if (ext && WINDOWS_SCRIPT_EXTS.has(ext) && isExecutableFile(candidate, true)) {
    return resolve(candidate);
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
    const appData = readEnvCaseInsensitive(env, "APPDATA");
    if (appData)
      dirs.push(join(appData, "npm"));
    const localAppData = readEnvCaseInsensitive(env, "LOCALAPPDATA");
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
  const rawPath = isWindows ? readEnvCaseInsensitive(env, "PATH") ?? "" : env.PATH ?? env.Path ?? "";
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
var WINDOWS_CMD_EXT = /\.(?:cmd|bat)$/i;
var WINDOWS_SHIM_MAX_BYTES = 16 * 1024;
var WINDOWS_SHIM_RUNTIME_EXES = new Set([
  "node.exe",
  "bun.exe",
  "deno.exe",
  "cmd.exe",
  "pwsh.exe",
  "powershell.exe"
]);
function expandShimPath(shimDir, rawPath, vars, env) {
  const cleaned = rawPath.replace(/^"+|"+$/g, "").trim();
  if (!cleaned)
    return null;
  if (/^(?:%~dp0|%dp0%|%!dp0!|!dp0!)/i.test(cleaned)) {
    const normalized = cleaned.replace(/^(?:%~dp0|%dp0%|%!dp0!|!dp0!)[\\/]?/i, "").replaceAll("\\", "/");
    return resolve(shimDir, normalized);
  }
  const expanded = cleaned.replace(/%([A-Za-z_][A-Za-z0-9_]*)%/g, (full, name) => {
    const local = vars.get(name.toLowerCase());
    if (local !== undefined)
      return local;
    const fromEnv = env ? readEnvCaseInsensitive(env, name) : undefined;
    return fromEnv ?? full;
  });
  if (expanded.includes("%"))
    return null;
  const normalized = process.platform === "win32" ? expanded : expanded.replaceAll("\\", "/");
  return resolve(shimDir, normalized);
}
function collectShimVars(lines, shimDir, env) {
  const vars = new Map([["dp0", shimDir]]);
  const setPattern = /^@?set\s+(?:"([A-Za-z_][A-Za-z0-9_]*)=([^"\r\n]+)"|([A-Za-z_][A-Za-z0-9_]*)=(.+))$/i;
  for (const rawLine of lines) {
    const trimmed = rawLine.trim();
    const match = setPattern.exec(trimmed);
    if (!match)
      continue;
    const name = (match[1] ?? match[3] ?? "").toLowerCase();
    const rawValue = (match[2] ?? match[4] ?? "").trim();
    if (!name || !rawValue || name === "pathext" || name === "path")
      continue;
    const resolved = expandShimPath(shimDir, rawValue, vars, env);
    if (resolved) {
      vars.set(name, resolved);
    }
  }
  return vars;
}
function extractShimTargets(content, shimDir, env) {
  const exes = [];
  const scripts = [];
  const seen = new Set;
  const lines = content.split(/\r?\n/);
  const vars = collectShimVars(lines, shimDir, env);
  const ordered = [
    ...lines.filter((line) => line.includes("%*")),
    ...lines.filter((line) => !line.includes("%*"))
  ];
  const tokenPattern = /"([^"\r\n]+)"|([^\s"\r\n]+)/g;
  for (const rawLine of ordered) {
    const trimmed = rawLine.trim();
    const forwardsArgs = trimmed.includes("%*");
    if (!trimmed || trimmed.startsWith("::") || /^rem\b/i.test(trimmed) || /^@?echo\b/i.test(trimmed) || !forwardsArgs && /^@?if\s+(?:not\s+)?exist\b/i.test(trimmed) || /^@?set\s+/i.test(trimmed)) {
      continue;
    }
    for (const match of trimmed.matchAll(tokenPattern)) {
      const token = (match[1] ?? match[2] ?? "").trim();
      if (!token)
        continue;
      const candidate = expandShimPath(shimDir, token, vars, env);
      if (!candidate)
        continue;
      const lower = candidate.toLowerCase();
      if (lower.endsWith(".js") || lower.endsWith(".mjs") || lower.endsWith(".cjs")) {
        if (!seen.has(candidate)) {
          seen.add(candidate);
          scripts.push(candidate);
        }
      } else if (lower.endsWith(".exe")) {
        const name = basename(candidate).toLowerCase();
        if (!WINDOWS_SHIM_RUNTIME_EXES.has(name) && !seen.has(candidate)) {
          seen.add(candidate);
          exes.push(candidate);
        }
      }
    }
  }
  return { exes, scripts };
}
function resolveWindowsNodeRuntime(shimDir, opts) {
  const platform = opts?.platform ?? process.platform;
  const localNode = join(shimDir, "node.exe");
  return (isExecutableFile(localNode, true) ? localNode : null) ?? findExecutable("node", { env: opts?.env, platform }) ?? opts?.runtimeFallback ?? process.execPath;
}
function resolveSpawnCommand(executable, args, opts) {
  const platform = opts?.platform ?? process.platform;
  if (platform !== "win32") {
    return { command: executable, args: [...args] };
  }
  let target = executable;
  const initialExt = extname(target).toLowerCase();
  if (!WINDOWS_CMD_EXT.test(target) && !WINDOWS_SCRIPT_EXTS.has(initialExt) && initialExt !== ".exe" && initialExt !== ".com") {
    const resolved = findExecutable(target, {
      configuredPath: target,
      env: opts?.env,
      platform
    });
    if (resolved)
      target = resolved;
  }
  const targetExt = extname(target).toLowerCase();
  if (WINDOWS_SCRIPT_EXTS.has(targetExt) && isExecutableFile(target, true)) {
    const runtime = resolveWindowsNodeRuntime(dirname(target), opts);
    if (runtime) {
      return {
        command: runtime,
        args: [target, ...args],
        scriptPath: target
      };
    }
  }
  if (!WINDOWS_CMD_EXT.test(target)) {
    return { command: target, args: [...args] };
  }
  const shimDir = dirname(target);
  const siblingExe = target.replace(WINDOWS_CMD_EXT, ".exe");
  if (isExecutableFile(siblingExe, true)) {
    return { command: siblingExe, args: [...args] };
  }
  let content;
  try {
    const stats = statSync(target);
    if (!stats.isFile() || stats.size > WINDOWS_SHIM_MAX_BYTES) {
      return { command: target, args: [...args] };
    }
    content = readFileSync(target, "utf8");
  } catch {
    return { command: target, args: [...args] };
  }
  const { exes, scripts } = extractShimTargets(content, shimDir, opts?.env);
  for (const exePath of exes) {
    if (isExecutableFile(exePath, true)) {
      return { command: exePath, args: [...args] };
    }
  }
  for (const scriptPath of scripts) {
    if (!isExecutableFile(scriptPath, true))
      continue;
    const runtime = resolveWindowsNodeRuntime(shimDir, opts);
    if (runtime) {
      return {
        command: runtime,
        args: [scriptPath, ...args],
        scriptPath
      };
    }
  }
  return { command: target, args: [...args] };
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
  AccountBalancer,
  BUILTIN_ACCOUNT_BALANCE_STRATEGIES,
  PROTOCOL_VERSION,
  buildBalanceOptions,
  buildMcpEnvBindings,
  createSessionEmitter,
  defaultAccountUsedFraction,
  defineKernel,
  enterOwnProcessGroup,
  extractBearerToken,
  findExecutable,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  getOwnProcessGroupId,
  getTrackedProcessCount,
  isAccountAvailable,
  isBuiltinBalanceStrategy,
  isProcessGroupAlive,
  isSafeExternalPgid,
  killAllTrackedProcessesSync,
  killProcessGroupSafe,
  killProcessTreeBestEffort,
  killProcessTreeSync,
  killWindowsProcessTree,
  parseCliArgs,
  parseUnifiedDiff,
  resolveLocalized,
  resolveSessionMcpServers,
  resolveSpawnCommand,
  spawnProcessTree,
  splitPath,
  startLocalMcpEndpoint,
  terminateAllTrackedProcesses,
  terminateProcessTree,
  trackManagedProcess
};
