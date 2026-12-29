import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meta/meta.dart';

import '../platform/process_isolate.dart';
import '../protocol.dart';
import '../rpc/resumable_channel.dart';
import '../rpc/rpc_peer.dart';
import 'remote_client.dart';
import 'remote_transport.dart';
import 'ssh_askpass.dart';

export 'ssh_askpass.dart' show SshPrompt, SshPrompter;

/// A host to reach: an alias of `~/.ssh/config`, or `user@host`, with a
/// port after a colon (`dev:2222`, `me@10.0.0.2:2222`); or, on Windows, a
/// WSL distribution, `wsl+<its name>` (`wsl+Ubuntu`, as VS Code names
/// them), reached with `wsl.exe` rather than `ssh`.
class SshTarget {
  SshTarget._(
    this.text,
    this.destination,
    this.port, [
    this.options = const [],
  ]);

  /// [text] reached by [destination], a `Host` of [configFile] (a server
  /// the user saved in the app; see [sshServersConfig]).
  SshTarget.configured(
    String text, {
    required String destination,
    int? port,
    required String configFile,
  }) : this._(text.trim(), destination, port, ['-F', configFile]);

  factory SshTarget.parse(String text) {
    text = text.trim();
    final colon = text.lastIndexOf(':');
    if (colon > 0 && !text.contains(']')) {
      final port = int.tryParse(text.substring(colon + 1));
      if (port != null) {
        return SshTarget._(text, text.substring(0, colon), port);
      }
    }
    return SshTarget._(text, text, null);
  }

  /// As the user gave it: what names the host in the app.
  final String text;

  /// `ssh`'s destination.
  final String destination;
  final int? port;

  /// `ssh`'s options for it (`-F` and its config).
  final List<String> options;

  /// What names a WSL distribution's host: `wsl+` and the distribution.
  static const wslPrefix = 'wsl+';

  /// The host of WSL distribution [distro].
  static String wslHost(String distro) => '$wslPrefix$distro';

  /// What messages call it: a WSL distribution by its name, else [text].
  String get name => wslDistro ?? text;

  /// The WSL distribution [text] names; null for a host reached by `ssh`.
  String? get wslDistro {
    if (!text.startsWith(wslPrefix)) return null;
    final distro = text.substring(wslPrefix.length);
    return distro.isEmpty ? null : distro;
  }

  /// Whether [text] could name a host: no spaces, no option.
  static bool isValid(String text) {
    text = text.trim();
    return text.isNotEmpty &&
        !text.startsWith('-') &&
        !text.contains(RegExp(r'\s'));
  }

  List<String> get arguments => [
    ...options,
    if (port case final port?) ...['-p', '$port'],
    destination,
  ];

  @override
  bool operator ==(Object other) => other is SshTarget && other.text == text;

  @override
  int get hashCode => text.hashCode;

  @override
  String toString() => text;
}

/// Why connecting failed.
enum SshFailure {
  /// No `ssh` here.
  noSsh,

  /// The host would not have the key (or agent) offered, nor what was
  /// answered when asked (see [SshLauncher.prompter]), or that was
  /// cancelled.
  authentication,

  /// The host's key is unknown here, and not to be learned (the user's
  /// `StrictHostKeyChecking yes`).
  hostKey,

  /// The host's key is not the one known for it: the server was installed
  /// again, or someone is in between (see [SshLauncher.forgetHostKey]).
  hostKeyChanged,

  /// No such host, or it does not answer.
  unreachable,

  /// Not a Linux, macOS or Windows host on x64, arm64 or riscv64.
  unsupported,

  /// The server could not be put there, or did not start.
  server,

  /// WSL is not installed here, or could not start the distribution.
  wsl,
}

class SshConnectException implements Exception {
  const SshConnectException(
    this.failure,
    this.message, {
    this.detail,
    this.prompted = false,
    this.needsInteraction = false,
  });

  final SshFailure failure;
  final String message;

  /// What `ssh` or the server said.
  final String? detail;

  /// Whether `ssh` asked to sign in during this attempt (a password, a
  /// one-time code): retrying automatically would ask again.
  final bool prompted;

  /// Whether a silent (non-interactive) attempt stopped because `ssh` asked
  /// for user input (such as a one-time code or an unstored password), rather
  /// than because the host refused a cached credential.
  final bool needsInteraction;

  @override
  String toString() => detail == null ? message : '$message\n$detail';
}

/// The server builds the app carries, one per platform.
abstract interface class RemoteServerBinaries {
  /// Names the build: where it goes on the host
  /// (`~/.baocode-server/<version>/`), so that each build is put there once.
  String get version;

  /// The build for [platform] (`linux-x64`, `darwin-arm64`, …; see
  /// [SshLauncher.platform]); null for none.
  Future<List<int>?> read(String platform);
}

/// Optional capability for [RemoteServerBinaries] that already hold
/// gzip-compressed builds (e.g. downloaded `.gz` artifacts), so [SshLauncher]
/// can upload them directly without decompressing and re-compressing.
abstract interface class GzippedRemoteServerBinaries
    implements RemoteServerBinaries {
  /// The gzip-compressed build for [platform]; null for none (matching
  /// [read]).
  Future<List<int>?> readGzipped(String platform);
}

/// Download metadata for a gzip-compressed remote server build, allowing the
/// remote host to fetch the artifact directly and verify its SHA-256 digest
/// before falling back to a local upload.
class RemoteServerDownload {
  const RemoteServerDownload({
    required this.url,
    required this.size,
    required this.sha256,
  });

  final Uri url;
  final int size;

  /// Expected SHA-256 digest of the gzip-compressed archive (lowercase hex).
  final String sha256;
}

/// Optional capability for [RemoteServerBinaries] that can supply a direct
/// download URL and SHA-256 checksum for a platform's gzip-compressed build,
/// so [SshLauncher] can let the remote host download it directly before
/// falling back to uploading from the local machine.
abstract interface class DownloadableRemoteServerBinaries
    implements RemoteServerBinaries {
  /// Download metadata for [platform]'s gzip-compressed build; null when none
  /// is available for [platform].
  RemoteServerDownload? downloadFor(String platform);
}

/// Optional capability for [RemoteServerBinaries] that can report whether a
/// verified build for [platform] is already available locally without network
/// access, allowing [SshLauncher] to skip remote `curl`/`wget` probing.
abstract interface class CachedRemoteServerBinaries
    implements RemoteServerBinaries {
  /// Returns true when a verified build for [platform] is already cached
  /// locally and ready for immediate upload.
  Future<bool> hasCached(String platform);
}

/// Starts processes, as [Process.start] does: replaced under test.
typedef SshProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

/// A connection to a host's server: [client] over a session there that
/// outlives the `ssh` it runs over (see ServerSession). A connection lost
/// (cut, or silent: see [ResumableChannel]) is made again, again and again
/// while it cannot be, [linked] false meanwhile; what was asked waits for
/// it, and what runs there carries on. [done] once the session is gone.
class SshConnection implements RemoteTransportConnection {
  SshConnection._(this.target, this.client, _SessionKeeper keeper)
    : _keeper = keeper,
      _ended = keeper.close;

  /// A connection over [client] without `ssh` (one in memory, under test);
  /// [ended] completes once its other end is gone after a shutdown.
  SshConnection.over(this.target, this.client, {Future<void> Function()? ended})
    : _keeper = null,
      _ended = ended ?? (() async {});

  final SshTarget target;

  @override
  String get host => target.text;

  @override
  final RemoteClient client;
  final _SessionKeeper? _keeper;
  final Future<void> Function() _ended;

  @override
  RemoteHello get hello => client.hello!;

  /// Completes once the session is gone: its server ended, or no longer
  /// there when connected again.
  @override
  Future<void> get done => client.peer.done;

  /// Whether the connection is up.
  @override
  bool get linked => _keeper?.channel.linked ?? !client.peer.isClosed;

  /// Whether connecting again stopped, for what would fail again alone (a
  /// refused password, cancelled: see [lastError]) until [retryNow].
  @override
  bool get stalled => _keeper?.stalled ?? false;

  /// When the next attempt to connect again is, while not [linked].
  @override
  DateTime? get retryAt => _keeper?.retryAt;

  /// Why the last attempt to connect again failed.
  @override
  SshConnectException? get lastError => _keeper?.lastError;

  /// A fresh session opened over the same SSH connection when a reconnect
  /// found the old remote session gone (avoiding a second sign-in / OTP
  /// prompt). Available before [done] completes.
  SshConnection? get replacement => _keeper?.replacement;

  /// Takes ownership of [replacement] so [close] on this ended connection will
  /// not close the adopted replacement.
  @override
  SshConnection? takeReplacement() {
    final next = _keeper?.replacement;
    _keeper?.replacement = null;
    return next;
  }

  /// Each change of [linked], [stalled] and [retryAt].
  @override
  Stream<void> get changes => _keeper?.changes.stream ?? const Stream.empty();

  /// Connects again now, while not [linked]; completes once linked, or
  /// fails with why not (the session gone: [RpcClosed]).
  @override
  Future<void> retryNow() => _keeper?.retryNow() ?? Future.value();

  /// The last lines `ssh` and the server said on stderr.
  @override
  String get log => _keeper?.stderr.join('\n') ?? '';

  /// Active subscriber count on the underlying channel's `linkChanges`
  /// broadcast stream, for listener-leak regression tests.
  @visibleForTesting
  int get debugLinkListenerCount =>
      // ignore: invalid_use_of_visible_for_testing_member
      _keeper?.channel.debugLinkListenerCount ?? 0;

  /// Ends the server (and all it runs), then `ssh`.
  @override
  Future<void> close() async {
    _keeper?.closing = true;
    if (linked) {
      await client.shutdown();
    } else {
      // Not to be told: the session ends once its grace has.
      client.peer.close();
    }
    await _ended();
    final leftover = takeReplacement();
    if (leftover != null) await leftover.close();
  }
}

/// Keeps a session's link up: `ssh` running the bridge to it, run again
/// once lost (at once, then after 1, 2, 4… seconds up to [maxBackoff]).
class _SessionKeeper {
  _SessionKeeper(
    this._launcher,
    this.target,
    this._extra,
    this.id, {
    this.windows,
    this.tcp = false,
  }) {
    channel.linkChanges.listen((up) {
      if (up) {
        _linkedAt = DateTime.now();
        _failures = 0;
        lastError = null;
        retryAt = null;
      } else {
        _schedule();
      }
      _changed();
    });
    unawaited(
      channel.ended.then((why) {
        final cause = why == ChannelEnd.gone && _goneCause != null
            ? ', cause=$_goneCause'
            : '';
        _launcher._log(
          target,
          'session ended (session=$_shortId, reason=${why.name}$cause)',
        );
        _stop();
      }),
    );
  }

  final SshLauncher _launcher;
  final SshTarget target;
  final List<String> _extra;
  final String id;
  final bool tcp;
  String get _shortId => id.length > 8 ? id.substring(0, 8) : id;
  bool get _usesControlMaster => _extra.contains('ControlMaster=no');

  /// A Windows host's session: its daemon's port there and the token it
  /// asks first (see [SshLauncher.windowsSessionScript]), reached by
  /// `ssh -W` rather than a bridge (what a command there reads of its
  /// stdin is not to be relied on).
  final ({int port, String token})? windows;
  late final ResumableChannel channel = ResumableChannel(
    heartbeat: _launcher.heartbeat,
    idleHeartbeat: _launcher.idleHeartbeat,
    silence: _launcher.silence,
    onLinkDrop: (reason, silentFor, {required wasLive}) {
      if (closing || reason.startsWith('ended:') || reason == 'replaced') {
        return;
      }
      final upMs = _linkedAt == null
          ? null
          : DateTime.now().difference(_linkedAt!).inMilliseconds;
      final hint = SshLauncher.stderrHint(_linkStderr.join('\n'));
      _launcher._log(
        target,
        'link drop (session=$_shortId, wasLive=$wasLive, reason=$reason, '
        'heard=${silentFor.inMilliseconds}ms'
        '${upMs == null ? '' : ', up=${upMs}ms'}, hint=$hint)',
      );
      if (wasLive) _linkedAt = null;
    },
  );
  final StreamController<void> changes = StreamController.broadcast();

  /// The last lines `ssh` and the bridge said on stderr (for [SshConnection.log]).
  final List<String> stderr = [];

  /// Stderr lines belonging strictly to the currently attached SSH link, so
  /// diagnostic hints never leak across reconnects.
  List<String> _linkStderr = const [];

  Process? _process;
  int? _socksPort;
  ({int port, String token})? _tcpTarget;
  Socket? _tcpSocket;
  bool _tunnelAlive = false;
  Process? _dialProcess;
  AskpassRun? _dialAskpass;
  SshConnection? replacement;
  String? _goneCause;
  Timer? _retry;
  DateTime? _linkedAt;
  DateTime? retryAt;
  SshConnectException? lastError;
  bool stalled = false;
  bool closing = false;
  int _failures = 0;
  Future<void>? _dialing;

  Duration get maxBackoff => _launcher.maxBackoff;

  /// Starts `ssh` running the bridge, its stdin and stdout the channel's
  /// link: the process, what it says on stderr, and when the link is gone.
  Future<(Process, AskpassRun?, List<String>, Future<void>)> dial({
    required bool resume,
    bool interactive = true,
  }) async {
    final windows = this.windows;
    final (process, askpass) = windows == null
        ? await _launcher._startSsh(
            target,
            _launcher.sessionCommand(id, resume: resume),
            _extra,
            interactive: interactive,
          )
        : await _launcher._startSsh(target, null, [
            ..._extra,
            '-W',
            '127.0.0.1:${windows.port}',
          ], interactive: interactive);
    try {
      if (windows != null) {
        process.stdin.add(utf8.encode('${windows.token}\n'));
      }
      final said = <String>[];
      listenStderr(process, said);
      final gone = attachProcess(
        process,
        windows == null ? process.stdout : _windowsInput(process, said),
        askpass,
        said: said,
      );
      return (process, askpass, said, gone);
    } on Object {
      await askpass?.close();
      _launcher._killProcessTree(process);
      rethrow;
    }
  }

