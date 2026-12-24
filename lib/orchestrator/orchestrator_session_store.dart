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

  final OrchestratorSessionStorage _storage;
  final Map<String, Future<void>> _pendingWrites = {};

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
