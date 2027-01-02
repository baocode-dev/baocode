import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createSessionEmitter,
  type KernelCommand,
  type KernelEvent,
  type KernelHostContext,
  type KernelSession,
  type KernelSessionContext,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";
import { writeFakeExecutable } from "./harness.ts";
import {
  GoalCheckAnswerCollector,
  GoalTokenCounter,
  extractActiveGoalFromChain,
  extractTranscriptFromChain,
  isIgnoredGoalMessagePhase,
  parseGoalCommand,
  parseGoalVerdict,
} from "../src/goal.ts";
import {
  clearLocalCodexSkillsCacheForTest,
  expandBriefCommand,
  findDollarSkillMentions,
  getCachedLocalCodexSkills,
  parseSkillsListResponse,
  scanLocalCodexSkills,
  scanLocalCodexSkillsAsync,
} from "../src/skills.ts";

const cleanup: Array<() => Promise<void>> = [];
afterEach(async () => {
  clearLocalCodexSkillsCacheForTest();
  for (const dispose of cleanup.splice(0)) await dispose();
});

function fixtureScript(): string {
  return String.raw`
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) {
  console.log("codex-cli 0.180.0");
  process.exit(0);
}
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
let mainTid;
let counter = 0;
let mainTurnCount = 0;
let checkTurnCount = 0;
const checkThreads = new Set();
const pendingCheckApprovals = new Map();
const event = (threadId, method, params) => send({ method, params: { threadId, ...params } });
const verdicts = process.env.GOAL_VERDICTS ? JSON.parse(process.env.GOAL_VERDICTS) : [{ ok: true, reason: "Verified" }];
let skillsPhase = 0;

for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  const { method, params, id, result } = msg;
  appendFileSync(process.env.TEST_LOG, JSON.stringify({ method, params, id, result }) + "\n");
  const reply = (r) => send({ id, result: r });
  const fail = (code, message) => send({ id, error: { code, message } });
  if (id == null) continue;
  if (!method) {
    const resume = pendingCheckApprovals.get(id);
    if (resume) {
      pendingCheckApprovals.delete(id);
      resume();
    }
    continue;
  }

  switch (method) {
    case "initialize":
      reply({});
      break;
    case "model/list":
      reply({ data: [{ model: "gpt-test", isDefault: true, supportedReasoningEfforts: [] }] });
      break;
    case "mcpServerStatus/list":
      reply({ data: [] });
      break;
    case "skills/extraRoots/set":
      reply({});
      break;
    case "skills/list": {
      const serverSkills = process.env.SERVER_SKILLS ? JSON.parse(process.env.SERVER_SKILLS) : [];
      const extraAfterReload = process.env.RELOAD_SKILLS ? JSON.parse(process.env.RELOAD_SKILLS) : [];
      const list = params?.forceReload && extraAfterReload.length ? extraAfterReload : serverSkills;
      reply({ data: [{ cwd: params?.cwds?.[0] ?? process.cwd(), skills: list }] });
      break;
    }
    case "thread/start": {
      if (process.env.REJECT_ISOLATED && params?.isolatedDynamicTools) {
        fail(-32602, "unknown field isolatedDynamicTools");
        break;
      }
      const tid = (params?.ephemeral ? "aux-" : "thread-") + (++counter);
      if (params?.ephemeral) checkThreads.add(tid);
      else mainTid = tid;
      reply({
        thread: { id: tid },
        ...(params?.isolatedDynamicTools ? { isolatedDynamicTools: true } : {}),
      });
      break;
    }
    case "thread/unsubscribe":
      reply({ status: "unsubscribed" });
      break;
    case "turn/interrupt":
      reply({});
      if (params?.threadId && params?.turnId) {
        setTimeout(() => {
          event(params.threadId, "turn/completed", {
            turn: { id: params.turnId, status: "interrupted" },
          });
        }, 15);
      }
      break;
    case "turn/start": {
      const tid = params.threadId;
      if (checkThreads.has(tid)) {
        const seq = ++checkTurnCount;
        const turnId = "check-turn-" + seq;
        reply({ turn: { id: turnId } });
        event(tid, "turn/started", { turn: { id: turnId } });
        if (process.env.STALL_GOAL_CHECK) {
          break;
        }
        const completeCheckTurn = () => {
          const v = verdicts[Math.min(seq - 1, verdicts.length - 1)];
          const text = typeof v === "string" ? v : JSON.stringify(v);
          event(tid, "thread/tokenUsage/updated", {
            turnId,
            tokenUsage: { total: { totalTokens: 50, inputTokens: 40, outputTokens: 10 } },
          });
          event(tid, "item/completed", {
            turnId,
            item: { type: "agentMessage", id: "chk-" + seq, phase: "final_answer", text },
          });
          event(tid, "turn/completed", { turn: { id: turnId, status: "completed" } });
        };
        if (process.env.CHECK_REQUEST_TOOL) {
          const approvalId = 900 + seq;
          pendingCheckApprovals.set(approvalId, completeCheckTurn);
          send({
            id: approvalId,
            method: "item/commandExecution/requestApproval",
            params: { threadId: tid, turnId, itemId: "cmd-aux", command: "rm -rf /" },
          });
          break;
        }
        completeCheckTurn();
        break;
      }

      const hasSkillInput = Array.isArray(params.input) && params.input.some((i) => i.type === "skill");
      if (process.env.REJECT_SKILL_INPUT && hasSkillInput) {
        fail(-32602, "unknown variant skill in UserInput");
        break;
      }

      const turnId = params.clientUserMessageId || ("main-turn-" + (++mainTurnCount));
      mainTurnCount++;
      const text = params.input?.[0]?.text ?? "";
      reply({ turn: { id: turnId } });
      event(tid, "turn/started", { turn: { id: turnId } });

      if (text.includes("trigger-skills-changed")) {
        skillsPhase++;
        send({ method: "skills/changed", params: {} });
      }
      if (text.includes("stall-main-turn")) {
        break;
      }

      event(tid, "thread/tokenUsage/updated", {
        turnId,
        tokenUsage: {
          modelContextWindow: 65536,
          total: { inputTokens: 100 * mainTurnCount, outputTokens: 20 * mainTurnCount, totalTokens: 120 * mainTurnCount },
          last: { inputTokens: 100, outputTokens: 20, totalTokens: 120 },
        },
      });
      event(tid, "item/completed", {
        turnId,
        item: {
          type: "agentMessage",
          id: "msg-" + mainTurnCount,
          text: "Worked iteration " + mainTurnCount,
        },
      });
      event(tid, "turn/completed", { turn: { id: turnId, status: "completed" } });
      break;
    }
    default:
      fail(-32601, "unimplemented");
  }
}
`;
}

