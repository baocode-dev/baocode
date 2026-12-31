import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'catalog_sync.dart';
import 'idempotency_conflict.dart';
import 'session_sync.dart';

// ---------------------------------------------------------------------------
// #1785 Orchestrator Event-Sourced Board Stream + Ephemeral Presence
// ---------------------------------------------------------------------------

/// Append-only event types in the Orchestrator board log (`#1785`).
///
/// Mirrors `baocode.v3.OrchestratorEventType`.
enum OrchestratorEventType {
  unspecified,
  title,
  spawn,
  post,
  model,
  pause,
  resume,
  merge,
  kill,
  close,
}

/// Ephemeral runtime state of an Orchestrator board member.
///
/// Mirrors `baocode.v3.OrchestratorLiveStatus`.
enum OrchestratorLiveStatus { unspecified, working, waiting, stopped, killed }

/// Immutable event appended to an [OrchestratorBoardStream].
class OrchestratorEvent {
  OrchestratorEvent({
    required this.seq,
    required this.tsMs,
    required this.type,
    Map<String, Object?> payload = const {},
    this.clientOpId = '',
  }) : payload = Map.unmodifiable(payload);

  final int seq;
  final int tsMs;
  final OrchestratorEventType type;
  final Map<String, Object?> payload;
  final String clientOpId;

  Map<String, Object?> toJson() => {
    'seq': seq,
    'tsMs': tsMs,
    'type': type.name,
    if (payload.isNotEmpty) 'payload': payload,
    if (clientOpId.isNotEmpty) 'clientOpId': clientOpId,
  };

  factory OrchestratorEvent.fromJson(Map<String, Object?> json) =>
      OrchestratorEvent(
        seq: (json['seq'] as num).toInt(),
        tsMs: (json['tsMs'] as num).toInt(),
        type: OrchestratorEventType.values.firstWhere(
          (t) => t.name == json['type'],
          orElse: () => OrchestratorEventType.unspecified,
        ),
        payload:
            (json['payload'] as Map<String, Object?>?) ??
            const <String, Object?>{},
        clientOpId: (json['clientOpId'] as String?) ?? '',
      );
}

/// Ephemeral, non-persisted live execution status of a board member.
///
/// Never appended to the durable event log and never advances `seq`.
class MemberPresence {
  const MemberPresence({
    required this.boardKey,
    required this.memberName,
    this.sessionId = '',
    required this.status,
    this.activeTool = '',
    required this.updatedAtMs,
  });

  final String boardKey;
  final String memberName;
  final String sessionId;
  final OrchestratorLiveStatus status;
  final String activeTool;
  final int updatedAtMs;

  Map<String, Object?> toJson() => {
    'boardKey': boardKey,
    'memberName': memberName,
    if (sessionId.isNotEmpty) 'sessionId': sessionId,
    'status': status.name,
    if (activeTool.isNotEmpty) 'activeTool': activeTool,
    'updatedAtMs': updatedAtMs,
  };
}

/// Contiguous incremental board event slice returned by `since_seq` queries.
class BoardDelta {
  BoardDelta({
    required this.boardKey,
    required this.epoch,
    required this.fromSeq,
    required this.toSeq,
    required List<OrchestratorEvent> events,
    List<MemberPresence> presence = const [],
    this.hasMore = false,
    this.truncated = false,
  }) : events = List.unmodifiable(events),
       presence = List.unmodifiable(presence);

  final String boardKey;
  final int epoch;
  final int fromSeq;
  final int toSeq;
  final List<OrchestratorEvent> events;
  final List<MemberPresence> presence;
  final bool hasMore;

  /// `true` when `sinceSeq` fell outside the retained ring window or ahead of
  /// `headSeq`, signaling the client must resync from the retained log.
  final bool truncated;

  bool get needsResync => truncated;

  Map<String, Object?> toJson() => {
    'boardKey': boardKey,
    'epoch': epoch,
    'fromSeq': fromSeq,
    'toSeq': toSeq,
    'events': [for (final e in events) e.toJson()],
    if (presence.isNotEmpty) 'presence': [for (final p in presence) p.toJson()],
    if (hasMore) 'hasMore': hasMore,
    if (truncated) 'truncated': truncated,
  };
}

/// Event-sourced Orchestrator board stream (`#1785`) supporting uniform
/// `since_seq` catch-up with ring-overflow detection plus ephemeral,
/// non-persisted [MemberPresence].
class OrchestratorBoardStream {
  OrchestratorBoardStream({
    required this.boardKey,
    int epoch = 1,
    this.maxEvents = 5000,
    int Function()? nowMs,
  }) : assert(epoch > 0, 'epoch must be positive'),
       assert(maxEvents > 0, 'maxEvents must be positive'),
       _epoch = epoch,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final String boardKey;
  final int maxEvents;
  final int Function() _nowMs;

