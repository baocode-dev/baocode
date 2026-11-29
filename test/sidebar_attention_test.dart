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
  test('buckets needsInput before unread, sorts newest first, and excludes P2/running/archived', () async {
    final base = DateTime(2026, 11, 29, 17, 0);
    final env = _makeWorkspace([
      SessionRecord(
        id: 'approval',
        title: 'Run migration',
        updatedAt: base.subtract(const Duration(minutes: 10)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'question',
        title: 'Pick theme',
        updatedAt: base.subtract(const Duration(minutes: 5)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'unread-old',
        title: 'Old unread',
        updatedAt: base.subtract(const Duration(minutes: 8)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'unread-new',
        title: 'New unread',
        updatedAt: base.subtract(const Duration(minutes: 2)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'running',
        title: 'Still working',
        updatedAt: base.subtract(const Duration(minutes: 1)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'idle-with-diff',
        title: 'Idle diff only',
        updatedAt: base.subtract(const Duration(days: 2)),
        cwd: '/tmp/app',
      ),
      SessionRecord(
        id: 'archived-unread',
        title: 'Archived one',
        updatedAt: base.subtract(const Duration(minutes: 1)),
        cwd: '/tmp/app',
      ),
    ]);
    final ws = env.workspace;
    await ws.load();

    // Open sessions and drive events while another thread is focused.
    final idleDiff = _thread(ws, 'idle-with-diff')..session;
    ws.select(idleDiff);
    env.kernels['idle-with-diff']!.emit(
      (seq) => FileEdited(
        seq,
        const FileChange(path: 'a.dart', added: 10, removed: 2),
        turnId: 't0',
      ),
    );

    final approval = _thread(ws, 'approval')..session;
    final question = _thread(ws, 'question')..session;
    final unreadOld = _thread(ws, 'unread-old')..session;
    final unreadNew = _thread(ws, 'unread-new')..session;
    final running = _thread(ws, 'running')..session;
    final archivedUnread = _thread(ws, 'archived-unread')..session;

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
      snap.needsAttention.map((e) => (e.thread.record!.id, e.reason)).toList(),
      [
        ('question', AttentionReason.question),
        ('approval', AttentionReason.approval),
        ('unread-new', AttentionReason.unread),
        ('unread-old', AttentionReason.unread),
      ],
    );
    // Idle thread with pending diff is NOT in needsAttention (no P2).
    expect(
      snap.needsAttention.any((e) => identical(e.thread, idleDiff)),
      isFalse,
    );
    // Running and archived are excluded.
    expect(
      snap.needsAttention.any((e) => identical(e.thread, running)),
      isFalse,
    );
    expect(snap.badge, ThreadStatus.needsInput);
    // Make sure unused locals are checked too.
    expect(approval.status, ThreadStatus.needsInput);
    expect(question.status, ThreadStatus.needsInput);
    expect(unreadOld.status, ThreadStatus.unread);
    expect(unreadNew.status, ThreadStatus.unread);
  });

  test('badge does not exclude the currently focused conversation', () async {
    final env = _makeWorkspace([
      SessionRecord(
        id: 'focused',
        title: 'Focused chat',
        updatedAt: DateTime.now(),
        cwd: '/tmp/app',
      ),
    ]);
    final ws = env.workspace;
    await ws.load();

    final focused = _thread(ws, 'focused')..session;
    ws.select(focused);
    env.kernels['focused']!.emit(
      (seq) => InteractionRequested(
        seq,
        const ApprovalRequest(id: 'r1', title: 'Edit', toolName: 'Edit'),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(ws.isShown(focused), isTrue);
    final snap = collectSidebarAttention(ws);
    expect(snap.badge, ThreadStatus.needsInput);
    expect(snap.needsAttention.single.thread, focused);
  });

  test('cold-start fallback caps at 8 within 24h; live completions take over within 2h and skip interrupted turns', () async {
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
    expect(cold.needsAttention, isEmpty);
    expect(cold.recentCompleted.length, sidebarAttentionMaxRecent);
    expect(cold.recentCompleted.first.thread.record!.id, 'recent-0');
    expect(
      cold.recentCompleted.any((e) => e.thread.record!.id == 'too-old'),
      isFalse,
    );

    // Interrupted turn on the active thread does NOT record lastCompletedAt.
    final active = _thread(ws, 'recent-9')..session;
    ws.select(active);
    env.kernels['recent-9']!.emit(
      (seq) => TurnEnded(seq, 't-int', interrupted: true),
    );
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNull);

    // Non-interrupted turn records lastCompletedAt and replaces cold fallback.
    env.kernels['recent-9']!.emit((seq) => TurnEnded(seq, 't-done'));
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNotNull);

    final afterDone = collectSidebarAttention(ws, now: DateTime.now());
    expect(afterDone.recentCompleted.map((e) => e.thread.record!.id).toList(), [
      'recent-9',
    ]);

    // Expires after 2h window (and falls back to 24h cold list only if empty).
    final later = active.lastCompletedAt!.add(const Duration(hours: 3));
    final expired = collectSidebarAttention(ws, now: later);
    expect(
      expired.recentCompleted.any((e) => e.thread.record!.id == 'recent-9'),
      isFalse,
    );
  });

  testWidgets(
    'megaphone popover shows cross-host items, marks all read, and selects on tap',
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
      // in the megaphone popover.
      ws.sidebarHost = null;
      final localIdle = _thread(ws, 'local-idle');
      ws.select(localIdle);
      await tester.pump();

      (_thread(ws, 'local-unread')..session);
      (_thread(ws, 'remote-approval')..session);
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
      await tester.pumpAndSettle();

      expect(_inPopover(find.text('Needs attention · 2')), findsOneWidget);
      expect(_inPopover(find.text('Recently completed')), findsOneWidget);
      expect(_inPopover(find.text('Remote deploy')), findsOneWidget);
      expect(_inPopover(find.text('Local unread')), findsOneWidget);
      expect(_inPopover(find.text('Mark all read')), findsOneWidget);
      // Host label and reason badge are shown in the remote entry's subtitle.
      expect(_inPopover(find.text('devbox')), findsOneWidget);
      expect(_inPopover(find.text('Needs approval')), findsOneWidget);

      // Mark all read clears unread but keeps needsInput.
      await tester.tap(_inPopover(find.text('Mark all read')));
      await tester.pump();

      expect(_inPopover(find.text('Needs attention · 1')), findsOneWidget);
      expect(_inPopover(find.text('Mark all read')), findsNothing);
      // Unread thread moved smoothly into Recently completed.
      expect(_inPopover(find.text('Local unread')), findsOneWidget);

      // Tapping the remote approval item selects it and closes the popover.
      await tester.tap(_inPopover(find.text('Remote deploy')));
      await tester.pumpAndSettle();

      expect(ws.current?.record?.id, 'remote-approval');
      expect(find.byKey(sidebarAttentionPopoverKey), findsNothing);
    },
  );
}
