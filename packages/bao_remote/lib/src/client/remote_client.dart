import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show newUuid;
import 'package:bao_agent/encoding.dart';
import 'package:crypto/crypto.dart' as crypto;

import '../claude/claude_history_page.dart';
import '../claude/claude_release.dart';
import '../claude/claude_sessions.dart';
import '../claude/claude_unavailable.dart';
import '../claude/staged_skills.dart';
import '../files/browse.dart';
import '../files/ide_file.dart';
import '../files/recursive_watch.dart';
import '../git/git_types.dart';
import '../lsp/install/mason_registry.dart';
import '../lsp/lsp_server_definition.dart';
import '../protocol.dart';
import '../review/review_store.dart';
import '../rpc/rpc_error.dart';
import '../rpc/rpc_peer.dart';
import '../search/text_query.dart';
import 'mux_client.dart';
import 'remote_process.dart';
import 'remote_review_store.dart';

/// Shell resolution info returned by [RemoteClient.toolEnsureBash] and
/// [RemoteClient.toolInstallBash].
typedef RemoteBashInfo = ({
  String kind,
  String executable,
  String source,
  String? note,
  String? version,
  bool needsUpload,
  String? arch,
  String? error,
});

/// Notification payload emitted on [RemoteProtocol.toolTaskUpdate] for
/// background `tool/bash` tasks.
typedef RemoteTaskUpdate = ({
  String sessionId,
  String taskId,
  String status,
  String command,
  String description,
  String outputFile,
  int? exitCode,
  String? outputChunk,
});

/// A terminal on the remote host.
class RemotePty {
  RemotePty._(
    this._client,
    this.id, {
    required this.pid,
    required this.executable,
    required this.arguments,
    required this.nonce,
  });

  final RemoteClient _client;
  final int id;
  final int pid;

  /// The shell it runs, and what it was given (shell integration's
  /// arguments among them).
  final String executable;
  final List<String> arguments;

  /// The shell integration's nonce (`VSCODE_NONCE`); empty without it.
  final String nonce;

  /// Whether the server waits for what was taken in to be acknowledged
  /// ([RemoteProtocol.ptyAck]): one from before does not.
  bool _flow = false;

  /// Taken in and not yet acknowledged; whether [pause]d.
  int _unacked = 0;
  bool _held = false;

  /// Acknowledged in steps of this much.
  static const _ackEvery = 8 * 1024;

  /// [count] bytes of its output taken in: acknowledged, unless [pause]d.
  void _took(int count) {
    if (!_flow) return;
    _unacked += count;
    if (!_held && _unacked >= _ackEvery) _ack();
  }

  void _ack() {
    if (_unacked == 0 || exited) return;
    final bytes = _unacked;
    _unacked = 0;
    _client.peer.notifyOrRequest(RemoteProtocol.ptyAck, {
      'id': id,
      'bytes': bytes,
    });
  }

  /// What it prints waits to be parsed: no more acknowledged, so that the
  /// server stops reading it, until [resume].
  void pause() => _held = true;

  void resume() {
    _held = false;
    _ack();
  }

  final StreamController<Uint8List> _output = StreamController();
  final Completer<int> _exitCode = Completer();
  MuxPtyChannel? _mux;
  StreamSubscription<Uint8List>? _muxSub;

  /// Attaches a raw binary [MuxPtyChannel], lifting manual `pty/ack` flow and
  /// routing output/write/resize/kill directly over the mux stream.
  void _attachMux(MuxPtyChannel channel) {
    _mux = channel;
    _flow = false;
    _unacked = 0;
    _muxSub = channel.output.listen((data) {
      if (!_output.isClosed) _output.add(data);
    }, onError: (Object _) {});
    unawaited(
      channel.exitCode.then((code) {
        if (code != null) {
          _exit(code);
        } else if (identical(_mux, channel)) {
          // Unexpected mux socket drop: release the dead channel so subsequent
          // writes/resizes/kills fall back cleanly to the JSON-RPC channel.
          unawaited(_muxSub?.cancel());
          _muxSub = null;
          _mux = null;
        }
      }),
    );
  }

  /// What the terminal gives; closes once the shell has exited.
  Stream<Uint8List> get output => _output.stream;

  /// Its exit code; [RemoteProcess.lostExitCode] when the connection went.
  Future<int> get exitCode => _exitCode.future;

  bool get exited => _exitCode.isCompleted;

  void write(List<int> data) {
    if (exited) return;
    if (_mux case final mux?) {
      mux.write(data);
      return;
    }
    _client.peer.notifyOrRequest(RemoteProtocol.ptyWrite, {
      'id': id,
      'data': encodeBytes(data),
    });
  }

  void resize(int columns, int rows) {
    if (exited) return;
    if (_mux case final mux?) {
      mux.resize(columns, rows);
      return;
    }
    _client.peer.notifyOrRequest(RemoteProtocol.ptyResize, {
      'id': id,
      'columns': columns,
      'rows': rows,
    });
  }

  /// Sends [signal] (a hangup by default) to the shell and its jobs.
  void kill([int signal = 1]) {
    if (exited) return;
    if (_mux case final mux?) {
      mux.kill(signal);
      return;
    }
    _client.peer.notifyOrRequest(RemoteProtocol.ptyKill, {
      'id': id,
      'signal': signal,
    });
  }

  void _exit(int code) {
    if (exited) return;
    unawaited(_muxSub?.cancel());
    _muxSub = null;
    final mux = _mux;
    _mux = null;
    if (mux != null) unawaited(mux.close());
    unawaited(_output.close());
    _exitCode.complete(code);
  }
}

/// A port of the remote host forwarded to [localPort] of this machine.
class RemoteForward {
  RemoteForward._(this._client, this._id, this.remotePort, this.localPort);

  final RemoteClient _client;
  final int _id;

  /// What to connect to there (on its 127.0.0.1).
  final int remotePort;
  final int localPort;

  Future<void> close() async {
    _client._forwards.remove(_id);
    if (!_client.peer.isClosed) {
      await _client.peer
          .request(RemoteProtocol.tcpUnlisten, {'id': _id})
          .catchError((Object _) => null);
    }
  }
}

/// A running agent plugin process on the remote host, backed by a
/// `ServerStreams` channel.
class RemotePluginProcess {
  RemotePluginProcess._({
    required this.streamId,
    required this.pid,
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this._writeLine,
    required this._close,
  });

  final int streamId;
  final int pid;
  final Stream<List<int>> stdout;
  final Stream<List<int>> stderr;
  final Future<int> exitCode;
  final void Function(String line) _writeLine;
  final Future<void> Function() _close;
  Future<void>? _closing;

  /// Writes [line] (ending with `\n`) to the remote plugin process's stdin.
  void writeLine(String line) => _writeLine(line);

  /// Stops the remote plugin process and releases its stream.
  Future<void> close() => _closing ??= _close();
}

/// A connection from the app to a port of the remote host
/// ([RemoteClient.connectTcp]), as a socket would be.
class RemoteTunnel {
  RemoteTunnel._(this._client, this.conn);

  RemoteTunnel._mux(this._client, MuxTunnelChannel mux)
    : conn = -1,
      _mux = mux {
    _muxSub = mux.data.listen(
      _receive,
      onDone: _ended,
      onError: (Object _) => _ended(),
    );
    unawaited(mux.done.then((_) => _ended()));
  }

  final RemoteClient _client;
  final int conn;
  MuxTunnelChannel? _mux;
  StreamSubscription<Uint8List>? _muxSub;
  final _data = StreamController<Uint8List>();
  final _done = Completer<void>();
  bool _closed = false;

  /// What the other side sends; done once it closes. Single subscription.
  Stream<Uint8List> get data => _data.stream;

  /// Completes once either side closed it.
  Future<void> get done => _done.future;

  void add(List<int> bytes) {
    if (_closed) return;
    if (_mux case final mux?) {
      mux.add(bytes);
      return;
    }
    _client.peer.notify(RemoteProtocol.tcpData, {
      'conn': conn,
      'data': encodeBytes(bytes),
    });
  }

  /// Closes it on both sides.
  Future<void> close() async {
    if (_closed) return;
    final mux = _mux;
    _ended();
    if (mux != null) {
      await mux.close();
      return;
    }
    if (!_client.peer.isClosed) {
      _client.peer.notify(RemoteProtocol.tcpClose, {'conn': conn});
    }
  }

  void _receive(Uint8List bytes) {
    if (!_closed && !_data.isClosed) _data.add(bytes);
  }