  int _epoch;
  int _headSeq = 0;
  final Queue<OrchestratorEvent> _events = Queue<OrchestratorEvent>();
  final Map<String, MemberPresence> _presence = {};

  int get epoch => _epoch;
  int get headSeq => _headSeq;
  int get retainedEventCount => _events.length;

  /// Earliest sequence currently retained in the board ring (`0` if empty).
  int get oldestRetainedSeq => _events.isEmpty ? 0 : _events.first.seq;

  /// Current ephemeral presence snapshot (never persisted in the event log).
  List<MemberPresence> get presence => List.unmodifiable(_presence.values);

  /// Appends an immutable event with the next monotonic sequence number.
  OrchestratorEvent appendEvent({
    required OrchestratorEventType type,
    Map<String, Object?> payload = const {},
    String clientOpId = '',
    int? tsMs,
  }) {
    final event = OrchestratorEvent(
      seq: ++_headSeq,
      tsMs: tsMs ?? _nowMs(),
      type: type,
      payload: payload,
      clientOpId: clientOpId,
    );
    _events.addLast(event);
    while (_events.length > maxEvents) {
      _events.removeFirst();
    }
    return event;
  }

  /// Updates a member's ephemeral live presence without modifying the durable
  /// event log or advancing [headSeq].
  MemberPresence updatePresence(MemberPresence memberPresence) {
    assert(
      memberPresence.boardKey == boardKey,
      'presence boardKey "${memberPresence.boardKey}" does not match "$boardKey"',
    );
    _presence[memberPresence.memberName] = memberPresence;
    return memberPresence;
  }

  /// Removes ephemeral presence for [memberName].
  void removePresence(String memberName) {
    _presence.remove(memberName);
  }

  /// Returns contiguous immutable events strictly after [sinceSeq].
  ///
  /// When [sinceSeq] is negative, ahead of [headSeq], or older than the
  /// retained ring window, returns a [BoardDelta] with `truncated: true` so
  /// callers trigger a resync instead of silently skipping evicted events.
  BoardDelta eventsSince(
    int sinceSeq, {
    int limit = 256,
    bool includePresence = false,
  }) {
    assert(limit > 0, 'limit must be positive');

    if (sinceSeq < 0 || sinceSeq > _headSeq) {
      return BoardDelta(
        boardKey: boardKey,
        epoch: _epoch,
        fromSeq: sinceSeq,
        toSeq: _headSeq,
        events: const [],
        presence: includePresence ? presence : const [],
        truncated: true,
      );
    }

    if (sinceSeq == _headSeq) {
      return BoardDelta(
        boardKey: boardKey,
        epoch: _epoch,
        fromSeq: sinceSeq,
        toSeq: _headSeq,
        events: const [],
        presence: includePresence ? presence : const [],
      );
    }

    if (_events.isEmpty || sinceSeq < _events.first.seq - 1) {
      return BoardDelta(
        boardKey: boardKey,
        epoch: _epoch,
        fromSeq: sinceSeq,
        toSeq: _headSeq,
        events: const [],
        presence: includePresence ? presence : const [],
        truncated: true,
      );
    }

    final slice = <OrchestratorEvent>[];
    var hasMore = false;
    for (final event in _events) {
      if (event.seq <= sinceSeq) continue;
      if (slice.length >= limit) {
        hasMore = true;
        break;
      }
      slice.add(event);
    }
    final toSeq = slice.isEmpty ? sinceSeq : slice.last.seq;
    return BoardDelta(
      boardKey: boardKey,
      epoch: _epoch,
      fromSeq: sinceSeq,
      toSeq: toSeq,
      events: slice,
      presence: includePresence ? presence : const [],
      hasMore: hasMore,
    );
  }

  /// Returns all currently retained events in ascending sequence order (paged
  /// by [limit]), used when recovering from ring overflow or epoch reset.
  BoardDelta retainedSnapshot({
    int afterSeq = 0,
    int limit = 256,
    bool includePresence = false,
  }) {
    assert(limit > 0, 'limit must be positive');
    final slice = <OrchestratorEvent>[];
    var hasMore = false;
    for (final event in _events) {
      if (event.seq <= afterSeq) continue;
      if (slice.length >= limit) {
        hasMore = true;
        break;
      }
      slice.add(event);
    }
    final toSeq = slice.isEmpty ? _headSeq : slice.last.seq;
    return BoardDelta(
      boardKey: boardKey,
      epoch: _epoch,
      fromSeq: oldestRetainedSeq > 0 ? oldestRetainedSeq - 1 : 0,
      toSeq: toSeq,
      events: slice,
      presence: includePresence ? presence : const [],
      hasMore: hasMore,
      truncated: afterSeq == 0 && oldestRetainedSeq > 1,
    );
  }

