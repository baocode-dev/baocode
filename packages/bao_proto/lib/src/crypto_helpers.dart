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

final RegExp _crockfordStripPattern = RegExp(r'[-\s]+');
final RegExp _crockfordAlphabetPattern = RegExp(r'^[0-9A-HJKMNP-TV-Z]+$');
final RegExp _lowerHex32Pattern = RegExp(r'^[0-9a-f]{32}$');

/// Normalizes a human-entered Crockford Base32 pairing code identically on all
/// peers before passing its UTF-8 bytes into Argon2id:
///
/// 1. Strips ASCII hyphens (`-`) and whitespace (` `, `\t`, `\r`, `\n`).
/// 2. Uppercases ASCII letters (`a`–`z` -> `A`–`Z`).
/// 3. Maps lookalike characters: `I`/`L` -> `1`, `O` -> `0`.
/// 4. Validates the Crockford Base32 alphabet `[0-9A-HJKMNP-TV-Z]`.
/// 5. Validates [expectedLength] when non-null (defaults to [pairingCodeLength]).
String normalizePairingCode(
  String raw, {
  int? expectedLength = pairingCodeLength,
}) {
  final stripped = raw.replaceAll(_crockfordStripPattern, '').toUpperCase();
  final buffer = StringBuffer();
  for (var i = 0; i < stripped.length; i++) {
    final codeUnit = stripped.codeUnitAt(i);
    if (codeUnit == 0x49 || codeUnit == 0x4C) {
      // 'I' or 'L' -> '1'
      buffer.write('1');
    } else if (codeUnit == 0x4F) {
      // 'O' -> '0'
      buffer.write('0');
    } else {
      buffer.writeCharCode(codeUnit);
    }
  }

  final normalized = buffer.toString();
  if (normalized.isEmpty || !_crockfordAlphabetPattern.hasMatch(normalized)) {
    throw FormatException(
      'Invalid Crockford Base32 pairing code characters in "$raw"',
    );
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
Uint8List computeSasInput({
  required Uint8List pubKeyA,
  required Uint8List pubKeyB,
  required Uint8List nonceA,
  required Uint8List nonceB,
}) {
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
