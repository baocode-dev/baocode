/// Local authoritative [AuthGuard] capability engine and [MeshPolicyStore]
/// (#1130, docs/protocol-v3.md §8.2).
library;

import 'dart:convert';

import 'device_record.dart';

/// Canonical AuthGuard capability scope strings from `docs/protocol-v3.md`.
abstract final class MeshScope {
  static const String sessionRead = 'session.read';
  static const String sessionInteract = 'session.interact';
  static const String filesProject = 'files.project';
  static const String filesHost = 'files.host';
  static const String remoteHost = 'remote.host';
  static const String remoteHostReadonly = 'remote.host.readonly';
  static const String remoteTunnelConnect = 'remote.tunnel.connect';
  static const String remoteLocalTools = 'remote.local_tools';
  static const String remoteSshJump = 'remote.ssh_jump';
  static const String agentCrossInvoke = 'agent.cross_invoke';
  static const String botMesh = 'bot.mesh';
  static const String screenView = 'screen.view';
  static const String screenControl = 'screen.control';
  static const String secretsSync = 'secrets.sync';
  static const String groupAdmin = 'group.admin';

  static const Set<String> all = {
    sessionRead,
    sessionInteract,
    filesProject,
    filesHost,
    remoteHost,
    remoteHostReadonly,
    remoteTunnelConnect,
    remoteLocalTools,
    remoteSshJump,
    agentCrossInvoke,
    botMesh,
    screenView,
    screenControl,
    secretsSync,
    groupAdmin,
  };
}

/// Lifetime of an approved [CapabilityGrant].
enum CapabilityGrantDuration {
  once('once'),
  session('session'),
  permanent('permanent');

  const CapabilityGrantDuration(this.wireName);

  final String wireName;

  static CapabilityGrantDuration? fromWireName(String? value) {
    for (final d in values) {
      if (d.wireName == value) return d;
    }
    return null;
  }
}

/// One persisted per-peer authorization entry in `mesh_policy.json`.
class CapabilityGrant {
  CapabilityGrant({
    required this.scope,
    this.enabled = true,
    this.duration = CapabilityGrantDuration.permanent,
    List<String> allowlist = const [],
    this.maxHops = 0,
    this.maxRole,
    this.grantedAtMs = 0,
    this.expiresAtMs = 0,
  }) : allowlist = List.unmodifiable(allowlist);

