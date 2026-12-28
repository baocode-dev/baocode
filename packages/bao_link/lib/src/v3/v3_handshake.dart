import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart';

import 'v3_transport.dart';

/// Maximum active subscription cursors allowed inline inside `SyncHello`.
const int syncHelloMaxSubscriptions = 3;

/// Maximum `known_chunk_hashes` entries allowed per cursor inside `SyncHello`.
const int syncHelloMaxKnownChunkHashes = 16;

/// Maximum `roster_head_ids` entries allowed inline inside `SyncHello`.
const int syncHelloMaxRosterHeadIds = 8;

/// Maximum entries per route list (`relays`, `addrs`, `public_hosts`).
const int syncHelloMaxRouteEntries = 8;

/// Result of client-side 4 KiB budget trimming on a [SyncHello] message.
final class SyncHelloTrimResult {
  const SyncHelloTrimResult({
    required this.hello,
    required this.encodedEnvelopeBytes,
    required this.overflowSubscriptions,
    required this.overflowRosterHeadIds,
    required this.trimmedRoutes,
    required this.trimmedKnownChunkHashes,
    required this.trimmedEtags,
    required this.trimmedSteps,
  });

  /// Trimmed copy of the input [SyncHello] (original input is never mutated).
  final SyncHello hello;

  /// Encoded byte length of the wrapping `FrameEnvelope`.
  final int encodedEnvelopeBytes;

  /// Subscription cursors spilled out of `SyncHello` to be sent via follow-up
  /// `SessionSyncRequest` calls on `STREAM_KIND_RPC`. Each entry retains its
  /// full original `known_chunk_hashes` list.
  final List<ActiveChunkCursor> overflowSubscriptions;

  /// Roster head IDs spilled out of `SyncHello` to be sent via follow-up
  /// `RosterSyncRequest` calls on `STREAM_KIND_RPC`.
  final List<Uint8List> overflowRosterHeadIds;

  final bool trimmedRoutes;
  final bool trimmedKnownChunkHashes;
  final bool trimmedEtags;

  /// Ordered step names executed while trimming (`routes`, `subscriptions`,
  /// `roster_head_ids`, `etags`).
  final List<String> trimmedSteps;

  bool get needsFollowUpRpc =>
      overflowSubscriptions.isNotEmpty ||
      overflowRosterHeadIds.isNotEmpty ||
      trimmedKnownChunkHashes ||
      trimmedEtags;
}

int _encodedSyncHelloEnvelopeSize(SyncHello hello, int extraOverheadBytes) {
  final env = FrameEnvelope(payloadBytes: hello.writeToBuffer());
  return env.writeToBuffer().length + extraOverheadBytes;
}