  /// Collects [process]'s stderr into [said] (this attempt) and [stderr]
  /// (the session's log). Returns a callback that redirects subsequent
  /// stderr lines to a replacement keeper when a session is reborn in place.
  void Function(_SessionKeeper) listenStderr(
    Process process,
    List<String> said, {
    Completer<void>? done,
  }) {
    var sink = this;
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            said.add(line);
            sink.stderr.add(line);
            if (sink.stderr.length > 50) sink.stderr.removeAt(0);
            if (said.length > 50) said.removeAt(0);
          },
          onError: (Object _) {
            if (done != null && !done.isCompleted) done.complete();
          },
          onDone: () {
            if (done != null && !done.isCompleted) done.complete();
          },
        );
    process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    return (next) {
      sink = next;
      for (final line in said) {
        next.stderr.add(line);
        if (next.stderr.length > 50) next.stderr.removeAt(0);
      }
    };
  }

  void _disposeTunnelProcess(Process? old) {
    if (old == null) return;
    _tunnelAlive = false;
    _socksPort = null;
    _launcher._killProcessTree(old);
  }

  /// Attaches an already-started [process] and its [input] stream (after any
  /// bootstrap header) to [channel].
  Future<void> attachProcess(
    Process process,
    Stream<List<int>> input,
    AskpassRun? askpass, {
    List<String>? said,
  }) {
    final previous = _process;
    if (previous != null && !identical(previous, process)) {
      _disposeTunnelProcess(previous);
    }
    _tcpSocket?.destroy();
    _tcpSocket = null;
    _socksPort = null;
    _tunnelAlive = false;
    _process = process;
    _linkStderr = said ?? const [];
    return channel.attach(
      ChannelLink(
        input: input,
        write: (bytes) => process.stdin.add(bytes),
        close: () => _launcher._killProcessTree(process),
        // Signing in: the user is being asked (or just answered).
        patient: () =>
            !channel.linked && (askpass?.busy(_launcher.silence) ?? false),
      ),
    );
  }

  /// Attaches a SOCKS5-forwarded TCP [socket] running through [tunnelProcess]
  /// (`ssh -D 127.0.0.1:[socksPort]`) to [channel]. Keeping [tunnelProcess]
  /// alive separately lets [_redial] reconnect the loopback socket without
  /// re-authenticating the jump host if only the inner TCP link drops.
  Future<void> attachTcpSocket(
    Process tunnelProcess,
    int socksPort,
    ({int port, String token}) tcpTarget,
    Socket socket,
    Stream<List<int>> input, {
    List<String>? said,
  }) {
    final previous = _process;
    if (previous != null && !identical(previous, tunnelProcess)) {
      _disposeTunnelProcess(previous);
    }
    if (!identical(_tcpSocket, socket)) {
      _tcpSocket?.destroy();
    }
    _process = tunnelProcess;
    _socksPort = socksPort;
    _tcpTarget = tcpTarget;
    _tcpSocket = socket;
    _linkStderr = said ?? const [];
    if (!identical(previous, tunnelProcess)) {
      _tunnelAlive = true;
      unawaited(
        tunnelProcess.exitCode.then((_) {
          if (identical(_process, tunnelProcess)) {
            _tunnelAlive = false;
            _tcpSocket?.destroy();
          }
        }),
      );
    }
    // Async socket write errors surface on `socket.done` (e.g. WSAECONNABORTED
    // when the local ssh -D tunnel drops); swallow them here as we do for
    // `process.stdin.done` so they do not become uncaught zone errors.
    socket.done.then<void>((_) {}, onError: (Object _) {});
    return channel.attach(
      ChannelLink(
        input: input,
        write: socket.add,
        close: () {
          if (identical(_tcpSocket, socket)) _tcpSocket = null;
          socket.destroy();
        },
      ),
    );
  }

  /// [process]'s stdout, `ssh -W`'s: where the daemon is gone (nothing
  /// listens on its port), what the bridge says then
  /// ([ResumableChannel.goneLine]). Windows' sshd says nothing of it: the
  /// forward closed before a byte came, and ssh ended as it does when
  /// all went well. A connection lost ends it otherwise (255).
  Stream<List<int>> _windowsInput(Process process, List<String> said) {
    var heard = false;
    final controller = StreamController<List<int>>();
    process.stdout.listen(
      (data) {
        heard = true;
        controller.add(data);
      },
      onError: controller.addError,
      onDone: () async {
        final code = await process.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        );
        if (!heard && (code == 0 || said.any(SshLauncher.isForwardRefused))) {
          controller.add(utf8.encode('${ResumableChannel.goneLine}\n'));
        }
        await controller.close();
      },
    );
    return controller.stream;
  }

  Future<void> retryNow() async {
    if (replacement != null) return;
    if (channel.isClosed) throw const RpcClosed();
    if (channel.linked) return;
    _failures = 0;
    stalled = false;
    _retry?.cancel();
    _retry = null;
    if (_dialing case final active?) {
      // Wait for an in-flight silent redial to finish; if it did not link,
      // immediately run an interactive redial below.
      await active;
      if (replacement != null) return;
      if (channel.isClosed) throw const RpcClosed();
      if (channel.linked) return;
      _failures = 0;
      stalled = false;
      _retry?.cancel();
      _retry = null;
    }
    await _dialAgain(interactive: true);
    if (replacement != null) return;
    if (channel.isClosed) throw const RpcClosed();
    if (!channel.linked) throw lastError ?? const RpcClosed();
  }

  /// Connects again, unless it is being already; tried again later (see
  /// [_schedule]) when it did not.
  Future<void> _dialAgain({bool interactive = false}) =>
      _dialing ??= _redial(interactive: interactive).whenComplete(() {
        _dialing = null;
        _schedule();
      });

  Future<void> _redial({required bool interactive}) async {
    if (closing || channel.isClosed || channel.linked) return;
    final started = Stopwatch()..start();
    _launcher._log(
      target,
      'redial start (session=$_shortId, attempt=${_failures + 1}, '
      'interactive=$interactive)',
    );
    retryAt = null;
    _changed();
    try {
      if (windows == null) {
        if (await _tryReuseTcpTunnel(started)) return;
        if (!interactive &&
            !_usesControlMaster &&
            (_launcher.requiresInteractiveAuth?.call(target) ?? false)) {
          _launcher._log(
            target,
            'redial deferred (session=$_shortId, reason=otp_host, '
            'elapsed=${started.elapsedMilliseconds}ms)',
          );
          _failed(
            const SshConnectException(
              SshFailure.authentication,
              SshLauncher.interactionRequiredMessage,
              prompted: true,
              needsInteraction: true,
            ),
          );
          return;
        }
        await _redialPosix(started, interactive: interactive);
        return;
      }
      if (!interactive &&
          !_usesControlMaster &&
          (_launcher.requiresInteractiveAuth?.call(target) ?? false)) {
        _launcher._log(
          target,
          'redial deferred (session=$_shortId, reason=otp_host, '
          'elapsed=${started.elapsedMilliseconds}ms)',
        );
        _failed(
          const SshConnectException(
            SshFailure.authentication,
            SshLauncher.interactionRequiredMessage,
            prompted: true,
            needsInteraction: true,
          ),
        );
        return;
      }
      await _redialWindows(started, interactive: interactive);
    } on Object catch (error, stack) {
      final dialAskpass = _dialAskpass;
      _dialAskpass = null;
      if (dialAskpass != null) {
        try {
          await dialAskpass.close();
        } on Object {
          // Best-effort cleanup.
        }
      }
      final dialProcess = _dialProcess;
      _dialProcess = null;
      if (dialProcess != null) _launcher._killProcessTree(dialProcess);
      if (closing || channel.isClosed) return;
      final connectError = error is SshConnectException
          ? error
          : SshConnectException(
              SshFailure.server,
              'The connection could not be made again.',
              detail: '$error',
            );
      try {
        await _launcher.onRedialFailed?.call(
          target,
          connectError.needsInteraction ? null : connectError.failure,
        );
      } on Object {
        // Keep _failed() guaranteed even if callback throws.
      }
      _failed(connectError);
      final frame = stack.toString().split('\n').first.trim();
      _launcher._log(
        target,
        'redial error (session=$_shortId, '
        'error=${_safeErrorSummary(error)}, '
        'failure=${connectError.failure.name}, '
        'attempt=$_failures, stalled=$stalled, '
        'elapsed=${started.elapsedMilliseconds}ms'
        '${frame.isEmpty ? '' : ', at=$frame'})',
      );
    }
  }

  static String _safeErrorSummary(Object error) => switch (error) {
    FileSystemException(:final osError) =>
      '${error.runtimeType}(osError=${osError?.errorCode ?? 'none'})',
    SocketException(:final osError) =>
      '${error.runtimeType}(osError=${osError?.errorCode ?? 'none'})',
    ProcessException(:final errorCode) =>
      '${error.runtimeType}(code=$errorCode)',
    SshConnectException(:final failure) =>
      'SshConnectException(${failure.name})',
    _ => '${error.runtimeType}',
  };

  /// If the existing `ssh -D` tunnel process is still alive, tries reconnecting
  /// to the remote loopback daemon through it before spawning a new `ssh`
  /// process (zero jump-host re-authentication / OTP prompts).
  Future<bool> _tryReuseTcpTunnel(Stopwatch started) async {
    final tunnel = _process;
    final socksPort = _socksPort;
    final tcpTarget = _tcpTarget;
    if (!tcp ||
        !_tunnelAlive ||
        tunnel == null ||
        socksPort == null ||
        tcpTarget == null) {
      return false;
    }
    try {
      final (:socket, :stream) = await SshLauncher.connectViaSocks5(
        socksPort,
        '127.0.0.1',
        tcpTarget.port,
        timeout: const Duration(seconds: 5),
        tunnelExited: tunnel.exitCode,
      );
      if (closing || channel.isClosed) {
        socket.destroy();
        return true;
      }
      socket.add(utf8.encode('${tcpTarget.token}\n'));
      final waiter = _LinkWaiter(channel);
      try {
        final gone = attachTcpSocket(
          tunnel,
          socksPort,
          tcpTarget,
          socket,
          stream,
          said: _linkStderr,
        );
        await waiter.waitWith(gone);
      } finally {
        waiter.dispose();
      }
      if (channel.linked) {
        _launcher._log(
          target,
          'redial ok (session=$_shortId, transport=socks5_reuse, '
          'prompted=false, elapsed=${started.elapsedMilliseconds}ms)',
        );
        return true;
      }
    } on Object {
      // Fall through to tear down the stale tunnel and open a fresh ssh run.
    }
    if (identical(_process, tunnel)) {
      _process = null;
      _disposeTunnelProcess(tunnel);
    }
    return false;
  }

  Future<void> _redialWindows(
    Stopwatch started, {
    required bool interactive,
  }) async {
    final waiter = _LinkWaiter(channel);
    final Process process;
    final AskpassRun? askpass;
    final List<String> said;
    final Future<void> gone;
    try {
      (process, askpass, said, gone) = await dial(
        resume: true,
        interactive: interactive,
      );
      _dialAskpass = askpass;
      await waiter.waitWith(gone);
    } on SshConnectException catch (error) {
      _launcher._log(
        target,
        'redial failed (session=$_shortId, failure=${error.failure.name}, '
        'prompted=${error.prompted}, elapsed=${started.elapsedMilliseconds}ms)',
      );
      await _launcher.onRedialFailed?.call(
        target,
        error.needsInteraction ? null : error.failure,
      );
      _failed(error);
      return;
    } finally {
      waiter.dispose();
    }
    final waiting = askpass?.waiting ?? false;
    final prompted = askpass?.prompted ?? false;
    final cancelled = askpass?.cancelled ?? false;
    final needsInteraction = askpass?.needsInteraction ?? false;
    _dialAskpass = null;
    await askpass?.close();
    if (channel.linked) {
      await _launcher.onRedialSignedIn?.call(target);
      _launcher._log(
        target,
        'redial ok (session=$_shortId, prompted=$prompted, '
        'elapsed=${started.elapsedMilliseconds}ms)',
      );
      return;
    }
    if (channel.isClosed || closing) return;
    await _finishFailedRedial(
      process,
      said,
      started: started,
      waiting: waiting,
      prompted: prompted,
      cancelled: cancelled,
      needsInteraction: needsInteraction,
    );
  }

  /// Reconnects to a POSIX host using [SshLauncher.resumeCommand], peeking at
  /// the bridge's first protocol line before sending anything on stdin:
  /// - `BAOCODE-TCP <port> <token>`: loopback TCP daemon is alive; connect
  ///   through `ssh -D` SOCKS5 (or send `fallback\n` to bridge over stdio).
  /// - `H<n>`: the old session is alive over stdio; hand off to [channel].
  /// - `BAOCODE-GONE` followed by `BAOCODE-REBORN <nextId>`: the old daemon is
  ///   gone and the same SSH command immediately started a fresh session, so we
  ///   initialize [replacement] over this already-authenticated SSH link with
  ///   zero extra sign-in / OTP prompts.
  Future<void> _redialPosix(
    Stopwatch started, {
    required bool interactive,
  }) async {
    final nextId = SshLauncher._nonce(16);
    final useTcp = tcp && _launcher.useDynamicForward;
    final socksPort = useTcp ? await SshLauncher._reserveLocalPort() : null;
    final dialExtra = socksPort == null
        ? _extra
        : ['-D', '127.0.0.1:$socksPort', ..._extra];
    final Process process;
    final AskpassRun? askpass;
    try {
      (process, askpass) = await _launcher._startSsh(
        target,
        _launcher.resumeCommand(id, nextId, tcp: useTcp),
        dialExtra,
        interactive: interactive,
      );
    } on SshConnectException catch (error) {
      _launcher._log(
        target,
        'redial failed (session=$_shortId, failure=${error.failure.name}, '
        'prompted=${error.prompted}, elapsed=${started.elapsedMilliseconds}ms)',
      );
      await _launcher.onRedialFailed?.call(
        target,
        error.needsInteraction ? null : error.failure,
      );
      _failed(error);
      return;
    }
    _dialProcess = process;
    _dialAskpass = askpass;
    final said = <String>[];
    final stderrDone = Completer<void>();
    final redirectStderr = listenStderr(process, said, done: stderrDone);
    final stream = _BootstrapStream(process.stdout);

    Future<void> cleanupDial({required bool kill}) async {
      _dialProcess = null;
      _dialAskpass = null;
      await askpass?.close();
      await stream.cancel();
      if (kill) _launcher._killProcessTree(process);
    }

    while (true) {
      final String? line;
      try {
        line = await _launcher._readLine(
          stream,
          askpass,
          wait: _launcher.silence,
        );
      } on TimeoutException {
        final waiting = askpass?.waiting ?? false;
        final prompted = askpass?.prompted ?? false;
        final cancelled = askpass?.cancelled ?? false;
        final needsInteraction = askpass?.needsInteraction ?? false;
        await cleanupDial(kill: true);
        if (channel.isClosed || closing) return;
        _launcher._log(
          target,
          'link drop (session=$_shortId, wasLive=false, reason=silence, '
          'heard=${started.elapsedMilliseconds}ms, '
          'hint=${SshLauncher.stderrHint(said.join('\n'))})',
        );
        await _finishFailedRedial(
          process,
          said,
          started: started,
          waiting: waiting,
          prompted: prompted,
          cancelled: cancelled,
          needsInteraction: needsInteraction,
          timedOut: true,
        );
        return;
      }

      if (closing || channel.isClosed) {
        await cleanupDial(kill: true);
        return;
      }

      if (line == null) {
        final waiting = askpass?.waiting ?? false;
        final prompted = askpass?.prompted ?? false;
        final cancelled = askpass?.cancelled ?? false;
        final needsInteraction = askpass?.needsInteraction ?? false;
        await cleanupDial(kill: false);
        if (channel.isClosed || closing) return;
        _launcher._log(
          target,
          'link drop (session=$_shortId, wasLive=false, reason=eof, '
          'heard=${started.elapsedMilliseconds}ms, '
          'hint=${SshLauncher.stderrHint(said.join('\n'))})',
        );
        await _finishFailedRedial(
          process,
          said,
          started: started,
          waiting: waiting,
          prompted: prompted,
          cancelled: cancelled,
          needsInteraction: needsInteraction,
        );
        return;
      }

      if (line == ResumableChannel.goneLine) {
        final prompted = askpass?.prompted ?? false;
        _dialAskpass = null;
        await askpass?.close();
        var timedOut = false;
        final rebornLine = await stream.nextLine().timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            timedOut = true;
            return null;
          },
        );
        if (closing || channel.isClosed) {
          await cleanupDial(kill: true);
          return;
        }
        if (rebornLine == 'BAOCODE-REBORN $nextId') {
          _dialProcess = null;
          final nextKeeper = _SessionKeeper(
            _launcher,
            target,
            _extra,
            nextId,
            tcp: useTcp,
          );
          redirectStderr(nextKeeper);
          final Future<void> nextGone;
          if (socksPort != null) {
            (gone: nextGone, transport: _) = await _launcher
                ._attachPosixTcpOrFallback(
                  nextKeeper,
                  process,
                  stream,
                  said,
                  socksPort: socksPort,
                );
          } else {
            stream.handoff();
            nextGone = nextKeeper.attachProcess(
              process,
              stream.rest,
              null,
              said: said,
            );
          }
          try {
            final nextConnection = await _launcher._initializeKeeper(
              nextKeeper,
              process,
              null,
              said,
              nextGone,
              prompted: prompted,
            );
            if (closing || channel.isClosed) {
              unawaited(nextConnection.close());
              return;
            }
            await _launcher.onRedialSignedIn?.call(target);
            replacement = nextConnection;
            _goneCause = SshLauncher.goneCause(said.join('\n'));
            _launcher._log(
              target,
              'session reborn (old=$_shortId, session=${nextKeeper._shortId}, '
              'cause=${_goneCause ?? 'unknown'}, '
              'prompted=$prompted, elapsed=${started.elapsedMilliseconds}ms)',
            );
            channel.markGone();
            return;
          } on SshConnectException catch (error) {
            await _launcher.onRedialFailed?.call(
              target,
              error.needsInteraction ? null : error.failure,
            );
            lastError = error;
            _goneCause = SshLauncher.goneCause(said.join('\n'));
            _launcher._log(
              target,
              'session reborn failed (old=$_shortId, '
              'session=${nextKeeper._shortId}, '
              'cause=${_goneCause ?? 'unknown'}, '
              'failure=${error.failure.name}, '
              'prompted=${error.prompted}, '
              'elapsed=${started.elapsedMilliseconds}ms)',
            );
            channel.markGone();
            return;
          }
        }
        var exited = false;
        if (!timedOut && rebornLine == null) {
          exited = await Future.wait([process.exitCode, stderrDone.future])
              .then((_) => true)
              .timeout(const Duration(seconds: 2), onTimeout: () => false);
        }
        await cleanupDial(kill: !exited);
        _goneCause = SshLauncher.goneCause(said.join('\n'));
        channel.markGone();
        return;
      }

      if (SshLauncher._parseTcpLine(line) case final tcpTarget?
          when socksPort != null) {
        final prompted = askpass?.prompted ?? false;
        final cancelled = askpass?.cancelled ?? false;
        final needsInteraction = askpass?.needsInteraction ?? false;
        _dialProcess = null;
        _dialAskpass = null;
        await askpass?.close();
        final waiter = _LinkWaiter(channel);
        final String transport;
        try {
          final (:gone, transport: resolvedTransport) = await _launcher
              ._connectTcpTargetOrFallback(
                this,
                process,
                stream,
                said,
                socksPort: socksPort,
                tcpTarget: tcpTarget,
              );
          transport = resolvedTransport;
          await waiter.waitWith(gone);
        } finally {
          waiter.dispose();
        }
        if (channel.linked) {
          await _launcher.onRedialSignedIn?.call(target);
          _launcher._log(
            target,
            'redial ok (session=$_shortId, transport=$transport, '
            'prompted=$prompted, elapsed=${started.elapsedMilliseconds}ms)',
          );
          return;
        }
        if (channel.isClosed || closing) return;
        await _finishFailedRedial(
          process,
          said,
          started: started,
          waiting: false,
          prompted: prompted,
          cancelled: cancelled,
          needsInteraction: needsInteraction,
        );
        return;
      }

      if (line.startsWith('H') && int.tryParse(line.substring(1)) != null) {
        final prompted = askpass?.prompted ?? false;
        final cancelled = askpass?.cancelled ?? false;
        final needsInteraction = askpass?.needsInteraction ?? false;
        _dialProcess = null;
        _dialAskpass = null;
        await askpass?.close();
        stream.unread(line);
        stream.handoff();
        final waiter = _LinkWaiter(channel);
        try {
          final gone = attachProcess(process, stream.rest, null, said: said);
          await waiter.waitWith(gone);
        } finally {
          waiter.dispose();
        }
        if (channel.linked) {
          await _launcher.onRedialSignedIn?.call(target);
          _launcher._log(
            target,
            'redial ok (session=$_shortId, transport=stdio, '
            'prompted=$prompted, elapsed=${started.elapsedMilliseconds}ms)',
          );
          return;
        }
        if (channel.isClosed || closing) return;
        await _finishFailedRedial(
          process,
          said,
          started: started,
          waiting: false,
          prompted: prompted,
          cancelled: cancelled,
          needsInteraction: needsInteraction,
        );
        return;
      }
      // Else what a shell's startup files said before the bridge started.
    }
  }

  Future<void> _finishFailedRedial(
    Process process,
    List<String> said, {
    required Stopwatch started,
    required bool waiting,
    required bool prompted,
    required bool cancelled,
    bool needsInteraction = false,
    bool timedOut = false,
  }) async {
    final code = await process.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        _launcher._killProcessTree(process);
        return -1;
      },
    );
    if (channel.isClosed || closing) return;
    final saidText = said.join('\n');
    final hint = SshLauncher.stderrHint(saidText);
    if (code == 255 && SshLauncher.isMuxFailure(saidText)) {
      _launcher._log(
        target,
        'mux cleanup triggered during redial (hint=$hint)',
      );
      await _launcher.onMuxError?.call();
    }
    final error = _launcher._failure(
      code,
      saidText,
      cancelled: cancelled,
      needsInteraction: needsInteraction,
      prompted: prompted,
      timedOut: timedOut,
      fallback: 'The connection could not be made again (exit $code).',
      wsl: target.wslDistro != null,
    );
    await _launcher.onRedialFailed?.call(
      target,
      error.needsInteraction ? null : error.failure,
    );
    _failed(error, waiting: waiting);
    _launcher._log(
      target,
      'redial failed (session=$_shortId, failure=${error.failure.name}, '
      'exit=$code, waiting=$waiting, prompted=$prompted, '
      'needsInteraction=$needsInteraction, stalled=$stalled, '
      'hint=$hint, elapsed=${started.elapsedMilliseconds}ms)',
    );
  }

  void _failed(SshConnectException error, {bool waiting = false}) {
    lastError = error;
    _failures++;
    stalled =
        waiting ||
        error.prompted ||
        _failures >= _launcher.maxAutoRedials ||
        switch (error.failure) {
          SshFailure.authentication ||
          SshFailure.hostKey ||
          SshFailure.hostKeyChanged ||
          SshFailure.noSsh => true,
          _ => false,
        };
    _changed();
  }

  /// The next attempt, unless one is being made (its end schedules the
  /// next if need be).
  void _schedule() {
    if (closing || stalled || channel.isClosed || channel.linked) return;
    if (_dialing != null) return;
    final delay = SshLauncher.retryDelay(_failures, maxBackoff);
    retryAt = DateTime.now().add(delay);
    _changed();
    _retry?.cancel();
    _retry = Timer(delay, () {
      _retry = null;
      unawaited(_dialAgain());
    });
  }

  void _changed() {
    if (!changes.isClosed) changes.add(null);
  }

  void _stop() {
    _retry?.cancel();
    _retry = null;
    retryAt = null;
    _changed();
  }

  Future<void> close() async {
    closing = true;
    _stop();
    await _dialAskpass?.close();
    _dialAskpass = null;
    final dialProcess = _dialProcess;
    _dialProcess = null;
    if (dialProcess != null) _launcher._killProcessTree(dialProcess);
    _tcpSocket?.destroy();
    _tcpSocket = null;
    _socksPort = null;
    _tunnelAlive = false;
    channel.close();
    final process = _process;
    _process = null;
    if (process != null) {
      // For `ssh -D` tunnels, closing stdin lets the remote idle session exit
      // cleanly; kill immediately if it does not exit right away.
      if (tcp) {
        try {
          await process.stdin.close().timeout(
            const Duration(milliseconds: 500),
          );
        } on Object {
          // Ignore already-closed stdin.
        }
        _launcher._killProcessTree(process);
      }
      await process.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          _launcher._killProcessTree(process);
          return -1;
        },
      );
    }
    await changes.close();
  }
}

