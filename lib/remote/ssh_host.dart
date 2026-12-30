import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../ide/file_service.dart';
import '../ide/git/git_repository.dart';
import '../ide/git/repository_scan.dart';
import '../ide/lsp/language_features.dart';
import '../ide/terminal/terminal_instance.dart';
import '../kernel/claude_code/claude_install_progress.dart';
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import 'project_host.dart';
import 'remote_binaries.dart';
import 'remote_location.dart';
import 'remote_lsp.dart';
import 'remote_services.dart';
import 'ssh_passwords.dart';

export '../kernel/claude_code/claude_install_progress.dart'
    show ClaudeInstallProgress;

/// Backwards-compatible aliases while callers migrate to [RemoteHost],
/// [RemoteHosts], and [RemoteHostState].
typedef SshHost = RemoteHost;
typedef SshHosts = RemoteHosts;
typedef SshHostState = RemoteHostState;

/// Where a host's connection is.
enum RemoteHostState {
  /// Not asked for yet, or closed.
  idle,
  connecting,
  connected,

  /// Lost, and being made again (see [RemoteHost.retryAt]): the session
  /// there kept meanwhile (what is asked waits), unless it is gone too.
  reconnecting,

  /// Could not be made: [RemoteHost.error] says why. Retried only when asked
  /// ([RemoteHost.reconnect]) where retrying alone would not help (a refused
  /// key or password, signing in cancelled, an unknown host key, an
  /// unsupported host): [RemoteHost.ready] throws that again meanwhile.
  failed,
}

/// Makes a connection to a host, saying how it goes.
typedef SshConnector = Future<SshConnection> Function(
  SshTarget target, {
  void Function(String message)? onProgress,
});

/// Opens what the `code` command was given in a terminal of [host]'s: its
/// folder there and its arguments, [client] its connection; says what went
/// wrong, for the command to print, or null.
typedef SshCodeHandler = Future<String?> Function(
  String host,
  RemoteClient client,
  String cwd,
  List<String> args,
);

/// A remote host reached over SSH, WSL, or a registered [RemoteHostConnector]
/// (such as a peer link), and its projects' services ([ProjectHost]).
/// The connection is made when first asked for, and shared by all that
/// host's projects. Lost, it is made again to the same session there
/// (see [RemoteTransportConnection]): what ran goes on. A session gone, a new
/// one is made (after 1, 2, 4… seconds, up to a minute), and [reconnected]
/// says so.
class RemoteHost extends ChangeNotifier implements ProjectHost {
  RemoteHost(
    this.host, {
    SshConnector? connect,
    this._connectWithMode,
    this._interactiveByDefault,
    RemoteHostConnector? connector,
    RemoteHostConnector? Function()? connectorFor,
    this.maxBackoff = _max,
    this.downAfter = _downAfter,
    this.onCode,
  }) : _connect = connect,
       _connector = connector,
       _connectorFor = connectorFor,
       assert(
         connect != null || connector != null || connectorFor != null,
         'RemoteHost requires either connect, connector, or connectorFor',
       );

  static const _max = Duration(minutes: 1);
  static const _downAfter = Duration(seconds: 10);

  /// As the user gave it (see [SshTarget]).
  final String host;

  @override
  String get name => host;

  /// The host's own: Windows' on a Windows host (as its hello says, once
  /// connected), POSIX otherwise. Where there is a path, how it is spelled
  /// says as much before then ([RemoteLocation.pathsFor]).
  @override
  p.Context get paths => hello?.platform.os == 'win' ? p.windows : p.posix;

  /// As its hello says, once connected.
  @override
  String? get home => switch (hello?.home) {
    final home? when home.isNotEmpty => home,
    _ => null,
  };

  @override
  String? get dataDir => switch (hello?.dataDir) {
    final dir? when dir.isNotEmpty => dir,
    _ => null,
  };

  @override
  String pathOf(String location) => RemoteLocation.pathOf(location);

  @override
  IdeFileService files(String root) => RemoteIdeFileService(this, root);

  @override
  IdeGitRepository git(String root) =>
      IdeGitRepository(remoteGitService(this, root));

