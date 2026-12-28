/// Pure-Dart XChaCha20-Poly1305 AEAD (RFC 8439 + draft-irtf-cfrg-xchacha)
/// with constant-time tag verification.
///
/// Used by Protocol v3 rendezvous mailbox encryption so `bao_link` requires no
/// extra cryptographic package beyond its existing dependency set.
library;

import 'dart:typed_data';

/// Constant-time byte slice comparison.
bool constantTimeEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Thrown when XChaCha20-Poly1305 authentication tag verification fails.
class AeadAuthenticationException implements Exception {
  const AeadAuthenticationException([
    this.message = 'XChaCha20-Poly1305 authentication failed',
  ]);

  final String message;

  @override
  String toString() => 'AeadAuthenticationException: $message';
}

/// XChaCha20-Poly1305 AEAD cipher (32-byte key, 24-byte nonce, 16-byte tag).
final class XChaCha20Poly1305 {
  const XChaCha20Poly1305._();

  static const int keyLength = 32;
  static const int nonceLength = 24;
  static const int tagLength = 16;

  /// Encrypts [plaintext] with [key] (32 bytes), [nonce] (24 bytes), and
  /// optional [aad]. Returns `ciphertext || tag` (length `plaintext + 16`).
  static Uint8List seal({
    required Uint8List key,
    required Uint8List nonce,
    required Uint8List plaintext,
    Uint8List? aad,
  }) {
    _validateKeyAndNonce(key, nonce);
    final associated = aad ?? Uint8List(0);
    final subkey = hChaCha20(key, Uint8List.sublistView(nonce, 0, 16));
    final subnonce = _buildSubnonce(nonce);

    final polyKeyBlock = _chaCha20Block(subkey, 0, subnonce);
    final polyKey = Uint8List.sublistView(polyKeyBlock, 0, 32);

    final ciphertext = _chaCha20Xor(subkey, 1, subnonce, plaintext);
    final tag = _computeAeadTag(polyKey, associated, ciphertext);

    final out = Uint8List(ciphertext.length + tagLength)
      ..setRange(0, ciphertext.length, ciphertext)
      ..setRange(ciphertext.length, ciphertext.length + tagLength, tag);
    return out;
  }

  /// Authenticates and decrypts [ciphertextWithTag] (`ciphertext || tag`).
  ///
  /// Throws [AeadAuthenticationException] on invalid tag or truncated input.
  static Uint8List open({
    required Uint8List key,
    required Uint8List nonce,
    required Uint8List ciphertextWithTag,
    Uint8List? aad,
  }) {
    _validateKeyAndNonce(key, nonce);
    if (ciphertextWithTag.length < tagLength) {
      throw const AeadAuthenticationException('Ciphertext shorter than tag');
    }
    final associated = aad ?? Uint8List(0);
    final ctLen = ciphertextWithTag.length - tagLength;
    final ciphertext = Uint8List.sublistView(ciphertextWithTag, 0, ctLen);
    final receivedTag = Uint8List.sublistView(ciphertextWithTag, ctLen);

    final subkey = hChaCha20(key, Uint8List.sublistView(nonce, 0, 16));
    final subnonce = _buildSubnonce(nonce);

    final polyKeyBlock = _chaCha20Block(subkey, 0, subnonce);
    final polyKey = Uint8List.sublistView(polyKeyBlock, 0, 32);

    final expectedTag = _computeAeadTag(polyKey, associated, ciphertext);
    if (!constantTimeEquals(expectedTag, receivedTag)) {
      throw const AeadAuthenticationException();
    }

    return _chaCha20Xor(subkey, 1, subnonce, ciphertext);
  }

  /// HChaCha20 subkey derivation (32-byte key, 16-byte nonce -> 32-byte key).
  static Uint8List hChaCha20(Uint8List key, Uint8List nonce16) {
    if (key.length != keyLength) {
      throw ArgumentError.value(key.length, 'key', 'must be 32 bytes');
    }
    if (nonce16.length != 16) {
      throw ArgumentError.value(nonce16.length, 'nonce16', 'must be 16 bytes');
    }
    final state = Uint32List(16);
    state[0] = 0x61707865;
    state[1] = 0x3320646e;
    state[2] = 0x79622d32;
    state[3] = 0x6b206574;
    for (var i = 0; i < 8; i++) {
      state[4 + i] = _loadLe32(key, i * 4);
    }
    for (var i = 0; i < 4; i++) {
      state[12 + i] = _loadLe32(nonce16, i * 4);
    }

    _runChaChaRounds(state);

    final out = Uint8List(32);
    for (var i = 0; i < 4; i++) {
      _storeLe32(out, i * 4, state[i]);
    }
    for (var i = 0; i < 4; i++) {
      _storeLe32(out, 16 + i * 4, state[12 + i]);
    }
    return out;
  }

