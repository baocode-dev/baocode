/// Symmetric Mesh device identity record and deterministic dual-dial glare
/// tie-breaking helpers (#1130, docs/protocol-v3.md section 8).
library;

/// Hardware/client role of a peer in a decentralized Mesh group.
enum DeviceRole {
  desktop('desktop'),
  mobile('mobile'),
  headlessDaemon('headless_daemon');

  const DeviceRole(this.wireName);

  final String wireName;

  static DeviceRole? fromWireName(String? value) {
    for (final role in values) {
      if (role.wireName == value) return role;
    }
    return null;
  }
}

/// Runtime reachability state reported by a Mesh peer.
enum DeviceRunState {
  onlineInteractive('online_interactive'),
  onlineHeadless('online_headless'),
  sleeping('sleeping'),
  offline('offline');

  const DeviceRunState(this.wireName);

  final String wireName;

  static DeviceRunState? fromWireName(String? value) {
    for (final state in values) {
      if (state.wireName == value) return state;
    }
    return null;
  }
}

/// Governance privilege inside a decentralized Mesh group roster.
///
/// Headless daemons default to [member] and must not approve new members or
/// revoke administrators.
enum GovernanceRole {
  admin('admin'),
  member('member');

  const GovernanceRole(this.wireName);

  final String wireName;

  static GovernanceRole? fromWireName(String? value) {
    for (final role in values) {
      if (role.wireName == value) return role;
    }
    return null;
  }
}

/// Returns the default governance role for a device joining a Mesh group.
GovernanceRole defaultGovernanceForRole(DeviceRole role) => switch (role) {
  DeviceRole.headlessDaemon => GovernanceRole.member,
  DeviceRole.desktop || DeviceRole.mobile => GovernanceRole.member,
};

/// Returns `true` if [deviceId] is a canonical 64-character lowercase hex
/// Ed25519 EndpointId.
bool isValidDeviceId(String deviceId) {
  if (deviceId.length != 64) return false;
  for (var i = 0; i < 64; i++) {
    final c = deviceId.codeUnitAt(i);
    final isDigit = c >= 0x30 && c <= 0x39;
    final isLowerHex = c >= 0x61 && c <= 0x66;
    if (!isDigit && !isLowerHex) return false;
  }
  return true;
}

/// Validates and normalizes [deviceId] to lowercase 64-character hex.
///
/// Throws [FormatException] if [deviceId] is not a valid 32-byte hex key.
String normalizeDeviceId(String deviceId) {
  final lower = deviceId.trim().toLowerCase();
  if (!isValidDeviceId(lower)) {
    throw FormatException('Invalid device ID (expected 64 hex chars)', lower);
  }
  return lower;
}

/// Outcome of deterministic dual-dial glare resolution between two peers.
enum GlareDecision {
  /// The local outbound connection is the canonical control connection.
  keepOutbound,

  /// The remote-initiated inbound connection wins; close the local outbound
  /// connection cleanly (`SYNC_HELLO_STATUS_GLARE_CLOSED`).
  closeOutbound,
}

/// Deterministic dual-dial glare tie-breaking between [localDeviceId] and
/// [remoteDeviceId].
///
/// Per `docs/protocol-v3.md` §8.2, the lexicographically lower canonical
/// device ID wins the canonical control connection so simultaneous dials never
/// leave duplicate control sessions open.
///
/// Throws [ArgumentError] if either device ID is invalid or if both IDs match
/// (a device must not open a glare-deduplicated link to itself).
bool shouldKeepOutboundConnection(String localDeviceId, String remoteDeviceId) {
  final local = normalizeDeviceId(localDeviceId);
  final remote = normalizeDeviceId(remoteDeviceId);
  final cmp = local.compareTo(remote);
  if (cmp == 0) {
    throw ArgumentError('Cannot resolve dual-dial glare against self: $local');
  }
  return cmp < 0;
}

