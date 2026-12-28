/// Anti-MITM v3 pairing cryptography, Crockford Base32 short codes, symmetric
/// 6-digit SAS, `/v1/rendezvous` slot derivation & client, and remote mobile
/// approval ticket verification (#1130, docs/protocol-v3.md §8).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:pinenacl/digests.dart';
import 'package:pinenacl/key_derivation.dart';

import '../identity.dart';
import 'device_record.dart';
import 'roster_log.dart';
import 'xchacha20_poly1305.dart';

/// Crockford Base32 alphabet (32 symbols; excludes I, L, O, U).
const String crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// Expected length of a normalized pairing short code (40 bits entropy).
const int shortCodeLength = 8;

/// Frozen domain-separation salts for `/v1/rendezvous` three-slot derivation.
const String rendezvousSlotInitSalt = 'baocode/rendezvous/slot/init/v1';
const String rendezvousSlotRespSalt = 'baocode/rendezvous/slot/resp/v1';
const String rendezvousSlotConfirmSalt = 'baocode/rendezvous/slot/confirm/v1';

/// Frozen AAD prefix for XChaCha20-Poly1305 rendezvous envelopes.
const String rendezvousAadPrefix = 'baocode/rendezvous/v1';

/// Frozen domain prefix for symmetric 6-digit SAS derivation.
const String sasDomainV3 = 'baocode-sas-v3';

/// Default TTL and maximum wire body size for ephemeral `/v1/rendezvous` slots.
const int rendezvousDefaultTtlSeconds = 180;
const int rendezvousMaxPayloadBytes = 4096;

/// Generates an 8-character Crockford Base32 pairing short code from 5 bytes
/// (40 bits) of CSPRNG entropy.
String generateShortCode({Uint8List? entropy}) {
  final bytes = entropy ?? randomBytes(5);
  if (bytes.length != 5) {
    throw ArgumentError.value(bytes.length, 'entropy', 'must be 5 bytes');
  }
  // Pack 40 bits into eight 5-bit indices.
  final buffer = StringBuffer();
  var bitBuffer = 0;
  var bitsLeft = 0;
  for (final byte in bytes) {
    bitBuffer = (bitBuffer << 8) | (byte & 0xff);
    bitsLeft += 8;
    while (bitsLeft >= 5) {
      bitsLeft -= 5;
      final index = (bitBuffer >>> bitsLeft) & 0x1f;
      buffer.write(crockfordAlphabet[index]);
    }
  }
  return buffer.toString();
}

/// Formats a normalized 8-char short code as `XXXX-XXXX` for display.
String formatShortCode(String code) {
  final normalized = normalizeShortCode(code);
  return '${normalized.substring(0, 4)}-${normalized.substring(4, 8)}';
}

/// Normalizes a user-entered Crockford Base32 8-character pairing short code
/// using strict ASCII code-unit matching (rejects Unicode case-folding chars
/// such as `U+017F` `ſ` or ligatures): strips ASCII `-`, `_`, and whitespace;
/// uppercases ASCII `a-z`; maps `I`/`L` -> `1` and `O` -> `0`; validates length
/// 8 and Crockford alphabet membership.
///
/// Throws [FormatException] if invalid.
String normalizeShortCode(String input) {
  final out = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    var code = input.codeUnitAt(i);
    // Reject non-ASCII code units immediately (no Unicode case folding).
    if (code > 0x7f) {
      throw FormatException('Non-ASCII character in short code', input);
    }
    // Skip ASCII separators and whitespace: '-', '_', ' ', '\t', '\r', '\n'.
    if (code == 0x2d ||
        code == 0x5f ||
        code == 0x20 ||
        code == 0x09 ||
        code == 0x0d ||
        code == 0x0a) {
      continue;
    }
    // Uppercase strictly ASCII 'a'..'z'.
    if (code >= 0x61 && code <= 0x7a) {
      code -= 0x20;
    }
    // Crockford aliases: I/L -> 1, O -> 0.
    if (code == 0x49 || code == 0x4c) {
      code = 0x31;
    } else if (code == 0x4f) {
      code = 0x30;
    }
    final mapped = String.fromCharCode(code);
    if (!crockfordAlphabet.contains(mapped)) {
      throw FormatException(
        'Invalid Crockford Base32 character "$mapped"',
        input,
      );
    }
    out.write(mapped);
  }
  final result = out.toString();
  if (result.length != shortCodeLength) {
    throw FormatException(
      'Short code must contain exactly $shortCodeLength Crockford Base32 chars',
      input,
    );
  }
  return result;
}

