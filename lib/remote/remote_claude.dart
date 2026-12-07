// Claude Code of remote projects: run on their host, by its server, as the
// user set it up there (`~/.claude` there, its login, its sessions). A
// session on a provider of the user's takes the provider's key in its flag
// settings, which the server writes to a file only the user reads (in
// memory where the host has a place for it) and deletes as the process
// ends: never in a command line, never left on its disk. The model proxy,
// on this machine, is reached through a port forwarded from the host.

import 'dart:async';
import 'dart:convert';

import 'package:bao_remote/claude.dart';
import 'package:bao_remote/client.dart';
import 'package:bao_remote/files.dart' show IdeFileNotFoundException;

import '../kernel/agent_kernel.dart';
import '../kernel/claude_code/claude_code_transport.dart';
import '../kernel/claude_code/claude_core_setting.dart';
import '../kernel/claude_code/claude_haiku.dart';
import '../kernel/claude_code/claude_storage_io.dart';
import '../kernel/antigravity/agy_transport.dart';
import '../kernel/claude_code/dart_core_transport.dart';
import '../kernel/claude_code/process_transport.dart';
import '../models/launch_environment.dart';
import '../models/model_providers.dart';
import 'remote_agy.dart';
import 'remote_claude_install.dart';
import 'remote_host_settings.dart';
import 'remote_location.dart';
import 'remote_proxy.dart';
import 'remote_skills.dart';
import 'ssh_host.dart';
import 'port_forwards.dart';

/// What the user is told to run on the host when Claude Code could not be
/// installed there for them, as its install guidance says.
const remoteClaudeInstallCommand =
    'curl -fsSL https://claude.ai/install.sh | bash';

/// Why a remote session without an upstream model cannot fall back to
/// BaoCode's own core on [host].
String remoteClaudeNoModel(String host) =>
    'No model to run on ${RemoteLocation.hostName(host)}: BaoCode\'s own core '
    'runs on the upstreams of Settings → Models. Add one there, or switch '
    'this server\'s core to the Claude Code CLI in Settings → SSH.';

/// Claude Code where [launch]'s project is: on its host for a remote one.
/// BaoCode's own core only on an upstream's model ([ClaudeLaunch.env]):
/// never on what the machine's Claude Code setup names; always on one
/// only it runs on ([ClaudeLaunch.builtinCore]).
Future<ClaudeCodeTransport> startClaude(ClaudeLaunch launch) async {
  final host = RemoteLocation.hostOf(launch.cwd);
  if (host == null) {
    if (launch.agy) return startAgy(launch);
    if (launch.builtinCore && launch.env != null) return startDartCore(launch);
    // On this machine: BaoCode's own core, unless the CLI is picked.
    return switch (ClaudeCore.current()) {
      ClaudeCore.builtin when launch.env == null => throw const ClaudeNoModel(
        ClaudeCore.noModel,
      ),
      ClaudeCore.builtin => startDartCore(launch),
      ClaudeCore.cli => startClaudeProcess(launch),
    };
  }
  return RemoteClaudeTransport.start(SshHosts.instance[host], launch);
}

/// A short account query uses the installed CLI of the selected project.
Future<ClaudeCodeTransport> startClaudeUsageProbe(ClaudeLaunch launch) async {
  final host = RemoteLocation.hostOf(launch.cwd);
  if (host == null) return startClaudeProcess(launch, install: false);
  final client = await SshHosts.instance[host].ready;
  final process = await client.startClaude(
    cwd: RemoteLocation.pathOf(launch.cwd),
    arguments: launch.arguments,
    environment: ClaudeLaunch.environment,
  );
  return RemoteClaudeTransport._(process);
}

/// What runs Claude Code on [host]: as its server saved in the app says,
/// else as kept for the host ([RemoteHostSettings.core], e.g. one of
/// `~/.ssh/config`), defaulting to [SshCore.auto] (the CLI where it has
/// one, else BaoCode's own core: the CLI never installed).
SshCore remoteCoreOf(String host) =>
    SshHosts.instance.savedServers()[host]?.core ??
    RemoteHostSettings.instance.core(host);