/// Convenience wrapper around [shouldKeepOutboundConnection] returning a typed
/// [GlareDecision].
GlareDecision resolveDualDialGlare(
  String localDeviceId,
  String remoteDeviceId,
) => shouldKeepOutboundConnection(localDeviceId, remoteDeviceId)
    ? GlareDecision.keepOutbound
    : GlareDecision.closeOutbound;

/// Reachability hints (relays, direct addresses, public hosts) for a peer.
class DeviceRoutes {
  DeviceRoutes({
    List<String> relays = const [],
    List<String> addrs = const [],
    List<String> publicHosts = const [],
  }) : relays = List.unmodifiable(relays),
       addrs = List.unmodifiable(addrs),
       publicHosts = List.unmodifiable(publicHosts);

  factory DeviceRoutes.fromJson(Map<String, Object?> json) => DeviceRoutes(
    relays: _readStringList(json['relays']),
    addrs: _readStringList(json['addrs']),
    publicHosts: _readStringList(json['public_hosts'] ?? json['publicHosts']),
  );

  static const int maxRelays = 8;
  static const int maxAddrs = 8;
  static const int maxPublicHosts = 8;

  final List<String> relays;
  final List<String> addrs;
  final List<String> publicHosts;

  bool get isEmpty => relays.isEmpty && addrs.isEmpty && publicHosts.isEmpty;

  Map<String, Object?> toJson() => {
    'relays': relays,
    'addrs': addrs,
    'public_hosts': publicHosts,
  };

  DeviceRoutes copyWith({
    List<String>? relays,
    List<String>? addrs,
    List<String>? publicHosts,
  }) => DeviceRoutes(
    relays: relays ?? this.relays,
    addrs: addrs ?? this.addrs,
    publicHosts: publicHosts ?? this.publicHosts,
  );

  @override
  bool operator ==(Object other) =>
      other is DeviceRoutes &&
      _listEquals(other.relays, relays) &&
      _listEquals(other.addrs, addrs) &&
      _listEquals(other.publicHosts, publicHosts);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(relays),
    Object.hashAll(addrs),
    Object.hashAll(publicHosts),
  );
}

/// Symmetric peer identity record replacing legacy master/slave pairing rows.
class DeviceRecord {
  DeviceRecord({
    required String deviceId,
    required this.role,
    GovernanceRole? governance,
    this.runState = DeviceRunState.offline,
    this.os = '',
    this.name = '',
    this.appVersion = '',
    this.protoVersion = 3,
    DeviceRoutes? routes,
    List<String> capabilitiesOffered = const [],
    this.lastSeenAtMs = 0,
    this.routesUpdatedAtMs = 0,
  }) : deviceId = normalizeDeviceId(deviceId),
       governance = governance ?? defaultGovernanceForRole(role),
       routes = routes ?? DeviceRoutes(),
       capabilitiesOffered = List.unmodifiable(
         List<String>.of(capabilitiesOffered)..sort(),
       );