  void _ended() {
    if (_closed) return;
    _closed = true;
    unawaited(_muxSub?.cancel());
    _muxSub = null;
    final mux = _mux;
    _mux = null;
    if (mux != null) unawaited(mux.close());
    if (conn >= 0) _client._tunnels.remove(conn);
    if (!_data.isClosed) unawaited(_data.close());
    if (!_done.isCompleted) _done.complete();
  }
}

extension on RpcPeer {
  /// A request whose answer no one waits for (it fails quietly).
  void notifyOrRequest(String method, Object? params) {
    unawaited(request(method, params).catchError((Object _) => null));
  }
}

/// One `fs/list` row. Three elements (an old server, or a new one that was
/// not asked for links) carry no link info. When asked, the server appends
/// `[isSymbolicLink, targetOrNull, linkBroken]`.
IdeFile? _ideFileFromListEntry(Object? entry) {
  if (entry is! List || entry.length < 3) return null;
  final path = entry[0];
  final name = entry[1];
  final directory = entry[2];
  if (path is! String || name is! String || directory is! bool) return null;
  if (entry.length < 6) return IdeFile(path, name, isDirectory: directory);
  final link = entry[3];
  final target = entry[4];
  final broken = entry[5];
  if (link is! bool ||
      broken is! bool ||
      (target != null && target is! String)) {
    return IdeFile(path, name, isDirectory: directory);
  }
  return IdeFile(
    path,
    name,
    isDirectory: directory,
    isSymbolicLink: link,
    linkTarget: target as String?,
    linkBroken: broken,
  );
}

/// The app's side of a connection to a remote host's server: its methods
/// typed, its streams and processes fed by their notifications.
class RemoteClient {
  RemoteClient(this.peer, {this.mux}) {
    final handlers = peer.notificationHandlers;
    handlers[RemoteProtocol.streamData] = (params) {
      final args = _map(params);
      _streamOf(args['stream'] as int).add(_StreamEvent.data(args['data']));
    };
    handlers[RemoteProtocol.streamError] = (params) {
      final args = _map(params);
      _streamOf(args['stream'] as int).add(
        _StreamEvent.error(
          RpcError.fromJson(_map(args['error'])).toException(),
        ),
      );
    };
    handlers[RemoteProtocol.streamDone] = (params) =>
        _streamOf(_map(params)['stream'] as int).add(const _StreamEvent.done());
    handlers[RemoteProtocol.processOutput] = (params) {
      final args = _map(params);
      final id = args['id'] as int;
      final data = decodeBytes(args['data']);
      final fd = args['fd'] as int? ?? 1;
      final process = _processes[id];
      if (process == null) {
        (_early[('process', id)] ??= []).add(
          () => _processes[id]?.output(fd, data),
        );
      } else {
        process.output(fd, data);
      }
    };
    handlers[RemoteProtocol.processExit] = (params) {
      final args = _map(params);
      final id = args['id'] as int;
      final code = args['code'] as int? ?? 0;
      final reason = args['reason'] as String?;
      final process = _processes.remove(id);
      if (process == null) {
        (_early[('process', id)] ??= []).add(
          () => _processes.remove(id)?.exit(code, reason: reason),
        );
      } else {
        process.exit(code, reason: reason);
      }
    };
    handlers[RemoteProtocol.ptyOutput] = (params) {
      final args = _map(params);
      final id = args['id'] as int;
      final data = decodeBytes(args['data']);
      final pty = _ptys[id];
      if (pty == null) {
        (_early[('pty', id)] ??= []).add(() {
          _ptys[id]
            ?.._output.add(data)
            .._took(data.length);
        });
      } else if (!pty.exited) {
        pty
          .._output.add(data)
          .._took(data.length);
      }
    };
    handlers[RemoteProtocol.ptyExit] = (params) {
      final args = _map(params);
      final id = args['id'] as int;
      final code = args['code'] as int? ?? 0;
      final pty = _ptys.remove(id);
      if (pty == null) {
        (_early[('pty', id)] ??= []).add(() => _ptys.remove(id)?._exit(code));
      } else {
        pty._exit(code);
      }
    };
    handlers[RemoteProtocol.tcpOpen] = (params) {
      final args = _map(params);
      unawaited(_openForwarded(args['listener'] as int, args['conn'] as int));
    };
    handlers[RemoteProtocol.tcpData] = (params) {
      final args = _map(params);
      final conn = args['conn'] as int;
      final data = decodeBytes(args['data']);
      final socket = _sockets[conn];
      if (_tunnels[conn] case final tunnel?) {
        tunnel._receive(data);
      } else if (socket != null) {
        socket.add(data);
      } else {
        (_pendingData[conn] ??= []).add(data);
      }
    };
    handlers[RemoteProtocol.tcpClose] = (params) {
      final conn = _map(params)['conn'] as int;
      if (_tunnels[conn] case final tunnel?) {
        tunnel._ended();
        return;
      }
      _sockets.remove(conn)?.destroy();
      _closedEarly.add(conn);
    };
    handlers[RemoteProtocol.toolTaskUpdate] = (params) {
      if (_taskUpdates.isClosed) return;
      final args = _map(params);
      _taskUpdates.add((
        sessionId: args['sessionId'] as String? ?? '',
        taskId: args['task_id'] as String? ?? '',
        status: args['status'] as String? ?? '',
        command: args['command'] as String? ?? '',
        description: args['description'] as String? ?? '',
        outputFile: args['output_file'] as String? ?? '',
        exitCode: args['exitCode'] as int?,
        outputChunk: args['outputChunk'] as String?,
      ));
    };
    peer.handlers[RemoteProtocol.cliOpen] = (params, _) async {
      final args = _map(params);
      final open = onCode;
      final error = open == null
          ? 'BaoCode cannot open files from here.'
          : await open(args['cwd'] as String? ?? '', [
              for (final arg in args['args'] as List? ?? const [])
                if (arg is String) arg,
            ]);
      return error == null ? null : {'error': error};
    };
    unawaited(peer.done.then((_) => _lost()));
  }

  final RpcPeer peer;

  /// Opens what the `code` command was given in a terminal there: its
  /// folder and its arguments; says what went wrong, for the command to
  /// print, or null.
  Future<String?> Function(String cwd, List<String> args)? onCode;

  /// What the server said of itself; set by [initialize].
  RemoteHello? hello;

  final Map<int, _ClientStream> _streams = {};
  final Map<int, RemoteProcessHandle> _processes = {};
  final Map<int, RemotePty> _ptys = {};
  final Map<int, RemoteForward> _forwards = {};
  final Map<int, Socket> _sockets = {};
  final Map<int, RemoteTunnel> _tunnels = {};
  final Map<int, List<Uint8List>> _pendingData = {};
  final Set<int> _closedEarly = {};
  final StreamController<RemoteTaskUpdate> _taskUpdates =
      StreamController<RemoteTaskUpdate>.broadcast();

  /// Broadcast stream of `tool/taskUpdate` notifications emitted when a
  /// background `tool/bash` task starts, produces throttled output, or exits.
  Stream<RemoteTaskUpdate> get toolTaskUpdates => _taskUpdates.stream;

  /// Notifications for a process or terminal whose start was not answered
  /// yet: applied once it is.
  final Map<(String, int), List<void Function()>> _early = {};

  static Map<String, Object?> _map(Object? value) => switch (value) {
    final Map map => map.cast<String, Object?>(),
    _ => const {},
  };

  _ClientStream _streamOf(int id) => _streams[id] ??= _ClientStream();

  void _flushEarly(String kind, int id) {
    for (final apply
        in _early.remove((kind, id)) ?? const <void Function()>[]) {
      apply();
    }
  }

  /// The connection is gone: what runs there is lost to the app.
  void _lost() {
    for (final stream in [..._streams.values]) {
      stream.add(const _StreamEvent.error(RpcClosed()));
    }
    _streams.clear();
    for (final process in [..._processes.values]) {
      process.exit(RemoteProcess.lostExitCode);
    }
    _processes.clear();
    for (final pty in [..._ptys.values]) {
      pty._exit(RemoteProcess.lostExitCode);
    }
    _ptys.clear();
    for (final socket in [..._sockets.values]) {
      socket.destroy();
    }
    _sockets.clear();
    for (final tunnel in [..._tunnels.values]) {
      tunnel._ended();
    }
    _forwards.clear();
    if (!_taskUpdates.isClosed) unawaited(_taskUpdates.close());
  }

  Future<T> _call<T>(
    String method, [
    Object? params,
    Future<void>? cancel,
  ]) async => await peer.request(method, params, cancel) as T;

