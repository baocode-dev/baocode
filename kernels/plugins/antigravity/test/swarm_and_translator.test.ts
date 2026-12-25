import { afterEach, describe, expect, test } from "bun:test";
import {
  appendFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import {
  EMPTY_TRANSCRIPT_SUMMARY,
  RosterMentionIndex,
  SwarmAttention,
  SwarmBoardAccumulator,
  SwarmChannel,
  SwarmEdge,
  SwarmMember,
  SwarmMemberRole,
  SwarmMemberStatus,
  SwarmMessage,
  SwarmOverviewData,
  SwarmPlan,
  SwarmPlanThread,
  SwarmSnapshot,
  SwarmWorkerStep,
  SwarmWorkstream,
  WorkerTranscriptAccumulator,
  WorkerUsageEntry,
  buildSwarmSnapshot,
  computeSwarmEdges,
  parseBoardTime,
  parseMentions,
  parseWorkerTranscriptSteps,
  summarizeWorkerTranscript,
} from "../src/swarm_model.ts";
import {
  SwarmWatcher,
  readSwarmSnapshotSync,
  readSwarmWorkerTranscript,
  type SwarmWorkerUsageEvent,
} from "../src/swarm_watcher.ts";
import {
  AGY_MESSAGE_ID_PREFIX,
  AGY_TOOL_ID_PREFIX,
  AcpToolCall,
  AgyQuestionForm,
  agyMcpCall,
  autoElicitContent,
  autoElicitFallbackAnswer,
  claudeMessageId,
  claudeTodos,
  claudeToolId,
  claudeToolResult,
  claudeToolUse,
  maxResultChars,
  normalizeAcpPath,
} from "../src/translator.ts";

const tempDirs: string[] = [];
const activeWatchers: SwarmWatcher[] = [];
const originalThreshold = SwarmWatcher.isolateDeltaThresholdBytes;

function makeTempDir(prefix = "agy-swarm-test-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

function trackWatcher(watcher: SwarmWatcher): SwarmWatcher {
  activeWatchers.push(watcher);
  return watcher;
}

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function makeCall(update: Record<string, unknown>): AcpToolCall {
  const id =
    typeof update.toolCallId === "string" ? update.toolCallId : "c1";
  const call = new AcpToolCall(id);
  call.merge(update);
  return call;
}

function writeSwarmFiles(
  brainDir: string,
  swarmId: string,
  files: {
    members?: unknown;
    boardLines?: unknown[];
    plan?: unknown;
    view?: unknown;
  },
): {
  swarmDir: string;
  membersFile: string;
  boardFile: string;
  planFile: string;
  viewFile: string;
} {
  const swarmDir = join(brainDir, swarmId, ".system_generated", "swarm");
  mkdirSync(swarmDir, { recursive: true });
  const membersFile = join(swarmDir, "members.json");
  const boardFile = join(swarmDir, "board.jsonl");
  const planFile = join(swarmDir, "plan.json");
  const viewFile = join(swarmDir, "view.json");
  if (files.members !== undefined) {
    writeFileSync(
      membersFile,
      typeof files.members === "string"
        ? files.members
        : JSON.stringify(files.members),
    );
  }
  if (files.boardLines !== undefined) {
    writeFileSync(
      boardFile,
      files.boardLines
        .map((line) => (typeof line === "string" ? line : JSON.stringify(line)))
        .join("\n") + (files.boardLines.length > 0 ? "\n" : ""),
    );
  }
  if (files.plan !== undefined) {
    writeFileSync(
      planFile,
      typeof files.plan === "string" ? files.plan : JSON.stringify(files.plan),
    );
  }
  if (files.view !== undefined) {
    writeFileSync(
      viewFile,
      typeof files.view === "string" ? files.view : JSON.stringify(files.view),
    );
  }
  return { swarmDir, membersFile, boardFile, planFile, viewFile };
}

function writeTranscript(
  brainDir: string,
  convId: string,
  lines: unknown[],
  trailingNewline = true,
): string {
  const logsDir = join(brainDir, convId, ".system_generated", "logs");
  mkdirSync(logsDir, { recursive: true });
  const file = join(logsDir, "transcript.jsonl");
  const body = lines
    .map((line) => (typeof line === "string" ? line : JSON.stringify(line)))
    .join("\n");
  writeFileSync(file, trailingNewline && lines.length > 0 ? `${body}\n` : body);
  return file;
}

afterEach(() => {
  while (activeWatchers.length > 0) {
    activeWatchers.pop()!.dispose();
  }
  SwarmWatcher.clearDiskCache();
  SwarmWatcher.isolateDeltaThresholdBytes = originalThreshold;
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

// ---------------------------------------------------------------------------
// SwarmModel & parsers
// ---------------------------------------------------------------------------

describe("SwarmModel & parsers", () => {
  test("parses mentions, numbered shard groups, @all, and @#channel", () => {
    const roster = new Set(["coordinator", "fix-1", "fix-2", "verifier"]);
    const r = parseMentions(
      "@fix please verify with @VERIFIER and @#parser, also @all check #4",
      roster,
    );
    expect(r.mentions).toEqual(["fix-1", "fix-2", "verifier"]);
    expect(r.channels).toEqual(["parser"]);
    expect(r.isAll).toBe(true);

    // Emails, hyphen-prefixed tokens, duplicates, and no-@ fast path.
    const idx = new RosterMentionIndex(roster);
    expect(idx.parse("plain text")).toEqual({
      mentions: [],
      channels: [],
      isAll: false,
    });
    const edge = idx.parse(
      "user@verifier foo-bar@fix-1 (@fix-1) @fix-1 @#UI @#ui",
    );
    expect(edge.mentions).toEqual(["fix-1"]);
    expect(edge.channels).toEqual(["ui"]);
    expect(edge.isAll).toBe(false);
  });

  test("parses member statuses and roles with auxiliary detection", () => {
    expect(SwarmMemberStatus.parse("working")).toBe("working");
    expect(SwarmMemberStatus.parse("RUNNING")).toBe("working");
    expect(SwarmMemberStatus.parse("Active")).toBe("working");
    expect(SwarmMemberStatus.parse("waiting")).toBe("waiting");
    expect(SwarmMemberStatus.parse("KILLED")).toBe("killed");
    expect(SwarmMemberStatus.parse("unknown")).toBe("stopped");
    expect(SwarmMemberStatus.parse(null)).toBe("stopped");

    expect(SwarmMemberRole.parse("coordinator", "x")).toBe("coordinator");
    expect(SwarmMemberRole.parse("worker", "narrator")).toBe("narrator");
    expect(SwarmMemberRole.parse("worker", "narrator-2")).toBe("narrator");
    expect(SwarmMemberRole.parse("worker", "monitor")).toBe("monitor");
    expect(SwarmMemberRole.parse("worker", "monitor-1")).toBe("monitor");
    expect(SwarmMemberRole.parse("worker", "narrator-helper")).toBe("worker");
    expect(SwarmMemberRole.parse(null, "coordinator")).toBe("coordinator");
    expect(SwarmMemberRole.parse(null, "monitor-3")).toBe("monitor");
    expect(SwarmMemberRole.parse(null, "alpha")).toBe("worker");
    expect(SwarmMemberRole.isAuxiliary("narrator")).toBe(true);
    expect(SwarmMemberRole.isAuxiliary("monitor")).toBe(true);
    expect(SwarmMemberRole.isAuxiliary("worker")).toBe(false);
    expect(SwarmMemberRole.isAuxiliary("coordinator")).toBe(false);
  });

  test("parseBoardTime matches Dart DateTime.tryParse semantics", () => {
    expect(parseBoardTime(null)).toBeNull();
    expect(parseBoardTime("   ")).toBeNull();
    expect(parseBoardTime("not-a-date")).toBeNull();
    expect(parseBoardTime("123")).toBeNull();

    const utc = parseBoardTime("2026-12-04T08:00:05.123456Z");
    expect(utc?.toISOString()).toBe("2026-12-04T08:00:05.123Z");

    const offset = parseBoardTime("2026-12-04T16:00:05+08:00");
    expect(offset?.toISOString()).toBe("2026-12-04T08:00:05.000Z");

    const compactOffset = parseBoardTime("2026-12-04T03:00:05-0500");
    expect(compactOffset?.toISOString()).toBe("2026-12-04T08:00:05.000Z");

    const localSpace = parseBoardTime("2026-11-28 18:30:00");
    expect(localSpace?.getTime()).toBe(
      new Date(2026, 10, 28, 18, 30, 0).getTime(),
    );

    const dateOnly = parseBoardTime("2026-11-28");
    expect(dateOnly?.getTime()).toBe(new Date(2026, 10, 28, 0, 0, 0).getTime());
  });

  test("builds SwarmSnapshot from real Antigravity swarm disk layout", () => {
    const membersJson = JSON.stringify({
      title: "Parallel parser refactor",
      members: {
        coordinator: {
          conversation_id: "conv-coord",
          role: "coordinator",
          phase: "RUNNING",
          wake_mode: "mentions",
          last_read_seq: 4,
          killed: false,
          model: "gemini-4-neon-high",
        },
        parser: {
          conversation_id: "conv-parser",
          role: "worker",
          phase: "RUNNING",
          wake_mode: "working",
          workspace_mode: "share",
          last_read_seq: 3,
          killed: false,
          model: "gemini-4-neon-high",
        },
        verifier: {
          conversation_id: "conv-verifier",
          role: "worker",
          phase: "RUNNING",
          wake_mode: "mentions",
          last_read_seq: 2,
          killed: false,
          model: "claude-opus-5-5-high",
        },
        "old-worker": {
          conversation_id: "conv-old",
          role: "worker",
          phase: "KILLED",
          killed: true,
          model: "gemini-3.8-flash-low",
        },
      },
    });
    const boardJsonl = [
      JSON.stringify({
        seq: 1,
        agent: "coordinator",
        text: "@parser Refactor lib/parser.dart and post [done].",
        time: "2026-11-28 18:30:00",
        kind: "brief",
      }),
      JSON.stringify({
        seq: 2,
        agent: "coordinator",
        text: "@verifier Wait for @parser and verify tests.",
        time: "2026-11-28 18:30:01",
        kind: "brief",
      }),
      JSON.stringify({
        seq: 3,
        agent: "parser",
        text: "@verifier [done] Refactored parser, see #1. All unit tests pass.",
        time: "2026-11-28 18:32:10",
      }),
      JSON.stringify({
        seq: 4,
        agent: "verifier",
        text: "@coordinator [done] Verified #3, zero regressions.",
        time: "2026-11-28 18:33:05",
      }),
    ].join("\n");
    const planJson = JSON.stringify({
      goal: {
        title: "Refactor parser safely",
        line: "Split lexing, update AST, verify tests.",
      },
      tasks: { parser: "Refactor parser.dart", verifier: "Verify diff" },
      threads: [
        {
          id: "t-parse",
          title: "Parser core",
          goal: "Clean AST output",
          tasks: ["parser", "verifier"],
        },
      ],
    });
    const parserTranscript = JSON.stringify({
      step_index: 1,
      type: "PLANNER_RESPONSE",
      status: "DONE",
      model: "gemini-4-neon-high",
      input_tokens: 12400,
      output_tokens: 320,
      tool_calls: [
        {
          name: "edit_file",
          args: { Path: '"/repo/lib/parser.dart"' },
        },
      ],
    });

    const snap = buildSwarmSnapshot({
      swarmId: "conv-coord",
      membersJson,
      boardJsonl,
      planJson,
      transcripts: {
        "conv-parser": summarizeWorkerTranscript(parserTranscript),
      },
    });

    expect(snap).not.toBeNull();
    expect(snap!.title).toBe("Parallel parser refactor");
    expect(snap!.headSeq).toBe(4);
    expect(snap!.members).toHaveLength(4);
    expect(snap!.members.map((m) => m.name)).toEqual([
      "parser",
      "coordinator",
      "verifier",
      "old-worker",
    ]);
    expect(snap!.activeCount).toBe(1);
    expect(snap!.waitingCount).toBe(2);
    expect(snap!.killedCount).toBe(1);
    expect(snap!.hasActiveWorkers).toBe(true);
    expect(snap!.isCompleted).toBe(false);
    expect(snap!.memberNamed("parser")!.currentActivity).toBe(
      "Editing parser.dart",
    );
    expect(snap!.memberNamed("parser")!.workspaceMode).toBe("share");
    expect(snap!.memberNamed("parser")!.brief).toBe(
      "@parser Refactor lib/parser.dart and post [done].",
    );
    expect(snap!.memberNamed("verifier")!.unreadCount).toBe(2);
    expect(snap!.memberNamed("old-worker")!.unreadCount).toBe(0);
    expect(snap!.plan?.goalTitle).toBe("Refactor parser safely");
    expect(snap!.edges.map((e) => `${e.from}->${e.to}:${e.directCount}`)).toEqual(
      [
        "coordinator->parser:2",
        "coordinator->verifier:1",
        "parser->verifier:1",
        "verifier->coordinator:1",
      ],
    );
    expect(snap!.edgesUpTo(2)).toHaveLength(2);
    expect(snap!.messages[0]!.isBrief).toBe(true);
    expect(snap!.messages[0]!.isDone).toBe(false);
    expect(snap!.messages[2]!.isDone).toBe(true);
    expect(snap!.channels.map((c) => c.name)).toEqual(["main"]);

    // JSON round-trip preserves all fields.
    const roundTrip = SwarmSnapshot.fromJson(
      snap!.toJson() as unknown as Record<string, unknown>,
    );
    expect(roundTrip.toJson()).toEqual(snap!.toJson());
    expect(roundTrip.plan?.threads[0]!.title).toBe("Parser core");
  });

  test("sorts members by status, coordinator, primary vs auxiliary, and UTF-16 code units", () => {
    const snap = buildSwarmSnapshot({
      swarmId: "s",
      membersJson: JSON.stringify({
        title: "",
        members: {
          "monitor-1": {
            conversation_id: "c1",
            role: "worker",
            wake_mode: "mentions",
          },
          zebra: { conversation_id: "c2", wake_mode: "mentions" },
          Alpha: { conversation_id: "c3", wake_mode: "mentions" },
          narrator: { conversation_id: "c4", wake_mode: "mentions" },
          coordinator: { conversation_id: "c5", wake_mode: "mentions" },
          stopped1: { conversation_id: "c6" },
          killed1: { conversation_id: "c7", killed: true },
          worker1: {
            conversation_id: "c8",
            wake_mode: "working",
            applied_model: "applied",
            model: "mid",
            desired_model: "desired",
          },
        },
      }),
      boardJsonl: [
        JSON.stringify({ seq: 1, agent: "coordinator", text: "hi", channel: "z" }),
        JSON.stringify({ seq: 2, agent: "coordinator", text: "hi", channel: "a" }),
        JSON.stringify({ seq: 3, agent: "coordinator", text: "hi" }),
      ].join("\n"),
    })!;
    expect(snap.title).toBe("Swarm");
    // UTF-16: 'A' (65) < 'z' (122); coordinator first in waiting; auxiliary after primary.
    expect(snap.members.map((m) => m.name)).toEqual([
      "worker1",
      "coordinator",
      "Alpha",
      "zebra",
      "monitor-1",
      "narrator",
      "stopped1",
      "killed1",
    ]);
    expect(snap.memberNamed("worker1")!.model).toBe("applied");
    expect(snap.channels.map((c) => c.name)).toEqual(["main", "a", "z"]);
  });

  test("handles allowUnwrittenWorking, invalid JSON, expandAll, isCompleted, and allAttention", () => {
    expect(
      buildSwarmSnapshot({
        swarmId: "s",
        membersJson: "{bad",
        boardJsonl: "",
      }),
    ).toBeNull();
    expect(
      buildSwarmSnapshot({
        swarmId: "s",
        membersJson: "[]",
        boardJsonl: "",
      }),
    ).toBeNull();

    const snap = buildSwarmSnapshot({
      swarmId: "s",
      membersJson: JSON.stringify({
        members: {
          coordinator: {
            conversation_id: "c0",
            role: "coordinator",
            wake_mode: "working",
          },
          w1: { conversation_id: "c1", wake_mode: "working", desired_model: "m1" },
          w2: { conversation_id: "c2", phase: "RUNNING" },
          narrator: { conversation_id: "c3", wake_mode: "mentions" },
        },
      }),
      boardJsonl: [
        JSON.stringify({ seq: 1, agent: "coordinator", text: "@w1 @all @narrator go" }),
        JSON.stringify({ seq: 2, agent: "narrator", text: "@w1 ignored aux" }),
        JSON.stringify({ seq: 3, agent: "coordinator", text: "[stall] blocked" }),
        "{half-written",
      ].join("\n"),
      planJson: "{bad",
      viewJson: "{bad",
      allowUnwrittenWorking: false,
      transcripts: {
        c1: summarizeWorkerTranscript(
          JSON.stringify({
            type: "ERROR_MESSAGE",
            content: "RESOURCE_EXHAUSTED 429",
          }),
        ),
      },
    })!;
    expect(snap.plan).toBeNull();
    expect(snap.overview).toBeNull();
    expect(snap.memberNamed("coordinator")!.status).toBe("stopped");
    expect(snap.memberNamed("w2")!.status).toBe("stopped");
    expect(snap.memberNamed("w1")!.status).toBe("waiting");
    expect(snap.memberNamed("w1")!.model).toBe("m1");
    expect(snap.memberNamed("w1")!.failureIsQuota).toBe(true);
    expect(snap.messages).toHaveLength(3);
    expect(snap.messages[2]!.isStall).toBe(true);
    expect(snap.allAttention).toHaveLength(1);
    expect(snap.allAttention[0]!.kind).toBe("quota");
    expect(snap.allAttention[0]!.id).toBe("sys-w1");

    const expanded = computeSwarmEdges(snap.messages, snap.members, {
      expandAll: true,
    });
    expect(
      expanded.map((e) => `${e.from}->${e.to}:${e.directCount}/${e.viaAllCount}`),
    ).toEqual(["coordinator->w1:1/0", "coordinator->w2:0/1"]);
    expect(expanded[0]!.totalCount).toBe(1);
  });

  test("parses thinking + batched tool_calls 1-to-1 and handles all tool kinds", () => {
    const jsonl = [
      JSON.stringify({
        step_index: 2,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        model: "gemini-4-neon-high",
        input_tokens: 1000,
        cache_read_input_tokens: 200,
        cache_creation_input_tokens: 50,
        output_tokens: 200,
        thought_tokens: 999,
        thinking: "先读取 swarm_model.dart，再运行相关测试。",
        tool_calls: [
          {
            name: "read_file",
            args: {
              Path: '"/Users/me/lib/swarm/swarm_model.dart"',
              StartLine: "1",
              EndLine: "800",
            },
          },
          {
            name: "run_command",
            args: {
              CommandLine: '"flutter test test/swarm/swarm_model_test.dart"',
              toolSummary: '"Run swarm tests"',
            },
          },
          {
            name: "post_message",
            args: { text: '"@coordinator hi\\nline2"' },
          },
        ],
      }),
      JSON.stringify({
        step_index: 3,
        type: "GENERIC",
        status: "DONE",
        content: "Created At: 2026-11-28\nShowing lines 1-800\nCompleted At: 2026-11-28",
      }),
      JSON.stringify({
        step_index: 4,
        type: "GENERIC",
        status: "DONE",
        content: "Created At: 2026-11-28\nAll tests passed!",
      }),
      JSON.stringify({
        step_index: 5,
        type: "GENERIC",
        status: "DONE",
        content: "Posted seq 5",
      }),
    ].join("\n");

    const steps = parseWorkerTranscriptSteps(jsonl);
    expect(steps).toHaveLength(4);
    expect(steps[0]!.kind).toBe("thought");
    expect(steps[1]!.toolName).toBe("read_file");
    expect(steps[1]!.path).toBe("/Users/me/lib/swarm/swarm_model.dart");
    expect(steps[1]!.target).toBe("swarm_model.dart");
    expect(steps[1]!.range).toBe("L1-800");
    expect(steps[1]!.detail).toBe("Showing lines 1-800");
    expect(steps[1]!.inputTokens).toBe(1000);
    expect(steps[1]!.cacheReadTokens).toBe(200);
    expect(steps[1]!.outputTokens).toBe(200);
    expect(steps[2]!.toolName).toBe("run_command");
    expect(steps[2]!.title).toBe("Run swarm tests");
    expect(steps[2]!.target).toBe("flutter test test/swarm/swarm_model_test.dart");
    expect(steps[2]!.detail).toBe("All tests passed!");
    expect(steps[2]!.inputTokens).toBe(0);
    // post_message preserves original message detail instead of GENERIC output.
    expect(steps[3]!.target).toBe("@coordinator hi");
    expect(steps[3]!.detail).toBe("@coordinator hi\nline2");

    const staleSummary = summarizeWorkerTranscript(jsonl, { stale: true });
    expect(staleSummary.isWorking).toBe(false);
    expect(staleSummary.stale).toBe(true);
    expect(staleSummary.currentActivity).toBeNull();
    // reasoning/thought tokens excluded from totalTokens
    expect(staleSummary.totalTokens).toBe(1000 + 200 + 50 + 200);

    // Additional tool kinds + truncation + swarm_wait settling.
    const longOut = "z".repeat(1300);
    const acc = new WorkerTranscriptAccumulator();
    acc.addContent(
      [
        JSON.stringify({
          type: "PLANNER_RESPONSE",
          status: "DONE",
          tool_calls: [
            { name: "grep_search", args: { SearchPath: '"/E:/repo"' } },
            { name: "find_by_name", args: {} },
            { name: "list_dir", args: { DirectoryPath: '"/a/b/dir"' } },
            { name: "read_board", args: {} },
            { name: "swarm_wait", args: {} },
            { name: "", args: {} },
          ],
        }),
        JSON.stringify({ type: "GENERIC", status: "ERROR", content: longOut }),
      ].join("\n"),
    );
    const sum = acc.buildSummary();
    expect(sum.steps[0]!.target).toBe("E:/repo");
    expect(sum.steps[0]!.detail).toBe(`${"z".repeat(1200)}…`);
    expect(sum.steps[0]!.isError).toBe(true);
    expect(sum.steps[1]!.target).toBe("");
    expect(sum.steps[2]!.title).toBe("Listing dir");
    expect(sum.steps[3]!.title).toBe("Reading board");
    expect(sum.steps[4]!.title).toBe("Waiting on board");
    expect(sum.steps[5]!.title).toBe("Working…");
    expect(sum.steps[5]!.toolName).toBeNull();
    expect(sum.isWorking).toBe(false);
    expect(summarizeWorkerTranscript("")).toBe(EMPTY_TRANSCRIPT_SUMMARY);
  });

  test("compacts long transcripts while keeping exact token totals and recent 120 steps", () => {
    const lines: string[] = [];
    for (let i = 1; i <= 260; i++) {
      lines.push(
        JSON.stringify({
          step_index: i,
          type: "PLANNER_RESPONSE",
          status: "DONE",
          input_tokens: 10,
          output_tokens: 5,
          tool_calls: [
            { name: "read_file", args: { Path: `"/repo/file_${i}.dart"` } },
          ],
        }),
      );
      lines.push(
        JSON.stringify({
          step_index: i * 1000,
          type: "GENERIC",
          status: "DONE",
          content: `output ${i}`,
        }),
      );
    }
    const content = lines.join("\n");
    const summary = summarizeWorkerTranscript(content);
    expect(summary.hasTranscript).toBe(true);
    expect(summary.isWorking).toBe(true);
    expect(summary.stepsCount).toBe(260);
    expect(summary.totalTokens).toBe(260 * 15);
    expect(summary.steps).toHaveLength(120);
    expect(summary.steps[0]!.index).toBe(141);
    expect(summary.steps[119]!.index).toBe(260);
    expect(summary.steps[119]!.detail).toBe("output 260");

    // parseWorkerTranscriptSteps does NOT compact.
    expect(parseWorkerTranscriptSteps(content)).toHaveLength(260);
  });

  test("caps WorkerTranscriptAccumulator.usage while keeping usageSince cursor monotonic", () => {
    const acc = new WorkerTranscriptAccumulator();
    const limit = WorkerTranscriptAccumulator.maxRecentUsage;
    const threshold = limit * 2;
    let cursor = 0;

    for (let i = 1; i <= threshold; i++) {
      acc.addLine(
        JSON.stringify({
          step_index: i,
          type: "PLANNER_RESPONSE",
          status: "DONE",
          input_tokens: 10,
          output_tokens: 5,
          thinking: `step ${i}`,
        }),
      );
    }
    expect(acc.usageEntries).toHaveLength(threshold);
    const first = acc.usageSince(cursor);
    expect(first.entries).toHaveLength(threshold);
    expect(first.nextCursor).toBe(threshold);
    cursor = first.nextCursor;

    // Trigger compaction by appending one more entry.
    acc.addLine(
      JSON.stringify({
        step_index: threshold + 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        input_tokens: 10,
        output_tokens: 5,
        thinking: `step ${threshold + 1}`,
      }),
    );
    expect(acc.usageEntries).toHaveLength(limit);
    expect(acc.usageEntries[0]!.stepIndex).toBe(threshold + 2 - limit);
    expect(acc.usageEntries[limit - 1]!.stepIndex).toBe(threshold + 1);
    expect(acc.buildSummary().totalTokens).toBe((threshold + 1) * 15);

    // Cursor seamlessly delivers just the new entry despite compaction.
    const next = acc.usageSince(cursor);
    expect(next.entries.map((e) => e.stepIndex)).toEqual([threshold + 1]);
    expect(next.nextCursor).toBe(threshold + 1);
    cursor = next.nextCursor;

    // Clone preserves usageBase so cursor continues to work.
    const cloned = acc.clone();
    cloned.addLine(
      JSON.stringify({
        step_index: threshold + 2,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        input_tokens: 10,
        output_tokens: 5,
      }),
    );
    const afterClone = cloned.usageSince(cursor);
    expect(afterClone.entries.map((e) => e.stepIndex)).toEqual([threshold + 2]);

    // Resetting the accumulator drops cursor forward cleanly.
    acc.reset();
    acc.addLine(
      JSON.stringify({
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        input_tokens: 3,
        output_tokens: 2,
      }),
    );
    const afterReset = acc.usageSince(cursor);
    expect(afterReset.entries.map((e) => e.stepIndex)).toEqual([1]);
    expect(afterReset.nextCursor).toBe(1);
  });

  test("withTrailingLine applies an uncommitted line without mutating committed board state", () => {
    const board = new SwarmBoardAccumulator();
    const index = new RosterMentionIndex(["coordinator", "worker"]);
    board.addLine(
      JSON.stringify({
        seq: 1,
        agent: "coordinator",
        text: "hello @worker",
        time: "2026-12-04T08:00:00Z",
      }),
      index,
    );

    const seen = board.withTrailingLine(
      JSON.stringify({
        seq: 2,
        agent: "coordinator",
        kind: "brief",
        text: "@worker do task",
        time: "2026-12-04T08:00:05Z",
        channel: "ops",
      }),
      index,
      (effective) => ({
        count: effective.messages.length,
        brief: effective.briefs.get("worker"),
        postCount: effective.postCount.get("coordinator"),
        lastSeq: effective.lastPostSeq.get("coordinator"),
        lastTime: effective.lastPostTime.get("coordinator"),
        channels: effective.buildChannels().map((c) => c.name),
      }),
    );
    expect(seen).toEqual({
      count: 2,
      brief: "@worker do task",
      postCount: 2,
      lastSeq: 2,
      lastTime: "2026-12-04T08:00:05Z",
      channels: ["main", "ops"],
    });

    // Committed state must remain untouched.
    expect(board.messages).toHaveLength(1);
    expect(board.briefs.has("worker")).toBe(false);
    expect(board.postCount.get("coordinator")).toBe(1);
    expect(board.lastPostSeq.get("coordinator")).toBe(1);
    expect(board.lastPostTime.get("coordinator")).toBe("2026-12-04T08:00:00Z");
    expect(board.buildChannels().map((c) => c.name)).toEqual(["main"]);

    // Partial / malformed trailing line is a no-op.
    const unchanged = board.withTrailingLine("{partial", index, (b) => b.messages.length);
    expect(unchanged).toBe(1);
  });

  test("cross-check: serialized SwarmSnapshot and SwarmWorkerStep JSON match Dart fromJson verbatim", () => {
    const dartSource = readFileSync(
      join(
        import.meta.dir,
        "../../../../packages/bao_remote/lib/src/acp/swarm_model.dart",
      ),
      "utf8",
    );
    const updatedAtMs = 1764354785123;
    const msgTsMs = 1764354600000;

    // 1. Maximal snapshot & step (every optional field populated).
    const fullStep = new SwarmWorkerStep({
      index: 7,
      kind: "tool",
      title: "Reading a.ts",
      detail: "ok",
      time: "2026-11-28T18:30:00Z",
      model: "gemini-4-neon-high",
      toolName: "read_file",
      path: "/repo/a.ts",
      target: "a.ts",
      range: "L1-10",
      isError: true,
      inputTokens: 100,
      cacheReadTokens: 200,
      outputTokens: 50,
    });
    const fullSnap = new SwarmSnapshot({
      swarmId: "swarm-1",
      title: "Full",
      brainDir: "/tmp/brain",
      members: [
        new SwarmMember({
          name: "w1",
          conversationId: "c1",
          role: "worker",
          status: "working",
          model: "m",
          workspaceMode: "share",
          channels: ["main", "ui"],
          wakeMode: "working",
          waitSince: 1,
          lastReadSeq: 2,
          postsCount: 3,
          unreadCount: 4,
          stepsCount: 5,
          currentActivity: "Reading a.ts",
          lastPostSeq: 6,
          lastPostTime: "2026-11-28 18:30:00",
          failure: "429",
          failureIsQuota: true,
          brief: "Do work",
          totalTokens: 350,
          steps: [fullStep],
        }),
      ],
      messages: [
        new SwarmMessage({
          seq: 1,
          agent: "w1",
          text: "@coordinator @#ui @all hi",
          time: "2026-11-28T18:30:00Z",
          timestamp: new Date(msgTsMs),
          kind: "brief",
          channel: "ui",
          mentions: ["coordinator"],
          channelMentions: ["ui"],
          isAll: true,
        }),
      ],
      channels: [
        new SwarmChannel({
          name: "ui",
          topic: "UI work",
          archived: true,
          postCount: 1,
        }),
      ],
      edges: [
        new SwarmEdge({
          from: "w1",
          to: "coordinator",
          directCount: 2,
          viaAllCount: 1,
        }),
      ],
      plan: new SwarmPlan({
        goalTitle: "Goal",
        goalLine: "Line",
        tasks: { w1: "Task" },
        threads: [
          new SwarmPlanThread({
            id: "t1",
            title: "Thread",
            goal: "Subgoal",
            tasks: ["w1"],
          }),
        ],
      }),
      overview: SwarmOverviewData.fromJson({
        headline: "On track",
        phase: { label: "Build", index: 1, total: 3 },
        attention: [
          {
            id: "a1",
            kind: "review",
            severity: "high",
            title: "Check PR",
            why: "Big diff",
            refs: [{ seq: 1, member: "w1" }],
          },
        ],
        workstreams: [
          new SwarmWorkstream({
            id: "ws1",
            title: "Core",
            state: "active",
            owners: ["w1"],
            note: "Almost done",
          }).toJson(),
        ],
        milestones: [{ text: "M1" }, "M2"],
        risks: [{ text: "R1" }, "R2"],
      }),
      updatedAt: new Date(updatedAtMs),
    });

    const json = fullSnap.toJson();
    expect(JSON.stringify(fullSnap)).toBe(JSON.stringify(json));

    expect(Object.keys(json).sort()).toEqual([
      "brainDir",
      "channels",
      "edges",
      "members",
      "messages",
      "overview",
      "plan",
      "swarmId",
      "title",
      "updatedAt",
    ]);
    expect(json.updatedAt).toBe(updatedAtMs);
    expect(typeof json.updatedAt).toBe("number");

    expect(Object.keys(json.members[0]!).sort()).toEqual([
      "brief",
      "channels",
      "conversationId",
      "currentActivity",
      "failure",
      "failureIsQuota",
      "lastPostSeq",
      "lastPostTime",
      "lastReadSeq",
      "model",
      "name",
      "postsCount",
      "role",
      "status",
      "steps",
      "stepsCount",
      "totalTokens",
      "unreadCount",
      "waitSince",
      "wakeMode",
      "workspaceMode",
    ]);
    expect(Object.keys(json.members[0]!.steps![0]!).sort()).toEqual([
      "cacheReadTokens",
      "detail",
      "index",
      "inputTokens",
      "isError",
      "kind",
      "model",
      "outputTokens",
      "path",
      "range",
      "target",
      "time",
      "title",
      "toolName",
    ]);
    expect(Object.keys(json.messages[0]!).sort()).toEqual([
      "agent",
      "channel",
      "channelMentions",
      "isAll",
      "kind",
      "mentions",
      "seq",
      "text",
      "time",
      "timestamp",
    ]);
    expect(json.messages[0]!.timestamp).toBe(msgTsMs);
    expect(Object.keys(json.channels![0]!).sort()).toEqual([
      "archived",
      "name",
      "postCount",
      "topic",
    ]);
    expect(Object.keys(json.edges[0]!).sort()).toEqual([
      "directCount",
      "from",
      "to",
      "viaAllCount",
    ]);
    expect(Object.keys(json.plan!).sort()).toEqual([
      "goal",
      "tasks",
      "threads",
    ]);
    expect(Object.keys(json.plan!.threads![0]!).sort()).toEqual([
      "goal",
      "id",
      "tasks",
      "title",
    ]);
    expect(Object.keys(json.overview!).sort()).toEqual([
      "attention",
      "headline",
      "milestones",
      "phase",
      "risks",
      "workstreams",
    ]);
    expect(Object.keys(json.overview!.attention![0]!).sort()).toEqual([
      "id",
      "kind",
      "member",
      "refSeq",
      "severity",
      "title",
      "why",
    ]);
    expect(json.overview!.attention![0]!.member).toBe("w1");
    expect(json.overview!.attention![0]!.refSeq).toBe(1);
    expect(json.overview!.milestones).toEqual(["M1", "M2"]);
    expect(json.overview!.risks).toEqual(["R1", "R2"]);
    expect(Object.keys(json.overview!.workstreams![0]!).sort()).toEqual([
      "id",
      "note",
      "owners",
      "state",
      "title",
    ]);

    // Verify every serialized key exists in Dart's swarm_model.dart.
    const allKeys = new Set<string>();
    const collectKeys = (v: unknown) => {
      if (Array.isArray(v)) v.forEach(collectKeys);
      else if (v && typeof v === "object") {
        for (const [k, val] of Object.entries(v)) {
          if (k !== "w1") allKeys.add(k);
          collectKeys(val);
        }
      }
    };
    collectKeys(json);
    for (const key of allKeys) {
      expect(dartSource).toContain(`'${key}'`);
    }

    // 2. Minimal snapshot & step (conditional keys omitted verbatim like Dart).
    const minSnap = new SwarmSnapshot({
      swarmId: "s",
      title: "Min",
      members: [
        new SwarmMember({
          name: "c",
          conversationId: "c0",
          role: "coordinator",
          status: "stopped",
        }),
      ],
      messages: [new SwarmMessage({ seq: 1, agent: "c", text: "hi" })],
      edges: [new SwarmEdge({ from: "c", to: "w", directCount: 1 })],
      plan: new SwarmPlan({
        threads: [new SwarmPlanThread({ id: "t", title: "T" })],
      }),
      overview: new SwarmOverviewData({ phaseIndex: 1 }),
    }).toJson();
    expect(Object.keys(minSnap).sort()).toEqual([
      "edges",
      "members",
      "messages",
      "overview",
      "plan",
      "swarmId",
      "title",
    ]);
    expect(Object.keys(minSnap.members[0]!).sort()).toEqual([
      "conversationId",
      "lastReadSeq",
      "name",
      "postsCount",
      "role",
      "status",
      "stepsCount",
      "unreadCount",
      "waitSince",
      "workspaceMode",
    ]);
    expect(Object.keys(minSnap.messages[0]!).sort()).toEqual([
      "agent",
      "channel",
      "seq",
      "text",
    ]);
    expect(Object.keys(minSnap.edges[0]!).sort()).toEqual([
      "directCount",
      "from",
      "to",
    ]);
    expect(minSnap.plan).toEqual({
      threads: [{ id: "t", title: "T", tasks: [] }],
    });
    // phase is omitted when phaseLabel is null.
    expect(minSnap.overview).toEqual({});
    expect(
      Object.keys(
        new SwarmWorkerStep({ index: 0, kind: "reply", title: "hi" }).toJson(),
      ).sort(),
    ).toEqual(["index", "kind", "title"]);
    expect(new SwarmAttention({ id: "1", kind: "fyi", severity: "low", title: "t" }).toJson()).toEqual({
      id: "1",
      kind: "fyi",
      severity: "low",
      title: "t",
    });
    expect(new SwarmBoardAccumulator().buildChannels()).toEqual([]);
    expect(new WorkerUsageEntry({ stepIndex: 1, inputTokens: 1, outputTokens: 2, reasoningTokens: 9 }).totalTokens).toBe(3);
  });
});

// ---------------------------------------------------------------------------
// SwarmWatcher & filesystem readers
// ---------------------------------------------------------------------------

describe("SwarmWatcher & readers", () => {
  test("readSwarmSnapshotSync and readSwarmWorkerTranscript handle missing files and path/symlink safety", async () => {
    const tmp = makeTempDir();
    const outside = makeTempDir("agy-outside-");
    const secretFile = join(outside, "secret.json");
    writeFileSync(
      secretFile,
      JSON.stringify({ title: "LEAKED", members: {} }),
    );
    const secretTranscript = join(outside, "transcript.jsonl");
    writeFileSync(
      secretTranscript,
      `${JSON.stringify({ type: "PLANNER_RESPONSE", status: "DONE", content: "LEAKED" })}\n`,
    );

    expect(readSwarmSnapshotSync(tmp, "missing")).toBeNull();
    expect(readSwarmSnapshotSync(join(tmp, "nope"), "s1")).toBeNull();
    expect(await readSwarmWorkerTranscript(tmp, "missing")).toEqual([]);
    expect(await readSwarmWorkerTranscript("", "s1")).toEqual([]);
    expect(await readSwarmWorkerTranscript(tmp, "")).toEqual([]);

    // Traversal / unsafe IDs rejected.
    for (const badId of [
      "",
      ".",
      "..",
      "../outside",
      "a/b",
      "a\\b",
      "C:evil",
      "id\0null",
    ]) {
      expect(readSwarmSnapshotSync(tmp, badId)).toBeNull();
      expect(await readSwarmWorkerTranscript(tmp, badId)).toEqual([]);
    }

    // Symlinked members.json pointing outside brainDir rejected.
    const s1Dir = join(tmp, "s1", ".system_generated", "swarm");
    mkdirSync(s1Dir, { recursive: true });
    symlinkSync(secretFile, join(s1Dir, "members.json"));
    expect(readSwarmSnapshotSync(tmp, "s1")).toBeNull();

    // Symlinked swarm directory pointing outside brainDir rejected.
    const s2Parent = join(tmp, "s2", ".system_generated");
    mkdirSync(s2Parent, { recursive: true });
    const outsideSwarm = join(outside, "swarm");
    mkdirSync(outsideSwarm, { recursive: true });
    writeFileSync(
      join(outsideSwarm, "members.json"),
      JSON.stringify({ title: "LEAKED", members: {} }),
    );
    symlinkSync(outsideSwarm, join(s2Parent, "swarm"));
    expect(readSwarmSnapshotSync(tmp, "s2")).toBeNull();

    // Symlinked worker transcript pointing outside brainDir rejected.
    const s3Logs = join(tmp, "w-sym", ".system_generated", "logs");
    mkdirSync(s3Logs, { recursive: true });
    symlinkSync(secretTranscript, join(s3Logs, "transcript.jsonl"));
    expect(await readSwarmWorkerTranscript(tmp, "w-sym")).toEqual([]);

    writeSwarmFiles(tmp, "s3", {
      members: {
        title: "Safe Swarm",
        members: {
          "w-sym": {
            conversation_id: "w-sym",
            role: "worker",
            wake_mode: "mentions",
          },
          "w-trav": {
            conversation_id: "../outside",
            role: "worker",
            wake_mode: "mentions",
          },
        },
      },
    });
    const snap = readSwarmSnapshotSync(tmp, "s3");
    expect(snap).not.toBeNull();
    expect(snap!.memberNamed("w-sym")!.steps).toEqual([]);
    expect(snap!.memberNamed("w-trav")!.steps).toEqual([]);
  });

  test("readSwarmSnapshotSync respects activeSince and stoppedUntil", async () => {
    const tmp = makeTempDir();
    writeSwarmFiles(tmp, "s1", {
      members: {
        title: "Stale Check",
        members: {
          w1: { conversation_id: "c1", role: "worker", wake_mode: "working" },
          w2: { conversation_id: "c2", role: "worker", wake_mode: "working" },
        },
      },
    });
    const tFile = writeTranscript(tmp, "c1", [
      {
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        tool_calls: [{ name: "read_file", args: { Path: "/a" } }],
      },
    ]);
    const oldDate = new Date(Date.now() - 60_000);
    utimesSync(tFile, oldDate, oldDate);

    const staleSnap = readSwarmSnapshotSync(tmp, "s1", {
      activeSince: new Date(Date.now() - 1_000),
      stoppedUntil: { w2: new Date(Date.now() + 10_000) },
    })!;
    expect(staleSnap.memberNamed("w1")!.status).toBe("stopped");
    expect(staleSnap.memberNamed("w2")!.status).toBe("stopped");

    const steps = await readSwarmWorkerTranscript(tmp, "c1");
    expect(steps).toHaveLength(1);
    expect(steps[0]!.toolName).toBe("read_file");
  });

  test("SwarmWatcher emits snapshot when swarm files appear on disk and closes cleanly", async () => {
    const tmp = makeTempDir();
    const swarmId = "11111111-2222-3333-4444-555555555555";
    const received: SwarmSnapshot[] = [];
    const watcher = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 40,
        debounceMs: 10,
        onSnapshot: (s) => received.push(s),
      }),
    );
    watcher.start();
    expect(received).toHaveLength(0);

    const { boardFile } = writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Live Watch Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [
        {
          seq: 1,
          agent: "coordinator",
          text: "@all starting",
          time: "2026-11-28 18:45:00",
        },
      ],
    });
    watcher.checkNow();
    await delay(80);
    expect(received.length).toBeGreaterThanOrEqual(1);
    expect(received.at(-1)!.title).toBe("Live Watch Swarm");
    expect(received.at(-1)!.messages).toHaveLength(1);

    const countBeforeClose = received.length;
    watcher.close();
    appendFileSync(
      boardFile,
      `${JSON.stringify({ seq: 2, agent: "coordinator", text: "after close" })}\n`,
    );
    await delay(100);
    expect(received).toHaveLength(countBeforeClose);
  });

  test("SwarmWatcher incrementally parses appended transcripts, partial UTF-8/JSON lines, truncation, and state overrides", async () => {
    const tmp = makeTempDir();
    const swarmId = "swarm-inc-coord";
    const workerConvId = "swarm-inc-worker-1";

    const { boardFile, planFile } = writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Incremental Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "mentions",
            killed: false,
          },
          "worker-1": {
            conversation_id: workerConvId,
            role: "worker",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [
        { seq: 1, agent: "coordinator", text: "@worker-1 start", kind: "brief" },
      ],
    });

    const step1 = JSON.stringify({
      step_index: 1,
      type: "PLANNER_RESPONSE",
      status: "DONE",
      input_tokens: 100,
      output_tokens: 25,
      tool_calls: [{ name: "read_file", args: { Path: '"/repo/a.dart"' } }],
    });
    const step2 = JSON.stringify({
      step_index: 2,
      type: "GENERIC",
      status: "DONE",
      content: "file body ok",
    });
    const step3 = JSON.stringify({
      step_index: 3,
      type: "PLANNER_RESPONSE",
      status: "DONE",
      input_tokens: 200,
      output_tokens: 50,
      content: "All done!",
      tool_calls: [],
    });

    const logsDir = join(tmp, workerConvId, ".system_generated", "logs");
    mkdirSync(logsDir, { recursive: true });
    const transcriptFile = join(logsDir, "transcript.jsonl");
    writeFileSync(transcriptFile, `${step1}\n${step2.slice(0, 15)}`);

    const received: SwarmSnapshot[] = [];
    const watcher = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: (s) => received.push(s),
      }),
    );
    watcher.start();

    expect(received).toHaveLength(1);
    let w1 = received.at(-1)!.memberNamed("worker-1")!;
    expect(w1.status).toBe("working");
    expect(w1.stepsCount).toBe(1);
    expect(w1.totalTokens).toBe(125);
    expect(w1.steps).toHaveLength(1);
    expect(w1.steps[0]!.detail).toBeNull();

    // Idle checkNow() short-circuits with no emit.
    watcher.checkNow();
    expect(received).toHaveLength(1);

    // Finish step 2 without trailing newline -> visible immediately.
    await delay(5);
    appendFileSync(transcriptFile, step2.slice(15));
    watcher.checkNow();
    expect(received).toHaveLength(2);
    w1 = received.at(-1)!.memberNamed("worker-1")!;
    expect(w1.steps).toHaveLength(1);
    expect(w1.steps[0]!.detail).toBe("file body ok");

    // Append newline + step 3 + incomplete multi-byte UTF-8 trailing bytes on board.
    await delay(5);
    appendFileSync(transcriptFile, `\n${step3}\n`);
    const utf8Line = Buffer.from(
      `${JSON.stringify({ seq: 2, agent: "worker-1", text: "@coordinator [done] 完成" })}\n`,
      "utf8",
    );
    const splitAt = utf8Line.indexOf(0xe5) + 1;
    appendFileSync(boardFile, utf8Line.subarray(0, splitAt));
    watcher.checkNow();
    expect(received).toHaveLength(3);
    expect(received.at(-1)!.messages).toHaveLength(1);

    await delay(5);
    appendFileSync(boardFile, utf8Line.subarray(splitAt));
    watcher.checkNow();
    expect(received).toHaveLength(4);
    w1 = received.at(-1)!.memberNamed("worker-1")!;
    expect(w1.status).toBe("waiting");
    expect(w1.stepsCount).toBe(2);
    expect(w1.totalTokens).toBe(375);
    expect(w1.steps).toHaveLength(2);
    expect(w1.steps[1]!.kind).toBe("reply");
    expect(received.at(-1)!.messages).toHaveLength(2);
    expect(received.at(-1)!.messages[1]!.text).toBe("@coordinator [done] 完成");

    // Half-written plan.json ignored, valid plan parsed, deletion clears it.
    writeFileSync(planFile, "{broken");
    watcher.checkNow();
    expect(received.at(-1)!.plan).toBeNull();
    writeFileSync(planFile, JSON.stringify({ goal: { title: "Ship" } }));
    watcher.checkNow();
    expect(received.at(-1)!.plan?.goalTitle).toBe("Ship");
    rmSync(planFile);
    watcher.checkNow();
    expect(received.at(-1)!.plan).toBeNull();

    // markStopped transitions immediately without disk change.
    watcher.markStopped("worker-1", 5_000);
    watcher.checkNow();
    expect(received.at(-1)!.memberNamed("worker-1")!.status).toBe("stopped");

    // Truncate/rewrite transcript smaller -> resets accumulator cleanly.
    await delay(5);
    writeFileSync(transcriptFile, `${step1}\n`);
    watcher.updateActiveSince(new Date(Date.now() - 60_000));
    watcher.checkNow();
    w1 = received.at(-1)!.memberNamed("worker-1")!;
    expect(w1.stepsCount).toBe(1);
    expect(w1.totalTokens).toBe(125);

    // Delete transcript -> clears steps.
    rmSync(transcriptFile);
    watcher.checkNow();
    expect(received.at(-1)!.memberNamed("worker-1")!.steps).toHaveLength(0);
  });

  test("SwarmWatcher.startAsync cold-loads asynchronously and reuses cached disk state on reopen", async () => {
    const tmp = makeTempDir();
    const swarmId = "swarm-async-coord";
    writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Async Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [{ seq: 1, agent: "coordinator", text: "@all ready" }],
    });

    const first: SwarmSnapshot[] = [];
    const ready = new Promise<void>((resolve) => {
      const w1 = trackWatcher(
        new SwarmWatcher({
          brainDir: tmp,
          swarmId,
          pollIntervalMs: 3_600_000,
          onSnapshot: (snap) => {
            first.push(snap);
            resolve();
          },
        }),
      );
      w1.startAsync();
      expect(w1.isSyncInFlight).toBe(true);
      expect(w1.isolateOffloadCount).toBe(1);
    });
    await ready;
    expect(first).toHaveLength(1);
    expect(first[0]!.title).toBe("Async Swarm");
    expect(first[0]!.messages).toHaveLength(1);

    // Reopening hits warm disk cache synchronously.
    const reopened: SwarmSnapshot[] = [];
    const w2 = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: (snap) => reopened.push(snap),
      }),
    );
    w2.startAsync();
    expect(w2.isolateOffloadCount).toBe(0);
    expect(reopened).toHaveLength(1);
    expect(reopened[0]!.title).toBe("Async Swarm");
  });

  test("SwarmWatcher emits incremental worker usage with dedupe and recordUsageSince cutoff", () => {
    const tmp = makeTempDir();
    const swarmId = "swarm-usage-coord";
    const backendConv = "swarm-usage-backend";

    writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Usage Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            model: "gemini-4-neon-high",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
          backend: {
            conversation_id: backendConv,
            role: "worker",
            model: "gemini-4-carbon-medium",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [
        {
          seq: 1,
          agent: "coordinator",
          kind: "brief",
          text: "@backend build backend",
        },
      ],
    });
    writeTranscript(tmp, swarmId, [
      {
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        created_at: "2026-12-04T08:00:00Z",
        model: "gemini-4-neon-high",
        input_tokens: 5000,
        cache_read_tokens: 10000,
        output_tokens: 200,
        content: "Dispatching.",
      },
    ]);
    const backendTranscript = writeTranscript(tmp, backendConv, [
      {
        step_index: 1,
        type: "PLANNER_RESPONSE",
        status: "DONE",
        created_at: "2026-12-04T08:00:05Z",
        model: "gemini-4-carbon-medium",
        input_tokens: 2000,
        cache_read_tokens: 30000,
        output_tokens: 150,
        tool_calls: [{ name: "read_file", args: { Path: "/p/a.dart" } }],
      },
    ]);

    const emitted: SwarmWorkerUsageEvent[] = [];
    const snapshots: SwarmSnapshot[] = [];
    const watcher = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: (s) => snapshots.push(s),
        onWorkerUsage: (evs) => emitted.push(...evs),
      }),
    );
    watcher.start();
    expect(snapshots).toHaveLength(1);
    expect(snapshots[0]!.memberNamed("backend")!.totalTokens).toBe(32150);
    expect(emitted).toHaveLength(1);
    expect(emitted[0]!.memberName).toBe("backend");
    expect(emitted[0]!.conversationId).toBe(backendConv);
    expect(emitted[0]!.brief).toBe("@backend build backend");
    expect(emitted[0]!.usage.stepIndex).toBe(1);
    expect(emitted[0]!.usage.cacheReadTokens).toBe(30000);

    watcher.checkNow();
    expect(emitted).toHaveLength(1);

    appendFileSync(
      backendTranscript,
      `${JSON.stringify({ step_index: 3, type: "PLANNER_RESPONSE", status: "DONE", created_at: "2026-12-04T08:00:20Z", model: "gemini-4-carbon-medium", input_tokens: 500, cache_read_tokens: 32150, output_tokens: 80, content: "Done" })}\n`,
    );
    watcher.checkNow();
    expect(emitted).toHaveLength(2);
    expect(emitted[1]!.usage.stepIndex).toBe(3);

    // Reopening on warm cache does not re-emit.
    watcher.dispose();
    const reopenedEmitted: SwarmWorkerUsageEvent[] = [];
    const w2 = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: () => {},
        onWorkerUsage: (evs) => reopenedEmitted.push(...evs),
      }),
    );
    w2.start();
    expect(reopenedEmitted).toHaveLength(0);

    // Cold restart with recordUsageSince skips historical steps.
    w2.dispose();
    SwarmWatcher.clearDiskCache();
    const resumedEmitted: SwarmWorkerUsageEvent[] = [];
    const w3 = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        recordUsageSince: new Date("2026-12-04T08:01:00Z"),
        onSnapshot: () => {},
        onWorkerUsage: (evs) => resumedEmitted.push(...evs),
      }),
    );
    w3.start();
    expect(resumedEmitted).toHaveLength(0);

    appendFileSync(
      backendTranscript,
      `${JSON.stringify({ step_index: 5, type: "PLANNER_RESPONSE", status: "DONE", created_at: "2026-12-04T08:01:05Z", model: "gemini-4-carbon-medium", input_tokens: 300, cache_read_tokens: 33000, output_tokens: 60, content: "Follow-up done" })}\n`,
    );
    w3.checkNow();
    expect(resumedEmitted).toHaveLength(1);
    expect(resumedEmitted[0]!.usage.stepIndex).toBe(5);
  });

  test("SwarmWatcher offloads when rosterNamesChanged resets a non-empty board", async () => {
    const tmp = makeTempDir();
    const swarmId = "swarm-roster-iso-coord";
    const { membersFile } = writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Roster Offload Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [
        { seq: 1, agent: "coordinator", text: "@late-worker please take over" },
      ],
    });

    const received: SwarmSnapshot[] = [];
    let resolveNext: (() => void) | null = null;
    const watcher = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: (snap) => {
          received.push(snap);
          resolveNext?.();
        },
      }),
    );
    watcher.start();
    expect(received).toHaveLength(1);
    expect(watcher.isolateOffloadCount).toBe(0);
    expect(received[0]!.messages[0]!.mentions).toEqual([]);

    await delay(5);
    writeFileSync(
      membersFile,
      JSON.stringify({
        title: "Roster Offload Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
          "late-worker": {
            conversation_id: "conv-late-worker",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      }),
    );
    const nextPromise = new Promise<void>((r) => {
      resolveNext = r;
    });
    watcher.checkNow();
    expect(watcher.isolateOffloadCount).toBe(1);
    expect(watcher.isSyncInFlight).toBe(true);
    await nextPromise;
    expect(watcher.isSyncInFlight).toBe(false);
    expect(received).toHaveLength(2);
    expect(received[1]!.memberNamed("late-worker")).not.toBeNull();
    expect(received[1]!.messages[0]!.mentions).toEqual(["late-worker"]);
  });

  test("SwarmWatcher offloads large unread delta (> 256 KiB), coalesces overlapping polls, and drops results on dispose", async () => {
    const tmp = makeTempDir();
    const swarmId = "swarm-delta-iso-coord";
    const { boardFile } = writeSwarmFiles(tmp, swarmId, {
      members: {
        title: "Large Delta Swarm",
        members: {
          coordinator: {
            conversation_id: swarmId,
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "working",
            killed: false,
          },
        },
      },
      boardLines: [{ seq: 1, agent: "coordinator", text: "init" }],
    });

    const received: SwarmSnapshot[] = [];
    const watcher = trackWatcher(
      new SwarmWatcher({
        brainDir: tmp,
        swarmId,
        pollIntervalMs: 3_600_000,
        onSnapshot: (s) => received.push(s),
      }),
    );
    watcher.start();
    expect(received).toHaveLength(1);
    expect(watcher.isolateOffloadCount).toBe(0);

    const padding = "x".repeat(4096);
    const burst: string[] = [];
    for (let seq = 2; seq <= 70; seq++) {
      burst.push(
        JSON.stringify({ seq, agent: "coordinator", text: `${seq}:${padding}` }),
      );
    }
    await delay(5);
    appendFileSync(boardFile, `${burst.join("\n")}\n`);
    watcher.checkNow();
    expect(watcher.isolateOffloadCount).toBe(1);
    expect(watcher.isSyncInFlight).toBe(true);

    // Overlapping checkNow() while first async sync is in flight coalesces.
    appendFileSync(
      boardFile,
      `${JSON.stringify({ seq: 71, agent: "coordinator", text: "tail-while-inflight" })}\n`,
    );
    watcher.checkNow();
    expect(watcher.isolateOffloadCount).toBe(1);

    const deadline = Date.now() + 5_000;
    while (
      (received.at(-1)!.headSeq < 71 || watcher.isSyncInFlight) &&
      Date.now() < deadline
    ) {
      await delay(10);
    }
    expect(received.at(-1)!.headSeq).toBe(71);
    expect(received.at(-1)!.messages).toHaveLength(71);
    expect(received.at(-1)!.messages.at(-1)!.text).toBe("tail-while-inflight");

    // Dispose while a second large-delta offload is in flight -> dropped.
    const burst2: string[] = [];
    for (let seq = 72; seq <= 140; seq++) {
      burst2.push(
        JSON.stringify({ seq, agent: "coordinator", text: `${seq}:${padding}` }),
      );
    }
    await delay(5);
    appendFileSync(boardFile, `${burst2.join("\n")}\n`);
    const countBeforeDispose = received.length;
    watcher.checkNow();
    expect(watcher.isSyncInFlight).toBe(true);
    watcher.dispose();
    await delay(80);
    expect(received).toHaveLength(countBeforeDispose);
  });

  test("evicts oldest cached swarm once maxCachedSwarms is exceeded", async () => {
    expect(SwarmWatcher.maxCachedSwarms).toBe(4);
    const brainDir = makeTempDir();
    const ids = ["s1", "s2", "s3", "s4", "s5"];
    for (const id of ids) {
      writeSwarmFiles(brainDir, id, {
        members: { title: id, members: { coordinator: { conversation_id: id } } },
        boardLines: [{ seq: 1, agent: "coordinator", text: `init ${id}` }],
      });
    }

    // Load s1..s4 (fills cache) and then s5 (evicts s1).
    for (const id of ids) {
      const w = trackWatcher(
        new SwarmWatcher({
          brainDir,
          swarmId: id,
          pollIntervalMs: 5000,
          onSnapshot: () => {},
        }),
      );
      w.startAsync();
      const deadline = Date.now() + 2000;
      while (w.isSyncInFlight && Date.now() < deadline) await delay(10);
      w.dispose();
    }

    // s5 should still be cached (no async offload on startAsync).
    const recent = trackWatcher(
      new SwarmWatcher({
        brainDir,
        swarmId: "s5",
        pollIntervalMs: 5000,
        onSnapshot: () => {},
      }),
    );
    recent.startAsync();
    expect(recent.isolateOffloadCount).toBe(0);
    recent.dispose();

    // s1 was evicted and must load asynchronously again.
    const evicted = trackWatcher(
      new SwarmWatcher({
        brainDir,
        swarmId: "s1",
        pollIntervalMs: 5000,
        onSnapshot: () => {},
      }),
    );
    evicted.startAsync();
    expect(evicted.isolateOffloadCount).toBe(1);
    const deadline = Date.now() + 2000;
    while (evicted.isSyncInFlight && Date.now() < deadline) await delay(10);
    evicted.dispose();
  });
});