/// Required byte length for SAS handshake nonces.
const int sasNonceLength = 16;

/// Computes the symmetric 6-digit Short Authentication String (`XXX-XXX`) per
/// `docs/protocol-v3.md` §8.1.7:
///
/// ```text
/// pk_low, pk_high       = sort_lex(pk_a, pk_b)
/// nonce_low, nonce_high = sort_lex(nonce_a, nonce_b)
/// digest                = SHA256("baocode-sas-v3" || pk_low || pk_high || nonce_low || nonce_high)
/// sas_code              = format("%03u-%03u", u24(digest[0..3]) % 1000, u24(digest[3..6]) % 1000)
/// ```
String computeSasCodeV3({
  required Uint8List publicKeyA,
  required Uint8List publicKeyB,
  required Uint8List nonceA,
  required Uint8List nonceB,
}) {
  if (publicKeyA.length != 32 || publicKeyB.length != 32) {
    throw ArgumentError('Ed25519 public keys must be 32 bytes');
  }
  if (nonceA.length != sasNonceLength || nonceB.length != sasNonceLength) {
    throw ArgumentError('SAS nonces must be exactly $sasNonceLength bytes');
  }
  final (pkLow, pkHigh) = _compareLex(publicKeyA, publicKeyB) <= 0
      ? (publicKeyA, publicKeyB)
      : (publicKeyB, publicKeyA);
  final (nonceLow, nonceHigh) = _compareLex(nonceA, nonceB) <= 0
      ? (nonceA, nonceB)
      : (nonceB, nonceA);

  final input = BytesBuilder(copy: false)
    ..add(utf8.encode(sasDomainV3))
    ..add(pkLow)
    ..add(pkHigh)
    ..add(nonceLow)
    ..add(nonceHigh);
  final digest = Hash.sha256(input.takeBytes());
  final first = ((digest[0] << 16) | (digest[1] << 8) | digest[2]) % 1000;
  final second = ((digest[3] << 16) | (digest[4] << 8) | digest[5]) % 1000;
  return '${first.toString().padLeft(3, '0')}-${second.toString().padLeft(3, '0')}';
}

/// Active SAS pairing challenge exchanged after handshake nonces are known.
class SasChallenge {
  const SasChallenge({
    required this.localNonce,
    required this.remoteNonce,
    required this.sasCode,
    required this.expiresAtMs,
  });

  factory SasChallenge.create({
    required Uint8List localPublicKey,
    required Uint8List remotePublicKey,
    required Uint8List localNonce,
    required Uint8List remoteNonce,
    required int expiresAtMs,
  }) => SasChallenge(
    localNonce: Uint8List.fromList(localNonce),
    remoteNonce: Uint8List.fromList(remoteNonce),
    sasCode: computeSasCodeV3(
      publicKeyA: localPublicKey,
      publicKeyB: remotePublicKey,
      nonceA: localNonce,
      nonceB: remoteNonce,
    ),
    expiresAtMs: expiresAtMs,
  );

  final Uint8List localNonce;
  final Uint8List remoteNonce;
  final String sasCode;
  final int expiresAtMs;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;
}

/// Rendezvous KDF / PAKE mode matching `baocode.v3.RendezvousKdf` plus the
/// explicit pure-Dart fallback identifier so callers never mislabel PBKDF2 as
/// Argon2id.
enum RendezvousKdfType {
  pakeCpace('pake_cpace'),
  pakeSpake2('pake_spake2'),
  argon2id('argon2id'),
  pbkdf2Sha256('pbkdf2_sha256');

  const RendezvousKdfType(this.wireName);

  final String wireName;

  static RendezvousKdfType? fromWireName(String? value) {
    for (final kdf in values) {
      if (kdf.wireName == value) return kdf;
    }
    return null;
  }
}

/// Pluggable key derivation function for `/v1/rendezvous` slots and envelope
/// keys.
///
/// Production hosts plug in native Argon2id (e.g. via Rust FFI) matching the
/// spec parameters. Pure-Dart environments may use [Pbkdf2FallbackDeriver].
abstract interface class RendezvousKeyDeriver {
  /// Explicit wire KDF identifier matching this deriver's algorithm.
  RendezvousKdfType get kdfType;

