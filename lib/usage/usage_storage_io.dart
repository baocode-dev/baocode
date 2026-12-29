import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'usage_ledger.dart';
import 'usage_record.dart';
import 'usage_trace.dart';

/// The calls in [directory]: `<yyyy-MM-dd>.jsonl` a day, `index.json`, and
/// per-session sharded caches under `sessions/<hash>.{meta,jsonl,cost}`.
///
/// Appended to under the file's lock, as the turns' records are (see
/// TurnStatsFiles): another of the app's processes writing at once loses
/// no line. Read off the UI isolate.
class UsageFiles implements UsageStorage, SessionUsageStorage {
  UsageFiles(
    this.directory, {
    @visibleForTesting int maxPendingTraces = defaultMaxPendingTraces,
    @visibleForTesting this.traceWriter,
  }) : maxPendingTraces = maxPendingTraces < 1 ? 1 : maxPendingTraces;

  /// Maximum number of trace payloads queued waiting for the serial writer.
  /// When exceeded, the oldest pending entry is dropped to bound memory.
  static const int defaultMaxPendingTraces = 8;

  /// Chunk size fed to gzip during streaming trace compression (64 KiB) to
  /// avoid multi-MB contiguous C++ heap allocations inside zlib.
  static const int traceGzipChunkBytes = 64 * 1024;

  final String directory;

  @visibleForTesting
  final int maxPendingTraces;

  @visibleForTesting
  final Future<void> Function(String path, Map<String, Object?> trace)?
  traceWriter;
  final Queue<
    ({String day, String id, String path, Map<String, Object?> trace})
  >
  _pendingTraces = Queue();
  Future<void>? _traceDrain;
  int _droppedTraceCount = 0;

  @visibleForTesting
  int get pendingTraceCount => _pendingTraces.length;

  @visibleForTesting
  int get droppedTraceCount => _droppedTraceCount;

  static final _dayFile = RegExp(r'^(\d{4}-\d{2}-\d{2})\.jsonl$');

  File _file(String day) => File(p.join(directory, '$day.jsonl'));
  File get _index => File(p.join(directory, 'index.json'));
  Directory get _sessionsDir => Directory(p.join(directory, 'sessions'));

  static String _shardKey(String session) =>
      sha256.convert(utf8.encode(session)).toString().substring(0, 24);

  @visibleForTesting
  String sessionMetaPath(String session) =>
      p.join(_sessionsDir.path, '${_shardKey(session)}.meta');

  @visibleForTesting
  String sessionShardPath(String session) =>
      p.join(_sessionsDir.path, '${_shardKey(session)}.jsonl');

  @visibleForTesting
  String sessionCostPath(String session) =>
      p.join(_sessionsDir.path, '${_shardKey(session)}.cost');

  @override
  void append(String day, List<String> lines) {
    appendDayMeasured(day, lines);
  }

  @override
  ({int before, int after})? appendDayMeasured(String day, List<String> lines) {
    if (lines.isEmpty) return null;
    final file = _file(day);
    try {
      file.parent.createSync(recursive: true);
      final open = file.openSync(mode: FileMode.append);
      try {
        open.lockSync(FileLock.blockingExclusive);
        final before = open.lengthSync();
        open
          ..setPositionSync(before)
          ..writeStringSync('${lines.join('\n')}\n')
          ..flushSync();
        final after = open.lengthSync();
        return (before: before, after: after);
      } finally {
        open.closeSync();
      }
    } on FileSystemException catch (error) {
      debugPrint('Usage not kept: $error');
      return null;
    }
  }

  @override
  Future<List<UsageCall>> read(List<String> days) {
    final paths = [for (final day in days) _file(day).path];
    return Isolate.run(() => _readAll(paths));
  }

