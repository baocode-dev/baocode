import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:pinenacl/ed25519.dart' show Signature, SigningKey, VerifyKey;

import 'identity.dart';
import 'relays.dart';

/// Domain separation prefix matching `baocode-relay`'s `/v1/relays` manifest
/// signature format (`relay/src/directory.rs`).
const String relayDirectorySigningDomain = 'baocode/relay-directory/v1\n';

/// Prefix identifying stateless short-lived Ed25519 Bearer tokens.
const String relayTokenPrefix = 'bcr1';

/// Hard upper bound on encoded Bearer token length in bytes.
const int relayTokenMaxBytes = 4096;

/// Lifecycle status of a relay node inside a [SignedRelayDirectory].
enum RelayNodeStatus {
  active('active'),
  draining('draining'),
  retired('retired');

  const RelayNodeStatus(this.wireName);

  final String wireName;

  static RelayNodeStatus fromWireName(String raw) => switch (raw) {
    'active' => RelayNodeStatus.active,
    'draining' => RelayNodeStatus.draining,
    'retired' => RelayNodeStatus.retired,
    _ => throw FormatException('Unknown relay status: $raw'),
  };
}

/// Errors produced while parsing or verifying a [SignedRelayDirectory].
enum RelayDirectoryErrorKind {
  unknownKey,
  badSignature,
  invalidTimestamps,
  notYetValid,
  expired,
  rollback,
  invalidEntry,
  malformed,
}

/// Exception thrown when a signed relay directory fails strict parsing,
/// Ed25519 verification, expiry checking, or monotonic anti-rollback checks.
class RelayDirectoryException implements Exception {
  const RelayDirectoryException(this.kind, this.message);

  final RelayDirectoryErrorKind kind;
  final String message;

  @override
  String toString() => 'RelayDirectoryException(${kind.name}): $message';
}

/// A single relay node descriptor from `GET /v1/relays`.
class RelayEntry {
  RelayEntry({
    required this.id,
    required this.url,
    required this.region,
    required this.status,
    required this.weight,
    this.quicPort,
    this.masquePort,
    this.masqueUdpUrl,
    List<String> capabilities = const [],
  }) : capabilities = List<String>.unmodifiable(capabilities);

  static const Set<String> _allowedKeys = {
    'id',
    'url',
    'region',
    'status',
    'weight',
    'quic_port',
    'masque_port',
    'masque_udp_url',
    'capabilities',
  };

