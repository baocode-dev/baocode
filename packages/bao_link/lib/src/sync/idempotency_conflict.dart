import 'dart:convert';
import 'dart:typed_data';

import 'catalog_sync.dart';
import 'session_sync.dart';

/// Processing state recorded for a `(peerId, clientOpId)` idempotency entry.
enum OpStatus { inProgress, completed, failed, rejected }

/// Authoritative host receipt persisted per `(peerId, clientOpId)`.
class OpReceipt {
  OpReceipt({
    required this.peerId,
    required this.clientOpId,
    required this.status,
    required this.serverSeq,
    this.accepted = true,
    this.deduplicated = false,
    this.createdSessionId = '',
    this.createdItemId = '',
    this.updatedRev = 0,
    this.errorCode = '',
    this.errorMessage = '',
    Map<String, Object?> payload = const {},
    required this.recordedAtMs,
  }) : payload = Map.unmodifiable(payload);

  final String peerId;
  final String clientOpId;
  final OpStatus status;
  final int serverSeq;
  final bool accepted;
  final bool deduplicated;
  final String createdSessionId;
  final String createdItemId;
  final int updatedRev;
  final String errorCode;
  final String errorMessage;
  final Map<String, Object?> payload;
  final int recordedAtMs;

  /// Returns a copy marked as [deduplicated] for idempotent replay responses.
  OpReceipt asDeduplicated() => OpReceipt(
    peerId: peerId,
    clientOpId: clientOpId,
    status: status,
    serverSeq: serverSeq,
    accepted: accepted,
    deduplicated: true,
    createdSessionId: createdSessionId,
    createdItemId: createdItemId,
    updatedRev: updatedRev,
    errorCode: errorCode,
    errorMessage: errorMessage,
    payload: payload,
    recordedAtMs: recordedAtMs,
  );

  Map<String, Object?> toJson() => {
    'peerId': peerId,
    'clientOpId': clientOpId,
    'status': status.name,
    'serverSeq': serverSeq,
    'accepted': accepted,
    'deduplicated': deduplicated,
    if (createdSessionId.isNotEmpty) 'createdSessionId': createdSessionId,
    if (createdItemId.isNotEmpty) 'createdItemId': createdItemId,
    if (updatedRev > 0) 'updatedRev': updatedRev,
    if (errorCode.isNotEmpty) 'errorCode': errorCode,
    if (errorMessage.isNotEmpty) 'errorMessage': errorMessage,
    if (payload.isNotEmpty) 'payload': payload,
    'recordedAtMs': recordedAtMs,
  };

  factory OpReceipt.fromJson(Map<String, Object?> json) => OpReceipt(
    peerId: json['peerId'] as String,
    clientOpId: json['clientOpId'] as String,
    status: OpStatus.values.byName(json['status'] as String),
    serverSeq: (json['serverSeq'] as num).toInt(),
    accepted: (json['accepted'] as bool?) ?? true,
    deduplicated: (json['deduplicated'] as bool?) ?? false,
    createdSessionId: (json['createdSessionId'] as String?) ?? '',
    createdItemId: (json['createdItemId'] as String?) ?? '',
    updatedRev: (json['updatedRev'] as num?)?.toInt() ?? 0,
    errorCode: (json['errorCode'] as String?) ?? '',
    errorMessage: (json['errorMessage'] as String?) ?? '',
    payload:
        (json['payload'] as Map<String, Object?>?) ?? const <String, Object?>{},
    recordedAtMs: (json['recordedAtMs'] as num).toInt(),
  );
}

/// Normalizes a binary UUIDv7 `client_op_id` into its canonical lowercase hex
/// string key.
String clientOpIdKey(Uint8List clientOpId) => bytesToHex(clientOpId);

/// Composite key isolating idempotency entries per peer.
String idempotencyCompositeKey(String peerId, String clientOpId) =>
    '$peerId\x00$clientOpId';