  Uint8List derive({
    required Uint8List secret,
    required Uint8List salt,
    required int outputLength,
  });
}

/// Pure-Dart PBKDF2-HMAC-SHA256 fallback deriver used when native Argon2id is
/// not injected.
///
/// Always identifies itself as [RendezvousKdfType.pbkdf2Sha256] (never
/// masquerades as `argon2id`).
final class Pbkdf2FallbackDeriver implements RendezvousKeyDeriver {
  const Pbkdf2FallbackDeriver({this.iterations = 10000});

  final int iterations;

  @override
  RendezvousKdfType get kdfType => RendezvousKdfType.pbkdf2Sha256;

  @override
  Uint8List derive({
    required Uint8List secret,
    required Uint8List salt,
    required int outputLength,
  }) => PBKDF2.hmac_sha256(secret, salt, iterations, outputLength);
}

/// Three independent 128-bit (`32`-char lowercase hex) rendezvous slots derived
/// from a normalized 8-char Crockford Base32 pairing code.
class RendezvousSlots {
  const RendezvousSlots({
    required this.slotInit,
    required this.slotResp,
    required this.slotConfirm,
  });

  /// Derives `slot_init`, `slot_resp`, and `slot_confirm` using distinct fixed
  /// domain-separation salts.
  factory RendezvousSlots.derive({
    required String shortCode,
    RendezvousKeyDeriver kdf = const Pbkdf2FallbackDeriver(),
  }) {
    final normalized = normalizeShortCode(shortCode);
    final secret = Uint8List.fromList(utf8.encode(normalized));
    final initBytes = kdf.derive(
      secret: secret,
      salt: Uint8List.fromList(utf8.encode(rendezvousSlotInitSalt)),
      outputLength: 16,
    );
    final respBytes = kdf.derive(
      secret: secret,
      salt: Uint8List.fromList(utf8.encode(rendezvousSlotRespSalt)),
      outputLength: 16,
    );
    final confirmBytes = kdf.derive(
      secret: secret,
      salt: Uint8List.fromList(utf8.encode(rendezvousSlotConfirmSalt)),
      outputLength: 16,
    );
    return RendezvousSlots(
      slotInit: bytesToHex(initBytes),
      slotResp: bytesToHex(respBytes),
      slotConfirm: bytesToHex(confirmBytes),
    );
  }

  final String slotInit;
  final String slotResp;
  final String slotConfirm;

  /// Validates that [slot] is exactly 32 lowercase hexadecimal characters.
  static bool isValidSlot(String slot) {
    if (slot.length != 32) return false;
    for (var i = 0; i < 32; i++) {
      final c = slot.codeUnitAt(i);
      final isDigit = c >= 0x30 && c <= 0x39;
      final isLowerHex = c >= 0x61 && c <= 0x66;
      if (!isDigit && !isLowerHex) return false;
    }
    return true;
  }
}

/// Builds the AEAD associated data `"baocode/rendezvous/v1" || slot`.
Uint8List rendezvousAad(String slot) =>
    Uint8List.fromList(utf8.encode('$rendezvousAadPrefix$slot'));

/// Plaintext pairing bootstrap offer encrypted inside [RendezvousEnvelope].
class RendezvousOffer {
  RendezvousOffer({
    required Uint8List pubkey,
    required this.deviceName,
    required this.role,
    DeviceRoutes? routes,
    required Uint8List pairToken,
    required this.groupId,
    required Uint8List ephemeralNonce,
    required this.expiresAtMs,
  }) : pubkey = Uint8List.fromList(pubkey),
       routes = routes ?? DeviceRoutes(),
       pairToken = Uint8List.fromList(pairToken),
       ephemeralNonce = Uint8List.fromList(ephemeralNonce);

