import 'dart:io';

import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show writeFileAtomically;

/// Materializes BaoCode's cross-platform, zero-dependency `baocode-schedule`
/// CLI (`baocode-schedule.mjs` + POSIX wrapper + Windows `.cmd` wrapper) under
/// `<dataDir>/bin/`.
abstract final class ScheduleCliInstaller {
  static const scriptFileName = 'baocode-schedule.mjs';
  static const posixWrapperName = 'baocode-schedule';
  static const windowsWrapperName = 'baocode-schedule.cmd';

  /// Writes (or refreshes if changed) `baocode-schedule.mjs`, the POSIX
  /// wrapper (`0755`), and the Windows `.cmd` wrapper inside [binDir].
  ///
  /// When [bunExecutable] is provided, wrappers try BaoCode's bundled/managed
  /// Bun binary first before falling back to `bun` or `node` on `PATH`.
  static Future<String> materialize(
    String binDir, {
    String? bunExecutable,
    bool? windows,
  }) async {
    final isWindows = windows ?? Platform.isWindows;
    await Directory(binDir).create(recursive: true);

    final mjsFile = File(p.join(binDir, scriptFileName));
    await _writeIfChanged(mjsFile, cliScriptSource);

    final posixFile = File(p.join(binDir, posixWrapperName));
    final posixContent = buildPosixWrapper(
      bunExecutable: bunExecutable,
      windows: isWindows,
    );
    final wrotePosix = await _writeIfChanged(posixFile, posixContent);
    if (!isWindows) {
      // Always verify executable mode on first creation or when refreshed.
      if (wrotePosix || !_isExecutable(posixFile)) {
        await runCommandOnProcessIsolate('chmod', ['755', posixFile.path]);
      }
    }

    final cmdFile = File(p.join(binDir, windowsWrapperName));
    final cmdContent = buildWindowsWrapper(bunExecutable: bunExecutable);
    await _writeIfChanged(cmdFile, cmdContent);

    return binDir;
  }

  static Future<bool> _writeIfChanged(File file, String content) async {
    try {
      if (await file.exists() && await file.readAsString() == content) {
        return false;
      }
    } on FileSystemException {
      // Fall through and rewrite.
    }
    await writeFileAtomically(file, content);
    return true;
  }

  static bool _isExecutable(File file) {
    try {
      final mode = file.statSync().mode;
      return (mode & 0x49) == 0x49; // 0111
    } on FileSystemException {
      return false;
    }
  }

