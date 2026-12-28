import 'dart:async';
import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart';

import 'v3_transport.dart';

/// Encodes a 1-byte `StreamKind` prefix written at the start of every
/// `baocode/v3` QUIC stream.
Uint8List encodeStreamKindPrefix(StreamKind kind) {
  if (kind == StreamKind.STREAM_KIND_UNSPECIFIED ||
      kind.value < 0x01 ||
      kind.value > 0x06) {
    throw V3ProtocolException(
      ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
      'Invalid StreamKind prefix: ${kind.name} (${kind.value})',
    );
  }
  return Uint8List.fromList([kind.value]);
}

/// Decodes and validates a 1-byte `StreamKind` stream prefix (`0x01..0x06`).
StreamKind decodeStreamKindPrefix(int byte) {
  return switch (byte) {
    0x01 => StreamKind.STREAM_KIND_CONTROL,
    0x02 => StreamKind.STREAM_KIND_PUSH,
    0x03 => StreamKind.STREAM_KIND_RPC,
    0x04 => StreamKind.STREAM_KIND_BLOB,
    0x05 => StreamKind.STREAM_KIND_RAW_TUNNEL,
    0x06 => StreamKind.STREAM_KIND_MEDIA,
    _ => throw V3ProtocolException(
      ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
      'Unknown StreamKind prefix byte: 0x${byte.toRadixString(16)}',
    ),
  };
}

/// Default logical [QuicPriority] assigned to each [StreamKind] per
/// `docs/protocol-v3.md` Section 4.
QuicPriority defaultPriorityForStreamKind(StreamKind kind) => switch (kind) {
  StreamKind.STREAM_KIND_CONTROL => QuicPriority.QUIC_PRIORITY_CRITICAL,
  StreamKind.STREAM_KIND_PUSH => QuicPriority.QUIC_PRIORITY_HIGH,
  StreamKind.STREAM_KIND_RPC => QuicPriority.QUIC_PRIORITY_NORMAL,
  StreamKind.STREAM_KIND_BLOB => QuicPriority.QUIC_PRIORITY_LOW,
  StreamKind.STREAM_KIND_RAW_TUNNEL => QuicPriority.QUIC_PRIORITY_NORMAL,
  StreamKind.STREAM_KIND_MEDIA => QuicPriority.QUIC_PRIORITY_LOW,
  _ => throw V3ProtocolException(
    ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
    'No default priority for ${kind.name}',
  ),
};

/// Hard maximum encoded body length permitted on a framed stream of [kind].
///
/// `STREAM_KIND_CONTROL` is strictly bounded to 4,096 bytes so control traffic
/// can never head-of-line block. All other framed streams allow up to 32 MiB.
int maxFrameBytesForStreamKind(StreamKind kind) => switch (kind) {
  StreamKind.STREAM_KIND_CONTROL => controlMaxFrameBytes,
  _ => defaultMaxFrameBytes,
};

/// Callback invoked when the router dispatches an incoming framed stream.
typedef V3FramedStreamHandler = void Function(
  StreamKind kind,
  V3FramedStream stream,
);

/// Callback invoked when the router dispatches an incoming raw stream.
typedef V3RawStreamHandler = void Function(StreamKind kind, V3RawStream stream);

/// Callback invoked when an incoming stream fails prefix validation.
typedef V3RouterErrorHandler = void Function(
  V3ProtocolException error,
  V3IncomingStream stream,
);

/// Bounded wrapper around a [V3FramedStream] enforcing per-[StreamKind] frame
/// size ceilings (4,096 B on `CONTROL`) and header flag invariants on both send
/// and receive.
class V3RoutedFramedStream implements V3FramedStream {
  V3RoutedFramedStream({required this.kind, required this._inner})
    : maxFrameBytes = maxFrameBytesForStreamKind(kind);

  final StreamKind kind;
  final int maxFrameBytes;
  final V3FramedStream _inner;

  bool get _isControl => kind == StreamKind.STREAM_KIND_CONTROL;

  @override
  bool get isEarlyData => _inner.isEarlyData;

  @override
  bool get isClosed => _inner.isClosed;

  @override
  void setPriority(int priority) => _inner.setPriority(priority);

  @override
  Future<void> sendFrame(int flags, int dictId, Uint8List bytes) {
    V3Frame.validateFrame(
      flags: flags,
      dictId: dictId,
      bodyLength: bytes.length,
      maxBytes: maxFrameBytes,
      isControl: _isControl,
    );
    return _inner.sendFrame(flags, dictId, bytes);
  }