  factory RendezvousOffer.fromJson(Map<String, Object?> json) {
    final roleWire = json['role'] as String?;
    final role = DeviceRole.fromWireName(roleWire);
    if (role == null) {
      throw FormatException('Unknown DeviceRole: $roleWire');
    }
    final routesJson = json['routes'];
    return RendezvousOffer(
      pubkey: decodeKey(json['pubkey'] as String? ?? ''),
      deviceName: json['device_name'] as String? ?? '',
      role: role,
      routes: routesJson is Map<String, Object?>
          ? DeviceRoutes.fromJson(routesJson)
          : DeviceRoutes(),
      pairToken: decodeKey(json['pair_token'] as String? ?? ''),
      groupId: json['group_id'] as String? ?? '',
      ephemeralNonce: decodeKey(json['ephemeral_nonce'] as String? ?? ''),
      expiresAtMs: (json['expires_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final Uint8List pubkey;
  final String deviceName;
  final DeviceRole role;
  final DeviceRoutes routes;
  final Uint8List pairToken;
  final String groupId;
  final Uint8List ephemeralNonce;
  final int expiresAtMs;

  String get deviceId => deviceIdOf(pubkey);

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;

  Map<String, Object?> toJson() => {
    'pubkey': encodeKey(pubkey),
    'device_name': deviceName,
    'role': role.wireName,
    'routes': routes.toJson(),
    'pair_token': encodeKey(pairToken),
    'group_id': groupId,
    'ephemeral_nonce': encodeKey(ephemeralNonce),
    'expires_at_ms': expiresAtMs,
  };
}

/// Encrypted envelope stored ephemerally at `/v1/rendezvous?slot=<32-hex>`.
class RendezvousEnvelope {
  RendezvousEnvelope({
    required this.slot,
    required this.kdfType,
    required Uint8List salt,
    Uint8List? pakeMsg,
    required Uint8List nonce,
    required Uint8List ciphertext,
    this.ttlSeconds = rendezvousDefaultTtlSeconds,
  }) : salt = Uint8List.fromList(salt),
       pakeMsg = pakeMsg == null ? null : Uint8List.fromList(pakeMsg),
       nonce = Uint8List.fromList(nonce),
       ciphertext = Uint8List.fromList(ciphertext);

  /// Encrypts [offer] using XChaCha20-Poly1305 with a per-envelope random
  /// 16-byte salt and AAD `"baocode/rendezvous/v1" || slot`.
  factory RendezvousEnvelope.seal({
    required String slot,
    required String shortCode,
    required RendezvousOffer offer,
    RendezvousKeyDeriver kdf = const Pbkdf2FallbackDeriver(),
    RendezvousKdfType? kdfType,
    Uint8List? salt,
    Uint8List? nonce,
    Uint8List? pakeMsg,
    int ttlSeconds = rendezvousDefaultTtlSeconds,
  }) {
    if (!RendezvousSlots.isValidSlot(slot)) {
      throw FormatException('Invalid rendezvous slot (expected 32 hex)', slot);
    }
    final resolvedKdfType = kdfType ?? kdf.kdfType;
    if (resolvedKdfType != kdf.kdfType) {
      throw ArgumentError(
        'Envelope kdfType (${resolvedKdfType.wireName}) must match deriver '
        '(${kdf.kdfType.wireName})',
      );
    }
    final normalized = normalizeShortCode(shortCode);
    final envSalt = salt ?? randomBytes(16);
    if (envSalt.length != 16) {
      throw ArgumentError.value(envSalt.length, 'salt', 'must be 16 bytes');
    }
    final envNonce = nonce ?? randomBytes(XChaCha20Poly1305.nonceLength);
    final key = kdf.derive(
      secret: Uint8List.fromList(utf8.encode(normalized)),
      salt: envSalt,
      outputLength: XChaCha20Poly1305.keyLength,
    );
    final plaintext = Uint8List.fromList(
      utf8.encode(jsonEncode(offer.toJson())),
    );
    final ciphertext = XChaCha20Poly1305.seal(
      key: key,
      nonce: envNonce,
      plaintext: plaintext,
      aad: rendezvousAad(slot),
    );
    return RendezvousEnvelope(
      slot: slot,
      kdfType: resolvedKdfType,
      salt: envSalt,
      pakeMsg: pakeMsg,
      nonce: envNonce,
      ciphertext: ciphertext,
      ttlSeconds: ttlSeconds,
    );
  }

  factory RendezvousEnvelope.fromJson(Map<String, Object?> json) {
    final slot = json['slot'] as String? ?? '';
    if (!RendezvousSlots.isValidSlot(slot)) {
      throw FormatException('Invalid rendezvous slot', slot);
    }
    final kdfWire = json['kdf'] as String?;
    final kdfType = RendezvousKdfType.fromWireName(kdfWire);
    if (kdfType == null) {
      throw FormatException('Unknown RendezvousKdfType: $kdfWire');
    }
    final salt = decodeKey(json['salt'] as String? ?? '');
    if (salt.length != 16) {
      throw FormatException(
        'RendezvousEnvelope salt must be 16 bytes (got ${salt.length})',
      );
    }
    final nonce = decodeKey(json['nonce'] as String? ?? '');
    if (nonce.length != XChaCha20Poly1305.nonceLength) {
      throw FormatException(
        'RendezvousEnvelope nonce must be ${XChaCha20Poly1305.nonceLength} '
        'bytes (got ${nonce.length})',
      );
    }
    final pakeRaw = json['pake_msg'];
    return RendezvousEnvelope(
      slot: slot,
      kdfType: kdfType,
      salt: salt,
      pakeMsg: pakeRaw is String ? decodeKey(pakeRaw) : null,
      nonce: nonce,
      ciphertext: decodeKey(json['ciphertext'] as String? ?? ''),
      ttlSeconds:
          (json['ttl_seconds'] as num?)?.toInt() ?? rendezvousDefaultTtlSeconds,
    );
  }

  final String slot;
  final RendezvousKdfType kdfType;
  final Uint8List salt;
  final Uint8List? pakeMsg;
  final Uint8List nonce;
  final Uint8List ciphertext;
  final int ttlSeconds;

  /// Decrypts and authenticates this envelope under [shortCode], strictly
  /// binding [slot] to [expectedSlot] and verifying [kdfType] matches [kdf].
  ///
  /// Throws [AeadAuthenticationException] on slot mismatch (cross-slot
  /// reflection), KDF mismatch, wrong code, tampered AAD, or modified
  /// ciphertext. Throws [FormatException] if the offer is expired when [nowMs]
  /// is provided.
  RendezvousOffer open({
    required String expectedSlot,
    required String shortCode,
    RendezvousKeyDeriver kdf = const Pbkdf2FallbackDeriver(),
    int? nowMs,
  }) {
    if (!RendezvousSlots.isValidSlot(expectedSlot)) {
      throw FormatException('Invalid expected rendezvous slot', expectedSlot);
    }
    if (!RendezvousSlots.isValidSlot(slot)) {
      throw FormatException('Invalid rendezvous slot', slot);
    }
    if (slot != expectedSlot) {
      throw const AeadAuthenticationException(
        'Envelope slot does not match expected slot',
      );
    }
    if (kdfType != kdf.kdfType) {
      throw AeadAuthenticationException(
        'Envelope KDF (${kdfType.wireName}) does not match deriver '
        '(${kdf.kdfType.wireName})',
      );
    }
    final normalized = normalizeShortCode(shortCode);
    final key = kdf.derive(
      secret: Uint8List.fromList(utf8.encode(normalized)),
      salt: salt,
      outputLength: XChaCha20Poly1305.keyLength,
    );
    final plaintext = XChaCha20Poly1305.open(
      key: key,
      nonce: nonce,
      ciphertextWithTag: ciphertext,
      aad: rendezvousAad(expectedSlot),
    );
    final decoded = jsonDecode(utf8.decode(plaintext));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Decrypted RendezvousOffer must be JSON map');
    }
    final offer = RendezvousOffer.fromJson(decoded);
    if (nowMs != null && offer.isExpiredAt(nowMs)) {
      throw const FormatException('RendezvousOffer has expired');
    }
    return offer;
  }

  Map<String, Object?> toJson() => {
    'slot': slot,
    'kdf': kdfType.wireName,
    'salt': encodeKey(salt),
    if (pakeMsg != null) 'pake_msg': encodeKey(pakeMsg!),
    'nonce': encodeKey(nonce),
    'ciphertext': encodeKey(ciphertext),
    'ttl_seconds': ttlSeconds,
  };

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  static RendezvousEnvelope fromBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('RendezvousEnvelope must be JSON map');
    }
    return RendezvousEnvelope.fromJson(decoded);
  }
}

/// Abstract HTTP transport for [RendezvousClient] so pure-Dart callers and
/// unit tests do not depend directly on sockets.
class RendezvousHttpResponse {
  const RendezvousHttpResponse({required this.statusCode, required this.body});

