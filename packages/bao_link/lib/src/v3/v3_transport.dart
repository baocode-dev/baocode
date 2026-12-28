import 'dart:async';
import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart';

/// Thrown when a `baocode/v3` connection or stream is closed, reset, or lost.
class V3ClosedException implements Exception {
  const V3ClosedException([this.reason = '']);

  final String reason;

  @override
  String toString() => 'V3ClosedException($reason)';
}

/// Structured protocol error mapped to `baocode.v3.ErrorCode` and
/// `baocode.v3.ProtocolError`.
class V3ProtocolException implements Exception {
  const V3ProtocolException(
    this.code,
    this.message, {
    this.details = const {},
    this.retryable = false,
    this.retryAfterMs = 0,
    this.requiredCapability = '',
  });

  factory V3ProtocolException.fromProto(ProtocolError error) =>
      V3ProtocolException(
        error.code,
        error.message,
        details: Map<String, String>.unmodifiable(error.details),
        retryable: error.retryable,
        retryAfterMs: error.retryAfterMs,
        requiredCapability: error.requiredCapability,
      );

  final ErrorCode code;
  final String message;
  final Map<String, String> details;
  final bool retryable;
  final int retryAfterMs;
  final String requiredCapability;

  ProtocolError toProto() {
    final proto = ProtocolError(
      code: code,
      message: message,
      retryable: retryable,
      retryAfterMs: retryAfterMs,
      requiredCapability: requiredCapability,
    );
    if (details.isNotEmpty) {
      proto.details.addAll(details);
    }
    return proto;
  }

  @override
  String toString() => 'V3ProtocolException(${code.name}): $message';
}

/// A single decoded wire frame delivered over a [V3FramedStream].
final class V3Frame {
  V3Frame({required this.flags, required this.dictId, required this.body});

  /// Packed 1-byte `flags` bitfield (see `FrameFlagBits`).
  final int flags;

  /// Pre-trained Zstd dictionary ID (`0` when codec != `ZSTD_DICT`).
  final int dictId;

  /// Raw frame body bytes (may be compressed depending on [codec]).
  final Uint8List body;

  /// Parsed compression codec from bits `0..1` of [flags].
  CompressionCodec get codec => switch (flags & frameFlagCodecMask) {
    0 => CompressionCodec.COMPRESSION_CODEC_RAW,
    1 => CompressionCodec.COMPRESSION_CODEC_ZSTD,
    2 => CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
    _ => CompressionCodec.COMPRESSION_CODEC_RESERVED,
  };

  bool get rawPayload => (flags & frameFlagRawPayload) != 0;

  /// Advisory client hint only; hosts MUST NOT trust this for 0-RTT admission.
  bool get idempotent => (flags & frameFlagIdempotent) != 0;

  bool get endOfStream => (flags & frameFlagEndOfStream) != 0;

  bool get microControl => (flags & frameFlagMicroControl) != 0;

  bool get hasReservedFlags => (flags & frameFlagReservedMask) != 0;

  /// Builds the corresponding [WireFrameHeader] value for this frame.
  WireFrameHeader get header => WireFrameHeader(
    bodyLength: body.length,
    codec: codec,
    rawPayload: rawPayload,
    idempotent: idempotent,
    endOfStream: endOfStream,
    microControl: microControl,
    dictId: dictId,
  );

  /// Encodes the full wire representation (`6B header + body`).
  Uint8List encodeWire() {
    final hdr = encodeWireHeader(header);
    final out = Uint8List(hdr.length + body.length);
    out.setAll(0, hdr);
    out.setAll(hdr.length, body);
    return out;
  }