  /// Asks the server what it is; fails with a [RemoteException] for one
  /// that speaks another version of the protocol.
  Future<RemoteHello> initialize() async {
    final hello = RemoteHello.fromJson(
      _map(
        await peer.request(RemoteProtocol.initialize, {
          'protocol': RemoteProtocol.version,
        }),
      ),
    );
    if (hello.protocol != RemoteProtocol.version) {
      throw RemoteException(
        'The remote server speaks protocol ${hello.protocol}, not '
        '${RemoteProtocol.version}',
        type: 'version',
      );
    }
    return this.hello = hello;
  }

  /// A stream the server opens by [method]: its items as the server sends
  /// them; cancelling the subscription closes it there.
  Stream<Object?> openStream(String method, Map<String, Object?> params) {
    late final StreamController<Object?> controller;
    int? id;
    var cancelled = false;
    controller = StreamController(
      onListen: () async {
        try {
          id = await _call<int>(method, params);
        } on Object catch (error) {
          if (!cancelled) {
            controller.addError(error);
            await controller.close();
          }
          return;
        }
        if (cancelled) {
          peer.notify(RemoteProtocol.streamCancel, {'stream': id});
          return;
        }
        _streamOf(id!).attach(controller, () => _streams.remove(id));
      },
      onCancel: () {
        cancelled = true;
        if (id case final id?) {
          _streams.remove(id);
          peer.notify(RemoteProtocol.streamCancel, {'stream': id});
        }
      },
    );
    return controller.stream;
  }

  // --- Files -----------------------------------------------------------------

  Future<List<IdeFile>> list(String root, String path) async => [
    for (final entry in await _call<List>(RemoteProtocol.fsList, {
      'root': root,
      'path': path,
      // Asks for symlink fields after the 3-tuple. A server that does not
      // know the param still returns three elements, read as not a link.
      'links': true,
    }))
      ?_ideFileFromListEntry(entry),
  ];

  Future<String> read(String root, String path, {bool force = false}) => _call(
    RemoteProtocol.fsRead,
    {'root': root, 'path': path, 'force': force},
  );

  Future<DecodedFileText> readEncoded(
    String root,
    String path, {
    bool force = false,
    String? encoding,
    String defaultEncoding = TextEncodings.utf8Id,
    bool autoGuess = true,
  }) async {
    try {
      final raw = await peer.request(RemoteProtocol.fsReadEncoded, {
        'root': root,
        'path': path,
        'force': force,
        'encoding': ?encoding,
        'defaultEncoding': defaultEncoding,
        'autoGuess': autoGuess,
      });
      final map = _map(raw);
      return DecodedFileText(
        map['text'] as String? ?? '',
        encoding: map['encoding'] as String? ?? TextEncodings.utf8Id,
        guessed: map['guessed'] == true,
      );
    } on RpcError catch (error) {
      if (error.code == RpcError.methodNotFound) {
        final text = await read(root, path, force: force);
        final enc =
            encoding ??
            (text.startsWith('\uFEFF')
                ? TextEncodings.utf8BomId
                : TextEncodings.utf8Id);
        return DecodedFileText(text, encoding: enc);
      }
      throw error.toException();
    }
  }

  Future<void> write(
    String root,
    String path,
    String text, {
    String? expectedText,
  }) => _call(RemoteProtocol.fsWrite, {
    'root': root,
    'path': path,
    'text': text,
    'expectedText': ?expectedText,
  });

  Future<void> writeEncoded(
    String root,
    String path,
    String text, {
    String? expectedText,
    String? encoding,
  }) async {
    try {
      await peer.request(RemoteProtocol.fsWriteEncoded, {
        'root': root,
        'path': path,
        'text': text,
        'expectedText': ?expectedText,
        'encoding': ?encoding,
      });
    } on RpcError catch (error) {
      if (error.code == RpcError.methodNotFound) {
        await write(root, path, text, expectedText: expectedText);
        return;
      }
      throw error.toException();
    }
  }

  Future<void> create(String root, String path, {bool directory = false}) =>
      _call(RemoteProtocol.fsCreate, {
        'root': root,
        'path': path,
        'directory': directory,
      });

  Future<void> rename(String root, String from, String to) =>
      _call(RemoteProtocol.fsRename, {'root': root, 'from': from, 'to': to});

  Future<void> copy(String root, String from, String to) =>
      _call(RemoteProtocol.fsCopy, {'root': root, 'from': from, 'to': to});

  Future<void> delete(String root, String path) =>
      _call(RemoteProtocol.fsDelete, {'root': root, 'path': path});

  Future<void> writeBytes(String root, String path, List<int> bytes) => _call(
    RemoteProtocol.fsWriteBytes,
    {'root': root, 'path': path, 'data': encodeBytes(bytes)},
  );

  /// Adds [bytes] to the end of [path], made by [writeBytes] and [offset]
  /// bytes long so far.
  Future<void> appendBytes(
    String root,
    String path,
    int offset,
    List<int> bytes,
  ) => _call(RemoteProtocol.fsAppendBytes, {
    'root': root,
    'path': path,
    'offset': offset,
    'data': encodeBytes(bytes),
  });

  Future<Uint8List> readBytes(String path) async => decodeBytes(
    await _call<String>(RemoteProtocol.fsReadBytes, {'path': path}),
  );

  /// At most [length] of [path]'s bytes from [offset] (fewer at its end),
  /// and its size; given up once [cancel] completes.
  Future<({Uint8List bytes, int size})> readRange(
    String path,
    int offset,
    int length, {
    Future<void>? cancel,
  }) async {
    final result = _map(
      await _call<Object?>(RemoteProtocol.fsReadRange, {
        'path': path,
        'offset': offset,
        'length': length,
      }, cancel),
    );
    return (bytes: decodeBytes(result['data']), size: result['size'] as int);
  }

  /// Optional binary multiplexing transport (see [TcpMuxClient]). When set,
  /// PTY, tunnel, process, and large-blob transfers bypass Base64 JSON-RPC and
  /// transparently fall back to JSON-RPC if a mux channel cannot be opened.
  MuxTransport? mux;

  /// Attempts to attach a raw binary mux channel to an active remote process.
  /// Returns null when [mux] is unset or the server refuses attachment.
  Future<MuxProcChannel?> attachProcessMux(int procId) async {
    final transport = mux;
    if (transport == null) return null;
    try {
      return await transport.attachProc(procId);
    } on Object {
      return null;
    }
  }

  /// Reads a file (or byte range) using raw binary [mux] streaming when
  /// available, falling back to Base64 JSON-RPC `fs/readRange` otherwise.
  Future<MuxBlobRead> readBlob(
    String path, {
    int offset = 0,
    int length = -1,
  }) async {
    final transport = mux;
    if (transport != null) {
      return transport.readBlob(path, offset: offset, length: length);
    }
    final requestLen = length < 0 ? 1 << 20 : length;
    final first = await readRange(path, offset, requestLen);
    final totalToRead = length < 0
        ? (first.size - offset).clamp(0, first.size)
        : length < (first.size - offset)
        ? length
        : (first.size - offset).clamp(0, first.size);
    final controller = StreamController<Uint8List>();
    final digestCompleter = Completer<String>();
    unawaited(() async {
      crypto.Digest? computed;
      final hasher = crypto.sha256.startChunkedConversion(
        _ClientDigestSink((d) => computed = d),
      );
      try {
        var sent = 0;
        if (first.bytes.isNotEmpty) {
          hasher.add(first.bytes);
          controller.add(first.bytes);
          sent += first.bytes.length;
        }
        while (sent < totalToRead) {
          final want = (totalToRead - sent).clamp(0, 1 << 20);
          final chunk = await readRange(path, offset + sent, want);
          if (chunk.bytes.isEmpty) break;
          hasher.add(chunk.bytes);
          controller.add(chunk.bytes);
          sent += chunk.bytes.length;
        }
        hasher.close();
        if (!digestCompleter.isCompleted) {
          digestCompleter.complete('${computed!}');
        }
      } on Object catch (error, stack) {
        controller.addError(error, stack);
        if (!digestCompleter.isCompleted) {
          digestCompleter.completeError(error, stack);
        }
      } finally {
        await controller.close();
      }
    }());
    return MuxBlobRead(
      length: totalToRead,
      totalSize: first.size,
      stream: controller.stream,
      sha256: digestCompleter.future,
    );
  }

