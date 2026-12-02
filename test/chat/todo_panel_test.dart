import 'package:baocode/chat/panels/todo_panel.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart' show TodoProgressRing;
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TodoBoard _board(TodoBoardPhase phase, [List<String>? statuses]) => TodoBoard([
  for (final (i, status)
      in (statuses ?? ['completed', 'in_progress', 'pending']).indexed)
    (content: 'Step ${i + 1}', status: status),
], phase);

Widget _host(TodoBoard? board) => MaterialApp(
  theme: buildAppTheme(),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('zh'),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: TodoDock(board: board),
    ),
  ),
);

/// Lets the dock's room finish opening or closing: its size starts moving the
/// frame after the one that changed it.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('at work: its progress and the item in progress, opening to '
      'the list without numbers', (tester) async {
    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await _settle(tester);

    expect(find.text('1/3'), findsOneWidget);
    expect(find.byType(TodoProgressRing), findsOneWidget);
    expect(find.text('Step 2'), findsOneWidget);
    expect(find.text('Step 1'), findsNothing);
    // No dismissing a plan at work.
    expect(find.byIcon(Icons.close), findsNothing);

    await tester.tap(find.text('1/3'));
    await _settle(tester);
    expect(find.text('Step 1'), findsOneWidget);
    expect(find.text('Step 3'), findsOneWidget);
    expect(find.text('01'), findsNothing);

    await tester.tap(find.text('1/3'));
    await _settle(tester);
    expect(find.text('Step 1'), findsNothing);
  });

  testWidgets('the ring turns at work, and is still when the turn is over', (
    tester,
  ) async {
    final turning = find.descendant(
      of: find.byType(TodoDock),
      matching: find.byType(Transform),
    );
    double angle() =>
        tester.widget<Transform>(turning.first).transform.storage[1];

    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await tester.pump(const Duration(milliseconds: 100));
    final before = angle();
    await tester.pump(const Duration(milliseconds: 300));
    expect(angle(), isNot(before));

    await tester.pumpWidget(_host(_board(TodoBoardPhase.unfinished)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(turning, findsNothing);
  });

  testWidgets('a turn that ended with items open shows unfinished, still, '
      'till dismissed', (tester) async {
    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await tester.pump();
    await tester.pumpWidget(_host(_board(TodoBoardPhase.unfinished)));
    // Nothing keeps moving: settling does not hang on a pulse.
    await tester.pumpAndSettle();

    expect(find.text('1/3'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭').first);
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsNothing);

    // The agent goes on with it: back.
    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await _settle(tester);
    expect(find.text('1/3'), findsOneWidget);
  });

  testWidgets('one that finishes while watched stays a moment, then goes', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await tester.pump();
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.done, ['completed', 'completed', 'completed']),
      ),
    );
    await _settle(tester);
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('全部完成'), findsOneWidget);

    await tester.pump(TodoDock.doneFor);
    await tester.pumpAndSettle();
    expect(find.text('全部完成'), findsNothing);
  });

  testWidgets('one already finished when the conversation opens is not '
      'shown', (tester) async {
    await tester.pumpWidget(
      _host(_board(TodoBoardPhase.done, ['completed', 'completed'])),
    );
    await tester.pumpAndSettle();
    expect(find.text('全部完成'), findsNothing);
    expect(find.text('2/2'), findsNothing);
  });

  testWidgets('no plan, no dock; the plan going takes it away', (tester) async {
    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsNothing);

    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await _settle(tester);
    expect(find.text('1/3'), findsOneWidget);

    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsNothing);
  });

  testWidgets('a long plan reads the same: its ring and its count', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.unfinished, [
          for (var i = 0; i < 30; i++) i < 10 ? 'completed' : 'pending',
        ]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('10/30'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