  /// Strictly parses a [RelayEntry] rejecting any unknown fields
  /// (`deny_unknown_fields`).
  factory RelayEntry.fromJsonStrict(Map<String, Object?> json) {
    for (final key in json.keys) {
      if (!_allowedKeys.contains(key)) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.malformed,
          'Unknown relay entry field: $key',
        );
      }
    }
    final id = json['id'];
    final url = json['url'];
    final region = json['region'];
    final statusRaw = json['status'];
    final weightRaw = json['weight'];
    if (id is! String ||
        url is! String ||
        region is! String ||
        statusRaw is! String ||
        weightRaw is! int) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.malformed,
        'Relay entry missing or mistyped required field',
      );
    }
    if (weightRaw < 0 || weightRaw > 0xFFFFFFFF) {
      throw RelayDirectoryException(
        RelayDirectoryErrorKind.invalidEntry,
        'Invalid relay weight for $id: $weightRaw',
      );
    }
    final quicPort = _readOptionalPort(json, 'quic_port', id);
    final masquePort = _readOptionalPort(json, 'masque_port', id);
    final rawMasqueUrl = json['masque_udp_url'];
    String? masqueUdpUrl;
    if (rawMasqueUrl != null) {
      if (rawMasqueUrl is! String || rawMasqueUrl.trim().isEmpty) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.invalidEntry,
          'Invalid masque_udp_url for relay $id',
        );
      }
      final parsedMasque = Uri.tryParse(rawMasqueUrl.trim());
      if (parsedMasque == null ||
          parsedMasque.host.isEmpty ||
          (parsedMasque.scheme != 'https' && parsedMasque.scheme != 'http')) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.invalidEntry,
          'Invalid masque_udp_url scheme or host for relay $id',
        );
      }
      masqueUdpUrl = rawMasqueUrl.trim();
    }
    final caps = <String>[];
    if (json.containsKey('capabilities')) {
      final rawCaps = json['capabilities'];
      if (rawCaps is! List) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.malformed,
          'Relay capabilities must be a list for $id',
        );
      }
      for (final item in rawCaps) {
        if (item is! String) {
          throw RelayDirectoryException(
            RelayDirectoryErrorKind.malformed,
            'Relay capability must be a string for $id',
          );
        }
        caps.add(item);
      }
    }
    final RelayNodeStatus status;
    try {
      status = RelayNodeStatus.fromWireName(statusRaw);
    } on FormatException catch (error) {
      throw RelayDirectoryException(
        RelayDirectoryErrorKind.invalidEntry,
        error.message,
      );
    }
    return RelayEntry(
      id: id,
      url: url,
      region: region,
      status: status,
      weight: weightRaw,
      quicPort: quicPort,
      masquePort: masquePort,
      masqueUdpUrl: masqueUdpUrl,
      capabilities: caps,
    );
  }

  static int? _readOptionalPort(
    Map<String, Object?> json,
    String key,
    String relayId,
  ) {
    final value = json[key];
    if (value == null) return null;
    if (value is! int || value < 0 || value > 65535) {
      throw RelayDirectoryException(
        RelayDirectoryErrorKind.invalidEntry,
        'Invalid $key for relay $relayId: $value',
      );
    }
    return value;
  }

  final String id;
  final String url;
  final String region;
  final RelayNodeStatus status;
  final int weight;
  final int? quicPort;
  final int? masquePort;

  /// Optional explicit MASQUE QUIC Datagram relay endpoint URL.
  final String? masqueUdpUrl;

  final List<String> capabilities;

  bool get supportsMasqueUdp =>
      masqueUdpUrl != null ||
      (masquePort != null && capabilities.contains('masque_udp'));

  /// Effective MASQUE UDP endpoint URI when advertised either explicitly via
  /// [masqueUdpUrl] or via [masquePort] + `"masque_udp"` capability.
  Uri? get masqueUdpEndpoint {
    final explicit = masqueUdpUrl;
    if (explicit != null) return Uri.tryParse(explicit);
    if (masquePort != null && capabilities.contains('masque_udp')) {
      final base = Uri.tryParse(url);
      if (base != null && base.host.isNotEmpty) {
        return Uri(scheme: 'https', host: base.host, port: masquePort);
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'url': url,
    'region': region,
    'status': status.wireName,
    'weight': weight,
    if (quicPort != null) 'quic_port': quicPort,
    if (masquePort != null) 'masque_port': masquePort,
    if (masqueUdpUrl != null) 'masque_udp_url': masqueUdpUrl,
    if (capabilities.isNotEmpty) 'capabilities': capabilities,
  };
}

/// Unsigned manifest body covered by the Ed25519 signature in `/v1/relays`.
class RelayDirectoryPayload {
  RelayDirectoryPayload({
    required this.version,
    required this.issuedAt,
    required this.expiresAt,
    this.keyId = '',
    required List<RelayEntry> relays,
  }) : relays = List<RelayEntry>.unmodifiable(relays);

  final int version;
  final int issuedAt;
  final int expiresAt;
  final String keyId;
  final List<RelayEntry> relays;

  Map<String, Object?> toJson() => {
    'version': version,
    'issued_at': issuedAt,
    'expires_at': expiresAt,
    if (keyId.isNotEmpty) 'key_id': keyId,
    'relays': [for (final entry in relays) entry.toJson()],
  };
}

/// Encodes [value] as deterministic canonical JSON with recursively sorted
/// object keys matching `write_canonical_json` in `relay/src/directory.rs`.
Uint8List canonicalRelayDirectoryPayloadBytes(RelayDirectoryPayload payload) {
  final buffer = StringBuffer();
  _writeCanonicalJson(payload.toJson(), buffer);
  return Uint8List.fromList(utf8.encode(buffer.toString()));
}

void _writeCanonicalJson(Object? value, StringBuffer out) {
  if (value == null || value is bool || value is num || value is String) {
    out.write(jsonEncode(value));
    return;
  }
  if (value is List) {
    out.write('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) out.write(',');
      _writeCanonicalJson(value[i], out);
    }
    out.write(']');
    return;
  }
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    out.write('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) out.write(',');
      final key = keys[i];
      out.write(jsonEncode(key));
      out.write(':');
      _writeCanonicalJson(value[key], out);
    }
    out.write('}');
    return;
  }
  throw ArgumentError('Unsupported JSON value type: ${value.runtimeType}');
}

Uint8List _relayDirectorySigningMessage(RelayDirectoryPayload payload) {
  final domain = utf8.encode(relayDirectorySigningDomain);
  final canonical = canonicalRelayDirectoryPayloadBytes(payload);
  final out = Uint8List(domain.length + canonical.length);
  out.setRange(0, domain.length, domain);
  out.setRange(domain.length, out.length, canonical);
  return out;
}

/// Signed multi-region relay directory returned by `GET /v1/relays`.
class SignedRelayDirectory {
  const SignedRelayDirectory({required this.payload, required this.signature});

