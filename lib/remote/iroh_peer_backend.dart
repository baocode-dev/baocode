import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_link/blob.dart' hide hexToBytes;
import 'package:bao_link/v3.dart';
// `bao_proto` is a workspace package transitively referenced through `bao_link`.
// ignore: depend_on_referenced_packages
import 'package:bao_proto/bao_proto.dart' as pb;
import 'package:bao_remote/client.dart';

import 'remote_host_broker.dart';

/// Structured error raised by [IrohPeerConnector] and [IrohPeerBackend].
final class IrohPeerConnectException implements Exception {
  const IrohPeerConnectException(
    this.code,
    this.message, {
    this.requiredCapability = '',
  });

  final pb.ErrorCode code;
  final String message;
  final String requiredCapability;

  bool get isPermanent => switch (code) {
    pb.ErrorCode.ERROR_CODE_REVOKED ||
    pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED ||
    pb.ErrorCode.ERROR_CODE_REJECTED ||
    pb.ErrorCode.ERROR_CODE_UNPAIRED ||
    pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED ||
    pb.ErrorCode.ERROR_CODE_UNSUPPORTED => true,
    _ => false,
  };

  @override
  String toString() => 'IrohPeerConnectException(${code.name}): $message';
}

/// Local `baocode-server` artifact supplied by peer A when peer B responds with
/// `SERVER_CACHE_TIER_NEED_UPLOAD`.
final class LocalServerBinaryArtifact {
  const LocalServerBinaryArtifact({
    required this.version,
    required this.platform,
    required this.sha256Hex,
    required this.totalSize,
    required this.openFromOffset,
    this.filename,
  });

  factory LocalServerBinaryArtifact.fromFile({
    required String version,
    required String platform,
    required File file,
    required String sha256Hex,
    int? totalSize,
  }) => LocalServerBinaryArtifact(
    version: version,
    platform: platform,
    sha256Hex: sha256Hex.toLowerCase(),
    totalSize: totalSize ?? file.lengthSync(),
    openFromOffset: (offset) => file.openRead(offset),
    filename: ServerBinaryCacheResolver.binaryFileName(platform),
  );

  final String version;
  final String platform;
  final String sha256Hex;
  final int totalSize;
  final Stream<List<int>> Function(int offset) openFromOffset;
  final String? filename;
}

/// Factory returning a live [V3Peer] connected to [peerId].
typedef IrohV3PeerFactory = Future<V3Peer> Function(
  String peerId, {
  void Function(String message)? onProgress,
});

/// Supplies a local/offline `baocode-server` binary for upload to peer B.
typedef LocalServerBinaryProvider = Future<LocalServerBinaryArtifact?> Function(
  String version,
  String platform,
);

/// Bridges `baocode/v3` `STREAM_KIND_RAW_TUNNEL` streams to [MuxTransport] via
/// a private per-instance loopback listener authenticated by a random token so
/// [RemoteClient] receives standard [MuxPtyChannel], [MuxProcChannel],
/// [MuxTunnelChannel], and [MuxBlobRead] handles without changing `bao_remote`.
final class IrohPeerMuxClient implements MuxTransport {
  IrohPeerMuxClient._({
    required this.v3Peer,
    required this.sessionId,
    required this._server,
    required this._localToken,
  }) : _local = TcpMuxClient(port: _server.port, token: _localToken) {
    _server.listen(
      (socket) => unawaited(_handleLocalSocket(socket)),
      onError: (Object _) {},
    );
  }

  static Future<IrohPeerMuxClient> start({
    required V3Peer v3Peer,
    required String sessionId,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final token = _generateToken();
    return IrohPeerMuxClient._(
      v3Peer: v3Peer,
      sessionId: sessionId,
      server: server,
      localToken: token,
    );
  }

  final V3Peer v3Peer;
  final String sessionId;
  final ServerSocket _server;
  final String _localToken;
  final TcpMuxClient _local;
  final Set<Socket> _localSockets = {};
  final Set<V3RawStream> _rawStreams = {};
  bool _closed = false;

  static final Random _rng = Random.secure();

  static String _generateToken() =>
      bytesToHexLower([for (var i = 0; i < 16; i++) _rng.nextInt(256)]);

  Future<void> _handleLocalSocket(Socket socket) async {
    if (_closed) {
      socket.destroy();
      return;
    }
    _localSockets.add(socket);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));

