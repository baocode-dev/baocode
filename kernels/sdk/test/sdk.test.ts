import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import {
  PROTOCOL_VERSION,
  buildMcpEnvBindings,
  createSessionEmitter,
  defineKernel,
  extractBearerToken,
  findExecutable,
  formatForeignBriefBody,
  formatForeignBriefReminder,
  parseCliArgs,
  parseUnifiedDiff,
  resolveLocalized,
  resolveSessionMcpServers,
  resolveSpawnCommand,
  splitPath,
  startLocalMcpEndpoint,
} from "../src/index.ts";
import type {
  KernelCapability,
  KernelEvent,
  KernelHostContext,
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

  test("resolves Windows extensions (.exe, .cmd, .bat) and skips extensionless POSIX shims", () => {
    const root = makeTempDir();
    const posixOnlyDir = join(root, "git-bash");
    const npmDir = join(root, "npm");
    mkdirSync(posixOnlyDir);
    mkdirSync(npmDir);

    // Earlier PATH entry has only an extensionless POSIX shim; Windows must skip it.
    writeFileSync(join(posixOnlyDir, "codex"), "#!/bin/sh\n");
    // Standard global npm layout: extensionless POSIX shim + .cmd + .ps1.
    const posixShim = join(npmDir, "codex");
    const cmdFile = join(npmDir, "codex.cmd");
    writeFileSync(posixShim, "#!/bin/sh\n");
    writeFileSync(cmdFile, "@echo off\r\n");
    writeFileSync(join(npmDir, "codex.ps1"), "# ps1\r\n");

    expect(
      findExecutable("codex", {
        platform: "win32",
        env: { PATH: `${posixOnlyDir};${npmDir}`, PATHEXT: ".COM;.EXE;.BAT;.CMD" },
        homeDir: root,
      }),
    ).toBe(cmdFile);

    // Explicit configuredPath without extension resolves via PATHEXT rather than
    // matching the extensionless POSIX shim.
    expect(
      findExecutable("codex", {
        platform: "win32",
        configuredPath: posixShim,
        env: { PATH: "", PATHEXT: ".COM;.EXE;.BAT;.CMD" },
        homeDir: root,
      }),
    ).toBe(cmdFile);

    // Native .exe wins over .cmd when both exist in the same directory.
    const exeFile = join(npmDir, "codex.exe");
    writeFileSync(exeFile, "");
    expect(
      findExecutable("codex", {
        platform: "win32",
        env: { PATH: npmDir, PATHEXT: ".COM;.EXE;.BAT;.CMD" },
        homeDir: root,
      }),
    ).toBe(exeFile);
  });
});