/// Persistence-friendly idempotency ledger keyed by `(peerId, clientOpId)`.
///
/// Replaying the same `clientOpId` from the same `peerId` strictly returns the
/// original [OpReceipt] marked `deduplicated: true` without re-executing the
/// mutating operation.
abstract interface class IdempotencyLedger {
  /// Looks up a previously recorded receipt for `(peerId, clientOpId)`.
  OpReceipt? lookup(String peerId, String clientOpId);

  /// Records or overwrites the receipt for `(receipt.peerId, receipt.clientOpId)`.
  void record(OpReceipt receipt);

  /// Executes [action] once per `(peerId, clientOpId)`.
  ///
  /// If a receipt already exists, returns it with `deduplicated: true` and
  /// never invokes [action].
  OpReceipt execute({
    required String peerId,
    required String clientOpId,
    required OpReceipt Function() action,
  });

  /// Asynchronous variant of [execute].
  Future<OpReceipt> executeAsync({
    required String peerId,
    required String clientOpId,
    required Future<OpReceipt> Function() action,
  });

  /// Removes entries older than [minTimestampMs].
  int pruneBefore(int minTimestampMs);

  /// Exports all stored receipts for durable snapshot / SQLite backup.
  List<OpReceipt> exportRecords();

  /// Restores receipts from durable storage.
  void importRecords(Iterable<OpReceipt> records);
}

/// Persistence adapter hook for plugging SQLite, file storage, or custom JSON
/// stores into [JsonBackedIdempotencyLedger].
abstract interface class IdempotencyStorageAdapter {
  /// Loads all persisted receipt JSON maps on startup.
  List<Map<String, Object?>> loadAll();

  /// Persists a single newly recorded receipt JSON map.
  void put(String peerId, String clientOpId, Map<String, Object?> json);

  /// Deletes persisted receipts recorded strictly before [minTimestampMs].
  void deleteBefore(int minTimestampMs);
}

/// In-memory [IdempotencyLedger] implementation suitable for tests and
/// ephemeral hosts.
class MemoryIdempotencyLedger implements IdempotencyLedger {
  final Map<String, OpReceipt> _entries = {};

  int get length => _entries.length;

  @override
  OpReceipt? lookup(String peerId, String clientOpId) =>
      _entries[idempotencyCompositeKey(peerId, clientOpId)];

  @override
  void record(OpReceipt receipt) {
    _entries[idempotencyCompositeKey(receipt.peerId, receipt.clientOpId)] =
        receipt;
  }

  @override
  OpReceipt execute({
    required String peerId,
    required String clientOpId,
    required OpReceipt Function() action,
  }) {
    final existing = lookup(peerId, clientOpId);
    if (existing != null) {
      return existing.asDeduplicated();
    }
    final receipt = action();
    record(receipt);
    return receipt;
  }

  @override
  Future<OpReceipt> executeAsync({
    required String peerId,
    required String clientOpId,
    required Future<OpReceipt> Function() action,
  }) async {
    final existing = lookup(peerId, clientOpId);
    if (existing != null) {
      return existing.asDeduplicated();
    }
    final receipt = await action();
    record(receipt);
    return receipt;
  }

  @override
  int pruneBefore(int minTimestampMs) {
    final toRemove = <String>[];
    for (final entry in _entries.entries) {
      if (entry.value.recordedAtMs < minTimestampMs) {
        toRemove.add(entry.key);
      }
    }
    for (final key in toRemove) {
      _entries.remove(key);
    }
    return toRemove.length;
  }

  @override
  List<OpReceipt> exportRecords() => List.unmodifiable(_entries.values);

  @override
  void importRecords(Iterable<OpReceipt> records) {
    for (final receipt in records) {
      record(receipt);
    }
  }

  /// Convenience serializer for storing the entire ledger as JSON text.
  String exportJsonString() =>
      jsonEncode([for (final receipt in _entries.values) receipt.toJson()]);

  /// Convenience loader restoring receipts from [exportJsonString] output.
  void importJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson) as List<Object?>;
    importRecords([
      for (final item in decoded)
        OpReceipt.fromJson(item as Map<String, Object?>),
    ]);
  }
}

