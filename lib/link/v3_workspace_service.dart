import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/blob.dart' hide bytesToHex, hexToBytes;
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart' hide bytesToHex;
import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart' as proto;

import '../bots/bots.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart' show ComposerMessage, UserPlace;
import '../customize/customization_store.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../orchestrator/orchestrator_board.dart' as orch;
import '../orchestrator/orchestrator_runtime.dart' show OrchestratorRuntime;
import '../workspace/workspace.dart';
import 'chat_codec.dart';
import 'interaction_codec.dart';
import 'screen_host_service.dart';
import 'workspace_bridge.dart';

/// Well-known push subscription IDs carried on `STREAM_KIND_PUSH`.
abstract final class V3PushSubscriptions {
  static const int catalog = 1;
  static const int session = 2;
  static const int board = 3;
  static const int presence = 4;
  static const int interaction = 5;
  static const int legacyEvent = 6;
}

/// Fail-closed [BlobScopeAuthorizer] backed by explicit per-peer session and
/// catalog grants.
///
/// Holding a `BlobRef.sha256` never grants access on its own. Unauthorized
/// peers always fail closed so `blob.stat` reports `missing` and `blob.get`
/// returns `not_found`.
class V3BlobScopeAuthorizer implements BlobScopeAuthorizer {
  final Set<String> _catalogBlobs = {};
  final Map<String, Set<String>> _sessionBlobs = {};
  final Map<String, Set<String>?> _peerAllowedSessions = {};
  final Map<String, Set<String>> _peerDirectBlobs = {};
  final Map<String, AuthGuard> _peerAuthGuards = {};
  final Set<String> _revokedPeers = {};
  final int Function() _nowMs;

  V3BlobScopeAuthorizer({int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static String _normPeer(String peerId) => peerId.toLowerCase();

  /// Registers a catalog-level blob hash (such as an avatar or project icon)
  /// readable by any authorized non-revoked peer.
  void registerCatalogBlob(String sha256) {
    if (isValidSha256Hex(sha256)) {
      _catalogBlobs.add(sha256);
    }
  }

  /// Registers a blob hash belonging to [sessionId].
  void registerSessionBlob(String sessionId, String sha256) {
    if (sessionId.isEmpty || !isValidSha256Hex(sha256)) return;
    _sessionBlobs.putIfAbsent(sessionId, () => <String>{}).add(sha256);
  }

  /// Returns the registered blob hashes for [sessionId].
  Set<String> blobsForSession(String sessionId) =>
      Set.unmodifiable(_sessionBlobs[sessionId] ?? const <String>{});

  /// Grants [peerId] access to [allowedSessions] (or all sessions when
  /// [allowedSessions] is `null`).
  ///
  /// Passing [authGuard] enforces non-revoked policy and non-expired
  /// `session.read` permission on every access check without consuming `once`
  /// grants.
  void grantPeer(
    String peerId, {
    Set<String>? allowedSessions,
    AuthGuard? authGuard,
  }) {
    final id = _normPeer(peerId);
    _revokedPeers.remove(id);
    _peerAllowedSessions[id] = allowedSessions == null
        ? null
        : Set<String>.from(allowedSessions);
    if (authGuard != null) {
      _peerAuthGuards[id] = authGuard;
    }
  }

  /// Adds [sessionId] to [peerId]'s allowed session set if [peerId] is
  /// currently granted scoped access.
  void allowPeerSession(String peerId, String sessionId) {
    final id = _normPeer(peerId);
    if (_revokedPeers.contains(id) || !_peerAllowedSessions.containsKey(id)) {
      return;
    }
    final existing = _peerAllowedSessions[id];
    if (existing != null) {
      existing.add(sessionId);
    }
  }

  /// Grants [peerId] direct read access to a single [sha256] hash.
  void grantPeerBlob(String peerId, String sha256) {
    final id = _normPeer(peerId);
    if (_revokedPeers.contains(id) || !isValidSha256Hex(sha256)) return;
    _peerDirectBlobs.putIfAbsent(id, () => <String>{}).add(sha256);
  }

  /// Removes all grants for [peerId] and marks it revoked.
  void revokePeer(String peerId) {
    final id = _normPeer(peerId);
    _revokedPeers.add(id);
    _peerAllowedSessions.remove(id);
    _peerDirectBlobs.remove(id);
    _peerAuthGuards.remove(id);
  }

  /// Clears tracked blob hashes for a deleted or reset session.
  void clearSession(String sessionId) {
    _sessionBlobs.remove(sessionId);
  }

  bool _policyAllowsRead(String peerId) {
    final guard = _peerAuthGuards[peerId];
    if (guard == null) return true;
    final policy = guard.store.policyFor(peerId);
    if (policy == null || policy.revoked) return false;
    final grant = policy.grants[MeshScope.sessionRead];
    if (grant == null || !grant.enabled) return false;
    if (grant.isExpiredAt(_nowMs())) return false;
    return true;
  }

  @override
  bool canAccess(String peerId, String sha256) {
    if (peerId.isEmpty || !isValidSha256Hex(sha256)) return false;
    final id = _normPeer(peerId);
    if (_revokedPeers.contains(id)) return false;
    if (!_policyAllowsRead(id)) return false;
    if (_peerDirectBlobs[id]?.contains(sha256) == true) return true;
    if (!_peerAllowedSessions.containsKey(id)) return false;
    if (_catalogBlobs.contains(sha256)) return true;

    final allowedSessions = _peerAllowedSessions[id];
    if (allowedSessions == null) {
      for (final hashes in _sessionBlobs.values) {
        if (hashes.contains(sha256)) return true;
      }
      return false;
    }
    for (final sessionId in allowedSessions) {
      if (_sessionBlobs[sessionId]?.contains(sha256) == true) return true;
    }
    return false;
  }
}

/// Callback bundle returned by [V3WorkspaceService.callbacksForPeer] for
/// callers constructing [V3Peer] externally.
final class V3PeerCallbacks {
  const V3PeerCallbacks({
    required this.onSyncHello,
    required this.onRpc,
    required this.onBlobStream,
  });

  final V3SyncHelloHandler onSyncHello;
  final V3RpcHandler onRpc;
  final void Function(V3IncomingStream stream) onBlobStream;
}

/// Callback invoked when `session.send` wins idempotency admission.
typedef V3SendMessageHandler = Future<String?> Function(
  String peerId,
  String sessionId,
  Map<String, Object?> params,
);

/// Callback invoked when `interaction.respond` wins First-Writer-Wins
/// arbitration (`#520`).
typedef V3ResolveInteractionHandler = Future<void> Function(
  String peerId,
  String sessionId,
  String interactionId,
  Map<String, Object?> params,
);

/// Callback invoked when a client requests a static catalog payload on miss.
typedef V3StaticResourceLoader = FutureOr<Object?> Function(
  StaticResourceKind kind,
);

/// Callback invoked for non-v3-native workspace JSON-RPC methods forwarded
/// from [V3WorkspaceService] (for example to `WorkspaceBridge.handle`).
typedef V3WorkspaceRpcFallback = Future<Object?> Function(
  String peerId,
  String method,
  Map<String, Object?> params,
);

/// Desktop Protocol v3 unified service wiring [Workspace] projections,
/// [SyncHub], [CasBlobStore], [AuthGuard], and [V3Peer] sessions together.
///
/// Design invariants:
/// - Single host-shared [SyncHub] encodes each delta once and fans it out to
///   all subscribed peers in `O(1)` encoding cost.
/// - `ChatCodecV3` strips heavy images, > 4 KiB outputs, > 80 line diffs,
///   deep subagent histories, and avatars/icons into [CasBlobStore] and emits
///   compact `BlobRef` handles.
/// - 0-RTT early data strictly allows read-only `SyncHello`, `sync.catalog`,
///   and `session.sync(readOnly: true)` and rejects all mutating RPCs.
/// - Mutations pass through [IdempotencyLedger] `(peerId, clientOpId)` and
///   [InteractionArbiter] First-Writer-Wins (`#520`).
/// - `STREAM_KIND_BLOB` enforces per-peer [V3BlobScopeAuthorizer] (fail-closed)
///   and minimal [BlobUploadPolicy].
class V3WorkspaceService {
  V3WorkspaceService({
    required this.workspace,
    required this.syncHub,
    required this.blobStore,
    V3BlobScopeAuthorizer? blobAuthorizer,
    this.device,
    this.branchOf,
    this.customizations,
    this.bots,
    this.screenHost,
    this.blobUploadPolicy = const BlobUploadPolicy(),
    this.blobUploadPolicyForPeer,
    this.onSendMessage,
    this.onResolveInteraction,
    this.staticResourceLoader,
    this.fallbackRpcHandler,
    this.onPeerAwayChanged,
    this.throttle = const Duration(milliseconds: 100),
    int Function()? nowMs,
  }) : blobAuthorizer = _resolveAuthorizer(blobStore, blobAuthorizer),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
       _blobTransfer = BlobTransferSession(
         store: blobStore,
         uploadPolicy: blobUploadPolicy,
         uploadPolicyForPeer: blobUploadPolicyForPeer,
       ),
       _blobTransferReadOnly = BlobTransferSession(
         store: blobStore,
         uploadPolicy: _denyBlobUploadPolicy,
         uploadPolicyForPeer: (_) => _denyBlobUploadPolicy,
       );

  static const BlobUploadPolicy _denyBlobUploadPolicy = BlobUploadPolicy(
    allowedPools: {},
    allowExecutable: false,
    allowUnboundedPool: false,
    maxBlobSizeBytes: 0,
  );

  static V3BlobScopeAuthorizer _resolveAuthorizer(
    CasBlobStore blobStore,
    V3BlobScopeAuthorizer? supplied,
  ) {
    if (supplied != null) {
      if (!identical(supplied, blobStore.authorizer)) {
        throw ArgumentError.value(
          supplied,
          'blobAuthorizer',
          'must be the exact same instance as blobStore.authorizer',
        );
      }
      return supplied;
    }
    if (blobStore.authorizer is V3BlobScopeAuthorizer) {
      return blobStore.authorizer as V3BlobScopeAuthorizer;
    }
    throw ArgumentError.value(
      blobStore.authorizer,
      'blobStore.authorizer',
      'must be a V3BlobScopeAuthorizer',
    );
  }

  final Workspace workspace;
  final SyncHub syncHub;
  final CasBlobStore blobStore;
  final V3BlobScopeAuthorizer blobAuthorizer;
  final DeviceInfo Function()? device;
  final String? Function(Project project)? branchOf;
  final CustomizationStore? customizations;
  final Bots? bots;
  final ScreenHostService? screenHost;
  final BlobUploadPolicy blobUploadPolicy;
  final BlobUploadPolicy Function(String peerId)? blobUploadPolicyForPeer;
  final V3SendMessageHandler? onSendMessage;
  final V3ResolveInteractionHandler? onResolveInteraction;
  final V3StaticResourceLoader? staticResourceLoader;
  final V3WorkspaceRpcFallback? fallbackRpcHandler;
  final void Function(String peerId, bool away)? onPeerAwayChanged;
  final Duration throttle;
  final int Function() _nowMs;
  final BlobTransferSession _blobTransfer;
  final BlobTransferSession _blobTransferReadOnly;

  final Map<String, _AttachedV3Peer> _peers = {};
  final Map<String, String> _avatarHashByKey = {};
  final Map<String, String> _sessionByInteraction = {};
  final Set<String> _knownSessions = {};
  final Set<String> _knownBoards = {};
  final Map<String, _WatchedBoard> _watchedBoards = {};
  final Set<String> _projectedBoardKeys = {};
  CatalogScreenCapability? _lastScreenCapability;
  Future<int>? _activeProjection;
  bool _reprojectPending = false;
  Timer? _catalogTimer;
  bool _started = false;
  bool _disposed = false;

  /// Number of currently attached peers.
  int get attachedPeerCount => _peers.length;

  /// IDs of currently attached peers.
  List<String> get attachedPeerIds => List.unmodifiable(_peers.keys);

  /// Starts listening to workspace, bot, group, and screen-host updates and
  /// performs an initial catalog projection.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    workspace.addListener(_scheduleCatalogProjection);
    bots?.addListener(_scheduleCatalogProjection);
    bots?.groups.addListener(_scheduleCatalogProjection);
    screenHost?.addListener(_scheduleCatalogProjection);
    unawaited(projectCatalog());
  }

  /// Disposes listeners and detaches all connected peers.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _catalogTimer?.cancel();
    _catalogTimer = null;
    for (final watched in _watchedBoards.values.toList()) {
      watched.dispose();
    }
    _watchedBoards.clear();
    _projectedBoardKeys.clear();
    if (_started) {
      workspace.removeListener(_scheduleCatalogProjection);
      bots?.removeListener(_scheduleCatalogProjection);
      bots?.groups.removeListener(_scheduleCatalogProjection);
      screenHost?.removeListener(_scheduleCatalogProjection);
    }
    final peerIds = _peers.keys.toList();
    for (final peerId in peerIds) {
      await detachPeer(peerId);
    }
  }