/// Subscribes to [ResumableChannel.linkChanges] for a single redial attempt
/// and cancels the subscription unconditionally in [dispose] so failed dials
/// and `gone`-wins races never leak broadcast listeners.
class _LinkWaiter {
  _LinkWaiter(ResumableChannel channel) {
    if (channel.linked || channel.isClosed) {
      _done.complete();
      return;
    }
    _sub = channel.linkChanges.listen(
      (up) {
        if (up) _finish();
      },
      onError: (Object _) => _finish(),
      onDone: _finish,
    );
  }

  final Completer<void> _done = Completer<void>.sync();
  StreamSubscription<bool>? _sub;

  void _finish() {
    dispose();
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> waitWith(Future<void> gone) {
    if (_done.isCompleted) return _done.future;
    unawaited(gone.then((_) => _finish(), onError: (Object _) => _finish()));
    return _done.future;
  }

  void dispose() {
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
  }
}

/// Connects to hosts with the system's `ssh` (so that `~/.ssh/config`,
/// ProxyJump, the agent and known_hosts are the user's own): asks the host
/// what it is, puts the server there if this build of it is not yet (by
/// stdin, written to a temporary file and moved into place), then starts it
/// and talks to it over the connection. A host key not known yet is
/// learned, as one accepts it in a terminal the first time (unless the
/// user's config says otherwise); a changed one is refused.
class SshLauncher {
  SshLauncher({
    required this.ssh,
    required this.binaries,
    this.wsl = 'wsl.exe',
    SshProcessStarter? start,
    this.options = defaultOptions,
    this.prompter,
    SshAskpass? askpass,
    this.sessionGrace,
    this.maxBackoff = const Duration(seconds: 60),
    this.maxAutoRedials = 10,
    this.heartbeat = const Duration(seconds: 5),
    Duration? idleHeartbeat,
    this.silence = const Duration(seconds: 120),
    bool? useDynamicForward,
    this.allowLoopbackHttpDownload = false,
    this.offlineOnly = false,
    this.onMuxError,
    this.onRedialSignedIn,
    this.onRedialFailed,
    this.requiresInteractiveAuth,
    this.log,
  }) : _start = start ?? Process.start,
       _usesRealProcess = start == null,
       _askpass = askpass ?? SshAskpass(),
       idleHeartbeat =
           idleHeartbeat ??
           (heartbeat == const Duration(seconds: 5)
               ? const Duration(seconds: 30)
               : heartbeat),
       useDynamicForward =
           useDynamicForward ?? (Platform.isWindows && start == null);

  /// Computes exponential reconnect backoff without integer or Duration
  /// overflow and without truncating sub-second or fractional [maxBackoff].
  static Duration retryDelay(int failures, Duration maxBackoff) {
    if (failures <= 0) return Duration.zero;
    final exp = failures - 1;
    if (exp >= 30) return maxBackoff;
    final candidate = Duration(seconds: 1 << exp);
    return candidate > maxBackoff ? maxBackoff : candidate;
  }

  /// The `ssh` executable.
  final String ssh;

  /// The `wsl.exe` executable, for WSL distributions' hosts.
  final String wsl;
  final RemoteServerBinaries binaries;
  final SshProcessStarter _start;
  final bool _usesRealProcess;
  final List<String> options;

  /// Answers what `ssh` asks while signing in (a password, a key's
  /// passphrase); without one, or with an `ssh` older than OpenSSH 8.4 on
  /// Windows, nothing is asked and a host that wants a password refuses.
  /// Whether to accept a host key is not asked (see [connect]).
  final SshPrompter? prompter;
  final SshAskpass _askpass;

  /// How long the server's session waits for a lost connection to be made
  /// again, its own default ([ServerSession.defaultGrace]) when null.
  final Duration? sessionGrace;

  /// The longest wait between attempts to connect again.
  final Duration maxBackoff;

  /// Maximum consecutive automatic redial failures before stalling and waiting
  /// for the user to click Reconnect, preventing endless reconnect storms
  /// against jump hosts when a host is unreachable.
  final int maxAutoRedials;

  /// How often each side of a session says it is there, how often keepalive
  /// ACKs are sent while completely idle, and how long the app waits to hear
  /// from the host before taking the connection for lost (a network gone
  /// silent: see [ResumableChannel]).
  final Duration heartbeat;
  final Duration idleHeartbeat;
  final Duration silence;

  /// Whether POSIX hosts should be reached through an `ssh -D` SOCKS5 dynamic
  /// port forward to a remote loopback TCP daemon (matching VS Code Remote-SSH
  /// and avoiding Win32-OpenSSH `ProxyJump` stdio-pipe instability), with
  /// same-connection fallback to the stdio bridge if forwarding is refused.
  final bool useDynamicForward;

  /// Allows loopback `http://` URLs (`127.0.0.1`, `localhost`, `[::1]`) for
  /// direct server download during tests. Production defaults to HTTPS-only.
  @visibleForTesting
  final bool allowLoopbackHttpDownload;

  /// When true, skips remote `curl`/`wget` direct download probing and uploads
  /// the server binary directly from local binaries or cache (for air-gapped or
  /// intranet hosts).
  final bool offlineOnly;

  /// Hard upper bound (200 MB) for direct remote server downloads so a bad or
  /// compromised origin cannot fill the remote `$HOME` directory.
  static const int _maxDirectDownloadBytes = 200 * 1024 * 1024;

  /// Called when `ssh` fails with a ControlMaster / mux error so stale
  /// jump-host control sockets can be torn down before the next attempt.
  final Future<void> Function()? onMuxError;

  /// Called when an automatic or user-initiated redial signs in and resumes
  /// (or reborns) a session, so remembered passwords can be committed.
  final Future<void> Function(SshTarget target)? onRedialSignedIn;

  /// Called when a redial fails so rejected credentials can be forgotten
  /// instead of being replayed on the next retry. [failure] is null when a
  /// silent redial merely deferred for interactive input (`needsInteraction`).
  final Future<void> Function(SshTarget target, SshFailure? failure)?
  onRedialFailed;

  /// Returns true when [target] is known to require an interactive one-time
  /// code (OTP / 2FA) for new SSH connections. Without jump-host ControlMaster
  /// multiplexing, background auto-redials defer directly to stalled instead
  /// of spawning a doomed `ssh` run that hammers the jump host.
  final bool Function(SshTarget target)? requiresInteractiveAuth;

