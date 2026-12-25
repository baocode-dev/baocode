import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, immutable, listEquals;

import 'orchestrator_events.dart';
import 'orchestrator_session_store_stub.dart'
    if (dart.library.io) 'orchestrator_session_store_io.dart'
    as storage_impl;
import 'scheduler_file.dart';

/// Typed cold-start snapshot of an Orchestrator v2 coordinator session.
@immutable
class OrchestratorSessionSnapshot {
  const OrchestratorSessionSnapshot({
    this.version = 2,
    this.v2Enabled = true,
    this.schedulerPath,
    this.boardPath,
    required this.phase,
    this.autoConfirm = false,
    this.frame,
    this.nodes = const [],
    this.boardEntryCount = 0,
    this.delivery,
    this.archivedRuns = const [],
  });

  final int version;
  final bool v2Enabled;
  final String? schedulerPath;
  final String? boardPath;
  final String phase;
  final bool autoConfirm;
  final SchedulerFrame? frame;
  final List<OrchestratorNodeState> nodes;
  final int boardEntryCount;
  final OrchestratorDeliverySummary? delivery;
  final List<OrchestratorRunArchive> archivedRuns;

  Map<String, Object?> toJson() => {
    'version': version,
    'v2Enabled': v2Enabled,
    if (schedulerPath != null) 'schedulerPath': schedulerPath,
    if (boardPath != null) 'boardPath': boardPath,
    'phase': phase,
    'autoConfirm': autoConfirm,
    if (frame != null) 'frame': frame!.toJson(),
    if (nodes.isNotEmpty) 'nodes': [for (final node in nodes) node.toJson()],
    'boardEntryCount': boardEntryCount,
    if (delivery != null) 'delivery': delivery!.toJson(),
    if (archivedRuns.isNotEmpty)
      'archivedRuns': [for (final run in archivedRuns) run.toJson()],
  };

