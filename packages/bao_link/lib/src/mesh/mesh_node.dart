/// Unified symmetric Mesh node coordinator integrating dual-ALPN `IrohLinkNode`,
/// `V3Peer`, deterministic dual-dial glare resolution, causal `RosterLog` DAG
/// head-exchange & gossip, `PresenceBeacon` / anti-replay `GoingOfflineNotice`,
/// `AuthGuard` + `cap.request` escalation bridging, and 8-char Crockford /
/// Rendezvous / 6-digit symmetric SAS pairing (#1130, docs/protocol-v3.md §8).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart'
    show
        ErrorCode,
        FrameEnvelope,
        QuicPriority,
        SyncHello,
        SyncHelloAck,
        SyncHelloStatus,
        controlMaxFrameBytes,
        protocolV3Version;

import '../identity.dart';
import '../iroh_link.dart';
import '../pairing.dart';
import '../relay_directory.dart';
import '../v3/iroh_v3_transport.dart';
import '../v3/v3_handshake.dart';
import '../v3/v3_peer.dart';
import '../v3/v3_transport.dart';
import 'auth_guard.dart';
import 'device_record.dart';
import 'pairing_v3.dart';
import 'roster_log.dart';

/// Reserved Mesh RPC methods handled natively by [MeshNode].
abstract final class MeshRpcMethods {
  static const String rosterSync = 'mesh.roster.sync';
  static const String rosterGossip = 'mesh.roster.gossip';
  static const String presenceBeacon = 'mesh.presence.beacon';
  static const String presenceOffline = 'mesh.presence.offline';
  static const String capRequest = 'cap.request';
}

/// Direction a peer connection was established from.
enum MeshPeerDirection { inbound, outbound }

/// Decision returned by a host's [MeshCapabilityApprovalHandler] when a peer
/// invokes `cap.request`.
class MeshCapabilityApproval {
  const MeshCapabilityApproval({
    required this.approved,
    this.duration = CapabilityGrantDuration.session,
    this.allowlist = const [],
    this.maxHops = 0,
    this.expiresAtMs = 0,
    this.reason,
  });

  final bool approved;
  final CapabilityGrantDuration duration;
  final List<String> allowlist;
  final int maxHops;
  final int expiresAtMs;
  final String? reason;
}

/// Request delivered to [MeshCapabilityApprovalHandler] for `cap.request`.
class MeshCapabilityEscalation {
  const MeshCapabilityEscalation({
    required this.peerId,
    required this.scope,
    this.reason = '',
    this.detail,
  });

  final String peerId;
  final String scope;
  final String reason;
  final Object? detail;
}

/// Callback deciding whether to approve a remote peer's `cap.request` call.
typedef MeshCapabilityApprovalHandler =
    FutureOr<MeshCapabilityApproval> Function(MeshCapabilityEscalation request);

/// Resolves the required `AuthGuard` capability scope (and optional detail)
/// for an application RPC method. Returning `null` skips scope enforcement.
typedef MeshRpcScopeResolver = (String scope, Object? detail)? Function(
  V3RpcRequest request,
);

/// Diagnostic/lifecycle event emitted by [MeshNode].
sealed class MeshNodeEvent {
  const MeshNodeEvent();
}

final class MeshPeerConnectedEvent extends MeshNodeEvent {
  const MeshPeerConnectedEvent({required this.peerId, required this.direction});

  final String peerId;
  final MeshPeerDirection direction;
}

final class MeshPeerDisconnectedEvent extends MeshNodeEvent {
  const MeshPeerDisconnectedEvent({
    required this.peerId,
    required this.direction,
  });

  final String peerId;
  final MeshPeerDirection direction;
}

final class MeshGlareResolvedEvent extends MeshNodeEvent {
  const MeshGlareResolvedEvent({
    required this.peerId,
    required this.decision,
    required this.closedDirection,
  });

  final String peerId;
  final GlareDecision decision;
  final MeshPeerDirection closedDirection;
}

final class MeshRosterUpdatedEvent extends MeshNodeEvent {
  const MeshRosterUpdatedEvent({
    required this.appliedEventIds,
    required this.headEventIds,
    required this.conflictHold,
  });

  final List<String> appliedEventIds;
  final List<String> headEventIds;
  final bool conflictHold;
}

final class MeshPresenceUpdatedEvent extends MeshNodeEvent {
  const MeshPresenceUpdatedEvent({
    required this.deviceId,
    required this.runState,
    this.offlineReason,
  });

  final String deviceId;
  final DeviceRunState runState;
  final OfflineReason? offlineReason;
}

/// Live connected `baocode/v3` peer managed by a [MeshNode].
class MeshPeerSession {
  MeshPeerSession({
    required this.deviceId,
    required this.connection,
    required this.v3Peer,
    required this.direction,
    required this.connectedAt,
  });

  final String deviceId;
  final IrohV3Connection connection;
  final V3Peer v3Peer;
  final MeshPeerDirection direction;
  final DateTime connectedAt;

  bool get isClosed => v3Peer.isClosed || connection.isClosed;

  Future<void> close() => v3Peer.close();
}

/// Result returned when starting a Crockford 8-char Rendezvous pairing session.
class MeshPairingSession {
  const MeshPairingSession({
    required this.shortCode,
    required this.formattedCode,
    required this.slots,
    required this.localNonce,
    required this.offer,
    this.envelope,
  });

  final String shortCode;
  final String formattedCode;
  final RendezvousSlots slots;
  final Uint8List localNonce;
  final RendezvousOffer offer;
  final RendezvousEnvelope? envelope;
}

/// Result returned when joining an existing Rendezvous pairing offer.
class MeshPairingJoinResult {
  const MeshPairingJoinResult({
    required this.shortCode,
    required this.remoteOffer,
    required this.localOffer,
    required this.sasChallenge,
    this.responseEnvelope,
  });