  static List<UsageCall> _readAll(List<String> paths) {
    final calls = <UsageCall>[];
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      try {
        calls.addAll(
          decodeUsageLines(
            const LineSplitter().convert(
              utf8.decode(file.readAsBytesSync(), allowMalformed: true),
            ),
          ),
        );
      } on FileSystemException {
        continue;
      }
    }
    return calls;
  }

  // --- Per-session shards ---------------------------------------------------

  /// Serializes intra-process off-isolate flushes, shard reads/syncs,
  /// invalidations, rewrites, and deletes per canonical directory because
  /// POSIX `fcntl` file locks are per-process and do not exclude sibling
  /// isolates (and concurrent rename/replace can trigger sharing violations
  /// on Windows).
  static final Map<String, Future<void>> _dirQueues = {};

  Future<T> _serialized<T>(Future<T> Function() work) {
    final key = p.canonicalize(directory);
    final previous = _dirQueues[key];
    final result = (previous ?? Future<void>.value()).then((_) => work());
    final marker = result.then<void>((_) {}, onError: (Object _) {});
    _dirQueues[key] = marker;
    unawaited(
      marker.whenComplete(() {
        if (identical(_dirQueues[key], marker)) _dirQueues.remove(key);
      }),
    );
    return result;
  }

  static Future<List<UsageCall>> _runSyncAndReadSession(
    String dir,
    String session,
    List<String> days, {
    required bool costOnly,
  }) => Isolate.run(
    () => _syncAndReadSession(dir, session, days, costOnly: costOnly),
  );

  @override
  Future<List<UsageCall>> readSession(
    String session,
    List<String> days, {
    required String today,
  }) {
    final dir = directory;
    final sorted = List<String>.of(days);
    return _serialized(
      () => _runSyncAndReadSession(dir, session, sorted, costOnly: false),
    );
  }

  @override
  Future<List<UsageCall>> readSessionCosts(
    String session,
    List<String> days, {
    required String today,
  }) {
    final dir = directory;
    final sorted = List<String>.of(days);
    return _serialized(
      () => _runSyncAndReadSession(dir, session, sorted, costOnly: true),
    );
  }

  @override
  void appendSession(
    String session, {
    required String day,
    required List<String> lines,
    required List<UsageCall> calls,
    required int dayOffsetBefore,
    required int dayOffsetAfter,
  }) {
    if (lines.isEmpty && calls.isEmpty) return;
    final base = p.join(_sessionsDir.path, _shardKey(session));
    final metaFile = File('$base.meta');
    if (!metaFile.existsSync()) {
      // Never create an incomplete partial shard here; the first readSession /
      // readSessionCosts materializes a complete shard from the day files.
      return;
    }
    final meta = _readMeta(metaFile, expectedSession: session);
    if (meta == null) return;
    final shardFile = File('$base.jsonl');
    final costFile = File('$base.cost');
    if (!shardFile.existsSync() || !costFile.existsSync()) return;

    final knownOffset = meta.daySizes[day];
    final canAppendDirectly =
        knownOffset == dayOffsetBefore ||
        (knownOffset == null && dayOffsetBefore == 0);
    if (!canAppendDirectly) {
      // Another session or process grew [day].jsonl between flushes (or this
      // is a new non-empty day). Keep [meta] untouched so the next cold read
      // tail-scans only the new delta bytes with zero duplicates or losses.
      return;
    }
    try {
      if (lines.isNotEmpty) {
        _appendTextLocked(shardFile, '${lines.join('\n')}\n');
      }
      if (calls.isNotEmpty) {
        _appendBytesLocked(
          costFile,
          _encodeCostChunk(calls, ownerSession: session),
        );
      }
      final nextDays = {...meta.days, day}.toList()..sort();
      final nextSizes = {...meta.daySizes, day: dayOffsetAfter};
      _writeMetaAtomic(
        metaFile,
        _ShardMeta(session: session, days: nextDays, daySizes: nextSizes),
      );
    } on FileSystemException {
      // Day file already has the authoritative copy; invalidate meta so the
      // next read cleanly rebuilds the shard.
      _deleteQuietSync(metaFile);
    }
  }

  @override
  Future<void> invalidateSessions({String? session, Set<String>? days}) =>
      _serialized(() => _invalidateSessionsImpl(session: session, days: days));

  Future<void> _invalidateSessionsImpl({
    String? session,
    Set<String>? days,
  }) async {
    final folder = _sessionsDir;
    if (!await folder.exists()) return;
    if (session != null) {
      final base = p.join(folder.path, _shardKey(session));
      await _deleteShardFiles(base);
      return;
    }
    if (days == null) {
      try {
        await folder.delete(recursive: true);
      } on FileSystemException {
        // Best-effort cleanup.
      }
      return;
    }
    if (days.isEmpty) return;
    try {
      await for (final entry in folder.list()) {
        if (entry is! File || !entry.path.endsWith('.meta')) continue;
        final meta = _readMeta(entry);
        final overlaps =
            meta == null || meta.days.any((day) => days.contains(day));
        if (overlaps) {
          final base = entry.path.substring(0, entry.path.length - 5);
          await _deleteShardFiles(base);
        }
      }
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  static Future<void> _deleteShardFiles(String base) async {
    for (final ext in const ['.meta', '.jsonl', '.cost']) {
      final file = File('$base$ext');
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // Gone already.
      }
    }
  }

  @override
  Future<List<String>> days() async => (await sizes()).keys.toList()..sort();

  @override
  Future<Map<String, int>> sizes() async {
    final folder = Directory(directory);
    final sizes = <String, int>{};
    try {
      if (!await folder.exists()) return sizes;
      await for (final entry in folder.list()) {
        if (entry is! File) continue;
        final match = _dayFile.firstMatch(p.basename(entry.path));
        if (match == null) continue;
        sizes[match.group(1)!] = await entry.length();
      }
    } on FileSystemException {
      // What was read.
    }
    return sizes;
  }

  @override
  Future<void> delete(String day) => _serialized(() => _deleteImpl(day));

  Future<void> _deleteImpl(String day) async {
    try {
      await _file(day).delete();
    } on FileSystemException {
      // Gone already.
    }
  }

  @override
  Future<int> rewrite(String day, bool Function(UsageCall call) drop) =>
      _serialized(() => _rewriteImpl(day, drop));

  Future<int> _rewriteImpl(
    String day,
    bool Function(UsageCall call) drop,
  ) async {
    final file = _file(day);
    if (!await file.exists()) return 0;
    final open = await file.open(mode: FileMode.append);
    try {
      await open.lock(FileLock.blockingExclusive);
      await open.setPosition(0);
      final bytes = await open.read(await open.length());
      final kept = StringBuffer();
      var dropped = 0, calls = 0;
      for (final line in const LineSplitter().convert(
        utf8.decode(bytes, allowMalformed: true),
      )) {
        final call = UsageCall.decode(line);
        if (call != null && drop(call)) {
          dropped++;
        } else if (line.isNotEmpty) {
          kept.writeln(line);
          if (call != null) calls++;
        }
      }
      if (dropped == 0) return 0;
      await open.truncate(0);
      await open.setPosition(0);
      // The shapes alone are nothing to keep.
      if (calls > 0) await open.writeString(kept.toString());
      await open.flush();
      return dropped;
    } finally {
      await open.close();
      if (await file.exists() && await file.length() == 0) {
        await file.delete().catchError((Object _) => file);
      }
    }
  }

  // --- Traces -------------------------------------------------------------

  Directory get _traces => Directory(p.join(directory, 'traces'));

  File _trace(String day, String id) =>
      File(p.join(_traces.path, day, '$id.json.gz'));

  static final _traceFile = RegExp(r'^([0-9a-z]+)\.json\.gz$');

  @override
  void writeTrace(String day, String id, Map<String, Object?> trace) {
    final path = _trace(day, id).path;
    if (_pendingTraces.length >= maxPendingTraces) {
      final dropped = _pendingTraces.removeFirst();
      _droppedTraceCount++;
      debugPrint(
        'Trace queue full ($maxPendingTraces), dropping oldest trace '
        '${dropped.day}/${dropped.id}',
      );
    }
    _pendingTraces.addLast((day: day, id: id, path: path, trace: trace));
    _ensureTraceDrain();
  }

  /// Waits for all queued and in-flight trace writes to finish.
  Future<void> flushTraces() async {
    while (true) {
      final pending = _traceDrain;
      if (pending == null) return;
      await pending;
    }
  }

  void _ensureTraceDrain() {
    if (_traceDrain != null) return;
    final future = _drainTraceQueue();
    _traceDrain = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_traceDrain, future)) _traceDrain = null;
        if (_pendingTraces.isNotEmpty) _ensureTraceDrain();
      }),
    );
  }

  Future<void> _drainTraceQueue() async {
    while (_pendingTraces.isNotEmpty) {
      final job = _pendingTraces.removeFirst();
      try {
        await _writeTraceJob(job.path, job.trace);
      } on Object catch (error) {
        debugPrint('Trace not kept: $error');
      }
    }
  }

  Future<void> _writeTraceJob(String path, Map<String, Object?> trace) {
    final writer = traceWriter;
    if (writer != null) return writer(path, trace);
    return Isolate.run(() => writeTraceGzippedSync(path, trace));
  }

  /// Streams [trace] as JSON -> UTF-8 ([chunkBytes] slices) -> gzip directly
  /// into a sibling `.tmp` file and atomically renames it into [path].
  /// Closes the file descriptor and cleans up `.tmp` on any failure.
  @visibleForTesting
  static void writeTraceGzippedSync(
    String path,
    Map<String, Object?> trace, {
    int chunkBytes = traceGzipChunkBytes,
  }) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    final temp = _uniqueTempFile(file);
    RandomAccessFile? open;
    try {
      open = temp.openSync(mode: FileMode.writeOnly);
      final fileSink = _RandomAccessByteSink(open);
      final gzipSink = gzip.encoder.startChunkedConversion(fileSink);
      final jsonSink = JsonUtf8Encoder(
        null,
        null,
        chunkBytes,
      ).startChunkedConversion(gzipSink);
      try {
        jsonSink.add(trace);
      } finally {
        jsonSink.close();
      }
      open.flushSync();
      open.closeSync();
      open = null;
      temp.renameSync(file.path);
    } on Object {
      try {
        open?.closeSync();
      } on Object {
        // Best-effort close before deleting the temporary file.
      }
      _deleteQuietSync(temp);
      rethrow;
    }
  }

  @override
  Future<UsageTrace?> readTrace(String day, String id) {
    final path = _trace(day, id).path;
    return Isolate.run(() async {
      final file = File(path);
      if (!file.existsSync()) return null;
      try {
        final decoded = await file
            .openRead()
            .transform(gzip.decoder)
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        return UsageTrace.fromJson(jsonDecode(decoded));
      } on Object {
        return null;
      }
    });
  }

  @override
  Future<Map<String, ({int bytes, int count})>> traceSizes() async {
    final sizes = <String, ({int bytes, int count})>{};
    try {
      if (!await _traces.exists()) return sizes;
      await for (final folder in _traces.list()) {
        if (folder is! Directory) continue;
        final day = p.basename(folder.path);
        if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) continue;
        var bytes = 0, count = 0;
        await for (final entry in folder.list()) {
          if (entry is! File || !_traceFile.hasMatch(p.basename(entry.path))) {
            continue;
          }
          bytes += await entry.length();
          count++;
        }
        sizes[day] = (bytes: bytes, count: count);
      }
    } on FileSystemException {
      // What was read.
    }
    return sizes;
  }

  @override
  Future<void> deleteTraces(String day, [Set<String>? ids]) async {
    try {
      if (ids == null) {
        final folder = Directory(p.join(_traces.path, day));
        if (await folder.exists()) await folder.delete(recursive: true);
        return;
      }
      for (final id in ids) {
        final file = _trace(day, id);
        if (await file.exists()) await file.delete();
      }
    } on FileSystemException {
      // Gone already.
    }
  }

  @override
  Future<Map<String, Object?>?> readIndex() async {
    try {
      final json = jsonDecode(await _index.readAsString());
      return json is Map<String, Object?> ? json : null;
    } on Object {
      return null;
    }
  }

  @override
  Map<String, Object?>? readIndexSync() {
    if (!_index.existsSync()) return null;
    try {
      final json = jsonDecode(_index.readAsStringSync());
      return json is Map<String, Object?> ? json : null;
    } on Object {
      return null;
    }
  }

  @override
  Future<UsageFlushResult> flushBatch(UsageFlushBatch batch) {
    if (batch.isEmpty) {
      return Future.value((failedDays: const <String>{}, indexFailed: false));
    }
    final dir = directory;
    return _serialized(() => _runFlushBatch(dir, batch));
  }

  static Future<UsageFlushResult> _runFlushBatch(
    String dir,
    UsageFlushBatch batch,
  ) => Isolate.run(() => _flushBatchSync(dir, batch));

  @override
  void writeIndex(Map<String, Object?> index) {
    _writeIndexChecked(index);
  }

  bool _writeIndexChecked(Map<String, Object?> index) {
    try {
      _index.parent.createSync(recursive: true);
      final temp = _uniqueTempFile(_index);
      try {
        temp.writeAsStringSync(jsonEncode(index), flush: true);
        temp.renameSync(_index.path);
        return true;
      } on FileSystemException {
        _deleteQuietSync(temp);
        rethrow;
      }
    } on FileSystemException catch (error) {
      debugPrint('Usage index not kept: $error');
      return false;
    }
  }
}

