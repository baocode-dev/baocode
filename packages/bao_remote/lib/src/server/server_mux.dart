import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../mux/mux_protocol.dart';
import 'remote_server.dart';
import 'server_pty.dart';
import 'server_tcp.dart';

/// Local loopback binary multiplexing server (`--mux-port`) for
/// `baocode-server`.
///
/// Allows clients (or a B-side peer broker) to open dedicated raw TCP byte
/// streams authenticated by a bearer token for:
/// - `pty <ptyId>`: raw terminal stream with 1-byte tag framing;
/// - `proc <procId>`: raw process stdout/stderr/stdin stream with 1-byte fd tag;
/// - `tunnel connect <host> <port>` / `tunnel claim <listenerId> <connId>`:
///   1:1 unframed bidirectional TCP byte relay (no Base64, no 8 MiB global pause);
/// - `blob read|write ...`: streaming raw file transfer with SHA-256 integrity.
class ServerMux {
  ServerMux({
    required this.pty,
    required this.tcp,
    required this.attachProcess,
    String? token,
    this.allowTunnelTarget = isLoopbackTunnelTarget,
    this.blobIdleTimeout = defaultBlobIdleTimeout,
    void Function(String message)? log,
  }) : token = token ?? _generateToken(),
       _log = log ?? ((_) {});

  /// Default idle timeout while receiving bytes for `blob write`.
  static const defaultBlobIdleTimeout = Duration(seconds: 60);

  /// Flush cadence for streaming raw blob reads (every 256 KiB).
  static const _blobFlushIntervalBytes = 256 * 1024;

  /// Default SSRF-safe tunnel policy: only loopback hosts (`127.0.0.1`,
  /// `::1`, `localhost`, or `127.0.0.0/8`) are reachable via `tunnel connect`.
  static bool isLoopbackTunnelTarget(String host, int port) {
    final normalized = host.trim().toLowerCase();
    if (normalized == 'localhost' ||
        normalized == '::1' ||
        normalized == '[::1]') {
      return true;
    }
    final ip = InternetAddress.tryParse(normalized);
    return ip != null && ip.isLoopback;
  }

  final ServerPty pty;
  final ServerTcp tcp;
  final ProcMuxAttachment? Function(
    int procId, {
    required void Function(int fd, List<int> data) onOutput,
    required void Function(int code) onExit,
    void Function()? onDetach,
  })
  attachProcess;
  final String token;

  /// Policy predicate validating `(host, port)` for `tunnel connect`.
  final bool Function(String host, int port) allowTunnelTarget;

  /// Maximum idle gap between consecutive chunks in `blob write`.
  final Duration blobIdleTimeout;
  final void Function(String message) _log;

  ServerSocket? _server;
  final Set<Socket> _clients = {};
  bool _closed = false;

  /// Bound loopback port, or null before [start].
  int? get port => _server?.port;

