import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../mux/mux_protocol.dart';

/// Error thrown when a mux handshake or stream operation fails.
class MuxException implements Exception {
  const MuxException(this.message);

  final String message;

  @override
  String toString() => 'MuxException: $message';
}

/// Raw binary PTY channel attached over `--mux-port`.
class MuxPtyChannel {
  MuxPtyChannel._(this._socket, this._reader) {
    _decoder = MuxFrameDecoder();
    _reader.handoff();
    _sub = _reader.rest.listen(
      (chunk) {
        try {
          for (final frame in _decoder.add(chunk)) {
            switch (frame.tag) {
              case MuxProtocol.ptyData:
                if (!_output.isClosed) _output.add(frame.payload);
              case MuxProtocol.ptyExit when frame.payload.length == 4:
                final code = ByteData.sublistView(frame.payload).getInt32(0);
                _finishExit(code);
            }
          }
        } on Object {
          unawaited(close());
        }
      },
      onDone: () => _finishExit(null),
      onError: (Object _) => _finishExit(null),
    );
  }

  final Socket _socket;
  final MuxByteReader _reader;
  late final MuxFrameDecoder _decoder;
  late final StreamSubscription<Uint8List> _sub;
  final _output = StreamController<Uint8List>();
  final _exitCode = Completer<int?>();
  bool _closed = false;

  /// Raw terminal output bytes (zero Base64).
  Stream<Uint8List> get output => _output.stream;

  /// Completes with the terminal exit code, or null if the mux socket dropped.
  Future<int?> get exitCode => _exitCode.future;

  void write(List<int> data) {
    if (_closed || data.isEmpty) return;
    try {
      _socket.add(MuxProtocol.encodeFrame(MuxProtocol.ptyData, data));
    } on Object {
      unawaited(close());
    }
  }

  void resize(int columns, int rows) {
    if (_closed) return;
    try {
      _socket.add(MuxProtocol.encodePtyResize(columns, rows));
    } on Object {
      unawaited(close());
    }
  }

  void kill([int signal = 1]) {
    if (_closed) return;
    try {
      _socket.add(MuxProtocol.encodeInt32Frame(MuxProtocol.ptySignal, signal));
    } on Object {
      unawaited(close());
    }
  }

  void _finishExit(int? code) {
    if (!_exitCode.isCompleted) _exitCode.complete(code);
    if (!_output.isClosed) unawaited(_output.close());
    if (!_closed) {
      _closed = true;
      unawaited(_sub.cancel());
      unawaited(_reader.cancel());
      _socket.destroy();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sub.cancel();
    await _reader.cancel();
    _socket.destroy();
    if (!_exitCode.isCompleted) _exitCode.complete(null);
    if (!_output.isClosed) {
      unawaited(_output.close());
    }
  }
}

/// Raw binary process channel attached over `--mux-port`.
class MuxProcChannel {
  MuxProcChannel._(this._socket, this._reader) {
    _decoder = MuxFrameDecoder();
    _reader.handoff();
    _sub = _reader.rest.listen(
      (chunk) {
        try {
          for (final frame in _decoder.add(chunk)) {
            switch (frame.tag) {
              case MuxProtocol.procStdout:
                if (!_stdout.isClosed) _stdout.add(frame.payload);
              case MuxProtocol.procStderr:
                if (!_stderr.isClosed) _stderr.add(frame.payload);
              case MuxProtocol.procExit when frame.payload.length == 4:
                final code = ByteData.sublistView(frame.payload).getInt32(0);
                _finishExit(code);
            }
          }
        } on Object {
          unawaited(close());
        }
      },
      onDone: () => _finishExit(null),
      onError: (Object _) => _finishExit(null),
    );
  }

  final Socket _socket;
  final MuxByteReader _reader;
  late final MuxFrameDecoder _decoder;
  late final StreamSubscription<Uint8List> _sub;
  final _stdout = StreamController<Uint8List>();
  final _stderr = StreamController<Uint8List>();
  final _exitCode = Completer<int?>();
  bool _closed = false;

  Stream<Uint8List> get stdout => _stdout.stream;
  Stream<Uint8List> get stderr => _stderr.stream;

  /// Completes with the process exit code, or null if the mux socket dropped.
  Future<int?> get exitCode => _exitCode.future;

  void write(List<int> data) {
    if (_closed || data.isEmpty) return;
    try {
      _socket.add(MuxProtocol.encodeFrame(MuxProtocol.procStdin, data));
    } on Object {
      unawaited(close());
    }
  }

  void closeStdin() {
    if (_closed) return;
    try {
      _socket.add(MuxProtocol.encodeFrame(MuxProtocol.procStdin, const []));
    } on Object {
      unawaited(close());
    }
  }

