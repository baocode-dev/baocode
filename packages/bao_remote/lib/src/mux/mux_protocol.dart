import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Wire constants and framing helpers for `baocode-server`'s local binary
/// multiplexing port (`--mux-port`).
///
/// Each TCP connection to `--mux-port` begins with a single UTF-8 line header:
/// ```text
/// <token> <kind> [args...]\n
/// ```
/// After constant-time token validation the server responds with `OK ...\n` (or
/// `ERR <reason>\n` and closes; unauthorized tokens are dropped silently) and
/// switches immediately to raw binary mode with zero Base64 overhead.
abstract final class MuxProtocol {
  static const int maxHeaderBytes = 4096;
  static const int maxFrameBytes = 16 << 20; // 16 MiB sanity ceiling per frame
  static const int sha256ByteLength = 32;
  static const int blobChunkBytes = 64 * 1024;

  // Stream kinds advertised in the handshake line.
  static const kindPty = 'pty';
  static const kindProc = 'proc';
  static const kindTunnel = 'tunnel';
  static const kindBlob = 'blob';

  // Tunnel sub-commands.
  static const tunnelConnect = 'connect';
  static const tunnelClaim = 'claim';

  // Blob sub-commands.
  static const blobRead = 'read';
  static const blobWrite = 'write';

  // PTY frame tags (1-byte tag + 4-byte big-endian uint32 length + payload).
  /// Bidirectional raw terminal bytes (client→server stdin, server→client out).
  static const int ptyData = 0x01;

  /// Client→server resize payload: uint16 columns + uint16 rows (big-endian).
  static const int ptyResize = 0x02;

  /// Client→server signal payload: int32 signal number (big-endian).
  static const int ptySignal = 0x03;

  /// Server→client exit payload: int32 exit code (big-endian).
  static const int ptyExit = 0x04;

  // Process frame tags (1-byte tag + 4-byte big-endian uint32 length + payload).
  /// Client→server stdin bytes; length 0 signals stdin EOF.
  static const int procStdin = 0x00;

  /// Server→client stdout raw bytes.
  static const int procStdout = 0x01;

  /// Server→client stderr raw bytes.
  static const int procStderr = 0x02;

  /// Client→server kill payload: 1 byte (`0` = SIGTERM, `1` = SIGKILL).
  static const int procKill = 0x03;

  /// Server→client exit payload: int32 exit code (big-endian).
  static const int procExit = 0x04;

  /// Encodes a binary frame: `[1B tag][4B big-endian length][payload]`.
  static Uint8List encodeFrame(int tag, List<int> payload) {
    final len = payload.length;
    final frame = Uint8List(5 + len);
    final header = ByteData.sublistView(frame, 0, 5);
    header.setUint8(0, tag);
    header.setUint32(1, len);
    if (len > 0) frame.setRange(5, 5 + len, payload);
    return frame;
  }

  /// Encodes a PTY resize payload (`columns`, `rows`).
  static Uint8List encodePtyResize(int columns, int rows) {
    final bytes = Uint8List(4);
    ByteData.sublistView(bytes)
      ..setUint16(0, columns.clamp(0, 0xFFFF))
      ..setUint16(2, rows.clamp(0, 0xFFFF));
    return encodeFrame(ptyResize, bytes);
  }

  /// Encodes an int32 control payload ([ptySignal], [ptyExit], [procExit]).
  static Uint8List encodeInt32Frame(int tag, int value) {
    final bytes = Uint8List(4);
    ByteData.sublistView(bytes).setInt32(0, value);
    return encodeFrame(tag, bytes);
  }

  /// Encodes a process kill payload (`force ? 1 : 0`).
  static Uint8List encodeProcKill({required bool force}) =>
      encodeFrame(procKill, [force ? 1 : 0]);