  static const Set<String> _allowedTopLevelKeys = {
    'version',
    'issued_at',
    'expires_at',
    'key_id',
    'relays',
    'signature',
  };

  /// Signs [payload] using an Ed25519 [LinkIdentity] (matching `relay` format).
  factory SignedRelayDirectory.sign(
    RelayDirectoryPayload payload,
    LinkIdentity key,
  ) {
    final signingKey = SigningKey.fromSeed(key.privateKey);
    final msg = _relayDirectorySigningMessage(payload);
    final sig = signingKey.sign(msg).signature;
    return SignedRelayDirectory(
      payload: payload,
      signature: encodeKey(Uint8List.fromList(sig)),
    );
  }

  /// Strictly parses a signed directory manifest rejecting unknown fields at
  /// both top-level and nested relay entries.
  factory SignedRelayDirectory.parseStrict(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (error) {
      throw RelayDirectoryException(
        RelayDirectoryErrorKind.malformed,
        'Invalid relay directory JSON: ${error.message}',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.malformed,
        'Relay directory manifest must be a JSON object',
      );
    }
    for (final key in decoded.keys) {
      if (!_allowedTopLevelKeys.contains(key)) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.malformed,
          'Unknown relay directory field: $key',
        );
      }
    }
    final version = decoded['version'];
    final issuedAt = decoded['issued_at'];
    final expiresAt = decoded['expires_at'];
    if (decoded.containsKey('key_id') && decoded['key_id'] is! String) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.malformed,
        'Relay directory key_id must be a string',
      );
    }
    final keyId = decoded.containsKey('key_id')
        ? decoded['key_id']! as String
        : '';
    final rawRelays = decoded['relays'];
    final signature = decoded['signature'];
    if (version is! int ||
        version < 0 ||
        issuedAt is! int ||
        issuedAt < 0 ||
        expiresAt is! int ||
        expiresAt < 0 ||
        rawRelays is! List ||
        signature is! String) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.malformed,
        'Relay directory missing or mistyped required field',
      );
    }
    final relays = <RelayEntry>[];
    for (final item in rawRelays) {
      if (item is! Map<String, Object?>) {
        throw const RelayDirectoryException(
          RelayDirectoryErrorKind.malformed,
          'Relay entry must be a JSON object',
        );
      }
      relays.add(RelayEntry.fromJsonStrict(item));
    }
    return SignedRelayDirectory(
      payload: RelayDirectoryPayload(
        version: version,
        issuedAt: issuedAt,
        expiresAt: expiresAt,
        keyId: keyId,
        relays: relays,
      ),
      signature: signature,
    );
  }

  /// Strictly parses UTF-8 JSON bytes into a [SignedRelayDirectory].
  factory SignedRelayDirectory.parseStrictBytes(Uint8List bytes) =>
      SignedRelayDirectory.parseStrict(utf8.decode(bytes));

  final RelayDirectoryPayload payload;

  /// Base64url (unpadded) Ed25519 signature over
  /// `baocode/relay-directory/v1\n || canonical_payload_json`.
  final String signature;

  Map<String, Object?> toJson() => {
    ...payload.toJson(),
    'signature': signature,
  };

  String toJsonString() => jsonEncode(toJson());
}

/// Stateful verifier enforcing pinned multi-key Ed25519 signatures, expiry
/// windows, and monotonic `version` anti-rollback.
class RelayDirectoryVerifier {
  RelayDirectoryVerifier({
    required Map<String, Uint8List> publicKeys,
    int minVersion = 0,
    this.clockSkewSeconds = 60,
    this.allowExpired = false,
  }) : _keys = {
         for (final entry in publicKeys.entries)
           entry.key: Uint8List.fromList(entry.value),
       },
       _highestVersion = minVersion {
    for (final entry in _keys.entries) {
      if (entry.key.trim().isEmpty) {
        throw ArgumentError('Directory public key id cannot be empty');
      }
      if (entry.value.length != 32) {
        throw ArgumentError(
          'Ed25519 public key for "${entry.key}" must be 32 bytes',
        );
      }
    }
  }

  /// Builds a verifier from hex-encoded 32-byte Ed25519 public keys keyed by
  /// `key_id`.
  factory RelayDirectoryVerifier.fromHexKeys(
    Map<String, String> hexKeys, {
    int minVersion = 0,
    int clockSkewSeconds = 60,
    bool allowExpired = false,
  }) {
    final decoded = <String, Uint8List>{};
    for (final entry in hexKeys.entries) {
      final key = keyOfDeviceId(entry.value.trim().toLowerCase());
      if (key == null) {
        throw ArgumentError(
          'Invalid hex Ed25519 public key for "${entry.key}"',
        );
      }
      decoded[entry.key] = key;
    }
    return RelayDirectoryVerifier(
      publicKeys: decoded,
      minVersion: minVersion,
      clockSkewSeconds: clockSkewSeconds,
      allowExpired: allowExpired,
    );
  }