  void kill({bool force = false}) {
    if (_closed) return;
    try {
      _socket.add(MuxProtocol.encodeProcKill(force: force));
    } on Object {
      unawaited(close());
    }
  }

  void _finishExit(int? code) {
    if (!_exitCode.isCompleted) _exitCode.complete(code);
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
    if (!_closed) {
      _closed = true;
      unawaited(_sub.cancel());
      unawaited(_reader.cancel());
      _socket.destroy();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sub.cancel();
    await _reader.cancel();
    _socket.destroy();
    if (!_exitCode.isCompleted) _exitCode.complete(null);
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
  }
}

/// Raw 1:1 unframed bidirectional TCP tunnel over `--mux-port`.
class MuxTunnelChannel {
  MuxTunnelChannel._(this._socket, this._reader) {
    _reader.handoff();
    unawaited(_socket.done.then<void>((_) {}, onError: (Object _) {}));
    _sub = _reader.rest.listen(
      (chunk) {
        if (!_data.isClosed) _data.add(chunk);
      },
      onDone: _finish,
      onError: (Object _) => _finish(),
    );
  }

  final Socket _socket;
  final MuxByteReader _reader;
  late final StreamSubscription<Uint8List> _sub;
  final _data = StreamController<Uint8List>();
  final _done = Completer<void>();
  bool _closed = false;

  Stream<Uint8List> get data => _data.stream;
  Future<void> get done => _done.future;

  void add(List<int> bytes) {
    if (_closed) return;
    try {
      _socket.add(bytes);
    } on Object {
      _finish();
    }
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    unawaited(_sub.cancel());
    unawaited(_reader.cancel());
    _socket.destroy();
    if (!_data.isClosed) unawaited(_data.close());
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _socket.flush();
    } on Object {
      // Ignore flush error on teardown.
    }
    await _sub.cancel();
    await _reader.cancel();
    _socket.destroy();
    if (!_data.isClosed) unawaited(_data.close());
    if (!_done.isCompleted) _done.complete();
  }
}

/// Result of a streaming raw blob read over `--mux-port`.
class MuxBlobRead {
  const MuxBlobRead({
    required this.length,
    required this.totalSize,
    required this.stream,
    required this.sha256,
  });

  /// Number of payload bytes that will be yielded by [stream].
  final int length;

  /// Total size of the file on the remote host.
  final int totalSize;

  /// Raw file bytes (zero Base64, O(chunk) memory).
  final Stream<Uint8List> stream;

  /// Completes with the verified lowercase-hex SHA-256 of the streamed bytes
  /// once [stream] finishes. Throws [MuxException] on truncation or mismatch.
  final Future<String> sha256;

  /// Convenience helper that collects [stream] into a single buffer and
  /// verifies the trailing SHA-256 digest.
  Future<Uint8List> readAll() async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    await sha256;
    return builder.takeBytes();
  }
}

/// Optional adapter plugged into [RemoteClient] so PTY, process, TCP tunnel,
/// and large-blob traffic bypass single-stream Base64 JSON-RPC when the
/// underlying transport supports dedicated binary streams.
abstract interface class MuxTransport {
  Future<MuxPtyChannel> attachPty(int ptyId);
  Future<MuxProcChannel> attachProc(int procId);
  Future<MuxTunnelChannel> connectTunnel(String host, int port);
  Future<MuxTunnelChannel> claimTunnel(int listenerId, int connId);
  Future<MuxBlobRead> readBlob(String path, {int offset = 0, int length = -1});
  Future<String> writeBlob(
    String path,
    Stream<List<int>> data, {
    required int length,
    int offset = 0,
    String? expectedSha256,
  });
}

/// [MuxTransport] backed by direct loopback TCP connections to
/// `baocode-server --mux-port`.
class TcpMuxClient implements MuxTransport {
  TcpMuxClient({
    required this.port,
    required this.token,
    this.host = '127.0.0.1',
    this.connectTimeout = const Duration(seconds: 10),
  });

  final String host;
  final int port;
  final String token;
  final Duration connectTimeout;

  Future<(Socket, MuxByteReader, String)> _open(String command) async {
    final socket = await Socket.connect(host, port, timeout: connectTimeout);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    final reader = MuxByteReader(socket);
    try {
      socket.add(utf8.encode('$token $command\n'));
      await socket.flush();
      final reply = await reader.readLine(timeout: connectTimeout);
      if (reply == 'OK' || reply.startsWith('OK ')) {
        return (socket, reader, reply);
      }
      throw MuxException(reply);
    } on Object {
      await reader.cancel();
      socket.destroy();
      rethrow;
    }
  }

  @override
  Future<MuxPtyChannel> attachPty(int ptyId) async {
    final (socket, reader, _) = await _open('${MuxProtocol.kindPty} $ptyId');
    return MuxPtyChannel._(socket, reader);
  }