async function setupFixture(opts: {
  sessionOverrides?: Partial<KernelSessionContext>;
  extraEnv?: Record<string, string | undefined>;
  initialChain?: Record<string, unknown>[];
  setupFiles?: (dirs: { root: string; cwd: string; home: string; pluginDataDir: string }) => void;
  isRemote?: boolean;
} = {}) {
  const root = mkdtempSync(join(tmpdir(), "bao-codex-sg-"));
  const cwd = join(root, "repo");
  const home = join(root, "home");
  const pluginDataDir = join(root, "plugin-data");
  mkdirSync(cwd, { recursive: true });
  mkdirSync(home, { recursive: true });
  mkdirSync(pluginDataDir, { recursive: true });
  opts.setupFiles?.({ root, cwd, home, pluginDataDir });

  const binaryPath = writeFakeExecutable(root, "fake-codex", fixtureScript());
  const logFile = join(root, "requests.jsonl");
  writeFileSync(logFile, "");

  const storedNotes: Array<{ op: string; note: Record<string, unknown> }> = [];
  const chain: Record<string, unknown>[] = [...(opts.initialChain ?? [])];

  const hostInfo = {
    isRemote: Boolean(opts.isRemote),
    platform: process.platform,
    arch: process.arch,
  };
  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "2.0.19",
    platform: process.platform,
    arch: process.arch,
    dataDir: root,
    pluginDataDir,
    locale: "en",
    config: { binaryPath },
    secrets: {},
    proxyEnv: {},
    env: {
      PATH: process.env.PATH,
      HOME: home,
      USERPROFILE: home,
      TEST_LOG: logFile,
      ...opts.extraEnv,
    },
    hostInfo,
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress() {},
    reportQuotaUpdated() {},
    reportAccountsUpdated() {},
    reportStatusUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      throw new Error("Unexpected download");
    },
    async forwardLoopback() {
      throw new Error("Unexpected loopback");
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    async mcpCall() {
      return null;
    },
    storeNote(_instanceId: string, note: Record<string, unknown>, op = "note") {
      storedNotes.push({ op, note });
      if (op === "append") {
        chain.push({ ...note, timestamp: new Date().toISOString() });
      }
    },
    async readStoreChain() {
      return { chain };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
  };

  const events: KernelEvent[] = [];
  const states: KernelStatePatch[] = [];
  const emit = createSessionEmitter(
    (e) => events.push(e),
    (s) => states.push(s),
  );

  const session: KernelSession = await plugin.createSession({
    host,
    instanceId: "inst-1",
    cwd,
    settings: {},
    mcpServers: [],
    sdkServers: [],
    emit,
    emitStream() {},
    hostInfo: host.hostInfo,
    async beforeEdit() {},
    async afterEdit() {},
    ...opts.sessionOverrides,
  });

  cleanup.push(async () => {
    await session.dispose?.();
    rmSync(root, { recursive: true, force: true });
  });

  const requests = (method?: string) =>
    readFileSync(logFile, "utf8")
      .split("\n")
      .filter(Boolean)
      .map((line) => JSON.parse(line))
      .filter((msg) => method === undefined || msg.method === method);

  const latestCommands = (): KernelCommand[] => {
    for (let i = states.length - 1; i >= 0; i--) {
      if (states[i]!.commands) return states[i]!.commands!;
    }
    return [];
  };

  const notices = () =>
    events
      .filter((e) => (e.type === "itemUpserted" || e.type === "itemCompleted") && e.item?.t === "notice")
      .map((e) => (e as { item: { kind: string; text: string } }).item);

  return {
    root,
    cwd,
    home,
    pluginDataDir,
    session,
    host,
    emit,
    events,
    states,
    storedNotes,
    requests,
    latestCommands,
    notices,
  };
}

