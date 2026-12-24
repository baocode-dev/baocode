import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import 'orchestrator_session_store_stub.dart'
    if (dart.library.io) 'orchestrator_session_store_io.dart'
    as storage_impl;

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
