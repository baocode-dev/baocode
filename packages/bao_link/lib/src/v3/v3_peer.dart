import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart';

import 'v3_handshake.dart';
import 'v3_router.dart';
import 'v3_transport.dart';

/// Cooperative cancellation token wired to first-class `Cancel(reqId)` control
/// frames and dedicated stream resets.
class V3CancelToken {
  bool _cancelled = false;
  String? _reason;
  final _completer = Completer<String>();
  final List<void Function(String reason)> _listeners = [];

  bool get isCancelled => _cancelled;

  String? get reason => _reason;

  Future<String> get whenCancelled => _completer.future;

  /// Cancels this token once with [reason] and notifies all listeners
  /// synchronously.
  void cancel([String reason = 'cancelled']) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    if (!_completer.isCompleted) {
      _completer.complete(reason);
    }
    final snapshot = List<void Function(String reason)>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      listener(reason);
    }
  }

  /// Registers [listener] to run when cancelled (or immediately if already
  /// cancelled).
  void addListener(void Function(String reason) listener) {
    if (_cancelled) {
      listener(_reason ?? 'cancelled');
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function(String reason) listener) {
    _listeners.remove(listener);
  }

  /// Throws [V3ProtocolException] with [ErrorCode.ERROR_CODE_CANCELLED] if
  /// cancelled.
  void throwIfCancelled() {
    if (_cancelled) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_CANCELLED,
        _reason ?? 'cancelled',
      );
    }
  }
}

/// Tracks 9-byte Micro `PING`/`PONG` RTT samples using an EWMA filter and
/// computes the adaptive probe timeout `clamp(3 * srttMs, 2000ms, 8000ms)`.
class V3MicroPingTracker {
  V3MicroPingTracker({
    this.ewmaAlpha = 0.125,
    this.minTimeout = const Duration(milliseconds: 2000),
    this.maxTimeout = const Duration(milliseconds: 8000),
    this.defaultTimeout = const Duration(milliseconds: 3000),
    int Function()? monotonicUsNow,
  }) : _clockUs = monotonicUsNow ?? _defaultMonotonicUs;

  static final Stopwatch _stopwatch = Stopwatch()..start();

  static int _defaultMonotonicUs() => _stopwatch.elapsedMicroseconds;

  final double ewmaAlpha;
  final Duration minTimeout;
  final Duration maxTimeout;
  final Duration defaultTimeout;
  final int Function() _clockUs;

  double? _srttMs;
  Duration? _lastRtt;
  int _lastSentUs = 0;

  /// Current smoothed RTT in milliseconds, or `null` before the first sample.
  double? get srttMs => _srttMs;

  /// Most recent raw RTT measurement.
  Duration? get lastRtt => _lastRtt;

  /// Dynamic probe timeout: `clamp(3 * srttMs, 2000ms, 8000ms)` once at least
  /// one sample is recorded, or [defaultTimeout] beforehand.
  Duration get probeTimeout {
    final smoothed = _srttMs;
    if (smoothed == null) return defaultTimeout;
    final rawMs = (3.0 * smoothed).round();
    final clampedMs = rawMs.clamp(
      minTimeout.inMilliseconds,
      maxTimeout.inMilliseconds,
    );
    return Duration(milliseconds: clampedMs);
  }

  /// Generates a strictly monotonic microsecond timestamp for outgoing pings.
  int nextTimestampUs() {
    var now = _clockUs();
    if (now <= _lastSentUs) {
      now = _lastSentUs + 1;
    }
    _lastSentUs = now;
    return now;
  }

  /// Records a measured RTT sample computed from an echoed `monotonicUs`.
  Duration recordEcho(int echoedMonotonicUs) {
    final now = _clockUs();
    final rttUs = now >= echoedMonotonicUs ? now - echoedMonotonicUs : 0;
    final rtt = Duration(microseconds: rttUs);
    _lastRtt = rtt;
    final sampleMs = rttUs / 1000.0;
    final current = _srttMs;
    _srttMs = current == null
        ? sampleMs
        : (1.0 - ewmaAlpha) * current + ewmaAlpha * sampleMs;
    return rtt;
  }
}

/// Incoming RPC request delivered on a dedicated `STREAM_KIND_RPC` stream.
final class V3RpcRequest {
  const V3RpcRequest({
    required this.requestId,
    required this.method,
    required this.payload,
    required this.clientOpId,
    required this.isEarlyData,
    required this.traceId,
    required this.cancelToken,
    required this.stream,
    required this.envelope,
  });

  final int requestId;
  final String method;
  final Uint8List payload;

  /// Single-source-of-truth persistent idempotency key (16-byte UUIDv7).
  final Uint8List clientOpId;

  /// Authoritative TLS/QUIC 0-RTT early-data indicator for this stream.
  final bool isEarlyData;
  final String traceId;

  /// Immediately triggered when the peer sends a `Cancel(reqId)` control frame
  /// or resets this RPC stream.
  final V3CancelToken cancelToken;
  final V3FramedStream stream;
  final FrameEnvelope envelope;
}

/// Response returned from [V3Peer.callRpc].
final class V3RpcResponse {
  const V3RpcResponse({
    required this.requestId,
    required this.payload,
    required this.clientOpId,
    required this.traceId,
    required this.envelope,
  });