    final reader = MuxByteReader(socket);
    V3RawStream? remoteStream;
    try {
      final header = await reader.readLine();
      final parts = header.split(' ');
      if (parts.length < 2 || !MuxProtocol.tokensEqual(parts[0], _localToken)) {
        return;
      }
      final kind = parts[1];
      final opened = await _openRemoteForCommand(kind, parts);
      remoteStream = opened.$1;
      final remoteReader = opened.$2;
      final ack = opened.$3;
      if (!ack.ok) {
        final msg = ack.error.message.isEmpty
            ? ack.error.code.name
            : ack.error.message;
        socket.add(utf8.encode('ERR $msg\n'));
        await socket.flush().catchError((Object _) {});
        await remoteReader.cancel();
        remoteStream.reset();
        return;
      }

      // Blob streams carry ServerMux's own `OK ...` header line verbatim.
      if (kind != MuxProtocol.kindBlob) {
        socket.add(utf8.encode('OK\n'));
        await socket.flush().catchError((Object _) {});
      }

      reader.handoff();
      remoteReader.handoff();
      await _bridge(socket, reader.rest, remoteStream, remoteReader.rest);
      await remoteReader.cancel();
    } on Object catch (error) {
      try {
        socket.add(utf8.encode('ERR $error\n'));
        await socket.flush().catchError((Object _) {});
      } on Object {
        // Socket may already be closed.
      }
      remoteStream?.reset();
    } finally {
      if (remoteStream != null) _rawStreams.remove(remoteStream);
      await reader.cancel();
      _localSockets.remove(socket);
      socket.destroy();
    }
  }

  Future<(V3RawStream, V3RawStreamReader, pb.RawTunnelAck)>
  _openRemoteForCommand(String kind, List<String> parts) async {
    switch (kind) {
      case MuxProtocol.kindPty:
        if (parts.length != 3) throw const FormatException('bad_pty_args');
        return _openProtoTunnel(
          pb.RawTunnelOpen(
            pty: pb.RawPtyHeader(sessionId: sessionId, ptyId: parts[2]),
          ),
          priority: pb.QuicPriority.QUIC_PRIORITY_HIGH,
        );
      case MuxProtocol.kindProc:
        if (parts.length != 3) throw const FormatException('bad_proc_args');
        return _openProtoTunnel(
          pb.RawTunnelOpen(
            proc: pb.RawProcHeader(sessionId: sessionId, procId: parts[2]),
          ),
          priority: pb.QuicPriority.QUIC_PRIORITY_NORMAL,
        );
      case MuxProtocol.kindTunnel:
        if (parts.length != 5) throw const FormatException('bad_tunnel_args');
        final mode = parts[2];
        if (mode == MuxProtocol.tunnelConnect) {
          final port = int.parse(parts[4]);
          return _openProtoTunnel(
            pb.RawTunnelOpen(
              tunnel: pb.RawTunnelHeader(
                sessionId: sessionId,
                mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
                targetHost: parts[3],
                targetPort: port,
              ),
            ),
            priority: pb.QuicPriority.QUIC_PRIORITY_NORMAL,
          );
        } else if (mode == MuxProtocol.tunnelClaim) {
          return _openProtoTunnel(
            pb.RawTunnelOpen(
              tunnel: pb.RawTunnelHeader(
                sessionId: sessionId,
                mode: pb.RawTunnelHeader_Mode.MODE_ACCEPT_LISTENER,
                listenerId: '${parts[3]}:${parts[4]}',
              ),
            ),
            priority: pb.QuicPriority.QUIC_PRIORITY_NORMAL,
          );
        }
        throw FormatException('bad_tunnel_mode: $mode');
      case MuxProtocol.kindBlob:
        if (parts.length < 6) throw const FormatException('bad_blob_args');
        final op = parts[2];
        if (op == MuxProtocol.blobWrite && parts.length < 7) {
          throw const FormatException('bad_blob_write_args');
        }
        final path = MuxProtocol.decodePath(parts[3]);
        final offset = int.parse(parts[4]);
        final length = int.parse(parts[5]);
        final meta = <String, Object?>{
          'sessionId': sessionId,
          'op': op,
          'path': path,
          'offset': offset,
          'length': length,
          if (op == MuxProtocol.blobWrite) 'expectedSha256': parts[6],
        };
        return _openExtTunnel(
          RawTunnelExtKind.blob,
          meta,
          priority: pb.QuicPriority.QUIC_PRIORITY_LOW,
        );
      default:
        throw FormatException('unknown_kind: $kind');
    }
  }

  Future<(V3RawStream, V3RawStreamReader, pb.RawTunnelAck)> _openProtoTunnel(
    pb.RawTunnelOpen open, {
    required pb.QuicPriority priority,
  }) async {
    final incoming = await v3Peer.openRawTunnelStream(
      priority: priority,
      raw: true,
    );
    final raw = (incoming as V3IncomingRawStream).stream;
    _rawStreams.add(raw);
    final reader = V3RawStreamReader(raw);
    try {
      await raw.write(encodeLengthPrefixedFrame(open.writeToBuffer()));
      final ackBytes = await reader.readLengthPrefixedFrame();
      final ack = pb.RawTunnelAck.fromBuffer(ackBytes);
      return (raw, reader, ack);
    } on Object {
      _rawStreams.remove(raw);
      await reader.cancel();
      raw.reset();
      rethrow;
    }
  }

  Future<(V3RawStream, V3RawStreamReader, pb.RawTunnelAck)> _openExtTunnel(
    int extKind,
    Map<String, Object?> meta, {
    required pb.QuicPriority priority,
  }) async {
    final incoming = await v3Peer.openRawTunnelStream(
      priority: priority,
      raw: true,
    );
    final raw = (incoming as V3IncomingRawStream).stream;
    _rawStreams.add(raw);
    final reader = V3RawStreamReader(raw);
    try {
      await raw.write(encodeRawTunnelExtHeader(extKind, meta));
      final ackBytes = await reader.readLengthPrefixedFrame();
      final ack = pb.RawTunnelAck.fromBuffer(ackBytes);
      return (raw, reader, ack);
    } on Object {
      _rawStreams.remove(raw);
      await reader.cancel();
      raw.reset();
      rethrow;
    }
  }

  Future<void> _bridge(
    Socket local,
    Stream<Uint8List> localIn,
    V3RawStream remote,
    Stream<Uint8List> remoteIn,
  ) async {
    final done = Completer<void>();
    var localHalfDone = false;
    var remoteHalfDone = false;
    var aborted = false;

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final toRemote = localIn.listen(
      (chunk) {
        if (aborted || chunk.isEmpty) return;
        unawaited(remote.write(chunk).catchError((Object _) => finish()));
      },
      onDone: () {
        localHalfDone = true;
        if (aborted) return;
        unawaited(
          remote.finish().catchError((Object _) {}).then((_) {
            if (remoteHalfDone) finish();
          }),
        );
      },
      onError: (Object _) {
        aborted = true;
        finish();
      },
    );

    final toLocal = remoteIn.listen(
      (chunk) {
        if (aborted || chunk.isEmpty) return;
        try {
          local.add(chunk);
        } on Object {
          aborted = true;
          finish();
        }
      },
      onDone: () {
        remoteHalfDone = true;
        if (aborted) return;
        unawaited(
          local.flush().catchError((Object _) {}).then((_) async {
            await local.close().catchError((Object _) {});
            if (localHalfDone) finish();
          }),
        );
      },
      onError: (Object _) {
        aborted = true;
        finish();
      },
    );

    await done.future;
    await toRemote.cancel();
    await toLocal.cancel();
  }

  Stream<Uint8List> _trackedRest(V3RawStream raw, V3RawStreamReader reader) {
    final controller = StreamController<Uint8List>();
    late final StreamSubscription<Uint8List> sub;
    void cleanup() {
      _rawStreams.remove(raw);
      unawaited(reader.cancel());
    }

    sub = reader.rest.listen(
      (chunk) {
        if (!controller.isClosed) controller.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (!controller.isClosed) controller.addError(error, stack);
      },
      onDone: () {
        cleanup();
        if (!controller.isClosed) unawaited(controller.close());
      },
    );
    controller.onCancel = () async {
      await sub.cancel();
      cleanup();
    };
    return controller.stream;
  }

  /// Opens a direct [V3RawStream] carrying a canonical [pb.RawTunnelOpen]
  /// header, returning the hand-off byte stream after verifying `RawTunnelAck`.
  /// Useful for zero-hop TCP half-close tunnels and SSH jump streams.
  Future<({V3RawStream stream, Stream<Uint8List> bytes, String boundAddr})>
  openDirectTunnel(
    pb.RawTunnelOpen open, {
    pb.QuicPriority priority = pb.QuicPriority.QUIC_PRIORITY_NORMAL,
  }) async {
    final (raw, reader, ack) = await _openProtoTunnel(open, priority: priority);
    if (!ack.ok) {
      _rawStreams.remove(raw);
      await reader.cancel();
      raw.reset();
      throw IrohPeerConnectException(
        ack.error.code,
        ack.error.message,
        requiredCapability: ack.error.requiredCapability,
      );
    }
    reader.handoff();
    return (
      stream: raw,
      bytes: _trackedRest(raw, reader),
      boundAddr: ack.boundAddr,
    );
  }

  /// Opens a raw single-hop SSH jump stream for an approved [tunnelId].
  Future<({V3RawStream stream, Stream<Uint8List> bytes, String boundAddr})>
  openSshJumpStream(String tunnelId) async {
    final (raw, reader, ack) = await _openExtTunnel(RawTunnelExtKind.sshJump, {
      'tunnelId': tunnelId,
    }, priority: pb.QuicPriority.QUIC_PRIORITY_NORMAL);
    if (!ack.ok) {
      _rawStreams.remove(raw);
      await reader.cancel();
      raw.reset();
      throw IrohPeerConnectException(
        ack.error.code,
        ack.error.message,
        requiredCapability: ack.error.requiredCapability,
      );
    }
    reader.handoff();
    return (
      stream: raw,
      bytes: _trackedRest(raw, reader),
      boundAddr: ack.boundAddr,
    );
  }

  @override
  Future<MuxPtyChannel> attachPty(int ptyId) => _local.attachPty(ptyId);

  @override
  Future<MuxProcChannel> attachProc(int procId) => _local.attachProc(procId);

  @override
  Future<MuxTunnelChannel> connectTunnel(String host, int port) =>
      _local.connectTunnel(host, port);

  @override
  Future<MuxTunnelChannel> claimTunnel(int listenerId, int connId) =>
      _local.claimTunnel(listenerId, connId);

  @override
  Future<MuxBlobRead> readBlob(
    String path, {
    int offset = 0,
    int length = -1,
  }) => _local.readBlob(path, offset: offset, length: length);

  @override
  Future<String> writeBlob(
    String path,
    Stream<List<int>> data, {
    required int length,
    int offset = 0,
    String? expectedSha256,
  }) => _local.writeBlob(
    path,
    data,
    length: length,
    offset: offset,
    expectedSha256: expectedSha256,
  );

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final raw in [..._rawStreams]) {
      raw.reset();
    }
    _rawStreams.clear();
    for (final socket in [..._localSockets]) {
      socket.destroy();
    }
    _localSockets.clear();
    await _server.close();
  }
}