  @override
  Future<List<String>> repositoriesIn(String root, IdeRepositoryScan scan) =>
      scanRepositories(
        root,
        scan,
        list: files(root).list,
        isRepositoryTop: (folder) =>
            remoteGitService(this, folder).isRepositoryTop(),
        submodulesOf: (folder) =>
            remoteGitService(this, folder).submodulePaths(),
        paths: RemoteLocation.pathsFor(root),
      );

  @override
  LanguageFeatures languages(String root) => RemoteLspManager(this, root);

  @override
  TerminalBackend terminals(TerminalBackend local) =>
      _terminals ??= remoteTerminalBackend(this);
  TerminalBackend? _terminals;
  final SshConnector? _connect;
  final RemoteHostConnector? _connector;
  final RemoteHostConnector? Function()? _connectorFor;
  RemoteHostConnector? get _activeConnector =>
      _connector ?? _connectorFor?.call();
  final Future<SshConnection> Function(
    SshTarget target, {
    void Function(String message)? onProgress,
    required bool interactive,
  })?
  _connectWithMode;
  final bool Function()? _interactiveByDefault;
  final Duration maxBackoff;

  /// How long a lost connection is tried again before it is [down].
  final Duration downAfter;

  /// Opens what the `code` command was given in a terminal of the host's
  /// (see [RemoteClient.onCode]), asking [client] of its paths.
  final SshCodeHandler? onCode;

  RemoteHostState get state => _state;
  RemoteHostState _state = RemoteHostState.idle;

  /// What connecting is at (`Installing the BaoCode server…`).
  String? get progress => _progress;
  String? _progress;

  /// Why the last attempt failed.
  Object? get error => _error;
  Object? _error;

  /// When the next attempt is, while [RemoteHostState.reconnecting].
  DateTime? get retryAt => _retryAt;
  DateTime? _retryAt;

  /// Whether the host is to be shown as not reachable:
  /// [RemoteHostState.failed], or [RemoteHostState.reconnecting] for longer
  /// than [downAfter] (what is asked of it meanwhile waits, and the user is
  /// to know). A connection lost a moment is still just being made again.
  bool get down =>
      _state == RemoteHostState.failed ||
      (_state == RemoteHostState.reconnecting && _losing && _downTimer == null);

  /// Running from when the connection was lost until [downAfter]; null
  /// once it has run (or while not reconnecting).
  Timer? _downTimer;
  bool _losing = false;

  RemoteTransportConnection? _connection;
  StreamSubscription<void>? _changes;
  Future<RemoteClient>? _connecting;
  Timer? _retry;
  int _failures = 0;
  bool _closed = false;

  /// Whether the last attempt failed so that trying again alone would not
  /// help: until [reconnect], not tried again (and the user not asked to
  /// sign in again by each part of a project restored).
  bool _permanent = false;
  final StreamController<RemoteClient> _reconnected =
      StreamController.broadcast();

  /// The session's client while there is one: connected, or being
  /// connected again to it (what is asked then waits).
  RemoteClient? get client => switch (_connection) {
    final connection? when !connection.client.peer.isClosed =>
      connection.client,
    _ => null,
  };

  /// What the server said of itself, once connected.
  RemoteHello? get hello => _connection?.hello;

  /// Claude Code being installed there (see installRemoteClaude): the bytes
  /// so far, of [ClaudeInstallProgress.size] once known; null when not.
  ClaudeInstallProgress? get installingClaude => _installingClaude;
  ClaudeInstallProgress? _installingClaude;
  set installingClaude(ClaudeInstallProgress? progress) {
    if (_installingClaude == progress) return;
    _installingClaude = progress;
    notifyListeners();
  }

  ({
    RemoteHostState state,
    bool down,
    RemoteClient? client,
    Object? error,
    String? progress,
    int? retrySecond,
  })
  _lastNotified = (
    state: RemoteHostState.idle,
    down: false,
    client: null,
    error: null,
    progress: null,
    retrySecond: null,
  );

  static int? _retrySecond(DateTime? at) =>
      at == null ? null : at.millisecondsSinceEpoch ~/ 1000;

