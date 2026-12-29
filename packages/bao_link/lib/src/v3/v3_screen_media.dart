import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'v3_transport.dart';

/// Wire constants and 17-byte pairing header codec for Protocol v3 dual-stream
/// remote screen sessions carried exclusively over `STREAM_KIND_MEDIA`
/// (`raw: true`).
///
/// Header layout (fixed 17 bytes):
/// - Byte 0: role marker (`0x01` = control stream at `QUIC_PRIORITY_HIGH`,
///   `0x02` = media/video stream at `QUIC_PRIORITY_LOW`).
/// - Bytes 1..16: 16-byte random `pairId` tying a control/media stream pair
///   together regardless of arrival order.
abstract final class V3ScreenMediaHeader {
  /// Total pairing header byte length (`1B role + 16B pairId`).
  static const int headerLength = 17;

  /// Byte length of the random `pairId`.
  static const int pairIdLength = 16;

  /// Role byte for the high-priority remote screen control/input stream
  /// (`QUIC_PRIORITY_HIGH`).
  static const int roleControl = 0x01;

  /// Role byte for the low-priority remote screen media/video stream
  /// (`QUIC_PRIORITY_LOW`).
  static const int roleMedia = 0x02;

  /// Returns `true` if [role] is a recognized remote screen media stream role.
  static bool isValidRole(int role) => role == roleControl || role == roleMedia;

  /// Encodes a 17-byte pairing header from [role] and 16-byte [pairId].
  static Uint8List encode({required int role, required List<int> pairId}) {
    if (!isValidRole(role)) {
      throw ArgumentError.value(
        role,
        'role',
        'must be 0x01 (control) or 0x02 (media)',
      );
    }
    if (pairId.length != pairIdLength) {
      throw ArgumentError.value(
        pairId.length,
        'pairId',
        'must be exactly $pairIdLength bytes',
      );
    }
    final out = Uint8List(headerLength);
    out[0] = role;
    out.setRange(1, headerLength, pairId);
    return out;
  }

