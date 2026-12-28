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
  }) : events = List.unmodifiable(events),
       presence = List.unmodifiable(presence);

  final String boardKey;
  final int epoch;
  final int fromSeq;
  final int toSeq;
  final List<OrchestratorEvent> events;
  final List<MemberPresence> presence;
  final bool hasMore;

  Map<String, Object?> toJson() => {
    'boardKey': boardKey,
    'epoch': epoch,
    'fromSeq': fromSeq,
    'toSeq': toSeq,
    'events': [for (final e in events) e.toJson()],
    if (presence.isNotEmpty) 'presence': [for (final p in presence) p.toJson()],
    if (hasMore) 'hasMore': hasMore,
  };
}

/// Event-sourced Orchestrator board stream (`#1785`) supporting uniform
/// `since_seq` catch-up plus ephemeral, non-persisted [MemberPresence].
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
  BoardDelta eventsSince(
    int sinceSeq, {
    int limit = 256,
    bool includePresence = false,
  }) {
    assert(limit > 0, 'limit must be positive');
    final safeSince = sinceSeq < 0 ? 0 : sinceSeq;
    final slice = <OrchestratorEvent>[];
    var hasMore = false;
    for (final event in _events) {
      if (event.seq <= safeSince) continue;
      if (slice.length >= limit) {
        hasMore = true;
        break;
      }
      slice.add(event);
    }
    final toSeq = slice.isEmpty ? safeSince : slice.last.seq;
    return BoardDelta(
      boardKey: boardKey,
      epoch: _epoch,
      fromSeq: safeSince,
      toSeq: toSeq,
      events: slice,
      presence: includePresence ? presence : const [],
      hasMore: hasMore,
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

/// Tracks a single `(peerId, streamId)` subscription cursor inside [SyncHub].
class PeerSubscription {
  PeerSubscription({
    required this.peerId,
    required this.streamId,
    required this.streamKind,
    this.ackedSeq = 0,
    this.away = false,
  });

  final String peerId;
  final String streamId;
  final SyncStreamKind streamKind;
  int ackedSeq;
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
  });

  final int encodeCalls;
  final int deliveryCalls;
  final int bytesEncoded;
  final int bytesDelivered;
  final int activePeers;
  final int awayPeers;
  final int dirtySubscriptions;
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
///   `K` clients, plus silent dirty tracking for `away` peers with a single
///   consolidated incremental catch-up on resume.
class SyncHub {
  SyncHub({
    CatalogSyncLog? catalog,
    IdempotencyLedger? idempotencyLedger,
    InteractionArbiter? interactionArbiter,
    ConfigCas<Map<String, Object?>>? sessionConfigCas,
    ReadWatermarkTracker? readWatermarks,
    SyncPacketEncoder? encoder,
    int Function()? nowMs,
  }) : catalog = catalog ?? CatalogSyncLog(nowMs: nowMs),
       idempotency = idempotencyLedger ?? MemoryIdempotencyLedger(),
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
  final int Function() _nowMs;

  final Map<String, SessionSyncEngine> _sessions = {};
  final Map<String, OrchestratorBoardStream> _boards = {};

  final Map<String, SyncPacketSink> _sinks = {};
  final Map<String, bool> _peerAway = {};
  final Map<String, Map<String, PeerSubscription>> _subsByStream = {};

  int _encodeCalls = 0;
  int _deliveryCalls = 0;
  int _bytesEncoded = 0;
  int _bytesDelivered = 0;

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

  /// Registers a connected peer and its delivery sink.
  void registerPeer(String peerId, SyncPacketSink sink, {bool away = false}) {
    _sinks[peerId] = sink;
    _peerAway[peerId] = away;
  }

  /// Removes a peer and all of its active subscriptions.
  void unregisterPeer(String peerId) {
    _sinks.remove(peerId);
    _peerAway.remove(peerId);
    for (final subs in _subsByStream.values) {
      subs.remove(peerId);
    }
  }

  /// Subscribes [peerId] to [streamId] starting from [ackedSeq].
  PeerSubscription subscribe({
    required String peerId,
    required String streamId,
    required SyncStreamKind streamKind,
    int ackedSeq = 0,
  }) {
    if (!_sinks.containsKey(peerId)) {
      throw StateError('Peer "$peerId" must be registered before subscribing.');
    }
    final subs = _subsByStream.putIfAbsent(streamId, () => {});
    final sub = PeerSubscription(
      peerId: peerId,
      streamId: streamId,
      streamKind: streamKind,
      ackedSeq: ackedSeq,
      away: _peerAway[peerId] ?? false,
    );
    subs[peerId] = sub;
    return sub;
  }

  /// Unsubscribes [peerId] from [streamId].
  void unsubscribe(String peerId, String streamId) {
    _subsByStream[streamId]?.remove(peerId);
  }

  /// Looks up the current subscription state for `(peerId, streamId)`.
  PeerSubscription? subscriptionOf(String peerId, String streamId) =>
      _subsByStream[streamId]?[peerId];

  /// Records a client acknowledgment, advancing `ackedSeq` monotonically.
  void ack(String peerId, String streamId, int seq) {
    final sub = _subsByStream[streamId]?[peerId];
    if (sub == null) return;
    if (seq > sub.ackedSeq) {
      sub.ackedSeq = seq;
    }
  }

  /// Updates a peer's `away` state.
  ///
  /// When transitioning `away: true -> false`, automatically flushes one
  /// consolidated incremental catch-up packet per dirty subscribed stream
  /// starting strictly after each subscription's `ackedSeq`.
  void setPeerAway(String peerId, {required bool away}) {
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

  void _fanOut({
    required String streamId,
    required SyncStreamKind streamKind,
    required int epoch,
    required int fromSeq,
    required int toSeq,
    required Map<String, Object?> Function() buildPayload,
    bool ephemeral = false,
  }) {
    final subs = _subsByStream[streamId];
    if (subs == null || subs.isEmpty) return;

    final activePeers = <PeerSubscription>[];
    for (final sub in subs.values) {
      if (sub.away) {
        if (!ephemeral) {
          sub._markDirty(fromSeq);
        }
      } else {
        activePeers.add(sub);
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
      sink(sub.peerId, packet);
      _deliveryCalls += 1;
      _bytesDelivered += packet.byteLength;
      if (!ephemeral && toSeq > sub.ackedSeq) {
        sub.ackedSeq = toSeq;
      }
    }
  }

  /// Broadcasts a newly appended [CatalogOp] to active catalog subscribers.
  void publishCatalogOp(CatalogOp op) {
    _fanOut(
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
    final catalogOp = catalog.upsertBoard(
      CatalogBoardSummary(
        boardKey: boardKey,
        title: type == OrchestratorEventType.title
            ? (payload['title'] as String? ?? '')
            : (catalog.boards[boardKey]?.title ?? ''),
        headSeq: event.seq,
        updatedAtMs: event.tsMs,
        active: type != OrchestratorEventType.close,
      ),
      tsMs: event.tsMs,
    );
    publishCatalogOp(catalogOp);
    _fanOut(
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
  /// subscribers of `presence.boardKey`.
  ///
  /// Away peers do NOT accumulate dirty state for presence updates.
  void publishPresence(MemberPresence presence) {
    final stream = boardStream(presence.boardKey);
    stream.updatePresence(presence);
    _fanOut(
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

  /// Delivers one consolidated incremental catch-up packet per dirty stream
  /// when a peer exits `away` mode.
  void _catchUpPeer(String peerId) {
    final sink = _sinks[peerId];
    if (sink == null) return;

    for (final entry in _subsByStream.entries) {
      final streamId = entry.key;
      final sub = entry.value[peerId];
      if (sub == null || !sub.isDirty) continue;

      final sinceSeq = sub.ackedSeq;
      SyncEnvelopePacket? catchUp;

      switch (sub.streamKind) {
        case SyncStreamKind.catalog:
          final result = catalog.syncSince(
            clientEpoch: catalog.epoch,
            clientSeq: sinceSeq,
          );
          if (result is CatalogDeltaResult && result.delta.ops.isNotEmpty) {
            catchUp = SyncEnvelopePacket(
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
          } else if (result is CatalogSlidingWindowResult) {
            catchUp = SyncEnvelopePacket(
              streamId: streamId,
              streamKind: SyncStreamKind.catalog,
              epoch: result.epoch,
              fromSeq: sinceSeq,
              toSeq: result.catalogSeq,
              encodedBytes: _encodeOnce({
                'kind': 'catalog_sliding_window',
                ...result.window.toJson(),
              }),
            );
          }
        case SyncStreamKind.session:
          final engine = _sessions[streamId];
          if (engine != null) {
            final missed = engine.eventsSince(sinceSeq);
            if (missed != null && missed.isNotEmpty) {
              catchUp = SyncEnvelopePacket(
                streamId: streamId,
                streamKind: SyncStreamKind.session,
                epoch: engine.epoch,
                fromSeq: sinceSeq,
                toSeq: missed.last.eventSeq,
                encodedBytes: _encodeOnce({
                  'kind': 'session_catch_up',
                  'sessionId': streamId,
                  'epoch': engine.epoch,
                  'fromSeq': sinceSeq,
                  'toSeq': missed.last.eventSeq,
                  'events': [for (final op in missed) op.toJson()],
                }),
              );
            } else if (missed == null) {
              final sync = engine.syncSession(
                knownChunkHashes: const [],
                tailSeq: 0,
              );
              catchUp = SyncEnvelopePacket(
                streamId: streamId,
                streamKind: SyncStreamKind.session,
                epoch: sync.epoch,
                fromSeq: sinceSeq,
                toSeq: sync.eventSeq,
                encodedBytes: _encodeOnce({
                  'kind': 'session_resync',
                  'sessionId': streamId,
                  'epoch': sync.epoch,
                  'headSeq': sync.headSeq,
                  'eventSeq': sync.eventSeq,
                  'missingChunks': [
                    for (final c in sync.missingChunks) c.toJson(),
                  ],
                  'tailItems': [for (final i in sync.tailItems) i.toJson()],
                }),
              );
            }
          }
        case SyncStreamKind.board:
          final stream = _boards[streamId];
          if (stream != null) {
            final delta = stream.eventsSince(sinceSeq, includePresence: true);
            if (delta.events.isNotEmpty) {
              catchUp = SyncEnvelopePacket(
                streamId: streamId,
                streamKind: SyncStreamKind.board,
                epoch: delta.epoch,
                fromSeq: delta.fromSeq,
                toSeq: delta.toSeq,
                encodedBytes: _encodeOnce({
                  'kind': 'board_delta',
                  ...delta.toJson(),
                }),
              );
            }
          }
        case SyncStreamKind.presence:
          // Presence is ephemeral and never accumulated while away.
          break;
      }

      if (catchUp != null) {
        sink(peerId, catchUp);
        _deliveryCalls += 1;
        _bytesDelivered += catchUp.byteLength;
        if (catchUp.toSeq > sub.ackedSeq) {
          sub.ackedSeq = catchUp.toSeq;
        }
      }
      sub._clearDirty();
    }
  }
}