  void _scheduleCatalogProjection() {
    if (_disposed || _catalogTimer != null) return;
    _catalogTimer = Timer(throttle, () {
      _catalogTimer = null;
      if (!_disposed) {
        unawaited(projectCatalog());
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Host-to-SyncHub Projections
  // ---------------------------------------------------------------------------

  /// Registers an authoritative pending interaction-to-session mapping so
  /// `interaction.respond` and resolution broadcasts enforce strict
  /// `allowedSessions` isolation.
  void registerPendingInteraction(String interactionId, String sessionId) {
    if (interactionId.isEmpty || sessionId.isEmpty) return;
    _knownSessions.add(sessionId);
    _sessionByInteraction[interactionId] = sessionId;
    syncHub.interactions.registerPending(interactionId, sessionId: sessionId);
  }

  /// Marks [sessionId] as an existing session visible to read-only queries.
  void registerSession(String sessionId) {
    if (sessionId.isNotEmpty) {
      _knownSessions.add(sessionId);
    }
  }

  /// Marks [boardKey] as an existing Orchestrator board visible to read-only
  /// queries.
  void registerBoard(String boardKey) {
    if (boardKey.isNotEmpty) {
      _knownBoards.add(boardKey);
    }
  }

  /// Projects current [Workspace], [Bots], [BotGroups], and [ScreenHostService]
  /// metadata into [SyncHub.catalog] and publishes only changed deltas.
  ///
  /// Concurrent calls are serialized so async avatar writes never interleave
  /// catalog operations.
  ///
  /// Avatars and icons are stored once into [BlobPool.avatarsIcons] and
  /// referenced by `sha256` handle rather than embedded as raw bytes.
  Future<int> projectCatalog() async {
    if (_disposed) return 0;
    final inFlight = _activeProjection;
    if (inFlight != null) {
      _reprojectPending = true;
      return inFlight;
    }
    final completer = Completer<int>();
    _activeProjection = completer.future;
    var totalEmitted = 0;
    try {
      do {
        _reprojectPending = false;
        totalEmitted += await _projectCatalogOnce();
      } while (_reprojectPending && !_disposed);
      completer.complete(totalEmitted);
    } on Object catch (error, stack) {
      completer.completeError(error, stack);
    } finally {
      _activeProjection = null;
    }
    return completer.future;
  }

  Future<int> _projectCatalogOnce() async {
    if (_disposed) return 0;
    var emitted = 0;
    final catalog = syncHub.catalog;
    final now = _nowMs();

    final projects = workspace.sidebarProjects;
    final liveProjectIds = <String>{};
    for (final project in projects) {
      liveProjectIds.add(project.path);
      final branch = branchOf?.call(project) ?? '';
      final pinned = workspace.isPinnedProject(project);
      final existing = catalog.projects[project.path];
      if (existing == null ||
          existing.name != project.name ||
          existing.path != project.root ||
          existing.branch != branch ||
          existing.pinned != pinned) {
        final op = catalog.upsertProject(
          CatalogProject(
            id: project.path,
            name: project.name,
            path: project.root,
            branch: branch,
            pinned: pinned,
            rev: (existing?.rev ?? 0) + 1,
          ),
          tsMs: now,
        );
        syncHub.publishCatalogOp(op);
        emitted++;
      }
    }
    for (final staleId in catalog.projects.keys.toList()) {
      if (!liveProjectIds.contains(staleId)) {
        final op = catalog.removeProject(staleId, tsMs: now);
        if (op != null) {
          syncHub.publishCatalogOp(op);
          emitted++;
        }
      }
    }

    final listedProjects = projects.toSet();
    final threads = [
      for (final thread in workspace.threads)
        if (!thread.archived &&
            listedProjects.contains(thread.project) &&
            workspace.listsInSidebar(thread))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final l10n = workspace.l10n();
    final liveSessionIds = <String>{};
    for (final thread in threads.take(WorkspaceBridge.maxSessions)) {
      final sessionId = WorkspaceBridge.idOf(thread);
      liveSessionIds.add(sessionId);
      _knownSessions.add(sessionId);
      final title = thread.localizedTitle(l10n);
      final updatedAtMs = thread.updatedAt.millisecondsSinceEpoch;
      final status = _catalogSessionStatus(
        WorkspaceBridge.sessionStatusOf(thread),
      );
      final unread = thread.status == ThreadStatus.unread;
      final modelId = thread.isOpen
          ? (thread.session.selected(KernelChoiceKind.model) ?? '')
          : '';
      final modeId = thread.isOpen
          ? (WorkspaceBridge.wireModeOf(thread.session) ?? '')
          : '';
      final permMode = thread.isOpen
          ? (thread.session.selected(KernelChoiceKind.permission) ?? '')
          : '';
      final alias = WorkspaceBridge.aliasOf(thread) ?? '';
      final pending = thread.pendingInteraction;
      if (pending != null) {
        registerPendingInteraction(pending.id, sessionId);
      }

      final existing = catalog.sessions[sessionId];
      if (existing == null ||
          existing.alias != alias ||
          existing.projectId != thread.project.path ||
          existing.title != title ||
          existing.updatedAtMs != updatedAtMs ||
          existing.status != status ||
          existing.unread != unread ||
          existing.pinned != thread.pinned ||
          existing.modelId != modelId ||
          existing.modeId != modeId ||
          existing.permissionMode != permMode) {
        final op = catalog.upsertSession(
          CatalogSessionSummary(
            id: sessionId,
            alias: alias,
            projectId: thread.project.path,
            title: title,
            updatedAtMs: updatedAtMs,
            status: status,
            unread: unread,
            pinned: thread.pinned,
            modelId: modelId,
            modeId: modeId,
            permissionMode: permMode,
            readWatermark: existing?.readWatermark ?? 0,
            headSeq: existing?.headSeq ?? 0,
            rev: (existing?.rev ?? 0) + 1,
          ),
          tsMs: now,
        );
        syncHub.publishCatalogOp(op);
        emitted++;
      }
    }
    for (final staleId in catalog.sessions.keys.toList()) {
      if (!liveSessionIds.contains(staleId)) {
        final op = catalog.removeSession(staleId, tsMs: now);
        if (op != null) {
          syncHub.publishCatalogOp(op);
          emitted++;
        }
      }
    }

    if (bots case final bots?) {
      final liveBotIds = <String>{};
      for (final bot in bots.bots) {
        liveBotIds.add(bot.id);
        final avatarImage = bots.avatarImage(bot);
        String avatarEtag = '';
        if (avatarImage != null) {
          final cacheKey = 'bot:${bot.id}:${bot.avatar}';
          final existingHash = _avatarHashByKey[cacheKey];
          if (existingHash != null) {
            avatarEtag = existingHash;
          } else {
            final ref = await ChatCodecV3.storeAvatarOrIcon(
              blobStore,
              avatarImage.bytes,
              mime: avatarImage.type,
              filename: '${bot.id}-avatar',
              onBlob: (r) => blobAuthorizer.registerCatalogBlob(r.sha256),
            );
            avatarEtag = ref.sha256;
            _avatarHashByKey[cacheKey] = avatarEtag;
          }
        }
        final summary = bots.summary(bot);
        final sessionId = summary.thread == null
            ? ''
            : WorkspaceBridge.idOf(summary.thread!);
        final status = summary.typing ? 'typing' : 'idle';
        final lastLine = summary.lastLine ?? '';
        final updatedAtMs = summary.chattedAt?.millisecondsSinceEpoch ?? 0;
        final existing = catalog.bots[bot.id];
        if (existing == null ||
            existing.name != bot.name ||
            existing.sessionId != sessionId ||
            existing.status != status ||
            existing.unread != summary.unread ||
            existing.lastLine != lastLine ||
            existing.updatedAtMs != updatedAtMs ||
            existing.personaEtag != avatarEtag) {
          final op = catalog.upsertBot(
            CatalogBotSummary(
              id: bot.id,
              name: bot.name,
              sessionId: sessionId,
              status: status,
              unread: summary.unread,
              lastLine: lastLine,
              updatedAtMs: updatedAtMs,
              personaEtag: avatarEtag,
              rev: (existing?.rev ?? 0) + 1,
            ),
            tsMs: now,
          );
          syncHub.publishCatalogOp(op);
          emitted++;
        }
      }
      for (final staleId in catalog.bots.keys.toList()) {
        if (!liveBotIds.contains(staleId)) {
          final op = catalog.removeBot(staleId, tsMs: now);
          if (op != null) {
            syncHub.publishCatalogOp(op);
            emitted++;
          }
        }
      }

      final groups = bots.groups;
      final liveGroupIds = <String>{};
      for (final group in groups.groups) {
        liveGroupIds.add(group.id);
        final last = groups.messages(group.id).lastOrNull;
        final headSeq = last?.seq ?? 0;
        final updatedAtMs =
            (last?.at ?? group.created)?.millisecondsSinceEpoch ?? 0;
        final unread = groups.unread(group.id);
        final existing = catalog.groups[group.id];
        if (existing == null ||
            existing.name != group.name ||
            existing.headSeq != headSeq ||
            existing.unread != unread ||
            existing.updatedAtMs != updatedAtMs ||
            !_listEquals(existing.memberBotIds, group.members)) {
          final op = catalog.upsertGroup(
            CatalogGroupSummary(
              id: group.id,
              name: group.name,
              memberBotIds: List<String>.unmodifiable(group.members),
              unread: unread,
              readWatermark: existing?.readWatermark ?? 0,
              headSeq: headSeq,
              updatedAtMs: updatedAtMs,
              rulesEtag: existing?.rulesEtag ?? '',
              rev: (existing?.rev ?? 0) + 1,
            ),
            tsMs: now,
          );
          syncHub.publishCatalogOp(op);
          emitted++;
        }
      }
      for (final staleId in catalog.groups.keys.toList()) {
        if (!liveGroupIds.contains(staleId)) {
          final op = catalog.removeGroup(staleId, tsMs: now);
          if (op != null) {
            syncHub.publishCatalogOp(op);
            emitted++;
          }
        }
      }
    }

    final screenCap = WorkspaceBridge.catalogScreenCapabilityOf(screenHost);
    if (screenCap != null && !_sameScreenCapability(screenCap)) {
      _lastScreenCapability = screenCap;
      final op = catalog.updateScreenCapability(screenCap, tsMs: now);
      syncHub.publishCatalogOp(op);
      emitted++;
    }

    emitted += _projectOrchestratorBoards(now);

    return emitted;
  }

  /// Projects live [OrchestratorRuntime] boards on open workspace threads into
  /// [SyncHub.catalog], [SyncHub.boardStream], and `sync.board_snapshot`
  /// pushes, attaching listeners so board events and live worker activity
  /// stream in real time.
  int _projectOrchestratorBoards(int now) {
    var emitted = 0;
    final catalog = syncHub.catalog;
    final liveBoardKeys = <String>{};

    for (final thread in workspace.threads) {
      if (thread.archived || !thread.isOpen) continue;
      final runtime = thread.session.orchestratorOrNull;
      if (runtime == null) continue;
      if (!runtime.isEnabled && !runtime.hasActivity) continue;
      final sessionId = WorkspaceBridge.idOf(thread);
      final boardKey = runtime.boardKey;
      liveBoardKeys.add(boardKey);
      _knownBoards.add(boardKey);
      final watched = _ensureWatchedBoard(sessionId, runtime);
      _syncWatchedBoard(watched, emitSnapshot: true);

      final snap = runtime.snapshot;
      final active = runtime.isEnabled || !snap.closed;
      final lastMsgMs = snap.messages.isEmpty
          ? 0
          : snap.messages.last.ts.millisecondsSinceEpoch;
      final updatedAtMs = lastMsgMs > 0
          ? lastMsgMs
          : thread.updatedAt.millisecondsSinceEpoch;
      final existing = catalog.boards[boardKey];
      if (existing == null ||
          existing.sessionId != sessionId ||
          existing.title != snap.title ||
          existing.headSeq != snap.head ||
          existing.active != active) {
        final op = catalog.upsertBoard(
          CatalogBoardSummary(
            boardKey: boardKey,
            sessionId: sessionId,
            title: snap.title,
            headSeq: snap.head,
            updatedAtMs: updatedAtMs,
            active: active,
          ),
          tsMs: now,
        );
        syncHub.publishCatalogOp(op);
        _projectedBoardKeys.add(boardKey);
        emitted++;
      }
    }

    for (final staleKey in _watchedBoards.keys.toList()) {
      if (!liveBoardKeys.contains(staleKey)) {
        _watchedBoards.remove(staleKey)?.dispose();
      }
    }
    for (final staleKey in _projectedBoardKeys.toList()) {
      if (!liveBoardKeys.contains(staleKey)) {
        _projectedBoardKeys.remove(staleKey);
        final op = catalog.removeBoard(staleKey, tsMs: now);
        if (op != null) {
          syncHub.publishCatalogOp(op);
          emitted++;
        }
      }
    }

    return emitted;
  }

  _WatchedBoard _ensureWatchedBoard(
    String sessionId,
    OrchestratorRuntime runtime,
  ) {
    final boardKey = runtime.boardKey;
    final existing = _watchedBoards[boardKey];
    if (existing != null && identical(existing.runtime, runtime)) {
      existing.sessionId = sessionId;
      return existing;
    }
    existing?.dispose();
    late final _WatchedBoard watched;
    watched = _WatchedBoard(
      boardKey: boardKey,
      sessionId: sessionId,
      runtime: runtime,
      onChanged: () => _scheduleBoardSync(watched),
    );
    _watchedBoards[boardKey] = watched;
    return watched;
  }

  void _scheduleBoardSync(_WatchedBoard watched) {
    if (_disposed || watched.disposed) return;
    if (watched.timer != null) return;
    watched.timer = Timer(throttle, () {
      watched.timer = null;
      if (_disposed || watched.disposed) return;
      _syncWatchedBoard(watched, emitSnapshot: true);
      _scheduleCatalogProjection();
    });
  }

  void _syncWatchedBoard(_WatchedBoard watched, {required bool emitSnapshot}) {
    if (_disposed || watched.disposed) return;
    final runtime = watched.runtime;
    final boardKey = runtime.boardKey;
    _knownBoards.add(boardKey);

    for (final event in runtime.events) {
      if (event.seq <= watched.lastProjectedSeq) continue;
      watched.lastProjectedSeq = event.seq;
      publishBoardEvent(
        boardKey: boardKey,
        type: _wireBoardEventType(event.type),
        payload: _encodeBoardEventPayload(event),
        tsMs: event.ts.millisecondsSinceEpoch,
      );
    }

    final snap = runtime.snapshot;
    final now = _nowMs();
    for (final m in snap.members) {
      final rawSid = m.sessionId?.trim();
      final phoneSid = (rawSid == null || rawSid.isEmpty)
          ? ''
          : WorkspaceBridge.phoneSessionOf(workspace, rawSid);
      final sig = '$phoneSid|${m.status.name}|${m.currentActivity}';
      if (watched.lastPresenceSig[m.name] == sig) continue;
      watched.lastPresenceSig[m.name] = sig;
      publishBoardPresence(
        MemberPresence(
          boardKey: boardKey,
          memberName: m.name,
          sessionId: phoneSid,
          status: _wireLiveStatus(m.status),
          activeTool: m.currentActivity,
          updatedAtMs: now,
        ),
      );
    }

    if (!emitSnapshot) return;
    final snapshotMap = WorkspaceBridge.encodeOrchestratorBoard(
      workspace,
      sessionId: watched.sessionId,
      runtime: runtime,
    );
    final encoded = jsonEncode({'kind': 'board_snapshot', ...snapshotMap});
    if (watched.lastSnapshotEncoded == encoded) return;
    watched.lastSnapshotEncoded = encoded;
    final bytes = Uint8List.fromList(utf8.encode(encoded));
    for (final attached in _peers.values) {
      if (attached.away) continue;
      final allowed = attached.allowedSessions;
      if (allowed != null &&
          !allowed.contains(watched.sessionId) &&
          !allowed.contains(boardKey)) {
        continue;
      }
      attached.enqueuePush(
        V3PushSubscriptions.board,
        bytes,
        method: 'sync.board_snapshot',
      );
    }
  }

  static OrchestratorEventType _wireBoardEventType(
    orch.OrchestratorEventType type,
  ) => switch (type) {
    orch.OrchestratorEventType.title => OrchestratorEventType.title,
    orch.OrchestratorEventType.spawn => OrchestratorEventType.spawn,
    orch.OrchestratorEventType.post => OrchestratorEventType.post,
    orch.OrchestratorEventType.model => OrchestratorEventType.model,
    orch.OrchestratorEventType.pause => OrchestratorEventType.pause,
    orch.OrchestratorEventType.resume => OrchestratorEventType.resume,
    orch.OrchestratorEventType.merge => OrchestratorEventType.merge,
    orch.OrchestratorEventType.kill => OrchestratorEventType.kill,
    orch.OrchestratorEventType.close => OrchestratorEventType.close,
  };

  static OrchestratorLiveStatus _wireLiveStatus(
    orch.OrchestratorLiveStatus status,
  ) => switch (status) {
    orch.OrchestratorLiveStatus.working => OrchestratorLiveStatus.working,
    orch.OrchestratorLiveStatus.waiting => OrchestratorLiveStatus.waiting,
    orch.OrchestratorLiveStatus.stopped => OrchestratorLiveStatus.stopped,
    orch.OrchestratorLiveStatus.killed => OrchestratorLiveStatus.killed,
  };

  Map<String, Object?> _encodeBoardEventPayload(orch.OrchestratorEvent event) {
    final rawSid = event.sessionId?.trim();
    final phoneSid = (rawSid == null || rawSid.isEmpty)
        ? null
        : WorkspaceBridge.phoneSessionOf(workspace, rawSid);
    return {
      'title': ?event.title,
      'name': ?event.name,
      'sessionId': ?phoneSid,
      'agent': ?event.agent,
      'model': ?event.model,
      'effort': ?event.effort,
      'worktreeBranch': ?event.worktreeBranch,
      if (event.filesOwned.isNotEmpty) 'filesOwned': event.filesOwned,
      'brief': ?event.brief,
      'from': ?event.from,
      'text': ?event.text,
      if (event.mentions.isNotEmpty) 'mentions': event.mentions,
      if (event.isAll) 'isAll': true,
      if (event.isDone) 'isDone': true,
      if (event.adopted) 'adopted': true,
      'reason': ?event.reason,
      'summary': ?event.summary,
      'broadcastTargets': ?event.broadcastTargets,
    };
  }

  /// Stores a project/bot avatar or icon into [BlobPool.avatarsIcons] and
  /// registers it in [blobAuthorizer] so it is referenced solely by `sha256`.
  Future<BlobRef> storeAvatarOrIcon(
    Uint8List bytes, {
    required String mime,
    int? width,
    int? height,
    Uint8List? thumb,
    String? filename,
  }) => ChatCodecV3.storeAvatarOrIcon(
    blobStore,
    bytes,
    mime: mime,
    width: width,
    height: height,
    thumb: thumb,
    filename: filename,
    onBlob: (ref) => blobAuthorizer.registerCatalogBlob(ref.sha256),
  );

  /// Updates a static catalog resource (models/choices, personas, group rules,
  /// icons, extensions) in [StaticEtagRegistry] and emits an invalidation op
  /// only when [etag] changed.
  bool updateStaticResource(
    StaticResourceKind kind,
    String etag, {
    Object? payload,
  }) {
    final op = syncHub.catalog.invalidateStaticResource(
      kind,
      etag,
      payload: payload,
      tsMs: _nowMs(),
    );
    if (op == null) return false;
    syncHub.publishCatalogOp(op);
    return true;
  }

  /// Encodes [item] through [ChatCodecV3], registers all offloaded `BlobRef`s
  /// under [sessionId] in [blobAuthorizer], appends/patches it inside
  /// [SyncHub.sessionEngine], and fans out deltas to subscribed peers.
  Future<List<SessionDeltaOp>> projectSessionItem({
    required String sessionId,
    required String itemId,
    required String turnId,
    required ChatItem item,
    SyncChatRole? role,
    bool mutableTail = false,
    Uint8List? clientOpId,
    int? createdAtMs,
    int? finishedAtMs,
  }) async {
    final blobRefs = <Map<String, Object?>>[];
    final encoded = await ChatCodecV3.encodeItem(
      item,
      blobStore: blobStore,
      session: (id) => WorkspaceBridge.phoneSessionOf(workspace, id),
      onBlob: (ref) {
        blobAuthorizer.registerSessionBlob(sessionId, ref.sha256);
        blobRefs.add(ref.toJson());
      },
    );

    final record = ChatItemRecord(
      itemId: itemId,
      seq: 0,
      turnId: turnId,
      role: role ?? _roleOf(item),
      createdAtMs: createdAtMs ?? _nowMs(),
      finishedAtMs: finishedAtMs ?? 0,
      mutableTail: mutableTail,
      fields: _extractTextFields(item, encoded),
      metadata: {'v3': encoded, if (blobRefs.isNotEmpty) 'blobRefs': blobRefs},
      clientOpId: clientOpId,
    );

    _knownSessions.add(sessionId);
    final engine = syncHub.sessionEngine(sessionId);
    final ops = engine.appendItem(record, tsMs: _nowMs());
    for (final op in ops) {
      syncHub.publishSessionEvent(op);
    }
    return ops;
  }

  /// Appends and fans out an `#1785` Orchestrator board event to subscribed
  /// peers.
  OrchestratorEvent publishBoardEvent({
    required String boardKey,
    required OrchestratorEventType type,
    Map<String, Object?> payload = const {},
    String clientOpId = '',
    int? tsMs,
  }) {
    _knownBoards.add(boardKey);
    return syncHub.appendAndPublishBoardEvent(
      boardKey: boardKey,
      type: type,
      payload: payload,
      clientOpId: clientOpId,
      tsMs: tsMs ?? _nowMs(),
    );
  }

  /// Publishes an ephemeral `#1785` member presence update (never persisted,
  /// never queued for away peers).
  void publishBoardPresence(MemberPresence presence) {
    _knownBoards.add(presence.boardKey);
    syncHub.publishPresence(presence);
  }

  /// Enqueues a legacy bridge event (`state`, `session`, `earlier`, `group`,
  /// `output`, `resync`, `unpaired`, etc.) onto [peerId]'s `STREAM_KIND_PUSH`
  /// stream using [V3PushSubscriptions.legacyEvent] (`6`), method
  /// `'legacy.event'`, and UTF-8 JSON payload `{"event": event, "data": data}`.
  bool sendLegacyEvent(
    String peerId,
    String event,
    Object? data, {
    bool allowWhenAway = false,
  }) {
    final attached = _peers[peerId] ?? _peers[peerId.toLowerCase()];
    if (attached == null) return false;
    if (attached.away && !allowWhenAway) return false;
    final payload = Uint8List.fromList(
      utf8.encode(jsonEncode({'event': event, 'data': data})),
    );
    attached.enqueuePush(
      V3PushSubscriptions.legacyEvent,
      payload,
      method: 'legacy.event',
    );
    return true;
  }

  /// Broadcasts an [InteractionResolution] dismissal event to active peers
  /// authorized for the resolution's owning session (`#520`).
  void broadcastInteractionResolved(InteractionResolution resolution) {
    final targetSession = resolution.sessionId.isNotEmpty
        ? resolution.sessionId
        : _sessionByInteraction[resolution.interactionId];
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({'kind': 'interaction_resolved', ...resolution.toJson()}),
      ),
    );
    for (final attached in _peers.values) {
      if (attached.away) continue;
      final allowed = attached.allowedSessions;
      if (allowed != null &&
          (targetSession == null ||
              targetSession.isEmpty ||
              !allowed.contains(targetSession))) {
        continue;
      }
      attached.enqueuePush(
        V3PushSubscriptions.interaction,
        bytes,
        method: 'interaction.resolved',
      );
    }
  }

  /// Resolves [interactionId] via First-Writer-Wins arbitration (`#520`) and
  /// notifies every active peer when this call wins the race.
  InteractionResolution resolveInteraction({
    required String interactionId,
    required String peerId,
    required String chosenOptionId,
    String freeformText = '',
    bool approved = true,
  }) {
    final hadListener = syncHub.interactions.onResolved != null;
    final resolution = syncHub.interactions.resolve(
      interactionId: interactionId,
      peerId: peerId,
      chosenOptionId: chosenOptionId,
      freeformText: freeformText,
      approved: approved,
      nowMs: _nowMs(),
    );
    if (resolution.wonRace && !hadListener) {
      broadcastInteractionResolved(resolution);
    }
    return resolution;
  }

  // ---------------------------------------------------------------------------
  // Peer Lifecycle & Handler Binding
  // ---------------------------------------------------------------------------

  /// Returns Protocol v3 handler callbacks bound to [peerId] so callers can
  /// construct a [V3Peer] manually and then register it with [attachPeer].
  V3PeerCallbacks callbacksForPeer(
    String peerId, {
    AuthGuard? authGuard,
    Set<String>? allowedSessions,
  }) {
    return V3PeerCallbacks(
      onSyncHello: (hello, context) => _handleSyncHello(
        peerId,
        hello,
        context,
        authGuard: authGuard,
        allowedSessions: allowedSessions,
      ),
      onRpc: (request) => _handleRpc(
        peerId,
        request,
        authGuard: authGuard,
        allowedSessions: allowedSessions,
      ),
      onBlobStream: (stream) =>
          _handleBlobStream(peerId, stream, authGuard: authGuard),
    );
  }

  /// Creates and attaches a [V3Peer] over [connection] wired directly to this
  /// service's `SyncHello`, RPC, push, and `STREAM_KIND_BLOB` handlers.
  V3Peer createPeer(
    String peerId,
    V3Connection connection, {
    AuthGuard? authGuard,
    Set<String>? allowedSessions,
    bool away = false,
    V3HandshakeGuard handshakeGuard = const V3HandshakeGuard(),
    V3ProtocolErrorHandler? onProtocolError,
    void Function(V3IncomingStream stream)? onRawTunnelStream,
    void Function(V3IncomingStream stream)? onMediaStream,
    V3MicroPingTracker? pingTracker,
  }) {
    final callbacks = callbacksForPeer(
      peerId,
      authGuard: authGuard,
      allowedSessions: allowedSessions,
    );
    final peer = V3Peer(
      connection: connection,
      handshakeGuard: handshakeGuard,
      onSyncHello: callbacks.onSyncHello,
      onRpc: callbacks.onRpc,
      onBlobStream: callbacks.onBlobStream,
      onRawTunnelStream: onRawTunnelStream,
      onMediaStream: onMediaStream,
      onProtocolError: onProtocolError,
      pingTracker: pingTracker,
    );
    attachPeer(
      peerId,
      peer,
      authGuard: authGuard,
      allowedSessions: allowedSessions,
      away: away,
    );
    return peer;
  }

  /// Registers an already-constructed [V3Peer] with [SyncHub] fan-out,
  /// [blobAuthorizer], [AuthGuard] revocation monitoring, and automatic cleanup
  /// on disconnect.
  void attachPeer(
    String peerId,
    V3Peer peer, {
    AuthGuard? authGuard,
    Set<String>? allowedSessions,
    bool away = false,
  }) {
    if (_disposed) {
      unawaited(peer.close());
      return;
    }
    final previous = _peers.remove(peerId);
    if (previous != null) {
      unawaited(previous.dispose());
      syncHub.unregisterPeer(peerId);
    }

    blobAuthorizer.grantPeer(
      peerId,
      allowedSessions: allowedSessions,
      authGuard: authGuard,
    );

    void Function()? unsubscribeRevocation;
    if (authGuard != null) {
      final normalizedPeer = peerId.toLowerCase();
      unsubscribeRevocation = authGuard.store.addRevocationListener((event) {
        if (event.peerDeviceId != normalizedPeer) return;
        if (event.peerRevoked) {
          unawaited(screenHost?.stopForPeer(peerId));
          unawaited(detachPeer(peerId, closePeer: true));
          return;
        }
        if (event.revokedCapabilities.contains(MeshScope.screenView) ||
            event.revokedCapabilities.contains(MeshScope.screenControl)) {
          unawaited(screenHost?.stopForPeer(peerId));
        }
        if (event.revokedCapabilities.contains(MeshScope.sessionRead)) {
          blobAuthorizer.revokePeer(peerId);
          unawaited(detachPeer(peerId, closePeer: true));
        }
      });
    }

    final attached = _AttachedV3Peer(
      peerId: peerId,
      peer: peer,
      authGuard: authGuard,
      allowedSessions: allowedSessions == null
          ? null
          : Set<String>.from(allowedSessions),
      away: away,
      unsubscribeRevocation: unsubscribeRevocation,
    );
    _peers[peerId] = attached;

    syncHub.registerPeer(peerId, (id, packet) {
      final subId = switch (packet.streamKind) {
        SyncStreamKind.catalog => V3PushSubscriptions.catalog,
        SyncStreamKind.session => V3PushSubscriptions.session,
        SyncStreamKind.board => V3PushSubscriptions.board,
        SyncStreamKind.presence => V3PushSubscriptions.presence,
      };
      attached.enqueuePush(
        subId,
        packet.encodedBytes,
        method: 'sync.${packet.streamKind.name}',
      );
    }, away: away);

    unawaited(
      peer.connection.closed.then((_) {
        if (identical(_peers[peerId], attached)) {
          unawaited(detachPeer(peerId));
        }
      }),
    );
  }

  /// Detaches [peerId], removes all [SyncHub] subscriptions, revokes active
  /// blob grants, resets active blob streams, and cleans up its push stream.
  ///
  /// When [closePeer] is `true`, also closes the underlying [V3Peer] so a
  /// revoked peer cannot continue issuing RPCs over the same connection.
  Future<void> detachPeer(String peerId, {bool closePeer = false}) async {
    final attached = _peers.remove(peerId);
    syncHub.unregisterPeer(peerId);
    blobAuthorizer.revokePeer(peerId);
    await screenHost?.stopForPeer(peerId);
    if (attached != null) {
      await attached.dispose(closePeer: closePeer);
    }
  }

  // ---------------------------------------------------------------------------
  // SyncHello
  // ---------------------------------------------------------------------------

  Future<proto.SyncHelloAck> _handleSyncHello(
    String peerId,
    proto.SyncHello hello,
    V3HandshakeContext context, {
    AuthGuard? authGuard,
    Set<String>? allowedSessions,
  }) async {
    if (authGuard != null) {
      final decision = _checkScope(
        authGuard,
        peerId,
        MeshScope.sessionRead,
        consumeOnce: false,
      );
      if (decision is PermissionRequired) {
        return proto.SyncHelloAck(
          status: proto.SyncHelloStatus.SYNC_HELLO_STATUS_ERROR,
          protoVersion: proto.protocolV3Version,
          earlyDataAccepted: false,
          controlMaxFrameBytes: proto.controlMaxFrameBytes,
          error: proto.ProtocolError(
            code: decision.reason == 'peer_revoked'
                ? proto.ErrorCode.ERROR_CODE_REVOKED
                : proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            message: decision.reason,
            requiredCapability: MeshScope.sessionRead,
          ),
        );
      }
    }

    final clientEpoch = hello.catalogEpoch.toInt();
    final clientSeq = hello.catalogSeq.toInt();
    final clientEtags = _etagCursorToMap(hello.etags);
    final catalog = syncHub.catalog;

    final attached = _peers[peerId];
    if (!context.isEarlyData) {
      if (attached != null) {
        attached.away = hello.away;
      }
      onPeerAwayChanged?.call(peerId, hello.away);
      if (_peers.containsKey(peerId)) {
        syncHub.setPeerAway(peerId, away: hello.away);
        syncHub.subscribe(
          peerId: peerId,
          streamId: kCatalogStreamId,
          streamKind: SyncStreamKind.catalog,
          ackedSeq: clientSeq,
          ackedEpoch: clientEpoch > 0 ? clientEpoch : catalog.epoch,
        );
      }
    }

    final canDelta = catalog.canServeDelta(clientEpoch, clientSeq);
    final currentEtags = catalog.etagRegistry.etags;
    final changedEtags = catalog.etagRegistry.diff(clientEtags);

    if (!hello.away && attached != null) {
      final needsCatalogPush =
          !canDelta ||
          clientSeq < catalog.catalogSeq ||
          changedEtags.isNotEmpty;
      if (needsCatalogPush) {
        final result = catalog.syncSince(
          clientEpoch: clientEpoch,
          clientSeq: clientSeq,
          clientEtags: clientEtags,
          windowSize: hello.initialCatalogLimit > 0
              ? hello.initialCatalogLimit
              : CatalogSyncLog.defaultWindowSize,
        );
        final payload = switch (result) {
          CatalogDeltaResult(:final delta) => <String, Object?>{
            'kind': 'catalog_delta',
            ...delta.toJson(),
          },
          CatalogSlidingWindowResult(:final window) => <String, Object?>{
            'kind': 'catalog_sliding_window',
            'epochReset': clientEpoch != 0 && clientEpoch != window.epoch,
            ...window.toJson(),
          },
        };
        attached.enqueuePush(
          V3PushSubscriptions.catalog,
          Uint8List.fromList(utf8.encode(jsonEncode(payload))),
          method: 'sync.catalog',
        );
        if (!context.isEarlyData) {
          syncHub.ack(
            peerId,
            kCatalogStreamId,
            result.catalogSeq,
            streamKind: SyncStreamKind.catalog,
            epoch: result.epoch,
          );
        }
      }

      // Process inline ActiveChunkCursors for merged 1-RTT / 0-RTT startup.
      for (final cursor in hello.subscriptions) {
        if (context.isEarlyData && !cursor.readOnly) {
          continue;
        }
        await _processInlineCursor(
          peerId,
          attached,
          cursor,
          isEarlyData: context.isEarlyData,
          allowedSessions: allowedSessions,
        );
      }
    }

    final policy = authGuard?.store.policyFor(peerId.toLowerCase());
    final grantedCaps = policy == null
        ? const <String>[]
        : [
            for (final grant in policy.grants.values)
              if (grant.enabled && !grant.isExpiredAt(_nowMs())) grant.scope,
          ];

    return proto.SyncHelloAck(
      status: context.decision.status,
      protoVersion: proto.protocolV3Version,
      earlyDataAccepted: context.decision.earlyDataAccepted,
      controlMaxFrameBytes: proto.controlMaxFrameBytes,
      catalogEpoch: proto.Int64(catalog.epoch),
      catalogSeq: proto.Int64(catalog.catalogSeq),
      catalogDeltaAvailable: canDelta,
      currentEtags: proto.EtagCursor(
        modelsEtag: currentEtags[StaticResourceKind.choices.wireName] ?? '',
        botsPersonaEtag:
            currentEtags[StaticResourceKind.botPersonas.wireName] ?? '',
        groupsRulesEtag:
            currentEtags[StaticResourceKind.groupRules.wireName] ?? '',
        projectIconsEtag:
            currentEtags[StaticResourceKind.projectIcons.wireName] ?? '',
        extensionsEtag:
            currentEtags[StaticResourceKind.extensions.wireName] ?? '',
        relayDirEtag: currentEtags['relay_dir'] ?? '',
      ),
      grantedCapabilities: grantedCaps,
      policyRevision: proto.Int64(policy?.policyRevision ?? 0),
    );
  }

  Future<void> _processInlineCursor(
    String peerId,
    _AttachedV3Peer attached,
    proto.ActiveChunkCursor cursor, {
    required bool isEarlyData,
    Set<String>? allowedSessions,
  }) async {
    final streamId = cursor.streamId;
    if (streamId.isEmpty) return;

    if (cursor.scope == proto.SyncStreamScope.SYNC_STREAM_SCOPE_BOARD) {
      final liveBoard = WorkspaceBridge.resolveOrchestratorBoard(
        workspace,
        sessionId: streamId,
        boardKey: streamId,
      );
      final boardKey = liveBoard?.runtime.boardKey ?? streamId;
      if (allowedSessions != null &&
          !allowedSessions.contains(streamId) &&
          !allowedSessions.contains(boardKey) &&
          (liveBoard == null ||
              !allowedSessions.contains(liveBoard.sessionId))) {
        return;
      }
      if ((isEarlyData || cursor.readOnly) &&
          liveBoard == null &&
          !_hasKnownBoard(boardKey)) {
        return;
      }
      Map<String, Object?>? snapshotJson;
      if (liveBoard != null) {
        liveBoard.runtime.invalidateLiveSnapshot();
        final watched = _ensureWatchedBoard(
          liveBoard.sessionId,
          liveBoard.runtime,
        );
        _syncWatchedBoard(watched, emitSnapshot: false);
        snapshotJson = WorkspaceBridge.encodeOrchestratorBoard(
          workspace,
          sessionId: liveBoard.sessionId,
          runtime: liveBoard.runtime,
        );
      }
      _knownBoards.add(boardKey);
      final board = syncHub.boardStream(boardKey);
      final delta = board.eventsSince(
        cursor.tailSeq.toInt(),
        includePresence: true,
      );
      if (!isEarlyData && !cursor.readOnly) {
        final targetSeq = delta.truncated
            ? cursor.tailSeq.toInt()
            : delta.toSeq;
        syncHub.subscribe(
          peerId: peerId,
          streamId: boardKey,
          streamKind: SyncStreamKind.board,
          ackedSeq: targetSeq,
          ackedEpoch: board.epoch,
        );
      }
      attached.enqueuePush(
        V3PushSubscriptions.board,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'kind': 'board_delta',
              ...delta.toJson(),
              'snapshot': ?snapshotJson,
            }),
          ),
        ),
        method: 'sync.board',
      );
      if (snapshotJson != null) {
        attached.enqueuePush(
          V3PushSubscriptions.board,
          Uint8List.fromList(
            utf8.encode(
              jsonEncode({'kind': 'board_snapshot', ...snapshotJson}),
            ),
          ),
          method: 'sync.board_snapshot',
        );
      }
      return;
    }