/// Live peer-to-peer [RemoteTransportConnection] backed by `V3Peer` and
/// `STREAM_KIND_RAW_TUNNEL` (#1130).
final class IrohPeerBackend implements RemoteTransportConnection {
  IrohPeerBackend._({
    required this.host,
    required this.peerId,
    required this.sessionId,
    required this.v3Peer,
    required this.client,
    required this.hello,
    required this.brokerHello,
    required this.cacheTier,
    required this.muxClient,
    required this._rpcStream,
    required this._rpcReader,
    required this._rpcSub,
    required this._linesController,
    required this._connector,
    this.healthCheckInterval,
  }) {
    unawaited(
      v3Peer.connection.closed.then((reason) {
        if (_closed) return;
        _setLinkDown(V3ClosedException(reason));
        unawaited(_tryReconnect());
      }),
    );
    _startHealthMonitor();
  }

  @override
  final String host;
  final String peerId;
  final String sessionId;
  final V3Peer v3Peer;
  @override
  final RemoteClient client;
  @override
  final RemoteHello hello;
  final pb.RemoteHello brokerHello;
  final pb.ServerCacheTier cacheTier;
  final IrohPeerMuxClient? muxClient;

  final V3RawStream _rpcStream;
  final V3RawStreamReader _rpcReader;
  final StreamSubscription<String> _rpcSub;
  final StreamController<String> _linesController;
  final IrohPeerConnector _connector;
  final Duration? healthCheckInterval;