  @override
  Future<MuxProcChannel> attachProc(int procId) async {
    final (socket, reader, _) = await _open('${MuxProtocol.kindProc} $procId');
    return MuxProcChannel._(socket, reader);
  }

  @override
  Future<MuxTunnelChannel> connectTunnel(String host, int port) async {
    final (socket, reader, _) = await _open(
      '${MuxProtocol.kindTunnel} ${MuxProtocol.tunnelConnect} $host $port',
    );
    return MuxTunnelChannel._(socket, reader);
  }

  @override
  Future<MuxTunnelChannel> claimTunnel(int listenerId, int connId) async {
    final (socket, reader, _) = await _open(
      '${MuxProtocol.kindTunnel} ${MuxProtocol.tunnelClaim} '
      '$listenerId $connId',
    );
    return MuxTunnelChannel._(socket, reader);
  }

  @override
  Future<MuxBlobRead> readBlob(
    String path, {
    int offset = 0,
    int length = -1,
  }) async {
    final (socket, reader, reply) = await _open(
      '${MuxProtocol.kindBlob} ${MuxProtocol.blobRead} '
      '${MuxProtocol.encodePath(path)} $offset $length',
    );
    final parts = reply.split(' ');
    if (parts.length != 3) {
      await reader.cancel();
      socket.destroy();
      throw MuxException('Malformed blob read header: $reply');
    }
    final expectedLen = int.parse(parts[1]);
    final totalSize = int.parse(parts[2]);
    reader.handoff();

    final out = StreamController<Uint8List>();
    final digestCompleter = Completer<String>();

    unawaited(() async {
      crypto.Digest? computed;
      final hasher = crypto.sha256.startChunkedConversion(
        _DigestSink((d) => computed = d),
      );
      final trailer = BytesBuilder(copy: false);
      var remaining = expectedLen;
      try {
        await for (final chunk in reader.rest) {
          var pos = 0;
          if (remaining > 0) {
            final take = chunk.length < remaining ? chunk.length : remaining;
            final payload = take == chunk.length
                ? chunk
                : Uint8List.fromList(Uint8List.sublistView(chunk, 0, take));
            hasher.add(payload);
            out.add(payload);
            remaining -= take;
            pos += take;
          }
          if (pos < chunk.length) {
            trailer.add(Uint8List.sublistView(chunk, pos));
          }
        }
        hasher.close();
        if (remaining > 0) {
          throw MuxException(
            'Blob read truncated: $remaining of $expectedLen bytes missing',
          );
        }
        final trailerBytes = trailer.takeBytes();
        if (trailerBytes.length != MuxProtocol.sha256ByteLength) {
          throw MuxException(
            'Blob read missing SHA-256 trailer '
            '(got ${trailerBytes.length} bytes)',
          );
        }
        final actual = computed!;
        for (var i = 0; i < MuxProtocol.sha256ByteLength; i++) {
          if (actual.bytes[i] != trailerBytes[i]) {
            throw const MuxException('Blob read SHA-256 mismatch');
          }
        }
        digestCompleter.complete('$actual');
      } on Object catch (error, stack) {
        if (!out.isClosed) out.addError(error, stack);
        if (!digestCompleter.isCompleted) {
          digestCompleter.completeError(error, stack);
        }
      } finally {
        await reader.cancel();
        socket.destroy();
        if (!out.isClosed) await out.close();
      }
    }());

    return MuxBlobRead(
      length: expectedLen,
      totalSize: totalSize,
      stream: out.stream,
      sha256: digestCompleter.future,
    );
  }

  @override
  Future<String> writeBlob(
    String path,
    Stream<List<int>> data, {
    required int length,
    int offset = 0,
    String? expectedSha256,
  }) async {
    final expected = expectedSha256?.toLowerCase() ?? '-';
    final (socket, reader, _) = await _open(
      '${MuxProtocol.kindBlob} ${MuxProtocol.blobWrite} '
      '${MuxProtocol.encodePath(path)} $offset $length $expected',
    );
    try {
      var sinceFlush = 0;
      await for (final chunk in data) {
        if (chunk.isNotEmpty) {
          socket.add(chunk);
          sinceFlush += chunk.length;
          if (sinceFlush >= 256 * 1024) {
            await socket.flush();
            sinceFlush = 0;
          }
        }
      }
      await socket.flush();
      final reply = await reader.readLine(timeout: connectTimeout);
      if (reply.startsWith('OK ')) {
        return reply.substring(3).trim();
      }
      throw MuxException(reply);
    } finally {
      await reader.cancel();
      socket.destroy();
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  _DigestSink(this._onDigest);

  final void Function(crypto.Digest digest) _onDigest;

  @override
  void add(crypto.Digest data) => _onDigest(data);

  @override
  void close() {}
}