/// Write-through [IdempotencyLedger] backed by an [IdempotencyStorageAdapter]
/// (e.g. SQLite table or append-only JSON file).
class JsonBackedIdempotencyLedger extends MemoryIdempotencyLedger {
  JsonBackedIdempotencyLedger(this.adapter) {
    for (final raw in adapter.loadAll()) {
      super.record(OpReceipt.fromJson(raw));
    }
  }

  final IdempotencyStorageAdapter adapter;

  @override
  void record(OpReceipt receipt) {
    super.record(receipt);
    adapter.put(receipt.peerId, receipt.clientOpId, receipt.toJson());
  }

  @override
  int pruneBefore(int minTimestampMs) {
    final removed = super.pruneBefore(minTimestampMs);
    if (removed > 0) {
      adapter.deleteBefore(minTimestampMs);
    }
    return removed;
  }
}

// ---------------------------------------------------------------------------
// #520 Multi-Client Conflict Convergence Primitives
// ---------------------------------------------------------------------------

/// Resolution state of a blocking approval/question card.
///
/// Mirrors `baocode.v3.InteractionStatus`.
enum InteractionStatus { pending, resolved, expired, cancelled }

/// Outcome returned by [InteractionArbiter.resolve].
class InteractionResolution {
  const InteractionResolution({
    required this.interactionId,
    required this.status,
    required this.wonRace,
    required this.alreadyResolved,
    required this.resolvedByPeerId,
    required this.chosenOptionId,
    this.freeformText = '',
    this.approved = true,
    required this.resolvedAtMs,
    this.sessionId = '',
  });

  final String interactionId;
  final InteractionStatus status;

  /// `true` strictly for the winning first writer.
  final bool wonRace;

  /// `true` for late callers arriving after the interaction was resolved,
  /// expired, or cancelled.
  final bool alreadyResolved;

  final String resolvedByPeerId;
  final String chosenOptionId;
  final String freeformText;
  final bool approved;
  final int resolvedAtMs;
  final String sessionId;

  Map<String, Object?> toJson() => {
    'interactionId': interactionId,
    'status': status.name,
    'wonRace': wonRace,
    'alreadyResolved': alreadyResolved,
    'resolvedByPeerId': resolvedByPeerId,
    'chosenOptionId': chosenOptionId,
    if (freeformText.isNotEmpty) 'freeformText': freeformText,
    'approved': approved,
    'resolvedAtMs': resolvedAtMs,
    if (sessionId.isNotEmpty) 'sessionId': sessionId,
  };
}

/// Callback invoked once when an interaction transitions to a terminal state
/// so all connected peers dismiss their prompt card.
typedef InteractionResolvedListener = void Function(
  InteractionResolution resolution,
);

