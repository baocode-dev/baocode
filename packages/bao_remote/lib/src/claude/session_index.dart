import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'claude_history_page.dart';

export 'claude_history_page.dart' show IndexedTurnHit;

/// A tool invocation recorded on a non-sidechain assistant row.
typedef IndexedToolUse = ({int row, String id, String name});

/// A tool result's estimated token count recorded on a non-sidechain user row.
typedef IndexedToolResult = ({int row, String id, int tokens});

/// Persistent, incrementally-updated line & turn index for a single Claude
/// Code `.jsonl` session file.
///
/// Built in 4 MiB chunks from byte offset [scanned] onwards whenever the
/// file grows (append-only, verified by the 32-byte [mark] before [scanned]),
/// and persisted as two split sidecar files:
/// - `<key>.idx`: compact uncompressed binary structural index (offsets,
///   kinds, UUID/parent chain, sync markers, and embedded tool-result token
///   tally metadata) so cold-start paging (`ClaudeSessions.readPage`) decodes
///   in sub-millisecond time without gzip or JSON parsing.
/// - `<key>.txt.gz`: gzipped binary search-only text map, loaded lazily only
///   for search (`searchEarlier` / cross-conversation search).
class SessionIndex {
  SessionIndex({
    required this.path,
    this.size = 0,
    this.modified = 0,
    this.scanned = 0,
    Uint8List? mark,
    List<int>? starts,
    List<int>? ends,
    List<int>? kinds,
    List<String?>? ids,
    List<String?>? parents,
    Map<int, String>? texts,
    Map<String, int>? syncMarkers,
    List<IndexedToolUse>? toolUses,
    List<IndexedToolResult>? toolResults,
    this.textsLoaded = true,
  }) : mark = mark ?? Uint8List(0),
       starts = starts ?? <int>[],
       ends = ends ?? <int>[],
       kinds = kinds ?? <int>[],
       ids = ids ?? <String?>[],
       parents = parents ?? <String?>[],
       texts = texts ?? <int, String>{},
       syncMarkers = syncMarkers ?? <String, int>{},
       toolUses = toolUses ?? <IndexedToolUse>[],
       toolResults = toolResults ?? <IndexedToolResult>[];

  static const int formatVersion = 4;
  static const int _markLength = 32;
  static const int _chunkBytes = 4 << 20;

  static const int _idxMagic0 = 0x42; // 'B'
  static const int _idxMagic1 = 0x53; // 'S'
  static const int _idxMagic2 = 0x49; // 'I'
  static const int _idxMagic3 = 0x33; // '3'

  static const int _txtMagic0 = 0x42; // 'B'
  static const int _txtMagic1 = 0x53; // 'S'
  static const int _txtMagic2 = 0x54; // 'T'
  static const int _txtMagic3 = 0x33; // '3'

  /// Bit flags stored in [kinds].
  static const int flagKept = 1;
  static const int flagSidechain = 2;
  static const int flagGoal = 4;
  static const int flagPrompt = 8;
  static const int flagCompact = 16;

  final String path;
  int size;
  int modified;
  int scanned;
  Uint8List mark;

  final List<int> starts;
  final List<int> ends;
  final List<int> kinds;
  final List<String?> ids;
  final List<String?> parents;

  /// Sparse searchable text (user prompts + assistant text blocks only,
  /// excluding tool I/O, thinking, and CLI wrappers), keyed by row index.
  final Map<int, String> texts;

  /// Whether [texts] is populated for all rows up to [scanned] (false when
  /// loaded with `includeTexts: false` for fast paging).
  bool textsLoaded;

  /// Latest active plugin session sync marker row (`antigravity-session` /
  /// `kernel-session`), keyed by canonical plugin/kernel id.
  final Map<String, int> syncMarkers;

  /// Non-sidechain assistant tool invocations along the file, for computing
  /// active-branch post-compaction tool-result token tallies without
  /// re-reading the raw `.jsonl`.
  final List<IndexedToolUse> toolUses;

  /// Non-sidechain user tool-result token estimates along the file.
  final List<IndexedToolResult> toolResults;

  static final _json = utf8.decoder.fuse(json.decoder);

  /// Returns a lightweight copy sharing structural arrays without [texts],
  /// suitable for crossing Isolate boundaries during paging.
  SessionIndex withoutTexts() => SessionIndex(
    path: path,
    size: size,
    modified: modified,
    scanned: scanned,
    mark: mark,
    starts: starts,
    ends: ends,
    kinds: kinds,
    ids: ids,
    parents: parents,
    texts: <int, String>{},
    syncMarkers: syncMarkers,
    toolUses: toolUses,
    toolResults: toolResults,
    textsLoaded: false,
  );