async function waitUntil(predicate: () => boolean, timeoutMs = 3000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate() && Date.now() < deadline) await Bun.sleep(15);
  expect(predicate()).toBe(true);
}

describe("Codex skills helpers", () => {
  test("parses skills/list response, filters disabled, and extracts interface metadata", () => {
    const parsed = parseSkillsListResponse({
      data: [
        {
          cwd: "/repo",
          skills: [
            {
              name: "documents:documents",
              description: "Long description",
              interface: {
                displayName: "Documents",
                shortDescription: "Edit Word files",
                defaultPrompt: "Use $documents.",
              },
              path: "/skills/documents/SKILL.md",
              scope: "user",
              enabled: true,
            },
            {
              name: "disabled-one",
              description: "Should be skipped",
              path: "/skills/disabled/SKILL.md",
              enabled: false,
            },
          ],
        },
      ],
    });
    expect(parsed).toHaveLength(1);
    expect(parsed[0]).toMatchObject({
      name: "documents:documents",
      displayName: "Documents",
      description: "Edit Word files",
      defaultPrompt: "Use $documents.",
      path: "/skills/documents/SKILL.md",
      source: "server",
    });
  });

  test("scanLocalCodexSkillsAsync scans deep plugins/cache non-blockingly and populates getCachedLocalCodexSkills", async () => {
    const root = mkdtempSync(join(tmpdir(), "bao-async-skills-"));
    cleanup.push(async () => rmSync(root, { recursive: true, force: true }));
    const cwd = join(root, "repo");
    const home = join(root, "home");
    const repoSkill = join(cwd, ".agents", "skills", "fast-local");
    const cachedPluginSkill = join(home, ".codex", "plugins", "cache", "pkg-a", "v1", "deep-skill");
    mkdirSync(join(cwd, ".git"), { recursive: true });
    mkdirSync(repoSkill, { recursive: true });
    mkdirSync(join(cachedPluginSkill, "agents"), { recursive: true });
    writeFileSync(
      join(repoSkill, "SKILL.md"),
      "---\nname: fast-local\ndescription: Fast local skill\n---\nBody.",
    );
    writeFileSync(
      join(cachedPluginSkill, "SKILL.md"),
      "---\nname: deep-plugin-skill\ndescription: Cached plugin skill\n---\nDeep body.",
    );
    writeFileSync(
      join(cachedPluginSkill, "agents", "openai.yaml"),
      'interface:\n  display_name: "Deep Plugin"\n  short_description: "Loaded async"\n',
    );

    const host = {
      env: { HOME: home, USERPROFILE: home },
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    } as unknown as KernelHostContext;

    // Before any scan, cache returns empty synchronously without disk I/O.
    expect(getCachedLocalCodexSkills({ cwd, host })).toEqual([]);

    // Sync compat scan skips deep plugins/cache by default to avoid blocking startup.
    const syncResult = scanLocalCodexSkills({ cwd, host });
    expect(syncResult.map((s) => s.name)).toEqual(["fast-local"]);

    // Async scan discovers both repo skills and deep plugins/cache skills and refreshes cache.
    const [a, b] = await Promise.all([
      scanLocalCodexSkillsAsync({ cwd, host }),
      scanLocalCodexSkillsAsync({ cwd, host }),
    ]);
    expect(a.map((s) => s.name).sort()).toEqual(["deep-plugin-skill", "fast-local"]);
    expect(b.map((s) => s.name).sort()).toEqual(["deep-plugin-skill", "fast-local"]);
    expect(a.find((s) => s.name === "deep-plugin-skill")).toMatchObject({
      displayName: "Deep Plugin",
      description: "Loaded async",
    });

    // Cached lookup now returns the complete async snapshot synchronously.
    expect(getCachedLocalCodexSkills({ cwd, host }).map((s) => s.name).sort()).toEqual([
      "deep-plugin-skill",
      "fast-local",
    ]);
  });

  test("expands brief commands with frontmatter stripping and argument placeholders", () => {
    const dir = mkdtempSync(join(tmpdir(), "bao-brief-cmd-"));
    cleanup.push(async () => rmSync(dir, { recursive: true, force: true }));
    const file = join(dir, "SKILL.md");
    writeFileSync(
      file,
      [
        "---",
        "name: deploy-check",
        "description: Check deploy",
        "---",
        "Dir=${CLAUDE_SKILL_DIR} Root=${CLAUDE_PLUGIN_ROOT} Session=${CLAUDE_SESSION_ID}",
        "First=$1 Second=$2 All=$ARGUMENTS",
      ].join("\n"),
    );
    const expanded = expandBriefCommand(
      {
        name: "deploy-check",
        path: file,
        isSkill: true,
        pluginRoot: "/plugins/demo",
      },
      'prod "us east"',
      "sess-42",
      true,
    );
    expect(expanded).toContain(`Base directory for this skill: ${dir}`);
    expect(expanded).toContain(`Dir=${dir} Root=/plugins/demo Session=sess-42`);
    expect(expanded).toContain('First=prod Second=us east All=prod "us east"');
    expect(expanded).not.toContain("description: Check deploy");

    const remoteFallback = expandBriefCommand(
      { name: "deploy-check", path: "/remote/SKILL.md", isSkill: true },
      "staging",
      "sess-42",
      false,
    );
    expect(remoteFallback).toBe(
      "Follow the instructions in /remote/SKILL.md for /deploy-check.\n\nARGUMENTS: staging",
    );
  });

  test("finds inline $skill mentions including colon short-names", () => {
    const found = findDollarSkillMentions("Please use $pdf and $caasm-build on this repo", [
      { name: "pdf:pdf", description: "", path: "/a/pdf/SKILL.md", source: "server" },
      { name: "caasm-build", description: "", path: "/a/caasm/SKILL.md", source: "server" },
    ]);
    expect(found.map((s) => s.name)).toEqual(["pdf:pdf", "caasm-build"]);
  });
});