  /// Validates the 1-byte [flags], [dictId], and [maxBytes] ceiling for a
  /// framed stream payload.
  static void validateFrame({
    required int flags,
    required int dictId,
    required int bodyLength,
    required int maxBytes,
    bool isControl = false,
  }) {
    if (flags < 0 || flags > 0xFF) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Frame flags out of uint8 range: $flags',
      );
    }
    if ((flags & frameFlagReservedMask) != 0) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Reserved frame header flag bits set: 0x${flags.toRadixString(16)}',
      );
    }
    final codecBits = flags & frameFlagCodecMask;
    if (codecBits == CompressionCodec.COMPRESSION_CODEC_RESERVED.value) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_UNSUPPORTED_CODEC,
        'Unsupported compression codec bits: $codecBits',
      );
    }
    if (dictId < 0 || dictId > 0xFF) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'dictId out of uint8 range: $dictId',
      );
    }
    final isZstdDict =
        codecBits == CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT.value;
    if (!isZstdDict && dictId != 0) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'dictId must be 0 when codec is not ZSTD_DICT (got $dictId)',
      );
    }
    if (isZstdDict && dictId == 0) {
      throw const V3ProtocolException(
        ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'dictId must be non-zero when codec is ZSTD_DICT',
      );
    }
    if (bodyLength > maxBytes) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
        'Frame body length $bodyLength exceeds limit $maxBytes',
        details: {'bodyLength': '$bodyLength', 'maxBytes': '$maxBytes'},
      );
    }
    if ((flags & frameFlagMicroControl) != 0) {
      if (!isControl) {
        throw const V3ProtocolException(
          ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'FRAME_FLAG_MICRO_CONTROL is only valid on STREAM_KIND_CONTROL',
        );
      }
      if (bodyLength != microControlBodyBytes ||
          codecBits != 0 ||
          dictId != 0 ||
          (flags &
                  (frameFlagRawPayload |
                      frameFlagIdempotent |
                      frameFlagEndOfStream)) !=
              0) {
        throw V3ProtocolException(
          ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid micro-control frame header/length '
          '(flags=0x${flags.toRadixString(16)}, dictId=$dictId, len=$bodyLength)',
        );
      }
    }
  }
}

/// Abstract bidirectional framed stream under ALPN `baocode/v3`.
///
/// Transport implementations (such as `bao_iroh`'s `IrohStreamV3`) bridge to
/// this interface so wire routing, handshake guards, ping tracking, and RPC
/// multiplexing remain pure Dart and testable in memory.
abstract interface class V3FramedStream {
  /// Whether this stream carried QUIC/TLS 0-RTT early data as reported
  /// authoritatively by the transport stack.
  bool get isEarlyData;

  /// Whether this stream has been closed or reset.
  bool get isClosed;

  /// Sets the signed QUIC send-stream priority (higher transmits first; see
  /// [quicPriorityToTransport]).
  void setPriority(int priority);

  /// Sends a framed message with explicit [flags], [dictId], and body [bytes].
  Future<void> sendFrame(int flags, int dictId, Uint8List bytes);

  /// Incoming frames in order until the peer finishes (done) or the stream
  /// breaks (with [V3ClosedException] or [V3ProtocolException]).
  Stream<V3Frame> get frames;

  /// Finishes the send half once queued frames drain.
  Future<void> finish();

  /// Aborts both directions immediately, discarding queued frames.
  void reset();
}

/// Abstract bidirectional raw byte stream under ALPN `baocode/v3` (for
/// `STREAM_KIND_RAW_TUNNEL`, blob chunk fast paths, or media streaming).
abstract interface class V3RawStream {
  /// Authoritative TLS/QUIC 0-RTT early-data indicator from the transport.
  bool get isEarlyData;

  /// Whether this stream has been closed or reset.
  bool get isClosed;

  /// Sets the signed QUIC send-stream priority (higher transmits first).
  void setPriority(int priority);

  /// Writes raw bytes directly onto the stream.
  Future<void> write(Uint8List bytes);

  /// Incoming raw byte chunks in order until clean EOF or error.
  Stream<Uint8List> get bytes;

  /// Finishes the send half once queued bytes drain.
  Future<void> finish();

  /// Aborts both directions immediately, discarding queued bytes.
  void reset();
}

/// Incoming stream accepted on a [V3Connection], tagged with its decoded
/// 1-byte `StreamKind` prefix (or raw prefix byte when validating faults).
sealed class V3IncomingStream {
  const V3IncomingStream({required this.prefixByte});

  /// Raw 1-byte `StreamKind` prefix read from the start of the stream.
  final int prefixByte;

  /// Whether this stream arrived during TLS/QUIC 0-RTT early data.
  bool get isEarlyData;

  /// Immediately aborts the underlying stream.
  void reset();
}

/// Incoming framed stream accepted on a [V3Connection].
final class V3IncomingFramedStream extends V3IncomingStream {
  const V3IncomingFramedStream({
    required super.prefixByte,
    required this.stream,
  });

