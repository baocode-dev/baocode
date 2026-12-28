import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_link/bao_link_io.dart';
import 'package:bao_link/blob.dart' hide bytesToHex, hexToBytes;
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart' hide bytesToHex;
import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart' as pb;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../bots/bots.dart';
import '../customize/customization_store.dart';
import '../notifications/attention_host.dart';
import '../notifications/background_host_controller.dart';
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import '../remote/iroh_peer_backend.dart';
import '../remote/remote_host_broker.dart';
import '../remote/ssh_host.dart';
import '../workspace/workspace.dart';
import 'link_host.dart';
import 'link_platform_io.dart';
import 'screen_host_service.dart';
import 'v3_workspace_service.dart' hide V3RawBlobByteChannel;

/// Persists [MeshPolicyStore] permanent grants atomically to
/// `state/mesh_policy.json` with strict owner-only permissions (`0600` on POSIX,
/// user-only SID ACL on Windows) and symlink rejection.
final class MeshPolicyDiskStore {
  MeshPolicyDiskStore(this.path);

  final String path;

  /// Default policy file path under the desktop data directory.
  static String defaultPath() =>
      p.join(DataDirectory.current.stateDir, 'mesh_policy.json');

  /// Loads persisted policy state from [path], failing closed (returning an
  /// empty [MeshPolicyStore]) if the file is missing, corrupted, or a symlink.
  Future<MeshPolicyStore> load() async {
    try {
      await IoLinkPlatform.rejectSymlinkPath(path);
      final file = File(path);
      if (!await file.exists()) return MeshPolicyStore();
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return MeshPolicyStore();
      return MeshPolicyStore.decodeJson(raw);
    } on FileSystemException catch (error) {
      appEvent('mesh', 'refused mesh_policy.json load: $error');
      return MeshPolicyStore();
    } on Object catch (error) {
      appEvent('mesh', 'corrupt mesh_policy.json ignored: $error');
      return MeshPolicyStore();
    }
  }

  /// Writes only permanent grants and revocation tombstones to [path] with
  /// atomic temp-file replacement and strict owner-only permissions.
  Future<void> save(MeshPolicyStore store) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await IoLinkPlatform.rejectSymlinkPath(file.path);
    final json = store.toJson(permanentOnly: true);
    final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
    await IoLinkPlatform.writePrivateFileAtomically(file, bytes);
  }
}

/// Atomic disk-backed [RelayDirectoryCacheStore] storing `last_good_home_relay`,
/// monotonic anti-rollback version, and cached signed relay directory manifest.
final class RelayDirectoryDiskCache implements RelayDirectoryCacheStore {
  RelayDirectoryDiskCache(this.path);

  final String path;

  static String defaultPath() =>
      p.join(DataDirectory.current.stateDir, 'relay_directory.json');

  @override
  Future<RelayDirectoryState?> load() async {
    try {
      await IoLinkPlatform.rejectSymlinkPath(path);
      final file = File(path);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, Object?>) return null;
      return RelayDirectoryState.fromJson(decoded);
    } on Object catch (error) {
      appEvent('relay', 'ignored relay_directory.json: $error');
      return null;
    }
  }

  @override
  Future<void> save(RelayDirectoryState state) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await IoLinkPlatform.rejectSymlinkPath(file.path);
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(state.toJson()),
    );
    await IoLinkPlatform.writePrivateFileAtomically(file, bytes);
  }
}

/// Default empty-key verifier used when no pinned signed-directory public keys
/// are configured locally (keeps fallback relays operational while rejecting
/// any unsigned remote directory manifests).
RelayDirectoryVerifier _emptyRelayVerifier() =>
    RelayDirectoryVerifier(publicKeys: const {});