  /// Updates [kept] (or builds anew when null / rewritten) from [file] up to
  /// its current end. Returns `true` if any bytes were scanned (so the caller
  /// knows whether to persist the updated index).
  static (SessionIndex index, bool changed) readOn(
    File file,
    SessionIndex? kept, {
    int? fileSize,
    int? fileModified,
  }) {
    final stat = fileSize != null && fileModified != null
        ? null
        : file.statSync();
    final size = fileSize ?? stat!.size;
    final modified = fileModified ?? stat!.modified.microsecondsSinceEpoch;
    if (kept != null &&
        kept.size == size &&
        kept.modified == modified &&
        kept.scanned <= size) {
      return (kept, false);
    }

    final raf = file.openSync();
    try {
      final length = raf.lengthSync();
      SessionIndex? target = kept;
      if (target != null) {
        final from = target.scanned - target.mark.length;
        if (from < 0 || length < target.scanned) {
          target = null;
        } else if (target.mark.isNotEmpty) {
          raf.setPositionSync(from);
          final actual = raf.readSync(target.mark.length);
          if (actual.length != target.mark.length) {
            target = null;
          } else {
            final mark = target.mark;
            for (var i = 0; i < mark.length; i++) {
              if (actual[i] != mark[i]) {
                target = null;
                break;
              }
            }
          }
        }
      }

      final index = target ?? SessionIndex(path: file.path);
      if (length == index.scanned) {
        index
          ..size = size
          ..modified = modified;
        return (index, target == null);
      }

      var offset = index.scanned;
      raf.setPositionSync(offset);
      final tail = BytesBuilder(copy: false);
      var lineStart = offset;
      var done = offset;

      while (offset < length) {
        final toRead = math.min(_chunkBytes, length - offset);
        final chunk = raf.readSync(toRead);
        if (chunk.isEmpty) break;
        var pos = 0;
        while (pos < chunk.length) {
          final nl = chunk.indexOf(0x0a, pos);
          if (nl < 0) {
            tail.add(Uint8List.sublistView(chunk, pos));
            break;
          }
          final int lineEnd = offset + nl;
          if (tail.isEmpty) {
            _indexLine(
              index,
              Uint8List.sublistView(chunk, pos, nl),
              lineStart,
              lineEnd,
            );
          } else {
            tail.add(Uint8List.sublistView(chunk, pos, nl));
            _indexLine(index, tail.takeBytes(), lineStart, lineEnd);
          }
          pos = nl + 1;
          lineStart = done = offset + pos;
        }
        offset += chunk.length;
      }

      // Final line without trailing newline: include if valid complete JSON.
      if (tail.isNotEmpty) {
        final bytes = tail.takeBytes();
        if (_indexLine(index, bytes, lineStart, length)) {
          done = length;
        }
      }

      if (done > 0) {
        final markLen = math.min(_markLength, done);
        raf.setPositionSync(done - markLen);
        index.mark = raf.readSync(markLen);
      } else {
        index.mark = Uint8List(0);
      }
      index
        ..scanned = done
        ..size = size
        ..modified = modified;
      return (index, true);
    } finally {
      raf.closeSync();
    }
  }

  static bool _indexLine(
    SessionIndex index,
    Uint8List bytes,
    int start,
    int end,
  ) {
    if (end <= start) return true;
    final entry = decodeBytes(bytes);
    if (entry == null) return false;
    final row = index.starts.length;
    final parent = entry['parentUuid'] ?? entry['logicalParentUuid'];
    final kept = _isKept(entry);
    final sidechain = entry['isSidechain'] == true;
    final goal = switch (entry) {
      {'type': 'attachment', 'attachment': {'type': 'goal_status'}} => true,
      _ => false,
    };
    final prompt = isPromptEntry(entry);
    final mainThread = !sidechain && entry['parent_tool_use_id'] == null;
    final compact =
        mainThread &&
        entry['type'] == 'system' &&
        entry['subtype'] == 'compact_boundary';
    index.starts.add(start);
    index.ends.add(end);
    index.ids.add(entry['uuid'] is String ? entry['uuid'] as String : null);
    index.parents.add(parent is String ? parent : null);
    index.kinds.add(
      (kept ? flagKept : 0) |
          (sidechain ? flagSidechain : 0) |
          (goal ? flagGoal : 0) |
          (prompt ? flagPrompt : 0) |
          (compact ? flagCompact : 0),
    );
    final text = extractSearchableText(entry);
    if (text != null && text.isNotEmpty) {
      index.texts[row] = text;
    }
    _trackSyncMarker(index, entry, row);
    if (mainThread) {
      _trackToolTally(index, entry, row);
    }
    return true;
  }

  static void _trackToolTally(
    SessionIndex index,
    Map<String, Object?> entry,
    int row,
  ) {
    final type = entry['type'];
    if (type != 'assistant' && type != 'user') return;
    final content = switch (entry['message']) {
      {'content': final List<Object?> content} => content,
      _ => null,
    };
    if (content == null || content.isEmpty) return;
    for (final block in content) {
      if (block is! Map<Object?, Object?>) continue;
      if (type == 'assistant') {
        switch (block) {
          case {
            'type': 'tool_use' || 'server_tool_use',
            'id': final String id,
          }:
            index.toolUses.add((
              row: row,
              id: id,
              name: '${block['name'] ?? 'tool'}',
            ));
        }
      } else {
        switch (block) {
          case {'type': 'tool_result', 'tool_use_id': final String id}:
            index.toolResults.add((
              row: row,
              id: id,
              tokens: estimateToolResultTokens(block['content']),
            ));
        }
      }
    }
  }

  static void _trackSyncMarker(
    SessionIndex index,
    Map<String, Object?> entry,
    int row,
  ) {
    switch (entry) {
      case {'type': 'antigravity-session', 'agySessionId': final String id}
          when id.isNotEmpty:
        index.syncMarkers['antigravity'] = row;
      case {'type': 'kernel-session', 'kernelId': final String kernelId}
          when kernelId.isNotEmpty:
        final key = kernelId == 'antigravity-acp' ? 'antigravity' : kernelId;
        final remoteId = entry['remoteSessionId'];
        if (remoteId is String && remoteId.isNotEmpty) {
          index.syncMarkers[key] = row;
        } else {
          index.syncMarkers.remove(key);
        }
    }
  }

  /// Active plugin session sync marker rows in file order.
  List<int> syncMarkerRows() => syncMarkers.values.toList()..sort();