  static final RegExp _base64UrlNoPadPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  final Map<String, Uint8List> _keys;
  int _highestVersion;
  final int clockSkewSeconds;
  final bool allowExpired;

  int get highestVersion => _highestVersion;

  /// Advances the anti-rollback floor (e.g. when restoring persisted state).
  void raiseMinimumVersion(int version) {
    if (version > _highestVersion) {
      _highestVersion = version;
    }
  }

  /// Verifies [directory] at Unix timestamp [nowSeconds] without mutating
  /// [highestVersion]. Throws [RelayDirectoryException] on failure.
  void verify(SignedRelayDirectory directory, {required int nowSeconds}) {
    final payload = directory.payload;
    if (payload.expiresAt < payload.issuedAt) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.invalidTimestamps,
        'Directory expires_at precedes issued_at',
      );
    }
    if (payload.issuedAt > nowSeconds + clockSkewSeconds) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.notYetValid,
        'Directory issued_at is in the future',
      );
    }
    if (!allowExpired && nowSeconds > payload.expiresAt + clockSkewSeconds) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.expired,
        'Directory manifest has expired',
      );
    }
    if (payload.version < _highestVersion) {
      throw RelayDirectoryException(
        RelayDirectoryErrorKind.rollback,
        'Directory version ${payload.version} < accepted $_highestVersion',
      );
    }
    for (final entry in payload.relays) {
      if (entry.id.trim().isEmpty) {
        throw const RelayDirectoryException(
          RelayDirectoryErrorKind.invalidEntry,
          'Empty relay id',
        );
      }
      if (entry.url.trim().isEmpty || parseRelayUrl(entry.url) == null) {
        throw RelayDirectoryException(
          RelayDirectoryErrorKind.invalidEntry,
          'Invalid relay url for ${entry.id}',
        );
      }
    }

    final publicKey = _lookupKey(payload.keyId);
    final rawSig = directory.signature;
    if (rawSig.isEmpty ||
        rawSig.contains('=') ||
        rawSig.contains('+') ||
        rawSig.contains('/') ||
        !_base64UrlNoPadPattern.hasMatch(rawSig)) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.badSignature,
        'Signature must be unpadded base64url (URL_SAFE_NO_PAD)',
      );
    }
    final Uint8List sigBytes;
    try {
      sigBytes = decodeKey(rawSig);
    } on FormatException {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.badSignature,
        'Invalid base64url signature encoding',
      );
    }
    if (sigBytes.length != 64) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.badSignature,
        'Signature must be 64 bytes',
      );
    }
    final msg = _relayDirectorySigningMessage(payload);
    final bool valid;
    try {
      final verifier = VerifyKey(publicKey);
      valid = verifier.verify(signature: Signature(sigBytes), message: msg);
    } on Object {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.badSignature,
        'Ed25519 signature verification failed',
      );
    }
    if (!valid) {
      throw const RelayDirectoryException(
        RelayDirectoryErrorKind.badSignature,
        'Ed25519 signature verification failed',
      );
    }
  }

  /// Verifies [directory] and advances [highestVersion] on success.
  void verifyAndAccept(
    SignedRelayDirectory directory, {
    required int nowSeconds,
  }) {
    verify(directory, nowSeconds: nowSeconds);
    if (directory.payload.version > _highestVersion) {
      _highestVersion = directory.payload.version;
    }
  }

  Uint8List _lookupKey(String keyId) {
    final direct = _keys[keyId];
    if (direct != null) return direct;
    if (keyId.isEmpty && _keys.length == 1) {
      return _keys.values.first;
    }
    throw RelayDirectoryException(
      RelayDirectoryErrorKind.unknownKey,
      'Unknown directory signing key_id: $keyId',
    );
  }
}

/// Parsed metadata view of a stateless `bcr1.<payload>.<sig>` Bearer token.
///
/// [toString] always redacts the raw token string so secrets never enter logs.
class RelayAuthToken {
  RelayAuthToken._({
    required this._rawToken,
    required this.version,
    required this.keyId,
    required this.endpointId,
    required this.tier,
    required this.issuedAt,
    required this.expiresAt,
    required this.jti,
    required List<String> regions,
    this.bps,
    this.burst,
  }) : regions = List<String>.unmodifiable(regions);