    // Default / session scope.
    if (allowedSessions != null && !allowedSessions.contains(streamId)) {
      return;
    }
    if ((isEarlyData || cursor.readOnly) && !_hasKnownSession(streamId)) {
      return;
    }
    _knownSessions.add(streamId);
    final engine = syncHub.sessionEngine(streamId);
    final knownHashes = [
      for (final h in cursor.knownChunkHashes) Uint8List.fromList(h),
    ];
    final sync = engine.syncSession(
      knownChunkHashes: knownHashes,
      tailSeq: cursor.tailSeq.toInt(),
    );
    if (!isEarlyData) {
      syncHub.subscribe(
        peerId: peerId,
        streamId: streamId,
        streamKind: SyncStreamKind.session,
        ackedSeq: sync.eventSeq,
        ackedEpoch: sync.epoch,
      );
      blobAuthorizer.allowPeerSession(peerId, streamId);
    }

    final payload = {
      'kind': 'session_sync',
      'sessionId': streamId,
      'epoch': sync.epoch,
      'headSeq': sync.headSeq,
      'eventSeq': sync.eventSeq,
      'tailRev': sync.tailRev,
      'resetTail': sync.resetTail,
      'keptChunkHashes': [for (final h in sync.keptChunkHashes) bytesToHex(h)],
      'missingChunks': [for (final c in sync.missingChunks) c.toJson()],
      'tailItems': [for (final i in sync.tailItems) i.toJson()],
      'olderChunks': [for (final m in sync.olderChunks) m.toJson()],
      'hasMoreBefore': sync.hasMoreBefore,
    };
    attached.enqueuePush(
      V3PushSubscriptions.session,
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
      method: 'sync.session',
    );
  }

  // ---------------------------------------------------------------------------
  // RPC Dispatch
  // ---------------------------------------------------------------------------

  Future<Uint8List> _handleRpc(
    String peerId,
    V3RpcRequest request, {
    AuthGuard? authGuard,
    Set<String>? allowedSessions,
  }) async {
    switch (request.method) {
      case 'catalog.sync':
      case 'sync.catalog':
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcSyncCatalog(request);
      case 'static.get':
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcStaticGet(request);
      case 'session.sync':
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcSessionSync(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'session.send':
        _rejectIfEarlyData(request, 'session.send');
        _requireScope(authGuard, peerId, MeshScope.sessionInteract);
        return _rpcSessionSend(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'interaction.respond':
        _rejectIfEarlyData(request, 'interaction.respond');
        _requireScope(authGuard, peerId, MeshScope.sessionInteract);
        return _rpcInteractionRespond(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'orchestrator.subscribe':
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcOrchestratorSubscribe(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'orchestrator.unsubscribe':
        _rejectIfEarlyData(request, 'orchestrator.unsubscribe');
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcOrchestratorUnsubscribe(peerId, request);
      case WorkspaceBridge.orchestratorSnapshotMethod:
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcOrchestratorSnapshot(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case WorkspaceBridge.orchestratorStopMemberMethod:
        _rejectIfEarlyData(
          request,
          WorkspaceBridge.orchestratorStopMemberMethod,
        );
        _requireScope(authGuard, peerId, MeshScope.sessionInteract);
        return _rpcOrchestratorStopMember(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case WorkspaceBridge.orchestratorRetryCoordinatorMethod:
        _rejectIfEarlyData(
          request,
          WorkspaceBridge.orchestratorRetryCoordinatorMethod,
        );
        _requireScope(authGuard, peerId, MeshScope.sessionInteract);
        return _rpcOrchestratorRetryCoordinator(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'read.watermark':
        _rejectIfEarlyData(request, 'read.watermark');
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcReadWatermark(
          peerId,
          request,
          allowedSessions: allowedSessions,
        );
      case 'away':
        _rejectIfEarlyData(request, 'away');
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcAway(peerId, request);
      case 'blob.stat':
        _requireScope(authGuard, peerId, MeshScope.sessionRead);
        return _rpcBlobStat(peerId, request);
      default:
        final fallback = fallbackRpcHandler;
        if (fallback != null) {
          _rejectIfEarlyData(request, request.method);
          final params = _decodeJsonMap(request.payload);
          if (allowedSessions != null && request.method != LinkMethods.ping) {
            if (!sessionScopedLegacyMethods.contains(request.method)) {
              throw V3ProtocolException(
                proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
                'Legacy method ${request.method} is denied for session-scoped peers',
                requiredCapability: MeshScope.sessionRead,
              );
            }
            if (params['bot'] != null || params['project'] != null) {
              throw V3ProtocolException(
                proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
                'Legacy method ${request.method} cannot target bot or project for session-scoped peers',
                requiredCapability: requiredScopeForLegacyMethod(
                  request.method,
                ),
              );
            }
            final sessionId = params['session'];
            if (sessionId is! String || !allowedSessions.contains(sessionId)) {
              throw V3ProtocolException(
                proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
                'Peer is not authorized for session $sessionId',
                requiredCapability: requiredScopeForLegacyMethod(
                  request.method,
                ),
              );
            }
          }
          final scope = requiredScopeForLegacyMethod(request.method);
          final Object? detail = scope == MeshScope.filesProject
              ? _resolveLegacyProjectDetail(request.method, params)
              : null;
          _requireScope(authGuard, peerId, scope, detail: detail);
          final Object? result;
          try {
            result = await fallback(peerId, request.method, params);
          } on LinkRemoteException catch (error) {
            throw _mapLinkRemoteException(error);
          }
          final encodable = result is LinkPieces
              ? await materializeLinkPiecesForV3(result)
              : result;
          return _encodeJson(
            encodable is Map<String, Object?>
                ? encodable
                : <String, Object?>{'result': encodable},
          );
        }
        throw V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
          'Unknown RPC method: ${request.method}',
        );
    }
  }

  /// Explicit allowlist of legacy `WorkspaceBridge` methods that operate on a
  /// single `params['session']` and may be forwarded for session-scoped peers.
  static const Set<String> sessionScopedLegacyMethods = {
    LinkMethods.open,
    LinkMethods.earlier,
    LinkMethods.close,
    LinkMethods.send,
    LinkMethods.edit,
    LinkMethods.rewindPlan,
    LinkMethods.rewind,
    LinkMethods.fork,
    LinkMethods.stop,
    LinkMethods.cancelQueued,
    LinkMethods.sendQueuedNow,
    LinkMethods.moveQueued,
    LinkMethods.setQueuedHeld,
    LinkMethods.answer,
    LinkMethods.startPlan,
    LinkMethods.choose,
    LinkMethods.rename,
    LinkMethods.pin,
    LinkMethods.archive,
    LinkMethods.delete,
    LinkMethods.keep,
    LinkMethods.undo,
    LinkMethods.stopTask,
    LinkMethods.output,
    LinkMethods.watchOutput,
    LinkMethods.unwatchOutput,
    LinkMethods.polishPrompt,
    LinkMethods.cancelPolishPrompt,
  };

  /// Resolves the minimum `AuthGuard` capability scope required to forward a
  /// legacy `WorkspaceBridge` JSON-RPC method over Protocol v3.
  static String requiredScopeForLegacyMethod(String method) => switch (method) {
    LinkMethods.files ||
    LinkMethods.folder ||
    LinkMethods.read ||
    LinkMethods.image ||
    LinkMethods.download ||
    LinkMethods.upload ||
    LinkMethods.uploadPieces => MeshScope.filesProject,
    LinkMethods.ping ||
    LinkMethods.state ||
    LinkMethods.open ||
    LinkMethods.earlier ||
    LinkMethods.quota ||
    LinkMethods.close ||
    LinkMethods.rewindPlan ||
    LinkMethods.output ||
    LinkMethods.watchOutput ||
    LinkMethods.unwatchOutput ||
    LinkMethods.extensions ||
    LinkMethods.botAvatar ||
    LinkMethods.botMemory ||
    LinkMethods.openGroup ||
    LinkMethods.earlierGroup ||
    LinkMethods.closeGroup ||
    LinkMethods.groupImage ||
    LinkMethods.icon => MeshScope.sessionRead,
    LinkMethods.screenStatus ||
    LinkMethods.screenListModes => MeshScope.screenView,
    LinkMethods.screenClipboardRead ||
    LinkMethods.screenClipboardWrite ||
    LinkMethods.screenSetResolution => MeshScope.screenControl,
    _ => MeshScope.sessionInteract,
  };

  String? _resolveLegacyProjectDetail(
    String method,
    Map<String, Object?> params,
  ) {
    // WorkspaceBridge handles `files` and `folder` solely via `params['project']`
    // and ignores `params['bot']`, so never let a bot parameter satisfy allowlist.
    final usesBotFolder =
        method != LinkMethods.files && method != LinkMethods.folder;
    if (usesBotFolder) {
      final botRef = params['bot'];
      if (botRef is String && botRef.isNotEmpty) {
        final botList = bots?.bots ?? const [];
        for (final bot in botList) {
          if (bot.id == botRef) return bot.folder;
        }
        throw V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_NOT_FOUND,
          'Unknown bot $botRef',
        );
      }
    }
    final projRef = params['project'];
    if (projRef is String && projRef.isNotEmpty) {
      for (final project in workspace.projects) {
        if (project.path == projRef || project.name == projRef) {
          return project.path;
        }
      }
      return projRef;
    }
    return null;
  }

  static V3ProtocolException _mapLinkRemoteException(
    LinkRemoteException error,
  ) => V3ProtocolException(switch (error.code) {
    LinkErrors.unpaired => proto.ErrorCode.ERROR_CODE_UNPAIRED,
    LinkErrors.badToken => proto.ErrorCode.ERROR_CODE_BAD_TOKEN,
    LinkErrors.notFound => proto.ErrorCode.ERROR_CODE_NOT_FOUND,
    LinkErrors.notPairing => proto.ErrorCode.ERROR_CODE_NOT_PAIRING,
    LinkErrors.busy => proto.ErrorCode.ERROR_CODE_BUSY,
    LinkErrors.rejected => proto.ErrorCode.ERROR_CODE_REJECTED,
    LinkErrors.unsupported => proto.ErrorCode.ERROR_CODE_UNSUPPORTED,
    LinkErrors.unknown => proto.ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
    LinkErrors.unreachable => proto.ErrorCode.ERROR_CODE_DEADLINE_EXCEEDED,
    _ => proto.ErrorCode.ERROR_CODE_INTERNAL,
  }, error.message);

  void _rejectIfEarlyData(V3RpcRequest request, String method) {
    if (request.isEarlyData) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Method $method is forbidden in QUIC 0-RTT early data',
        retryable: true,
      );
    }
  }

  AuthDecision _checkScope(
    AuthGuard guard,
    String peerId,
    String scope, {
    Object? detail,
    bool consumeOnce = true,
  }) {
    if (consumeOnce) {
      return guard.authorize(peerId, scope, detail: detail, nowMs: _nowMs());
    }
    final normalized = peerId.toLowerCase();
    final policy = guard.store.policyFor(normalized);
    if (policy != null && policy.revoked) {
      return PermissionRequired(
        scope: scope,
        canPrompt: false,
        reason: 'peer_revoked',
        errorCode: 'ERROR_CODE_POLICY_DENIED',
      );
    }
    final grant = policy?.grants[scope];
    if (grant == null || !grant.enabled) {
      return PermissionRequired(
        scope: scope,
        canPrompt: true,
        reason: 'grant_missing',
      );
    }
    if (grant.isExpiredAt(_nowMs())) {
      return PermissionRequired(
        scope: scope,
        canPrompt: true,
        reason: 'grant_expired',
      );
    }
    return AuthAllowed(scope: scope, grant: grant);
  }

  void _requireScope(
    AuthGuard? guard,
    String peerId,
    String scope, {
    Object? detail,
  }) {
    if (guard == null) return;
    final decision = _checkScope(guard, peerId, scope, detail: detail);
    if (decision is PermissionRequired) {
      throw V3ProtocolException(
        decision.reason == 'peer_revoked'
            ? proto.ErrorCode.ERROR_CODE_REVOKED
            : proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        decision.reason,
        requiredCapability: scope,
      );
    }
  }

  Uint8List _rpcSyncCatalog(V3RpcRequest request) {
    final params = _decodeJsonMap(request.payload);
    final clientEpoch = (params['clientEpoch'] as num?)?.toInt() ?? 0;
    final clientSeq = (params['clientSeq'] as num?)?.toInt() ?? 0;
    final windowSize =
        (params['windowSize'] as num?)?.toInt() ??
        CatalogSyncLog.defaultWindowSize;
    final startIndex = (params['startIndex'] as num?)?.toInt() ?? 0;
    if (windowSize <= 0) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'windowSize must be positive',
      );
    }
    if (startIndex < 0) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'startIndex must be non-negative',
      );
    }
    final projectFilter = params['projectIdFilter'] as String?;
    final includeStatic = params['includeStaticResources'] == true;
    final clientEtags = <String, String>{
      if (params['clientEtags'] is Map)
        for (final entry in (params['clientEtags'] as Map).entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
    };

    final result = syncHub.catalog.syncSince(
      clientEpoch: clientEpoch,
      clientSeq: clientSeq,
      clientEtags: clientEtags,
      windowSize: windowSize,
      startIndex: startIndex,
      projectIdFilter: projectFilter,
    );

    final response = switch (result) {
      CatalogDeltaResult(:final delta) => <String, Object?>{
        'kind': 'catalog_delta',
        ...delta.toJson(),
      },
      CatalogSlidingWindowResult(:final window) => <String, Object?>{
        'kind': 'catalog_sliding_window',
        ...window.toJson(),
      },
    };

    if (includeStatic && result.changedEtags.isNotEmpty) {
      final resources = <String, Object?>{};
      for (final key in result.changedEtags.keys) {
        final kind = StaticResourceKind.tryParse(key);
        if (kind == null) continue;
        final payload = syncHub.catalog.etagRegistry.payloadFor(kind);
        if (payload != null) {
          resources[kind.wireName] = payload;
        }
      }
      if (resources.isNotEmpty) {
        response['staticResources'] = resources;
      }
    }

    return _encodeJson(response);
  }

  Future<Uint8List> _rpcStaticGet(V3RpcRequest request) async {
    final params = _decodeJsonMap(request.payload);
    final rawKey = params['kind'] as String? ?? '';
    final kind = StaticResourceKind.tryParse(rawKey);
    if (kind == null) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Unknown static resource kind: $rawKey',
      );
    }
    final clientEtag = params['etag'] as String? ?? '';
    final currentEtag = syncHub.catalog.etagRegistry.etagFor(kind);
    if (clientEtag.isNotEmpty && clientEtag == currentEtag) {
      return _encodeJson({
        'kind': kind.wireName,
        'etag': currentEtag,
        'notModified': true,
      });
    }
    var payload = syncHub.catalog.etagRegistry.payloadFor(kind);
    if (payload == null && staticResourceLoader != null) {
      payload = await staticResourceLoader!(kind);
    }
    return _encodeJson({
      'kind': kind.wireName,
      'etag': currentEtag,
      'notModified': false,
      'payload': ?payload,
    });
  }

  Uint8List _rpcSessionSync(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) {
    String sessionId;
    int tailSeq;
    int? knownTailRev;
    bool readOnly;
    int? maxInlineChunks;
    List<Uint8List> knownChunkHashes;

    // Support both protobuf SessionSyncRequest (used on 0-RTT fast path) and
    // JSON requests.
    if (_looksLikeJsonObject(request.payload)) {
      final params = _decodeJsonMap(request.payload);
      sessionId = params['sessionId'] as String? ?? '';
      tailSeq = (params['tailSeq'] as num?)?.toInt() ?? 0;
      knownTailRev = (params['knownTailRev'] as num?)?.toInt();
      readOnly = params['readOnly'] == true;
      maxInlineChunks = (params['maxInlineChunks'] as num?)?.toInt();
      if (maxInlineChunks != null && maxInlineChunks < 0) {
        throw const V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'maxInlineChunks must be non-negative',
        );
      }
      knownChunkHashes = [];
      final rawHashes = params['knownChunkHashes'];
      if (rawHashes is List) {
        for (final raw in rawHashes) {
          if (raw is! String || !isValidSha256Hex(raw)) {
            throw const V3ProtocolException(
              proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              'Invalid knownChunkHashes entry',
            );
          }
          knownChunkHashes.add(hexToBytes(raw));
        }
      }
    } else {
      final proto.SessionSyncRequest protoReq;
      try {
        protoReq = proto.SessionSyncRequest.fromBuffer(request.payload);
      } on Object catch (error) {
        throw V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid SessionSyncRequest protobuf: $error',
        );
      }
      sessionId = protoReq.sessionId;
      tailSeq = protoReq.tailSeq.toInt();
      knownTailRev = null;
      readOnly = protoReq.readOnly;
      maxInlineChunks = null;
      knownChunkHashes = [
        for (final h in protoReq.knownChunkHashes) Uint8List.fromList(h),
      ];
    }

    if (request.isEarlyData && !readOnly) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Non-read-only session.sync is forbidden in QUIC 0-RTT early data',
        retryable: true,
      );
    }
    if (sessionId.isEmpty) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'sessionId is required',
      );
    }
    if (allowedSessions != null && !allowedSessions.contains(sessionId)) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Peer is not authorized for session $sessionId',
        requiredCapability: MeshScope.sessionRead,
      );
    }
    if ((readOnly || request.isEarlyData) && !_hasKnownSession(sessionId)) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_NOT_FOUND,
        'No session $sessionId',
      );
    }

    _knownSessions.add(sessionId);
    final engine = syncHub.sessionEngine(sessionId);
    final sync = engine.syncSession(
      knownChunkHashes: knownChunkHashes,
      tailSeq: tailSeq,
      knownTailRev: knownTailRev,
      maxInlineChunks: maxInlineChunks,
    );

    if (!readOnly && !request.isEarlyData && _peers.containsKey(peerId)) {
      syncHub.subscribe(
        peerId: peerId,
        streamId: sessionId,
        streamKind: SyncStreamKind.session,
        ackedSeq: sync.eventSeq,
        ackedEpoch: sync.epoch,
      );
      blobAuthorizer.allowPeerSession(peerId, sessionId);
    }

    return _encodeJson({
      'sessionId': sync.sessionId,
      'epoch': sync.epoch,
      'headSeq': sync.headSeq,
      'eventSeq': sync.eventSeq,
      'tailRev': sync.tailRev,
      'resetTail': sync.resetTail,
      'keptChunkHashes': [for (final h in sync.keptChunkHashes) bytesToHex(h)],
      'missingChunks': [for (final c in sync.missingChunks) c.toJson()],
      'tailItems': [for (final i in sync.tailItems) i.toJson()],
      'olderChunks': [for (final m in sync.olderChunks) m.toJson()],
      'hasMoreBefore': sync.hasMoreBefore,
      'serverSyncUs': sync.serverSyncUs,
    });
  }

  Future<Uint8List> _rpcSessionSend(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) async {
    final params = _decodeJsonMap(request.payload);
    final sessionId = params['sessionId'] as String? ?? '';
    if (sessionId.isEmpty) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'sessionId is required',
      );
    }
    if (allowedSessions != null && !allowedSessions.contains(sessionId)) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Peer is not authorized for session $sessionId',
        requiredCapability: MeshScope.sessionInteract,
      );
    }
    final opId = _resolveClientOpId(request, params);
    if (opId.isEmpty) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'clientOpId is required for session.send',
      );
    }

    final receipt = await syncHub.idempotency.executeAsync(
      peerId: peerId,
      clientOpId: opId,
      action: () async {
        final turnId = await _dispatchSend(
          peerId,
          sessionId,
          params,
          clientOpId: opId,
        );
        final engine = syncHub.sessionEngine(sessionId);
        return OpReceipt(
          peerId: peerId,
          clientOpId: opId,
          status: OpStatus.completed,
          serverSeq: engine.eventSeq,
          accepted: true,
          createdSessionId: sessionId,
          createdItemId: turnId ?? '',
          payload: {'sessionId': sessionId, 'turn': ?turnId},
          recordedAtMs: _nowMs(),
        );
      },
    );
    return _encodeJson(receipt.toJson());
  }

  Future<String?> _dispatchSend(
    String peerId,
    String sessionId,
    Map<String, Object?> params, {
    String? clientOpId,
  }) async {
    if (onSendMessage != null) {
      return onSendMessage!(peerId, sessionId, params);
    }
    final fallback = fallbackRpcHandler;
    if (fallback != null) {
      final legacyParams = <String, Object?>{
        ...params,
        'session': sessionId,
        if (params['id'] == null && clientOpId != null && clientOpId.isNotEmpty)
          'id': clientOpId,
      };
      final Object? result;
      try {
        result = await fallback(peerId, LinkMethods.send, legacyParams);
      } on LinkRemoteException catch (error) {
        throw _mapLinkRemoteException(error);
      }
      return switch (result) {
        {'turn': final String turn} => turn,
        _ => null,
      };
    }
    final thread = _findThread(sessionId);
    if (thread == null) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_NOT_FOUND,
        'No session $sessionId',
      );
    }
    final text = (params['text'] as String? ?? '').trim();
    final mentions = <String>[
      for (final m in (params['mentions'] as List?) ?? const [])
        if (m is String && m.isNotEmpty) m,
      for (final f in (params['files'] as List?) ?? const [])
        if (f is String && f.isNotEmpty)
          f
        else if (f case {'path': final String path} when path.isNotEmpty)
          path,
    ];
    if (text.isEmpty && mentions.isEmpty) return null;
    if (!thread.session.canSend) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_BUSY,
        'The agent is busy',
        retryable: true,
      );
    }
    return thread.session.send(
      ComposerMessage(text: text, mentions: mentions),
      now: params['now'] == true,
      from: bots?.botAt(thread.project.path) == null ? UserPlace.phone : null,
      fromUser: true,
    );
  }

  Future<Uint8List> _rpcInteractionRespond(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) async {
    final params = _decodeJsonMap(request.payload);
    final interactionId = params['interactionId'] as String? ?? '';
    final clientSessionId = params['sessionId'] as String? ?? '';
    if (interactionId.isEmpty) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'interactionId is required',
      );
    }
    final authoritativeSessionId = _authoritativeSessionForInteraction(
      interactionId,
    );
    if (allowedSessions != null) {
      if (authoritativeSessionId == null ||
          authoritativeSessionId.isEmpty ||
          !allowedSessions.contains(authoritativeSessionId)) {
        throw V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          'Peer is not authorized for interaction $interactionId',
          requiredCapability: MeshScope.sessionInteract,
        );
      }
    }
    if (authoritativeSessionId != null &&
        clientSessionId.isNotEmpty &&
        clientSessionId != authoritativeSessionId) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'sessionId does not match interaction owner',
      );
    }
    final sessionId = authoritativeSessionId ?? clientSessionId;
    final chosenOptionId = params['chosenOptionId'] as String? ?? '';
    final freeformText = params['freeformText'] as String? ?? '';
    final approved = params['approved'] as bool? ?? true;
    final opId = _resolveClientOpId(request, params);

    Future<OpReceipt> execute() async {
      final resolution = resolveInteraction(
        interactionId: interactionId,
        peerId: peerId,
        chosenOptionId: chosenOptionId,
        freeformText: freeformText,
        approved: approved,
      );
      if (resolution.wonRace) {
        if (onResolveInteraction != null) {
          await onResolveInteraction!(peerId, sessionId, interactionId, params);
        } else if (sessionId.isNotEmpty) {
          final thread = _findThread(sessionId);
          final answer = InteractionCodec.decodeAnswer(params['answer']);
          if (thread != null &&
              thread.session.pendingInteraction?.id == interactionId &&
              answer != null) {
            thread.session.answer(answer);
          }
        }
      }
      return OpReceipt(
        peerId: peerId,
        clientOpId: opId.isEmpty ? 'interaction:$interactionId' : opId,
        status: OpStatus.completed,
        serverSeq: resolution.resolvedAtMs,
        accepted: resolution.wonRace,
        createdSessionId: sessionId,
        createdItemId: interactionId,
        payload: resolution.toJson(),
        recordedAtMs: _nowMs(),
      );
    }

    final OpReceipt receipt;
    if (opId.isNotEmpty) {
      receipt = await syncHub.idempotency.executeAsync(
        peerId: peerId,
        clientOpId: opId,
        action: execute,
      );
    } else {
      receipt = await execute();
    }
    return _encodeJson({
      ...receipt.payload,
      'deduplicated': receipt.deduplicated,
      if (opId.isNotEmpty) 'clientOpId': opId,
    });
  }

  Uint8List _rpcOrchestratorSubscribe(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) {
    final params = _decodeJsonMap(request.payload);
    final requestedKey =
        (params['boardKey'] ?? params['session'] ?? params['sessionId'])
            as String? ??
        '';
    if (requestedKey.isEmpty) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'boardKey is required',
      );
    }
    final sinceSeq = (params['sinceSeq'] as num?)?.toInt() ?? 0;
    final limit = (params['limit'] as num?)?.toInt() ?? 256;
    if (limit <= 0) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'limit must be positive',
      );
    }
    final readOnly = params['readOnly'] == true;
    if (request.isEarlyData && !readOnly) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'orchestrator.subscribe requires 1-RTT confirmation',
        retryable: true,
      );
    }

    final liveBoard = WorkspaceBridge.resolveOrchestratorBoard(
      workspace,
      sessionId: requestedKey,
      boardKey: requestedKey,
    );
    final boardKey = liveBoard?.runtime.boardKey ?? requestedKey;
    if (allowedSessions != null &&
        !allowedSessions.contains(requestedKey) &&
        !allowedSessions.contains(boardKey) &&
        (liveBoard == null || !allowedSessions.contains(liveBoard.sessionId))) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Peer is not authorized for board $requestedKey',
        requiredCapability: MeshScope.sessionRead,
      );
    }
    if ((readOnly || request.isEarlyData) &&
        liveBoard == null &&
        !_hasKnownBoard(boardKey)) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_NOT_FOUND,
        'No board $boardKey',
      );
    }

    Map<String, Object?>? snapshotJson;
    if (liveBoard != null) {
      liveBoard.runtime.invalidateLiveSnapshot();
      final watched = _ensureWatchedBoard(
        liveBoard.sessionId,
        liveBoard.runtime,
      );
      _syncWatchedBoard(watched, emitSnapshot: false);
      snapshotJson = WorkspaceBridge.encodeOrchestratorBoard(
        workspace,
        sessionId: liveBoard.sessionId,
        runtime: liveBoard.runtime,
      );
    }

    _knownBoards.add(boardKey);
    final board = syncHub.boardStream(boardKey);
    final delta = board.eventsSince(
      sinceSeq,
      limit: limit,
      includePresence: true,
    );
    if (!readOnly && !request.isEarlyData && _peers.containsKey(peerId)) {
      syncHub.subscribe(
        peerId: peerId,
        streamId: boardKey,
        streamKind: SyncStreamKind.board,
        ackedSeq: delta.truncated ? sinceSeq : delta.toSeq,
        ackedEpoch: board.epoch,
      );
    }
    return _encodeJson({
      'kind': 'board_delta',
      ...delta.toJson(),
      'snapshot': ?snapshotJson,
    });
  }

  Uint8List _rpcOrchestratorUnsubscribe(String peerId, V3RpcRequest request) {
    final params = _decodeJsonMap(request.payload);
    final requestedKey =
        (params['boardKey'] ?? params['session'] ?? params['sessionId'])
            as String? ??
        '';
    if (requestedKey.isNotEmpty) {
      final liveBoard = WorkspaceBridge.resolveOrchestratorBoard(
        workspace,
        sessionId: requestedKey,
        boardKey: requestedKey,
      );
      syncHub.unsubscribe(
        peerId,
        requestedKey,
        streamKind: SyncStreamKind.board,
      );
      if (liveBoard != null && liveBoard.runtime.boardKey != requestedKey) {
        syncHub.unsubscribe(
          peerId,
          liveBoard.runtime.boardKey,
          streamKind: SyncStreamKind.board,
        );
      }
    }
    return _encodeJson({'ok': true, 'boardKey': requestedKey});
  }

  ({AgentThread? thread, String sessionId, OrchestratorRuntime runtime})?
  _resolveAuthorizedBoard(
    Map<String, Object?> params, {
    required Set<String>? allowedSessions,
    required String scope,
  }) {
    final sessionParam = (params['session'] ?? params['sessionId']) as String?;
    final boardKeyParam = params['boardKey'] as String?;
    final board = WorkspaceBridge.resolveOrchestratorBoard(
      workspace,
      sessionId: sessionParam,
      boardKey: boardKeyParam,
    );
    if (allowedSessions != null) {
      final ok =
          (sessionParam != null && allowedSessions.contains(sessionParam)) ||
          (boardKeyParam != null && allowedSessions.contains(boardKeyParam)) ||
          (board != null &&
              (allowedSessions.contains(board.sessionId) ||
                  allowedSessions.contains(board.runtime.boardKey)));
      if (!ok) {
        throw V3ProtocolException(
          proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          'Peer is not authorized for board ${sessionParam ?? boardKeyParam}',
          requiredCapability: scope,
        );
      }
    }
    return board;
  }

  Uint8List _rpcOrchestratorSnapshot(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) {
    final params = _decodeJsonMap(request.payload);
    final board = _resolveAuthorizedBoard(
      params,
      allowedSessions: allowedSessions,
      scope: MeshScope.sessionRead,
    );
    if (board == null) {
      return _encodeJson({'found': false, 'snapshot': null});
    }
    board.runtime.invalidateLiveSnapshot();
    final watched = _ensureWatchedBoard(board.sessionId, board.runtime);
    _syncWatchedBoard(watched, emitSnapshot: false);
    return _encodeJson({
      'found': true,
      'snapshot': WorkspaceBridge.encodeOrchestratorBoard(
        workspace,
        sessionId: board.sessionId,
        runtime: board.runtime,
      ),
    });
  }

  Future<Uint8List> _rpcOrchestratorStopMember(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) async {
    final params = _decodeJsonMap(request.payload);
    final board = _resolveAuthorizedBoard(
      params,
      allowedSessions: allowedSessions,
      scope: MeshScope.sessionInteract,
    );
    if (board == null) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_NOT_FOUND,
        'No orchestrator board ${params['session'] ?? params['sessionId'] ?? params['boardKey']}',
      );
    }
    try {
      await WorkspaceBridge.stopOrchestratorMember(
        workspace,
        board.runtime,
        member: params['member'] as String?,
      );
    } on LinkRemoteException catch (error) {
      throw _mapLinkRemoteException(error);
    }
    final watched = _ensureWatchedBoard(board.sessionId, board.runtime);
    _syncWatchedBoard(watched, emitSnapshot: true);
    return _encodeJson({
      'ok': true,
      'snapshot': WorkspaceBridge.encodeOrchestratorBoard(
        workspace,
        sessionId: board.sessionId,
        runtime: board.runtime,
      ),
    });
  }

  Future<Uint8List> _rpcOrchestratorRetryCoordinator(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) async {
    final params = _decodeJsonMap(request.payload);
    final board = _resolveAuthorizedBoard(
      params,
      allowedSessions: allowedSessions,
      scope: MeshScope.sessionInteract,
    );
    if (board == null) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_NOT_FOUND,
        'No orchestrator board ${params['session'] ?? params['sessionId'] ?? params['boardKey']}',
      );
    }
    await board.runtime.resumeMember(
      orch.orchestratorCoordinatorName,
      text: params['text'] as String?,
    );
    final watched = _ensureWatchedBoard(board.sessionId, board.runtime);
    _syncWatchedBoard(watched, emitSnapshot: true);
    return _encodeJson({
      'ok': true,
      'snapshot': WorkspaceBridge.encodeOrchestratorBoard(
        workspace,
        sessionId: board.sessionId,
        runtime: board.runtime,
      ),
    });
  }

  Uint8List _rpcReadWatermark(
    String peerId,
    V3RpcRequest request, {
    Set<String>? allowedSessions,
  }) {
    final params = _decodeJsonMap(request.payload);
    final scopeName = params['scope'] as String? ?? 'session';
    final streamId = params['streamId'] as String? ?? '';
    final seq = (params['seq'] as num?)?.toInt() ?? 0;
    final scope = SyncStreamScope.values.firstWhere(
      (s) => s.name == scopeName,
      orElse: () => SyncStreamScope.session,
    );
    if (scope == SyncStreamScope.session &&
        allowedSessions != null &&
        !allowedSessions.contains(streamId)) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Peer is not authorized for session $streamId',
        requiredCapability: MeshScope.sessionRead,
      );
    }
    final update = syncHub.readWatermarks.advance(
      scope: scope,
      streamId: streamId,
      seq: seq,
      peerId: peerId,
      tsMs: _nowMs(),
    );
    if (update != null) {
      final op = syncHub.catalog.recordReadWatermark(
        scope: scope,
        streamId: streamId,
        watermarkSeq: seq,
        tsMs: update.tsMs,
      );
      if (op != null) {
        syncHub.publishCatalogOp(op);
      }
    }
    return _encodeJson({
      'advanced': update != null,
      'watermark': syncHub.readWatermarks.current(scope, streamId),
    });
  }

  Uint8List _rpcAway(String peerId, V3RpcRequest request) {
    final params = _decodeJsonMap(request.payload);
    final away = params['away'] == true;
    final attached = _peers[peerId];
    final wasAway = attached?.away ?? false;
    if (attached != null) {
      attached.away = away;
    }
    syncHub.setPeerAway(peerId, away: away);
    onPeerAwayChanged?.call(peerId, away);
    if (wasAway && !away && attached != null) {
      for (final watched in _watchedBoards.values) {
        if (watched.disposed) continue;
        final allowed = attached.allowedSessions;
        if (allowed != null &&
            !allowed.contains(watched.sessionId) &&
            !allowed.contains(watched.boardKey)) {
          continue;
        }
        final snapshotMap = WorkspaceBridge.encodeOrchestratorBoard(
          workspace,
          sessionId: watched.sessionId,
          runtime: watched.runtime,
        );
        attached.enqueuePush(
          V3PushSubscriptions.board,
          Uint8List.fromList(
            utf8.encode(jsonEncode({'kind': 'board_snapshot', ...snapshotMap})),
          ),
          method: 'sync.board_snapshot',
        );
      }
    }
    return _encodeJson({'ok': true, 'away': away});
  }

  Future<Uint8List> _rpcBlobStat(String peerId, V3RpcRequest request) async {
    final params = _decodeJsonMap(request.payload);
    final rawList = params['sha256List'];
    if (rawList is! List) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'sha256List must be a list',
      );
    }
    if (rawList.length > BlobTransferCodec.maxStatBatchSize) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'blob.stat batch exceeds ${BlobTransferCodec.maxStatBatchSize}',
      );
    }
    final hashes = [
      for (final item in rawList)
        if (item is String) item,
    ];
    final result = await blobStore.stat(peerId, hashes);
    return _encodeJson(result.toJson());
  }

  // ---------------------------------------------------------------------------
  // STREAM_KIND_BLOB
  // ---------------------------------------------------------------------------

  void _handleBlobStream(
    String peerId,
    V3IncomingStream stream, {
    AuthGuard? authGuard,
  }) {
    if (_disposed) {
      stream.reset();
      return;
    }
    if (authGuard != null) {
      final decision = _checkScope(
        authGuard,
        peerId,
        MeshScope.sessionRead,
        consumeOnce: false,
      );
      if (decision is PermissionRequired) {
        stream.reset();
        return;
      }
    }

    // Forbid blob.put writes during QUIC 0-RTT early data or for read-only
    // peers lacking sessionInteract.
    final canUpload =
        !stream.isEarlyData &&
        (authGuard == null ||
            _checkScope(
              authGuard,
              peerId,
              MeshScope.sessionInteract,
              consumeOnce: false,
            ) is AuthAllowed);
    final transfer = canUpload ? _blobTransfer : _blobTransferReadOnly;

    final ManagedBlobChannel channel = switch (stream) {
      V3IncomingRawStream(:final prefixByte, stream: final raw) =>
        V3RawBlobByteChannel.inbound(raw, prefixByte: prefixByte),
      V3IncomingFramedStream(:final prefixByte, stream: final framed) =>
        V3FramedBlobByteChannel.inbound(framed, prefixByte: prefixByte),
    };
    final attached = _peers[peerId];
    attached?.addBlobChannel(channel);
    unawaited(() async {
      var failed = false;
      try {
        await transfer.serve(channel, peerId: peerId);
      } on Object {
        failed = true;
      } finally {
        attached?.removeBlobChannel(channel);
        if (failed) {
          channel.reset();
        } else {
          channel.dispose();
        }
      }
    }());
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  bool _hasKnownSession(String sessionId) =>
      _knownSessions.contains(sessionId) ||
      syncHub.catalog.sessions.containsKey(sessionId) ||
      _findThread(sessionId) != null;

  bool _hasKnownBoard(String boardKey) =>
      _knownBoards.contains(boardKey) ||
      syncHub.catalog.boards.containsKey(boardKey) ||
      WorkspaceBridge.resolveOrchestratorBoard(
            workspace,
            sessionId: boardKey,
            boardKey: boardKey,
          ) !=
          null;

  String? _authoritativeSessionForInteraction(String interactionId) {
    final resolved = syncHub.interactions.resolutionFor(interactionId);
    if (resolved != null && resolved.sessionId.isNotEmpty) {
      return resolved.sessionId;
    }
    final tracked = _sessionByInteraction[interactionId];
    if (tracked != null && tracked.isNotEmpty) {
      return tracked;
    }
    for (final thread in workspace.threads) {
      if (thread.pendingInteraction?.id == interactionId) {
        final sessionId = WorkspaceBridge.idOf(thread);
        _sessionByInteraction[interactionId] = sessionId;
        return sessionId;
      }
    }
    return null;
  }

  bool _sameScreenCapability(CatalogScreenCapability next) {
    final prev = _lastScreenCapability;
    if (prev == null) return false;
    return prev.enabled == next.enabled &&
        prev.canControl == next.canControl &&
        prev.permissionScreen == next.permissionScreen &&
        prev.permissionInput == next.permissionInput &&
        prev.viewing == next.viewing;
  }

  AgentThread? _findThread(String sessionId) {
    for (final thread in workspace.threads) {
      if (WorkspaceBridge.idOf(thread) == sessionId) {
        return thread;
      }
    }
    for (final thread in workspace.threads) {
      if (thread.id == sessionId || thread.record?.id == sessionId) {
        return thread;
      }
    }
    return null;
  }

  static String _resolveClientOpId(
    V3RpcRequest request,
    Map<String, Object?> params,
  ) {
    if (request.clientOpId.isNotEmpty) {
      return clientOpIdKey(request.clientOpId);
    }
    final fromJson = params['clientOpId'];
    return fromJson is String ? fromJson : '';
  }

  static Map<String, String> _etagCursorToMap(proto.EtagCursor cursor) => {
    if (cursor.modelsEtag.isNotEmpty)
      StaticResourceKind.choices.wireName: cursor.modelsEtag,
    if (cursor.botsPersonaEtag.isNotEmpty)
      StaticResourceKind.botPersonas.wireName: cursor.botsPersonaEtag,
    if (cursor.groupsRulesEtag.isNotEmpty)
      StaticResourceKind.groupRules.wireName: cursor.groupsRulesEtag,
    if (cursor.projectIconsEtag.isNotEmpty)
      StaticResourceKind.projectIcons.wireName: cursor.projectIconsEtag,
    if (cursor.extensionsEtag.isNotEmpty)
      StaticResourceKind.extensions.wireName: cursor.extensionsEtag,
    if (cursor.relayDirEtag.isNotEmpty) 'relay_dir': cursor.relayDirEtag,
  };

  static CatalogSessionStatus _catalogSessionStatus(LinkSessionStatus status) =>
      switch (status) {
        LinkSessionStatus.needsInput => CatalogSessionStatus.needsInput,
        LinkSessionStatus.running => CatalogSessionStatus.running,
        LinkSessionStatus.idle => CatalogSessionStatus.idle,
      };

  static SyncChatRole _roleOf(ChatItem item) => switch (item) {
    UserMessageItem() => SyncChatRole.user,
    ToolCallItem() || TerminalItem() || CodeDiffItem() => SyncChatRole.tool,
    NoticeItem() ||
    KernelSwitchItem() ||
    LiveStatusItem() => SyncChatRole.system,
    AssistantTextItem() ||
    ThinkingItem() ||
    AgentItem() ||
    PlanItem() => SyncChatRole.assistant,
  };

  static Map<String, String> _extractTextFields(
    ChatItem item,
    Map<String, Object?> encoded,
  ) => switch (item) {
    UserMessageItem(:final text) => {'text': text},
    AssistantTextItem(:final text) => {'text': text},
    ThinkingItem(:final text) => {'thinking': text},
    ToolCallItem() => {
      if (encoded['output'] case final String out) 'tool_output': out,
    },
    TerminalItem() => {
      if (encoded['output'] case final String out) 'tool_output': out,
    },
    _ => const {},
  };

  static bool _looksLikeJsonObject(Uint8List payload) {
    for (final byte in payload) {
      if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) {
        continue;
      }
      return byte == 0x7B; // '{'
    }
    return false;
  }

  static Map<String, Object?> _decodeJsonMap(Uint8List payload) {
    if (payload.isEmpty) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(payload));
    } on FormatException catch (error) {
      throw V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid JSON payload: ${error.message}',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const V3ProtocolException(
        proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Expected JSON object payload',
      );
    }
    return decoded;
  }

  static Uint8List _encodeJson(Map<String, Object?> map) =>
      Uint8List.fromList(utf8.encode(jsonEncode(map)));

  /// Materializes a legacy [LinkPieces] stream into a JSON-encodable map for
  /// Protocol v3 JSON-RPC replies without ever throwing
  /// `JsonUnsupportedObjectError`. Files larger than [maxBytes] cancel the
  /// stream immediately without buffering and return `{'tooLarge': true, ...}`.
  static Future<Map<String, Object?>> materializeLinkPiecesForV3(
    LinkPieces pieces, {
    int maxBytes = LinkLimits.download,
  }) async {
    if (pieces.size > maxBytes) {
      final sub = pieces.bytes.listen((_) {}, onError: (Object _) {});
      await sub.cancel();
      return {'tooLarge': true, 'size': pieces.totalSize ?? pieces.size};
    }
    final builder = BytesBuilder(copy: false);
    final iterator = StreamIterator<Uint8List>(pieces.bytes);
    try {
      while (await iterator.moveNext()) {
        final chunk = iterator.current;
        if (builder.length + chunk.length > maxBytes) {
          await iterator.cancel();
          return {
            'tooLarge': true,
            'size': pieces.totalSize ?? (builder.length + chunk.length),
          };
        }
        builder.add(chunk);
      }
    } finally {
      await iterator.cancel();
    }
    final bytes = builder.takeBytes();
    return {
      'data': base64Encode(bytes),
      'size': bytes.length,
      if (pieces.offset > 0) 'offset': pieces.offset,
      if (pieces.totalSize != null) 'totalSize': pieces.totalSize,
    };
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Helper matching `alpnV3` for callers verifying negotiated ALPN.
  static bool isV3Connection(V3Connection connection) =>
      connection.negotiatedAlpn == proto.alpnV3;
}