  /// Resets the board stream (bumps epoch and clears retained history).
  void reset() {
    _epoch += 1;
    _headSeq = 0;
    _events.clear();
    _presence.clear();
  }
}

// ---------------------------------------------------------------------------
// Host-Shared O(1) Fan-Out SyncHub Scheduler
// ---------------------------------------------------------------------------

/// Stream kind tracked by [SyncHub] peer subscriptions.
enum SyncStreamKind { catalog, session, board, presence }

typedef _StreamKey = (SyncStreamKind, String);

/// Default stream identifier for the host's global catalog stream.
const String kCatalogStreamId = 'catalog';

/// Pre-encoded immutable packet fanned out zero-copy to `K` subscribed peers.
class SyncEnvelopePacket {
  SyncEnvelopePacket({
    required this.streamId,
    required this.streamKind,
    required this.epoch,
    required this.fromSeq,
    required this.toSeq,
    required this.encodedBytes,
    this.ephemeral = false,
  });

  final String streamId;
  final SyncStreamKind streamKind;
  final int epoch;
  final int fromSeq;
  final int toSeq;

  /// Encoded wire payload produced **once** and shared across all recipients.
  final Uint8List encodedBytes;

  /// True for transient broadcasts (e.g. [MemberPresence]) that never enter
  /// durable logs or dirty catch-up backlogs.
  final bool ephemeral;

  int get byteLength => encodedBytes.length;
}

/// Tracks a single `(peerId, streamKind, streamId)` subscription cursor.
class PeerSubscription {
  PeerSubscription({
    required this.peerId,
    required this.streamId,
    required this.streamKind,
    this.ackedSeq = 0,
    this.ackedEpoch = 1,
    this.away = false,
  });

  final String peerId;
  final String streamId;
  final SyncStreamKind streamKind;
  int ackedSeq;
  int ackedEpoch;
  bool away;

  /// Earliest missed sequence while the peer was marked [away].
  int? _dirtySinceSeq;
  int _dirtyCount = 0;

  bool get isDirty => _dirtyCount > 0;
  int? get dirtySinceSeq => _dirtySinceSeq;
  int get dirtyCount => _dirtyCount;

  void _markDirty(int fromSeq) {
    if (_dirtySinceSeq == null || fromSeq < _dirtySinceSeq!) {
      _dirtySinceSeq = fromSeq;
    }
    _dirtyCount += 1;
  }

  void _clearDirty() {
    _dirtySinceSeq = null;
    _dirtyCount = 0;
  }

  void _advanceCursor(int epoch, int seq) {
    if (epoch != ackedEpoch) {
      ackedEpoch = epoch;
      ackedSeq = seq;
    } else if (seq > ackedSeq) {
      ackedSeq = seq;
    }
  }
}

/// Injectable encoder transforming a JSON-compatible event map into wire bytes.
///
/// Defaults to compact UTF-8 JSON; Wave 3 can swap in Protobuf + Zstd without
/// changing [SyncHub] scheduling logic.
typedef SyncPacketEncoder = Uint8List Function(Map<String, Object?> payload);

Uint8List _defaultPacketEncoder(Map<String, Object?> payload) =>
    Uint8List.fromList(utf8.encode(jsonEncode(payload)));

/// Callback invoked by [SyncHub] to deliver a pre-encoded packet to one peer.
typedef SyncPacketSink = void Function(
  String peerId,
  SyncEnvelopePacket packet,
);

/// Optional callback invoked when a peer's sink throws during fan-out or
/// catch-up so failures are isolated from all other subscribers.
typedef SyncSinkErrorHandler = void Function(
  String peerId,
  Object error,
  StackTrace stackTrace,
);

/// Telemetry counters exported by [SyncHub] for verifying `O(1)` fan-out.
class SyncHubStats {
  const SyncHubStats({
    required this.encodeCalls,
    required this.deliveryCalls,
    required this.bytesEncoded,
    required this.bytesDelivered,
    required this.activePeers,
    required this.awayPeers,
    required this.dirtySubscriptions,
    required this.streamBucketCount,
    required this.sinkErrors,
  });

  final int encodeCalls;
  final int deliveryCalls;
  final int bytesEncoded;
  final int bytesDelivered;
  final int activePeers;
  final int awayPeers;
  final int dirtySubscriptions;
  final int streamBucketCount;
  final int sinkErrors;
}