  final V3FramedStream stream;

  @override
  bool get isEarlyData => stream.isEarlyData;

  @override
  void reset() => stream.reset();
}

/// Incoming raw byte stream accepted on a [V3Connection].
final class V3IncomingRawStream extends V3IncomingStream {
  const V3IncomingRawStream({required super.prefixByte, required this.stream});

  final V3RawStream stream;

  @override
  bool get isEarlyData => stream.isEarlyData;

  @override
  void reset() => stream.reset();
}

/// Abstract QUIC/TLS 1.3 connection speaking `baocode/v3`.
abstract interface class V3Connection {
  /// Remote peer identifier (public key hex).
  String get remote;

  /// ALPN negotiated during the TLS handshake (e.g. `baocode/v3`).
  String get negotiatedAlpn;

  /// Whether the connection is currently operating on TLS 0-RTT early data
  /// (authoritative transport indicator).
  bool get isEarlyData;

  /// Whether the 1-RTT TLS handshake has been confirmed.
  bool get handshakeConfirmed;

  /// Completes with the close reason once the connection ends.
  Future<String> get closed;

  bool get isClosed;

  /// Opens a framed bidirectional stream prefixed with [kind] and prioritized
  /// with [priority].
  Future<V3FramedStream> openFramed(StreamKind kind, QuicPriority priority);

  /// Opens a raw bidirectional byte stream prefixed with [kind] and
  /// prioritized with [priority].
  Future<V3RawStream> openRaw(StreamKind kind, QuicPriority priority);

  /// Incoming streams accepted from the peer in arrival order.
  Stream<V3IncomingStream> get incomingStreams;

  /// Closes the connection and tears down all active streams.
  void close([int code = 0]);
}

/// Diagnostic record of a stream opened on a [MemoryV3Connection].
final class MemoryOpenedStreamRecord {
  const MemoryOpenedStreamRecord({
    required this.prefixByte,
    required this.priority,
    required this.isRaw,
    required this.isEarlyData,
  });

  final int prefixByte;
  final int priority;
  final bool isRaw;
  final bool isEarlyData;

  StreamKind? get kind => StreamKind.valueOf(prefixByte);
}

/// In-memory [V3Connection] pair for deterministic pure-Dart unit testing.
///
/// Supports simulated 0-RTT early data, concurrent multi-stream delivery,
/// per-stream priority recording, invalid prefix injection, reset, and close.
class MemoryV3Connection implements V3Connection {
  MemoryV3Connection._({
    required this.remote,
    required this.negotiatedAlpn,
    required this._isEarlyData,
    required this._handshakeConfirmed,
    this._latency,
  });

  /// Creates two connected endpoints (`first`, `second`).
  static (MemoryV3Connection, MemoryV3Connection) pair({
    String a = 'peer-a',
    String b = 'peer-b',
    String negotiatedAlpn = alpnV3,
    bool isEarlyData = false,
    bool handshakeConfirmed = true,
    Duration? latency,
  }) {
    final first = MemoryV3Connection._(
      remote: b,
      negotiatedAlpn: negotiatedAlpn,
      isEarlyData: isEarlyData,
      handshakeConfirmed: handshakeConfirmed,
      latency: latency,
    );
    final second = MemoryV3Connection._(
      remote: a,
      negotiatedAlpn: negotiatedAlpn,
      isEarlyData: isEarlyData,
      handshakeConfirmed: handshakeConfirmed,
      latency: latency,
    );
    first._other = second;
    second._other = first;
    return (first, second);
  }

  @override
  final String remote;

  @override
  final String negotiatedAlpn;

  late MemoryV3Connection _other;
  bool _isEarlyData;
  bool _handshakeConfirmed;
  final Duration? _latency;
  final _incoming = StreamController<V3IncomingStream>();
  final _closed = Completer<String>();
  final List<MemoryOpenedStreamRecord> _openedRecords = [];
  final List<MemoryV3FramedStream> _framedStreams = [];
  final List<MemoryV3RawStream> _rawStreams = [];

  @override
  bool get isEarlyData => _isEarlyData;

  @override
  bool get handshakeConfirmed => _handshakeConfirmed;

