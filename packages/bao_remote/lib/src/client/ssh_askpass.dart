import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../platform/process_isolate.dart' show runCommandOnProcessIsolate;
import 'ssh_launcher.dart' show SshTarget;

/// What `ssh` asks while signing in to [target]: a password, a key's
/// passphrase, a code. [text] is its own prompt (`me@host's password: `);
/// [retry] when it asked the same just before in that `ssh`, the answer
/// given then refused.
class SshPrompt {
  const SshPrompt(
    this.target,
    this.text, {
    this.retry = false,
    this.expired,
    this.interactive = true,
  });

  final SshTarget target;
  final String text;
  final bool retry;

  /// Completes once the `ssh` run that asked this prompt has ended, so an
  /// open sign-in dialog can dismiss itself instead of staying on screen.
  final Future<void>? expired;

  /// Whether the caller may show a modal dialog to ask the user. False during
  /// background auto-reconnects (and background startup restores) so saved
  /// passwords still work silently while OTP / interactive sign-in prompts
  /// defer until the user clicks reconnect.
  final bool interactive;

  /// Whether `ssh` asks to accept a host key it does not know (`yes/no`):
  /// not a sign-in, and not left to the user here (see [SshLauncher]).
  bool get isHostKey =>
      text.contains('continue connecting') || text.contains('(yes/no');
}

/// Answers [prompt]; null when the user would not (cancelled).
typedef SshPrompter = Future<String?> Function(SshPrompt prompt);

/// Relays what `ssh` asks to [SshPrompter]s: `ssh` runs a script as its
/// `SSH_ASKPASS`, which leaves the prompt in a folder of the `ssh` run
/// and waits for the answer there. Files, in a folder only the user
/// reads, rather than a socket: the script needs nothing but `sh` (on
/// Windows, `cmd` and PowerShell).
class SshAskpass {
  SshAskpass({
    this.pollInterval = const Duration(milliseconds: 100),
    bool? windows,
    @visibleForTesting Future<Directory> Function()? createRoot,
  }) : windows = windows ?? Platform.isWindows,
       _createRoot =
           createRoot ??
           (() => Directory.systemTemp.createTemp('baocode-askpass-'));

  /// Whether the scripts are Windows' ([windowsScript]) rather than `sh`'s.
  final bool windows;

  final Duration pollInterval;
  final Future<Directory> Function() _createRoot;

  Future<Directory>? _root;
  int _runs = 0;

  /// The script `ssh` runs: the prompt to `prompt.<pid>` (by way of a
  /// temporary file, so that it is never read half written), then waits
  /// for `answer.<pid>`: `1` and the answer, or `0` for none (`ssh` then
  /// takes it as refused). Gives up after ten minutes, or once the run's
  /// folder is gone (its `ssh` ended).
  static const script = r'''#!/bin/sh
d="$BAOCODE_ASKPASS_DIR"
[ -d "$d" ] || exit 1
umask 077
printf '%s' "$1" > "$d/prompt.$$.tmp" && mv -f "$d/prompt.$$.tmp" "$d/prompt.$$" || exit 1
i=0
while [ ! -f "$d/answer.$$" ]; do
  i=$((i + 1))
  [ "$i" -gt 6000 ] && exit 1
  [ -d "$d" ] || exit 1
  sleep 0.1
done
a=$(cat "$d/answer.$$")
rm -f "$d/answer.$$"
case "$a" in
  1*) printf '%s\n' "${a#1}" ;;
  *) exit 1 ;;
esac
''';

  /// [script] on Windows: `ssh` runs `askpass.cmd`, which hands the prompt
  /// to [powershellScript] (no `sh` there). Windows PowerShell by its full
  /// path where it is there: a `powershell.exe` before it on the PATH may
  /// be an alias that no longer opens (6FMBDDY1).
  static const windowsScript =
      '@echo off\r\n'
      'set "ps=%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"\r\n'
      'if not exist "%ps%" set "ps=powershell.exe"\r\n'
      '"%ps%" -NoProfile -NonInteractive -ExecutionPolicy Bypass '
      '-File "%~dp0askpass.ps1" %*\r\n'
      'exit /b %ERRORLEVEL%\r\n';