  factory OrchestratorSessionSnapshot.fromJson(Map<Object?, Object?> json) {
    SchedulerFrame? parsedFrame;
    if (json['frame'] is Map) {
      try {
        parsedFrame = SchedulerFrame.fromJson(
          json['frame'] as Map<Object?, Object?>,
        );
      } on FormatException {
        parsedFrame = null;
      }
    }
    final rawNodes = json['nodes'];
    final nodes = <OrchestratorNodeState>[
      if (rawNodes is List)
        for (final item in rawNodes)
          if (item is Map) OrchestratorNodeState.fromJson(item),
    ];
    final rawArchives = json['archivedRuns'];
    final archives = <OrchestratorRunArchive>[
      if (rawArchives is List)
        for (final item in rawArchives)
          if (item is Map) OrchestratorRunArchive.fromJson(item),
    ];
    return OrchestratorSessionSnapshot(
      version: (json['version'] as num?)?.toInt() ?? 2,
      v2Enabled: json.containsKey('v2Enabled')
          ? json['v2Enabled'] == true
          : true,
      schedulerPath: json['schedulerPath'] as String?,
      boardPath: json['boardPath'] as String?,
      phase: (json['phase'] as String?) ?? 'idle',
      autoConfirm: json['autoConfirm'] == true,
      frame: parsedFrame,
      nodes: List.unmodifiable(nodes),
      boardEntryCount: (json['boardEntryCount'] as num?)?.toInt() ?? 0,
      delivery: json['delivery'] is Map
          ? OrchestratorDeliverySummary.fromJson(json['delivery'] as Map)
          : null,
      archivedRuns: List.unmodifiable(archives),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorSessionSnapshot &&
      other.version == version &&
      other.v2Enabled == v2Enabled &&
      other.schedulerPath == schedulerPath &&
      other.boardPath == boardPath &&
      other.phase == phase &&
      other.autoConfirm == autoConfirm &&
      other.frame == frame &&
      listEquals(other.nodes, nodes) &&
      other.boardEntryCount == boardEntryCount &&
      other.delivery == delivery &&
      listEquals(other.archivedRuns, archivedRuns);

  @override
  int get hashCode => Object.hash(
    version,
    v2Enabled,
    schedulerPath,
    boardPath,
    phase,
    autoConfirm,
    frame,
    Object.hashAll(nodes),
    boardEntryCount,
    delivery,
    Object.hashAll(archivedRuns),
  );
}

/// Persistence backend for per-conversation orchestrator cards & runtime state.
abstract interface class OrchestratorSessionStorage {
  Future<String?> read(String sessionId);
  Future<void> write(String sessionId, String contents);
}

/// In-memory session storage for tests and non-IO platforms.
class MemoryOrchestratorSessionStorage implements OrchestratorSessionStorage {
  final Map<String, String> _entries = {};

  @override
  Future<String?> read(String sessionId) async => _entries[sessionId];

  @override
  Future<void> write(String sessionId, String contents) async {
    _entries[sessionId] = contents;
  }

  void clear() => _entries.clear();
}

/// Persists per-conversation orchestrator runtime snapshots (blueprints,
/// opening contracts, peer dialogue, auto-heal strips, decisions, delivery
/// cards, and transcript anchor positions) keyed by `sessionId` so cards never
/// vanish across mode switches, conversation switches, reloads, or restarts.
class OrchestratorSessionStore {
  OrchestratorSessionStore({OrchestratorSessionStorage? storage})
    : _storage = storage ?? storage_impl.createOrchestratorSessionStorage();

  static final OrchestratorSessionStore instance = OrchestratorSessionStore();

  static const String _workerIdsKey = '_worker_ids';
  static const int _maxWorkerIds = 2000;

  final OrchestratorSessionStorage _storage;
  final Map<String, Future<void>> _pendingWrites = {};
  Set<String>? _cachedWorkerIds;

  /// Loads internal orchestrator worker/design session ids stored in a
  /// dedicated file independent of `state.json` so older BaoCode builds
  /// writing `state.json` can never wipe the sidebar exclusion set.
  Future<Set<String>> loadWorkerIds() async {
    if (_cachedWorkerIds case final cached?) {
      return Set<String>.of(cached);
    }
    final data = await load(_workerIdsKey);
    final ids = <String>{
      if (data?['ids'] is List)
        for (final item in data!['ids'] as List)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    };
    _cachedWorkerIds = ids;
    return Set<String>.of(ids);
  }

  /// Persists [sessionId] into the dedicated internal orchestrator worker id
  /// registry so sidebar catalogs never list it across restarts.
  Future<void> recordWorkerId(String sessionId) async {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return;
    final ids = _cachedWorkerIds ??= await loadWorkerIds();
    if (!ids.add(trimmed)) return;
    while (ids.length > _maxWorkerIds) {
      ids.remove(ids.first);
    }
    await save(_workerIdsKey, {'version': 1, 'ids': ids.toList()});
  }

  Future<Map<String, Object?>?> load(String sessionId) async {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    try {
      final raw = await _storage.read(trimmed);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.cast<String, Object?>();
      }
    } on Object catch (error) {
      debugPrint('Failed to decode orchestrator session ($trimmed): $error');
    }
    return null;
  }

  /// Loads a typed v2 [OrchestratorSessionSnapshot] for [sessionId],
  /// transparently unwrapping a `runtime` envelope if present.
  Future<OrchestratorSessionSnapshot?> loadSnapshot(String sessionId) async {
    final raw = await load(sessionId);
    if (raw == null) return null;
    final body = raw['runtime'] is Map
        ? (raw['runtime'] as Map).cast<Object?, Object?>()
        : raw.cast<Object?, Object?>();
    if (body['schedulerPath'] == null &&
        body['boardPath'] == null &&
        body['frame'] == null &&
        body['nodes'] == null) {
      return null;
    }
    return OrchestratorSessionSnapshot.fromJson(body);
  }

  /// Saves a typed v2 [OrchestratorSessionSnapshot] for [sessionId].
  Future<void> saveSnapshot(
    String sessionId,
    OrchestratorSessionSnapshot snapshot,
  ) => save(sessionId, snapshot.toJson());

  Future<void> save(String sessionId, Map<String, Object?> snapshot) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    final previous = _pendingWrites[trimmed] ?? Future<void>.value();
    final next = previous
        .catchError((_) {})
        .then((_) => _storage.write(trimmed, jsonEncode(snapshot)));
    _pendingWrites[trimmed] = next;
    return next;
  }
}
