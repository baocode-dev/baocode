import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import {
  PROTOCOL_VERSION,
  createSessionEmitter,
  defineKernel,
  findExecutable,
  parseCliArgs,
  parseUnifiedDiff,
  resolveLocalized,
  splitPath,
} from "../src/index.ts";
import type {
  KernelCapability,
  KernelEvent,
  KernelStatePatch,
} from "../src/index.ts";

const tempDirs: string[] = [];

function makeTempDir(prefix = "baocode-sdk-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-sdk basics", () => {
  test("PROTOCOL_VERSION is 2 and defineKernel returns the definition unchanged", () => {
    expect(PROTOCOL_VERSION).toBe(2);
    const caps: KernelCapability[] = [
      "model",
      "swarm",
      "subagents",
      "quota",
      "auxiliary",
      "remote",
      "auth",
      "actions",
      "statusPanel",
      "skills",
      "mcpServers",
      "claudeStream",
    ];
    const def = {
      capabilities: caps,
      createSession() {
        return { send() {} };
      },
    };
    expect(defineKernel(def)).toBe(def);
  });

  test("resolveLocalized checks exact tag, language prefix, en, and first value", () => {
    expect(resolveLocalized(undefined, "en")).toBe("");
    expect(resolveLocalized(null, "zh-CN")).toBe("");
    expect(resolveLocalized("Plain text", "zh-CN")).toBe("Plain text");
    expect(resolveLocalized({}, "en")).toBe("");

    const map = {
      en: "Settings",
      zh: "设置",
      "zh-Hans": "简体设置",
      "zh-CN": "中国设置",
      vi: "Cài đặt",
    };
    expect(resolveLocalized(map, "zh-CN")).toBe("中国设置");
    expect(resolveLocalized(map, "zh_cn")).toBe("中国设置");
    expect(resolveLocalized(map, "zh-Hans")).toBe("简体设置");
    expect(resolveLocalized(map, "zh-Hans-SG")).toBe("简体设置");
    expect(resolveLocalized(map, "zh-TW")).toBe("设置");
    expect(resolveLocalized(map, "vi-VN")).toBe("Cài đặt");
    expect(resolveLocalized(map, "ja-JP")).toBe("Settings");
    expect(resolveLocalized(map, "")).toBe("Settings");

    // Skips empty strings and falls back to first non-empty entry when en is absent
    expect(resolveLocalized({ en: "Fallback", zh: "" }, "zh")).toBe("Fallback");
    expect(resolveLocalized({ fr: "Bonjour", de: "Hallo" }, "ja")).toBe("Bonjour");
    expect(resolveLocalized({ en: "" }, "en")).toBe("");
  });

  test("splitPath handles POSIX, Windows, root, and bare filenames", () => {
    expect(splitPath("foo.ts")).toEqual({ fileName: "foo.ts", directory: "" });
    expect(splitPath("src/app/main.ts")).toEqual({
      fileName: "main.ts",
      directory: "src/app",
    });
    expect(splitPath("/usr/local/bin/tool")).toEqual({
      fileName: "tool",
      directory: "/usr/local/bin",
    });
    expect(splitPath("C:\\Users\\dev\\file.txt")).toEqual({
      fileName: "file.txt",
      directory: "C:\\Users\\dev",
    });
    expect(splitPath("/file")).toEqual({ fileName: "file", directory: "" });
  });

  test("parseCliArgs handles quotes, escapes, empty quoted strings, and arrays", () => {
    expect(parseCliArgs(undefined)).toEqual([]);
    expect(parseCliArgs("")).toEqual([]);
    expect(parseCliArgs(["--a", "b c"])).toEqual(["--a", "b c"]);
    expect(parseCliArgs('--flag "foo bar" --single \'baz "qux"\'')).toEqual([
      "--flag",
      "foo bar",
      "--single",
      'baz "qux"',
    ]);
    expect(parseCliArgs('--escaped "a\\"b\\\\c" --empty "" plain\\ space')).toEqual([
      "--escaped",
      'a"b\\c',
      "--empty",
      "",
      "plain space",
    ]);
  });

  test("parseUnifiedDiff parses bare hunks and full git diffs", () => {
    const gitDiff = [
      "diff --git a/src/a.ts b/src/a.ts",
      "index 1111111..2222222 100644",
      "--- a/src/a.ts",
      "+++ b/src/a.ts",
      "@@ -10,3 +10,4 @@",
      " const a = 1;",
      "-const b = 2;",
      "+const b = 20;",
      "+--- not a header",
      " const c = 3;",
      "\\ No newline at end of file",
    ].join("\n");

    const parsed = parseUnifiedDiff(gitDiff);
    expect(parsed.added).toBe(2);
    expect(parsed.removed).toBe(1);
    expect(parsed.lines).toEqual([
      { type: "context", lineNumber: 10, text: "const a = 1;" },
      { type: "removed", lineNumber: 11, text: "const b = 2;" },
      { type: "added", lineNumber: 11, text: "const b = 20;" },
      { type: "added", lineNumber: 12, text: "--- not a header" },
      { type: "context", lineNumber: 13, text: "const c = 3;" },
    ]);

    const bare = parseUnifiedDiff("+hello\n+world");
    expect(bare.added).toBe(2);
    expect(bare.removed).toBe(0);
    expect(bare.lines[0]).toEqual({ type: "added", lineNumber: 1, text: "hello" });
  });
});

