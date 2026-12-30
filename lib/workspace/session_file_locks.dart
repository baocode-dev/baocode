import '../orchestrator/orchestrator_board.dart'
    show
        canonicalizeScopeRoot,
        normalizeOrchestratorScopePath,
        orchestratorPathsOverlap,
        resolveScopePathAgainstRoot,
        scopeEditOverlapsOwned;
import 'workspace.dart' show AgentThread;

/// One exclusive `files_owned` write lock held by a plain (non-orchestrator)
/// conversation started via `session_new`.
class SessionFileLockEntry {
  const SessionFileLockEntry({
    required this.thread,
    required this.ownerLabel,
    required this.rootPath,
    required this.filesOwned,
    this.fallbackId,
  });

  final AgentThread thread;
  final String ownerLabel;
  final String rootPath;
  final List<String> filesOwned;
  final String? fallbackId;

  bool matchesSessionId(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return false;
    if (thread.id == trimmed) return true;
    if (thread.record?.id == trimmed) return true;
    if (thread.isOpen && thread.session.sessionId == trimmed) return true;
    return fallbackId == trimmed;
  }

  String get displayOwner {
    final id = thread.id ?? fallbackId;
    final title = thread.title.trim();
    if (id != null &&
        id.isNotEmpty &&
        title.isNotEmpty &&
        title != 'New Chat') {
      return '$id ("$title")';
    }
    if (id != null && id.isNotEmpty) return id;
    return ownerLabel;
  }
}

/// Synchronous in-flight reservation preventing TOCTOU races between
/// concurrent `session_new` calls that declare overlapping `files_owned` paths.
class SessionFileLockReservation {
  SessionFileLockReservation._({
    required this.id,
    required this.rootPath,
    required this.filesOwned,
    required this.ownerLabel,
  });

  final int id;
  final String rootPath;
  final List<String> filesOwned;
  final String ownerLabel;
}

/// Lightweight in-memory write-lock table for plain-mode `session_new`
/// conversations that declare `files_owned`.
///
/// Reuses [canonicalizeScopeRoot], [normalizeOrchestratorScopePath],
/// [resolveScopePathAgainstRoot], and [orchestratorPathsOverlap] so plain and
/// orchestrator locks share one canonical path/symlink/glob matching engine.
/// Runtime edit enforcement currently intercepts Claude Code edit hooks.
class SessionFileLocks {
  final Map<AgentThread, SessionFileLockEntry> _locks = Map.identity();
  final Map<int, SessionFileLockReservation> _reservations = {};
  int _nextReservationId = 0;

  /// Active threads currently holding a plain-mode write lock.
  Iterable<AgentThread> get lockedThreads => _locks.keys;

  bool get isEmpty => _locks.isEmpty && _reservations.isEmpty;

  /// Active lock held by [thread], or `null` if none.
  SessionFileLockEntry? lockOf(AgentThread thread) => _locks[thread];

  /// Normalizes a root directory path (folding `.`/`..`/`//` and resolving
  /// symlinks such as `/tmp` -> `/private/tmp`).
  static String normalizeRoot(String raw) => canonicalizeScopeRoot(raw);

  /// Normalizes declared `files_owned` paths/globs against [rootPath].
  static List<String> normalizeOwned(
    Iterable<String> filesOwned, {
    required String rootPath,
  }) {
    final normRoot = normalizeRoot(rootPath);
    final result = <String>[];
    for (final raw in filesOwned) {
      final norm = normRoot.isNotEmpty
          ? (resolveScopePathAgainstRoot(
                  raw,
                  rootPath: normRoot,
                  cwd: normRoot,
                ) ??
                normalizeOrchestratorScopePath(raw))
          : normalizeOrchestratorScopePath(raw);
      if (norm.isNotEmpty) result.add(norm);
    }
    return List.unmodifiable(result);
  }

  /// Checks whether claiming [filesOwned] under [rootPath] conflicts with any
  /// existing plain-mode lock or in-flight reservation. Returns an actionable
  /// message on conflict, or `null` when permitted.
  String? checkConflict({
    required Iterable<String> filesOwned,
    required String rootPath,
    AgentThread? excludingThread,
    SessionFileLockReservation? excludingReservation,
  }) {
    final normRoot = normalizeRoot(rootPath);
    final requested = normalizeOwned(filesOwned, rootPath: normRoot);
    if (requested.isEmpty) return null;

    for (final entry in _locks.values) {
      if (excludingThread != null && identical(entry.thread, excludingThread)) {
        continue;
      }
      if (normRoot.isNotEmpty &&
          entry.rootPath.isNotEmpty &&
          entry.rootPath != normRoot) {
        continue;
      }
      for (final req in requested) {
        for (final owned in entry.filesOwned) {
          if (orchestratorPathsOverlap(req, owned)) {
            return 'Cannot claim files_owned "$req": overlaps lock held by '
                'session ${entry.displayOwner} (files_owned: "$owned"). Wait '
                'for that session to finish (session_wait), stop it '
                '(session_stop), or use a separate git worktree.';
          }
        }
      }
    }

    for (final pending in _reservations.values) {
      if (excludingReservation != null &&
          pending.id == excludingReservation.id) {
        continue;
      }
      if (normRoot.isNotEmpty &&
          pending.rootPath.isNotEmpty &&
          pending.rootPath != normRoot) {
        continue;
      }
      for (final req in requested) {
        for (final owned in pending.filesOwned) {
          if (orchestratorPathsOverlap(req, owned)) {
            return 'Cannot claim files_owned "$req": overlaps pending lock '
                'reserved by "${pending.ownerLabel}" (files_owned: "$owned"). '
                'Wait for that session or use a separate git worktree.';
          }
        }
      }
    }
    return null;
  }