/// Host-authoritative shared incremental sync scheduler.
///
/// Coordinates:
/// - Global [CatalogSyncLog] (`(epoch, catalogSeq)` + Sliding Sync + ETags)
/// - Per-session [SessionSyncEngine] instances (immutable chunks + tail deltas)
/// - Per-board [OrchestratorBoardStream] instances (`#1785` + live presence)
/// - [IdempotencyLedger], [InteractionArbiter], [ConfigCas], and
///   [ReadWatermarkTracker] (`#520` conflict convergence)
/// - Multi-peer subscriptions with `O(1)` encode-once, zero-copy fan-out to
///   `K` clients, isolated sink error handling, epoch-aware cursor tracking,
///   and looped `hasMore` incremental catch-up on resume from `away`.
class SyncHub {
  SyncHub({
    CatalogSyncLog? catalog,
    IdempotencyLedger? idempotencyLedger,
    InteractionArbiter? interactionArbiter,
    ConfigCas<Map<String, Object?>>? sessionConfigCas,
    ReadWatermarkTracker? readWatermarks,
    SyncPacketEncoder? encoder,
    this.onSinkError,
    this.catchUpBatchLimit = 256,
    int Function()? nowMs,
  }) : assert(catchUpBatchLimit > 0, 'catchUpBatchLimit must be positive'),
       catalog = catalog ?? CatalogSyncLog(nowMs: nowMs),
       idempotency = idempotencyLedger ?? MemoryIdempotencyLedger(nowMs: nowMs),
       interactions = interactionArbiter ?? InteractionArbiter(nowMs: nowMs),
       configCas = sessionConfigCas ?? ConfigCas<Map<String, Object?>>(),
       readWatermarks = readWatermarks ?? ReadWatermarkTracker(nowMs: nowMs),
       _encoder = encoder ?? _defaultPacketEncoder,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final CatalogSyncLog catalog;
  final IdempotencyLedger idempotency;
  final InteractionArbiter interactions;
  final ConfigCas<Map<String, Object?>> configCas;
  final ReadWatermarkTracker readWatermarks;
  final SyncPacketEncoder _encoder;
  final SyncSinkErrorHandler? onSinkError;
  final int catchUpBatchLimit;
  final int Function() _nowMs;

  final Map<String, SessionSyncEngine> _sessions = {};
  final Map<String, OrchestratorBoardStream> _boards = {};

  final Map<String, SyncPacketSink> _sinks = {};
  final Map<String, bool> _peerAway = {};
  final Map<_StreamKey, Map<String, PeerSubscription>> _subsByStream = {};

  int _encodeCalls = 0;
  int _deliveryCalls = 0;
  int _bytesEncoded = 0;
  int _bytesDelivered = 0;
  int _sinkErrors = 0;

  /// Snapshot of efficiency and fan-out counters.
  SyncHubStats get stats {
    var active = 0;
    var away = 0;
    for (final peerId in _sinks.keys) {
      if (_peerAway[peerId] ?? false) {
        away += 1;
      } else {
        active += 1;
      }
    }
    var dirty = 0;
    for (final subs in _subsByStream.values) {
      for (final sub in subs.values) {
        if (sub.isDirty) dirty += 1;
      }
    }
    return SyncHubStats(
      encodeCalls: _encodeCalls,
      deliveryCalls: _deliveryCalls,
      bytesEncoded: _bytesEncoded,
      bytesDelivered: _bytesDelivered,
      activePeers: active,
      awayPeers: away,
      dirtySubscriptions: dirty,
      streamBucketCount: _subsByStream.length,
      sinkErrors: _sinkErrors,
    );
  }

  /// Registers or retrieves a [SessionSyncEngine] for [sessionId].
  SessionSyncEngine sessionEngine(
    String sessionId, {
    int epoch = 1,
    int chunkSize = SessionSyncEngine.defaultChunkSize,
    bool sealOnTurnBoundary = true,
    ChunkHashGenerator? chunkHashGenerator,
  }) {
    return _sessions.putIfAbsent(
      sessionId,
      () => SessionSyncEngine(
        sessionId: sessionId,
        epoch: epoch,
        chunkSize: chunkSize,
        sealOnTurnBoundary: sealOnTurnBoundary,
        chunkHashGenerator: chunkHashGenerator,
        nowMs: _nowMs,
      ),
    );
  }

  /// Releases a session engine and drops its subscription bucket.
  bool removeSession(String sessionId) {
    _subsByStream.remove((SyncStreamKind.session, sessionId));
    return _sessions.remove(sessionId) != null;
  }

  /// Registers or retrieves an [OrchestratorBoardStream] for [boardKey].
  OrchestratorBoardStream boardStream(
    String boardKey, {
    int epoch = 1,
    int maxEvents = 5000,
  }) {
    return _boards.putIfAbsent(
      boardKey,
      () => OrchestratorBoardStream(
        boardKey: boardKey,
        epoch: epoch,
        maxEvents: maxEvents,
        nowMs: _nowMs,
      ),
    );
  }

  /// Releases a board stream and drops its board/presence subscription buckets.
  bool removeBoard(String boardKey) {
    _subsByStream.remove((SyncStreamKind.board, boardKey));
    _subsByStream.remove((SyncStreamKind.presence, boardKey));
    return _boards.remove(boardKey) != null;
  }