  final _done = Completer<void>();
  final _changes = StreamController<void>.broadcast();
  final StringBuffer _log = StringBuffer();
  Timer? _healthTimer;

  bool _linked = true;
  bool _stalled = false;
  DateTime? _retryAt;
  Object? _lastError;
  RemoteTransportConnection? _replacement;
  bool _closed = false;
  bool _reconnecting = false;

  @override
  Future<void> get done => _done.future;

  @override
  bool get linked => _linked;

  @override
  bool get stalled => _stalled;

  @override
  DateTime? get retryAt => _retryAt;

  @override
  Object? get lastError => _lastError;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  String get log => _log.toString();

  void _appendLog(String line) {
    _log.writeln(line);
  }

  void _emitChange() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void _setLinkDown(Object error) {
    if (!_linked && _lastError == error) return;
    _linked = false;
    _lastError = error;
    _appendLog('link down: $error');
    _emitChange();
  }

  void _startHealthMonitor() {
    final interval = healthCheckInterval;
    if (interval == null || interval <= Duration.zero) return;
    _healthTimer = Timer.periodic(interval, (_) {
      if (_closed || !_linked) return;
      unawaited(
        v3Peer.ping().catchError((Object error) {
          if (!_closed) {
            _setLinkDown(error);
            unawaited(_tryReconnect());
          }
          return Duration.zero;
        }),
      );
    });
  }

