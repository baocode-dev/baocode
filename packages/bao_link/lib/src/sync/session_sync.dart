import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Author role of a conversation record.
///
/// Mirrors `baocode.v3.ChatRole`.
enum SyncChatRole { unspecified, user, assistant, system, tool }

/// Target field for an explicit UTF-8 streaming append delta.
///
/// Mirrors `baocode.v3.ItemPatchField`.
enum ItemPatchField {
  unspecified('unspecified'),
  text('text'),
  thinking('thinking'),
  toolOutput('tool_output'),
  toolInput('tool_input'),
  diffContent('diff_content'),
  result('result'),
  title('title');

  const ItemPatchField(this.fieldPath);

  /// Canonical wire field path name.
  final String fieldPath;

  static ItemPatchField fromPath(String path) {
    for (final field in values) {
      if (field.fieldPath == path || field.name == path) return field;
    }
    return ItemPatchField.unspecified;
  }
}

/// Length of host-generated opaque chunk identifiers in bytes.
const int kChunkHashLength = 32;

/// Generates a hex string for opaque binary identifiers.
String bytesToHex(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Constant-content equality helper for byte slices.
bool bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Default generator for host-opaque 32-byte immutable chunk hashes.
///
/// Clients cache these verbatim and MUST NOT recompute them from decoded
/// item payloads.
typedef ChunkHashGenerator = Uint8List Function(String chunkId);

Uint8List _defaultChunkHashGenerator(String _) {
  final random = Random.secure();
  final bytes = Uint8List(kChunkHashLength);
  for (var i = 0; i < kChunkHashLength; i++) {
    bytes[i] = random.nextInt(256);
  }
  return bytes;
}

/// Immutable conversation record keyed by stable [itemId].
class ChatItemRecord {
  ChatItemRecord({
    required this.itemId,
    required this.seq,
    required this.turnId,
    this.role = SyncChatRole.assistant,
    this.createdAtMs = 0,
    this.finishedAtMs = 0,
    this.deltaSeq = 0,
    this.mutableTail = false,
    Map<String, String> fields = const {},
    Map<String, Object?> metadata = const {},
    Uint8List? clientOpId,
  }) : fields = Map.unmodifiable(fields),
       metadata = Map.unmodifiable(metadata),
       clientOpId = clientOpId == null ? null : Uint8List.fromList(clientOpId);

  final String itemId;
  final int seq;
  final String turnId;
  final SyncChatRole role;
  final int createdAtMs;
  final int finishedAtMs;
  final int deltaSeq;
  final bool mutableTail;

  /// Textual fields addressable by `fieldPath` for [ItemTextDelta] appends.
  final Map<String, String> fields;

  /// Extra structured attributes (e.g. BlobRefs, usage, tool status).
  final Map<String, Object?> metadata;

  /// Echoed verbatim from the originating request's `client_op_id`, if any.
  final Uint8List? clientOpId;

  String fieldText(String fieldPath) => fields[fieldPath] ?? '';

  ChatItemRecord copyWith({
    int? seq,
    String? turnId,
    SyncChatRole? role,
    int? createdAtMs,
    int? finishedAtMs,
    int? deltaSeq,
    bool? mutableTail,
    Map<String, String>? fields,
    Map<String, Object?>? metadata,
    Uint8List? clientOpId,
  }) {
    return ChatItemRecord(
      itemId: itemId,
      seq: seq ?? this.seq,
      turnId: turnId ?? this.turnId,
      role: role ?? this.role,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      finishedAtMs: finishedAtMs ?? this.finishedAtMs,
      deltaSeq: deltaSeq ?? this.deltaSeq,
      mutableTail: mutableTail ?? this.mutableTail,
      fields: fields ?? this.fields,
      metadata: metadata ?? this.metadata,
      clientOpId: clientOpId ?? this.clientOpId,
    );
  }

  /// Returns a new record with UTF-8 [bytes] appended to [fieldPath].
  ChatItemRecord applyTextDelta({
    required String fieldPath,
    required List<int> bytes,
    required int newDeltaSeq,
  }) {
    final updatedFields = Map<String, String>.from(fields);
    final appended = utf8.decode(bytes, allowMalformed: true);
    updatedFields[fieldPath] = (updatedFields[fieldPath] ?? '') + appended;
    return copyWith(deltaSeq: newDeltaSeq, fields: updatedFields);
  }

  Map<String, Object?> toJson() => {
    'itemId': itemId,
    'seq': seq,
    'turnId': turnId,
    'role': role.name,
    if (createdAtMs > 0) 'createdAtMs': createdAtMs,
    if (finishedAtMs > 0) 'finishedAtMs': finishedAtMs,
    'deltaSeq': deltaSeq,
    if (mutableTail) 'mutableTail': mutableTail,
    if (fields.isNotEmpty) 'fields': fields,
    if (metadata.isNotEmpty) 'metadata': metadata,
    if (clientOpId != null) 'clientOpId': bytesToHex(clientOpId!),
  };
}

/// Metadata describing an immutable sealed history chunk without its items.
///
/// [chunkHash] is a host-generated opaque 32-byte immutable identifier.
/// Clients store it verbatim and return it in `knownChunkHashes` to achieve
/// 0-byte reuse without recomputing hashes from decoded items.
class SealedChunkMeta {
  SealedChunkMeta({
    required this.chunkId,
    required this.startSeq,
    required this.endSeq,
    required Uint8List chunkHash,
    required this.itemCount,
  }) : assert(
         chunkHash.length == kChunkHashLength,
         'chunkHash must be exactly $kChunkHashLength opaque bytes',
       ),
       _chunkHash = Uint8List.fromList(chunkHash),
       chunkHashHex = bytesToHex(chunkHash);

  final String chunkId;
  final int startSeq;
  final int endSeq;
  final Uint8List _chunkHash;
  final int itemCount;

  /// Cached lowercase hex representation for O(1) map/set lookups.
  final String chunkHashHex;

  /// Defensive copy of the 32-byte opaque chunk identifier.
  Uint8List get chunkHash => Uint8List.fromList(_chunkHash);

  Map<String, Object?> toJson() => {
    'chunkId': chunkId,
    'startSeq': startSeq,
    'endSeq': endSeq,
    'chunkHash': chunkHashHex,
    'itemCount': itemCount,
  };
}

/// Immutable sealed block of finalized conversation items.
class SealedChunk {
  SealedChunk({required this.meta, required List<ChatItemRecord> items})
    : items = List.unmodifiable(items);

  final SealedChunkMeta meta;
  final List<ChatItemRecord> items;

  Map<String, Object?> toJson() => {
    'meta': meta.toJson(),
    'items': [for (final item in items) item.toJson()],
  };
}

/// Discriminated stream event produced by [SessionSyncEngine].
sealed class SessionDeltaOp {
  const SessionDeltaOp({
    required this.sessionId,
    required this.epoch,
    required this.eventSeq,
    required this.tsMs,
  });

  final String sessionId;
  final int epoch;
  final int eventSeq;
  final int tsMs;

  Map<String, Object?> toJson();
}

/// Inserts or replaces an active-tail item keyed by stable `itemId`.
final class ItemUpsert extends SessionDeltaOp {
  const ItemUpsert({
    required super.sessionId,
    required super.epoch,
    required super.eventSeq,
    required super.tsMs,
    required this.item,
  });

  final ChatItemRecord item;

  @override
  Map<String, Object?> toJson() => {
    'op': 'item_upsert',
    'sessionId': sessionId,
    'epoch': epoch,
    'eventSeq': eventSeq,
    'tsMs': tsMs,
    'item': item.toJson(),
  };
}

/// Appends raw UTF-8 [bytes] to a field of a stable `itemId` without
/// retransmitting the entire item.
final class ItemTextDelta extends SessionDeltaOp {
  ItemTextDelta({
    required super.sessionId,
    required super.epoch,
    required super.eventSeq,
    required super.tsMs,
    required this.itemId,
    required this.seq,
    required this.fieldPath,
    required this.prevDeltaSeq,
    required this.deltaSeq,
    required List<int> bytes,
  }) : _bytes = Uint8List.fromList(bytes);

  final String itemId;
  final int seq;
  final String fieldPath;
  final int prevDeltaSeq;
  final int deltaSeq;
  final Uint8List _bytes;

  /// Defensive copy of UTF-8 bytes appended by this delta.
  Uint8List get bytes => Uint8List.fromList(_bytes);

  /// Byte length of the appended payload.
  int get byteLength => _bytes.length;

  /// Decoded UTF-8 text convenience accessor.
  String get text => utf8.decode(_bytes, allowMalformed: true);

  @override
  Map<String, Object?> toJson() => {
    'op': 'item_text_delta',
    'sessionId': sessionId,
    'epoch': epoch,
    'eventSeq': eventSeq,
    'tsMs': tsMs,
    'itemId': itemId,
    'seq': seq,
    'fieldPath': fieldPath,
    'prevDeltaSeq': prevDeltaSeq,
    'deltaSeq': deltaSeq,
    'text': text,
  };
}

/// Replaces/updates a mutable tail item using its stable `itemId`.
final class ItemPatch extends SessionDeltaOp {
  const ItemPatch({
    required super.sessionId,
    required super.epoch,
    required super.eventSeq,
    required super.tsMs,
    required this.item,
    required this.prevDeltaSeq,
  });

  final ChatItemRecord item;
  final int prevDeltaSeq;

  @override
  Map<String, Object?> toJson() => {
    'op': 'item_patch',
    'sessionId': sessionId,
    'epoch': epoch,
    'eventSeq': eventSeq,
    'tsMs': tsMs,
    'item': item.toJson(),
    'prevDeltaSeq': prevDeltaSeq,
  };
}

/// Announces that a range of finalized tail items has been sealed into an
/// immutable [SealedChunk].
final class ChunkSealedEvent extends SessionDeltaOp {
  const ChunkSealedEvent({
    required super.sessionId,
    required super.epoch,
    required super.eventSeq,
    required super.tsMs,
    required this.meta,
  });

  final SealedChunkMeta meta;

  @override
  Map<String, Object?> toJson() => {
    'op': 'chunk_sealed',
    'sessionId': sessionId,
    'epoch': epoch,
    'eventSeq': eventSeq,
    'tsMs': tsMs,
    'meta': meta.toJson(),
  };
}

/// Removes tail items strictly after [afterSeq] (Edit/Rewind) while keeping
/// all preceding immutable sealed chunks untouched.
final class SessionTruncate extends SessionDeltaOp {
  SessionTruncate({
    required super.sessionId,
    required super.epoch,
    required super.eventSeq,
    required super.tsMs,
    required this.afterSeq,
    this.afterTurnId = '',
    required List<String> removedItemIds,
    required List<SealedChunkMeta> keptChunks,
  }) : removedItemIds = List.unmodifiable(removedItemIds),
       keptChunks = List.unmodifiable(keptChunks);

  final int afterSeq;
  final String afterTurnId;
  final List<String> removedItemIds;
  final List<SealedChunkMeta> keptChunks;

  @override
  Map<String, Object?> toJson() => {
    'op': 'session_truncate',
    'sessionId': sessionId,
    'epoch': epoch,
    'eventSeq': eventSeq,
    'tsMs': tsMs,
    'afterSeq': afterSeq,
    if (afterTurnId.isNotEmpty) 'afterTurnId': afterTurnId,
    'removedItemIds': removedItemIds,
    'keptChunkHashes': [for (final c in keptChunks) c.chunkHashHex],
  };
}

/// Response returned by [SessionSyncEngine.syncSession].
class SessionSyncResponse {
  SessionSyncResponse({
    required this.sessionId,
    required this.epoch,
    required this.headSeq,
    required this.eventSeq,
    this.tailRev = 0,
    this.resetTail = false,
    required List<Uint8List> keptChunkHashes,
    required List<SealedChunk> missingChunks,
    required List<ChatItemRecord> tailItems,
    required List<SealedChunkMeta> olderChunks,
    required this.hasMoreBefore,
    required this.serverSyncUs,
  }) : keptChunkHashes = List.unmodifiable(keptChunkHashes),
       missingChunks = List.unmodifiable(missingChunks),
       tailItems = List.unmodifiable(tailItems),
       olderChunks = List.unmodifiable(olderChunks);

  final String sessionId;
  final int epoch;
  final int headSeq;
  final int eventSeq;

  /// Monotonic tail revision counter echoed back as `knownTailRev` on
  /// subsequent sync calls so finalized/mutated tail items are never skipped.
  final int tailRev;

  /// `true` when a rewind/truncate or split chunk invalidated the client's
  /// prior `tailSeq` or `knownChunkHashes`; clients should replace their local
  /// tail with [tailItems].
  final bool resetTail;

  /// Opaque 32-byte chunk hashes the client already holds (0 bytes resent).
  final List<Uint8List> keptChunkHashes;

  /// Immutable chunks the client is missing (bounded when paginated).
  final List<SealedChunk> missingChunks;

  /// Active-tail items required to bring the client up to date.
  final List<ChatItemRecord> tailItems;

  /// Metadata for older missing chunks not inlined in this response.
  final List<SealedChunkMeta> olderChunks;

  final bool hasMoreBefore;
  final int serverSyncUs;

  /// Total number of cached chunks reused with zero payload bytes sent.
  int get reusedChunkCount => keptChunkHashes.length;
}

/// Host-authoritative immutable-chunk + stable-`itemId` streaming sync engine
/// for a single session.
///
/// Eliminates fragile array-index patches and full `_resync` storms:
/// - Finalized history is sealed into immutable [SealedChunk] blocks identified
///   by opaque host-generated 32-byte hashes.
/// - Active streaming items mutate by stable `(itemId, deltaSeq)`.
/// - Edit/Rewind (`truncateAfter`) preserves every preceding sealed chunk.
class SessionSyncEngine {
  SessionSyncEngine({
    required this.sessionId,
    this.epoch = 1,
    this.chunkSize = defaultChunkSize,
    this.sealOnTurnBoundary = true,
    this.maxEventHistory = 2000,
    ChunkHashGenerator? chunkHashGenerator,
    int Function()? nowMs,
  }) : assert(epoch > 0, 'epoch must be positive'),
       assert(chunkSize > 0, 'chunkSize must be positive'),
       assert(maxEventHistory > 0, 'maxEventHistory must be positive'),
       _chunkHashGenerator = chunkHashGenerator ?? _defaultChunkHashGenerator,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const int defaultChunkSize = 20;

  final String sessionId;
  final int epoch;
  final int chunkSize;
  final bool sealOnTurnBoundary;
  final int maxEventHistory;
  final ChunkHashGenerator _chunkHashGenerator;
  final int Function() _nowMs;

  int _nextChunkNumber = 1;
  int _nextSeq = 1;
  int _eventSeq = 0;
  int _tailRev = 0;
  int _lastTruncateRev = 0;

  final List<SealedChunk> _sealedChunks = [];
  final Map<String, SealedChunk> _sealedByHash = {};
  final Set<String> _sealedItemIds = {};

  final List<ChatItemRecord> _tailItems = [];
  final Map<String, int> _tailIndexByItemId = {};
  final Map<String, int> _tailItemRev = {};
  final Set<String> _mutatedInTail = {};

  final Queue<SessionDeltaOp> _events = Queue<SessionDeltaOp>();

  int get eventSeq => _eventSeq;

  /// Monotonic tail mutation revision returned in [SessionSyncResponse].
  int get tailRev => _tailRev;

  /// Highest item sequence currently present in this session (`0` if empty).
  int get headSeq {
    if (_tailItems.isNotEmpty) return _tailItems.last.seq;
    if (_sealedChunks.isNotEmpty) return _sealedChunks.last.meta.endSeq;
    return 0;
  }

  /// Immutable list of sealed chunks in chronological order.
  List<SealedChunk> get sealedChunks => List.unmodifiable(_sealedChunks);

  /// Immutable list of active tail items not yet sealed.
  List<ChatItemRecord> get tailItems => List.unmodifiable(_tailItems);

  /// Looks up a sealed chunk by its opaque 32-byte hash.
  SealedChunk? chunkByHash(Uint8List hash) => _sealedByHash[bytesToHex(hash)];

  /// Looks up a sealed chunk by its `chunkId`.
  SealedChunk? chunkById(String chunkId) {
    for (final chunk in _sealedChunks) {
      if (chunk.meta.chunkId == chunkId) return chunk;
    }
    return null;
  }

  /// Looks up an item by stable `itemId` across both tail and sealed chunks.
  ChatItemRecord? itemById(String itemId) {
    final tailIndex = _tailIndexByItemId[itemId];
    if (tailIndex != null) return _tailItems[tailIndex];
    for (final chunk in _sealedChunks) {
      for (final item in chunk.items) {
        if (item.itemId == itemId) return item;
      }
    }
    return null;
  }

  void _recordEvent(SessionDeltaOp op) {
    _events.addLast(op);
    while (_events.length > maxEventHistory) {
      _events.removeFirst();
    }
  }

  void _rebuildTailIndex() {
    _tailIndexByItemId.clear();
    for (var i = 0; i < _tailItems.length; i++) {
      _tailIndexByItemId[_tailItems[i].itemId] = i;
    }
  }

  int _markTailItemChanged(String itemId, {required bool isUpdate}) {
    final rev = ++_tailRev;
    _tailItemRev[itemId] = rev;
    if (isUpdate) {
      _mutatedInTail.add(itemId);
    }
    return rev;
  }

  /// Appends a new item (or replaces an existing active-tail item with the
  /// same `itemId`) and emits [ItemUpsert] plus any resulting
  /// [ChunkSealedEvent]s.
  List<SessionDeltaOp> appendItem(ChatItemRecord item, {int? tsMs}) {
    if (_sealedItemIds.contains(item.itemId)) {
      throw StateError(
        'Cannot modify sealed item "${item.itemId}" in session "$sessionId".',
      );
    }
    final ts = tsMs ?? _nowMs();
    final emitted = <SessionDeltaOp>[];

    final existingIdx = _tailIndexByItemId[item.itemId];
    if (existingIdx != null) {
      final previous = _tailItems[existingIdx];
      final updated = item.copyWith(seq: previous.seq);
      _tailItems[existingIdx] = updated;
      _markTailItemChanged(updated.itemId, isUpdate: true);
      final op = ItemPatch(
        sessionId: sessionId,
        epoch: epoch,
        eventSeq: ++_eventSeq,
        tsMs: ts,
        item: updated,
        prevDeltaSeq: previous.deltaSeq,
      );
      _recordEvent(op);
      emitted.add(op);
      emitted.addAll(_maybeSeal(tsMs: ts));
      return emitted;
    }

    if (item.seq > 0 && item.seq < _nextSeq) {
      throw ArgumentError.value(
        item.seq,
        'item.seq',
        'Explicit item sequence must be monotonic (>= $_nextSeq).',
      );
    }
    final assignedSeq = item.seq > 0 ? item.seq : _nextSeq;
    _nextSeq = assignedSeq + 1;

    // Seal any complete finalized prior turns (bounded by chunkSize and turn
    // boundaries) before appending an item from a new turn.
    if (sealOnTurnBoundary && _tailItems.isNotEmpty) {
      emitted.addAll(_sealPriorTurnsBefore(item.turnId, tsMs: ts));
    }

    final record = item.copyWith(seq: assignedSeq);
    _tailIndexByItemId[record.itemId] = _tailItems.length;
    _tailItems.add(record);
    _markTailItemChanged(record.itemId, isUpdate: false);

    final op = ItemUpsert(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: ts,
      item: record,
    );
    _recordEvent(op);
    emitted.add(op);
    emitted.addAll(_maybeSeal(tsMs: ts));
    return emitted;
  }

  /// Appends raw UTF-8 [bytes] to [fieldPath] on the active-tail item
  /// identified by stable [itemId].
  ItemTextDelta appendTextDelta({
    required String itemId,
    required String fieldPath,
    required List<int> bytes,
    int? tsMs,
  }) {
    if (_sealedItemIds.contains(itemId)) {
      throw StateError(
        'Cannot append delta to sealed item "$itemId" in session "$sessionId".',
      );
    }
    final idx = _tailIndexByItemId[itemId];
    if (idx == null) {
      throw StateError(
        'Unknown active-tail item "$itemId" in session "$sessionId".',
      );
    }
    final current = _tailItems[idx];
    final prevDelta = current.deltaSeq;
    final nextDelta = prevDelta + 1;
    _tailItems[idx] = current.applyTextDelta(
      fieldPath: fieldPath,
      bytes: bytes,
      newDeltaSeq: nextDelta,
    );
    _markTailItemChanged(itemId, isUpdate: true);

    final op = ItemTextDelta(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: tsMs ?? _nowMs(),
      itemId: itemId,
      seq: current.seq,
      fieldPath: fieldPath,
      prevDeltaSeq: prevDelta,
      deltaSeq: nextDelta,
      bytes: bytes,
    );
    _recordEvent(op);
    return op;
  }

  /// UTF-8 string convenience wrapper around [appendTextDelta].
  ItemTextDelta appendTextDeltaString({
    required String itemId,
    required String fieldPath,
    required String text,
    int? tsMs,
  }) => appendTextDelta(
    itemId: itemId,
    fieldPath: fieldPath,
    bytes: utf8.encode(text),
    tsMs: tsMs,
  );

  /// Updates an active-tail item in place by stable `itemId` and triggers
  /// auto-sealing if finalizing the item completes an eligible chunk.
  ItemPatch patchItem(ChatItemRecord item, {int? tsMs}) {
    if (_sealedItemIds.contains(item.itemId)) {
      throw StateError(
        'Cannot patch sealed item "${item.itemId}" in session "$sessionId".',
      );
    }
    final idx = _tailIndexByItemId[item.itemId];
    if (idx == null) {
      throw StateError(
        'Unknown active-tail item "${item.itemId}" in session "$sessionId".',
      );
    }
    final ts = tsMs ?? _nowMs();
    final previous = _tailItems[idx];
    final updated = item.copyWith(seq: previous.seq);
    _tailItems[idx] = updated;
    _markTailItemChanged(updated.itemId, isUpdate: true);
    final op = ItemPatch(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: ts,
      item: updated,
      prevDeltaSeq: previous.deltaSeq,
    );
    _recordEvent(op);
    _maybeSeal(tsMs: ts);
    return op;
  }

  /// Marks an active-tail item finalized and seals eligible chunks.
  List<SessionDeltaOp> finalizeItem(
    String itemId, {
    int? finishedAtMs,
    int? tsMs,
  }) {
    if (_sealedItemIds.contains(itemId)) return const [];
    final idx = _tailIndexByItemId[itemId];
    if (idx == null) {
      throw StateError(
        'Unknown active-tail item "$itemId" in session "$sessionId".',
      );
    }
    final ts = tsMs ?? _nowMs();
    final previous = _tailItems[idx];
    final updated = previous.copyWith(
      mutableTail: false,
      finishedAtMs: finishedAtMs ?? ts,
    );
    _tailItems[idx] = updated;
    _markTailItemChanged(updated.itemId, isUpdate: true);
    final patch = ItemPatch(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: ts,
      item: updated,
      prevDeltaSeq: previous.deltaSeq,
    );
    _recordEvent(patch);
    return [patch, ..._maybeSeal(tsMs: ts)];
  }

  /// Forces sealing of any contiguous finalized prefix in the active tail.
  List<ChunkSealedEvent> sealAvailable({bool force = false, int? tsMs}) {
    final ts = tsMs ?? _nowMs();
    if (!force) {
      return _maybeSeal(tsMs: ts);
    }
    var finalizedCount = 0;
    while (finalizedCount < _tailItems.length &&
        !_tailItems[finalizedCount].mutableTail) {
      finalizedCount += 1;
    }
    if (finalizedCount == 0) return const [];
    final events = <ChunkSealedEvent>[];
    var remaining = finalizedCount;
    while (remaining > 0) {
      final take = remaining >= chunkSize ? chunkSize : remaining;
      events.addAll(_sealPrefix(take, tsMs: ts));
      remaining -= take;
    }
    return events;
  }

  List<ChunkSealedEvent> _sealPriorTurnsBefore(
    String incomingTurnId, {
    required int tsMs,
  }) {
    final events = <ChunkSealedEvent>[];
    while (_tailItems.isNotEmpty && _tailItems.first.turnId != incomingTurnId) {
      final firstTurn = _tailItems.first.turnId;
      var turnEnd = 0;
      while (turnEnd < _tailItems.length &&
          _tailItems[turnEnd].turnId == firstTurn) {
        if (_tailItems[turnEnd].mutableTail) return events;
        turnEnd += 1;
      }
      var remaining = turnEnd;
      while (remaining > 0) {
        final take = remaining >= chunkSize ? chunkSize : remaining;
        events.addAll(_sealPrefix(take, tsMs: tsMs));
        remaining -= take;
      }
    }
    return events;
  }

  List<ChunkSealedEvent> _maybeSeal({required int tsMs}) {
    final events = <ChunkSealedEvent>[];
    while (true) {
      var finalizedCount = 0;
      while (finalizedCount < _tailItems.length &&
          !_tailItems[finalizedCount].mutableTail) {
        finalizedCount += 1;
      }
      if (sealOnTurnBoundary && finalizedCount > 0) {
        final firstTurn = _tailItems.first.turnId;
        var turnEnd = 0;
        while (turnEnd < finalizedCount &&
            _tailItems[turnEnd].turnId == firstTurn) {
          turnEnd += 1;
        }
        if (turnEnd >= chunkSize) {
          events.addAll(_sealPrefix(chunkSize, tsMs: tsMs));
          continue;
        }
        // Only auto-seal on a true turn boundary: all items in the first turn
        // must be finalized and followed by an item from a different turn.
        if (turnEnd > 0 &&
            turnEnd < _tailItems.length &&
            _tailItems[turnEnd].turnId != firstTurn) {
          events.addAll(_sealPrefix(turnEnd, tsMs: tsMs));
          continue;
        }
        break;
      }
      if (finalizedCount >= chunkSize) {
        events.addAll(_sealPrefix(chunkSize, tsMs: tsMs));
        continue;
      }
      break;
    }
    return events;
  }

  List<ChunkSealedEvent> _sealPrefix(int count, {required int tsMs}) {
    if (count <= 0) return const [];
    final items = _tailItems.sublist(0, count);
    _tailItems.removeRange(0, count);
    _rebuildTailIndex();

    final chunkId = '$sessionId:c${_nextChunkNumber++}';
    final hash = _chunkHashGenerator(chunkId);
    final meta = SealedChunkMeta(
      chunkId: chunkId,
      startSeq: items.first.seq,
      endSeq: items.last.seq,
      chunkHash: hash,
      itemCount: items.length,
    );
    final chunk = SealedChunk(meta: meta, items: items);
    _sealedChunks.add(chunk);
    _sealedByHash[meta.chunkHashHex] = chunk;
    for (final item in items) {
      _sealedItemIds.add(item.itemId);
      _tailItemRev.remove(item.itemId);
      _mutatedInTail.remove(item.itemId);
    }

    final event = ChunkSealedEvent(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: tsMs,
      meta: meta,
    );
    _recordEvent(event);
    return [event];
  }

  /// Truncates the session after [afterSeq] for Edit / Rewind operations.
  ///
  /// All preceding immutable [SealedChunk] blocks whose `endSeq <= afterSeq`
  /// are preserved verbatim with unchanged opaque hashes. If [afterSeq] falls
  /// inside a sealed chunk, only that boundary chunk is split and unsealed;
  /// every earlier chunk remains untouched. Removed item IDs are always emitted
  /// in deterministic ascending sequence order.
  SessionTruncate truncateAfter(
    int afterSeq, {
    String afterTurnId = '',
    int? tsMs,
  }) {
    final removedTailIds = <String>[];
    for (var i = _tailItems.length - 1; i >= 0; i--) {
      if (_tailItems[i].seq > afterSeq) {
        final removed = _tailItems.removeAt(i);
        removedTailIds.add(removed.itemId);
        _tailItemRev.remove(removed.itemId);
        _mutatedInTail.remove(removed.itemId);
      }
    }

    final removedChunks = <SealedChunk>[];
    List<String> splitChunkRemovedIds = const [];
    while (_sealedChunks.isNotEmpty &&
        _sealedChunks.last.meta.endSeq > afterSeq) {
      final chunk = _sealedChunks.removeLast();
      _sealedByHash.remove(chunk.meta.chunkHashHex);
      for (final item in chunk.items) {
        _sealedItemIds.remove(item.itemId);
      }
      if (chunk.meta.startSeq > afterSeq) {
        removedChunks.add(chunk);
      } else {
        // Partially retained boundary chunk moves back into tail and is marked
        // mutated so reconnecting clients with an older tailSeq always receive
        // its surviving items instead of dropping them.
        final surviving = <ChatItemRecord>[];
        final splitRemoved = <String>[];
        for (final item in chunk.items) {
          if (item.seq <= afterSeq) {
            surviving.add(item);
            _markTailItemChanged(item.itemId, isUpdate: true);
          } else {
            splitRemoved.add(item.itemId);
          }
        }
        splitChunkRemovedIds = splitRemoved;
        _tailItems.insertAll(0, surviving);
      }
    }

    // Build removedItemIds strictly in ascending chronological order:
    // split boundary chunk -> wholly removed chunks (oldest..newest) -> tail.
    final removedIds = <String>[
      ...splitChunkRemovedIds,
      for (var i = removedChunks.length - 1; i >= 0; i--)
        for (final item in removedChunks[i].items) item.itemId,
      ...removedTailIds.reversed,
    ];

    _rebuildTailIndex();
    _nextSeq = headSeq + 1;
    _lastTruncateRev = ++_tailRev;

    final op = SessionTruncate(
      sessionId: sessionId,
      epoch: epoch,
      eventSeq: ++_eventSeq,
      tsMs: tsMs ?? _nowMs(),
      afterSeq: afterSeq,
      afterTurnId: afterTurnId,
      removedItemIds: removedIds,
      keptChunks: [for (final c in _sealedChunks) c.meta],
    );
    _recordEvent(op);
    return op;
  }

  /// Synchronizes a client holding [knownChunkHashes], [tailSeq], and optional
  /// [knownTailRev].
  ///
  /// Matched sealed chunks are acknowledged in `keptChunkHashes` with 0 payload
  /// bytes sent. If a rewind/truncate invalidated the client's `tailSeq` or a
  /// previously cached chunk hash was split/removed, `resetTail` is `true` and
  /// all current tail items are returned so no messages are ever dropped.
  /// Passing [knownTailRev] also guarantees finalized/patched tail items with
  /// `seq <= tailSeq` are re-delivered cleanly.
  SessionSyncResponse syncSession({
    required Iterable<Uint8List> knownChunkHashes,
    required int tailSeq,
    int? knownTailRev,
    int? maxInlineChunks,
  }) {
    final stopwatch = Stopwatch()..start();

    final knownHex = <String>{
      for (final hash in knownChunkHashes)
        if (hash.length == kChunkHashLength) bytesToHex(hash),
    };

    final keptHashes = <Uint8List>[];
    final missingAll = <SealedChunk>[];
    var matchedCount = 0;

    for (final chunk in _sealedChunks) {
      if (knownHex.contains(chunk.meta.chunkHashHex)) {
        keptHashes.add(chunk.meta.chunkHash);
        matchedCount += 1;
      } else {
        missingAll.add(chunk);
      }
    }

    final hasStaleChunkHash = matchedCount < knownHex.length;
    final currentHead = headSeq;
    final tailAheadOfHead = tailSeq > currentHead;
    final truncatedSinceClient =
        knownTailRev != null && _lastTruncateRev > knownTailRev;
    final resetTail =
        tailAheadOfHead ||
        truncatedSinceClient ||
        (hasStaleChunkHash && _lastTruncateRev > 0);

    List<SealedChunk> inlineMissing;
    List<SealedChunkMeta> olderMetas;
    var hasMoreBefore = false;

    if (maxInlineChunks != null &&
        maxInlineChunks >= 0 &&
        missingAll.length > maxInlineChunks) {
      final split = missingAll.length - maxInlineChunks;
      olderMetas = [for (final c in missingAll.sublist(0, split)) c.meta];
      inlineMissing = missingAll.sublist(split);
      hasMoreBefore = olderMetas.isNotEmpty;
    } else {
      inlineMissing = missingAll;
      olderMetas = const [];
    }

    final tailSlice = resetTail
        ? List<ChatItemRecord>.from(_tailItems)
        : <ChatItemRecord>[
            for (final item in _tailItems)
              if (item.seq > tailSeq ||
                  item.mutableTail ||
                  (knownTailRev != null
                      ? (_tailItemRev[item.itemId] ?? 0) > knownTailRev
                      : _mutatedInTail.contains(item.itemId)))
                item,
          ];

    stopwatch.stop();
    return SessionSyncResponse(
      sessionId: sessionId,
      epoch: epoch,
      headSeq: currentHead,
      eventSeq: _eventSeq,
      tailRev: _tailRev,
      resetTail: resetTail,
      keptChunkHashes: keptHashes,
      missingChunks: inlineMissing,
      tailItems: tailSlice,
      olderChunks: olderMetas,
      hasMoreBefore: hasMoreBefore,
      serverSyncUs: stopwatch.elapsedMicroseconds,
    );
  }

  /// Returns contiguous stream events strictly after [sinceEventSeq], or
  /// `null` if the cursor fell outside the retained event history.
  List<SessionDeltaOp>? eventsSince(int sinceEventSeq) {
    if (sinceEventSeq < 0 || sinceEventSeq > _eventSeq) return null;
    if (sinceEventSeq == _eventSeq) return const [];
    if (_events.isEmpty) return null;
    if (sinceEventSeq < _events.first.eventSeq - 1) return null;
    return [
      for (final op in _events)
        if (op.eventSeq > sinceEventSeq) op,
    ];
  }
}

/// RTT-adaptive coalescer for streaming [ItemTextDelta] operations.
///
/// - On clean LAN links (RTT <= 50 ms): 50 ms coalescing window.
/// - On high-latency links (RTT > 300 ms): widens to 150-250 ms to merge
///   adjacent `ItemTextDelta` frames sharing `(sessionId, itemId, fieldPath)`.
/// - Causal ordering is strictly preserved: non-delta ops or deltas targeting
///   a different `(itemId, fieldPath)` flush prior pending deltas immediately.
class AdaptiveDeltaCoalescer {
  AdaptiveDeltaCoalescer({
    this.lanWindow = const Duration(milliseconds: 50),
    this.highLatencyBaseWindow = const Duration(milliseconds: 150),
    this.maxWindow = const Duration(milliseconds: 250),
    this.highLatencyRttThreshold = const Duration(milliseconds: 300),
    Duration initialRtt = const Duration(milliseconds: 20),
    int Function()? nowMs,
  }) : assert(
         lanWindow < highLatencyRttThreshold,
         'lanWindow must be strictly less than highLatencyRttThreshold',
       ),
       assert(
         highLatencyBaseWindow <= maxWindow,
         'highLatencyBaseWindow must be <= maxWindow',
       ),
       _rtt = initialRtt,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Duration lanWindow;
  final Duration highLatencyBaseWindow;
  final Duration maxWindow;
  final Duration highLatencyRttThreshold;
  final int Function() _nowMs;

  Duration _rtt;
  String? _pendingSessionId;
  int _pendingEpoch = 0;
  int _pendingEventSeq = 0;
  int _pendingTsMs = 0;
  String _pendingItemId = '';
  int _pendingSeq = 0;
  String _pendingFieldPath = '';
  int _pendingPrevDeltaSeq = 0;
  int _pendingDeltaSeq = 0;
  BytesBuilder? _pendingBytes;
  int? _windowOpenedAtMs;

  /// Latest RTT sample driving the coalescing window.
  Duration get currentRtt => _rtt;

  /// Current coalescing window computed from [currentRtt].
  Duration get currentWindow => windowForRtt(_rtt);

  /// Updates the live link RTT estimate.
  void updateRtt(Duration rtt) {
    _rtt = rtt.isNegative ? Duration.zero : rtt;
  }

  /// Whether there is an unflushed pending delta buffered.
  bool get hasPending => _pendingSessionId != null;

  /// Computes the adaptive coalescing window for a given [rtt].
  Duration windowForRtt(Duration rtt) {
    final rttMs = rtt.inMilliseconds;
    final lanMs = lanWindow.inMilliseconds;
    final thresholdMs = highLatencyRttThreshold.inMilliseconds;
    final baseHighMs = highLatencyBaseWindow.inMilliseconds;
    final maxMs = maxWindow.inMilliseconds;

    if (rttMs <= lanMs) return lanWindow;
    if (rttMs <= thresholdMs) {
      // Smoothly ramp from lanWindow (50ms) to highLatencyBaseWindow (150ms).
      final span = thresholdMs - lanMs;
      final ratio = span <= 0 ? 1.0 : (rttMs - lanMs) / span;
      final ms = (lanMs + (baseHighMs - lanMs) * ratio).round();
      return Duration(milliseconds: ms);
    }
    // Above 300ms RTT, widen from 150ms up to 250ms (reached at >= 800ms RTT).
    final extraRatio = ((rttMs - thresholdMs) / 500.0).clamp(0.0, 1.0);
    final ms = (baseHighMs + (maxMs - baseHighMs) * extraRatio).round();
    return Duration(milliseconds: ms.clamp(baseHighMs, maxMs));
  }

  /// Submits [op] into the coalescer and returns any ops ready to send now.
  ///
  /// Adjacent compatible [ItemTextDelta] ops append into a single
  /// [BytesBuilder] in O(deltaLen) time and are materialized only when flushed.
  List<SessionDeltaOp> add(SessionDeltaOp op, {int? nowMs}) {
    final now = nowMs ?? _nowMs();
    final ready = <SessionDeltaOp>[];

    if (hasPending && _windowExpired(now)) {
      ready.add(_drainPending()!);
    }

    if (op is! ItemTextDelta) {
      if (hasPending) {
        ready.add(_drainPending()!);
      }
      ready.add(op);
      return ready;
    }

    if (hasPending && _canMergeWithPending(op)) {
      _pendingBytes!.add(op._bytes);
      _pendingEventSeq = op.eventSeq;
      _pendingTsMs = op.tsMs;
      _pendingDeltaSeq = op.deltaSeq;
      return ready;
    }

    if (hasPending) {
      ready.add(_drainPending()!);
    }
    _pendingSessionId = op.sessionId;
    _pendingEpoch = op.epoch;
    _pendingEventSeq = op.eventSeq;
    _pendingTsMs = op.tsMs;
    _pendingItemId = op.itemId;
    _pendingSeq = op.seq;
    _pendingFieldPath = op.fieldPath;
    _pendingPrevDeltaSeq = op.prevDeltaSeq;
    _pendingDeltaSeq = op.deltaSeq;
    _pendingBytes = BytesBuilder(copy: false)..add(op._bytes);
    _windowOpenedAtMs = now;
    return ready;
  }

  /// Flushes the buffered delta if the adaptive window has expired by [nowMs].
  List<SessionDeltaOp> flushIfDue({int? nowMs}) {
    final now = nowMs ?? _nowMs();
    if (!hasPending || !_windowExpired(now)) return const [];
    return [_drainPending()!];
  }

  /// Unconditionally flushes any buffered delta immediately.
  List<SessionDeltaOp> flush() {
    final drained = _drainPending();
    if (drained == null) return const [];
    return [drained];
  }

  bool _canMergeWithPending(ItemTextDelta next) {
    return _pendingSessionId == next.sessionId &&
        _pendingEpoch == next.epoch &&
        _pendingItemId == next.itemId &&
        _pendingFieldPath == next.fieldPath &&
        _pendingDeltaSeq == next.prevDeltaSeq;
  }

  bool _windowExpired(int nowMs) {
    final opened = _windowOpenedAtMs;
    if (opened == null) return true;
    return (nowMs - opened) >= currentWindow.inMilliseconds;
  }

  ItemTextDelta? _drainPending() {
    final sessionId = _pendingSessionId;
    if (sessionId == null) return null;
    final bytes = _pendingBytes!.takeBytes();
    final drained = ItemTextDelta(
      sessionId: sessionId,
      epoch: _pendingEpoch,
      eventSeq: _pendingEventSeq,
      tsMs: _pendingTsMs,
      itemId: _pendingItemId,
      seq: _pendingSeq,
      fieldPath: _pendingFieldPath,
      prevDeltaSeq: _pendingPrevDeltaSeq,
      deltaSeq: _pendingDeltaSeq,
      bytes: bytes,
    );
    _pendingSessionId = null;
    _pendingBytes = null;
    _windowOpenedAtMs = null;
    return drained;
  }
}