/// Trims [hello] strictly following `docs/protocol-v3.md` Section 5.1 so the
/// serialized `FrameEnvelope` fits within [maxBytes] (default 4,096 B):
///
/// 1. Trim `device.routes` (`public_hosts`, then `addrs`, then extra `relays`
///    beyond the primary home relay).
/// 2. Spill excess `subscriptions` (>3) and trim `known_chunk_hashes`
///    oldest-first (>16 per cursor, then oldest remaining hashes / trailing
///    cursors) into [SyncHelloTrimResult.overflowSubscriptions].
/// 3. Trim `roster_head_ids` (>8, then trailing entries) into
///    [SyncHelloTrimResult.overflowRosterHeadIds].
/// 4. Drop lowest-priority `etags` fields.
///
/// Protected core fields (`proto_version`, `capabilities`, `device.device_id`,
/// `catalog_epoch`, `catalog_seq`) are never removed. Throws
/// [V3ProtocolException] with [ErrorCode.ERROR_CODE_FRAME_TOO_LARGE] if the
/// immutable core still exceeds [maxBytes].
SyncHelloTrimResult trimSyncHelloToBudget(
  SyncHello hello, {
  int maxBytes = controlMaxFrameBytes,
  int envelopeOverheadBytes = 0,
}) {
  final working = hello.deepCopy();
  final originalSubscriptions = [
    for (final cursor in hello.subscriptions) cursor.deepCopy(),
  ];
  final originalRosterHeads = [
    for (final id in hello.rosterHeadIds) Uint8List.fromList(id),
  ];

  final overflowSubscriptions = <ActiveChunkCursor>[];
  final overflowRosterHeads = <Uint8List>[];
  final trimmedSteps = <String>[];
  var trimmedRoutes = false;
  var trimmedHashes = false;
  var trimmedEtags = false;

  void markStep(String step) {
    if (!trimmedSteps.contains(step)) {
      trimmedSteps.add(step);
    }
  }

  int currentSize() =>
      _encodedSyncHelloEnvelopeSize(working, envelopeOverheadBytes);

  // Enforce per-field structural caps from Section 5.1 first while preserving
  // spilled entries for follow-up RPCs. Budget-driven trimming steps are
  // recorded separately below in strict priority order.
  if (working.hasDevice() && working.device.hasRoutes()) {
    final routes = working.device.routes;
    if (routes.publicHosts.length > syncHelloMaxRouteEntries) {
      routes.publicHosts.removeRange(
        syncHelloMaxRouteEntries,
        routes.publicHosts.length,
      );
      trimmedRoutes = true;
    }
    if (routes.addrs.length > syncHelloMaxRouteEntries) {
      routes.addrs.removeRange(syncHelloMaxRouteEntries, routes.addrs.length);
      trimmedRoutes = true;
    }
    if (routes.relays.length > syncHelloMaxRouteEntries) {
      routes.relays.removeRange(syncHelloMaxRouteEntries, routes.relays.length);
      trimmedRoutes = true;
    }
  }

  if (working.subscriptions.length > syncHelloMaxSubscriptions) {
    overflowSubscriptions.addAll(
      originalSubscriptions.sublist(syncHelloMaxSubscriptions),
    );
    working.subscriptions.removeRange(
      syncHelloMaxSubscriptions,
      working.subscriptions.length,
    );
  }

  for (final cursor in working.subscriptions) {
    if (cursor.knownChunkHashes.length > syncHelloMaxKnownChunkHashes) {
      cursor.knownChunkHashes.removeRange(
        syncHelloMaxKnownChunkHashes,
        cursor.knownChunkHashes.length,
      );
      trimmedHashes = true;
    }
  }

  if (working.rosterHeadIds.length > syncHelloMaxRosterHeadIds) {
    overflowRosterHeads.addAll(
      originalRosterHeads.sublist(syncHelloMaxRosterHeadIds),
    );
    working.rosterHeadIds.removeRange(
      syncHelloMaxRosterHeadIds,
      working.rosterHeadIds.length,
    );
  }

  // Step 1: Trim device.routes (public_hosts -> addrs -> extra relays keeping
  // the primary home relay at index 0).
  if (currentSize() > maxBytes &&
      working.hasDevice() &&
      working.device.hasRoutes()) {
    final routes = working.device.routes;
    while (currentSize() > maxBytes && routes.publicHosts.isNotEmpty) {
      routes.publicHosts.removeLast();
      trimmedRoutes = true;
      markStep('routes');
    }
    while (currentSize() > maxBytes && routes.addrs.isNotEmpty) {
      routes.addrs.removeLast();
      trimmedRoutes = true;
      markStep('routes');
    }
    while (currentSize() > maxBytes && routes.relays.length > 1) {
      routes.relays.removeLast();
      trimmedRoutes = true;
      markStep('routes');
    }
  }

  // Step 2: Trim known_chunk_hashes oldest-first (from the end, lowest-priority
  // cursor first), then spill trailing subscription cursors while preserving
  // their full original hash list for follow-up SessionSyncRequest RPCs.
  if (currentSize() > maxBytes && working.subscriptions.isNotEmpty) {
    for (var i = working.subscriptions.length - 1; i >= 0; i--) {
      final cursor = working.subscriptions[i];
      while (currentSize() > maxBytes && cursor.knownChunkHashes.isNotEmpty) {
        cursor.knownChunkHashes.removeLast();
        trimmedHashes = true;
        markStep('subscriptions');
      }
      if (currentSize() <= maxBytes) break;
    }

    while (currentSize() > maxBytes && working.subscriptions.isNotEmpty) {
      final spilledIndex = working.subscriptions.length - 1;
      working.subscriptions.removeLast();
      overflowSubscriptions.insert(0, originalSubscriptions[spilledIndex]);
      markStep('subscriptions');
    }
  }

  // Step 3: Trim roster_head_ids from the end, spilling to RosterSyncRequest.
  while (currentSize() > maxBytes && working.rosterHeadIds.isNotEmpty) {
    final spilledIndex = working.rosterHeadIds.length - 1;
    working.rosterHeadIds.removeLast();
    overflowRosterHeads.insert(0, originalRosterHeads[spilledIndex]);
    markStep('roster_head_ids');
  }

  // Step 4: Drop lowest-priority etags fields.
  if (currentSize() > maxBytes && working.hasEtags()) {
    final etags = working.etags;
    final droppers = <(bool Function(), void Function())>[
      (() => etags.relayDirEtag.isNotEmpty, etags.clearRelayDirEtag),
      (() => etags.extensionsEtag.isNotEmpty, etags.clearExtensionsEtag),
      (() => etags.projectIconsEtag.isNotEmpty, etags.clearProjectIconsEtag),
      (() => etags.groupsRulesEtag.isNotEmpty, etags.clearGroupsRulesEtag),
      (() => etags.botsPersonaEtag.isNotEmpty, etags.clearBotsPersonaEtag),
      (() => etags.modelsEtag.isNotEmpty, etags.clearModelsEtag),
    ];
    for (final (hasValue, clear) in droppers) {
      if (currentSize() <= maxBytes) break;
      if (hasValue()) {
        clear();
        trimmedEtags = true;
        markStep('etags');
      }
    }
    if (currentSize() > maxBytes &&
        etags.relayDirEtag.isEmpty &&
        etags.extensionsEtag.isEmpty &&
        etags.projectIconsEtag.isEmpty &&
        etags.groupsRulesEtag.isEmpty &&
        etags.botsPersonaEtag.isEmpty &&
        etags.modelsEtag.isEmpty) {
      working.clearEtags();
      trimmedEtags = true;
      markStep('etags');
    }
  }

  final finalSize = currentSize();
  if (finalSize > maxBytes) {
    throw V3ProtocolException(
      ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
      'SyncHello still exceeds control budget after trimming '
      '($finalSize > $maxBytes bytes)',
      details: {'encodedBytes': '$finalSize', 'maxBytes': '$maxBytes'},
    );
  }

  return SyncHelloTrimResult(
    hello: working,
    encodedEnvelopeBytes: finalSize,
    overflowSubscriptions: List<ActiveChunkCursor>.unmodifiable(
      overflowSubscriptions,
    ),
    overflowRosterHeadIds: List<Uint8List>.unmodifiable(overflowRosterHeads),
    trimmedRoutes: trimmedRoutes,
    trimmedKnownChunkHashes: trimmedHashes,
    trimmedEtags: trimmedEtags,
    trimmedSteps: List<String>.unmodifiable(trimmedSteps),
  );
}