  int _currentEpochFor(SyncStreamKind kind, String streamId) {
    switch (kind) {
      case SyncStreamKind.catalog:
        return catalog.epoch;
      case SyncStreamKind.session:
        return _sessions[streamId]?.epoch ?? 1;
      case SyncStreamKind.board:
      case SyncStreamKind.presence:
        return _boards[streamId]?.epoch ?? 1;
    }
  }

  /// Registers or updates a connected peer and its delivery sink.
  ///
  /// When re-registering an existing peer, propagates the new [away] flag to
  /// all of its active subscriptions and triggers catch-up if transitioning
  /// from `away: true` to `away: false`.
  void registerPeer(String peerId, SyncPacketSink sink, {bool away = false}) {
    final existed = _sinks.containsKey(peerId);
    final wasAway = _peerAway[peerId] ?? false;
    _sinks[peerId] = sink;
    _peerAway[peerId] = away;

    if (existed) {
      for (final subs in _subsByStream.values) {
        final sub = subs[peerId];
        if (sub != null) {
          sub.away = away;
        }
      }
      if (wasAway && !away) {
        _catchUpPeer(peerId);
      }
    }
  }

  /// Removes a peer, all of its active subscriptions, and any empty buckets.
  void unregisterPeer(String peerId) {
    _sinks.remove(peerId);
    _peerAway.remove(peerId);
    final emptyKeys = <_StreamKey>[];
    for (final entry in _subsByStream.entries) {
      entry.value.remove(peerId);
      if (entry.value.isEmpty) {
        emptyKeys.add(entry.key);
      }
    }
    for (final key in emptyKeys) {
      _subsByStream.remove(key);
    }
  }

  /// Subscribes [peerId] to `(streamKind, streamId)` starting from
  /// `(ackedEpoch, ackedSeq)`.
  PeerSubscription subscribe({
    required String peerId,
    required String streamId,
    required SyncStreamKind streamKind,
    int ackedSeq = 0,
    int? ackedEpoch,
  }) {
    if (!_sinks.containsKey(peerId)) {
      throw StateError('Peer "$peerId" must be registered before subscribing.');
    }
    final key = (streamKind, streamId);
    final subs = _subsByStream.putIfAbsent(key, () => {});
    final sub = PeerSubscription(
      peerId: peerId,
      streamId: streamId,
      streamKind: streamKind,
      ackedSeq: ackedSeq,
      ackedEpoch: ackedEpoch ?? _currentEpochFor(streamKind, streamId),
      away: _peerAway[peerId] ?? false,
    );
    subs[peerId] = sub;
    return sub;
  }

  /// Unsubscribes [peerId] from [streamId] (optionally scoped by [streamKind])
  /// and prunes empty inner subscription maps.
  void unsubscribe(
    String peerId,
    String streamId, {
    SyncStreamKind? streamKind,
  }) {
    if (streamKind != null) {
      final key = (streamKind, streamId);
      final subs = _subsByStream[key];
      if (subs == null) return;
      subs.remove(peerId);
      if (subs.isEmpty) {
        _subsByStream.remove(key);
      }
      return;
    }
    final emptyKeys = <_StreamKey>[];
    for (final entry in _subsByStream.entries) {
      if (entry.key.$2 != streamId) continue;
      entry.value.remove(peerId);
      if (entry.value.isEmpty) {
        emptyKeys.add(entry.key);
      }
    }
    for (final key in emptyKeys) {
      _subsByStream.remove(key);
    }
  }

  /// Looks up the current subscription state for `(peerId, streamId)`.
  PeerSubscription? subscriptionOf(
    String peerId,
    String streamId, {
    SyncStreamKind? streamKind,
  }) {
    if (streamKind != null) {
      return _subsByStream[(streamKind, streamId)]?[peerId];
    }
    for (final entry in _subsByStream.entries) {
      if (entry.key.$2 == streamId && entry.value.containsKey(peerId)) {
        return entry.value[peerId];
      }
    }
    return null;
  }

  /// Records a client acknowledgment, advancing `(ackedEpoch, ackedSeq)`.
  void ack(
    String peerId,
    String streamId,
    int seq, {
    SyncStreamKind? streamKind,
    int? epoch,
  }) {
    final sub = subscriptionOf(peerId, streamId, streamKind: streamKind);
    if (sub == null) return;
    sub._advanceCursor(epoch ?? sub.ackedEpoch, seq);
  }

  /// Updates a peer's `away` state. Ignored for unregistered peers.
  ///
  /// When transitioning `away: true -> false`, automatically flushes
  /// consolidated incremental catch-up packets per dirty subscribed stream.
  void setPeerAway(String peerId, {required bool away}) {
    if (!_sinks.containsKey(peerId)) return;
    final wasAway = _peerAway[peerId] ?? false;
    _peerAway[peerId] = away;

    for (final subs in _subsByStream.values) {
      final sub = subs[peerId];
      if (sub != null) {
        sub.away = away;
      }
    }

    if (wasAway && !away) {
      _catchUpPeer(peerId);
    }
  }