  final int requestId;
  final Uint8List payload;
  final Uint8List clientOpId;
  final String traceId;
  final FrameEnvelope envelope;
}

/// Incoming server-to-client push frame delivered on `STREAM_KIND_PUSH`.
final class V3PushMessage {
  const V3PushMessage({
    required this.subscriptionId,
    required this.method,
    required this.payload,
    required this.endOfStream,
    required this.envelope,
  });

  final int subscriptionId;
  final String method;
  final Uint8List payload;
  final bool endOfStream;
  final FrameEnvelope envelope;
}

/// Authoritative transport context passed to [V3SyncHelloHandler].
final class V3HandshakeContext {
  const V3HandshakeContext({
    required this.isEarlyData,
    required this.decision,
    required this.envelope,
  });

  final bool isEarlyData;
  final SyncHelloGuardDecision decision;
  final FrameEnvelope envelope;
}

/// Result returned by [V3Peer.sendSyncHello].
final class V3SyncHelloResult {
  const V3SyncHelloResult({required this.ack, this.trimResult});

  final SyncHelloAck ack;
  final SyncHelloTrimResult? trimResult;
}

/// Server-side RPC request handler.
typedef V3RpcHandler = FutureOr<Uint8List> Function(V3RpcRequest request);

/// Push event handler.
typedef V3PushHandler = FutureOr<void> Function(V3PushMessage message);

/// Server-side `SyncHello` handler (invoked only after [V3HandshakeGuard]
/// approves the request).
typedef V3SyncHelloHandler = FutureOr<SyncHelloAck> Function(
  SyncHello hello,
  V3HandshakeContext context,
);

/// Callback invoked when a control-stream protocol error (e.g.
/// `ERROR_CODE_FRAME_TOO_LARGE`) is observed.
typedef V3ProtocolErrorHandler = void Function(V3ProtocolException error);

final class _PendingPing {
  _PendingPing(this.completer, this.timer);

  final Completer<Duration> completer;
  final Timer timer;
}

final class _PendingControlRequest {
  _PendingControlRequest(this.completer, this.timer);

  final Completer<FrameEnvelope> completer;
  final Timer timer;
}

final class _PendingOutboundRpc {
  _PendingOutboundRpc({
    required this.stream,
    required this.completer,
    required this.cleanup,
  });

  final V3FramedStream stream;
  final Completer<V3RpcResponse> completer;
  final void Function() cleanup;
}

/// Full-duplex `baocode/v3` multi-stream session engine built over a
/// [V3Connection] and [V3Router].
///
/// Features:
/// - Persistent `CONTROL` stream (`CRITICAL` `+100`, 4 KiB frame cap) for
///   `SyncHello`/`Ack`, 9B Micro `PING`/`PONG`, first-class `Cancel`, and `Ack`
/// - Dedicated per-request `RPC` bidirectional streams (eliminating HOL
///   blocking) with `client_op_id` passthrough and instant `Cancel` + `reset()`
/// - Independent `PUSH` stream subscription dispatch
/// - Stream handle registration for `BLOB`, `RAW_TUNNEL`, and `MEDIA`
class V3Peer {
  V3Peer({
    required this.connection,
    this.handshakeGuard = const V3HandshakeGuard(),
    this.onSyncHello,
    this.onRpc,
    this.onPush,
    this.onBlobStream,
    this.onRawTunnelStream,
    this.onMediaStream,
    this.onProtocolError,
    V3MicroPingTracker? pingTracker,
    int Function()? monotonicUsNow,
  }) : _pingTracker =
           pingTracker ?? V3MicroPingTracker(monotonicUsNow: monotonicUsNow) {
    _router = V3Router(
      connection,
      onControl: _handleIncomingControl,
      onPush: _handleIncomingPush,
      onRpc: _handleIncomingRpc,
      onBlob: (stream) {
        final handler = onBlobStream;
        if (handler != null) {
          handler(stream);
        } else {
          stream.reset();
        }
      },
      onRawTunnel: (stream) {
        final handler = onRawTunnelStream;
        if (handler != null) {
          handler(stream);
        } else {
          stream.reset();
        }
      },
      onMedia: (stream) {
        final handler = onMediaStream;
        if (handler != null) {
          handler(stream);
        } else {
          stream.reset();
        }
      },
      onInvalidStream: (error, _) => onProtocolError?.call(error),
    );
    unawaited(
      connection.closed.then((_) {
        unawaited(close());
      }),
    );
    _router.start();
  }

  final V3Connection connection;
  final V3HandshakeGuard handshakeGuard;
  final V3SyncHelloHandler? onSyncHello;
  final V3RpcHandler? onRpc;
  final V3PushHandler? onPush;
  final void Function(V3IncomingStream stream)? onBlobStream;
  final void Function(V3IncomingStream stream)? onRawTunnelStream;
  final void Function(V3IncomingStream stream)? onMediaStream;
  final V3ProtocolErrorHandler? onProtocolError;

  final V3MicroPingTracker _pingTracker;
  late final V3Router _router;

  V3FramedStream? _controlStream;
  Future<V3FramedStream>? _openingControl;
  final Map<V3FramedStream, StreamSubscription<V3Frame>> _controlSubs = {};
  final List<StreamSubscription<V3Frame>> _auxSubs = [];

