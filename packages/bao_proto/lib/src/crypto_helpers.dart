import 'dart:convert';
import 'dart:typed_data';

/// Standard normalized length of the Crockford Base32 pairing short code.
const int pairingCodeLength = 8;

/// Frozen Argon2id version parameter (`v=0x13`, i.e. 19) for slot derivation.
const int rendezvousArgon2Version = 0x13;

/// Frozen Argon2id memory cost in KiB (64 MiB) for slot derivation.
const int rendezvousArgon2MemoryKiB = 65536;

/// Frozen Argon2id iteration count (`t=3`) for slot derivation.
const int rendezvousArgon2Iterations = 3;

/// Frozen Argon2id parallelism / lanes (`p=1`) for slot derivation.
const int rendezvousArgon2Parallelism = 1;

/// Raw output byte length of derived rendezvous slot IDs (128-bit).
const int rendezvousSlotBytes = 16;

/// Lowercase hexadecimal string length of encoded rendezvous slot IDs.
const int rendezvousSlotHexLength = 32;

/// Default ephemeral TTL for `/v1/rendezvous` mailbox slots in seconds.
const int rendezvousTtlSeconds = 180;

/// Fixed domain-separation salt for initiator lookup slot (`slot_init`).
const String rendezvousSlotInitSalt = 'baocode/rendezvous/slot/init/v1';

/// Fixed domain-separation salt for responder lookup slot (`slot_resp`).
const String rendezvousSlotRespSalt = 'baocode/rendezvous/slot/resp/v1';

/// Fixed domain-separation salt for 3rd-round PAKE confirmation / encrypted
/// initiator offer slot (`slot_confirm`).
const String rendezvousSlotConfirmSalt = 'baocode/rendezvous/slot/confirm/v1';

/// AEAD AAD prefix for `/v1/rendezvous` envelopes (`prefix || slot`).
const String rendezvousAadPrefix = 'baocode/rendezvous/v1';

/// Canonical domain-separation prefix for `SignedEnvelope` wrapping `RosterEvent`.
const String domainRosterEvent = 'baocode/roster-event/v1';

/// Canonical domain-separation prefix for `SignedEnvelope` wrapping `PresenceBeacon`.
const String domainPresenceBeacon = 'baocode/presence-beacon/v1';

/// Canonical domain-separation prefix for `SignedEnvelope` wrapping `GoingOfflineNotice`.
const String domainGoingOffline = 'baocode/going-offline/v1';

/// Canonical domain-separation prefix for `SignedEnvelope` wrapping `ApprovalSignature`.
const String domainApprovalSig = 'baocode/approval-sig/v1';

/// Canonical domain-separation prefix for symmetric 6-digit SAS derivation.
const String sasDomainV3 = 'baocode-sas-v3';

/// Expected raw Ed25519 public key length in bytes for SAS derivation.
const int sasPublicKeyBytes = 32;

/// Expected random nonce length in bytes for SAS derivation.
const int sasNonceBytes = 16;

final RegExp _lowerHex32Pattern = RegExp(r'^[0-9a-f]{32}$');

/// Normalizes a human-entered Crockford Base32 pairing code identically on all
/// peers before passing its UTF-8 bytes into Argon2id:
///
/// 1. Rejects any non-ASCII code unit (`> 0x7F`).
/// 2. Strips ASCII hyphens (`-`) and ASCII whitespace (` `, `\t`, `\r`, `\n`).
/// 3. Uppercases ASCII letters (`0x61`..`0x7A` -> `0x41`..`0x5A`).
/// 4. Maps lookalike characters: `I`/`L` -> `1`, `O` -> `0`.
/// 5. Validates the Crockford Base32 alphabet `[0-9A-HJKMNP-TV-Z]`.
/// 6. Validates [expectedLength] when non-null (defaults to [pairingCodeLength]).
///
/// Error messages intentionally omit the raw pairing code to avoid leaking
/// secrets into logs.
String normalizePairingCode(
  String raw, {
  int? expectedLength = pairingCodeLength,
}) {
  if (expectedLength != null && expectedLength <= 0) {
    throw ArgumentError.value(
      expectedLength,
      'expectedLength',
      'expectedLength must be positive when provided',
    );
  }

  final buffer = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    var codeUnit = raw.codeUnitAt(i);
    if (codeUnit > 0x7F) {
      throw const FormatException(
        'Invalid non-ASCII character in pairing code',
      );
    }
    // Strip only ASCII '-' and [ \t\r\n].
    if (codeUnit == 0x2D ||
        codeUnit == 0x20 ||
        codeUnit == 0x09 ||
        codeUnit == 0x0D ||
        codeUnit == 0x0A) {
      continue;
    }
    // Uppercase ASCII 'a'..'z' only.
    if (codeUnit >= 0x61 && codeUnit <= 0x7A) {
      codeUnit -= 0x20;
    }
    // Map Crockford lookalikes: 'I'/'L' -> '1', 'O' -> '0'.
    if (codeUnit == 0x49 || codeUnit == 0x4C) {
      codeUnit = 0x31;
    } else if (codeUnit == 0x4F) {
      codeUnit = 0x30;
    }
    // Strict Crockford Base32 alphabet: [0-9A-HJKMNP-TV-Z] (no I, L, O, U).
    final isDigit = codeUnit >= 0x30 && codeUnit <= 0x39;
    final isAllowedLetter =
        (codeUnit >= 0x41 && codeUnit <= 0x48) || // A..H
        codeUnit == 0x4A || // J
        codeUnit == 0x4B || // K
        codeUnit == 0x4D || // M
        codeUnit == 0x4E || // N
        (codeUnit >= 0x50 && codeUnit <= 0x54) || // P..T
        (codeUnit >= 0x56 && codeUnit <= 0x5A); // V..Z
    if (!isDigit && !isAllowedLetter) {
      throw const FormatException(
        'Invalid Crockford Base32 character in pairing code',
      );
    }
    buffer.writeCharCode(codeUnit);
  }

  final normalized = buffer.toString();
  if (normalized.isEmpty) {
    throw const FormatException('Pairing code must not be empty');
  }
  if (expectedLength != null && normalized.length != expectedLength) {
    throw FormatException(
      'Expected $expectedLength-character normalized pairing code, '
      'got ${normalized.length}',
    );
  }
  return normalized;
}