  /// Constant-time string equality check for mux bearer tokens.
  static bool tokensEqual(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    if (ab.length != bb.length || ab.isEmpty) return false;
    var diff = 0;
    for (var i = 0; i < ab.length; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0;
  }

  /// Base64url-encodes a file path for safe inclusion in a single-line header.
  static String encodePath(String path) => base64Url.encode(utf8.encode(path));

  /// Decodes a path encoded by [encodePath].
  static String decodePath(String encoded) =>
      utf8.decode(base64Url.decode(encoded));
}

/// Decoded tagged binary frame (`tag` + raw `payload`).
typedef MuxFrame = ({int tag, Uint8List payload});

/// Stateful parser for `[1B tag][4B big-endian length][payload]` frames.
class MuxFrameDecoder {
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  /// Feeds [chunk] into the decoder and returns all completed frames.
  List<MuxFrame> add(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    _buffer.add(chunk);
    if (_buffer.length < 5) return const [];
    final all = _buffer.takeBytes();
    final frames = <MuxFrame>[];
    var offset = 0;
    while (all.length - offset >= 5) {
      final header = ByteData.sublistView(all, offset, offset + 5);
      final tag = header.getUint8(0);
      final length = header.getUint32(1);
      if (length > MuxProtocol.maxFrameBytes) {
        throw FormatException('Mux frame too large: $length bytes');
      }
      if (all.length - offset - 5 < length) break;
      final start = offset + 5;
      final payload = Uint8List.fromList(
        Uint8List.sublistView(all, start, start + length),
      );
      frames.add((tag: tag, payload: payload));
      offset = start + length;
    }
    if (offset < all.length) {
      _buffer.add(Uint8List.sublistView(all, offset));
    }
    return frames;
  }
}

/// Single-subscription byte reader that reads a handshake line (or exact byte
/// count) without losing trailing bytes already delivered by the socket.
class MuxByteReader {
  MuxByteReader(Stream<Uint8List> source) {
    _sub = source.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final StreamController<Uint8List> _rest = StreamController<Uint8List>();
  Completer<String>? _lineWaiter;
  int _maxLineBytes = 0;
  bool _handedOff = false;
  bool _done = false;
  Object? _error;

  /// Remaining raw bytes after [handoff] is called.
  Stream<Uint8List> get rest => _rest.stream;

  /// Reads a single LF-terminated UTF-8 line (CR trimmed), capped at
  /// [maxBytes].
  Future<String> readLine({
    int maxBytes = MuxProtocol.maxHeaderBytes,
    Duration timeout = const Duration(seconds: 10),
  }) {
    assert(!_handedOff && _lineWaiter == null);
    final existing = _tryExtractLine(maxBytes);
    if (existing != null) return Future.value(existing);
    if (_done) {
      return Future.error(
        _error ?? const FormatException('Stream closed before header line'),
      );
    }
    _maxLineBytes = maxBytes;
    final completer = _lineWaiter = Completer<String>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        _lineWaiter = null;
        completer.completeError(
          TimeoutException('Timed out reading mux header line', timeout),
        );
      }
    });
    return completer.future.whenComplete(timer.cancel);
  }

  String? _tryExtractLine(int maxBytes) {
    if (_buffer.isEmpty) return null;
    final all = _buffer.takeBytes();
    final nl = all.indexOf(0x0A);
    if (nl < 0) {
      if (all.length > maxBytes) {
        throw const FormatException('Mux header line too long');
      }
      _buffer.add(all);
      return null;
    }
    if (nl > maxBytes) {
      throw const FormatException('Mux header line too long');
    }
    var end = nl;
    if (end > 0 && all[end - 1] == 0x0D) end--;
    final line = utf8.decode(Uint8List.sublistView(all, 0, end));
    if (nl + 1 < all.length) {
      _buffer.add(Uint8List.sublistView(all, nl + 1));
    }
    return line;
  }

  /// Flushes any already-buffered bytes after the header and forwards all
  /// subsequent socket chunks straight into [rest].
  void handoff() {
    if (_handedOff) return;
    _handedOff = true;
    if (_buffer.isNotEmpty) {
      _rest.add(_buffer.takeBytes());
    }
    if (_done) {
      if (_error case final error?) _rest.addError(error);
      unawaited(_rest.close());
    }
  }

  void _onData(Uint8List data) {
    if (_handedOff) {
      if (!_rest.isClosed) _rest.add(data);
      return;
    }
    _buffer.add(data);
    final waiter = _lineWaiter;
    if (waiter != null) {
      try {
        final line = _tryExtractLine(_maxLineBytes);
        if (line != null) {
          _lineWaiter = null;
          waiter.complete(line);
        }
      } on Object catch (error) {
        _lineWaiter = null;
        waiter.completeError(error);
      }
    }
  }

  void _onError(Object error) {
    _error = error;
    _done = true;
    if (_handedOff) {
      if (!_rest.isClosed) {
        _rest.addError(error);
        unawaited(_rest.close());
      }
    } else if (_lineWaiter case final waiter?) {
      _lineWaiter = null;
      waiter.completeError(error);
    }
  }

  void _onDone() {
    _done = true;
    if (_handedOff) {
      if (!_rest.isClosed) unawaited(_rest.close());
    } else if (_lineWaiter case final waiter?) {
      _lineWaiter = null;
      waiter.completeError(
        const FormatException('Stream closed before header line'),
      );
    }
  }

  Future<void> cancel() async {
    await _sub.cancel();
    if (!_rest.isClosed) unawaited(_rest.close());
  }
}