  final int statusCode;
  final Uint8List body;
}

abstract interface class RendezvousHttpTransport {
  Future<RendezvousHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? body,
    Duration? timeout,
  });
}

class RendezvousException implements Exception {
  const RendezvousException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'RendezvousException($statusCode): $message';
}

class RendezvousConflictException extends RendezvousException {
  const RendezvousConflictException(String message) : super(409, message);
}

/// Client for the relay's single-slot ephemeral `/v1/rendezvous` mailbox API:
/// - `PUT    /v1/rendezvous?slot=<32-hex>`          (max 4096 B, 201 / 409)
/// - `GET    /v1/rendezvous?slot=<32-hex>&wait=30`  (burn-on-read, 200 / 404)
/// - `DELETE /v1/rendezvous?slot=<32-hex>`          (wipe, 204 / 404)
class RendezvousClient {
  RendezvousClient({required this.baseUri, required this.transport});

  final Uri baseUri;
  final RendezvousHttpTransport transport;

  Uri _slotUri(String slot, {int? waitSeconds}) {
    if (!RendezvousSlots.isValidSlot(slot)) {
      throw FormatException('Invalid rendezvous slot (expected 32 hex)', slot);
    }
    final query = <String, String>{
      'slot': slot,
      if (waitSeconds != null) 'wait': waitSeconds.toString(),
    };
    return baseUri.replace(
      path: '${baseUri.path.replaceAll(RegExp(r'/$'), '')}/v1/rendezvous',
      queryParameters: query,
    );
  }

