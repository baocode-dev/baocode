import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_conpty/bao_conpty.dart';
import 'package:path/path.dart' as p;

import '../claude/claude_environment.dart';
import '../files/browse.dart' show windowsAppExecutionAliasExists;
import '../platform/process_tree.dart';
import '../protocol.dart';
import '../pty/posix_pty.dart';
import '../rpc/rpc_peer.dart';
import '../terminal/shell_integration_files.dart';
import '../terminal/shell_integration_injection.dart';
import '../terminal/terminal_shell.dart';
import 'remote_server.dart';
import 'server_cli.dart';

/// The terminals of the remote projects: the user's shell there on a
/// pseudo terminal ([PosixPty]; on Windows a pseudo console, package
/// bao_pty's, PowerShell the shell), in the environment a terminal gives, with
/// VS Code's shell integration unless the app says not to. Where the
/// Claude Code run is the one the server installed, its `claude` is on the
/// PATH there, as VS Code puts `code` on its terminals'; so is the app's
/// own `code` ([ServerCli]).
class ServerPty {
  ServerPty(
    this._peer, {
    void Function(String message)? log,
    Future<String?> Function()? claudeDirectory,
    this._cli,
  }) : _log = log ?? ((_) {}),
       _claudeDirectory = claudeDirectory ?? (() async => null) {
    final handlers = _peer.handlers;
    handlers[RemoteProtocol.ptyStart] = (params, _) => _start(paramsOf(params));
    handlers[RemoteProtocol.ptyWrite] = (params, _) {
      final args = paramsOf(params);
      _ptys[args['id']]?.write(decodeBytes(args['data']));
      return null;
    };
    handlers[RemoteProtocol.ptyAck] = (params, _) {
      final args = paramsOf(params);
      _ptys[args['id']]?.acked(args['bytes'] as int? ?? 0);
      return null;
    };
    handlers[RemoteProtocol.ptyResize] = (params, _) {
      final args = paramsOf(params);
      _ptys[args['id']]?.resize(args['columns'] as int, args['rows'] as int);
      return null;
    };
    handlers[RemoteProtocol.ptyKill] = (params, _) {
      final args = paramsOf(params);
      _ptys[args['id']]?.kill(args['signal'] as int? ?? 1);
      return null;
    };
    handlers[RemoteProtocol.ptyProfiles] = (_, _) async {
      final environment = await ClaudeEnvironment.of();
      final shell = _defaultShell(environment);
      if (_os == TerminalOs.windows) {
        final comspec = environment['ComSpec'] ?? environment['COMSPEC'];
        return {
          'shell': [shell.executable, ...shell.arguments],
          'shells': {
            for (final path in windowsPowerShells(environment, list: _list))
              if (_exists(path)) path,
            if (comspec != null && comspec.isNotEmpty) comspec,
          }.toList(),
        };
      }
      String? shells;
      try {
        shells = await File('/etc/shells').readAsString();
      } on FileSystemException {
        shells = null;
      }
      return {
        'shell': [shell.executable, ...shell.arguments],
        'shells': [
          for (final line in (shells ?? '').split('\n'))
            if (line.trim().startsWith('/')) line.trim(),
        ],
      };
    };
  }

  final RpcPeer _peer;
  final void Function(String message) _log;
  final Future<String?> Function() _claudeDirectory;

  /// The `code` command of the terminals, where there is one.
  final ServerCli? _cli;
  final Map<int, _Terminal> _ptys = {};
  int _nextId = 0;

  static TerminalOs get _os => Platform.isWindows
      ? TerminalOs.windows
      : Platform.isMacOS
      ? TerminalOs.macOS
      : TerminalOs.linux;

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

  TerminalShell _defaultShell(Map<String, String> environment) =>
      defaultTerminalShell(
        _os,
        environment,
        exists: _exists,
        list: _os == TerminalOs.windows ? _list : (directory) => const [],
      );