  /// Decodes a single JSONL line into a map, or null if malformed/not a map.
  static Map<String, Object?>? decodeBytes(Uint8List bytes) {
    if (bytes.isEmpty) return null;
    try {
      final entry = _json.convert(bytes);
      return entry is Map ? entry.cast<String, Object?>() : null;
    } on Object {
      return null;
    }
  }

  /// Reads and decodes row [row] from [file].
  Map<String, Object?> entry(RandomAccessFile file, int row) {
    file.setPositionSync(starts[row]);
    final bytes = file.readSync(ends[row] - starts[row]);
    return decodeBytes(bytes) ?? const {};
  }

  /// The row indices along the active branch ending at the last kept message,
  /// oldest first.
  List<int> branch() {
    final byId = <String, int>{for (var i = 0; i < ids.length; i++) ?ids[i]: i};
    final rows = <int>[];
    final seen = <String>{};
    int? previousKept(int before) {
      for (var i = before - 1; i >= 0; i--) {
        if (kinds[i] & (flagKept | flagSidechain) == flagKept &&
            ids[i] != null &&
            !seen.contains(ids[i])) {
          return i;
        }
      }
      return null;
    }

    for (var row = previousKept(kinds.length); row != null;) {
      if (!seen.add(ids[row]!)) break;
      rows.add(row);
      row = switch (parents[row]) {
        final parent? => byId[parent] ?? previousKept(row),
        null => null,
      };
    }
    return [
      for (final row in rows.reversed)
        if (kinds[row] & flagKept != 0) row,
    ];
  }

  /// Estimated tokens of tool results in the active branch after the last
  /// `compact_boundary`, summed by tool name (exact parity with
  /// `ToolResultTally.byTool`).
  Map<String, int> toolResultTokens({List<int>? activeBranch}) {
    if (toolResults.isEmpty) return const {};
    final rows = activeBranch ?? branch();
    if (rows.isEmpty) return const {};
    var compactAt = -1;
    for (var i = rows.length - 1; i >= 0; i--) {
      if (kinds[rows[i]] & flagCompact != 0) {
        compactAt = i;
        break;
      }
    }
    final activePos = <int, int>{
      for (var i = compactAt + 1; i < rows.length; i++) rows[i]: i,
    };
    if (activePos.isEmpty) return const {};

    final activeUses = <(int pos, IndexedToolUse use)>[];
    var usesOrdered = true;
    var lastUsePos = -1;
    for (final use in toolUses) {
      final pos = activePos[use.row];
      if (pos == null) continue;
      if (pos < lastUsePos) usesOrdered = false;
      lastUsePos = pos;
      activeUses.add((pos, use));
    }
    if (!usesOrdered) {
      activeUses.sort((a, b) => a.$1.compareTo(b.$1));
    }
    final names = <String, String>{
      for (final (_, use) in activeUses) use.id: use.name,
    };

    final activeResults = <(int pos, IndexedToolResult result)>[];
    var resultsOrdered = true;
    var lastResultPos = -1;
    for (final result in toolResults) {
      final pos = activePos[result.row];
      if (pos == null) continue;
      if (pos < lastResultPos) resultsOrdered = false;
      lastResultPos = pos;
      activeResults.add((pos, result));
    }
    if (activeResults.isEmpty) return const {};
    if (!resultsOrdered) {
      activeResults.sort((a, b) => a.$1.compareTo(b.$1));
    }

    final resultsById = <String, int>{};
    for (final (_, result) in activeResults) {
      resultsById[result.id] = result.tokens;
    }

    final byTool = <String, int>{};
    for (final MapEntry(:key, :value) in resultsById.entries) {
      final name = names[key] ?? 'unknown';
      byTool[name] = (byTool[name] ?? 0) + value;
    }
    return byTool;
  }

  /// All rows that contribute searchable text, oldest first: the active
  /// branch when UUIDs are present, otherwise all kept non-sidechain rows
  /// (e.g. minimal synthetic JSONL files without UUIDs).
  List<int> _searchableRows() {
    final active = branch();
    if (active.isNotEmpty) return active;
    return [
      for (var i = 0; i < kinds.length; i++)
        if (kinds[i] & (flagKept | flagSidechain) == flagKept) i,
    ];
  }

  /// Combined searchable conversation text (what the user typed and Claude
  /// answered), for cross-conversation search.
  String searchableText() {
    if (texts.isEmpty) return '';
    final buffer = StringBuffer();
    for (final row in _searchableRows()) {
      if (texts[row] case final text?) {
        buffer.writeln(text);
      }
    }
    return buffer.toString();
  }

  /// Searches turns on the active branch strictly before [beforeId] (or all
  /// turns when [beforeId] is null) for [pattern]. Returns matching turns
  /// oldest first with their prompt UUID and total occurrence count.
  List<IndexedTurnHit> searchTurns(RegExp pattern, {String? beforeId}) {
    if (texts.isEmpty) return const [];
    final rows = branch();
    var end = rows.length;
    if (beforeId != null) {
      end = -1;
      for (var i = 0; i < rows.length; i++) {
        if (ids[rows[i]] == beforeId) {
          end = i;
          break;
        }
      }
      if (end <= 0) return const [];
    }

    final hits = <IndexedTurnHit>[];
    String? currentPrompt;
    var currentCount = 0;

    void flush() {
      if (currentPrompt != null && currentCount > 0) {
        hits.add(
          IndexedTurnHit(promptUuid: currentPrompt, occurrences: currentCount),
        );
      }
      currentCount = 0;
    }

    for (var i = 0; i < end; i++) {
      final row = rows[i];
      if (kinds[row] & flagPrompt != 0) {
        flush();
        currentPrompt = ids[row];
      }
      final text = texts[row];
      if (text == null || text.isEmpty) continue;
      final anchor = currentPrompt ?? ids[row];
      if (anchor == null) continue;
      currentPrompt ??= anchor;
      for (final match in pattern.allMatches(text)) {
        if (match.end > match.start) currentCount++;
      }
    }
    flush();
    return hits;
  }