  /// Writes a byte stream to [path] under [root] using raw binary [mux]
  /// streaming when available, falling back to `fs/writeBytes` /
  /// `fs/appendBytes` with real SHA-256 computation and verification otherwise.
  Future<String> writeBlob(
    String root,
    String path,
    Stream<List<int>> data, {
    required int length,
    int offset = 0,
    String? expectedSha256,
  }) async {
    final normalizedExpected = expectedSha256?.toLowerCase();
    final transport = mux;
    if (transport != null) {
      return transport.writeBlob(
        path,
        data,
        length: length,
        offset: offset,
        expectedSha256: normalizedExpected,
      );
    }
    final useTemp = offset == 0 && normalizedExpected != null;
    final writePath = useTemp ? '$path.rpc-${newUuid()}.part' : path;
    crypto.Digest? computed;
    final hasher = crypto.sha256.startChunkedConversion(
      _ClientDigestSink((d) => computed = d),
    );
    var current = useTemp ? 0 : offset;
    var firstChunk = useTemp || offset == 0;
    try {
      await for (final chunk in data) {
        hasher.add(chunk);
        if (firstChunk) {
          await writeBytes(root, writePath, chunk);
          firstChunk = false;
        } else {
          await appendBytes(root, writePath, current, chunk);
        }
        current += chunk.length;
      }
      if (firstChunk) await writeBytes(root, writePath, const []);
      hasher.close();
      final actualSha = '${computed!}';
      if (normalizedExpected != null && actualSha != normalizedExpected) {
        if (useTemp) {
          await delete(root, writePath).catchError((Object _) {});
        }
        throw MuxException(
          'Blob write SHA-256 mismatch (expected $normalizedExpected, '
          'got $actualSha)',
        );
      }
      if (useTemp) {
        await rename(root, writePath, path);
      }
      return actualSha;
    } on Object {
      if (useTemp) {
        await delete(root, writePath).catchError((Object _) {});
      }
      rethrow;
    }
  }

  /// How many bytes the files at [paths] take, folders' too; counted only
  /// until over [limit].
  Future<int> sizeOf(List<String> paths, {int? limit}) =>
      _call<int>(RemoteProtocol.fsSize, {'paths': paths, 'limit': limit});