/// Managed [BlobByteChannel] supporting explicit subscription/buffer disposal.
abstract interface class ManagedBlobChannel implements BlobByteChannel {
  void dispose();
}

final class _WatchedBoard {
  _WatchedBoard({
    required this.boardKey,
    required this.sessionId,
    required this.runtime,
    required this.onChanged,
  }) {
    runtime.addListener(onChanged);
  }

  final String boardKey;
  String sessionId;
  final OrchestratorRuntime runtime;
  final void Function() onChanged;
  Timer? timer;
  int lastProjectedSeq = 0;
  final Map<String, String> lastPresenceSig = {};
  String? lastSnapshotEncoded;
  bool disposed = false;

  void dispose() {
    if (disposed) return;
    disposed = true;
    timer?.cancel();
    timer = null;
    runtime.removeListener(onChanged);
  }
}

final class _AttachedV3Peer {
  _AttachedV3Peer({
    required this.peerId,
    required this.peer,
    required this.authGuard,
    required this.allowedSessions,
    required this.away,
    required this.unsubscribeRevocation,
  });

  final String peerId;
  final V3Peer peer;
  final AuthGuard? authGuard;
  final Set<String>? allowedSessions;
  bool away;
  final void Function()? unsubscribeRevocation;

  final Set<ManagedBlobChannel> _activeBlobChannels = {};
  V3RoutedFramedStream? _pushStream;
  Future<V3RoutedFramedStream>? _openingPush;
  Future<void> _sendChain = Future<void>.value();
  bool _disposed = false;