describe("Codex goal helpers", () => {
  test("GoalTokenCounter accumulates incremental deltas without double-counting cumulative tokenUsage.total", () => {
    const counter = new GoalTokenCounter();
    // Same check thread emits cumulative total snapshots: 50 -> 120 -> 120 (dup) -> 150.
    expect(counter.record({ total: { totalTokens: 50 }, last: { totalTokens: 50 } })).toBe(50);
    expect(counter.record({ total: { totalTokens: 120 }, last: { totalTokens: 70 } })).toBe(70);
    expect(counter.record({ total: { totalTokens: 120 }, last: { totalTokens: 70 } })).toBe(0);
    expect(counter.record({ total: { inputTokens: 110, outputTokens: 40 } })).toBe(30);
    expect(counter.total).toBe(150);

    // Next check thread resets thread watermark while keeping total accumulated across checks.
    counter.resetThreadBaseline();
    expect(counter.record({ total: { totalTokens: 60 } })).toBe(60);
    expect(counter.record({ total: { totalTokens: 90 } })).toBe(30);
    expect(counter.total).toBe(240);

    // Fallback when server only emits `last`.
    expect(counter.record({ last: { totalTokens: 15 } })).toBe(15);
    expect(counter.total).toBe(255);
  });

  test("GoalCheckAnswerCollector and extractTranscriptFromChain filter out commentary and partial_answer", () => {
    expect(isIgnoredGoalMessagePhase("commentary")).toBe(true);
    expect(isIgnoredGoalMessagePhase("partial_answer")).toBe(true);
    expect(isIgnoredGoalMessagePhase("final_answer")).toBe(false);
    expect(isIgnoredGoalMessagePhase(undefined)).toBe(false);

    const collector = new GoalCheckAnswerCollector();
    // Streamed delta for an item that completes as partial_answer must be discarded retroactively.
    collector.onDelta("p1", '{"ok": false, "reason": "partial draft"}');
    collector.onItemCompleted({
      type: "agentMessage",
      id: "p1",
      phase: "partial_answer",
      text: '{"ok": false, "reason": "partial draft"}',
    });
    collector.onItemStarted({ type: "agentMessage", id: "c1", phase: "commentary" });
    collector.onDelta("c1", "thinking aloud...");
    collector.onItemCompleted({
      type: "agentMessage",
      id: "c1",
      phase: "commentary",
      text: "thinking aloud...",
    });
    collector.onItemCompleted({
      type: "agentMessage",
      id: "f1",
      phase: "final_answer",
      text: '{"ok": true, "reason": "verified"}',
    });

    expect(collector.getAnswer()).toBe('{"ok": true, "reason": "verified"}');
    expect(parseGoalVerdict(collector.getAnswer())).toEqual({ ok: true, reason: "verified" });

    const transcript = extractTranscriptFromChain([
      { type: "user", message: { content: "Check" } },
      { type: "assistant", message: { phase: "partial_answer", content: "draft..." } },
      { type: "assistant", message: { phase: "commentary", content: "hmm..." } },
      { type: "assistant", message: { phase: "final_answer", content: "All tests pass" } },
    ]);
    expect(transcript).toEqual(["User:\nCheck", "Assistant:\nAll tests pass"]);
  });

  test("parses /goal subcommands and JSON verdicts cleanly", () => {
    expect(parseGoalCommand("/goal")).toEqual({ action: "status" });
    expect(parseGoalCommand("/goal clear")).toEqual({ action: "clear" });
    expect(parseGoalCommand("/goal OFF")).toEqual({ action: "clear" });
    expect(parseGoalCommand("/goal none")).toEqual({ action: "clear" });
    expect(parseGoalCommand("/goal make all tests pass")).toEqual({
      action: "set",
      condition: "make all tests pass",
    });
    expect(parseGoalCommand("/goalie foo")).toBeNull();

    expect(parseGoalVerdict('{"ok": true, "reason": "All 5 tests passed"}')).toEqual({
      ok: true,
      reason: "All 5 tests passed",
    });
    expect(
      parseGoalVerdict('Verdict:\n```json\n{"met": false, "reason": "lint failed"}\n```'),
    ).toEqual({
      ok: false,
      reason: "lint failed",
    });
    expect(parseGoalVerdict("not json at all")).toMatchObject({
      ok: false,
      reason: "not json at all",
    });
  });

  test("restores only active goals from store chain", () => {
    const restored = extractActiveGoalFromChain([
      {
        type: "attachment",
        timestamp: "2026-01-01T00:00:00.000Z",
        attachment: { type: "goal_status", condition: "Old", met: false, sentinel: true },
      },
      {
        type: "attachment",
        attachment: { type: "goal_status", condition: "Old", met: true, reason: "Done" },
      },
      {
        type: "attachment",
        timestamp: "2026-01-01T00:05:00.000Z",
        attachment: { type: "goal_status", condition: "Keep going", met: false, sentinel: true },
      },
      {
        type: "attachment",
        attachment: { type: "goal_status", condition: "Keep going", met: false, reason: "Retry" },
      },
    ]);
    expect(restored).toMatchObject({ condition: "Keep going", checks: 1 });

    const cleared = extractActiveGoalFromChain([
      {
        type: "attachment",
        attachment: { type: "goal_status", condition: "A", met: false, sentinel: true },
      },
      {
        type: "attachment",
        attachment: { type: "goal_status", condition: "A", met: true, sentinel: true },
      },
    ]);
    expect(cleared).toBeNull();
  });
});

