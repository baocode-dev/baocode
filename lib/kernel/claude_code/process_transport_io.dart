import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show Shell, newUuid;
import 'package:bao_remote/local.dart'
    show
        IsolateProcess,
        WindowsChildJob,
        isolateProcessJobTerminator,
        stopProcessTree,
        trackManagedChildProcess;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../bash_exe/bao_bash.dart';
import '../../models/launch_environment.dart';
import '../../network/network_proxy_io.dart';
import '../../network/tls.dart';
import '../../platform/app_paths.dart';
import '../../platform/data_dir.dart';
import '../../platform/child_process_registry.dart';
import '../../scheduler/builtin_scheduler.dart';
import 'claude_code_transport.dart';
import 'claude_environment.dart';
import 'claude_onboarding.dart';
import 'claude_settings_file.dart';
import 'local_claude_io.dart';

/// Claude Code as a child process, over its stdin and stdout.
class ProcessTransport
    implements ClaudeCodeTransport, ReportsPendingSessionId {
  ProcessTransport._(
    this._process, {
    this.executable,
    this.pendingSessionId,
  }) {
    _live.add(this);
    if (_process is! IsolateProcess) {
      _childJob = WindowsChildJob.attach(_process.pid);
      if (_childJob == null) {
        trackManagedChildProcess(_process.pid);
      }
    }
    unawaited(registry.add(_process.pid));
    _process.stdout
        .transform(_decoder)
        .transform(const LineSplitter())
        .listen(_line, onError: _undecodable, onDone: _stdoutDone);
    _process.stderr
        .transform(_decoder)
        .transform(const LineSplitter())
        .listen(_stderrLine, onError: _undecodable);
    unawaited(_process.exitCode.then(_exited));
  }

  /// What both streams are read with, and not strict about it: a line that
  /// is not UTF-8 takes the replacement character and goes on to [_line],
  /// which drops it as it would any other line that is not protocol. Strict,
  /// the decode error would reach the subscription instead and end the
  /// stream there — and what the CLI printed before it failed is exactly
  /// what says why (its own errors can carry the console's code page on
  /// Windows), so the session would end with nothing said of it.
  static const _decoder = Utf8Decoder(allowMalformed: true);

  /// A read error on either stream: kept as a stderr line, so that it is in
  /// the report when the process ends.
  void _undecodable(Object error) => _stderrLine('$error');

  /// A transport over [process], e.g. a stand-in process under test.
  @visibleForTesting
  factory ProcessTransport.forProcess(Process process) =>
      ProcessTransport._(process);

  /// Where the running processes are kept track of across runs.
  @visibleForTesting
  static ClaudeProcessRegistry registry = ClaudeProcessRegistry(
    file: File(DataDirectory.current.processRegistryFile('claude')),
  );

  /// The processes this run of the app started and that still run.
  static final Set<ProcessTransport> _live = {};

  /// Ends every Claude Code process this run started, and waits (up to
  /// [timeout] each) for them to go: done as the app quits, so a turn under
  /// way does not go on unseen, spending tokens, after the app is gone.
  static Future<void> stopAll({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    await Future.wait([
      for (final transport in [..._live]) transport._stop(timeout),
    ]);
    // Their entries gone from the list before the app is.
    await registry.flush();
  }

  /// Ends the processes an earlier run left behind; see
  /// [ClaudeProcessRegistry].
  static Future<void> reapLeftovers() => registry.reaped;

  Future<void> _stop(Duration timeout) async {
    await _closeTree(grace: timeout);
    if (_exitCode == null) {
      await stopProcessTree(
        _process.pid,
        exited: _process.exitCode.then<void>((_) {}),
        force: true,
        childJob: _childJob,
        terminateJob: isolateProcessJobTerminator(_process),
      );
    }
  }

  /// [launch] with what BaoCode Bash has told, when the CLI runs its
  /// commands in it ([baoBash]): ahead of the launch's own instructions,
  /// unless they are all its prompt.
  @visibleForTesting
  static ClaudeLaunch toldOfBash(
    ClaudeLaunch launch, {
    required bool baoBash,
  }) => !baoBash || launch.ownPrompt
      ? launch
      : launch.copyWith(
          instructions: [
            Shell.baoBashNote,
            if (launch.instructions case final own? when own.isNotEmpty) own,
          ].join('\n\n'),
        );

  static final Set<String> _onboarded = {};
  static final Map<String, Future<void>> _onboarding = {};

  /// Prepares Claude Code's onboarding flag once per resolved config location
  /// before starting the local CLI.
  static Future<void> ensureOnboarding(
    Map<String, String> environment, {
    Future<ClaudeOnboardingOutcome> Function({
      Map<String, String>? environment,
    })?
    prepare,
  }) {
    final key =
        '${AppPaths.home(environment)}\u0000'
        '${environment[ClaudeEnvironment.dataPathVariable] ?? ''}\u0000'
        '${environment['CLAUDE_CONFIG_DIR'] ?? ''}';
    if (_onboarded.contains(key)) return Future.value();
    return _onboarding.putIfAbsent(key, () async {
      try {
        final outcome = await (prepare ?? ensureClaudeOnboarding)(
          environment: environment,
        );
        if (outcome != ClaudeOnboardingOutcome.failed) {
          _onboarded.add(key);
        }
      } finally {
        _onboarding.remove(key);
      }
    });
  }

  @visibleForTesting
  static void resetOnboardingForTest() {
    _onboarded.clear();
    _onboarding.clear();
  }

  /// Pre-allocates a valid UUID for a brand-new local Claude Code CLI session
  /// when BaoCode's built-in scheduler is running so `--session-id` and
  /// `BAOCODE_SESSION_ID` are bound identically from Turn 1.
  @visibleForTesting
  static ({ClaudeLaunch launch, String? sessionId}) prepareScheduleLaunch(
    ClaudeLaunch launch, {
    bool? schedulerAvailable,
    String Function() generateUuid = newUuid,
  }) {
    final resumed = launch.resume?.trim();
    if (resumed != null && resumed.isNotEmpty) {
      return (launch: launch, sessionId: resumed);
    }
    final explicit = launch.sessionId?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return (launch: launch, sessionId: explicit);
    }
    final enabled = schedulerAvailable ?? BuiltinScheduler.isAvailable;
    if (!enabled) {
      return (launch: launch, sessionId: null);
    }
    final allocated = generateUuid();
    return (
      launch: launch.copyWith(sessionId: allocated),
      sessionId: allocated,
    );
  }

  static Future<ClaudeCodeTransport> start(ClaudeLaunch launch) async {
    // Left over from a run that ended without stopping them: gone first, so
    // two processes never go on with one session.
    await registry.reaped;
    final cli = await LocalClaude.locate();
    await ensureOnboarding(cli.environment);
    if (!Directory(launch.cwd).existsSync()) {
      throw ClaudeFolderGone(launch.cwd);
    }
    // A key goes in a file only the user reads, not the command line.
    final settingsFile = launch.hasSecrets
        ? await ClaudeSettingsFile.write(launch.settings)
        : null;
    // Its commands run in the shell Settings → General → Command Line
    // picks, where that is a bash (Windows), unless the user named one and
    // picked none; told what BaoCode Bash has when it is that.
    final bash = BaoBash.cliEnvironment({
      ...Platform.environment,
      ...cli.environment,
    });
    final told = toldOfBash(launch, baoBash: BaoBash.givesBaoBash(bash));
    // The prompt in a file too: a bot's, with its memory and its group
    // chats, can be longer than a command line Windows starts.
    final promptFile = told.systemPrompt.isEmpty
        ? null
        : await ClaudeSettingsFile.writePrompt(told.systemPrompt);
    final bundledDir = DataDirectory.current.existingBundledSkillsDir;
    final prepared = prepareScheduleLaunch(
      told.copyWith(
        settingsPath: settingsFile,
        promptPath: promptFile,
        extraSkillsDirectories: [...told.extraSkillsDirectories, ?bundledDir],
      ),
    );
    final started = prepared.launch;
    Future<void> deleteFiles() async {
      if (settingsFile != null) await ClaudeSettingsFile.delete(settingsFile);
      if (promptFile != null) await ClaudeSettingsFile.delete(promptFile);
    }

    // The proxy as it is now: Clash may have been turned on since.
    final proxy = await NetworkProxy.instance.environment();
    // The machine's own certificates, as the app's requests trust them:
    // Node bundles Mozilla's roots alone.
    final certificates = await nodeCertificatesEnvironment(cli.environment);
    final environment = <String, String>{
      if ((cli.environment['API_TIMEOUT_MS'] ?? '').isEmpty)
        'API_TIMEOUT_MS': '360000',
      ...cli.environment,
      ...proxy,
      ...certificates,
      ...bash,
      // A provider's session: none of the user's own model setup.
      if (launch.env != null)
        for (final name in ClaudeModelVariables.inherited) name: '',
      ...ClaudeLaunch.environmentFor(cli.environment),
      ...ClaudeEntrypoint.of(launch.env, cli.environment),
      ...ClaudeEnvironment.stateDirectory(cli.environment),
    };
    environment.addAll(
      BuiltinScheduler.environmentOverlay(
        baseEnvironment: environment,
        sessionId: prepared.sessionId,
      ),
    );
    try {
      final process = await IsolateProcess.start(
        cli.executable,
        started.arguments,
        workingDirectory: launch.cwd,
        environment: environment,
        // The login shell's environment is the whole of it; on Windows it
        // is the app's own, and the child needs the parent's beside it for
        // what `cmd.exe` itself runs on (COMSPEC, PATHEXT, …).
        includeParentEnvironment: Platform.isWindows,
        // An npm shim is a `.cmd`, which only the shell can run.
        runInShell: cli.throughShell,
      );
      // Read as it starts; gone with it.
      unawaited(process.exitCode.then((_) => deleteFiles()));
      final resumed = started.resume?.trim();
      final hasResume = resumed != null && resumed.isNotEmpty;
      return ProcessTransport._(
        process,
        executable: cli.executable,
        pendingSessionId: hasResume ? null : prepared.sessionId,
      );
    } on ProcessException catch (error) {
      await deleteFiles();
      // Which file: Windows' own words for it leave `%1` in its place.
      throw ClaudeUnavailable(
        'Claude Code could not start',
        detail: '${cli.executable}\n${error.message}',
      );
    }
  }

  /// See [LocalClaude.rejectTooOld].
  static Future<bool> rejectTooOld(String executable) =>
      LocalClaude.rejectTooOld(executable);

  /// [ClaudeEnvironment.essentialTrafficVariable], if the CLI runs with it
  /// set: it then sends no request for the plan usage.
  static Future<String?> usageOffBy() async {
    const setting = ClaudeEnvironment.essentialTrafficVariable;
    final value = (await ClaudeEnvironment.of())[setting];
    return value == null || value.isEmpty ? null : setting;
  }

  final Process _process;
  WindowsChildJob? _childJob;

  /// The CLI run, to name in a report of its failing.
  final String? executable;

  /// Pre-allocated session UUID for a brand-new launch when known (e.g. via
  /// [prepareScheduleLaunch]), before the CLI confirms it in `system/init`.
  @override
  final String? pendingSessionId;

  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();

  /// The last lines it printed on stderr, to say why it failed.
  final List<String> _stderr = [];
  static const _stderrLines = 30;

  int? _exitCode;
  bool _stdoutClosed = false;
  Future<void>? _closing;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) _messages.add(decoded);
    } on FormatException {
      // Not protocol (e.g. a warning printed to stdout): keep it for the
      // failure report.
      _stderrLine(line);
    }
  }

  void _stderrLine(String line) {
    _stderr.add(line);
    if (_stderr.length > _stderrLines) _stderr.removeAt(0);
  }

  void _stdoutDone() {
    _stdoutClosed = true;
    _finish();
  }

  void _exited(int code) {
    _exitCode = code;
    _live.remove(this);
    final childJob = _childJob;
    _childJob = null;
    childJob?.close();
    unawaited(registry.remove(_process.pid));
    _finish();
  }

  /// Ends the stream once both the output is read and the process gone,
  /// so its last messages come before the exit.
  void _finish() {
    final code = _exitCode;
    if (code == null || !_stdoutClosed || _messages.isClosed) return;
    _messages
      ..add(
        ClaudeExit.message(code, _stderr.join('\n'), executable: executable),
      )
      ..close();
  }

  @override
  void write(Map<String, Object?> message) {
    if (_exitCode != null) return;
    try {
      _process.stdin.writeln(jsonEncode(message));
    } on StateError {
      // Closed under us: the exit message follows.
    }
  }

  @override
  Future<void> get exited => _process.exitCode.then((_) {});

  @override
  void close() {
    if (_exitCode != null) return;
    unawaited(_closeTree(grace: const Duration(seconds: 1)));
  }

  /// Snapshots the descendant tree (MCP servers, sub-shells) before closing
  /// stdin, waits briefly for a polite exit, then terminates the entire tree
  /// and sweeps any verified surviving descendants on all platforms.
  Future<void> _closeTree({required Duration grace}) {
    if (_exitCode != null) return Future.value();
    return _closing ??= () async {
      final gracefulTimeout = grace < const Duration(seconds: 1)
          ? grace
          : const Duration(seconds: 1);
      final killTimeout = grace > gracefulTimeout
          ? grace - gracefulTimeout
          : grace;
      await stopProcessTree(
        _process.pid,
        exited: _process.exitCode.then<void>((_) {}),
        timeout: killTimeout,
        childJob: _childJob,
        terminateJob: isolateProcessJobTerminator(_process),
        gracefulClose: () => _process.stdin.close().catchError((Object _) {}),
        gracefulTimeout: gracefulTimeout,
      );
      final childJob = _childJob;
      _childJob = null;
      childJob?.close();
    }();
  }
}

/// The Claude Code processes the app has running (`claude-processes.json`);
/// see [ChildProcessRegistry]. Entries a run recorded without a command
/// line are ended only when they run Claude Code with stream-json.
class ClaudeProcessRegistry extends ChildProcessRegistry {
  ClaudeProcessRegistry({
    required super.file,
    super.ownPid,
    super.lookup,
    super.signal,
  }) : super(recognizes: _isClaude);

  static bool _isClaude(String command) =>
      command.contains('claude') && command.contains('stream-json');
}