  /// Decodes and validates a 17-byte pairing header from [bytes].
  static ({int role, Uint8List pairId, String pairIdHex}) decode(
    List<int> bytes,
  ) {
    if (bytes.length < headerLength) {
      throw FormatException(
        'Truncated V3ScreenMediaHeader: expected $headerLength bytes, '
        'got ${bytes.length}',
      );
    }
    final role = bytes[0];
    if (!isValidRole(role)) {
      throw FormatException(
        'Invalid V3ScreenMediaHeader role: 0x${role.toRadixString(16)}',
      );
    }
    final pairId = Uint8List.fromList(bytes.sublist(1, headerLength));
    final hex = StringBuffer();
    for (final byte in pairId) {
      hex.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return (role: role, pairId: pairId, pairIdHex: hex.toString());
  }
}

/// Single-subscription buffered reader/writer over a [V3RawStream] supporting
/// exact-length prefix reads ([readExact]), single-chunk handshake reads
/// ([readNextChunk]), and subsequent streaming handoff ([incoming]) with zero
/// dropped bytes and bounded backpressure.
class V3BufferedRawStream {
  V3BufferedRawStream(this._raw, {int highWatermarkBytes = 64 * 1024})
    : _highWatermarkBytes = highWatermarkBytes < 1024
          ? 1024
          : highWatermarkBytes {
    _sub = _raw.bytes.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  final V3RawStream _raw;
  late final StreamSubscription<Uint8List> _sub;
  final Queue<Uint8List> _queue = Queue<Uint8List>();
  final Completer<void> _doneCompleter = Completer<void>();

  int _highWatermarkBytes;
  int _bufferedBytes = 0;
  Completer<void>? _waiter;
  StreamController<Uint8List>? _incomingController;
  Object? _error;
  bool _upstreamDone = false;
  bool _closed = false;

  /// Whether this stream has been closed, reset, or ended.
  bool get isClosed => _closed || _upstreamDone || _raw.isClosed;

  /// Completes once the stream ends or is reset.
  Future<void> get done => _doneCompleter.future;

  /// Adjusts the inbound backpressure high watermark (e.g. tight while
  /// half-open, relaxed once paired).
  void setHighWatermarkBytes(int bytes) {
    _highWatermarkBytes = bytes;
    _maybeResume();
  }

  /// Sets the underlying QUIC send-stream priority.
  void setPriority(int priority) {
    if (_closed) return;
    _raw.setPriority(priority);
  }

  /// Writes raw bytes onto the underlying stream.
  Future<void> write(Uint8List bytes) {
    if (_closed) {
      return Future<void>.error(const V3ClosedException('stream closed'));
    }
    return _raw.write(bytes);
  }

  /// Cleanly finishes the send half of the underlying stream.
  Future<void> finish() => _raw.finish();

  /// Reads exactly [length] bytes from the stream, preserving any trailing
  /// bytes of the final chunk for subsequent [readNextChunk] or [incoming]
  /// consumers. Returns `null` on clean EOF before [length] bytes arrive.
  Future<Uint8List?> readExact(int length, {Duration? timeout}) async {
    if (length < 0) {
      throw ArgumentError.value(length, 'length', 'must be non-negative');
    }
    if (length == 0) return Uint8List(0);
    if (_incomingController != null) {
      throw StateError('incoming stream already attached');
    }
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    final builder = BytesBuilder(copy: false);
    while (builder.length < length) {
      final chunk = await _dequeueNext(deadline: deadline);
      if (chunk == null) return null;
      final needed = length - builder.length;
      if (chunk.length <= needed) {
        builder.add(chunk);
      } else {
        builder.add(Uint8List.sublistView(chunk, 0, needed));
        final remainder = Uint8List.fromList(
          Uint8List.sublistView(chunk, needed),
        );
        _queue.addFirst(remainder);
        _bufferedBytes += remainder.length;
      }
    }
    return builder.takeBytes();
  }

  /// Pushes unconsumed trailing [bytes] back to the head of the read queue so
  /// the next [readExact], [readNextChunk], or [incoming] consumer receives
  /// them first.
  void unread(Uint8List bytes) {
    if (bytes.isEmpty || _closed) return;
    if (_incomingController != null) {
      throw StateError('incoming stream already attached');
    }
    _queue.addFirst(bytes);
    _bufferedBytes += bytes.length;
  }

  /// Reads the next non-empty chunk from the stream (or `null` on EOF).
  Future<Uint8List?> readNextChunk({Duration? timeout}) async {
    if (_incomingController != null) {
      throw StateError('incoming stream already attached');
    }
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    while (true) {
      final chunk = await _dequeueNext(deadline: deadline);
      if (chunk == null) return null;
      if (chunk.isNotEmpty) return chunk;
    }
  }

  /// Exposes remaining buffered and live incoming chunks as a single-listener
  /// stream. Must be listened to at most once after header/handshake reads.
  Stream<Uint8List> get incoming {
    final existing = _incomingController;
    if (existing != null) return existing.stream;
    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(
      onListen: _drainIntoController,
      onResume: () {
        _drainIntoController();
        _maybeResume();
      },
      onPause: () {
        if (!_closed && !_upstreamDone && !_sub.isPaused) {
          _sub.pause();
        }
      },
      onCancel: () {
        reset();
      },
    );
    _incomingController = controller;
    return controller.stream;
  }

  /// Immediately aborts both directions and discards buffered bytes.
  void reset() {
    if (_closed) return;
    _closed = true;
    _upstreamDone = true;
    _queue.clear();
    _bufferedBytes = 0;
    unawaited(_sub.cancel());
    _raw.reset();
    _wakeWaiter();
    final controller = _incomingController;
    if (controller != null && !controller.isClosed) {
      unawaited(controller.close());
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  Future<Uint8List?> _dequeueNext({DateTime? deadline}) async {
    while (_queue.isEmpty) {
      if (_closed) return null;
      if (_upstreamDone) {
        final err = _error;
        if (err != null) throw err;
        return null;
      }
      final waiter = _waiter ??= Completer<void>();
      if (deadline != null) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw TimeoutException('Timed out reading from V3BufferedRawStream');
        }
        await waiter.future.timeout(remaining);
      } else {
        await waiter.future;
      }
    }
    final next = _queue.removeFirst();
    _bufferedBytes -= next.length;
    _maybeResume();
    return next;
  }

  void _onData(Uint8List chunk) {
    if (_closed) return;
    final controller = _incomingController;
    if (controller != null &&
        controller.hasListener &&
        !controller.isPaused &&
        _queue.isEmpty) {
      controller.add(chunk);
      return;
    }
    _queue.addLast(chunk);
    _bufferedBytes += chunk.length;
    if (_bufferedBytes >= _highWatermarkBytes && !_sub.isPaused) {
      _sub.pause();
    }
    _wakeWaiter();
    if (controller != null && controller.hasListener && !controller.isPaused) {
      _drainIntoController();
    }
  }

  void _onError(Object error, StackTrace stack) {
    if (_closed) return;
    _error = error;
    _upstreamDone = true;
    _wakeWaiter();
    final controller = _incomingController;
    if (controller != null && !controller.isClosed) {
      _drainIntoController();
      if (!controller.isClosed) {
        controller.addError(error, stack);
        unawaited(controller.close());
      }
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void _onDone() {
    if (_closed) return;
    _upstreamDone = true;
    _wakeWaiter();
    final controller = _incomingController;
    if (controller != null && !controller.isClosed) {
      _drainIntoController();
      if (_queue.isEmpty && !controller.isClosed) {
        unawaited(controller.close());
      }
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void _drainIntoController() {
    final controller = _incomingController;
    if (controller == null || controller.isClosed || controller.isPaused) {
      return;
    }
    while (_queue.isNotEmpty && !controller.isClosed && !controller.isPaused) {
      final next = _queue.removeFirst();
      _bufferedBytes -= next.length;
      controller.add(next);
    }
    _maybeResume();
    if (_queue.isEmpty && _upstreamDone && !controller.isClosed) {
      final err = _error;
      if (err != null) {
        controller.addError(err);
      }
      unawaited(controller.close());
    }
  }

  void _maybeResume() {
    if (_closed || _upstreamDone || !_sub.isPaused) return;
    final controller = _incomingController;
    if (controller != null && controller.isPaused) return;
    final lowWatermark = _highWatermarkBytes ~/ 4;
    if (_bufferedBytes <= lowWatermark) {
      _sub.resume();
    }
  }

  void _wakeWaiter() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }
}