  /// What [script] does, in PowerShell: the prompt is its arguments, the
  /// answer written to stdout as UTF-8.
  static const powershellScript = r'''
$d = $env:BAOCODE_ASKPASS_DIR
if (-not $d -or -not (Test-Path -LiteralPath $d -PathType Container)) { exit 1 }
$utf8 = New-Object System.Text.UTF8Encoding $false
$prompt = $args -join ' '
$file = Join-Path $d "prompt.$PID"
$answer = Join-Path $d "answer.$PID"
try {
  [IO.File]::WriteAllText("$file.tmp", $prompt, $utf8)
  [IO.File]::Move("$file.tmp", $file)
} catch { exit 1 }
$i = 0
while (-not (Test-Path -LiteralPath $answer)) {
  $i++
  if ($i -gt 6000) { exit 1 }
  if (-not (Test-Path -LiteralPath $d -PathType Container)) { exit 1 }
  Start-Sleep -Milliseconds 100
}
$a = [IO.File]::ReadAllText($answer, $utf8)
Remove-Item -LiteralPath $answer -Force
if (-not $a.StartsWith('1')) { exit 1 }
$bytes = $utf8.GetBytes($a.Substring(1) + "`n")
$out = [Console]::OpenStandardOutput()
$out.Write($bytes, 0, $bytes.Length)
$out.Flush()
exit 0
''';

  /// The script `ssh` is given, in [_ensureFolder].
  String get _scriptName => windows ? 'askpass.cmd' : 'askpass.sh';

  /// All helper script files that must exist inside the askpass root folder.
  List<String> get _scriptFiles =>
      windows ? const ['askpass.cmd', 'askpass.ps1'] : const ['askpass.sh'];

  Future<bool> _isRootIntact(Directory root) async {
    if (!await root.exists()) return false;
    for (final name in _scriptFiles) {
      if (!await File(p.join(root.path, name)).exists()) return false;
    }
    return true;
  }

  Future<Directory> _startCreateRoot() {
    late final Future<Directory> pending;
    pending =
        () async {
          final root = await _createRoot();
          final file = File(p.join(root.path, _scriptName));
          if (windows) {
            await file.writeAsString(windowsScript, flush: true);
            await File(p.join(root.path, 'askpass.ps1'))
                .writeAsString(powershellScript, flush: true);
          } else {
            await file.writeAsString(script, flush: true);
            if (!Platform.isWindows) {
              await runCommandOnProcessIsolate('chmod', [
                '700',
                root.path,
                file.path,
              ]);
            }
          }
          return root;
        }().catchError((Object error, StackTrace stack) {
          if (identical(_root, pending)) _root = null;
          Error.throwWithStackTrace(error, stack);
        });
    return pending;
  }

  /// The folder of the script and the runs' folders: made once, only the
  /// user's (`mkdtemp`; on Windows, the user's own temporary folder).
  /// Self-heals if the folder or its helper scripts were removed externally
  /// (e.g. by a `%TEMP%` cleaner) or if a previous initialization failed.
  Future<(Future<Directory>, Directory)> _ensureFolder() async {
    final existing = _root;
    if (existing != null) {
      try {
        final root = await existing;
        if (await _isRootIntact(root)) return (existing, root);
      } on Object {
        // Cached initialization failed; recreate below.
      }
      if (identical(_root, existing)) _root = null;
    }
    final pending = _root ??= _startCreateRoot();
    return (pending, await pending);
  }

  /// A run of `ssh` for [target], its prompts answered by [prompter]
  /// until it is [AskpassRun.close]d.
  Future<AskpassRun> start(
    SshTarget target,
    SshPrompter prompter, {
    bool interactive = true,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final (handle, root) = await _ensureFolder();
      final runDir = Directory(p.join(root.path, '${_runs++}'));
      try {
        final folder = await runDir.create(recursive: true);
        if (!await _isRootIntact(root)) {
          // Helper scripts disappeared concurrently while recreating the run
          // directory (e.g. external %TEMP% cleanup TOCTOU race).
          try {
            await folder.delete(recursive: true);
          } on FileSystemException {
            // Best-effort cleanup.
          }
          if (identical(_root, handle)) _root = null;
          if (attempt == 0) continue;
          throw FileSystemException(
            'SSH askpass helper missing after retry',
            p.join(root.path, _scriptName),
          );
        }
        return AskpassRun._(
          target,
          prompter,
          folder,
          p.join(root.path, _scriptName),
          pollInterval,
          interactive: interactive,
        );
      } on PathNotFoundException {
        if (identical(_root, handle)) _root = null;
        if (attempt == 1) rethrow;
      }
    }
    throw StateError('Unreachable');
  }
}