  static void _validateKeyAndNonce(Uint8List key, Uint8List nonce) {
    if (key.length != keyLength) {
      throw ArgumentError.value(key.length, 'key', 'must be 32 bytes');
    }
    if (nonce.length != nonceLength) {
      throw ArgumentError.value(nonce.length, 'nonce', 'must be 24 bytes');
    }
  }

  static Uint8List _buildSubnonce(Uint8List nonce24) {
    final sub = Uint8List(12);
    sub.setRange(4, 12, nonce24, 16);
    return sub;
  }

  static Uint8List _chaCha20Xor(
    Uint8List key,
    int initialCounter,
    Uint8List nonce12,
    Uint8List input,
  ) {
    final out = Uint8List(input.length);
    var counter = initialCounter;
    var offset = 0;
    while (offset < input.length) {
      final block = _chaCha20Block(key, counter, nonce12);
      final take = (input.length - offset) < 64 ? (input.length - offset) : 64;
      for (var i = 0; i < take; i++) {
        out[offset + i] = input[offset + i] ^ block[i];
      }
      offset += take;
      counter = (counter + 1) & 0xffffffff;
    }
    return out;
  }

  static Uint8List _chaCha20Block(
    Uint8List key,
    int counter,
    Uint8List nonce12,
  ) {
    final state = Uint32List(16);
    state[0] = 0x61707865;
    state[1] = 0x3320646e;
    state[2] = 0x79622d32;
    state[3] = 0x6b206574;
    for (var i = 0; i < 8; i++) {
      state[4 + i] = _loadLe32(key, i * 4);
    }
    state[12] = counter & 0xffffffff;
    state[13] = _loadLe32(nonce12, 0);
    state[14] = _loadLe32(nonce12, 4);
    state[15] = _loadLe32(nonce12, 8);

    final working = Uint32List.fromList(state);
    _runChaChaRounds(working);

    final out = Uint8List(64);
    for (var i = 0; i < 16; i++) {
      _storeLe32(out, i * 4, (working[i] + state[i]) & 0xffffffff);
    }
    return out;
  }

  static void _runChaChaRounds(Uint32List s) {
    for (var i = 0; i < 10; i++) {
      // Column rounds
      _quarterRound(s, 0, 4, 8, 12);
      _quarterRound(s, 1, 5, 9, 13);
      _quarterRound(s, 2, 6, 10, 14);
      _quarterRound(s, 3, 7, 11, 15);
      // Diagonal rounds
      _quarterRound(s, 0, 5, 10, 15);
      _quarterRound(s, 1, 6, 11, 12);
      _quarterRound(s, 2, 7, 8, 13);
      _quarterRound(s, 3, 4, 9, 14);
    }
  }

  static void _quarterRound(Uint32List s, int a, int b, int c, int d) {
    s[a] = (s[a] + s[b]) & 0xffffffff;
    s[d] = _rotl32(s[d] ^ s[a], 16);
    s[c] = (s[c] + s[d]) & 0xffffffff;
    s[b] = _rotl32(s[b] ^ s[c], 12);
    s[a] = (s[a] + s[b]) & 0xffffffff;
    s[d] = _rotl32(s[d] ^ s[a], 8);
    s[c] = (s[c] + s[d]) & 0xffffffff;
    s[b] = _rotl32(s[b] ^ s[c], 7);
  }

  static int _rotl32(int value, int shift) =>
      ((value << shift) | ((value & 0xffffffff) >>> (32 - shift))) & 0xffffffff;

  static int _loadLe32(Uint8List b, int offset) =>
      (b[offset] & 0xff) |
      ((b[offset + 1] & 0xff) << 8) |
      ((b[offset + 2] & 0xff) << 16) |
      ((b[offset + 3] & 0xff) << 24);