describe("resolveSpawnCommand", () => {
  test("unwraps Windows npm .cmd shims to [node.exe, scriptPath, ...args]", () => {
    const root = makeTempDir();
    const binDir = join(root, "npm");
    const scriptDir = join(binDir, "node_modules", "@openai", "codex", "bin");
    mkdirSync(scriptDir, { recursive: true });
    const nodeExe = join(binDir, "node.exe");
    const scriptPath = join(scriptDir, "codex.js");
    const cmdShim = join(binDir, "codex.cmd");
    writeFileSync(nodeExe, "");
    writeFileSync(scriptPath, "// entry\n");
    writeFileSync(
      cmdShim,
      [
        "@ECHO off",
        "GOTO start",
        ":find_dp0",
        "SET dp0=%~dp0",
        "EXIT /b",
        ":start",
        "SETLOCAL",
        'IF EXIST "%dp0%\\node.exe" (SET "_prog=%dp0%\\node.exe") ELSE (SET "_prog=node")',
        'endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & "%_prog%"  "%dp0%\\node_modules\\@openai\\codex\\bin\\codex.js" %*',
      ].join("\r\n"),
    );

    const specialArgs = [
      "app-server",
      "--stdio",
      "-c",
      'mcp_servers.baocode={url = "http://127.0.0.1:54354/mcp/0/baocode", enabled = true}',
    ];
    const resolved = resolveSpawnCommand(cmdShim, specialArgs, {
      platform: "win32",
      env: { PATH: "" },
    });
    expect(resolved.command).toBe(nodeExe);
    expect(resolved.scriptPath).toBe(scriptPath);
    expect(resolved.args).toEqual([scriptPath, ...specialArgs]);

    // No-op on POSIX even if the filename ends in .cmd.
    expect(
      resolveSpawnCommand(cmdShim, specialArgs, { platform: "darwin" }),
    ).toEqual({ command: cmdShim, args: specialArgs });
  });

  test("prefers sibling or target .exe directly when unwrapping Windows shims", () => {
    const root = makeTempDir();
    const binDir = join(root, "bin");
    const vendorDir = join(root, "vendor");
    mkdirSync(binDir, { recursive: true });
    mkdirSync(vendorDir, { recursive: true });

    const directExe = join(vendorDir, "tool.exe");
    const wrapperBat = join(binDir, "tool.bat");
    writeFileSync(directExe, "");
    writeFileSync(wrapperBat, '@echo off\r\n"%~dp0\\..\\vendor\\tool.exe" %*\r\n');
    expect(
      resolveSpawnCommand(wrapperBat, ["--flag", '"quoted"'], { platform: "win32" }),
    ).toEqual({ command: directExe, args: ["--flag", '"quoted"'] });

    const siblingCmd = join(binDir, "native.cmd");
    const siblingExe = join(binDir, "native.exe");
    writeFileSync(siblingCmd, "@echo off\r\n");
    writeFileSync(siblingExe, "");
    expect(
      resolveSpawnCommand(siblingCmd, ["-v"], { platform: "win32" }),
    ).toEqual({ command: siblingExe, args: ["-v"] });
  });

  test("unwraps extensionless Windows shim paths, single-line IF EXIST, and npm.cmd SET vars", () => {
    const root = makeTempDir();
    const npmDir = join(root, "nodejs");
    const codexDir = join(npmDir, "node_modules", "@openai", "codex", "bin");
    const npmCliDir = join(npmDir, "node_modules", "npm", "bin");
    mkdirSync(codexDir, { recursive: true });
    mkdirSync(npmCliDir, { recursive: true });

    const nodeExe = join(npmDir, "node.exe");
    const codexJs = join(codexDir, "codex.js");
    const npmCliJs = join(npmCliDir, "npm-cli.js");
    const codexPosix = join(npmDir, "codex");
    const codexCmd = join(npmDir, "codex.cmd");
    const npmCmd = join(npmDir, "npm.cmd");

    writeFileSync(nodeExe, "");
    writeFileSync(codexJs, "// codex\n");
    writeFileSync(npmCliJs, "// npm\n");
    writeFileSync(codexPosix, "#!/bin/sh\n");
    writeFileSync(
      codexCmd,
      'IF EXIST "%~dp0\\node.exe" ("%~dp0\\node.exe" "%~dp0\\node_modules\\@openai\\codex\\bin\\codex.js" %*) ELSE (node "%~dp0\\node_modules\\@openai\\codex\\bin\\codex.js" %*)\r\n',
    );
    writeFileSync(
      npmCmd,
      [
        "@ECHO OFF",
        "SETLOCAL",
        'SET "NODE_EXE=%~dp0\\node.exe"',
        'SET "NPM_CLI_JS=%~dp0\\node_modules\\npm\\bin\\npm-cli.js"',
        'IF EXIST "%NPM_PREFIX_NPM_CLI_JS%" (',
        '  SET "NPM_CLI_JS=%NPM_PREFIX_NPM_CLI_JS%"',
        ")",
        '"%NODE_EXE%" "%NPM_CLI_JS%" %*',
      ].join("\r\n"),
    );

    // Passing the extensionless path still resolves to codex.cmd and unwraps single-line IF EXIST.
    const unwrappedCodex = resolveSpawnCommand(codexPosix, ["app-server", "--stdio"], {
      platform: "win32",
      env: { PATH: "" },
    });
    expect(unwrappedCodex).toEqual({
      command: nodeExe,
      args: [codexJs, "app-server", "--stdio"],
      scriptPath: codexJs,
    });

    // Real Windows npm.cmd assigns NPM_CLI_JS via SET and invokes "%NODE_EXE%" "%NPM_CLI_JS%" %*.
    const unwrappedNpm = resolveSpawnCommand(npmCmd, ["install", "@openai/codex"], {
      platform: "win32",
      env: { PATH: "" },
    });
    expect(unwrappedNpm).toEqual({
      command: nodeExe,
      args: [npmCliJs, "install", "@openai/codex"],
      scriptPath: npmCliJs,
    });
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

describe("ForeignBrief formatting", () => {
  test("formatForeignBriefBody omits wrapper and returns null for empty briefs", () => {
    expect(formatForeignBriefBody({ files: [], skills: [] })).toBeNull();
    expect(formatForeignBriefReminder({ files: [], skills: [] })).toBeNull();
    expect(
      formatForeignBriefBody({
        ownPrompt: true,
        appendedSystemPrompt: "ignored",
        files: [{ path: "CLAUDE.md", type: "project", text: "ignored" }],
        skills: [{ name: "s", text: "- s: ignored" }],
        skillsDirectory: "/ignored/skills",
        autoMemoryDir: "/ignored/mem",
      }),
    ).toBeNull();

    const body = formatForeignBriefBody({
      instructions: "Follow rules",
      files: [],
      skills: [],
    });
    expect(body).toBe("Follow rules");
    expect(body).not.toContain("<system-reminder>");
  });

  test("ownPrompt emits only systemPrompt and instructions", () => {
    const out = formatForeignBriefReminder({
      ownPrompt: true,
      systemPrompt: "Custom sys",
      instructions: "Custom inst",
      appendedSystemPrompt: "Appended should not appear",
      text: "Preformatted should not appear",
      autoMemoryDir: "/mem/dir",
      skillsDirectory: "/skills/dir",
      files: [{ path: "CLAUDE.md", type: "project", text: "File secret" }],
      skills: [{ name: "deploy", text: "- deploy: ship (/skills/dir/deploy/SKILL.md)" }],
    })!;
    expect(out).toContain("Custom sys");
    expect(out).toContain("Custom inst");
    expect(out).not.toContain("Appended should not appear");
    expect(out).not.toContain("Preformatted should not appear");
    expect(out).not.toContain("/mem/dir");
    expect(out).not.toContain("/skills/dir");
    expect(out).not.toContain("File secret");
    expect(out).not.toContain("deploy");
  });

  test("includes autoMemoryDir, skillsDirectory, and brief.text without duplicating files/skills", () => {
    const withText = formatForeignBriefBody({
      text: [
        "# The user's instructions",
        "## /proj/CLAUDE.md (project)\n\nAlways test.",
        "# Memory\nWrite memories in `/mem/proj/`.",
        "# Skills\n- deploy: Ship it (/staged/skills/deploy/SKILL.md)",
      ].join("\n\n"),
      autoMemoryDir: "/mem/proj",
      skillsDirectory: "/staged/skills",
      files: [
        { path: "/proj/CLAUDE.md", type: "project", text: "## /proj/CLAUDE.md (project)\n\nAlways test." },
        { path: "/proj/EXTRA.md", type: "rule", text: "Extra rule" },
        { path: "/proj/DUP.md", type: "rule", text: "Extra rule" },
      ],
      skills: [
        { name: "deploy", text: "- deploy: Ship it (/staged/skills/deploy/SKILL.md)", path: "/staged/skills/deploy/SKILL.md" },
        { name: "lint", description: "Run lint", text: "", path: "/other/lint/SKILL.md" },
        { name: "lint", description: "Duplicate lint", text: "", path: "/other/lint/SKILL.md" },
      ],
    })!;
    expect(withText.split("Always test.").length - 1).toBe(1);
    expect(withText.split("Extra rule").length - 1).toBe(1);
    expect(withText.split("# Memory").length - 1).toBe(1);
    expect(withText.split("deploy: Ship it").length - 1).toBe(1);
    expect(withText.split("lint: Run lint").length - 1).toBe(1);
    expect(withText).not.toContain("Duplicate lint");
    // skillsDirectory is still emitted even though a skill file lives under it.
    expect(withText).toContain("Skills directory: /staged/skills");

    // When brief.text is absent, autoMemoryDir guidance is added even if MEMORY.md is in files.
    const withoutText = formatForeignBriefBody({
      autoMemoryDir: "/mem/proj",
      skillsDirectory: "/staged/skills",
      files: [{ path: "/mem/proj/MEMORY.md", type: "autoMemory", text: "Existing note" }],
      skills: [],
    })!;
    expect(withoutText).toContain("# Memory");
    expect(withoutText).toContain("`/mem/proj/`");
    expect(withoutText).toContain("Skills directory: /staged/skills");

    // Does not duplicate skillsDirectory when already explicitly listed as a directory.
    const alreadyDir = formatForeignBriefBody({
      text: "# Skills\nSkills directory: /staged/skills\n- a: desc",
      skillsDirectory: "/staged/skills",
      files: [],
      skills: [],
    })!;
    expect(alreadyDir.split("/staged/skills").length - 1).toBe(1);

    // Dotfile subpaths (e.g. /.claude/...) and sibling extensions (.bak) must NOT suppress directory entries.
    const dotSubpath = formatForeignBriefBody({
      text: [
        "# Skills\n- foo: desc (/tmp/staged/.claude/skills/foo/SKILL.md)",
        "See also /tmp/staged.bak and /tmp/mem/.hidden.",
      ].join("\n\n"),
      skillsDirectory: "/tmp/staged",
      autoMemoryDir: "/tmp/mem",
      files: [],
      skills: [],
    })!;
    expect(dotSubpath).toContain("Skills directory: /tmp/staged");
    expect(dotSubpath).toContain("# Memory");
    expect(dotSubpath).toContain("`/tmp/mem/`");

    // Trailing sentence period (with no consumed slash and no following identifier char) IS a boundary.
    const sentencePeriod = formatForeignBriefBody({
      text: "Skills live in /tmp/staged. Memories live in /tmp/mem.",
      skillsDirectory: "/tmp/staged",
      autoMemoryDir: "/tmp/mem",
      files: [],
      skills: [],
    })!;
    expect(sentencePeriod.split("/tmp/staged").length - 1).toBe(1);
    expect(sentencePeriod.split("/tmp/mem").length - 1).toBe(1);
  });
});

describe("MCP loopback & header helpers", () => {
  test("extractBearerToken and buildMcpEnvBindings handle casing and name collisions", () => {
    expect(extractBearerToken(undefined)).toBeUndefined();
    expect(extractBearerToken({})).toBeUndefined();
    expect(extractBearerToken({ Authorization: "Basic abc" })).toBeUndefined();
    expect(extractBearerToken({ Authorization: "Bearer   " })).toBeUndefined();
    expect(extractBearerToken({ Authorization: "Bearer tok-1" })).toBe("tok-1");
    expect(extractBearerToken({ authorization: "bearer tok-2" })).toBe("tok-2");

    const { bindings, env } = buildMcpEnvBindings([
      { name: "plugin:bdop:db", type: "http", url: "http://127.0.0.1:1/a", headers: { Authorization: "Bearer t1" } },
      { name: "plugin-bdop-db", type: "http", url: "http://127.0.0.1:2/b", headers: { authorization: "bearer t2" } },
      { name: "no-auth", type: "http", url: "http://127.0.0.1:3/c" },
      { name: "///", type: "http", url: "http://127.0.0.1:4/d", headers: { Authorization: "Bearer t4" } },
    ]);
    expect(bindings.map((b) => b.envVar)).toEqual([
      "BAOCODE_MCP_TOKEN_PLUGIN_BDOP_DB",
      "BAOCODE_MCP_TOKEN_PLUGIN_BDOP_DB_2",
      undefined,
      "BAOCODE_MCP_TOKEN_SERVER",
    ]);
    expect(env).toEqual({
      BAOCODE_MCP_TOKEN_PLUGIN_BDOP_DB: "t1",
      BAOCODE_MCP_TOKEN_PLUGIN_BDOP_DB_2: "t2",
      BAOCODE_MCP_TOKEN_SERVER: "t4",
    });
  });

  test("startLocalMcpEndpoint validates auth/path, handles JSON-RPC statuses, and closes idempotently", async () => {
    const endpoint = startLocalMcpEndpoint("plugin:foo:bar", async (msg) => {
      if (msg.method === "boom") throw new Error("handler exploded");
      if (msg.method === "notify" || msg.method === "null-reply") return null;
      return { jsonrpc: "2.0", id: msg.id, result: { echo: msg.method } };
    });

    try {
      expect(endpoint.type).toBe("http");
      expect(endpoint.name).toBe("plugin:foo:bar");
      const parsed = new URL(endpoint.url);
      expect(parsed.hostname).toBe("127.0.0.1");
      expect(parsed.pathname).toMatch(/^\/mcp\/[0-9a-f]{48}\/plugin%3Afoo%3Abar$/);
      const token = extractBearerToken(endpoint.headers)!;
      expect(token).toMatch(/^[0-9a-f]{48}$/);

      // Auth/path mismatch -> 404
      expect((await fetch(endpoint.url, { method: "POST", body: "{}" })).status).toBe(404);
      expect(
        (await fetch(endpoint.url, {
          method: "POST",
          headers: { Authorization: "Bearer wrong" },
          body: "{}",
        })).status,
      ).toBe(404);
      expect(
        (await fetch(`http://127.0.0.1:${parsed.port}/mcp/${token}/other`, {
          method: "POST",
          headers: endpoint.headers,
          body: "{}",
        })).status,
      ).toBe(404);

      // Method handling
      expect((await fetch(endpoint.url, { method: "GET", headers: endpoint.headers })).status).toBe(405);
      expect((await fetch(endpoint.url, { method: "DELETE", headers: endpoint.headers })).status).toBe(200);

      // Bad JSON / empty batch / primitive -> 400
      expect(
        (await fetch(endpoint.url, { method: "POST", headers: endpoint.headers, body: "{bad" })).status,
      ).toBe(400);
      expect(
        (await fetch(endpoint.url, { method: "POST", headers: endpoint.headers, body: "[]" })).status,
      ).toBe(400);
      expect(
        (await fetch(endpoint.url, { method: "POST", headers: endpoint.headers, body: '"str"' })).status,
      ).toBe(400);

      // Valid request -> 200 JSON
      const ok = await fetch(endpoint.url, {
        method: "POST",
        headers: endpoint.headers,
        body: JSON.stringify({ jsonrpc: "2.0", id: 7, method: "tools/list" }),
      });
      expect(ok.status).toBe(200);
      expect(await ok.json()).toEqual({ jsonrpc: "2.0", id: 7, result: { echo: "tools/list" } });

      // Notification and null handler reply -> 202
      expect(
        (await fetch(endpoint.url, {
          method: "POST",
          headers: endpoint.headers,
          body: JSON.stringify({ jsonrpc: "2.0", method: "notify" }),
        })).status,
      ).toBe(202);
      expect(
        (await fetch(endpoint.url, {
          method: "POST",
          headers: endpoint.headers,
          body: JSON.stringify({ jsonrpc: "2.0", id: 8, method: "null-reply" }),
        })).status,
      ).toBe(202);

      // Thrown handler error -> 500 JSON-RPC error
      const fail = await fetch(endpoint.url, {
        method: "POST",
        headers: endpoint.headers,
        body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "boom" }),
      });
      expect(fail.status).toBe(500);
      expect(await fail.json()).toEqual({
        jsonrpc: "2.0",
        id: 9,
        error: { code: -32603, message: "handler exploded" },
      });

      // Batch JSON-RPC
      const batch = await fetch(endpoint.url, {
        method: "POST",
        headers: endpoint.headers,
        body: JSON.stringify([
          { jsonrpc: "2.0", method: "notify" },
          { jsonrpc: "2.0", id: 10, method: "ping" },
        ]),
      });
      expect(batch.status).toBe(200);
      expect(await batch.json()).toEqual([{ jsonrpc: "2.0", id: 10, result: { echo: "ping" } }]);
    } finally {
      await endpoint.close();
      await endpoint.close();
    }

    await expect(fetch(endpoint.url, { method: "POST", headers: endpoint.headers, body: "{}" })).rejects.toThrow();
  });

  test("resolveSessionMcpServers merges host mcpServers with bridged sdkServers and closes only spawned endpoints", async () => {
    const calls: Array<{ server: string; message: Record<string, unknown>; instanceId?: string }> = [];
    const host = {
      async mcpCall(server: string, message: Record<string, unknown>, instanceId?: string) {
        calls.push({ server, message, instanceId });
        return { jsonrpc: "2.0", id: message.id, result: { server } };
      },
    } as unknown as KernelHostContext;

    const resolved = resolveSessionMcpServers({
      instanceId: "inst-42",
      mcpServers: [
        {
          name: "already-hosted",
          type: "http",
          url: "http://127.0.0.1:19999/mcp/x",
          headers: { Authorization: "Bearer ext" },
        },
      ],
      sdkServers: ["already-hosted", "baocode", "baocode", "extra:srv"],
      host,
    });

    try {
      expect(resolved.servers.map((s) => s.name)).toEqual([
        "already-hosted",
        "baocode",
        "extra:srv",
      ]);
      expect(resolved.servers[0].url).toBe("http://127.0.0.1:19999/mcp/x");

      const baocode = resolved.servers[1];
      const res = await fetch(baocode.url, {
        method: "POST",
        headers: baocode.headers,
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      });
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual({ jsonrpc: "2.0", id: 1, result: { server: "baocode" } });
      expect(calls).toEqual([
        { server: "baocode", message: { jsonrpc: "2.0", id: 1, method: "tools/list" }, instanceId: "inst-42" },
      ]);
    } finally {
      await resolved.close();
      await resolved.close();
    }

    await expect(fetch(resolved.servers[1].url, { method: "POST", headers: resolved.servers[1].headers, body: "{}" })).rejects.toThrow();

    // When host.mcpCall is missing, sdkServers are skipped safely.
    const noCall = resolveSessionMcpServers({
      instanceId: "inst-43",
      mcpServers: [],
      sdkServers: ["baocode"],
      host: {} as unknown as KernelHostContext,
    });
    expect(noCall.servers).toEqual([]);
    await noCall.close();
  });
});

import {
  AccountBalancer,
  buildBalanceOptions,
  defaultAccountUsedFraction,
  isAccountAvailable,
  type PluginAccountInfo,
} from "../src/index.ts";

describe("@baocode/kernel-sdk AccountBalancer", () => {
  const mkAccount = (
    id: string,
    opts: Partial<PluginAccountInfo> = {},
  ): PluginAccountInfo => ({
    id,
    label: id,
    enabled: true,
    ...opts,
  });

  test("buildBalanceOptions merges built-in declarative and custom strategies", () => {
    const opts = buildBalanceOptions({
      strategies: ["manual", "fill-first", "round-robin", "most-remaining"],
      customStrategies: [
        {
          id: "workspace-first",
          label: { en: "Workspace first", zh: "工作号优先" },
          description: { en: "Prefer team seats", zh: "优先用团队席位" },
        },
        // Duplicate id ignored
        { id: "manual", label: "Dup" },
      ],
    });
    expect(opts.map((o) => o.id)).toEqual([
      "manual",
      "fill-first",
      "round-robin",
      "most-remaining",
      "workspace-first",
    ]);
    expect(opts[4]?.custom).toBe(true);
    expect(buildBalanceOptions(undefined).map((o) => o.id)).toEqual(["manual"]);
  });

  test("supports manual, fill-first, round-robin (sticky), most-remaining, and custom resolvers", () => {
    const now = 1_700_000_000_000;
    const accounts: PluginAccountInfo[] = [
      mkAccount("a1", {
        active: true,
        quotaGroups: [
          {
            name: "Gemini",
            buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.3 }],
          },
        ],
      }),
      mkAccount("a2", {
        quotaGroups: [
          {
            name: "Gemini",
            buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.9 }],
          },
        ],
      }),
      mkAccount("a3", { enabled: false }),
      mkAccount("a4", { limitedUntil: now + 60_000 }),
    ];

    expect(isAccountAvailable(accounts[0]!, now)).toBe(true);
    expect(isAccountAvailable(accounts[2]!, now)).toBe(false);
    expect(isAccountAvailable(accounts[3]!, now)).toBe(false);
    expect(defaultAccountUsedFraction(accounts[0]!, now)).toBeCloseTo(0.7, 5);
    expect(defaultAccountUsedFraction(accounts[1]!, now)).toBeCloseTo(0.1, 5);

    const balancer = new AccountBalancer();

    // manual honors activeAccountId
    expect(
      balancer.pick({ accounts, strategy: "manual", activeAccountId: "a1", nowMs: now }).accountId,
    ).toBe("a1");

    // fill-first picks first enabled available account
    expect(
      balancer.pick({ accounts, strategy: "fill-first", activeAccountId: "a2", nowMs: now }).accountId,
    ).toBe("a1");
    expect(
      balancer.pick({
        accounts,
        strategy: "fill-first",
        exclude: ["a1"],
        nowMs: now,
      }).accountId,
    ).toBe("a2");

    // most-remaining picks highest remaining (lowest used) and keeps session sticky
    expect(
      balancer.pick({ accounts, strategy: "most-remaining", sessionId: "s1", nowMs: now }).accountId,
    ).toBe("a2");
    expect(
      balancer.pick({ accounts, strategy: "most-remaining", sessionId: "s1", nowMs: now }),
    ).toEqual({ accountId: "a2", strategy: "most-remaining", reason: "sticky" });

    // round-robin rotates across distinct sessions and stays sticky per session
    balancer.reset();
    expect(
      balancer.pick({ accounts, strategy: "round-robin", sessionId: "r1", nowMs: now }).accountId,
    ).toBe("a1");
    expect(
      balancer.pick({ accounts, strategy: "round-robin", sessionId: "r2", nowMs: now }).accountId,
    ).toBe("a2");
    expect(
      balancer.pick({ accounts, strategy: "round-robin", sessionId: "r1", nowMs: now }).accountId,
    ).toBe("a1");

    // forgetAccount breaks stickiness
    balancer.forgetAccount("a1");
    expect(
      balancer.peek({ accounts, strategy: "round-robin", sessionId: "r1", nowMs: now }).accountId,
    ).toBe("a1");

    // custom resolver takes precedence for registered strategy id
    balancer.registerStrategy("always-last", ({ available }) => ({
      accountId: available[available.length - 1]?.id ?? null,
      reason: "custom-last",
    }));
    expect(
      balancer.pick({ accounts, strategy: "always-last", nowMs: now }),
    ).toEqual({
      accountId: "a2",
      strategy: "always-last",
      reason: "custom-last",
    });
  });
});

