import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(
  DateTime at, {
  String session = 's1',
  String provider = 'gw',
  String model = 'gpt-5',
  int input = 100,
  int output = 10,
  UsageContext? context,
}) => UsageCall(
  at: at,
  duration: const Duration(seconds: 1),
  firstToken: const Duration(milliseconds: 200),
  status: 200,
  provider: provider,
  providerName: provider.toUpperCase(),
  model: model,
  session: session,
  input: input,
  output: output,
  context: context ?? const UsageContext(system: 10, toolResult: 20),
);

UsageContext _richContext() => UsageContext(
  system: 120,
  tools: 80,
  toolResult: 40,
  detail: UsageContextDetail(
    shape: UsageShape(
      memory: const {'CLAUDE.md': 120},
      tools: const {'Read': 80},
    ),
  ),
);

class _SpyShardedStorage implements UsageStorage, SessionUsageStorage {
  final Map<String, List<String>> dayLines = {};
  Map<String, Object?>? index;

  int syncAppendCalls = 0;
  int syncAppendSessionCalls = 0;
  int syncReadIndexCalls = 0;
  int syncWriteIndexCalls = 0;
  int asyncReadIndexCalls = 0;
  int flushBatchCalls = 0;
  int readSessionCalls = 0;

  final List<UsageFlushBatch> recordedBatches = [];
  Future<UsageFlushResult> Function(UsageFlushBatch batch)? onFlushBatch;
  Future<Map<String, Object?>?> Function()? onReadIndex;
  Future<List<UsageCall>> Function(String session, List<String> days)?
  onReadSession;

  @override
  void append(String day, List<String> lines) {
    syncAppendCalls++;
    (dayLines[day] ??= []).addAll(lines);
  }

  @override
  ({int before, int after})? appendDayMeasured(String day, List<String> lines) {
    syncAppendCalls++;
    final existing = dayLines[day] ??= [];
    final before = existing.fold(0, (s, l) => s + utf8.encode(l).length + 1);
    existing.addAll(lines);
    final after = existing.fold(0, (s, l) => s + utf8.encode(l).length + 1);
    return (before: before, after: after);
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
    syncAppendSessionCalls++;
  }

  @override
  Future<UsageFlushResult> flushBatch(UsageFlushBatch batch) async {
    flushBatchCalls++;
    recordedBatches.add(batch);
    if (onFlushBatch != null) {
      return onFlushBatch!(batch);
    }
    applyBatch(batch);
    return (failedDays: const <String>{}, indexFailed: false);
  }

  void applyBatch(UsageFlushBatch batch, {Set<String> skipDays = const {}}) {
    for (final MapEntry(:key, :value) in batch.unwritten.entries) {
      if (skipDays.contains(key)) continue;
      (dayLines[key] ??= []).addAll(value);
    }
    if (batch.index case final nextIndex?) {
      index = nextIndex;
    }
  }

  @override
  Future<List<UsageCall>> read(List<String> days) async => [
    for (final day in days) ...decodeUsageLines(dayLines[day] ?? const []),
  ];

  @override
  Future<List<UsageCall>> readSession(
    String session,
    List<String> days, {
    required String today,
  }) async {
    readSessionCalls++;
    if (onReadSession != null) return onReadSession!(session, days);
    return [
      for (final day in days)
        for (final call in decodeUsageLines(dayLines[day] ?? const []))
          if (call.session == session) call,
    ];
  }

  @override
  Future<List<UsageCall>> readSessionCosts(
    String session,
    List<String> days, {
    required String today,
  }) => readSession(session, days, today: today);

  @override
  Future<List<String>> days() async => dayLines.keys.toList()..sort();

  @override
  Future<Map<String, int>> sizes() async => {
    for (final MapEntry(:key, :value) in dayLines.entries)
      key: value.fold(0, (s, l) => s + utf8.encode(l).length + 1),
  };

  @override
  Future<void> delete(String day) async => dayLines.remove(day);

  @override
  Future<int> rewrite(String day, bool Function(UsageCall call) drop) async {
    final kept = <String>[];
    var dropped = 0;
    for (final line in dayLines[day] ?? const <String>[]) {
      final call = UsageCall.decode(line);
      if (call != null && drop(call)) {
        dropped++;
      } else {
        kept.add(line);
      }
    }
    if (kept.isEmpty) {
      dayLines.remove(day);
    } else {
      dayLines[day] = kept;
    }
    return dropped;
  }