  /// Parses metadata from a compact `bcr1.<payload>.<sig>` string without
  /// verifying its server-side Ed25519 signature.
  factory RelayAuthToken.parse(String rawToken) {
    if (rawToken.length > relayTokenMaxBytes) {
      throw const FormatException('Relay Bearer token exceeds max length');
    }
    final parts = rawToken.split('.');
    if (parts.length != 3 || parts[0] != relayTokenPrefix) {
      throw const FormatException('Malformed bcr1 relay Bearer token');
    }
    final payloadBytes = decodeKey(parts[1]);
    final decoded = jsonDecode(utf8.decode(payloadBytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('bcr1 token payload must be a JSON object');
    }
    final v = (decoded['v'] as num?)?.toInt() ?? 1;
    final exp = decoded['exp'];
    final tier = decoded['tier'];
    final jti = decoded['jti'];
    final endpointId = decoded['endpoint_id'];
    if (v != 1 ||
        exp is! int ||
        tier is! String ||
        tier.isEmpty ||
        jti is! String ||
        jti.isEmpty ||
        endpointId is! String ||
        endpointId.isEmpty) {
      throw const FormatException('bcr1 token missing required claims');
    }
    final rawRegions = decoded['regions'];
    final regions = rawRegions is List
        ? [
            for (final r in rawRegions)
              if (r is String) r,
          ]
        : const <String>[];
    return RelayAuthToken._(
      rawToken: rawToken,
      version: v,
      keyId: (decoded['kid'] as String?) ?? '',
      endpointId: endpointId,
      tier: tier,
      issuedAt: (decoded['iat'] as num?)?.toInt() ?? 0,
      expiresAt: exp,
      jti: jti,
      regions: regions,
      bps: (decoded['bps'] as num?)?.toInt(),
      burst: (decoded['burst'] as num?)?.toInt(),
    );
  }

  final String _rawToken;
  final int version;
  final String keyId;
  final String endpointId;
  final String tier;
  final int issuedAt;
  final int expiresAt;
  final String jti;
  final List<String> regions;
  final int? bps;
  final int? burst;

  /// Returns the raw `bcr1...` string strictly for attaching to an outgoing
  /// Authorization header. Never log this value.
  String get bearerValue => _rawToken;

  bool isExpiredAt(int nowSeconds) => nowSeconds >= expiresAt;

  bool needsRefreshAt(int nowSeconds, {int refreshSkewSeconds = 60}) =>
      nowSeconds + refreshSkewSeconds >= expiresAt;

  @override
  String toString() =>
      'RelayAuthToken(kid: $keyId, tier: $tier, jti: $jti, '
      'exp: $expiresAt, token: <redacted>)';
}

/// Hook supplied by the host app to fetch a short-lived `bcr1` Bearer token
/// for [relayUrl] / [region]. No secrets are embedded in `bao_link`.
typedef RelayTokenProvider = Future<String?> Function(
  String relayUrl,
  String region,
);

/// Caches and refreshes short-lived `bcr1` Bearer tokens with in-flight
/// deduplication and redacted logging hygiene.
class RelayTokenManager {
  RelayTokenManager({
    required this._provider,
    this.refreshSkewSeconds = 60,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final RelayTokenProvider _provider;
  final int refreshSkewSeconds;
  final DateTime Function() _clock;
  final Map<String, RelayAuthToken> _cache = {};
  final Map<String, Future<RelayAuthToken?>> _inFlight = {};

  Future<RelayAuthToken?> tokenFor(
    String relayUrl, {
    String region = '',
    bool forceRefresh = false,
  }) async {
    final nowSec = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    final key = '$relayUrl|$region';
    if (!forceRefresh) {
      final cached = _cache[key];
      if (cached != null &&
          !cached.needsRefreshAt(
            nowSec,
            refreshSkewSeconds: refreshSkewSeconds,
          )) {
        return cached;
      }
    }
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        final raw = await _provider(relayUrl, region);
        if (raw == null || raw.isEmpty) {
          return null;
        }
        final parsed = RelayAuthToken.parse(raw);
        _cache[key] = parsed;
        return parsed;
      } finally {
        _inFlight.remove(key);
      }
    }();
    _inFlight[key] = future;
    return future;
  }

  void invalidate(String relayUrl, {String region = ''}) {
    _cache.remove('$relayUrl|$region');
  }

  void clear() {
    _cache.clear();
  }
}

/// Persisted snapshot of relay directory state and `last_good_home_relay`.
class RelayDirectoryState {
  const RelayDirectoryState({
    this.lastGoodHomeRelay,
    this.highestVersion = 0,
    this.cachedManifestJson,
    this.cachedAtEpochSeconds,
  });