/// Decision returned by [V3HandshakeGuard.evaluateSyncHello].
final class SyncHelloGuardDecision {
  const SyncHelloGuardDecision({
    required this.accepted,
    required this.status,
    required this.earlyDataAccepted,
    this.error,
  });

  final bool accepted;
  final SyncHelloStatus status;

  /// True strictly when the TLS/QUIC stack reported early data AND the
  /// request passed the server-side read-only allowlist.
  final bool earlyDataAccepted;

  final ProtocolError? error;

  /// Builds a rejection [SyncHelloAck] with the decision status and error.
  SyncHelloAck buildRejectAck({int protoVersion = protocolV3Version}) =>
      SyncHelloAck(
        status: status,
        protoVersion: protoVersion,
        earlyDataAccepted: false,
        controlMaxFrameBytes: controlMaxFrameBytes,
        error: error,
      );
}

/// Server-side authoritative 0-RTT & `SyncHello` security guard.
///
/// SECURITY INVARIANT: Early-data status MUST come exclusively from the
/// transport stack (`stream.isEarlyData`). Client-supplied
/// `FrameEnvelope.idempotent` and `FRAME_FLAG_IDEMPOTENT` are ignored.
class V3HandshakeGuard {
  const V3HandshakeGuard({
    this.supportedProtoVersion = protocolV3Version,
    this.readOnlyRpcAllowlist = defaultReadOnlyRpcAllowlist,
    this.strictReadOnlySubscriptions = true,
  });

  /// Default strict allowlist of RPC methods safe to execute on QUIC 0-RTT
  /// early data.
  static const Set<String> defaultReadOnlyRpcAllowlist = {
    'sync.hello',
    'catalog.sync',
    'session.sync',
    'roster.sync',
    'blob.stat',
  };

  final int supportedProtoVersion;
  final Set<String> readOnlyRpcAllowlist;
  final bool strictReadOnlySubscriptions;

  /// Returns `true` when [hello] carries any pairing initiation fields that
  /// are forbidden in QUIC 0-RTT early data.
  static bool hasPairingFields(SyncHello hello) =>
      hello.pairingNonce.isNotEmpty ||
      hello.pairingToken.isNotEmpty ||
      hello.pairingRequest;

