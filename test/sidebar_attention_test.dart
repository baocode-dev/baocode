import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/widgets/hover_scroll_text.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/ide/ide_hover.dart' show ideHoverDelay;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_attention.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/workspace.dart';

class _FakeKernel implements AgentKernel, RunsBackgroundTasks {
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
  void stopTask(String taskId) {}

  @override
  void moveToBackground(String toolUseId) {}

  @override
  bool get interruptStopsBackgroundTasks => false;

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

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
  final List<String> deleted = [];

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
  Future<void> delete(String id) async {
    deleted.add(id);
  }
}

({
  Workspace workspace,
  Map<String, _FakeKernel> kernels,
  _StaticCatalog catalog,
})
_makeWorkspace(List<SessionRecord> records) {
  final kernels = <String, _FakeKernel>{};
  final catalog = _StaticCatalog(records);
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'fake',
    label: 'Fake',
    icon: Icons.bolt,
    description: '',
    catalog: catalog,
    create: (context) {
      final id = context.resume?.id ?? 'new-${kernels.length}';
      return kernels[id] = _FakeKernel(descriptor, sessionId: id);
    },
  );
  return (
    workspace: Workspace(kernels: [descriptor]),
    kernels: kernels,
    catalog: catalog,
  );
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

  test('caps passive entries at 30 while keeping all active entries and ranks live completions above cold history', () async {
    final now = DateTime.now();
    final env = _makeWorkspace([
      for (var i = 0; i < 35; i++)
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

    // Cold start: 24h window, capped at 30, newest first.
    expect(sidebarAttentionMaxRecent, 30);
    final cold = collectSidebarAttention(ws, now: now);
    expect(cold.badge, isNull);
    expect(cold.entries.length, sidebarAttentionMaxRecent);
    expect(cold.entries.first.thread.record!.id, 'recent-0');
    expect(cold.entries.any((e) => e.thread.record!.id == 'too-old'), isFalse);
    expect(cold.projects.map((p) => p.project.path).toList(), ['/tmp/app']);

    // Interrupted turn on the active thread does NOT record lastCompletedAt.
    final active = _thread(ws, 'recent-34')..session;
    ws.select(active);
    env.kernels['recent-34']!.emit(
      (seq) => TurnEnded(seq, 't-int', interrupted: true),
    );
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNull);

    // Non-interrupted turn promotes recent-34 to the top without wiping out
    // the remaining recent items.
    env.kernels['recent-34']!.emit((seq) => TurnEnded(seq, 't-done'));
    await Future<void>.delayed(Duration.zero);
    expect(active.lastCompletedAt, isNotNull);

    final afterDone = collectSidebarAttention(ws, now: DateTime.now());
    expect(afterDone.entries.length, sidebarAttentionMaxRecent);
    expect(afterDone.entries.first.thread.record!.id, 'recent-34');

    // After 2h the live-completion boost expires, so older recent-34 drops
    // behind fresher threads once 24h has passed on it.
    final expiredAt = active.lastCompletedAt!.add(const Duration(hours: 25));
    final expired = collectSidebarAttention(ws, now: expiredAt);
    expect(expired.entries, isEmpty);
  });

  testWidgets('a background command yields to unread replies and active agents '
      'in the sidebar and folded project', (tester) async {
    final env = _makeWorkspace([
      SessionRecord(
        id: 'dev',
        title: 'Dev server',
        cwd: '/tmp/app',
        updatedAt: DateTime.now(),
      ),
      // Project headers fold only when there is more than one project.
      SessionRecord(
        id: 'other',
        title: 'Other',
        cwd: '/tmp/other',
        updatedAt: DateTime.now(),
      ),
    ]);
    final ws = env.workspace;
    addTearDown(ws.dispose);
    await tester.runAsync(ws.load);
    final thread = _thread(ws, 'dev')..session;
    final kernel = env.kernels['dev']!;
    await tester.pumpWidget(
      MaterialApp(
        home: Sidebar(workspace: ws, onCollapse: () {}),
      ),
    );
    KernelTask task(KernelTaskKind kind) => KernelTask(
      id: kind.name,
      description: kind.name,
      kind: kind,
      status: CommandStatus.running,
      startedAt: DateTime(2026),
    );
    final command = task(KernelTaskKind.command);
    final agent = task(KernelTaskKind.agent);
    final spinner = _inSidebar(find.byType(PixelLoader));
    final terminal = _inSidebar(find.byIcon(Codicons.terminal));

    kernel
      ..emit((seq) => TurnStarted(seq, 'start'))
      ..emit((seq) => TasksReported(seq, [command]))
      ..emit((seq) => TurnEnded(seq, 'start'));
    await tester.pump();
    expect(thread.shownStatus, ThreadStatus.running);
    expect(spinner, findsNothing);
    expect(terminal, findsNothing);
    expect(
      _inSidebar(
        find.byWidgetPredicate(
          (w) => w is StatusIndicator && w.status == ThreadStatus.unread,
        ),
      ),
      findsOneWidget,
    );

    expect(collectSidebarAttention(ws).hasUnread, isTrue);
    ws.markAllUnreadSeen();
    await tester.pump();
    expect(terminal, findsOneWidget);
    final read = collectSidebarAttention(ws);
    expect(read.hasUnread, isFalse);
    expect(read.projects.first.activity, ThreadIndicator.command);

    // No nested hover card on the leading terminal icon; the row-level hover
    // over the title reports "Background command running" cleanly once.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(terminal));
    await tester.pump(ideHoverDelay + const Duration(milliseconds: 50));
    expect(find.text('Background command running'), findsNothing);
    await mouse.moveTo(tester.getCenter(_inSidebar(find.text('Dev server'))));
    await tester.pump(ideHoverDelay + const Duration(milliseconds: 50));
    expect(find.textContaining('Background command running'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(milliseconds: 200));

    ws.select(thread);
    kernel.emit((seq) => TurnStarted(seq, 'again'));
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(terminal, findsNothing);

    kernel.emit(
      (seq) => InteractionRequested(
        seq,
        const ApprovalRequest(id: 'run', title: 'Run', toolName: 'Bash'),
      ),
    );
    await tester.pump();
    expect(thread.indicator, ThreadIndicator.needsInput);
    expect(spinner, findsNothing);
    expect(terminal, findsNothing);

    kernel
      ..emit((seq) => InteractionResolved(seq, 'run'))
      ..emit((seq) => TasksReported(seq, [command, agent]))
      ..emit((seq) => TurnEnded(seq, 'again'));
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(terminal, findsNothing);

    await tester.tap(_inSidebar(find.text('app')));
    await tester.pump();
    expect(_inSidebar(find.text('Dev server')), findsNothing);
    expect(spinner, findsOneWidget);
    kernel.emit((seq) => TasksReported(seq, [command]));
    await tester.pump();
    expect(spinner, findsNothing);
    expect(terminal, findsOneWidget);

    // A change in task kind alone must refresh the header.
    kernel.emit((seq) => TasksReported(seq, [task(KernelTaskKind.other)]));
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(terminal, findsNothing);

    kernel.emit((seq) => TasksReported(seq, []));
    await tester.pump();
    expect(terminal, findsNothing);
    expect(spinner, findsNothing);
  });

  test('background-command unread uses unread rank/timestamp and projectActivity prefers running over command', () async {
    final now = DateTime.now();
    final env = _makeWorkspace([
      SessionRecord(
        id: 'cmd-unread',
        title: 'Dev server unread',
        cwd: '/tmp/proj',
        updatedAt: now.subtract(const Duration(hours: 2)),
      ),
      SessionRecord(
        id: 'active-agent',
        title: 'Active agent',
        cwd: '/tmp/proj',
        updatedAt: now.subtract(const Duration(minutes: 1)),
      ),
    ]);
    final ws = env.workspace;
    addTearDown(ws.dispose);
    await ws.load();

    final cmdThread = _thread(ws, 'cmd-unread')..session;
    final activeThread = _thread(ws, 'active-agent')..session;
    final cmdKernel = env.kernels['cmd-unread']!;
    final activeKernel = env.kernels['active-agent']!;

    final command = KernelTask(
      id: 'dev',
      description: 'npm run dev',
      kind: KernelTaskKind.command,
      status: CommandStatus.running,
      startedAt: now.subtract(const Duration(hours: 1)),
    );

    // Background-command thread finishes a turn while unselected (unread),
    // while activeThread is actively streaming.
    ws.select(activeThread);
    cmdKernel
      ..emit((seq) => TurnStarted(seq, 'c1'))
      ..emit((seq) => TasksReported(seq, [command]))
      ..emit((seq) => TurnEnded(seq, 'c1'));
    activeKernel.emit((seq) => TurnStarted(seq, 'a1'));
    await Future<void>.delayed(Duration.zero);

    final snap1 = collectSidebarAttention(ws, now: DateTime.now());
    expect(snap1.entries.map((e) => e.thread.id), [
      'cmd-unread',
      'active-agent',
    ]);
    final unreadEntry = snap1.entries.first;
    expect(unreadEntry.bucket, AttentionBucket.unread);
    expect(unreadEntry.reason, AttentionReason.unread);
    expect(unreadEntry.at, cmdThread.lastCompletedAt);
    expect(unreadEntry.score, greaterThan(snap1.entries.last.score));
    expect(snap1.projects.single.badge, ThreadStatus.unread);
    expect(snap1.projects.single.activity, ThreadIndicator.running);

    // Mark unread seen: cmdThread becomes command-only running, while
    // activeThread is still actively running -> projectActivity stays running.
    ws.markAllUnreadSeen();
    final snap2 = collectSidebarAttention(ws, now: DateTime.now());
    expect(snap2.hasUnread, isFalse);
    expect(snap2.projects.single.badge, isNull);
    expect(snap2.projects.single.activity, ThreadIndicator.running);

    // Stop activeThread (already selected, so idle) -> only background
    // command remains -> projectActivity degrades cleanly to command.
    activeKernel.emit((seq) => TurnEnded(seq, 'a1'));
    await Future<void>.delayed(Duration.zero);
    final snap3 = collectSidebarAttention(ws, now: DateTime.now());
    expect(snap3.projects.single.badge, isNull);
    expect(snap3.projects.single.activity, ThreadIndicator.command);
    expect(cmdThread.indicator, ThreadIndicator.command);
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

      // Tap the bell+label button in the sidebar heading.
      final bell = _inSidebar(find.byKey(sidebarAttentionButtonKey));
      expect(bell, findsOneWidget);
      expect(
        find.descendant(of: bell, matching: find.text('Priority')),
        findsOneWidget,
      );
      await tester.tap(bell);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Popover uses the widened width.
      expect(
        tester.getSize(find.byKey(sidebarAttentionPopoverKey)).width,
        sidebarAttentionPopoverWidth,
      );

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

      // Hovering a row reveals a pin toggle that updates pinned state without
      // closing the popover or switching the selected thread.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_inPopover(find.text('Local done'))));
      await tester.pump();

      final pinButton = _inPopover(find.byIcon(Icons.push_pin_outlined));
      expect(pinButton, findsOneWidget);
      await tester.tap(pinButton);
      await tester.pump();

      expect(localIdle.pinned, isTrue);
      expect(find.byKey(sidebarAttentionPopoverKey), findsOneWidget);
      expect(ws.current?.record?.id, 'local-idle');

      // Hovering a pinned row reveals unpin and toggles it back off.
      await mouse.moveTo(
        tester.getCenter(_inPopover(find.text('Pinned spec'))),
      );
      await tester.pump();
      final unpinButton = _inPopover(
        find.byWidgetPredicate(
          (w) => w is SidebarIconButton && w.icon == Icons.push_pin,
        ),
      );
      expect(unpinButton, findsOneWidget);
      await tester.tap(unpinButton);
      await tester.pump();

      expect(_thread(ws, 'local-pinned').pinned, isFalse);
      expect(find.byKey(sidebarAttentionPopoverKey), findsOneWidget);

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

  testWidgets('hovering a popover row offers delayed delete with undo toast', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final env = _makeWorkspace([
      SessionRecord(
        id: 'keep-me',
        title: 'Keep thread',
        updatedAt: now.subtract(const Duration(minutes: 2)),
        cwd: '/tmp/local-proj',
      ),
      SessionRecord(
        id: 'drop-me',
        title: 'Drop thread',
        updatedAt: now.subtract(const Duration(minutes: 5)),
        cwd: '/tmp/local-proj',
      ),
    ]);
    final ws = env.workspace;
    await tester.pumpWidget(BaoCodeApp(workspace: ws));
    await tester.runAsync(ws.load);
    await tester.pump();

    await tester.tap(_inSidebar(find.byKey(sidebarAttentionButtonKey)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_inPopover(find.text('Drop thread'))));
    await tester.pump();

    final deleteButton = _inPopover(find.byIcon(Icons.delete_outline_rounded));
    expect(deleteButton, findsOneWidget);
    await tester.tap(deleteButton);
    await tester.pump();

    // Immediately hidden from the popover while an undo toast appears;
    // catalog delete has not fired yet.
    expect(_inPopover(find.text('Drop thread')), findsNothing);
    expect(find.byKey(sidebarAttentionPopoverKey), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(env.catalog.deleted, isEmpty);

    // Clicking Undo restores the row and keeps the popover open.
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(_inPopover(find.text('Drop thread')), findsOneWidget);
    expect(find.byKey(sidebarAttentionPopoverKey), findsOneWidget);
    expect(env.catalog.deleted, isEmpty);

    // Deleting again and letting the delay expire commits the deletion.
    await mouse.moveTo(tester.getCenter(_inPopover(find.text('Drop thread'))));
    await tester.pump();
    await tester.tap(_inPopover(find.byIcon(Icons.delete_outline_rounded)));
    await tester.pump();

    expect(_inPopover(find.text('Drop thread')), findsNothing);
    await tester.pump(
      Workspace.deleteDelay + const Duration(milliseconds: 200),
    );
    await tester.pump();

    expect(env.catalog.deleted, ['drop-me']);
  });

  testWidgets(
    'popover row shows plain-text last user message and scrolls it on row hover',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const rawHistoryMessage =
          '[Image #1] **Redesign** the `List<String>` block HTML layout so the long preview scrolls smoothly when hovering over the row in the priority popover';
      const expectedPlainHistory =
          'Redesign the List<String> block HTML layout so the long preview scrolls smoothly when hovering over the row in the priority popover';

      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'closed-history',
          title: 'HTML block redesign',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/baocode',
          lastUserMessage: rawHistoryMessage,
        ),
        SessionRecord(
          id: 'live-chat',
          title: 'Live session',
          updatedAt: now.subtract(const Duration(minutes: 4)),
          cwd: '/tmp/baocode',
          lastUserMessage: 'Old stored prompt',
        ),
      ]);
      final ws = env.workspace;
      await tester.pumpWidget(BaoCodeApp(workspace: ws));
      await tester.runAsync(ws.load);
      await tester.pump();

      // Open live-chat and emit a new user message plus a subagent message
      // afterward (which must not replace the user's own text).
      _thread(ws, 'live-chat').session;
      env.kernels['live-chat']!.emit(
        (seq) => ItemUpserted(
          seq,
          'u-live-1',
          const UserMessageItem(
            text: '[Image #2] Check **plain** output\nwith `Map<String, int>`',
          ),
        ),
      );
      env.kernels['live-chat']!.emit(
        (seq) => ItemUpserted(
          seq,
          'u-live-agent',
          const UserMessageItem(
            text: 'Subagent report should be ignored',
            fromAgent: 'worker',
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      await tester.tap(_inSidebar(find.byKey(sidebarAttentionButtonKey)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Unopened historical thread renders cleaned plain text from SessionRecord.
      expect(_inPopover(find.text(expectedPlainHistory)), findsOneWidget);
      // Open thread renders cleaned plain text from the latest sent message.
      expect(
        _inPopover(find.text('Check plain output with Map<String, int>')),
        findsOneWidget,
      );

      // Hovering the row starts horizontal scrolling for the overflowing preview.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(
        tester.getCenter(_inPopover(find.text('HTML block redesign'))),
      );
      await tester.pump();
      await tester.pump();

      final horizontalScroll = find.descendant(
        of: _inPopover(find.byType(HoverScrollText)),
        matching: find.byType(SingleChildScrollView),
      );
      expect(horizontalScroll, findsOneWidget);
      final controller = tester
          .widget<SingleChildScrollView>(horizontalScroll)
          .controller!;
      // Starts scrolling immediately without waiting for HoverScrollText.pause.
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.offset, greaterThan(0));

      // Moving pointer away stops scrolling and restores ellipsis truncation.
      await mouse.moveTo(const Offset(10, 10));
      await tester.pump();
      expect(horizontalScroll, findsNothing);
    },
  );

  testWidgets(
    'popover header fixes search and exclusive project chips with inherited attention dots and scroll fade',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'alpha-approval',
          title: 'Deploy alpha',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/alpha',
          lastUserMessage: 'ship alpha release',
        ),
        SessionRecord(
          id: 'beta-running',
          title: 'Build beta',
          updatedAt: now.subtract(const Duration(minutes: 3)),
          cwd: '/tmp/beta',
          lastUserMessage: 'compile beta widgets',
        ),
        for (var i = 0; i < 30; i++)
          SessionRecord(
            id: 'beta-idle-$i',
            title: 'Beta task $i',
            updatedAt: now.subtract(Duration(minutes: 10 + i)),
            cwd: '/tmp/beta',
          ),
        // Falls outside the 30-entry passive cap, so it must NOT appear as a
        // project filter chip.
        SessionRecord(
          id: 'gamma-capped-out',
          title: 'Gamma old idle',
          updatedAt: now.subtract(const Duration(hours: 5)),
          cwd: '/tmp/gamma',
        ),
      ]);
      final ws = env.workspace;
      await tester.pumpWidget(BaoCodeApp(workspace: ws));
      await tester.runAsync(ws.load);
      await tester.pump();

      (_thread(ws, 'alpha-approval')..session);
      (_thread(ws, 'beta-running')..session);
      env.kernels['alpha-approval']!.emit(
        (seq) => InteractionRequested(
          seq,
          const ApprovalRequest(id: 'a-1', title: 'Approve', toolName: 'Bash'),
        ),
      );
      env.kernels['beta-running']!.emit((seq) => TurnStarted(seq, 'b-1'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      await tester.tap(_inSidebar(find.byKey(sidebarAttentionButtonKey)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final allChip = _inPopover(find.byKey(sidebarAttentionFilterAllKey));
      final alphaChip = _inPopover(
        find.byKey(const ValueKey('sidebar-attention-project-/tmp/alpha')),
      );
      final betaChip = _inPopover(
        find.byKey(const ValueKey('sidebar-attention-project-/tmp/beta')),
      );
      final gammaChip = _inPopover(
        find.byKey(const ValueKey('sidebar-attention-project-/tmp/gamma')),
      );
      expect(allChip, findsOneWidget);
      expect(alphaChip, findsOneWidget);
      expect(betaChip, findsOneWidget);
      expect(gammaChip, findsNothing);

      // Filter chips wrap instead of clipping horizontally.
      expect(
        find.ancestor(of: allChip, matching: _inPopover(find.byType(Wrap))),
        findsOneWidget,
      );

      // Search field is automatically focused when the popover opens.
      final searchField = tester.widget<TextField>(
        _inPopover(find.byKey(sidebarAttentionSearchFieldKey)),
      );
      expect(searchField.focusNode!.hasFocus, isTrue);

      // Project chips follow attention priority order (alpha needsInput before beta)
      // and inherit each project's attention status indicator.
      expect(
        tester.getTopLeft(alphaChip).dx,
        lessThan(tester.getTopLeft(betaChip).dx),
      );
      expect(
        find.descendant(
          of: alphaChip,
          matching: find.byWidgetPredicate(
            (w) => w is StatusIndicator && w.status == ThreadStatus.needsInput,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: betaChip,
          matching: find.byWidgetPredicate(
            (w) => w is StatusIndicator && w.status == ThreadStatus.running,
          ),
        ),
        findsOneWidget,
      );

      bool isSelected(Finder chip) =>
          tester
              .widget<Semantics>(
                find
                    .descendant(of: chip, matching: find.byType(Semantics))
                    .first,
              )
              .properties
              .selected ==
          true;

      // Initial state: only All selected; both projects' entries shown.
      expect(isSelected(allChip), isTrue);
      expect(isSelected(alphaChip), isFalse);
      expect(isSelected(betaChip), isFalse);
      expect(
        find.descendant(of: allChip, matching: find.byIcon(Codicons.layers)),
        findsOneWidget,
      );
      expect(_inPopover(find.text('Deploy alpha')), findsOneWidget);
      expect(_inPopover(find.text('Build beta')), findsOneWidget);

      // Scrolling the list keeps the header fixed and uses vertical ScrollEdgeFade.
      final searchBefore = tester.getTopLeft(
        _inPopover(find.byKey(sidebarAttentionSearchFieldKey)),
      );
      final verticalFade = _inPopover(
        find.byWidgetPredicate(
          (w) => w is ScrollEdgeFade && w.axis == Axis.vertical,
        ),
      );
      expect(verticalFade, findsOneWidget);
      await tester.drag(verticalFade, const Offset(0, -180));
      await tester.pump();
      expect(
        tester.getTopLeft(
          _inPopover(find.byKey(sidebarAttentionSearchFieldKey)),
        ),
        searchBefore,
      );

      // Tapping alpha exclusively shows alpha while keeping beta's attention dot.
      await tester.tap(alphaChip);
      await tester.pump();
      expect(isSelected(allChip), isFalse);
      expect(isSelected(alphaChip), isTrue);
      expect(isSelected(betaChip), isFalse);
      expect(_inPopover(find.text('Deploy alpha')), findsOneWidget);
      expect(_inPopover(find.text('Build beta')), findsNothing);
      expect(
        find.descendant(
          of: betaChip,
          matching: find.byWidgetPredicate(
            (w) => w is StatusIndicator && w.status == ThreadStatus.running,
          ),
        ),
        findsOneWidget,
      );

      // Tapping beta switches exclusively from alpha to beta.
      await tester.tap(betaChip);
      await tester.pump();
      expect(isSelected(allChip), isFalse);
      expect(isSelected(alphaChip), isFalse);
      expect(isSelected(betaChip), isTrue);
      expect(_inPopover(find.text('Deploy alpha')), findsNothing);
      expect(_inPopover(find.text('Build beta')), findsOneWidget);
      expect(
        find.descendant(
          of: alphaChip,
          matching: find.byWidgetPredicate(
            (w) => w is StatusIndicator && w.status == ThreadStatus.needsInput,
          ),
        ),
        findsOneWidget,
      );

      // Tapping the active project chip again returns to All.
      await tester.tap(betaChip);
      await tester.pump();
      expect(isSelected(allChip), isTrue);
      expect(isSelected(betaChip), isFalse);
      expect(_inPopover(find.text('Deploy alpha')), findsOneWidget);
      expect(_inPopover(find.text('Build beta')), findsOneWidget);

      // Selecting alpha then tapping All returns to All.
      await tester.tap(alphaChip);
      await tester.pump();
      expect(isSelected(alphaChip), isTrue);
      await tester.tap(allChip);
      await tester.pump();
      expect(isSelected(allChip), isTrue);
      expect(_inPopover(find.text('Build beta')), findsOneWidget);

      // Search filters by last user message and keeps project chips visible.
      await tester.enterText(
        _inPopover(find.byKey(sidebarAttentionSearchFieldKey)),
        'compile beta',
      );
      await tester.pump();
      expect(_inPopover(find.text('Build beta')), findsOneWidget);
      expect(_inPopover(find.text('Deploy alpha')), findsNothing);
      expect(alphaChip, findsOneWidget);
      expect(betaChip, findsOneWidget);
    },
  );
}