  factory CapabilityGrant.fromJson(Map<String, Object?> json) {
    final durWire = json['duration'] as String?;
    final duration = durWire == null
        ? CapabilityGrantDuration.permanent
        : CapabilityGrantDuration.fromWireName(durWire);
    if (duration == null) {
      throw FormatException('Unknown CapabilityGrantDuration: $durWire');
    }
    final rawList = json['allowlist'];
    return CapabilityGrant(
      scope: json['scope'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? true,
      duration: duration,
      allowlist: rawList is List
          ? [
              for (final item in rawList)
                if (item is String) item,
            ]
          : const [],
      maxHops: (json['max_hops'] as num?)?.toInt() ?? 0,
      maxRole: json['max_role'] as String?,
      grantedAtMs: (json['granted_at_ms'] as num?)?.toInt() ?? 0,
      expiresAtMs: (json['expires_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final String scope;
  final bool enabled;
  final CapabilityGrantDuration duration;
  final List<String> allowlist;

  /// Transitive hop ceiling: `0` forbids forwarding (default), `1` enables
  /// strict single-hop for `remote.ssh_jump`, and any value `> 1` is invalid.
  final int maxHops;

  final String? maxRole;
  final int grantedAtMs;

  /// Expiration UTC epoch ms (`0` means no wall-clock expiration).
  final int expiresAtMs;

  bool isExpiredAt(int nowMs) => expiresAtMs > 0 && nowMs >= expiresAtMs;

  Map<String, Object?> toJson() => {
    'scope': scope,
    'enabled': enabled,
    'duration': duration.wireName,
    if (allowlist.isNotEmpty) 'allowlist': allowlist,
    if (maxHops != 0) 'max_hops': maxHops,
    if (maxRole != null) 'max_role': maxRole,
    'granted_at_ms': grantedAtMs,
    if (expiresAtMs > 0) 'expires_at_ms': expiresAtMs,
  };
}

/// Authoritative policy summary for a single peer device.
class CapabilityPolicy {
  CapabilityPolicy({
    required String peerDeviceId,
    required this.policyRevision,
    Map<String, CapabilityGrant> grants = const {},
    this.revoked = false,
  }) : peerDeviceId = normalizeDeviceId(peerDeviceId),
       grants = Map.unmodifiable(grants);

  factory CapabilityPolicy.fromJson(Map<String, Object?> json) {
    final peerId = json['peer_device_id'] as String? ?? '';
    final rev = (json['policy_revision'] as num?)?.toInt() ?? 0;
    final revoked = json['revoked'] as bool? ?? false;
    final grantsMap = <String, CapabilityGrant>{};
    final rawGrants = json['grants'];
    if (rawGrants is List) {
      for (final item in rawGrants) {
        if (item is Map<String, Object?>) {
          final grant = CapabilityGrant.fromJson(item);
          grantsMap[grant.scope] = grant;
        }
      }
    }
    return CapabilityPolicy(
      peerDeviceId: peerId,
      policyRevision: rev,
      grants: grantsMap,
      revoked: revoked,
    );
  }

  final String peerDeviceId;
  final int policyRevision;
  final Map<String, CapabilityGrant> grants;
  final bool revoked;

  Map<String, Object?> toJson({bool permanentOnly = false}) => {
    'peer_device_id': peerDeviceId,
    'policy_revision': policyRevision,
    if (revoked) 'revoked': true,
    'grants': [
      for (final grant in grants.values)
        if (!permanentOnly ||
            (grant.duration == CapabilityGrantDuration.permanent &&
                grant.expiresAtMs == 0))
          grant.toJson(),
    ],
  };
}

/// Event emitted synchronously whenever a peer's policy changes or is revoked.
class PolicyChangedEvent {
  PolicyChangedEvent({
    required this.peerDeviceId,
    required this.policyRevision,
    List<String> grantedCapabilities = const [],
    List<String> revokedCapabilities = const [],
    this.peerRevoked = false,
    this.reason,
  }) : grantedCapabilities = List.unmodifiable(grantedCapabilities),
       revokedCapabilities = List.unmodifiable(revokedCapabilities);

  final String peerDeviceId;
  final int policyRevision;
  final List<String> grantedCapabilities;
  final List<String> revokedCapabilities;
  final bool peerRevoked;
  final String? reason;
}

/// Listener invoked immediately when capabilities or a peer are revoked so
/// hosts can tear down bound streams (screen, PTY, tunnels, cross-agents).
typedef MeshRevocationListener = void Function(PolicyChangedEvent event);

/// Authoritative in-memory store with `mesh_policy.json` serialization and
/// monotonic `policyRevision`.
class MeshPolicyStore {
  MeshPolicyStore({int initialRevision = 0}) : _revision = initialRevision;

  factory MeshPolicyStore.fromJson(Map<String, Object?> json) {
    final schemaVersion = (json['schema_version'] as num?)?.toInt() ?? 1;
    if (schemaVersion != 1) {
      throw FormatException('Unsupported mesh_policy schema: $schemaVersion');
    }
    final store = MeshPolicyStore(
      initialRevision: (json['policy_revision'] as num?)?.toInt() ?? 0,
    );
    final rawPeers = json['peers'];
    if (rawPeers is Map<String, Object?>) {
      for (final entry in rawPeers.entries) {
        if (entry.value is Map<String, Object?>) {
          final policy = CapabilityPolicy.fromJson(
            entry.value! as Map<String, Object?>,
          );
          store._policies[policy.peerDeviceId] = _MutablePeerPolicy(
            policyRevision: policy.policyRevision,
            revoked: policy.revoked,
            grants: Map<String, CapabilityGrant>.of(policy.grants),
          );
        }
      }
    }
    return store;
  }

  factory MeshPolicyStore.decodeJson(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('mesh_policy.json root must be an object');
    }
    return MeshPolicyStore.fromJson(decoded);
  }

  int _revision;
  final Map<String, _MutablePeerPolicy> _policies = {};
  final List<MeshRevocationListener> _revocationListeners = [];
  final List<MeshRevocationListener> _changeListeners = [];

  int get policyRevision => _revision;

  /// Registers a listener invoked synchronously on every [revoke].
  /// Returns an unsubscribe callback.
  void Function() addRevocationListener(MeshRevocationListener listener) {
    _revocationListeners.add(listener);
    return () => _revocationListeners.remove(listener);
  }

  /// Registers a listener invoked on grants and revocations.
  void Function() addChangeListener(MeshRevocationListener listener) {
    _changeListeners.add(listener);
    return () => _changeListeners.remove(listener);
  }

  CapabilityPolicy? policyFor(String peerId) {
    final id = peerId.toLowerCase();
    final mutable = _policies[id];
    if (mutable == null) return null;
    return CapabilityPolicy(
      peerDeviceId: id,
      policyRevision: mutable.policyRevision,
      grants: mutable.grants,
      revoked: mutable.revoked,
    );
  }

  /// Grants or updates [grant] for [peerId], incrementing [policyRevision].
  ///
  /// Rejects invalid `maxHops > 1` or non-zero `maxHops` on non-SSH-jump scopes.
  int grant(String peerId, CapabilityGrant grant) {
    final id = normalizeDeviceId(peerId);
    if (grant.maxHops < 0 || grant.maxHops > 1) {
      throw ArgumentError.value(
        grant.maxHops,
        'grant.maxHops',
        'must be 0 or 1',
      );
    }
    if (grant.maxHops == 1 && grant.scope != MeshScope.remoteSshJump) {
      throw ArgumentError.value(
        grant.maxHops,
        'grant.maxHops',
        'only remote.ssh_jump may set maxHops = 1',
      );
    }
    final nextRev = ++_revision;
    final entry = _policies.putIfAbsent(
      id,
      () => _MutablePeerPolicy(policyRevision: nextRev),
    );
    entry
      ..revoked = false
      ..policyRevision = nextRev
      ..grants[grant.scope] = grant;
    final event = PolicyChangedEvent(
      peerDeviceId: id,
      policyRevision: nextRev,
      grantedCapabilities: [grant.scope],
    );
    for (final listener in List.of(_changeListeners)) {
      listener(event);
    }
    return nextRev;
  }

  /// Consumes a `once` grant after successful authorization.
  void _consumeOnceGrant(String peerId, String scope) {
    final id = peerId.toLowerCase();
    final entry = _policies[id];
    if (entry == null) return;
    final current = entry.grants[scope];
    if (current != null && current.duration == CapabilityGrantDuration.once) {
      entry.grants.remove(scope);
      entry.policyRevision = ++_revision;
    }
  }

  /// Clears all `session`-scoped grants for [peerId] when a session ends.
  void endSession(String peerId) {
    final id = peerId.toLowerCase();
    final entry = _policies[id];
    if (entry == null) return;
    final removed = <String>[];
    entry.grants.removeWhere((scope, grant) {
      if (grant.duration == CapabilityGrantDuration.session) {
        removed.add(scope);
        return true;
      }
      return false;
    });
    if (removed.isEmpty) return;
    final nextRev = ++_revision;
    entry.policyRevision = nextRev;
    final event = PolicyChangedEvent(
      peerDeviceId: id,
      policyRevision: nextRev,
      revokedCapabilities: removed,
      reason: 'session_ended',
    );
    for (final listener in List.of(_revocationListeners)) {
      listener(event);
    }
    for (final listener in List.of(_changeListeners)) {
      listener(event);
    }
  }

  /// Revokes either a single [scope] or the entire peer (`scope == null`),
  /// increments [policyRevision], and synchronously notifies all registered
  /// revocation listeners.
  PolicyChangedEvent revoke(String peerId, {String? scope, String? reason}) {
    final id = normalizeDeviceId(peerId);
    final nextRev = ++_revision;
    final entry = _policies.putIfAbsent(
      id,
      () => _MutablePeerPolicy(policyRevision: nextRev),
    );
    entry.policyRevision = nextRev;

    final List<String> revokedScopes;
    final bool peerRevoked;
    if (scope == null) {
      revokedScopes = entry.grants.keys.toList()..sort();
      entry.grants.clear();
      entry.revoked = true;
      peerRevoked = true;
    } else {
      entry.grants.remove(scope);
      revokedScopes = [scope];
      peerRevoked = false;
    }

    final event = PolicyChangedEvent(
      peerDeviceId: id,
      policyRevision: nextRev,
      revokedCapabilities: revokedScopes,
      peerRevoked: peerRevoked,
      reason: reason,
    );
    for (final listener in List.of(_revocationListeners)) {
      listener(event);
    }
    for (final listener in List.of(_changeListeners)) {
      listener(event);
    }
    return event;
  }

  /// Serializes to the `mesh_policy.json` schema.
  ///
  /// When [permanentOnly] is `true` (recommended for disk persistence), `once`
  /// and `session` grants are excluded.
  Map<String, Object?> toJson({bool permanentOnly = false}) => {
    'schema_version': 1,
    'policy_revision': _revision,
    'peers': {
      for (final entry in _policies.entries)
        entry.key: CapabilityPolicy(
          peerDeviceId: entry.key,
          policyRevision: entry.value.policyRevision,
          grants: entry.value.grants,
          revoked: entry.value.revoked,
        ).toJson(permanentOnly: permanentOnly),
    },
  };

  String encodeJson({bool permanentOnly = false}) =>
      jsonEncode(toJson(permanentOnly: permanentOnly));
}

class _MutablePeerPolicy {
  _MutablePeerPolicy({
    required this.policyRevision,
    this.revoked = false,
    Map<String, CapabilityGrant>? grants,
  }) : grants = grants ?? {};

  int policyRevision;
  bool revoked;
  final Map<String, CapabilityGrant> grants;
}

/// Sealed outcome of [AuthGuard.authorize].
sealed class AuthDecision {
  const AuthDecision();
}

/// Authorization succeeded. For `remote.tunnel.connect`, [validatedIps] holds
/// the concrete IP addresses that MUST be dialed directly (preventing DNS
/// rebinding).
final class AuthAllowed extends AuthDecision {
  const AuthAllowed({
    required this.scope,
    required this.grant,
    this.validatedIps = const [],
  });

  final String scope;
  final CapabilityGrant grant;
  final List<String> validatedIps;
}

/// Structured denial matching `ERROR_CODE_PERMISSION_REQUIRED`.
final class PermissionRequired extends AuthDecision {
  const PermissionRequired({
    required this.scope,
    this.detail,
    required this.canPrompt,
    required this.reason,
    this.errorCode = 'ERROR_CODE_PERMISSION_REQUIRED',
  });

  final String scope;
  final Object? detail;
  final bool canPrompt;
  final String reason;
  final String errorCode;

  Map<String, Object?> toJson() => {
    'error_code': errorCode,
    'scope': scope,
    if (detail != null) 'detail': detail.toString(),
    'can_prompt': canPrompt,
    'reason': reason,
  };
}

/// Structured request target for `remote.tunnel.connect` with resolved IPs to
/// defeat DNS rebinding.
class TunnelTarget {
  TunnelTarget({
    required this.host,
    required this.port,
    List<String> resolvedIps = const [],
  }) : resolvedIps = List.unmodifiable(resolvedIps);

  final String host;
  final int port;

  /// Concrete IP address(es) resolved once immediately before policy check and
  /// dialed directly (never re-resolved on connect).
  final List<String> resolvedIps;

  String get hostPort => host.contains(':') ? '[$host]:$port' : '$host:$port';

  @override
  String toString() => hostPort;
}

/// Structured request target for single-hop `remote.ssh_jump`.
class SshJumpTarget {
  const SshJumpTarget({required this.hostAlias, this.isBaoCodePeer = false});

  final String hostAlias;

  /// Must be `false`: `remote.ssh_jump` structurally refuses chaining onto
  /// another BaoCode peer.
  final bool isBaoCodePeer;

  @override
  String toString() => hostAlias;
}

/// Parsed IPv4 or IPv6 address (with IPv4-mapped IPv6 detection) for SSRF and
/// loopback enforcement without platform-specific socket APIs.
class ParsedIp {
  const ParsedIp._({required this.bytes, required this.isIpv4});

  final List<int> bytes;
  final bool isIpv4;

  static ParsedIp? tryParse(String raw) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty) return null;
    // Try strict IPv4 first — NEVER strip `%` before distinguishing IPv4/IPv6
    // (rejects ambiguous strings like `127.0.0.1%evil`).
    final v4 = _parseIpv4(trimmed);
    if (v4 != null) return ParsedIp._(bytes: v4, isIpv4: true);

    if (!trimmed.contains(':')) return null;
    // For IPv6 only, permit an optional safe ASCII zone ID (e.g. fe80::1%en0).
    final zoneIdx = trimmed.indexOf('%');
    final String addr;
    if (zoneIdx >= 0) {
      final zone = trimmed.substring(zoneIdx + 1);
      if (zone.isEmpty ||
          zone.contains('%') ||
          !RegExp(r'^[a-z0-9._-]+$').hasMatch(zone)) {
        return null;
      }
      addr = trimmed.substring(0, zoneIdx);
    } else {
      addr = trimmed;
    }
    final v6 = _parseIpv6(addr);
    if (v6 != null) return ParsedIp._(bytes: v6, isIpv4: false);
    return null;
  }

  /// Compares underlying address bytes (treats `::ffff:a.b.c.d` as equal to
  /// `a.b.c.d`).
  bool sameAddress(ParsedIp other) {
    final a = ipv4OrMapped;
    final b = other.ipv4OrMapped;
    if (a != null && b != null) {
      for (var i = 0; i < 4; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }
    if (isIpv4 != other.isIpv4) return false;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != other.bytes[i]) return false;
    }
    return true;
  }

  /// Returns the canonical normalized IP string (standard dotted-quad for
  /// IPv4, RFC 5952 compressed lowercase hex for IPv6, `::ffff:a.b.c.d` for
  /// IPv4-mapped IPv6).
  String toCanonicalString() {
    if (isIpv4) {
      return '${bytes[0]}.${bytes[1]}.${bytes[2]}.${bytes[3]}';
    }
    final mapped = ipv4OrMapped;
    if (mapped != null) {
      return '::ffff:${mapped[0]}.${mapped[1]}.${mapped[2]}.${mapped[3]}';
    }
    final groups = List<int>.generate(
      8,
      (i) => (bytes[i * 2] << 8) | bytes[i * 2 + 1],
    );
    // Find longest run of >= 2 zero groups for RFC 5952 `::` compression.
    var bestStart = -1;
    var bestLen = 0;
    var curStart = -1;
    var curLen = 0;
    for (var i = 0; i < 8; i++) {
      if (groups[i] == 0) {
        if (curStart < 0) {
          curStart = i;
          curLen = 1;
        } else {
          curLen++;
        }
        if (curLen > bestLen) {
          bestStart = curStart;
          bestLen = curLen;
        }
      } else {
        curStart = -1;
        curLen = 0;
      }
    }
    if (bestLen < 2) {
      return groups.map((g) => g.toRadixString(16)).join(':');
    }
    final left = groups
        .sublist(0, bestStart)
        .map((g) => g.toRadixString(16))
        .join(':');
    final right = groups
        .sublist(bestStart + bestLen)
        .map((g) => g.toRadixString(16))
        .join(':');
    return '$left::$right';
  }

  /// Extracts embedded IPv4 bytes if this is an IPv4-mapped IPv6 address
  /// (`::ffff:a.b.c.d`).
  List<int>? get ipv4OrMapped {
    if (isIpv4) return bytes;
    var isMapped = true;
    for (var i = 0; i < 10; i++) {
      if (bytes[i] != 0) {
        isMapped = false;
        break;
      }
    }
    if (isMapped && bytes[10] == 0xff && bytes[11] == 0xff) {
      return bytes.sublist(12, 16);
    }
    return null;
  }

  bool get isLoopback {
    final v4 = ipv4OrMapped;
    if (v4 != null) return v4[0] == 127;
    for (var i = 0; i < 15; i++) {
      if (bytes[i] != 0) return false;
    }
    return bytes[15] == 1;
  }

  bool get isUnspecified {
    final v4 = ipv4OrMapped;
    if (v4 != null) return v4[0] == 0;
    return bytes.every((b) => b == 0);
  }

  /// Returns `true` for cloud instance metadata endpoints and link-local
  /// ranges (`169.254.0.0/16`, `100.100.100.200`, `fe80::/10`, `fd00:ec2::254`,
  /// and IPv4-mapped variants).
  bool get isMetadataOrLinkLocal {
    final v4 = ipv4OrMapped;
    if (v4 != null) {
      // RFC 3927 link-local (includes AWS/GCP/Azure IMDS 169.254.169.254)
      if (v4[0] == 169 && v4[1] == 254) return true;
      // Alibaba Cloud metadata endpoint
      if (v4[0] == 100 && v4[1] == 100 && v4[2] == 100 && v4[3] == 200) {
        return true;
      }
      return false;
    }
    // fe80::/10 link-local
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
    // AWS IPv6 IMDS fd00:ec2::254
    const awsImdsV6 = [
      0xfd,
      0x00,
      0x0e,
      0xc2,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0x02,
      0x54,
    ];
    var match = true;
    for (var i = 0; i < 16; i++) {
      if (bytes[i] != awsImdsV6[i]) {
        match = false;
        break;
      }
    }
    return match;
  }

  static List<int>? _parseIpv4(String s) {
    final parts = s.split('.');
    if (parts.length != 4) return null;
    final out = <int>[];
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return null;
      // Reject non-ASCII digits, '+'/'-' signs, and octal-style leading zeros
      // (e.g. `0177.0.0.1`, `0251.0376.0251.0376`).
      if (part.length > 1 && part.codeUnitAt(0) == 0x30) return null;
      for (var i = 0; i < part.length; i++) {
        final c = part.codeUnitAt(i);
        if (c < 0x30 || c > 0x39) return null;
      }
      final value = int.parse(part, radix: 10);
      if (value < 0 || value > 255) return null;
      out.add(value);
    }
    return out;
  }