describe("findExecutable", () => {
  test("finds executable in PATH, alternates, extraDirs, and rejects non-executable on POSIX", () => {
    const root = makeTempDir();
    const binDir = join(root, "bin");
    const altDir = join(root, "alt");
    mkdirSync(binDir);
    mkdirSync(altDir);

    const nonExec = join(binDir, "mytool");
    writeFileSync(nonExec, "#!/bin/sh\n");
    chmodSync(nonExec, 0o644);

    const altExec = join(altDir, "mytool-alt");
    writeFileSync(altExec, "#!/bin/sh\n");
    chmodSync(altExec, 0o755);

    expect(
      findExecutable("mytool", {
        platform: "linux",
        env: { PATH: binDir },
        homeDir: root,
      }),
    ).toBeNull();

    expect(
      findExecutable("mytool", {
        platform: "linux",
        alternates: ["mytool-alt"],
        env: { PATH: binDir },
        extraDirs: [altDir],
        homeDir: root,
      }),
    ).toBe(altExec);

    chmodSync(nonExec, 0o755);
    expect(
      findExecutable("mytool", {
        platform: "linux",
        env: { PATH: binDir },
        homeDir: root,
      }),
    ).toBe(nonExec);
  });

  test("honors configuredPath with tilde expansion and fails loudly on missing explicit path", () => {
    const root = makeTempDir();
    const customDir = join(root, "custom");
    mkdirSync(customDir);
    const customBin = join(customDir, "agent");
    writeFileSync(customBin, "#!/bin/sh\n");
    chmodSync(customBin, 0o755);

    expect(
      findExecutable("agent", {
        platform: "darwin",
        configuredPath: "~/custom/agent",
        env: { PATH: "" },
        homeDir: root,
      }),
    ).toBe(customBin);

    expect(
      findExecutable("agent", {
        platform: "darwin",
        configuredPath: join(root, "does-not-exist"),
        env: { PATH: customDir },
        homeDir: root,
      }),
    ).toBeNull();
  });

  test("resolves Windows extensions (.exe, .cmd, .bat)", () => {
    const root = makeTempDir();
    const binDir = join(root, "bin");
    mkdirSync(binDir);
    const cmdFile = join(binDir, "agent.cmd");
    writeFileSync(cmdFile, "@echo off\r\n");

    const found = findExecutable("agent", {
      platform: "win32",
      env: { PATH: binDir, PATHEXT: ".EXE;.CMD;.BAT" },
      homeDir: root,
    });
    expect(found).toBe(cmdFile);
  });
});

