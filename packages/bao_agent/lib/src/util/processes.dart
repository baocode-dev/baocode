import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'process_tree_native.dart';

export 'process_tree_native.dart'
    show
        PosixEscalationPlan,
        ProcessTableEntry,
        ProcessTreePlan,
        ProcessTreeSnapshot,
        WindowsChildJob,
        WindowsProcessIdentity,
        collectProcessTree,
        evaluateWindowsTerminateGuard,
        isProtectedWindowsProcessName,
        parsePosixEtimeSeconds,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
        posixIsProcessAlive,
        posixKillPid,
        posixKillProcessGroup,
        posixOwnPgid,
        posixPgidOf,
        posixProcessGroupHasMembers,
        posixSignalNumber,
        reapWindowsSnapshotSurvivors,
        snapshotProcessTreeSync,
        trackManagedChildProcess,
        windowsIsProcessAlive,
        windowsListProcessRelations,
        windowsProcessIdentity,
        windowsTerminatePid;

/// Ends the process [targetPid] and every process it started, as a command's
/// shell leaves its children running when only it is killed. [windows]
/// for Windows' way of it (where this runs, when not given).
Future<void> killTree(
  int targetPid, {
  bool force = false,
  bool? windows,
  int? pgid,
  int? creationTime,
  Future<void>? exited,
  ProcessTreeSnapshot? initialSnapshot,
  WindowsChildJob? childJob,
  Duration escalationDelay = const Duration(seconds: 2),
  ProcessTreeSnapshot Function(int pid)? windowsSnapshot,
  void Function(ProcessTreeSnapshot snapshot)? windowsReapSurvivors,
  bool Function(int pid, {int? expectedCreationTime})? windowsTerminate,
}) async {
  if (targetPid <= 1 || targetPid == pid) {
    childJob?.terminateAndClose();
    return;
  }
  var rootExited = false;
  var exitedUnsupported = false;
  if (exited != null) {
    unawaited(
      exited.then<void>(
        (_) => rootExited = true,
        onError: (Object error) {
          // `IsolateProcess.exitCode` fails with UnsupportedError for
          // `ProcessStartMode.detachedWithStdio`; never treat that as exited.
          if (error is UnsupportedError) {
            exitedUnsupported = true;
          } else {
            rootExited = true;
          }
        },
      ),
    );
    // Drain pending microtasks (including chained `.then` futures) so an
    // already-completed [exited] marks [rootExited] before inspecting
    // [targetPid] on either Windows or POSIX.
    await Future<void>.delayed(Duration.zero);
  }
  final effectiveExited = exitedUnsupported ? null : exited;
  if (windows ?? Platform.isWindows) {
    void reapSnapshot(ProcessTreeSnapshot snap) {
      if (windowsReapSurvivors != null) {
        windowsReapSurvivors(snap);
      } else if (windowsTerminate != null) {
        reapWindowsSnapshotSurvivors(snap, terminate: windowsTerminate);
      } else if (Platform.isWindows) {
        reapWindowsSnapshotSurvivors(snap);
      }
    }

    // Capture a single creationTime-monotonic snapshot BEFORE terminating the
    // job so any grandchild spawned in the tiny Process.start -> Job.attach
    // window can still be reaped precisely by (pid, expectedCreationTime) after
    // TerminateJobObject without ever re-scanning or calling taskkill.
    final preJobSnapshot =
        initialSnapshot ??
        (rootExited
            ? null
            : (windowsSnapshot != null
                  ? windowsSnapshot(targetPid)
                  : (Platform.isWindows
                        ? snapshotProcessTreeSync(
                            targetPid,
                            expectedCreationTime: creationTime,
                          )
                        : null)));

    final jobTerminated = childJob?.terminateAndClose() ?? false;
    if (jobTerminated) {
      if (!rootExited && effectiveExited != null) {
        await effectiveExited
            .then<void>(
              (_) => rootExited = true,
              onError: (Object error) {
                if (error is! UnsupportedError) rootExited = true;
              },
            )
            .timeout(const Duration(milliseconds: 150), onTimeout: () {});
      }
      if (preJobSnapshot != null && preJobSnapshot.descendants.isNotEmpty) {
        reapSnapshot(preJobSnapshot);
      }
      return;
    }

    if (rootExited) {
      if (initialSnapshot != null) {
        reapSnapshot(initialSnapshot);
      }
      return;
    }

    if (preJobSnapshot != null) {
      reapSnapshot(preJobSnapshot);
    }

    final expectedRootTime =
        creationTime ?? preJobSnapshot?.rootWindowsCreationTime;
    if (windowsTerminate != null) {
      if (expectedRootTime != null && expectedRootTime > 0) {
        windowsTerminate(targetPid, expectedCreationTime: expectedRootTime);
      }
    } else if (Platform.isWindows) {
      // Never spawn `taskkill /T /F` (it does not verify creationTime and can
      // walk into system trees on dead-parent PID reuse).
      if (expectedRootTime != null && expectedRootTime > 0) {
        windowsTerminatePid(targetPid, expectedCreationTime: expectedRootTime);
      }
    } else if (windowsSnapshot == null && windowsReapSurvivors == null) {
      // Non-Windows host running `killTree(pid, windows: true)` without
      // injected Windows callbacks.
      try {
        Process.killPid(targetPid);
      } on Object {
        // Already exited.
      }
    }
    return;
  }

  final initialRead = await _readPosixProcessTableWithCommands();
  final ownPgid = posixOwnPgid();
  final livePgid = rootExited ? pgid : (pgid ?? posixPgidOf(targetPid));
  final snapshotPlan = rootExited
      ? (
          descendants: const <int>[],
          childIsolatedPgids: const <int>{},
          rootIsolatedPgids: <int>{
            if (pgid != null &&
                pgid > 1 &&
                pgid == targetPid &&
                ownPgid != null &&
                ownPgid > 1 &&
                pgid != ownPgid)
              pgid,
          },
        )
      : collectProcessTree(
          targetPid,
          initialRead.table,
          ownPgid: ownPgid,
          knownPgid: livePgid,
          windows: false,
        );
  final descendants = <int>[
    ...?initialSnapshot?.descendants,
    for (final d in snapshotPlan.descendants)
      if (!(initialSnapshot?.descendants.contains(d) ?? false)) d,
  ];
  final childGroups = <int>{
    ...?initialSnapshot?.childIsolatedPgids,
    ...snapshotPlan.childIsolatedPgids,
  };
  final rootGroups = <int>{
    ...?initialSnapshot?.rootIsolatedPgids,
    ...snapshotPlan.rootIsolatedPgids,
  };
  final initialCommands = <int, String>{
    if (!rootExited)
      for (final p in [targetPid, ...descendants]) p: ?initialRead.commands[p],
    ...?initialSnapshot?.posixCommands,
  };
  final mergedSnapshot = ProcessTreeSnapshot(
    rootPid: targetPid,
    descendants: descendants,
    childIsolatedPgids: childGroups,
    rootIsolatedPgids: rootGroups,
    posixCommands: initialCommands,
  );
  if (rootExited && mergedSnapshot.isEmpty) return;

  final signal = force ? ProcessSignal.sigkill : ProcessSignal.sigterm;

  if (rootExited) {
    final initialEscalation = planPosixEscalation(
      targetPid: targetPid,
      rootExited: true,
      merged: mergedSnapshot,
      liveTable: initialRead.table,
      ownPgid: ownPgid,
      knownPgid: pgid,
      initialCommands: initialCommands,
      liveCommands: initialRead.commands,
      isPidAlive: posixIsProcessAlive,
    );
    for (final group in initialEscalation.childGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
    for (var i = initialEscalation.descendants.length - 1; i >= 0; i--) {
      posixKillPid(initialEscalation.descendants[i], signal);
    }
    for (final group in initialEscalation.rootGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
  } else {
    // Signal descendants and their isolated process groups bottom-up BEFORE the
    // parent so the parent exiting cannot reparent survivors to PID 1 before we
    // reach them.
    for (final group in childGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
    for (var i = descendants.length - 1; i >= 0; i--) {
      posixKillPid(descendants[i], signal);
    }
    for (final group in rootGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
    posixKillPid(targetPid, signal);
  }
  if (force) return;

  final initialRootCommand = initialCommands[targetPid];

  // Escalate any survivors after [escalationDelay], checking exit status and
  // live command identity so reused PIDs/PGIDs are never signaled.
  unawaited(
    Future<void>.delayed(escalationDelay, () async {
      final liveRead = await _readPosixProcessTableWithCommands();
      final currentOwnPgid = posixOwnPgid();
      final byPid = {for (final entry in liveRead.table) entry.pid: entry};
      var effectiveRootExited = rootExited || !byPid.containsKey(targetPid);
      if (!effectiveRootExited &&
          initialRootCommand != null &&
          initialRootCommand.isNotEmpty) {
        final liveRootCommand = liveRead.commands[targetPid];
        if (liveRootCommand != null && liveRootCommand != initialRootCommand) {
          effectiveRootExited = true;
        }
      }

      final escalation = planPosixEscalation(
        targetPid: targetPid,
        rootExited: effectiveRootExited,
        merged: mergedSnapshot,
        liveTable: liveRead.table,
        ownPgid: currentOwnPgid,
        knownPgid: pgid,
        initialCommands: initialCommands,
        liveCommands: liveRead.commands,
        isPidAlive: posixIsProcessAlive,
      );

      for (final group in escalation.childGroups) {
        if (!posixProcessGroupHasMembers(group, ownPgid: currentOwnPgid)) {
          continue;
        }
        posixKillProcessGroup(
          group,
          ProcessSignal.sigkill,
          ownPgid: currentOwnPgid,
        );
      }
      for (var i = escalation.descendants.length - 1; i >= 0; i--) {
        posixKillPid(escalation.descendants[i], ProcessSignal.sigkill);
      }
      for (final group in escalation.rootGroups) {
        if (!posixProcessGroupHasMembers(group, ownPgid: currentOwnPgid)) {
          continue;
        }
        posixKillProcessGroup(
          group,
          ProcessSignal.sigkill,
          ownPgid: currentOwnPgid,
        );
      }
      if (escalation.killRoot && byPid.containsKey(targetPid)) {
        posixKillPid(targetPid, ProcessSignal.sigkill);
      }
    }),
  );
}

Future<({List<ProcessTableEntry> table, Map<int, String> commands})>
_readPosixProcessTableWithCommands() async {
  try {
    final result = await Process.run('ps', const [
      '-ewwo',
      'pid=,ppid=,pgid=,command=',
    ]);
    if (result.exitCode != 0) {
      return (
        table: const <ProcessTableEntry>[],
        commands: const <int, String>{},
      );
    }
    return parseProcessTableWithCommands('${result.stdout}');
  } on Object {
    return (
      table: const <ProcessTableEntry>[],
      commands: const <int, String>{},
    );
  }
}

/// [environment] as a process is given it on Windows (when [windows];
/// where this runs, when not given), where a name is the same in any case:
/// of names that differ only in case, the last, as it is spelled. Both in
/// one environment (`NO_PROXY` and `no_proxy`) break .NET Framework's
/// programs, MSBuild among them (#976).
Map<String, String> caseFoldedEnvironment(
  Map<String, String> environment, {
  bool? windows,
}) {
  if (!(windows ?? Platform.isWindows)) return environment;
  final names = <String, String>{};
  final folded = <String, String>{};
  for (final MapEntry(:key, :value) in environment.entries) {
    if (names[key.toUpperCase()] case final earlier? when earlier != key) {
      folded.remove(earlier);
    }
    names[key.toUpperCase()] = key;
    folded[key] = value;
  }
  return folded;
}

/// A process's output, read to [stdout] and [stderr] as it comes.
class ProcessOutput {
  ProcessOutput(
    Process process,
    void Function(List<int> bytes) stdout,
    void Function(List<int> bytes) stderr,
  ) {
    _reading = [process.stdout.listen(stdout), process.stderr.listen(stderr)];
    _ended = Future.wait([for (final r in _reading) r.asFuture<void>()]);
  }

  late final List<StreamSubscription<List<int>>> _reading;
  late final Future<void> _ended;

  /// Waits, once the process has ended, for its output to end as well, for
  /// [grace] at most: what it left running (started apart, out of
  /// [killTree]'s reach) may hold its pipes open long after. Those still
  /// open then are no longer read.
  Future<void> ended({Duration grace = const Duration(seconds: 2)}) async {
    try {
      await _ended.timeout(grace);
    } on TimeoutException {
      await Future.wait([for (final r in _reading) r.cancel()]);
    } on Object {
      // A pipe that broke: what came of it is all there is.
    }
  }
}

/// How a [Shell] takes a command.
enum ShellKind {
  /// bash, zsh, sh: `-c`.
  posix,

  /// cmd.exe: `/d /s /c`.
  cmd,

  /// Windows PowerShell or PowerShell 7 (`pwsh`): `-Command`.
  powershell;

  /// What [executable] is, by its file name.
  static ShellKind of(String executable) {
    final name = p.windows.basename(executable).toLowerCase();
    return switch (name) {
      'cmd.exe' || 'cmd' => cmd,
      'powershell.exe' || 'powershell' || 'pwsh.exe' || 'pwsh' => powershell,
      _ => posix,
    };
  }
}

/// The shell commands are run in: the user's, when it is bash or zsh;
/// else bash; on Windows, the one the app's settings name
/// ([chosenVariable]), else the one set by `CLAUDE_CODE_GIT_BASH_PATH`,
/// else BaoCode Bash where the app installed it ([baoBashVariable]), else
/// Git's bash where it is installed, else cmd.exe.
class Shell {
  const Shell(
    this.executable, {
    this.kind = ShellKind.posix,
    this.baoBash = false,
  });

  /// The variable the app names BaoCode Bash's `bash.exe` in
  /// (github.com/baocode-dev/bash-exe): bash 5.3 with `rg`, `grep`, `sed`,
  /// `awk`, `find`, `jq` and the like built in, that takes `C:\x` and
  /// `/c/x` alike.
  static const baoBashVariable = 'BAOCODE_BASH';

  /// The variable the app names the shell picked in its settings in
  /// (Windows): bash, cmd.exe or PowerShell, told apart by the file's
  /// name ([ShellKind.of]).
  static const chosenVariable = 'BAOCODE_SHELL';

  /// What a model is told of BaoCode Bash, which it would not expect of
  /// Windows: the tools it has, and the paths it takes. Short, the tools it
  /// might doubt named, and how to ask of any other.
  static const baoBashNote =
      'The shell is bash (BaoCode Bash), with the usual Unix tools built in: '
      '`rg`, `grep`, `sed`, `awk`, `find`, `xargs`, `jq`, `tar`, `diff`, '
      '`timeout`, `sha256sum`, the coreutils and more (`type -t NAME` says '
      '`builtin` for one). Paths print as `C:/x` (`pwd`, `\$PWD`, `\$HOME`, '
      '`realpath`); write them that way too, as bash and Windows programs '
      'both read it. `C:\\x` and `/c/x` name the same file, `/tmp` is the '
      'temporary folder, `cygpath -w`/`-u` converts, and '
      '`PATH="\$PATH:/c/tools"` adds a folder. Windows programs on the PATH '
      'run as usual and write UTF-8.';

  /// What a model is told of PowerShell, where it would write bash.
  static const powershellNote =
      'The shell is PowerShell, not bash: write PowerShell (`;` between '
      'commands, `\$env:NAME` for a variable, `Get-ChildItem`, '
      '`Select-String`).';

  final String executable;

  final ShellKind kind;

  /// Whether it takes POSIX shell commands (not cmd.exe or PowerShell).
  bool get posix => kind == ShellKind.posix;

  /// Whether it is BaoCode Bash, its tools there whatever is installed.
  final bool baoBash;

  /// The shell for [environment]'s user, on Windows when [windows] (where
  /// this runs, when not given); [exists] says whether a file is there.
  static Shell find(
    Map<String, String> environment, {
    bool? windows,
    bool Function(String path)? exists,
  }) {
    exists ??= (path) => File(path).existsSync();
    if (windows ?? Platform.isWindows) {
      final bao = environment[baoBashVariable];
      if (environment[chosenVariable] case final chosen?
          when chosen.isNotEmpty && (exists(chosen) || _onPath(chosen))) {
        return Shell(
          chosen,
          kind: ShellKind.of(chosen),
          baoBash: chosen == bao,
        );
      }
      if (environment['CLAUDE_CODE_GIT_BASH_PATH'] case final set?
          when exists(set)) {
        return Shell(set);
      }
      if (bao != null && exists(bao)) return Shell(bao, baoBash: true);
      if (gitBash(environment, exists: exists) case final git?) {
        return Shell(git);
      }
      return Shell(environment['COMSPEC'] ?? 'cmd.exe', kind: ShellKind.cmd);
    }
    final user = environment['SHELL'];
    if (user != null &&
        (user.endsWith('/bash') || user.endsWith('/zsh')) &&
        exists(user)) {
      return Shell(user);
    }
    for (final candidate in const ['/bin/bash', '/usr/bin/bash', '/bin/zsh']) {
      if (exists(candidate)) return Shell(candidate);
    }
    return const Shell('/bin/sh');
  }

  /// A bare program name (`powershell.exe`), which Windows looks for on
  /// the PATH.
  static bool _onPath(String executable) =>
      !executable.contains(r'\') && !executable.contains('/');

  /// Git for Windows' `bash.exe` (by the git on [environment]'s PATH, else
  /// where its installer puts it); null where it is not installed.
  static String? gitBash(
    Map<String, String> environment, {
    bool Function(String path)? exists,
  }) {
    exists ??= (path) => File(path).existsSync();
    final path = p.windows;
    final candidates = [
      // Git's own, by the git on the PATH (`Git\cmd\git.exe`).
      for (final dir
          in (environment['PATH'] ?? environment['Path'] ?? '').split(';'))
        if (dir.isNotEmpty && exists(path.join(dir, 'git.exe')))
          path.normalize(path.join(dir, '..', 'bin', 'bash.exe')),
      r'C:\Program Files\Git\bin\bash.exe',
      r'C:\Program Files (x86)\Git\bin\bash.exe',
      if (environment['LOCALAPPDATA'] case final local?)
        path.join(local, 'Programs', 'Git', 'bin', 'bash.exe'),
    ];
    return candidates.where(exists).firstOrNull;
  }

  /// The arguments that run [command] once, as hooks and helpers are.
  List<String> run(String command) => switch (kind) {
    ShellKind.posix => ['-c', command],
    ShellKind.cmd => ['/d', '/s', '/c', command],
    ShellKind.powershell => _powershell(command, null),
  };

  /// The arguments that run [command], then write the folder it ended in
  /// to [cwdFile] (so that a `cd` holds for the next command).
  List<String> arguments(String command, String cwdFile) {
    if (kind == ShellKind.cmd) return run(command);
    if (kind == ShellKind.powershell) return _powershell(command, cwdFile);
    const script =
        r'eval "$1" < /dev/null; __bao_status=$?; '
        r'pwd -P >| "$2" 2>/dev/null; exit $__bao_status';
    return ['-c', script, p.basename(executable), command, cwdFile];
  }

  /// PowerShell's arguments for [command]: run as a string
  /// (`Invoke-Expression`, so that it parses as written), writing UTF-8,
  /// then the folder it ended in written to [cwdFile]. The status is the
  /// last program's, else 1 where a command failed. `-Command`, not
  /// `-EncodedCommand`: with that, Windows PowerShell writes its errors as
  /// CLIXML.
  static List<String> _powershell(String command, String? cwdFile) {
    String quoted(String text) => "'${text.replaceAll("'", "''")}'";
    final script = [
      r"$ProgressPreference = 'SilentlyContinue'",
      r'[Console]::OutputEncoding = [Text.Encoding]::UTF8',
      r'$OutputEncoding = [Text.Encoding]::UTF8',
      r'$global:LASTEXITCODE = 0',
      r'$__bao_errors = $Error.Count',
      'Invoke-Expression ${quoted(command)}',
      r'$__bao_ok = $? -and $Error.Count -eq $__bao_errors',
      r'$__bao_code = $global:LASTEXITCODE',
      if (cwdFile != null)
        'try { [IO.File]::WriteAllText(${quoted(cwdFile)}, '
            '(Get-Location).ProviderPath) } catch {}',
      r'if ($__bao_code) { exit $__bao_code }',
      r'if (-not $__bao_ok) { exit 1 }',
    ].join('\n');
    return [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      script,
    ];
  }
}