describe("Codex session skills integration", () => {
  test("discovers local skills + brief commands immediately on create, respects ownPrompt, and refreshes on skills/list and skills/changed", async () => {
    const tmpBriefDir = mkdtempSync(join(tmpdir(), "bao-brief-test-"));
    cleanup.push(async () => rmSync(tmpBriefDir, { recursive: true, force: true }));
    const briefSkillPath = join(tmpBriefDir, "claude-cmd.md");
    writeFileSync(briefSkillPath, "---\ndescription: Claude cmd\n---\nDo $ARGUMENTS");

    const env = await setupFixture({
      setupFiles: ({ cwd, home }) => {
        const repoSkillDir = join(cwd, ".agents", "skills", "caasm-upgrade");
        mkdirSync(join(repoSkillDir, "agents"), { recursive: true });
        writeFileSync(
          join(repoSkillDir, "SKILL.md"),
          "---\nname: caasm-upgrade\ndescription: Build FOBrain package\n---\nRun build script.",
        );
        writeFileSync(
          join(repoSkillDir, "agents", "openai.yaml"),
          'interface:\n  display_name: "CAASM 升级包"\n  short_description: "在本地构建并校验升级包"\n',
        );
        const userSkillDir = join(home, ".agents", "skills", "my-user-skill");
        mkdirSync(userSkillDir, { recursive: true });
        writeFileSync(
          join(userSkillDir, "SKILL.md"),
          "---\nname: my-user-skill\ndescription: User helper\n---\nHelper body.",
        );
      },
      sessionOverrides: {
        brief: {
          files: [],
          skills: [],
          commands: [
            { name: "claude-helper", description: "Bridged Claude command", path: briefSkillPath },
            { name: "goal", description: "Attempted builtin shadow", path: briefSkillPath },
          ],
        },
      },
      extraEnv: {
        SERVER_SKILLS: JSON.stringify([
          {
            name: "server-skill",
            description: "From Codex app-server",
            path: "/server/skills/server-skill/SKILL.md",
            scope: "system",
            enabled: true,
          },
        ]),
        RELOAD_SKILLS: JSON.stringify([
          {
            name: "server-skill",
            description: "From Codex app-server",
            path: "/server/skills/server-skill/SKILL.md",
            scope: "system",
            enabled: true,
          },
          {
            name: "reloaded-skill",
            description: "Appeared after skills/changed",
            path: "/server/skills/reloaded-skill/SKILL.md",
            scope: "user",
            enabled: true,
          },
        ]),
      },
    });

    // Available synchronously on session/create before app-server even connects.
    const initialNames = env.latestCommands().map((c) => c.name);
    expect(initialNames).toContain("goal");
    expect(initialNames).toContain("skill");
    expect(initialNames).toContain("caasm-upgrade");
    expect(initialNames).toContain("my-user-skill");
    expect(initialNames).toContain("claude-helper");
    // Builtin /goal must not be shadowed.
    expect(env.latestCommands().find((c) => c.name === "goal")?.description).not.toContain(
      "Attempted builtin shadow",
    );

    // Connect and verify skills/list + skills/changed live updates.
    await env.session.send({ id: "t1", text: "trigger-skills-changed" }, env.emit);
    await waitUntil(() => env.latestCommands().some((c) => c.name === "reloaded-skill"));
    expect(env.latestCommands().map((c) => c.name)).toContain("server-skill");
    expect(env.latestCommands().map((c) => c.name)).toContain("reloaded-skill");

    // ownPrompt hides bridged brief commands.
    const isolated = await setupFixture({
      sessionOverrides: {
        brief: {
          ownPrompt: true,
          files: [],
          skills: [],
          commands: [{ name: "hidden-cmd", description: "Hidden", path: briefSkillPath }],
        },
      },
    });
    expect(isolated.latestCommands().map((c) => c.name)).not.toContain("hidden-cmd");
  });

  test("registers ambient ~/.codex/skills and plugins/cache via skills/extraRoots/set for isolated multi-account CODEX_HOME", async () => {
    let ambientSkills = "";
    let ambientPlugins = "";
    const env = await setupFixture({
      setupFiles: ({ home, pluginDataDir }) => {
        ambientSkills = join(home, ".codex", "skills");
        ambientPlugins = join(home, ".codex", "plugins", "cache");
        mkdirSync(ambientSkills, { recursive: true });
        mkdirSync(ambientPlugins, { recursive: true });

        // Configure an isolated account slot under pluginDataDir.
        const slotHome = join(pluginDataDir, "accounts", "acct-1", "codex-home");
        mkdirSync(slotHome, { recursive: true });
        writeFileSync(
          join(pluginDataDir, "accounts.json"),
          JSON.stringify({
            version: 1,
            activeAccountId: "acct-1",
            balanceStrategy: "manual",
            accounts: [
              {
                id: "acct-1",
                label: "Test",
                email: "a@example.com",
                plan: "plus",
                fingerprint: "fp1",
                enabled: true,
                quotaGroups: [],
                quotaUpdatedAt: null,
                limitedUntil: null,
                error: null,
                status: "ready",
                createdAt: 1,
                updatedAt: 1,
              },
            ],
          }),
        );
      },
      sessionOverrides: { accountId: "acct-1" },
    });

    await env.session.send({ id: "t-extra", text: "hello" }, env.emit);
    await waitUntil(() => env.requests("skills/extraRoots/set").length > 0);
    const setReq = env.requests("skills/extraRoots/set")[0];
    expect(setReq.params.extraRoots).toContain(ambientSkills);
    expect(setReq.params.extraRoots).toContain(ambientPlugins);
  });

  test("invokes Codex native skills via /name, /skill name, displayName, and $name, and falls back inline on older CLI", async () => {
    let skillFile = "";
    const env = await setupFixture({
      setupFiles: ({ cwd }) => {
        const dir = join(cwd, ".agents", "skills", "caasm-upgrade");
        mkdirSync(join(dir, "agents"), { recursive: true });
        skillFile = join(dir, "SKILL.md");
        writeFileSync(skillFile, "---\nname: caasm-upgrade\ndescription: Build pkg\n---\nRun ./build.sh");
        writeFileSync(
          join(dir, "agents", "openai.yaml"),
          'interface:\n  display_name: "CAASM 升级包"\n  short_description: "构建升级包"\n',
        );
      },
    });

    // Bare /skill lists available skills without calling Codex turn/start.
    await env.session.send({ id: "t-list", text: "/skill" }, env.emit);
    expect(env.requests("turn/start")).toHaveLength(0);
    expect(env.notices().some((n) => n.text.includes("/caasm-upgrade"))).toBe(true);

    // Direct /<skill>, /skill <displayName>, and inline $<skill>.
    await env.session.send({ id: "t-slash", text: "/caasm-upgrade release-1" }, env.emit);
    await env.session.send({ id: "t-display", text: "/skill CAASM 升级包 release-2" }, env.emit);
    await env.session.send({ id: "t-dollar", text: "Please run $caasm-upgrade now" }, env.emit);

    const turns = env.requests("turn/start");
    expect(turns).toHaveLength(3);
    for (const t of turns) {
      expect(t.params.input).toContainEqual({
        type: "skill",
        name: "caasm-upgrade",
        path: skillFile,
      });
    }
    expect(turns[0].params.input[0].text).toContain("release-1");
    expect(turns[1].params.input[0].text).toContain("release-2");
    expect(turns[2].params.input[0].text).toBe("Please run $caasm-upgrade now");

    // Older CLI that rejects `{ type: "skill" }` transparently falls back to inline expansion.
    const legacy = await setupFixture({
      setupFiles: ({ cwd }) => {
        const dir = join(cwd, ".agents", "skills", "legacy-skill");
        mkdirSync(dir, { recursive: true });
        writeFileSync(
          join(dir, "SKILL.md"),
          "---\nname: legacy-skill\ndescription: Legacy\n---\nFollow legacy step 1.",
        );
      },
      extraEnv: { REJECT_SKILL_INPUT: "1" },
    });
    await legacy.session.send({ id: "t-leg", text: "/legacy-skill do-it" }, legacy.emit);
    const legacyTurns = legacy.requests("turn/start");
    expect(legacyTurns).toHaveLength(2);
    expect(legacyTurns[1].params.input.some((i: { type: string }) => i.type === "skill")).toBe(false);
    expect(legacyTurns[1].params.input[0].text).toContain("Follow legacy step 1.");
    expect(legacyTurns[1].params.input[0].text).toContain("do-it");
  });

  test("expands brief slash commands inline with arguments", async () => {
    const tmpCmdDir = mkdtempSync(join(tmpdir(), "bao-cmd-test-"));
    cleanup.push(async () => rmSync(tmpCmdDir, { recursive: true, force: true }));
    const cmdFile = join(tmpCmdDir, "review-pr.md");
    writeFileSync(cmdFile, "---\ndescription: Review PR\n---\nInspect PR #$1 carefully.");

    const env = await setupFixture({
      sessionOverrides: {
        brief: {
          files: [],
          skills: [],
          commands: [{ name: "review-pr", description: "Review PR", path: cmdFile, isSkill: false }],
        },
      },
    });
    await env.session.send({ id: "t-cmd", text: "/review-pr 123" }, env.emit);
    const turns = env.requests("turn/start");
    expect(turns).toHaveLength(1);
    expect(turns[0].params.input[0].text).toBe("Inspect PR #123 carefully.");
  });
});

