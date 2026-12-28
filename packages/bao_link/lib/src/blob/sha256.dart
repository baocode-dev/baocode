import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Returns `true` if [value] is a valid 64-character lowercase hex SHA-256.
bool isValidSha256Hex(String value) {
  if (value.length != 64) return false;
  for (var i = 0; i < 64; i++) {
    final c = value.codeUnitAt(i);
    final isDigit = c >= 0x30 && c <= 0x39;
    final isLowerHex = c >= 0x61 && c <= 0x66;
    if (!isDigit && !isLowerHex) return false;
  }
  return true;
}

/// Encodes [bytes] as lowercase hexadecimal.
String bytesToHex(List<int> bytes) {
  const digits = '0123456789abcdef';
  final out = StringBuffer();
  for (final b in bytes) {
    out
      ..write(digits[(b >> 4) & 0x0f])
      ..write(digits[b & 0x0f]);
  }
  return out.toString();
}

/// Decodes a hexadecimal string into raw bytes.
///
/// Throws [FormatException] if [hex] has an odd length or invalid characters.
Uint8List hexToBytes(String hex) {
  if (hex.length.isOdd) {
    throw FormatException('Hex string must have even length', hex);
  }
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final hi = _hexNibble(hex.codeUnitAt(i * 2));
    final lo = _hexNibble(hex.codeUnitAt(i * 2 + 1));
    if (hi < 0 || lo < 0) {
      throw FormatException('Invalid hex character', hex, i * 2);
    }
    out[i] = (hi << 4) | lo;
  }
  return out;
}

int _hexNibble(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
  return -1;
}

/// Computes the raw 32-byte SHA-256 digest of [bytes].
Uint8List sha256Bytes(List<int> bytes) {
  final sink = Sha256Sink()..add(bytes);
  return sink.finalizeBytes();
}

/// Computes the lowercase 64-character hex SHA-256 digest of [bytes].
String sha256Hex(List<int> bytes) => bytesToHex(sha256Bytes(bytes));

/// Streams [file] in constant memory and returns its lowercase hex SHA-256.
Future<String> sha256FileHex(File file) async {
  final sink = Sha256Sink();
  await for (final chunk in file.openRead()) {
    sink.add(chunk);
  }
  return sink.finalizeHex();
}

/// Incremental pure-Dart SHA-256 hasher (constant 64-byte block buffer).
///
/// Used for streaming verification of large blobs without loading entire files
/// into memory.
final class Sha256Sink {
  Sha256Sink() {
    reset();
  }

  static final Uint32List _initialState = _deriveInitialState();
  static final Uint32List _roundConstants = _deriveRoundConstants();
  static const int _blockSize = 64;

  final Uint32List _state = Uint32List(8);
  final Uint32List _schedule = Uint32List(64);
  final Uint8List _buffer = Uint8List(_blockSize);
  int _bufferLen = 0;
  int _totalBytes = 0;
  bool _finalized = false;

  /// Resets the hasher so it can be reused for a new message.
  void reset() {
    _state.setAll(0, _initialState);
    _bufferLen = 0;
    _totalBytes = 0;
    _finalized = false;
  }

  /// Feeds [data] into the digest.
  void add(List<int> data, [int start = 0, int? end]) {
    if (_finalized) {
      throw StateError('Sha256Sink has already been finalized');
    }
    final limit = end ?? data.length;
    if (start < 0 || limit < start || limit > data.length) {
      throw RangeError(
        'Invalid slice [$start, $limit) for length ${data.length}',
      );
    }
    var pos = start;
    _totalBytes += limit - start;

    if (_bufferLen > 0) {
      final needed = _blockSize - _bufferLen;
      final available = limit - pos;
      final copyCount = available < needed ? available : needed;
      for (var i = 0; i < copyCount; i++) {
        _buffer[_bufferLen + i] = data[pos + i];
      }
      _bufferLen += copyCount;
      pos += copyCount;
      if (_bufferLen == _blockSize) {
        _compress(_buffer, 0);
        _bufferLen = 0;
      }
    }

    while (limit - pos >= _blockSize) {
      if (data is Uint8List) {
        _compress(data, pos);
      } else {
        for (var i = 0; i < _blockSize; i++) {
          _buffer[i] = data[pos + i];
        }
        _compress(_buffer, 0);
      }
      pos += _blockSize;
    }

    if (pos < limit) {
      final rem = limit - pos;
      for (var i = 0; i < rem; i++) {
        _buffer[i] = data[pos + i];
      }
      _bufferLen = rem;
    }
  }