  /// Terminates [process] and, on Windows, its entire child process tree
  /// (including `ProxyJump` child `ssh.exe` and `askpass` helpers) so
  /// cancelled/deferred runs do not leave orphan jump-host processes retrying
  /// authentication in the background.
  void _killProcessTree(Process process) {
    if (_usesRealProcess && Platform.isWindows) {
      unawaited(
        runCommandOnProcessIsolate('taskkill', [
              '/PID',
              '${process.pid}',
              '/T',
              '/F',
            ], timeout: const Duration(seconds: 5))
            .catchError((Object _) => ProcessResult(process.pid, 1, '', ''))
            .whenComplete(() {
              try {
                process.kill();
              } on Object {
                // Already exited.
              }
            }),
      );
      return;
    }
    process.kill();
  }

  /// Privacy-safe diagnostic log sink (never receives hostnames, IPs,
  /// usernames, passwords, or prompt text).
  final void Function(String message)? log;

  /// Stable, privacy-safe tag identifying [host] in diagnostic logs.
  static String hostTag(String host) =>
      'h:${'${crypto.sha1.convert(utf8.encode(host.trim()))}'.substring(0, 8)}';

  void _log(SshTarget target, String message) =>
      log?.call('${hostTag(target.text)} $message');

  /// Privacy-safe daemon death cause emitted by `baocode-server --resume`
  /// when the previous session is gone (`overflow`, `grace_timeout`,
  /// `sigterm`, `uncaught`, `killed_while_unlinked`, `no_log`, etc.).
  static String? goneCause(String stderr) =>
      RegExp(r'baocode-server: session gone \(cause=([a-z0-9_]+)\)')
          .firstMatch(stderr)
          ?.group(1);

  /// Privacy-safe summary of `ssh` stderr for diagnostic logs.
  static String stderrHint(String stderr) {
    if (stderr.trim().isEmpty) return 'none';
    if (stderr.contains('mux_client') ||
        stderr.contains('ControlSocket') ||
        stderr.contains('ControlPath')) {
      return 'mux_failure';
    }
    if (stderr.contains('administratively prohibited')) {
      return 'admin_prohibited';
    }
    if (stderr.contains('Permission denied')) return 'permission_denied';
    if (stderr.contains('REMOTE HOST IDENTIFICATION HAS CHANGED') ||
        RegExp(r'Host key for \S+ has changed').hasMatch(stderr)) {
      return 'host_key_changed';
    }
    if (stderr.contains('Host key verification failed') ||
        stderr.contains('host key is known')) {
      return 'host_key_failed';
    }
    if (stderr.contains('not responding')) return 'keepalive_timeout';
    if (stderr.contains('Broken pipe')) return 'broken_pipe';
    if (stderr.contains('Connection reset')) return 'connection_reset';
    if (stderr.contains('Connection aborted') ||
        stderr.contains('Software caused connection abort')) {
      return 'connection_aborted';
    }
    if (stderr.contains('Connection closed by')) return 'connection_closed';
    if (stderr.contains('closed by remote host')) return 'closed_by_remote';
    if (stderr.contains('client_loop: send disconnect')) {
      return stderr.contains('Timeout')
          ? 'keepalive_timeout'
          : 'client_disconnect';
    }
    if (stderr.contains('timed out')) return 'timed_out';
    if (stderr.contains('Connection refused')) return 'connection_refused';
    if (stderr.contains('Could not resolve hostname')) return 'dns_failed';
    if (stderr.contains('No route to host')) return 'no_route';
    if (stderr.contains('Network is unreachable')) return 'network_unreachable';
    if (stderr.contains('kex_exchange_identification')) return 'kex_failed';
    if (stderr.contains('stdio forwarding failed') ||
        stderr.contains('open failed')) {
      return 'forward_failed';
    }
    return 'other';
  }

  /// Whether what `ssh` asks is answered (by [SshAskpass]'s script).
  bool get _prompts => prompter != null && (!_askpass.windows || _forced);

  /// On Windows, whether `ssh` takes `SSH_ASKPASS_REQUIRE=force` (OpenSSH
  /// 8.4 and later): one older reads a password from its console, which
  /// none would answer. Known once [_checkForced] is done.
  bool _forced = false;
  Future<void>? _checked;

  /// What `ssh -V` said, for an [SshFailure.authentication] too old to be
  /// asked.
  String? _version;

  Future<void> _checkForced() => _checked ??= () async {
    try {
      final result = await runCommandOnProcessIsolate(ssh, const [
        '-V',
      ], timeout: const Duration(seconds: 5));
      _version = '${result.stderr}${result.stdout}'.trim();
      _forced = takesForcedAskpass(_version!);
    } on Object {
      // No ssh: said when it is started.
    }
  }();

  /// Whether `ssh -V`'s [version] is OpenSSH 8.4 or later.
  static bool takesForcedAskpass(String version) {
    final match = RegExp(r'OpenSSH_(?:for_Windows_)?(\d+)\.(\d+)')
        .firstMatch(version);
    if (match == null) return false;
    final (major, minor) = (int.parse(match[1]!), int.parse(match[2]!));
    return major > 8 || (major == 8 && minor >= 4);
  }

  /// No prompts (a password fails instead), keepalives
  /// that notice a dead connection, and no escape character on the binary
  /// stream. With a [prompter], `BatchMode` is off for it to be asked.
  /// `ConnectTimeout` is added per-target by [connectionOptions] so it
  /// respects `~/.ssh/config` and is omitted when jumping through a proxy.
  static const defaultOptions = [
    '-T',
    '-o',
    'BatchMode=yes',
    '-o',
    'ServerAliveInterval=30',
    '-o',
    'ServerAliveCountMax=6',
    '-o',
    'TCPKeepAlive=no',
    '-e',
    'none',
  ];

  /// [SshConnectException.message] when the user cancelled signing in.
  static const cancelledMessage = 'Signing in was cancelled.';

  /// [SshConnectException.message] when a non-interactive (background) attempt
  /// needed a modal sign-in prompt (such as an OTP verification code) and
  /// deferred until the user explicitly reconnects.
  static const interactionRequiredMessage = 'Sign-in is required to reconnect.';

  /// Where the server's builds go on the host, from its home folder.
  static const serverRoot = '.baocode-server';

  String get _folder => '$serverRoot/${binaries.version}';

  /// The server's path on the host, from the home folder.
  String get serverPath => '$_folder/baocode-server';

  /// On a Windows host, from the user's folder.
  String get windowsServerPath =>
      '$serverRoot\\${binaries.version}\\baocode-server.exe';

  /// Where a Windows host's sessions keep their ports, from the user's
  /// folder.
  static const windowsRunFolder = '$serverRoot\\run';

  /// `ssh`'s arguments to run [command] on [target], with [extra] options
  /// (see [hostKeyOptions]).
  List<String> arguments(
    SshTarget target,
    String? command, {
    List<String> extra = const [],
  }) => [
    for (final option in options)
      option == 'BatchMode=yes' && _prompts ? 'BatchMode=no' : option,
    ...extra,
    ...target.arguments,
    ?command,
  ];

  /// `sftp`'s arguments to run [batch] (a file of its commands) on
  /// [target]: [options]' and [extra]'s `-o`s (sftp takes no `-T` nor
  /// `-e`), the target's own (`-F`), its port as `-P`. Ahead of `-b`,
  /// whose `BatchMode=yes` would otherwise come first and win.
  List<String> sftpArguments(
    SshTarget target,
    String batch, {
    List<String> extra = const [],
  }) {
    final all = [
      for (final option in options)
        option == 'BatchMode=yes' && _prompts ? 'BatchMode=no' : option,
      ...extra,
    ];
    return [
      for (var i = 0; i < all.length - 1; i++)
        if (all[i] == '-o') ...['-o', all[i + 1]],
      ...target.options,
      if (target.port case final port?) ...['-P', '$port'],
      '-b',
      batch,
      target.destination,
    ];
  }

  /// What `ssh -G` makes of [target]'s configuration: each keyword, in
  /// lowercase, and its value; empty when it would not say.
  Future<Map<String, String>> configOf(SshTarget target) async {
    if (target.wslDistro != null) return const {};
    final Process process;
    try {
      process = await _start(ssh, ['-G', ...target.arguments]);
    } on ProcessException {
      return const {};
    }
    unawaited(process.stdin.close().catchError((Object _) {}));
    final stdout = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    unawaited(process.stderr.drain<void>().catchError((Object _) {}));
    final code = await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    if (code != 0) return const {};
    final config = <String, String>{};
    for (final line in const LineSplitter().convert(await stdout)) {
      final space = line.indexOf(' ');
      if (space <= 0) continue;
      config.putIfAbsent(
        line.substring(0, space).toLowerCase(),
        () => line.substring(space + 1).trim(),
      );
    }
    return config;
  }

  /// The options [target] is reached with, its host key considered: one
  /// not known yet is learned (`StrictHostKeyChecking=accept-new`), unless
  /// the user's config says what to do with it; one changed is refused
  /// all the same. `ask`, ssh's default, would ask in a terminal there is
  /// none of here.
  Future<List<String>> hostKeyOptions(SshTarget target) async {
    // No key: WSL is this machine's.
    if (target.wslDistro != null) return const [];
    final strict = (await configOf(target))['stricthostkeychecking'];
    return strict == null || strict == 'ask'
        ? const ['-o', 'StrictHostKeyChecking=accept-new']
        : const [];
  }

  /// The per-target options for [target], from `ssh -G`:
  /// - `StrictHostKeyChecking=accept-new` unless the user's config says
  ///   what to do with unknown host keys (not `ask`);
  /// - `ConnectTimeout=20` for a direct host whose config sets none;
  ///   omitted when going through a `ProxyJump` or `ProxyCommand`, where
  ///   OpenSSH's `ConnectTimeout` also ticks while the jump host waits for
  ///   a password or one-time verification code;
  /// - `ControlMaster=no` and `ControlPath=none` on the outermost connection
  ///   when the resolved config enables `ControlMaster`, so the target itself
  ///   never attaches to a stale master on reconnect while jump hops still
  ///   multiplex over their own persistent control sockets.
  Future<List<String>> connectionOptions(SshTarget target) async {
    if (target.wslDistro != null) return const [];
    final config = await configOf(target);
    bool configured(String? value) =>
        value != null && value.isNotEmpty && value != 'none';
    final strict = config['stricthostkeychecking'];
    final proxied =
        configured(config['proxyjump']) || configured(config['proxycommand']);
    final hasTimeout =
        configured(config['connecttimeout']) ||
        options.any(
          (option) => option.toLowerCase().startsWith('connecttimeout='),
        );
    final controlMaster = config['controlmaster'];
    final hasControlMaster =
        !_askpass.windows &&
        configured(controlMaster) &&
        controlMaster != 'false' &&
        controlMaster != 'no';
    final proxyKind = configured(config['proxyjump'])
        ? 'jump'
        : configured(config['proxycommand'])
        ? 'command'
        : 'none';
    _log(
      target,
      'options (proxy=$proxyKind, mux=${hasControlMaster ? 'on' : 'off'}, '
      'strict=${strict ?? 'default'}, timeout=${config['connecttimeout'] ?? 'none'})',
    );
    return [
      if (strict == null || strict == 'ask') ...[
        '-o',
        'StrictHostKeyChecking=accept-new',
      ],
      if (!proxied && !hasTimeout) ...['-o', 'ConnectTimeout=20'],
      if (hasControlMaster) ...[
        '-o',
        'ControlMaster=no',
        '-o',
        'ControlPath=none',
      ],
    ];
  }

  /// Whether [stderr] points to a broken or refused SSH ControlMaster socket
  /// (as opposed to the destination port itself being unreachable).
  static bool isMuxFailure(String stderr) =>
      stderr.contains('mux_client') ||
      stderr.contains('ControlSocket') ||
      stderr.contains('ControlPath') ||
      stderr.contains('administratively prohibited');

  /// Asks every OpenSSH ControlMaster socket in [controlDir] to exit and
  /// removes any stale socket left behind.
  static Future<void> closeControlSockets(String ssh, String controlDir) async {
    final dir = Directory(controlDir);
    if (!dir.existsSync()) return;
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync();
    } on FileSystemException {
      return;
    }
    for (final entry in entries) {
      try {
        await runCommandOnProcessIsolate(ssh, [
          '-O',
          'exit',
          '-S',
          entry.path,
          '_',
        ], timeout: const Duration(seconds: 2));
      } on Object {
        // Already gone.
      }
      try {
        if (entry.existsSync()) entry.deleteSync();
      } on FileSystemException {
        // Removed by the master as it exited.
      }
    }
  }

  /// Forgets the key known for [target]'s host, in the user's known_hosts
  /// files (`ssh-keygen -R`), for the next connection to learn the one it
  /// has now: after the server was installed again
  /// ([SshFailure.hostKeyChanged]).
  Future<void> forgetHostKey(SshTarget target) async {
    final config = await configOf(target);
    final host = config['hostkeyalias'] ?? config['hostname'];
    if (host == null) {
      throw SshConnectException(
        SshFailure.server,
        'ssh did not say which host ${target.text} is',
      );
    }
    final port = config['port'];
    final name = port == null || port == '22' ? host : '[$host]:$port';
    final keygen = _beside(ssh, 'ssh-keygen');
    for (final file in knownHostsFiles(config['userknownhostsfile'] ?? '')) {
      final Process process;
      try {
        process = await _start(keygen, ['-R', name, '-f', file]);
      } on ProcessException catch (error) {
        throw SshConnectException(
          SshFailure.noSsh,
          'ssh-keygen could not be started',
          detail: error.message,
        );
      }
      unawaited(process.stdin.close().catchError((Object _) {}));
      unawaited(process.stdout.drain<void>().catchError((Object _) {}));
      final stderr = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      // 0, or 1 when the file had no key for it.
      if (await process.exitCode > 1) {
        throw SshConnectException(
          SshFailure.server,
          'The old host key could not be removed from $file',
          detail: _tail(await stderr),
        );
      }
    }
  }

  /// The files of `ssh -G`'s [value] for known_hosts files that there
  /// are: their paths joined by spaces, unquoted, so that one with a space
  /// in it (`C:\Users\John Doe\.ssh\known_hosts`) is told by its file.
  static List<String> knownHostsFiles(String value) {
    final words = value.split(' ');
    final files = <String>[];
    var i = 0;
    while (i < words.length) {
      // The most words from here that make a file (`/tmp/a b/known_hosts`
      // over a `/tmp/a` there may be); none, a word that starts no file.
      var next = i + 1;
      for (var j = words.length - 1; j >= i; j--) {
        final path = words.sublist(i, j + 1).join(' ');
        if (path.isNotEmpty && File(path).existsSync()) {
          files.add(path);
          next = j + 1;
          break;
        }
      }
      i = next;
    }
    return files;
  }