/// First-Writer-Wins arbiter for concurrent interactive approvals (`#520`).
class InteractionArbiter {
  InteractionArbiter({this.onResolved, int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final InteractionResolvedListener? onResolved;
  final int Function() _nowMs;

  final Map<String, String> _sessionByInteraction = {};
  final Map<String, InteractionResolution> _resolved = {};

  /// Registers a newly opened pending interaction card.
  void registerPending(String interactionId, {String sessionId = ''}) {
    if (_resolved.containsKey(interactionId)) return;
    _sessionByInteraction[interactionId] = sessionId;
  }

  /// Current resolution for [interactionId], or `null` if still pending.
  InteractionResolution? resolutionFor(String interactionId) =>
      _resolved[interactionId];

  /// Attempts to resolve [interactionId] using strict First-Writer-Wins.
  ///
  /// The first writer transitions the card to [InteractionStatus.resolved],
  /// receives `wonRace: true`, and triggers [onResolved] once. Any subsequent
  /// caller receives `wonRace: false, alreadyResolved: true` along with the
  /// authoritative winning resolution.
  InteractionResolution resolve({
    required String interactionId,
    required String peerId,
    required String chosenOptionId,
    String freeformText = '',
    bool approved = true,
    int? nowMs,
  }) {
    final existing = _resolved[interactionId];
    if (existing != null) {
      return InteractionResolution(
        interactionId: existing.interactionId,
        status: existing.status,
        wonRace: false,
        alreadyResolved: true,
        resolvedByPeerId: existing.resolvedByPeerId,
        chosenOptionId: existing.chosenOptionId,
        freeformText: existing.freeformText,
        approved: existing.approved,
        resolvedAtMs: existing.resolvedAtMs,
        sessionId: existing.sessionId,
      );
    }

    final winner = InteractionResolution(
      interactionId: interactionId,
      status: InteractionStatus.resolved,
      wonRace: true,
      alreadyResolved: false,
      resolvedByPeerId: peerId,
      chosenOptionId: chosenOptionId,
      freeformText: freeformText,
      approved: approved,
      resolvedAtMs: nowMs ?? _nowMs(),
      sessionId: _sessionByInteraction[interactionId] ?? '',
    );
    _resolved[interactionId] = winner;
    onResolved?.call(winner);
    return winner;
  }

  /// Marks a pending interaction as expired (no-op if already resolved).
  InteractionResolution? expire(String interactionId, {int? nowMs}) =>
      _terminate(interactionId, InteractionStatus.expired, nowMs: nowMs);

  /// Marks a pending interaction as cancelled (no-op if already resolved).
  InteractionResolution? cancel(String interactionId, {int? nowMs}) =>
      _terminate(interactionId, InteractionStatus.cancelled, nowMs: nowMs);

  InteractionResolution? _terminate(
    String interactionId,
    InteractionStatus status, {
    int? nowMs,
  }) {
    if (_resolved.containsKey(interactionId)) return null;
    final terminal = InteractionResolution(
      interactionId: interactionId,
      status: status,
      wonRace: true,
      alreadyResolved: false,
      resolvedByPeerId: '',
      chosenOptionId: '',
      approved: false,
      resolvedAtMs: nowMs ?? _nowMs(),
      sessionId: _sessionByInteraction[interactionId] ?? '',
    );
    _resolved[interactionId] = terminal;
    onResolved?.call(terminal);
    return terminal;
  }
}

/// Outcome of an optimistic-lock CAS mutation on [ConfigCas].
class ConfigCasResult<T> {
  const ConfigCasResult({
    required this.key,
    required this.ok,
    required this.conflict,
    required this.currentRev,
    required this.value,
  });

  final String key;
  final bool ok;
  final bool conflict;
  final int currentRev;
  final T? value;
}

/// Optimistic-concurrency `expected_rev` CAS guard for session configuration,
/// pin, rename, and queue edits (`#520`).
class ConfigCas<T> {
  final Map<String, _VersionedValue<T>> _store = {};

  /// Seeds or overwrites an entry's value and revision directly (e.g. load).
  void seed(String key, T value, {int rev = 0}) {
    _store[key] = _VersionedValue(value: value, rev: rev);
  }

  /// Current revision for [key] (`0` if never written).
  int revOf(String key) => _store[key]?.rev ?? 0;

  /// Current value for [key], or `null` if absent.
  T? valueOf(String key) => _store[key]?.value;

  /// Atomically applies [updater] only if the current revision equals
  /// [expectedRev].
  ///
  /// On mismatch, [updater] is never invoked and a conflict result carrying
  /// the authoritative `currentRev` and `value` is returned.
  ConfigCasResult<T> compareAndSet({
    required String key,
    required int expectedRev,
    required T Function(T? current) updater,
  }) {
    final entry = _store[key];
    final currentRev = entry?.rev ?? 0;
    if (currentRev != expectedRev) {
      return ConfigCasResult(
        key: key,
        ok: false,
        conflict: true,
        currentRev: currentRev,
        value: entry?.value,
      );
    }
    final nextValue = updater(entry?.value);
    final nextRev = currentRev + 1;
    _store[key] = _VersionedValue(value: nextValue, rev: nextRev);
    return ConfigCasResult(
      key: key,
      ok: true,
      conflict: false,
      currentRev: nextRev,
      value: nextValue,
    );
  }
}

class _VersionedValue<T> {
  const _VersionedValue({required this.value, required this.rev});

  final T value;
  final int rev;
}

/// Monotonic read-progress update event (`#520` `max(seq)` convergence).
class ReadWatermarkUpdate {
  const ReadWatermarkUpdate({
    required this.scope,
    required this.streamId,
    required this.seq,
    this.updatedByPeerId = '',
    required this.tsMs,
  });

  final SyncStreamScope scope;
  final String streamId;
  final int seq;
  final String updatedByPeerId;
  final int tsMs;

  Map<String, Object?> toJson() => {
    'scope': scope.name,
    'streamId': streamId,
    'seq': seq,
    if (updatedByPeerId.isNotEmpty) 'updatedByPeerId': updatedByPeerId,
    'tsMs': tsMs,
  };

  factory ReadWatermarkUpdate.fromJson(Map<String, Object?> json) =>
      ReadWatermarkUpdate(
        scope: SyncStreamScope.values.firstWhere(
          (s) => s.name == json['scope'],
          orElse: () => SyncStreamScope.unspecified,
        ),
        streamId: json['streamId'] as String,
        seq: (json['seq'] as num).toInt(),
        updatedByPeerId: (json['updatedByPeerId'] as String?) ?? '',
        tsMs: (json['tsMs'] as num).toInt(),
      );
}

/// Callback invoked whenever a read watermark advances via `max(seq)`.
typedef ReadWatermarkChangedListener = void Function(
  ReadWatermarkUpdate update,
);

/// Bidirectional `max(seq)` read-watermark tracker shared across peers (`#520`).
class ReadWatermarkTracker {
  ReadWatermarkTracker({this.onChanged, int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final ReadWatermarkChangedListener? onChanged;
  final int Function() _nowMs;

  final Map<String, int> _watermarks = {};

  static String _key(SyncStreamScope scope, String streamId) =>
      '${scope.name}\x00$streamId';

  /// Returns the current converged watermark for `(scope, streamId)`.
  int current(SyncStreamScope scope, String streamId) =>
      _watermarks[_key(scope, streamId)] ?? 0;

  /// Advances `(scope, streamId)` using `max(current, seq)`.
  ///
  /// Returns the resulting [ReadWatermarkUpdate] and notifies [onChanged]
  /// only when [seq] strictly exceeds the stored watermark.
  ReadWatermarkUpdate? advance({
    required SyncStreamScope scope,
    required String streamId,
    required int seq,
    String peerId = '',
    int? tsMs,
  }) {
    final key = _key(scope, streamId);
    final previous = _watermarks[key] ?? 0;
    if (seq <= previous) return null;

    _watermarks[key] = seq;
    final update = ReadWatermarkUpdate(
      scope: scope,
      streamId: streamId,
      seq: seq,
      updatedByPeerId: peerId,
      tsMs: tsMs ?? _nowMs(),
    );
    onChanged?.call(update);
    return update;
  }

  /// Merges a batch of updates using `max(seq)` and returns only those that
  /// advanced the local state.
  List<ReadWatermarkUpdate> merge(Iterable<ReadWatermarkUpdate> updates) {
    final advanced = <ReadWatermarkUpdate>[];
    for (final update in updates) {
      final applied = advance(
        scope: update.scope,
        streamId: update.streamId,
        seq: update.seq,
        peerId: update.updatedByPeerId,
        tsMs: update.tsMs,
      );
      if (applied != null) advanced.add(applied);
    }
    return advanced;
  }

  /// Exports current watermarks for persistence.
  Map<String, int> exportState() => Map.unmodifiable(_watermarks);

  /// Restores watermarks from persistence using `max(seq)` merge semantics.
  void importState(Map<String, int> state) {
    for (final entry in state.entries) {
      final prev = _watermarks[entry.key] ?? 0;
      if (entry.value > prev) {
        _watermarks[entry.key] = entry.value;
      }
    }
  }
}