  /// Atomically validates conflicts and reserves [filesOwned] under [rootPath]
  /// synchronously before any async spawn work (`_newWorktree` / `fork` /
  /// `startAgent`). Throws [StateError] on overlap.
  SessionFileLockReservation reserve({
    required String rootPath,
    required Iterable<String> filesOwned,
    String? ownerLabel,
  }) {
    final normRoot = normalizeRoot(rootPath);
    final normalized = normalizeOwned(filesOwned, rootPath: normRoot);
    final conflict = checkConflict(filesOwned: normalized, rootPath: normRoot);
    if (conflict != null) {
      throw StateError(conflict);
    }
    final reservation = SessionFileLockReservation._(
      id: ++_nextReservationId,
      rootPath: normRoot,
      filesOwned: normalized,
      ownerLabel: (ownerLabel != null && ownerLabel.trim().isNotEmpty)
          ? ownerLabel.trim()
          : 'pending session',
    );
    if (normalized.isNotEmpty) {
      _reservations[reservation.id] = reservation;
    }
    return reservation;
  }

  /// Commits an in-flight [reservation] to the spawned [thread], re-verifying
  /// conflicts as defense-in-depth.
  void commit(
    SessionFileLockReservation reservation, {
    required AgentThread thread,
    String? ownerLabel,
    String? fallbackId,
  }) {
    _reservations.remove(reservation.id);
    if (reservation.filesOwned.isEmpty) return;
    final conflict = checkConflict(
      filesOwned: reservation.filesOwned,
      rootPath: reservation.rootPath,
      excludingThread: thread,
      excludingReservation: reservation,
    );
    if (conflict != null) {
      throw StateError(conflict);
    }
    _locks[thread] = SessionFileLockEntry(
      thread: thread,
      ownerLabel: (ownerLabel != null && ownerLabel.trim().isNotEmpty)
          ? ownerLabel.trim()
          : (thread.id ?? fallbackId ?? reservation.ownerLabel),
      rootPath: reservation.rootPath,
      filesOwned: reservation.filesOwned,
      fallbackId: fallbackId,
    );
  }

  /// Releases an uncommitted in-flight [reservation].
  void releaseReservation(SessionFileLockReservation reservation) {
    _reservations.remove(reservation.id);
  }

  /// Validates and registers [filesOwned] directly for [thread] under
  /// [rootPath]. Throws a [StateError] with an actionable message if any path
  /// overlaps an active lock or reservation.
  void claim({
    required AgentThread thread,
    required String rootPath,
    required Iterable<String> filesOwned,
    String? ownerLabel,
    String? fallbackId,
  }) {
    final reservation = reserve(
      rootPath: rootPath,
      filesOwned: filesOwned,
      ownerLabel: ownerLabel ?? thread.id ?? fallbackId ?? thread.title,
    );
    commit(
      reservation,
      thread: thread,
      ownerLabel: ownerLabel,
      fallbackId: fallbackId,
    );
  }

  /// Checks whether [sessionId] editing [filePath] (relative to [cwd] when not
  /// absolute) conflicts with any active plain-mode lock owned by another
  /// session. Returns an actionable denial reason, or `null` when allowed.
  ///
  /// Relative paths with an empty [cwd] never match across roots, preventing
  /// false cross-repository conflicts.
  String? validateEdit({
    required String sessionId,
    required String filePath,
    String? cwd,
  }) {
    if (_locks.isEmpty) return null;
    if (filePath.trim().isEmpty) return null;

    for (final entry in _locks.values) {
      if (entry.matchesSessionId(sessionId)) continue;
      for (final owned in entry.filesOwned) {
        if (scopeEditOverlapsOwned(
          filePath,
          owned,
          ownedRoot: entry.rootPath,
          editCwd: cwd,
        )) {
          final displayPath =
              (entry.rootPath.isNotEmpty
                  ? resolveScopePathAgainstRoot(
                      filePath,
                      rootPath: entry.rootPath,
                      cwd: cwd,
                    )
                  : null) ??
              normalizeOrchestratorScopePath(filePath);
          return 'Blocked edit to "$displayPath" (Claude Code edit hook): locked '
              'by active session ${entry.displayOwner} '
              '(files_owned: "$owned"). Wait until it finishes (session_wait) '
              'or stop it (session_stop).';
        }
      }
    }
    return null;
  }

  /// Releases any lock held by [thread]. Returns `true` if a lock was removed.
  bool release(AgentThread thread) => _locks.remove(thread) != null;

  /// Clears all active plain-mode locks and reservations.
  void clear() {
    _locks.clear();
    _reservations.clear();
  }
}