/// Unified desktop runtime coordinating Protocol v3 (`baocode/v3`), legacy
/// `baocode/link/2` fallback, and `#1130` peer-to-peer remote access over a
/// single `IrohEndpoint` / [MeshNode].
///
/// Parallel services mounted on the shared [MeshNode]:
/// 1. [V3WorkspaceService]: shared [SyncHub], [CasBlobStore], `ChatCodecV3`,
///    `IdempotencyLedger`, `InteractionArbiter`, `#1785`
///    `OrchestratorBoardStream`, and [ScreenHostService].
/// 2. [RemoteHostBroker]: `#1130` `remote.openSession`, `remote.closeSession`,
///    `remote.sshJump`, `STREAM_KIND_RAW_TUNNEL`, `STREAM_KIND_BLOB`, and
///    `#520` [RemoteActiveSessionTracker].
///
/// Single authoritative [MeshPolicyStore] + [AuthGuard] enforces least
/// privilege across all services and synchronously tears down workspace
/// streams, screen captures, remote broker sessions, raw tunnels, blob
/// transfers, and the underlying [MeshNode] connection on `revoke(peerId)`.
class DesktopV3Runtime extends ChangeNotifier implements MeshSettingsBridge {
  DesktopV3Runtime({
    required this.workspace,
    this.linkHost,
    this.customizations,
    this.bots,
    ScreenHostService? screenHost,
    SyncHub? syncHub,
    CasBlobStore? blobStore,
    V3BlobScopeAuthorizer? blobAuthorizer,
    MeshPolicyStore? policyStore,
    AuthGuard? authGuard,
    this.policyDiskStore,
    RelayDirectoryClient? relayDirectory,
    RemoteActiveSessionTracker? activeTracker,
    BackgroundHostController? backgroundHost,
    bool keepAliveInBackground = false,
    Duration goingOfflineTimeout =
        BackgroundHostController.defaultGoingOfflineTimeout,
    Future<bool> Function()? ensureTray,
    void Function(bool paused)? onRenderPaused,
    RemoteHosts? remoteHosts,
    ServerBinaryCacheResolver? serverCacheResolver,
    RemoteSessionLauncher? remoteSessionLauncher,
    this.allowedSessionsForPeer,
    this.onCapabilityRequest,
    this.onBrokerApprovalRequired,
    this.onSendMessage,
    this.onResolveInteraction,
    this.staticResourceLoader,
    this.maxServerUploadBytes = 256 * 1024 * 1024,
    this.peerServerVersion = '1.0.0',
    this.peerServerBinaryProvider,
    this.deviceName = '',
    this.os = '',
    this.appVersion = '',
    this.blobRootDir,
    this.serverCacheDir,
    int Function()? nowMs,
  }) : screenHost = screenHost ?? linkHost?.screenHost ?? ScreenHostService(),
       syncHub = syncHub ?? SyncHub(nowMs: nowMs),
       policyStore = policyStore ?? MeshPolicyStore(),
       activeTracker = activeTracker ?? RemoteActiveSessionTracker(),
       _ownsBackgroundHost = backgroundHost == null,
       _ownsActiveTracker = activeTracker == null,
       _ownsBlobStore = blobStore == null,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    this.backgroundHost =
        backgroundHost ??
        BackgroundHostController(
          keepAliveInBackground: keepAliveInBackground,
          goingOfflineTimeout: goingOfflineTimeout,
          ensureTray: ensureTray,
          onRenderPaused: onRenderPaused,
          onGoingOffline: handleGoingOffline,
          onDidWake: handleDidWake,
        );
    this.authGuard = authGuard ?? AuthGuard(store: this.policyStore);
    final resolvedAuthorizer =
        blobAuthorizer ??
        (blobStore?.authorizer is V3BlobScopeAuthorizer
            ? blobStore!.authorizer as V3BlobScopeAuthorizer
            : V3BlobScopeAuthorizer(nowMs: nowMs));
    this.blobAuthorizer = resolvedAuthorizer;
    this.blobStore =
        blobStore ??
        CasBlobStore(
          rootDir:
              blobRootDir ??
              Directory(p.join(DataDirectory.current.cacheDir, 'cas_blobs')),
          authorizer: resolvedAuthorizer,
          poolQuotas: const {
            BlobPool.avatarsIcons: 32 * 1024 * 1024,
            BlobPool.chatMedia: 256 * 1024 * 1024,
          },
        );
    this.relayDirectory =
        relayDirectory ??
        RelayDirectoryClient(
          verifier: _emptyRelayVerifier(),
          cacheStore: RelayDirectoryDiskCache(
            RelayDirectoryDiskCache.defaultPath(),
          ),
        );
    this.remoteHosts = remoteHosts ?? RemoteHosts.instance;

