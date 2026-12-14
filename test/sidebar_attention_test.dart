import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_attention.dart';
import 'package:baocode/workspace/workspace.dart';

class _FakeKernel implements AgentKernel {
  _FakeKernel(this.descriptor, {this.sessionId});

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  final String? sessionId;

  void emit(KernelEvent Function(int seq) build) {
    _events.add(build(++_seq));
  }

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() {
    _events.close();
  }

  @override
  Future<void> get stopped => Future.value();
}

class _StaticCatalog implements SessionCatalog {
  _StaticCatalog(this.records);

  final List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final path in {for (final record in records) record.cwd})
      ProjectRecord(
        path: path,
        sessions: [
          for (final record in records)
            if (record.cwd == path) record,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}

({Workspace workspace, Map<String, _FakeKernel> kernels}) _makeWorkspace(
  List<SessionRecord> records,
) {
  final kernels = <String, _FakeKernel>{};
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'fake',
    label: 'Fake',
    icon: Icons.bolt,
    description: '',
    catalog: _StaticCatalog(records),
    create: (context) {
      final id = context.resume?.id ?? 'new-${kernels.length}';
      return kernels[id] = _FakeKernel(descriptor, sessionId: id);
    },
  );
  return (workspace: Workspace(kernels: [descriptor]), kernels: kernels);
}

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((t) => t.record?.id == id);

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

Finder _inPopover(Finder finder) => find.descendant(
  of: find.byKey(sidebarAttentionPopoverKey),
  matching: finder,
);