  static void _storeLe32(Uint8List out, int offset, int value) {
    out[offset] = value & 0xff;
    out[offset + 1] = (value >>> 8) & 0xff;
    out[offset + 2] = (value >>> 16) & 0xff;
    out[offset + 3] = (value >>> 24) & 0xff;
  }

  static void _storeLe64(Uint8List out, int offset, int value) {
    var v = value;
    for (var i = 0; i < 8; i++) {
      out[offset + i] = v & 0xff;
      v = v ~/ 256;
    }
  }

  static Uint8List _computeAeadTag(
    Uint8List polyKey,
    Uint8List aad,
    Uint8List ciphertext,
  ) {
    final mac = _Poly1305(polyKey);
    mac.update(aad);
    _pad16(mac, aad.length);
    mac.update(ciphertext);
    _pad16(mac, ciphertext.length);
    final lens = Uint8List(16);
    _storeLe64(lens, 0, aad.length);
    _storeLe64(lens, 8, ciphertext.length);
    mac.update(lens);
    return mac.finish();
  }

  static void _pad16(_Poly1305 mac, int length) {
    final rem = length % 16;
    if (rem != 0) {
      mac.update(Uint8List(16 - rem));
    }
  }
}

/// Poly1305-donna-16 authenticator (10x13-bit limbs, safe on 64-bit VM and JS).
final class _Poly1305 {
  _Poly1305(Uint8List key) {
    final t0 = key[0] | (key[1] << 8);
    final t1 = key[2] | (key[3] << 8);
    final t2 = key[4] | (key[5] << 8);
    final t3 = key[6] | (key[7] << 8);
    final t4 = key[8] | (key[9] << 8);
    final t5 = key[10] | (key[11] << 8);
    final t6 = key[12] | (key[13] << 8);
    final t7 = key[14] | (key[15] << 8);

    _r[0] = t0 & 0x1fff;
    _r[1] = ((t0 >>> 13) | (t1 << 3)) & 0x1fff;
    _r[2] = ((t1 >>> 10) | (t2 << 6)) & 0x1f03;
    _r[3] = ((t2 >>> 7) | (t3 << 9)) & 0x1fff;
    _r[4] = ((t3 >>> 4) | (t4 << 12)) & 0x00ff;
    _r[5] = (t4 >>> 1) & 0x1ffe;
    _r[6] = ((t4 >>> 14) | (t5 << 2)) & 0x1fff;
    _r[7] = ((t5 >>> 11) | (t6 << 5)) & 0x1f81;
    _r[8] = ((t6 >>> 8) | (t7 << 8)) & 0x1fff;
    _r[9] = (t7 >>> 5) & 0x007f;

    for (var i = 0; i < 8; i++) {
      _pad[i] = key[16 + i * 2] | (key[17 + i * 2] << 8);
    }
  }

  final Uint8List _buffer = Uint8List(16);
  final Int32List _r = Int32List(10);
  final Int32List _h = Int32List(10);
  final Int32List _pad = Int32List(8);
  int _leftover = 0;
  bool _finalBlock = false;

  void update(Uint8List m) {
    var mpos = 0;
    var bytes = m.length;
    if (_leftover > 0) {
      var want = 16 - _leftover;
      if (want > bytes) want = bytes;
      for (var i = 0; i < want; i++) {
        _buffer[_leftover + i] = m[mpos + i];
      }
      bytes -= want;
      mpos += want;
      _leftover += want;
      if (_leftover < 16) return;
      _blocks(_buffer, 0, 16);
      _leftover = 0;
    }

    if (bytes >= 16) {
      final want = bytes & ~15;
      _blocks(m, mpos, want);
      mpos += want;
      bytes -= want;
    }

    if (bytes > 0) {
      for (var i = 0; i < bytes; i++) {
        _buffer[_leftover + i] = m[mpos + i];
      }
      _leftover += bytes;
    }
  }