  Uint8List _encodeOnce(Map<String, Object?> payload) {
    final bytes = _encoder(payload);
    _encodeCalls += 1;
    _bytesEncoded += bytes.length;
    return bytes;
  }

  bool _deliverSafely(
    String peerId,
    SyncPacketSink sink,
    SyncEnvelopePacket packet,
  ) {
    try {
      sink(peerId, packet);
      _deliveryCalls += 1;
      _bytesDelivered += packet.byteLength;
      return true;
    } catch (error, stackTrace) {
      _sinkErrors += 1;
      onSinkError?.call(peerId, error, stackTrace);
      return false;
    }
  }

  void _fanOut({
    required List<_StreamKey> targetKeys,
    required String streamId,
    required SyncStreamKind streamKind,
    required int epoch,
    required int fromSeq,
    required int toSeq,
    required Map<String, Object?> Function() buildPayload,
    bool ephemeral = false,
  }) {
    final activePeers = <PeerSubscription>[];
    final seenPeers = <String>{};

    for (final key in targetKeys) {
      final subs = _subsByStream[key];
      if (subs == null || subs.isEmpty) continue;
      for (final sub in subs.values) {
        if (sub.away) {
          if (!ephemeral) {
            sub._markDirty(fromSeq);
          }
        } else if (seenPeers.add(sub.peerId)) {
          activePeers.add(sub);
        }
      }
    }

    if (activePeers.isEmpty) return;

    // Encode once in O(1), then share the exact Uint8List across K active peers.
    final bytes = _encodeOnce(buildPayload());
    final packet = SyncEnvelopePacket(
      streamId: streamId,
      streamKind: streamKind,
      epoch: epoch,
      fromSeq: fromSeq,
      toSeq: toSeq,
      encodedBytes: bytes,
      ephemeral: ephemeral,
    );

    for (final sub in activePeers) {
      final sink = _sinks[sub.peerId];
      if (sink == null) continue;
      final delivered = _deliverSafely(sub.peerId, sink, packet);
      if (delivered && !ephemeral) {
        sub._advanceCursor(epoch, toSeq);
      } else if (!delivered && !ephemeral) {
        sub._markDirty(fromSeq);
      }
    }
  }

  /// Broadcasts a newly appended [CatalogOp] to active catalog subscribers.
  void publishCatalogOp(CatalogOp op) {
    _fanOut(
      targetKeys: const [(SyncStreamKind.catalog, kCatalogStreamId)],
      streamId: kCatalogStreamId,
      streamKind: SyncStreamKind.catalog,
      epoch: catalog.epoch,
      fromSeq: op.catalogSeq - 1,
      toSeq: op.catalogSeq,
      buildPayload: () => {
        'kind': 'catalog_delta',
        'epoch': catalog.epoch,
        'fromSeq': op.catalogSeq - 1,
        'toSeq': op.catalogSeq,
        'ops': [op.toJson()],
      },
    );
  }

  /// Broadcasts a [SessionDeltaOp] to active subscribers of `op.sessionId`.
  void publishSessionEvent(SessionDeltaOp op) {
    _fanOut(
      targetKeys: [(SyncStreamKind.session, op.sessionId)],
      streamId: op.sessionId,
      streamKind: SyncStreamKind.session,
      epoch: op.epoch,
      fromSeq: op.eventSeq - 1,
      toSeq: op.eventSeq,
      buildPayload: () => {
        'kind': 'session_event',
        'sessionId': op.sessionId,
        'epoch': op.epoch,
        'event': op.toJson(),
      },
    );
  }

  /// Appends an Orchestrator board event (`#1785`), updates catalog summary,
  /// and fans out once to all active subscribers.
  OrchestratorEvent appendAndPublishBoardEvent({
    required String boardKey,
    required OrchestratorEventType type,
    Map<String, Object?> payload = const {},
    String clientOpId = '',
    int? tsMs,
  }) {
    final stream = boardStream(boardKey);
    final event = stream.appendEvent(
      type: type,
      payload: payload,
      clientOpId: clientOpId,
      tsMs: tsMs,
    );
    final existing = catalog.boards[boardKey];
    final catalogOp = catalog.upsertBoard(
      CatalogBoardSummary(
        boardKey: boardKey,
        sessionId: existing?.sessionId ?? '',
        title: type == OrchestratorEventType.title
            ? (payload['title'] as String? ?? '')
            : (existing?.title ?? ''),
        headSeq: event.seq,
        updatedAtMs: event.tsMs,
        active: type != OrchestratorEventType.close,
      ),
      tsMs: event.tsMs,
    );
    publishCatalogOp(catalogOp);
    _fanOut(
      targetKeys: [(SyncStreamKind.board, boardKey)],
      streamId: boardKey,
      streamKind: SyncStreamKind.board,
      epoch: stream.epoch,
      fromSeq: event.seq - 1,
      toSeq: event.seq,
      buildPayload: () => {
        'kind': 'board_delta',
        'boardKey': boardKey,
        'epoch': stream.epoch,
        'fromSeq': event.seq - 1,
        'toSeq': event.seq,
        'events': [event.toJson()],
      },
    );
    return event;
  }