  @override
  late final Stream<V3Frame> frames = _inner.frames.map((frame) {
    V3Frame.validateFrame(
      flags: frame.flags,
      dictId: frame.dictId,
      bodyLength: frame.body.length,
      maxBytes: maxFrameBytes,
      isControl: _isControl,
    );
    return frame;
  });

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}

/// Multiplexes the 6 `baocode/v3` [StreamKind] roles over a single
/// [V3Connection], applying 4-level QUIC priorities and frame-size invariants.
class V3Router {
  V3Router(
    this.connection, {
    this.onControl,
    this.onPush,
    this.onRpc,
    this.onBlob,
    this.onRawTunnel,
    this.onMedia,
    this.onInvalidStream,
  });

  final V3Connection connection;

  V3FramedStreamHandler? onControl;
  V3FramedStreamHandler? onPush;
  V3FramedStreamHandler? onRpc;
  void Function(V3IncomingStream stream)? onBlob;
  void Function(V3IncomingStream stream)? onRawTunnel;
  void Function(V3IncomingStream stream)? onMedia;
  V3RouterErrorHandler? onInvalidStream;

  StreamSubscription<V3IncomingStream>? _incomingSub;
  bool _started = false;
  bool _closed = false;

  /// Begins dispatching incoming streams from [connection].
  void start() {
    if (_started || _closed) return;
    _started = true;
    _incomingSub = connection.incomingStreams.listen(
      _dispatchIncoming,
      onError: (_) {},
      onDone: () {
        _closed = true;
      },
    );
  }

  /// Opens a framed stream of [kind], writing the 1-byte prefix via the
  /// connection and setting `setPriority(quicPriorityToTransport(priority))`.
  Future<V3RoutedFramedStream> openFramed(
    StreamKind kind, {
    QuicPriority? priority,
  }) async {
    // Validates the 1-byte prefix value before touching the transport.
    encodeStreamKindPrefix(kind);
    final resolvedPriority = priority ?? defaultPriorityForStreamKind(kind);
    final transportPriority = quicPriorityToTransport(resolvedPriority);
    final stream = await connection.openFramed(kind, resolvedPriority);
    stream.setPriority(transportPriority);
    return V3RoutedFramedStream(kind: kind, inner: stream);
  }

  /// Opens a raw byte stream of [kind], applying its QUIC transport priority.
  Future<V3RawStream> openRaw(StreamKind kind, {QuicPriority? priority}) async {
    encodeStreamKindPrefix(kind);
    final resolvedPriority = priority ?? defaultPriorityForStreamKind(kind);
    final transportPriority = quicPriorityToTransport(resolvedPriority);
    final stream = await connection.openRaw(kind, resolvedPriority);
    stream.setPriority(transportPriority);
    return stream;
  }

  /// Opens the persistent `STREAM_KIND_CONTROL` stream (`CRITICAL` / `+100`).
  Future<V3RoutedFramedStream> openControl() => openFramed(
    StreamKind.STREAM_KIND_CONTROL,
    priority: QuicPriority.QUIC_PRIORITY_CRITICAL,
  );

  /// Opens a `STREAM_KIND_PUSH` stream (defaults to `HIGH` / `+50`).
  Future<V3RoutedFramedStream> openPush({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_HIGH,
  }) => openFramed(StreamKind.STREAM_KIND_PUSH, priority: priority);

  /// Opens a dedicated `STREAM_KIND_RPC` stream (defaults to `NORMAL` / `0`).
  Future<V3RoutedFramedStream> openRpc({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_NORMAL,
  }) => openFramed(StreamKind.STREAM_KIND_RPC, priority: priority);

  /// Opens a `STREAM_KIND_BLOB` stream (defaults to `LOW` / `-50`).
  Future<V3IncomingStream> openBlob({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_LOW,
    bool raw = false,
  }) async {
    if (raw) {
      final stream = await openRaw(
        StreamKind.STREAM_KIND_BLOB,
        priority: priority,
      );
      return V3IncomingRawStream(
        prefixByte: StreamKind.STREAM_KIND_BLOB.value,
        stream: stream,
      );
    }
    final stream = await openFramed(
      StreamKind.STREAM_KIND_BLOB,
      priority: priority,
    );
    return V3IncomingFramedStream(
      prefixByte: StreamKind.STREAM_KIND_BLOB.value,
      stream: stream,
    );
  }