UsageFlushResult _flushBatchSync(String directory, UsageFlushBatch batch) {
  final files = UsageFiles(directory);
  final failedDays = <String>{};
  for (final MapEntry(:key, :value) in batch.unwritten.entries) {
    final span = files.appendDayMeasured(key, value);
    if (span == null) {
      if (value.isNotEmpty) failedDays.add(key);
      continue;
    }
    final sessionBuckets = batch.bySession[key];
    if (sessionBuckets != null) {
      for (final MapEntry(key: session, value: bucket)
          in sessionBuckets.entries) {
        files.appendSession(
          session,
          day: key,
          lines: bucket.lines,
          calls: bucket.calls,
          dayOffsetBefore: span.before,
          dayOffsetAfter: span.after,
        );
      }
    }
  }
  var indexFailed = false;
  if (batch.index case final index?) {
    indexFailed = !files._writeIndexChecked(index);
  }
  return (failedDays: failedDays, indexFailed: indexFailed);
}

UsageStorage usageStorageIn(String directory) => UsageFiles(directory);

// --- Per-session shard worker logic -----------------------------------------

class _ShardMeta {
  const _ShardMeta({
    required this.session,
    required this.days,
    required this.daySizes,
  });

  static const int version = 1;

  final String session;
  final List<String> days;
  final Map<String, int> daySizes;

