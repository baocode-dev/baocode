import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingHost extends NoopOrchestratorHostDelegate {
  _RecordingHost({this.mutableProbes, super.defaults, super.probes});

  final Map<String, OrchestratorLiveProbe>? mutableProbes;
  final List<({String member, int seq, String text})> memberWakes = [];
  final List<({String from, String message, int? seq})> coordinatorWakes = [];
  final List<String> pausedMembers = [];
  final List<({String member, String? text})> resumedMembers = [];
  int coordinatorPauses = 0;
  final List<String?> coordinatorResumes = [];
  final List<String> stoppedMembers = [];
  int stopAllCalls = 0;
  int boardChanges = 0;
  int probeCalls = 0;
  bool coordinatorWorking = false;
  void Function()? onPauseCoordinator;

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) {
    probeCalls++;
    if (mutableProbes case final map?) {
      return map[name] ??
          (sessionId != null ? map[sessionId] : null) ??
          OrchestratorLiveProbe.empty;
    }
    return super.probeMember(name, sessionId);
  }

  @override
  bool isCoordinatorWorking() => coordinatorWorking;

  @override
  Future<void> wakeMember({
    required OrchestratorMemberView member,
    required OrchestratorBoardMessage message,
  }) async {
    memberWakes.add((
      member: member.name,
      seq: message.seq,
      text: message.text,
    ));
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
    onPauseCoordinator?.call();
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
    DateTime Function()? clock,
  }) {
    final rt = OrchestratorRuntime(
      host: host ?? _RecordingHost(),
      boardStore:
          store ??
          OrchestratorBoardStore(storage: MemoryOrchestratorBoardStorage()),
      sessionId: sessionId,
      cwd: cwd,
      clock: clock,
    );
    addTearDown(rt.dispose);
    return rt;
  }

  test(
    'enter/exit/reminders have zero confirmation gate and slim prompt',
    () async {
      final rt = makeRuntime();
      expect(rt.isEnabled, isFalse);
      expect(rt.buildCoordinatorReminder(), isNull);

      rt.enter();
      expect(rt.isEnabled, isTrue);
      final reminder = rt.buildCoordinatorReminder()!;
      expect(reminder, contains('no plan/confirm gate'));
      expect(reminder, contains('delegating substantive tasks'));
      expect(reminder, contains('worktree'));
      expect(reminder, contains('existing worker via `board_post`'));
      expect(reminder, contains('asks you to do it yourself'));
      expect(reminder, contains('session_new'));
      expect(reminder, contains('board_post'));
      expect(reminder, contains('board_read'));
      expect(reminder, contains('session_models'));
      expect(reminder.length, lessThan(900));

      // Spawning is immediately valid with zero confirmation gate.
      expect(
        () => rt.validateSpawn(callerSessionId: 'coord-1'),
        returnsNormally,
      );

      rt.exit();
      expect(rt.isEnabled, isFalse);
      expect(rt.buildCoordinatorReminder(), isNull);
      expect(rt.takeExitNote(), contains('exited BaoCode Orchestrator Mode'));
      expect(rt.takeExitNote(), isNull);
    },
  );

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
      rt.validateFileEdit(
        workerSessionId: 'w-fe',
        filePath: 'lib/api/auth.dart',
      ),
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
      rt.validateFileEdit(
        workerSessionId: 'w-fe',
        filePath: 'lib/api/auth.dart',
      ),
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
    expect(
      host.resumedMembers.every((r) => r.text == 'continue with tests'),
      isTrue,
    );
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

  test(
    'loadFromDisk replays board JSONL and rebinds workers in registry',
    () async {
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
      expect(
        OrchestratorRuntimeRegistry.isWorkerSession('persisted-worker-be'),
        isTrue,
      );
      expect(
        OrchestratorRuntimeRegistry.resolveWorkerMemberName(
          'persisted-worker-be',
        ),
        '后端',
      );
      expect(OrchestratorRuntimeRegistry.hasActiveInCwd('/wt/be'), isTrue);
    },
  );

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

  test('reserveSpawn prevents concurrent name & files_owned TOCTOU races and releases cleanly on abort', () async {
    final rt = makeRuntime();
    rt.enter();

    // Two synchronous reservations with the same requested name get distinct names.
    final r1 = rt.reserveSpawn(
      callerSessionId: 'coord-1',
      requestedName: '前端',
      filesOwned: const ['lib/ui/'],
    );
    final r2 = rt.reserveSpawn(
      callerSessionId: 'coord-1',
      requestedName: '前端',
      filesOwned: const ['lib/api/'],
    );
    expect(r1.assignedName, '前端');
    expect(r2.assignedName, '前端-2');

    // Overlapping files_owned against pending reservation r1 is blocked immediately.
    expect(
      () => rt.reserveSpawn(
        callerSessionId: 'coord-1',
        requestedName: '审查',
        filesOwned: const ['lib/ui/dock.dart'],
      ),
      throwsA(isA<OrchestratorOwnershipConflictException>()),
    );

    // Defense-in-depth: direct recordSpawn without r1 is blocked by pending reservation.
    await expectLater(
      () => rt.recordSpawn(
        name: '前端',
        sessionId: 'w-dup',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        filesOwned: const ['lib/other/'],
        brief: 'dup',
      ),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'duplicate_member_name',
        ),
      ),
    );

    // Releasing r1 frees both the name and the files_owned lock immediately.
    r1.release();
    expect(r1.isReleased, isTrue);
    final r1Retry = rt.reserveSpawn(
      callerSessionId: 'coord-1',
      requestedName: '前端',
      filesOwned: const ['lib/ui/dock.dart'],
    );
    expect(r1Retry.assignedName, '前端');

    // Consuming reservations inside recordSpawn succeeds cleanly.
    await rt.recordSpawn(
      name: r1Retry.assignedName,
      sessionId: 'w-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      filesOwned: r1Retry.filesOwned,
      brief: 'UI',
      reservation: r1Retry,
    );
    await rt.recordSpawn(
      name: r2.assignedName,
      sessionId: 'w-2',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      filesOwned: r2.filesOwned,
      brief: 'API',
      reservation: r2,
    );
    expect(r1Retry.isReleased, isTrue);
    expect(r2.isReleased, isTrue);

    // Defense-in-depth: duplicate active member name in recordSpawn throws.
    await expectLater(
      () => rt.recordSpawn(
        name: '前端',
        sessionId: 'w-3',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'collide',
      ),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'duplicate_member_name',
        ),
      ),
    );
  });

  test('postMessageWithDelivery preserves earlier unread peer posts, returns explicit delivery breakdown, and ignores code-block mentions', () async {
    final host = _RecordingHost(
      probes: const {
        'idle-w': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        'busy-w': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        'paused-w': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        'dead-w': OrchestratorLiveProbe(isOpen: false, isStreaming: false),
      },
    );
    final rt = makeRuntime(host: host);
    rt.enter();

    await rt.recordSpawn(
      name: 'idle-w',
      sessionId: 's-idle',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'idle',
    );
    await rt.recordSpawn(
      name: 'busy-w',
      sessionId: 's-busy',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'busy',
    );
    await rt.recordSpawn(
      name: 'paused-w',
      sessionId: 's-paused',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'paused',
    );
    await rt.recordSpawn(
      name: 'dead-w',
      sessionId: 's-dead',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'dead',
    );
    await rt.pauseMember('paused-w');
    await rt.recordKill('dead-w');

    // Code-block `@all` must NOT broadcast or wake anyone!
    final codeOnly = await rt.postMessageWithDelivery(
      from: '指挥官',
      text: 'Do not send `@all` or\n```\n@idle-w @busy-w\n```',
    );
    expect(codeOnly.event.isAll, isFalse);
    expect(codeOnly.event.mentions, isEmpty);
    expect(codeOnly.delivery.woken, isEmpty);
    expect(codeOnly.delivery.deferred, isEmpty);
    expect(codeOnly.delivery.unknownMentions, isEmpty);

    // Explicit delivery breakdown across waiting, working, paused, killed, unknown.
    final mixed = await rt.postMessageWithDelivery(
      from: '指挥官',
      text: '@idle-w @busy-w @paused-w @dead-w @ghost check status',
    );
    expect(mixed.delivery.woken, ['idle-w']);
    expect(mixed.delivery.deferred, ['busy-w']);
    expect(mixed.delivery.skippedPaused, ['paused-w']);
    expect(mixed.delivery.skippedKilled, ['dead-w']);
    expect(mixed.delivery.unknownMentions, ['ghost']);

    // Unread preservation: busy-w has unread posts from coordinator and posts
    // its own update WITHOUT calling board_read first -> lastReadSeq MUST NOT
    // advance across earlier unread posts!
    final busyReadBefore = rt.lastReadSeqFor('busy-w');
    final busyPost = await rt.postMessageWithDelivery(
      from: 'busy-w',
      text: '@指挥官 still working',
    );
    expect(rt.lastReadSeqFor('busy-w'), busyReadBefore);
    final busyView = rt.snapshot.memberByNameOrSession('busy-w')!;
    expect(busyView.lastReadSeq, busyReadBefore);
    expect(busyView.unreadCount, greaterThanOrEqualTo(1));
    expect(busyPost.delivery.woken, ['指挥官']);

    // Coordinator busy -> deferred delivery.
    host.coordinatorWorking = true;
    final deferredCoord = await rt.postMessageWithDelivery(
      from: 'idle-w',
      text: '@指挥官 ready when you are',
    );
    expect(deferredCoord.delivery.deferred, ['指挥官']);
    expect(deferredCoord.delivery.woken, isEmpty);
  });

  test('pauseWorkers/resumeWorkers, pauseAll event persistence order, and resumeAll never waking unpaused idle workers', () async {
    final host = _RecordingHost(
      probes: const {
        'w1': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        'w2': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      },
    );
    final rt = makeRuntime(host: host);
    rt.enter();

    await rt.recordSpawn(
      name: 'w1',
      sessionId: 's1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'W1',
    );
    await rt.recordSpawn(
      name: 'w2',
      sessionId: 's2',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'W2',
    );

    // Calling resumeWorkers / resumeAll when NOBODY is paused must wake ZERO workers!
    expect(await rt.resumeWorkers(text: 'should not send'), isEmpty);
    await rt.resumeAll(text: 'should not send either');
    expect(host.resumedMembers, isEmpty);
    expect(host.coordinatorResumes, isEmpty);

    // pauseWorkers pauses only workers and NEVER touches coordinator.
    final paused = await rt.pauseWorkers(reason: 'hold workers');
    expect(paused, ['w1', 'w2']);
    expect(host.coordinatorPauses, 0);
    expect(rt.snapshot.coordinatorPaused, isFalse);
    expect(rt.snapshot.pausedCount, 2);

    // Calling pauseWorkers again when all workers are already paused is a no-op.
    expect(await rt.pauseWorkers(), isEmpty);

    // Resume only w1 manually; resumeWorkers must resume ONLY still-paused w2!
    host.resumedMembers.clear();
    await rt.resumeMember('w1');
    host.resumedMembers.clear();
    final resumed = await rt.resumeWorkers(text: 'continue w2');
    expect(resumed, ['w2']);
    expect(host.resumedMembers.map((r) => r.member), ['w2']);
    expect(host.coordinatorResumes, isEmpty);

    // pauseAll MUST persist the pause event on the board BEFORE calling host.pauseCoordinator()!
    var persistedBeforeCoordStop = false;
    host.onPauseCoordinator = () {
      persistedBeforeCoordStop =
          rt.events.isNotEmpty &&
          rt.events.last.type == OrchestratorEventType.pause &&
          rt.events.last.name == 'all' &&
          rt.snapshot.coordinatorPaused;
    };
    await rt.pauseAll(reason: 'full pause');
    expect(persistedBeforeCoordStop, isTrue);
    expect(host.coordinatorPauses, 1);
  });

  test('readBoard supports local timestamps, mine_only, unread_only, omitted_earlier, seq-gap notes, and coordinator status row', () async {
    var now = DateTime.utc(2026, 12, 24, 23, 55, 0);
    final host = _RecordingHost(
      defaults: (
        agentId: 'claude-code',
        modelId: 'claude-opus-4-6',
        effort: 'high',
      ),
      probes: const {
        'w1': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        'w2': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      },
    );
    final rt = makeRuntime(host: host, clock: () => now);
    rt.enter();

    // Coordinator row appears in status: true even before any workers are spawned.
    final emptyStatus = rt.readBoard(reader: '指挥官', status: true);
    expect(emptyStatus, contains('指挥官 | coordinator | waiting'));
    expect(emptyStatus, contains('No workers spawned yet.'));

    await rt.setTitle('Ergonomics'); // seq 1 (internal non-message event)
    await rt.recordSpawn(
      name: 'w1',
      sessionId: 's1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'W1 task',
    ); // seq 2
    await rt.recordSpawn(
      name: 'w2',
      sessionId: 's2',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      brief: 'W2 task',
    ); // seq 3

    // Advance clock to next local day to test date formatting.
    now = now.add(const Duration(days: 2));
    await rt.pauseMember('w1'); // seq 4 (internal non-message event)
    await rt.postMessage(from: 'w2', text: '@w1 ping w1'); // seq 5
    await rt.postMessage(from: 'w2', text: '@指挥官 ping coord'); // seq 6
    await rt.postMessage(from: '指挥官', text: '@all heads up'); // seq 7

    // Status table includes coordinator row + worker rows.
    final status = rt.readBoard(reader: 'w1', status: true);
    expect(status, contains('指挥官 | coordinator | waiting'));
    expect(status, contains('w1 | worker | waiting(paused)'));
    expect(status, contains('w2 | worker | working'));

    // mine_only for paused w1 returns w1's own spawn brief (#2) and @w1 (#5),
    // NOT #7 (skipped because w1 was paused at post time), w2's brief (#3),
    // or @指挥官 (#6).
    final mineW1 = rt.readBoard(reader: 'w1', mineOnly: true);
    expect(mineW1, contains('W1 task'));
    expect(mineW1, contains('ping w1'));
    expect(mineW1, isNot(contains('heads up')));
    expect(mineW1, isNot(contains('W2 task')));
    expect(mineW1, isNot(contains('ping coord')));

    // unread_only for w2 returns only unread messages after w2's spawnSeq (#3),
    // excluding w2's own posts (#5, #6) -> only #7!
    final unreadW2 = rt.readBoard(reader: 'w2', unreadOnly: true);
    expect(unreadW2, contains('heads up'));
    expect(unreadW2, isNot(contains('W1 task')));
    expect(unreadW2, isNot(contains('ping w1')));
    expect(unreadW2, isNot(contains('ping coord')));
    // Second unread_only call returns No new messages.
    expect(
      rt.readBoard(reader: 'w2', unreadOnly: true),
      contains('No new messages'),
    );

    // mine_only for live w2 (which WAS in #7's broadcastTargets) includes #7.
    final mineW2 = rt.readBoard(reader: 'w2', mineOnly: true);
    expect(mineW2, contains('heads up'));

    // since: 0 with small limit reports omitted_earlier + next_since + head.
    final truncated = rt.readBoard(reader: '指挥官', since: 0, limit: 2);
    expect(truncated, contains('omitted_earlier: 3'));
    expect(truncated, contains('next_since: 7'));
    expect(truncated, contains('head: #7'));

    // Full read explains internal non-message events (title/pause) and formats
    // different-day posts with MM-dd local timestamp.
    final full = rt.readBoard(reader: '指挥官', since: 0, limit: 50);
    expect(
      full,
      contains('sequence gaps correspond to internal non-message events'),
    );
    expect(full, contains('title'));
    expect(full, contains('pause'));
    final firstDayLocal = DateTime.utc(2026, 12, 24, 23, 55, 0).toLocal();
    final expectedDatePrefix =
        '${firstDayLocal.month.toString().padLeft(2, '0')}-'
        '${firstDayLocal.day.toString().padLeft(2, '0')} ';
    expect(full, contains(expectedDatePrefix));

    // Coordinator reminder instructs ending turn instead of polling board_read.
    final reminder = rt.buildCoordinatorReminder()!;
    expect(reminder, contains('END your turn'));
    expect(reminder, contains('do NOT poll `board_read`'));
    expect(reminder.length, lessThan(900));
  });

  test('snapshot is memoized across repeated reads and structureRevision ignores non-structural live ticks', () async {
    final probes = <String, OrchestratorLiveProbe>{
      'w1': const OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: false,
        stepsCount: 0,
        currentActivity: '',
      ),
    };
    final host = _RecordingHost(mutableProbes: probes);
    final rt = makeRuntime(host: host);
    rt.enter();

    await rt.recordSpawn(
      name: 'w1',
      sessionId: 's1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Task',
    );

    // First read computes snapshot & probes w1 once.
    host.probeCalls = 0;
    final snap1 = rt.snapshot;
    final snap2 = rt.snapshot;
    final running = rt.runningMemberCount;
    expect(identical(snap1, snap2), isTrue);
    expect(running, 0);
    expect(host.probeCalls, 1);

    // Pure activity/stepCount tick with structural: false invalidates snapshot
    // WITHOUT incrementing structureRevision.
    final revBeforeTick = rt.structureRevision;
    probes['w1'] = const OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: false,
      stepsCount: 3,
      currentActivity: 'read: lib/a.dart',
    );
    rt.notifyLiveChanged(structural: false);
    expect(rt.structureRevision, revBeforeTick);
    final snapAfterTick = rt.snapshot;
    expect(identical(snap1, snapAfterTick), isFalse);
    expect(snapAfterTick.memberByNameOrSession('w1')!.stepsCount, 3);

    // Auto-detected pure activity/steps change (structural omitted) also does
    // NOT bump structureRevision.
    probes['w1'] = const OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: false,
      stepsCount: 4,
      currentActivity: 'edit: lib/a.dart',
    );
    rt.notifyLiveChanged();
    expect(rt.structureRevision, revBeforeTick);

    // Live status transition (waiting -> working) DOES bump structureRevision!
    probes['w1'] = const OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: true,
      stepsCount: 4,
      currentActivity: 'edit: lib/a.dart',
    );
    rt.notifyLiveChanged();
    expect(rt.structureRevision, greaterThan(revBeforeTick));
    expect(rt.snapshot.runningCount, 1);

    // Even when nobody read `snapshot` after `recordSpawn`, the first
    // `notifyLiveChanged()` status transition MUST still bump structureRevision!
    probes['w2'] = const OrchestratorLiveProbe(isOpen: true, isStreaming: true);
    await rt.recordSpawn(
      name: 'w2',
      sessionId: 's2',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Task 2',
    );
    final revRightAfterSpawn = rt.structureRevision;
    // Do NOT read rt.snapshot before toggling w2 from working -> waiting.
    probes['w2'] = const OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: false,
    );
    rt.notifyLiveChanged();
    expect(rt.structureRevision, greaterThan(revRightAfterSpawn));
  });

  test('read cursors persist across restart, mine_only does not skip earlier unread peer posts, and pauseMember/pauseWorkers clear stallAlert', () async {
    final store = OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    );
    final host = _RecordingHost(
      probes: const {
        'w1': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        'w2': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      },
    );
    final rt = makeRuntime(store: store, host: host, sessionId: 'sess-cursors');
    rt.enter();

    await rt.recordSpawn(
      name: 'w1',
      sessionId: 's1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'W1 brief',
    ); // #1
    await rt.recordSpawn(
      name: 'w2',
      sessionId: 's2',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'W2 brief',
    ); // #2
    await rt.postMessage(from: 'w2', text: '@指挥官 general update'); // #3
    await rt.postMessage(from: '指挥官', text: '@w1 direct ping'); // #4

    // w1 calls mine_only: returns #1 and #4, skipping unread #3 -> lastReadSeq
    // must NOT jump past #3!
    final mineOut = rt.readBoard(reader: 'w1', mineOnly: true);
    expect(mineOut, contains('direct ping'));
    expect(mineOut, isNot(contains('general update')));
    expect(rt.lastReadSeqFor('w1'), lessThan(3));
    expect(rt.snapshot.memberByNameOrSession('w1')!.unreadCount, 2);

    // Full read by coordinator advances coordinator cursor to #4 and persists.
    rt.readBoard(reader: '指挥官', since: 0);
    await rt.flushPendingWrites();
    expect(rt.lastReadSeqFor('指挥官'), 4);

    // Pausing a single worker or pauseWorkers clears active stallAlert.
    rt.recordStallAlert(
      OrchestratorStallAlert(
        reason: 'w1 stalled',
        targetName: 'w1',
        createdAt: DateTime.utc(2026, 12, 25, 12, 0),
        seq: 4,
      ),
    );
    expect(rt.snapshot.stallAlert, isNotNull);
    await rt.pauseMember('w1');
    expect(rt.snapshot.stallAlert, isNull);

    rt.recordStallAlert(
      OrchestratorStallAlert(
        reason: 'w2 stalled',
        targetName: 'w2',
        createdAt: DateTime.utc(2026, 12, 25, 12, 1),
        seq: 5,
      ),
    );
    await rt.pauseWorkers();
    expect(rt.snapshot.stallAlert, isNull);

    // Cold-start reload into a fresh runtime restores persisted read cursors.
    final reloaded = OrchestratorRuntime(
      host: host,
      boardStore: store,
      sessionId: 'sess-cursors',
      cwd: '/repo',
    );
    addTearDown(reloaded.dispose);
    expect(await reloaded.loadFromDisk('sess-cursors'), isTrue);
    expect(reloaded.lastReadSeqFor('指挥官'), 4);
    final statusAfterReload = reloaded.readBoard(reader: '指挥官', status: true);
    expect(
      statusAfterReload,
      contains('指挥官 | coordinator | waiting | - | false | #4 | #4 | 0'),
    );
  });

  test('recordSpawn rejects reserved names including system and postMessageWithDelivery skips system read cursor', () async {
    final store = OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    );
    final rt = makeRuntime(store: store, sessionId: 'sess-reserved');
    rt.enter();

    expect(rt.allocateShortName('system'), '成员');
    expect(rt.allocateShortName('System'), '成员');
    expect(rt.allocateShortName('所有人'), '成员');
    expect(rt.allocateShortName('全体'), '成员');

    for (final reserved in [
      'system',
      'System',
      'coordinator',
      'all',
      '指挥官',
      '所有人',
      '全体',
    ]) {
      await expectLater(
        () => rt.recordSpawn(
          name: reserved,
          sessionId: 'sid-$reserved',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'Should fail',
        ),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'reserved_member_name',
          ),
        ),
      );
    }

    await rt.recordSpawn(
      name: 'w1',
      sessionId: 'sid-w1',
      agent: 'claude-code',
      model: 'claude-opus-4-6',
      brief: 'Task',
    );
    await rt.postMessageWithDelivery(
      from: 'SYSTEM',
      text: '@指挥官 [error] Worker failed',
    );
    expect(rt.lastReadSeqFor(orchestratorSystemName), 0);
    expect(rt.snapshot.memberByNameOrSession('w1')!.unreadCount, 0);
    expect(rt.readBoard(reader: '指挥官', status: true), contains('| 1 | - | -'));
  });

  test('tiered @all boundaries (live 8/9, active 8/9, explicit bypass guard), coordinator [done] close, and deterministic replay', () async {
    // --- Boundary 1: live == 8 (4 active + 4 done) wakes ALL 8 + persists broadcastTargets ---
    final store = OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    );
    final probes8 = <String, OrchestratorLiveProbe>{
      for (var i = 1; i <= 8; i++)
        'w$i': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      'old-stopped': const OrchestratorLiveProbe(
        isOpen: false,
        isStreaming: false,
      ),
    };
    final host8 = _RecordingHost(probes: probes8);
    final rt8 = makeRuntime(store: store, host: host8, sessionId: 'sess-b8');
    rt8.enter();
    for (var i = 1; i <= 8; i++) {
      await rt8.recordSpawn(
        name: 'w$i',
        sessionId: 's$i',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'W$i',
      );
    }
    await rt8.recordSpawn(
      name: 'old-stopped',
      sessionId: 's-old',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'old',
    );
    for (var i = 1; i <= 4; i++) {
      await rt8.postMessage(from: 'w$i', text: '@指挥官 [done] done $i');
    }
    host8.memberWakes.clear();

    final res8 = await rt8.postMessageWithDelivery(
      from: '指挥官',
      text: '@all small team sync',
    );
    expect(res8.delivery.woken, hasLength(8));
    expect(res8.delivery.skippedDone, isEmpty);
    expect(res8.delivery.skippedStopped, ['old-stopped']);
    expect(res8.delivery.broadcastNarrowed, isFalse);
    expect(res8.delivery.broadcastRejected, isFalse);
    expect(res8.event.broadcastTargets, hasLength(8));
    for (var i = 1; i <= 4; i++) {
      expect(rt8.snapshot.memberByNameOrSession('w$i')!.taskDone, isFalse);
    }

    // Offline reload replays the EXACT same taskDone state with zero live probes!
    final reloaded8 = OrchestratorRuntime(
      host: NoopOrchestratorHostDelegate(),
      boardStore: store,
      sessionId: 'sess-b8',
      cwd: '/repo',
    );
    addTearDown(reloaded8.dispose);
    expect(await reloaded8.loadFromDisk('sess-b8'), isTrue);
    for (var i = 1; i <= 4; i++) {
      expect(
        reloaded8.snapshot.memberByNameOrSession('w$i')!.taskDone,
        isFalse,
      );
    }

    // Coordinator [done] mentioning @all still closes the board and wakes 0 workers.
    host8.memberWakes.clear();
    final closeWithAll = await rt8.postMessageWithDelivery(
      from: '指挥官',
      text: '[done] wrap up, never spam @all',
    );
    expect(rt8.snapshot.closed, isTrue);
    expect(host8.memberWakes, isEmpty);
    expect(closeWithAll.event.broadcastTargets, isEmpty);
    expect(
      rt8.readBoard(reader: 'w1', mineOnly: true),
      isNot(contains('wrap up, never spam')),
    );

    // --- Boundary 2: live == 9 (1 active + 8 done) + explicit @w1 must NOT bypass cap! ---
    final probes9Done = <String, OrchestratorLiveProbe>{
      for (var i = 1; i <= 9; i++)
        'd$i': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
    };
    final host9Done = _RecordingHost(probes: probes9Done);
    final rt9Done = makeRuntime(host: host9Done, sessionId: 'sess-b9-done');
    rt9Done.enter();
    for (var i = 1; i <= 9; i++) {
      await rt9Done.recordSpawn(
        name: 'd$i',
        sessionId: 'ds$i',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'D$i',
      );
    }
    for (var i = 2; i <= 9; i++) {
      await rt9Done.postMessage(from: 'd$i', text: '@指挥官 [done] done $i');
    }
    host9Done.memberWakes.clear();

    final mixed9 = await rt9Done.postMessageWithDelivery(
      from: '指挥官',
      text: '@all @d1 sync active only',
    );
    expect(mixed9.delivery.woken, ['d1']);
    expect(mixed9.delivery.skippedDone, hasLength(8));
    expect(mixed9.delivery.broadcastNarrowed, isTrue);
    expect(mixed9.delivery.broadcastRejected, isFalse);
    expect(mixed9.event.broadcastTargets, isEmpty);
    for (var i = 2; i <= 9; i++) {
      expect(rt9Done.snapshot.memberByNameOrSession('d$i')!.taskDone, isTrue);
    }

    // --- Boundary 3: active == 9 (> 8) rejects blind fan-out with broadcastNarrowed == false ---
    final probes9Active = <String, OrchestratorLiveProbe>{
      for (var i = 1; i <= 9; i++)
        'a$i': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
    };
    final host9Active = _RecordingHost(probes: probes9Active);
    final rt9Active = makeRuntime(
      host: host9Active,
      sessionId: 'sess-b9-active',
    );
    rt9Active.enter();
    for (var i = 1; i <= 9; i++) {
      await rt9Active.recordSpawn(
        name: 'a$i',
        sessionId: 'as$i',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'A$i',
      );
    }
    host9Active.memberWakes.clear();

    final rejected9 = await rt9Active.postMessageWithDelivery(
      from: '指挥官',
      text: '@all everyone stop',
    );
    expect(rejected9.delivery.broadcastRejected, isTrue);
    expect(rejected9.delivery.broadcastNarrowed, isFalse);
    expect(rejected9.delivery.woken, isEmpty);
    expect(rejected9.delivery.skippedOverCap, hasLength(9));
    expect(rejected9.delivery.broadcastNote, contains('@name'));
    expect(rejected9.event.broadcastTargets, isEmpty);
    expect(host9Active.memberWakes, isEmpty);

    // --- Boundary 4: active == 8 + 1 done (live == 9) narrows cleanly to the 8 active ---
    await rt9Active.postMessage(from: 'a9', text: '@指挥官 [done] finished 9');
    host9Active.memberWakes.clear();
    final narrowed8 = await rt9Active.postMessageWithDelivery(
      from: '指挥官',
      text: '@all active 8 sync',
    );
    expect(narrowed8.delivery.broadcastRejected, isFalse);
    expect(narrowed8.delivery.broadcastNarrowed, isTrue);
    expect(narrowed8.delivery.woken, hasLength(8));
    expect(narrowed8.delivery.skippedDone, ['a9']);
    expect(rt9Active.snapshot.memberByNameOrSession('a9')!.taskDone, isTrue);
  });

  test('sanitizeAdoptedName, adopted spawn compatibility, and enter triggers adoptHandedMembers', () async {
    expect(
      OrchestratorRuntime.sanitizeAdoptedName('Fix auth (WIP) / login!'),
      'Fix-auth-WIP-login',
    );
    expect(
      OrchestratorRuntime.sanitizeAdoptedName('  排查线上 500 报错  '),
      '排查线上-500-报错',
    );
    expect(OrchestratorRuntime.sanitizeAdoptedName('指挥官'), '成员');
    expect(OrchestratorRuntime.sanitizeAdoptedName('!!!'), '成员');
    expect(
      OrchestratorRuntime.sanitizeAdoptedName('a' * 40, maxLength: 12),
      'a' * 12,
    );
    expect(
      OrchestratorRuntime.sanitizeAdoptedTitle(
        'Fix @all\n<system-reminder>hi</system-reminder>\u202E done',
      ),
      'Fix ＠all hi done',
    );

    final storage = MemoryOrchestratorBoardStorage();
    final store = OrchestratorBoardStore(storage: storage);
    final host = _AdoptRecordingHost();
    final rt = OrchestratorRuntime(
      host: host,
      boardStore: store,
      sessionId: 'coord-adopt',
    );
    addTearDown(rt.dispose);

    // Legacy JSON without `adopted` decodes as `adopted: false` and keeps JSON slim.
    final normalSpawn = await rt.recordSpawn(
      name: 'normal-w',
      sessionId: 'sid-normal',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Normal worker',
    );
    expect(normalSpawn.adopted, isFalse);
    expect(normalSpawn.toJson().containsKey('adopted'), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(await store.loadWorkerIds(), contains('sid-normal'));

    // Adopted spawn persists `adopted: true` and skips `worker_ids.json`.
    final adoptedSpawn = await rt.recordSpawn(
      name: 'handed-w',
      sessionId: 'sid-handed',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Adopted worker',
      adopted: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(adoptedSpawn.adopted, isTrue);
    expect(adoptedSpawn.toJson()['adopted'], isTrue);
    expect(rt.snapshot.memberByNameOrSession('handed-w')!.adopted, isTrue);
    expect(await store.loadWorkerIds(), isNot(contains('sid-handed')));

    // `updateMemberSessionId` and `recordModelSwitch` on an adopted member skip `recordWorkerId`.
    rt.updateMemberSessionId('handed-w', 'sid-handed-upgraded');
    await rt.recordModelSwitch(
      nameOrSession: 'handed-w',
      agent: 'claude-code',
      model: 'claude-opus-4-6',
      sessionId: 'sid-handed-switched',
    );
    await rt.flushPendingWrites();
    await Future<void>.delayed(Duration.zero);
    expect(await store.loadWorkerIds(), isNot(contains('sid-handed-upgraded')));
    expect(await store.loadWorkerIds(), isNot(contains('sid-handed-switched')));

    // Hidden vs adopted worker session predicates and exit scope release.
    expect(
      OrchestratorRuntimeRegistry.isHiddenWorkerSession('sid-normal'),
      isTrue,
    );
    expect(
      OrchestratorRuntimeRegistry.isHiddenWorkerSession('sid-handed-switched'),
      isFalse,
    );
    rt.enter();
    expect(
      OrchestratorRuntimeRegistry.isWorkerSession('sid-handed-switched'),
      isTrue,
    );
    rt.exit();
    expect(
      OrchestratorRuntimeRegistry.isWorkerSession('sid-handed-switched'),
      isFalse,
    );
    expect(
      OrchestratorRuntimeRegistry.isHiddenWorkerSession('sid-normal'),
      isTrue,
    );

    // Legacy JSON round-trip with optional projectPath.
    final legacy = OrchestratorEvent.fromJson({
      'seq': 99,
      'ts': DateTime.utc(2026, 1, 1).toIso8601String(),
      'type': 'spawn',
      'name': 'legacy-w',
      'sessionId': 'sid-legacy',
      'agent': 'claude-code',
    });
    expect(legacy.adopted, isFalse);
    expect(legacy.projectPath, isNull);
    final withProj = OrchestratorEvent.fromJson({
      ...legacy.toJson(),
      'adopted': true,
      'projectPath': '/other',
    });
    expect(withProj.adopted, isTrue);
    expect(withProj.projectPath, '/other');
    expect(withProj.toJson()['projectPath'], '/other');

    // `enter()` invokes `host.adoptHandedMembers()`.
    rt.enter();
    await Future<void>.delayed(Duration.zero);
    expect(host.adoptCalls, 1);
  });

  test('adopted exit boundaries: resolveBySession, synthetic ID upgrade, name collision, runningMemberCount, and sync throw safety', () async {
    final storage = MemoryOrchestratorBoardStorage();
    final store = OrchestratorBoardStore(storage: storage);
    final host = _AdoptRecordingHost(
      probes: const {
        'handed-live': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        'internal-live': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      },
    );
    final rt = OrchestratorRuntime(
      host: host,
      boardStore: store,
      sessionId: 'coord-adopt-exit',
      cwd: '/repo',
    );
    addTearDown(() {
      rt.dispose();
      OrchestratorRuntimeRegistry.clear();
    });

    rt.enter();
    await rt.recordSpawn(
      name: 'handed-live',
      sessionId: 'new-temp-adopted-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Adopted streaming chat',
      adopted: true,
    );
    // Upgrade synthetic `new-*` ID to real UUID (persists silent `model` event
    // whose `adopted` flag defaults to false).
    rt.updateMemberSessionId('handed-live', 'real-uuid-adopted-1');
    await rt.flushPendingWrites();

    // While active: `snapshot.runningCount` and `hasRunningMembers` stay live
    // for adopted streaming chats, while `runningMemberCount` (used by Stop
    // button / confirm dialog) excludes them because `stopAllMembers()` skips them.
    expect(rt.snapshot.runningCount, 1);
    expect(rt.hasRunningMembers, isTrue);
    expect(rt.runningMemberCount, 0);

    // Name-collision check: a sessionId matching a member NAME must NOT be
    // misclassified as that worker.
    expect(rt.isWorkerSessionId('handed-live'), isFalse);

    // While active, both the upgraded UUID and original synthetic ID belong to
    // this orchestration.
    expect(rt.isWorkerSessionId('real-uuid-adopted-1'), isTrue);
    expect(rt.isWorkerSessionId('new-temp-adopted-1'), isTrue);
    expect(
      OrchestratorRuntimeRegistry.resolveBySession('real-uuid-adopted-1'),
      same(rt),
    );

    // Add a stoppable internal streaming worker: runningMemberCount counts ONLY it.
    await rt.recordSpawn(
      name: 'internal-live',
      sessionId: 'worker-int-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Internal worker',
    );
    expect(rt.snapshot.runningCount, 2);
    expect(rt.runningMemberCount, 1);

    // Simulate internal worker finishing, then exit().
    host.overrideProbe = (name) => name == 'internal-live'
        ? const OrchestratorLiveProbe(isOpen: true, isStreaming: false)
        : const OrchestratorLiveProbe(isOpen: true, isStreaming: true);
    rt.notifyLiveChanged(structural: true);
    expect(rt.runningMemberCount, 0);

    rt.exit();
    expect(rt.isScopeActive, isFalse);
    expect(host.scopeExitCalls, 1);

    // P0/P1: After exit(), adopted session MUST NOT resolve to the old runtime
    // or leak via historical synthetic `new-*` event fallback.
    expect(
      OrchestratorRuntimeRegistry.resolveBySession('real-uuid-adopted-1'),
      isNull,
    );
    expect(
      OrchestratorRuntimeRegistry.resolveBySession('new-temp-adopted-1'),
      isNull,
    );
    expect(rt.isWorkerSessionId('real-uuid-adopted-1'), isFalse);
    expect(rt.isWorkerSessionId('new-temp-adopted-1'), isFalse);
    expect(rt.isAdoptedMemberSessionId('real-uuid-adopted-1'), isTrue);
    expect(rt.isAdoptedMemberSessionId('new-temp-adopted-1'), isTrue);
    expect(rt.isWorkerSessionId('worker-int-1'), isTrue);

    // P2: Synchronous throw from host.adoptHandedMembers() must NOT trigger
    // LateInitializationError inside _adoptHandedSafely(). Drain the initial
    // adopt triggered by enter() first so the next call genuinely invokes the host.
    rt.enter();
    await rt.adoptHandedMembers();
    final callsBeforeThrow = host.adoptCalls;
    host.syncThrowOnAdopt = true;
    await expectLater(rt.adoptHandedMembers(), completion(isEmpty));
    expect(host.syncThrows, 1);
    host.syncThrowOnAdopt = false;
    expect(await rt.adoptHandedMembers(), isEmpty);
    expect(host.adoptCalls, callsBeforeThrow + 1);
  });
}

class _AdoptRecordingHost extends NoopOrchestratorHostDelegate {
  _AdoptRecordingHost({super.probes});

  int adoptCalls = 0;
  int syncThrows = 0;
  int scopeExitCalls = 0;
  bool syncThrowOnAdopt = false;
  OrchestratorLiveProbe Function(String name)? overrideProbe;

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      overrideProbe?.call(name) ?? super.probeMember(name, sessionId);

  @override
  void onScopeExited() {
    scopeExitCalls++;
  }

  @override
  Future<List<String>> adoptHandedMembers() {
    if (syncThrowOnAdopt) {
      syncThrows++;
      throw StateError('sync boom');
    }
    adoptCalls++;
    return Future<List<String>>.value(const []);
  }
}