  void addBlobChannel(ManagedBlobChannel channel) {
    if (_disposed) {
      channel.reset();
      return;
    }
    _activeBlobChannels.add(channel);
  }

  void removeBlobChannel(ManagedBlobChannel channel) {
    _activeBlobChannels.remove(channel);
  }

  void enqueuePush(
    int subscriptionId,
    Uint8List payload, {
    String method = '',
  }) {
    if (_disposed || peer.isClosed) return;
    _sendChain = _sendChain.then((_) async {
      if (_disposed || peer.isClosed) return;
      try {
        final stream = await _ensurePushStream();
        if (_disposed || stream.isClosed) return;
        await peer.sendPushFrame(
          stream,
          subscriptionId: subscriptionId,
          payload: payload,
          method: method,
        );
      } on Object {
        // Peer disconnected or stream reset; isolate from other subscribers.
      }
    });
  }

  Future<V3RoutedFramedStream> _ensurePushStream() async {
    final existing = _pushStream;
    if (existing != null && !existing.isClosed) return existing;
    final inFlight = _openingPush;
    if (inFlight != null) return inFlight;

    final future = peer
        .openPushStream(priority: proto.QuicPriority.QUIC_PRIORITY_HIGH)
        .then((stream) {
          _openingPush = null;
          if (_disposed) {
            stream.reset();
            throw const V3ClosedException('detached');
          }
          _pushStream = stream;
          return stream;
        });
    _openingPush = future;
    try {
      return await future;
    } on Object {
      _openingPush = null;
      rethrow;
    }
  }

