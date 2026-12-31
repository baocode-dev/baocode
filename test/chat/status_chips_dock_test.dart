import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/panels/status_chips_dock.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  KernelTask agentTask(String id, String desc, {bool background = false}) =>
      KernelTask(
        id: id,
        toolUseId: id,
        description: desc,
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: DateTime.now().subtract(const Duration(seconds: 12)),
        background: background,
      );

  Future<void> pumpDock(
    WidgetTester tester, {
    TodoBoard? todoBoard,
    List<KernelTask> tasks = const [],
    ValueChanged<KernelTask>? onOpenTask,
    ValueChanged<KernelTask>? onStopTask,
    String? Function(KernelTask)? detailOf,
  }) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 1000,
              child: StatusChipsDock(
                todoBoard: todoBoard,
                tasks: tasks,
                onOpenTask: onOpenTask,
                onStopTask: onStopTask,
                detailOf: detailOf,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'renders todo chip and multiple running subagents side by side on one row',
    (tester) async {
      KernelTask? opened;
      const board = TodoBoard([
        (content: 'Read files', status: 'completed'),
        (content: 'Refactor fold logic', status: 'in_progress'),
        (content: 'Run tests', status: 'pending'),
      ], TodoBoardPhase.working);
      final tasks = [
        agentTask('a1', 'Explore repo'),
        agentTask('a2', 'Check tests', background: true),
      ];

      await pumpDock(
        tester,
        todoBoard: board,
        tasks: tasks,
        onOpenTask: (t) => opened = t,
        detailOf: (t) => t.id == 'a1' ? 'Reading step_folds.dart' : null,
      );

      expect(find.text('Refactor fold logic'), findsOneWidget);
      expect(find.text('1/3'), findsOneWidget);
      expect(find.text('Explore repo'), findsOneWidget);
      expect(find.text('Check tests'), findsOneWidget);

      // Chips share the same horizontal row.
      final todoTop = tester.getTopLeft(find.text('Refactor fold logic')).dy;
      final a1Top = tester.getTopLeft(find.text('Explore repo')).dy;
      final a2Top = tester.getTopLeft(find.text('Check tests')).dy;
      expect((todoTop - a1Top).abs(), lessThan(4));
      expect((a1Top - a2Top).abs(), lessThan(4));

      // Clicking a subagent chip opens its conversation.
      await tester.tap(find.text('Explore repo'));
      await tester.pump();
      expect(opened?.id, 'a1');

      // Clicking the todo chip opens the floating todo drawer.
      await tester.tap(find.text('Refactor fold logic'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Read files'), findsOneWidget);
      expect(find.text('Run tests'), findsOneWidget);
    },
  );

  testWidgets(
    'folds more than 3 running subagents into one summary chip with an expandable drawer',
    (tester) async {
      final tasks = [
        agentTask('a1', 'Worker 1'),
        agentTask('a2', 'Worker 2'),
        agentTask('a3', 'Worker 3'),
        agentTask('a4', 'Worker 4'),
      ];
      await pumpDock(tester, tasks: tasks);

      expect(find.text('4 subagents running'), findsOneWidget);
      expect(find.text('Worker 1'), findsNothing);

      await tester.tap(find.text('4 subagents running'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Worker 1'), findsOneWidget);
      expect(find.text('Worker 4'), findsOneWidget);
    },
  );
}