    _sharedBlobSession = BlobTransferSession(
      store: this.blobStore,
      uploadPolicyForPeer: _uploadPolicyForPeer,
    );
    _readOnlyBlobSession = BlobTransferSession(
      store: this.blobStore,
      uploadPolicy: _denyUploadPolicy,
      uploadPolicyForPeer: (_) => _denyUploadPolicy,
    );

    workspaceService = V3WorkspaceService(
      workspace: workspace,
      syncHub: this.syncHub,
      blobStore: this.blobStore,
      blobAuthorizer: this.blobAuthorizer,
      device: _currentDeviceInfo,
      customizations: customizations,
      bots: bots,
      screenHost: this.screenHost,
      blobUploadPolicyForPeer: _uploadPolicyForPeer,
      onSendMessage: onSendMessage,
      onResolveInteraction: onResolveInteraction,
      staticResourceLoader: staticResourceLoader,
      nowMs: nowMs,
    );

    final resolvedCacheResolver =
        serverCacheResolver ??
        ServerBinaryCacheResolver(
          cacheDir:
              serverCacheDir ??
              Directory(
                p.join(DataDirectory.current.cacheDir, 'remote_server_cache'),
              ),
          casStore: this.blobStore,
        );
    remoteBroker = RemoteHostBroker(
      authGuard: this.authGuard,
      cacheResolver: resolvedCacheResolver,
      sessionLauncher: remoteSessionLauncher ?? _defaultSessionLauncher,
      casStore: this.blobStore,
      activeTracker: this.activeTracker,
      onApprovalRequired: onBrokerApprovalRequired,
      maxServerUploadBytes: maxServerUploadBytes,
      clockMs: nowMs,
      log: (msg) => appEvent('remote-broker', msg),
    );

    peerConnector = IrohPeerConnector(
      peerFactory: _dialV3Peer,
      serverVersion: peerServerVersion,
      serverBinaryProvider: peerServerBinaryProvider,
    );
    this.remoteHosts.registerConnector(peerConnector);