  factory DeviceRecord.fromJson(Map<String, Object?> json) {
    final rawId = json['device_id'] ?? json['deviceId'];
    if (rawId is! String) {
      throw const FormatException('DeviceRecord missing device_id');
    }
    final roleWire = json['role'] as String?;
    final role = DeviceRole.fromWireName(roleWire);
    if (role == null) {
      throw FormatException('Unknown DeviceRole: $roleWire');
    }
    final govWire = json['governance'] as String?;
    final governance = govWire == null
        ? defaultGovernanceForRole(role)
        : GovernanceRole.fromWireName(govWire);
    if (governance == null) {
      throw FormatException('Unknown GovernanceRole: $govWire');
    }
    final runStateWire = (json['run_state'] ?? json['runState']) as String?;
    final runState = runStateWire == null
        ? DeviceRunState.offline
        : DeviceRunState.fromWireName(runStateWire);
    if (runState == null) {
      throw FormatException('Unknown DeviceRunState: $runStateWire');
    }
    final rawRoutes = json['routes'];
    return DeviceRecord(
      deviceId: rawId,
      role: role,
      governance: governance,
      runState: runState,
      os: (json['os'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      appVersion: (json['app_version'] ?? json['appVersion']) as String? ?? '',
      protoVersion:
          ((json['proto_version'] ?? json['protoVersion']) as num?)?.toInt() ??
          3,
      routes: rawRoutes is Map<String, Object?>
          ? DeviceRoutes.fromJson(rawRoutes)
          : DeviceRoutes(),
      capabilitiesOffered: _readStringList(
        json['capabilities_offered'] ?? json['capabilitiesOffered'],
      ),
      lastSeenAtMs:
          ((json['last_seen_at_ms'] ?? json['lastSeenAtMs']) as num?)
              ?.toInt() ??
          0,
      routesUpdatedAtMs:
          ((json['routes_updated_at_ms'] ?? json['routesUpdatedAtMs']) as num?)
              ?.toInt() ??
          0,
    );
  }

  /// Canonical 64-character lowercase hex Ed25519 EndpointId.
  final String deviceId;

  final DeviceRole role;
  final GovernanceRole governance;
  final DeviceRunState runState;

  /// Operating system descriptor (e.g. `macos 15.2`, `linux 6.8`).
  final String os;

  /// Human-readable device display name.
  final String name;

  final String appVersion;
  final int protoVersion;
  final DeviceRoutes routes;
  final List<String> capabilitiesOffered;
  final int lastSeenAtMs;
  final int routesUpdatedAtMs;

  DateTime get lastSeenAt =>
      DateTime.fromMillisecondsSinceEpoch(lastSeenAtMs, isUtc: true);

  DeviceRecord copyWith({
    DeviceRole? role,
    GovernanceRole? governance,
    DeviceRunState? runState,
    String? os,
    String? name,
    String? appVersion,
    int? protoVersion,
    DeviceRoutes? routes,
    List<String>? capabilitiesOffered,
    int? lastSeenAtMs,
    int? routesUpdatedAtMs,
  }) => DeviceRecord(
    deviceId: deviceId,
    role: role ?? this.role,
    governance: governance ?? this.governance,
    runState: runState ?? this.runState,
    os: os ?? this.os,
    name: name ?? this.name,
    appVersion: appVersion ?? this.appVersion,
    protoVersion: protoVersion ?? this.protoVersion,
    routes: routes ?? this.routes,
    capabilitiesOffered: capabilitiesOffered ?? this.capabilitiesOffered,
    lastSeenAtMs: lastSeenAtMs ?? this.lastSeenAtMs,
    routesUpdatedAtMs: routesUpdatedAtMs ?? this.routesUpdatedAtMs,
  );

  Map<String, Object?> toJson() => {
    'device_id': deviceId,
    'role': role.wireName,
    'governance': governance.wireName,
    'run_state': runState.wireName,
    'os': os,
    'name': name,
    'app_version': appVersion,
    'proto_version': protoVersion,
    'routes': routes.toJson(),
    'capabilities_offered': capabilitiesOffered,
    'last_seen_at_ms': lastSeenAtMs,
    'routes_updated_at_ms': routesUpdatedAtMs,
  };

  @override
  bool operator ==(Object other) =>
      other is DeviceRecord &&
      other.deviceId == deviceId &&
      other.role == role &&
      other.governance == governance &&
      other.runState == runState &&
      other.os == os &&
      other.name == name &&
      other.appVersion == appVersion &&
      other.protoVersion == protoVersion &&
      other.routes == routes &&
      _listEquals(other.capabilitiesOffered, capabilitiesOffered) &&
      other.lastSeenAtMs == lastSeenAtMs &&
      other.routesUpdatedAtMs == routesUpdatedAtMs;

  @override
  int get hashCode => Object.hash(
    deviceId,
    role,
    governance,
    runState,
    os,
    name,
    appVersion,
    protoVersion,
    routes,
    Object.hashAll(capabilitiesOffered),
    lastSeenAtMs,
    routesUpdatedAtMs,
  );
}

List<String> _readStringList(Object? raw) => raw is List
    ? [
        for (final item in raw)
          if (item is String) item,
      ]
    : const [];

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