  /// Encodes the structural index (without [texts]) into compact binary v4.
  Uint8List encodeBinary() {
    final w = _BinWriter();
    w
      ..writeByte(_idxMagic0)
      ..writeByte(_idxMagic1)
      ..writeByte(_idxMagic2)
      ..writeByte(_idxMagic3)
      ..writeVarUint(formatVersion)
      ..writeString(path)
      ..writeInt64(size)
      ..writeInt64(modified)
      ..writeInt64(scanned)
      ..writeBytes(mark);

    final n = starts.length;
    w.writeVarUint(n);
    var prevEnd = 0;
    for (var i = 0; i < n; i++) {
      final start = starts[i];
      final end = ends[i];
      w
        ..writeVarInt(start - prevEnd)
        ..writeVarUint(end - start);
      prevEnd = end;
    }

    for (var i = 0; i < n; i++) {
      w.writeByte(kinds[i] & 0xFF);
    }

    for (var i = 0; i < n; i++) {
      w.writeNullableString(ids[i]);
    }

    // Encode parents referencing earlier row ids whenever possible to avoid
    // duplicating 36-byte UUIDs (~30x smaller parent chain).
    final seenRow = <String, int>{};
    for (var i = 0; i < n; i++) {
      final parent = parents[i];
      if (parent == null) {
        w.writeByte(0);
      } else if (i > 0 && parent == ids[i - 1]) {
        w.writeByte(1);
      } else if (seenRow[parent] case final ref?) {
        w
          ..writeByte(2)
          ..writeVarUint(ref);
      } else {
        w
          ..writeByte(3)
          ..writeString(parent);
      }
      if (ids[i] case final id?) {
        seenRow.putIfAbsent(id, () => i);
      }
    }

    w.writeVarUint(syncMarkers.length);
    for (final MapEntry(:key, :value) in syncMarkers.entries) {
      w
        ..writeString(key)
        ..writeVarUint(value);
    }

    // Tool name string pool + toolUses + toolResults.
    final pool = <String>[];
    final poolIndex = <String, int>{};
    for (final use in toolUses) {
      poolIndex.putIfAbsent(use.name, () {
        pool.add(use.name);
        return pool.length - 1;
      });
    }
    w.writeVarUint(pool.length);
    for (final name in pool) {
      w.writeString(name);
    }
    w.writeVarUint(toolUses.length);
    for (final use in toolUses) {
      w
        ..writeVarUint(use.row)
        ..writeString(use.id)
        ..writeVarUint(poolIndex[use.name]!);
    }
    w.writeVarUint(toolResults.length);
    for (final result in toolResults) {
      w
        ..writeVarUint(result.row)
        ..writeString(result.id)
        ..writeVarUint(result.tokens);
    }
    return w.takeBytes();
  }

  /// Decodes a binary v4 structural index (returned with `textsLoaded = false`).
  static SessionIndex? decodeBinary(Uint8List bytes) {
    if (bytes.length < 4 ||
        bytes[0] != _idxMagic0 ||
        bytes[1] != _idxMagic1 ||
        bytes[2] != _idxMagic2 ||
        bytes[3] != _idxMagic3) {
      return null;
    }
    try {
      final r = _BinReader(bytes, 4);
      final version = r.readVarUint();
      if (version != formatVersion) return null;
      final path = r.readString();
      final size = r.readInt64();
      final modified = r.readInt64();
      final scanned = r.readInt64();
      final mark = r.readBytes();
      final n = r.readVarUint();
      if (n < 0 || size < 0 || scanned < 0 || scanned > size) return null;

      final starts = List<int>.filled(n, 0, growable: true);
      final ends = List<int>.filled(n, 0, growable: true);
      var prevEnd = 0;
      for (var i = 0; i < n; i++) {
        final start = prevEnd + r.readVarInt();
        final len = r.readVarUint();
        final end = start + len;
        if (start < 0 || end < start || end > size) return null;
        starts[i] = start;
        ends[i] = end;
        prevEnd = end;
      }

      final kindBytes = r.readRaw(n);
      final kinds = List<int>.generate(n, (i) => kindBytes[i], growable: true);

      final ids = List<String?>.filled(n, null, growable: true);
      for (var i = 0; i < n; i++) {
        ids[i] = r.readNullableString();
      }

      final parents = List<String?>.filled(n, null, growable: true);
      for (var i = 0; i < n; i++) {
        final tag = r.readByte();
        switch (tag) {
          case 0:
            parents[i] = null;
          case 1:
            if (i == 0) return null;
            parents[i] = ids[i - 1];
          case 2:
            final ref = r.readVarUint();
            if (ref < 0 || ref >= i) return null;
            parents[i] = ids[ref];
          case 3:
            parents[i] = r.readString();
          default:
            return null;
        }
      }

      final markerCount = r.readVarUint();
      final syncMarkers = <String, int>{};
      for (var i = 0; i < markerCount; i++) {
        final key = r.readString();
        final row = r.readVarUint();
        if (row < 0 || row >= n) return null;
        syncMarkers[key] = row;
      }

      final poolCount = r.readVarUint();
      final pool = List<String>.generate(
        poolCount,
        (_) => r.readString(),
        growable: false,
      );
      final useCount = r.readVarUint();
      final toolUses = <IndexedToolUse>[];
      for (var i = 0; i < useCount; i++) {
        final row = r.readVarUint();
        final id = r.readString();
        final nameIdx = r.readVarUint();
        if (row < 0 || row >= n || nameIdx < 0 || nameIdx >= pool.length) {
          return null;
        }
        toolUses.add((row: row, id: id, name: pool[nameIdx]));
      }
      final resultCount = r.readVarUint();
      final toolResults = <IndexedToolResult>[];
      for (var i = 0; i < resultCount; i++) {
        final row = r.readVarUint();
        final id = r.readString();
        final tokens = r.readVarUint();
        if (row < 0 || row >= n || tokens < 0) return null;
        toolResults.add((row: row, id: id, tokens: tokens));
      }

      return SessionIndex(
        path: path,
        size: size,
        modified: modified,
        scanned: scanned,
        mark: mark,
        starts: starts,
        ends: ends,
        kinds: kinds,
        ids: ids,
        parents: parents,
        syncMarkers: syncMarkers,
        toolUses: toolUses,
        toolResults: toolResults,
        textsLoaded: false,
      );
    } on Object {
      return null;
    }
  }