  /// POSIX shell launcher that prefers BaoCode's managed Bun runtime, then
  /// `BAOCODE_BUN_PATH`, then `bun` or `node` on `PATH`.
  ///
  /// On [windows], both runtime paths reach `exec` with `/`: dash and BaoCode
  /// Bash's `exec` look a name with only `\` up on `PATH` and fail.
  @visibleForTesting
  static String buildPosixWrapper({
    String? bunExecutable,
    bool windows = false,
  }) {
    var trimmed = bunExecutable?.trim() ?? '';
    if (windows) trimmed = trimmed.replaceAll(r'\', '/');
    final escaped = trimmed.replaceAll("'", r"'\''");
    final override = windows
        ? r"""$(printf '%s' "$BAOCODE_BUN_PATH" | tr '\\' '/')"""
        : r'${BAOCODE_BUN_PATH}';
    return '''#!/bin/sh
set -eu
unset HTTP_PROXY http_proxy HTTPS_PROXY https_proxy ALL_PROXY all_proxy
export NO_PROXY="127.0.0.1,localhost"
export no_proxy="127.0.0.1,localhost"
SCRIPT_DIR=\$(CDPATH= cd -- "\$(dirname -- "\$0")" && pwd)
SCRIPT="\$SCRIPT_DIR/$scriptFileName"
BUNDLED_BUN='$escaped'
if [ -n "\$BUNDLED_BUN" ] && [ -x "\$BUNDLED_BUN" ]; then
  exec "\$BUNDLED_BUN" "\$SCRIPT" "\$@"
fi
if [ -n "\${BAOCODE_BUN_PATH:-}" ] && [ -x "\${BAOCODE_BUN_PATH}" ]; then
  exec "$override" "\$SCRIPT" "\$@"
fi
if command -v bun >/dev/null 2>&1; then
  exec bun "\$SCRIPT" "\$@"
fi
if command -v node >/dev/null 2>&1; then
  exec node "\$SCRIPT" "\$@"
fi
echo "baocode-schedule: could not find a bun or node runtime on PATH. Install Bun or Node.js, or enable BaoCode's managed Bun runtime." >&2
exit 127
''';
  }

  /// Windows batch launcher that prefers BaoCode's managed Bun runtime, then
  /// `BAOCODE_BUN_PATH`, then `bun` or `node` on `PATH`.
  @visibleForTesting
  static String buildWindowsWrapper({String? bunExecutable}) {
    final trimmed = bunExecutable?.trim() ?? '';
    // Strip CR/LF and escape quotes and percent signs for cmd.exe `set "VAR=..."`.
    final escaped = trimmed
        .replaceAll(RegExp(r'[\r\n]+'), '')
        .replaceAll('"', '')
        .replaceAll('%', '%%');
    return '@echo off\r\n'
        'setlocal\r\n'
        'set "HTTP_PROXY="\r\n'
        'set "http_proxy="\r\n'
        'set "HTTPS_PROXY="\r\n'
        'set "https_proxy="\r\n'
        'set "ALL_PROXY="\r\n'
        'set "all_proxy="\r\n'
        'set "NO_PROXY=127.0.0.1,localhost"\r\n'
        'set "no_proxy=127.0.0.1,localhost"\r\n'
        'set "SCRIPT=%~dp0$scriptFileName"\r\n'
        'set "BUNDLED_BUN=$escaped"\r\n'
        'if not "%BUNDLED_BUN%"=="" if exist "%BUNDLED_BUN%" (\r\n'
        '  "%BUNDLED_BUN%" "%SCRIPT%" %*\r\n'
        '  exit /b %errorlevel%\r\n'
        ')\r\n'
        'if not "%BAOCODE_BUN_PATH%"=="" if exist "%BAOCODE_BUN_PATH%" (\r\n'
        '  "%BAOCODE_BUN_PATH%" "%SCRIPT%" %*\r\n'
        '  exit /b %errorlevel%\r\n'
        ')\r\n'
        'where bun >nul 2>nul\r\n'
        'if %errorlevel%==0 (\r\n'
        '  bun "%SCRIPT%" %*\r\n'
        '  exit /b %errorlevel%\r\n'
        ')\r\n'
        'where node >nul 2>nul\r\n'
        'if %errorlevel%==0 (\r\n'
        '  node "%SCRIPT%" %*\r\n'
        '  exit /b %errorlevel%\r\n'
        ')\r\n'
        'echo baocode-schedule: could not find a bun or node runtime on PATH.>&2\r\n'
        'exit /b 127\r\n';
  }

  /// Zero-dependency ES module source materialized as `baocode-schedule.mjs`.
  ///
  /// Uses standard `fetch` against `$BAOCODE_SCHEDULE_URL` with
  /// `Authorization: Bearer $BAOCODE_SCHEDULE_TOKEN`, clears proxy variables
  /// inside its short-lived process so loopback calls bypass HTTP/SOCKS
  /// proxies, and never prints the Bearer token in any output or error.
  static const cliScriptSource = r'''#!/usr/bin/env node
// BaoCode built-in cross-plugin scheduler CLI (zero external dependencies).
// Talks strictly to BaoCode's local loopback control plane over HTTP JSON.

// Loopback calls must never route through an ambient HTTP/SOCKS proxy.
for (const key of [
  "HTTP_PROXY",
  "http_proxy",
  "HTTPS_PROXY",
  "https_proxy",
  "ALL_PROXY",
  "all_proxy",
]) {
  delete process.env[key];
}

const HELP = `baocode-schedule — BaoCode built-in persistent task scheduler

Usage:
  baocode-schedule create (--cron "<5-field>" | --in <dur> | --at <iso>) --prompt "<text>" [options]
  baocode-schedule list [--all] [--session <id>] [--json]
  baocode-schedule get <id> [--json]
  baocode-schedule pause <id> [--json]
  baocode-schedule resume <id> [--json]
  baocode-schedule delete <id> [--json]
  baocode-schedule --help

Create options:
  --cron "<expr>"     5-field local cron: "min hour dom month dow" (e.g. "0 9 * * 1-5")
  --in <duration>     One-shot relative delay >= 5s (e.g. 30s, 5m, 2h, 1d, 1h30m)
  --at <ISO-8601>     One-shot absolute timestamp >= 5s in the future
  --prompt "<text>"   Prompt delivered to the target BaoCode session when due
  --name "<name>"     Short human-readable task name
  --max-runs <n>      Stop automatically after <n> runs (positive integer)
  --new-chat          Start a fresh BaoCode chat each time the task fires
  --model <id>        Model ID for --new-chat runs (optional)
  --effort <level>    Effort level for --new-chat runs (optional)
  --cwd <dir>         Working directory (defaults to current directory)
  --session <id>      Target session ID (defaults to $BAOCODE_SESSION_ID)
  --json              Print raw JSON response

List options:
  --all               List schedules across all sessions
  --session <id>      Filter schedules to a specific session (defaults to $BAOCODE_SESSION_ID)
  --json              Print raw JSON response

Examples:
  baocode-schedule create --in 10m --prompt "Check CI status and summarize failures"
  baocode-schedule create --cron "0 9 * * 1-5" --name "Daily standup" --new-chat --prompt "Summarize yesterday's commits"
  baocode-schedule list --all
  baocode-schedule pause sch_1a2b3c4d
  baocode-schedule delete sch_1a2b3c4d
`;

function fail(message, code = 1) {
  process.stderr.write(`baocode-schedule: ${message}\n`);
  process.exit(code);
}

function getControlConfig() {
  const baseUrl = (process.env.BAOCODE_SCHEDULE_URL || "").trim().replace(/\/+$/, "");
  const token = (process.env.BAOCODE_SCHEDULE_TOKEN || "").trim();
  if (!baseUrl || !token) {
    fail(
      "BAOCODE_SCHEDULE_URL or BAOCODE_SCHEDULE_TOKEN is not set. " +
        "Run baocode-schedule from inside a local BaoCode session.",
      1,
    );
  }
  return { baseUrl, token };
}

async function apiRequest(method, path, body) {
  const { baseUrl, token } = getControlConfig();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  let res;
  try {
    res = await fetch(`${baseUrl}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${token}`,
        ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
      signal: controller.signal,
    });
  } catch (err) {
    const reason =
      err && typeof err === "object" && err.name === "AbortError"
        ? "request timed out"
        : "could not reach BaoCode's local scheduler service";
    fail(`${reason}. Make sure BaoCode is running.`);
  } finally {
    clearTimeout(timer);
  }

  let data = null;
  const text = await res.text();
  if (text.trim()) {
    try {
      data = JSON.parse(text);
    } catch {
      data = null;
    }
  }

  if (!res.ok) {
    const serverError =
      data && typeof data.error === "string" && data.error.trim()
        ? data.error.trim()
        : `HTTP ${res.status}`;
    fail(serverError, 1);
  }
  return data ?? {};
}

function parseFlags(args, valueFlags, boolFlags) {
  const values = {};
  const bools = {};
  const positional = [];

  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === "--") {
      positional.push(...args.slice(i + 1));
      break;
    }
    if (!arg.startsWith("-") || arg === "-") {
      positional.push(arg);
      continue;
    }
    if (arg === "-h" || arg === "--help") {
      bools.help = true;
      continue;
    }
    const eq = arg.indexOf("=");
    const flag = eq >= 0 ? arg.slice(0, eq) : arg;
    const inlineValue = eq >= 0 ? arg.slice(eq + 1) : undefined;

    if (boolFlags.has(flag)) {
      if (inlineValue !== undefined) {
        if (inlineValue === "true" || inlineValue === "1") {
          bools[flag] = true;
        } else if (inlineValue === "false" || inlineValue === "0") {
          bools[flag] = false;
        } else {
          fail(`Flag ${flag} does not accept "${inlineValue}".`, 2);
        }
      } else {
        bools[flag] = true;
      }
      continue;
    }

    if (valueFlags.has(flag)) {
      if (inlineValue !== undefined) {
        values[flag] = inlineValue;
      } else {
        if (i + 1 >= args.length) {
          fail(`Missing value for ${flag}. Run "baocode-schedule --help" for usage.`, 2);
        }
        values[flag] = args[++i];
      }
      continue;
    }

    fail(`Unknown option "${flag}". Run "baocode-schedule --help" for usage.`, 2);
  }

  return { values, bools, positional };
}

function formatTaskSummary(task) {
  const state = task.enabled
    ? "enabled"
    : task.lastError
      ? "failed"
      : task.maxRuns && task.runCount >= task.maxRuns
        ? "completed"
        : task.kind === "once" && task.runCount >= 1
          ? "completed"
          : "paused";
  const trigger = task.cron ? `cron "${task.cron}"` : `once ${task.runAt || "-"}`;
  const target = task.newChat ? "new-chat" : task.sessionId ? `session:${task.sessionId}` : "auto-session";
  const next = task.nextRunAt || "-";
  const runs = task.maxRuns ? `${task.runCount}/${task.maxRuns}` : `${task.runCount}`;
  return `${task.id}  [${state}]  ${task.name}  | ${trigger} | next: ${next} | runs: ${runs} | ${target}`;
}

function formatTaskDetail(task) {
  const lines = [
    `ID:         ${task.id}`,
    `Name:       ${task.name}`,
    `Status:     ${task.enabled ? "enabled" : "disabled"}`,
    `Trigger:    ${task.cron ? `cron "${task.cron}"` : `once ${task.runAt || "-"}`}`,
    `Next run:   ${task.nextRunAt || "-"}`,
    `Last run:   ${task.lastRunAt || "-"}`,
    `Runs:       ${task.maxRuns ? `${task.runCount}/${task.maxRuns}` : `${task.runCount}`}`,
    `Target:     ${task.newChat ? "new-chat" : task.sessionId || "(auto)"}`,
    ...(task.model || task.effort
      ? [
          `Model:      ${
            task.model
              ? task.effort
                ? `${task.model} (${task.effort})`
                : task.model
              : `(default) (${task.effort})`
          }`,
        ]
      : []),
    `CWD:        ${task.cwd || "-"}`,
    `Created:    ${task.createdAt || "-"}`,
  ];
  if (task.lastError) {
    lines.push(`Last error: ${task.lastError}`);
  }
  lines.push(`Prompt:     ${task.prompt}`);
  return lines.join("\n");
}

async function cmdCreate(args) {
  const { values, bools, positional } = parseFlags(
    args,
    new Set([
      "--cron",
      "--in",
      "--at",
      "--prompt",
      "--name",
      "--max-runs",
      "--cwd",
      "--session",
      "--model",
      "--effort",
    ]),
    new Set(["--new-chat", "--json"]),
  );
  if (bools.help) {
    process.stdout.write(HELP);
    return;
  }
  if (positional.length > 0) {
    fail(
      `Unexpected positional argument "${positional[0]}". Pass values via flags (run "baocode-schedule --help").`,
      2,
    );
  }
  const body = {
    prompt: values["--prompt"] ?? "",
    cwd: values["--cwd"] || process.cwd(),
    newChat: Boolean(bools["--new-chat"]),
  };
  if (values["--cron"] !== undefined) body.cron = values["--cron"];
  if (values["--in"] !== undefined) body.in = values["--in"];
  if (values["--at"] !== undefined) body.at = values["--at"];
  if (values["--name"] !== undefined) body.name = values["--name"];
  if (values["--model"] !== undefined) body.model = values["--model"];
  if (values["--effort"] !== undefined) body.effort = values["--effort"];
  if (values["--max-runs"] !== undefined) {
    const parsed = Number(values["--max-runs"]);
    if (!Number.isInteger(parsed) || parsed < 1) {
      fail(`Invalid --max-runs value "${values["--max-runs"]}": expected a positive integer >= 1.`, 2);
    }
    body.maxRuns = parsed;
  }
  const sessionId = values["--session"] || (process.env.BAOCODE_SESSION_ID || "").trim();
  if (!body.newChat && sessionId) {
    body.sessionId = sessionId;
  }

  const res = await apiRequest("POST", "/v1/schedules", body);
  if (bools["--json"]) {
    process.stdout.write(`${JSON.stringify(res.task, null, 2)}\n`);
    return;
  }
  process.stdout.write(`Created ${formatTaskSummary(res.task)}\n`);
}

async function cmdList(args) {
  const { values, bools, positional } = parseFlags(
    args,
    new Set(["--session"]),
    new Set(["--all", "--json"]),
  );
  if (bools.help) {
    process.stdout.write(HELP);
    return;
  }
  if (positional.length > 0) {
    fail(
      `Unexpected argument "${positional[0]}" for list. Usage: baocode-schedule list [--all] [--session <id>] [--json]`,
      2,
    );
  }
  const sessionId = (values["--session"] || process.env.BAOCODE_SESSION_ID || "").trim();
  if (!bools["--all"] && !sessionId) {
    fail(
      "BAOCODE_SESSION_ID is not set. Pass --session <id> to list one session, " +
        "or pass --all to list schedules across all sessions.",
      2,
    );
  }
  const query = bools["--all"]
    ? "?all=1"
    : `?sessionId=${encodeURIComponent(sessionId)}`;
  const res = await apiRequest("GET", `/v1/schedules${query}`);
  const tasks = Array.isArray(res.tasks) ? res.tasks : [];
  if (bools["--json"]) {
    process.stdout.write(`${JSON.stringify(tasks, null, 2)}\n`);
    return;
  }
  if (tasks.length === 0) {
    process.stdout.write("No scheduled tasks.\n");
    return;
  }
  for (const task of tasks) {
    process.stdout.write(`${formatTaskSummary(task)}\n`);
  }
}

async function cmdWithId(action, args) {
  const { bools, positional } = parseFlags(args, new Set([]), new Set(["--json"]));
  if (bools.help) {
    process.stdout.write(HELP);
    return;
  }
  if (positional.length !== 1) {
    fail(`Usage: baocode-schedule ${action} <id> [--json]`, 2);
  }
  const id = positional[0].trim();
  if (!id) {
    fail(`Missing task ID. Usage: baocode-schedule ${action} <id>`, 2);
  }
  const encodedId = encodeURIComponent(id);
  let res;
  if (action === "get") {
    res = await apiRequest("GET", `/v1/schedules/${encodedId}`);
    if (bools["--json"]) {
      process.stdout.write(`${JSON.stringify(res.task, null, 2)}\n`);
    } else {
      process.stdout.write(`${formatTaskDetail(res.task)}\n`);
    }
    return;
  }
  if (action === "pause") {
    res = await apiRequest("POST", `/v1/schedules/${encodedId}/pause`);
    if (bools["--json"]) {
      process.stdout.write(`${JSON.stringify(res.task, null, 2)}\n`);
    } else {
      process.stdout.write(`Paused ${formatTaskSummary(res.task)}\n`);
    }
    return;
  }
  if (action === "resume") {
    res = await apiRequest("POST", `/v1/schedules/${encodedId}/resume`);
    if (bools["--json"]) {
      process.stdout.write(`${JSON.stringify(res.task, null, 2)}\n`);
    } else {
      process.stdout.write(`Resumed ${formatTaskSummary(res.task)}\n`);
    }
    return;
  }
  if (action === "delete") {
    res = await apiRequest("DELETE", `/v1/schedules/${encodedId}`);
    if (bools["--json"]) {
      process.stdout.write(`${JSON.stringify(res, null, 2)}\n`);
    } else {
      process.stdout.write(`Deleted ${id}\n`);
    }
    return;
  }
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv.length === 0 || argv[0] === "--help" || argv[0] === "-h" || argv[0] === "help") {
    process.stdout.write(HELP);
    return;
  }
  const [sub, ...rest] = argv;
  switch (sub) {
    case "create":
      await cmdCreate(rest);
      break;
    case "list":
      await cmdList(rest);
      break;
    case "get":
    case "pause":
    case "resume":
    case "delete":
      await cmdWithId(sub, rest);
      break;
    default:
      fail(`Unknown command "${sub}". Run "baocode-schedule --help" for usage.`, 2);
  }
}

main().catch((err) => {
  fail(err instanceof Error ? err.message : String(err), 1);
});
''';
}