  Map<String, Object?> toJson() => {
    'v': version,
    'sid': session,
    'days': days,
    'daySizes': daySizes,
  };
}

_ShardMeta? _readMeta(File file, {String? expectedSession}) {
  if (!file.existsSync()) return null;
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<Object?, Object?>) return null;
    if (decoded['v'] != _ShardMeta.version) return null;
    final sid = decoded['sid'];
    if (sid is! String || sid.isEmpty) return null;
    if (expectedSession != null && sid != expectedSession) return null;
    final rawDays = decoded['days'];
    final rawSizes = decoded['daySizes'];
    if (rawDays is! List || rawSizes is! Map) return null;
    final days = [
      for (final d in rawDays)
        if (d is String) d,
    ];
    final sizes = <String, int>{};
    for (final MapEntry(:key, :value) in rawSizes.entries) {
      if (key is String && value is int && value >= 0) {
        sizes[key] = value;
      }
    }
    return _ShardMeta(session: sid, days: days, daySizes: sizes);
  } on Object {
    return null;
  }
}

int _tempSeq = 0;

File _uniqueTempFile(File file) =>
    File('${file.path}.$pid.${Isolate.current.hashCode}.${_tempSeq++}.tmp');

void _writeMetaAtomic(File file, _ShardMeta meta) {
  file.parent.createSync(recursive: true);
  final temp = _uniqueTempFile(file);
  try {
    temp.writeAsStringSync(jsonEncode(meta.toJson()), flush: true);
    temp.renameSync(file.path);
  } on FileSystemException {
    _deleteQuietSync(temp);
    rethrow;
  }
}

void _writeTextAtomic(File file, String text) {
  file.parent.createSync(recursive: true);
  final temp = _uniqueTempFile(file);
  try {
    temp.writeAsStringSync(text, flush: true);
    temp.renameSync(file.path);
  } on FileSystemException {
    _deleteQuietSync(temp);
    rethrow;
  }
}

void _writeBytesAtomic(File file, Uint8List bytes) {
  file.parent.createSync(recursive: true);
  final temp = _uniqueTempFile(file);
  try {
    temp.writeAsBytesSync(bytes, flush: true);
    temp.renameSync(file.path);
  } on FileSystemException {
    _deleteQuietSync(temp);
    rethrow;
  }
}

void _appendTextLocked(File file, String text) {
  file.parent.createSync(recursive: true);
  final open = file.openSync(mode: FileMode.append);
  try {
    open.lockSync(FileLock.blockingExclusive);
    open
      ..setPositionSync(open.lengthSync())
      ..writeStringSync(text)
      ..flushSync();
  } finally {
    open.closeSync();
  }
}

