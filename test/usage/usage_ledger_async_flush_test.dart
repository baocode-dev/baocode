import 'dart:async';
import 'dart:io';

import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(
  DateTime at, {
  String session = 's1',
  int input = 100,
  UsageContext? context,
}) => UsageCall(
  at: at,
  duration: const Duration(milliseconds: 250),
  status: 200,
  provider: 'gw',
  model: 'gpt-5',
  session: session,
  input: input,
  output: 10,
  context: context,
);

void main() {
  group('UsageLedger async flush', () {
    test('flushAsync persists day lines, session shards, context shapes, and merges existing index off-isolate', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-flush-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final files = UsageFiles(dir.path);
      files.writeIndex({
        'v': 1,
        's': {
          'older': ['2026-10-01'],
        },
      });

      final shape = UsageShape(
        tools: const {'Read': 300, 'mcp__gh__search': 120},
        skills: const {'dataviz': 80},
      );
      final ctx = UsageContext(
        tools: 300,
        mcp: 120,
        skills: 80,
        user: 400,
        detail: UsageContextDetail(shape: shape, results: const {'Read': 50}),
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(files, clock: () => now);
      addTearDown(ledger.dispose);

      ledger.record(_call(now, session: 's1', input: 111, context: ctx));
      await ledger.flushAsync();

      // Materialize shard on disk, then record a second call and flush again.
      final cold1 = UsageLedger(UsageFiles(dir.path), clock: () => now);
      addTearDown(cold1.dispose);
      final firstLoaded = await cold1.ofSession('s1');
      expect(firstLoaded.map((c) => c.input), [111]);
      expect(firstLoaded.single.context?.detail?.shape?.tools, {
        'Read': 300,
        'mcp__gh__search': 120,
      });

      ledger.record(
        _call(
          now.add(const Duration(seconds: 10)),
          session: 's1',
          input: 222,
          context: ctx,
        ),
      );
      await ledger.flushAsync();

      final index = await files.readIndex();
      final sessions = index?['s'] as Map<Object?, Object?>?;
      expect(sessions?['older'], ['2026-10-01']);
      expect(sessions?['s1'], ['2026-11-01']);

      final cold2 = UsageLedger(UsageFiles(dir.path), clock: () => now);
      addTearDown(cold2.dispose);
      final loaded = await cold2.ofSession('s1');
      expect(loaded.map((c) => c.input), [111, 222]);
      expect(loaded.last.context?.detail?.results, {'Read': 50});
      expect((await cold2.ofSessionCosts('s1')).map((c) => c.input), [
        111,
        222,
      ]);
    });

    test('periodic timer flushes via flushBatch without synchronous disk calls on the UI isolate', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-timer-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final flushed = Completer<void>();
      final spy = _BlockingSessionStorage(
        UsageFiles(dir.path),
        onFlushBatchDone: (_) {
          if (!flushed.isCompleted) flushed.complete();
        },
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(spy, clock: () => now);
      addTearDown(ledger.dispose);

      ledger.record(_call(now, session: 's1', input: 456));
      await flushed.future.timeout(const Duration(seconds: 5));

      expect(spy.flushBatches, 1);
      expect(spy.syncCalls, 0);

      final cold = UsageLedger(UsageFiles(dir.path), clock: () => now);
      addTearDown(cold.dispose);
      expect((await cold.ofSession('s1')).map((c) => c.input), [456]);
    });

    test('serializes overlapping flushes and drains records added in flight before reads', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-race-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      final spy = _BlockingSessionStorage(
        UsageFiles(dir.path),
        onFlushBatch: (attempt) async {
          if (attempt == 1) {
            firstStarted.complete();
            await releaseFirst.future;
          }
        },
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(spy, clock: () => now);
      addTearDown(ledger.dispose);

      ledger.record(_call(now, session: 's1', input: 100));
      final firstFlush = ledger.flushAsync();
      await firstStarted.future;

      // While the first batch is in flight, record a second call and issue
      // reads that must wait until both batches are flushed in order.
      ledger.record(
        _call(now.add(const Duration(seconds: 5)), session: 's1', input: 200),
      );
      final sessionFuture = ledger.ofSession('s1');
      final rangeFuture = ledger.range();

      releaseFirst.complete();
      await firstFlush;

      final sessionCalls = await sessionFuture;
      final rangeCalls = await rangeFuture;
      expect(sessionCalls.map((c) => c.input), [100, 200]);
      expect(rangeCalls.map((c) => c.input), [100, 200]);
      expect(spy.maxConcurrentFlushes, 1);
      expect(spy.flushBatches, 2);
      expect(spy.syncCalls, 0);
    });

    test('sync flush and dispose during in-flight flushAsync do not race or overwrite newer index', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-dispose-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      final spy = _BlockingSessionStorage(
        UsageFiles(dir.path),
        onFlushBatch: (attempt) async {
          if (attempt == 1) {
            firstStarted.complete();
            await releaseFirst.future;
          }
        },
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(spy, clock: () => now);

      ledger.record(_call(now, session: 's1', input: 100));
      final firstFlush = ledger.flushAsync();
      await firstStarted.future;

      // Record a new session while batch 1 is in flight, then invoke sync
      // flush() and dispose(). Neither should write concurrently or clobber
      // index.json with batch 1's older snapshot.
      ledger.record(
        _call(now.add(const Duration(seconds: 5)), session: 's2', input: 200),
      );
      ledger.flush();
      ledger.dispose();
      expect(spy.syncCalls, 0);

      releaseFirst.complete();
      await firstFlush;

      expect(spy.maxConcurrentFlushes, 1);
      expect(spy.flushBatches, 2);

      final index = await UsageFiles(dir.path).readIndex();
      final sessions = index?['s'] as Map<Object?, Object?>?;
      expect(sessions?['s1'], ['2026-11-01']);
      expect(sessions?['s2'], ['2026-11-01']);

      final cold = UsageLedger(UsageFiles(dir.path), clock: () => now);
      addTearDown(cold.dispose);
      expect((await cold.ofSession('s1')).map((c) => c.input), [100]);
      expect((await cold.ofSession('s2')).map((c) => c.input), [200]);
    });

    test('flushAsync waits for in-flight readIndex started by hasCalls before writing index', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-idx-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final backing = UsageFiles(dir.path);
      backing.writeIndex({
        'v': 1,
        's': {
          'existing': ['2026-10-01'],
        },
      });
      final indexReadStarted = Completer<void>();
      final releaseIndexRead = Completer<void>();
      final spy = _BlockingSessionStorage(
        backing,
        onReadIndex: () async {
          if (!indexReadStarted.isCompleted) indexReadStarted.complete();
          await releaseIndexRead.future;
        },
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(spy, clock: () => now);
      addTearDown(ledger.dispose);

      expect(ledger.hasCalls('existing'), isFalse);
      await indexReadStarted.future;

      ledger.record(_call(now, session: 's1', input: 300));
      final flushFuture = ledger.flushAsync();
      await Future<void>.delayed(Duration.zero);
      expect(spy.flushBatches, 0);

      releaseIndexRead.complete();
      await flushFuture;

      final saved = await backing.readIndex();
      final sessions = saved?['s'] as Map<Object?, Object?>?;
      expect(sessions?['existing'], ['2026-10-01']);
      expect(sessions?['s1'], ['2026-11-01']);
      expect(spy.syncCalls, 0);
    });

    test('flushAsync and hasCalls recover cleanly when readIndex or flushBatch throws', () async {
      final dir = Directory.systemTemp.createTempSync('usage-async-err-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final backing = UsageFiles(dir.path);
      backing.writeIndex({
        'v': 1,
        's': {
          'existing': ['2026-10-01'],
        },
      });

      var failReadIndex = true;
      var syncThrowFlush = false;
      var readIndexAttempts = 0;
      final spy = _BlockingSessionStorage(
        backing,
        onReadIndex: () async {
          readIndexAttempts++;
          if (failReadIndex) throw StateError('transient readIndex failure');
        },
        beforeFlushBatch: (attempt) {
          if (syncThrowFlush) {
            syncThrowFlush = false;
            throw StateError('synchronous flushBatch failure');
          }
        },
      );

      final now = DateTime(2026, 11, 1, 12);
      final ledger = UsageLedger(spy, clock: () => now);
      addTearDown(ledger.dispose);

      // hasCalls recovers after readIndex failure and retries on next call.
      expect(ledger.hasCalls('existing'), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(readIndexAttempts, 1);

      // flushAsync exits cleanly (no infinite loop) when readIndex throws.
      ledger.record(_call(now, session: 's1', input: 10));
      await ledger.flushAsync().timeout(const Duration(seconds: 2));
      expect(readIndexAttempts, 2);
      expect(spy.flushBatches, 0);

      // Once readIndex succeeds, synchronous throw in flushBatch must not
      // leave _flushInFlight stuck in a spin loop.
      failReadIndex = false;
      syncThrowFlush = true;
      await ledger.flushAsync().timeout(const Duration(seconds: 2));
      expect(ledger.hasCalls('existing'), isTrue);

      // Subsequent record + flushAsync succeeds normally.
      ledger.record(
        _call(now.add(const Duration(seconds: 5)), session: 's1', input: 20),
      );
      await ledger.flushAsync().timeout(const Duration(seconds: 2));

      final cold = UsageLedger(UsageFiles(dir.path), clock: () => now);
      addTearDown(cold.dispose);
      expect((await cold.ofSession('s1')).map((c) => c.input), [20]);
    });
  });
}

class _BlockingSessionStorage implements UsageStorage, SessionUsageStorage {
  _BlockingSessionStorage(
    this._inner, {
    this.beforeFlushBatch,
    this.onFlushBatch,
    this.onFlushBatchDone,
    this.onReadIndex,
  });

  final UsageFiles _inner;
  final void Function(int attempt)? beforeFlushBatch;
  final Future<void> Function(int attempt)? onFlushBatch;
  final void Function(int attempt)? onFlushBatchDone;
  final Future<void> Function()? onReadIndex;

  int flushBatches = 0;
  int _activeFlushes = 0;
  int maxConcurrentFlushes = 0;
  int syncCalls = 0;

  @override
  Future<void> flushBatch(UsageFlushBatch batch) {
    final attempt = ++flushBatches;
    beforeFlushBatch?.call(attempt);
    return _runFlushBatch(attempt, batch);
  }

  Future<void> _runFlushBatch(int attempt, UsageFlushBatch batch) async {
    _activeFlushes++;
    if (_activeFlushes > maxConcurrentFlushes) {
      maxConcurrentFlushes = _activeFlushes;
    }
    try {
      await onFlushBatch?.call(attempt);
      await _inner.flushBatch(batch);
      onFlushBatchDone?.call(attempt);
    } finally {
      _activeFlushes--;
    }
  }

  @override
  Future<Map<String, Object?>?> readIndex() async {
    await onReadIndex?.call();
    return _inner.readIndex();
  }

  @override
  Map<String, Object?>? readIndexSync() {
    syncCalls++;
    return _inner.readIndexSync();
  }

  @override
  void append(String day, List<String> lines) {
    syncCalls++;
    _inner.append(day, lines);
  }

  @override
  ({int before, int after})? appendDayMeasured(String day, List<String> lines) {
    syncCalls++;
    return _inner.appendDayMeasured(day, lines);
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
    syncCalls++;
    _inner.appendSession(
      session,
      day: day,
      lines: lines,
      calls: calls,
      dayOffsetBefore: dayOffsetBefore,
      dayOffsetAfter: dayOffsetAfter,
    );
  }

  @override
  Future<List<String>> days() => _inner.days();

  @override
  Future<void> delete(String day) => _inner.delete(day);

  @override
  Future<void> deleteTraces(String day, [Set<String>? ids]) =>
      _inner.deleteTraces(day, ids);

  @override
  Future<void> invalidateSessions({String? session, Set<String>? days}) =>
      _inner.invalidateSessions(session: session, days: days);

  @override
  Future<List<UsageCall>> read(List<String> days) => _inner.read(days);

  @override
  Future<List<UsageCall>> readSession(
    String session,
    List<String> days, {
    required String today,
  }) => _inner.readSession(session, days, today: today);

  @override
  Future<List<UsageCall>> readSessionCosts(
    String session,
    List<String> days, {
    required String today,
  }) => _inner.readSessionCosts(session, days, today: today);

  @override
  Future<UsageTrace?> readTrace(String day, String id) =>
      _inner.readTrace(day, id);

  @override
  Future<int> rewrite(String day, bool Function(UsageCall call) drop) =>
      _inner.rewrite(day, drop);

  @override
  Future<Map<String, int>> sizes() => _inner.sizes();

  @override
  Future<Map<String, ({int bytes, int count})>> traceSizes() =>
      _inner.traceSizes();

  @override
  void writeIndex(Map<String, Object?> index) {
    syncCalls++;
    _inner.writeIndex(index);
  }

  @override
  void writeTrace(String day, String id, Map<String, Object?> trace) =>
      _inner.writeTrace(day, id, trace);
}