  /// Records of streams opened by this endpoint (prefix byte, transport
  /// priority, raw flag, and early-data state).
  List<MemoryOpenedStreamRecord> get openedStreams =>
      List<MemoryOpenedStreamRecord>.unmodifiable(_openedRecords);

  /// Transitions both endpoints from 0-RTT early data to confirmed 1-RTT.
  void confirmHandshake() {
    for (final end in [this, _other]) {
      end._isEarlyData = false;
      end._handshakeConfirmed = true;
    }
  }

  @override
  Future<String> get closed => _closed.future;

  @override
  bool get isClosed => _closed.isCompleted;

  @override
  Stream<V3IncomingStream> get incomingStreams => _incoming.stream;

  @override
  Future<V3FramedStream> openFramed(
    StreamKind kind,
    QuicPriority priority, {
    bool? earlyDataOverride,
  }) => openFramedWithRawPrefix(
    kind.value,
    quicPriorityToTransport(priority),
    earlyDataOverride: earlyDataOverride,
  );

  /// Opens a framed stream with an arbitrary 1-byte [prefixByte] (useful for
  /// testing unknown `StreamKind` rejection).
  Future<MemoryV3FramedStream> openFramedWithRawPrefix(
    int prefixByte,
    int transportPriority, {
    bool? earlyDataOverride,
  }) async {
    if (isClosed) throw const V3ClosedException('closed');
    final early = earlyDataOverride ?? _isEarlyData;
    final (mine, theirs) = MemoryV3FramedStream.pair(
      isEarlyData: early,
      latency: _latency,
    );
    mine.setPriority(transportPriority);
    _openedRecords.add(
      MemoryOpenedStreamRecord(
        prefixByte: prefixByte,
        priority: transportPriority,
        isRaw: false,
        isEarlyData: early,
      ),
    );
    _framedStreams.add(mine);
    _other._framedStreams.add(theirs);
    if (!_other._incoming.isClosed) {
      _other._incoming.add(
        V3IncomingFramedStream(prefixByte: prefixByte, stream: theirs),
      );
    }
    return mine;
  }

  @override
  Future<V3RawStream> openRaw(
    StreamKind kind,
    QuicPriority priority, {
    bool? earlyDataOverride,
  }) => openRawWithRawPrefix(
    kind.value,
    quicPriorityToTransport(priority),
    earlyDataOverride: earlyDataOverride,
  );

  /// Opens a raw stream with an arbitrary 1-byte [prefixByte].
  Future<MemoryV3RawStream> openRawWithRawPrefix(
    int prefixByte,
    int transportPriority, {
    bool? earlyDataOverride,
  }) async {
    if (isClosed) throw const V3ClosedException('closed');
    final early = earlyDataOverride ?? _isEarlyData;
    final (mine, theirs) = MemoryV3RawStream.pair(
      isEarlyData: early,
      latency: _latency,
    );
    mine.setPriority(transportPriority);
    _openedRecords.add(
      MemoryOpenedStreamRecord(
        prefixByte: prefixByte,
        priority: transportPriority,
        isRaw: true,
        isEarlyData: early,
      ),
    );
    _rawStreams.add(mine);
    _other._rawStreams.add(theirs);
    if (!_other._incoming.isClosed) {
      _other._incoming.add(
        V3IncomingRawStream(prefixByte: prefixByte, stream: theirs),
      );
    }
    return mine;
  }

  @override
  void close([int code = 0]) {
    _end('closed($code)');
    _other._end('closed by peer($code)');
  }

  void _end(String reason) {
    if (isClosed) return;
    _closed.complete(reason);
    for (final stream in _framedStreams) {
      stream._break(reason);
    }
    for (final stream in _rawStreams) {
      stream._break(reason);
    }
    unawaited(_incoming.close());
  }
}

/// In-memory [V3FramedStream] used by [MemoryV3Connection].
class MemoryV3FramedStream implements V3FramedStream {
  MemoryV3FramedStream._({required this.isEarlyData, this._latency});

  static (MemoryV3FramedStream, MemoryV3FramedStream) pair({
    bool isEarlyData = false,
    Duration? latency,
  }) {
    final a = MemoryV3FramedStream._(
      isEarlyData: isEarlyData,
      latency: latency,
    );
    final b = MemoryV3FramedStream._(
      isEarlyData: isEarlyData,
      latency: latency,
    );
    a._other = b;
    b._other = a;
    return (a, b);
  }