  /// Evaluates a [SyncHello] using the authoritative [transportIsEarlyData]
  /// boolean from the TLS/QUIC stack.
  ///
  /// [envelope] is accepted solely for optional logging/method validation; its
  /// `idempotent` field is intentionally never consulted.
  SyncHelloGuardDecision evaluateSyncHello(
    SyncHello hello, {
    required bool transportIsEarlyData,
    FrameEnvelope? envelope,
  }) {
    final version = hello.protoVersion == 0
        ? supportedProtoVersion
        : hello.protoVersion;
    if (version != supportedProtoVersion) {
      return SyncHelloGuardDecision(
        accepted: false,
        status: SyncHelloStatus.SYNC_HELLO_STATUS_ERROR,
        earlyDataAccepted: false,
        error: ProtocolError(
          code: ErrorCode.ERROR_CODE_UNSUPPORTED,
          message:
              'Unsupported protocol version $version '
              '(expected $supportedProtoVersion)',
        ),
      );
    }

    if (transportIsEarlyData) {
      // Strictly reject pairing fields in TLS 0-RTT early data regardless of
      // any client-supplied idempotent hint.
      if (hasPairingFields(hello)) {
        return SyncHelloGuardDecision(
          accepted: false,
          status: SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT,
          earlyDataAccepted: false,
          error: ProtocolError(
            code: ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            message: 'Pairing fields are forbidden in QUIC 0-RTT early data',
            retryable: true,
          ),
        );
      }

      // Reject non-read-only subscription opens during 0-RTT so early data
      // cannot trigger eager process launches or side effects.
      if (strictReadOnlySubscriptions &&
          hello.subscriptions.any((cursor) => !cursor.readOnly)) {
        return SyncHelloGuardDecision(
          accepted: false,
          status: SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT,
          earlyDataAccepted: false,
          error: ProtocolError(
            code: ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            message:
                'Non-read-only subscriptions require 1-RTT handshake '
                'confirmation',
            retryable: true,
          ),
        );
      }

      return const SyncHelloGuardDecision(
        accepted: true,
        status: SyncHelloStatus.SYNC_HELLO_STATUS_OK,
        earlyDataAccepted: true,
      );
    }

    if (hasPairingFields(hello)) {
      return const SyncHelloGuardDecision(
        accepted: true,
        status: SyncHelloStatus.SYNC_HELLO_STATUS_PAIRING_PENDING,
        earlyDataAccepted: false,
      );
    }

    return const SyncHelloGuardDecision(
      accepted: true,
      status: SyncHelloStatus.SYNC_HELLO_STATUS_OK,
      earlyDataAccepted: false,
    );
  }

  /// Checks whether an RPC [method] may execute during authoritative QUIC
  /// 0-RTT early data. Ignores `envelope?.idempotent` completely.
  bool allowEarlyDataRpc(
    String method, {
    bool readOnly = false,
    FrameEnvelope? envelope,
  }) {
    if (!readOnlyRpcAllowlist.contains(method)) return false;
    if (method == 'session.sync' && !readOnly) return false;
    return true;
  }
}

/// Outcome of a dual-ALPN negotiation step for a peer.
final class AlpnNegotiationResult {
  const AlpnNegotiationResult({
    required this.peerId,
    required this.protocol,
    required this.state,
    this.negotiatedAlpn,
    this.fromCache = false,
  });

  final String peerId;
  final AlpnProtocol protocol;
  final AlpnDowngradeState state;
  final String? negotiatedAlpn;
  final bool fromCache;

  bool get isV3 => protocol == AlpnProtocol.ALPN_PROTOCOL_V3;
  bool get isV2 => protocol == AlpnProtocol.ALPN_PROTOCOL_LINK_V2;
  bool get isIncompatible =>
      state == AlpnDowngradeState.ALPN_DOWNGRADE_STATE_INCOMPATIBLE;
}

final class _AlpnCacheEntry {
  _AlpnCacheEntry({
    required this.protocol,
    required this.state,
    required this.expiresAt,
  });

  final AlpnProtocol protocol;
  final AlpnDowngradeState state;
  final DateTime expiresAt;
}

