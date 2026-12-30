import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';
import 'usage_record.dart';
import 'usage_trace.dart';

/// Where the calls are kept: a file of lines a day (`yyyy-MM-dd`), and an
/// index of the days each conversation has calls on.
abstract class UsageStorage {
  /// Adds [lines] to [day]'s.
  void append(String day, List<String> lines);

  /// The calls of [days], each day's in order.
  Future<List<UsageCall>> read(List<String> days);

  /// The days kept, oldest first.
  Future<List<String>> days();

  /// The bytes each day takes.
  Future<Map<String, int>> sizes();

  Future<void> delete(String day);

  /// [day]'s calls but those [drop] picks; how many were dropped.
  Future<int> rewrite(String day, bool Function(UsageCall call) drop);

  Future<Map<String, Object?>?> readIndex();
  void writeIndex(Map<String, Object?> index);

  /// Keeps [day]'s trace [id] (UsageTrace's JSON).
  void writeTrace(String day, String id, Map<String, Object?> trace);
  Future<UsageTrace?> readTrace(String day, String id);

  /// The bytes and the number of traces each day has.
  Future<Map<String, ({int bytes, int count})>> traceSizes();

  /// [day]'s traces [ids] (all without them).
  Future<void> deleteTraces(String day, [Set<String>? ids]);
}

/// Optional per-session sharded storage capability implemented by file-backed
/// [UsageStorage] so reading one conversation's usage or turn costs does not
/// scan multi-MB per-day `.jsonl` files containing unrelated conversations.
abstract interface class SessionUsageStorage {
  /// Reads all full calls for [session] across [days] (sorted `yyyy-MM-dd`),
  /// reading from or lazily materializing `<usageDir>/sessions/<hash>.*` off
  /// the UI isolate.
  Future<List<UsageCall>> readSession(
    String session,
    List<String> days, {
    required String today,
  });

  /// Reads a lightweight pricing/token projection of [session]'s calls across
  /// [days] from the compact binary `.cost` shard (materializing from day files
  /// once if missing or stale). Carries every field read by `turnCostsOf` and
  /// `UsagePrices.priceOf`, omitting context detail (`cx`) and diagnostics.
  Future<List<UsageCall>> readSessionCosts(
    String session,
    List<String> days, {
    required String today,
  });

  /// Appends [lines] to [day] and returns the file's byte length right BEFORE
  /// the write and right AFTER the write, so [appendSession] can verify
  /// monotonic day-file offsets without scanning.
  ({int before, int after})? appendDayMeasured(String day, List<String> lines);

  /// Incrementally appends newly recorded [session] lines & calls on [day] to
  /// its existing per-session shard when [dayOffsetBefore] matches the shard's
  /// last recorded offset for [day]. Never creates an incomplete partial shard
  /// for unbackfilled legacy sessions.
  void appendSession(
    String session, {
    required String day,
    required List<String> lines,
    required List<UsageCall> calls,
    required int dayOffsetBefore,
    required int dayOffsetAfter,
  });

  /// Synchronously reads `index.json` when available so [UsageLedger.flush]
  /// merges existing session-to-day entries instead of overwriting them before
  /// the first async index read.
  Map<String, Object?>? readIndexSync();

  /// Removes/invalidates per-session shards affected by `clear()` or `prune()`.
  /// When [session] is given, only that session's shard is deleted; when [days]
  /// is given, shards overlapping those days are deleted; when both are null,
  /// all shards are deleted.
  Future<void> invalidateSessions({String? session, Set<String>? days});

  /// Flushes [batch] (day appends, incremental shard updates, and optional
  /// `index.json`) off the UI isolate, returning any failed day keys and
  /// whether the index write failed so buffered writes can be preserved.
  Future<UsageFlushResult> flushBatch(UsageFlushBatch batch);
}

/// Buffered lines and calls belonging to one session on one day.
typedef UsageSessionBatch = ({List<String> lines, List<UsageCall> calls});

/// Snapshot of pending writes flushed off the UI isolate via
/// [SessionUsageStorage.flushBatch].
class UsageFlushBatch {
  const UsageFlushBatch({
    this.unwritten = const {},
    this.bySession = const {},
    this.index,
  });

  final Map<String, List<String>> unwritten;
  final Map<String, Map<String, UsageSessionBatch>> bySession;
  final Map<String, Object?>? index;

  bool get isEmpty => unwritten.isEmpty && bySession.isEmpty && index == null;
}

/// Outcome of [SessionUsageStorage.flushBatch]: days whose authoritative
/// `.jsonl` append failed and whether `index.json` failed to persist.
typedef UsageFlushResult = ({Set<String> failedDays, bool indexFailed});

/// Kept in memory only: under test, and where there are no files.
class MemoryUsageStorage implements UsageStorage {
  final Map<String, List<String>> lines = {};
  Map<String, Object?>? index;

  @override
  void append(String day, List<String> lines) =>
      (this.lines[day] ??= []).addAll(lines);

  @override
  Future<List<UsageCall>> read(List<String> days) async => [
    for (final day in days) ...decodeUsageLines(lines[day] ?? const []),
  ];

  @override
  Future<List<String>> days() async => lines.keys.toList()..sort();

  @override
  Future<Map<String, int>> sizes() async => {
    for (final MapEntry(:key, :value) in lines.entries)
      key: value.fold(0, (sum, line) => sum + utf8.encode(line).length + 1),
  };

  @override
  Future<void> delete(String day) async => lines.remove(day);

  @override
  Future<int> rewrite(String day, bool Function(UsageCall call) drop) async {
    final kept = <String>[];
    var dropped = 0, calls = 0;
    for (final line in lines[day] ?? const <String>[]) {
      final call = UsageCall.decode(line);
      if (call != null && drop(call)) {
        dropped++;
      } else {
        kept.add(line);
        if (call != null) calls++;
      }
    }
    if (calls == 0) {
      lines.remove(day);
    } else {
      lines[day] = kept;
    }
    return dropped;
  }