  /// Encodes the sparse searchable [texts] sidecar with a consistency stamp.
  Uint8List encodeTextsBinary() {
    final w = _BinWriter();
    w
      ..writeByte(_txtMagic0)
      ..writeByte(_txtMagic1)
      ..writeByte(_txtMagic2)
      ..writeByte(_txtMagic3)
      ..writeInt64(size)
      ..writeInt64(modified)
      ..writeInt64(scanned)
      ..writeVarUint(texts.length);
    for (final MapEntry(:key, :value) in texts.entries) {
      w
        ..writeVarUint(key)
        ..writeString(value);
    }
    return w.takeBytes();
  }

  /// Decodes the sparse searchable texts sidecar if its stamp matches
  /// ([size], [modified], [scanned]); null otherwise.
  static Map<int, String>? decodeTextsBinary(
    Uint8List bytes, {
    required int size,
    required int modified,
    required int scanned,
  }) {
    if (bytes.length < 4 ||
        bytes[0] != _txtMagic0 ||
        bytes[1] != _txtMagic1 ||
        bytes[2] != _txtMagic2 ||
        bytes[3] != _txtMagic3) {
      return null;
    }
    try {
      final r = _BinReader(bytes, 4);
      if (r.readInt64() != size ||
          r.readInt64() != modified ||
          r.readInt64() != scanned) {
        return null;
      }
      final count = r.readVarUint();
      final out = <int, String>{};
      for (var i = 0; i < count; i++) {
        final row = r.readVarUint();
        final text = r.readString();
        out[row] = text;
      }
      return out;
    } on Object {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    'v': formatVersion,
    'path': path,
    'size': size,
    'modified': modified,
    'scanned': scanned,
    'mark': base64Encode(mark),
    'starts': starts,
    'ends': ends,
    'kinds': kinds,
    'ids': ids,
    'parents': parents,
    'texts': {
      for (final MapEntry(:key, :value) in texts.entries) '$key': value,
    },
    'syncMarkers': syncMarkers,
    'toolUses': [
      for (final u in toolUses) [u.row, u.id, u.name],
    ],
    'toolResults': [
      for (final r in toolResults) [r.row, r.id, r.tokens],
    ],
  };

  static SessionIndex? fromJson(Map<Object?, Object?> json) {
    if (json['v'] != formatVersion) return null;
    if (json case {
      'path': final String path,
      'size': final int size,
      'modified': final int modified,
      'scanned': final int scanned,
      'mark': final String mark,
      'starts': final List<Object?> starts,
      'ends': final List<Object?> ends,
      'kinds': final List<Object?> kinds,
      'ids': final List<Object?> ids,
      'parents': final List<Object?> parents,
      'texts': final Map<Object?, Object?> texts,
      'syncMarkers': final Map<Object?, Object?> rawSyncMarkers,
    }) {
      final n = starts.length;
      if (ends.length != n ||
          kinds.length != n ||
          ids.length != n ||
          parents.length != n) {
        return null;
      }
      try {
        final syncMarkers = <String, int>{};
        for (final MapEntry(:key, :value) in rawSyncMarkers.entries) {
          final k = key! as String;
          final row = value! as int;
          if (row < 0 || row >= n) return null;
          syncMarkers[k] = row;
        }
        final toolUses = <IndexedToolUse>[];
        if (json['toolUses'] case final List<Object?> rawUses) {
          for (final item in rawUses) {
            if (item case [
              final int row,
              final String id,
              final String name,
            ]) {
              if (row < 0 || row >= n) return null;
              toolUses.add((row: row, id: id, name: name));
            }
          }
        }
        final toolResults = <IndexedToolResult>[];
        if (json['toolResults'] case final List<Object?> rawResults) {
          for (final item in rawResults) {
            if (item case [
              final int row,
              final String id,
              final int tokens,
            ]) {
              if (row < 0 || row >= n || tokens < 0) return null;
              toolResults.add((row: row, id: id, tokens: tokens));
            }
          }
        }
        return SessionIndex(
          path: path,
          size: size,
          modified: modified,
          scanned: scanned,
          mark: base64Decode(mark),
          starts: [for (final v in starts) v! as int],
          ends: [for (final v in ends) v! as int],
          kinds: [for (final v in kinds) v! as int],
          ids: [for (final v in ids) v as String?],
          parents: [for (final v in parents) v as String?],
          texts: {
            for (final MapEntry(:key, :value) in texts.entries)
              int.parse(key! as String): value! as String,
          },
          syncMarkers: syncMarkers,
          toolUses: toolUses,
          toolResults: toolResults,
        );
      } on Object {
        return null;
      }
    }
    return null;
  }

  /// Exact mirror of `lib/usage/usage_capture.dart`'s
  /// `estimateToolResultTokens` so `bao_remote` computes identical
  /// tool-result token counts without importing the Flutter app package.
  static int estimateToolResultTokens(Object? content) {
    switch (content) {
      case null:
        return 0;
      case final String text:
        return _estimateTokens(text);
      case final List<Object?> parts:
        var tokens = 0;
        for (final part in parts) {
          if (part case {'type': 'image' || 'document'}) {
            tokens += _mediaTokens;
          } else if (part case {'text': final String text}) {
            tokens += _estimateTokens(text);
          } else {
            tokens += _jsonTokens(part);
          }
        }
        return tokens;
      case final Object other:
        return _jsonTokens(other);
    }
  }

  static const int _mediaTokens = 1500;

  static int _estimateTokens(String text) {
    var ascii = 0;
    var other = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) < 0x80) {
        ascii++;
      } else {
        other++;
      }
    }
    return (ascii / 4 + other * 0.8).ceil();
  }

  static int _jsonTokens(Object? value) {
    var ascii = 0;
    var other = 0;
    void walk(Object? value) {
      switch (value) {
        case final String text:
          for (var i = 0; i < text.length; i++) {
            if (text.codeUnitAt(i) < 0x80) {
              ascii++;
            } else {
              other++;
            }
          }
          ascii += 2;
        case final Map<Object?, Object?> map:
          for (final MapEntry(:key, :value) in map.entries) {
            ascii += '$key'.length + 3;
            walk(value);
          }
        case final List<Object?> list:
          for (final item in list) {
            walk(item);
            ascii++;
          }
        case null:
          ascii += 4;
        default:
          ascii += '$value'.length;
      }
    }

    walk(value);
    return (ascii / 4 + other * 0.8).ceil();
  }

  /// Whether [entry] is kept on the conversation branch.
  static bool _isKept(Map<String, Object?> entry) => switch (entry['type']) {
    'user' || 'assistant' || 'system' => true,
    'attachment' => switch (entry['attachment']) {
      {'type': 'goal_status'} => true,
      final attachment => isJoinedMessage(attachment),
    },
    _ => false,
  };

  /// Whether [entry] begins a user turn (matches `ClaudeSessions`'s `_isPrompt`).
  static bool isPromptEntry(Map<String, Object?> entry) =>
      entry['type'] == 'user' &&
      entry['isSidechain'] != true &&
      entry['isMeta'] != true &&
      entry['isCompactSummary'] != true &&
      entry['uuid'] is String &&
      _promptText(entry) != null;

  /// Searchable plain text of a user or assistant line (excluding tool I/O,
  /// thinking blocks, meta/sidechain rows, and CLI wrappers).
  static String? extractSearchableText(Map<String, Object?> entry) {
    if (entry['isSidechain'] == true || entry['isMeta'] == true) return null;
    final type = entry['type'];
    if (type != 'user' && type != 'assistant') return null;
    final message = entry['message'];
    if (message is! Map<Object?, Object?>) return null;
    final content = message['content'];
    final parts = switch (content) {
      final String text => [text],
      final List<Object?> blocks => [
        for (final block in blocks)
          if (block is Map<Object?, Object?> &&
              block['type'] == 'text' &&
              block['text'] is String)
            block['text']! as String,
      ],
      _ => const <String>[],
    };
    if (parts.isEmpty) return null;
    final out = <String>[];
    for (final part in parts) {
      var trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      if (type == 'user') {
        if (_imageName.hasMatch(trimmed)) continue;
        if (_unwrapAgentMessage(trimmed) case final body?) {
          trimmed = body;
          if (trimmed.isEmpty) continue;
        } else if (_isCommandWrapper(trimmed) || _isCliNote(trimmed)) {
          continue;
        }
      }
      out.add(trimmed);
    }
    return out.isEmpty ? null : out.join('\n');
  }

  static String? _promptText(Map<String, Object?> entry) {
    final message = entry['message'];
    if (message is! Map) return null;
    final content = message['content'];
    final blocks = content is List<Object?> ? content : const <Object?>[];
    final text = switch (content) {
      final String text => text,
      _ => [
        for (final block in blocks)
          if (block is Map && block['type'] == 'text')
            if (block['text'] as String? ?? '' case final text
                when !_imageName.hasMatch(text) &&
                    !text.trimLeft().startsWith('<system-reminder>'))
              text,
      ].join('\n'),
    };
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      final images = blocks.any((b) => b is Map && b['type'] == 'image');
      final noted = blocks.any(
        (b) =>
            b is Map &&
            b['type'] == 'text' &&
            (b['text'] as String? ?? '').trimLeft().startsWith(
              '<system-reminder>',
            ),
      );
      return images || noted ? '' : null;
    }
    if (_botEvent.firstMatch(trimmed) case final event?) {
      return event[1]!.trim();
    }
    if (_unwrapAgentMessage(trimmed) case final body?) {
      return body;
    }
    if (_isCommandWrapper(trimmed)) {
      final name = _commandName.firstMatch(trimmed)?[1]?.trim();
      final args = _commandArgs.firstMatch(trimmed)?[1]?.trim();
      if (name == null || args == null || args.isEmpty) return null;
      return '${name.startsWith('/') ? name : '/$name'} $args';
    }
    if (_isCliNote(trimmed)) return null;
    if (trimmed.startsWith('[Request interrupted')) return null;
    return trimmed;
  }

  static String? _unwrapAgentMessage(String trimmed) {
    if (!trimmed.startsWith('<agent-message')) return null;
    if (_agentMessage.firstMatch(trimmed) case final match?) {
      final body = match[1]!.trim();
      final tail = match[2]?.trim() ?? '';
      if (tail.isEmpty) return body;
      return body.isEmpty ? tail : '$body\n$tail';
    }
    if (_agentMessageOpen.firstMatch(trimmed) case final match?) {
      return match[1]!.trim();
    }
    return null;
  }

  static bool _isCommandWrapper(String trimmed) =>
      trimmed.startsWith('<command-name>') ||
      trimmed.startsWith('<command-message>') ||
      trimmed.startsWith('<command-args>');

  static bool _isCliNote(String trimmed) =>
      trimmed.startsWith('<local-command-') ||
      trimmed.startsWith('<system-reminder>') ||
      trimmed.startsWith('<task-notification>') ||
      trimmed.startsWith('<bash-input>') ||
      trimmed.startsWith('<bash-stdout>') ||
      trimmed.startsWith('<bash-stderr>') ||
      trimmed.startsWith('<ide_opened_file>') ||
      trimmed.startsWith('<ide_selection>');

  static final _imageName = RegExp(r'^\s*\[Image #\d+\]\s*$');
  static final _botEvent = RegExp(r'^<bao-event>([\s\S]*?)(?:</bao-event>|$)');
  static final _agentMessage = RegExp(
    r'^<agent-message\b[^>]*>([\s\S]*)</agent-message>(?:\s*([\s\S]*))?$',
  );
  static final _agentMessageOpen = RegExp(r'^<agent-message\b[^>]*>([\s\S]*)$');
  static final _commandName = RegExp(
    r'<command-name>([\s\S]*?)</command-name>',
  );
  static final _commandArgs = RegExp(
    r'<command-args>([\s\S]*?)</command-args>',
  );
}