  Future<void> _tryReconnect() async {
    if (_closed || _reconnecting || _stalled) return;
    _reconnecting = true;
    try {
      final next = await _connector.connect(host, interactive: false);
      if (_closed) {
        await next.close();
        return;
      }
      _replacement = next;
      _linked = false;
      _retryAt = null;
      _emitChange();
      await _finishDone();
    } on Object catch (error) {
      _lastError = error;
      _appendLog('reconnect failed: $error');
      if (_connector.isPermanentFailure(error)) {
        _stalled = true;
        _retryAt = null;
      } else {
        _retryAt = DateTime.now().add(const Duration(seconds: 2));
      }
      _emitChange();
    } finally {
      _reconnecting = false;
    }
  }

  /// Requests a single-hop SSH jump approval over `remote.sshJump`.
  Future<pb.SshJumpResponse> requestSshJump(pb.SshJumpRequest request) async {
    final response = await v3Peer.callRpc(
      RemoteBrokerMethods.sshJump,
      request.writeToBuffer(),
    );
    return pb.SshJumpResponse.fromBuffer(response.payload);
  }

  /// Opens a direct [V3RawStream] carrying [open] (`pty`, `proc`, `tunnel`).
  Future<({V3RawStream stream, Stream<Uint8List> bytes, String boundAddr})>
  openRawTunnel(
    pb.RawTunnelOpen open, {
    pb.QuicPriority priority = pb.QuicPriority.QUIC_PRIORITY_NORMAL,
  }) async {
    final mux = muxClient;
    if (mux == null) {
      throw const IrohPeerConnectException(
        pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
        'Raw mux is not active on this connection',
      );
    }
    return mux.openDirectTunnel(open, priority: priority);
  }

  /// Opens an approved single-hop SSH jump raw stream using [tunnelId].
  Future<({V3RawStream stream, Stream<Uint8List> bytes, String boundAddr})>
  openSshJumpStream(String tunnelId) async {
    final mux = muxClient;
    if (mux == null) {
      throw const IrohPeerConnectException(
        pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
        'Raw mux is not active on this connection',
      );
    }
    return mux.openSshJumpStream(tunnelId);
  }