import {
  getOwnProcessGroupId,
  getTrackedProcessCount,
  isProcessGroupAlive,
  isSafeExternalPgid,
  killProcessGroupSafe,
  spawnProcessTree,
  terminateAllTrackedProcesses,
  terminateProcessTree,
  trackManagedProcess,
} from "../src/index.ts";

function isPidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as { code?: unknown } | null)?.code === "EPERM";
  }
}

async function waitPidDead(pid: number, timeoutMs = 4_000): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!isPidAlive(pid)) return true;
    await Bun.sleep(25);
  }
  return !isPidAlive(pid);
}

describe("@baocode/kernel-sdk process tree helpers", () => {
  test("isSafeExternalPgid fails closed when ownPgid is unknown or matches target", () => {
    // Fail-closed when ownPgid is null (e.g. libc FFI unavailable) or invalid.
    expect(isSafeExternalPgid(99999, null)).toBe(false);
    expect(isSafeExternalPgid(99999, 0)).toBe(false);
    expect(isSafeExternalPgid(99999, 1)).toBe(false);
    expect(isSafeExternalPgid(0, 5000)).toBe(false);
    expect(isSafeExternalPgid(1, 5000)).toBe(false);
    expect(isSafeExternalPgid(-42, 5000)).toBe(false);
    expect(isSafeExternalPgid(process.pid, 5000)).toBe(false);
    expect(isSafeExternalPgid(5000, 5000)).toBe(false);
    if (process.platform !== "win32") {
      // Pick a candidate distinct from ownPid, ppid, and synthetic ownPgid=5000.
      const safePgid =
        [99999, 99998, 99997].find(
          (id) => id !== process.pid && id !== process.ppid && id !== 5000,
        ) ?? 99996;
      expect(isSafeExternalPgid(safePgid, 5000)).toBe(true);
    }
  });

  test("killProcessGroupSafe refuses invalid PGIDs, own PID, parent PID, and own PGID", () => {
    expect(killProcessGroupSafe(0, "SIGKILL")).toBe(false);
    expect(killProcessGroupSafe(1, "SIGKILL")).toBe(false);
    expect(killProcessGroupSafe(-42, "SIGKILL")).toBe(false);
    expect(killProcessGroupSafe(process.pid, "SIGKILL")).toBe(false);
    if (process.ppid > 1) {
      expect(killProcessGroupSafe(process.ppid, "SIGKILL")).toBe(false);
    }
    const ownPgid = getOwnProcessGroupId();
    if (ownPgid !== null) {
      expect(killProcessGroupSafe(ownPgid, "SIGKILL")).toBe(false);
    }
  });

  if (process.platform !== "win32") {
    test("terminateProcessTree never signals an already-exited untracked process (PID reuse safety)", async () => {
      const proc = spawnProcessTree(["/bin/sh", "-c", "exit 0"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
      });
      await proc.exited;
      // Give the exit microtask a tick to remove the cleanly exited record.
      await Bun.sleep(20);

      const signalsSent: Array<{ pid: number; signal: unknown }> = [];
      const origKill = process.kill;
      (process as { kill: typeof process.kill }).kill = ((
        targetPid: number,
        sig?: string | number,
      ) => {
        if (sig !== 0) {
          signalsSent.push({ pid: targetPid, signal: sig });
        }
        return origKill.call(process, targetPid, sig as never);
      }) as typeof process.kill;

      try {
        const result = await terminateProcessTree(proc, { graceMs: 100 });
        expect(result).toBe(true);
        expect(signalsSent).toEqual([]);
      } finally {
        (process as { kill: typeof process.kill }).kill = origKill;
      }
    });

    test("terminateProcessTree aborts orphan-group signal if leader PID is alive (PID/PGID reused)", async () => {
      // Spawn a real unrelated live detached process to represent a recycled
      // PID/PGID leader that must NOT be harmed.
      const unrelated = Bun.spawn(["/bin/sh", "-c", "sleep 30"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
        detached: true,
      });

      try {
        // Fake an exited tracked subprocess whose old pid collides with `unrelated.pid`.
        let resolveExited!: (code: number) => void;
        const exitedPromise = new Promise<number>((r) => {
          resolveExited = r;
        });
        const fakeOldProc = {
          pid: unrelated.pid,
          exitCode: 0,
          signalCode: null,
          exited: exitedPromise,
          kill: () => {
            throw new Error("must not call proc.kill on exited reused PID");
          },
        } as unknown as ReturnType<typeof Bun.spawn>;

        const untrack = trackManagedProcess(fakeOldProc, { detached: true });
        try {
          const countBefore = getTrackedProcessCount();
          expect(countBefore).toBeGreaterThanOrEqual(1);

          const terminated = await terminateProcessTree(fakeOldProc, {
            graceMs: 100,
          });
          expect(terminated).toBe(true);
          // Unrelated process with the same PID/PGID MUST still be alive!
          expect(isPidAlive(unrelated.pid)).toBe(true);
        } finally {
          untrack();
          resolveExited(0);
        }
      } finally {
        try {
          process.kill(-unrelated.pid, "SIGKILL");
        } catch {
          // Ignore.
        }
        try {
          unrelated.kill("SIGKILL");
        } catch {
          // Ignore.
        }
        await unrelated.exited;
      }
    });
    test("spawnProcessTree isolates POSIX PGID with working pipes and terminateProcessTree reaps SIGTERM-ignoring grandchildren", async () => {
      const proc = spawnProcessTree(
        [
          "/bin/sh",
          "-c",
          'sh -c \'trap "" TERM; sleep 60 & echo GC:$!; wait\' & echo PG:$(ps -o pgid= -p $$ | tr -d " "); read line; echo GOT:$line; wait',
        ],
        {
          stdin: "pipe",
          stdout: "pipe",
          stderr: "ignore",
        },
      );

      let childPgid: number | null = null;
      let grandchildPid: number | null = null;
      let gotLine = false;

      if (proc.stdin && typeof proc.stdin !== "number") {
        proc.stdin.write("ping\n");
        proc.stdin.flush?.();
      }

      const reader = (proc.stdout as ReadableStream<Uint8Array>).getReader();
      const decoder = new TextDecoder();
      let buf = "";
      try {
        while (childPgid === null || grandchildPid === null || !gotLine) {
          const { done, value } = await reader.read();
          if (done) break;
          buf += decoder.decode(value, { stream: true });
          for (const line of buf.split("\n")) {
            const trimmed = line.trim();
            if (trimmed.startsWith("PG:")) {
              childPgid = Number.parseInt(trimmed.slice(3), 10);
            } else if (trimmed.startsWith("GC:")) {
              grandchildPid = Number.parseInt(trimmed.slice(3), 10);
            } else if (trimmed === "GOT:ping") {
              gotLine = true;
            }
          }
        }
      } finally {
        reader.releaseLock();
      }

      expect(gotLine).toBe(true);
      expect(childPgid).toBe(proc.pid);
      expect(grandchildPid).not.toBeNull();
      expect(isPidAlive(grandchildPid!)).toBe(true);

      await terminateProcessTree(proc, { graceMs: 250 });

      expect(await waitPidDead(proc.pid)).toBe(true);
      expect(await waitPidDead(grandchildPid!)).toBe(true);
      expect(isProcessGroupAlive(proc.pid)).toBe(false);
    });

    test("terminateProcessTree reaps reparented grandchild even after parent already died", async () => {
      const proc = spawnProcessTree(
        ["/bin/sh", "-c", "sleep 60 </dev/null >/dev/null 2>&1 & echo GC:$!; exit 0"],
        {
          stdin: "ignore",
          stdout: "pipe",
          stderr: "ignore",
        },
      );
      const out = await new Response(proc.stdout as ReadableStream<Uint8Array>).text();
      await proc.exited;
      const match = /GC:(\d+)/.exec(out);
      expect(match).not.toBeNull();
      const grandchildPid = Number.parseInt(match![1], 10);
      expect(isPidAlive(grandchildPid)).toBe(true);
      expect(isProcessGroupAlive(proc.pid)).toBe(true);

      await terminateAllTrackedProcesses(250);

      expect(await waitPidDead(grandchildPid)).toBe(true);
      expect(isProcessGroupAlive(proc.pid)).toBe(false);
    });
  }
});