  Future<IdeFileListing> walk(
    String root, {
    Set<String> excluded = ideIndexExcludedDirectories,
    int limit = 50000,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.fsWalk, {
        'root': root,
        'excluded': [...excluded],
        'limit': limit,
      }),
    );
    return IdeFileListing(
      (result['paths'] as List).cast<String>(),
      truncated: result['truncated'] == true,
    );
  }

  /// Changes to the entries of [path].
  Stream<void> watchDirectory(String path) =>
      openStream(RemoteProtocol.fsWatch, {'path': path}).map((_) {});

  /// Changes under [path], but not in folders named one of [excluded].
  Stream<WatchEvent> watchTree(
    String path, {
    Set<String> excluded = const {},
  }) =>
      openStream(RemoteProtocol.fsWatch, {
        'path': path,
        'recursive': true,
        'excluded': [...excluded],
      }).expand(
        (item) => switch (item) {
          [final String path, final int change] => [
            WatchEvent(path, WatchChange.values[change]),
          ],
          _ => const <WatchEvent>[],
        },
      );

  /// `file`, `directory`, `other`, or null where nothing is.
  Future<String?> stat(String path) =>
      _call(RemoteProtocol.fsStat, {'path': path});

  Future<List<String>> entries(String path) async =>
      (await _call<List>(RemoteProtocol.fsEntries, {'path': path})).cast();

  /// [path] (`~` spelled out) absolute, with its links resolved; throws
  /// [IdeFileNotFoundException] for none.
  Future<String> realPath(String path) =>
      _call(RemoteProtocol.fsRealPath, {'path': path});

  /// Where to browse the host from: its drives on Windows, `/` elsewhere.
  Future<List<BrowseRoot>> roots() async => [
    for (final root in await _call<List>(RemoteProtocol.fsRoots, const {}))
      BrowseRoot.fromJson((root as List).cast()),
  ];

  /// [path]'s entries as a file browser lists them, hidden ones marked.
  Future<List<BrowseEntry>> browse(String path) async => [
    for (final entry in await _call<List>(RemoteProtocol.fsBrowse, {
      'path': path,
    }))
      BrowseEntry.fromJson((entry as List).cast()),
  ];

  // --- Search and Git ----------------------------------------------------------

  Stream<Object> searchText(String root, IdeTextQuery query) => openStream(
    RemoteProtocol.searchText,
    {'root': root, 'query': textQueryToJson(query)},
  ).map((item) => searchItemFromJson(_map(item)));

  /// `git` there; [limit], [stdin] and [environment] as `runGit`'s.
  Future<IdeGitOutput> git(
    List<String> arguments, {
    required String cwd,
    int? limit,
    String? stdin,
    Map<String, String>? environment,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.gitRun, {
        'arguments': arguments,
        'cwd': cwd,
        'limit': ?limit,
        'stdin': ?stdin,
        'environment': ?environment,
      }),
    );
    if (result['truncated'] == true) {
      return IdeGitOutput.truncated(
        result['stdout'] as String? ?? '',
        result['stderr'] as String? ?? '',
      );
    }
    return IdeGitOutput(
      result['exitCode'] as int,
      result['stdout'] as String? ?? '',
      result['stderr'] as String? ?? '',
    );
  }

  /// The paths changed in the repository at [root]; '' for a change from a
  /// server that does not say where (one from before it did).
  Stream<String> watchRepository(String root) => openStream(
    RemoteProtocol.gitWatch,
    {'root': root},
  ).map((path) => path is String ? path : '');

  // --- Processes -------------------------------------------------------------

  RemoteProcessHandle _process(Map<String, Object?> started) {
    final id = started['id'] as int;
    final process = RemoteProcessHandle(
      id: id,
      pid: started['pid'] as int? ?? 0,
      write: (bytes) => peer.notifyOrRequest(RemoteProtocol.processWrite, {
        'id': id,
        'data': encodeBytes(bytes),
      }),
      closeStdin: () => peer
          .request(RemoteProtocol.processCloseStdin, {'id': id})
          .catchError((Object _) => null),
      kill: (force) => peer.notifyOrRequest(RemoteProtocol.processKill, {
        'id': id,
        'force': force,
      }),
    );
    _processes[id] = process;
    _flushEarly('process', id);
    if (peer.isClosed) process.exit(RemoteProcess.lostExitCode);
    return process;
  }

  /// Starts [executable] there, in the login shell's environment (under
  /// [environment]) when [login]. Optional [role] (e.g. `'lsp'`) and
  /// [serverId] enable server-side lifecycle management on newer servers
  /// while remaining ignored by older ones.
  Future<RemoteProcess> start(
    String executable,
    List<String> arguments, {
    String? cwd,
    Map<String, String>? environment,
    bool login = true,
    String? role,
    String? serverId,
  }) async => _process(
    _map(
      await peer.request(RemoteProtocol.processStart, {
        'executable': executable,
        'arguments': arguments,
        'cwd': ?cwd,
        'environment': ?environment,
        'login': login,
        'role': ?role,
        'serverId': ?serverId,
      }),
    ),
  );

  /// Runs [executable] there to its end, [stdin] its input.
  Future<IdeGitOutput> run(
    String executable,
    List<String> arguments, {
    String? cwd,
    Map<String, String>? environment,
    String? stdin,
    bool login = true,
    Future<void>? cancel,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.processRun, {
        'executable': executable,
        'arguments': arguments,
        'cwd': ?cwd,
        'environment': ?environment,
        'stdin': ?stdin,
        'login': login,
      }, cancel),
    );
    return IdeGitOutput(
      result['exitCode'] as int,
      result['stdout'] as String? ?? '',
      result['stderr'] as String? ?? '',
    );
  }

  // --- Claude Code -------------------------------------------------------------

  /// Starts Claude Code there with [arguments] in [cwd]: [settings] (flag
  /// settings with a key) written to a file only the user reads and given
  /// as `--settings`, the variables named in [cleared] set empty, then
  /// [environment] over its own. [core] `builtin` runs BaoCode's own core
  /// there instead (a server of before runs the CLI). Throws
  /// ClaudeUnavailable when the CLI is to run and is not installed there.
  Future<RemoteProcess> startClaude({
    required String cwd,
    required List<String> arguments,
    Map<String, Object?>? settings,
    List<String> cleared = const [],
    Map<String, String> environment = const {},
    String? core,
  }) async => _process(
    _map(
      await peer.request(RemoteProtocol.claudeStart, {
        'cwd': cwd,
        'arguments': arguments,
        'settings': ?settings,
        'cleared': cleared,
        'environment': environment,
        'core': ?core,
      }),
    ),
  );

  /// Where Claude Code is there; throws ClaudeUnavailable for nowhere.
  Future<String> locateClaude() => _call(RemoteProtocol.claudeLocate);

  /// Projects local user skills into a temporary `--add-dir` root on the
  /// host (see [RemoteProtocol.claudeStageSkills]). Without [skills], asks
  /// whether the server already holds an up-to-date directory for [hash].
  Future<({String? root, bool missing})> stageClaudeSkills({
    required String hash,
    List<StagedSkill>? skills,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.claudeStageSkills, {
        'hash': hash,
        if (skills != null)
          'skills': [for (final skill in skills) skill.toJson()],
      }),
    );
    return (
      root: result['root'] as String?,
      missing: result['missing'] == true,
    );
  }

  /// Null for older servers without this optional RPC or an unavailable CLI.
  Future<({bool latest, String version})?> claudeUpdate({
    bool check = false,
    bool? latest,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.claudeUpdate, {
          'check': check,
          'latest': ?latest,
        }),
      );
      if (result['version'] == null) return null;
      return (
        latest: result['latest'] as bool,
        version: result['version'] as String,
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Has the server download and install Claude Code where the user has
  /// none ([RemoteProtocol.claudeInstall]); [onProgress] is told the bytes
  /// so far of how many.
  Future<void> installClaude({
    void Function(int received, int size)? onProgress,
  }) async {
    await for (final event in openStream(RemoteProtocol.claudeInstall, {})) {
      if (event case {'received': final int received, 'size': final int size}) {
        onProgress?.call(received, size);
      }
    }
  }

  /// Sends [file], [build] downloaded here, for the server to install
  /// ([RemoteProtocol.claudeUpload]): for a host that cannot reach the
  /// downloads. Its path there.
  Future<String> uploadClaude(
    ClaudeBuild build,
    File file, {
    void Function(int sent, int size)? onProgress,
    int chunkSize = 1 << 20,
  }) async {
    final input = await file.open();
    try {
      var offset = 0;
      while (true) {
        final data = await input.read(chunkSize);
        final path = await _call<String?>(RemoteProtocol.claudeUpload, {
          'build': build.toJson(),
          'offset': offset,
          'data': encodeBytes(data),
        });
        offset += data.length;
        onProgress?.call(offset, build.size);
        if (path != null) return path;
        if (data.isEmpty) {
          throw const ClaudeDownloadFailed(
            'Claude Code was not uploaded whole',
            detail: 'The download here is shorter than the build.',
          );
        }
      }
    } finally {
      await input.close();
    }
  }

  Future<List<ClaudeProjectSummary>> claudeProjects() async => [
    for (final project in await _call<List>(RemoteProtocol.claudeProjects))
      ClaudeProjectSummary.fromJson(_map(project)),
  ];

  Future<List<Map<String, Object?>>> claudeHistory(String path) async => [
    for (final entry in await _call<List>(RemoteProtocol.claudeRead, {
      'path': path,
    }))
      _map(entry),
  ];

  /// Some of the session's conversation (see [ClaudeSessions.readPage]);
  /// all of it from a server before pages.
  Future<ClaudeHistoryPage> claudeHistoryPage(
    String path, {
    required int turns,
    String? before,
    int? bytes,
    int? maxSingleTurnBytes,
  }) async {
    final read = await _call<Object?>(RemoteProtocol.claudeRead, {
      'path': path,
      'turns': turns,
      'before': ?before,
      'bytes': ?bytes,
      'maxSingleTurnBytes': ?maxSingleTurnBytes,
    });
    if (read is List) {
      // Asked for the turns before some: it sent them all already.
      if (before != null) return const ClaudeHistoryPage([]);
      return ClaudeHistoryPage.whole([for (final entry in read) _map(entry)]);
    }
    return ClaudeHistoryPage.fromJson(_map(read));
  }

  /// What the session [id] kept of its goal (see [ClaudeSessions.goal]).
  Future<List<Map<String, Object?>>> claudeGoal(String id) async => [
    for (final entry in await _call<List>(RemoteProtocol.claudeGoal, {
      'id': id,
    }))
      _map(entry),
  ];

  /// Deletes session [id] on the host and returns any linked plugin session
  /// ids recorded in its markers (keyed by plugin id).
  Future<Map<String, List<String>>> claudeDelete(String id) async {
    final result = await _call<Object?>(RemoteProtocol.claudeDelete, {
      'id': id,
    });
    if (result case {'linkedPlugins': final Map raw}) {
      return {
        for (final MapEntry(:key, :value) in raw.entries)
          if (key is String && value is List)
            key: [
              for (final item in value)
                if (item is String && item.isNotEmpty) item,
            ],
      };
    }
    return const {};
  }

  /// Copies the session [id] into [into] (see [ClaudeSessions.fork]): the
  /// new session's file.
  Future<String> claudeFork(
    String id,
    String into, {
    String? before,
    String? title,
  }) => _call(RemoteProtocol.claudeFork, {
    'id': id,
    'into': into,
    'before': ?before,
    'title': ?title,
  });

  Future<String?> claudeUsageOffBy() => _call(RemoteProtocol.claudeUsageOffBy);

  /// Reads the raw JSONL transcript for [sessionId] under [cwd] on the remote
  /// host, returning `null` if the file does not exist or the server does not
  /// implement [RemoteProtocol.claudeReadRaw].
  ///
  /// When [maxBytes] is given, asks the server to return only the trailing
  /// bytes aligned to a complete line boundary, setting `truncated` to `true`
  /// when earlier lines were omitted. Older servers that ignore `maxBytes`
  /// return the whole file with `truncated: false`.
  Future<({String file, String text, bool truncated})?> claudeReadRaw(
    String cwd,
    String sessionId, {
    int? maxBytes,
  }) async {
    try {
      final result = await peer.request(RemoteProtocol.claudeReadRaw, {
        'cwd': cwd,
        'sessionId': sessionId,
        'maxBytes': ?maxBytes,
      });
      if (result == null) return null;
      final map = _map(result);
      return (
        file: map['file'] as String? ?? '',
        text: map['text'] as String? ?? '',
        truncated: map['truncated'] == true,
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Appends (or atomically replaces when [replace] is true) JSONL [lines] to
  /// [sessionId]'s transcript under [cwd] on the remote host. Returns `false`
  /// when the server does not implement [RemoteProtocol.claudeAppend].
  Future<bool> claudeAppend(
    String cwd,
    String sessionId,
    List<String> lines, {
    bool replace = false,
  }) async {
    try {
      await peer.request(RemoteProtocol.claudeAppend, {
        'cwd': cwd,
        'sessionId': sessionId,
        'lines': lines,
        if (replace) 'replace': true,
      });
      return true;
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return false;
      rethrow;
    }
  }

  // --- Remote tools ----------------------------------------------------------

  /// Executes `tool/read` on the remote host, isolated per [sessionId].
  /// Returns `null` when the server does not implement [RemoteProtocol.toolRead].
  Future<({List<Map<String, Object?>> content, String path, bool isError})?>
  toolRead({
    required String sessionId,
    required String filePath,
    String? cwd,
    int? offset,
    int? limit,
    String? pages,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolRead, {
          'sessionId': sessionId,
          'file_path': filePath,
          'cwd': ?cwd,
          'offset': ?offset,
          'limit': ?limit,
          'pages': ?pages,
        }, cancel),
      );
      return (
        content: _mapList(result['content']),
        path: result['path'] as String? ?? '',
        isError: result['isError'] == true,
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Executes `tool/edit` on the remote host, isolated per [sessionId].
  /// Returns `null` when the server does not implement
  /// [RemoteProtocol.toolEdit].
  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  toolEdit({
    required String sessionId,
    required String filePath,
    required String oldString,
    required String newString,
    String? cwd,
    bool replaceAll = false,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolEdit, {
          'sessionId': sessionId,
          'file_path': filePath,
          'old_string': oldString,
          'new_string': newString,
          'cwd': ?cwd,
          if (replaceAll) 'replace_all': true,
        }, cancel),
      );
      return (
        content: _mapList(result['content']),
        path: result['path'] as String? ?? '',
        isError: result['isError'] == true,
        created: result['created'] == true,
        originalFile: result['originalFile'] as String?,
        structuredPatch: _mapList(result['structuredPatch']),
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Executes `tool/write` on the remote host, isolated per [sessionId].
  /// Matches `WriteTool`: on new file `created` is `true`, `originalFile` is
  /// `null`, and `structuredPatch` is empty; on overwrite `created` is `false`
  /// with `originalFile` and `structuredPatch`. Returns `null` when the server
  /// does not implement [RemoteProtocol.toolWrite].
  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  toolWrite({
    required String sessionId,
    required String filePath,
    required String content,
    String? cwd,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolWrite, {
          'sessionId': sessionId,
          'file_path': filePath,
          'content': content,
          'cwd': ?cwd,
        }, cancel),
      );
      return (
        content: _mapList(result['content']),
        path: result['path'] as String? ?? '',
        isError: result['isError'] == true,
        created: result['created'] == true,
        originalFile: result['originalFile'] as String?,
        structuredPatch: _mapList(result['structuredPatch']),
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Executes `tool/bash` on the remote host, isolated per [sessionId].
  /// Returns `null` when the server does not implement [RemoteProtocol.toolBash].
  ///
  /// [timeout] is in milliseconds (foreground default `120000`, max `600000`;
  /// background default `1800000`, max `7200000`). Pass [cwd] for the
  /// project/initial working directory, and [workdir] (or [overrideCwd] with
  /// [cwd]) for a one-off explicit working directory override.
  ///
  /// When [runInBackground] is `true`, returns immediately with `status: 'running'`,
  /// `taskId`, `outputFile`, `pid`, and `exitCode: null`.
  Future<
    ({
      List<Map<String, Object?>> content,
      String output,
      String stdout,
      String stderr,
      int? exitCode,
      bool timedOut,
      bool interrupted,
      String cwd,
      String shellKind,
      bool isError,
      String? taskId,
      String? outputFile,
      String? status,
      int? pid,
    })?
  >
  toolBash({
    required String sessionId,
    required String command,
    String? cwd,
    String? workdir,
    bool overrideCwd = false,
    int? timeout,
    String? description,
    bool runInBackground = false,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolBash, {
          'sessionId': sessionId,
          'command': command,
          'cwd': ?cwd,
          'workdir': ?workdir,
          if (overrideCwd) 'overrideCwd': true,
          'timeout': ?timeout,
          'description': ?description,
          if (runInBackground) 'run_in_background': true,
        }, cancel),
      );
      return (
        content: _mapList(result['content']),
        output: result['output'] as String? ?? '',
        stdout: result['stdout'] as String? ?? '',
        stderr: result['stderr'] as String? ?? '',
        exitCode: result.containsKey('exitCode')
            ? result['exitCode'] as int?
            : (result['status'] == 'running' ? null : -1),
        timedOut: result['timedOut'] == true,
        interrupted: result['interrupted'] == true,
        cwd: result['cwd'] as String? ?? '',
        shellKind: result['shellKind'] as String? ?? '',
        isError: result['isError'] == true,
        taskId: result['task_id'] as String?,
        outputFile: result['output_file'] as String?,
        status: result['status'] as String?,
        pid: result['pid'] as int?,
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Stops a running background `tool/bash` task in [sessionId] (matching
  /// `TaskStopTool`, accepting either [taskId] or alias [shellId]). Returns
  /// `null` when the server does not implement [RemoteProtocol.toolTaskStop].
  Future<
    ({
      List<Map<String, Object?>> content,
      bool isError,
      String message,
      String taskId,
      String taskType,
      String command,
    })?
  >
  toolTaskStop({
    required String sessionId,
    String? taskId,
    String? shellId,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolTaskStop, {
          'sessionId': sessionId,
          'task_id': ?taskId,
          'shell_id': ?shellId,
        }, cancel),
      );
      return (
        content: _mapList(result['content']),
        isError: result['isError'] == true,
        message: result['message'] as String? ?? '',
        taskId: result['task_id'] as String? ?? '',
        taskType: result['task_type'] as String? ?? 'local_bash',
        command: result['command'] as String? ?? '',
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Resolves the shell on the remote host (and on Windows downloads/installs
  /// `bash-exe` when missing and [allowDownload] is true). Returns `null` when
  /// the server does not implement [RemoteProtocol.toolEnsureBash].
  Future<RemoteBashInfo?> toolEnsureBash({
    bool allowDownload = true,
    String? manifestUrl,
    Future<void>? cancel,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.toolEnsureBash, {
          if (!allowDownload) 'allowDownload': false,
          'manifestUrl': ?manifestUrl,
        }, cancel),
      );
      return _bashInfo(result);
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Uploads and installs a gzipped Windows `bash-exe` build on the remote
  /// host, chunking automatically when [gzippedBytes] exceeds [chunkSize].
  /// [sha256] is the hex SHA-256 of the compressed `.exe.gz`. Returns `null`
  /// when the server does not implement [RemoteProtocol.toolInstallBash].
  Future<RemoteBashInfo?> toolInstallBash({
    required String version,
    required String sha256,
    required List<int> gzippedBytes,
    int? unpackedSize,
    int chunkSize = 1 << 20,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
    try {
      final total = gzippedBytes.length;
      if (total <= chunkSize) {
        final result = _map(
          await peer.request(RemoteProtocol.toolInstallBash, {
            'version': version,
            'sha256': sha256,
            'dataBase64': encodeBytes(gzippedBytes),
            'unpackedSize': ?unpackedSize,
          }, cancel),
        );
        onProgress?.call(total, total);
        return _bashInfo(result);
      }
      final uploadId = newUuid();
      final totalChunks = (total + chunkSize - 1) ~/ chunkSize;
      Map<String, Object?>? last;
      var sentAny = false;
      try {
        for (var i = 0; i < totalChunks; i++) {
          final start = i * chunkSize;
          final end = (start + chunkSize).clamp(0, total);
          sentAny = true;
          last = _map(
            await peer.request(RemoteProtocol.toolInstallBash, {
              'uploadId': uploadId,
              'chunkIndex': i,
              'totalChunks': totalChunks,
              'version': version,
              'sha256': sha256,
              'unpackedSize': ?unpackedSize,
              'dataBase64': encodeBytes(gzippedBytes.sublist(start, end)),
              if (i == totalChunks - 1) 'finish': true,
            }, cancel),
          );
          onProgress?.call(end, total);
        }
      } on Object catch (error) {
        if (sentAny &&
            !peer.isClosed &&
            !_isMethodNotFound(error) &&
            error is! RpcClosed) {
          unawaited(
            peer
                .request(RemoteProtocol.toolInstallBash, {
                  'uploadId': uploadId,
                  'abort': true,
                })
                .catchError((Object _) => null),
          );
        }
        rethrow;
      }
      return _bashInfo(last!);
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Cancels any running `tool/bash` commands and releases tool state for
  /// [sessionId]. Silently ignored when the server does not implement
  /// [RemoteProtocol.toolCloseSession].
  Future<void> toolCloseSession(String sessionId) async {
    try {
      await _call<void>(RemoteProtocol.toolCloseSession, {
        'sessionId': sessionId,
      });
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return;
      rethrow;
    }
  }

  static RemoteBashInfo _bashInfo(Map<String, Object?> json) => (
    kind: json['kind'] as String? ?? '',
    executable: json['executable'] as String? ?? '',
    source: json['source'] as String? ?? '',
    note: json['note'] as String?,
    version: json['version'] as String?,
    needsUpload: json['needsUpload'] == true,
    arch: json['arch'] as String?,
    error: json['error'] as String?,
  );

  // --- Agent plugins ---------------------------------------------------------

  /// Queries remote plugin runtime readiness, synced host runtime hash, and
  /// synced plugin hashes.
  Future<Map<String, Object?>> pluginStatus() async =>
      _map(await peer.request(RemoteProtocol.pluginStatus));

  /// Ensures a plugin execution runtime is available on the remote host.
  ///
  /// Uses a fast [directProbeMs] direct probe first; when the host cannot reach
  /// the download directly, returns `{ready: false, needsUpload: true, target}`.
  Future<Map<String, Object?>> pluginEnsureRuntime({
    required String version,
    int directProbeMs = 4000,
    Map<String, String>? env,
    Future<void>? cancel,
  }) async => _map(
    await peer.request(RemoteProtocol.pluginEnsureRuntime, {
      'version': version,
      'directProbeMs': directProbeMs,
      if (env != null && env.isNotEmpty) 'env': env,
    }, cancel),
  );

  /// Begins a chunked upload of a `runtime`, `hostRuntime`, `plugin`, or
  /// `asset` file, returning its `uploadId`.
  Future<String> pluginUploadBegin({
    required String kind,
    required String fileName,
    required int size,
    String? id,
    String? version,
    String? destPath,
    String? sha256,
    String? sha512,
    bool installDeps = false,
    Future<void>? cancel,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.pluginUploadBegin, {
        'kind': kind,
        'fileName': fileName,
        'size': size,
        'id': ?id,
        'version': ?version,
        'destPath': ?destPath,
        'sha256': ?sha256,
        'sha512': ?sha512,
        if (installDeps) 'installDeps': true,
      }, cancel),
    );
    return result['uploadId'] as String;
  }

  /// Appends [data] bytes to an active upload [uploadId], returning total
  /// received bytes so far.
  Future<int> pluginUploadChunk(
    String uploadId,
    List<int> data, {
    Future<void>? cancel,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.pluginUploadChunk, {
        'uploadId': uploadId,
        'data': encodeBytes(data),
      }, cancel),
    );
    return result['received'] as int;
  }

  /// Commits (or aborts when [abort] is true) an active upload [uploadId],
  /// returning `{path, hash?, version?}` on commit.
  Future<Map<String, Object?>> pluginUploadCommit(
    String uploadId, {
    Map<String, String>? env,
    bool abort = false,
    Future<void>? cancel,
  }) async => _map(
    await peer.request(RemoteProtocol.pluginUploadCommit, {
      'uploadId': uploadId,
      if (env != null && env.isNotEmpty) 'env': env,
      if (abort) 'abort': true,
    }, cancel),
  );

  /// Starts a synced plugin on the remote host and returns a
  /// [RemotePluginProcess] backed by the existing stream protocol.
  Future<RemotePluginProcess> pluginStart({
    required String pluginId,
    required String entry,
    required String runtimeHash,
    Map<String, String>? env,
    List<String>? extraArgs,
  }) async {
    final started = _map(
      await peer.request(RemoteProtocol.pluginStart, {
        'pluginId': pluginId,
        'entry': entry,
        'runtimeHash': runtimeHash,
        if (env != null && env.isNotEmpty) 'env': env,
        if (extraArgs != null && extraArgs.isNotEmpty) 'extraArgs': extraArgs,
      }),
    );
    final streamId = started['streamId'] as int;
    final pid = started['pid'] as int? ?? 0;
    final stdout = StreamController<List<int>>();
    final stderr = StreamController<List<int>>();
    final exitCode = Completer<int>();
    var closed = false;

    void finish(int code) {
      if (exitCode.isCompleted) return;
      exitCode.complete(code);
      if (!stdout.isClosed) unawaited(stdout.close());
      if (!stderr.isClosed) unawaited(stderr.close());
    }

    final events = StreamController<Object?>();
    final sub = events.stream.listen(
      (item) {
        if (item is! Map) return;
        switch (item['type']) {
          case 'stdout':
            if (!stdout.isClosed) stdout.add(decodeBytes(item['data']));
          case 'stderr':
            if (!stderr.isClosed) stderr.add(decodeBytes(item['data']));
          case 'exit':
            finish(item['code'] as int? ?? 0);
        }
      },
      onError: (Object _) => finish(RemoteProcess.lostExitCode),
      onDone: () => finish(RemoteProcess.lostExitCode),
    );
    _streamOf(streamId).attach(events, () => _streams.remove(streamId));
    if (peer.isClosed) {
      finish(RemoteProcess.lostExitCode);
    }

    return RemotePluginProcess._(
      streamId: streamId,
      pid: pid,
      stdout: stdout.stream,
      stderr: stderr.stream,
      exitCode: exitCode.future,
      writeLine: (line) {
        if (closed || exitCode.isCompleted) return;
        pluginWrite(streamId, line);
      },
      close: () async {
        closed = true;
        if (!peer.isClosed) {
          await pluginClose(streamId).catchError((Object _) {});
          if (!peer.isClosed && _streams.containsKey(streamId)) {
            peer.notify(RemoteProtocol.streamCancel, {'stream': streamId});
          }
        }
        _streams.remove(streamId);
        await sub.cancel();
        if (!events.isClosed) unawaited(events.close());
        finish(RemoteProcess.lostExitCode);
      },
    );
  }

  /// Writes [line] to the stdin of the remote plugin stream [streamId].
  void pluginWrite(int streamId, String line) {
    peer.notifyOrRequest(RemoteProtocol.pluginWrite, {
      'streamId': streamId,
      'line': line,
    });
  }

  /// Stops and closes the remote plugin stream [streamId].
  Future<void> pluginClose(int streamId) =>
      _call<void>(RemoteProtocol.pluginClose, {'streamId': streamId});

  /// Computes the remote `ForeignBrief` payload (`{text?, autoMemoryDir?, files,
  /// skills}`) for [cwd] on the host, or `null` if the remote server does not
  /// implement [RemoteProtocol.pluginBrief].
  Future<Map<String, Object?>?> pluginBrief({
    required String cwd,
    List<String> additional = const [],
    bool readAdditional = false,
    Map<String, Object?> flagSettings = const {},
    String? skillsDirectory,
    bool ownPrompt = false,
  }) async {
    try {
      return _map(
        await peer.request(RemoteProtocol.pluginBrief, {
          'cwd': cwd,
          if (additional.isNotEmpty) 'additional': additional,
          if (readAdditional) 'readAdditional': true,
          if (flagSettings.isNotEmpty) 'flagSettings': flagSettings,
          if (skillsDirectory != null && skillsDirectory.isNotEmpty)
            'skillsDirectory': skillsDirectory,
          if (ownPrompt) 'ownPrompt': true,
        }),
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Opens (or replaces) a remote loopback HTTP MCP bridge session for [cwd],
  /// returning its session id (null when no servers are configured) and active
  /// HTTP endpoint descriptors, or `null` if the remote server does not
  /// implement [RemoteProtocol.pluginMcpOpen].
  Future<({String? sessionId, List<Map<String, Object?>> servers})?>
  pluginMcpOpen({
    String? sessionId,
    required String cwd,
    List<String> additional = const [],
    Map<String, Object?> flagSettings = const {},
    bool strict = false,
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String>? deniedRules,
    List<String> excludeServers = const [],
    Map<String, String>? env,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.pluginMcpOpen, {
          if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
          'cwd': cwd,
          if (additional.isNotEmpty) 'additional': additional,
          if (flagSettings.isNotEmpty) 'flagSettings': flagSettings,
          if (strict) 'strict': true,
          if (disabledServers.isNotEmpty)
            'disabledServers': disabledServers.toList(),
          if (disabledTools.isNotEmpty)
            'disabledTools': {
              for (final entry in disabledTools.entries)
                if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
            },
          if (deniedRules != null) 'deniedRules': deniedRules.toList(),
          if (excludeServers.isNotEmpty) 'excludeServers': excludeServers,
          if (env != null && env.isNotEmpty) 'env': env,
        }),
      );
      return (
        sessionId: result['sessionId'] as String?,
        servers: _mapList(result['servers']),
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Updates the active MCP disable filters for [sessionId], returning whether
  /// the session exists and its current enabled HTTP endpoint descriptors, or
  /// `null` if the remote server does not implement
  /// [RemoteProtocol.pluginMcpUpdateSwitches].
  Future<({bool found, List<Map<String, Object?>> servers})?>
  pluginMcpUpdateSwitches({
    required String sessionId,
    Map<String, Object?>? flagSettings,
    Set<String>? disabledServers,
    Map<String, Set<String>>? disabledTools,
    Set<String>? deniedRules,
  }) async {
    try {
      final result = _map(
        await peer.request(RemoteProtocol.pluginMcpUpdateSwitches, {
          'sessionId': sessionId,
          'flagSettings': ?flagSettings,
          if (disabledServers != null)
            'disabledServers': disabledServers.toList(),
          if (disabledTools != null)
            'disabledTools': {
              for (final entry in disabledTools.entries)
                if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
            },
          if (deniedRules != null) 'deniedRules': deniedRules.toList(),
        }),
      );
      return (
        found: result['found'] != false,
        servers: _mapList(result['servers']),
      );
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return null;
      rethrow;
    }
  }

  /// Closes the remote MCP bridge session [sessionId] and all of its upstream
  /// connections. Silently ignored when the server does not implement
  /// [RemoteProtocol.pluginMcpClose].
  Future<void> pluginMcpClose(String sessionId) async {
    try {
      await _call<void>(RemoteProtocol.pluginMcpClose, {
        'sessionId': sessionId,
      });
    } on Object catch (error) {
      if (_isMethodNotFound(error)) return;
      rethrow;
    }
  }

  static bool _isMethodNotFound(Object error) =>
      (error is RemoteException &&
          (error.code == RpcError.methodNotFound ||
              error.message.startsWith('No such method:'))) ||
      (error is RpcError && error.code == RpcError.methodNotFound);

  static List<Map<String, Object?>> _mapList(Object? raw) => switch (raw) {
    final List list => [
      for (final item in list)
        if (item is Map) item.cast<String, Object?>(),
    ],
    _ => const [],
  };

  // --- Review ----------------------------------------------------------------

  /// The review store of the files there.
  Future<ReviewStore?> openReview() async {
    final opened = await peer.request(RemoteProtocol.reviewOpen, const {});
    if (opened is! Map) return null;
    return RemoteReviewStore(peer, opened['id'] as int);
  }

  // --- Terminals -------------------------------------------------------------

  /// The user's shell there (or [shell]) on a terminal in [cwd]; [nonce]
  /// the shell integration's, else one of the server's.
  Future<RemotePty> startPty({
    required String cwd,
    int columns = 80,
    int rows = 24,
    bool shellIntegration = true,
    List<String>? shell,
    String? locale,
    String? version,
    String? nonce,
    Map<String, String>? environment,
  }) async {
    final started = _map(
      await peer.request(RemoteProtocol.ptyStart, {
        'cwd': cwd,
        if (environment != null && environment.isNotEmpty)
          'environment': environment,
        'columns': columns,
        'rows': rows,
        'shellIntegration': shellIntegration,
        'shell': ?shell,
        'locale': ?locale,
        'version': ?version,
        'nonce': ?nonce,
        'flow': true,
      }),
    );
    final id = started['id'] as int;
    final pty = RemotePty._(
      this,
      id,
      pid: started['pid'] as int? ?? 0,
      executable: started['executable'] as String? ?? '',
      arguments: (started['arguments'] as List? ?? const []).cast(),
      nonce: started['nonce'] as String? ?? '',
    );
    pty._flow = started['flow'] == true;
    _ptys[id] = pty;
    if (mux case final transport?) {
      try {
        final channel = await transport.attachPty(id);
        pty._attachMux(channel);
      } on Object {
        // Fall back transparently to JSON-RPC PTY notifications.
      }
    }
    _flushEarly('pty', id);
    if (peer.isClosed) pty._exit(RemoteProcess.lostExitCode);
    return pty;
  }

  /// The shell a terminal starts with there, and the shells it has.
  Future<({List<String> shell, List<String> shells})> ptyProfiles() async {
    final result = _map(await peer.request(RemoteProtocol.ptyProfiles));
    return (
      shell: (result['shell'] as List? ?? const []).cast<String>(),
      shells: (result['shells'] as List? ?? const []).cast<String>(),
    );
  }

  // --- Language servers ------------------------------------------------------

  /// Where [command] is there; [packages] the registry's packages that may
  /// install it.
  Future<LspServerLocation> locateLanguageServer(
    String command, {
    String? masonPackage,
    List<MasonPackage> packages = const [],
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.lspLocate, {
        'command': command,
        'masonPackage': ?masonPackage,
        'packages': [for (final package in packages) package.toJson()],
      }),
    );
    if (result['found'] case final String executable) {
      return LspServerFound(executable);
    }
    return LspServerMissing(
      package: result['package'] as String?,
      missingRuntime: result['missingRuntime'] as String?,
    );
  }

  /// Installs [package] there; its progress lines go to [onProgress].
  Future<void> installLanguageServer(
    MasonPackage package, {
    void Function(String message)? onProgress,
  }) async {
    await for (final line in openStream(RemoteProtocol.lspInstall, {
      'package': package.name,
      'packages': [package.toJson()],
    })) {
      if (line is String) onProgress?.call(line);
    }
  }

  Future<List<String>> installedLanguageServers() async =>
      (await _call<List>(RemoteProtocol.lspInstalled)).cast();

  Future<void> uninstallLanguageServer(String package) =>
      _call(RemoteProtocol.lspUninstall, {'package': package});

  // --- Port forwarding -------------------------------------------------------

  /// A port there whose connections go to [localPort] here (on
  /// [localHost]): [remotePort], when given (failing where it is taken),
  /// else any.
  Future<RemoteForward> forward(
    int localPort, {
    String localHost = '127.0.0.1',
    int? remotePort,
  }) async {
    final result = _map(
      await peer.request(RemoteProtocol.tcpListen, {'port': ?remotePort}),
    );
    final id = result['id'] as int;
    final forward = RemoteForward._(this, id, result['port'] as int, localPort);
    _forwards[id] = forward;
    _localHosts[id] = localHost;
    return forward;
  }

  final Map<int, String> _localHosts = {};

  /// The ports there forwarded here ([forward]).
  Iterable<int> get forwardedPorts =>
      _forwards.values.map((forward) => forward.remotePort);

  /// A connection to [port] of the remote host (on its [host]).
  Future<RemoteTunnel> connectTcp(int port, {String host = '127.0.0.1'}) async {
    if (mux case final transport?) {
      try {
        final channel = await transport.connectTunnel(host, port);
        return RemoteTunnel._mux(this, channel);
      } on Object {
        // Fall back transparently to JSON-RPC TCP relay.
      }
    }
    final result = _map(
      await peer.request(RemoteProtocol.tcpConnect, {
        'host': host,
        'port': port,
      }),
    );
    final conn = result['conn'] as int;
    final tunnel = _tunnels[conn] = RemoteTunnel._(this, conn);
    for (final data in _pendingData.remove(conn) ?? const <Uint8List>[]) {
      tunnel._receive(data);
    }
    if (_closedEarly.remove(conn)) tunnel._ended();
    return tunnel;
  }

  Future<void> _openForwarded(int listener, int conn) async {
    final forward = _forwards[listener];
    if (forward == null) {
      peer.notify(RemoteProtocol.tcpClose, {'conn': conn});
      return;
    }
    final Socket socket;
    try {
      socket = await Socket.connect(
        _localHosts[listener] ?? '127.0.0.1',
        forward.localPort,
      );
    } on Object {
      peer.notify(RemoteProtocol.tcpClose, {'conn': conn});
      return;
    }
    if (_closedEarly.remove(conn) || peer.isClosed) {
      socket.destroy();
      return;
    }
    _sockets[conn] = socket;
    // Reset by the other end: told by listen's onError.
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    for (final data in _pendingData.remove(conn) ?? const <Uint8List>[]) {
      socket.add(data);
    }
    socket.listen(
      (data) => peer.notify(RemoteProtocol.tcpData, {
        'conn': conn,
        'data': encodeBytes(data),
      }),
      onError: (Object _) => _closeSocket(conn),
      onDone: () => _closeSocket(conn),
    );
  }

  void _closeSocket(int conn) {
    final socket = _sockets.remove(conn);
    if (socket == null) return;
    socket.destroy();
    peer.notify(RemoteProtocol.tcpClose, {'conn': conn});
  }

  /// Asks the server to end, with everything it runs; then closes.
  Future<void> shutdown() async {
    if (peer.isClosed) return;
    try {
      await peer
          .request(RemoteProtocol.shutdown)
          .timeout(const Duration(seconds: 3));
    } on Object {
      // Gone already, or going.
    }
    peer.close();
  }
}

/// An item of a stream, kept until the stream has a listener.
class _ClientDigestSink implements Sink<crypto.Digest> {
  _ClientDigestSink(this._onDigest);

  final void Function(crypto.Digest digest) _onDigest;

  @override
  void add(crypto.Digest data) => _onDigest(data);

  @override
  void close() {}
}

class _StreamEvent {
  const _StreamEvent.data(this.data) : error = null, done = false;
  const _StreamEvent.error(Object this.error) : data = null, done = false;
  const _StreamEvent.done() : data = null, error = null, done = true;

  final Object? data;
  final Object? error;
  final bool done;
}

/// A stream's items as they come: given to its controller once attached,
/// kept until then.
class _ClientStream {
  StreamController<Object?>? _controller;
  void Function()? _onDone;
  final List<_StreamEvent> _early = [];

  void attach(StreamController<Object?> controller, void Function() onDone) {
    _controller = controller;
    _onDone = onDone;
    for (final event in _early) {
      _deliver(event);
    }
    _early.clear();
  }

  void add(_StreamEvent event) {
    if (_controller == null) {
      _early.add(event);
    } else {
      _deliver(event);
    }
  }

  void _deliver(_StreamEvent event) {
    final controller = _controller!;
    if (controller.isClosed) return;
    if (event.error case final error?) {
      controller.addError(error);
      _onDone?.call();
      unawaited(controller.close());
    } else if (event.done) {
      _onDone?.call();
      unawaited(controller.close());
    } else {
      controller.add(event.data);
    }
  }
}