  @override
  RemoteTransportConnection? takeReplacement() {
    final next = _replacement;
    _replacement = null;
    return next;
  }

  @override
  Future<void> retryNow() async {
    if (_closed || _linked) return;
    _stalled = false;
    _retryAt = null;
    await _tryReconnect();
  }

  Future<void> _finishDone() async {
    if (_done.isCompleted) return;
    _done.complete();
    _healthTimer?.cancel();
    _healthTimer = null;
    await _rpcSub.cancel();
    await _rpcReader.cancel();
    _rpcStream.reset();
    if (!_linesController.isClosed) {
      await _linesController.close();
    }
    client.peer.close();
    await muxClient?.close();
    if (!_changes.isClosed) {
      unawaited(_changes.close());
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _healthTimer?.cancel();
    _healthTimer = null;
    final unconsumed = _replacement;
    _replacement = null;
    if (unconsumed != null) {
      await unconsumed.close();
    }
    if (!v3Peer.isClosed) {
      try {
        await v3Peer
            .callRpc(
              RemoteBrokerMethods.closeSession,
              Uint8List.fromList(
                utf8.encode(jsonEncode({'sessionId': sessionId})),
              ),
              timeout: const Duration(seconds: 2),
            )
            .catchError(
              (_) => V3RpcResponse(
                requestId: 0,
                payload: Uint8List(0),
                clientOpId: Uint8List(0),
                traceId: '',
                envelope: pb.FrameEnvelope(),
              ),
            );
      } on Object {
        // Best-effort graceful close.
      }
    }
    await _finishDone();
    await v3Peer.close();
  }
}

/// Pluggable [RemoteHostConnector] for `peer:<peerId>` hosts over Protocol v3
/// (`V3Peer` + `STREAM_KIND_RAW_TUNNEL` + `STREAM_KIND_BLOB`).
final class IrohPeerConnector extends RemoteHostConnector {
  IrohPeerConnector({
    required this.peerFactory,
    this.serverVersion = '1.0.0',
    this.targetPlatform,
    this.serverBinaryProvider,
    this.preferRawMux = true,
    this.healthCheckInterval,
    this.openTimeout = const Duration(seconds: 15),
    this.projectRoot = '',
  });

  final IrohV3PeerFactory peerFactory;
  final String serverVersion;
  final String? targetPlatform;
  final LocalServerBinaryProvider? serverBinaryProvider;
  final bool preferRawMux;
  final Duration? healthCheckInterval;
  final Duration openTimeout;
  final String projectRoot;

  static final Random _rng = Random.secure();

  static String _newSessionId() =>
      bytesToHexLower([for (var i = 0; i < 16; i++) _rng.nextInt(256)]);

  @override
  bool supports(String host) => RemoteTarget.isPeer(host);

  @override
  bool isPermanentFailure(Object error) {
    if (error is IrohPeerConnectException) return error.isPermanent;
    if (error is V3ProtocolException) {
      return IrohPeerConnectException(error.code, error.message).isPermanent;
    }
    return false;
  }

  @override
  Future<RemoteTransportConnection> connect(
    String host, {
    void Function(String message)? onProgress,
    bool interactive = true,
  }) => connectPeer(host, onProgress: onProgress, interactive: interactive);

  /// Strongly typed helper returning [IrohPeerBackend] for direct access to
  /// broker capabilities (cache tier, raw tunnels, SSH jump).
  Future<IrohPeerBackend> connectPeer(
    String host, {
    String? sessionId,
    String? projectRoot,
    bool resume = false,
    void Function(String message)? onProgress,
    bool interactive = true,
  }) async {
    final peerId = RemoteTarget.peerIdOf(host) ?? host;
    if (peerId.isEmpty) {
      throw const IrohPeerConnectException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Empty peer id',
      );
    }

    onProgress?.call('Connecting to peer $peerId');
    final v3Peer = await peerFactory(peerId, onProgress: onProgress);
    final resolvedSessionId = sessionId ?? _newSessionId();
    final requestedPlatform = targetPlatform ?? currentHostServerPlatform();
    final resolvedProjectRoot = projectRoot ?? this.projectRoot;