  factory RelayDirectoryState.fromJson(Map<String, Object?> json) {
    final rawRelay = json['last_good_home_relay'];
    final rawVersion = json['highest_version'];
    final rawManifest = json['cached_manifest_json'];
    final rawCachedAt = json['cached_at_epoch_seconds'];
    if (rawRelay != null && rawRelay is! String) {
      throw const FormatException('last_good_home_relay must be a string');
    }
    if (rawVersion != null && rawVersion is! num) {
      throw const FormatException('highest_version must be a number');
    }
    if (rawManifest != null && rawManifest is! String) {
      throw const FormatException('cached_manifest_json must be a string');
    }
    if (rawCachedAt != null && rawCachedAt is! num) {
      throw const FormatException('cached_at_epoch_seconds must be a number');
    }
    return RelayDirectoryState(
      lastGoodHomeRelay: rawRelay as String?,
      highestVersion: (rawVersion as num?)?.toInt() ?? 0,
      cachedManifestJson: rawManifest as String?,
      cachedAtEpochSeconds: (rawCachedAt as num?)?.toInt(),
    );
  }

  final String? lastGoodHomeRelay;
  final int highestVersion;
  final String? cachedManifestJson;
  final int? cachedAtEpochSeconds;

  Map<String, Object?> toJson() => {
    if (lastGoodHomeRelay != null) 'last_good_home_relay': lastGoodHomeRelay,
    'highest_version': highestVersion,
    if (cachedManifestJson != null) 'cached_manifest_json': cachedManifestJson,
    if (cachedAtEpochSeconds != null)
      'cached_at_epoch_seconds': cachedAtEpochSeconds,
  };
}

/// Persistence interface for `last_good_home_relay` and anti-rollback state.
abstract interface class RelayDirectoryCacheStore {
  Future<RelayDirectoryState?> load();
  Future<void> save(RelayDirectoryState state);
}

/// In-memory [RelayDirectoryCacheStore] for tests and ephemeral clients.
class InMemoryRelayDirectoryCacheStore implements RelayDirectoryCacheStore {
  InMemoryRelayDirectoryCacheStore([this._state]);

  RelayDirectoryState? _state;

  RelayDirectoryState? get current => _state;

  @override
  Future<RelayDirectoryState?> load() async => _state;

  @override
  Future<void> save(RelayDirectoryState state) async {
    _state = state;
  }
}

/// Fetches the raw JSON text of `GET /v1/relays` from [uri].
typedef RelayDirectoryFetcher = Future<String> Function(Uri uri);

/// Measures RTT to a relay's `/ping` endpoint (returns `null` if unreachable).
typedef RelayPingProbe = Future<Duration?> Function(String relayUrl);

/// Client for signed multi-region `/v1/relays` directories featuring:
/// - Multi-Ed25519 signature verification & monotonic anti-rollback
/// - Strict `deny_unknown_fields` parsing & expiry validation
/// - TTL manifest caching & `last_good_home_relay` persistence
/// - Zero-probe cold start straight to the last healthy relay
/// - Bounded background `/ping` probing (at most [maxConcurrentProbes] in
///   flight, defaulting to `3`) with lowest-RTT failover
/// - Optional `masque_udp_url` endpoint discovery & `bcr1` token refresh hook
class RelayDirectoryClient {
  RelayDirectoryClient({
    required this.verifier,
    this.directoryUrl,
    List<String> fallbackRelays = defaultLinkRelays,
    this.fetcher,
    this.probe,
    this.cacheStore,
    RelayTokenProvider? tokenProvider,
    this.ttl = const Duration(minutes: 5),
    this.maxConcurrentProbes = 3,
    int tokenRefreshSkewSeconds = 60,
    DateTime Function()? clock,
  }) : assert(maxConcurrentProbes >= 1),
       fallbackRelays = List<String>.unmodifiable(fallbackRelays),
       _clock = clock ?? DateTime.now,
       _tokenManager = tokenProvider == null
           ? null
           : RelayTokenManager(
               provider: tokenProvider,
               refreshSkewSeconds: tokenRefreshSkewSeconds,
               clock: clock,
             );

  final RelayDirectoryVerifier verifier;
  final Uri? directoryUrl;
  final List<String> fallbackRelays;
  final RelayDirectoryFetcher? fetcher;
  final RelayPingProbe? probe;
  final RelayDirectoryCacheStore? cacheStore;
  final Duration ttl;
  final int maxConcurrentProbes;
  final DateTime Function() _clock;
  final RelayTokenManager? _tokenManager;

  SignedRelayDirectory? _currentDirectory;
  DateTime? _lastFetchedAt;
  String? _lastGoodHomeRelay;
  final Map<String, Duration> _lastRttByUrl = {};
  Future<String?>? _backgroundProbeFuture;
  bool _closed = false;