  @override
  Future<Map<String, Object?>?> readIndex() async {
    asyncReadIndexCalls++;
    if (onReadIndex != null) return onReadIndex!();
    return index;
  }

  @override
  Map<String, Object?>? readIndexSync() {
    syncReadIndexCalls++;
    return index;
  }

  @override
  void writeIndex(Map<String, Object?> index) {
    syncWriteIndexCalls++;
    this.index = index;
  }

  @override
  Future<void> invalidateSessions({String? session, Set<String>? days}) async {}

  @override
  void writeTrace(String day, String id, Map<String, Object?> trace) {}

  @override
  Future<UsageTrace?> readTrace(String day, String id) async => null;

  @override
  Future<Map<String, ({int bytes, int count})>> traceSizes() async => {};

  @override
  Future<void> deleteTraces(String day, [Set<String>? ids]) async {}
}

void main() {
  test('UsageFiles.flushBatch persists UsageContext and UsageShape off the UI '
      'isolate and updates existing session shards', () async {
    final dir = await Directory.systemTemp.createTemp('baocode_usage_async_');
    addTearDown(() => dir.delete(recursive: true));

    final day = DateTime(2026, 12, 28, 10);
    final files = UsageFiles(dir.path);
    final ledger = UsageLedger(files, clock: () => day);

    ledger.record(
      _call(day, session: 's1', input: 100, context: _richContext()),
    );
    await ledger.flushAsync();

    // Materialize session shard so the next flush updates it incrementally.
    final initial = await ledger.ofSession('s1');
    expect(initial, hasLength(1));
    expect(initial.single.context?.detail?.shape?.memory, {'CLAUDE.md': 120});

    // Record another call with the same shape and flush off-isolate.
    ledger.record(
      _call(
        day.add(const Duration(seconds: 5)),
        session: 's1',
        input: 250,
        context: _richContext(),
      ),
    );
    await ledger.flushAsync();

    // Cold ledger reads everything back intact from day files, shard, and index.
    final cold = UsageLedger(UsageFiles(dir.path), clock: () => day);
    final calls = await cold.ofSession('s1');
    expect(calls.map((c) => c.input), [100, 250]);
    expect(calls.last.context?.detail?.shape?.tools, {'Read': 80});
    expect(await cold.range(), hasLength(2));

    // No stray .tmp files left behind.
    final temps = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.tmp'));
    expect(temps, isEmpty);

    ledger.dispose();
    cold.dispose();
  });

  test('600ms periodic timer flushes via flushBatch with zero sync I/O on the '
      'UI isolate', () async {
    final storage = _SpyShardedStorage();
    final day = DateTime(2026, 12, 28, 12);
    final ledger = UsageLedger(storage, clock: () => day);
    addTearDown(ledger.dispose);

    ledger.record(_call(day, session: 's-timer', input: 42));
    await Future<void>.delayed(const Duration(milliseconds: 750));

    expect(storage.flushBatchCalls, 1);
    expect(storage.syncAppendCalls, 0);
    expect(storage.syncAppendSessionCalls, 0);
    expect(storage.syncReadIndexCalls, 0);
    expect(storage.syncWriteIndexCalls, 0);
    expect(storage.dayLines['2026-12-28'], hasLength(1));
    expect((storage.index?['s'] as Map?)?['s-timer'], ['2026-12-28']);
  });

  test('overlapping flushAsync calls serialize and drain records appended in '
      'flight', () async {
    final storage = _SpyShardedStorage();
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    var callNumber = 0;

    storage.onFlushBatch = (batch) async {
      callNumber++;
      if (callNumber == 1) {
        firstStarted.complete();
        await releaseFirst.future;
      }
      storage.applyBatch(batch);
      return (failedDays: const <String>{}, indexFailed: false);
    };

    final day = DateTime(2026, 12, 28, 13);
    final ledger = UsageLedger(storage, clock: () => day);
    addTearDown(ledger.dispose);

    ledger.record(_call(day, input: 1));
    final f1 = ledger.flushAsync();
    await firstStarted.future;

    // Second call recorded while the first batch is in flight.
    ledger.record(_call(day.add(const Duration(seconds: 1)), input: 2));
    final f2 = ledger.flushAsync();

    // Concurrent range() must also await the drain and observe both records.
    final rangeFuture = ledger.range();

    releaseFirst.complete();
    await Future.wait([f1, f2]);
    final ranged = await rangeFuture;

    expect(storage.flushBatchCalls, 2);
    expect(ranged.map((c) => c.input), [1, 2]);
    expect(storage.dayLines['2026-12-28'], hasLength(2));
  });

  test('sync flush() and dispose() during an in-flight flushAsync do not race '
      'or write a stale index', () async {
    final storage = _SpyShardedStorage();
    final started = Completer<void>();
    final release = Completer<void>();

    storage.onFlushBatch = (batch) async {
      if (!started.isCompleted) started.complete();
      await release.future;
      storage.applyBatch(batch);
      return (failedDays: const <String>{}, indexFailed: false);
    };

    final day = DateTime(2026, 12, 28, 14);
    final ledger = UsageLedger(storage, clock: () => day);

    ledger.record(_call(day, session: 's1', input: 10));
    final inflight = ledger.flushAsync();
    await started.future;

    ledger.record(_call(day, session: 's2', input: 20));
    // Must not perform synchronous writes while the isolate batch is running.
    ledger.flush();
    ledger.dispose();

    expect(storage.syncAppendCalls, 0);
    expect(storage.syncReadIndexCalls, 0);
    expect(storage.syncWriteIndexCalls, 0);

    release.complete();
    await inflight;

    expect(storage.dayLines['2026-12-28'], hasLength(2));
    expect((storage.index?['s'] as Map?)?.keys, containsAll(['s1', 's2']));
  });

  test('hasCalls() and flushAsync() deduplicate index load and preserve '
      'existing index entries', () async {
    final storage = _SpyShardedStorage()
      ..index = {
        'v': 1,
        's': {
          'old-session': ['2026-12-20'],
        },
      };
    final readStarted = Completer<void>();
    final releaseRead = Completer<void>();
    storage.onReadIndex = () async {
      readStarted.complete();
      await releaseRead.future;
      return storage.index;
    };

    final day = DateTime(2026, 12, 28, 15);
    final ledger = UsageLedger(storage, clock: () => day);
    addTearDown(ledger.dispose);

    // Trigger hasCalls() before index is loaded, then immediately record and flush.
    expect(ledger.hasCalls('old-session'), isFalse);
    await readStarted.future;

    ledger.record(_call(day, session: 'new-session', input: 9));
    final flushFuture = ledger.flushAsync();

    // Flush must not proceed to write index.json while readIndex is still in flight.
    await Future<void>.delayed(Duration.zero);
    expect(storage.flushBatchCalls, 0);
    expect(storage.asyncReadIndexCalls, 1);

    releaseRead.complete();
    await flushFuture;

    expect(storage.asyncReadIndexCalls, 1);
    final saved = storage.index?['s'] as Map?;
    expect(saved?['old-session'], ['2026-12-20']);
    expect(saved?['new-session'], ['2026-12-28']);
  });

  test('partial flush failure restores only failed days in order without '
      'spinning or duplicating succeeded days', () async {
    final storage = _SpyShardedStorage();
    final d1 = DateTime(2026, 12, 27, 9);
    final d2 = DateTime(2026, 12, 28, 9);
    var attempt = 0;

    storage.onFlushBatch = (batch) async {
      attempt++;
      if (attempt == 1) {
        storage.applyBatch(batch, skipDays: {'2026-12-27'});
        return (failedDays: {'2026-12-27'}, indexFailed: true);
      }
      storage.applyBatch(batch);
      return (failedDays: const <String>{}, indexFailed: false);
    };

    final ledger = UsageLedger(storage, clock: () => d2);
    addTearDown(ledger.dispose);

    ledger.record(_call(d1, input: 1));
    ledger.record(_call(d2, input: 2));
    await ledger.flushAsync();

    // Exits cleanly after one attempt (no spin loop).
    expect(attempt, 1);
    expect(storage.dayLines['2026-12-27'], isNull);
    expect(storage.dayLines['2026-12-28'], hasLength(1));

    // New call on the failed day must queue AFTER the restored call.
    ledger.record(_call(d1.add(const Duration(seconds: 5)), input: 3));
    await ledger.flushAsync();

    expect(attempt, 2);
    final d1Calls = decodeUsageLines(storage.dayLines['2026-12-27']!);
    final d2Calls = decodeUsageLines(storage.dayLines['2026-12-28']!);
    expect(d1Calls.map((c) => c.input), [1, 3]);
    expect(d2Calls.map((c) => c.input), [2]);
    expect((storage.index?['s'] as Map?)?['s1'], ['2026-12-27', '2026-12-28']);
  });

  test(
    'unexpected exception from flushBatch restores the whole batch safely',
    () async {
      final storage = _SpyShardedStorage();
      var shouldThrow = true;
      storage.onFlushBatch = (batch) async {
        if (shouldThrow) throw StateError('simulated disk error');
        storage.applyBatch(batch);
        return (failedDays: const <String>{}, indexFailed: false);
      };

      final day = DateTime(2026, 12, 28, 16);
      final ledger = UsageLedger(storage, clock: () => day);
      addTearDown(ledger.dispose);

      ledger.record(_call(day, input: 77));
      await ledger.flushAsync();
      expect(storage.dayLines['2026-12-28'], isNull);

      shouldThrow = false;
      await ledger.flushAsync();
      expect(
        decodeUsageLines(storage.dayLines['2026-12-28']!).map((c) => c.input),
        [77],
      );
    },
  );

  test('clear() invalidates caches and bumps version before awaiting final '
      'flush so concurrent shard loads stay empty', () async {
    final storage = _SpyShardedStorage();
    final readStarted = Completer<void>();
    final releaseRead = Completer<void>();
    final day = DateTime(2026, 12, 28, 17);
    final seed = _call(day, session: 's-clear', input: 55);

    storage.onReadSession = (session, days) async {
      readStarted.complete();
      await releaseRead.future;
      return [seed];
    };

    final ledger = UsageLedger(storage, clock: () => day);
    addTearDown(ledger.dispose);

    ledger.record(seed);
    await ledger.flushAsync();

    // Start a cold shard load that hangs before returning stale data.
    final loadFuture = ledger.ofSession('s-clear');
    await readStarted.future;

    // Clear removes the session and awaits flushAsync.
    await ledger.clear(UsageClearSpec(session: 's-clear'));

    // Now the stale shard read completes; it must NOT repopulate caches.
    releaseRead.complete();
    final staleResult = await loadFuture;
    expect(staleResult, isEmpty);

    storage.onReadSession = null;
    expect(await ledger.ofSession('s-clear'), isEmpty);
  });

  test('concurrent UsageFiles flushBatch with bySession and shard reads/costs '
      'preserve exact unique records without temp collisions', () async {
    final dir = await Directory.systemTemp.createTemp('baocode_usage_tmp_');
    addTearDown(() => dir.delete(recursive: true));

    final day = DateTime(2026, 12, 28, 18);
    final files = UsageFiles(dir.path);

    // Seed a call and pre-materialize shard so flushBatch hits appendSession
    // while readSession / readSessionCosts run concurrently in sibling isolates.
    final seed = _call(day, session: 's-par', input: 1);
    await files.flushBatch(
      UsageFlushBatch(
        unwritten: {
          '2026-12-28': [seed.encode()],
        },
        index: {
          'v': 1,
          's': {
            's-par': ['2026-12-28'],
          },
        },
      ),
    );
    expect(
      await files.readSession('s-par', const [
        '2026-12-28',
      ], today: '2026-12-28'),
      hasLength(1),
    );

    final pending = <Future<Object?>>[];
    for (var i = 0; i < 8; i++) {
      final call = _call(
        day.add(Duration(seconds: i + 1)),
        session: 's-par',
        input: i + 2,
      );
      final encoded = call.encode();
      pending.add(
        files.flushBatch(
          UsageFlushBatch(
            unwritten: {
              '2026-12-28': [encoded],
            },
            bySession: {
              '2026-12-28': {
                's-par': (lines: [encoded], calls: [call]),
              },
            },
            index: {
              'v': 1,
              's': {
                's-par': ['2026-12-28'],
                's-$i': ['2026-12-28'],
              },
            },
          ),
        ),
      );
      pending.add(
        files.readSession('s-par', const ['2026-12-28'], today: '2026-12-28'),
      );
      pending.add(
        files.readSessionCosts('s-par', const [
          '2026-12-28',
        ], today: '2026-12-28'),
      );
    }
    await Future.wait(pending);

    final expected = [1, 2, 3, 4, 5, 6, 7, 8, 9];
    final dayCalls = await files.read(const ['2026-12-28']);
    expect(dayCalls.map((c) => c.input).toList()..sort(), expected);
    final calls = await files.readSession('s-par', const [
      '2026-12-28',
    ], today: '2026-12-28');
    expect(calls.map((c) => c.input).toList()..sort(), expected);
    final costs = await files.readSessionCosts('s-par', const [
      '2026-12-28',
    ], today: '2026-12-28');
    expect(costs.map((c) => c.input).toList()..sort(), expected);
    final temps = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.tmp'));
    expect(temps, isEmpty);
  });

  test(
    'flushAsync clears _flushInFlight synchronously so a microtask right '
    'after completion starts a new flush instead of dropping writes',
    () async {
      final storage = _SpyShardedStorage();
      final day = DateTime(2026, 12, 28, 19);
      final ledger = UsageLedger(storage, clock: () => day);
      addTearDown(ledger.dispose);

      ledger.record(_call(day, input: 1));
      final first = ledger.flushAsync();
      Future<void>? second;
      // Immediately queued when the first flush future resolves (same microtask
      // turn as any `.whenComplete` hook would have raced against).
      scheduleMicrotask(() {
        ledger.record(_call(day.add(const Duration(seconds: 1)), input: 2));
        second = ledger.flushAsync();
      });

      await first;
      await second;

      expect(
        decodeUsageLines(storage.dayLines['2026-12-28']!).map((c) => c.input),
        [1, 2],
      );
    },
  );

  test('_loadSessionShard collects session days after flushAsync completes so '
      'cross-day records written during flush are included', () async {
    final storage = _SpyShardedStorage();
    final d1 = DateTime(2026, 12, 27, 10);
    final d2 = DateTime(2026, 12, 28, 10);
    final flushStarted = Completer<void>();
    final releaseFlush = Completer<void>();
    var batchNum = 0;

    storage.onFlushBatch = (batch) async {
      batchNum++;
      if (batchNum == 1) {
        flushStarted.complete();
        await releaseFlush.future;
      }
      storage.applyBatch(batch);
      return (failedDays: const <String>{}, indexFailed: false);
    };

    final ledger = UsageLedger(storage, clock: () => d2);
    addTearDown(ledger.dispose);

    ledger.record(_call(d1, session: 's-xday', input: 11));
    final initialFlush = ledger.flushAsync();
    await flushStarted.future;

    // Start loading s-xday while day 1 flush is in flight; record a day 2 call
    // before the flush finishes.
    final loadFuture = ledger.ofSession('s-xday');
    ledger.record(_call(d2, session: 's-xday', input: 22));
    releaseFlush.complete();

    await initialFlush;
    final loaded = await loadFuture;
    expect(loaded.map((c) => c.input), [11, 22]);
  });

  test('hasCalls swallows readIndex errors and flushAsync still persists day '
      'jsonl while keeping _indexChanged', () async {
    final storage = _SpyShardedStorage();
    var failIndex = true;
    storage.onReadIndex = () async {
      if (failIndex) throw StateError('corrupt index read');
      return {
        'v': 1,
        's': {
          'existing': ['2026-12-20'],
        },
      };
    };

    final day = DateTime(2026, 12, 28, 20);
    final ledger = UsageLedger(storage, clock: () => day);
    addTearDown(ledger.dispose);

    expect(ledger.hasCalls('existing'), isFalse);
    await Future<void>.delayed(Duration.zero);

    ledger.record(_call(day, session: 's-day', input: 88));
    await ledger.flushAsync();

    // Authoritative day file persisted even though readIndex failed; index kept
    // dirty and not overwritten.
    expect(
      decodeUsageLines(storage.dayLines['2026-12-28']!).map((c) => c.input),
      [88],
    );
    expect(storage.index, isNull);

    // Once readIndex recovers, the next flush merges and writes index.json.
    failIndex = false;
    await ledger.flushAsync();
    final saved = storage.index?['s'] as Map?;
    expect(saved?['existing'], ['2026-12-20']);
    expect(saved?['s-day'], ['2026-12-28']);
  });

  test(
    'clear does not throw if ledger is disposed while awaiting final flush',
    () async {
      final storage = _SpyShardedStorage();
      final flushStarted = Completer<void>();
      final releaseFlush = Completer<void>();
      storage.onFlushBatch = (batch) async {
        if (!flushStarted.isCompleted) flushStarted.complete();
        await releaseFlush.future;
        storage.applyBatch(batch);
        return (failedDays: const <String>{}, indexFailed: false);
      };

      final day = DateTime(2026, 12, 28, 21);
      final ledger = UsageLedger(storage, clock: () => day);
      ledger.record(_call(day, session: 's-disp', input: 5));
      final clearFuture = ledger.clear(UsageClearSpec(session: 's-disp'));
      await flushStarted.future;

      ledger.dispose();
      releaseFlush.complete();
      await expectLater(clearFuture, completes);
    },
  );
}