  static Object? _errorKey(Object? error) => switch (error) {
    SshConnectException(:final failure, :final message, :final detail) => (
      failure,
      message,
      detail,
    ),
    _ => error,
  };

  void _notifyIfChanged() {
    final snapshot = (
      state: _state,
      down: down,
      client: client,
      error: _errorKey(_error),
      progress: _progress,
      retrySecond: _retrySecond(_retryAt),
    );
    if (_lastNotified == snapshot) return;
    _lastNotified = snapshot;
    notifyListeners();
  }

  /// Each connection made after a lost one: what ran over the old one
  /// (language servers, open files) is to be started or read again.
  Stream<RemoteClient> get reconnected => _reconnected.stream;

  /// The client, connecting if need be; throws what connecting failed with
  /// (again, without trying, after a failure trying would not help: see
  /// [RemoteHostState.failed]).
  Future<RemoteClient> get ready {
    if (_connection case final connection? when connection.stalled) {
      return Future.error(connection.lastError ?? StateError('$host: lost'));
    }
    if (client case final client?) return Future.value(client);
    if (_connecting case final connecting?) return connecting;
    if (_state == RemoteHostState.failed && _permanent) {
      return Future.error(_error ?? StateError('$host: not connected'));
    }
    return _connecting = _attempt();
  }

  /// Tries again now, a failed or lost connection.
  Future<RemoteClient> reconnect() {
    _retry?.cancel();
    _retry = null;
    _closed = false;
    _permanent = false;
    if (_connection case final connection?
        when !connection.client.peer.isClosed) {
      return connection.retryNow().then(
        (_) {
          if (identical(_connection, connection) && !_closed) {
            if (connection.takeReplacement() case final next?) {
              _adopt(next, wasLost: true);
              return next.client;
            }
          }
          return _connection?.client ?? connection.client;
        },
        onError: (Object error, StackTrace stack) {
          if (error is RpcClosed &&
              !_closed &&
              identical(_connection, connection)) {
            _retry?.cancel();
            _retry = null;
            if (_connecting case final connecting?) return connecting;
            return _connecting = _attempt(interactive: true);
          }
          Error.throwWithStackTrace(error, stack);
        },
      );
    }
    if (client case final client?) return Future.value(client);
    if (_connecting case final connecting?) return connecting;
    return _connecting = _attempt(interactive: true);
  }

  /// Attempts at a first connection, when the network is what failed it.
  static const _firstAttempts = 3;

  void _adopt(RemoteTransportConnection connection, {required bool wasLost}) {
    _connection = connection;
    if (onCode case final onCode?) {
      final client = connection.client;
      client.onCode = (cwd, args) => onCode(host, client, cwd, args);
    }
    _failures = 0;
    _permanent = false;
    _error = null;
    _progress = null;
    _retryAt = null;
    _set(RemoteHostState.connected);
    unawaited(_changes?.cancel());
    _changes = connection.changes.listen((_) => _linkChanged(connection));
    unawaited(connection.done.then((_) => _lost(connection)));
    if (wasLost) _reconnected.add(connection.client);
  }

  Future<RemoteClient> _attempt({bool? interactive}) async {
    final wasLost =
        _connection != null || _state == RemoteHostState.reconnecting;
    final allowInteractive =
        interactive ?? (!wasLost && (_interactiveByDefault?.call() ?? true));
    final connector = _activeConnector;
    _retryAt = null;
    _set(wasLost ? RemoteHostState.reconnecting : RemoteHostState.connecting);
    try {
      final connection = await _connectPatiently(
        wasLost,
        interactive: allowInteractive,
        connector: connector,
      );
      if (_closed) {
        unawaited(connection.close());
        throw const SshConnectException(SshFailure.server, 'Closed');
      }
      _adopt(connection, wasLost: wasLost);
      return connection.client;
    } on Object catch (error) {
      _error = error;
      _progress = null;
      _failures++;
      final permanent =
          (connector?.isPermanentFailure(error) ?? false) ||
          switch (error) {
            SshConnectException(:final failure, :final prompted) =>
              prompted ||
                  switch (failure) {
                    SshFailure.authentication ||
                    SshFailure.hostKey ||
                    SshFailure.hostKeyChanged ||
                    SshFailure.unsupported ||
                    SshFailure.noSsh ||
                    SshFailure.wsl => true,
                    _ => false,
                  },
            _ => false,
          };
      _permanent = permanent;
      if (wasLost && !permanent && !_closed) {
        _scheduleRetry();
      } else {
        _set(RemoteHostState.failed);
      }
      rethrow;
    } finally {
      _connecting = null;
    }
  }