  static List<int>? _parseIpv6(String s) {
    if (!s.contains(':')) return null;
    var input = s;
    List<int>? tailV4;
    final lastColon = input.lastIndexOf(':');
    if (lastColon >= 0 && input.substring(lastColon + 1).contains('.')) {
      tailV4 = _parseIpv4(input.substring(lastColon + 1));
      if (tailV4 == null) return null;
      input = '${input.substring(0, lastColon + 1)}0:0';
    }

    final halves = input.split('::');
    if (halves.length > 2) return null;

    final left = halves[0].isEmpty ? const <String>[] : halves[0].split(':');
    final right = halves.length == 2 && halves[1].isNotEmpty
        ? halves[1].split(':')
        : const <String>[];

    final missing = 8 - (left.length + right.length);
    if (halves.length == 1 && missing != 0) return null;
    if (halves.length == 2 && missing < 1) return null;

    final groups = <String>[
      ...left,
      if (halves.length == 2) ...List<String>.filled(missing, '0'),
      ...right,
    ];
    if (groups.length != 8) return null;

    final out = <int>[];
    for (final g in groups) {
      if (g.isEmpty || g.length > 4) return null;
      // Strictly validate ASCII hex digits (reject '+', '-', whitespace).
      for (var i = 0; i < g.length; i++) {
        final c = g.codeUnitAt(i);
        final isDigit = c >= 0x30 && c <= 0x39;
        final isHex = c >= 0x61 && c <= 0x66;
        if (!isDigit && !isHex) return null;
      }
      final value = int.parse(g, radix: 16);
      out.add((value >>> 8) & 0xff);
      out.add(value & 0xff);
    }
    if (tailV4 != null) {
      out.setRange(12, 16, tailV4);
    }
    return out;
  }
}