    _unsubscribePolicyChange = this.policyStore.addChangeListener(
      _onPolicyChanged,
    );
    _unsubscribePolicyRevoke = this.policyStore.addRevocationListener(
      _onPolicyRevoked,
    );
  }

  final Workspace workspace;
  final LinkHost? linkHost;
  final CustomizationStore? customizations;
  final Bots? bots;
  final ScreenHostService screenHost;
  final SyncHub syncHub;
  late final V3BlobScopeAuthorizer blobAuthorizer;
  late final CasBlobStore blobStore;
  final MeshPolicyStore policyStore;
  late final AuthGuard authGuard;
  final MeshPolicyDiskStore? policyDiskStore;
  late final RelayDirectoryClient relayDirectory;
  final RemoteActiveSessionTracker activeTracker;
  late final BackgroundHostController backgroundHost;
  late final RemoteHosts remoteHosts;
  late final V3WorkspaceService workspaceService;
  late final RemoteHostBroker remoteBroker;
  late final IrohPeerConnector peerConnector;

  final Set<String>? Function(String peerId)? allowedSessionsForPeer;
  final MeshCapabilityApprovalHandler? onCapabilityRequest;
  final BrokerApprovalHandler? onBrokerApprovalRequired;
  final V3SendMessageHandler? onSendMessage;
  final V3ResolveInteractionHandler? onResolveInteraction;
  final V3StaticResourceLoader? staticResourceLoader;
  final int maxServerUploadBytes;
  final String peerServerVersion;
  final LocalServerBinaryProvider? peerServerBinaryProvider;
  final String deviceName;
  final String os;
  final String appVersion;
  final Directory? blobRootDir;
  final Directory? serverCacheDir;
  final int Function() _nowMs;

  final bool _ownsBackgroundHost;
  final bool _ownsActiveTracker;
  final bool _ownsBlobStore;

  late final BlobTransferSession _sharedBlobSession;
  late final BlobTransferSession _readOnlyBlobSession;
  late final void Function() _unsubscribePolicyChange;
  late final void Function() _unsubscribePolicyRevoke;

  final Map<String, Set<void Function()>> _blobTeardownHooks = {};
  MeshNode? _meshNode;
  StreamSubscription<MeshNodeEvent>? _meshEventsSub;
  ChannelAttentionHost? _attentionHost;
  MeshPairingSession? _currentPairingSession;
  Future<void> _savingPolicy = Future<void>.value();
  bool _initialized = false;
  bool _disposed = false;
  int _forceNetworkChangeCount = 0;

  /// Active unified [MeshNode], if a dual-ALPN [IrohLinkNode] is currently
  /// attached.
  MeshNode? get meshNode => _meshNode;

  /// Most recently created Crockford 8-char pairing session, if any.
  MeshPairingSession? get currentPairingSession => _currentPairingSession;

  @override
  String? get activePairingCode => _currentPairingSession?.formattedCode;

  @override
  int get connectedMeshPeerCount => _meshNode?.peerIds.length ?? 0;

  @override
  List<MeshPeerPolicyEntry> get meshPolicyEntries => [
    for (final policy in policySnapshots)
      MeshPeerPolicyEntry(
        peerId: policy.peerDeviceId,
        revoked: policy.revoked,
        capabilities: [
          for (final grant in policy.grants.values)
            if (grant.enabled && !grant.isExpiredAt(_nowMs())) grant.scope,
        ]..sort(),
      ),
  ];

  @override
  Future<String?> generatePairingCode() async =>
      (await startPairingOffer())?.formattedCode;

  @override
  void clearPairingCode() => clearPairingOffer();

  @override
  Future<void> revokeMeshPeer(String peerId) => revokePeer(peerId);

  /// Count of `forceNetworkChange()` triggers issued (useful for diagnostics
  /// and wake-recovery tests).
  @visibleForTesting
  int get forceNetworkChangeCount => _forceNetworkChangeCount;

  /// Initializes disk-backed CAS storage, relay directory fast-path cache,
  /// persisted `mesh_policy.json` (copied into [policyStore]), and starts
  /// [V3WorkspaceService] projections.
  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    await blobStore.init();
    await _loadPersistedPolicy();
    await relayDirectory.loadInitialHomeRelay();
    if (linkHost case final host?) {
      host.autoRelays ??= orderedAutoRelays;
    }
    workspaceService.start();
    unawaited(
      relayDirectory.selectBestRelay(probeInBackground: false).catchError((_) {
        return null;
      }),
    );
  }

  /// Ordered relay list promoting `last_good_home_relay` first for zero-probe
  /// cold start, followed by active verified directory relays (or fallbacks).
  List<String> orderedAutoRelays() {
    final ordered = <String>{
      ?relayDirectory.lastGoodHomeRelay,
      ...relayDirectory.activeRelayUrls,
    };
    return ordered.toList(growable: false);
  }

  Future<void> _loadPersistedPolicy() async {
    final disk = policyDiskStore;
    if (disk == null) return;
    final loaded = await disk.load();
    final json = loaded.toJson();
    final peers = json['peers'];
    if (peers is! Map<String, Object?>) return;
    for (final entry in peers.entries) {
      final rawPolicy = entry.value;
      if (rawPolicy is! Map<String, Object?>) continue;
      final policy = CapabilityPolicy.fromJson(rawPolicy);
      if (policy.revoked) {
        policyStore.revoke(policy.peerDeviceId, reason: 'persisted_revocation');
        continue;
      }
      for (final grant in policy.grants.values) {
        policyStore.grant(policy.peerDeviceId, grant);
      }
    }
  }

  /// Attaches a live dual-ALPN [IrohLinkNode] (either from `IoLinkPlatform` or
  /// directly in tests) and constructs the single unified [MeshNode] hosting
  /// both [V3WorkspaceService] and [RemoteHostBroker] in parallel.
  MeshNode attachLinkNode(
    LinkIdentity identity,
    IrohLinkNode node, {
    RosterLog? roster,
    PresenceTracker? presenceTracker,
    bool ownsLinkNode = false,
    void Function(NegotiatedV2Connection legacy)? onLegacyPeer,
  }) {
    final existing = _meshNode;
    if (existing != null && identical(existing.linkNode, node)) {
      return existing;
    }
    if (existing != null) {
      unawaited(detachLinkNode(existing.linkNode));
    }

    final mesh = MeshNode(
      identity: identity,
      linkNode: node,
      role: DeviceRole.desktop,
      deviceName: deviceName,
      os: os,
      appVersion: appVersion,
      roster: roster,
      presenceTracker: presenceTracker,
      policyStore: policyStore,
      authGuard: authGuard,
      relayDirectory: relayDirectory,
      onPeerAttached: _onMeshPeerAttached,
      onPeerDetached: _onMeshPeerDetached,
      onPeerSyncHello: _handleSyncHello,
      onPeerRpc: _handleRpc,
      onPeerBlobStream: _handleUnifiedBlobStream,
      onPeerRawTunnelStream: remoteBroker.handleRawTunnelStream,
      onLegacyPeer: (legacy) {
        if (onLegacyPeer != null) {
          onLegacyPeer(legacy);
        } else if (linkHost != null) {
          linkHost!.acceptLegacyConnection(legacy.connection);
        } else {
          legacy.close();
        }
      },
      onCapabilityRequest: onCapabilityRequest,
      ownsLinkNode: ownsLinkNode,
      nowMs: _nowMs,
    );

    _meshNode = mesh;
    _meshEventsSub = mesh.events.listen((_) {
      _syncConnectedDeviceCount();
    });
    _syncConnectedDeviceCount();
    notifyListeners();
    return mesh;
  }

  /// Detaches the active [MeshNode] associated with [node] and cleans up peer
  /// subscriptions without tearing down unrelated local stores.
  Future<void> detachLinkNode(IrohLinkNode node) async {
    final active = _meshNode;
    if (active == null || !identical(active.linkNode, node)) return;
    _meshNode = null;
    await _meshEventsSub?.cancel();
    _meshEventsSub = null;
    for (final peerId in active.peerIds.toList()) {
      await workspaceService.detachPeer(peerId);
    }
    await active.close(sendOfflineNotice: false);
    _syncConnectedDeviceCount();
    if (!_disposed) notifyListeners();
  }

  /// Binds native OS sleep/wake callbacks on [host] so `willSleep` emits a
  /// bounded 300ms `GoingOfflineNotice` and `didWake` refreshes network routes.
  void bindAttentionHost(ChannelAttentionHost host) {
    if (_attentionHost != null && !identical(_attentionHost, host)) {
      _unbindAttentionHost();
    }
    _attentionHost = host;
    host.onWillSleep = () => unawaited(backgroundHost.notifySystemWillSleep());
    host.onDidWake = () => unawaited(backgroundHost.notifySystemDidWake());
  }

  void _unbindAttentionHost() {
    final host = _attentionHost;
    if (host == null) return;
    host.onWillSleep = null;
    host.onDidWake = null;
    _attentionHost = null;
  }

  /// Broadcasts a signed anti-replay `GoingOfflineNotice` to all connected
  /// Mesh peers within [BackgroundHostController.goingOfflineTimeout].
  Future<void> handleGoingOffline(GoingOfflineReason reason) async {
    final mesh = _meshNode;
    if (mesh == null || mesh.isClosed || mesh.peerIds.isEmpty) return;
    final wireReason = switch (reason) {
      GoingOfflineReason.sleep => OfflineReason.sleep,
      GoingOfflineReason.quit => OfflineReason.quit,
      GoingOfflineReason.restarting => OfflineReason.restarting,
      GoingOfflineReason.networkLost => OfflineReason.networkLost,
    };
    await mesh.broadcastGoingOffline(
      reason: wireReason,
      timeout: backgroundHost.goingOfflineTimeout,
    );
  }

  /// Refreshes network routes on [linkHost] and the active [MeshNode] after
  /// OS wake from sleep and broadcasts updated presence.
  Future<void> handleDidWake() async {
    linkHost?.notifyNetworkChanged();
    final mesh = _meshNode;
    if (mesh != null && !mesh.isClosed) {
      mesh.linkNode.networkChanged();
      _forceNetworkChangeCount++;
      try {
        await mesh.linkNode.forceNetworkChange();
      } on Object catch (error) {
        appEvent('mesh', 'forceNetworkChange on wake failed: $error');
      }
      try {
        await mesh.broadcastPresence(
          backgroundHost.runState == HostRunState.onlineHeadless
              ? DeviceRunState.onlineHeadless
              : DeviceRunState.onlineInteractive,
          timeout: const Duration(seconds: 3),
        );
      } on Object catch (error) {
        appEvent('mesh', 'broadcastPresence on wake failed: $error');
      }
    }
  }

  void _syncConnectedDeviceCount() {
    final meshCount = _meshNode?.peerIds.length ?? 0;
    backgroundHost.setConnectedDeviceCount(meshCount);
  }

  // --- MeshNode dispatch ------------------------------------------------------

  void _onMeshPeerAttached(MeshPeerSession session) {
    final allowedSessions = allowedSessionsForPeer?.call(session.deviceId);
    workspaceService.attachPeer(
      session.deviceId,
      session.v3Peer,
      authGuard: authGuard,
      allowedSessions: allowedSessions,
    );
    _syncConnectedDeviceCount();
  }

  void _onMeshPeerDetached(String peerId) {
    unawaited(workspaceService.detachPeer(peerId));
    _killBlobHooks(peerId);
    _syncConnectedDeviceCount();
  }

  Future<pb.SyncHelloAck> _handleSyncHello(
    String peerId,
    pb.SyncHello hello,
    V3HandshakeContext ctx,
  ) async {
    final callbacks = workspaceService.callbacksForPeer(
      peerId,
      authGuard: authGuard,
      allowedSessions: allowedSessionsForPeer?.call(peerId),
    );
    return await callbacks.onSyncHello(hello, ctx);
  }

  Future<Uint8List> _handleRpc(String peerId, V3RpcRequest request) async {
    switch (request.method) {
      case RemoteBrokerMethods.openSession:
      case RemoteBrokerMethods.closeSession:
      case RemoteBrokerMethods.sshJump:
        return remoteBroker.handleRpc(peerId, request);
      default:
        final callbacks = workspaceService.callbacksForPeer(
          peerId,
          authGuard: authGuard,
          allowedSessions: allowedSessionsForPeer?.call(peerId),
        );
        return await callbacks.onRpc(request);
    }
  }

  /// Unified `STREAM_KIND_BLOB` handler serving both workspace CAS pools
  /// (`avatarsIcons`, `chatMedia`) and `#1130` `remoteServer` uploads under
  /// least-privilege [AuthGuard] checks and immediate revocation teardown.
  void _handleUnifiedBlobStream(String peerId, V3IncomingStream incoming) {
    if (_disposed) {
      incoming.reset();
      return;
    }
    final normalized = peerId.toLowerCase();
    final canRead =
        _isScopeAllowed(normalized, MeshScope.sessionRead) ||
        _isScopeAllowed(normalized, MeshScope.remoteHost);
    if (!canRead || incoming is! V3IncomingRawStream) {
      incoming.reset();
      return;
    }

    final stream = incoming.stream;
    void kill() => stream.reset();
    _blobTeardownHooks.putIfAbsent(normalized, () => {}).add(kill);

    final channel = V3RawBlobByteChannel(stream, prependStreamKind: true);
    final session = incoming.isEarlyData
        ? _readOnlyBlobSession
        : _sharedBlobSession;
    unawaited(
      session
          .serve(channel, peerId: normalized)
          .catchError((Object error) {
            appEvent('mesh', 'blob stream error for $normalized: $error');
            stream.reset();
          })
          .whenComplete(() {
            final hooks = _blobTeardownHooks[normalized];
            if (hooks != null) {
              hooks.remove(kill);
              if (hooks.isEmpty) _blobTeardownHooks.remove(normalized);
            }
          }),
    );
  }

  static const BlobUploadPolicy _denyUploadPolicy = BlobUploadPolicy(
    allowedPools: {},
    allowExecutable: false,
    allowUnboundedPool: false,
    maxBlobSizeBytes: 0,
  );

  BlobUploadPolicy _uploadPolicyForPeer(String peerId) {
    final normalized = peerId.toLowerCase();
    final canWorkspaceUpload = _isScopeAllowed(
      normalized,
      MeshScope.sessionInteract,
    );
    final canRemoteHost = _isScopeAllowed(normalized, MeshScope.remoteHost);
    if (!canWorkspaceUpload && !canRemoteHost) {
      return _denyUploadPolicy;
    }
    final pools = <BlobPool>{
      if (canWorkspaceUpload) ...const {
        BlobPool.avatarsIcons,
        BlobPool.chatMedia,
      },
      if (canRemoteHost) BlobPool.remoteServer,
    };
    return BlobUploadPolicy(
      allowedPools: pools,
      defaultPool: canWorkspaceUpload
          ? BlobPool.chatMedia
          : BlobPool.remoteServer,
      allowExecutable: canRemoteHost,
      allowUnboundedPool: canRemoteHost,
      maxBlobSizeBytes: canRemoteHost ? maxServerUploadBytes : null,
    );
  }

  bool _isScopeAllowed(String peerId, String scope) {
    final policy = policyStore.policyFor(peerId.toLowerCase());
    if (policy == null || policy.revoked) return false;
    final grant = policy.grants[scope];
    if (grant == null || !grant.enabled) return false;
    return !grant.isExpiredAt(_nowMs());
  }

  void _killBlobHooks(String peerId) {
    final hooks = _blobTeardownHooks.remove(peerId.toLowerCase());
    if (hooks == null) return;
    for (final hook in [...hooks]) {
      hook();
    }
    hooks.clear();
  }

  // --- Policy & Revocation ----------------------------------------------------

  void _onPolicyChanged(PolicyChangedEvent event) {
    _persistPolicySoon();
    if (!_disposed) notifyListeners();
  }

  void _onPolicyRevoked(PolicyChangedEvent event) {
    final peerId = event.peerDeviceId.toLowerCase();
    if (event.peerRevoked) {
      _killBlobHooks(peerId);
      unawaited(workspaceService.detachPeer(peerId, closePeer: true));
      unawaited(remoteBroker.revokePeer(peerId, reason: event.reason));
    } else {
      if (event.revokedCapabilities.contains(MeshScope.sessionRead) ||
          event.revokedCapabilities.contains(MeshScope.remoteHost)) {
        _killBlobHooks(peerId);
      }
      if (event.revokedCapabilities.contains(MeshScope.screenView) ||
          event.revokedCapabilities.contains(MeshScope.screenControl)) {
        unawaited(screenHost.stopForPeer(peerId));
      }
    }
    _persistPolicySoon();
    if (!_disposed) notifyListeners();
  }

  void _persistPolicySoon() {
    final disk = policyDiskStore;
    if (disk == null) return;
    _savingPolicy = _savingPolicy.then(
      (_) => disk.save(policyStore).catchError((Object error) {
        appEvent('mesh', 'save mesh_policy.json failed: $error');
      }),
    );
  }

  /// Centralized one-shot revocation killing the peer's workspace streams,
  /// screen capture, blob transfers, remote broker sessions/tunnels, active
  /// session tracker entries, and underlying [MeshNode] connection.
  Future<void> revokePeer(String peerId, {String? reason}) async {
    final normalized = peerId.toLowerCase();
    policyStore.revoke(normalized, reason: reason ?? 'user_revoked');
    _killBlobHooks(normalized);
    await Future.wait([
      workspaceService.detachPeer(normalized, closePeer: true),
      remoteBroker.revokePeer(normalized, reason: reason ?? 'user_revoked'),
    ]);
    await _savingPolicy;
    _syncConnectedDeviceCount();
    if (!_disposed) notifyListeners();
  }

  /// Snapshot of all peer policies currently tracked by [policyStore].
  List<CapabilityPolicy> get policySnapshots {
    final json = policyStore.toJson();
    final peers = json['peers'];
    if (peers is! Map<String, Object?>) return const [];
    final out = <CapabilityPolicy>[];
    for (final value in peers.values) {
      if (value is Map<String, Object?>) {
        out.add(CapabilityPolicy.fromJson(value));
      }
    }
    return out;
  }

  // --- Pairing Helpers --------------------------------------------------------

  /// Generates a fresh 8-char Crockford Base32 pairing code via the active
  /// [MeshNode] and caches it for display in the settings panel.
  Future<MeshPairingSession?> startPairingOffer({
    RendezvousClient? rendezvous,
    DeviceRoutes? routes,
  }) async {
    final mesh = _meshNode;
    if (mesh == null || mesh.isClosed) return null;
    final session = await mesh.startPairingOffer(
      rendezvous: rendezvous,
      routes: routes,
    );
    _currentPairingSession = session;
    if (!_disposed) notifyListeners();
    return session;
  }

  /// Clears any displayed pairing short code.
  void clearPairingOffer() {
    if (_currentPairingSession == null) return;
    _currentPairingSession = null;
    if (!_disposed) notifyListeners();
  }

  /// Computes the canonical 6-word/numeric v3 safety code against [peerKey].
  List<String>? safetyCodeForPeer(
    Uint8List peerKey, {
    Uint8List? localNonce,
    Uint8List? remoteNonce,
  }) {
    final mesh = _meshNode;
    if (mesh == null) return null;
    return safetyCodeV3(
      mesh.identity.publicKey,
      peerKey,
      localNonce ?? Uint8List(16),
      remoteNonce ?? Uint8List(16),
    );
  }

  // --- RemoteHosts / IrohPeerConnector bridge --------------------------------

  Future<V3Peer> _dialV3Peer(
    String peerId, {
    void Function(String message)? onProgress,
  }) async {
    final mesh = _meshNode;
    if (mesh == null || mesh.isClosed) {
      throw const V3ClosedException('Desktop MeshNode is not active');
    }
    final normalized = peerId.toLowerCase();
    final existing = mesh.peerOf(normalized);
    if (existing != null && !existing.isClosed) {
      return existing.v3Peer;
    }
    onProgress?.call('Connecting to peer $normalized over Protocol v3');
    final session = await mesh.connectPeer(
      LinkAddress(normalized, relays: orderedAutoRelays()),
    );
    if (session == null || session.isClosed) {
      throw V3ClosedException('Could not establish v3 session to $normalized');
    }
    return session.v3Peer;
  }

  DeviceInfo _currentDeviceInfo() => DeviceInfo(
    name: deviceName,
    kind: Platform.isMacOS
        ? 'mac'
        : Platform.isWindows
        ? 'windows'
        : 'linux',
    system: os,
  );

  Future<RemoteBrokerSessionHandle> _defaultSessionLauncher({
    required String peerId,
    required String sessionId,
    required String serverVersion,
    required String? binaryPath,
    required bool resume,
    required bool preferRawMux,
    required String projectRoot,
  }) {
    if (binaryPath == null || binaryPath.isEmpty) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_OFFLINE_BUNDLE_MISSING,
        'No baocode-server binary available for remote session launch',
      );
    }
    final baseDir = p.join(
      DataDirectory.current.stateDir,
      'remote_broker',
      sessionId,
    );
    return ProcessBrokerSessionHandle.start(
      sessionId: sessionId,
      serverVersion: serverVersion,
      binaryPath: binaryPath,
      dataDir: p.join(baseDir, 'data'),
      runDir: p.join(baseDir, 'run'),
      resume: resume,
      preferRawMux: preferRawMux,
    );
  }

  /// Wait for any queued policy persistence write to finish.
  @visibleForTesting
  Future<void> flushPolicy() => _savingPolicy;

  /// Tears down active services, broadcasts a bounded `GoingOfflineNotice`,
  /// flushes persisted policy state, and releases owned stores.
  @override
  Future<void> shutdown() async {
    if (_disposed) return;
    _disposed = true;
    _unbindAttentionHost();
    _unsubscribePolicyChange();
    _unsubscribePolicyRevoke();
    remoteHosts.unregisterConnector(peerConnector);
    await _meshEventsSub?.cancel();
    _meshEventsSub = null;
    for (final peerId in _blobTeardownHooks.keys.toList()) {
      _killBlobHooks(peerId);
    }
    await backgroundHost.notifyAppWillQuit();
    await remoteBroker.dispose();
    await workspaceService.dispose();
    final mesh = _meshNode;
    _meshNode = null;
    if (mesh != null) {
      await mesh.close(sendOfflineNotice: true);
    }
    relayDirectory.close();
    if (_ownsBlobStore) {
      await blobStore.close();
    }
    if (_ownsActiveTracker) {
      activeTracker.dispose();
    }
    if (_ownsBackgroundHost) {
      backgroundHost.dispose();
    }
    await _savingPolicy;
  }

  @override
  void dispose() {
    unawaited(shutdown());
    super.dispose();
  }

  /// Keeps `_sharedBlobSession` referenced for diagnostics and future direct
  /// framing entry points.
  BlobTransferSession get sharedBlobSession => _sharedBlobSession;
}