  /// A first connection made again after a failure of the network's
  /// (a weak one's): up to [_firstAttempts], 1 and 2 seconds apart.
  Future<RemoteTransportConnection> _connectPatiently(
    bool wasLost, {
    required bool interactive,
    RemoteHostConnector? connector,
  }) async {
    for (var attempt = 1; ; attempt++) {
      try {
        void progress(String message) {
          _progress = message;
          _notifyIfChanged();
        }

        if (connector != null) {
          return await connector.connect(
            host,
            onProgress: progress,
            interactive: interactive,
          );
        }
        final target = SshTarget.parse(host);
        if (_connectWithMode case final connectWithMode?) {
          return await connectWithMode(
            target,
            onProgress: progress,
            interactive: interactive,
          );
        }
        return await _connect!(target, onProgress: progress);
      } on SshConnectException catch (error) {
        if (wasLost ||
            _closed ||
            attempt >= _firstAttempts ||
            error.failure != SshFailure.unreachable ||
            error.prompted) {
          rethrow;
        }
        _progress = null;
        _error = error;
        _notifyIfChanged();
        await Future<void>.delayed(Duration(seconds: attempt));
        if (_closed) rethrow;
      }
    }
  }

  /// The connection lost, made again, or stalled (see
  /// [RemoteTransportConnection.stalled]), its session kept all along.
  void _linkChanged(RemoteTransportConnection connection) {
    if (!identical(connection, _connection) ||
        _closed ||
        connection.client.peer.isClosed) {
      return;
    }
    if (connection.linked) {
      _error = null;
      _retryAt = null;
      _set(RemoteHostState.connected);
    } else if (connection.stalled) {
      _error = connection.lastError;
      _retryAt = null;
      _set(RemoteHostState.failed);
    } else {
      _error = connection.lastError ?? _error;
      _retryAt = connection.retryAt;
      _set(RemoteHostState.reconnecting);
    }
  }

  void _lost(RemoteTransportConnection connection) {
    if (!identical(connection, _connection)) {
      if (_closed) {
        if (connection.takeReplacement() case final next?) {
          unawaited(next.close());
        }
      }
      return;
    }
    if (_closed) {
      if (connection.takeReplacement() case final next?) {
        unawaited(next.close());
      }
      return;
    }
    if (connection.takeReplacement() case final next?) {
      _adopt(next, wasLost: true);
      return;
    }
    if (_connecting != null) return;
    _error = connection.log.isEmpty ? null : connection.log;
    _set(RemoteHostState.reconnecting);
    _scheduleRetry(immediately: true);
  }

  @visibleForTesting
  static Duration retryDelay(
    int failures,
    Duration maxBackoff, {
    bool immediately = false,
  }) {
    if (immediately || failures <= 0) return Duration.zero;
    final exp = failures - 1;
    if (exp >= 30) return maxBackoff;
    final candidate = Duration(seconds: 1 << exp);
    return candidate > maxBackoff ? maxBackoff : candidate;
  }

  void _scheduleRetry({bool immediately = false}) {
    final delay = retryDelay(_failures, maxBackoff, immediately: immediately);
    _retryAt = DateTime.now().add(delay);
    _set(RemoteHostState.reconnecting);
    _retry?.cancel();
    _retry = Timer(delay, () {
      _retry = null;
      if (_closed || client != null) return;
      unawaited(ready.then((_) {}, onError: (Object _) {}));
    });
  }