  /// Publishes an ephemeral, non-persisted [MemberPresence] frame to active
  /// board/presence subscribers of `presence.boardKey`.
  ///
  /// Away peers do NOT accumulate dirty state for presence updates.
  void publishPresence(MemberPresence presence) {
    final stream = boardStream(presence.boardKey);
    stream.updatePresence(presence);
    _fanOut(
      targetKeys: [
        (SyncStreamKind.board, presence.boardKey),
        (SyncStreamKind.presence, presence.boardKey),
      ],
      streamId: presence.boardKey,
      streamKind: SyncStreamKind.presence,
      epoch: stream.epoch,
      fromSeq: stream.headSeq,
      toSeq: stream.headSeq,
      ephemeral: true,
      buildPayload: () => {
        'kind': 'member_presence',
        'boardKey': presence.boardKey,
        'presence': presence.toJson(),
      },
    );
  }

  /// Forces catch-up across all dirty subscriptions (or those whose epoch
  /// changed while away) when a peer exits `away` mode.
  void _catchUpPeer(String peerId) {
    final sink = _sinks[peerId];
    if (sink == null) return;

    for (final entry in _subsByStream.entries) {
      final streamId = entry.key.$2;
      final sub = entry.value[peerId];
      if (sub == null) continue;

      final currentEpoch = _currentEpochFor(sub.streamKind, streamId);
      final epochChanged = sub.ackedEpoch != currentEpoch;
      if (!sub.isDirty && !epochChanged) continue;

      bool caughtUp;
      switch (sub.streamKind) {
        case SyncStreamKind.catalog:
          caughtUp = _catchUpCatalog(peerId, sink, sub, streamId);
        case SyncStreamKind.session:
          caughtUp = _catchUpSession(peerId, sink, sub, streamId);
        case SyncStreamKind.board:
          caughtUp = _catchUpBoard(peerId, sink, sub, streamId);
        case SyncStreamKind.presence:
          caughtUp = true;
      }

      if (caughtUp) {
        sub._clearDirty();
      }
    }
  }

  bool _catchUpCatalog(
    String peerId,
    SyncPacketSink sink,
    PeerSubscription sub,
    String streamId,
  ) {
    var cursorEpoch = sub.ackedEpoch;
    var cursorSeq = sub.ackedSeq;

    while (true) {
      final result = catalog.syncSince(
        clientEpoch: cursorEpoch,
        clientSeq: cursorSeq,
        maxDeltaOps: catchUpBatchLimit,
      );

      if (result is CatalogDeltaResult) {
        if (result.delta.ops.isEmpty) {
          sub._advanceCursor(result.epoch, result.delta.toSeq);
          return true;
        }
        final packet = SyncEnvelopePacket(
          streamId: streamId,
          streamKind: SyncStreamKind.catalog,
          epoch: result.epoch,
          fromSeq: result.delta.fromSeq,
          toSeq: result.delta.toSeq,
          encodedBytes: _encodeOnce({
            'kind': 'catalog_delta',
            ...result.delta.toJson(),
          }),
        );
        if (!_deliverSafely(peerId, sink, packet)) return false;
        sub._advanceCursor(result.epoch, result.delta.toSeq);
        cursorEpoch = result.epoch;
        cursorSeq = result.delta.toSeq;
        if (!result.delta.hasMore) return true;
        continue;
      }

      final window = (result as CatalogSlidingWindowResult).window;
      final packet = SyncEnvelopePacket(
        streamId: streamId,
        streamKind: SyncStreamKind.catalog,
        epoch: window.epoch,
        fromSeq: cursorSeq,
        toSeq: window.catalogSeq,
        encodedBytes: _encodeOnce({
          'kind': 'catalog_sliding_window',
          'epochReset': cursorEpoch != window.epoch,
          ...window.toJson(),
        }),
      );
      if (!_deliverSafely(peerId, sink, packet)) return false;
      sub._advanceCursor(window.epoch, window.catalogSeq);
      return true;
    }
  }