  /// The [tool] of OpenSSH's beside [ssh] (`ssh-keygen`), else on PATH.
  static String _beside(String ssh, String tool) {
    final windows = ssh.toLowerCase().endsWith('.exe');
    final separator = ssh.lastIndexOf(RegExp(r'[/\\]'));
    if (separator < 0) return tool;
    final path =
        '${ssh.substring(0, separator + 1)}$tool${windows ? '.exe' : ''}';
    return File(path).existsSync() ? path : tool;
  }

  /// Starts `ssh` for [target] running [command] with [extra] options,
  /// what it asks answered by [prompter] until [AskpassRun.close].
  Future<(Process, AskpassRun?)> _startSsh(
    SshTarget target,
    String? command,
    List<String> extra, {
    String? executable,
    List<String>? argumentsInstead,
    bool interactive = true,
  }) async {
    if (target.wslDistro case final distro?) {
      return (await _startWsl(distro, command ?? 'true'), null);
    }
    final prompter = this.prompter;
    if (prompter != null && _askpass.windows) await _checkForced();
    final askpass = prompter != null && _prompts
        ? await _askpass.start(target, prompter, interactive: interactive)
        : null;
    try {
      final process = await _start(
        executable ?? ssh,
        argumentsInstead ?? arguments(target, command, extra: extra),
        environment: askpass?.environment,
      );
      // Cancelled: ended, lest it ask again (up to NumberOfPasswordPrompts
      // times for each way of signing in).
      askpass?.onCancelled = () => _killProcessTree(process);
      return (process, askpass);
    } on ProcessException catch (error) {
      await askpass?.close();
      throw SshConnectException(
        SshFailure.noSsh,
        '${executable == null ? 'ssh' : 'sftp'} could not be started',
        detail: error.message,
      );
    } on Object {
      await askpass?.close();
      rethrow;
    }
  }

  /// `wsl.exe`'s arguments to run [command] in WSL distribution [distro]:
  /// by its user's shell-less `sh`, from their home folder (where `ssh`
  /// runs one), whatever folder the app is in.
  static List<String> wslArguments(String distro, String command) => [
    '--distribution',
    distro,
    '--exec',
    'sh',
    '-c',
    'cd && $command',
  ];

  /// Starts `wsl.exe` running [command] in [distro]: nothing to sign in to.
  /// Its own messages in UTF-8 (`WSL_UTF8`), not UTF-16.
  Future<Process> _startWsl(String distro, String command) async {
    if (!Platform.isWindows && _start == Process.start) {
      throw const SshConnectException(
        SshFailure.unsupported,
        'WSL is only on Windows',
      );
    }
    try {
      return await _start(
        wsl,
        wslArguments(distro, command),
        environment: const {'WSL_UTF8': '1'},
      );
    } on ProcessException catch (error) {
      throw SshConnectException(
        SshFailure.wsl,
        'wsl.exe could not be started: WSL is not installed',
        detail: error.message,
      );
    }
  }

  /// The command that runs the bridge to session [id]'s server (see
  /// ServerSession), starting it unless [resume].
  String sessionCommand(String id, {bool resume = false, bool tcp = false}) => [
    serverPath,
    '--session',
    id,
    if (resume) '--resume',
    if (tcp) '--tcp',
    if (sessionGrace case final grace?) ...['--grace', '${grace.inSeconds}'],
    if (heartbeat != const Duration(seconds: 5)) ...[
      '--heartbeat',
      '${heartbeat.inMilliseconds}',
    ],
  ].join(' ');

  /// One-line POSIX `sh` command that resumes session [id], or starts a fresh
  /// session [nextId] over the same SSH connection if [id] is gone (exit
  /// [ResumableChannel.goneExitCode]), avoiding a second sign-in / OTP prompt.
  /// When [serverPath] is missing or unexecutable (e.g. an ephemeral VM or
  /// container was recreated), emits [ResumableChannel.goneLine] with
  /// `cause=server_missing` so the client exits `--resume` and runs a full
  /// bootstrap instead of looping.
  /// Contains no single quotes, backslashes, exclamation marks or newlines.
  String resumeCommand(String id, String nextId, {bool tcp = false}) {
    final resume = sessionCommand(id, resume: true, tcp: tcp);
    final fresh = sessionCommand(nextId, tcp: tcp);
    const missing =
        'echo ${ResumableChannel.goneLine}; '
        'echo "baocode-server: session gone (cause=server_missing)" >&2; '
        'exit ${ResumableChannel.goneExitCode}';
    return "sh -c 'if [ -x $serverPath ]; then $resume; rc=\$?; "
        'if [ \$rc -eq ${ResumableChannel.goneExitCode} ]; then '
        'echo BAOCODE-REBORN $nextId; exec $fresh; '
        'elif [ \$rc -eq 126 ] || [ \$rc -eq 127 ]; then $missing; '
        'else exit \$rc; fi; '
        "else $missing; fi'";
  }

  /// One-line POSIX `sh` command that probes the host, installs the server
  /// when missing (preferring remote direct download on `url <url> <sha256>`
  /// with strict SHA-256 verification and same-connection `BAOCODE-FALLBACK`,
  /// else reading `gz <bytes>` or `raw <bytes>` from stdin after
  /// `BAOCODE-NEED`), and `exec`s the session bridge — all over a single
  /// SSH connection so a jump host or one-time code is signed in only once.
  /// Contains no single quotes, backslashes, exclamation marks or newlines,
  /// so any remote login shell (`sh`, `bash`, `zsh`, `fish`, `csh`, `tcsh`)
  /// passes it intact to `sh -c`.
  String bootstrapCommand(String id, String nonce, {bool tcp = false}) =>
      "sh -c '${_bootstrapScript(id, nonce, tcp: tcp)}'";

  String _bootstrapScript(String id, String nonce, {required bool tcp}) {
    final session = sessionCommand(id, tcp: tcp);
    final temporary = '$_folder/.upload-$nonce';
    final archive = '$_folder/.download-$nonce.gz';
    return [
      r's=$(uname -s); m=$(uname -m)',
      r'echo "BAOCODE-PROBE $s $m"',
      r'case "$s" in Windows*|MINGW*|MSYS*|CYGWIN*) exit 0;; esac',
      'if [ -x $serverPath ]; then echo BAOCODE-READY; exec $session; fi',
      'if command -v gzip >/dev/null 2>&1; then echo BAOCODE-GZIP; fi',
      'if echo x | head -c 1 >/dev/null 2>&1; then echo BAOCODE-HEADC; fi',
      'echo BAOCODE-NEED',
      'read -r mode arg1 arg2 || exit 1',
      'if [ "\$mode" = url ]; then '
          'ok=0; fb=no_tool; '
          'if command -v curl >/dev/null 2>&1; then dl=curl; '
          'elif command -v wget >/dev/null 2>&1; then dl=wget; '
          'else dl=; fi; '
          'if command -v sha256sum >/dev/null 2>&1; then hs=sha256sum; '
          'elif command -v shasum >/dev/null 2>&1; then hs=shasum; '
          'else hs=; fi; '
          'if [ -n "\$dl" ] && [ -n "\$hs" ] && [ -n "\$arg1" ] && '
          '[ -n "\$arg2" ] && command -v gzip >/dev/null 2>&1; then '
          'fb=download; '
          'mkdir -p $_folder 2>/dev/null && '
          'case "\$arg1" in https://*|http://*) true;; *) false;; esac && '
          'if [ "\$dl" = curl ]; then '
          'case "\$arg1" in '
          'https://*) curl -fsSL --proto =https --proto-redir =https --connect-timeout 8 --max-time 30 --max-filesize $_maxDirectDownloadBytes -o $archive -- "\$arg1" >/dev/null 2>&1;; '
          'http://*) curl -fsSL --proto =http,https --proto-redir =http,https --connect-timeout 8 --max-time 30 --max-filesize $_maxDirectDownloadBytes -o $archive -- "\$arg1" >/dev/null 2>&1;; '
          '*) false;; '
          'esac; '
          'else '
          'if command -v timeout >/dev/null 2>&1 && timeout 1 true >/dev/null 2>&1; then '
          'if wget --version >/dev/null 2>&1; then '
          'timeout 30 wget -q -T 8 -t 1 -O $archive -- "\$arg1" >/dev/null 2>&1; '
          'else '
          'timeout 30 wget -q -T 8 -O $archive "\$arg1" >/dev/null 2>&1; '
          'fi; '
          'else '
          '(rm -f $archive.run $archive.pid; : > $archive.run; '
          'if wget --version >/dev/null 2>&1; then '
          'wget -q -T 8 -t 1 -O $archive -- "\$arg1" >/dev/null 2>&1 & '
          'else '
          'wget -q -T 8 -O $archive "\$arg1" >/dev/null 2>&1 & '
          'fi; '
          'jobs -p > $archive.pid; '
          'read -r dp < $archive.pid 2>/dev/null; '
          'rm -f $archive.pid; '
          'for t in \$dp; do case \$t in [0-9]*) dp=\$t; break;; esac; done; '
          'if [ -n "\$dp" ]; then '
          '(i=0; while [ "\$i" -lt 30 ]; do sleep 1 || exit 0; [ -f $archive.run ] || exit 0; i=\$((i+1)); done; '
          'if [ -f $archive.run ] && kill "\$dp" 2>/dev/null; then rm -f $archive; sleep 1; kill -9 "\$dp" 2>/dev/null; fi) </dev/null >/dev/null 2>&1 & '
          'wait "\$dp" 2>/dev/null; rc=\$?; rm -f $archive.run; '
          'if [ "\$rc" -ne 0 ]; then rm -f $archive; fi; '
          '(exit \$rc); '
          'else '
          'rm -f $archive.run $archive; false; '
          'fi); '
          'fi; '
          'fi && '
          'fb=checksum && '
          'if [ "\$hs" = sha256sum ]; then '
          'line=\$(sha256sum $archive 2>/dev/null); '
          'else '
          'line=\$(shasum -a 256 $archive 2>/dev/null); '
          'fi && '
          '[ "\${line%% *}" = "\$arg2" ] && '
          'fb=extract && '
          'gzip -dc $archive > $temporary 2>/dev/null && '
          'chmod 755 $temporary && '
          'mv -f $temporary $serverPath && '
          'ok=1; '
          'fi; '
          'rm -f $archive $temporary $archive.run $archive.pid; '
          'if [ "\$ok" = 1 ]; then echo BAOCODE-READY; exec $session; fi; '
          'echo "BAOCODE-FALLBACK \$fb"; '
          'read -r mode arg1 || exit 1; '
          'fi',
      r'case "$mode" in gz|raw) ;; *) exit 0;; esac',
      'mkdir -p $_folder || exit 1',
      'echo BAOCODE-SEND',
      'if [ "\$mode" = gz ]; then head -c "\$arg1" | gzip -dc > $temporary || exit 1; '
          'else head -c "\$arg1" > $temporary || exit 1; fi',
      'chmod 755 $temporary && mv -f $temporary $serverPath || exit 1',
      'echo BAOCODE-READY',
      'exec $session',
    ].join('; ');
  }

  /// Validates [download] before sending it on stdin to the remote bootstrap
  /// script: requires an HTTPS URL (or loopback HTTP when [allowLoopbackHttp]
  /// is enabled for tests) with a non-empty host, no userinfo, no
  /// whitespace/control characters, a size within [_maxDirectDownloadBytes],
  /// and a 64-character hex SHA-256 digest.
  static RemoteServerDownload? _validDownload(
    RemoteServerDownload? download, {
    bool allowLoopbackHttp = false,
  }) {
    if (download == null) return null;
    final uri = download.url;
    final scheme = uri.scheme.toLowerCase();
    final isHttps = scheme == 'https';
    final isLoopbackHttp =
        allowLoopbackHttp && scheme == 'http' && _isLoopbackHost(uri.host);
    if (!isHttps && !isLoopbackHttp) return null;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    final urlText = uri.toString();
    if (urlText.isEmpty || RegExp(r'[\s\x00-\x1f]').hasMatch(urlText)) {
      return null;
    }
    if (download.size <= 0 || download.size > _maxDirectDownloadBytes) {
      return null;
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(download.sha256)) return null;
    return download;
  }

  static bool _isLoopbackHost(String host) {
    final normalized = host.toLowerCase();
    return normalized == '127.0.0.1' ||
        normalized == 'localhost' ||
        normalized == '::1' ||
        normalized == '[::1]';
  }

  /// What the host is asked first: its system and architecture, whether
  /// this build of the server is there, and whether it can unpack gzip.
  String get probeScript =>
      '''
printf 'BAOCODE-PROBE %s %s\\n' "\$(uname -s)" "\$(uname -m)"
if [ -x '$serverPath' ]; then echo BAOCODE-PRESENT; fi
if command -v gzip >/dev/null 2>&1; then echo BAOCODE-GZIP; fi
exit 0
''';

  /// The command that writes the server from stdin ([gzip]ped or not):
  /// to a file of its own first, then moved into place, so that a cut
  /// connection leaves no half of one.
  String uploadCommand(String nonce, {required bool gzip}) {
    final temporary = '$_folder/.upload-$nonce';
    final write = gzip ? 'gzip -dc > $temporary' : 'cat > $temporary';
    return "sh -c 'mkdir -p $_folder && $write && chmod 755 $temporary && "
        "mv -f $temporary $serverPath'";
  }

  /// [uname -m] (or Windows' `PROCESSOR_ARCHITECTURE`) as mason names
  /// it; null for one there is no build for.
  static String? architecture(String machine) =>
      switch (machine.toLowerCase()) {
        'x86_64' || 'amd64' => 'x64',
        'aarch64' || 'arm64' => 'arm64',
        'riscv64' => 'riscv64',
        _ => null,
      };

  /// Whether [uname -s]'s [system] is Windows': the Windows probe's, or a
  /// Unix shell's there (Git's, MSYS2's, Cygwin's), whose host is
  /// Windows all the same.
  static bool isWindowsSystem(String system) =>
      system == 'Windows' ||
      system == 'Windows_NT' ||
      system.startsWith('MINGW') ||
      system.startsWith('MSYS') ||
      system.startsWith('CYGWIN');

  /// [uname -s] and [uname -m] as the server's builds are named
  /// (`linux-x64`, `darwin-arm64`, `windows-x64`); null for a host there
  /// is none for.
  static String? platform(String system, String machine) {
    final os = switch (system) {
      'Linux' => 'linux',
      'Darwin' => 'darwin',
      _ when isWindowsSystem(system) => 'windows',
      _ => null,
    };
    final arch = architecture(machine);
    if (os == null || arch == null) return null;
    if (os != 'linux' && arch == 'riscv64') return null;
    return '$os-$arch';
  }

  /// [platform] for people: `Linux x64`, `macOS arm64`, `Windows x64`.
  static String describe(String platform) {
    final parts = platform.split('-');
    final os = switch (parts.first) {
      'darwin' => 'macOS',
      'windows' => 'Windows',
      _ => 'Linux',
    };
    return '$os ${parts.last}';
  }