  Future<void> dispose({bool closePeer = false}) async {
    if (_disposed) return;
    _disposed = true;
    unsubscribeRevocation?.call();
    final blobs = List<ManagedBlobChannel>.of(_activeBlobChannels);
    _activeBlobChannels.clear();
    for (final blob in blobs) {
      blob.reset();
    }
    final stream = _pushStream;
    _pushStream = null;
    if (stream != null && !stream.isClosed) {
      stream.reset();
    }
    await _sendChain;
    if (closePeer && !peer.isClosed) {
      await peer.close();
    }
  }
}

const int _blobReadHighWatermarkBytes = 512 * 1024;
const int _blobReadLowWatermarkBytes = 128 * 1024;

/// Adapts a [V3RawStream] into a [BlobByteChannel] for [BlobTransferSession].
///
/// Use [inbound] on the server side (re-injects the `0x04` `STREAM_KIND_BLOB`
/// prefix consumed by `V3Router`) and [outbound] on the client side (strips
/// the leading `0x04` prefix written by `BlobTransferSession`, because
/// `V3Router.openBlob` already prefixes it).
class V3RawBlobByteChannel implements ManagedBlobChannel {
  V3RawBlobByteChannel._(
    this._stream, {
    int? prependPrefixByte,
    required bool stripFirstPrefixByte,
  }) : _prependPrefix = prependPrefixByte,
       _stripOutboundPrefix = stripFirstPrefixByte {
    _sub = _stream.bytes.listen(
      (chunk) {
        if (_disposed) return;
        _queue.addLast(chunk);
        _bufferedBytes += chunk.length;
        if (_bufferedBytes >= _blobReadHighWatermarkBytes && !_sub.isPaused) {
          _sub.pause();
        }
        _wakeWaiter();
      },
      onError: (Object error, StackTrace stack) {
        _error = error;
        _done = true;
        _wakeWaiter();
      },
      onDone: () {
        _done = true;
        _wakeWaiter();
      },
    );
  }