/// Starts Claude Code on [host] with [start], given the core to run
/// ([RemoteClient.startClaude]'s `core`: `builtin`, or null for the CLI; a
/// server of before runs the CLI), as [remoteCoreOf] says. [model]: whether
/// it runs on an upstream's model, which BaoCode's own core needs; without
/// one, the CLI where the host has it. Where the CLI is picked and the
/// host has none, it is installed there when [install], as VS Code's
/// extension sets itself up; automatic installs nothing: without the CLI
/// there nor an upstream, a model is asked for. [builtin]: BaoCode's own
/// core whatever is picked, on an upstream only it runs on.
Future<RemoteProcess> startRemoteCore(
  SshHost host, {
  required bool model,
  bool builtin = false,
  bool install = true,
  bool hasUpstreams = false,
  required Future<RemoteProcess> Function(String? core) start,
}) async {
  if (builtin && model) return start('builtin');
  Future<RemoteProcess> cli() async {
    try {
      return await start(null);
    } on ClaudeNotInstalled {
      if (!install) rethrow;
      await installRemoteClaude(host);
      return start(null);
    }
  }

  switch (remoteCoreOf(host.host)) {
    case SshCore.builtin:
      if (!model) throw ClaudeNoModel(remoteClaudeNoModel(host.host));
      return start('builtin');
    case SshCore.cli:
      return cli();
    case SshCore.auto:
      try {
        return await start(null);
      } on ClaudeNotInstalled {
        if (!model) {
          if (hasUpstreams) rethrow;
          throw ClaudeNoModel(remoteClaudeNoModel(host.host));
        }
        return start('builtin');
      }
  }
}

/// [executable] refused an option BaoCode starts it with, where [cwd]'s
/// project is: whether another, newer, may be started instead. On this
/// machine only: a remote host's is updated there.
Future<bool> rejectTooOldClaude(String cwd, String executable) async {
  if (RemoteLocation.hostOf(cwd) != null) return false;
  return rejectTooOldClaudeProcess(executable);
}

/// [session]'s conversation, read where it was kept.
Future<List<Map<String, Object?>>> readClaudeHistory(
  SessionRecord session,
) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host == null || path == null) return ClaudeStorage.read(session);
  final client = await SshHosts.instance[host].ready;
  return client.claudeHistory(path);
}

/// Some of [session]'s conversation, read where it was kept (see
/// ClaudeSessions.readPage): only that comes from a remote project's host.
Future<ClaudeHistoryPage> readClaudeHistoryPage(
  SessionRecord session, {
  required int turns,
  String? before,
  String? until,
}) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host == null || path == null) {
    return ClaudeStorage.readPage(
      session,
      turns: turns,
      before: before,
      until: until,
    );
  }
  final client = await SshHosts.instance[host].ready;
  return client.claudeHistoryPage(path, turns: turns, before: before);
}

/// Searches unloaded earlier turns of [session] before [before] using the
/// persisted turn index (local sessions).
Future<List<IndexedTurnHit>> searchClaudeEarlierHistory(
  SessionRecord session,
  String patternSource, {
  required bool caseSensitive,
  String? before,
}) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host != null || path == null) return const [];
  return ClaudeStorage.searchEarlier(
    session,
    patternSource,
    caseSensitive: caseSensitive,
    before: before,
  );
}

/// What the session [id], run in [cwd], kept of its goal, read where it
/// was kept (see ClaudeSessions.goal).
Future<List<Map<String, Object?>>> readClaudeGoal(String cwd, String id) async {
  final host = RemoteLocation.hostOf(cwd);
  if (host == null) return const ClaudeStorage().goal(id);
  final client = await SshHosts.instance[host].ready;
  return client.claudeGoal(id);
}

/// Copies the session [id], run in [cwd], into a new one, [into], where
/// it was kept (see ClaudeSessions.fork): its file there.
Future<String> forkClaudeSession(
  String cwd,
  String id,
  String into, {
  String? before,
  String? title,
}) async {
  final host = RemoteLocation.hostOf(cwd);
  if (host == null) {
    return const ClaudeStorage().fork(id, into, before: before, title: title);
  }
  final client = await SshHosts.instance[host].ready;
  final forked = await client.claudeFork(
    id,
    into,
    before: before,
    title: title,
  );
  ClaudeCatalog._hostOf[into] = host;
  return forked;
}

