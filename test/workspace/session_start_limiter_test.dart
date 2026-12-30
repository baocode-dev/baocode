import 'dart:async';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SessionStartLimiter', () {
    test('caps concurrent cold-starts at maxConcurrent=3 and staggers grants '
        'without delaying an uncontended single start', () async {
      final limiter = SessionStartLimiter(
        maxConcurrent: 3,
        staggerDelay: const Duration(milliseconds: 40),
      );
      addTearDown(limiter.dispose);

      // Single uncontended start enters immediately.
      final singleStart = DateTime.now();
      await limiter.run(() async {});
      expect(
        DateTime.now().difference(singleStart),
        lessThan(const Duration(milliseconds: 30)),
      );

      // Reset with fresh limiter for 10-way burst test.
      final burst = SessionStartLimiter(
        maxConcurrent: 3,
        staggerDelay: const Duration(milliseconds: 30),
      );
      addTearDown(burst.dispose);

      var active = 0;
      var peakActive = 0;
      final grantTimes = <DateTime>[];

      final results = await Future.wait([
        for (var i = 0; i < 10; i++)
          burst.run(() async {
            grantTimes.add(DateTime.now());
            active++;
            if (active > peakActive) peakActive = active;
            await Future<void>.delayed(const Duration(milliseconds: 80));
            active--;
            return i;
          }),
      ]);

      expect(results, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
      expect(peakActive, lessThanOrEqualTo(3));
      expect(peakActive, greaterThanOrEqualTo(2));
      expect(burst.activeCount, 0);
      expect(burst.queuedCount, 0);

      // First 3 grants must be staggered (total span >= ~50ms for 2 intervals).
      final firstThreeSpan = grantTimes[2].difference(grantTimes[0]);
      expect(
        firstThreeSpan,
        greaterThanOrEqualTo(const Duration(milliseconds: 45)),
      );
    });

    test('releases permits on exception so queued callers proceed without '
        'leaking or deadlocking', () async {
      final limiter = SessionStartLimiter(
        maxConcurrent: 3,
        staggerDelay: const Duration(milliseconds: 10),
      );
      addTearDown(limiter.dispose);

      final outcomes = await Future.wait([
        for (var i = 0; i < 10; i++)
          limiter
              .run(() async {
                await Future<void>.delayed(const Duration(milliseconds: 15));
                if (i < 3) throw StateError('boom-$i');
                return 'ok-$i';
              })
              .catchError((Object e) => 'err:$e'),
      ]);

      expect(outcomes.take(3), everyElement(startsWith('err:Bad state: boom')));
      expect(outcomes.skip(3), [for (var i = 3; i < 10; i++) 'ok-$i']);
      expect(limiter.activeCount, 0);
      expect(limiter.queuedCount, 0);
    });

    test(
      'dispose immediately fails queued waiters without deadlocking',
      () async {
        final limiter = SessionStartLimiter(
          maxConcurrent: 2,
          staggerDelay: const Duration(milliseconds: 20),
        );

        final gate = Completer<void>();
        final active1 = limiter.run(() => gate.future);
        final active2 = limiter.run(() => gate.future);
        final queued1 = limiter.run(() async => 'q1');
        final queued2 = limiter.run(() async => 'q2');

        for (var i = 0; i < 50 && limiter.activeCount < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(limiter.activeCount, 2);
        expect(limiter.queuedCount, 2);

        final q1Check = expectLater(queued1, throwsStateError);
        final q2Check = expectLater(queued2, throwsStateError);
        limiter.dispose();

        await q1Check;
        await q2Check;
        gate.complete();
        await active1;
        await active2;
      },
    );

    test(
      'does not freeze when injected monotonic clock steps backwards',
      () async {
        var now = const Duration(seconds: 100);
        final limiter = SessionStartLimiter(
          maxConcurrent: 3,
          staggerDelay: const Duration(seconds: 30),
          monotonicNow: () => now,
        );
        addTearDown(limiter.dispose);

        await limiter.run(() async {});
        // Simulate clock step backwards: negative elapsed must not schedule a
        // huge timer (`staggerDelay - elapsed`).
        now = const Duration(seconds: 50);
        final watch = Stopwatch()..start();
        await limiter
            .run(() async => 'ok')
            .timeout(const Duration(milliseconds: 500));
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 300)));
      },
    );
  });

  group('SessionTools session_new cold-start limiter', () {
    late Workspace workspace;
    late String app;
    late KernelDescriptor kernel;
    var launches = 0;

    setUp(() {
      launches = 0;
      SessionToolsSetting.current = () => true;
      app = Directory.systemTemp
          .createTempSync('session-start-limit')
          .resolveSymbolicLinksSync();
      kernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          kernel,
          context,
          start: (launch) async {
            launches++;
            return _FastTransport(
              await MockClaudeCodeTransport.start(launch),
              launch.resume ?? 'session-$launches',
            );
          },
        ),
      );
      workspace = Workspace(kernels: [kernel], projects: [Project('app', app)]);
      SessionTools.register(workspace);
    });

    tearDown(() {
      SessionTools.unregister();
      SessionToolsSetting.current = () => false;
      workspace.dispose();
      Directory(app).deleteSync(recursive: true);
    });

    Future<String> callSessionNew(String title) async {
      final answer = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'session_new',
          'arguments': {'text': 'task $title', 'title': title},
        },
      }, ClaudeSdkCall(cwd: app));
      final result = answer['result'] as Map;
      return ((result['content'] as List).single as Map)['text'] as String;
    }

    test(
      '10 concurrent session_new calls are staggered and all succeed',
      () async {
        final tracking = _ObservingLimiter(
          maxConcurrent: 3,
          staggerDelay: const Duration(milliseconds: 25),
        );
        SessionTools.setStartLimiterForTesting(tracking);

        final replies = await Future.wait([
          for (var i = 0; i < 10; i++) callSessionNew('Worker-$i'),
        ]);

        expect(replies, everyElement(startsWith('Started:')));
        expect(tracking.totalRuns, 10);
        expect(tracking.peakConcurrent, lessThanOrEqualTo(3));
        expect(tracking.activeCount, 0);
        expect(tracking.queuedCount, 0);
      },
    );

    test('SessionTools.unregister() invokes registered spawn cleanups exactly '
        'once for queued orchestrator session_new calls', () async {
      final cleaned = <String>[];
      final firstEntered = Completer<void>();
      final firstGate = Completer<void>();
      final bridge = _SpawnCleanupBridge(
        activeCwd: app,
        onRegisterCleanup: (name) => cleaned.add(name),
      );
      SessionTools.orchestratorBridge = bridge;
      addTearDown(() => SessionTools.orchestratorBridge = null);

      final limiter = _FirstBlockingLimiter(
        maxConcurrent: 1,
        staggerDelay: Duration.zero,
        firstEntered: firstEntered,
        firstGate: firstGate,
      );
      SessionTools.setStartLimiterForTesting(limiter);

      Future<Map<String, Object?>> callRaw(String name) =>
          ClaudeSdkTools.handle({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {
              'name': 'session_new',
              'arguments': {'text': 'task $name', 'name': name},
            },
          }, ClaudeSdkCall(cwd: app, sessionId: 'coord-1'));

      final worker1 = callRaw('Worker-1');
      await firstEntered.future;

      final worker2 = callRaw('Worker-2');
      final worker3 = callRaw('Worker-3');
      for (var i = 0; i < 50 && limiter.queuedCount < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(limiter.queuedCount, 2);

      // Unregistering while Worker-2 and Worker-3 are queued must fail them
      // promptly and run every registered spawn cleanup exactly once.
      SessionTools.unregister();
      firstGate.complete();

      final answers = await Future.wait([worker1, worker2, worker3])
          .timeout(const Duration(seconds: 5));

      expect(((answers[1]['result'] as Map)['isError']), isTrue);
      expect(((answers[2]['result'] as Map)['isError']), isTrue);
      expect(cleaned, containsAll(['Worker-1', 'Worker-2', 'Worker-3']));
      expect(cleaned.toSet().length, cleaned.length);
    });
  });
}

