import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:bao_iroh/bao_iroh.dart';
import 'package:bao_proto/bao_proto.dart';

import '../connection.dart';
import 'v3_transport.dart';

/// Wire ALPN token for BaoCode Protocol v3.
const String irohV3Alpn = alpnV3;

/// Wire ALPN token for legacy BaoCode Link v2.
const String irohV2Alpn = alpnLinkV2;

/// Default dual-ALPN offer list preferring `baocode/v3` with seamless fallback
/// to `baocode/link/2`.
const List<String> irohDualAlpns = [alpnV3, alpnLinkV2];

/// High-bit tag applied to the 1-byte `StreamKind` prefix frame when opening a
/// [V3RawStream] over [IrohV3Connection]'s unified `acceptV3()` queue.
const int irohV3RawStreamMarker = 0x80;

/// Maps an arbitrary signed transport priority strictly onto the 4 native
/// [IrohStreamPriority] tiers (`+100`, `+50`, `0`, `-50`).
int mapV3PriorityToIroh(int priority) {
  if (priority >= IrohStreamPriority.control) {
    return IrohStreamPriority.control;
  }
  if (priority >= IrohStreamPriority.interactive) {
    return IrohStreamPriority.interactive;
  }
  if (priority >= IrohStreamPriority.normal) {
    return IrohStreamPriority.normal;
  }
  return IrohStreamPriority.bulk;
}

/// Maps a logical [QuicPriority] enum value strictly onto its native
/// [IrohStreamPriority] tier (`+100`, `+50`, `0`, `-50`).
int mapQuicPriorityToIroh(QuicPriority priority) =>
    mapV3PriorityToIroh(quicPriorityToTransport(priority));

/// Bridges a native [IrohStreamV3] (Zstd + `dict_v1`, 6-byte wire header,
/// authoritative `noq::RecvStream::is_0rtt()`) to [V3FramedStream].
class IrohV3FramedStream implements V3FramedStream {
  IrohV3FramedStream(this._stream, {bool? isEarlyDataOverride})
    : _isEarlyData = isEarlyDataOverride ?? _stream.isEarlyData;

  final IrohStreamV3 _stream;
  final bool _isEarlyData;

  bool _sent = false;
  bool _received = false;
  bool _reset = false;
  bool _released = false;
  bool _lastFrameEarlyData = false;

  /// Underlying native stream handle for low-level diagnostics.
  IrohStreamV3 get rawStream => _stream;

  /// Authoritative TLS/QUIC early-data status of the latest decoded frame.
  bool get lastFrameEarlyData => _lastFrameEarlyData;

  @override
  bool get isEarlyData => _isEarlyData;

  @override
  bool get isClosed => _released || _reset || (_sent && _received);

  @override
  void setPriority(int priority) {
    if (_released || _reset) return;
    _stream.setPriority(mapV3PriorityToIroh(priority));
  }

  @override
  Future<void> sendFrame(int flags, int dictId, Uint8List bytes) async {
    if (_sent || _reset || _released) {
      throw const V3ClosedException('stream closed');
    }
    // Native `frame_v3.rs` owns codec selection (RAW <256B, ZSTD_DICT
    // 256B..16KiB, stateless ZSTD >16KiB) and rejects caller-supplied codec
    // bits, so strip `codecMask` before crossing FFI.
    final extraFlags = flags & ~IrohFrameV3Flags.codecMask;
    try {
      if ((extraFlags & IrohFrameV3Flags.microControl) != 0) {
        await _stream.send(bytes, flags: IrohFrameV3Flags.microControl);
      } else if ((extraFlags & IrohFrameV3Flags.rawPayload) != 0) {
        await _stream.sendRaw(bytes, flags: extraFlags);
      } else {
        await _stream.send(bytes, flags: extraFlags);
      }
    } on IrohClosedException catch (error) {
      _sent = true;
      _releaseIfDone();
      throw V3ClosedException(error.reason);
    } on IrohException catch (error) {
      throw V3ProtocolException(ErrorCode.ERROR_CODE_INTERNAL, error.message);
    }
  }