  Future<Map<String, Object?>> _start(Map<String, Object?> args) async {
    final base = await ClaudeEnvironment.of();
    final os = _os;
    final shell = switch (args['shell']) {
      [final String executable, ...final rest] => (
        executable: executable,
        arguments: rest.cast<String>(),
      ),
      _ => _defaultShell(base),
    };
    var arguments = shell.arguments;
    final environment = terminalEnvironment(
      base,
      os: os,
      locale: args['locale'] as String?,
      version: args['version'] as String?,
    );
    // The app's for the host's terminals (where adb's server is, say).
    if (args['environment'] case final Map<Object?, Object?> extra) {
      for (final MapEntry(:key, :value) in extra.entries) {
        if ((key, value) case (final String name, final String text)) {
          environment[name] = text;
        }
      }
    }
    var nonce = '';
    if (args['shellIntegration'] != false) {
      nonce = args['nonce'] as String? ?? generateShellIntegrationNonce();
      final injection = prepareShellIntegration(
        executable: shell.executable,
        arguments: arguments,
        environment: environment,
        os: os,
        nonce: nonce,
      );
      final applied = shellIntegrationApplied(
        arguments,
        injection,
        nonce: nonce,
      );
      arguments = applied.arguments;
      environment.addAll(applied.mixin);
    }
    final separator = os == TerminalOs.windows ? ';' : ':';
    final pathName = os == TerminalOs.windows
        ? environment.keys.firstWhere(
            (key) => key.toUpperCase() == 'PATH',
            orElse: () => 'Path',
          )
        : 'PATH';
    // What the shell integration puts ahead of the PATH again, once a
    // login shell's profile has set it anew (/etc/profile does on Debian).
    var pathPrefix = '';
    if (await _claudeDirectory() case final claude?) {
      // The server selected the managed CLI, even if an older one is on PATH.
      final path = environment[pathName];
      environment[pathName] = path == null || path.isEmpty
          ? claude
          : '$claude$separator$path';
      pathPrefix = '$claude$separator';
    }
    if (await _cli?.environment() case final cli?) {
      // Ahead of the user's own, as VS Code's: `code` is the app's here.
      environment.addAll(cli);
      final directory = _cli!.directory;
      final path = environment[pathName];
      environment[pathName] = path == null || path.isEmpty
          ? directory
          : '$directory$separator$path';
      pathPrefix = '$directory$separator$pathPrefix';
    }
    if (nonce.isNotEmpty && pathPrefix.isNotEmpty) {
      environment['VSCODE_PATH_PREFIX'] = pathPrefix;
    }
    final columns = args['columns'] as int? ?? 80;
    final rows = args['rows'] as int? ?? 24;
    final pty = os == TerminalOs.windows
        ? _WindowsTerminal(
            await WindowsPty.start(
              PtyLaunch(
                executable: shell.executable,
                arguments: arguments,
                workingDirectory: args['cwd'] as String,
                environment: environment,
                columns: columns,
                rows: rows,
              ),
              environment,
            ),
          )
        : _PosixTerminal(
            await PosixPty.start(
              shell.executable,
              arguments,
              workingDirectory: args['cwd'] as String,
              environment: environment,
              columns: columns,
              rows: rows,
            ),
          );
    final id = ++_nextId;
    _ptys[id] = pty;
    // An app that acknowledges what it took in: none read past it.
    pty.flow = args['flow'] == true;
    pty.output.listen((data) {
      if (pty._muxOnData case final onData?) {
        onData(data);
        return;
      }
      _peer.notify(RemoteProtocol.ptyOutput, {
        'id': id,
        'data': encodeBytes(data),
      });
      pty.sent(data.length);
    }, onError: (Object error) => _log('Terminal $id: $error'));
    unawaited(
      pty.exitCode.then((code) {
        _ptys.remove(id);
        final onExit = pty._muxOnExit;
        final onDetach = pty._muxOnDetach;
        pty._muxOnData = null;
        pty._muxOnExit = null;
        pty._muxOnDetach = null;
        if (onExit != null) {
          onExit(code);
        } else {
          onDetach?.call();
        }
        _peer.notify(RemoteProtocol.ptyExit, {'id': id, 'code': code});
      }),
    );
    return {
      'id': id,
      'pid': pty.pid,
      'executable': shell.executable,
      'arguments': arguments,
      'nonce': nonce,
      'flow': pty.flow,
    };
  }

  /// Attaches a raw binary mux stream to active terminal [id].
  ///
  /// While attached, output bytes are delivered straight to [onData] (bypassing
  /// Base64 JSON-RPC) and manual `pty/ack` flow limits are lifted so TCP
  /// handles backpressure natively. Returns null if [id] is not running.
  PtyMuxAttachment? attachMux(
    int id, {
    required void Function(Uint8List data) onData,
    required void Function(int code) onExit,
    void Function()? onDetach,
  }) {
    final pty = _ptys[id];
    if (pty == null) return null;
    final previousDetach = pty._muxOnDetach;
    pty._muxOnData = onData;
    pty._muxOnExit = onExit;
    pty._muxOnDetach = onDetach;
    previousDetach?.call();
    pty.disableFlow();
    return PtyMuxAttachment._(pty, onData: onData, onExit: onExit);
  }

  /// Hangs up every terminal, and kills those still there after [timeout].
  Future<void> stopAll({Duration timeout = const Duration(seconds: 2)}) async {
    await Future.wait([
      for (final pty in [..._ptys.values])
        () async {
          pty.kill();
          try {
            await pty.exitCode.timeout(timeout);
          } on TimeoutException {
            pty.kill(9);
          }
        }(),
    ]);
  }
}

