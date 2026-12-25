import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingHost extends NoopOrchestratorHostDelegate {
  _RecordingHost({super.probes});

  final List<({String member, int seq, String text})> memberWakes = [];
  final List<({String from, String message, int? seq})> coordinatorWakes = [];
  final List<String> pausedMembers = [];
  final List<({String member, String? text})> resumedMembers = [];
  int coordinatorPauses = 0;
  final List<String?> coordinatorResumes = [];
  final List<String> stoppedMembers = [];
  int stopAllCalls = 0;
  int boardChanges = 0;

  @override
  Future<void> wakeMember({
    required OrchestratorMemberView member,
    required OrchestratorBoardMessage message,
  }) async {
    memberWakes.add((member: member.name, seq: message.seq, text: message.text));
  }

  @override
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  }) async {
    coordinatorWakes.add((from: from, message: message, seq: seq));
  }

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    pausedMembers.add(member.name);
  }

  @override
  Future<void> pauseCoordinator() async {
    coordinatorPauses++;
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    resumedMembers.add((member: member.name, text: text));
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    coordinatorResumes.add(text);
  }

  @override
  Future<void> stopMember(OrchestratorMemberView member) async {
    stoppedMembers.add(member.name);
  }

  @override
  void stopAllMembers() {
    stopAllCalls++;
  }

  @override
  void notifyBoardChanged() {
    boardChanges++;
  }
}