/// Constructs the canonical cross-language deterministic byte input signed by
/// `SignedEnvelope` and hashed for `RosterEvent.event_id`:
///
/// `utf8(domain) || u32_be(len(body)) || body`
Uint8List computeSignedEnvelopeInput(String domain, Uint8List body) {
  if (domain.isEmpty) {
    throw ArgumentError.value(domain, 'domain', 'Domain must not be empty');
  }
  if (body.length > 0xFFFFFFFF) {
    throw RangeError.range(
      body.length,
      0,
      0xFFFFFFFF,
      'body.length',
      'SignedEnvelope body length must fit in uint32',
    );
  }

  final domainBytes = utf8.encode(domain);
  final out = Uint8List(domainBytes.length + 4 + body.length);
  out.setRange(0, domainBytes.length, domainBytes);
  ByteData.sublistView(
    out,
    domainBytes.length,
    domainBytes.length + 4,
  ).setUint32(0, body.length, Endian.big);
  out.setRange(domainBytes.length + 4, out.length, body);
  return out;
}

/// Builds the AEAD associated data for a `/v1/rendezvous` envelope:
/// `utf8("baocode/rendezvous/v1") || utf8(slot)`.
Uint8List computeRendezvousAad(String slot) {
  if (!_lowerHex32Pattern.hasMatch(slot)) {
    throw FormatException(
      'Expected 32 lowercase hex characters for rendezvous slot, got "$slot"',
    );
  }
  final prefixBytes = utf8.encode(rendezvousAadPrefix);
  final slotBytes = utf8.encode(slot);
  final out = Uint8List(prefixBytes.length + slotBytes.length);
  out.setRange(0, prefixBytes.length, prefixBytes);
  out.setRange(prefixBytes.length, out.length, slotBytes);
  return out;
}

int _compareUnsignedBytes(Uint8List a, Uint8List b) {
  final minLen = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < minLen; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

/// Builds the symmetric SHA-256 input for the 6-digit Short Authentication String:
/// `utf8("baocode-sas-v3") || pk_low || pk_high || nonce_low || nonce_high`.
///
/// Enforces fixed lengths ([sasPublicKeyBytes] = 32 B Ed25519 public keys and
/// [sasNonceBytes] = 16 B nonces) so concatenation boundaries are unambiguous.
Uint8List computeSasInput({
  required Uint8List pubKeyA,
  required Uint8List pubKeyB,
  required Uint8List nonceA,
  required Uint8List nonceB,
}) {
  if (pubKeyA.length != sasPublicKeyBytes) {
    throw ArgumentError.value(
      pubKeyA.length,
      'pubKeyA.length',
      'Ed25519 public key must be $sasPublicKeyBytes bytes',
    );
  }
  if (pubKeyB.length != sasPublicKeyBytes) {
    throw ArgumentError.value(
      pubKeyB.length,
      'pubKeyB.length',
      'Ed25519 public key must be $sasPublicKeyBytes bytes',
    );
  }
  if (nonceA.length != sasNonceBytes) {
    throw ArgumentError.value(
      nonceA.length,
      'nonceA.length',
      'SAS nonce must be $sasNonceBytes bytes',
    );
  }
  if (nonceB.length != sasNonceBytes) {
    throw ArgumentError.value(
      nonceB.length,
      'nonceB.length',
      'SAS nonce must be $sasNonceBytes bytes',
    );
  }

  final (pkLow, pkHigh) = _compareUnsignedBytes(pubKeyA, pubKeyB) <= 0
      ? (pubKeyA, pubKeyB)
      : (pubKeyB, pubKeyA);
  final (nonceLow, nonceHigh) = _compareUnsignedBytes(nonceA, nonceB) <= 0
      ? (nonceA, nonceB)
      : (nonceB, nonceA);

  final prefix = utf8.encode(sasDomainV3);
  final total =
      prefix.length +
      pkLow.length +
      pkHigh.length +
      nonceLow.length +
      nonceHigh.length;
  final out = Uint8List(total);
  var offset = 0;
  out.setRange(offset, offset + prefix.length, prefix);
  offset += prefix.length;
  out.setRange(offset, offset + pkLow.length, pkLow);
  offset += pkLow.length;
  out.setRange(offset, offset + pkHigh.length, pkHigh);
  offset += pkHigh.length;
  out.setRange(offset, offset + nonceLow.length, nonceLow);
  offset += nonceLow.length;
  out.setRange(offset, offset + nonceHigh.length, nonceHigh);
  return out;
}