  /// Whether [close] has been called on this client.
  bool get isClosed => _closed;

  /// Stops dispatching further probes, skips subsequent persistence writes, and
  /// clears in-memory directory/RTT/token caches.
  void close() {
    if (_closed) return;
    _closed = true;
    _currentDirectory = null;
    _lastFetchedAt = null;
    _lastRttByUrl.clear();
    _tokenManager?.clear();
  }

  /// Latest verified signed directory, if loaded.
  SignedRelayDirectory? get currentDirectory => _currentDirectory;

  /// Persisted or currently selected healthy home relay URL.
  String? get lastGoodHomeRelay => _lastGoodHomeRelay;

  /// Measured `/ping` RTTs from the most recent probe cycle.
  Map<String, Duration> get lastRttByUrl =>
      Map<String, Duration>.unmodifiable(_lastRttByUrl);

  /// Active (non-draining, non-retired) relay entries from the verified
  /// directory.
  List<RelayEntry> get activeEntries => [
    for (final entry in _currentDirectory?.payload.relays ?? const [])
      if (entry.status == RelayNodeStatus.active) entry,
  ];

  /// Active relay URLs (falls back to [fallbackRelays] when no verified
  /// directory is loaded yet).
  List<String> get activeRelayUrls {
    final active = [
      for (final entry in activeEntries) parseRelayUrl(entry.url) ?? entry.url,
    ];
    if (active.isNotEmpty) return active;
    return filterActiveRelays(fallbackRelays);
  }

  /// Advertised MASQUE QUIC Datagram endpoints (`relayId -> URI`) from active
  /// relays.
  Map<String, Uri> get masqueUdpEndpoints => {
    for (final entry in activeEntries)
      if (entry.masqueUdpEndpoint != null) entry.id: entry.masqueUdpEndpoint!,
  };

  /// Loads cached directory state and `last_good_home_relay` from [cacheStore]
  /// with zero network probes.
  Future<String?> loadInitialHomeRelay() async {
    if (_closed) return _lastGoodHomeRelay ?? activeRelayUrls.firstOrNull;
    final store = cacheStore;
    if (store != null) {
      RelayDirectoryState? state;
      try {
        state = await store.load();
      } on FormatException {
        state = null;
      } on TypeError {
        state = null;
      } on RelayDirectoryException {
        state = null;
      }
      if (state != null) {
        verifier.raiseMinimumVersion(state.highestVersion);
        if (state.lastGoodHomeRelay != null &&
            parseRelayUrl(state.lastGoodHomeRelay!) != null) {
          _lastGoodHomeRelay = parseRelayUrl(state.lastGoodHomeRelay!);
        }
        final cachedJson = state.cachedManifestJson;
        if (cachedJson != null && cachedJson.isNotEmpty) {
          try {
            final parsed = SignedRelayDirectory.parseStrict(cachedJson);
            verifier.verifyAndAccept(parsed, nowSeconds: _nowSeconds());
            _currentDirectory = parsed;
            if (state.cachedAtEpochSeconds != null) {
              _lastFetchedAt = DateTime.fromMillisecondsSinceEpoch(
                state.cachedAtEpochSeconds! * 1000,
                isUtc: true,
              );
            }
          } on RelayDirectoryException {
            // Keep persisted `lastGoodHomeRelay` and ignore stale/invalid cache.
          } on FormatException {
            // Keep persisted `lastGoodHomeRelay` and ignore malformed cache.
          } on TypeError {
            // Keep persisted `lastGoodHomeRelay` and ignore mistyped cache.
          }
        }
      }
    }
    return _lastGoodHomeRelay ?? activeRelayUrls.firstOrNull;
  }

  /// Zero-probe cold-start selector: returns `last_good_home_relay` (or the
  /// first active/fallback relay) immediately, and optionally schedules a
  /// bounded background probe cycle to switch to a lower-RTT healthy relay.
  Future<String?> selectBestRelay({bool probeInBackground = true}) async {
    final initial =
        _lastGoodHomeRelay ??
        await loadInitialHomeRelay() ??
        activeRelayUrls.firstOrNull;
    if (probeInBackground && probe != null) {
      _scheduleBackgroundProbe();
    }
    return initial;
  }

  void _scheduleBackgroundProbe() {
    if (_backgroundProbeFuture != null) return;
    _backgroundProbeFuture = probeAndSelectBest().whenComplete(() {
      _backgroundProbeFuture = null;
    });
  }

  /// Awaits any in-flight background probe scheduled by [selectBestRelay].
  Future<String?>? get pendingBackgroundProbe => _backgroundProbeFuture;