  @override
  late final Stream<V3Frame> frames = () {
    StreamSubscription<IrohV3Frame>? upstream;
    late final StreamController<V3Frame> controller;
    controller = StreamController<V3Frame>(
      onListen: () {
        upstream = _stream.frames.listen(
          (frame) {
            _lastFrameEarlyData = frame.isEarlyData;
            controller.add(
              V3Frame(
                flags: frame.flags,
                dictId: frame.dictId,
                body: frame.payload,
              ),
            );
          },
          onError: (Object error, StackTrace stack) {
            _received = true;
            _releaseIfDone();
            if (error is IrohClosedException) {
              controller.addError(V3ClosedException(error.reason), stack);
            } else if (error is IrohException) {
              controller.addError(
                V3ProtocolException(
                  ErrorCode.ERROR_CODE_INTERNAL,
                  error.message,
                ),
                stack,
              );
            } else {
              controller.addError(error, stack);
            }
          },
          onDone: () {
            _received = true;
            _releaseIfDone();
            unawaited(controller.close());
          },
        );
      },
      onPause: () => upstream?.pause(),
      onResume: () => upstream?.resume(),
      onCancel: () {
        _received = true;
        _releaseIfDone();
        final sub = upstream;
        upstream = null;
        return sub?.cancel();
      },
    );
    return controller.stream;
  }();

  @override
  Future<void> finish() async {
    if (_sent || _reset || _released) return;
    _sent = true;
    try {
      await _stream.finish();
    } on Object {
      // Underlying stream already finished or reset.
    } finally {
      _releaseIfDone();
    }
  }

  @override
  void reset() {
    if (_released) return;
    _reset = true;
    _sent = true;
    _received = true;
    _released = true;
    _stream
      ..reset()
      ..release();
  }

  void _releaseIfDone() {
    if (!_released && _sent && _received) {
      _released = true;
      _stream.release();
    }
  }
}

/// Bridges a native unframed [IrohRawStream] to [V3RawStream].
class IrohV3RawStream implements V3RawStream {
  IrohV3RawStream(this._stream, {this.isEarlyData = false});

  final IrohRawStream _stream;

  @override
  final bool isEarlyData;

  bool _sent = false;
  bool _received = false;
  bool _reset = false;
  bool _released = false;

  /// Underlying native raw stream handle.
  IrohRawStream get rawStream => _stream;

  @override
  bool get isClosed => _released || _reset || (_sent && _received);

  @override
  void setPriority(int priority) {
    if (_released || _reset) return;
    _stream.setPriority(mapV3PriorityToIroh(priority));
  }

  @override
  Future<void> write(Uint8List bytes) async {
    if (_sent || _reset || _released) {
      throw const V3ClosedException('stream closed');
    }
    try {
      await _stream.write(bytes);
    } on IrohClosedException catch (error) {
      _sent = true;
      _releaseIfDone();
      throw V3ClosedException(error.reason);
    } on IrohException catch (error) {
      throw V3ClosedException(error.message);
    }
  }

  @override
  late final Stream<Uint8List> bytes = () {
    late final StreamController<Uint8List> controller;
    var pumping = false;
    Future<void> pump() async {
      if (pumping) return;
      pumping = true;
      try {
        while (!controller.isPaused && !controller.isClosed && !_reset) {
          final Uint8List? chunk;
          try {
            chunk = await _stream.read(maxBytes: 65536);
          } on IrohClosedException catch (error) {
            _received = true;
            _releaseIfDone();
            if (!controller.isClosed) {
              controller.addError(V3ClosedException(error.reason));
              await controller.close();
            }
            return;
          } on Object catch (error) {
            _received = true;
            _releaseIfDone();
            if (!controller.isClosed) {
              controller.addError(V3ClosedException('$error'));
              await controller.close();
            }
            return;
          }
          if (chunk == null) {
            _received = true;
            _releaseIfDone();
            if (!controller.isClosed) {
              await controller.close();
            }
            return;
          }
          controller.add(chunk);
        }
      } finally {
        pumping = false;
      }
    }

    controller = StreamController<Uint8List>(
      onListen: pump,
      onResume: pump,
      onCancel: () {
        _received = true;
        _releaseIfDone();
      },
    );
    return controller.stream;
  }();

  @override
  Future<void> finish() async {
    if (_sent || _reset || _released) return;
    _sent = true;
    try {
      await _stream.finish();
    } on Object {
      // Already closed.
    } finally {
      _releaseIfDone();
    }
  }

  @override
  void reset() {
    if (_released) return;
    _reset = true;
    _sent = true;
    _received = true;
    _released = true;
    _stream
      ..reset()
      ..release();
  }

  void _releaseIfDone() {
    if (!_released && _sent && _received) {
      _released = true;
      _stream.release();
    }
  }
}

/// Multiplexed raw-byte stream running over an [IrohStreamV3] with
/// `RAW_PAYLOAD` framing so [IrohV3Connection] never mixes `acceptV3()` and
/// `acceptRaw()` on the same underlying QUIC `accept_bi` queue.
final class _IrohV3FramedByteStream implements V3RawStream {
  _IrohV3FramedByteStream(this._stream, {bool? isEarlyDataOverride})
    : _isEarlyData = isEarlyDataOverride ?? _stream.isEarlyData;