/// Manages split binary [SessionIndex] sidecar files on disk under
/// [cacheDir] (when provided) so paging reads only the lightweight binary
/// `.idx` while search lazily loads `.txt.gz`.
class SessionIndexStore {
  const SessionIndexStore({this.cacheDir});

  /// Directory where `.idx` and `.txt.gz` files are stored; null disables disk I/O.
  final String? cacheDir;

  String? _baseKey(String sessionPath) {
    final dir = cacheDir;
    if (dir == null || dir.isEmpty) return null;
    final key = sha256
        .convert(utf8.encode(sessionPath))
        .toString()
        .substring(0, 24);
    return p.join(dir, key);
  }

  /// Binary structural index path for session file [sessionPath].
  String? indexFilePath(String sessionPath) {
    final base = _baseKey(sessionPath);
    return base == null ? null : '$base.idx';
  }

  /// Search-only gzipped texts sidecar path for session file [sessionPath].
  String? textsFilePath(String sessionPath) {
    final base = _baseKey(sessionPath);
    return base == null ? null : '$base.txt.gz';
  }

  /// Loads a persisted index from disk if present and valid; null otherwise.
  ///
  /// When [includeTexts] is false (used by `ClaudeSessions.readPage`), only
  /// the compact uncompressed binary `.idx` file is read and `.txt.gz` is not
  /// touched.
  SessionIndex? loadDisk(String sessionPath, {bool includeTexts = true}) {
    final idxPath = indexFilePath(sessionPath);
    if (idxPath == null) return null;
    final file = File(idxPath);
    if (!file.existsSync()) return null;
    try {
      final index = SessionIndex.decodeBinary(file.readAsBytesSync());
      if (index == null || index.path != sessionPath) return null;
      if (!includeTexts) return index;
      if (!loadTextsInto(index)) return null;
      return index;
    } on Object {
      return null;
    }
  }