  int _nextRequestId = 1;
  bool _closed = false;

  final Map<int, _PendingPing> _pendingPings = {};
  final Map<int, _PendingControlRequest> _pendingControlRequests = {};
  final Map<int, _PendingOutboundRpc> _outboundRpcs = {};
  final Map<int, V3CancelToken> _inboundRpcTokens = {};
  final Map<int, V3FramedStream> _inboundRpcStreams = {};
  final Map<int, StreamController<V3PushMessage>> _pushSubscriptions = {};
  final Map<int, V3CancelToken> _subscriptionTokens = {};

  bool get isClosed => _closed;

  /// Current smoothed RTT (ms) derived from 9B Micro `PING`/`PONG` echoes.
  double? get srttMs => _pingTracker.srttMs;

  /// Adaptive probe timeout `clamp(3 * srttMs, 2000ms, 8000ms)`.
  Duration get probeTimeout => _pingTracker.probeTimeout;

  /// Underlying [V3Router] exposing stream openers and priority routing.
  V3Router get router => _router;

  Future<V3FramedStream> _ensureControlStream() async {
    if (_closed) throw const V3ClosedException('closed');
    final existing = _controlStream;
    if (existing != null && !existing.isClosed) return existing;
    final inFlight = _openingControl;
    if (inFlight != null) return inFlight;

    final future = _router.openControl().then((stream) {
      _openingControl = null;
      if (_closed) {
        stream.reset();
        throw const V3ClosedException('closed');
      }
      _attachControlStream(stream);
      return stream;
    });
    _openingControl = future;
    try {
      return await future;
    } on Object {
      _openingControl = null;
      rethrow;
    }
  }

  void _attachControlStream(V3FramedStream stream, {bool prefer = false}) {
    if (prefer || _controlStream == null || _controlStream!.isClosed) {
      _controlStream = stream;
    }
    if (_controlSubs.containsKey(stream)) return;
    final sub = stream.frames.listen(
      (frame) => _handleControlFrame(stream, frame),
      onError: (Object error) => _handleControlError(stream, error),
      onDone: () {
        _controlSubs.remove(stream);
        if (identical(_controlStream, stream)) {
          _controlStream = null;
        }
      },
    );
    _controlSubs[stream] = sub;
  }

  void _handleIncomingControl(StreamKind kind, V3FramedStream stream) {
    if (_closed) {
      stream.reset();
      return;
    }
    // Keep listening on both streams when both peers open CONTROL
    // simultaneously so no in-flight frames are silently dropped; only replace
    // the preferred outgoing control stream if we have none live.
    _attachControlStream(stream, prefer: false);
  }

  void _handleControlError(V3FramedStream stream, Object error) {
    if (error is V3ProtocolException) {
      onProtocolError?.call(error);
      if (!stream.isClosed && !_closed) {
        final errEnv = FrameEnvelope(error: error.toProto());
        final bytes = errEnv.writeToBuffer();
        if (bytes.length <= controlMaxFrameBytes) {
          unawaited(
            stream
                .sendFrame(
                  CompressionCodec.COMPRESSION_CODEC_RAW.value,
                  0,
                  bytes,
                )
                .catchError((_) {}),
          );
        }
      }
      return;
    }
    if (!_closed && identical(_controlStream, stream)) {
      _controlStream = null;
    }
    if (error is V3ClosedException) {
      _controlSubs.remove(stream);
    }
  }

  void _handleControlFrame(V3FramedStream stream, V3Frame frame) {
    if (_closed) return;

    // 9-byte micro-control PING/PONG fast path (zero protobuf decoding).
    if (frame.microControl) {
      final MicroControlFrame micro;
      try {
        final wire = frame.encodeWire();
        micro = decodeMicroControl(wire);
      } on FormatException catch (error) {
        onProtocolError?.call(
          V3ProtocolException(
            ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            error.message,
          ),
        );
        return;
      }

      if (micro.type == MicroControlType.ping) {
        final pongWire = encodeMicroPong(micro.monotonicUs);
        final pongBody = Uint8List.sublistView(pongWire, wireHeaderBytes);
        unawaited(
          stream
              .sendFrame(frameFlagMicroControl, 0, pongBody)
              .catchError((_) {}),
        );
      } else {
        final pending = _pendingPings.remove(micro.monotonicUs);
        if (pending != null) {
          pending.timer.cancel();
          final rtt = _pingTracker.recordEcho(micro.monotonicUs);
          if (!pending.completer.isCompleted) {
            pending.completer.complete(rtt);
          }
        }
      }
      return;
    }

    final FrameEnvelope envelope;
    try {
      envelope = FrameEnvelope.fromBuffer(frame.body);
    } on Object catch (error) {
      onProtocolError?.call(
        V3ProtocolException(
          ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid control FrameEnvelope: $error',
        ),
      );
      return;
    }

    if (envelope.hasCancel()) {
      final cancel = envelope.cancel;
      final reason = cancel.reason.isEmpty ? 'cancelled' : cancel.reason;
      final targetReq = cancel.targetRequestId.toInt();
      if (targetReq != 0) {
        final token = _inboundRpcTokens[targetReq];
        token?.cancel(reason);
        _inboundRpcStreams[targetReq]?.reset();
      }
      final targetSub = cancel.targetSubscriptionId.toInt();
      if (targetSub != 0) {
        _subscriptionTokens[targetSub]?.cancel(reason);
      }
      return;
    }

    if (envelope.replyTo != 0) {
      final pending = _pendingControlRequests.remove(envelope.replyTo.toInt());
      if (pending != null) {
        pending.timer.cancel();
        if (!pending.completer.isCompleted) {
          pending.completer.complete(envelope);
        }
      }
      return;
    }

    if (envelope.method == 'sync.hello') {
      unawaited(_handleSyncHelloRequest(stream, envelope));
      return;
    }

    if (envelope.hasError()) {
      onProtocolError?.call(V3ProtocolException.fromProto(envelope.error));
    }
  }