  Uint8List finish() {
    if (_leftover > 0) {
      _buffer[_leftover++] = 1;
      for (var i = _leftover; i < 16; i++) {
        _buffer[i] = 0;
      }
      _finalBlock = true;
      _blocks(_buffer, 0, 16);
    }

    var c = _h[1] >>> 13;
    _h[1] &= 0x1fff;
    for (var i = 2; i < 10; i++) {
      _h[i] += c;
      c = _h[i] >>> 13;
      _h[i] &= 0x1fff;
    }
    _h[0] += c * 5;
    c = _h[0] >>> 13;
    _h[0] &= 0x1fff;
    _h[1] += c;
    c = _h[1] >>> 13;
    _h[1] &= 0x1fff;
    _h[2] += c;

    // Compute h + -p
    final g = Int32List(10);
    g[0] = _h[0] + 5;
    c = g[0] >>> 13;
    g[0] &= 0x1fff;
    for (var i = 1; i < 10; i++) {
      g[i] = _h[i] + c;
      c = g[i] >>> 13;
      g[i] &= 0x1fff;
    }
    g[9] -= 1 << 13;

    // Select h if h < p, else h + -p. Mask with 0xffffffff so negative
    // sign-extension works identically on 64-bit VM and 32-bit JS bitwise ops.
    var mask = ((g[9] & 0xffffffff) >>> 31) - 1;
    for (var i = 0; i < 10; i++) {
      g[i] &= mask;
    }
    mask = ~mask;
    for (var i = 0; i < 10; i++) {
      _h[i] = (_h[i] & mask) | g[i];
    }

    // Repack 13-bit limbs into 16-bit words
    _h[0] = ((_h[0]) | (_h[1] << 13)) & 0xffff;
    _h[1] = ((_h[1] >>> 3) | (_h[2] << 10)) & 0xffff;
    _h[2] = ((_h[2] >>> 6) | (_h[3] << 7)) & 0xffff;
    _h[3] = ((_h[3] >>> 9) | (_h[4] << 4)) & 0xffff;
    _h[4] = ((_h[4] >>> 12) | (_h[5] << 1) | (_h[6] << 14)) & 0xffff;
    _h[5] = ((_h[6] >>> 2) | (_h[7] << 11)) & 0xffff;
    _h[6] = ((_h[7] >>> 5) | (_h[8] << 8)) & 0xffff;
    _h[7] = ((_h[8] >>> 8) | (_h[9] << 5)) & 0xffff;

    // Compute (h + pad) mod 2^128
    var f = _h[0] + _pad[0];
    _h[0] = f & 0xffff;
    for (var i = 1; i < 8; i++) {
      f = _h[i] + _pad[i] + (f >>> 16);
      _h[i] = f & 0xffff;
    }

    final mac = Uint8List(16);
    for (var i = 0; i < 8; i++) {
      mac[i * 2] = _h[i] & 0xff;
      mac[i * 2 + 1] = (_h[i] >>> 8) & 0xff;
    }
    return mac;
  }