  void _set(RemoteHostState state) {
    if (state != _state) {
      appEvent(
        RemoteLocation.isPeer(host) ? 'peer' : 'ssh',
        '${SshLauncher.hostTag(host)} state ${_state.name} -> ${state.name}'
        '${state == RemoteHostState.failed ? ' (permanent=$_permanent)' : ''}',
      );
    }
    if (state == RemoteHostState.reconnecting) {
      if (!_losing) {
        _losing = true;
        _downTimer = Timer(downAfter, () {
          _downTimer = null;
          _notifyIfChanged();
        });
      }
    } else {
      _losing = false;
      _downTimer?.cancel();
      _downTimer = null;
    }
    _state = state;
    _notifyIfChanged();
  }

  /// Ends the server there (and all it runs) and the connection.
  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    _retry = null;
    final connection = _connection;
    _connection = null;
    unawaited(_changes?.cancel());
    _changes = null;
    _set(RemoteHostState.idle);
    await connection?.close();
  }

  @override
  void dispose() {
    unawaited(close());
    unawaited(_reconnected.close());
    super.dispose();
  }
}

/// The hosts of the open remote projects, one connection each. Supports
/// built-in SSH / WSL connections as well as pluggable [RemoteHostConnector]
/// backends (e.g. `peer:<peerId>`).
class RemoteHosts extends ChangeNotifier {
  RemoteHosts({
    SshConnector? connect,
    SshPasswords? passwords,
    List<RemoteHostConnector>? connectors,
    this.configFile,
    this.configIncludes,
    this.controlDir,
    this.downAfter = RemoteHost._downAfter,
  }) : _connectOverride = connect,
       passwords = passwords ?? SshPasswords() {
    if (connectors != null) _connectors.addAll(connectors);
    this.passwords.savedIdOf = _savedPasswordId;
  }

  /// The app's; replaced under test.
  static RemoteHosts instance = RemoteHosts();

  final SshConnector? _connectOverride;
  final List<RemoteHostConnector> _connectors = [];

  /// Registers a pluggable [RemoteHostConnector] (e.g. for `peer:<peerId>`
  /// hosts). Newly registered connectors take precedence over earlier ones
  /// and built-in SSH/WSL dialing.
  void registerConnector(RemoteHostConnector connector) {
    _connectors.remove(connector);
    _connectors.add(connector);
  }

  /// Removes a previously registered [connector].
  bool unregisterConnector(RemoteHostConnector connector) =>
      _connectors.remove(connector);

  /// Returns the registered connector handling [host], if any.
  RemoteHostConnector? connectorFor(String host) {
    for (var i = _connectors.length - 1; i >= 0; i--) {
      final connector = _connectors[i];
      if (connector.supports(host)) return connector;
    }
    return null;
  }

  /// Each host's [RemoteHost.downAfter].
  final Duration downAfter;

  /// Opens what the `code` command was given in the hosts' terminals (the
  /// app's windows do, see AppWindows.handleRemoteCode).
  SshCodeHandler? onCode;

  /// What `ssh` asks while signing in to the hosts.
  final SshPasswords passwords;
  final Map<String, RemoteHost> _hosts = {};

  /// Hosts that have asked for a non-keepable (one-time / OTP) prompt in this
  /// run. When their tunnel drops without jump-host multiplexing, automatic
  /// background redials defer straight to stalled instead of spawning a doomed
  /// `ssh` run that hammers the jump host with a rejected OTP attempt.
  final Set<String> _otpHosts = {};
  Future<SshLauncher>? _launcher;
  Future<SshLauncher>? _wslLauncher;

  /// The servers the user saved in the app (its form), by host: reached
  /// through the app's ssh config ([configFile]) rather than as typed.
  Map<String, SshServer> Function() savedServers = () => const {};

  /// The remote host currently shown in the active window (null when a local
  /// project or none is active). When set, automatic initial connections for
  /// other hosts run non-interactively so background projects never pop OTP
  /// dialogs at startup.
  String? Function()? activeHost;

  /// Where the ssh config of [savedServers] is written; the data folder's
  /// when not given.
  final String? configFile;
  String get _configFile =>
      configFile ?? p.join(DataDirectory.current.stateDir, 'ssh_config');

  /// The configs that ssh config includes after the servers: the user's
  /// `~/.ssh/config` and the system's when not given.
  final List<String>? configIncludes;

