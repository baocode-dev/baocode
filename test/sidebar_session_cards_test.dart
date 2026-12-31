import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_session_cards.dart';
import 'package:baocode/theme/app_theme.dart';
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
  return (workspace: Workspace(kernels: [descriptor]), kernels: kernels);
}

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((t) => t.record?.id == id);

void main() {
  test(
    'collectSessionCards ranks by status, counts buckets, and filters cleanly',
    () async {
      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'approval',
          title: 'Run migration',
          updatedAt: now.subtract(const Duration(minutes: 20)),
          cwd: '/tmp/alpha',
        ),
        SessionRecord(
          id: 'running',
          title: 'Refactor sidebar',
          updatedAt: now.subtract(const Duration(minutes: 15)),
          cwd: '/tmp/alpha',
        ),
        SessionRecord(
          id: 'unread',
          title: 'Fix search index',
          updatedAt: now.subtract(const Duration(minutes: 10)),
          cwd: '/tmp/beta',
        ),
        SessionRecord(
          id: 'idle-pinned',
          title: 'Architecture notes',
          updatedAt: now.subtract(const Duration(minutes: 30)),
          cwd: '/tmp/beta',
        ),
        SessionRecord(
          id: 'idle-recent',
          title: 'Clean up tests',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/beta',
        ),
        SessionRecord(
          id: 'archived',
          title: 'Old experiment',
          updatedAt: now.subtract(const Duration(days: 3)),
          cwd: '/tmp/alpha',
        ),
      ]);
      final ws = env.workspace;
      await ws.load();

      final idleRecent = _thread(ws, 'idle-recent')..session;
      ws.select(idleRecent);

      _thread(ws, 'approval').session;
      _thread(ws, 'running').session;
      final unread = _thread(ws, 'unread')..session;
      final idlePinned = _thread(ws, 'idle-pinned');
      final archived = _thread(ws, 'archived');

      ws.setPinned(idlePinned, true);
      ws.setArchived(archived, true);

      env.kernels['approval']!.emit(
        (seq) => InteractionRequested(
          seq,
          const ApprovalRequest(
            id: 'req-1',
            title: 'Run shell',
            toolName: 'Bash',
            preview: CommandPreview('dart test'),
          ),
        ),
      );
      env.kernels['running']!.emit((seq) => TurnStarted(seq, 't-run'));
      env.kernels['unread']!.emit((seq) => TurnEnded(seq, 't-done'));
      await Future<void>.delayed(Duration.zero);

      final all = collectSessionCards(ws);
      expect(all.total, 5);
      expect(all.archivedCount, 1);
      expect(all.pinnedCount, 1);
      expect(all.unreadCount, 1);
      expect(all.counts[SessionCardStatusFilter.needsInput], 1);
      expect(all.counts[SessionCardStatusFilter.running], 1);
      expect(all.counts[SessionCardStatusFilter.unread], 1);
      expect(all.counts[SessionCardStatusFilter.idle], 2);
      expect(all.threads.map((t) => t.record?.id).toList(), [
        'approval',
        'running',
        'unread',
        'idle-pinned',
        'idle-recent',
      ]);
      expect(all.projects.map((p) => p.project.path).toList(), [
        '/tmp/alpha',
        '/tmp/beta',
      ]);

      // Filter by status
      final onlyRunning = collectSessionCards(
        ws,
        status: SessionCardStatusFilter.running,
      );
      expect(onlyRunning.threads.map((t) => t.record?.id), ['running']);

      // Filter by pinned
      final pinned = collectSessionCards(ws, pinnedOnly: true);
      expect(pinned.threads.map((t) => t.record?.id), ['idle-pinned']);

      // Filter by archived
      final archivedSnap = collectSessionCards(ws, showArchived: true);
      expect(archivedSnap.threads.map((t) => t.record?.id), ['archived']);

      // Filter by project + search query
      final betaSearch = collectSessionCards(
        ws,
        projectPath: '/tmp/beta',
        query: 'search',
      );
      expect(betaSearch.threads.map((t) => t.record?.id), ['unread']);

      // Sort by recent ignores priority weight
      final recent = collectSessionCards(ws, sort: SessionCardSort.recent);
      expect(recent.threads.first.record?.id, isNot('idle-pinned'));
      expect(recent.threads.last.record?.id, 'idle-pinned');

      // Verify tag filtering
      final tag = ws.createThreadTag(label: 'Urgent', color: 'charts.red');
      ws.setThreadTagAll([unread], tag.id, true);
      final byTag = collectSessionCards(ws, tagId: tag.id);
      expect(byTag.threads.map((t) => t.record?.id), ['unread']);
    },
  );

  testWidgets(
    'sidebar toggle smoothly expands card wall, filters by status, selects card, and closes on Esc',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'approval',
          title: 'Deploy database',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          cwd: '/tmp/alpha',
        ),
        SessionRecord(
          id: 'running',
          title: 'Build card view',
          updatedAt: now.subtract(const Duration(minutes: 3)),
          cwd: '/tmp/alpha',
        ),
        SessionRecord(
          id: 'idle',
          title: 'Write release notes',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/beta',
        ),
      ]);
      final ws = env.workspace;
      await ws.load();

      final idle = _thread(ws, 'idle')..session;
      ws.select(idle);
      final approval = _thread(ws, 'approval')..session;
      final running = _thread(ws, 'running')..session;

      env.kernels['approval']!.emit(
        (seq) => InteractionRequested(
          seq,
          const ApprovalRequest(
            id: 'req-1',
            title: 'Apply migration',
            toolName: 'Bash',
            preview: CommandPreview('alembic upgrade head'),
          ),
        ),
      );
      env.kernels['running']!.emit((seq) => TurnStarted(seq, 't-1'));
      await tester.pump();

      AgentThread? selected;
      var open = false;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return Scaffold(
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      Row(
                        children: [
                          SizedBox(
                            width: 260,
                            child: Sidebar(
                              workspace: ws,
                              onCollapse: () {},
                              onToggleCards: () => setState(() => open = !open),
                              cardsOpen: open,
                            ),
                          ),
                          const Expanded(child: SizedBox.expand()),
                        ],
                      ),
                      SessionCardsExpandOverlay(
                        open: open,
                        collapsedWidth: 260,
                        atRight: false,
                        workspace: ws,
                        current: ws.current,
                        onClose: () => setState(() => open = false),
                        onSelect: (thread) {
                          selected = thread;
                          ws.select(thread);
                          setState(() => open = false);
                        },
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(sidebarCardsOverlayKey), findsNothing);
      expect(find.byKey(sidebarCardsToggleButtonKey), findsOneWidget);

      // Tap toggle button in sidebar -> expands smoothly into card wall.
      await tester.tap(find.byKey(sidebarCardsToggleButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(sidebarCardsOverlayKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Deploy database'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Build card view'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Write release notes'),
        ),
        findsOneWidget,
      );

      // Tap "Needs input" filter chip -> shows only approval card.
      await tester.tap(
        find.byKey(
          sidebarCardsStatusFilterKey(SessionCardStatusFilter.needsInput),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Deploy database'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Build card view'),
        ),
        findsNothing,
      );

      // Tap "Running" filter chip -> shows only running card.
      await tester.tap(
        find.byKey(
          sidebarCardsStatusFilterKey(SessionCardStatusFilter.running),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Build card view'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Deploy database'),
        ),
        findsNothing,
      );

      // Tap running card -> selects it and collapses overlay.
      await tester.tap(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Build card view'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, same(running));
      expect(find.byKey(sidebarCardsOverlayKey), findsNothing);

      // Re-open, then press Escape -> collapses overlay.
      setHostState(() => open = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(sidebarCardsOverlayKey), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(sidebarCardsOverlayKey), findsNothing);

      expect(approval.shownStatus, ThreadStatus.needsInput);
    },
  );

  testWidgets(
    'Workbench sidebar toggle opens and collapses session cards end-to-end',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final now = DateTime.now();
      final env = _makeWorkspace([
        SessionRecord(
          id: 'first',
          title: 'First workbench thread',
          updatedAt: now.subtract(const Duration(minutes: 4)),
          cwd: '/tmp/alpha',
        ),
        SessionRecord(
          id: 'second',
          title: 'Second workbench thread',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/beta',
        ),
      ]);
      final ws = env.workspace;

      await tester.pumpWidget(BaoCodeApp(workspace: ws));
      await tester.runAsync(ws.load);
      await tester.pump();
      await tester.pump();

      expect(find.byKey(sidebarCardsToggleButtonKey), findsOneWidget);
      expect(find.byKey(sidebarCardsOverlayKey), findsNothing);

      // Expand from sidebar toggle inside Workbench.
      await tester.tap(find.byKey(sidebarCardsToggleButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(sidebarCardsOverlayKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('First workbench thread'),
        ),
        findsOneWidget,
      );

      // Filter by project chip /tmp/alpha (with live animations enabled).
      await tester.tap(find.byKey(sidebarCardsProjectFilterKey('/tmp/alpha')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('First workbench thread'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('Second workbench thread'),
        ),
        findsNothing,
      );

      // Switch status tab and sort mode with animated sliding pill & grid wave.
      await tester.tap(
        find.byKey(sidebarCardsStatusFilterKey(SessionCardStatusFilter.idle)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(sidebarCardsSortButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Selecting the card switches active thread and collapses overlay.
      await tester.tap(
        find.descendant(
          of: find.byKey(sidebarCardsOverlayKey),
          matching: find.text('First workbench thread'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(ws.current?.record?.id, 'first');
      expect(find.byKey(sidebarCardsOverlayKey), findsNothing);
    },
  );
}