/// One `ssh` run's prompts, answered while it signs in.
class AskpassRun {
  AskpassRun._(
    this.target,
    this._prompter,
    this._folder,
    String script,
    Duration interval, {
    required this.interactive,
  }) : environment = {
         'SSH_ASKPASS': script,
         // Even with no display (OpenSSH 8.4 and later).
         'SSH_ASKPASS_REQUIRE': 'force',
         'BAOCODE_ASKPASS_DIR': _folder.path,
       } {
    _timer = Timer.periodic(interval, (_) => _poll());
  }

  final SshTarget target;
  final SshPrompter _prompter;
  final Directory _folder;

  /// Whether prompts in this run are allowed to show an interactive dialog.
  final bool interactive;

  /// For `ssh`'s environment.
  final Map<String, String> environment;

  late final Timer _timer;
  final Set<String> _answering = {};
  final Completer<void> _done = Completer<void>();
  String? _last;
  bool _closed = false;

  /// Whether a prompt went unanswered: the user cancelled, or [interactive]
  /// was false and the prompt required user input.
  bool get cancelled => _cancelled;
  bool _cancelled = false;

  /// Whether a silent ([interactive] == false) run hit a prompt requiring
  /// user input (such as a one-time code or unstored password).
  bool get needsInteraction => !interactive && _cancelled;

  /// Whether `ssh` asked a sign-in question (not a host key) during this run.
  bool get prompted => _prompted;
  bool _prompted = false;

  /// Whether a sign-in prompt is still waiting for an answer.
  bool get waiting => _answering.isNotEmpty;

  /// Told once, when the user cancels: `ssh` would take the cancel as a
  /// wrong answer and ask again, so its run is ended (see SshLauncher).
  void Function()? onCancelled;

  /// Whether the user is being asked, or answered in the last [within]:
  /// `ssh` is signing in, not stuck.
  bool busy(Duration within) =>
      _answering.isNotEmpty ||
      (_answered != null && DateTime.now().difference(_answered!) < within);
  DateTime? _answered;

  void _poll() {
    if (_closed) return;
    final List<FileSystemEntity> entries;
    try {
      entries = _folder.listSync();
    } on FileSystemException {
      return;
    }
    for (final entry in entries) {
      final name = p.basename(entry.path);
      final match = RegExp(r'^prompt\.(\d+)$').firstMatch(name);
      if (match == null || !_answering.add(name)) continue;
      unawaited(_answer(File(entry.path), match[1]!));
    }
  }

  Future<void> _answer(File prompt, String pid) async {
    String? answer;
    try {
      final text = await prompt.readAsString();
      await prompt.delete();
      final asked = SshPrompt(
        target,
        text,
        retry: text == _last,
        expired: _done.future,
        interactive: interactive,
      );
      _last = text;
      // Cancelled once, the user is not asked again in this run; a host
      // key is not accepted here: refused, as BatchMode would.
      if (_cancelled) {
        answer = null;
      } else if (asked.isHostKey) {
        answer = 'no';
      } else {
        _prompted = true;
        answer = await _prompter(asked);
      }
    } on Object {
      answer = null;
    } finally {
      _answering.remove(p.basename(prompt.path));
      _answered = DateTime.now();
    }
    final cancelling = answer == null && !_cancelled;
    if (answer == null) _cancelled = true;
    if (_closed) return;
    try {
      final file = File(p.join(_folder.path, 'answer.$pid'));
      final part = File('${file.path}.tmp');
      await part.writeAsString(answer == null ? '0' : '1$answer', flush: true);
      await part.rename(file.path);
    } on FileSystemException {
      // The run is gone.
    }
    // Once the script has its answer, so that it does not go on waiting.
    if (cancelling && !_closed) onCancelled?.call();
  }

  /// Stops answering, and removes what is left of the run.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_done.isCompleted) _done.complete();
    _timer.cancel();
    try {
      await _folder.delete(recursive: true);
    } on FileSystemException {
      // Gone already.
    }
  }
}