  Future<void> _handleSyncHelloRequest(
    V3FramedStream stream,
    FrameEnvelope envelope,
  ) async {
    final SyncHello hello;
    try {
      hello = SyncHello.fromBuffer(envelope.payloadBytes);
    } on Object catch (error) {
      await _sendControlEnvelopeSafe(
        stream,
        FrameEnvelope(
          replyTo: envelope.requestId,
          method: 'sync.hello',
          error: ProtocolError(
            code: ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            message: 'Invalid SyncHello payload: $error',
          ),
        ),
      );
      return;
    }

    // SECURITY: Always use transport-stack stream.isEarlyData, never client
    // flags or FrameEnvelope.idempotent.
    final decision = handshakeGuard.evaluateSyncHello(
      hello,
      transportIsEarlyData: stream.isEarlyData,
      envelope: envelope,
    );

    final SyncHelloAck ack;
    if (!decision.accepted) {
      ack = decision.buildRejectAck();
    } else if (onSyncHello != null) {
      try {
        ack = await onSyncHello!(
          hello,
          V3HandshakeContext(
            isEarlyData: stream.isEarlyData,
            decision: decision,
            envelope: envelope,
          ),
        );
      } on V3ProtocolException catch (error) {
        await _sendControlEnvelopeSafe(
          stream,
          FrameEnvelope(
            replyTo: envelope.requestId,
            method: 'sync.hello',
            error: error.toProto(),
          ),
        );
        return;
      } on Object catch (error) {
        await _sendControlEnvelopeSafe(
          stream,
          FrameEnvelope(
            replyTo: envelope.requestId,
            method: 'sync.hello',
            error: ProtocolError(
              code: ErrorCode.ERROR_CODE_INTERNAL,
              message: 'SyncHello handler failed: $error',
            ),
          ),
        );
        return;
      }
    } else {
      ack = SyncHelloAck(
        status: decision.status,
        protoVersion: protocolV3Version,
        earlyDataAccepted: decision.earlyDataAccepted,
        controlMaxFrameBytes: controlMaxFrameBytes,
      );
    }

    await _sendControlEnvelopeSafe(
      stream,
      FrameEnvelope(
        replyTo: envelope.requestId,
        method: 'sync.hello',
        payloadBytes: ack.writeToBuffer(),
      ),
    );
  }