  /// Publishes [envelope] to its slot. Throws [RendezvousConflictException] on
  /// HTTP `409 Conflict` or [ArgumentError] if serialized bytes exceed 4096 B.
  Future<void> put(RendezvousEnvelope envelope) async {
    final payload = envelope.toBytes();
    if (payload.length > rendezvousMaxPayloadBytes) {
      throw ArgumentError(
        'Rendezvous payload ${payload.length} B exceeds '
        '$rendezvousMaxPayloadBytes B limit',
      );
    }
    final response = await transport.send(
      method: 'PUT',
      uri: _slotUri(envelope.slot),
      headers: const {'content-type': 'application/octet-stream'},
      body: payload,
      timeout: const Duration(seconds: 15),
    );
    if (response.statusCode == 201) return;
    if (response.statusCode == 409) {
      throw RendezvousConflictException('Slot already occupied');
    }
    throw RendezvousException(
      response.statusCode,
      'Unexpected PUT /v1/rendezvous status ${response.statusCode}',
    );
  }

  /// Long-polls [slot] for up to [waitSeconds] (default 30s) and consumes the
  /// single-use mailbox entry. Returns `null` on `404 Not Found`.
  ///
  /// Rejects responses whose envelope `slot` does not match the requested
  /// [slot] (cross-slot reflection protection).
  Future<RendezvousEnvelope?> get(String slot, {int waitSeconds = 30}) async {
    final response = await transport.send(
      method: 'GET',
      uri: _slotUri(slot, waitSeconds: waitSeconds),
      timeout: Duration(seconds: waitSeconds + 10),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode == 200) {
      final envelope = RendezvousEnvelope.fromBytes(response.body);
      if (envelope.slot != slot) {
        throw RendezvousException(
          response.statusCode,
          'Cross-slot reflection rejected: expected $slot, '
          'got ${envelope.slot}',
        );
      }
      return envelope;
    }
    throw RendezvousException(
      response.statusCode,
      'Unexpected GET /v1/rendezvous status ${response.statusCode}',
    );
  }

  /// Explicitly wipes [slot] on cancel, timeout, or repeated verification
  /// failures.
  Future<void> delete(String slot) async {
    final response = await transport.send(
      method: 'DELETE',
      uri: _slotUri(slot),
      timeout: const Duration(seconds: 10),
    );
    if (response.statusCode == 204 || response.statusCode == 404) return;
    throw RendezvousException(
      response.statusCode,
      'Unexpected DELETE /v1/rendezvous status ${response.statusCode}',
    );
  }
}