  /// Finalizes the digest and returns the 32-byte result.
  Uint8List finalizeBytes() {
    if (_finalized) {
      throw StateError('Sha256Sink has already been finalized');
    }
    _finalized = true;

    final bitLength = _totalBytes * 8;
    _buffer[_bufferLen++] = 0x80;
    if (_bufferLen > 56) {
      _buffer.fillRange(_bufferLen, _blockSize, 0);
      _compress(_buffer, 0);
      _bufferLen = 0;
    }
    _buffer.fillRange(_bufferLen, 56, 0);

    final highBits = (bitLength ~/ 0x100000000) & 0xffffffff;
    final lowBits = bitLength & 0xffffffff;
    _writeU32Be(_buffer, 56, highBits);
    _writeU32Be(_buffer, 60, lowBits);
    _compress(_buffer, 0);

    final digest = Uint8List(32);
    for (var i = 0; i < 8; i++) {
      _writeU32Be(digest, i * 4, _state[i]);
    }
    return digest;
  }

  /// Finalizes the digest and returns the lowercase 64-character hex string.
  String finalizeHex() => bytesToHex(finalizeBytes());

  void _compress(Uint8List block, int offset) {
    final w = _schedule;
    for (var i = 0; i < 16; i++) {
      final base = offset + i * 4;
      w[i] =
          ((block[base] & 0xff) << 24) |
          ((block[base + 1] & 0xff) << 16) |
          ((block[base + 2] & 0xff) << 8) |
          (block[base + 3] & 0xff);
    }
    for (var i = 16; i < 64; i++) {
      final x = w[i - 15];
      final y = w[i - 2];
      final s0 = _rotr(x, 7) ^ _rotr(x, 18) ^ (x >>> 3);
      final s1 = _rotr(y, 17) ^ _rotr(y, 19) ^ (y >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    final k = _roundConstants;
    for (var i = 0; i < 64; i++) {
      final sum1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final t1 = (h + sum1 + ch + k[i] + w[i]) & 0xffffffff;
      final sum0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (sum0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }

    _state[0] = (_state[0] + a) & 0xffffffff;
    _state[1] = (_state[1] + b) & 0xffffffff;
    _state[2] = (_state[2] + c) & 0xffffffff;
    _state[3] = (_state[3] + d) & 0xffffffff;
    _state[4] = (_state[4] + e) & 0xffffffff;
    _state[5] = (_state[5] + f) & 0xffffffff;
    _state[6] = (_state[6] + g) & 0xffffffff;
    _state[7] = (_state[7] + h) & 0xffffffff;
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;

  static void _writeU32Be(Uint8List out, int offset, int value) {
    out[offset] = (value >>> 24) & 0xff;
    out[offset + 1] = (value >>> 16) & 0xff;
    out[offset + 2] = (value >>> 8) & 0xff;
    out[offset + 3] = value & 0xff;
  }

  static List<int> _firstPrimes(int count) {
    final primes = <int>[];
    var candidate = 2;
    while (primes.length < count) {
      var isPrime = true;
      for (final p in primes) {
        if (p * p > candidate) break;
        if (candidate % p == 0) {
          isPrime = false;
          break;
        }
      }
      if (isPrime) primes.add(candidate);
      candidate++;
    }
    return primes;
  }

  static BigInt _integerRoot(BigInt target, int degree) {
    var lo = BigInt.zero;
    var hi = BigInt.one << ((target.bitLength ~/ degree) + 2);
    while (lo + BigInt.one < hi) {
      final mid = (lo + hi) >> 1;
      if (mid.pow(degree) <= target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static Uint32List _deriveInitialState() {
    final primes = _firstPrimes(8);
    final mask = BigInt.from(0xffffffff);
    final out = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      out[i] = (_integerRoot(BigInt.from(primes[i]) << 64, 2) & mask).toInt();
    }
    return out;
  }

  static Uint32List _deriveRoundConstants() {
    final primes = _firstPrimes(64);
    final mask = BigInt.from(0xffffffff);
    final out = Uint32List(64);
    for (var i = 0; i < 64; i++) {
      out[i] = (_integerRoot(BigInt.from(primes[i]) << 96, 3) & mask).toInt();
    }
    return out;
  }
}