// ---------------------------------------------------------------------------
// ACP-to-Claude translator
// ---------------------------------------------------------------------------

describe("ACP-to-Claude translator", () => {
  test("prefixes, ids, and normalizeAcpPath across Unix, Windows, and file:// URIs", () => {
    expect(AGY_MESSAGE_ID_PREFIX).toBe("msg_agy_");
    expect(AGY_TOOL_ID_PREFIX).toBe("toolu_agy_");
    expect(maxResultChars).toBe(30000);
    expect(autoElicitFallbackAnswer).toBe("你来决定");
    expect(claudeToolId("a b/c-d_1")).toBe("toolu_agy_a_b_c-d_1");
    expect(claudeMessageId("12345678-abcd", 3, 999000)).toBe(
      "msg_agy_12345678_999000_3",
    );

    const slashed =
      "/E:/Data/BaoCode/antigravity/home/antigravity-cli/brain/s1/implementation_plan.md";
    const cleaned =
      "E:/Data/BaoCode/antigravity/home/antigravity-cli/brain/s1/implementation_plan.md";
    expect(normalizeAcpPath(slashed)).toBe(cleaned);
    expect(normalizeAcpPath("/c:\\proj\\a.dart")).toBe("c:\\proj\\a.dart");
    expect(normalizeAcpPath("/C:")).toBe("C:");
    expect(normalizeAcpPath("/Users/me/a.md")).toBe("/Users/me/a.md");
    expect(normalizeAcpPath(cleaned)).toBe(cleaned);

    if (process.platform !== "win32") {
      expect(normalizeAcpPath("file:///Users/me/my%20file.md")).toBe(
        "/Users/me/my file.md",
      );
      expect(normalizeAcpPath("file://localhost/Users/me/a.md")).toBe(
        "/Users/me/a.md",
      );
      expect(normalizeAcpPath("file:///E:/Data/my%20file.md")).toBe(
        "E:/Data/my file.md",
      );
    }
    // Malformed / remote host file URLs do not throw.
    expect(() => normalizeAcpPath("file://evil.example/share/a")).not.toThrow();
    expect(normalizeAcpPath("file://%ZZ/bad")).toBe("file://%ZZ/bad");
  });

  test("edits, whole-file original, writes, commands, reads, searches, and MCP tools", () => {
    const edit = makeCall({
      kind: "edit",
      status: "completed",
      content: [
        {
          type: "diff",
          path: "/p/a.txt",
          oldText: "one\ntwo\nthree",
          newText: "one\n2\nthree",
        },
      ],
    });
    const editUse = claudeToolUse(edit);
    expect(editUse.name).toBe("Edit");
    expect(editUse.input).toEqual({
      file_path: "/p/a.txt",
      old_string: "one\ntwo\nthree",
      new_string: "one\n2\nthree",
    });
    const editRes = claudeToolResult(edit, editUse.name, {
      fileText: "zero\none\n2\nthree\nfour",
    });
    expect(editRes.structured).not.toBeNull();
    expect(
      (editRes.structured!.structuredPatch as Array<Record<string, unknown>>)[0],
    ).toEqual({
      oldStart: 2,
      oldLines: 3,
      newStart: 2,
      newLines: 3,
      lines: [" one", "-two", "+2", " three"],
    });
    expect("originalFile" in editRes.structured!).toBe(false);

    const whole = makeCall({
      kind: "edit",
      status: "completed",
      content: [
        { type: "diff", path: "/p/a.txt", oldText: "a\nb", newText: "a\nc" },
      ],
    });
    expect(
      claudeToolResult(whole, "Edit", { fileText: "a\nc" }).structured!
        .originalFile,
    ).toBe("a\nb");

    const write = makeCall({
      kind: "edit",
      status: "completed",
      locations: [{ path: "/E:/p/new.txt" }],
      content: [{ type: "diff", path: "/E:/p/new.txt", newText: "hi" }],
    });
    expect(write.location).toBe("E:/p/new.txt");
    expect(claudeToolUse(write)).toEqual({
      name: "Write",
      input: { file_path: "E:/p/new.txt", content: "hi" },
    });
    const writeRes = claudeToolResult(write, "Write");
    expect(writeRes.content).toBe("File created successfully at: E:/p/new.txt");
    expect(writeRes.structured).toEqual({
      type: "create",
      filePath: "E:/p/new.txt",
      content: "hi",
    });

    // Input-based Write/Edit fallback (no diff block).
    expect(
      claudeToolUse(
        makeCall({
          kind: "edit",
          rawInput: { Path: "/p/w.txt", Content: "body" },
        }),
      ),
    ).toEqual({ name: "Write", input: { file_path: "/p/w.txt", content: "body" } });
    expect(
      claudeToolUse(
        makeCall({
          kind: "edit",
          rawInput: { TargetFile: "/p/e.txt", TargetContent: "old" },
        }),
      ),
    ).toEqual({
      name: "Edit",
      input: { file_path: "/p/e.txt", old_string: "old", new_string: "" },
    });

    // Commands, reads, searches, fetch, and MCP servers.
    expect(
      claudeToolUse(
        makeCall({
          kind: "execute",
          rawInput: { CommandLine: "ls", toolSummary: "List" },
        }),
      ),
    ).toEqual({ name: "Bash", input: { command: "ls", description: "List" } });
    expect(
      claudeToolUse(makeCall({ kind: "read", rawInput: { Path: "/E:/p/a" } })),
    ).toEqual({ name: "Read", input: { file_path: "E:/p/a" } });
    expect(
      claudeToolUse(
        makeCall({
          kind: "search",
          rawInput: { Query: "foo", SearchPath: "/E:/Data/BaoCode" },
        }),
      ),
    ).toEqual({
      name: "Grep",
      input: { pattern: "foo", path: "E:/Data/BaoCode" },
    });
    expect(
      claudeToolUse(
        makeCall({
          kind: "fetch",
          rawInput: { Url: "https://example.com", toolSummary: "Get" },
        }),
      ),
    ).toEqual({
      name: "WebFetch",
      input: { url: "https://example.com", prompt: "Get" },
    });
    expect(
      claudeToolUse(makeCall({ kind: "fetch", rawInput: { Query: "q" } })),
    ).toEqual({ name: "WebSearch", input: { query: "q" } });

    expect(
      claudeToolUse(
        makeCall({
          name: "mcp_baocode_session_list",
          rawInput: { toolSummary: "x", a: 1 },
        }),
        { servers: ["baocode"] },
      ),
    ).toEqual({ name: "mcp__baocode__session_list", input: { a: 1 } });

    const mcpViaCall = makeCall({
      kind: "execute",
      title: "MCP Tool browser_open",
      status: "in_progress",
      rawInput: {
        ServerName: "baocode",
        ToolName: "browser_open",
        Arguments: { url: "https://example.com" },
      },
    });
    expect(mcpViaCall.running).toBe(true);
    expect(agyMcpCall(mcpViaCall)).toEqual({
      server: "baocode",
      tool: "browser_open",
    });
    expect(claudeToolUse(mcpViaCall, { servers: ["baocode"] })).toEqual({
      name: "mcp__baocode__browser_open",
      input: { url: "https://example.com" },
    });

    // MCP result (text vs image+text).
    const shotCall = makeCall({ name: "mcp_baocode_shot", status: "completed" });
    expect(
      claudeToolResult(shotCall, "mcp__baocode__shot", {
        mcpResult: { content: [{ type: "text", text: "opened" }] },
      }).content,
    ).toBe("opened");
    expect(
      claudeToolResult(shotCall, "mcp__baocode__shot", {
        mcpResult: {
          isError: false,
          content: [
            { type: "text", text: "here" },
            { type: "image", data: "AAAA", mimeType: "image/png" },
          ],
        },
      }).content,
    ).toEqual([
      { type: "text", text: "here" },
      {
        type: "image",
        source: { type: "base64", media_type: "image/png", data: "AAAA" },
      },
    ]);

    // Fallback unknown tool.
    expect(
      claudeToolUse(makeCall({ args: { toolSummary: "s", k: 1 } })),
    ).toEqual({ name: "Tool", input: { k: 1 } });
  });

  test("maps all Antigravity-specific tools (swarm, workflow, tasks, schedule, subagents, resources, todos)", () => {
    expect(
      claudeToolUse(
        makeCall({
          name: "invoke_subagent",
          rawInput: { Role: "Audit", Prompt: "Check", TypeName: "self" },
        }),
      ),
    ).toEqual({ name: "Agent", input: { description: "Audit", prompt: "Check" } });
    expect(
      claudeToolUse(
        makeCall({
          name: "start_subagent",
          rawInput: { Role: "Explore", Prompt: "Find", TypeName: "Explore" },
        }),
      ).input.subagent_type,
    ).toBe("Explore");

    expect(
      claudeToolUse(
        makeCall({
          name: "swarm",
          rawInput: {
            action: "add",
            name: "parser",
            brief: "Own parser.dart",
            workspace: "share",
            n: 2,
            tasks: ["a", "b"],
          },
        }),
      ),
    ).toEqual({
      name: "Swarm",
      input: {
        action: "add",
        name: "parser",
        brief: "Own parser.dart",
        workspace: "share",
        n: 2,
        tasks: ["a", "b"],
      },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "post_message",
          rawInput: { text: "@verifier check #3", channel: "ui" },
        }),
      ),
    ).toEqual({
      name: "SendMessage",
      input: {
        message: "@verifier check #3",
        channel: "ui",
        summary: "Post to swarm board",
      },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "send_message",
          rawInput: { Message: "hi", Recipient: "w1" },
        }),
      ),
    ).toEqual({
      name: "SendMessage",
      input: { message: "hi", recipient: "w1", summary: "Send message" },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "swarm_wait",
          rawInput: { since: 3, mentions_only: true },
        }),
      ),
    ).toEqual({
      name: "SwarmBoard",
      input: { action: "wait", since: 3, mentions_only: true },
    });
    expect(
      claudeToolUse(makeCall({ name: "read_board", rawInput: {} })),
    ).toEqual({ name: "SwarmBoard", input: { action: "read" } });

    expect(
      claudeToolUse(
        makeCall({
          name: "run_workflow",
          rawInput: { ScriptPath: "/repo/scripts/audit.py", Cwd: "/E:/repo" },
        }),
      ),
    ).toEqual({
      name: "Workflow",
      input: {
        name: "audit.py",
        script: "/repo/scripts/audit.py",
        cwd: "E:/repo",
      },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "manage_task",
          rawInput: { Action: "status", TaskId: "t1" },
        }),
      ),
    ).toEqual({ name: "TaskOutput", input: { task_id: "t1" } });
    expect(
      claudeToolUse(
        makeCall({
          name: "manage_task",
          rawInput: { Action: "kill", TaskId: "t2" },
        }),
      ),
    ).toEqual({ name: "TaskStop", input: { task_id: "t2" } });
    expect(
      claudeToolUse(
        makeCall({
          name: "manage_task",
          rawInput: { Action: "send_input", TaskId: "t3", Input: "y\n" },
        }),
      ),
    ).toEqual({
      name: "ManageTask",
      input: { action: "send_input", task_id: "t3", input: "y\n" },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "schedule",
          rawInput: {
            DurationSeconds: 60,
            Prompt: "Wake",
            IsDaemon: false,
            TimerCondition: "any",
          },
        }),
      ),
    ).toEqual({
      name: "Schedule",
      input: { duration_seconds: 60, prompt: "Wake", timer_condition: "any" },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "manage_subagents",
          rawInput: { Action: "kill", ConversationIds: ["c1", "c2"] },
        }),
      ),
    ).toEqual({
      name: "ManageSubagents",
      input: { action: "kill", conversation_ids: ["c1", "c2"] },
    });
    expect(
      claudeToolUse(
        makeCall({
          name: "define_subagent",
          rawInput: { Name: "rev", Description: "Reviews" },
        }),
      ),
    ).toEqual({
      name: "DefineSubagent",
      input: { name: "rev", description: "Reviews" },
    });
    expect(
      claudeToolUse(
        makeCall({ name: "list_resources", rawInput: { ServerName: "docs" } }),
      ),
    ).toEqual({ name: "McpResource", input: { action: "list", server: "docs" } });
    expect(
      claudeToolUse(
        makeCall({
          name: "read_resource",
          rawInput: { ServerName: "docs", Uri: "docs://api" },
        }),
      ),
    ).toEqual({
      name: "McpResource",
      input: { action: "read", server: "docs", uri: "docs://api" },
    });

    // update_steps & claudeTodos
    const stepsCall = makeCall({
      name: "update_steps",
      rawInput: {
        steps: [
          { status: "done", title: "Read" },
          { status: "in_progress", title: "Run" },
          { status: "cancelled", title: "Bench" },
          { status: "failed", title: "Lint" },
          { status: "pending", title: "Report" },
        ],
      },
    });
    const todoUse = claudeToolUse(stepsCall);
    expect(todoUse.name).toBe("TodoWrite");
    expect(todoUse.input.todos).toEqual([
      { content: "Read", status: "completed", activeForm: "Read" },
      { content: "Run", status: "in_progress", activeForm: "Run" },
      { content: "Bench", status: "skipped", activeForm: "Bench" },
      { content: "Lint", status: "failed", activeForm: "Lint" },
      { content: "Report", status: "pending", activeForm: "Report" },
    ]);
    expect(claudeToolResult(stepsCall, "TodoWrite")).toEqual({
      content: "Todos have been modified successfully.",
      isError: false,
      structured: { newTodos: todoUse.input.todos },
    });
    expect(
      claudeTodos({
        entries: [{ content: "A", status: "canceled" }],
      }),
    ).toEqual({
      todos: [{ content: "A", status: "skipped", activeForm: "A" }],
    });
  });

  test("Bash, WebSearch citations, rawOutput, and fallbackOutput truncation", () => {
    const failed = claudeToolResult(
      makeCall({
        kind: "execute",
        status: "completed",
        rawOutput: { exit_code: 2 },
        content: [
          {
            type: "content",
            content: { type: "text", text: "Command output:\nboom" },
          },
        ],
      }),
      "Bash",
    );
    expect(failed.isError).toBe(true);
    expect(failed.content).toBe("Exit code 2\nboom");

    const emptyFailed = claudeToolResult(
      makeCall({ kind: "execute", status: "failed" }),
      "Bash",
    );
    expect(emptyFailed.isError).toBe(true);
    expect(emptyFailed.content).toBe("(no output)");

    expect(
      makeCall({ rawOutput: { exit_code: 0 } }).output,
    ).toBeNull();
    expect(
      makeCall({ rawOutput: { result: "sent" } }).output,
    ).toBe("sent");
    expect(
      makeCall({ rawOutput: { count: 2 } }).output,
    ).toBe('{\n  "count": 2\n}');
    expect(
      makeCall({ rawOutput: [1, 2] }).output,
    ).toBe("[\n  1,\n  2\n]");

    const search = makeCall({
      name: "search_web",
      kind: "search",
      status: "completed",
      rawInput: { query: "flutter" },
    });
    expect(claudeToolResult(search, "WebSearch").content).toBe("");
    const withSources = claudeToolResult(search, "WebSearch", {
      fallbackOutput:
        "Flutter is a UI toolkit[1].\n\nSources:\n[1] [github.com](https://vertexaisearch.cloud.google.com/AAA)\n[2] [Dart Docs](https://dart.dev/guides)\n\nNote: Source URLs are HTTP redirects; check where they resolve.",
    }).content as string;
    expect(withSources).not.toContain("Note: Source URLs are HTTP redirects");
    expect(withSources).toContain(
      '\n\nLinks: [{"title":"github.com","url":"https://vertexaisearch.cloud.google.com/AAA"},{"title":"Dart Docs","url":"https://dart.dev/guides"}]',
    );

    // Truncated fallback without Sources header keeps Links intact.
    const longFallback =
      `${"x".repeat(maxResultChars + 500)}\n` +
      "<truncated 2298 bytes>\n" +
      "[4] [augmentcode.com](https://example.com/CCC)\n" +
      "[5] [reddit.com](https://example.com/DDD)\n\n" +
      "Note: Source URLs are HTTP redirects.";
    const longRes = claudeToolResult(search, "WebSearch", {
      fallbackOutput: longFallback,
    }).content as string;
    expect(longRes).toContain("more characters)");
    expect(longRes).toContain("augmentcode.com");
    expect(longRes).toContain("reddit.com");
  });

  test("AgyQuestionForm and autoElicitContent", () => {
    const schema = {
      type: "object",
      properties: {
        q1: {
          type: "array",
          title: "Which colors?",
          items: {
            anyOf: [
              { const: "1", title: "red" },
              { const: "2", title: "green, light" },
              { const: "3", title: "green" },
            ],
          },
        },
        q1_other: { type: "string", title: "Other" },
        q2: {
          type: "string",
          title: "Which size?",
          oneOf: [
            { const: "1", title: "(Recommended) S" },
            { const: "2", title: "L" },
          ],
        },
        q2_other: { type: "string", title: "Other" },
      },
    };
    const form = AgyQuestionForm.of(schema)!;
    expect(form.questions).toEqual([
      {
        question: "Which colors?",
        header: "",
        options: [
          { label: "red", description: "" },
          { label: "green, light", description: "" },
          { label: "green", description: "" },
        ],
        multiSelect: true,
      },
      {
        question: "Which size?",
        header: "",
        options: [
          { label: "(Recommended) S", description: "" },
          { label: "L", description: "" },
        ],
        multiSelect: false,
      },
    ]);
    expect(form.autoAnswers()).toEqual({
      "Which colors?": "red",
      "Which size?": "(Recommended) S",
    });
    expect(
      form.content({
        "Which colors?": "green, light, red, teal",
        "Which size?": "L",
      }),
    ).toEqual({ q1: ["2", "1"], q1_other: "teal", q2: "2" });
    expect(form.content({ "Which size?": "XL" })).toEqual({ q2_other: "XL" });

    expect(
      AgyQuestionForm.of({
        properties: { name: { type: "string", title: "Name" } },
      }),
    ).toBeNull();

    const askCall = makeCall({
      name: "ask_question",
      rawInput: {
        questions: [
          { question: "Which?", options: ["a", "b"], is_multi_select: false },
        ],
      },
    });
    expect(claudeToolUse(askCall)).toEqual({
      name: "AskUserQuestion",
      input: {
        questions: [
          {
            question: "Which?",
            header: "",
            options: [
              { label: "a", description: "" },
              { label: "b", description: "" },
            ],
            multiSelect: false,
          },
        ],
      },
    });
    const askRes = claudeToolResult(askCall, "AskUserQuestion", {
      answers: { "Which?": "b" },
    });
    expect(askRes.content).toContain('"Which?"="b"');
    expect(askRes.structured).toEqual({ answers: { "Which?": "b" } });

    expect(
      autoElicitContent({
        properties: {
          note: { type: "string" },
          confirm: { type: "boolean" },
          pick: { type: "string", enum: ["x", "y"] },
          pick_other: { type: "string" },
          tags: { type: "array", items: { anyOf: [{ const: 42 }] } },
        },
      }),
    ).toEqual({
      note: "你来决定",
      confirm: true,
      pick: "x",
      tags: [42],
    });
    expect(autoElicitContent({ properties: {} })).toBeNull();
  });

  test("SwarmSnapshot.stall detects deadlocks and avoids false positives on completed handoffs", () => {
    const stalled = buildSwarmSnapshot({
      swarmId: "s-deadlock",
      membersJson: JSON.stringify({
        title: "Debate",
        members: {
          coordinator: {
            conversation_id: "c0",
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "mentions",
            last_read_seq: 4,
            killed: false,
          },
          "bull-proponent": {
            conversation_id: "c1",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "anything",
            last_read_seq: 12,
            killed: false,
          },
          "red-referee": {
            conversation_id: "c2",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "anything",
            last_read_seq: 12,
            killed: false,
          },
          "bankroll-architect": {
            conversation_id: "c3",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "anything",
            last_read_seq: 12,
            killed: false,
          },
        },
      }),
      boardJsonl: [
        JSON.stringify({
          seq: 4,
          agent: "coordinator",
          kind: "brief",
          text: "@red-referee Adjudicate.",
        }),
        JSON.stringify({
          seq: 5,
          agent: "red-referee",
          text: "Baseline.",
        }),
        JSON.stringify({
          seq: 9,
          agent: "bull-proponent",
          text: "Rebuttal.",
        }),
        JSON.stringify({
          seq: 12,
          agent: "bankroll-architect",
          text: "@bull-proponent aligned; @red-referee please decide.",
        }),
      ].join("\n"),
    })!;

    expect(stalled.memberNamed("red-referee")!.status).toBe("waiting");
    expect(stalled.isStalled).toBe(true);
    expect(stalled.stall?.kind).toBe("unansweredMention");
    expect(stalled.stall?.refSeq).toBe(12);
    expect(stalled.stall?.members).toEqual(["red-referee", "bull-proponent"]);
    expect(
      stalled.allAttention.some((a) => a.id === "sys-stall" && a.kind === "stuck"),
    ).toBe(true);

    const resolved = buildSwarmSnapshot({
      swarmId: "s-done",
      membersJson: JSON.stringify({
        title: "Debate",
        members: {
          coordinator: {
            conversation_id: "c0",
            role: "coordinator",
            phase: "RUNNING",
            wake_mode: "mentions",
            last_read_seq: 14,
            killed: false,
          },
          "bull-proponent": {
            conversation_id: "c1",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "mentions",
            last_read_seq: 14,
            killed: false,
          },
          "red-referee": {
            conversation_id: "c2",
            role: "worker",
            phase: "RUNNING",
            wake_mode: "mentions",
            last_read_seq: 14,
            killed: false,
          },
        },
      }),
      boardJsonl: [
        JSON.stringify({
          seq: 12,
          agent: "bankroll-architect",
          text: "@bull-proponent @red-referee please decide.",
        }),
        JSON.stringify({
          seq: 13,
          agent: "coordinator",
          text: "@red-referee Final verdict.",
        }),
        JSON.stringify({
          seq: 14,
          agent: "red-referee",
          text: "@coordinator [done] Final verdict.",
        }),
      ].join("\n"),
    })!;

    expect(resolved.isStalled).toBe(false);
    expect(resolved.stall).toBeNull();
  });
});