/// Ticket emitted by host B so a paired admin mobile device can remotely
/// approve device A joining the Mesh group.
class ApprovalTicket {
  ApprovalTicket({
    required this.ticketId,
    required this.requester,
    required String targetHostId,
    required this.groupId,
    required this.sasCode,
    List<String> requestedCapabilities = const [],
    required this.createdAtMs,
    required this.expiresAtMs,
  }) : targetHostId = normalizeDeviceId(targetHostId),
       requestedCapabilities = List.unmodifiable(requestedCapabilities);

  factory ApprovalTicket.fromJson(Map<String, Object?> json) {
    final reqJson = json['requester'];
    if (reqJson is! Map<String, Object?>) {
      throw const FormatException('ApprovalTicket missing requester');
    }
    final capsRaw = json['requested_capabilities'];
    return ApprovalTicket(
      ticketId: json['ticket_id'] as String? ?? '',
      requester: DeviceRecord.fromJson(reqJson),
      targetHostId: json['target_host_id'] as String? ?? '',
      groupId: json['group_id'] as String? ?? '',
      sasCode: json['sas_code'] as String? ?? '',
      requestedCapabilities: capsRaw is List
          ? [
              for (final item in capsRaw)
                if (item is String) item,
            ]
          : const [],
      createdAtMs: (json['created_at_ms'] as num?)?.toInt() ?? 0,
      expiresAtMs: (json['expires_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final String ticketId;
  final DeviceRecord requester;
  final String targetHostId;
  final String groupId;
  final String sasCode;
  final List<String> requestedCapabilities;
  final int createdAtMs;
  final int expiresAtMs;

  bool isExpiredAt(int nowMs) =>
      nowMs >= expiresAtMs || createdAtMs > expiresAtMs;

  Map<String, Object?> toJson() => {
    'ticket_id': ticketId,
    'requester': requester.toJson(),
    'target_host_id': targetHostId,
    'group_id': groupId,
    'sas_code': sasCode,
    'requested_capabilities': requestedCapabilities,
    'created_at_ms': createdAtMs,
    'expires_at_ms': expiresAtMs,
  };
}

/// Outcome of verifying a remote mobile [ApprovalSignature] against an
/// [ApprovalTicket] and the group's [RosterLog].
class ApprovalVerificationResult {
  const ApprovalVerificationResult({
    required this.valid,
    this.reason,
    this.approverDeviceId,
  });

  final bool valid;
  final String? reason;
  final String? approverDeviceId;
}

/// Verifies a delegated [ApprovalSignature] for [ticket]:
/// - ticket is valid and unexpired at [nowMs];
/// - signature verifies under [meshDomainApprovalSig];
/// - signer is an active, non-conflicting `admin` in [roster];
/// - signed body binds `groupId`, `ticketId`, `requester.deviceId`, and
///   `sasCode`.
ApprovalVerificationResult verifyApprovalTicketSignature({
  required ApprovalTicket ticket,
  required ApprovalSignature signature,
  required RosterLog roster,
  required int nowMs,
}) {
  if (ticket.isExpiredAt(nowMs)) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'ticket_expired',
    );
  }
  if (roster.groupId == null || ticket.groupId != roster.groupId) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'group_id_mismatch',
    );
  }
  final body = signature.verifyAndDecode();
  if (body == null) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'invalid_approval_signature',
    );
  }
  if (!roster.isAdmin(body.approverDeviceId)) {
    return ApprovalVerificationResult(
      valid: false,
      reason: roster.isDeviceInConflict(body.approverDeviceId)
          ? 'approver_in_conflict_hold'
          : 'approver_not_active_admin',
    );
  }
  if (body.groupId != ticket.groupId) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'signature_group_mismatch',
    );
  }
  if (body.ticketId != ticket.ticketId) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'ticket_id_mismatch',
    );
  }
  if (body.targetDeviceId != ticket.requester.deviceId) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'requester_id_mismatch',
    );
  }
  if (body.sasCode != ticket.sasCode) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'sas_code_mismatch',
    );
  }
  if (body.approvedAtMs > ticket.expiresAtMs ||
      body.approvedAtMs < ticket.createdAtMs) {
    return const ApprovalVerificationResult(
      valid: false,
      reason: 'approval_timestamp_out_of_window',
    );
  }
  return ApprovalVerificationResult(
    valid: true,
    approverDeviceId: body.approverDeviceId,
  );
}

int _compareLex(Uint8List a, Uint8List b) {
  final minLen = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < minLen; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}