  /// [script] as a command Windows' shells all run alike (cmd, OpenSSH's
  /// default, or PowerShell, as a host may have it instead): Windows
  /// PowerShell's, the script given encoded (UTF-16LE, base64), so that
  /// nothing in it is either shell's to quote. Its output in UTF-8.
  static String powershellCommand(String script) {
    final text = '[Console]::OutputEncoding = [Text.Encoding]::UTF8\n$script';
    final bytes = <int>[
      for (final unit in text.codeUnits) ...[unit & 0xff, unit >> 8],
    ];
    return 'powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass '
        '-EncodedCommand ${base64.encode(bytes)}';
  }

  /// [text] as a PowerShell string: quoted, its quotes doubled.
  static String _quoted(String text) => "'${text.replaceAll("'", "''")}'";

  /// What a Windows host is asked, where `sh` gave no answer: as
  /// [probeScript], its architecture (the machine's, not this
  /// PowerShell's) and whether this build of the server is there.
  String get windowsProbeScript =>
      '''
\$ErrorActionPreference = 'SilentlyContinue'
\$arch = (Get-ItemProperty 'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment').PROCESSOR_ARCHITECTURE
if (-not \$arch) { \$arch = \$env:PROCESSOR_ARCHITECTURE }
[Console]::Out.WriteLine("BAOCODE-PROBE Windows \$arch")
if (Test-Path -LiteralPath (Join-Path \$env:USERPROFILE ${_quoted(windowsServerPath)})) { [Console]::Out.WriteLine('BAOCODE-PRESENT') }
exit 0
''';

  /// What starts session [id]'s daemon on a Windows host, out of the SSH
  /// session (WMI's process, not one of sshd's, which ends with it), and
  /// says where it listens: `BAOCODE-SESSION <port> <token>`, as the
  /// daemon writes them to a file of the user's (see ServerSession).
  String windowsSessionScript(String id) {
    final arguments = [
      '--daemon',
      id,
      if (sessionGrace case final grace?) ...['--grace', '${grace.inSeconds}'],
      if (heartbeat != const Duration(seconds: 5)) ...[
        '--heartbeat',
        '${heartbeat.inMilliseconds}',
      ],
    ].join(' ');
    return '''
\$ErrorActionPreference = 'Stop'
\$exe = Join-Path \$env:USERPROFILE ${_quoted(windowsServerPath)}
\$run = Join-Path \$env:USERPROFILE ${_quoted(windowsRunFolder)}
\$file = Join-Path \$run ${_quoted('$id.port')}
\$line = '"' + \$exe + '" $arguments --run "' + \$run + '"'
try {
  \$started = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = \$line; CurrentDirectory = \$env:USERPROFILE }
} catch {
  [Console]::Error.WriteLine("The server could not be started: \$_")
  exit 2
}
if (\$started.ReturnValue -ne 0) {
  [Console]::Error.WriteLine("The server could not be started (Win32_Process.Create: \$(\$started.ReturnValue))")
  exit 2
}
for (\$i = 0; \$i -lt 300; \$i++) {
  if (Test-Path -LiteralPath \$file) {
    \$text = [IO.File]::ReadAllText(\$file).Trim()
    if (\$text -match '^[0-9]+ [0-9a-f]+\$') {
      [Console]::Out.WriteLine("BAOCODE-SESSION \$text")
      exit 0
    }
  }
  if (-not (Get-Process -Id \$started.ProcessId -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 100
}
[Console]::Error.WriteLine('The server did not start (see ' + (Join-Path \$run ${_quoted('$id.log')}) + ')')
exit 2
''';
  }

  /// Whether `ssh -W`'s [line] says nothing listens where it forwards
  /// to: a Windows session's daemon gone.
  static bool isForwardRefused(String line) =>
      line.contains('open failed') || line.contains('stdio forwarding failed');

  /// Parses a `BAOCODE-TCP <port> <token>` line emitted by `baocode-server --tcp`.
  static ({int port, String token})? _parseTcpLine(String line) {
    if (!line.startsWith('BAOCODE-TCP ')) return null;
    final parts = line.split(' ');
    if (parts.length != 3) return null;
    final port = int.tryParse(parts[1]);
    final token = parts[2];
    if (port == null || port <= 0 || port >= 65536 || token.isEmpty) {
      return null;
    }
    return (port: port, token: token);
  }