class _FirstBlockingLimiter extends SessionStartLimiter {
  _FirstBlockingLimiter({
    required super.maxConcurrent,
    required super.staggerDelay,
    required this.firstEntered,
    required this.firstGate,
  });

  final Completer<void> firstEntered;
  final Completer<void> firstGate;
  var _seenFirst = false;

  @override
  Future<T> run<T>(Future<T> Function() action) => super.run(() async {
    if (!_seenFirst) {
      _seenFirst = true;
      firstEntered.complete();
      await firstGate.future;
    }
    return action();
  });
}

class _SpawnCleanupBridge extends OrchestratorSessionBridge {
  _SpawnCleanupBridge({
    required this.activeCwd,
    required this.onRegisterCleanup,
  });

  final String activeCwd;
  final void Function(String assignedName) onRegisterCleanup;

  @override
  bool isOrchestratorActiveInCwd(String cwd) => cwd == activeCwd;

  @override
  bool isOrchestratorCoordinator(String? sessionId) => sessionId == 'coord-1';

  @override
  bool isOrchestratorMember(String? sessionId) => sessionId == 'coord-1';

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) => false;

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) => null;

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  @override
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? requestedName,
    String? brief,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
    bool fork = false,
    bool activateImplicit = false,
  }) async {
    final name = requestedName ?? 'worker';
    final plan = OrchestratorSpawnPlan(
      assignedName: name,
      agentId: 'claude-code',
      parentSessionId: callerSessionId,
      brief: brief ?? '',
    );
    SessionTools.registerSpawnCleanup(plan, () => onRegisterCleanup(name));
    return plan;
  }

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {}

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {}
}

class _ObservingLimiter extends SessionStartLimiter {
  _ObservingLimiter({
    required super.maxConcurrent,
    required super.staggerDelay,
  });

  int totalRuns = 0;
  int peakConcurrent = 0;

  @override
  Future<T> run<T>(Future<T> Function() action) => super.run(() async {
    totalRuns++;
    if (activeCount > peakConcurrent) peakConcurrent = activeCount;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return action();
  });
}

class _FastTransport implements ClaudeCodeTransport {
  _FastTransport(this._inner, this._id);

  final ClaudeCodeTransport _inner;
  final String _id;

  @override
  Stream<Map<String, Object?>> get messages => _inner.messages.map(
    (m) => m.containsKey('session_id') ? {...m, 'session_id': _id} : m,
  );

  @override
  void write(Map<String, Object?> message) => _inner.write(message);

  @override
  void close() => _inner.close();

  @override
  Future<void> get exited => _inner.exited;
}
