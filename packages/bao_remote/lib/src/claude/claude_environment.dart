import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../platform/app_paths.dart';
import '../platform/process_isolate.dart' show IsolateProcess;
import '../platform/process_tree.dart';

/// The environment Claude Code runs in, as the user's shell has it: what
/// the CLI is found by, and where it keeps its state.
///
/// An app opened from the Finder gets a bare PATH, so the login shell is
/// asked once (the commands Claude runs need it too); the app's own
/// environment stands in when that fails, and is all there is on Windows,
/// whose window already carries the user's environment.
abstract final class ClaudeEnvironment {
  /// Names the directory Claude Code keeps its state in (`projects`,
  /// `file-history`, …), e.g. a build's own; the installed `~/.claude`
  /// when unset.
  static const dataPathVariable = 'BAOCODE_CLAUDE_DATA_PATH';

  /// Keeps Claude Code to essential traffic: no request for the plan
  /// usage either.
  static const essentialTrafficVariable =
      'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC';

  static Future<Map<String, String>>? _environment;
  static bool _pinned = false;

  /// The login shell's environment over the app's own.
  static Future<Map<String, String>> of() => _environment ??= _login();

  /// Re-reads the login shell's environment unless pinned by [use], so tools
  /// installed or PATH changes made after the server started are picked up.
  static Future<Map<String, String>> refresh() {
    if (_pinned) return of();
    _environment = null;
    return of();
  }

  /// Where Claude Code keeps its state: [dataPathVariable], else
  /// `CLAUDE_CONFIG_DIR`, else `<home>/.claude`.
  static Future<String> configDir() async {
    final environment = await of();
    for (final name in const [dataPathVariable, 'CLAUDE_CONFIG_DIR']) {
      if (environment[name] case final dir? when dir.isNotEmpty) return dir;
    }
    final home = AppPaths.home(environment);
    return home.isEmpty ? '' : p.join(home, '.claude');
  }

  /// The state directory for the CLI to run with, from [environment]:
  /// pointed at one, it keeps its sessions there; else where it would.
  static Map<String, String> stateDirectory(Map<String, String> environment) {
    final dir = environment[dataPathVariable];
    return dir == null || dir.isEmpty ? const {} : {'CLAUDE_CONFIG_DIR': dir};
  }

  /// Replaces the environment looked up, e.g. with one set up under test.
  /// Null asks the login shell again.
  static void use(Map<String, String>? environment) {
    _pinned = environment != null;
    _environment = environment == null ? null : Future.value(environment);
  }

  /// The shell asked instead of the user's `SHELL`, under test.
  @visibleForTesting
  static String? shellOverride;

  /// The login shell's environment; the app's own if that fails, and the
  /// app's own on Windows, which has no login shell to ask.
  ///
  /// Asked as a terminal window does, interactive too: what the user's rc
  /// file (`~/.zshrc`) puts on the PATH, nvm's Node or `~/.local/bin`, is
  /// where the `claude` they run is, and a login shell alone does not read
  /// it. Not interactive if that fails, e.g. an rc file that will not run
  /// without a terminal.
  static Future<Map<String, String>> _login() async {
    final fallback = Map<String, String>.of(Platform.environment);
    if (Platform.isWindows) return fallback;
    final shell =
        shellOverride ??
        Platform.environment['SHELL'] ??
        (Platform.isMacOS ? '/bin/zsh' : '/bin/sh');
    final environment =
        await _ask(shell, ['-i', '-l']) ?? await _ask(shell, ['-l']);
    return environment == null ? fallback : {...fallback, ...environment};
  }

  /// The environment [shell] started with [flags] has, or null if it
  /// fails to say.
  ///
  /// In a session of its own, as VS Code asks: an interactive shell takes
  /// the terminal it finds for its jobs, and the app's, when it runs in
  /// one, is not its to take. Between two markers, as an rc file may print
  /// before or after.
  static Future<Map<String, String>?> _ask(
    String shell,
    List<String> flags,
  ) async {
    const marker = '__BAOCODE_ENV__';
    Process? process;
    int? creationTime;
    try {
      process = await IsolateProcess.start(
        shell,
        [
          ...flags,
          '-c',
          'echo $marker; env -0 2>/dev/null || env; echo $marker',
        ],
        mode: ProcessStartMode.detachedWithStdio,
        attachChildJob: false,
      );
      if (Platform.isWindows) {
        creationTime = windowsProcessIdentity(process.pid)?.creationTime;
      }
      // Nothing to read: an rc file that asks something is told so at once.
      unawaited(process.stdin.close().catchError((_) {}));
      unawaited(process.stderr.drain<void>().catchError((_) {}));
      final printed = await _between(
        process.stdout,
        marker,
      ).timeout(const Duration(seconds: 8));
      if (printed == null) return null;
      final environment = _parse(printed);
      return environment.containsKey('PATH') ? environment : null;
    } on Object {
      if (process != null) {
        // Never pass `process.exitCode` for `ProcessStartMode.detachedWithStdio`:
        // it fails with UnsupportedError.
        unawaited(
          stopProcessTree(process.pid, creationTime: creationTime, force: true),
        );
      }
      return null;
    }
  }

  /// The variables `env` printed: NUL-separated with `-0`, as a value may
  /// hold newlines (a function bash exports, `BASH_FUNC_ml%%=() { …`, as
  /// environment modules do); one per line from an `env` without it
  /// (BusyBox's), where a line not starting `NAME=` goes on the value
  /// before it.
  static Map<String, String> _parse(String printed) {
    final environment = <String, String>{};
    if (printed.contains('\x00')) {
      final entries = printed.split('\x00')
        // After the last: the newline before the marker.
        ..removeLast();
      for (final (i, entry) in entries.indexed) {
        // Before the first: the newline after the marker.
        final variable = i == 0 && entry.startsWith('\n')
            ? entry.substring(1)
            : entry;
        final equals = variable.indexOf('=');
        if (equals > 0) {
          environment[variable.substring(0, equals)] = variable.substring(
            equals + 1,
          );
        }
      }
      return environment;
    }
    String? last;
    for (final line in const LineSplitter().convert(printed)) {
      if (RegExp(r'^[^\s=]+=').matchAsPrefix(line) case final name?) {
        last = line.substring(0, name.end - 1);
        environment[last] = line.substring(name.end);
      } else if (last != null) {
        environment[last] = '${environment[last]}\n$line';
      }
    }
    return environment;
  }

  /// What [output] prints between the first two [marker]s, read up to the
  /// second rather than to its end: what an rc file starts in the
  /// background may hold it open.
  static Future<String?> _between(
    Stream<List<int>> output,
    String marker,
  ) async {
    var printed = '';
    await for (final chunk in output.transform(
      const Utf8Decoder(allowMalformed: true),
    )) {
      printed += chunk;
      final start = printed.indexOf(marker);
      if (start < 0) continue;
      final end = printed.indexOf(marker, start + marker.length);
      if (end >= 0) return printed.substring(start + marker.length, end);
    }
    return null;
  }
}