/// Authoritative local permission guard enforcing Mesh capability policies,
/// DNS-rebinding-safe SSRF scoping, and structural single-hop SSH jumps.
class AuthGuard {
  AuthGuard({
    required this.store,
    this.globalScreenViewEnabled = true,
    this.globalScreenControlEnabled = false,
  });

  final MeshPolicyStore store;
  bool globalScreenViewEnabled;
  bool globalScreenControlEnabled;

  /// Evaluates whether [peerId] may exercise [scope] with optional [detail].
  ///
  /// On denial, returns a structured [PermissionRequired] suitable for
  /// `ERROR_CODE_PERMISSION_REQUIRED` responses and escalation prompts.
  AuthDecision authorize(
    String peerId,
    String scope, {
    Object? detail,
    int? nowMs,
  }) {
    final normalizedPeer = peerId.toLowerCase();
    final policy = store.policyFor(normalizedPeer);

    if (policy != null && policy.revoked) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: false,
        reason: 'peer_revoked',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }

    // Screen scopes require BOTH the global host toggle AND a per-peer grant.
    if (scope == MeshScope.screenView && !globalScreenViewEnabled) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: false,
        reason: 'screen_view_globally_disabled',
      );
    }
    if (scope == MeshScope.screenControl && !globalScreenControlEnabled) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: false,
        reason: 'screen_control_globally_disabled',
      );
    }

    final grant = policy?.grants[scope];
    if (grant == null || !grant.enabled) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: true,
        reason: 'grant_missing',
      );
    }

    if (grant.maxHops < 0 || grant.maxHops > 1) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: false,
        reason: 'invalid_max_hops',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }

    if (nowMs != null && grant.isExpiredAt(nowMs)) {
      return PermissionRequired(
        scope: scope,
        detail: detail,
        canPrompt: true,
        reason: 'grant_expired',
      );
    }

    // Scope-specific mandatory security invariants.
    if (scope == MeshScope.remoteTunnelConnect) {
      final result = _checkTunnelConnect(grant, detail);
      if (result is PermissionRequired) return result;
      store._consumeOnceGrant(normalizedPeer, scope);
      return result;
    }

    if (scope == MeshScope.remoteSshJump) {
      final result = _checkSshJump(grant, detail);
      if (result is PermissionRequired) return result;
      store._consumeOnceGrant(normalizedPeer, scope);
      return result;
    }

    if (scope == MeshScope.filesProject && grant.allowlist.isNotEmpty) {
      if (detail is! String || detail.isEmpty) {
        return PermissionRequired(
          scope: scope,
          detail: detail,
          canPrompt: false,
          reason: 'project_detail_required',
          errorCode: 'ERROR_CODE_POLICY_DENIED',
        );
      }
      if (!grant.allowlist.contains(detail)) {
        return PermissionRequired(
          scope: scope,
          detail: detail,
          canPrompt: true,
          reason: 'project_not_allowlisted',
        );
      }
    }

    store._consumeOnceGrant(normalizedPeer, scope);
    return AuthAllowed(scope: scope, grant: grant);
  }

  AuthDecision _checkTunnelConnect(CapabilityGrant grant, Object? detail) {
    final target = switch (detail) {
      final TunnelTarget t => t,
      _ => null,
    };
    if (target == null) {
      return PermissionRequired(
        scope: MeshScope.remoteTunnelConnect,
        detail: detail,
        canPrompt: false,
        reason: 'tunnel_target_with_resolved_ips_required',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    if (target.port <= 0 || target.port > 65535) {
      return PermissionRequired(
        scope: MeshScope.remoteTunnelConnect,
        detail: target,
        canPrompt: false,
        reason: 'invalid_port',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }

    // Enforce anti-DNS-rebinding: caller must supply concrete resolved IP(s),
    // or host itself must be an IP literal.
    final hostParsedIp = ParsedIp.tryParse(target.host);
    final concreteIps = target.resolvedIps.isNotEmpty
        ? target.resolvedIps
        : (hostParsedIp != null ? [target.host] : const []);
    if (concreteIps.isEmpty) {
      return PermissionRequired(
        scope: MeshScope.remoteTunnelConnect,
        detail: target,
        canPrompt: false,
        reason: 'resolved_ip_required',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }

    final validated = <String>[];
    for (final rawIp in concreteIps) {
      final parsed = ParsedIp.tryParse(rawIp);
      if (parsed == null) {
        return PermissionRequired(
          scope: MeshScope.remoteTunnelConnect,
          detail: target,
          canPrompt: false,
          reason: 'invalid_resolved_ip:$rawIp',
          errorCode: 'ERROR_CODE_POLICY_DENIED',
        );
      }
      // If host is an IP literal, resolved IP must match it verbatim to block
      // spoofing (e.g. host: '127.0.0.1', resolvedIps: ['10.0.0.5']).
      if (hostParsedIp != null && !hostParsedIp.sameAddress(parsed)) {
        return PermissionRequired(
          scope: MeshScope.remoteTunnelConnect,
          detail: target,
          canPrompt: false,
          reason: 'host_ip_mismatch:$rawIp',
          errorCode: 'ERROR_CODE_POLICY_DENIED',
        );
      }
      final canonicalIp = parsed.toCanonicalString();
      if (parsed.isUnspecified) {
        return PermissionRequired(
          scope: MeshScope.remoteTunnelConnect,
          detail: target,
          canPrompt: false,
          reason: 'unspecified_ip_blocked:$canonicalIp',
          errorCode: 'ERROR_CODE_POLICY_DENIED',
        );
      }
      if (parsed.isMetadataOrLinkLocal) {
        return PermissionRequired(
          scope: MeshScope.remoteTunnelConnect,
          detail: target,
          canPrompt: false,
          reason: 'metadata_or_link_local_blocked:$canonicalIp',
          errorCode: 'ERROR_CODE_POLICY_DENIED',
        );
      }

      if (!parsed.isLoopback) {
        final allowed = _matchesTunnelAllowlist(
          grant.allowlist,
          target,
          parsed,
          hostParsedIp,
        );
        if (!allowed) {
          return PermissionRequired(
            scope: MeshScope.remoteTunnelConnect,
            detail: target,
            canPrompt: true,
            reason: 'non_loopback_target_not_allowlisted:$canonicalIp',
          );
        }
      } else if (grant.allowlist.isNotEmpty) {
        // If an explicit allowlist exists, honor it for loopback targets too.
        final allowed = _matchesTunnelAllowlist(
          grant.allowlist,
          target,
          parsed,
          hostParsedIp,
        );
        if (!allowed) {
          return PermissionRequired(
            scope: MeshScope.remoteTunnelConnect,
            detail: target,
            canPrompt: true,
            reason: 'loopback_target_not_allowlisted:$canonicalIp',
          );
        }
      }

      validated.add(canonicalIp);
    }

    return AuthAllowed(
      scope: MeshScope.remoteTunnelConnect,
      grant: grant,
      validatedIps: List.unmodifiable(validated),
    );
  }

  /// Splits an allowlist entry into `(hostOrIp, optionalPort)` if valid.
  (String, int?) _splitHostPort(String entry) {
    if (entry.startsWith('[')) {
      final close = entry.indexOf(']');
      if (close < 0) return (entry, null);
      final ip = entry.substring(1, close);
      if (close + 1 < entry.length && entry[close + 1] == ':') {
        final port = int.tryParse(entry.substring(close + 2));
        return (ip, port);
      }
      return (ip, null);
    }
    final firstColon = entry.indexOf(':');
    final lastColon = entry.lastIndexOf(':');
    if (firstColon >= 0 && firstColon == lastColon) {
      final port = int.tryParse(entry.substring(lastColon + 1));
      if (port != null) {
        return (entry.substring(0, lastColon), port);
      }
    }
    return (entry, null);
  }

  bool _matchesTunnelAllowlist(
    List<String> allowlist,
    TunnelTarget target,
    ParsedIp resolvedIp,
    ParsedIp? hostParsedIp,
  ) {
    if (allowlist.isEmpty) return false;
    final hostLower = target.host.trim().toLowerCase();

    for (final rawEntry in allowlist) {
      final entry = rawEntry.trim().toLowerCase();
      if (entry.isEmpty) continue;
      final (entryHost, entryPort) = _splitHostPort(entry);
      if (entryPort != null && entryPort != target.port) continue;

      final entryIp = ParsedIp.tryParse(entryHost);
      if (entryIp != null) {
        // IP-shaped allowlist entries match ONLY the concrete resolved IP.
        if (entryIp.sameAddress(resolvedIp)) return true;
      } else if (hostParsedIp == null && entryHost == hostLower) {
        // Hostname allowlist entries match only hostname targets.
        return true;
      }
    }
    return false;
  }

  AuthDecision _checkSshJump(CapabilityGrant grant, Object? detail) {
    // Structural single-hop enforcement: default maxHops == 0 denies jumps.
    if (grant.maxHops == 0) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: detail,
        canPrompt: true,
        reason: 'ssh_jump_disabled_max_hops_0',
      );
    }
    if (grant.maxHops != 1) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: detail,
        canPrompt: false,
        reason: 'ssh_jump_invalid_max_hops',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    final target = switch (detail) {
      final SshJumpTarget t => t,
      final String alias => SshJumpTarget(hostAlias: alias),
      _ => null,
    };
    if (target == null || target.hostAlias.trim().isEmpty) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: detail,
        canPrompt: false,
        reason: 'ssh_jump_target_required',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    final alias = target.hostAlias;
    // Block SSH option injection (`-o...`), ProxyJump comma chaining (`a,b`),
    // whitespace, and ASCII control characters before allowlist matching.
    if (alias.startsWith('-') ||
        alias.contains(',') ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(alias)) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: target,
        canPrompt: false,
        reason: 'ssh_jump_invalid_alias_characters',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    if (target.isBaoCodePeer ||
        isValidDeviceId(alias.toLowerCase()) ||
        alias.toLowerCase().startsWith('baocode://')) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: target,
        canPrompt: false,
        reason: 'ssh_jump_chaining_to_baocode_peer_forbidden',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    if (!grant.allowlist.contains(alias)) {
      return PermissionRequired(
        scope: MeshScope.remoteSshJump,
        detail: target,
        canPrompt: true,
        reason: 'ssh_jump_host_not_allowlisted',
      );
    }
    return AuthAllowed(scope: MeshScope.remoteSshJump, grant: grant);
  }
}