  void _blocks(Uint8List m, int mpos, int bytes) {
    final hibit = _finalBlock ? 0 : (1 << 11);
    var pos = mpos;
    var remaining = bytes;

    var h0 = _h[0], h1 = _h[1], h2 = _h[2], h3 = _h[3], h4 = _h[4];
    var h5 = _h[5], h6 = _h[6], h7 = _h[7], h8 = _h[8], h9 = _h[9];

    final r0 = _r[0], r1 = _r[1], r2 = _r[2], r3 = _r[3], r4 = _r[4];
    final r5 = _r[5], r6 = _r[6], r7 = _r[7], r8 = _r[8], r9 = _r[9];

    while (remaining >= 16) {
      final t0 = m[pos] | (m[pos + 1] << 8);
      h0 += t0 & 0x1fff;
      final t1 = m[pos + 2] | (m[pos + 3] << 8);
      h1 += ((t0 >>> 13) | (t1 << 3)) & 0x1fff;
      final t2 = m[pos + 4] | (m[pos + 5] << 8);
      h2 += ((t1 >>> 10) | (t2 << 6)) & 0x1fff;
      final t3 = m[pos + 6] | (m[pos + 7] << 8);
      h3 += ((t2 >>> 7) | (t3 << 9)) & 0x1fff;
      final t4 = m[pos + 8] | (m[pos + 9] << 8);
      h4 += ((t3 >>> 4) | (t4 << 12)) & 0x1fff;
      h5 += (t4 >>> 1) & 0x1fff;
      final t5 = m[pos + 10] | (m[pos + 11] << 8);
      h6 += ((t4 >>> 14) | (t5 << 2)) & 0x1fff;
      final t6 = m[pos + 12] | (m[pos + 13] << 8);
      h7 += ((t5 >>> 11) | (t6 << 5)) & 0x1fff;
      final t7 = m[pos + 14] | (m[pos + 15] << 8);
      h8 += ((t6 >>> 8) | (t7 << 8)) & 0x1fff;
      h9 += (t7 >>> 5) | hibit;

      var c = 0;
      var d0 =
          h0 * r0 + h1 * 5 * r9 + h2 * 5 * r8 + h3 * 5 * r7 + h4 * 5 * r6 + c;
      d0 += h5 * 5 * r5 + h6 * 5 * r4 + h7 * 5 * r3 + h8 * 5 * r2 + h9 * 5 * r1;
      c = d0 >>> 13;
      d0 &= 0x1fff;

      var d1 = h0 * r1 + h1 * r0 + h2 * 5 * r9 + h3 * 5 * r8 + h4 * 5 * r7 + c;
      d1 += h5 * 5 * r6 + h6 * 5 * r5 + h7 * 5 * r4 + h8 * 5 * r3 + h9 * 5 * r2;
      c = d1 >>> 13;
      d1 &= 0x1fff;

      var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * 5 * r9 + h4 * 5 * r8 + c;
      d2 += h5 * 5 * r7 + h6 * 5 * r6 + h7 * 5 * r5 + h8 * 5 * r4 + h9 * 5 * r3;
      c = d2 >>> 13;
      d2 &= 0x1fff;

      var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * 5 * r9 + c;
      d3 += h5 * 5 * r8 + h6 * 5 * r7 + h7 * 5 * r6 + h8 * 5 * r5 + h9 * 5 * r4;
      c = d3 >>> 13;
      d3 &= 0x1fff;

      var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0 + c;
      d4 += h5 * 5 * r9 + h6 * 5 * r8 + h7 * 5 * r7 + h8 * 5 * r6 + h9 * 5 * r5;
      c = d4 >>> 13;
      d4 &= 0x1fff;

      var d5 = h0 * r5 + h1 * r4 + h2 * r3 + h3 * r2 + h4 * r1 + c;
      d5 += h5 * r0 + h6 * 5 * r9 + h7 * 5 * r8 + h8 * 5 * r7 + h9 * 5 * r6;
      c = d5 >>> 13;
      d5 &= 0x1fff;

      var d6 = h0 * r6 + h1 * r5 + h2 * r4 + h3 * r3 + h4 * r2 + c;
      d6 += h5 * r1 + h6 * r0 + h7 * 5 * r9 + h8 * 5 * r8 + h9 * 5 * r7;
      c = d6 >>> 13;
      d6 &= 0x1fff;

      var d7 = h0 * r7 + h1 * r6 + h2 * r5 + h3 * r4 + h4 * r3 + c;
      d7 += h5 * r2 + h6 * r1 + h7 * r0 + h8 * 5 * r9 + h9 * 5 * r8;
      c = d7 >>> 13;
      d7 &= 0x1fff;

      var d8 = h0 * r8 + h1 * r7 + h2 * r6 + h3 * r5 + h4 * r4 + c;
      d8 += h5 * r3 + h6 * r2 + h7 * r1 + h8 * r0 + h9 * 5 * r9;
      c = d8 >>> 13;
      d8 &= 0x1fff;

      var d9 = h0 * r9 + h1 * r8 + h2 * r7 + h3 * r6 + h4 * r5 + c;
      d9 += h5 * r4 + h6 * r3 + h7 * r2 + h8 * r1 + h9 * r0;
      c = d9 >>> 13;
      d9 &= 0x1fff;

      // Partial reduction mod 2^130 - 5
      d0 += c * 5;
      c = d0 >>> 13;
      d0 &= 0x1fff;
      d1 += c;

      h0 = d0;
      h1 = d1;
      h2 = d2;
      h3 = d3;
      h4 = d4;
      h5 = d5;
      h6 = d6;
      h7 = d7;
      h8 = d8;
      h9 = d9;

      pos += 16;
      remaining -= 16;
    }

    _h[0] = h0;
    _h[1] = h1;
    _h[2] = h2;
    _h[3] = h3;
    _h[4] = h4;
    _h[5] = h5;
    _h[6] = h6;
    _h[7] = h7;
    _h[8] = h8;
    _h[9] = h9;
  }
}