  /// Where OpenSSH ControlMaster sockets for jump hops live on POSIX (kept
  /// short so `sun_path` stays under macOS's 104-byte limit). Null uses
  /// `/tmp/baocode-ssh-<uid>` (or an isolated short folder when [configFile]
  /// is overridden under test).
  final String? controlDir;
  String? _resolvedControlDir;
  bool _ownsControlDir = false;
  static String? _cachedUid;
  static Future<String>? _uidFuture;

  static Future<String> _resolveUid() async {
    if (_cachedUid case final cached?) return cached;
    return _uidFuture ??= () async {
      try {
        final result = await runCommandOnProcessIsolate('id', ['-u']);
        final out = '${result.stdout}'.trim();
        if (result.exitCode == 0 && out.isNotEmpty) {
          return _cachedUid = out;
        }
      } on Object {
        // Fall through.
      }
      return _cachedUid = (Platform.environment['USER'] ?? 'user').replaceAll(
        RegExp(r'[^A-Za-z0-9_-]+'),
        '_',
      );
    }();
  }

  /// Prepares the short private directory for jump-host ControlMaster sockets
  /// on POSIX and returns its `ControlPath` template (`<dir>/%C`), or null on
  /// Windows or when no safe short folder can be made.
  Future<String?> _prepareControlPath() async {
    if (Platform.isWindows) return null;
    var dir = _resolvedControlDir;
    if (dir == null) {
      if (controlDir case final given?) {
        dir = given;
      } else if (configFile != null) {
        // Test isolation: short path under /tmp so macOS 104-byte sun_path
        // limit is never exceeded even when Directory.systemTemp is long.
        final nonce = math.Random.secure()
            .nextInt(0x7fffffff)
            .toRadixString(16)
            .padLeft(8, '0');
        dir = '/tmp/bc-$nonce';
        _ownsControlDir = true;
      } else {
        final uid = await _resolveUid();
        dir = '/tmp/baocode-ssh-$uid';
      }
      _resolvedControlDir ??= dir;
      dir = _resolvedControlDir!;
    }
    // `%C` expands to 40 hex chars and OpenSSH appends a ~17-byte suffix when
    // creating the socket, so leave headroom under macOS's 104-byte sun_path.
    if (dir.length > 40) return null;
    try {
      final folder = Directory(dir);
      await folder.create(recursive: true);
      await runCommandOnProcessIsolate('chmod', ['700', folder.path]);
      final mode = (await folder.stat()).modeString();
      if (mode != 'rwx------') return null;
      return '$dir/%C';
    } on Object {
      return null;
    }
  }

  /// Closes any active jump-host ControlMaster sockets we manage.
  Future<void> _closeControlSockets() async {
    final dir = _resolvedControlDir;
    if (dir == null || Platform.isWindows) return;
    final launcherFuture = _launcher;
    String? ssh;
    if (launcherFuture != null) {
      try {
        ssh = (await launcherFuture).ssh;
      } on Object {
        ssh = null;
      }
    }
    ssh ??= findSsh(Platform.environment);
    if (ssh != null) {
      await SshLauncher.closeControlSockets(ssh, dir);
    }
  }

  /// The keychain's name for the password [prompt] asks, where it is that
  /// of a saved server signed in with one: the host connected to, or the
  /// one it jumps through, by the `user@host` the prompt names (the host
  /// connected to when it names none: `Password:`).
  String? _savedPasswordId(SshPrompt prompt) {
    final servers = savedServers();
    final text = prompt.text.toLowerCase();
    if (!text.contains('password')) return null;
    final chain = <String>[];
    for (
      String? at = prompt.target.text;
      at != null && servers.containsKey(at) && !chain.contains(at);
      at = servers[at]!.jump
    ) {
      chain.add(at);
    }
    for (final host in chain) {
      final server = servers[host]!;
      if (server.auth != SshAuth.password) continue;
      final name = '@${server.hostName.toLowerCase()}';
      if (text.contains("$name's") || text.contains('$name)')) {
        return SshPasswords.serverId(host);
      }
    }
    final first = chain.isEmpty ? null : servers[chain.first];
    return first?.auth == SshAuth.password && !text.contains('@')
        ? SshPasswords.serverId(chain.first)
        : null;
  }