  @override
  Future<Map<String, Object?>?> readIndex() async => index;

  @override
  void writeIndex(Map<String, Object?> index) => this.index = index;

  /// By day, then by id: as JSON, as they would be read.
  final Map<String, Map<String, String>> traces = {};

  @override
  void writeTrace(String day, String id, Map<String, Object?> trace) =>
      (traces[day] ??= {})[id] = jsonEncode(trace);

  @override
  Future<UsageTrace?> readTrace(String day, String id) async =>
      switch (traces[day]?[id]) {
        final json? => UsageTrace.fromJson(jsonDecode(json)),
        null => null,
      };

  @override
  Future<Map<String, ({int bytes, int count})>> traceSizes() async => {
    for (final MapEntry(:key, :value) in traces.entries)
      if (value.isNotEmpty)
        key: (
          bytes: value.values.fold(0, (sum, json) => sum + json.length),
          count: value.length,
        ),
  };

  @override
  Future<void> deleteTraces(String day, [Set<String>? ids]) async {
    if (ids == null) {
      traces.remove(day);
    } else {
      traces[day]?.removeWhere((id, _) => ids.contains(id));
    }
  }
}

/// Which calls to delete: those in a time ([from] to [until]), of the
/// upstreams, models and conversation given; all where none is.
class UsageClearSpec {
  const UsageClearSpec({
    this.from,
    this.until,
    this.providers = const {},
    this.models = const {},
    this.session,
  });

  final DateTime? from;
  final DateTime? until;
  final Set<String> providers;
  final Set<String> models;
  final String? session;

  /// Whether it deletes whole days: no filter but the time.
  bool get byDay => providers.isEmpty && models.isEmpty && session == null;

  bool matches(UsageCall call, {Set<String>? childSessions}) {
    final target = session;
    final matchesSession =
        target == null ||
        call.session == target ||
        call.parentSessionId == target ||
        (call.session != null &&
            (UsageLedger.resolveParentSession(call.session!) == target ||
                (childSessions?.contains(call.session!) ?? false)));
    return (from == null || !call.at.isBefore(from!)) &&
        (until == null || call.at.isBefore(until!)) &&
        (providers.isEmpty || providers.contains(call.provider)) &&
        (models.isEmpty || models.contains(call.model)) &&
        matchesSession;
  }
}

/// How much is kept: the calls', and of it the traces' ([traceBytes],
/// [traces] of them).
typedef UsageSpace = ({
  int bytes,
  int days,
  String? oldest,
  int traceBytes,
  int traces,
});

