import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/ide/ide_chat_title.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/aside_card.dart';
import 'package:baocode/workspace/pane_tabs.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/thread_status_mark.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _BgKernel implements AgentKernel, RunsBackgroundTasks {
  _BgKernel(this.descriptor, {required this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast(sync: true);
  int _seq = 0;

  void emit(KernelEvent Function(int seq) build) => _events.add(build(++_seq));

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  Future<void> get stopped => Future.value();

  @override
  void prepare() {}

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
  void release({bool force = false}) {}

  @override
  void dispose() => _events.close();
}

class _StaticCatalog implements SessionCatalog {
  const _StaticCatalog(this.records);
  final List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final cwd in {for (final r in records) r.cwd})
      ProjectRecord(
        path: cwd,
        sessions: [
          for (final r in records)
            if (r.cwd == cwd) r,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}

void main() {
  testWidgets(
    'ThreadStatusMark, PaneTabs, IdeChatTitle, IdeThreadIcon, and AsideCard '
    'follow thread.indicator consistently for background commands',
    (tester) async {
      final kernels = <String, _BgKernel>{};
      final records = [
        SessionRecord(
          id: 'dev',
          title: 'Dev server',
          cwd: '/tmp/app',
          updatedAt: DateTime.now(),
        ),
        SessionRecord(
          id: 'other',
          title: 'Other',
          cwd: '/tmp/app',
          updatedAt: DateTime.now(),
        ),
      ];
      late final KernelDescriptor desc;
      desc = KernelDescriptor(
        id: 'fake',
        label: 'Fake',
        icon: Icons.bolt,
        description: '',
        catalog: _StaticCatalog(records),
        create: (ctx) {
          final id = ctx.resume?.id ?? 'new';
          final k = _BgKernel(desc, sessionId: id);
          kernels[id] = k;
          return k;
        },
      );
      final ws = Workspace(
        kernels: [desc],
        preferences: MemoryPreferenceStore(),
      );
      addTearDown(ws.dispose);
      await tester.runAsync(ws.load);

      final dev = ws.threads.firstWhere((t) => t.record?.id == 'dev')..session;
      final other = ws.threads.firstWhere((t) => t.record?.id == 'other');
      ws.select(other);
      final kernel = kernels['dev']!;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: ws,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 400,
                    child: PaneTabs(
                      tabs: [dev, other],
                      shown: other,
                      onSelect: ws.select,
                      onClose: (_) {},
                      onMenu: (_, _) {},
                    ),
                  ),
                  SizedBox(
                    width: 400,
                    child: IdeChatTitle(
                      tabs: [dev, other],
                      current: other,
                      onNew: () {},
                      onOpen: (_) {},
                      onClose: (_) {},
                      onPin: (_) {},
                      onMove: (_, _) {},
                      onRename: (_, _) {},
                      onFork: (_) {},
                      onArchive: (_) {},
                      onDelete: (_) {},
                      onHistory: () {},
                    ),
                  ),
                  ThreadStatusBuilder(
                    dev,
                    (context, indicator) =>
                        ThreadStatusMark.indicator(indicator),
                  ),
                  AsideCard(workspace: ws, aside: dev, onOpen: () {}),
                ],
              ),
            ),
          ),
        ),
      );

      final command = KernelTask(
        id: 'cmd',
        description: 'npm run dev',
        kind: KernelTaskKind.command,
        status: CommandStatus.running,
        startedAt: DateTime(2026),
      );
      final agent = KernelTask(
        id: 'sub',
        description: 'Explore',
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: DateTime(2026),
      );

      // 1. Background command + unread reply: no spinner anywhere; unread dot
      // shows in PaneTabs, IdeChatTab, and standalone ThreadStatusMark.
      kernel
        ..emit((seq) => TurnStarted(seq, 't1'))
        ..emit((seq) => TasksReported(seq, [command]))
        ..emit((seq) => TurnEnded(seq, 't1'));
      await tester.pump();
      expect(dev.indicator, ThreadIndicator.unread);
      expect(find.byType(PixelLoader), findsNothing);
      expect(find.byIcon(Codicons.terminal), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is ThreadStatusMark && w.status == ThreadStatus.unread,
        ),
        findsNWidgets(3),
      );

      // 2. Mark unread seen while background command continues: static terminal
      // icon appears in PaneTabs, IdeChatTab, and ThreadStatusMark; no spinner.
      ws.markAllUnreadSeen();
      await tester.pump();
      expect(dev.indicator, ThreadIndicator.command);
      expect(find.byType(PixelLoader), findsNothing);
      expect(find.byIcon(Codicons.terminal), findsNWidgets(3));

      // 3. Background subagent starts alongside command: spinner returns across
      // PaneTabs, IdeChatTab, ThreadStatusMark, and AsideCard.
      kernel.emit((seq) => TasksReported(seq, [command, agent]));
      await tester.pump();
      expect(dev.indicator, ThreadIndicator.running);
      expect(find.byIcon(Codicons.terminal), findsNothing);
      expect(find.byType(PixelLoader), findsWidgets);

      // 4. All background tasks stop: idle everywhere (no spinner, no terminal).
      kernel.emit((seq) => TasksReported(seq, []));
      await tester.pump();
      expect(dev.indicator, ThreadIndicator.idle);
      expect(find.byType(PixelLoader), findsNothing);
      expect(find.byIcon(Codicons.terminal), findsNothing);
    },
  );
}