/// The setting that keeps Claude Code from asking for the plan usage, as
/// it runs where [cwd] is.
Future<String?> claudeUsageOffByAt(String? cwd) async {
  final host = cwd == null ? null : RemoteLocation.hostOf(cwd);
  if (host == null) return claudeUsageOffBy();
  try {
    final client = await SshHosts.instance[host].ready;
    return await client.claudeUsageOffBy();
  } on Object {
    return null;
  }
}

/// Claude Code's sessions: this machine's, and those of a remote project's
/// host, listed as that project's (their folders as locations).
class ClaudeCatalog implements SessionCatalog, MovesSessions, DeletesSessionIn {
  const ClaudeCatalog({this.local = const ClaudeStorage()});

  final ClaudeStorage local;

  /// This machine's alone: a remote project is not moved.
  @override
  Future<int> moveSessions(String from, String to) {
    if (RemoteLocation.isRemote(from) || RemoteLocation.isRemote(to)) {
      throw UnsupportedError('Sessions are only moved on this machine');
    }
    return local.moveSessions(from, to);
  }

  /// The host each remote session listed was found on, to delete it there.
  static final Map<String, String> _hostOf = {};

  @override
  Future<List<ProjectRecord>> projects() => local.projects();

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    final host = RemoteLocation.hostOf(cwd);
    if (host == null) return local.sessionsIn(cwd);
    final client = await SshHosts.instance[host].ready;
    final path = RemoteLocation.pathOf(cwd);
    final realFuture = _remoteRealPath(client, path);
    final projects = await client.claudeProjects();
    final sessions = ClaudeStorage.sessionsFor(
      projects,
      path: path,
      realPath: await realFuture,
      cwd: RemoteLocation.of(host, path),
      paths: RemoteLocation.pathsOf(cwd),
    );
    for (final session in sessions) {
      _hostOf[session.id] = host;
    }
    return sessions;
  }

  static Future<String?> _remoteRealPath(
    RemoteClient client,
    String path,
  ) async {
    try {
      return await client.realPath(path);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> delete(String id) => _delete(id, host: _hostOf[id]);

  @override
  Future<void> deleteIn(String id, String cwd) =>
      _delete(id, host: RemoteLocation.hostOf(cwd) ?? _hostOf[id]);

  Future<void> _delete(String id, {String? host}) async {
    if (host == null) return local.delete(id);
    final client = await SshHosts.instance[host].ready;
    await client.claudeDelete(id);
    _hostOf.remove(id);
  }
}

/// [env] as it is to be on [client]'s host: a model proxy of this machine
/// (`ANTHROPIC_BASE_URL` on the loopback) reached through a port of the
/// host forwarded here.
Future<Map<String, String>?> remoteModelEnvironment(
  RemoteClient client,
  Map<String, String>? env,
) async {
  final base = env?[ClaudeModelVariables.baseUrl];
  if (env == null || base == null) return env;
  final uri = Uri.tryParse(base);
  if (uri == null ||
      !const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
      !uri.hasPort) {
    return env;
  }
  final forwards = _forwards[client] ??= {};
  final forward = await (forwards[uri.port] ??= client.forward(uri.port));
  return {
    ...env,
    ClaudeModelVariables.baseUrl: uri
        .replace(host: '127.0.0.1', port: forward.remotePort)
        .toString(),
  };
}

/// The ports forwarded for each connection, one per port here.
final Expando<Map<int, Future<RemoteForward>>> _forwards = Expando();

/// The host's connection, or Claude Code unavailable saying why not.
Future<RemoteClient> _clientOf(SshHost host) async {
  try {
    return await host.ready;
  } on SshConnectException catch (error) {
    throw ClaudeUnavailable(
      'Could not connect to ${RemoteLocation.hostName(host.host)}: ${error.message}',
      detail: error.detail,
    );
  } on Object catch (error) {
    throw ClaudeUnavailable(
      'Could not connect to ${RemoteLocation.hostName(host.host)}',
      detail: '$error',
    );
  }
}

/// One question to Claude Haiku on [host] (see askClaudeHaiku): its flag
/// settings, with a provider's key, given to the server to write to a file
/// only the user reads there.
Future<String> askRemoteHaiku(
  SshHost host,
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  Map<String, String>? env,
}) async {
  final RemoteClient client;
  final RemoteProcess process;
  try {
    client = await host.ready;
    final remoteEnv = await remoteModelEnvironment(client, env);
    process = await startRemoteCore(
      host,
      model: remoteEnv != null,
      install: false,
      start: (core) => client.startClaude(
        cwd: client.hello?.home ?? '/',
        arguments: claudeHaikuArguments(system, model: model),
        settings: {
          'attribution': const {'commit': '', 'pr': ''},
          'env': ?remoteEnv,
        },
        cleared: [if (remoteEnv != null) ...ClaudeModelVariables.inherited],
        core: core,
      ),
    );
  } on Object catch (error) {
    throw ClaudeHaikuException(
      'Claude Code on ${RemoteLocation.hostName(host.host)}: $error',
    );
  }
  var cancelled = false;
  unawaited(
    cancel?.then((_) {
      cancelled = true;
      process.kill();
    }),
  );
  final stdout = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final stderr = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  process.write(utf8.encode(prompt));
  unawaited(process.closeStdin());
  final code = await process.exitCode.timeout(
    const Duration(minutes: 2),
    onTimeout: () {
      process.kill(force: true);
      throw const ClaudeHaikuException('Claude Code took too long to answer.');
    },
  );
  if (cancelled) throw const ClaudeHaikuCancelled();
  return claudeHaikuAnswer(await stdout, await stderr, code);
}