void _appendBytesLocked(File file, Uint8List bytes) {
  if (bytes.isEmpty) return;
  file.parent.createSync(recursive: true);
  final open = file.openSync(mode: FileMode.append);
  try {
    open.lockSync(FileLock.blockingExclusive);
    open
      ..setPositionSync(open.lengthSync())
      ..writeFromSync(bytes)
      ..flushSync();
  } finally {
    open.closeSync();
  }
}

void _deleteQuietSync(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException {
    // Ignore.
  }
}

List<UsageCall> _syncAndReadSession(
  String directory,
  String session,
  List<String> days, {
  required bool costOnly,
}) {
  final sortedDays = days.toSet().toList()..sort();
  if (sortedDays.isEmpty) return const [];

  final base = p.join(directory, 'sessions', UsageFiles._shardKey(session));
  final metaFile = File('$base.meta');
  final shardFile = File('$base.jsonl');
  final costFile = File('$base.cost');
  final sidNeedle = '"sid":${jsonEncode(session)}';
  final psidNeedle = '"psid":${jsonEncode(session)}';

  final meta = _readMeta(metaFile, expectedSession: session);
  var needsRebuild =
      meta == null || !shardFile.existsSync() || !costFile.existsSync();

  final grownDays = <({String day, int from, int to})>[];
  if (!needsRebuild) {
    final daySet = sortedDays.toSet();
    if (meta.days.any((d) => !daySet.contains(d))) {
      needsRebuild = true;
    } else {
      for (final day in sortedDays) {
        final known = meta.daySizes[day];
        if (known == null) {
          needsRebuild = true;
          break;
        }
        final dayFile = File(p.join(directory, '$day.jsonl'));
        final diskLen = dayFile.existsSync() ? dayFile.lengthSync() : 0;
        if (diskLen < known) {
          needsRebuild = true;
          break;
        }
        if (diskLen > known) {
          grownDays.add((day: day, from: known, to: diskLen));
        }
      }
    }
  }

  if (!needsRebuild && meta != null && grownDays.isNotEmpty) {
    final appendedLines = <String>[];
    final appendedCalls = <UsageCall>[];
    final missingShapes = <String>{};
    final nextSizes = {...meta.daySizes};

    for (final (:day, :from, :to) in grownDays) {
      final dayFile = File(p.join(directory, '$day.jsonl'));
      final tailBytes = _readByteRange(dayFile, from, to);
      if (tailBytes == null) {
        needsRebuild = true;
        break;
      }
      final tailText = utf8.decode(tailBytes, allowMalformed: true);
      final tailShapesRaw = <String, String>{};
      final tailShapes = <String, UsageShape>{};
      final emittedTailShapes = <String>{};

      for (final line in const LineSplitter().convert(tailText)) {
        if (line.isEmpty) continue;
        if (_looksLikeShapeLine(line)) {
          final parsed = _tryDecodeMap(line);
          if (parsed case {'sh': final String id} when parsed['t'] == null) {
            tailShapesRaw[id] = line;
            tailShapes[id] = UsageShape.fromJson(parsed);
          }
          continue;
        }
        if (!line.contains(sidNeedle) && !line.contains(psidNeedle)) continue;
        final parsed = _tryDecodeMap(line);
        if (parsed == null ||
            (parsed['sid'] != session && parsed['psid'] != session)) {
          continue;
        }
        final shapeId = switch (parsed['cx']) {
          {'sh': final String id} => id,
          _ => null,
        };
        if (shapeId != null) {
          if (tailShapesRaw[shapeId] case final raw?) {
            if (emittedTailShapes.add(shapeId)) appendedLines.add(raw);
          } else {
            missingShapes.add(shapeId);
          }
        }
        final call = UsageCall.fromJson(parsed, shapes: tailShapes);
        if (call != null) {
          appendedLines.add(line);
          appendedCalls.add(call);
        }
      }
      nextSizes[day] = to;
    }

    // If a newly appended call references a shape defined earlier in that day
    // (before `from`), verify our shard already holds that shape; otherwise
    // rebuild cleanly so `readSession()` never loses context shape details.
    if (!needsRebuild && missingShapes.isNotEmpty) {
      final existingShard = _readTextQuiet(shardFile);
      for (final id in missingShapes) {
        if (!existingShard.contains('"sh":${jsonEncode(id)},')) {
          needsRebuild = true;
          break;
        }
      }
    }

    if (!needsRebuild) {
      try {
        if (appendedLines.isNotEmpty) {
          _appendTextLocked(shardFile, '${appendedLines.join('\n')}\n');
        }
        if (appendedCalls.isNotEmpty) {
          _appendBytesLocked(
            costFile,
            _encodeCostChunk(appendedCalls, ownerSession: session),
          );
        }
        _writeMetaAtomic(
          metaFile,
          _ShardMeta(session: session, days: sortedDays, daySizes: nextSizes),
        );
      } on FileSystemException {
        needsRebuild = true;
      }
    }
  }

  if (!needsRebuild) {
    final loaded = costOnly
        ? _readCostFile(costFile, session)
        : _readShardJsonl(shardFile, session);
    if (loaded != null) return _ensureSorted(loaded);
    // Corrupt shard file: fall through to clean rebuild.
  }

  // Full backfill / rebuild from the session's indexed day files only.
  final shardLines = StringBuffer();
  final calls = <UsageCall>[];
  final daySizes = <String, int>{};

  for (final day in sortedDays) {
    final dayFile = File(p.join(directory, '$day.jsonl'));
    if (!dayFile.existsSync()) {
      daySizes[day] = 0;
      continue;
    }
    final Uint8List rawBytes;
    try {
      rawBytes = dayFile.readAsBytesSync();
    } on FileSystemException {
      daySizes[day] = 0;
      continue;
    }
    daySizes[day] = rawBytes.length;
    final text = utf8.decode(rawBytes, allowMalformed: true);
    final rawShapes = <String, String>{};
    final parsedShapes = <String, UsageShape>{};
    final emittedShapes = <String>{};

    for (final line in const LineSplitter().convert(text)) {
      if (line.isEmpty) continue;
      if (_looksLikeShapeLine(line)) {
        final decoded = _tryDecodeMap(line);
        if (decoded case {'sh': final String id} when decoded['t'] == null) {
          rawShapes[id] = line;
        }
        continue;
      }
      if (!line.contains(sidNeedle) && !line.contains(psidNeedle)) continue;
      final decoded = _tryDecodeMap(line);
      if (decoded == null ||
          (decoded['sid'] != session && decoded['psid'] != session)) {
        continue;
      }
      if (decoded['cx'] case {'sh': final String id}) {
        if (rawShapes[id] case final rawShape?) {
          if (emittedShapes.add(id)) {
            shardLines.writeln(rawShape);
          }
          parsedShapes.putIfAbsent(id, () {
            final shapeMap = _tryDecodeMap(rawShape);
            return shapeMap == null
                ? UsageShape()
                : UsageShape.fromJson(shapeMap);
          });
        }
      }
      final call = UsageCall.fromJson(decoded, shapes: parsedShapes);
      if (call != null) {
        shardLines.writeln(line);
        calls.add(call);
      }
    }
  }

  final sortedCalls = _ensureSorted(calls);
  try {
    _writeTextAtomic(shardFile, shardLines.toString());
    _writeBytesAtomic(
      costFile,
      _encodeCostChunk(sortedCalls, ownerSession: session),
    );
    _writeMetaAtomic(
      metaFile,
      _ShardMeta(session: session, days: sortedDays, daySizes: daySizes),
    );
  } on FileSystemException {
    // Shard persistence failure must never block usage queries.
  }
  return sortedCalls;
}