  /// Opens a `STREAM_KIND_RAW_TUNNEL` stream (defaults to `NORMAL` / `0`; use
  /// `HIGH` / `+50` for interactive PTY tunnels).
  Future<V3IncomingStream> openRawTunnel({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_NORMAL,
    bool raw = true,
  }) async {
    if (raw) {
      final stream = await openRaw(
        StreamKind.STREAM_KIND_RAW_TUNNEL,
        priority: priority,
      );
      return V3IncomingRawStream(
        prefixByte: StreamKind.STREAM_KIND_RAW_TUNNEL.value,
        stream: stream,
      );
    }
    final stream = await openFramed(
      StreamKind.STREAM_KIND_RAW_TUNNEL,
      priority: priority,
    );
    return V3IncomingFramedStream(
      prefixByte: StreamKind.STREAM_KIND_RAW_TUNNEL.value,
      stream: stream,
    );
  }

  /// Opens a `STREAM_KIND_MEDIA` stream (defaults to `LOW` / `-50` for video;
  /// use `CRITICAL` / `+100` for separate input control streams).
  Future<V3IncomingStream> openMedia({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_LOW,
    bool raw = false,
  }) async {
    if (raw) {
      final stream = await openRaw(
        StreamKind.STREAM_KIND_MEDIA,
        priority: priority,
      );
      return V3IncomingRawStream(
        prefixByte: StreamKind.STREAM_KIND_MEDIA.value,
        stream: stream,
      );
    }
    final stream = await openFramed(
      StreamKind.STREAM_KIND_MEDIA,
      priority: priority,
    );
    return V3IncomingFramedStream(
      prefixByte: StreamKind.STREAM_KIND_MEDIA.value,
      stream: stream,
    );
  }

  void _dispatchIncoming(V3IncomingStream incoming) {
    final StreamKind kind;
    try {
      kind = decodeStreamKindPrefix(incoming.prefixByte);
    } on V3ProtocolException catch (error) {
      final handler = onInvalidStream;
      if (handler != null) {
        handler(error, incoming);
      }
      incoming.reset();
      return;
    }

    switch (kind) {
      case StreamKind.STREAM_KIND_CONTROL:
        if (incoming is V3IncomingFramedStream && onControl != null) {
          onControl!(
            kind,
            V3RoutedFramedStream(kind: kind, inner: incoming.stream),
          );
        } else {
          incoming.reset();
        }
      case StreamKind.STREAM_KIND_PUSH:
        if (incoming is V3IncomingFramedStream && onPush != null) {
          onPush!(
            kind,
            V3RoutedFramedStream(kind: kind, inner: incoming.stream),
          );
        } else {
          incoming.reset();
        }
      case StreamKind.STREAM_KIND_RPC:
        if (incoming is V3IncomingFramedStream && onRpc != null) {
          onRpc!(
            kind,
            V3RoutedFramedStream(kind: kind, inner: incoming.stream),
          );
        } else {
          incoming.reset();
        }
      case StreamKind.STREAM_KIND_BLOB:
        final handler = onBlob;
        if (handler != null) {
          handler(_wrapIncomingIfFramed(kind, incoming));
        } else {
          incoming.reset();
        }
      case StreamKind.STREAM_KIND_RAW_TUNNEL:
        final handler = onRawTunnel;
        if (handler != null) {
          handler(_wrapIncomingIfFramed(kind, incoming));
        } else {
          incoming.reset();
        }
      case StreamKind.STREAM_KIND_MEDIA:
        final handler = onMedia;
        if (handler != null) {
          handler(_wrapIncomingIfFramed(kind, incoming));
        } else {
          incoming.reset();
        }
      default:
        incoming.reset();
    }
  }

  V3IncomingStream _wrapIncomingIfFramed(
    StreamKind kind,
    V3IncomingStream incoming,
  ) {
    if (incoming is V3IncomingFramedStream) {
      return V3IncomingFramedStream(
        prefixByte: incoming.prefixByte,
        stream: V3RoutedFramedStream(kind: kind, inner: incoming.stream),
      );
    }
    return incoming;
  }

  /// Stops listening for incoming streams (does not close [connection]).
  Future<void> stop() async {
    if (_closed) return;
    _closed = true;
    await _incomingSub?.cancel();
    _incomingSub = null;
  }
}