  /// Picks an ephemeral local loopback port for `ssh -D 127.0.0.1:<port>`.
  static Future<int> _reserveLocalPort() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();
    return port;
  }

  /// Connects through a local SOCKS5 proxy at `127.0.0.1:[socksPort]` (such as
  /// `ssh -D`) to `[targetHost]:[targetPort]` (IPv4 loopback) with no
  /// authentication, returning the live socket and remaining byte stream.
  static Future<({Socket socket, Stream<List<int>> stream})> connectViaSocks5(
    int socksPort,
    String targetHost,
    int targetPort, {
    Duration timeout = const Duration(seconds: 5),
    Future<int>? tunnelExited,
  }) async {
    final deadline = DateTime.now().add(timeout);
    var exited = false;
    if (tunnelExited != null) {
      unawaited(tunnelExited.then((_) => exited = true));
    }
    Socket? socket;
    Object? lastError;
    while (socket == null) {
      if (exited) {
        throw const SocketException('SSH tunnel exited before SOCKS5 ready');
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw lastError ??
            const SocketException('Timed out connecting to SOCKS5 proxy');
      }
      try {
        socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          socksPort,
          timeout: remaining < const Duration(seconds: 1)
              ? remaining
              : const Duration(seconds: 1),
        );
      } on SocketException catch (error) {
        lastError = error;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    // Ensure async write errors on the loopback SOCKS5 socket never surface as
    // unhandled zone exceptions if the tunnel drops during handshake or I/O.
    socket.done.then<void>((_) {}, onError: (Object _) {});
    final reader = _SocketReader(socket);
    try {
      final remaining = deadline.difference(DateTime.now());
      final handshakeWait = remaining > const Duration(seconds: 1)
          ? remaining
          : const Duration(seconds: 1);
      // Greeting: SOCKS5, 1 method, NO AUTHENTICATION REQUIRED (0x00).
      socket.add(const [0x05, 0x01, 0x00]);
      final method = await reader.readExact(2).timeout(handshakeWait);
      if (method[0] != 0x05 || method[1] != 0x00) {
        throw SocketException(
          'SOCKS5 greeting rejected (${method[0]}, ${method[1]})',
        );
      }
      final addr = InternetAddress(targetHost).rawAddress;
      if (addr.length != 4) {
        throw SocketException('SOCKS5 target must be IPv4: $targetHost');
      }
      // CONNECT to IPv4 target:port.
      socket.add([
        0x05,
        0x01,
        0x00,
        0x01,
        addr[0],
        addr[1],
        addr[2],
        addr[3],
        (targetPort >> 8) & 0xff,
        targetPort & 0xff,
      ]);
      final reply = await reader.readExact(4).timeout(handshakeWait);
      if (reply[0] != 0x05 || reply[1] != 0x00) {
        throw SocketException('SOCKS5 connect refused (rep=${reply[1]})');
      }
      switch (reply[3]) {
        case 0x01:
          await reader.readExact(6).timeout(handshakeWait);
        case 0x04:
          await reader.readExact(18).timeout(handshakeWait);
        case 0x03:
          final len = (await reader.readExact(1).timeout(handshakeWait))[0];
          await reader.readExact(len + 2).timeout(handshakeWait);
        default:
          throw SocketException('SOCKS5 unknown atyp (${reply[3]})');
      }
      reader.handoff();
      return (socket: socket, stream: reader.rest);
    } on Object {
      await reader.cancel();
      socket.destroy();
      rethrow;
    }
  }

  /// Waits for `BAOCODE-TCP <port> <token>` (or `H<n>` from an older server)
  /// after `BAOCODE-READY` / `BAOCODE-REBORN`, then attaches either the
  /// SOCKS5 TCP link or falls back to the stdio bridge on the same SSH run.
  Future<({Future<void> gone, String transport})> _attachPosixTcpOrFallback(
    _SessionKeeper keeper,
    Process process,
    _BootstrapStream stream,
    List<String> said, {
    required int socksPort,
  }) async {
    while (true) {
      final line = await stream.nextLine().timeout(
        const Duration(seconds: 25),
        onTimeout: () => null,
      );
      if (line == null) {
        stream.handoff();
        return (
          gone: keeper.attachProcess(process, stream.rest, null, said: said),
          transport: 'stdio',
        );
      }
      if (_parseTcpLine(line) case final tcpTarget?) {
        return _connectTcpTargetOrFallback(
          keeper,
          process,
          stream,
          said,
          socksPort: socksPort,
          tcpTarget: tcpTarget,
        );
      }
      if (line.startsWith('H') && int.tryParse(line.substring(1)) != null) {
        stream.unread(line);
        stream.handoff();
        return (
          gone: keeper.attachProcess(process, stream.rest, null, said: said),
          transport: 'stdio',
        );
      }
    }
  }

  /// Connects to [tcpTarget] via `127.0.0.1:[socksPort]` or sends `fallback\n`
  /// on [process]'s stdin to switch the remote `baocode-server --tcp` cleanly
  /// into stdio bridge mode over the already-authenticated SSH connection.
  Future<({Future<void> gone, String transport})> _connectTcpTargetOrFallback(
    _SessionKeeper keeper,
    Process process,
    _BootstrapStream stream,
    List<String> said, {
    required int socksPort,
    required ({int port, String token}) tcpTarget,
  }) async {
    try {
      final (:socket, stream: tcpStream) = await connectViaSocks5(
        socksPort,
        '127.0.0.1',
        tcpTarget.port,
        timeout: const Duration(seconds: 5),
        tunnelExited: process.exitCode,
      );
      socket.add(utf8.encode('${tcpTarget.token}\n'));
      // Drain the idle ssh stdout without closing the pipe (closing stdout
      // could trigger SIGPIPE on remote login shells).
      stream.handoff();
      unawaited(stream.rest.drain<void>().catchError((Object _) {}));
      final gone = keeper.attachTcpSocket(
        process,
        socksPort,
        tcpTarget,
        socket,
        tcpStream,
        said: said,
      );
      return (gone: gone, transport: 'socks5');
    } on Object catch (error) {
      _log(
        keeper.target,
        'dynamic forward failed ($error), falling back to stdio bridge',
      );
      try {
        process.stdin.add(utf8.encode('fallback\n'));
      } on Object {
        // Handled when the bridge stream closes.
      }
      stream.handoff();
      final gone = keeper.attachProcess(process, stream.rest, null, said: said);
      return (gone: gone, transport: 'stdio_fallback');
    }
  }

  Future<SshConnection> connect(
    SshTarget target, {
    void Function(String message)? onProgress,
    bool interactive = true,
  }) async {
    final started = Stopwatch()..start();
    final progress = onProgress ?? (_) {};
    progress('Connecting to ${target.name}');
    final extra = await connectionOptions(target);
    final wsl = target.wslDistro != null;
    final useTcp = !wsl && useDynamicForward;
    final socksPort = useTcp ? await _reserveLocalPort() : null;
    final dialExtra = socksPort == null
        ? extra
        : ['-D', '127.0.0.1:$socksPort', ...extra];
    final id = _nonce(16);
    final shortId = id.substring(0, 8);
    _log(
      target,
      'connect start (session=$shortId, wsl=$wsl, tcp=$useTcp, '
      'interactive=$interactive, silence=${silence.inSeconds}s)',
    );
    final keeper = _SessionKeeper(this, target, extra, id, tcp: useTcp);
    final nonce = _nonce();
    // Send bare `sh -s` on the command line and feed the one-line bootstrap
    // script on stdin: remote Windows hosts running cmd.exe interpret pipes
    // and redirections inside POSIX single quotes and exit 255 before the
    // PowerShell probe fallback can run.
    final bootstrapOnStdin = !wsl;
    final (process, askpass) = await _startSsh(
      target,
      bootstrapOnStdin ? 'sh -s' : bootstrapCommand(id, nonce, tcp: useTcp),
      dialExtra,
      interactive: interactive,
    );
    final said = <String>[];
    keeper.listenStderr(process, said);
    final stream = _BootstrapStream(process.stdout);
    final probeLines = <String>[];
    List<String> probeParts = const [];
    var hasGzip = false;
    var hasHeadC = false;
    String? state;

    Future<void> abortProcess() async {
      try {
        process.stdin.add(utf8.encode('abort 0\n'));
        await process.stdin.close();
      } on Object {
        // Already closed.
      }
      _killProcessTree(process);
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      await stream.cancel();
      await keeper.close();
    }

    Future<Never> failInstall(String stage, {required bool prompted}) async {
      _killProcessTree(process);
      final code = await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      await stream.cancel();
      await keeper.close();
      final saidText = said.join('\n');
      _log(
        target,
        'connect failed (stage=$stage, session=$shortId, '
        'exit=$code, prompted=$prompted, hint=${stderrHint(saidText)}, '
        'elapsed=${started.elapsedMilliseconds}ms)',
      );
      if (!wsl && code == 255 && isMuxFailure(saidText)) {
        await onMuxError?.call();
      }
      if (code == 255) {
        throw _failure(code, saidText, prompted: prompted, wsl: wsl);
      }
      throw SshConnectException(
        SshFailure.server,
        'The server could not be installed on ${target.name}',
        detail: _tail(saidText),
        prompted: prompted,
      );
    }

    try {
      if (bootstrapOnStdin) {
        try {
          final script = _bootstrapScript(id, nonce, tcp: useTcp);
          process.stdin.add(utf8.encode('$script\n'));
        } on Object {
          // The exit status below describes an SSH process already closed.
        }
      }
      while (true) {
        final String? line;
        try {
          line = await _readLine(stream, askpass);
        } on TimeoutException {
          final prompted = askpass?.prompted ?? false;
          final cancelled = askpass?.cancelled ?? false;
          final needsInteraction = askpass?.needsInteraction ?? false;
          await askpass?.close();
          _killProcessTree(process);
          final code = await process.exitCode.timeout(
            const Duration(seconds: 2),
            onTimeout: () => -1,
          );
          await stream.cancel();
          await keeper.close();
          final saidText = said.join('\n');
          _log(
            target,
            'connect failed (stage=bootstrap_timeout, session=$shortId, '
            'exit=$code, prompted=$prompted, cancelled=$cancelled, '
            'needsInteraction=$needsInteraction, '
            'hint=${stderrHint(saidText)}, elapsed=${started.elapsedMilliseconds}ms)',
          );
          throw _failure(
            code,
            saidText,
            cancelled: cancelled,
            needsInteraction: needsInteraction,
            prompted: prompted,
            timedOut: true,
            wsl: wsl,
          );
        }
        if (line == null) break;
        probeLines.add(line);
        if (line.startsWith('BAOCODE-PROBE ')) {
          probeParts = line.split(' ');
        } else if (line == 'BAOCODE-GZIP') {
          hasGzip = true;
        } else if (line == 'BAOCODE-HEADC') {
          hasHeadC = true;
        } else if (line == 'BAOCODE-READY' || line == 'BAOCODE-NEED') {
          state = line;
          break;
        }
      }

      if (state == null) {
        final prompted = askpass?.prompted ?? false;
        final cancelled = askpass?.cancelled ?? false;
        final needsInteraction = askpass?.needsInteraction ?? false;
        await askpass?.close();
        final code = await process.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            _killProcessTree(process);
            return -1;
          },
        );
        await stream.cancel();
        await keeper.close();
        if ((wsl ? code < 0 : code == 255) || cancelled) {
          final saidText = said.join('\n');
          final hint = stderrHint(saidText);
          if (!wsl && code == 255 && isMuxFailure(saidText)) {
            _log(target, 'mux cleanup triggered during connect (hint=$hint)');
            await onMuxError?.call();
          }
          _log(
            target,
            'connect failed (stage=bootstrap_eof, session=$shortId, '
            'exit=$code, prompted=$prompted, cancelled=$cancelled, '
            'needsInteraction=$needsInteraction, '
            'hint=$hint, elapsed=${started.elapsedMilliseconds}ms)',
          );
          throw _failure(
            code,
            saidText,
            cancelled: cancelled,
            needsInteraction: needsInteraction,
            prompted: prompted,
            wsl: wsl,
          );
        }
        // No sh there (Windows' shells), or a Unix shell of Windows': asked
        // as Windows is.
        if (!wsl && (probeParts.length < 3 || isWindowsSystem(probeParts[1]))) {
          return await _connectWindows(
            target,
            extra,
            probeLines.join('\n'),
            said.join('\n'),
            progress,
            interactive: interactive,
          );
        }
        throw SshConnectException(
          SshFailure.server,
          'The host gave no answer the app understands',
          detail: _tail('${probeLines.join('\n')}\n${said.join('\n')}'),
          prompted: prompted,
        );
      }

      // SSH authentication already succeeded: no further prompts on this run.
      final prompted = askpass?.prompted ?? false;
      await askpass?.close();

      if (probeParts.length < 3) {
        await abortProcess();
        throw SshConnectException(
          SshFailure.server,
          'The host gave no answer the app understands',
          detail: _tail('${probeLines.join('\n')}\n${said.join('\n')}'),
          prompted: prompted,
        );
      }
      final (system, machine) = (probeParts[1], probeParts[2]);
      final platform = SshLauncher.platform(system, machine);
      if (platform == null) {
        await abortProcess();
        throw SshConnectException(
          SshFailure.unsupported,
          'Only Linux (x64, arm64, riscv64), macOS and Windows (x64, arm64) '
          'hosts are supported, not $system $machine',
          prompted: prompted,
        );
      }

      var installMethod = 'none';
      if (state == 'BAOCODE-NEED') {
        var installedByDownload = false;
        final hasLocalCache =
            !offlineOnly &&
            binaries is CachedRemoteServerBinaries &&
            await (binaries as CachedRemoteServerBinaries).hasCached(platform);
        final skipDirectDownload = offlineOnly || hasLocalCache;
        if (skipDirectDownload) {
          _log(
            target,
            'skipping direct download (session=$shortId, platform=$platform, '
            'offlineOnly=$offlineOnly, cached=$hasLocalCache)',
          );
        }
        final download =
            !skipDirectDownload &&
                hasGzip &&
                binaries is DownloadableRemoteServerBinaries
            ? _validDownload(
                (binaries as DownloadableRemoteServerBinaries).downloadFor(
                  platform,
                ),
                allowLoopbackHttp: allowLoopbackHttpDownload,
              )
            : null;
        if (download != null) {
          progress('Downloading the BaoCode server on ${target.name}');
          final downloadStarted = Stopwatch()..start();
          try {
            process.stdin.add(
              utf8.encode(
                'url ${download.url} ${download.sha256.toLowerCase()}\n',
              ),
            );
            await process.stdin.flush();
          } on Object {
            // Reported below once ssh exits.
          }
          String? downloadResult;
          String? fallbackReason;
          while (true) {
            final line = await stream.nextLine().timeout(
              const Duration(seconds: 45),
              onTimeout: () => null,
            );
            if (line == null || line == 'BAOCODE-READY') {
              downloadResult = line;
              break;
            }
            if (line == 'BAOCODE-FALLBACK' ||
                line.startsWith('BAOCODE-FALLBACK ')) {
              downloadResult = 'BAOCODE-FALLBACK';
              fallbackReason = line.length > 'BAOCODE-FALLBACK '.length
                  ? line.substring('BAOCODE-FALLBACK '.length).trim()
                  : 'unknown';
              break;
            }
          }
          if (downloadResult == 'BAOCODE-READY') {
            installedByDownload = true;
            installMethod = 'direct_download';
            _log(
              target,
              'server installed via direct download (session=$shortId, '
              'platform=$platform, '
              'elapsed=${downloadStarted.elapsedMilliseconds}ms)',
            );
          } else if (downloadResult == 'BAOCODE-FALLBACK') {
            _log(
              target,
              'server direct download failed, falling back to local upload '
              '(session=$shortId, platform=$platform, '
              'reason=${fallbackReason ?? 'unknown'}, '
              'elapsed=${downloadStarted.elapsedMilliseconds}ms)',
            );
          } else {
            await failInstall('server_direct_download', prompted: prompted);
          }
        }

        if (!installedByDownload) {
          progress('Uploading the BaoCode server to ${target.name}');
          final List<int>? payload;
          try {
            if (hasGzip && binaries is GzippedRemoteServerBinaries) {
              payload = await (binaries as GzippedRemoteServerBinaries)
                  .readGzipped(platform);
            } else {
              final binary = await binaries.read(platform);
              payload = binary == null
                  ? null
                  : hasGzip
                  ? await _gzipLevel6Aside(binary)
                  : binary;
            }
          } on SshConnectException catch (error) {
            await abortProcess();
            _log(
              target,
              'connect failed (stage=server_binary, session=$shortId, '
              'platform=$platform, failure=${error.failure.name}, '
              'prompted=${prompted || error.prompted}, '
              'elapsed=${started.elapsedMilliseconds}ms)',
            );
            throw SshConnectException(
              error.failure,
              error.message,
              detail: error.detail,
              prompted: prompted || error.prompted,
              needsInteraction: error.needsInteraction,
            );
          } on Object {
            await abortProcess();
            _log(
              target,
              'connect failed (stage=server_binary, session=$shortId, '
              'platform=$platform, prompted=$prompted, '
              'elapsed=${started.elapsedMilliseconds}ms)',
            );
            rethrow;
          }
          if (payload == null) {
            await abortProcess();
            _log(
              target,
              'connect failed (stage=server_binary, session=$shortId, '
              'platform=$platform, failure=server, prompted=$prompted, '
              'elapsed=${started.elapsedMilliseconds}ms)',
            );
            throw SshConnectException(
              SshFailure.server,
              'This build of the app has no server for ${describe(platform)}',
              prompted: prompted,
            );
          }
          if (!hasHeadC) {
            // Rare fallback for hosts without `head -c`.
            await abortProcess();
            final upload = await _run(
              target,
              uploadCommand(_nonce(), gzip: hasGzip),
              extra,
              stdin: payload,
            );
            if (upload.exitCode != 0) {
              throw SshConnectException(
                SshFailure.server,
                'The server could not be installed on ${target.name}',
                detail: _tail(upload.stderr),
                prompted: prompted,
              );
            }
            _log(
              target,
              'server installed via local upload (session=$shortId, '
              'platform=$platform, headc=false)',
            );
            progress('Starting the BaoCode server on ${target.name}');
            return await _launch(target, extra);
          }
          try {
            process.stdin.add(
              utf8.encode('${hasGzip ? 'gz' : 'raw'} ${payload.length}\n'),
            );
            await process.stdin.flush();
          } on Object {
            // Reported below once ssh exits.
          }
          String? ack;
          while (true) {
            final line = await stream.nextLine().timeout(
              const Duration(seconds: 30),
              onTimeout: () => null,
            );
            if (line == null || line == 'BAOCODE-SEND') {
              ack = line;
              break;
            }
          }
          if (ack != 'BAOCODE-SEND') {
            await failInstall('server_upload_ack', prompted: prompted);
          }
          try {
            process.stdin.add(payload);
            await process.stdin.flush();
          } on Object {
            // Reported below once ssh exits.
          }
          String? ready;
          while (true) {
            final line = await stream.nextLine().timeout(
              const Duration(minutes: 10),
              onTimeout: () => null,
            );
            if (line == null || line == 'BAOCODE-READY') {
              ready = line;
              break;
            }
          }
          if (ready != 'BAOCODE-READY') {
            await failInstall('server_upload_ready', prompted: prompted);
          }
          installMethod = 'upload';
        }
      }

      progress('Starting the BaoCode server on ${target.name}');
      final Future<void> gone;
      final String transport;
      if (socksPort != null) {
        (:gone, :transport) = await _attachPosixTcpOrFallback(
          keeper,
          process,
          stream,
          said,
          socksPort: socksPort,
        );
      } else {
        stream.handoff();
        gone = keeper.attachProcess(process, stream.rest, null, said: said);
        transport = 'stdio';
      }
      final connection = await _initializeKeeper(
        keeper,
        process,
        null,
        said,
        gone,
        prompted: prompted,
      );
      _log(
        target,
        'connected (session=$shortId, platform=$platform, '
        'transport=$transport, install=$installMethod, '
        'uploaded=${installMethod == 'upload'}, '
        'prompted=$prompted, elapsed=${started.elapsedMilliseconds}ms)',
      );
      return connection;
    } on Object {
      await askpass?.close();
      rethrow;
    }
  }

  /// Probes, installs (if needed) and launches the server on a Windows host.
  Future<SshConnection> _connectWindows(
    SshTarget target,
    List<String> extra,
    String shStdout,
    String shStderr,
    void Function(String message) progress, {
    bool interactive = true,
  }) async {
    final windows = await _run(
      target,
      powershellCommand(windowsProbeScript),
      extra,
      interactive: interactive,
    );
    final lines = const LineSplitter().convert(windows.stdout);
    final parts = lines
        .firstWhere(
          (line) => line.startsWith('BAOCODE-PROBE '),
          orElse: () => '',
        )
        .split(' ');
    if (parts.length < 3) {
      throw SshConnectException(
        SshFailure.server,
        'The host gave no answer the app understands',
        detail: _tail(
          '$shStdout\n$shStderr\n${windows.stdout}\n${windows.stderr}',
        ),
      );
    }
    final (system, machine) = (parts[1], parts[2]);
    final platform = SshLauncher.platform(system, machine);
    if (platform == null) {
      throw SshConnectException(
        SshFailure.unsupported,
        'Only Linux (x64, arm64, riscv64), macOS and Windows (x64, arm64) '
        'hosts are supported, not $system $machine',
      );
    }
    if (!lines.contains('BAOCODE-PRESENT')) {
      progress('Installing the BaoCode server on ${target.name}');
      final binary = await binaries.read(platform);
      if (binary == null) {
        throw SshConnectException(
          SshFailure.server,
          'This build of the app has no server for ${describe(platform)}',
        );
      }
      await _uploadWindows(target, extra, binary, interactive: interactive);
    }
    progress('Starting the BaoCode server on ${target.name}');
    return _launchWindows(target, extra, interactive: interactive);
  }

  Future<String?> _readLine(
    _BootstrapStream stream,
    AskpassRun? askpass, {
    Duration wait = const Duration(seconds: 45),
  }) async {
    final line = stream.nextLine();
    while (true) {
      try {
        return await line.timeout(wait);
      } on TimeoutException {
        if (!(askpass?.busy(const Duration(seconds: 60)) ?? false)) rethrow;
      }
    }
  }

  /// Puts [binary] at [windowsServerPath] on a Windows host by `sftp`, its
  /// own subsystem: what a command there reads of its stdin (as Unix
  /// hosts are sent it) stops short there.
  Future<void> _uploadWindows(
    SshTarget target,
    List<String> extra,
    List<int> binary, {
    bool interactive = true,
  }) async {
    final local = await Directory.systemTemp.createTemp('baocode-upload-');
    try {
      final file = File('${local.path}${Platform.pathSeparator}server.exe');
      await file.writeAsBytes(binary);
      final folder = '$serverRoot/${binaries.version}';
      final temporary = '$folder/.upload-${_nonce()}';
      final batch = File('${local.path}${Platform.pathSeparator}batch');
      // A leading - lets a command fail (the folder there already); sftp's
      // quotes take backslashes as escapes, Windows' paths slashes alike.
      await batch.writeAsString(
        [
          '-mkdir $serverRoot',
          '-mkdir $folder',
          'put "${file.path.replaceAll(r'\', '/')}" "$temporary"',
          '-rm "$folder/baocode-server.exe"',
          'rename "$temporary" "$folder/baocode-server.exe"',
          '',
        ].join('\n'),
      );
      final (process, askpass) = await _startSsh(
        target,
        null,
        extra,
        executable: _beside(ssh, 'sftp'),
        argumentsInstead: sftpArguments(target, batch.path, extra: extra),
        interactive: interactive,
      );
      unawaited(process.stdout.drain<void>().catchError((Object _) {}));
      final stderr = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      await process.stdin.close().catchError((Object _) {});
      final int code;
      try {
        code = await process.exitCode.timeout(
          const Duration(minutes: 10),
          onTimeout: () {
            process.kill();
            return -1;
          },
        );
      } finally {
        await askpass?.close();
      }
      if (code != 0) {
        final said = await stderr;
        if (code == 255 || (askpass?.cancelled ?? false)) {
          throw _failure(
            code,
            said,
            cancelled: askpass?.cancelled ?? false,
            needsInteraction: askpass?.needsInteraction ?? false,
            prompted: askpass?.prompted ?? false,
          );
        }
        throw SshConnectException(
          SshFailure.server,
          'The server could not be installed on ${target.name}',
          detail: _tail(said),
        );
      }
    } finally {
      await local.delete(recursive: true).catchError((Object _) => local);
    }
  }

  /// Starts a session's daemon on a Windows host
  /// ([windowsSessionScript]), then connects to it.
  Future<SshConnection> _launchWindows(
    SshTarget target,
    List<String> extra, {
    bool interactive = true,
  }) async {
    final id = _nonce(16);
    final started = await _run(
      target,
      powershellCommand(windowsSessionScript(id)),
      extra,
      interactive: interactive,
    );
    final parts = const LineSplitter()
        .convert(started.stdout)
        .firstWhere(
          (line) => line.startsWith('BAOCODE-SESSION '),
          orElse: () => '',
        )
        .split(' ');
    final port = parts.length == 3 ? int.tryParse(parts[1]) : null;
    if (port == null) {
      throw SshConnectException(
        SshFailure.server,
        'The server on ${target.name} did not start',
        detail: _tail('${started.stdout}\n${started.stderr}'),
      );
    }
    return _connectKeeper(
      _SessionKeeper(
        this,
        target,
        extra,
        id,
        windows: (port: port, token: parts[2]),
      ),
      interactive: interactive,
    );
  }

  Future<SshConnection> _launch(SshTarget target, List<String> extra) =>
      _connectKeeper(_SessionKeeper(this, target, extra, _nonce(16)));

  Future<SshConnection> _connectKeeper(
    _SessionKeeper keeper, {
    bool interactive = true,
  }) async {
    final (process, askpass, said, gone) = await keeper.dial(
      resume: false,
      interactive: interactive,
    );
    return _initializeKeeper(keeper, process, askpass, said, gone);
  }

  Future<SshConnection> _initializeKeeper(
    _SessionKeeper keeper,
    Process process,
    AskpassRun? askpass,
    List<String> said,
    Future<void> gone, {
    bool prompted = false,
  }) async {
    final target = keeper.target;
    final peer = RpcPeer(keeper.channel.messages, keeper.channel.send);
    final client = RemoteClient(peer);
    try {
      // 30 seconds, and as long as the user is asked to sign in; failed
      // at once when ssh ends first.
      final initialized = client.initialize();
      final lost = gone.then<void>((_) => throw const RpcClosed());
      const wait = Duration(seconds: 30);
      while (true) {
        try {
          await Future.any([initialized, lost]).timeout(wait);
          break;
        } on TimeoutException {
          if (!(askpass?.busy(wait) ?? false)) rethrow;
        }
      }
    } on Object catch (error) {
      _killProcessTree(process);
      final code = await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      await keeper.close();
      final saidText = said.join('\n');
      final hint = stderrHint(saidText);
      if (target.wslDistro == null && code == 255 && isMuxFailure(saidText)) {
        _log(target, 'mux cleanup triggered during initialize (hint=$hint)');
        await onMuxError?.call();
      }
      final failure = _failure(
        code,
        saidText,
        fallback: 'The server on ${target.name} did not start: $error',
        cancelled: askpass?.cancelled ?? false,
        needsInteraction: askpass?.needsInteraction ?? false,
        prompted: prompted || (askpass?.prompted ?? false),
        wsl: target.wslDistro != null,
      );
      _log(
        target,
        'connect failed (stage=initialize, session=${keeper._shortId}, '
        'failure=${failure.failure.name}, exit=$code, '
        'prompted=${failure.prompted}, hint=$hint)',
      );
      throw failure;
    } finally {
      // Signed in, or not to be.
      await askpass?.close();
    }
    return SshConnection._(target, client, keeper);
  }

  Future<({int exitCode, String stdout, String stderr})> _run(
    SshTarget target,
    String command,
    List<String> extra, {
    List<int>? stdin,
    bool interactive = true,
  }) async {
    final (process, askpass) = await _startSsh(
      target,
      command,
      extra,
      interactive: interactive,
    );
    final stdout = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final stderr = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    if (stdin != null) process.stdin.add(stdin);
    await process.stdin.close().catchError((Object _) {});
    final int code;
    try {
      code = await process.exitCode.timeout(
        const Duration(minutes: 10),
        onTimeout: () {
          _killProcessTree(process);
          return -1;
        },
      );
    } finally {
      await askpass?.close();
    }
    final result = (exitCode: code, stdout: await stdout, stderr: await stderr);
    final cancelled = askpass?.cancelled ?? false;
    final needsInteraction = askpass?.needsInteraction ?? false;
    final prompted = askpass?.prompted ?? false;
    // ssh's own failure: the connection, not the command; or ended, the
    // signing in cancelled. wsl.exe's own ends in -1 (no such
    // distribution, WSL not set up).
    final wsl = target.wslDistro != null;
    if ((wsl ? code < 0 : code == 255) || cancelled) {
      throw _failure(
        code,
        result.stderr,
        cancelled: cancelled,
        needsInteraction: needsInteraction,
        prompted: prompted,
        wsl: wsl,
      );
    }
    return result;
  }

  static String _nonce([int bytes = 6]) {
    final random = Random.secure();
    return [
      for (var i = 0; i < bytes; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  static String _tail(String text) {
    final lines = const LineSplitter()
        .convert(text.trim())
        .where((line) => line.trim().isNotEmpty)
        .toList();
    return lines.skip(max(0, lines.length - 12)).join('\n');
  }

  /// What `ssh` exiting with [code] and saying [stderr] means.
  SshConnectException _failure(
    int code,
    String stderr, {
    String? fallback,
    bool cancelled = false,
    bool needsInteraction = false,
    bool prompted = false,
    bool timedOut = false,
    bool wsl = false,
  }) {
    final detail = _tail(stderr.replaceAll('\u0000', ''));
    if (wsl) {
      return SshConnectException(
        code < 0 ? SshFailure.wsl : SshFailure.server,
        code < 0
            ? 'WSL could not start the distribution.'
            : fallback ?? 'wsl.exe failed (exit $code).',
        detail: detail.isEmpty ? null : detail,
      );
    }
    final failure = switch (stderr) {
      // Ended when cancelled or deferred for interactive sign-in, before ssh
      // could say it was refused.
      _ when cancelled || needsInteraction => SshFailure.authentication,
      _
          when stderr.contains('REMOTE HOST IDENTIFICATION HAS CHANGED') ||
              RegExp(r'Host key for \S+ has changed').hasMatch(stderr) =>
        SshFailure.hostKeyChanged,
      _ when stderr.contains('Permission denied') => SshFailure.authentication,
      _
          when stderr.contains('Host key verification failed') ||
              stderr.contains('No ED25519 host key is known') ||
              stderr.contains('host key is known') =>
        SshFailure.hostKey,
      _ when timedOut => SshFailure.unreachable,
      _
          when stderr.contains('Could not resolve hostname') ||
              stderr.contains('Connection refused') ||
              stderr.contains('timed out') ||
              stderr.contains('No route to host') ||
              stderr.contains('Network is unreachable') ||
              stderr.contains('Connection closed by') ||
              stderr.contains('kex_exchange_identification') =>
        SshFailure.unreachable,
      _ => code == 255 ? SshFailure.unreachable : SshFailure.server,
    };
    final message = switch (failure) {
      SshFailure.authentication when needsInteraction =>
        interactionRequiredMessage,
      SshFailure.authentication when cancelled => cancelledMessage,
      SshFailure.authentication when _prompts =>
        'The host refused to sign in: the key, or the password given.',
      SshFailure.authentication when prompter != null && _version != null =>
        'The host refused the key, and this ssh ($_version) cannot be '
            'asked for a password: OpenSSH 8.4 or later can. Update it, or '
            'set up a key or ssh-agent.',
      SshFailure.authentication =>
        'The host refused the key: no password is asked here. Set up a key '
            'or ssh-agent for it.',
      SshFailure.hostKey =>
        'The host key is unknown, and the ssh config says not to learn it. '
            'Connect once with ssh in a terminal to check and accept it.',
      SshFailure.hostKeyChanged =>
        'The host key changed since the last connection: the server was '
            'installed again, or someone is in between.',
      SshFailure.unreachable => 'The host could not be reached.',
      _ => fallback ?? 'ssh failed (exit $code).',
    };
    return SshConnectException(
      failure,
      message,
      detail: detail.isEmpty ? null : detail,
      prompted: prompted || needsInteraction,
      needsInteraction: needsInteraction,
    );
  }
}

/// Reads an exact number of handshake bytes from a single-subscription [Socket]
/// (e.g. SOCKS5 reply headers), then hands any trailing bytes and future chunks
/// straight to [rest] with zero bytes lost.
class _SocketReader {
  _SocketReader(Stream<Uint8List> source) {
    _subscription = source.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final StreamController<List<int>> _rest = StreamController();
  Completer<Uint8List>? _waiting;
  int _needed = 0;
  bool _handedOff = false;
  bool _done = false;
  Object? _error;

  Stream<List<int>> get rest => _rest.stream;

  Future<Uint8List> readExact(int count) {
    assert(!_handedOff && _waiting == null);
    if (_buffer.length >= count) {
      return Future.value(_take(count));
    }
    if (_done) {
      return Future.error(
        _error ?? const SocketException('Socket closed during handshake'),
      );
    }
    _needed = count;
    return (_waiting = Completer<Uint8List>()).future;
  }

  Uint8List _take(int count) {
    final all = _buffer.takeBytes();
    final result = Uint8List.sublistView(all, 0, count);
    if (all.length > count) {
      _buffer.add(Uint8List.sublistView(all, count));
    }
    return result;
  }

  void handoff() {
    if (_handedOff) return;
    _handedOff = true;
    if (_buffer.isNotEmpty) {
      _rest.add(_buffer.takeBytes());
    }
    if (_done) {
      if (_error case final error?) _rest.addError(error);
      unawaited(_rest.close());
    }
  }

  void _onData(Uint8List data) {
    if (_handedOff) {
      _rest.add(data);
      return;
    }
    _buffer.add(data);
    final waiting = _waiting;
    if (waiting != null && _buffer.length >= _needed) {
      final count = _needed;
      _waiting = null;
      _needed = 0;
      waiting.complete(_take(count));
    }
  }

  void _onError(Object error) {
    _error = error;
    _done = true;
    if (_handedOff) {
      _rest.addError(error);
      unawaited(_rest.close());
    } else if (_waiting case final waiting?) {
      _waiting = null;
      waiting.completeError(error);
    }
  }

  void _onDone() {
    _done = true;
    if (_handedOff) {
      unawaited(_rest.close());
    } else if (_waiting case final waiting?) {
      _waiting = null;
      waiting.completeError(
        const SocketException('Socket closed during handshake'),
      );
    }
  }

  Future<void> cancel() async {
    await _subscription.cancel();
    if (!_rest.isClosed) unawaited(_rest.close());
  }
}

/// Reads lines from [source] (`process.stdout`) during the bootstrap phase
/// (`BAOCODE-PROBE`, `BAOCODE-NEED`, `BAOCODE-FALLBACK`, `BAOCODE-SEND`,
/// `BAOCODE-READY`), then hands the remaining raw bytes of the same stream
/// directly to [ResumableChannel] once [handoff] is called — with no bytes
/// lost.
class _BootstrapStream {
  _BootstrapStream(Stream<List<int>> source) {
    _subscription = source.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  late final StreamSubscription<List<int>> _subscription;
  final List<String> _lines = [];
  final BytesBuilder _partial = BytesBuilder(copy: false);
  final StreamController<List<int>> _rest = StreamController();
  Completer<String?>? _waiting;
  bool _handedOff = false;
  bool _done = false;
  Object? _error;

  Stream<List<int>> get rest => _rest.stream;

  /// The next line from the bootstrap phase, or null once stdout ended.
  Future<String?> nextLine() {
    if (_lines.isNotEmpty) return Future.value(_lines.removeAt(0));
    if (_done) return Future.value(null);
    return (_waiting ??= Completer<String?>()).future;
  }

  /// Puts a previously read [line] back ahead of any buffered lines so
  /// [handoff] delivers it first to [rest].
  void unread(String line) {
    assert(!_handedOff);
    _lines.insert(0, line);
  }

  /// Hands the remaining bytes (anything already buffered after the last
  /// consumed line, and all future chunks) straight to [rest].
  void handoff() {
    if (_handedOff) return;
    _handedOff = true;
    for (final line in _lines) {
      _rest.add(utf8.encode('$line\n'));
    }
    _lines.clear();
    if (_partial.isNotEmpty) {
      _rest.add(_partial.takeBytes());
    }
    if (_done) {
      if (_error case final error?) _rest.addError(error);
      unawaited(_rest.close());
    }
  }

  void _onData(List<int> data) {
    if (_handedOff) {
      _rest.add(data);
      return;
    }
    var start = 0;
    for (var i = 0; i < data.length; i++) {
      if (data[i] != 0x0A) continue;
      final Uint8List raw;
      if (_partial.isEmpty) {
        raw = Uint8List.sublistView(
          data is Uint8List ? data : Uint8List.fromList(data),
          start,
          i,
        );
      } else {
        _partial.add(data.sublist(start, i));
        raw = _partial.takeBytes();
      }
      start = i + 1;
      var line = utf8.decode(raw, allowMalformed: true);
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      final waiting = _waiting;
      if (waiting != null) {
        _waiting = null;
        waiting.complete(line);
      } else {
        _lines.add(line);
      }
      if (_handedOff) {
        if (start < data.length) _rest.add(data.sublist(start));
        return;
      }
    }
    if (start < data.length) _partial.add(data.sublist(start));
  }

  void _onError(Object error) {
    _error = error;
    _done = true;
    if (_handedOff) {
      _rest.addError(error);
      unawaited(_rest.close());
    } else if (_waiting case final waiting?) {
      _waiting = null;
      waiting.complete(null);
    }
  }

  void _onDone() {
    _done = true;
    if (_handedOff) {
      unawaited(_rest.close());
    } else {
      if (_partial.isNotEmpty) {
        var line = utf8.decode(_partial.takeBytes(), allowMalformed: true);
        if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
        final waiting = _waiting;
        if (waiting != null) {
          _waiting = null;
          waiting.complete(line);
        } else {
          _lines.add(line);
        }
      }
      if (_waiting case final waiting?) {
        _waiting = null;
        waiting.complete(null);
      }
    }
  }

  Future<void> cancel() async {
    await _subscription.cancel();
    if (!_rest.isClosed) unawaited(_rest.close());
  }
}

/// The `ssh` to connect with: the system's ([findSsh]), but on Windows
/// [bundled] (the app's own OpenSSH) where the system's is missing or too
/// old to be asked for a password (before 8.4, as Windows 10's 8.1; see
/// [SshLauncher.takesForcedAskpass]). Null when there is none.
Future<String?> chooseSsh(
  Map<String, String> environment, {
  String? bundled,
}) async {
  final system = findSsh(environment);
  if (!Platform.isWindows || bundled == null || !File(bundled).existsSync()) {
    return system;
  }
  if (system == null) return bundled;
  try {
    final result = await runCommandOnProcessIsolate(system, const [
      '-V',
    ], timeout: const Duration(seconds: 5));
    final version = '${result.stderr}${result.stdout}';
    return SshLauncher.takesForcedAskpass(version) ? system : bundled;
  } on Object {
    return bundled;
  }
}

/// The system's `ssh`: OpenSSH in System32 on Windows, else the first on
/// [environment]'s PATH (`/usr/bin/ssh` on macOS); null when there is none.
String? findSsh(Map<String, String> environment) {
  if (Platform.isWindows) {
    final root =
        environment['SystemRoot'] ?? environment['SYSTEMROOT'] ?? r'C:\Windows';
    for (final candidate in [
      '$root\\System32\\OpenSSH\\ssh.exe',
      '$root\\Sysnative\\OpenSSH\\ssh.exe',
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
  }
  final separator = Platform.isWindows ? ';' : ':';
  final name = Platform.isWindows ? 'ssh.exe' : 'ssh';
  for (final dir in [
    ...(environment['PATH'] ?? environment['Path'] ?? '').split(separator),
    if (!Platform.isWindows) ...[
      '/usr/bin',
      '/usr/local/bin',
      '/opt/homebrew/bin',
    ],
  ]) {
    if (dir.isEmpty) continue;
    final candidate = '$dir${Platform.pathSeparator}$name';
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Top-level helper so [SshLauncher.connect] can gzip-compress the remote
/// server binary inside [Isolate.run] without capturing `connect`'s local
/// [Process] context.
Future<List<int>> _gzipLevel6Aside(List<int> bytes) =>
    Isolate.run(() => _gzipLevel6(bytes));

List<int> _gzipLevel6(List<int> bytes) => GZipCodec(level: 6).encode(bytes);