  final String shortCode;
  final RendezvousOffer remoteOffer;
  final RendezvousOffer localOffer;
  final SasChallenge sasChallenge;
  final RendezvousEnvelope? responseEnvelope;
}

/// Unified symmetric Mesh peer node built over a single dual-ALPN
/// [IrohLinkNode].
class MeshNode {
  MeshNode({
    required this.identity,
    required this.linkNode,
    this.role = DeviceRole.desktop,
    this.deviceName = '',
    this.os = '',
    this.appVersion = '',
    RosterLog? roster,
    PresenceTracker? presenceTracker,
    MeshPolicyStore? policyStore,
    AuthGuard? authGuard,
    this.relayDirectory,
    this.handshakeGuard = const V3HandshakeGuard(),
    this.onRpc,
    this.onPeerSyncHello,
    this.onPeerRpc,
    this.onPush,
    this.onBlobStream,
    this.onPeerBlobStream,
    this.onRawTunnelStream,
    this.onPeerRawTunnelStream,
    this.onMediaStream,
    this.onPeerMediaStream,
    this.onPeerAttached,
    this.onPeerDetached,
    this.onLegacyPeer,
    this.onCapabilityRequest,
    this.scopeResolver,
    this.onProtocolError,
    this.ownsLinkNode = false,
    this.inboundHandshakeTimeout = const Duration(seconds: 5),
    int Function()? nowMs,
  }) : roster = roster ?? RosterLog(),
       policyStore = policyStore ?? MeshPolicyStore(),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    this.presenceTracker =
        presenceTracker ?? PresenceTracker(roster: this.roster);
    this.authGuard = authGuard ?? AuthGuard(store: this.policyStore);
    _unsubscribeRevocation = this.policyStore.addRevocationListener((event) {
      if (event.peerRevoked) {
        _enforceRevocations();
      }
    });
    _incomingSub = linkNode.incomingNegotiated.listen(
      _handleIncomingConnection,
      onError: (_) {},
    );
  }

  /// Convenience factory binding a dual-ALPN [IrohLinkNode] and creating a
  /// [MeshNode] that owns it.
  static Future<MeshNode> bind({
    required LinkIdentity identity,
    List<String> relays = const [],
    DeviceRole role = DeviceRole.desktop,
    String deviceName = '',
    String os = '',
    String appVersion = '',
    bool enable0Rtt = true,
    String? sessionCachePath,
    int port = 0,
    bool strictPort = false,
    bool direct = true,
    bool portmap = true,
    List<String> externalAddrs = const [],
    List<String> allowedDirectAddrs = const [],
    RosterLog? roster,
    MeshPolicyStore? policyStore,
    AuthGuard? authGuard,
    RelayDirectoryClient? relayDirectory,
    V3RpcHandler? onRpc,
    V3PushHandler? onPush,
    void Function(V3IncomingStream stream)? onBlobStream,
    void Function(V3IncomingStream stream)? onRawTunnelStream,
    void Function(V3IncomingStream stream)? onMediaStream,
    void Function(String peerId, V3IncomingStream stream)? onPeerMediaStream,
    void Function(NegotiatedV2Connection legacy)? onLegacyPeer,
    MeshCapabilityApprovalHandler? onCapabilityRequest,
    MeshRpcScopeResolver? scopeResolver,
    V3ProtocolErrorHandler? onProtocolError,
    Duration inboundHandshakeTimeout = const Duration(seconds: 5),
    int Function()? nowMs,
  }) async {
    final effectiveRelays = relays.isNotEmpty
        ? relays
        : (relayDirectory?.activeRelayUrls ?? const <String>[]);
    final node = await IrohLinkNode.bindDual(
      identity: identity,
      relays: effectiveRelays,
      enable0Rtt: enable0Rtt,
      sessionCachePath: sessionCachePath,
      port: port,
      strictPort: strictPort,
      accept: true,
      direct: direct,
      portmap: portmap,
      externalAddrs: externalAddrs,
      allowedDirectAddrs: allowedDirectAddrs,
    );
    return MeshNode(
      identity: identity,
      linkNode: node,
      role: role,
      deviceName: deviceName,
      os: os,
      appVersion: appVersion,
      roster: roster,
      policyStore: policyStore,
      authGuard: authGuard,
      relayDirectory: relayDirectory,
      onRpc: onRpc,
      onPush: onPush,
      onBlobStream: onBlobStream,
      onRawTunnelStream: onRawTunnelStream,
      onMediaStream: onMediaStream,
      onPeerMediaStream: onPeerMediaStream,
      onLegacyPeer: onLegacyPeer,
      onCapabilityRequest: onCapabilityRequest,
      scopeResolver: scopeResolver,
      onProtocolError: onProtocolError,
      ownsLinkNode: true,
      inboundHandshakeTimeout: inboundHandshakeTimeout,
      nowMs: nowMs,
    );
  }

  final LinkIdentity identity;
  final IrohLinkNode linkNode;
  final DeviceRole role;
  final String deviceName;
  final String os;
  final String appVersion;
  final RosterLog roster;
  late final PresenceTracker presenceTracker;
  final MeshPolicyStore policyStore;
  late final AuthGuard authGuard;
  final RelayDirectoryClient? relayDirectory;
  final V3HandshakeGuard handshakeGuard;
  final V3RpcHandler? onRpc;
  final Future<SyncHelloAck> Function(
    String peerId,
    SyncHello hello,
    V3HandshakeContext ctx,
  )?
  onPeerSyncHello;
  final Future<Uint8List> Function(String peerId, V3RpcRequest request)?
  onPeerRpc;
  final V3PushHandler? onPush;
  final void Function(V3IncomingStream stream)? onBlobStream;
  final void Function(String peerId, V3IncomingStream stream)? onPeerBlobStream;
  final void Function(V3IncomingStream stream)? onRawTunnelStream;
  final void Function(String peerId, V3IncomingStream stream)?
  onPeerRawTunnelStream;
  final void Function(V3IncomingStream stream)? onMediaStream;
  final void Function(String peerId, V3IncomingStream stream)?
  onPeerMediaStream;
  final void Function(MeshPeerSession session)? onPeerAttached;
  final void Function(String peerId)? onPeerDetached;
  final void Function(NegotiatedV2Connection legacy)? onLegacyPeer;
  final MeshCapabilityApprovalHandler? onCapabilityRequest;
  final MeshRpcScopeResolver? scopeResolver;
  final V3ProtocolErrorHandler? onProtocolError;
  final bool ownsLinkNode;

  /// Bounded timeout for authenticating unconfirmed inbound 0-RTT handshakes
  /// (`docs/protocol-v3.md` section 8.1.2).
  final Duration inboundHandshakeTimeout;

  final int Function() _nowMs;

  final Map<String, MeshPeerSession> _peers = {};
  final Set<String> _dialingPeers = {};
  final _eventController = StreamController<MeshNodeEvent>.broadcast();
  StreamSubscription<NegotiatedLinkConnection>? _incomingSub;
  void Function()? _unsubscribeRevocation;

  int _presenceSeq = 0;
  int _glareClosedCount = 0;
  bool _closed = false;

  /// Canonical 64-char lowercase hex device ID of this node.
  String get deviceId => identity.id;

  /// Broadcast stream of peer lifecycle, glare, roster, and presence events.
  Stream<MeshNodeEvent> get events => _eventController.stream;

  /// Currently active canonical v3 peers keyed by normalized device ID.
  Map<String, MeshPeerSession> get peers => Map.unmodifiable(_peers);

  /// Connected peer IDs.
  Set<String> get peerIds => Set.unmodifiable(_peers.keys);

  /// Number of redundant connections closed by deterministic glare resolution.
  int get glareClosedCount => _glareClosedCount;

  bool get isClosed => _closed;

  /// Looks up the active canonical [MeshPeerSession] for [peerId].
  MeshPeerSession? peerOf(String peerId) => _peers[peerId.toLowerCase()];

  /// Evaluates local [AuthGuard] policy for [peerId] and [scope].
  AuthDecision authorize(
    String peerId,
    String scope, {
    Object? detail,
    int? nowMs,
  }) => authGuard.authorize(
    peerId,
    scope,
    detail: detail,
    nowMs: nowMs ?? _nowMs(),
  );

  /// Dials [address] over the shared dual-ALPN [linkNode], performing
  /// deterministic glare resolution if an inbound connection races with this
  /// outbound dial. Returns `null` when the peer downgraded to legacy v2 (handed
  /// off to [onLegacyPeer]) or when this outbound dial lost a glare race.
  Future<MeshPeerSession?> connectPeer(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
    bool use0Rtt = false,
    bool syncRosterOnConnect = true,
  }) async {
    if (_closed) throw const V3ClosedException('mesh node closed');
    final peerId = normalizeDeviceId(address.id);
    if (peerId == deviceId) {
      throw ArgumentError('MeshNode cannot dial itself: $peerId');
    }
    if (_isPeerRevoked(peerId)) {
      throw V3ProtocolException(
        ErrorCode.ERROR_CODE_REVOKED,
        'Peer $peerId is revoked',
      );
    }
    final existing = _peers[peerId];
    if (existing != null && !existing.isClosed) {
      return existing;
    }

    _dialingPeers.add(peerId);
    final NegotiatedLinkConnection negotiated;
    try {
      negotiated = await linkNode.connectNegotiated(
        address,
        timeout: timeout,
        use0Rtt: use0Rtt,
      );
    } finally {
      _dialingPeers.remove(peerId);
    }

    if (_closed) {
      negotiated.close();
      throw const V3ClosedException('mesh node closed');
    }
    if (negotiated is NegotiatedV2Connection) {
      onLegacyPeer?.call(negotiated);
      return null;
    }

    final v3Conn = (negotiated as NegotiatedV3Connection).connection;
    final session = _attachV3Connection(
      peerId: peerId,
      connection: v3Conn,
      direction: MeshPeerDirection.outbound,
    );
    if (session == null) {
      return _peers[peerId];
    }

    final hello = _buildSyncHello();
    final V3SyncHelloResult helloResult;
    try {
      helloResult = await session.v3Peer.sendSyncHello(hello, timeout: timeout);
    } on Object {
      if (identical(_peers[peerId], session)) {
        _peers.remove(peerId);
      }
      await session.close();
      return _peers[peerId];
    }

    if (helloResult.ack.status ==
        SyncHelloStatus.SYNC_HELLO_STATUS_GLARE_CLOSED) {
      _glareClosedCount++;
      if (identical(_peers[peerId], session)) {
        _peers.remove(peerId);
      }
      _emit(
        MeshGlareResolvedEvent(
          peerId: peerId,
          decision: GlareDecision.closeOutbound,
          closedDirection: MeshPeerDirection.outbound,
        ),
      );
      await session.close();
      return _peers[peerId];
    }

    if (syncRosterOnConnect && !session.isClosed) {
      try {
        await syncRosterWithPeer(peerId);
      } on Object {
        // Best-effort initial sync; peer may not share a group genesis yet.
      }
    }
    return session;
  }

  bool _isPeerRevoked(String peerId) {
    final normalized = peerId.toLowerCase();
    return roster.isRevoked(normalized) ||
        (policyStore.policyFor(normalized)?.revoked ?? false);
  }

  /// Synchronizes `RosterLog` revocations into `MeshPolicyStore` and
  /// immediately disconnects any active revoked peer sessions (`Revoke-Wins`).
  void _enforceRevocations() {
    final toDisconnect = <String>{
      ...roster.revokedDeviceIds,
      for (final peerId in _peers.keys)
        if (_isPeerRevoked(peerId)) peerId,
    };
    for (final rawId in toDisconnect) {
      final peerId = rawId.toLowerCase();
      if (roster.isRevoked(peerId) &&
          !(policyStore.policyFor(peerId)?.revoked ?? false)) {
        policyStore.revoke(peerId, reason: 'roster_revoked');
      }
      final session = _peers.remove(peerId);
      if (session != null) {
        policyStore.endSession(peerId);
        unawaited(session.close());
        _emit(
          MeshPeerDisconnectedEvent(
            peerId: peerId,
            direction: session.direction,
          ),
        );
      }
    }
  }

  void _handleIncomingConnection(NegotiatedLinkConnection negotiated) {
    if (_closed) {
      negotiated.close();
      return;
    }
    if (negotiated is NegotiatedV2Connection) {
      final v2Conn = negotiated.connection;
      final legacyHandler = onLegacyPeer;
      if (legacyHandler == null) {
        v2Conn.close();
        return;
      }
      void admitLegacy(String rawId) {
        if (_closed || v2Conn.isClosed) {
          v2Conn.close();
          return;
        }
        if (!isValidDeviceId(rawId.toLowerCase())) {
          v2Conn.close();
          return;
        }
        final peerId = normalizeDeviceId(rawId);
        if (peerId == deviceId || _isPeerRevoked(peerId)) {
          if (roster.isRevoked(peerId) &&
              !(policyStore.policyFor(peerId)?.revoked ?? false)) {
            policyStore.revoke(peerId, reason: 'roster_revoked');
          }
          v2Conn.close();
          return;
        }
        legacyHandler(negotiated);
      }

      if (v2Conn.remote.isNotEmpty) {
        admitLegacy(v2Conn.remote);
        return;
      }
      // Dual-ALPN endpoints with `enable0Rtt: true` accept inbound connections
      // (including legacy `baocode/link/2`) with an empty `remote` until TLS
      // confirmation supplies the verified EndpointId.
      unawaited(
        v2Conn.rawConnection.handshakeConfirmed
            .timeout(inboundHandshakeTimeout)
            .then((conf) {
              if (_closed ||
                  v2Conn.isClosed ||
                  !conf.confirmed ||
                  conf.remote.isEmpty) {
                v2Conn.close();
                return;
              }
              v2Conn.setConfirmedRemote(conf.remote);
              admitLegacy(conf.remote);
            })
            .catchError((_) {
              v2Conn.close();
            }),
      );
      return;
    }
    final v3Conn = (negotiated as NegotiatedV3Connection).connection;
    final rawRemote = v3Conn.remote;
    if (rawRemote.isEmpty) {
      // Incoming connection accepted under `enable0Rtt: true` has an empty
      // `remote` until TLS 1.3 handshake confirmation supplies the verified
      // EndpointId. Wait up to `inboundHandshakeTimeout` before authenticating
      // or running glare resolution.
      unawaited(
        v3Conn.handshakeConfirmedFuture
            .timeout(inboundHandshakeTimeout)
            .then((conf) {
              if (_closed || v3Conn.isClosed || !conf.confirmed) {
                v3Conn.close();
                return;
              }
              final confirmedRemote = conf.remote;
              if (!isValidDeviceId(confirmedRemote.toLowerCase())) {
                v3Conn.close();
                return;
              }
              final peerId = normalizeDeviceId(confirmedRemote);
              if (peerId == deviceId || _isPeerRevoked(peerId)) {
                if (roster.isRevoked(peerId) &&
                    !(policyStore.policyFor(peerId)?.revoked ?? false)) {
                  policyStore.revoke(peerId, reason: 'roster_revoked');
                }
                v3Conn.close();
                return;
              }
              _attachV3Connection(
                peerId: peerId,
                connection: v3Conn,
                direction: MeshPeerDirection.inbound,
              );
            })
            .catchError((_) {
              v3Conn.close();
            }),
      );
      return;
    }
    if (!isValidDeviceId(rawRemote.toLowerCase())) {
      v3Conn.close();
      return;
    }
    final peerId = normalizeDeviceId(rawRemote);
    if (peerId == deviceId || _isPeerRevoked(peerId)) {
      if (roster.isRevoked(peerId) &&
          !(policyStore.policyFor(peerId)?.revoked ?? false)) {
        policyStore.revoke(peerId, reason: 'roster_revoked');
      }
      v3Conn.close();
      return;
    }
    _attachV3Connection(
      peerId: peerId,
      connection: v3Conn,
      direction: MeshPeerDirection.inbound,
    );
  }

  /// Registers [connection] under [peerId], applying deterministic dual-dial
  /// glare resolution if another session or in-flight dial already exists.
  MeshPeerSession? _attachV3Connection({
    required String peerId,
    required IrohV3Connection connection,
    required MeshPeerDirection direction,
  }) {
    if (_isPeerRevoked(peerId)) {
      if (roster.isRevoked(peerId) &&
          !(policyStore.policyFor(peerId)?.revoked ?? false)) {
        policyStore.revoke(peerId, reason: 'roster_revoked');
      }
      connection.close();
      return null;
    }
    final existing = _peers[peerId];
    if (existing != null && !existing.isClosed) {
      if (existing.direction == direction) {
        // Replace stale connection of the same direction.
        _peers.remove(peerId);
        unawaited(existing.close());
      } else {
        // Deterministic glare resolution: lexicographically lower deviceId
        // keeps its outbound connection; higher deviceId keeps inbound.
        final decision = resolveDualDialGlare(deviceId, peerId);
        final keepExisting =
            (existing.direction == MeshPeerDirection.outbound &&
                decision == GlareDecision.keepOutbound) ||
            (existing.direction == MeshPeerDirection.inbound &&
                decision == GlareDecision.closeOutbound);
        if (keepExisting) {
          _glareClosedCount++;
          _emit(
            MeshGlareResolvedEvent(
              peerId: peerId,
              decision: decision,
              closedDirection: direction,
            ),
          );
          connection.close();
          return null;
        } else {
          _glareClosedCount++;
          _peers.remove(peerId);
          _emit(
            MeshGlareResolvedEvent(
              peerId: peerId,
              decision: decision,
              closedDirection: existing.direction,
            ),
          );
          unawaited(existing.close());
        }
      }
    }

    late final MeshPeerSession session;
    final peerBlobHandler = onPeerBlobStream;
    final peerRawTunnelHandler = onPeerRawTunnelStream;
    final peerMediaHandler = onPeerMediaStream;
    final peer = V3Peer(
      connection: connection,
      handshakeGuard: handshakeGuard,
      onSyncHello: (hello, ctx) =>
          _handleSyncHello(peerId, direction, hello, ctx),
      onRpc: (request) => _handleRpc(peerId, request),
      onPush: onPush,
      onBlobStream: peerBlobHandler != null
          ? (stream) => peerBlobHandler(peerId, stream)
          : onBlobStream,
      onRawTunnelStream: peerRawTunnelHandler != null
          ? (stream) => peerRawTunnelHandler(peerId, stream)
          : onRawTunnelStream,
      onMediaStream: peerMediaHandler != null
          ? (stream) => peerMediaHandler(peerId, stream)
          : onMediaStream,
      onProtocolError: onProtocolError,
    );
    session = MeshPeerSession(
      deviceId: peerId,
      connection: connection,
      v3Peer: peer,
      direction: direction,
      connectedAt: DateTime.now().toUtc(),
    );
    _peers[peerId] = session;
    onPeerAttached?.call(session);
    _emit(MeshPeerConnectedEvent(peerId: peerId, direction: direction));

    unawaited(
      connection.closed.then((_) {
        if (identical(_peers[peerId], session)) {
          _peers.remove(peerId);
          policyStore.endSession(peerId);
          onPeerDetached?.call(peerId);
          _emit(
            MeshPeerDisconnectedEvent(peerId: peerId, direction: direction),
          );
        } else if (!_peers.containsKey(peerId)) {
          policyStore.endSession(peerId);
          onPeerDetached?.call(peerId);
        }
      }),
    );
    return session;
  }

  Future<SyncHelloAck> _handleSyncHello(
    String peerId,
    MeshPeerDirection direction,
    SyncHello hello,
    V3HandshakeContext ctx,
  ) async {
    final existing = _peers[peerId];
    if (existing != null &&
        !existing.isClosed &&
        existing.direction != direction) {
      final decision = resolveDualDialGlare(deviceId, peerId);
      final incomingShouldClose =
          (direction == MeshPeerDirection.inbound &&
              decision == GlareDecision.keepOutbound) ||
          (direction == MeshPeerDirection.outbound &&
              decision == GlareDecision.closeOutbound);
      if (incomingShouldClose) {
        return SyncHelloAck(
          status: SyncHelloStatus.SYNC_HELLO_STATUS_GLARE_CLOSED,
          protoVersion: protocolV3Version,
          earlyDataAccepted: false,
          controlMaxFrameBytes: controlMaxFrameBytes,
        );
      }
    }

    final delegated = onPeerSyncHello;
    if (delegated != null) {
      final ack = await delegated(peerId, hello, ctx);
      if (ack.rosterHeadIds.isEmpty && roster.headEventIds.isNotEmpty) {
        for (final headHex in roster.headEventIds) {
          ack.rosterHeadIds.add(hexToBytes(headHex));
        }
      }
      return ack;
    }

    return SyncHelloAck(
      status: ctx.decision.status,
      protoVersion: protocolV3Version,
      earlyDataAccepted: ctx.decision.earlyDataAccepted,
      controlMaxFrameBytes: controlMaxFrameBytes,
      rosterHeadIds: [
        for (final headHex in roster.headEventIds) hexToBytes(headHex),
      ],
    );
  }

  Future<Uint8List> _handleRpc(String peerId, V3RpcRequest request) async {
    switch (request.method) {
      case MeshRpcMethods.rosterSync:
        final payload = _decodeJsonMap(request.payload);
        final remoteHeads = _readStringList(payload['heads']);
        final remoteEvents = _decodeRosterEvents(payload['events']);
        if (remoteEvents.isNotEmpty) {
          final merged = roster.merge(remoteEvents);
          _enforceRevocations();
          if (merged.applied.isNotEmpty) {
            _emit(
              MeshRosterUpdatedEvent(
                appliedEventIds: merged.applied,
                headEventIds: roster.headEventIds,
                conflictHold: merged.conflictHold,
              ),
            );
          }
        }
        final missingForRemote = roster.diffSince(remoteHeads);
        return _encodeJson({
          'group_id': roster.groupId,
          'heads': roster.headEventIds,
          'events': [for (final e in missingForRemote) e.toJson()],
          'conflict_hold': roster.conflictHold,
        });

      case MeshRpcMethods.rosterGossip:
        final payload = _decodeJsonMap(request.payload);
        final incoming = _decodeRosterEvents(payload['events']);
        final merged = roster.merge(incoming);
        _enforceRevocations();
        if (merged.applied.isNotEmpty) {
          _emit(
            MeshRosterUpdatedEvent(
              appliedEventIds: merged.applied,
              headEventIds: roster.headEventIds,
              conflictHold: merged.conflictHold,
            ),
          );
        }
        return _encodeJson({
          'applied': merged.applied,
          'duplicates': merged.duplicates,
          'missing_parents': merged.missingParents,
          'heads': roster.headEventIds,
          'conflict_hold': merged.conflictHold,
        });

      case MeshRpcMethods.presenceBeacon:
        final payload = _decodeJsonMap(request.payload);
        final beacon = PresenceBeacon(SignedEnvelope.fromJson(payload));
        final result = presenceTracker.handlePresenceBeacon(
          beacon,
          nowMs: _nowMs(),
        );
        if (result.accepted) {
          final body = beacon.verifyAndDecode();
          if (body != null) {
            _emit(
              MeshPresenceUpdatedEvent(
                deviceId: body.deviceId,
                runState: body.runState,
              ),
            );
          }
        }
        return _encodeJson({
          'accepted': result.accepted,
          if (result.reason != null) 'reason': result.reason,
        });

      case MeshRpcMethods.presenceOffline:
        final payload = _decodeJsonMap(request.payload);
        final notice = GoingOfflineNotice(SignedEnvelope.fromJson(payload));
        final result = presenceTracker.handleGoingOffline(
          notice,
          nowMs: _nowMs(),
        );
        if (result.accepted) {
          final body = notice.verifyAndDecode();
          if (body != null) {
            _emit(
              MeshPresenceUpdatedEvent(
                deviceId: body.deviceId,
                runState: body.reason == OfflineReason.sleep
                    ? DeviceRunState.sleeping
                    : DeviceRunState.offline,
                offlineReason: body.reason,
              ),
            );
          }
        }
        return _encodeJson({
          'accepted': result.accepted,
          if (result.reason != null) 'reason': result.reason,
        });

      case MeshRpcMethods.capRequest:
        if (_isPeerRevoked(peerId)) {
          throw const V3ProtocolException(
            ErrorCode.ERROR_CODE_REVOKED,
            'Revoked peer cannot request capabilities',
          );
        }
        final payload = _decodeJsonMap(request.payload);
        final scope = payload['scope'] as String? ?? '';
        if (scope.isEmpty) {
          throw const V3ProtocolException(
            ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            'cap.request requires non-empty scope',
          );
        }
        final handler = onCapabilityRequest;
        if (handler == null) {
          return _encodeJson({
            'approved': false,
            'scope': scope,
            'error_code': 'ERROR_CODE_POLICY_DENIED',
            'reason': 'no_approval_handler',
          });
        }
        final decision = await handler(
          MeshCapabilityEscalation(
            peerId: peerId,
            scope: scope,
            reason: payload['reason'] as String? ?? '',
            detail: payload['detail'],
          ),
        );
        if (_isPeerRevoked(peerId)) {
          throw const V3ProtocolException(
            ErrorCode.ERROR_CODE_REVOKED,
            'Peer was revoked while awaiting capability approval',
          );
        }
        if (!decision.approved) {
          return _encodeJson({
            'approved': false,
            'scope': scope,
            'error_code': 'ERROR_CODE_POLICY_DENIED',
            'reason': decision.reason ?? 'denied',
          });
        }
        final rev = policyStore.grant(
          peerId,
          CapabilityGrant(
            scope: scope,
            enabled: true,
            duration: decision.duration,
            allowlist: decision.allowlist,
            maxHops: decision.maxHops,
            grantedAtMs: _nowMs(),
            expiresAtMs: decision.expiresAtMs,
          ),
        );
        return _encodeJson({
          'approved': true,
          'scope': scope,
          'duration': decision.duration.wireName,
          'policy_revision': rev,
        });

      default:
        final required = scopeResolver?.call(request);
        if (required != null) {
          final (scope, detail) = required;
          final auth = authorize(peerId, scope, detail: detail);
          if (auth is PermissionRequired) {
            throw V3ProtocolException(
              auth.errorCode == 'ERROR_CODE_POLICY_DENIED'
                  ? ErrorCode.ERROR_CODE_REJECTED
                  : ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
              auth.reason,
              requiredCapability: auth.scope,
              details: {'scope': auth.scope, 'canPrompt': '${auth.canPrompt}'},
            );
          }
        }
        final peerFallback = onPeerRpc;
        if (peerFallback != null) {
          return peerFallback(peerId, request);
        }
        final fallback = onRpc;
        if (fallback == null) {
          throw V3ProtocolException(
            ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
            'No RPC handler for ${request.method}',
          );
        }
        return fallback(request);
    }
  }

  /// Exchanges DAG head IDs and missing signed [RosterEvent]s with [peerId]
  /// bidirectionally until both logs converge.
  Future<RosterMergeResult> syncRosterWithPeer(
    String peerId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final session = _peers[peerId.toLowerCase()];
    if (session == null || session.isClosed) {
      throw V3ClosedException('Peer not connected: $peerId');
    }
    final localHeads = roster.headEventIds;
    final response = await session.v3Peer.callRpc(
      MeshRpcMethods.rosterSync,
      _encodeJson({'group_id': roster.groupId, 'heads': localHeads}),
      priority: QuicPriority.QUIC_PRIORITY_HIGH,
      timeout: timeout,
    );
    final decoded = _decodeJsonMap(response.payload);
    final remoteHeads = _readStringList(decoded['heads']);
    final remoteEvents = _decodeRosterEvents(decoded['events']);
    final merged = roster.merge(remoteEvents);
    _enforceRevocations();
    if (merged.applied.isNotEmpty) {
      _emit(
        MeshRosterUpdatedEvent(
          appliedEventIds: merged.applied,
          headEventIds: roster.headEventIds,
          conflictHold: merged.conflictHold,
        ),
      );
    }
    // Push any local events missing from the peer's advertised heads.
    final missingOnRemote = roster.diffSince(remoteHeads);
    if (missingOnRemote.isNotEmpty && !session.isClosed) {
      await session.v3Peer.callRpc(
        MeshRpcMethods.rosterGossip,
        _encodeJson({
          'events': [for (final e in missingOnRemote) e.toJson()],
        }),
        priority: QuicPriority.QUIC_PRIORITY_NORMAL,
        timeout: timeout,
      );
    }
    return merged;
  }

  /// Applies [event] locally (if not already present) and gossips it to all
  /// currently connected active peers.
  Future<int> gossipRosterEvent(
    RosterEvent event, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final local = roster.applyEvent(event);
    _enforceRevocations();
    if (local.status == RosterApplyStatus.applied) {
      _emit(
        MeshRosterUpdatedEvent(
          appliedEventIds: [event.eventId],
          headEventIds: roster.headEventIds,
          conflictHold: local.conflictHold,
        ),
      );
    }
    final payload = _encodeJson({
      'events': [event.toJson()],
    });
    var sent = 0;
    await Future.wait([
      for (final session in _peers.values.toList())
        if (!session.isClosed)
          session.v3Peer
              .callRpc(
                MeshRpcMethods.rosterGossip,
                payload,
                priority: QuicPriority.QUIC_PRIORITY_NORMAL,
                timeout: timeout,
              )
              .then((_) {
                sent++;
              })
              .catchError((_) {}),
    ]);
    return sent;
  }

  /// Signs and broadcasts a [PresenceBeacon] to all connected peers.
  Future<PresenceBeacon> broadcastPresence(
    DeviceRunState runState, {
    DeviceRoutes? routes,
    int ttlSeconds = 60,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final groupId = roster.groupId ?? '';
    final beacon = PresenceBeacon.sign(
      identity: identity,
      body: PresenceBeaconBody(
        deviceId: deviceId,
        groupId: groupId,
        runState: runState,
        seq: ++_presenceSeq,
        ttlSeconds: ttlSeconds,
        routes: routes ?? DeviceRoutes(),
        tsMs: _nowMs(),
      ),
    );
    presenceTracker.handlePresenceBeacon(beacon, nowMs: _nowMs());
    final payload = _encodeJson(beacon.envelope.toJson());
    await Future.wait([
      for (final session in _peers.values.toList())
        if (!session.isClosed)
          session.v3Peer
              .callRpc(
                MeshRpcMethods.presenceBeacon,
                payload,
                priority: QuicPriority.QUIC_PRIORITY_HIGH,
                timeout: timeout,
              )
              .catchError(
                (_) => V3RpcResponse(
                  requestId: 0,
                  payload: Uint8List(0),
                  clientOpId: Uint8List(0),
                  traceId: '',
                  envelope: FrameEnvelope(),
                ),
              ),
    ]);
    return beacon;
  }

  /// Signs and broadcasts an anti-replay [GoingOfflineNotice] with a fresh
  /// 16-byte CSPRNG nonce to all connected peers.
  Future<GoingOfflineNotice> broadcastGoingOffline({
    OfflineReason reason = OfflineReason.quit,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final groupId = roster.groupId ?? '';
    final notice = GoingOfflineNotice.sign(
      identity: identity,
      body: GoingOfflineBody(
        deviceId: deviceId,
        groupId: groupId,
        nonce: randomBytes(16),
        reason: reason,
        atMs: _nowMs(),
      ),
    );
    presenceTracker.handleGoingOffline(notice, nowMs: _nowMs());
    final payload = _encodeJson(notice.envelope.toJson());
    await Future.wait([
      for (final session in _peers.values.toList())
        if (!session.isClosed)
          session.v3Peer
              .callRpc(
                MeshRpcMethods.presenceOffline,
                payload,
                priority: QuicPriority.QUIC_PRIORITY_CRITICAL,
                timeout: timeout,
              )
              .catchError(
                (_) => V3RpcResponse(
                  requestId: 0,
                  payload: Uint8List(0),
                  clientOpId: Uint8List(0),
                  traceId: '',
                  envelope: FrameEnvelope(),
                ),
              ),
    ]);
    return notice;
  }

  /// Sends a `cap.request` capability escalation RPC to [peerId].
  Future<Map<String, Object?>> requestCapability(
    String peerId,
    String scope, {
    String reason = '',
    Object? detail,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final session = _peers[peerId.toLowerCase()];
    if (session == null || session.isClosed) {
      throw V3ClosedException('Peer not connected: $peerId');
    }
    final response = await session.v3Peer.callRpc(
      MeshRpcMethods.capRequest,
      _encodeJson({'scope': scope, 'reason': reason, 'detail': ?detail}),
      priority: QuicPriority.QUIC_PRIORITY_HIGH,
      timeout: timeout,
    );
    return _decodeJsonMap(response.payload);
  }

  /// Generates an 8-char Crockford Base32 pairing code, derives `/v1/rendezvous`
  /// slots, seals a [RendezvousOffer], and optionally posts it to `slotInit`.
  Future<MeshPairingSession> startPairingOffer({
    RendezvousClient? rendezvous,
    RendezvousKeyDeriver kdf = const Pbkdf2FallbackDeriver(),
    DeviceRoutes? routes,
    int ttlSeconds = rendezvousDefaultTtlSeconds,
  }) async {
    final shortCode = generateShortCode();
    final slots = RendezvousSlots.derive(shortCode: shortCode, kdf: kdf);
    final localNonce = randomBytes(sasNonceLength);
    final now = _nowMs();
    final offer = RendezvousOffer(
      pubkey: identity.publicKey,
      deviceName: deviceName,
      role: role,
      routes:
          routes ??
          DeviceRoutes(relays: relayDirectory?.activeRelayUrls ?? const []),
      pairToken: randomBytes(16),
      groupId: roster.groupId ?? '',
      ephemeralNonce: localNonce,
      expiresAtMs: now + ttlSeconds * 1000,
    );
    RendezvousEnvelope? envelope;
    if (rendezvous != null) {
      envelope = RendezvousEnvelope.seal(
        slot: slots.slotInit,
        shortCode: shortCode,
        offer: offer,
        kdf: kdf,
        ttlSeconds: ttlSeconds,
      );
      await rendezvous.put(envelope);
    }
    return MeshPairingSession(
      shortCode: shortCode,
      formattedCode: formatShortCode(shortCode),
      slots: slots,
      localNonce: localNonce,
      offer: offer,
      envelope: envelope,
    );
  }

  /// Joins a pairing session by normalized 8-char Crockford Base32 [shortCode],
  /// derives the symmetric 6-digit SAS (`baocode-sas-v3` via `computeSasCodeV3`
  /// / `bao_proto.computeSasInput`), and publishes a responder envelope to
  /// `slotResp`.
  Future<MeshPairingJoinResult> joinPairingOffer({
    required String shortCode,
    required RendezvousClient rendezvous,
    RendezvousKeyDeriver kdf = const Pbkdf2FallbackDeriver(),
    DeviceRoutes? routes,
    int ttlSeconds = rendezvousDefaultTtlSeconds,
  }) async {
    final normalized = normalizeShortCode(shortCode);
    final slots = RendezvousSlots.derive(shortCode: normalized, kdf: kdf);
    final initEnvelope = await rendezvous.get(slots.slotInit);
    if (initEnvelope == null) {
      throw const RendezvousException(
        404,
        'Initiator rendezvous offer missing',
      );
    }
    final remoteOffer = initEnvelope.open(
      expectedSlot: slots.slotInit,
      shortCode: normalized,
      kdf: kdf,
    );
    final localNonce = randomBytes(sasNonceLength);
    final now = _nowMs();
    final localOffer = RendezvousOffer(
      pubkey: identity.publicKey,
      deviceName: deviceName,
      role: role,
      routes:
          routes ??
          DeviceRoutes(relays: relayDirectory?.activeRelayUrls ?? const []),
      pairToken: remoteOffer.pairToken,
      groupId: remoteOffer.groupId,
      ephemeralNonce: localNonce,
      expiresAtMs: now + ttlSeconds * 1000,
    );
    final responseEnvelope = RendezvousEnvelope.seal(
      slot: slots.slotResp,
      shortCode: normalized,
      offer: localOffer,
      kdf: kdf,
      ttlSeconds: ttlSeconds,
    );
    await rendezvous.put(responseEnvelope);
    final sasChallenge = SasChallenge.create(
      localPublicKey: identity.publicKey,
      remotePublicKey: remoteOffer.pubkey,
      localNonce: localNonce,
      remoteNonce: remoteOffer.ephemeralNonce,
      expiresAtMs: now + ttlSeconds * 1000,
    );
    return MeshPairingJoinResult(
      shortCode: normalized,
      remoteOffer: remoteOffer,
      localOffer: localOffer,
      sasChallenge: sasChallenge,
      responseEnvelope: responseEnvelope,
    );
  }

  /// Computes the canonical symmetric 6-digit `XXX-XXX` SAS string using
  /// `baocode-sas-v3` (consistent across [safetyCodeV3], [computeSasCodeV3],
  /// and `bao_proto.computeSasInput`).
  String computePairingSas({
    required Uint8List remotePublicKey,
    required Uint8List localNonce,
    required Uint8List remoteNonce,
  }) => computeSasCodeV3(
    publicKeyA: identity.publicKey,
    publicKeyB: remotePublicKey,
    nonceA: localNonce,
    nonceB: remoteNonce,
  );

  /// Signs an admin [ApprovalSignature] and appends a `member_add` event to the
  /// local [RosterLog], then gossips it to connected active peers.
  Future<RosterEvent> approveAndAddMember({
    required DeviceRecord member,
    required String ticketId,
    required String sasCode,
    required int seq,
    GovernanceRole? governance,
  }) async {
    final groupId = roster.groupId;
    if (groupId == null || groupId.isEmpty) {
      throw StateError('RosterLog has no initialized group');
    }
    final now = _nowMs();
    final approval = ApprovalSignature.sign(
      approver: identity,
      body: ApprovalBody(
        approverDeviceId: deviceId,
        targetDeviceId: member.deviceId,
        groupId: groupId,
        ticketId: ticketId,
        sasCode: sasCode,
        approvedAtMs: now,
      ),
    );
    final event = RosterEvent.sign(
      identity: identity,
      body: RosterEventBody(
        groupId: groupId,
        seq: seq,
        actorId: deviceId,
        prevEventIds: roster.headEventIds,
        tsMs: now,
        opType: RosterOpType.memberAdd,
        memberAdd: MemberAddOp(
          member: member,
          governance: governance ?? defaultGovernanceForRole(member.role),
          approvalProof: approval,
        ),
      ),
    );
    final result = roster.applyEvent(event);
    if (result.status != RosterApplyStatus.applied) {
      throw StateError(
        'Failed to apply member_add event: ${result.reason ?? result.status.name}',
      );
    }
    await gossipRosterEvent(event);
    return event;
  }

  SyncHello _buildSyncHello() => SyncHello(
    protoVersion: protocolV3Version,
    rosterHeadIds: [
      for (final headHex in roster.headEventIds) hexToBytes(headHex),
    ],
  );

  void _emit(MeshNodeEvent event) {
    if (!_eventController.isClosed) {
      _eventController.add(event);
    }
  }

  /// Gracefully closes all peer sessions, cancels listeners, and closes the
  /// underlying [linkNode] when owned by this node.
  Future<void> close({bool sendOfflineNotice = false}) async {
    if (_closed) return;
    if (sendOfflineNotice && _peers.isNotEmpty) {
      try {
        await broadcastGoingOffline(reason: OfflineReason.quit);
      } on Object {
        // Best-effort notice before closing.
      }
    }
    _closed = true;
    _unsubscribeRevocation?.call();
    _unsubscribeRevocation = null;
    await _incomingSub?.cancel();
    _incomingSub = null;
    final sessions = _peers.values.toList();
    _peers.clear();
    for (final session in sessions) {
      await session.close();
    }
    if (ownsLinkNode) {
      await linkNode.close();
    }
    await _eventController.close();
  }
}

Uint8List _encodeJson(Map<String, Object?> json) =>
    Uint8List.fromList(utf8.encode(jsonEncode(json)));

Map<String, Object?> _decodeJsonMap(Uint8List bytes) {
  if (bytes.isEmpty) return const {};
  final decoded = jsonDecode(utf8.decode(bytes));
  return decoded is Map<String, Object?> ? decoded : const {};
}

List<String> _readStringList(Object? raw) => raw is List
    ? [
        for (final item in raw)
          if (item is String) item,
      ]
    : const [];

List<RosterEvent> _decodeRosterEvents(Object? raw) {
  if (raw is! List) return const [];
  final out = <RosterEvent>[];
  for (final item in raw) {
    if (item is Map<String, Object?>) {
      out.add(RosterEvent.fromJson(item));
    }
  }
  return out;
}