/// A terminal's process: on a pseudo terminal of the server's own (Linux,
/// macOS), or on Windows' pseudo console.
sealed class _Terminal {
  int get pid;
  Stream<Uint8List> get output;
  Future<int> get exitCode;
  void write(List<int> data);
  void resize(int columns, int rows);

  /// [signal] (a hangup by default); on Windows, which has none, the
  /// process ends, with every process it started.
  void kill([int signal = 1]);

  /// Whether the app acknowledges its output ([RemoteProtocol.ptyAck]):
  /// then no more than [RemoteProtocol.ptyHighWatermark] of it is out
  /// unacknowledged.
  bool get flow => _flow;
  bool _flow = false;
  void Function(Uint8List data)? _muxOnData;
  void Function(int code)? _muxOnExit;
  void Function()? _muxOnDetach;

  set flow(bool on) {
    _flow = on;
    if (on) _flowed();
  }

  /// Disables manual `pty/ack` flow limits (used when attached over a raw mux
  /// TCP stream where the kernel handles backpressure).
  void disableFlow() {
    _flow = false;
    _unacked = 0;
    _clearFlowLimit();
  }

  /// Clears any backend-specific read-window pause.
  void _clearFlowLimit();

  /// [count] bytes more of its output sent.
  void sent(int count) {
    if (!_flow) return;
    _unacked += count;
    _flowed();
  }

  /// [count] bytes of its output taken in by the app.
  void acked(int count) {
    if (!_flow) return;
    _unacked = (_unacked - count).clamp(0, _unacked);
    _acked += count;
    _flowed();
  }

  /// Sent and not yet acknowledged; acknowledged all told.
  int _unacked = 0;
  int _acked = 0;

  /// What [sent] and [acked] changed, carried to the process.
  void _flowed();
}

class _PosixTerminal extends _Terminal {
  _PosixTerminal(this._pty);

  final PosixPty _pty;

  @override
  int get pid => _pty.pid;
  @override
  Stream<Uint8List> get output => _pty.output;
  @override
  Future<int> get exitCode => _pty.exitCode;
  @override
  void write(List<int> data) => _pty.write(data);
  @override
  void resize(int columns, int rows) => _pty.resize(columns, rows);
  @override
  void kill([int signal = 1]) => _pty.kill(signal);

  /// Read no further than what was acknowledged and the window after it:
  /// held at the source, not after what was read waits to be sent.
  @override
  void _flowed() => _pty.allow(_acked + RemoteProtocol.ptyHighWatermark);

  @override
  void _clearFlowLimit() => _pty.disableFlow();
}

class _WindowsTerminal extends _Terminal {
  _WindowsTerminal(this._pty);

  final Pty _pty;

  @override
  int get pid => _pty.pid;
  @override
  Stream<Uint8List> get output => _pty.output;
  @override
  Future<int> get exitCode => _pty.exitCode;
  @override
  void write(List<int> data) => _pty.write(Uint8List.fromList(data));
  @override
  void resize(int columns, int rows) => _pty.resize(columns, rows);
  @override
  void kill([int signal = 1]) {
    // The shell's own, as a console's close would not end those started
    // apart from it: the tree, as Windows has no process groups to signal.
    killProcessTree(_pty.pid);
    _pty.kill(PtySignal.kill);
  }

  bool _paused = false;

  /// Paused past the high watermark unacknowledged, resumed under the
  /// low one (the pseudo console is read here, so it stops at once).
  @override
  void _flowed() {
    if (!_paused && _unacked > RemoteProtocol.ptyHighWatermark) {
      _paused = true;
      _pty.pause();
    } else if (_paused && _unacked < RemoteProtocol.ptyLowWatermark) {
      _paused = false;
      _pty.resume();
    }
  }

  @override
  void _clearFlowLimit() {
    if (_paused) {
      _paused = false;
      _pty.resume();
    }
  }
}

/// Active raw binary mux attachment to a running terminal in [ServerPty].
class PtyMuxAttachment {
  PtyMuxAttachment._(this._pty, {required this._onData, required this._onExit});

  final _Terminal _pty;
  final void Function(Uint8List data) _onData;
  final void Function(int code) _onExit;
  bool _detached = false;

  void write(List<int> data) => _pty.write(data);
  void resize(int columns, int rows) => _pty.resize(columns, rows);
  void kill([int signal = 1]) => _pty.kill(signal);

  /// Detaches this mux stream without killing the underlying terminal.
  void detach() {
    if (_detached) return;
    _detached = true;
    if (identical(_pty._muxOnData, _onData)) _pty._muxOnData = null;
    if (identical(_pty._muxOnExit, _onExit)) {
      _pty._muxOnExit = null;
      _pty._muxOnDetach = null;
    }
  }
}