  @override
  final bool isEarlyData;

  final Duration? _latency;
  late MemoryV3FramedStream _other;
  final _incoming = StreamController<V3Frame>();
  final List<int> _priorityHistory = [];
  int? _priority;
  bool _finished = false;
  bool _broken = false;
  bool _resetCalled = false;

  /// Latest transport priority passed to [setPriority].
  int? get priority => _priority;

  /// Full history of priority updates applied to this stream.
  List<int> get priorityHistory => List<int>.unmodifiable(_priorityHistory);

  /// Whether [reset] was invoked on this endpoint.
  bool get wasReset => _resetCalled;

  @override
  bool get isClosed => _broken || _finished;

  @override
  void setPriority(int priority) {
    _priority = priority;
    _priorityHistory.add(priority);
  }

  @override
  Future<void> sendFrame(int flags, int dictId, Uint8List bytes) async {
    if (_finished) throw const V3ClosedException('finished');
    if (_broken || _other._incoming.isClosed) {
      throw const V3ClosedException('reset');
    }
    final frame = V3Frame(
      flags: flags,
      dictId: dictId,
      body: Uint8List.fromList(bytes),
    );
    final delay = _latency;
    if (delay != null && delay > Duration.zero) {
      await Future<void>.delayed(delay);
      if (_broken || _other._incoming.isClosed) {
        throw const V3ClosedException('reset');
      }
    }
    _other._incoming.add(frame);
  }

  @override
  Stream<V3Frame> get frames => _incoming.stream;

  @override
  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    if (!_other._incoming.isClosed) {
      unawaited(_other._incoming.close());
    }
  }

  @override
  void reset() {
    _resetCalled = true;
    _break('reset');
    _other._break('reset by peer');
  }

  void _break(String reason) {
    if (_broken) return;
    _broken = true;
    if (!_incoming.isClosed) {
      _incoming.addError(V3ClosedException(reason));
      unawaited(_incoming.close());
    }
  }
}

/// In-memory [V3RawStream] used by [MemoryV3Connection].
class MemoryV3RawStream implements V3RawStream {
  MemoryV3RawStream._({required this.isEarlyData, this._latency});

  static (MemoryV3RawStream, MemoryV3RawStream) pair({
    bool isEarlyData = false,
    Duration? latency,
  }) {
    final a = MemoryV3RawStream._(isEarlyData: isEarlyData, latency: latency);
    final b = MemoryV3RawStream._(isEarlyData: isEarlyData, latency: latency);
    a._other = b;
    b._other = a;
    return (a, b);
  }

  @override
  final bool isEarlyData;

  final Duration? _latency;
  late MemoryV3RawStream _other;
  final _incoming = StreamController<Uint8List>();
  final List<int> _priorityHistory = [];
  int? _priority;
  bool _finished = false;
  bool _broken = false;
  bool _resetCalled = false;

  int? get priority => _priority;

  List<int> get priorityHistory => List<int>.unmodifiable(_priorityHistory);

  bool get wasReset => _resetCalled;

  @override
  bool get isClosed => _broken || _finished;

  @override
  void setPriority(int priority) {
    _priority = priority;
    _priorityHistory.add(priority);
  }

  @override
  Future<void> write(Uint8List bytes) async {
    if (_finished) throw const V3ClosedException('finished');
    if (_broken || _other._incoming.isClosed) {
      throw const V3ClosedException('reset');
    }
    final copy = Uint8List.fromList(bytes);
    final delay = _latency;
    if (delay != null && delay > Duration.zero) {
      await Future<void>.delayed(delay);
      if (_broken || _other._incoming.isClosed) {
        throw const V3ClosedException('reset');
      }
    }
    _other._incoming.add(copy);
  }

  @override
  Stream<Uint8List> get bytes => _incoming.stream;

  @override
  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    if (!_other._incoming.isClosed) {
      unawaited(_other._incoming.close());
    }
  }

  @override
  void reset() {
    _resetCalled = true;
    _break('reset');
    _other._break('reset by peer');
  }

  void _break(String reason) {
    if (_broken) return;
    _broken = true;
    if (!_incoming.isClosed) {
      _incoming.addError(V3ClosedException(reason));
      unawaited(_incoming.close());
    }
  }
}