  final IrohStreamV3 _stream;
  final bool _isEarlyData;

  bool _sent = false;
  bool _received = false;
  bool _reset = false;
  bool _released = false;

  @override
  bool get isEarlyData => _isEarlyData;

  @override
  bool get isClosed => _released || _reset || (_sent && _received);

  @override
  void setPriority(int priority) {
    if (_released || _reset) return;
    _stream.setPriority(mapV3PriorityToIroh(priority));
  }

  /// Maximum uncompressed raw-payload frame chunk written per `sendRaw` call
  /// so arbitrarily large writes never exceed `frame_v3.rs`'s 32 MiB ceiling.
  static const int maxChunkBytes = 1024 * 1024;

  @override
  Future<void> write(Uint8List bytes) async {
    if (_sent || _reset || _released) {
      throw const V3ClosedException('stream closed');
    }
    if (bytes.isEmpty) return;
    try {
      for (var offset = 0; offset < bytes.length; offset += maxChunkBytes) {
        if (_sent || _reset || _released) {
          throw const V3ClosedException('stream closed');
        }
        final end = offset + maxChunkBytes < bytes.length
            ? offset + maxChunkBytes
            : bytes.length;
        final chunk = (offset == 0 && end == bytes.length)
            ? bytes
            : Uint8List.sublistView(bytes, offset, end);
        await _stream.sendRaw(chunk, flags: IrohFrameV3Flags.rawPayload);
      }
    } on IrohClosedException catch (error) {
      _sent = true;
      _releaseIfDone();
      throw V3ClosedException(error.reason);
    } on IrohException catch (error) {
      throw V3ClosedException(error.message);
    }
  }

  @override
  late final Stream<Uint8List> bytes = () {
    StreamSubscription<IrohV3Frame>? upstream;
    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(
      onListen: () {
        upstream = _stream.frames.listen(
          (frame) => controller.add(frame.payload),
          onError: (Object error, StackTrace stack) {
            _received = true;
            _releaseIfDone();
            if (error is IrohClosedException) {
              controller.addError(V3ClosedException(error.reason), stack);
            } else {
              controller.addError(V3ClosedException('$error'), stack);
            }
          },
          onDone: () {
            _received = true;
            _releaseIfDone();
            unawaited(controller.close());
          },
        );
      },
      onPause: () => upstream?.pause(),
      onResume: () => upstream?.resume(),
      onCancel: () {
        _received = true;
        _releaseIfDone();
        final sub = upstream;
        upstream = null;
        return sub?.cancel();
      },
    );
    return controller.stream;
  }();

  @override
  Future<void> finish() async {
    if (_sent || _reset || _released) return;
    _sent = true;
    try {
      await _stream.finish();
    } on Object {
      // Already closed.
    } finally {
      _releaseIfDone();
    }
  }

  @override
  void reset() {
    if (_released) return;
    _reset = true;
    _sent = true;
    _received = true;
    _released = true;
    _stream
      ..reset()
      ..release();
  }

  void _releaseIfDone() {
    if (!_released && _sent && _received) {
      _released = true;
      _stream.release();
    }
  }
}

/// Bridges a real [IrohConnection] speaking `baocode/v3` to [V3Connection].
///
/// Every opened stream sends a single uncompressed 1-byte `StreamKind` prefix
/// frame (`rawPayload`, with [irohV3RawStreamMarker] set for raw streams) so
/// all 6 `StreamKind` roles multiplex safely over `acceptV3()` without ever
/// mixing `acceptRaw()` on the shared QUIC `accept_bi` queue.
///
/// The accept loop starts eagerly on construction so server-side TLS 0-RTT
/// streams are captured via `accept_bi_with_early()` before 1-RTT completion,
/// preserving authoritative `noq::RecvStream::is_0rtt()`.
class IrohV3Connection implements V3Connection {
  IrohV3Connection(
    this._connection, {
    this.prefixReadTimeout = const Duration(seconds: 5),
    this.maxBufferedIncomingStreams = 64,
  }) : assert(maxBufferedIncomingStreams >= 1),
       _handshakeConfirmed = !_connection.isEarlyData {
    _incomingController = StreamController<V3IncomingStream>(
      onListen: _flushBufferedIncoming,
      onCancel: _drainBufferedIncoming,
    );
    if (!_handshakeConfirmed || _connection.remote.isEmpty) {
      _connection.handshakeConfirmed
          .then((result) {
            _handshakeConfirmed = result.confirmed;
            if (result.remote.isNotEmpty) {
              _confirmedRemote = result.remote;
            }
          })
          .catchError((_) {});
    }
    _connection.closed
        .then((_) {
          _stopping = true;
          _drainBufferedIncoming();
          if (!_incomingController.isClosed) {
            unawaited(_incomingController.close());
          }
        })
        .catchError((_) {});
    unawaited(_pumpIncoming());
  }