describe("createSessionEmitter", () => {
  test("emits all 20 event types, state patches, and convenience shortcuts", () => {
    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter(
      (e) => events.push(e),
      (s) => states.push(s),
    );

    emit.turnStarted("t1", { unprompted: true, continuesTurnId: "t0" });
    emit.activity("waiting", 1000);
    emit.activity(null);
    emit.userMessage("t1", { id: "t1", text: "hi" });
    emit.assistantStart("a1");
    emit.textDelta("a1", 0, "hello", 5);
    emit.assistantDone("a1");
    emit.assistantDone("a2", "final", { at: 2000, final: true });
    emit.thinkingStart("th1");
    emit.thinkingDone("th1", "hmm", 3);
    emit.tool("tool1", { kind: "read", target: "a.ts", status: "succeeded" });
    emit.terminal("term1", { command: "ls", output: "a.ts", status: "succeeded" });
    emit.diff("diff1", { fileName: "a.ts", directory: "src", lines: [], added: 0, removed: 0 });
    emit.notice("n1", "info", "heads up");
    emit.plan("p1", { path: "", text: "- [ ] step" });
    emit.agent("ag1", { description: "helper", status: "running" });
    emit.itemRemoved("old");
    emit.historyPrepended([{ id: "h1", item: { t: "text", text: "prev" } }]);
    emit.queueReordered(["t2", "t3"]);
    emit.interactionRequested({
      type: "approval",
      id: "req1",
      title: "Run",
      toolName: "bash",
    });
    emit.interactionResolved("req1");
    emit.fileEdited(
      { path: "/tmp/a.ts", added: 1, removed: 0 },
      { turnId: "t1", original: { type: "text", text: null } },
    );
    emit.planWritten("/tmp/plan.md");
    emit.sessionRenamed("New title", true);
    emit.changesReverted();
    emit.rewound({ itemId: "t1", index: 0 });
    emit.output({ tokens: 12, tokensPerSecond: 40 });
    emit.usage({ window: 1000, used: 200 });
    emit.tasks([
      {
        id: "task1",
        description: "build",
        kind: "command",
        status: "running",
        startedAt: 100,
      },
    ]);
    emit.stats({ costUsd: 0.05 });
    emit.turnEnded("t1", { interrupted: false, workedMs: 500, finishedAt: 1500 });
    emit.health({ status: "ready" });
    emit.state({ sessionId: "s1", switchRestarts: false });

    const types = new Set(events.map((e) => e.type));
    expect(types.size).toBe(20);
    expect(events[1]).toEqual({ type: "activity", kind: "waiting", since: 1000 });
    expect(events[2]).toEqual({ type: "activity", kind: null });
    expect(events.find((e) => e.type === "itemCompleted" && e.id === "a1")).toEqual({
      type: "itemCompleted",
      id: "a1",
    });
    expect(events.find((e) => e.type === "itemCompleted" && e.id === "a2")).toEqual({
      type: "itemCompleted",
      id: "a2",
      item: { t: "text", text: "final", at: 2000, final: true },
    });
    expect(states).toEqual([
      { health: { status: "ready" } },
      { sessionId: "s1", switchRestarts: false },
    ]);
  });

  test("emits v2 swarmReported, accountSwitched, compactionRecorded, and stream", () => {
    const events: KernelEvent[] = [];
    const streams: Record<string, unknown>[] = [];
    const emit = createSessionEmitter(
      (e) => events.push(e),
      () => {},
      (m) => streams.push(m),
    );

    emit.swarmReported({ id: "sw-1", workers: [] });
    emit.swarmReported(null);
    emit.accountSwitched({
      account: "a***@example.com",
      fromAccount: null,
      name: "Alice",
    });
    emit.compactionRecorded({
      trigger: "auto",
      beforeUsed: 12000,
      summary: null,
    });
    emit.stream({ type: "assistant", message: { content: [] } });

    expect(events).toEqual([
      { type: "swarmReported", swarm: { id: "sw-1", workers: [] } },
      { type: "swarmReported", swarm: null },
      {
        type: "accountSwitched",
        account: "a***@example.com",
        fromAccount: null,
        name: "Alice",
      },
      {
        type: "compactionRecorded",
        trigger: "auto",
        beforeUsed: 12000,
        summary: null,
      },
    ]);
    expect(streams).toEqual([
      { type: "assistant", message: { content: [] } },
    ]);

    // 2-arg emitter stays safe when stream() is called
    const v1Emit = createSessionEmitter(() => {}, () => {});
    expect(() => v1Emit.stream({ type: "ping" })).not.toThrow();
  });
});
