import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:baocode/base/quiet_view.dart';
import 'package:baocode/diagnostics/frame_watch.dart';
import 'package:baocode/diagnostics/hang_watch.dart';
import 'package:baocode/platform/event_log.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Small extends StatelessWidget {
  const _Small();

  @override
  Widget build(BuildContext context) => const SizedBox(width: 10, height: 10);
}

class _Row extends StatelessWidget {
  const _Row(this.n);

  final int n;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(1), child: Text('row $n'));
}

class _HeavyPage extends StatelessWidget {
  const _HeavyPage(this.rows);

  final int rows;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Column(children: [for (var i = 0; i < rows; i++) _Row(i)]),
  );
}

Widget _app(int rows) => Directionality(
  textDirection: TextDirection.ltr,
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Column(children: [_Small(), _Small()]),
      Expanded(child: _HeavyPage(rows)),
    ],
  ),
);

void main() {
  testWidgets('names the page that holds most of the tree, and its rows', (
    tester,
  ) async {
    await tester.pumpWidget(_app(3000));
    final text = FrameWatch.heaviest(tester.binding.rootElement!);
    expect(text, contains('_HeavyPage'));
    expect(text, contains(': Column, '));
    expect(text, contains('in 3000 children (_Row ×3000 '));
    // Nothing else beside them.
    expect(text, isNot(contains('…')));
  });

  testWidgets('keeps the closest names over it', (tester) async {
    await tester.pumpWidget(_app(3000));
    final text = FrameWatch.heaviest(tester.binding.rootElement!, names: 1);
    expect(text, matches(RegExp(r', under [^>:]+: Column, ')));
  });

  testWidgets('a slow line tells the counts, after the chats', (tester) async {
    await tester.pumpWidget(_app(3));
    final chat = Object(), app = Object();
    FrameWatch.notes[chat] = () => '12 items';
    FrameWatch.counts[app] = () => '700 agents, 20 projects, 4 bots';
    addTearDown(() {
      FrameWatch.notes.remove(chat);
      FrameWatch.counts.remove(app);
    });
    expect(
      FrameWatch.describeState(),
      contains('chats 12 items; 700 agents, 20 projects, 4 bots; '),
    );
  });

  testWidgets('a tree of 80,000 elements, walked in a few milliseconds', (
    tester,
  ) async {
    await tester.pumpWidget(_app(20000));
    final root = tester.binding.rootElement!;
    final watch = Stopwatch()..start();
    final text = FrameWatch.heaviest(root);
    watch.stop();
    // ignore: avoid_print
    print('${watch.elapsedMilliseconds} ms: $text');
    expect(text, contains('_Row ×20000'));
  });

  group('PresentStallTracker', () {
    const s = Duration.microsecondsPerSecond;

    test('arms only at minSubmitted, gives full threshold after a late second '
        'frame, confirms before reporting, and reports recovery on '
        'FrameTiming', () {
      final tracker = PresentStallTracker(
        threshold: const Duration(seconds: 4),
        confirmWindow: const Duration(milliseconds: 300),
        minSubmitted: 2,
        cooldown: const Duration(seconds: 30),
      )..setActive(true);

      // Single isolated frame does not arm or schedule any check.
      tracker.onSceneSubmitted(0);
      expect(tracker.isArmed, isFalse);
      expect(tracker.remainingUntilCheck(0), isNull);
      expect(tracker.check(20 * s), isNull);
      expect(tracker.isStalled, isFalse);

      // A second frame arriving 20s later arms at t=20s instead of
      // immediately firing a false 20s stall.
      tracker.onSceneSubmitted(20 * s);
      expect(tracker.isArmed, isTrue);
      expect(tracker.check(20 * s), isNull);
      expect(tracker.check(23 * s), isNull);
      expect(tracker.remainingUntilCheck(21 * s), const Duration(seconds: 3));

      // First check after threshold enters confirmation window instead of
      // firing immediately.
      expect(tracker.check(24 * s), isNull);
      expect(tracker.isConfirming, isTrue);
      expect(tracker.isStalled, isFalse);
      expect(
        tracker.remainingUntilCheck(24 * s),
        const Duration(milliseconds: 300),
      );
      expect(tracker.check(24 * s + 200000), isNull);

      // Once confirmation window elapses with no FrameTiming, stall triggers.
      final stall = tracker.check(24 * s + 300000);
      expect(stall, isNotNull);
      expect(stall!.stalled, const Duration(seconds: 4, milliseconds: 300));
      expect(stall.submitted, 2);
      expect(tracker.isConfirming, isFalse);
      expect(tracker.isStalled, isTrue);

      // Cooldown prevents duplicate reports until 30s pass.
      tracker.onSceneSubmitted(29 * s);
      expect(tracker.check(29 * s), isNull);
      expect(
        tracker.remainingUntilCheck(29 * s),
        const Duration(seconds: 25, milliseconds: 300),
      );

      final second = tracker.check(54 * s + 300000);
      expect(second, isNotNull);
      expect(second!.stalled, const Duration(seconds: 34, milliseconds: 300));
      expect(second.submitted, 3);

      // Receiving a FrameTiming clears stall and reports total stalled time.
      expect(tracker.onFrameTiming(55 * s), const Duration(seconds: 35));
      expect(tracker.isStalled, isFalse);
      expect(tracker.isConfirming, isFalse);
      expect(tracker.isArmed, isFalse);
      expect(tracker.pendingSubmitted, 0);
      expect(tracker.onFrameTiming(56 * s), isNull);
    });

    test('UI long-block wake gives a full confirmWindow anchored at wake time '
        'so late queued FrameTiming cancels false alarm', () {
      final tracker = PresentStallTracker(
        threshold: const Duration(seconds: 4),
        confirmWindow: const Duration(milliseconds: 300),
        minSubmitted: 2,
      )..setActive(true);

      tracker
        ..onSceneSubmitted(0)
        ..onSceneSubmitted(16000);
      // Expired 4 s timer fires at t=25 s after a 25 s UI freeze.
      expect(tracker.check(25 * s), isNull);
      expect(tracker.isConfirming, isTrue);
      expect(tracker.isStalled, isFalse);
      expect(
        tracker.remainingUntilCheck(25 * s),
        const Duration(milliseconds: 300),
      );
      // Queued FrameTiming arrives 2 ms later and cancels cleanly.
      expect(tracker.onFrameTiming(25 * s + 2000), isNull);
      expect(tracker.isConfirming, isFalse);
      expect(tracker.isArmed, isFalse);
      expect(tracker.pendingSubmitted, 0);
      expect(tracker.check(26 * s), isNull);
    });

    test('clears pending state when inactive and respects maxReports', () {
      final tracker = PresentStallTracker(
        threshold: const Duration(seconds: 4),
        confirmWindow: Duration.zero,
        minSubmitted: 2,
        cooldown: const Duration(seconds: 10),
        maxReports: 1,
      )..setActive(true);

      tracker
        ..onSceneSubmitted(0)
        ..onSceneSubmitted(1 * s);
      expect(tracker.check(4 * s), isNull);

      // Leaving active resets pending frames so unfocused periods never fire.
      tracker.setActive(false);
      expect(tracker.isArmed, isFalse);
      expect(tracker.pendingSubmitted, 0);
      tracker.onSceneSubmitted(10 * s);
      expect(tracker.pendingSubmitted, 0);

      tracker
        ..setActive(true)
        ..onSceneSubmitted(20 * s)
        ..onSceneSubmitted(21 * s);
      expect(tracker.check(24 * s), isNull);
      expect(tracker.check(25 * s), isNotNull);
      expect(tracker.canReportMore, isFalse);
      expect(tracker.check(40 * s), isNull);
      expect(tracker.remainingUntilCheck(40 * s), isNull);
    });

    test('clears confirmation state when inactive', () {
      final tracker = PresentStallTracker(
        threshold: const Duration(seconds: 4),
        confirmWindow: const Duration(milliseconds: 300),
        minSubmitted: 2,
      )..setActive(true);

      tracker
        ..onSceneSubmitted(0)
        ..onSceneSubmitted(1 * s);
      expect(tracker.check(5 * s), isNull);
      expect(tracker.isConfirming, isTrue);

      tracker.setActive(false);
      expect(tracker.isConfirming, isFalse);
      expect(tracker.isArmed, isFalse);
    });
  });

  group('SlowRasterProbe', () {
    const ms = Duration.microsecondsPerMillisecond;

    test('triggers at >= 1800ms and respects cooldown', () {
      final probe = SlowRasterProbe();
      expect(probe.shouldProbe(1799 * ms, 0), isFalse);
      expect(probe.shouldProbe(1800 * ms, 1 * ms), isTrue);
      expect(probe.shouldProbe(4186 * ms, 5000 * ms), isFalse);
      expect(probe.shouldProbe(4186 * ms, 10001 * ms), isTrue);
    });
  });

  group('FrameWatch channel integration', () {
    const s = Duration.microsecondsPerSecond;

    FrameTiming fakeTiming({required int rasterMs, int buildMs = 10}) {
      const start = 1000000;
      return FrameTiming(
        vsyncStart: start,
        buildStart: start,
        buildFinish: start + buildMs * 1000,
        rasterStart: start + buildMs * 1000,
        rasterFinish: start + (buildMs + rasterMs) * 1000,
        rasterFinishWallTime: start + (buildMs + rasterMs) * 1000,
      );
    }

    testWidgets('long UI block recovery skips resync, real stall triggers '
        'presentStall and FrameTiming sends cancelResync once', (tester) async {
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(logsChannel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'presentStall' => true,
          'probeGpu' => 'ok',
          _ => null,
        };
      });
      final folder = Directory.systemTemp.createTempSync('frame_watch_int');
      EventLog.current = EventLog(folder.path);
      var now = 0;
      final watch = FrameWatch.forTesting(clockMicros: () => now);
      addTearDown(() {
        watch.debugDispose();
        messenger.setMockMethodCallHandler(logsChannel, null);
        EventLog.current?.close();
        EventLog.current = null;
        folder.deleteSync(recursive: true);
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        // Scenario 1: long UI freeze wakes up, expired check enters confirm
        // window, then FrameTiming arrives 2 ms later -> zero presentStall calls.
        watch.debugSceneSubmitted(0);
        now = 16000;
        watch.debugSceneSubmitted(0);
        now = 25 * s;
        watch.debugCheckPresentStall();
        expect(calls, isEmpty);
        now = 25 * s + 2000;
        watch.debugTimings([fakeTiming(rasterMs: 12)]);
        await tester.pump();
        expect(calls, isEmpty);

        // Scenario 2: real stall passes confirm window -> triggers presentStall,
        // then arriving FrameTiming immediately sends cancelResync exactly once.
        now = 30 * s;
        watch.debugSceneSubmitted(0);
        now = 30 * s + 16000;
        watch.debugSceneSubmitted(0);
        now = 34 * s + 16000;
        watch.debugCheckPresentStall();
        expect(calls, isEmpty);
        now = 34 * s + 316000;
        watch.debugCheckPresentStall();
        await tester.pump();
        expect(calls.map((c) => c.method).toList(), ['presentStall']);

        now = 35 * s;
        watch.debugTimings([fakeTiming(rasterMs: 16)]);
        await tester.pump();
        expect(calls.map((c) => c.method).toList(), [
          'presentStall',
          'cancelResync',
        ]);

        // Subsequent normal frames do not resend cancelResync.
        now = 35 * s + 16000;
        watch.debugTimings([fakeTiming(rasterMs: 16)]);
        await tester.pump();
        expect(calls.map((c) => c.method).toList(), [
          'presentStall',
          'cancelResync',
        ]);

        // Scenario 3: raster > 1800ms triggers probeGpu with cooldown.
        now = 40 * s;
        watch.debugTimings([fakeTiming(rasterMs: 4186)]);
        await tester.pump();
        expect(calls.last.method, 'probeGpu');
        expect((calls.last.arguments as Map)['reason'], 'raster 4186 ms');

        final countAfterProbe = calls.length;
        now = 42 * s;
        watch.debugTimings([fakeTiming(rasterMs: 2500)]);
        await tester.pump();
        expect(calls, hasLength(countAfterProbe));

        now = 51 * s;
        watch.debugTimings([fakeTiming(rasterMs: 2100)]);
        await tester.pump();
        expect(calls, hasLength(countAfterProbe + 1));
        expect(calls.last.method, 'probeGpu');
      } finally {
        watch.debugDispose();
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  testWidgets('QuietView notifies onCompositeFrame only when shown and '
      'painting', (tester) async {
    final composited = <int>[];
    QuietView.onCompositeFrame = composited.add;
    addTearDown(() => QuietView.onCompositeFrame = null);

    final notifier = ValueNotifier<int>(0);
    addTearDown(notifier.dispose);
    Widget buildView({required bool shown}) => QuietView(
      view: tester.view,
      shown: shown,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder<int>(
          valueListenable: notifier,
          builder: (context, value, _) => Text('tick $value'),
        ),
      ),
    );

    // Hidden views (e.g. hidden chat or stash) never report submissions.
    await tester.pumpWidget(buildView(shown: false), wrapWithView: false);
    expect(composited, isEmpty);
    notifier.value = 1;
    await tester.pump();
    expect(composited, isEmpty);

    // Once shown, painting reports the viewId; idle pumps still skip.
    await tester.pumpWidget(buildView(shown: true), wrapWithView: false);
    notifier.value = 2;
    await tester.pump();
    expect(composited, [tester.view.viewId]);

    await tester.pump();
    expect(composited, [tester.view.viewId]);

    notifier.value = 3;
    await tester.pump();
    expect(composited, [tester.view.viewId, tester.view.viewId]);
  });
}