bool _looksLikeShapeLine(String line) =>
    line.startsWith('{"sh":') ||
    (line.contains('"sh":') && !line.contains('"t":'));

Map<Object?, Object?>? _tryDecodeMap(String line) {
  try {
    final decoded = jsonDecode(line);
    return decoded is Map<Object?, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}

Uint8List? _readByteRange(File file, int from, int to) {
  if (!file.existsSync() || to < from) return null;
  if (to == from) return Uint8List(0);
  try {
    final raf = file.openSync();
    try {
      if (raf.lengthSync() < to) return null;
      raf.setPositionSync(from);
      final data = raf.readSync(to - from);
      return data.length == to - from ? data : null;
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

String _readTextQuiet(File file) {
  try {
    return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
  } on FileSystemException {
    return '';
  }
}

List<UsageCall>? _readShardJsonl(File file, String session) {
  try {
    final text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    final calls = decodeUsageLines(const LineSplitter().convert(text));
    return [
      for (final call in calls)
        if (call.session == session || call.parentSessionId == session) call,
    ];
  } on Object {
    return null;
  }
}

List<UsageCall> _ensureSorted(List<UsageCall> calls) {
  for (var i = 1; i < calls.length; i++) {
    if (calls[i].at.isBefore(calls[i - 1].at)) {
      return List<UsageCall>.of(calls)..sort((a, b) => a.at.compareTo(b.at));
    }
  }
  return calls;
}

// --- Framed binary cost shard codec ('BC02') --------------------------------

const _costMagic0 = 0x42; // 'B'
const _costMagic1 = 0x43; // 'C'
const _costMagic2 = 0x30; // '0'
const _costMagic3 = 0x32; // '2'

const _flagFast = 1;
const _flagCostUsd = 2;
const _flagServiceTier = 4;
const _flagGeo = 8;
const _flagServerTools = 16;
const _flagTokens = 32;
const _flagCacheWriteLong = 64;
const _flagHasExt = 128;

const _extReasoning = 1;
const _extUnclassified = 2;
const _extRequestClass = 4;
const _extSession = 8;
const _extParentSession = 16;
const _extAgentId = 32;
const _extWorkerId = 64;
const _extWorkerName = 128;

Uint8List _encodeCostChunk(List<UsageCall> calls, {String? ownerSession}) {
  if (calls.isEmpty) return Uint8List(0);

  final pool = <String>[];
  final poolIndex = <String, int>{};
  int intern(String s) => poolIndex.putIfAbsent(s, () {
    pool.add(s);
    return pool.length - 1;
  });

  for (final call in calls) {
    intern(call.provider);
    intern(call.model);
    if (call.serviceTier case final tier?) intern(tier);
    if (call.geo case final geo?) intern(geo);
    for (final name in call.serverTools.keys) {
      intern(name);
    }
    if (call.session case final sid?
        when ownerSession == null || sid != ownerSession) {
      intern(sid);
    }
    if (call.parentSessionId case final psid?) intern(psid);
    if (call.agentId case final aid?) intern(aid);
    if (call.workerId case final wid?) intern(wid);
    if (call.effectiveWorkerName case final wn?) intern(wn);
  }

  final payload = _CostWriter();
  payload.writeVarUint(pool.length);
  for (final s in pool) {
    payload.writeString(s);
  }
  payload.writeVarUint(calls.length);
  var prevAtMs = 0;
  for (final call in calls) {
    final atMs = call.at.millisecondsSinceEpoch;
    payload.writeVarInt(atMs - prevAtMs);
    prevAtMs = atMs;

    final hasCost = call.costUsd != null;
    final hasTier = call.serviceTier != null;
    final hasGeo = call.geo != null;
    final hasTools = call.serverTools.isNotEmpty;
    final hasLongWrite = call.cacheWriteLong > 0;
    final hasTokens =
        call.input > 0 ||
        call.output > 0 ||
        call.cacheRead > 0 ||
        call.cacheWrite > 0 ||
        hasLongWrite;
    final hasReasoning = call.reasoning > 0;
    final hasUnclassified = call.unclassifiedTokens > 0;
    final hasClass = call.requestClass != UsageClass.main;
    final customSession = switch (call.session) {
      final sid? when ownerSession == null || sid != ownerSession => sid,
      _ => null,
    };
    final parentSid = call.parentSessionId;
    final aid = call.agentId;
    final wid = call.workerId;
    final wname = call.effectiveWorkerName;
    final extFlags =
        (hasReasoning ? _extReasoning : 0) |
        (hasUnclassified ? _extUnclassified : 0) |
        (hasClass ? _extRequestClass : 0) |
        (customSession != null ? _extSession : 0) |
        (parentSid != null ? _extParentSession : 0) |
        (aid != null ? _extAgentId : 0) |
        (wid != null ? _extWorkerId : 0) |
        (wname != null ? _extWorkerName : 0);
    final flags =
        (call.fast ? _flagFast : 0) |
        (hasCost ? _flagCostUsd : 0) |
        (hasTier ? _flagServiceTier : 0) |
        (hasGeo ? _flagGeo : 0) |
        (hasTools ? _flagServerTools : 0) |
        (hasTokens ? _flagTokens : 0) |
        (hasLongWrite ? _flagCacheWriteLong : 0) |
        (extFlags != 0 ? _flagHasExt : 0);

    payload
      ..writeByte(flags)
      ..writeVarUint(poolIndex[call.provider]!)
      ..writeVarUint(poolIndex[call.model]!);
    if (hasTokens) {
      payload
        ..writeVarUint(call.input)
        ..writeVarUint(call.output)
        ..writeVarUint(call.cacheRead)
        ..writeVarUint(call.cacheWrite);
      if (hasLongWrite) {
        payload.writeVarUint(call.cacheWriteLong);
      }
    }
    if (hasCost) payload.writeFloat64(call.costUsd!);
    if (hasTier) payload.writeVarUint(poolIndex[call.serviceTier!]!);
    if (hasGeo) payload.writeVarUint(poolIndex[call.geo!]!);
    if (hasTools) {
      payload.writeVarUint(call.serverTools.length);
      for (final MapEntry(:key, :value) in call.serverTools.entries) {
        payload
          ..writeVarUint(poolIndex[key]!)
          ..writeVarUint(value);
      }
    }
    if (extFlags != 0) {
      payload.writeByte(extFlags);
      if (hasReasoning) payload.writeVarUint(call.reasoning);
      if (hasUnclassified) payload.writeVarUint(call.unclassifiedTokens);
      if (hasClass) payload.writeByte(call.requestClass.index);
      if (customSession != null) {
        payload.writeVarUint(poolIndex[customSession]!);
      }
      if (parentSid != null) payload.writeVarUint(poolIndex[parentSid]!);
      if (aid != null) payload.writeVarUint(poolIndex[aid]!);
      if (wid != null) payload.writeVarUint(poolIndex[wid]!);
      if (wname != null) payload.writeVarUint(poolIndex[wname]!);
    }
  }

  final body = payload.takeBytes();
  final frame = Uint8List(8 + body.length);
  frame[0] = _costMagic0;
  frame[1] = _costMagic1;
  frame[2] = _costMagic2;
  frame[3] = _costMagic3;
  ByteData.sublistView(frame, 4, 8).setUint32(0, body.length, Endian.big);
  frame.setRange(8, frame.length, body);
  return frame;
}

List<UsageCall>? _readCostFile(File file, String session) {
  final Uint8List bytes;
  try {
    bytes = file.readAsBytesSync();
  } on FileSystemException {
    return null;
  }
  if (bytes.isEmpty) return const [];
  final calls = <UsageCall>[];
  var offset = 0;
  try {
    while (offset < bytes.length) {
      if (offset + 8 > bytes.length) return null;
      if (bytes[offset] != _costMagic0 ||
          bytes[offset + 1] != _costMagic1 ||
          bytes[offset + 2] != _costMagic2 ||
          bytes[offset + 3] != _costMagic3) {
        // Legacy BC01 shards lack requestClass / parentSessionId / worker
        // attribution: return null to trigger a one-time lazy rebuild to BC02.
        return null;
      }
      final bodyLen = ByteData.sublistView(
        bytes,
        offset + 4,
        offset + 8,
      ).getUint32(0, Endian.big);
      final bodyStart = offset + 8;
      final bodyEnd = bodyStart + bodyLen;
      if (bodyEnd > bytes.length) return null;

      final r = _CostReader(bytes, bodyStart, bodyEnd);
      final poolLen = r.readVarUint();
      final pool = List<String>.generate(
        poolLen,
        (_) => r.readString(),
        growable: false,
      );
      final count = r.readVarUint();
      var atMs = 0;
      for (var i = 0; i < count; i++) {
        atMs += r.readVarInt();
        final flags = r.readByte();
        final provider = pool[r.readVarUint()];
        final model = pool[r.readVarUint()];
        var input = 0,
            output = 0,
            cacheRead = 0,
            cacheWrite = 0,
            cacheWriteLong = 0;
        if (flags & _flagTokens != 0) {
          input = r.readVarUint();
          output = r.readVarUint();
          cacheRead = r.readVarUint();
          cacheWrite = r.readVarUint();
          if (flags & _flagCacheWriteLong != 0) {
            cacheWriteLong = r.readVarUint();
          }
        }
        final costUsd = flags & _flagCostUsd != 0 ? r.readFloat64() : null;
        final serviceTier = flags & _flagServiceTier != 0
            ? pool[r.readVarUint()]
            : null;
        final geo = flags & _flagGeo != 0 ? pool[r.readVarUint()] : null;
        Map<String, int> serverTools = const {};
        if (flags & _flagServerTools != 0) {
          final toolCount = r.readVarUint();
          serverTools = <String, int>{};
          for (var j = 0; j < toolCount; j++) {
            final name = pool[r.readVarUint()];
            serverTools[name] = r.readVarUint();
          }
        }
        var reasoning = 0;
        var unclassifiedTokens = 0;
        var requestClass = UsageClass.main;
        String? callSession = session;
        String? parentSessionId;
        String? agentId;
        String? workerId;
        String? workerName;
        if (flags & _flagHasExt != 0) {
          final ext = r.readByte();
          if (ext & _extReasoning != 0) reasoning = r.readVarUint();
          if (ext & _extUnclassified != 0) unclassifiedTokens = r.readVarUint();
          if (ext & _extRequestClass != 0) {
            final idx = r.readByte();
            if (idx >= 0 && idx < UsageClass.values.length) {
              requestClass = UsageClass.values[idx];
            }
          }
          if (ext & _extSession != 0) callSession = pool[r.readVarUint()];
          if (ext & _extParentSession != 0) {
            parentSessionId = pool[r.readVarUint()];
          }
          if (ext & _extAgentId != 0) agentId = pool[r.readVarUint()];
          if (ext & _extWorkerId != 0) workerId = pool[r.readVarUint()];
          if (ext & _extWorkerName != 0) workerName = pool[r.readVarUint()];
        }
        calls.add(
          UsageCall(
            at: DateTime.fromMillisecondsSinceEpoch(atMs),
            duration: Duration.zero,
            status: 200,
            provider: provider,
            model: model,
            fast: flags & _flagFast != 0,
            serviceTier: serviceTier,
            geo: geo,
            serverTools: serverTools,
            session: callSession,
            parentSessionId: parentSessionId,
            workerId: workerId,
            workerName: workerName,
            requestClass: requestClass,
            agentId: agentId,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            cacheWriteLong: cacheWriteLong,
            reasoning: reasoning,
            unclassifiedTokens: unclassifiedTokens,
            costUsd: costUsd,
          ),
        );
      }
      offset = bodyEnd;
    }
    return calls;
  } on Object {
    return null;
  }
}

class _CostWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);

  void writeByte(int value) => _out.addByte(value);

  void writeFloat64(double value) {
    final buf = ByteData(8)..setFloat64(0, value, Endian.big);
    _out.add(buf.buffer.asUint8List());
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
    final encoded = (value << 1) ^ (value >> 63);
    writeVarUint(encoded);
  }

  void writeString(String value) {
    final encoded = utf8.encode(value);
    writeVarUint(encoded.length);
    if (encoded.isNotEmpty) _out.add(encoded);
  }

  Uint8List takeBytes() => _out.takeBytes();
}

class _CostReader {
  _CostReader(this._bytes, this._offset, this._end)
    : _view = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _view;
  final int _end;
  int _offset;

  int readByte() {
    if (_offset >= _end) throw const FormatException('EOF');
    return _bytes[_offset++];
  }

  double readFloat64() {
    if (_offset + 8 > _end) throw const FormatException('EOF');
    final value = _view.getFloat64(_offset, Endian.big);
    _offset += 8;
    return value;
  }

  int readVarUint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_offset >= _end || shift >= 64) {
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

  String readString() {
    final len = readVarUint();
    if (len == 0) return '';
    if (_offset + len > _end) throw const FormatException('EOF');
    final s = utf8.decode(
      Uint8List.sublistView(_bytes, _offset, _offset + len),
    );
    _offset += len;
    return s;
  }
}

/// Writes compressed byte chunks directly to an open [RandomAccessFile]
/// without buffering the entire payload in memory.
class _RandomAccessByteSink extends ByteConversionSinkBase {
  _RandomAccessByteSink(this._file);

  final RandomAccessFile _file;

  @override
  void add(List<int> chunk) {
    if (chunk.isNotEmpty) _file.writeFromSync(chunk);
  }

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    if (end > start) _file.writeFromSync(chunk, start, end);
  }

  @override
  void close() {}
}