void main() {
  setUp(() {
    OrchestratorRuntimeRegistry.clear();
  });

  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  OrchestratorRuntime makeRuntime({
    _RecordingHost? host,
    OrchestratorBoardStore? store,
    String sessionId = 'coord-1',
    String cwd = '/repo',
  }) {
    final rt = OrchestratorRuntime(
      host: host ?? _RecordingHost(),
      boardStore:
          store ??
          OrchestratorBoardStore(storage: MemoryOrchestratorBoardStorage()),
      sessionId: sessionId,
      cwd: cwd,
    );
    addTearDown(rt.dispose);
    return rt;
  }

  test('enter/exit/reminders have zero confirmation gate and slim prompt', () async {
    final rt = makeRuntime();
    expect(rt.isEnabled, isFalse);
    expect(rt.buildCoordinatorReminder(), isNull);

    rt.enter();
    expect(rt.isEnabled, isTrue);
    final reminder = rt.buildCoordinatorReminder()!;
    expect(reminder, contains('no plan/confirm gate'));
    expect(reminder, contains('session_new'));
    expect(reminder, contains('board_post'));
    expect(reminder, contains('board_read'));
    expect(reminder, contains('session_models'));
    expect(reminder.length, lessThan(900));

    // Spawning is immediately valid with zero confirmation gate.
    expect(() => rt.validateSpawn(callerSessionId: 'coord-1'), returnsNormally);

    rt.exit();
    expect(rt.isEnabled, isFalse);
    expect(rt.buildCoordinatorReminder(), isNull);
    expect(rt.takeExitNote(), contains('exited BaoCode Orchestrator Mode'));
    expect(rt.takeExitNote(), isNull);
  });

  test('validateSpawn & validateFileEdit enforce coordinator-only and files_owned locks released on [done] or kill', () async {
    final rt = makeRuntime();
    rt.enter();

    await rt.recordSpawn(
      name: '后端',
      sessionId: 'w-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      filesOwned: const ['lib/api/'],
      brief: 'Implement API',
    );
    await rt.recordSpawn(
      name: '前端',
      sessionId: 'w-fe',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      filesOwned: const ['lib/ui/'],
      brief: 'Implement UI',
    );

    // Worker cannot spawn another worker.
    expect(
      () => rt.validateSpawn(callerSessionId: 'w-be'),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'coordinator_only',
        ),
      ),
    );

    // Overlapping files_owned blocked while 后端 holds write lock.
    expect(
      () => rt.validateSpawn(
        callerSessionId: 'coord-1',
        filesOwned: const ['lib/api/auth.dart'],
      ),
      throwsA(isA<OrchestratorOwnershipConflictException>()),
    );

    // Runtime edit check blocks 前端 from editing 后端's files (relative or absolute).
    expect(
      rt.validateFileEdit(workerSessionId: 'w-fe', filePath: 'lib/api/auth.dart'),
      contains('后端'),
    );
    expect(
      rt.validateFileEdit(
        workerSessionId: 'w-fe',
        filePath: '/repo/lib/api/auth.dart',
      ),
      contains('后端'),
    );
    // Editing own scope is permitted.
    expect(
      rt.validateFileEdit(
        workerSessionId: 'w-fe',
        filePath: '/repo/lib/ui/dock.dart',
      ),
      isNull,
    );

    // 后端 posts [done] -> immediately releases write lock!
    await rt.postMessage(from: '后端', text: '@指挥官 [done] API done');
    expect(rt.snapshot.memberByNameOrSession('后端')!.holdsWriteLock, isFalse);
    expect(
      () => rt.validateSpawn(
        callerSessionId: 'coord-1',
        filesOwned: const ['lib/api/auth.dart'],
      ),
      returnsNormally,
    );
    expect(
      rt.validateFileEdit(workerSessionId: 'w-fe', filePath: 'lib/api/auth.dart'),
      isNull,
    );

    // Killing 前端 releases its lock immediately too.
    await rt.recordKill('前端', reason: 'superseded');
    expect(rt.snapshot.memberByNameOrSession('前端')!.holdsWriteLock, isFalse);
    expect(
      () => rt.validateSpawn(
        callerSessionId: 'coord-1',
        filesOwned: const ['lib/ui/dock.dart'],
      ),
      returnsNormally,
    );
  });

  test('postMessage wakes mentioned targets, expands shards/@all, and closes on coordinator [done]', () async {
    final host = _RecordingHost(
      probes: const {
        'worker-1': OrchestratorLiveProbe(isOpen: true),
        'worker-2': OrchestratorLiveProbe(isOpen: true),
      },
    );
    final rt = makeRuntime(host: host);
    rt.enter();

    await rt.recordSpawn(
      name: 'worker-1',
      sessionId: 'w1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Slice 1',
    );
    await rt.recordSpawn(
      name: 'worker-2',
      sessionId: 'w2',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      brief: 'Slice 2',
    );

    // Shard mention wakes both worker-1 and worker-2.
    await rt.postMessage(from: '指挥官', text: '@worker sync up');
    expect(host.memberWakes.map((w) => w.member), ['worker-1', 'worker-2']);

    // Worker posting @指挥官 wakes coordinator, not itself.
    host.memberWakes.clear();
    await rt.postMessage(from: 'worker-1', text: '@指挥官 [done] slice 1 ready');
    expect(host.memberWakes, isEmpty);
    expect(host.coordinatorWakes, hasLength(1));
    expect(host.coordinatorWakes.first.from, 'worker-1');
    expect(rt.snapshot.closed, isFalse);

    // Coordinator posting [done] without @mentions closes the board.
    await rt.postMessage(from: '指挥官', text: '[done] All slices verified');
    expect(rt.snapshot.closed, isTrue);
  });

  test('pause/resume suppresses auto-wakes, preserves work, and clears on user direct message', () async {
    final host = _RecordingHost(
      probes: const {
        '前端': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        '后端': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      },
    );
    final rt = makeRuntime(host: host);
    rt.enter();

    await rt.recordSpawn(
      name: '前端',
      sessionId: 'w-fe',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'UI',
    );
    await rt.recordSpawn(
      name: '后端',
      sessionId: 'w-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      brief: 'API',
    );

    // Pause 前端.
    await rt.pauseMember('前端', reason: 'hold on');
    expect(host.pausedMembers, ['前端']);
    expect(rt.snapshot.memberByNameOrSession('前端')!.paused, isTrue);

    // @all skips paused 前端, wakes only 后端.
    await rt.postMessage(from: '指挥官', text: '@all check status');
    expect(host.memberWakes.map((w) => w.member), ['后端']);

    // Direct user message in 前端 clears its paused state automatically.
    await rt.clearPausedOnUserMessage(workerSessionId: 'w-fe');
    expect(rt.snapshot.memberByNameOrSession('前端')!.paused, isFalse);

    // Pause all pauses coordinator + both workers.
    await rt.pauseAll();
    expect(rt.snapshot.coordinatorPaused, isTrue);
    expect(rt.snapshot.pausedCount, 2);
    expect(host.coordinatorPauses, 1);

    // Worker post mentioning @指挥官 does not wake paused coordinator.
    host.coordinatorWakes.clear();
    await rt.postMessage(from: '后端', text: '@指挥官 need review');
    expect(host.coordinatorWakes, isEmpty);

    // Resume all resumes coordinator + both workers with steering text.
    await rt.resumeAll(text: 'continue with tests');
    expect(rt.snapshot.coordinatorPaused, isFalse);
    expect(rt.snapshot.pausedCount, 0);
    expect(host.coordinatorResumes, ['continue with tests']);
    expect(host.resumedMembers.map((r) => r.member), ['前端', '后端']);
    expect(host.resumedMembers.every((r) => r.text == 'continue with tests'), isTrue);
  });

  test('readBoard updates lastReadSeq and formats status table', () async {
    final host = _RecordingHost(
      probes: const {
        '后端': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      },
    );
    final rt = makeRuntime(host: host);
    rt.enter();
    await rt.setTitle('Sprint 1');
    await rt.recordSpawn(
      name: '后端',
      sessionId: 'w-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      effort: 'high',
      worktreeBranch: 'orch/be',
      filesOwned: const ['lib/api/'],
      brief: 'Build API',
    );
    await rt.postMessage(from: '后端', text: '@指挥官 schema drafted');

    final feed = rt.readBoard(reader: '指挥官', since: 0);
    expect(feed, contains('Build API'));
    expect(feed, contains('schema drafted'));
    expect(rt.lastReadSeqFor('指挥官'), rt.snapshot.head);

    expect(
      rt.readBoard(reader: '指挥官', since: rt.snapshot.head),
      contains('No new messages'),
    );

    final statusTable = rt.readBoard(reader: '指挥官', status: true);
    expect(statusTable, contains('Sprint 1'));
    expect(statusTable, contains('后端'));
    expect(statusTable, contains('working'));
    expect(statusTable, contains('orch/be'));
    expect(statusTable, contains('lib/api'));
  });

  test('loadFromDisk replays board JSONL and rebinds workers in registry', () async {
    final store = OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    );
    final rt1 = makeRuntime(store: store, sessionId: 'persisted-coord');
    rt1.enter();
    await rt1.setTitle('Persisted Team');
    await rt1.recordSpawn(
      name: '后端',
      sessionId: 'persisted-worker-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      worktreePath: '/wt/be',
      filesOwned: const ['lib/be/'],
      brief: 'Implement backend',
    );
    await rt1.postMessage(from: '后端', text: '@指挥官 halfway done');
    rt1.dispose();
    OrchestratorRuntimeRegistry.clear();

    final rt2 = makeRuntime(store: store, sessionId: 'fresh-placeholder');
    final restored = await rt2.loadFromDisk('persisted-coord');
    expect(restored, isTrue);
    expect(rt2.isEnabled, isTrue);
    expect(rt2.snapshot.title, 'Persisted Team');
    expect(rt2.snapshot.members, hasLength(1));
    expect(rt2.snapshot.messages, hasLength(2));
    expect(OrchestratorRuntimeRegistry.isWorkerSession('persisted-worker-be'), isTrue);
    expect(
      OrchestratorRuntimeRegistry.resolveWorkerMemberName('persisted-worker-be'),
      '后端',
    );
    expect(OrchestratorRuntimeRegistry.hasActiveInCwd('/wt/be'), isTrue);
  });

  test('updateMemberSessionId upgrades synthetic new-* id to real UUID in .board.jsonl for cold-start loadFromDisk', () async {
    final store = OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    );
    final rt1 = makeRuntime(store: store, sessionId: 'coord-upgrade');
    rt1.enter();
    await rt1.recordSpawn(
      name: '后端',
      sessionId: 'new-1700000000-1',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      effort: 'high',
      brief: 'Implement API',
    );
    final msgCountBefore = rt1.snapshot.messages.length;

    // CLI system/init later emits the real persisted session UUID.
    rt1.updateMemberSessionId('后端', 'real-worker-uuid-999');
    // Repeated call with same UUID is idempotent.
    rt1.updateMemberSessionId('后端', 'real-worker-uuid-999');
    await rt1.flushPendingWrites();

    final liveMember = rt1.snapshot.memberByNameOrSession('后端')!;
    expect(liveMember.sessionId, 'real-worker-uuid-999');
    expect(liveMember.fallbackCount, 0);
    expect(rt1.snapshot.messages.length, msgCountBefore);
    rt1.dispose();
    OrchestratorRuntimeRegistry.clear();

    // Cold-start reload recovers the real UUID (NOT the dead `new-*` synthetic id).
    final rt2 = makeRuntime(store: store, sessionId: 'placeholder');
    expect(await rt2.loadFromDisk('coord-upgrade'), isTrue);
    final restored = rt2.snapshot.memberByNameOrSession('后端')!;
    expect(restored.sessionId, 'real-worker-uuid-999');
    expect(restored.agent, 'codex');
    expect(restored.model, 'gpt-5.4-codex');
    expect(restored.effort, 'high');
    expect(restored.fallbackCount, 0);
    expect(rt2.snapshot.messages.length, msgCountBefore);
    expect(
      OrchestratorRuntimeRegistry.isWorkerSession('real-worker-uuid-999'),
      isTrue,
    );
  });

  test('allocateShortName deduplicates and reserves coordinator/all', () async {
    final rt = makeRuntime();
    rt.enter();
    expect(rt.allocateShortName('指挥官'), '成员');
    expect(rt.allocateShortName('all'), '成员');
    expect(rt.allocateShortName('前端'), '前端');

    await rt.recordSpawn(
      name: '前端',
      sessionId: 'w1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: '1',
    );
    expect(rt.allocateShortName('前端'), '前端-2');
    await rt.recordSpawn(
      name: '前端-2',
      sessionId: 'w2',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: '2',
    );
    expect(rt.allocateShortName('前端'), '前端-3');
  });
}