  Future<void> _sendControlEnvelope(FrameEnvelope envelope) async {
    final bytes = envelope.writeToBuffer();
    if (bytes.length > controlMaxFrameBytes) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
        'Control envelope size ${bytes.length} exceeds $controlMaxFrameBytes',
      );
    }
    final stream = await _ensureControlStream();
    final flags = envelope.idempotent
        ? frameFlagIdempotent
        : CompressionCodec.COMPRESSION_CODEC_RAW.value;
    await stream.sendFrame(flags, 0, bytes);
  }

  Future<void> _sendControlEnvelopeSafe(
    V3FramedStream stream,
    FrameEnvelope envelope,
  ) async {
    if (_closed || stream.isClosed) return;
    final bytes = envelope.writeToBuffer();
    if (bytes.length > controlMaxFrameBytes) {
      onProtocolError?.call(
        V3ProtocolException(
          ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
          'Control envelope size ${bytes.length} exceeds $controlMaxFrameBytes',
        ),
      );
      return;
    }
    try {
      await stream.sendFrame(
        CompressionCodec.COMPRESSION_CODEC_RAW.value,
        0,
        bytes,
      );
    } on Object {
      // Stream closed while replying.
    }
  }

  /// Sends a 9-byte Micro `PING` frame (15 B wire) on `STREAM_KIND_CONTROL`,
  /// waits for the echoed `PONG`, updates EWMA `srttMs`, and returns RTT.
  Future<Duration> ping({Duration? timeout}) async {
    if (_closed) throw const V3ClosedException('closed');
    final stream = await _ensureControlStream();
    final effectiveTimeout = timeout ?? _pingTracker.probeTimeout;
    final timestampUs = _pingTracker.nextTimestampUs();
    final completer = Completer<Duration>();
    // Prevent unhandled zone errors if close() fails completer while awaiting
    // sendFrame() below; callers still receive the error via `completer.future`.
    completer.future.ignore();
    final timer = Timer(effectiveTimeout, () {
      final pending = _pendingPings.remove(timestampUs);
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.completeError(
          V3ProtocolException(
            ErrorCode.ERROR_CODE_DEADLINE_EXCEEDED,
            'Micro PING timed out after ${effectiveTimeout.inMilliseconds}ms',
          ),
        );
      }
    });
    _pendingPings[timestampUs] = _PendingPing(completer, timer);

    final pingWire = encodeMicroPing(timestampUs);
    final pingBody = Uint8List.sublistView(pingWire, wireHeaderBytes);
    try {
      await stream.sendFrame(frameFlagMicroControl, 0, pingBody);
    } on Object catch (error) {
      timer.cancel();
      _pendingPings.remove(timestampUs);
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
    return completer.future;
  }

  /// Sends [hello] on `STREAM_KIND_CONTROL`, optionally trimming it to the
  /// 4,096 B Control budget, and awaits the host's [SyncHelloAck].
  ///
  /// [idempotent] sets only the advisory client hint flag (`FRAME_FLAG_IDEMPOTENT`
  /// / `FrameEnvelope.idempotent`); compliant hosts never trust it for 0-RTT.
  Future<V3SyncHelloResult> sendSyncHello(
    SyncHello hello, {
    bool autoTrim = true,
    bool idempotent = false,
    Duration? timeout,
    String traceId = '',
  }) async {
    if (_closed) throw const V3ClosedException('closed');
    SyncHelloTrimResult? trimResult;
    final SyncHello outgoing;
    if (autoTrim) {
      trimResult = trimSyncHelloToBudget(
        hello,
        // Reserve modest margin for requestId / method / UTF-8 traceId fields.
        envelopeOverheadBytes: 48 + utf8.encode(traceId).length,
      );
      outgoing = trimResult.hello;
    } else {
      outgoing = hello;
    }

    final reqId = _nextRequestId++;
    final effectiveTimeout = timeout ?? _pingTracker.probeTimeout;
    final completer = Completer<FrameEnvelope>();
    // Prevent unhandled zone errors if close() fails completer while awaiting
    // _sendControlEnvelope() below; callers still receive it via responseFuture.
    completer.future.ignore();
    final responseFuture = completer.future;
    final timer = Timer(effectiveTimeout, () {
      final pending = _pendingControlRequests.remove(reqId);
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.completeError(
          V3ProtocolException(
            ErrorCode.ERROR_CODE_DEADLINE_EXCEEDED,
            'SyncHello timed out after ${effectiveTimeout.inMilliseconds}ms',
          ),
        );
      }
    });
    _pendingControlRequests[reqId] = _PendingControlRequest(completer, timer);

    final envelope = FrameEnvelope(
      requestId: Int64(reqId),
      method: 'sync.hello',
      idempotent: idempotent,
      payloadBytes: outgoing.writeToBuffer(),
      traceId: traceId,
    );

    try {
      await _sendControlEnvelope(envelope);
    } on Object catch (error) {
      timer.cancel();
      _pendingControlRequests.remove(reqId);
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }

    final reply = await responseFuture;
    if (reply.hasError()) {
      throw V3ProtocolException.fromProto(reply.error);
    }
    final ack = SyncHelloAck.fromBuffer(reply.payloadBytes);
    return V3SyncHelloResult(ack: ack, trimResult: trimResult);
  }

  /// Sends a first-class `Cancel` signal on `STREAM_KIND_CONTROL` (`CRITICAL`
  /// `+100`).
  Future<void> sendCancel({
    int targetRequestId = 0,
    int targetSubscriptionId = 0,
    String reason = '',
  }) {
    final env = FrameEnvelope(
      cancel: Cancel(
        targetRequestId: Int64(targetRequestId),
        targetSubscriptionId: Int64(targetSubscriptionId),
        reason: reason,
      ),
    );
    return _sendControlEnvelope(env);
  }

  /// Sends a flow-control/delivery `Ack` signal on `STREAM_KIND_CONTROL`.
  Future<void> sendAck({
    required int subscriptionId,
    required int ackedSeq,
    int creditFrames = 0,
    int creditBytes = 0,
    int rttMs = 0,
  }) {
    final env = FrameEnvelope(
      ack: Ack(
        subscriptionId: Int64(subscriptionId),
        ackedSeq: Int64(ackedSeq),
        creditFrames: creditFrames,
        creditBytes: Int64(creditBytes),
        rttMs: rttMs,
      ),
    );
    return _sendControlEnvelope(env);
  }

  /// Executes an RPC on a dedicated bidirectional `STREAM_KIND_RPC` stream so
  /// slow responses never head-of-line block control signals or peer RPCs.
  ///
  /// When [cancelToken] fires or [timeout] expires, immediately emits a
  /// first-class `Cancel(reqId)` on `STREAM_KIND_CONTROL` and resets the
  /// dedicated RPC stream.
  Future<V3RpcResponse> callRpc(
    String method,
    Uint8List payload, {
    V3CancelToken? cancelToken,
    Duration? timeout,
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_NORMAL,
    Uint8List? clientOpId,
    String traceId = '',
    bool idempotent = false,
  }) async {
    if (_closed) throw const V3ClosedException('closed');
    cancelToken?.throwIfCancelled();

    final reqId = _nextRequestId++;
    final rpcStream = await _router.openRpc(priority: priority);
    if (_closed) {
      rpcStream.reset();
      throw const V3ClosedException('closed');
    }
    if (cancelToken != null && cancelToken.isCancelled) {
      rpcStream.reset();
      cancelToken.throwIfCancelled();
    }
    final completer = Completer<V3RpcResponse>();
    // Prevent unhandled zone errors if close()/cancel() fails completer while
    // awaiting sendFrame() below; callers still receive it via completer.future.
    completer.future.ignore();
    var finished = false;
    Timer? timer;
    StreamSubscription<V3Frame>? sub;

    void cancelListener(String reason) {
      if (finished) return;
      finished = true;
      _outboundRpcs.remove(reqId);
      timer?.cancel();
      unawaited(sub?.cancel());
      unawaited(
        sendCancel(targetRequestId: reqId, reason: reason).catchError((_) {}),
      );
      rpcStream.reset();
      if (!completer.isCompleted) {
        completer.completeError(
          V3ProtocolException(ErrorCode.ERROR_CODE_CANCELLED, reason),
        );
      }
    }

    void cleanup() {
      finished = true;
      _outboundRpcs.remove(reqId);
      timer?.cancel();
      cancelToken?.removeListener(cancelListener);
      unawaited(sub?.cancel());
    }

    _outboundRpcs[reqId] = _PendingOutboundRpc(
      stream: rpcStream,
      completer: completer,
      cleanup: cleanup,
    );

    cancelToken?.addListener(cancelListener);
    if (timeout != null) {
      timer = Timer(timeout, () {
        if (finished) return;
        finished = true;
        _outboundRpcs.remove(reqId);
        cancelToken?.removeListener(cancelListener);
        unawaited(sub?.cancel());
        unawaited(
          sendCancel(
            targetRequestId: reqId,
            reason: 'timeout',
          ).catchError((_) {}),
        );
        rpcStream.reset();
        if (!completer.isCompleted) {
          completer.completeError(
            V3ProtocolException(
              ErrorCode.ERROR_CODE_DEADLINE_EXCEEDED,
              'RPC $method timed out after ${timeout.inMilliseconds}ms',
            ),
          );
        }
      });
    }

    sub = rpcStream.frames.listen(
      (frame) {
        if (finished) return;
        cleanup();
        try {
          final env = FrameEnvelope.fromBuffer(frame.body);
          if (env.hasError()) {
            if (!completer.isCompleted) {
              completer.completeError(V3ProtocolException.fromProto(env.error));
            }
          } else {
            if (!completer.isCompleted) {
              completer.complete(
                V3RpcResponse(
                  requestId: reqId,
                  payload: Uint8List.fromList(env.payloadBytes),
                  clientOpId: Uint8List.fromList(env.clientOpId),
                  traceId: env.traceId,
                  envelope: env,
                ),
              );
            }
          }
        } on Object catch (error) {
          if (!completer.isCompleted) {
            completer.completeError(error);
          }
        }
        unawaited(rpcStream.finish());
      },
      onError: (Object error) {
        if (finished) return;
        cleanup();
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
      onDone: () {
        if (finished) return;
        cleanup();
        if (!completer.isCompleted) {
          completer.completeError(
            const V3ClosedException('RPC stream closed before response'),
          );
        }
      },
    );

    final envelope = FrameEnvelope(
      requestId: Int64(reqId),
      method: method,
      idempotent: idempotent,
      clientOpId: clientOpId ?? const <int>[],
      payloadBytes: payload,
      endOfStream: true,
      traceId: traceId,
    );
    final flags = frameFlagEndOfStream | (idempotent ? frameFlagIdempotent : 0);

    try {
      await rpcStream.sendFrame(flags, 0, envelope.writeToBuffer());
    } on Object catch (error) {
      if (!finished) {
        cleanup();
        rpcStream.reset();
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      }
    }

    return completer.future;
  }

  void _handleIncomingRpc(StreamKind kind, V3FramedStream stream) {
    if (_closed) {
      stream.reset();
      return;
    }

    late final StreamSubscription<V3Frame> sub;
    var handled = false;
    int? activeReqId;
    V3CancelToken? cancelToken;

    sub = stream.frames.listen(
      (frame) {
        if (handled || _closed) return;
        handled = true;
        final FrameEnvelope env;
        try {
          env = FrameEnvelope.fromBuffer(frame.body);
        } on Object catch (error) {
          stream.reset();
          onProtocolError?.call(
            V3ProtocolException(
              ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              'Invalid RPC FrameEnvelope: $error',
            ),
          );
          unawaited(sub.cancel());
          _auxSubs.remove(sub);
          return;
        }

        final reqId = env.requestId.toInt();
        if (reqId == 0 || _inboundRpcTokens.containsKey(reqId)) {
          final reason = reqId == 0
              ? 'RPC request_id must be non-zero'
              : 'Duplicate in-flight RPC request_id: $reqId';
          unawaited(
            _sendRpcReplySafe(
              stream,
              FrameEnvelope(
                replyTo: env.requestId,
                method: env.method,
                clientOpId: env.clientOpId,
                error: ProtocolError(
                  code: ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
                  message: reason,
                ),
                traceId: env.traceId,
              ),
            ).whenComplete(() {
              unawaited(sub.cancel());
              _auxSubs.remove(sub);
            }),
          );
          return;
        }

        final token = V3CancelToken();
        activeReqId = reqId;
        cancelToken = token;
        _inboundRpcTokens[reqId] = token;
        _inboundRpcStreams[reqId] = stream;

        unawaited(
          _executeInboundRpc(stream, env, reqId, token).whenComplete(() {
            if (identical(_inboundRpcTokens[reqId], token)) {
              _inboundRpcTokens.remove(reqId);
            }
            if (identical(_inboundRpcStreams[reqId], stream)) {
              _inboundRpcStreams.remove(reqId);
            }
            unawaited(sub.cancel());
            _auxSubs.remove(sub);
          }),
        );
      },
      onError: (Object error) {
        if (error is V3ProtocolException) {
          onProtocolError?.call(error);
          stream.reset();
        }
        cancelToken?.cancel('stream reset');
        final reqId = activeReqId;
        final token = cancelToken;
        if (reqId != null && token != null) {
          if (identical(_inboundRpcTokens[reqId], token)) {
            _inboundRpcTokens.remove(reqId);
          }
          if (identical(_inboundRpcStreams[reqId], stream)) {
            _inboundRpcStreams.remove(reqId);
          }
        }
        _auxSubs.remove(sub);
      },
      onDone: () {
        if (!handled) {
          _auxSubs.remove(sub);
        }
      },
    );
    _auxSubs.add(sub);
  }

  Future<void> _executeInboundRpc(
    V3FramedStream stream,
    FrameEnvelope env,
    int reqId,
    V3CancelToken token,
  ) async {
    // SECURITY: Enforce the strict read-only allowlist on authoritative TLS
    // 0-RTT early data before invoking any RPC handler; never trust
    // env.idempotent.
    if (stream.isEarlyData) {
      var readOnly = false;
      if (env.method == 'session.sync') {
        try {
          readOnly = SessionSyncRequest.fromBuffer(env.payloadBytes).readOnly;
        } on Object {
          readOnly = false;
        }
      }
      if (!handshakeGuard.allowEarlyDataRpc(
        env.method,
        readOnly: readOnly,
        envelope: env,
      )) {
        await _sendRpcReplySafe(
          stream,
          FrameEnvelope(
            replyTo: Int64(reqId),
            method: env.method,
            clientOpId: env.clientOpId,
            error: ProtocolError(
              code: ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              message:
                  'Method ${env.method} is not allowed in QUIC 0-RTT early '
                  'data; retry after 1-RTT handshake confirmation',
              retryable: true,
            ),
            traceId: env.traceId,
          ),
        );
        return;
      }
    }

    final handler = onRpc;
    if (handler == null) {
      await _sendRpcReplySafe(
        stream,
        FrameEnvelope(
          replyTo: Int64(reqId),
          method: env.method,
          error: ProtocolError(
            code: ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
            message: 'No RPC handler registered for ${env.method}',
          ),
        ),
      );
      return;
    }

    try {
      final resultBytes = await handler(
        V3RpcRequest(
          requestId: reqId,
          method: env.method,
          payload: Uint8List.fromList(env.payloadBytes),
          clientOpId: Uint8List.fromList(env.clientOpId),
          isEarlyData: stream.isEarlyData,
          traceId: env.traceId,
          cancelToken: token,
          stream: stream,
          envelope: env,
        ),
      );
      if (token.isCancelled || _closed || stream.isClosed) return;
      await _sendRpcReplySafe(
        stream,
        FrameEnvelope(
          replyTo: Int64(reqId),
          method: env.method,
          clientOpId: env.clientOpId,
          payloadBytes: resultBytes,
          endOfStream: true,
          traceId: env.traceId,
        ),
      );
    } on V3ProtocolException catch (error) {
      if (token.isCancelled || _closed || stream.isClosed) return;
      await _sendRpcReplySafe(
        stream,
        FrameEnvelope(
          replyTo: Int64(reqId),
          method: env.method,
          clientOpId: env.clientOpId,
          error: error.toProto(),
          traceId: env.traceId,
        ),
      );
    } on Object catch (error) {
      if (token.isCancelled || _closed || stream.isClosed) return;
      await _sendRpcReplySafe(
        stream,
        FrameEnvelope(
          replyTo: Int64(reqId),
          method: env.method,
          clientOpId: env.clientOpId,
          error: ProtocolError(
            code: ErrorCode.ERROR_CODE_INTERNAL,
            message: '$error',
          ),
          traceId: env.traceId,
        ),
      );
    }
  }

  Future<void> _sendRpcReplySafe(
    V3FramedStream stream,
    FrameEnvelope reply,
  ) async {
    if (_closed || stream.isClosed) return;
    try {
      await stream.sendFrame(frameFlagEndOfStream, 0, reply.writeToBuffer());
      await stream.finish();
    } on Object {
      // Peer cancelled or reset stream in transit.
    }
  }

  /// Opens an outgoing `STREAM_KIND_PUSH` stream (defaults to `HIGH` / `+50`).
  Future<V3RoutedFramedStream> openPushStream({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_HIGH,
  }) => _router.openPush(priority: priority);

  /// Sends a single push event over [pushStream].
  Future<void> sendPushFrame(
    V3FramedStream pushStream, {
    required int subscriptionId,
    required Uint8List payload,
    String method = '',
    bool endOfStream = false,
    String traceId = '',
  }) {
    final env = FrameEnvelope(
      subscriptionId: Int64(subscriptionId),
      method: method,
      payloadBytes: payload,
      endOfStream: endOfStream,
      traceId: traceId,
    );
    final flags = endOfStream ? frameFlagEndOfStream : 0;
    return pushStream.sendFrame(flags, 0, env.writeToBuffer());
  }

  /// Subscribes to incoming push messages carrying [subscriptionId].
  Stream<V3PushMessage> subscribePush(int subscriptionId) {
    final existing = _pushSubscriptions[subscriptionId];
    if (existing != null) return existing.stream;
    final controller = StreamController<V3PushMessage>.broadcast(
      onCancel: () {
        if (!_pushSubscriptions.containsKey(subscriptionId)) return;
        final removed = _pushSubscriptions.remove(subscriptionId);
        if (removed != null && !removed.isClosed) {
          unawaited(removed.close());
        }
      },
    );
    _pushSubscriptions[subscriptionId] = controller;
    return controller.stream;
  }

  /// Registers a [V3CancelToken] bound to incoming `Cancel` signals targeting
  /// [subscriptionId].
  void registerSubscriptionToken(int subscriptionId, V3CancelToken token) {
    _subscriptionTokens[subscriptionId] = token;
  }

  void unregisterSubscriptionToken(int subscriptionId) {
    _subscriptionTokens.remove(subscriptionId);
  }

  void _handleIncomingPush(StreamKind kind, V3FramedStream stream) {
    if (_closed) {
      stream.reset();
      return;
    }
    late final StreamSubscription<V3Frame> sub;
    sub = stream.frames.listen(
      (frame) {
        if (_closed) return;
        final FrameEnvelope env;
        try {
          env = FrameEnvelope.fromBuffer(frame.body);
        } on Object catch (error) {
          onProtocolError?.call(
            V3ProtocolException(
              ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              'Invalid push FrameEnvelope: $error',
            ),
          );
          return;
        }
        final message = V3PushMessage(
          subscriptionId: env.subscriptionId.toInt(),
          method: env.method,
          payload: Uint8List.fromList(env.payloadBytes),
          endOfStream: env.endOfStream || frame.endOfStream,
          envelope: env,
        );
        onPush?.call(message);
        final controller = _pushSubscriptions[message.subscriptionId];
        if (controller != null && !controller.isClosed) {
          controller.add(message);
          if (message.endOfStream) {
            _pushSubscriptions.remove(message.subscriptionId);
            unawaited(controller.close());
          }
        }
      },
      onError: (Object error) {
        if (error is V3ProtocolException) {
          onProtocolError?.call(error);
        }
        _auxSubs.remove(sub);
      },
      onDone: () {
        _auxSubs.remove(sub);
      },
    );
    _auxSubs.add(sub);
  }

  /// Opens a `STREAM_KIND_BLOB` stream (defaults to `LOW` / `-50`).
  Future<V3IncomingStream> openBlobStream({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_LOW,
    bool raw = false,
  }) => _router.openBlob(priority: priority, raw: raw);

  /// Opens a `STREAM_KIND_RAW_TUNNEL` stream (defaults to `NORMAL` / `0`).
  Future<V3IncomingStream> openRawTunnelStream({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_NORMAL,
    bool raw = true,
  }) => _router.openRawTunnel(priority: priority, raw: raw);

  /// Opens a `STREAM_KIND_MEDIA` stream (defaults to `LOW` / `-50`).
  Future<V3IncomingStream> openMediaStream({
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_LOW,
    bool raw = false,
  }) => _router.openMedia(priority: priority, raw: raw);

  /// Cleanly closes the peer, canceling all pending RPCs, pings, control
  /// requests, inbound cancel tokens, timers, and stream subscriptions.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    const closedError = V3ClosedException('peer closed');

    for (final pending in _pendingPings.values) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(closedError);
      }
    }
    _pendingPings.clear();

    for (final pending in _pendingControlRequests.values) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(closedError);
      }
    }
    _pendingControlRequests.clear();

    final outbound = _outboundRpcs.values.toList();
    _outboundRpcs.clear();
    for (final rpc in outbound) {
      rpc.cleanup();
      rpc.stream.reset();
      if (!rpc.completer.isCompleted) {
        rpc.completer.completeError(closedError);
      }
    }

    for (final token in _inboundRpcTokens.values) {
      token.cancel('peer closed');
    }
    _inboundRpcTokens.clear();
    for (final stream in _inboundRpcStreams.values) {
      stream.reset();
    }
    _inboundRpcStreams.clear();

    for (final token in _subscriptionTokens.values) {
      token.cancel('peer closed');
    }
    _subscriptionTokens.clear();

    for (final controller in _pushSubscriptions.values) {
      if (!controller.isClosed) {
        unawaited(controller.close());
      }
    }
    _pushSubscriptions.clear();

    final controlSubs = _controlSubs.values.toList();
    _controlSubs.clear();
    _controlStream = null;
    for (final sub in controlSubs) {
      await sub.cancel();
    }

    final subs = _auxSubs.toList();
    _auxSubs.clear();
    for (final sub in subs) {
      await sub.cancel();
    }

    await _router.stop();
    if (!connection.isClosed) {
      connection.close();
    }
  }
}