/// Dual-ALPN (`['baocode/v3', 'baocode/link/2']`) negotiator with per-peer
/// version caching, automatic `v3 -> v2` downgrade, and TTL-based recovery
/// probing back to `baocode/v3`.
class V3AlpnNegotiator {
  V3AlpnNegotiator({
    this.fallbackCacheTtl = const Duration(minutes: 5),
    this.v3CacheTtl = const Duration(hours: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const List<String> defaultOfferedAlpns = [alpnV3, alpnLinkV2];

  final Duration fallbackCacheTtl;
  final Duration v3CacheTtl;
  final DateTime Function() _clock;
  final Map<String, _AlpnCacheEntry> _cache = {};

  /// Returns the ordered ALPN list to offer when dialing [peerId].
  ///
  /// When [peerId] is cached in `FALLBACK_V2` and the TTL has not expired,
  /// returns `['baocode/link/2']` to skip doomed v3 round trips. After TTL
  /// expiry, automatically re-offers `['baocode/v3', 'baocode/link/2']` to
  /// probe recovery.
  List<String> offeredAlpnsFor(String peerId) {
    final entry = _cache[peerId];
    if (entry == null) return List<String>.unmodifiable(defaultOfferedAlpns);
    if (!_clock().isBefore(entry.expiresAt)) {
      _cache.remove(peerId);
      return List<String>.unmodifiable(defaultOfferedAlpns);
    }
    if (entry.state == AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2) {
      return const [alpnLinkV2];
    }
    return List<String>.unmodifiable(defaultOfferedAlpns);
  }

  /// Returns the current cached state for [peerId], or `NEGOTIATING` if none
  /// is cached or its TTL has expired.
  AlpnDowngradeState stateFor(String peerId) {
    final entry = _cache[peerId];
    if (entry == null) {
      return AlpnDowngradeState.ALPN_DOWNGRADE_STATE_NEGOTIATING;
    }
    if (!_clock().isBefore(entry.expiresAt)) {
      _cache.remove(peerId);
      return AlpnDowngradeState.ALPN_DOWNGRADE_STATE_NEGOTIATING;
    }
    return entry.state;
  }

  /// Records the ALPN string selected during the TLS handshake with [peerId].
  AlpnNegotiationResult recordNegotiated(
    String peerId,
    String? negotiatedAlpn,
  ) {
    final now = _clock();
    if (negotiatedAlpn == alpnV3) {
      _cache[peerId] = _AlpnCacheEntry(
        protocol: AlpnProtocol.ALPN_PROTOCOL_V3,
        state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_ACTIVE_V3,
        expiresAt: now.add(v3CacheTtl),
      );
      return AlpnNegotiationResult(
        peerId: peerId,
        protocol: AlpnProtocol.ALPN_PROTOCOL_V3,
        state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_ACTIVE_V3,
        negotiatedAlpn: negotiatedAlpn,
      );
    }
    if (negotiatedAlpn == alpnLinkV2) {
      _cache[peerId] = _AlpnCacheEntry(
        protocol: AlpnProtocol.ALPN_PROTOCOL_LINK_V2,
        state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2,
        expiresAt: now.add(fallbackCacheTtl),
      );
      return AlpnNegotiationResult(
        peerId: peerId,
        protocol: AlpnProtocol.ALPN_PROTOCOL_LINK_V2,
        state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2,
        negotiatedAlpn: negotiatedAlpn,
      );
    }
    _cache.remove(peerId);
    return AlpnNegotiationResult(
      peerId: peerId,
      protocol: AlpnProtocol.ALPN_PROTOCOL_UNSPECIFIED,
      state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_INCOMPATIBLE,
      negotiatedAlpn: negotiatedAlpn,
    );
  }

  /// Downgrades [peerId] from `ACTIVE_V3` to cached `FALLBACK_V2` after an
  /// unrecoverable v3 framing mismatch.
  AlpnNegotiationResult recordV3FramingFailure(String peerId) {
    final now = _clock();
    _cache[peerId] = _AlpnCacheEntry(
      protocol: AlpnProtocol.ALPN_PROTOCOL_LINK_V2,
      state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2,
      expiresAt: now.add(fallbackCacheTtl),
    );
    return AlpnNegotiationResult(
      peerId: peerId,
      protocol: AlpnProtocol.ALPN_PROTOCOL_LINK_V2,
      state: AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2,
      negotiatedAlpn: alpnLinkV2,
    );
  }

  /// Runs [dial] with the offered ALPN list for [peerId]. If offering both
  /// ALPNs fails and the peer is not yet downgraded, automatically retries
  /// once with `['baocode/link/2']` and caches the fallback.
  Future<AlpnNegotiationResult> negotiate(
    String peerId,
    Future<String?> Function(List<String> alpns) dial,
  ) async {
    final offered = offeredAlpnsFor(peerId);
    try {
      final selected = await dial(offered);
      return recordNegotiated(peerId, selected);
    } on Object {
      if (offered.contains(alpnV3) && offered.contains(alpnLinkV2)) {
        final fallbackSelected = await dial(const [alpnLinkV2]);
        return recordNegotiated(peerId, fallbackSelected);
      }
      rethrow;
    }
  }

  void invalidate(String peerId) {
    _cache.remove(peerId);
  }

  void clear() {
    _cache.clear();
  }
}