    V3RawStream? rpcStream;
    V3RawStreamReader? rpcReader;
    StreamSubscription<String>? rpcSub;
    StreamController<String>? linesController;
    IrohPeerMuxClient? muxClient;
    RemoteClient? client;

    try {
      // Resolve optional local server artifact ahead of time so the initial
      // 1-RTT openSession call can carry expected_sha256 for instant cache hit
      // or hardlink validation.
      final localArtifact = await serverBinaryProvider?.call(
        serverVersion,
        requestedPlatform,
      );

      pb.RemoteOpenSessionResponse response = await _sendOpenSession(
        v3Peer,
        pb.RemoteOpenSessionRequest(
          serverVersion: serverVersion,
          platform: requestedPlatform,
          expectedSha256: localArtifact == null
              ? const <int>[]
              : hexToBytes(localArtifact.sha256Hex),
          sessionId: resolvedSessionId,
          resume: resume,
          preferRawMux: preferRawMux,
          projectRoot: resolvedProjectRoot,
        ),
      );

      if (!response.ready &&
          response.cacheTier ==
              pb.ServerCacheTier.SERVER_CACHE_TIER_NEED_UPLOAD) {
        onProgress?.call('Uploading remote server binary to $peerId');
        final neededPlatform = response.hostPlatform.isEmpty
            ? requestedPlatform
            : response.hostPlatform;
        final artifact =
            (localArtifact != null && localArtifact.platform == neededPlatform)
            ? localArtifact
            : await serverBinaryProvider?.call(serverVersion, neededPlatform);
        if (artifact == null) {
          throw IrohPeerConnectException(
            pb.ErrorCode.ERROR_CODE_OFFLINE_BUNDLE_MISSING,
            'Missing local baocode-server binary for '
            '$neededPlatform version $serverVersion',
          );
        }
        if (response.hostPlatform.isNotEmpty &&
            artifact.platform != response.hostPlatform) {
          throw IrohPeerConnectException(
            pb.ErrorCode.ERROR_CODE_SERVER_VERSION_MISMATCH,
            'Server binary platform mismatch: host requires '
            '${response.hostPlatform}, got ${artifact.platform}',
          );
        }

        await _uploadServerBinary(
          v3Peer,
          artifact,
          resumeOffset: response.partialOffset.toInt(),
        );

        response = await _sendOpenSession(
          v3Peer,
          pb.RemoteOpenSessionRequest(
            serverVersion: serverVersion,
            platform: artifact.platform,
            expectedSha256: hexToBytes(artifact.sha256Hex),
            sessionId: resolvedSessionId,
            resume: resume,
            preferRawMux: preferRawMux,
            projectRoot: resolvedProjectRoot,
          ),
        );
      }

      if (!response.ready) {
        throw IrohPeerConnectException(
          response.hasError()
              ? response.error.code
              : pb.ErrorCode.ERROR_CODE_SERVER_START_FAILED,
          response.hasError() && response.error.message.isNotEmpty
              ? response.error.message
              : 'Remote broker did not return a ready session',
          requiredCapability: response.hasError()
              ? response.error.requiredCapability
              : '',
        );
      }

      onProgress?.call('Opening raw RPC tunnel to $peerId');
      final rpcIncoming = await v3Peer.openRawTunnelStream(
        priority: pb.QuicPriority.QUIC_PRIORITY_HIGH,
        raw: true,
      );
      rpcStream = (rpcIncoming as V3IncomingRawStream).stream;
      rpcReader = V3RawStreamReader(rpcStream);
      await rpcStream.write(
        encodeRawTunnelExtHeader(RawTunnelExtKind.rpc, {
          'sessionId': resolvedSessionId,
        }),
      );
      final rpcAck = pb.RawTunnelAck.fromBuffer(
        await rpcReader.readLengthPrefixedFrame(),
      );
      if (!rpcAck.ok) {
        throw IrohPeerConnectException(
          rpcAck.error.code,
          rpcAck.error.message,
          requiredCapability: rpcAck.error.requiredCapability,
        );
      }
      rpcReader.handoff();

      final activeRpcStream = rpcStream;
      final activeLines = linesController = StreamController<String>();
      final lineBuf = StringBuffer();
      rpcSub = utf8.decoder
          .bind(rpcReader.rest)
          .listen(
            (chunk) {
              lineBuf.write(chunk);
              final text = lineBuf.toString();
              var start = 0;
              while (true) {
                final nl = text.indexOf('\n', start);
                if (nl < 0) break;
                final line = text.substring(start, nl).trimRight();
                if (line.isNotEmpty && !activeLines.isClosed) {
                  activeLines.add(line);
                }
                start = nl + 1;
              }
              lineBuf
                ..clear()
                ..write(text.substring(start));
            },
            onError: (Object error) {
              if (!activeLines.isClosed) activeLines.addError(error);
            },
            onDone: () {
              final tail = lineBuf.toString().trim();
              if (tail.isNotEmpty && !activeLines.isClosed) {
                activeLines.add(tail);
              }
              if (!activeLines.isClosed) unawaited(activeLines.close());
            },
          );

      final rpcPeer = RpcPeer(activeLines.stream, (line) {
        unawaited(
          activeRpcStream
              .write(Uint8List.fromList(utf8.encode('$line\n')))
              .catchError((Object _) {}),
        );
      });

      muxClient = response.hello.rawMuxActive
          ? await IrohPeerMuxClient.start(
              v3Peer: v3Peer,
              sessionId: resolvedSessionId,
            )
          : null;

      client = RemoteClient(rpcPeer, mux: muxClient);
      final hello = await client.initialize();

      return IrohPeerBackend._(
        host: RemoteTarget.peerHost(peerId),
        peerId: peerId,
        sessionId: resolvedSessionId,
        v3Peer: v3Peer,
        client: client,
        hello: hello,
        brokerHello: response.hello,
        cacheTier: response.cacheTier,
        muxClient: muxClient,
        rpcStream: activeRpcStream,
        rpcReader: rpcReader,
        rpcSub: rpcSub,
        linesController: activeLines,
        connector: this,
        healthCheckInterval: healthCheckInterval,
      );
    } on Object {
      await muxClient?.close();
      client?.peer.close();
      await rpcSub?.cancel();
      await rpcReader?.cancel();
      rpcStream?.reset();
      if (linesController != null && !linesController.isClosed) {
        await linesController.close();
      }
      await v3Peer.close();
      rethrow;
    }
  }