  static String _generateToken() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// Binds `127.0.0.1:[requestedPort]` (`0` selects an ephemeral port).
  Future<int> start({int requestedPort = 0}) async {
    if (_server != null) return _server!.port;
    final server = _server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      requestedPort,
    );
    server.listen(
      (socket) => unawaited(_handleClient(socket)),
      onError: (Object error) => _log('mux listener error: $error'),
    );
    _log('mux listening on 127.0.0.1:${server.port}');
    return server.port;
  }

  static void _tuneSocket(Socket socket) {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
  }

  static Future<void> _sendLine(Socket socket, String line) async {
    try {
      socket.add(utf8.encode('$line\n'));
      await socket.flush();
    } on Object {
      // Client disconnected.
    }
  }

  Future<void> _handleClient(Socket socket) async {
    if (_closed) {
      socket.destroy();
      return;
    }
    _clients.add(socket);
    _tuneSocket(socket);
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));

    final reader = MuxByteReader(socket);
    try {
      final header = await reader.readLine();
      final parts = header.split(' ');
      if (parts.length < 2) {
        _log('mux: malformed header, dropping client');
        return;
      }
      final presentedToken = parts[0];
      if (!MuxProtocol.tokensEqual(presentedToken, token)) {
        _log('mux: invalid token, dropping client');
        return;
      }
      final kind = parts[1];
      switch (kind) {
        case MuxProtocol.kindPty:
          await _handlePty(socket, reader, parts);
        case MuxProtocol.kindProc:
          await _handleProc(socket, reader, parts);
        case MuxProtocol.kindTunnel:
          await _handleTunnel(socket, reader, parts);
        case MuxProtocol.kindBlob:
          await _handleBlob(socket, reader, parts);
        default:
          await _sendLine(socket, 'ERR unknown_kind');
      }
    } on Object catch (error) {
      _log('mux client error: $error');
    } finally {
      await reader.cancel();
      _clients.remove(socket);
      socket.destroy();
    }
  }

  Future<void> _handlePty(
    Socket socket,
    MuxByteReader reader,
    List<String> parts,
  ) async {
    final ptyId = parts.length == 3 ? int.tryParse(parts[2]) : null;
    if (ptyId == null) {
      await _sendLine(socket, 'ERR bad_pty_id');
      return;
    }
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final attachment = pty.attachMux(
      ptyId,
      onData: (data) {
        if (done.isCompleted) return;
        try {
          socket.add(MuxProtocol.encodeFrame(MuxProtocol.ptyData, data));
        } on Object {
          finish();
        }
      },
      onExit: (code) {
        if (done.isCompleted) return;
        try {
          socket.add(MuxProtocol.encodeInt32Frame(MuxProtocol.ptyExit, code));
          unawaited(
            socket.flush().catchError((Object _) {}).whenComplete(finish),
          );
        } on Object {
          finish();
        }
      },
      onDetach: finish,
    );
    if (attachment == null) {
      await _sendLine(socket, 'ERR not_found');
      return;
    }
    await _sendLine(socket, 'OK');
    reader.handoff();
    final decoder = MuxFrameDecoder();
    final sub = reader.rest.listen(
      (chunk) {
        if (done.isCompleted) return;
        try {
          for (final frame in decoder.add(chunk)) {
            switch (frame.tag) {
              case MuxProtocol.ptyData:
                attachment.write(frame.payload);
              case MuxProtocol.ptyResize when frame.payload.length == 4:
                final view = ByteData.sublistView(frame.payload);
                attachment.resize(view.getUint16(0), view.getUint16(2));
              case MuxProtocol.ptySignal when frame.payload.length == 4:
                final view = ByteData.sublistView(frame.payload);
                attachment.kill(view.getInt32(0));
            }
          }
        } on Object {
          finish();
        }
      },
      onDone: finish,
      onError: (Object _) => finish(),
    );
    try {
      await done.future;
    } finally {
      attachment.detach();
      await sub.cancel();
    }
  }

  Future<void> _handleProc(
    Socket socket,
    MuxByteReader reader,
    List<String> parts,
  ) async {
    final procId = parts.length == 3 ? int.tryParse(parts[2]) : null;
    if (procId == null) {
      await _sendLine(socket, 'ERR bad_proc_id');
      return;
    }
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final attachment = attachProcess(
      procId,
      onOutput: (fd, data) {
        if (done.isCompleted) return;
        final tag = fd == 2 ? MuxProtocol.procStderr : MuxProtocol.procStdout;
        try {
          socket.add(MuxProtocol.encodeFrame(tag, data));
        } on Object {
          finish();
        }
      },
      onExit: (code) {
        if (done.isCompleted) return;
        try {
          socket.add(MuxProtocol.encodeInt32Frame(MuxProtocol.procExit, code));
          unawaited(
            socket.flush().catchError((Object _) {}).whenComplete(finish),
          );
        } on Object {
          finish();
        }
      },
      onDetach: finish,
    );
    if (attachment == null) {
      await _sendLine(socket, 'ERR not_found');
      return;
    }
    await _sendLine(socket, 'OK');
    reader.handoff();
    final decoder = MuxFrameDecoder();
    final sub = reader.rest.listen(
      (chunk) {
        if (done.isCompleted) return;
        try {
          for (final frame in decoder.add(chunk)) {
            switch (frame.tag) {
              case MuxProtocol.procStdin:
                if (frame.payload.isEmpty) {
                  unawaited(attachment.closeStdin());
                } else {
                  attachment.write(frame.payload);
                }
              case MuxProtocol.procKill:
                final force = frame.payload.isNotEmpty && frame.payload[0] != 0;
                attachment.kill(force: force);
            }
          }
        } on Object {
          finish();
        }
      },
      onDone: finish,
      onError: (Object _) => finish(),
    );
    try {
      await done.future;
    } finally {
      attachment.detach();
      await sub.cancel();
    }
  }

  Future<void> _handleTunnel(
    Socket socket,
    MuxByteReader reader,
    List<String> parts,
  ) async {
    if (parts.length < 4) {
      await _sendLine(socket, 'ERR bad_tunnel_args');
      return;
    }
    final mode = parts[2];
    final Socket target;
    StreamSubscription<Uint8List>? existingTargetSub;
    if (mode == MuxProtocol.tunnelConnect && parts.length == 5) {
      final host = parts[3];
      final port = int.tryParse(parts[4]);
      if (port == null || port <= 0 || port > 65535) {
        await _sendLine(socket, 'ERR bad_port');
        return;
      }
      if (!allowTunnelTarget(host, port)) {
        _log('mux: denied tunnel connect to $host:$port');
        await _sendLine(socket, 'ERR tunnel_target_denied');
        return;
      }
      try {
        target = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 10),
        );
      } on Object catch (error) {
        await _sendLine(socket, 'ERR connect_failed $error');
        return;
      }
    } else if (mode == MuxProtocol.tunnelClaim && parts.length == 5) {
      final listenerId = int.tryParse(parts[3]);
      final connId = int.tryParse(parts[4]);
      if (listenerId == null || connId == null) {
        await _sendLine(socket, 'ERR bad_claim_args');
        return;
      }
      final claimed = tcp.claimConnection(listenerId, connId);
      if (claimed == null) {
        await _sendLine(socket, 'ERR not_found');
        return;
      }
      target = claimed.socket;
      existingTargetSub = claimed.subscription;
    } else {
      await _sendLine(socket, 'ERR bad_tunnel_mode');
      return;
    }

    _tuneSocket(target);
    unawaited(target.done.then<void>((_) {}, onError: (Object _) {}));
    await _sendLine(socket, 'OK');
    reader.handoff();

    final done = Completer<void>();
    var clientHalfDone = false;
    var targetHalfDone = false;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    // Raw 1:1 bidirectional TCP relay with full TCP half-close support.
    final clientToTarget = reader.rest.listen(
      (chunk) {
        try {
          target.add(chunk);
        } on Object {
          finish();
        }
      },
      onDone: () {
        clientHalfDone = true;
        unawaited(
          target.flush().catchError((Object _) {}).then((_) async {
            await target.close().catchError((Object _) {});
            if (targetHalfDone) finish();
          }),
        );
      },
      onError: (Object _) => finish(),
    );
    void forwardToClient(Uint8List chunk) {
      try {
        socket.add(chunk);
      } on Object {
        finish();
      }
    }

    void targetDone() {
      targetHalfDone = true;
      unawaited(
        socket.flush().catchError((Object _) {}).then((_) async {
          await socket.close().catchError((Object _) {});
          if (clientHalfDone) finish();
        }),
      );
    }

    final StreamSubscription<Uint8List> targetToClient;
    if (existingTargetSub != null) {
      targetToClient = existingTargetSub
        ..onData(forwardToClient)
        ..onDone(targetDone)
        ..onError((Object _) => finish())
        ..resume();
    } else {
      targetToClient = target.listen(
        forwardToClient,
        onDone: targetDone,
        onError: (Object _) => finish(),
      );
    }
    try {
      await done.future;
    } finally {
      await clientToTarget.cancel();
      await targetToClient.cancel();
      target.destroy();
    }
  }

  Future<void> _handleBlob(
    Socket socket,
    MuxByteReader reader,
    List<String> parts,
  ) async {
    if (parts.length < 3) {
      await _sendLine(socket, 'ERR bad_blob_args');
      return;
    }
    final mode = parts[2];
    if (mode == MuxProtocol.blobRead && parts.length == 6) {
      final String path;
      try {
        path = MuxProtocol.decodePath(parts[3]);
      } on Object {
        await _sendLine(socket, 'ERR bad_path');
        return;
      }
      final offset = int.tryParse(parts[4]);
      final length = int.tryParse(parts[5]);
      if (offset == null || length == null || offset < 0 || length < -1) {
        await _sendLine(socket, 'ERR bad_range');
        return;
      }
      await _blobRead(socket, path, offset, length);
    } else if (mode == MuxProtocol.blobWrite && parts.length == 7) {
      final String path;
      try {
        path = MuxProtocol.decodePath(parts[3]);
      } on Object {
        await _sendLine(socket, 'ERR bad_path');
        return;
      }
      final offset = int.tryParse(parts[4]);
      final length = int.tryParse(parts[5]);
      final expectedSha = parts[6] == '-' ? null : parts[6].toLowerCase();
      if (offset == null || length == null || offset < 0 || length < 0) {
        await _sendLine(socket, 'ERR bad_range');
        return;
      }
      await _blobWrite(socket, reader, path, offset, length, expectedSha);
    } else {
      await _sendLine(socket, 'ERR bad_blob_mode');
    }
  }

  Future<void> _blobRead(
    Socket socket,
    String path,
    int offset,
    int length,
  ) async {
    final file = File(path);
    if (!await file.exists()) {
      await _sendLine(socket, 'ERR not_found');
      return;
    }
    final int totalSize;
    try {
      totalSize = await file.length();
    } on Object catch (error) {
      await _sendLine(socket, 'ERR stat_failed $error');
      return;
    }
    if (offset > totalSize) {
      await _sendLine(socket, 'ERR offset_out_of_range');
      return;
    }
    final bytesToSend = length < 0
        ? (totalSize - offset)
        : min(length, totalSize - offset);
    await _sendLine(socket, 'OK $bytesToSend $totalSize');

    crypto.Digest? digest;
    final digestSink = _DigestSink((d) => digest = d);
    final hasher = crypto.sha256.startChunkedConversion(digestSink);
    var sinceFlush = 0;
    if (bytesToSend > 0) {
      await for (final chunk in file.openRead(offset, offset + bytesToSend)) {
        hasher.add(chunk);
        socket.add(chunk);
        sinceFlush += chunk.length;
        if (sinceFlush >= _blobFlushIntervalBytes) {
          await socket.flush();
          sinceFlush = 0;
        }
      }
    }
    hasher.close();
    socket.add(digest!.bytes);
    await socket.flush();
  }

  Future<void> _blobWrite(
    Socket socket,
    MuxByteReader reader,
    String path,
    int offset,
    int length,
    String? expectedSha256,
  ) async {
    if (expectedSha256 != null &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha256)) {
      await _sendLine(socket, 'ERR bad_sha256');
      return;
    }
    final target = File(path);
    await target.parent.create(recursive: true);
    final suffix = _generateToken().substring(0, 8);
    final partFile = File('${target.path}.mux-$suffix.part');
    RandomAccessFile? raf;
    var committed = false;
    try {
      if (offset == 0) {
        raf = await partFile.open(mode: FileMode.writeOnly);
      } else {
        if (!await target.exists() || await target.length() != offset) {
          await _sendLine(socket, 'ERR offset_mismatch');
          return;
        }
        // Stage into an isolated sibling file and append sequentially without
        // POSIX `O_APPEND` + `setPosition`, ensuring rollback safety on error
        // or SHA-256 mismatch.
        await target.copy(partFile.path);
        raf = await partFile.open(mode: FileMode.writeOnlyAppend);
      }
      await _sendLine(socket, 'OK');
      reader.handoff();

      crypto.Digest? digest;
      final digestSink = _DigestSink((d) => digest = d);
      final hasher = crypto.sha256.startChunkedConversion(digestSink);
      var remaining = length;
      if (remaining > 0) {
        await for (final chunk in reader.rest.timeout(blobIdleTimeout)) {
          final take = min(chunk.length, remaining);
          final slice = take == chunk.length
              ? chunk
              : Uint8List.sublistView(chunk, 0, take);
          hasher.add(slice);
          await raf.writeFrom(slice);
          remaining -= take;
          if (remaining == 0) break;
        }
      }
      hasher.close();
      await raf.flush();
      await raf.close();
      raf = null;

      if (remaining > 0) {
        await _sendLine(socket, 'ERR truncated');
        return;
      }
      final actualSha = '${digest!}';
      if (expectedSha256 != null && actualSha != expectedSha256) {
        await _sendLine(socket, 'ERR sha256_mismatch');
        return;
      }
      await partFile.rename(target.path);
      committed = true;
      await _sendLine(socket, 'OK $actualSha');
    } on TimeoutException {
      await _sendLine(socket, 'ERR timeout');
    } on Object catch (error) {
      await _sendLine(socket, 'ERR write_failed $error');
    } finally {
      try {
        await raf?.close();
      } on Object {
        // Ignore close error.
      }
      if (!committed) {
        try {
          if (await partFile.exists()) await partFile.delete();
        } on Object {
          // Best-effort cleanup.
        }
      }
    }
  }

  /// Closes the mux listener and destroys all active mux client sockets.
  Future<void> close() async {
    _closed = true;
    final server = _server;
    _server = null;
    for (final client in [..._clients]) {
      client.destroy();
    }
    _clients.clear();
    await server?.close();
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