void main() {
  test('ranks needsInput, unread, running, pinned, and recent idle by weight and excludes archived', () async {
    final now = DateTime.now();
    final env = _makeWorkspace([
      SessionRecord(
        id: 'approval',
        title: 'Run migration',
        updatedAt: now.subtract(const Duration(minutes: 10)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'question',
        title: 'Pick theme',
        updatedAt: now.subtract(const Duration(minutes: 5)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'unread-old',
        title: 'Old unread',
        updatedAt: now.subtract(const Duration(minutes: 8)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'unread-new',
        title: 'New unread',
        updatedAt: now.subtract(const Duration(minutes: 2)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'running',
        title: 'Still working',
        updatedAt: now.subtract(const Duration(minutes: 1)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'pinned-old',
        title: 'Pinned watch',
        updatedAt: now.subtract(const Duration(days: 5)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-recent',
        title: 'Idle recent',
        updatedAt: now.subtract(const Duration(minutes: 20)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-too-old',
        title: 'Idle too old',
        updatedAt: now.subtract(const Duration(days: 2)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'archived-unread',
        title: 'Archived one',
        updatedAt: now.subtract(const Duration(minutes: 1)),
        cwd: '/tmp/app',
      ),
    ]);
    final ws = env.workspace;
    await ws.load();

    final idleTooOld = _thread(ws, 'idle-too-old')..session;
    ws.select(idleTooOld);

    final approval = _thread(ws, 'approval')..session;
    final question = _thread(ws, 'question')..session;
    final unreadOld = _thread(ws, 'unread-old')..session;
    final unreadNew = _thread(ws, 'unread-new')..session;
    final running = _thread(ws, 'running')..session;
    final pinnedOld = _thread(ws, 'pinned-old');
    final archivedUnread = _thread(ws, 'archived-unread')..session;

    ws.setPinned(pinnedOld, true);

    env.kernels['approval']!.emit(
      (seq) => InteractionRequested(
        seq,
        const ApprovalRequest(
          id: 'req-1',
          title: 'Run shell',
          toolName: 'Bash',
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    env.kernels['question']!.emit(
      (seq) => InteractionRequested(
        seq,
        const QuestionRequest(
          id: 'req-2',
          title: 'Choose',
          questions: [Question(prompt: 'Which?', options: [])],
        ),
      ),
    );

    env.kernels['unread-old']!.emit((seq) => TurnEnded(seq, 't1'));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    env.kernels['unread-new']!.emit((seq) => TurnEnded(seq, 't2'));

    env.kernels['running']!.emit((seq) => TurnStarted(seq, 't3'));

    env.kernels['archived-unread']!.emit((seq) => TurnEnded(seq, 't4'));
    ws.setArchived(archivedUnread, true);

    await Future<void>.delayed(Duration.zero);

    final snap = collectSidebarAttention(ws, now: DateTime.now());
    expect(
      snap.entries
          .map((e) => (e.thread.record!.id, e.bucket, e.reason))
          .toList(),
      [
        ('question', AttentionBucket.needsInput, AttentionReason.question),
        ('approval', AttentionBucket.needsInput, AttentionReason.approval),
        ('unread-new', AttentionBucket.unread, AttentionReason.unread),
        ('unread-old', AttentionBucket.unread, AttentionReason.unread),
        ('running', AttentionBucket.running, AttentionReason.running),
        ('pinned-old', AttentionBucket.pinned, AttentionReason.completed),
        (
          'idle-recent',
          AttentionBucket.recentCompleted,
          AttentionReason.completed,
        ),
      ],
    );
    expect(
      snap.entries.any((e) => e.thread.record!.id == 'idle-too-old'),
      isFalse,
    );
    expect(
      snap.entries.any((e) => e.thread.record!.id == 'archived-unread'),
      isFalse,
    );
    expect(snap.badge, ThreadStatus.needsInput);
    expect(approval.status, ThreadStatus.needsInput);
    expect(question.status, ThreadStatus.needsInput);
    expect(unreadOld.status, ThreadStatus.unread);
    expect(unreadNew.status, ThreadStatus.unread);
    expect(running.runningSince, isNotNull);
  });

  test('pinned boost elevates running and idle threads while keeping needsInput on top', () async {
    final now = DateTime.now();
    final env = _makeWorkspace([
      SessionRecord(
        id: 'needs-input',
        title: 'Waiting',
        updatedAt: now.subtract(const Duration(hours: 2)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'unread-plain',
        title: 'Older unread',
        updatedAt: now.subtract(const Duration(hours: 1)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'running-pinned',
        title: 'Pinned build',
        updatedAt: now.subtract(const Duration(minutes: 1)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-pinned',
        title: 'Pinned notes',
        updatedAt: now.subtract(const Duration(minutes: 10)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-diff',
        title: 'Recent with diff',
        updatedAt: now.subtract(const Duration(minutes: 5)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-plain',
        title: 'Recent plain',
        updatedAt: now.subtract(const Duration(minutes: 5)),
        cwd: '/tmp/app',
      ),
    ]);
    final ws = env.workspace;
    await ws.load();

    final idleDiff = _thread(ws, 'idle-diff')..session;
    ws.select(idleDiff);
    env.kernels['idle-diff']!.emit(
      (seq) => FileEdited(
        seq,
        const FileChange(path: 'a.dart', added: 10, removed: 2),
        turnId: 't0',
      ),
    );

    final needsInput = _thread(ws, 'needs-input')..session;
    final unreadPlain = _thread(ws, 'unread-plain')..session;
    final runningPinned = _thread(ws, 'running-pinned')..session;
    final idlePinned = _thread(ws, 'idle-pinned');

    ws.setPinned(runningPinned, true);
    ws.setPinned(idlePinned, true);

    env.kernels['needs-input']!.emit(
      (seq) => InteractionRequested(
        seq,
        const ApprovalRequest(id: 'r1', title: 'Run', toolName: 'Bash'),
      ),
    );
    env.kernels['unread-plain']!.emit((seq) => TurnEnded(seq, 't1'));
    env.kernels['running-pinned']!.emit((seq) => TurnStarted(seq, 't2'));
    await Future<void>.delayed(Duration.zero);

    // Push unreadPlain's completion into the past relative to the check clock
    // while runningPinned just started, verifying pinned running outranks
    // stale unpinned unread but never outranks needsInput.
    final checkAt = DateTime.now().add(const Duration(hours: 1));
    runningPinned.updatedAt = checkAt;
    final snap = collectSidebarAttention(ws, now: checkAt);
    final ids = snap.entries.map((e) => e.thread.record!.id).toList();
    expect(ids.first, 'needs-input');
    expect(
      ids.indexOf('running-pinned'),
      lessThan(ids.indexOf('unread-plain')),
    );
    expect(ids.indexOf('idle-pinned'), lessThan(ids.indexOf('idle-diff')));
    expect(ids.indexOf('idle-diff'), lessThan(ids.indexOf('idle-plain')));
    expect(needsInput.status, ThreadStatus.needsInput);
    expect(unreadPlain.status, ThreadStatus.unread);
  });

  test(
    'badge ignores running and pinned threads and includes focused needsInput',
    () async {
      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'running',
          title: 'Running',
          updatedAt: now,
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'pinned',
          title: 'Pinned',
          updatedAt: now,
          cwd: '/tmp/app',
        ),
      ]);
      final ws = env.workspace;
      await ws.load();

      final running = _thread(ws, 'running')..session;
      final pinned = _thread(ws, 'pinned');
      ws.select(running);
      ws.setPinned(pinned, true);
      env.kernels['running']!.emit((seq) => TurnStarted(seq, 't1'));
      await Future<void>.delayed(Duration.zero);

      final before = collectSidebarAttention(ws, now: DateTime.now());
      expect(before.badge, isNull);
      expect(before.entries.map((e) => e.thread.record!.id).toList(), [
        'running',
        'pinned',
      ]);

      env.kernels['running']!.emit(
        (seq) => InteractionRequested(
          seq,
          const ApprovalRequest(id: 'r1', title: 'Edit', toolName: 'Edit'),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(ws.isShown(running), isTrue);
      final after = collectSidebarAttention(ws, now: DateTime.now());
      expect(after.badge, ThreadStatus.needsInput);
      expect(after.entries.first.thread, running);
    },
  );

  test('caps passive entries at 8 while keeping all active entries and ranks live completions above cold history', () async {
    final now = DateTime.now();
    final env = _makeWorkspace([
      for (var i = 0; i < 10; i++)
        SessionRecord(
          id: 'recent-$i',
          title: 'Recent $i',
          updatedAt: now.subtract(Duration(minutes: i + 1)),
          cwd: '/tmp/app',
        ),
      SessionRecord(
        id: 'too-old',
        title: 'Too old',
        updatedAt: now.subtract(const Duration(hours: 30)),
        cwd: '/tmp/app',
      ),
    ]);
    final ws = env.workspace;
    await ws.load();

    // Cold start: 24h window, capped at 8, newest first.
    final cold = collectSidebarAttention(ws, now: now);
    expect(cold.badge, isNull);
    expect(cold.entries.length, sidebarAttentionMaxRecent);
    expect(cold.entries.first.thread.record!.id, 'recent-0');
    expect(cold.entries.any((e) => e.thread.record!.id == 'too-old'), isFalse);

    // Interrupted turn on the active thread does NOT record lastCompletedAt.
    final active = _thread(ws, 'recent-9')..session;
    ws.select(active);
    env.kernels['recent-9']!.emit(
      (seq) => TurnEnded(seq, 't-int', interrupted: true),
    );
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNull);

    // Non-interrupted turn promotes recent-9 to the top without wiping out
    // the remaining recent items.
    env.kernels['recent-9']!.emit((seq) => TurnEnded(seq, 't-done'));
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNotNull);

    final afterDone = collectSidebarAttention(ws, now: DateTime.now());
    expect(afterDone.entries.length, sidebarAttentionMaxRecent);
    expect(afterDone.entries.first.thread.record!.id, 'recent-9');

    // After 2h the live-completion boost expires, so older recent-9 drops
    // behind fresher threads once 24h has passed on it.
    final expiredAt = active.lastCompletedAt!.add(const Duration(hours: 25));
    final expired = collectSidebarAttention(ws, now: expiredAt);
    expect(expired.entries, isEmpty);
  });

  testWidgets(
    'popover omits section headers, shows running/pinned/attention rows, marks all read, and selects on tap',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'local-idle',
          title: 'Local done',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          cwd: '/tmp/local-proj',
        ),
        SessionRecord(
          id: 'local-pinned',
          title: 'Pinned spec',
          updatedAt: now.subtract(const Duration(days: 3)),
          cwd: '/tmp/local-proj',
        ),
        SessionRecord(
          id: 'local-running',
          title: 'Running tests',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/local-proj',
        ),
        SessionRecord(
          id: 'local-unread',
          title: 'Local unread',
          updatedAt: now.subtract(const Duration(minutes: 3)),
          cwd: '/tmp/local-proj',
        ),
        SessionRecord(
          id: 'remote-approval',
          title: 'Remote deploy',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: 'ssh://devbox/srv/api',
        ),
      ]);
      final ws = env.workspace;
      await tester.pumpWidget(BaoCodeApp(workspace: ws));
      await tester.runAsync(ws.load);
      await tester.pump();

      // Switch sidebar to local host only; remote thread should still appear
      // in the bell popover.
      ws.sidebarHost = null;
      final localIdle = _thread(ws, 'local-idle');
      ws.select(localIdle);
      ws.setPinned(_thread(ws, 'local-pinned'), true);
      await tester.pump();

      (_thread(ws, 'local-running')..session);
      (_thread(ws, 'local-unread')..session);
      (_thread(ws, 'remote-approval')..session);
      env.kernels['local-running']!.emit((seq) => TurnStarted(seq, 'tr'));
      env.kernels['local-unread']!.emit((seq) => TurnEnded(seq, 'tu'));
      env.kernels['remote-approval']!.emit(
        (seq) => InteractionRequested(
          seq,
          const ApprovalRequest(id: 'rem-1', title: 'Deploy', toolName: 'Bash'),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      // Tap the bell button in the sidebar heading.
      final bell = _inSidebar(find.byKey(sidebarAttentionButtonKey));
      expect(bell, findsOneWidget);
      await tester.tap(bell);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // No "Recently completed" or "Needs attention" section headers.
      expect(_inPopover(find.text('Recently completed')), findsNothing);
      expect(_inPopover(find.textContaining('Needs attention')), findsNothing);

      // All categories render in the unified ranked list.
      expect(_inPopover(find.text('Remote deploy')), findsOneWidget);
      expect(_inPopover(find.text('Local unread')), findsOneWidget);
      expect(_inPopover(find.text('Running tests')), findsOneWidget);
      expect(_inPopover(find.text('Pinned spec')), findsOneWidget);
      expect(_inPopover(find.text('Local done')), findsOneWidget);
      expect(_inPopover(find.text('Mark all read')), findsOneWidget);

      // Host label, reason badges, and pin indicator are shown.
      expect(_inPopover(find.text('devbox')), findsOneWidget);
      expect(_inPopover(find.text('Needs approval')), findsOneWidget);
      expect(_inPopover(find.text('Running')), findsOneWidget);
      expect(_inPopover(find.byIcon(Icons.push_pin)), findsOneWidget);

      // Mark all read clears unread and hides the button, keeping the item.
      await tester.tap(_inPopover(find.text('Mark all read')));
      await tester.pump();

      expect(_inPopover(find.text('Mark all read')), findsNothing);
      expect(_inPopover(find.text('Local unread')), findsOneWidget);

      // Tapping the remote approval item selects it and closes the popover.
      await tester.tap(_inPopover(find.text('Remote deploy')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(ws.current?.record?.id, 'remote-approval');
      expect(find.byKey(sidebarAttentionPopoverKey), findsNothing);
    },
  );
}