/// Claude Code on a remote host, over its server: the same lines as a
/// local process's ([ProcessTransport]).
class RemoteClaudeTransport implements ClaudeCodeTransport {
  RemoteClaudeTransport._(this._process) {
    _live.add(this);
    _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          _line,
          onError: (Object e) => _stderrLine('$e'),
          onDone: _stdoutDone,
        );
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_stderrLine, onError: (Object e) => _stderrLine('$e'));
    unawaited(_process.exitCode.then(_exited));
  }

  /// A transport over [process], e.g. a fake under test.
  factory RemoteClaudeTransport.forProcess(RemoteProcess process) =>
      RemoteClaudeTransport._(process);

  /// Those running, for the quit confirmation's count and to end them.
  static final Set<RemoteClaudeTransport> _live = {};

  static int get running => _live.length;

  /// Ends them all: for when the app quits.
  static Future<void> stopAll() async {
    final live = [..._live];
    for (final transport in live) {
      transport.close();
    }
    await Future.wait([
      for (final transport in live)
        transport.exited.timeout(
          const Duration(seconds: 3),
          onTimeout: () => transport._process.kill(force: true),
        ),
    ]);
  }

  static Future<ClaudeCodeTransport> start(
    SshHost host,
    ClaudeLaunch launch,
  ) async {
    final client = await _clientOf(host);
    final cwd = RemoteLocation.pathOf(launch.cwd);
    if (launch.agy) {
      final skillsRoot = await RemoteSkills.stageFor(client);
      final started = launch.copyWith(cwd: cwd, skillsDirectory: skillsRoot);
      Map<String, String> proxyEnv;
      try {
        proxyEnv = await remoteProxyEnvironment(client);
      } on Object {
        proxyEnv = const {};
      }
      final forwarded = await PortForwards.instance.remoteEnvironment(
        host.host,
      );
      final agyEnv = {...ClaudeLaunch.environment, ...proxyEnv, ...forwarded};
      try {
        final process = await client.startClaude(
          cwd: cwd,
          arguments: started.hasSecrets
              ? started.argumentsWithoutSettings
              : started.arguments,
          settings: started.hasSecrets ? started.settings : null,
          environment: agyEnv,
          core: 'agy',
        );
        return RemoteClaudeTransport._(process);
      } on AgyUnavailable catch (error) {
        final hostName = RemoteLocation.hostName(host.host);
        if (error.notInstalled) {
          RemoteAgySetups.instance.of(host.host).markNeedsInstall();
          throw ClaudeUnavailable(
            'Antigravity is not installed on $hostName',
            detail: 'Confirm installation in the card above the input box.',
          );
        }
        if (error.signIn) {
          RemoteAgySetups.instance.of(host.host).markNeedsSignIn();
          throw ClaudeUnavailable(
            'Sign in to Antigravity on $hostName',
            detail: 'Complete sign-in in the card above the input box.',
          );
        }
        throw ClaudeUnavailable(
          '${error.message} (on $hostName)',
          detail: error.detail,
        );
      } on IdeFileNotFoundException {
        throw ClaudeFolderGone(cwd);
      } on RpcClosed {
        throw ClaudeUnavailable(
          'The connection to ${RemoteLocation.hostName(host.host)} was lost',
        );
      }
    }
    final env = await remoteModelEnvironment(client, launch.env);
    final skillsRoot = await RemoteSkills.stageFor(client);
    final started = launch.copyWith(
      cwd: cwd,
      env: env,
      skillsDirectory: skillsRoot,
    );
    final forwarded = await PortForwards.instance.remoteEnvironment(host.host);
    try {
      final process = await startRemoteCore(
        host,
        model: env != null,
        builtin: launch.builtinCore,
        hasUpstreams: ModelProviders.current.enabled.isNotEmpty,
        start: (core) => client.startClaude(
          cwd: cwd,
          // A key in its flag settings: written to a file there instead.
          arguments: started.hasSecrets
              ? started.argumentsWithoutSettings
              : started.arguments,
          settings: started.hasSecrets ? started.settings : null,
          cleared: [if (env != null) ...ClaudeModelVariables.inherited],
          environment: {
            ...ClaudeLaunch.environment,
            ...ClaudeEntrypoint.of(env),
            ...forwarded,
          },
          core: core,
        ),
      );
      return RemoteClaudeTransport._(process);
    } on ClaudeDownloadFailed catch (error) {
      throw ClaudeUnavailable(
        'Claude Code could not be installed on '
        '${RemoteLocation.hostName(host.host)}',
        detail:
            '${error.message}${error.detail == null ? '' : ': ${error.detail}'}'
            '\n\nInstall it there, in a terminal of the project:\n'
            '$remoteClaudeInstallCommand',
      );
    } on ClaudeNoModel {
      // The app asks for a model to set up: not the host's to say.
      rethrow;
    } on ClaudeNotInstalled catch (error) {
      throw ClaudeUnavailable(
        'Claude Code is not installed on ${RemoteLocation.hostName(host.host)}',
        detail:
            '${error.detail ?? error.message}\n\nInstall it there, in a '
            'terminal of the project:\n$remoteClaudeInstallCommand\n\n'
            'Or switch this server\'s core to Claude Code CLI in '
            'Settings → SSH to have BaoCode install it automatically.',
      );
    } on ClaudeUnavailable catch (error) {
      throw ClaudeUnavailable(
        '${error.message} (on ${RemoteLocation.hostName(host.host)})',
        detail: error.detail,
      );
    } on IdeFileNotFoundException {
      throw ClaudeFolderGone(cwd);
    } on RpcClosed {
      throw ClaudeUnavailable(
        'The connection to ${RemoteLocation.hostName(host.host)} was lost',
      );
    }
  }

  final RemoteProcess _process;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final List<String> _stderr = [];
  int? _exitCode;
  bool _stdoutClosed = false;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) _messages.add(decoded);
    } on FormatException {
      _stderrLine(line);
    }
  }

  void _stderrLine(String line) {
    _stderr.add(line);
    if (_stderr.length > 30) _stderr.removeAt(0);
  }

  void _stdoutDone() {
    _stdoutClosed = true;
    _finish();
  }

  void _exited(int code) {
    _exitCode = code;
    _live.remove(this);
    if (code == RemoteProcess.lostExitCode) {
      _stderrLine('The connection to the remote host was lost.');
      _stdoutClosed = true;
    }
    _finish();
  }

  void _finish() {
    final code = _exitCode;
    if (code == null || !_stdoutClosed || _messages.isClosed) return;
    _messages
      ..add(ClaudeExit.message(code, _stderr.join('\n')))
      ..close();
  }

  @override
  void write(Map<String, Object?> message) {
    if (_exitCode != null) return;
    _process.write(utf8.encode('${jsonEncode(message)}\n'));
  }

  @override
  Future<void> get exited => _process.exitCode.then((_) {});

  @override
  void close() {
    if (_exitCode != null) return;
    unawaited(_process.closeStdin());
    _process.kill();
  }
}