  /// Refreshes the signed relay directory if its TTL has expired (or when
  /// [force] is `true`). Preserves the last valid snapshot on fetch or
  /// verification failure.
  Future<SignedRelayDirectory?> refresh({bool force = false}) async {
    if (_closed) return null;
    final now = _clock().toUtc();
    if (!force &&
        _currentDirectory != null &&
        _lastFetchedAt != null &&
        now.difference(_lastFetchedAt!) < ttl) {
      return _currentDirectory;
    }
    final fetchFn = fetcher;
    final url = directoryUrl;
    if (fetchFn == null || url == null) {
      return _currentDirectory;
    }
    final raw = await fetchFn(url);
    if (_closed) return null;
    final parsed = SignedRelayDirectory.parseStrict(raw);
    verifier.verifyAndAccept(parsed, nowSeconds: _nowSeconds());
    if (_closed) return null;
    _currentDirectory = parsed;
    _lastFetchedAt = now;

    // If current home relay became draining/retired or disappeared, pick the
    // first active relay immediately.
    final activeUrls = activeRelayUrls;
    if (_lastGoodHomeRelay == null ||
        !activeUrls.contains(_lastGoodHomeRelay)) {
      _lastGoodHomeRelay = activeUrls.firstOrNull;
    }
    await _persist();
    return parsed;
  }

  /// Probes active candidate relays with concurrency strictly bounded to
  /// [maxConcurrentProbes] (default `3`), updates [lastGoodHomeRelay] to the
  /// lowest-RTT healthy relay, and persists it.
  Future<String?> probeAndSelectBest() async {
    if (_closed) return null;
    final probeFn = probe;
    final candidates = activeRelayUrls;
    if (probeFn == null || candidates.isEmpty) {
      return _lastGoodHomeRelay ?? candidates.firstOrNull;
    }
    final results = <String, Duration>{};
    var nextIndex = 0;
    final workers = maxConcurrentProbes < candidates.length
        ? maxConcurrentProbes
        : candidates.length;

    Future<void> worker() async {
      while (!_closed) {
        final idx = nextIndex++;
        if (idx >= candidates.length) return;
        final url = candidates[idx];
        try {
          final rtt = await probeFn(url);
          if (_closed) return;
          if (rtt != null) {
            results[url] = rtt;
          }
        } on Object {
          // Treat probe error as unreachable.
        }
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    if (_closed) return null;
    _lastRttByUrl
      ..clear()
      ..addAll(results);

    final stillActive = activeRelayUrls.toSet();
    if (results.isEmpty) {
      return _lastGoodHomeRelay ?? candidates.firstOrNull;
    }
    String? bestUrl;
    Duration? bestRtt;
    for (final entry in results.entries) {
      if (!stillActive.contains(entry.key)) continue;
      if (bestRtt == null || entry.value < bestRtt) {
        bestUrl = entry.key;
        bestRtt = entry.value;
      }
    }
    if (bestUrl != null) {
      _lastGoodHomeRelay = bestUrl;
      await _persist();
    }
    return bestUrl;
  }

  /// Returns a short-lived `bcr1` Bearer token for [relayUrl] via the injected
  /// [RelayTokenProvider], refreshing automatically when near expiration.
  Future<RelayAuthToken?> getAuthToken(
    String relayUrl, {
    String region = '',
    bool forceRefresh = false,
  }) async {
    final manager = _tokenManager;
    if (manager == null) return null;
    final normalized = parseRelayUrl(relayUrl) ?? relayUrl;
    final resolvedRegion = region.isNotEmpty ? region : _regionOf(normalized);
    return manager.tokenFor(
      normalized,
      region: resolvedRegion,
      forceRefresh: forceRefresh,
    );
  }

  String _regionOf(String relayUrl) {
    for (final entry in _currentDirectory?.payload.relays ?? const []) {
      if ((parseRelayUrl(entry.url) ?? entry.url) == relayUrl) {
        return entry.region;
      }
    }
    return '';
  }

  int _nowSeconds() => _clock().toUtc().millisecondsSinceEpoch ~/ 1000;

  Future<void> _persist() async {
    if (_closed) return;
    final store = cacheStore;
    if (store == null) return;
    await store.save(
      RelayDirectoryState(
        lastGoodHomeRelay: _lastGoodHomeRelay,
        highestVersion: verifier.highestVersion,
        cachedManifestJson: _currentDirectory?.toJsonString(),
        cachedAtEpochSeconds: _lastFetchedAt == null
            ? null
            : _lastFetchedAt!.toUtc().millisecondsSinceEpoch ~/ 1000,
      ),
    );
  }
}