  final IrohConnection _connection;

  /// Bounded timeout while awaiting a peer's 1-byte `StreamKind` prefix frame.
  final Duration prefixReadTimeout;

  /// Maximum incoming streams buffered before a listener attaches (excess
  /// streams are immediately reset to prevent 0-RTT queue flooding).
  final int maxBufferedIncomingStreams;

  bool _handshakeConfirmed;
  String? _confirmedRemote;
  bool _stopping = false;
  final Queue<V3IncomingStream> _bufferedIncoming = Queue<V3IncomingStream>();
  late final StreamController<V3IncomingStream> _incomingController;

  void _emitIncoming(V3IncomingStream incoming) {
    if (_stopping || _incomingController.isClosed) {
      incoming.reset();
      return;
    }
    if (_incomingController.hasListener) {
      _incomingController.add(incoming);
      return;
    }
    if (_bufferedIncoming.length >= maxBufferedIncomingStreams) {
      incoming.reset();
      return;
    }
    _bufferedIncoming.addLast(incoming);
  }

  void _flushBufferedIncoming() {
    while (_bufferedIncoming.isNotEmpty &&
        !_stopping &&
        !_incomingController.isClosed &&
        _incomingController.hasListener) {
      _incomingController.add(_bufferedIncoming.removeFirst());
    }
  }

  void _drainBufferedIncoming() {
    while (_bufferedIncoming.isNotEmpty) {
      _bufferedIncoming.removeFirst().reset();
    }
  }

  /// Underlying native [IrohConnection].
  IrohConnection get rawConnection => _connection;

  /// Future completing when the native TLS 1.3 handshake confirms.
  Future<IrohHandshakeConfirmation> get handshakeConfirmedFuture =>
      _connection.handshakeConfirmed;

  /// Whether TLS 0-RTT was attempted on this connection.
  bool get zeroRttAttempted => _connection.zeroRttAttempted;

  /// Latest native 0-RTT state string (`pending`, `accepted`, `rejected`,
  /// `completed1Rtt`, etc.).
  String get zeroRttStatus => _connection.zeroRttStatus;

  /// Snapshot of selected-path and QUIC congestion-controller statistics.
  Future<IrohConnectionStats> stats() => _connection.stats();

  /// Current path snapshot for this connection.
  Future<IrohPathInfo> path() => _connection.info();

  /// Path-change notifications until closed.
  Stream<IrohPathInfo> get paths => _connection.watch();

  /// Current selected path converted to a transport-agnostic [LinkPath].
  Future<LinkPath> linkPath() async {
    try {
      return linkPathFromIroh(await _connection.info());
    } on Object {
      return LinkPath.none;
    }
  }

  /// Deduplicated [LinkPath] updates until closed.
  Stream<LinkPath> get linkPaths async* {
    LinkPath? last;
    await for (final info in _connection.watch()) {
      final next = linkPathFromIroh(info);
      if (next != last) yield last = next;
    }
  }

  /// Converts an [IrohPathInfo] snapshot into a [LinkPath] using the same
  /// LAN/direct/relay classification as legacy `IrohLinkConnection`.
  static LinkPath linkPathFromIroh(IrohPathInfo info) =>
      switch (info.selected) {
        null => LinkPath.none,
        final IrohPath p when p.isRelay => LinkPath(
          LinkPathKind.relay,
          rtt: p.rtt,
          relay: p.addr,
        ),
        final IrohPath p => LinkPath(
          isLanAddress(p.addr) ? LinkPathKind.lan : LinkPathKind.direct,
          rtt: p.rtt,
          addr: p.addr,
        ),
      };

  /// Enables or disables `hold_open` NAT keepalive probes on accepted links.
  bool setHoldOpen(bool enabled) => _connection.setHoldOpen(enabled);

  @override
  String get remote => _connection.remote.isNotEmpty
      ? _connection.remote
      : (_confirmedRemote ?? '');

  @override
  String get negotiatedAlpn => _connection.alpn;

  @override
  bool get isEarlyData => _connection.isEarlyData;

  @override
  bool get handshakeConfirmed => _handshakeConfirmed;