describe("Codex session /goal integration", () => {
  test("runs autonomous /goal loop until verified, records goal_status entries, and declines check-thread tools", async () => {
    const env = await setupFixture({
      extraEnv: {
        GOAL_VERDICTS: JSON.stringify([
          { ok: false, reason: "Unit test B still fails" },
          { ok: true, reason: "All tests passed" },
        ]),
        CHECK_REQUEST_TOOL: "1",
      },
    });

    // Status before setting goal.
    await env.session.send({ id: "t-status-0", text: "/goal" }, env.emit);
    expect(env.notices().at(-1)?.text).toBe("No goal set");
    expect(env.requests("turn/start")).toHaveLength(0);

    // Set goal and let it iterate twice until verified.
    await env.session.send({ id: "t-goal", text: "/goal All unit tests pass" }, env.emit);

    // Single outer BaoCode turnEnded for /goal even though 2 main Codex sub-turns ran.
    const endedForGoal = env.events.filter(
      (e) => e.type === "turnEnded" && e.turnId === "t-goal",
    );
    expect(endedForGoal).toHaveLength(1);
    expect((endedForGoal[0] as { interrupted: boolean }).interrupted).toBe(false);

    // Main thread ran twice (initial + continuation with reason), check thread ran twice.
    const mainTurns = env
      .requests("turn/start")
      .filter((r) => !String(r.params.threadId).startsWith("aux-"));
    const checkTurns = env
      .requests("turn/start")
      .filter((r) => String(r.params.threadId).startsWith("aux-"));
    expect(mainTurns).toHaveLength(2);
    expect(checkTurns).toHaveLength(2);
    expect(mainTurns[0].params.input[0].text).toContain("All unit tests pass");
    expect(mainTurns[1].params.input[1].text).toContain("Unit test B still fails");

    // Check-thread tool approval requests were declined automatically without leaking interactions.
    expect(env.events.some((e) => e.type === "interactionRequested")).toBe(false);
    const checkDeclines = env.requests().filter((r) => r.result?.decision === "decline");
    expect(checkDeclines.length).toBeGreaterThanOrEqual(2);

    // Persisted goal_status sequence matches BaoCode's GoalPanel contract.
    const goalRecords = env.storedNotes
      .filter((n) => n.op === "append" && (n.note.attachment as { type?: string })?.type === "goal_status")
      .map((n) => n.note.attachment as Record<string, unknown>);
    expect(goalRecords).toHaveLength(3);
    expect(goalRecords[0]).toMatchObject({
      condition: "All unit tests pass",
      met: false,
      sentinel: true,
    });
    expect(goalRecords[1]).toMatchObject({
      condition: "All unit tests pass",
      met: false,
      reason: "Unit test B still fails",
    });
    expect(goalRecords[2]).toMatchObject({
      condition: "All unit tests pass",
      met: true,
      reason: "All tests passed",
      iterations: 2,
    });
    expect(typeof goalRecords[2]!.durationMs).toBe("number");
    expect(typeof goalRecords[2]!.tokens).toBe("number");

    // Synthetic command notices trigger BaoCode's _goalReply hook.
    const noticeTexts = env.notices().map((n) => n.text);
    expect(noticeTexts).toContain("Goal set: All unit tests pass");
    expect(noticeTexts).toContain("Goal active: All unit tests pass");

    // After goal is met, /goal reports no active goal.
    await env.session.send({ id: "t-status-after", text: "/goal" }, env.emit);
    expect(env.notices().at(-1)?.text).toBe("No goal set");
  });

  test("falls back cleanly when older Codex CLI rejects isolatedDynamicTools on goal check thread", async () => {
    const env = await setupFixture({
      extraEnv: {
        REJECT_ISOLATED: "1",
        GOAL_VERDICTS: JSON.stringify([{ ok: true, reason: "Verified on older CLI" }]),
      },
    });
    await env.session.send({ id: "t-old", text: "/goal Finish task" }, env.emit);
    const goalRecords = env.storedNotes
      .filter((n) => n.op === "append")
      .map((n) => n.note.attachment as Record<string, unknown>);
    expect(goalRecords.at(-1)).toMatchObject({
      condition: "Finish task",
      met: true,
      reason: "Verified on older CLI",
      iterations: 1,
    });
  });

  test("restores active goal from store chain on resume and supports /goal clear and /new", async () => {
    const env = await setupFixture({
      sessionOverrides: { sessionId: "shared-sess-1" },
      initialChain: [
        {
          type: "attachment",
          timestamp: "2026-01-01T00:00:00.000Z",
          attachment: {
            type: "goal_status",
            condition: "Ship v1 cleanly",
            met: false,
            sentinel: true,
          },
        },
      ],
    });

    await env.session.send({ id: "t-status", text: "/goal" }, env.emit);
    expect(env.notices().at(-1)?.text).toBe("Goal active: Ship v1 cleanly");

    await env.session.send({ id: "t-clear", text: "/goal clear" }, env.emit);
    expect(env.notices().at(-1)?.text).toBe("Goal cleared: Ship v1 cleanly");
    const lastRecord = env.storedNotes.at(-1)?.note.attachment as Record<string, unknown>;
    expect(lastRecord).toMatchObject({
      condition: "Ship v1 cleanly",
      met: true,
      sentinel: true,
    });
  });

  test("cancel() aborts an in-flight goal verification and /goal clear with now:true interrupts an active turn", async () => {
    const env = await setupFixture({
      extraEnv: { STALL_GOAL_CHECK: "1" },
    });

    const goalTurn = env.session.send({ id: "t-stalled", text: "/goal Wait forever" }, env.emit);
    await waitUntil(() =>
      env.requests("turn/start").some((r) => String(r.params.threadId).startsWith("aux-")),
    );
    await env.session.cancel!();
    await goalTurn;
    const ended = env.events.find((e) => e.type === "turnEnded" && e.turnId === "t-stalled");
    expect((ended as { interrupted: boolean } | undefined)?.interrupted).toBe(true);

    // Goal is still active after user interrupted; now send /goal clear with now:true while a new turn is stalled.
    const stalled = env.session.send({ id: "t-stall-main", text: "stall-main-turn" }, env.emit);
    await waitUntil(() =>
      env.requests("turn/start").some((r) => r.params.clientUserMessageId === "t-stall-main"),
    );
    const clearNow = env.session.send(
      { id: "t-clear-now", text: "/goal clear", now: true },
      env.emit,
    );
    await Promise.all([stalled, clearNow]);
    expect(env.notices().at(-1)?.text).toBe("Goal cleared: Wait forever");
  });
});