  Future<pb.RemoteOpenSessionResponse> _sendOpenSession(
    V3Peer v3Peer,
    pb.RemoteOpenSessionRequest request,
  ) async {
    try {
      final reply = await v3Peer.callRpc(
        RemoteBrokerMethods.openSession,
        request.writeToBuffer(),
        timeout: openTimeout,
      );
      return pb.RemoteOpenSessionResponse.fromBuffer(reply.payload);
    } on V3ProtocolException catch (error) {
      throw IrohPeerConnectException(
        error.code,
        error.message,
        requiredCapability: error.requiredCapability,
      );
    }
  }

  Future<void> _uploadServerBinary(
    V3Peer v3Peer,
    LocalServerBinaryArtifact artifact, {
    int resumeOffset = 0,
  }) async {
    final incoming = await v3Peer.openBlobStream(
      priority: pb.QuicPriority.QUIC_PRIORITY_LOW,
      raw: true,
    );
    final raw = (incoming as V3IncomingRawStream).stream;
    final channel = V3RawBlobByteChannel(raw, stripOutgoingStreamKind: true);
    final session = const BlobTransferSession();
    final safeResume = resumeOffset >= 0 && resumeOffset <= artifact.totalSize
        ? resumeOffset
        : 0;
    final ack = await session.put(
      channel,
      sha256: artifact.sha256Hex,
      totalSize: artifact.totalSize,
      openFromOffset: artifact.openFromOffset,
      resumeOffset: safeResume,
      mime: 'application/octet-stream',
      pool: BlobPool.remoteServer,
      posixMode: blobModeExecutable,
      filename: artifact.filename,
    );
    if (!ack.ok) {
      throw IrohPeerConnectException(
        pb.ErrorCode.ERROR_CODE_BLOB_HASH_MISMATCH,
        ack.errorMessage ?? 'Server binary upload failed',
      );
    }
  }
}