  @override
  Future<String> get closed => _connection.closed;

  @override
  bool get isClosed => _connection.isClosed;

  @override
  Stream<V3IncomingStream> get incomingStreams => _incomingController.stream;

  @override
  Future<V3FramedStream> openFramed(
    StreamKind kind,
    QuicPriority priority,
  ) async {
    final IrohStreamV3 native;
    try {
      native = await _connection.openV3();
    } on IrohClosedException catch (error) {
      throw V3ClosedException(error.reason);
    } on IrohException catch (error) {
      throw V3ClosedException(error.message);
    }
    native.setPriority(mapQuicPriorityToIroh(priority));
    try {
      await native.sendRaw(
        Uint8List.fromList([kind.value]),
        flags: IrohFrameV3Flags.rawPayload,
      );
    } on Object catch (error) {
      native
        ..reset()
        ..release();
      if (error is IrohClosedException) {
        throw V3ClosedException(error.reason);
      }
      throw V3ClosedException('$error');
    }
    return IrohV3FramedStream(native);
  }

  @override
  Future<V3RawStream> openRaw(StreamKind kind, QuicPriority priority) async {
    final IrohStreamV3 native;
    try {
      native = await _connection.openV3();
    } on IrohClosedException catch (error) {
      throw V3ClosedException(error.reason);
    } on IrohException catch (error) {
      throw V3ClosedException(error.message);
    }
    native.setPriority(mapQuicPriorityToIroh(priority));
    try {
      await native.sendRaw(
        Uint8List.fromList([kind.value | irohV3RawStreamMarker]),
        flags: IrohFrameV3Flags.rawPayload,
      );
    } on Object catch (error) {
      native
        ..reset()
        ..release();
      if (error is IrohClosedException) {
        throw V3ClosedException(error.reason);
      }
      throw V3ClosedException('$error');
    }
    return _IrohV3FramedByteStream(native);
  }

  /// Wraps the initial stream returned by `IrohEndpoint.connect0RttV3` (whose
  /// 1-byte `StreamKind` prefix frame was already transmitted inside the 0-RTT
  /// flight).
  IrohV3FramedStream wrapInitial0RttFramed(
    IrohStreamV3 native, {
    QuicPriority priority = QuicPriority.QUIC_PRIORITY_CRITICAL,
  }) {
    native.setPriority(mapQuicPriorityToIroh(priority));
    return IrohV3FramedStream(native);
  }

  Future<void> _pumpIncoming() async {
    while (!_stopping && !_connection.isClosed) {
      final IrohStreamV3 accepted;
      try {
        accepted = await _connection.acceptV3();
      } on IrohClosedException {
        break;
      } on IrohException {
        break;
      }
      if (_stopping || _incomingController.isClosed) {
        accepted
          ..reset()
          ..release();
        break;
      }
      unawaited(_readPrefixAndDispatch(accepted));
    }
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }

  Future<void> _readPrefixAndDispatch(IrohStreamV3 stream) async {
    final IrohV3Frame? prefixFrame;
    try {
      prefixFrame = await stream.receive().timeout(prefixReadTimeout);
    } on Object {
      stream
        ..reset()
        ..release();
      return;
    }
    if (prefixFrame == null || _stopping || _incomingController.isClosed) {
      stream
        ..reset()
        ..release();
      return;
    }
    final isEarly = stream.isEarlyData || prefixFrame.isEarlyData;
    if (prefixFrame.payload.length != 1) {
      _emitIncoming(
        V3IncomingFramedStream(
          prefixByte: 0xFF,
          stream: IrohV3FramedStream(stream, isEarlyDataOverride: isEarly),
        ),
      );
      return;
    }
    final wireByte = prefixFrame.payload[0];
    final isRaw = (wireByte & irohV3RawStreamMarker) != 0;
    final kindByte = wireByte & 0x7F;
    if (isRaw) {
      _emitIncoming(
        V3IncomingRawStream(
          prefixByte: kindByte,
          stream: _IrohV3FramedByteStream(stream, isEarlyDataOverride: isEarly),
        ),
      );
    } else {
      _emitIncoming(
        V3IncomingFramedStream(
          prefixByte: kindByte,
          stream: IrohV3FramedStream(stream, isEarlyDataOverride: isEarly),
        ),
      );
    }
  }

  @override
  void close([int code = 0]) {
    _stopping = true;
    _drainBufferedIncoming();
    if (!_incomingController.isClosed) {
      unawaited(_incomingController.close());
    }
    if (!_connection.isClosed) {
      _connection.close(code);
    }
  }
}