/// The calls to custom upstreams, kept as they come from the model proxy:
/// for the dashboard (Settings → Usage) and a conversation's own (its side
/// panel). Written a few at a time, a file a day, so a day, or all before
/// one, goes at once; kept as long as [retentionDays] says.
class UsageLedger extends ChangeNotifier {
  UsageLedger(this.storage, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// The app's: in memory until main() gives it its folder.
  static UsageLedger current = UsageLedger(MemoryUsageStorage());

  /// The conversation's title and project, for a session's id: the
  /// window's agents. Kept with its calls, so they show by it after it is
  /// gone.
  static String? Function(String session)? titleOf;
  static String? Function(String session)? projectOf;

  /// Optional dynamic lookup returning the coordinator (parent) session id
  /// that a child session's usage rolls up into.
  static String? Function(String session)? parentSessionOf;

  /// Optional dynamic lookup returning known child (worker) session ids
  /// belonging to [parentSession], used to back-fill legacy rows missing
  /// `psid` consistently across all usage views and `clear()`.
  static Set<String> Function(String parentSession)? childSessionsOf;

  /// Returns all known child session ids for [parentSession], combining
  /// [childSessionsOf] with reverse entries from [_parentSessions].
  static Set<String> resolveChildSessions(String parentSession) {
    final trimmed = parentSession.trim();
    if (trimmed.isEmpty) return const {};
    return {
      if (childSessionsOf?.call(trimmed) case final dynamicChildren?)
        for (final id in dynamicChildren)
          if (id.trim().isNotEmpty && id.trim() != trimmed) id.trim(),
      for (final entry in _parentSessions.entries)
        if (entry.value == trimmed && entry.key != trimmed) entry.key,
    };
  }

  /// Explicit child-session -> coordinator-session roll-up links registered by
  /// [Workspace] as orchestrator workers are started or restored.
  static final Map<String, String> _parentSessions = {};
  static const _maxParentSessions = 4000;

  /// Registers [childSessionId] so its recorded usage rolls up into
  /// [parentSessionId].
  static void registerParentSession(
    String childSessionId,
    String parentSessionId,
  ) {
    final child = childSessionId.trim();
    final parent = parentSessionId.trim();
    if (child.isEmpty || parent.isEmpty || child == parent) return;
    _parentSessions[child] = parent;
    while (_parentSessions.length > _maxParentSessions) {
      _parentSessions.remove(_parentSessions.keys.first);
    }
  }

  /// Clears explicit child -> parent session mappings (primarily for tests).
  @visibleForTesting
  static void clearParentSessions() => _parentSessions.clear();

  /// Resolves the coordinator session id for [session], if any.
  static String? resolveParentSession(String session) {
    final parent = parentSessionOf?.call(session) ?? _parentSessions[session];
    if (parent == null) return null;
    final trimmed = parent.trim();
    if (trimmed.isEmpty || trimmed == session) return null;
    return trimmed;
  }

  final UsageStorage storage;
  final DateTime Function() _clock;

  static const enabledKey = 'usage.enabled';
  static const detailedKey = 'usage.detailed';
  static const retentionKey = 'usage.retentionDays';
  static const traceKey = 'usage.trace';
  static const traceDefaultOnMigratedKey = 'usage.traceDefaultOnMigrated';
  static const auxiliaryKey = 'usage.showAuxiliary';

  /// The choices of how long to keep them, in days (0: always).
  static const retentionChoices = [7, 30, 90, 180, 365, 0];
  static const defaultRetention = 90;

  /// Whether calls are kept: the sessions on a custom upstream go through
  /// the proxy for it.
  bool enabled = true;

  /// Whether what filled each request's context, and the tools', is kept.
  bool detailed = true;

  /// Days kept; 0 for always.
  int retentionDays = defaultRetention;

  /// Raw content: each request kept whole as well (UsageTrace), as Claude
  /// Code sent it, as it went to the upstream and as each answered. On by
  /// default until the user turns it off.
  bool trace = true;

  /// Whether the calls beside the conversation ([UsageClass.auxiliary]:
  /// Claude Code's suggestions of the next prompt, titles, pages summed
  /// up) show where calls are counted; kept either way.
  bool showAuxiliary = false;

  /// [calls] as shown: without those beside the conversation, unless
  /// [showAuxiliary].
  List<UsageCall> shown(List<UsageCall> calls) => showAuxiliary
      ? calls
      : [
          for (final call in calls)
            if (call.requestClass != UsageClass.auxiliary) call,
        ];

  UserSettings? _settings;
  GlobalStorage? _storage;
  bool _migratingTrace = false;

  /// Takes its choices from [settings], as they change.
  ///
  /// When [storage] is provided, runs a one-time migration that turns raw
  /// content recording back on for installations where `usage.trace` was
  /// previously unset or `false`, until the user manually disables it.
  void follow(UserSettings settings, {GlobalStorage? storage}) {
    _settings?.removeListener(_read);
    _settings = settings;
    _storage = storage;
    settings.addListener(_read);
    _read();
    if (storage != null) _migrateTraceDefaultOn(settings, storage);
  }

  void _migrateTraceDefaultOn(UserSettings settings, GlobalStorage storage) {
    if (storage.get<bool>(traceDefaultOnMigratedKey) == true) return;
    if (settings[traceKey] == false) {
      _migratingTrace = true;
      if (!trace) {
        trace = true;
        _settingsVersion++;
        notifyListeners();
      }
      unawaited(
        settings
            .update(traceKey, null)
            .then((_) {
              _migratingTrace = false;
              return storage.set(traceDefaultOnMigratedKey, true);
            })
            .catchError((Object error) {
              _migratingTrace = false;
              debugPrint('$traceKey migration failed: $error');
            }),
      );
      return;
    }
    unawaited(
      storage.set(traceDefaultOnMigratedKey, true).catchError((Object error) {
        debugPrint('$traceDefaultOnMigratedKey not kept: $error');
      }),
    );
  }

  void _read() {
    final settings = _settings;
    if (settings == null) return;
    final on = settings[enabledKey] != false;
    final detail = settings[detailedKey] != false;
    final days = switch (settings[retentionKey]) {
      final num days when days >= 0 => days.toInt(),
      _ => defaultRetention,
    };
    final tracing = _migratingTrace ? true : settings[traceKey] != false;
    final auxiliary = settings[auxiliaryKey] == true;
    if (on == enabled &&
        detail == detailed &&
        days == retentionDays &&
        tracing == trace &&
        auxiliary == showAuxiliary) {
      return;
    }
    final shorter = retentionDays == 0 || (days != 0 && days < retentionDays);
    enabled = on;
    detailed = detail;
    retentionDays = days;
    trace = tracing;
    showAuxiliary = auxiliary;
    _settingsVersion++;
    if (shorter) unawaited(prune());
    notifyListeners();
  }

  /// Grows as its choices ([enabled], [detailed], [retentionDays], [trace],
  /// [showAuxiliary]) change: what is shown under them is to be summed up
  /// again. Pages told compare it, and [version] and [underwayVersion], with
  /// what they last saw, and do only what each asks.
  int get settingsVersion => _settingsVersion;
  int _settingsVersion = 0;

  /// Keeps [key]'s [value] in settings.json (null: its default).
  Future<void> save(String key, Object? value) async {
    if (key == traceKey) {
      _migratingTrace = false;
      final storage = _storage;
      if (storage != null &&
          storage.get<bool>(traceDefaultOnMigratedKey) != true) {
        unawaited(
          storage.set(traceDefaultOnMigratedKey, true).catchError((
            Object error,
          ) {
            debugPrint('$traceDefaultOnMigratedKey not kept: $error');
          }),
        );
      }
    }
    final settings = _settings;
    if (settings == null) {
      switch (key) {
        case enabledKey:
          enabled = value != false;
        case detailedKey:
          detailed = value != false;
        case retentionKey:
          retentionDays = (value as int?) ?? defaultRetention;
        case traceKey:
          trace = value != false;
        case auxiliaryKey:
          showAuxiliary = value == true;
      }
      _settingsVersion++;
      notifyListeners();
      return;
    }
    try {
      await settings.update(key, value);
    } on Object catch (error) {
      debugPrint('$key not kept: $error');
    }
  }

  // --- Recording ------------------------------------------------------------

  static String dayOf(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)}';
  }

  static DateTime? parseDay(String day) => DateTime.tryParse(day);

  /// The traces kept this run.
  int get traced => _traced;
  int _traced = 0;

  /// Grows each time a call is kept or some are deleted: what is shown of
  /// them is out of date.
  int get version => _version;
  int _version = 0;

  /// Per-session version: grows only when a call of that session is kept or
  /// calls are cleared, so open conversations ignore each other's traffic.
  final Map<String, int> _sessionVersions = {};
  int _clearedVersion = 0;

  /// Version of [session]'s kept calls.
  int sessionVersion(String session) =>
      _sessionVersions[session] ?? _clearedVersion;

  final Map<String, List<String>> _unwritten = {};
  final Map<String, Map<String, UsageSessionBatch>> _unwrittenBySession = {};
  final Map<String, Map<String, String>> _shapeLinesByDay = {};
  final Set<String> _sessionShapesEmitted = {};
  Timer? _flush;
  Completer<void>? _flushInFlight;
  Timer? _notify;
  bool _disposed = false;

  /// The sessions and agents labeled already in each day's file.
  final Set<String> _labeled = {};

  /// The title each session was last labeled with, in each day's file.
  final Map<String, String> _titles = {};

  /// Each session's days, as the index has them.
  Map<String, Set<String>>? _index;
  bool _indexChanged = false;

  /// Decoded days, those before today: they no longer change.
  final Map<String, List<UsageCall>> _decoded = {};

  /// Today's, as kept this run (and read).
  final Map<String, List<UsageCall>> _live = {};

  /// Today's days already read whole from [storage] into [_live].
  final Set<String> _liveLoaded = {};

  /// Per-session cached full calls (LRU-bounded), kept live by [record].
  final Map<String, List<UsageCall>> _sessionCalls = {};

  /// Per-session cached lightweight cost calls (LRU-bounded), kept live by [record].
  final Map<String, List<UsageCall>> _sessionCosts = {};

  /// Calls recorded for each session during an in-flight async shard read.
  final Map<String, List<UsageCall>> _sessionInflight = {};

  /// Deduplicates concurrent cold shard reads for the same session.
  final Map<String, Future<List<UsageCall>>> _readingSessionCalls = {};
  final Map<String, Future<List<UsageCall>>> _readingSessionCosts = {};

  static const _maxCachedSessionCalls = 24;
  static const _maxCachedSessionCosts = 64;

  /// Keeps [call], unless calls are not kept; and its [trace], where it
  /// was followed whole.
  void record(UsageCall call, {UsageTrace? trace}) {
    if (!enabled) return;
    final day = dayOf(call.at);
    if (trace != null && call.traceId != null) {
      storage.writeTrace(day, trace.id, trace.toJson());
      _traced++;
    }
    var kept = detailed ? call : call.brief;
    final session = call.session;
    final parentSession = switch (call.parentSessionId) {
      final String parent when parent.trim().isNotEmpty && parent != session =>
        parent.trim(),
      _ => session == null ? null : resolveParentSession(session),
    };
    String? title, project, task;
    if (session != null) {
      final key = '$day/$session';
      if (_labeled.add(key)) {
        project =
            projectOf?.call(session) ??
            (parentSession == null ? null : projectOf?.call(parentSession));
      }
      // A new conversation's first requests come before its title does,
      // and it may be renamed: labeled again once named, and as renamed.
      if (titleOf?.call(session) case final now? when _titles[key] != now) {
        _titles[key] = title = now;
      }
    }
    if (call.agentId case final agent? when call.task != null) {
      if (_labeled.add('$day/agent/$agent')) task = call.task;
    }
    kept = kept.labeled(
      sessionTitle: title ?? kept.sessionTitle,
      project: project ?? kept.project,
      task: task,
      parentSessionId: parentSession,
    );
    final lines = _unwritten[day] ??= [];
    String? encodedShape;
    String? shapeId;
    // What stays the same request after request, once a day.
    if (kept.context?.detail?.shape case final shape? when !shape.isEmpty) {
      shapeId = shape.id;
      final dayShapes = _shapeLinesByDay[day] ??= {};
      encodedShape = dayShapes[shapeId] ??= shape.encode();
      if (_labeled.add('$day/shape/$shapeId')) {
        lines.add(encodedShape);
      }
    }
    final encodedCall = kept.encode();
    lines.add(encodedCall);
    (_live[day] ??= []).add(kept);
    _decoded.remove(day);
    final targets = <String>[
      ?session,
      if (parentSession != null && parentSession != session) parentSession,
    ];
    for (final target in targets) {
      final days = (_index ??= {})[target] ??= {};
      if (days.add(day)) _indexChanged = true;
      if (storage is SessionUsageStorage) {
        final bySession = _unwrittenBySession[day] ??= {};
        final bucket = bySession[target] ??= (
          lines: <String>[],
          calls: <UsageCall>[],
        );
        if (shapeId != null &&
            encodedShape != null &&
            _sessionShapesEmitted.add('$target/$shapeId')) {
          bucket.lines.add(encodedShape);
        }
        bucket.lines.add(encodedCall);
        bucket.calls.add(kept);
      }
      _sessionCalls[target]?.add(kept);
      _sessionCosts[target]?.add(kept);
      _sessionInflight[target]?.add(kept);
    }
    _flush ??= Timer(
      const Duration(milliseconds: 600),
      () => unawaited(flushAsync()),
    );
    _changed();
    for (final target in targets) {
      _sessionVersions[target] = _version;
    }
  }

  void _changed() {
    _version++;
    _notifySoon();
  }

  /// Tells the listeners once for a burst: with subagents at work, calls
  /// begin, are kept and end many times a second, and each page told sums
  /// its calls up again.
  void _notifySoon() {
    if (!hasListeners) return;
    _notify ??= Timer(const Duration(milliseconds: 250), () {
      _notify = null;
      notifyListeners();
    });
  }

  /// Writes what is kept but not yet written.
  void flush() {
    _flush?.cancel();
    _flush = null;
    if (_flushInFlight != null) {
      // An off-isolate flush is draining now; its loop persists everything
      // recorded while in flight. Skip synchronous writes to avoid racing
      // with file offsets or overwriting index.json with a stale snapshot.
      return;
    }
    final unwritten = Map.of(_unwritten);
    _unwritten.clear();
    final bySession = Map.of(_unwrittenBySession);
    _unwrittenBySession.clear();
    final sharded = storage is SessionUsageStorage
        ? storage as SessionUsageStorage
        : null;
    for (final MapEntry(:key, :value) in unwritten.entries) {
      if (sharded != null) {
        final span = sharded.appendDayMeasured(key, value);
        final sessionBuckets = bySession[key];
        if (span != null && sessionBuckets != null) {
          for (final MapEntry(key: session, value: bucket)
              in sessionBuckets.entries) {
            sharded.appendSession(
              session,
              day: key,
              lines: bucket.lines,
              calls: bucket.calls,
              dayOffsetBefore: span.before,
              dayOffsetAfter: span.after,
            );
          }
        }
      } else {
        storage.append(key, value);
      }
    }
    if (_indexChanged && _index != null) {
      if (!_indexRead) {
        final existing = switch (storage) {
          final SessionUsageStorage s => s.readIndexSync(),
          final MemoryUsageStorage m => m.index,
          _ => null,
        };
        if (existing != null) {
          _applyIndexJson(existing, _index!);
        }
        _indexRead = true;
      }
      _indexChanged = false;
      storage.writeIndex(_snapshotIndex(_index!));
    }
  }

  /// Writes what is kept but not yet written without blocking the UI isolate
  /// for file-backed storage ([SessionUsageStorage]).
  ///
  /// Overlapping callers share one serialized drain loop so records appended
  /// while a flush is in flight are persisted before readers or [clear]
  /// observe disk state. On failure, unwritten buffers are restored in order
  /// and the loop exits cleanly without spinning.
  Future<void> flushAsync() {
    _flush?.cancel();
    _flush = null;
    if (_flushInFlight case final inFlight?) return inFlight.future;
    final hasWork =
        _unwritten.isNotEmpty ||
        _unwrittenBySession.isNotEmpty ||
        (_indexChanged && _index != null);
    if (!hasWork) return Future.value();
    final completer = Completer<void>();
    _flushInFlight = completer;
    unawaited(_drainFlush(completer));
    return completer.future;
  }

  Future<void> _drainFlush(Completer<void> completer) async {
    try {
      final sharded = storage is SessionUsageStorage
          ? storage as SessionUsageStorage
          : null;
      var indexLoadFailed = false;
      while (true) {
        if (_indexChanged &&
            _index != null &&
            !_indexRead &&
            !indexLoadFailed) {
          try {
            await _sessions();
          } on Object catch (error) {
            debugPrint('Usage index load failed before flush: $error');
            indexLoadFailed = true;
          }
        }
        final unwritten = Map.of(_unwritten);
        _unwritten.clear();
        final bySession = Map.of(_unwrittenBySession);
        _unwrittenBySession.clear();
        Map<String, Object?>? indexSnapshot;
        if (_indexChanged && _index != null && _indexRead) {
          _indexChanged = false;
          indexSnapshot = _snapshotIndex(_index!);
        }
        if (unwritten.isEmpty && bySession.isEmpty && indexSnapshot == null) {
          break;
        }
        if (sharded != null) {
          final batch = UsageFlushBatch(
            unwritten: unwritten,
            bySession: bySession,
            index: indexSnapshot,
          );
          try {
            final result = await sharded.flushBatch(batch);
            if (result.failedDays.isNotEmpty || result.indexFailed) {
              _restoreBatch(
                unwritten,
                bySession,
                failedDays: result.failedDays,
                restoreIndex: result.indexFailed,
              );
              break;
            }
          } on Object catch (error) {
            debugPrint('Usage flush failed: $error');
            _restoreBatch(
              unwritten,
              bySession,
              failedDays: unwritten.keys.toSet(),
              restoreIndex: indexSnapshot != null,
            );
            break;
          }
        } else {
          for (final MapEntry(:key, :value) in unwritten.entries) {
            storage.append(key, value);
          }
          if (indexSnapshot != null) {
            storage.writeIndex(indexSnapshot);
          }
        }
      }
    } finally {
      _flushInFlight = null;
      completer.complete();
    }
  }

  void _restoreBatch(
    Map<String, List<String>> unwritten,
    Map<String, Map<String, UsageSessionBatch>> bySession, {
    required Set<String> failedDays,
    required bool restoreIndex,
  }) {
    for (final day in failedDays) {
      final failedLines = unwritten[day];
      if (failedLines != null && failedLines.isNotEmpty) {
        final current = _unwritten[day];
        _unwritten[day] = current == null
            ? failedLines
            : [...failedLines, ...current];
      }
      final failedSessions = bySession[day];
      if (failedSessions != null && failedSessions.isNotEmpty) {
        final currentSessions = _unwrittenBySession[day] ??= {};
        for (final MapEntry(key: session, value: failedBucket)
            in failedSessions.entries) {
          final existing = currentSessions[session];
          currentSessions[session] = existing == null
              ? failedBucket
              : (
                  lines: [...failedBucket.lines, ...existing.lines],
                  calls: [...failedBucket.calls, ...existing.calls],
                );
        }
      }
    }
    if (restoreIndex && _index != null) _indexChanged = true;
  }

  static Map<String, Object?> _snapshotIndex(Map<String, Set<String>> index) =>
      {
        'v': 1,
        's': {
          for (final MapEntry(:key, :value) in index.entries)
            key: value.toList()..sort(),
        },
      };

  // --- Under way ------------------------------------------------------------

  /// The calls asked but not yet answered in full, by whoever follows
  /// them: what each is so far. Not kept: only shown, till it is.
  final Map<Object, UsageCall Function()> _underway = {};

  /// Grows as calls [begin] and [end]: what is under way is out of date.
  /// (What each is so far changes all along: asked again, see
  /// [underway].)
  int get underwayVersion => _underwayVersion;
  int _underwayVersion = 0;

  /// [key]'s call is under way, [progress] telling what it is so far.
  void begin(Object key, UsageCall Function() progress) {
    if (!enabled) return;
    _underway[key] = progress;
    _underwayVersion++;
    _notifySoon();
  }

  /// [key]'s call is over: kept ([record]) first, where it is.
  void end(Object key) {
    if (_underway.remove(key) == null) return;
    _underwayVersion++;
    _notifySoon();
  }

  /// The calls under way, as they are now: [session]'s (all, without it),
  /// oldest first.
  List<UsageCall> underway([String? session]) => [
    for (final progress in _underway.values)
      if (progress() case final call
          when session == null ||
              call.session == session ||
              call.parentSessionId == session ||
              (call.session != null &&
                  resolveParentSession(call.session!) == session))
        call,
  ]..sort((a, b) => a.at.compareTo(b.at));

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _notify?.cancel();
      _notify = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    flush();
    _notify?.cancel();
    _notify = null;
    _settings?.removeListener(_read);
    super.dispose();
  }

  // --- Reading --------------------------------------------------------------

  Future<Map<String, Set<String>>> _sessions() async {
    final index = _index ??= {};
    if (!_indexRead) {
      final load = _indexLoad ??= _mergeIndex(index).whenComplete(() {
        _indexLoad = null;
      });
      await load;
    }
    return index;
  }

  bool _indexRead = false;
  Future<void>? _indexLoad;

  /// Whether [session] has calls kept, as far as known now: the index is
  /// read (and listeners told) the first time it is asked.
  bool hasCalls(String session) {
    if (!_indexRead && _indexLoad == null && !_disposed) {
      unawaited(
        _sessions()
            .then((_) {
              if (!_disposed) notifyListeners();
            })
            .catchError((Object _) {}),
      );
    }
    return _index?[session]?.isNotEmpty ?? false;
  }

  Future<void> _mergeIndex(Map<String, Set<String>> into) async {
    final json = await storage.readIndex();
    if (json != null) _applyIndexJson(json, into);
    _indexRead = true;
  }

  static void _applyIndexJson(
    Map<String, Object?> json,
    Map<String, Set<String>> into,
  ) {
    if (json['s'] case final Map<Object?, Object?> sessions) {
      for (final MapEntry(:key, :value) in sessions.entries) {
        if (value is List) {
          (into['$key'] ??= {}).addAll(value.whereType<String>());
        }
      }
    }
  }

  Future<List<UsageCall>> _readDays(List<String> days) async {
    final today = dayOf(_clock());
    _liveLoaded.removeWhere((day) => day != today);
    final missing = [
      for (final day in days)
        if (!_decoded.containsKey(day) &&
            !(day == today && _liveLoaded.contains(day)))
          day,
    ];
    if (missing.isNotEmpty) {
      await flushAsync();
      final liveBefore = {
        for (final day in missing)
          if (day == today) day: _live[day]?.length ?? 0,
      };
      final read = await storage.read(missing);
      final byDay = <String, List<UsageCall>>{};
      for (final call in read) {
        (byDay[dayOf(call.at)] ??= []).add(call);
      }
      for (final day in missing) {
        final calls = byDay[day] ?? <UsageCall>[];
        // Today's grows: read whole once, then kept up to date by record().
        if (day == today) {
          final before = liveBefore[day] ?? 0;
          final live = _live[day];
          if (live != null && live.length > before) {
            calls.addAll(live.skip(before));
          }
          _live[day] = calls;
          _liveLoaded.add(day);
        } else {
          _decoded[day] = calls;
        }
      }
      while (_decoded.length > 120) {
        _decoded.remove(_decoded.keys.first);
      }
    }
    return [for (final day in days) ...?(_decoded[day] ?? _live[day])];
  }

  /// The calls from [from] till [until] (all kept, without them).
  Future<List<UsageCall>> range({DateTime? from, DateTime? until}) async {
    await flushAsync();
    final kept = await storage.days();
    final pending = _unwritten.keys.where((day) => !kept.contains(day));
    final first = from == null ? null : dayOf(from);
    final last = until == null ? null : dayOf(until);
    final days =
        {...kept, ...pending}
            .where(
              (day) =>
                  (first == null || day.compareTo(first) >= 0) &&
                  (last == null || day.compareTo(last) <= 0),
            )
            .toList()
          ..sort();
    final calls = await _readDays(days);
    return [
      for (final call in calls)
        if ((from == null || !call.at.isBefore(from)) &&
            (until == null || call.at.isBefore(until)))
          call,
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// [session]'s calls. Optionally includes [childSessionIds] (e.g. historical
  /// or killed orchestrator workers whose early calls missed `psid`) with
  /// deduplication.
  Future<List<UsageCall>> ofSession(
    String session, {
    Set<String>? childSessionIds,
  }) => _ofSession(
    session,
    childSessionIds: childSessionIds,
    visited: <String>{},
  );

  Future<List<UsageCall>> _ofSession(
    String session, {
    Set<String>? childSessionIds,
    required Set<String> visited,
  }) async {
    if (!visited.add(session)) return const [];
    final combinedChildren = <String>{
      ...resolveChildSessions(session),
      if (childSessionIds != null)
        for (final id in childSessionIds)
          if (id.trim().isNotEmpty && id != session) id.trim(),
    }..removeAll(visited);
    final extra = combinedChildren.isEmpty ? null : combinedChildren;
    final List<UsageCall> primary;
    if (storage case final SessionUsageStorage sharded) {
      if (_sessionCalls[session] case final cached?) {
        _touch(_sessionCalls, session, cached, _maxCachedSessionCalls);
        primary = List.of(cached);
      } else {
        final existing = _readingSessionCalls[session];
        if (existing != null) {
          primary = List.of(await existing);
        } else {
          final future = _loadSessionShard(sharded, session, costOnly: false)
              .whenComplete(() {
                _readingSessionCalls.remove(session);
                if (!_readingSessionCosts.containsKey(session)) {
                  _sessionInflight.remove(session);
                }
              });
          _readingSessionCalls[session] = future;
          primary = List.of(await future);
        }
      }
    } else {
      final index = await _sessions();
      final days = index[session]?.toList() ?? <String>[];
      if (extra != null) {
        for (final child in extra) {
          for (final day in index[child] ?? const <String>{}) {
            if (!days.contains(day)) days.add(day);
          }
        }
      }
      final calls = await _readDays(days..sort());
      primary = [
        for (final call in calls)
          if (call.session == session || call.parentSessionId == session)
            call
          else if (call.session case final child?
              when resolveParentSession(child) == session ||
                  (extra?.contains(child) ?? false))
            call.withAttribution(
              parentSessionId: session,
              workerId: call.workerId ?? child,
            ),
      ]..sort((a, b) => a.at.compareTo(b.at));
      return primary;
    }
    if (extra == null || extra.isEmpty) return primary;
    final merged = List<UsageCall>.of(primary);
    for (final child in extra) {
      if (visited.contains(child)) continue;
      final childCalls = await _ofSession(child, visited: visited);
      for (final c in childCalls) {
        if (c.parentSessionId != session && c.session == child) {
          merged.add(
            c.withAttribution(
              parentSessionId: session,
              workerId: c.workerId ?? child,
            ),
          );
        }
      }
    }
    merged.sort((a, b) => a.at.compareTo(b.at));
    return merged;
  }

  /// Lightweight pricing/token projection of [session]'s calls for turn-cost
  /// calculation (`turnCostsOf`), avoiding full context (`cx`) decoding and
  /// day-file scans on cold start.
  Future<List<UsageCall>> ofSessionCosts(
    String session, {
    Set<String>? childSessionIds,
  }) => _ofSessionCosts(
    session,
    childSessionIds: childSessionIds,
    visited: <String>{},
  );

  Future<List<UsageCall>> _ofSessionCosts(
    String session, {
    Set<String>? childSessionIds,
    required Set<String> visited,
  }) async {
    if (!visited.add(session)) return const [];
    final combinedChildren = <String>{
      ...resolveChildSessions(session),
      if (childSessionIds != null)
        for (final id in childSessionIds)
          if (id.trim().isNotEmpty && id != session) id.trim(),
    }..removeAll(visited);
    final extra = combinedChildren.isEmpty ? null : combinedChildren;
    final List<UsageCall> primary;
    if (_sessionCalls[session] case final cached?) {
      _touch(_sessionCalls, session, cached, _maxCachedSessionCalls);
      primary = List.of(cached);
    } else if (_sessionCosts[session] case final cached?) {
      _touch(_sessionCosts, session, cached, _maxCachedSessionCosts);
      primary = List.of(cached);
    } else if (storage case final SessionUsageStorage sharded) {
      final existing = _readingSessionCosts[session];
      if (existing != null) {
        primary = List.of(await existing);
      } else {
        final future = _loadSessionShard(sharded, session, costOnly: true)
            .whenComplete(() {
              _readingSessionCosts.remove(session);
              if (!_readingSessionCalls.containsKey(session)) {
                _sessionInflight.remove(session);
              }
            });
        _readingSessionCosts[session] = future;
        primary = List.of(await future);
      }
    } else {
      return _ofSession(
        session,
        childSessionIds: extra,
        visited: Set.of(visited)..remove(session),
      );
    }
    if (extra == null || extra.isEmpty) return primary;
    final merged = List<UsageCall>.of(primary);
    for (final child in extra) {
      if (visited.contains(child)) continue;
      final childCalls = await _ofSessionCosts(child, visited: visited);
      for (final c in childCalls) {
        if (c.parentSessionId != session && c.session == child) {
          merged.add(
            c.withAttribution(
              parentSessionId: session,
              workerId: c.workerId ?? child,
            ),
          );
        }
      }
    }
    merged.sort((a, b) => a.at.compareTo(b.at));
    return merged;
  }

  Future<List<UsageCall>> _loadSessionShard(
    SessionUsageStorage sharded,
    String session, {
    required bool costOnly,
  }) async {
    final clearedBefore = _clearedVersion;
    await _sessions();
    await flushAsync();
    if (_clearedVersion != clearedBefore) {
      return const [];
    }
    final days = _index?[session]?.toList() ?? <String>[];
    if (days.isEmpty) return const [];
    final inflight = _sessionInflight[session] ??= <UsageCall>[];
    final before = inflight.length;
    final loaded = costOnly
        ? await sharded.readSessionCosts(
            session,
            days..sort(),
            today: dayOf(_clock()),
          )
        : await sharded.readSession(
            session,
            days..sort(),
            today: dayOf(_clock()),
          );
    if (_clearedVersion != clearedBefore) {
      return const [];
    }
    final merged = List<UsageCall>.of(loaded);
    if (inflight.length > before) {
      merged.addAll(inflight.skip(before));
    }
    if (!costOnly) {
      _touch(_sessionCalls, session, merged, _maxCachedSessionCalls);
      _touch(
        _sessionCosts,
        session,
        List<UsageCall>.of(merged),
        _maxCachedSessionCosts,
      );
    } else if (!_sessionCalls.containsKey(session)) {
      _touch(_sessionCosts, session, merged, _maxCachedSessionCosts);
    }
    return merged;
  }

  static void _touch<T>(Map<String, T> cache, String key, T value, int max) {
    cache
      ..remove(key)
      ..[key] = value;
    while (cache.length > max) {
      cache.remove(cache.keys.first);
    }
  }

  /// [call]'s trace, where one was kept.
  Future<UsageTrace?> traceOf(UsageCall call) async {
    final id = call.traceId;
    if (id == null) return null;
    return storage.readTrace(dayOf(call.at), id);
  }

  Future<UsageSpace> space() async {
    await flushAsync();
    final sizes = await storage.sizes();
    final traces = await storage.traceSizes();
    final days = {...sizes.keys, ...traces.keys}.toList()..sort();
    final traceBytes = traces.values.fold(0, (sum, t) => sum + t.bytes);
    return (
      bytes: sizes.values.fold(0, (sum, size) => sum + size) + traceBytes,
      days: days.length,
      oldest: days.firstOrNull,
      traceBytes: traceBytes,
      traces: traces.values.fold(0, (sum, t) => sum + t.count),
    );
  }

  // --- Deleting -------------------------------------------------------------

  /// Deletes the calls [spec] picks; how many days' files changed.
  Future<int> clear(UsageClearSpec spec) async {
    await flushAsync();
    // The index whole, as it is kept again without what goes.
    await _sessions();
    final first = spec.from == null ? null : dayOf(spec.from!);
    final last = spec.until == null ? null : dayOf(spec.until!);
    var changed = 0;
    final days = {
      ...await storage.days(),
      ...(await storage.traceSizes()).keys,
    }.toList()..sort();
    final touchedDays = <String>{};
    final childSessions = spec.session == null
        ? const <String>{}
        : resolveChildSessions(spec.session!);
    final relatedSessions = <String>{
      if (spec.session case final s?) ...[
        s,
        ...childSessions,
        ?resolveParentSession(s),
      ],
    };
    final clearedIndexTargets = <String>{
      if (spec.session case final s?) ...[s, ...childSessions],
    };
    for (final day in days) {
      if (first != null && day.compareTo(first) < 0) continue;
      if (last != null && day.compareTo(last) > 0) continue;
      final start = parseDay(day);
      final whole =
          spec.byDay &&
          start != null &&
          (spec.from == null || !start.isBefore(spec.from!)) &&
          (spec.until == null ||
              !start.add(const Duration(days: 1)).isAfter(spec.until!));
      if (whole) {
        await storage.delete(day);
        await storage.deleteTraces(day);
        touchedDays.add(day);
        changed++;
      } else {
        // The calls' traces go with them.
        final traces = <String>{};
        final dropped = await storage.rewrite(day, (call) {
          final drop = spec.matches(call, childSessions: childSessions);
          if (drop) {
            if (call.traceId != null) traces.add(call.traceId!);
            if (spec.session case final s?) {
              if (call.session case final sid?) {
                relatedSessions.add(sid);
                if (call.parentSessionId == s ||
                    sid == s ||
                    childSessions.contains(sid)) {
                  clearedIndexTargets.add(sid);
                }
              }
              if (call.parentSessionId case final psid?) {
                relatedSessions.add(psid);
              }
            }
          }
          return drop;
        });
        if (traces.isNotEmpty) await storage.deleteTraces(day, traces);
        if (dropped > 0) {
          touchedDays.add(day);
          changed++;
        }
      }
      _decoded.remove(day);
      _live.remove(day);
      _liveLoaded.remove(day);
      if (whole) _forgetDay(day);
    }
    if (storage case final SessionUsageStorage sharded) {
      if (spec.session != null) {
        for (final target in relatedSessions) {
          await sharded.invalidateSessions(session: target);
        }
      } else if (spec.from == null &&
          spec.until == null &&
          spec.providers.isEmpty &&
          spec.models.isEmpty) {
        await sharded.invalidateSessions();
      } else if (touchedDays.isNotEmpty) {
        await sharded.invalidateSessions(days: touchedDays);
      }
    }
    if (spec.session != null) {
      for (final target in relatedSessions) {
        _sessionCalls.remove(target);
        _sessionCosts.remove(target);
        _sessionInflight.remove(target);
        _sessionShapesEmitted.removeWhere((k) => k.startsWith('$target/'));
      }
    } else {
      _sessionCalls.clear();
      _sessionCosts.clear();
      _sessionInflight.clear();
      _sessionShapesEmitted.clear();
    }
    _shapeLinesByDay.clear();
    // A conversation's own calls (and its rolled-up children's) all gone:
    // none of them are kept. Never drop a surviving parent's index entry when
    // only a child worker was cleared.
    if (spec.session != null &&
        spec.providers.isEmpty &&
        spec.models.isEmpty &&
        spec.from == null &&
        spec.until == null) {
      for (final target in clearedIndexTargets) {
        if (_index?.remove(target) != null) _indexChanged = true;
      }
    }
    _labeled.clear();
    _titles.clear();
    _changed();
    _clearedVersion = _version;
    _sessionVersions.clear();
    await flushAsync();
    if (!_disposed) notifyListeners();
    return changed;
  }

  /// The index without [day]: its file deleted.
  void _forgetDay(String day) {
    final index = _index;
    if (index == null) return;
    for (final days in index.values) {
      if (days.remove(day)) _indexChanged = true;
    }
    index.removeWhere((_, days) => days.isEmpty);
  }

  /// Deletes the traces alone, the calls kept: all, or those before
  /// [until].
  Future<void> clearTraces({DateTime? until}) async {
    final last = until == null ? null : dayOf(until);
    for (final day in (await storage.traceSizes()).keys) {
      if (last == null || day.compareTo(last) < 0) {
        await storage.deleteTraces(day);
      }
    }
    _changed();
    notifyListeners();
  }

  /// Deletes the days kept longer than [retentionDays].
  Future<void> prune() async {
    if (retentionDays <= 0) return;
    final now = _clock();
    final before = DateTime(now.year, now.month, now.day - retentionDays + 1);
    final days = {
      ...await storage.days(),
      ...(await storage.traceSizes()).keys,
    }.toList()..sort();
    if (days.isEmpty || days.first.compareTo(dayOf(before)) >= 0) return;
    await clear(UsageClearSpec(until: before));
  }
}
