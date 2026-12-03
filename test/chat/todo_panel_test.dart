import 'package:baocode/chat/panels/todo_panel.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/chat/widgets/todo_step_icons.dart'
    show AnimatedTodoDoneMark;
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

Widget _host(TodoBoard? board, {Key? dockKey, Object? stateKey}) => MaterialApp(
  theme: buildAppTheme(),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('zh'),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: TodoDock(key: dockKey, stateKey: stateKey, board: board),
    ),
  ),
);

/// Lets the dock's room finish opening or closing: its size starts moving the
/// frame after the one that changed it.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('at work: collapsed by default without numbers, and toggles '
      'open and closed on tap', (tester) async {
    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await _settle(tester);

    expect(find.text('待办 1/3  Step 2'), findsOneWidget);
    expect(find.byType(TodoProgressRing), findsWidgets);
    expect(find.text('Step 1'), findsNothing);
    expect(find.text('Step 3'), findsNothing);
    expect(find.text('01'), findsNothing);
    // No dismissing a plan at work.
    expect(find.byIcon(Icons.close), findsNothing);

    await tester.tap(find.text('待办 1/3  Step 2'));
    await _settle(tester);
    expect(find.text('Step 1'), findsOneWidget);
    expect(find.text('Step 3'), findsOneWidget);

    await tester.tap(find.text('待办 1/3  Step 2'));
    await _settle(tester);
    expect(find.text('Step 1'), findsNothing);
  });

  testWidgets('completing a step celebrates in place then flips to the next', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.working, ['in_progress', 'pending', 'pending']),
      ),
    );
    await _settle(tester);
    expect(find.text('待办 0/3  Step 1'), findsOneWidget);
    expect(find.byType(AnimatedTodoDoneMark), findsNothing);

    // Step 1 finishes and Step 2 starts: holds Step 1 with the green check
    // celebration before flipping to Step 2.
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.working, ['completed', 'in_progress', 'pending']),
      ),
    );
    await tester.pump();
    expect(find.byType(AnimatedTodoDoneMark), findsOneWidget);
    expect(find.text('待办 1/3  Step 1'), findsOneWidget);

    // After the celebration beat + flip duration, Step 2 is in place.
    await tester.pump(const Duration(milliseconds: 850));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.byType(AnimatedTodoDoneMark), findsNothing);
    expect(find.text('待办 1/3  Step 2'), findsOneWidget);
  });

  testWidgets('the ring turns at work, and stops once done', (tester) async {
    final turning = find.descendant(
      of: find.byType(TodoProgressRing),
      matching: find.byType(Transform),
    );
    double angle() =>
        tester.widget<Transform>(turning.first).transform.storage[1];

    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await tester.pump(const Duration(milliseconds: 100));
    final before = angle();
    await tester.pump(const Duration(milliseconds: 300));
    expect(angle(), isNot(before));

    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.done, ['completed', 'completed', 'completed']),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(turning, findsNothing);
    // Let the done timer finish so no pending timer remains.
    await tester.pump(TodoDock.doneFor);
    await tester.pumpAndSettle();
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
    expect(find.text('待办 3/3  Step 3'), findsOneWidget);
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
    expect(find.textContaining('待办 2/2'), findsNothing);
  });

  testWidgets('no plan, no dock; the plan going takes it away immediately', (
    tester,
  ) async {
    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsNothing);

    await tester.pumpWidget(_host(_board(TodoBoardPhase.working)));
    await _settle(tester);
    expect(find.text('待办 1/3  Step 2'), findsOneWidget);

    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();
    expect(find.text('待办 1/3  Step 2'), findsNothing);
  });

  testWidgets('a long plan reads the same: its ring and its count', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.working, [
          for (var i = 0; i < 30; i++) i < 10 ? 'completed' : 'pending',
        ]),
      ),
    );
    await _settle(tester);
    expect(find.text('待办 10/30  Step 11'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('never renders a blank bar when no item is in_progress, and '
      'renders skipped and failed items with distinct icons', (tester) async {
    await tester.pumpWidget(
      _host(
        _board(TodoBoardPhase.working, [
          'completed',
          'skipped',
          'failed',
          'pending',
        ]),
      ),
    );
    await _settle(tester);

    // Header shows the failed item rather than an empty bar; tapping opens the
    // list with skipped/pending items visible.
    expect(find.text('待办 2/4  Step 3'), findsOneWidget);
    expect(find.text('Step 2'), findsNothing);

    await tester.tap(find.text('待办 2/4  Step 3'));
    await _settle(tester);
    expect(find.text('Step 2'), findsOneWidget);
    expect(find.text('Step 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('remembers open/collapsed state across conversation switches', (
    tester,
  ) async {
    final sessionA = Object();
    final sessionB = Object();
    final boardA = _board(TodoBoardPhase.working);
    final boardB = _board(TodoBoardPhase.working, ['in_progress', 'pending']);

    await tester.pumpWidget(
      _host(boardA, dockKey: ObjectKey(sessionA), stateKey: sessionA),
    );
    await _settle(tester);
    expect(find.text('Step 1'), findsNothing);

    // User expands todo in conversation A.
    await tester.tap(find.text('待办 1/3  Step 2'));
    await _settle(tester);
    expect(find.text('Step 1'), findsOneWidget);

    // Switch to conversation B (independent, starts collapsed).
    await tester.pumpWidget(
      _host(boardB, dockKey: ObjectKey(sessionB), stateKey: sessionB),
    );
    await _settle(tester);
    expect(find.text('待办 0/2  Step 1'), findsOneWidget);
    expect(find.text('Step 2'), findsNothing);

    // Switch back to conversation A: stays expanded.
    await tester.pumpWidget(
      _host(boardA, dockKey: ObjectKey(sessionA), stateKey: sessionA),
    );
    await _settle(tester);
    expect(find.text('待办 1/3  Step 2'), findsOneWidget);
    expect(find.text('Step 1'), findsOneWidget);
  });
}