  factory V3RawBlobByteChannel.inbound(
    V3RawStream stream, {
    int prefixByte = BlobTransferCodec.streamKindBlob,
  }) => V3RawBlobByteChannel._(
    stream,
    prependPrefixByte: prefixByte,
    stripFirstPrefixByte: false,
  );

  factory V3RawBlobByteChannel.outbound(V3RawStream stream) =>
      V3RawBlobByteChannel._(
        stream,
        prependPrefixByte: null,
        stripFirstPrefixByte: true,
      );

  final V3RawStream _stream;
  late final StreamSubscription<Uint8List> _sub;
  final Queue<Uint8List> _queue = Queue<Uint8List>();
  int _bufferedBytes = 0;
  Completer<void>? _waiter;
  int? _prependPrefix;
  bool _stripOutboundPrefix;
  Object? _error;
  bool _done = false;
  bool _finished = false;
  bool _disposed = false;

  void _wakeWaiter() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) async {
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    final prefix = _prependPrefix;
    if (prefix != null) {
      _prependPrefix = null;
      return Uint8List.fromList([prefix]);
    }
    while (_queue.isEmpty) {
      if (_done) {
        final err = _error;
        if (err != null) throw BlobProtocolException('$err');
        return null;
      }
      final waiter = _waiter ??= Completer<void>();
      await waiter.future;
    }
    final next = _queue.removeFirst();
    final Uint8List out;
    if (next.length <= maxBytes) {
      out = next;
    } else {
      _queue.addFirst(Uint8List.sublistView(next, maxBytes));
      out = Uint8List.fromList(Uint8List.sublistView(next, 0, maxBytes));
    }
    _bufferedBytes -= out.length;
    if (_bufferedBytes <= _blobReadLowWatermarkBytes &&
        _sub.isPaused &&
        !_disposed) {
      _sub.resume();
    }
    return out;
  }

  @override
  Future<void> write(List<int> data) async {
    var slice = data;
    if (_stripOutboundPrefix && slice.isNotEmpty) {
      _stripOutboundPrefix = false;
      if (slice[0] == BlobTransferCodec.streamKindBlob) {
        if (slice.length == 1) return;
        slice = slice.sublist(1);
      }
    }
    if (slice.isEmpty) return;
    await _stream.write(slice is Uint8List ? slice : Uint8List.fromList(slice));
  }

  @override
  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    await _stream.finish();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _prependPrefix = null;
    _queue.clear();
    _bufferedBytes = 0;
    _done = true;
    unawaited(_sub.cancel());
    _wakeWaiter();
  }

  @override
  void reset() {
    _finished = true;
    dispose();
    _stream.reset();
  }
}

