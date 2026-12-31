import 'dart:async';
import 'dart:io';

import 'package:bao_remote/files.dart' show windowsAppExecutionAliasExists;
import 'package:bao_remote/local.dart'
    show
        posixKillProcessGroup,
        posixPgidOf,
        runCommandOnProcessIsolate,
        stopProcessTree,
        trackManagedChildProcess;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../kernel/claude_code/claude_environment.dart';
import '../../platform/data_dir.dart';
import '../../platform/child_process_registry.dart';
import 'pty.dart';
import 'shell_integration/shell_integration_files.dart';
import 'terminal_profiles.dart';
import 'terminal_shell.dart';

abstract final class PtyProcesses {
  /// Where the running terminal processes are kept track of across runs. A
  /// leftover is hung up, as closing its terminal would have.
  @visibleForTesting
  static ChildProcessRegistry registry = ChildProcessRegistry(
    file: File(DataDirectory.current.processRegistryFile('pty')),
    signal: _reapTerminal,
    signalWindows: _reapTerminal,
  );

  static bool _reapTerminal(
    int childPid, {
    int? creationTime,
    Future<void>? exited,
  }) {
    if (!Platform.isWindows) {
      // Shells spawned by bao_pty call setsid() so pgid == pid; verify before
      // signaling the process group so a non-leader PID never targets another
      // group.
      if (posixPgidOf(childPid) == childPid) {
        posixKillProcessGroup(childPid, ProcessSignal.sighup);
      }
      Process.killPid(childPid, ProcessSignal.sighup);
    }
    unawaited(
      stopProcessTree(
        childPid,
        creationTime: creationTime,
        exited: exited,
        timeout: const Duration(milliseconds: 1500),
      ),
    );
    return true;
  }

  static final Set<Pty> _live = {};

  static Future<Pty> start(PtyLaunch launch) async {
    await registry.reaped;
    final pty = await spawnPty(launch);
    trackManagedChildProcess(pty.pid);
    _live.add(pty);
    unawaited(registry.add(pty.pid));
    unawaited(
      pty.exitCode.then((_) {
        _live.remove(pty);
        unawaited(registry.remove(pty.pid));
      }),
    );
    return pty;
  }

  static TerminalOs get _os => Platform.isWindows
      ? TerminalOs.windows
      : Platform.isMacOS
      ? TerminalOs.macOS
      : TerminalOs.linux;

  static final _macOSLocales = _readMacOSLocales();

  static Future<List<String>> _readMacOSLocales() async {
    try {
      final result = await runCommandOnProcessIsolate('/usr/bin/locale', [
        '-a',
      ]);
      if (result.exitCode == 0) {
        final names = (result.stdout as String).split(RegExp(r'\s+'));
        if (names.any((name) => name.contains('UTF-8'))) return names;
      }
    } on ProcessException {
      // macOS ships this locale even if enumeration is unavailable.
    }
    return const ['en_US.UTF-8'];
  }

  static bool _exists(String path) =>
      File(path).existsSync() || windowsAppExecutionAliasExists(path);

  static List<String> _list(String directory) {
    try {
      return [
        for (final entity in Directory(directory).listSync())
          p.basename(entity.path),
      ];
    } on FileSystemException {
      return const [];
    }
  }

  /// Whether [shell] is started as a login shell known to read the login
  /// files. Other arguments, or a shell it does not know, are not guessed
  /// at.
  static bool _readsLoginFiles(TerminalShell shell) {
    if (!const {'bash', 'zsh', 'fish'}.contains(p.basename(shell.executable))) {
      return false;
    }
    final args = shell.arguments
        .where((arg) => arg != '-i' && arg != '--interactive')
        .toList();
    return args.length == 1 &&
        const {'-l', '--login', '-il', '-li'}.contains(args.single);
  }

  static Future<PtyLaunch> terminalLaunch(
    String root, {
    required int columns,
    required int rows,
    required bool shellIntegration,
    TerminalShell? shell,
    TerminalEnvironmentRequest? environment,
  }) async {
    final os = _os;
    final resolved = await ClaudeEnvironment.of();
    shell ??= defaultTerminalShell(os, resolved, exists: _exists, list: _list);
    // As VS Code, whose terminals inherit the environment it resolved from
    // the login shell; but that one is of when the app started, and a login
    // shell reads the files as they are now (one changed since, #226).
    final base = os != TerminalOs.windows && _readsLoginFiles(shell)
        ? Platform.environment
        : resolved;
    final launch = PtyLaunch(
      executable: shell.executable,
      arguments: shell.arguments,
      workingDirectory: root,
      // VS Code adds the terminal's variables to a strict environment
      // too (`addTerminalEnvironmentKeys`).
      environment: _finish(
        environment,
        terminalEnvironment(
          environment?.merge(base) ?? base,
          os: os,
          locale: Platform.localeName,
          availableLocales: os == TerminalOs.macOS ? await _macOSLocales : null,
        ),
      ),
      columns: columns,
      rows: rows,
    );
    return shellIntegration ? injectShellIntegration(launch, os: os) : launch;
  }

  static Map<String, String> _finish(
    TerminalEnvironmentRequest? request,
    Map<String, String> environment,
  ) => request?.finish(environment) ?? environment;

  static Future<TerminalProfiles> terminalProfiles({Object? configured}) async {
    final os = _os;
    final base = await ClaudeEnvironment.of();
    String? shells;
    if (os != TerminalOs.windows) {
      try {
        shells = await File('/etc/shells').readAsString();
      } on FileSystemException {
        shells = null;
      }
    }
    return (
      profiles: detectTerminalProfiles(
        os,
        base,
        exists: _exists,
        list: _list,
        etcShells: shells,
        configured: configured,
      ),
      systemShell: defaultTerminalShell(os, base, exists: _exists, list: _list),
    );
  }

  /// Hangs up every terminal this run started, and waits (up to [timeout]
  /// each) for its process to end: killed if it does not.
  static Future<void> stopAll({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    await Future.wait([
      for (final pty in [..._live]) _stop(pty, timeout),
    ]);
    // Their entries gone from the list before the app is.
    await registry.flush();
  }

  static Future<void> _stop(Pty pty, Duration timeout) async {
    pty.kill();
    try {
      await pty.exitCode.timeout(timeout);
    } on TimeoutException {
      pty.kill(PtySignal.kill);
      await pty.exitCode.timeout(timeout, onTimeout: () => 0);
    }
  }

  static Future<void> reapLeftovers() => registry.reaped;
}