  /// Hydrates [index.texts] from its `.txt.gz` sidecar matching ([size],
  /// [modified], [scanned]). Existing entries in [index.texts] are preserved
  /// so newly-scanned tail rows override older ones. Returns `true` on match.
  bool loadTextsInto(
    SessionIndex index, {
    int? size,
    int? modified,
    int? scanned,
  }) {
    final txtPath = textsFilePath(index.path);
    if (txtPath == null) return false;
    final file = File(txtPath);
    if (!file.existsSync()) return false;
    try {
      final raw = Uint8List.fromList(gzip.decode(file.readAsBytesSync()));
      final loaded = SessionIndex.decodeTextsBinary(
        raw,
        size: size ?? index.size,
        modified: modified ?? index.modified,
        scanned: scanned ?? index.scanned,
      );
      if (loaded == null) return false;
      for (final MapEntry(:key, :value) in loaded.entries) {
        index.texts.putIfAbsent(key, () => value);
      }
      index.textsLoaded = true;
      return true;
    } on Object {
      return false;
    }
  }

  /// Atomically writes [index]'s binary `.idx` sidecar, and its `.txt.gz`
  /// sidecar when [saveTexts] is true and [index.textsLoaded] holds.
  void saveDisk(SessionIndex index, {bool saveTexts = true}) {
    final base = _baseKey(index.path);
    if (base == null) return;
    final idxPath = '$base.idx';
    try {
      final target = File(idxPath);
      target.parent.createSync(recursive: true);
      final encoded = index.encodeBinary();
      final temp = File('$idxPath.$pid.tmp')
        ..writeAsBytesSync(encoded, flush: true);
      temp.renameSync(idxPath);
      if (saveTexts && index.textsLoaded) {
        final txtPath = '$base.txt.gz';
        final txtEncoded = gzip.encode(index.encodeTextsBinary());
        final txtTemp = File('$txtPath.$pid.tmp')
          ..writeAsBytesSync(txtEncoded, flush: true);
        txtTemp.renameSync(txtPath);
      }
      // Clean up legacy v2 `.idx.gz` sidecar once superseded.
      final legacy = File('$base.idx.gz');
      if (legacy.existsSync()) {
        try {
          legacy.deleteSync();
        } on Object {
          // Best-effort cleanup.
        }
      }
    } on Object {
      // Cache write failure must never break history reading or search.
    }
  }