/// Adapts a [V3FramedStream] into a [BlobByteChannel] for [BlobTransferSession].
class V3FramedBlobByteChannel implements ManagedBlobChannel {
  V3FramedBlobByteChannel._(
    this._stream, {
    int? prependPrefixByte,
    required bool stripFirstPrefixByte,
  }) : _prependPrefix = prependPrefixByte,
       _stripOutboundPrefix = stripFirstPrefixByte {
    _sub = _stream.frames.listen(
      (frame) {
        if (_disposed) return;
        final wire = frame.encodeWire();
        _readQueue.addLast(wire);
        _bufferedBytes += wire.length;
        if (_bufferedBytes >= _blobReadHighWatermarkBytes && !_sub.isPaused) {
          _sub.pause();
        }
        _wakeWaiter();
      },
      onError: (Object error, StackTrace stack) {
        _error = error;
        _done = true;
        _wakeWaiter();
      },
      onDone: () {
        _done = true;
        _wakeWaiter();
      },
    );
  }

  factory V3FramedBlobByteChannel.inbound(
    V3FramedStream stream, {
    int prefixByte = BlobTransferCodec.streamKindBlob,
  }) => V3FramedBlobByteChannel._(
    stream,
    prependPrefixByte: prefixByte,
    stripFirstPrefixByte: false,
  );

  factory V3FramedBlobByteChannel.outbound(V3FramedStream stream) =>
      V3FramedBlobByteChannel._(
        stream,
        prependPrefixByte: null,
        stripFirstPrefixByte: true,
      );

  final V3FramedStream _stream;
  late final StreamSubscription<V3Frame> _sub;
  final Queue<Uint8List> _readQueue = Queue<Uint8List>();
  int _bufferedBytes = 0;
  final BytesBuilder _writeBuf = BytesBuilder(copy: false);
  Future<void> _writeChain = Future<void>.value();
  Completer<void>? _waiter;
  int? _prependPrefix;
  bool _stripOutboundPrefix;
  Object? _error;
  bool _done = false;
  bool _finished = false;
  bool _disposed = false;

  void _wakeWaiter() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) async {
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    final prefix = _prependPrefix;
    if (prefix != null) {
      _prependPrefix = null;
      return Uint8List.fromList([prefix]);
    }
    while (_readQueue.isEmpty) {
      if (_done) {
        final err = _error;
        if (err != null) throw BlobProtocolException('$err');
        return null;
      }
      final waiter = _waiter ??= Completer<void>();
      await waiter.future;
    }
    final next = _readQueue.removeFirst();
    final Uint8List out;
    if (next.length <= maxBytes) {
      out = next;
    } else {
      _readQueue.addFirst(Uint8List.sublistView(next, maxBytes));
      out = Uint8List.fromList(Uint8List.sublistView(next, 0, maxBytes));
    }
    _bufferedBytes -= out.length;
    if (_bufferedBytes <= _blobReadLowWatermarkBytes &&
        _sub.isPaused &&
        !_disposed) {
      _sub.resume();
    }
    return out;
  }

  @override
  Future<void> write(List<int> data) {
    final copy = Uint8List.fromList(data);
    final next = _writeChain.then((_) => _writeSerialized(copy));
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeSerialized(Uint8List data) async {
    var slice = data;
    if (_stripOutboundPrefix && slice.isNotEmpty) {
      _stripOutboundPrefix = false;
      if (slice[0] == BlobTransferCodec.streamKindBlob) {
        if (slice.length == 1) return;
        slice = Uint8List.sublistView(slice, 1);
      }
    }
    if (slice.isEmpty) return;
    _writeBuf.add(slice);

    while (_writeBuf.length >= BlobTransferCodec.frameHeaderLength) {
      final all = _writeBuf.takeBytes();
      final bodyLen = (all[0] << 24) | (all[1] << 16) | (all[2] << 8) | all[3];
      if (bodyLen > BlobTransferCodec.maxFrameBodyLength) {
        throw BlobProtocolException(
          'Blob frame body length $bodyLen exceeds maximum '
          '${BlobTransferCodec.maxFrameBodyLength}',
        );
      }
      final frameTotal = BlobTransferCodec.frameHeaderLength + bodyLen;
      if (all.length < frameTotal) {
        _writeBuf.add(all);
        break;
      }
      final flags = all[4];
      final dictId = all[5];
      final body = Uint8List.fromList(
        Uint8List.sublistView(
          all,
          BlobTransferCodec.frameHeaderLength,
          frameTotal,
        ),
      );
      if (all.length > frameTotal) {
        _writeBuf.add(Uint8List.sublistView(all, frameTotal));
      }
      await _stream.sendFrame(flags, dictId, body);
    }
  }

  @override
  Future<void> finish() async {
    await _writeChain;
    if (_finished) return;
    _finished = true;
    await _stream.finish();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _prependPrefix = null;
    _readQueue.clear();
    _bufferedBytes = 0;
    _done = true;
    unawaited(_sub.cancel());
    _wakeWaiter();
  }

  @override
  void reset() {
    _finished = true;
    dispose();
    _stream.reset();
  }
}