  /// [target] as `ssh` reaches it: a saved server by the app's ssh config
  /// (written now, all of them, for one to jump through another), or any ssh
  /// host wrapped through that config so `~/.ssh/config` jump hops also
  /// inherit keepalives (and ControlMaster multiplexing on POSIX) without
  /// overriding anything the user already configured.
  Future<SshTarget> _resolve(SshTarget target, String ssh) async {
    final servers = savedServers();
    final saved = servers.containsKey(target.text);
    final controlPath = await _prepareControlPath();
    final file = File(_configFile);
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(
        sshServersConfig(
          servers,
          ssh: ssh,
          configFile: file.path,
          windows: Platform.isWindows,
          controlPath: controlPath,
          includes:
              configIncludes ??
              [
                if (home != null) p.join(home, '.ssh', 'config'),
                if (Platform.isWindows)
                  p.join(
                    Platform.environment['ProgramData'] ?? r'C:\ProgramData',
                    'ssh',
                    'ssh_config',
                  )
                else
                  '/etc/ssh/ssh_config',
              ],
        ),
      );
    } on FileSystemException {
      if (!saved) return target;
      rethrow;
    }
    return SshTarget.configured(
      target.text,
      destination: saved ? sshServerAlias(target.text) : target.destination,
      port: saved ? null : target.port,
      configFile: file.path,
    );
  }

  /// Forgets the host key known for [host] (see
  /// [SshLauncher.forgetHostKey]), for the next connection to learn the
  /// one it has now.
  Future<void> forgetHostKey(String host) async {
    final SshLauncher launcher;
    try {
      launcher = await (_launcher ??= _makeLauncher());
    } on Object {
      _launcher = null;
      rethrow;
    }
    await launcher.forgetHostKey(
      await _resolve(SshTarget.parse(host), launcher.ssh),
    );
  }

  /// The host named [host] (connected when first asked for).
  RemoteHost operator [](String host) => _hosts.putIfAbsent(host, () {
    final made = RemoteHost(
      host,
      connect: _connectTo,
      connectWithMode: _connectToWithMode,
      connectorFor: () => connectorFor(host),
      interactiveByDefault: () {
        final active = activeHost;
        return active == null || active() == host;
      },
      downAfter: downAfter,
      onCode: (host, client, cwd, args) async {
        final open = onCode;
        return open == null
            ? 'BaoCode cannot open files from here.'
            : open(host, client, cwd, args);
      },
    )..addListener(notifyListeners);
    return made;
  });

  Iterable<RemoteHost> get hosts => _hosts.values;

  /// The hosts connected now.
  Iterable<RemoteHost> get connected =>
      _hosts.values.where((host) => host.state == RemoteHostState.connected);

  Future<SshConnection> _connectTo(
    SshTarget target, {
    void Function(String message)? onProgress,
  }) => _connectToWithMode(target, onProgress: onProgress, interactive: true);

  Future<SshConnection> _connectToWithMode(
    SshTarget target, {
    void Function(String message)? onProgress,
    required bool interactive,
  }) {
    if (_connectOverride case final connect?) {
      return connect(target, onProgress: onProgress);
    }
    if (RemoteLocation.isPeer(target.text)) {
      return Future.error(
        SshConnectException(
          SshFailure.unreachable,
          'No peer link connector registered for ${target.text}',
        ),
      );
    }
    // A WSL distribution: wsl.exe, no ssh, nothing to sign in to.
    if (target.wslDistro != null) {
      return (_wslLauncher ??= _makeWslLauncher()).then(
        (launcher) => launcher.connect(
          target,
          onProgress: onProgress,
          interactive: interactive,
        ),
        onError: (Object error, StackTrace stack) {
          _wslLauncher = null;
          Error.throwWithStackTrace(error, stack);
        },
      );
    }
    final launcher = _launcher ??= _makeLauncher();
    return launcher
        .then(
          (launcher) async => launcher.connect(
            await _resolve(target, launcher.ssh),
            onProgress: onProgress,
            interactive: interactive,
          ),
          onError: (Object error, StackTrace stack) {
            // Looked for again next time: it may be there by then.
            _launcher = null;
            Error.throwWithStackTrace(error, stack);
          },
        )
        .then(
          (connection) async {
            await passwords.signedIn(target.text);
            return connection;
          },
          onError: (Object error, StackTrace stack) async {
            await passwords.failed(
              target.text,
              error is SshConnectException && !error.needsInteraction
                  ? error.failure
                  : null,
            );
            Error.throwWithStackTrace(error, stack);
          },
        );
  }

  /// The app's build of the server; in development, one of the sources.
  static Future<RemoteServerBinaries> _serverBinaries() async {
    final binaries =
        bundledServerBinaries() ?? await SourceServerBinaries.find();
    if (binaries == null) {
      throw const SshConnectException(
        SshFailure.server,
        'This build of the app has no remote server '
        '(dart run tool/build_remote_server.dart makes one).',
      );
    }
    return binaries;
  }

  /// WSL distributions' launcher: `ssh` never run.
  Future<SshLauncher> _makeWslLauncher() async =>
      SshLauncher(ssh: 'ssh', binaries: await _serverBinaries());

  Future<SshLauncher> _makeLauncher() async {
    final bundled = p.join(
      p.dirname(Platform.resolvedExecutable),
      'openssh',
      'ssh.exe',
    );
    final ssh = await chooseSsh(Platform.environment, bundled: bundled);
    if (ssh == null) {
      throw const SshConnectException(
        SshFailure.noSsh,
        'No ssh here: install OpenSSH to open remote projects.',
      );
    }
    final source = ssh == bundled
        ? 'bundled'
        : ssh.toLowerCase().contains(r'\system32\openssh\') ||
              ssh.toLowerCase().contains(r'\sysnative\openssh\') ||
              ssh == '/usr/bin/ssh'
        ? 'system'
        : 'path';
    String version = 'unknown';
    try {
      final result = await runCommandOnProcessIsolate(ssh, const [
        '-V',
      ], timeout: const Duration(seconds: 3));
      final raw = '${result.stderr}${result.stdout}'.trim();
      if (raw.isNotEmpty) {
        version = raw.split(RegExp(r'[\r\n]+')).first.trim();
      }
    } on Object {
      // Ignore version probe errors.
    }
    appEvent('ssh', 'client (source=$source, version=$version)');
    return SshLauncher(
      ssh: ssh,
      binaries: await _serverBinaries(),
      prompter: _promptWithLog,
      onMuxError: _closeControlSockets,
      onRedialSignedIn: (target) => passwords.signedIn(target.text),
      onRedialFailed: (target, failure) =>
          passwords.failed(target.text, failure),
      requiresInteractiveAuth: (target) => _otpHosts.contains(target.text),
      log: (message) => appEvent('ssh', message),
    );
  }

  Future<String?> _promptWithLog(SshPrompt prompt) async {
    final keepable = SshPasswords.keepable(prompt);
    if (!keepable) _otpHosts.add(prompt.target.text);
    var expired = false;
    unawaited(prompt.expired?.whenComplete(() => expired = true));
    final started = Stopwatch()..start();
    final answer = await passwords.answer(prompt);
    final deferred = !prompt.interactive && answer == null && !expired;
    appEvent(
      'ssh',
      '${SshLauncher.hostTag(prompt.target.text)} prompt '
          '(keepable=$keepable, interactive=${prompt.interactive}, '
          'retry=${prompt.retry}, '
          'cancelled=${answer == null && !expired && !deferred}, '
          'deferred=$deferred, expired=$expired, '
          'wait=${started.elapsedMilliseconds}ms)',
    );
    return answer;
  }

  /// Ends every host's server and connection: for when the app quits.
  Future<void> closeAll() async {
    await Future.wait([for (final host in _hosts.values) host.close()]);
    await _closeControlSockets();
    if (_ownsControlDir && _resolvedControlDir != null) {
      try {
        await Directory(_resolvedControlDir!).delete(recursive: true);
      } on FileSystemException {
        // Gone already.
      }
      _resolvedControlDir = null;
      _ownsControlDir = false;
    }
  }
}