  /// Opens [sessionPath] using [inMemory] if provided, else disk cache,
  /// updates it incrementally if the file changed, and persists if updated.
  ///
  /// When [includeTexts] is false, unchanged sessions skip `.txt.gz` entirely,
  /// and the returned [SessionIndex] does not retain [SessionIndex.texts] in
  /// memory (keeping Isolate transfers tiny) while still keeping `.txt.gz`
  /// complete on disk whenever the file grows or is first indexed.
  SessionIndex openSync(
    String sessionPath, {
    SessionIndex? inMemory,
    int? fileSize,
    int? fileModified,
    bool includeTexts = true,
  }) {
    final file = File(sessionPath);
    SessionIndex? seed = inMemory;
    if (includeTexts) {
      if (seed != null && !seed.textsLoaded) {
        if (!loadTextsInto(seed)) {
          seed = null;
        }
      }
      seed ??= loadDisk(sessionPath, includeTexts: true);
      final (updated, changed) = SessionIndex.readOn(
        file,
        seed,
        fileSize: fileSize,
        fileModified: fileModified,
      );
      if (changed || (seed == null && cacheDir != null)) {
        saveDisk(updated, saveTexts: true);
      }
      return updated;
    }

    // Fast paging path: avoid reading `.txt.gz` unless an incremental append
    // must merge prior texts before re-persisting `.txt.gz`.
    seed ??= loadDisk(sessionPath, includeTexts: false);
    final prevSize = seed?.size;
    final prevModified = seed?.modified;
    final prevScanned = seed?.scanned;
    final (updated, changed) = SessionIndex.readOn(
      file,
      seed,
      fileSize: fileSize,
      fileModified: fileModified,
    );
    var result = updated;
    if (changed || (seed == null && cacheDir != null)) {
      if (!result.textsLoaded && cacheDir != null) {
        final merged =
            prevSize != null &&
            prevModified != null &&
            prevScanned != null &&
            loadTextsInto(
              result,
              size: prevSize,
              modified: prevModified,
              scanned: prevScanned,
            );
        if (!merged) {
          // `.txt.gz` missing or out of sync; rebuild once so disk stays whole.
          final (rebuilt, _) = SessionIndex.readOn(
            file,
            null,
            fileSize: fileSize,
            fileModified: fileModified,
          );
          result = rebuilt;
        }
      }
      saveDisk(result, saveTexts: true);
    }
    return result.texts.isEmpty && !result.textsLoaded
        ? result
        : result.withoutTexts();
  }
}

class _BinWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);
  final ByteData _scratch = ByteData(8);

  void writeByte(int value) => _out.addByte(value);

  void writeInt64(int value) {
    _scratch.setInt64(0, value, Endian.big);
    _out.add(_scratch.buffer.asUint8List(0, 8));
  }

  void writeVarUint(int value) {
    var v = value;
    while (v >= 0x80) {
      _out.addByte((v & 0x7F) | 0x80);
      v >>>= 7;
    }
    _out.addByte(v);
  }

  void writeVarInt(int value) {
    // ZigZag encoding so small negative deltas stay 1-2 bytes.
    final encoded = (value << 1) ^ (value >> 63);
    writeVarUint(encoded);
  }

  void writeBytes(Uint8List bytes) {
    writeVarUint(bytes.length);
    if (bytes.isNotEmpty) _out.add(bytes);
  }

  void writeString(String value) {
    final encoded = utf8.encode(value);
    writeVarUint(encoded.length);
    if (encoded.isNotEmpty) _out.add(encoded);
  }

  void writeNullableString(String? value) {
    if (value == null) {
      writeVarUint(0);
      return;
    }
    final encoded = utf8.encode(value);
    writeVarUint(encoded.length + 1);
    if (encoded.isNotEmpty) _out.add(encoded);
  }

  Uint8List takeBytes() => _out.takeBytes();
}

class _BinReader {
  _BinReader(this._bytes, [this._offset = 0])
    : _view = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _view;
  int _offset;

  int readByte() {
    if (_offset >= _bytes.length) throw const FormatException('EOF');
    return _bytes[_offset++];
  }

  int readInt64() {
    if (_offset + 8 > _bytes.length) throw const FormatException('EOF');
    final value = _view.getInt64(_offset, Endian.big);
    _offset += 8;
    return value;
  }

  int readVarUint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_offset >= _bytes.length || shift >= 64) {
        throw const FormatException('Bad varint');
      }
      final b = _bytes[_offset++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
    }
  }

  int readVarInt() {
    final encoded = readVarUint();
    return (encoded >>> 1) ^ -(encoded & 1);
  }

  Uint8List readRaw(int length) {
    if (length < 0 || _offset + length > _bytes.length) {
      throw const FormatException('EOF');
    }
    final slice = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return slice;
  }

  Uint8List readBytes() {
    final length = readVarUint();
    if (length == 0) return Uint8List(0);
    return Uint8List.fromList(readRaw(length));
  }

  String readString() {
    final length = readVarUint();
    if (length == 0) return '';
    return utf8.decode(readRaw(length));
  }

  String? readNullableString() {
    final lenPlusOne = readVarUint();
    if (lenPlusOne == 0) return null;
    final length = lenPlusOne - 1;
    if (length == 0) return '';
    return utf8.decode(readRaw(length));
  }
}