  bool _catchUpSession(
    String peerId,
    SyncPacketSink sink,
    PeerSubscription sub,
    String streamId,
  ) {
    final engine = _sessions[streamId];
    if (engine == null) return true;

    final epochChanged = sub.ackedEpoch != engine.epoch;
    final missed = epochChanged ? null : engine.eventsSince(sub.ackedSeq);

    if (missed == null) {
      final sync = engine.syncSession(knownChunkHashes: const [], tailSeq: 0);
      final packet = SyncEnvelopePacket(
        streamId: streamId,
        streamKind: SyncStreamKind.session,
        epoch: sync.epoch,
        fromSeq: sub.ackedSeq,
        toSeq: sync.eventSeq,
        encodedBytes: _encodeOnce({
          'kind': 'session_resync',
          'sessionId': streamId,
          'epoch': sync.epoch,
          'epochReset': epochChanged,
          'headSeq': sync.headSeq,
          'eventSeq': sync.eventSeq,
          'tailRev': sync.tailRev,
          'missingChunks': [for (final c in sync.missingChunks) c.toJson()],
          'tailItems': [for (final i in sync.tailItems) i.toJson()],
        }),
      );
      if (!_deliverSafely(peerId, sink, packet)) return false;
      sub._advanceCursor(sync.epoch, sync.eventSeq);
      return true;
    }

    if (missed.isEmpty) {
      sub._advanceCursor(engine.epoch, engine.eventSeq);
      return true;
    }

    var offset = 0;
    var fromSeq = sub.ackedSeq;
    while (offset < missed.length) {
      final end = (offset + catchUpBatchLimit) > missed.length
          ? missed.length
          : offset + catchUpBatchLimit;
      final batch = missed.sublist(offset, end);
      final hasMore = end < missed.length;
      final toSeq = batch.last.eventSeq;
      final packet = SyncEnvelopePacket(
        streamId: streamId,
        streamKind: SyncStreamKind.session,
        epoch: engine.epoch,
        fromSeq: fromSeq,
        toSeq: toSeq,
        encodedBytes: _encodeOnce({
          'kind': 'session_catch_up',
          'sessionId': streamId,
          'epoch': engine.epoch,
          'fromSeq': fromSeq,
          'toSeq': toSeq,
          if (hasMore) 'hasMore': true,
          'events': [for (final op in batch) op.toJson()],
        }),
      );
      if (!_deliverSafely(peerId, sink, packet)) return false;
      sub._advanceCursor(engine.epoch, toSeq);
      fromSeq = toSeq;
      offset = end;
    }
    return true;
  }

  bool _catchUpBoard(
    String peerId,
    SyncPacketSink sink,
    PeerSubscription sub,
    String streamId,
  ) {
    final stream = _boards[streamId];
    if (stream == null) return true;

    final epochChanged = sub.ackedEpoch != stream.epoch;
    if (epochChanged) {
      return _sendBoardResync(peerId, sink, sub, stream, epochReset: true);
    }

    var cursorSeq = sub.ackedSeq;
    var includePresence = true;
    while (true) {
      final delta = stream.eventsSince(
        cursorSeq,
        limit: catchUpBatchLimit,
        includePresence: includePresence,
      );
      includePresence = false;

      if (delta.truncated) {
        return _sendBoardResync(peerId, sink, sub, stream, epochReset: false);
      }
      if (delta.events.isEmpty) {
        sub._advanceCursor(delta.epoch, delta.toSeq);
        return true;
      }

      final packet = SyncEnvelopePacket(
        streamId: streamId,
        streamKind: SyncStreamKind.board,
        epoch: delta.epoch,
        fromSeq: delta.fromSeq,
        toSeq: delta.toSeq,
        encodedBytes: _encodeOnce({'kind': 'board_delta', ...delta.toJson()}),
      );
      if (!_deliverSafely(peerId, sink, packet)) return false;
      sub._advanceCursor(delta.epoch, delta.toSeq);
      cursorSeq = delta.toSeq;
      if (!delta.hasMore) return true;
    }
  }

  bool _sendBoardResync(
    String peerId,
    SyncPacketSink sink,
    PeerSubscription sub,
    OrchestratorBoardStream stream, {
    required bool epochReset,
  }) {
    var afterSeq = 0;
    var includePresence = true;

    while (true) {
      final snapshot = stream.retainedSnapshot(
        afterSeq: afterSeq,
        limit: catchUpBatchLimit,
        includePresence: includePresence,
      );
      includePresence = false;

      final packet = SyncEnvelopePacket(
        streamId: stream.boardKey,
        streamKind: SyncStreamKind.board,
        epoch: snapshot.epoch,
        fromSeq: snapshot.fromSeq,
        toSeq: snapshot.toSeq,
        encodedBytes: _encodeOnce({
          'kind': 'board_resync',
          'epochReset': epochReset,
          ...snapshot.toJson(),
        }),
      );
      if (!_deliverSafely(peerId, sink, packet)) return false;
      sub._advanceCursor(snapshot.epoch, snapshot.toSeq);
      afterSeq = snapshot.toSeq;
      if (!snapshot.hasMore) return true;
    }
  }
}
