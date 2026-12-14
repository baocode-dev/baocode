import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/widgets/step_header.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('todoInitial handles multilingual scripts and grapheme clusters', () {
    expect(todoInitial('修复行内代码背景'), '修');
    expect(todoInitial('  run related tests'), 'R');
    expect(todoInitial('テストを実行'), 'テ');
    expect(todoInitial('ßeta'), 'ß');
    expect(todoInitial('👨‍👩‍👧‍👦 family'), '👨‍👩‍👧‍👦');
    expect(todoInitial('   '), '·');
  });

  testWidgets(
    'historical todo renders as ultra-light TodoMilestoneRow without prefix '
    'and expands to numbered snapshot on tap',
    (tester) async {
      final todos = [
        {'content': '修复行内代码', 'status': 'completed'},
        {'content': 'run related tests', 'status': 'in_progress'},
        {'content': '收尾检查', 'status': 'pending'},
      ];

      var expanded = false;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => MaterialApp(
            theme: buildAppTheme(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('zh'),
            home: Scaffold(
              body: ToolCallRow(
                kind: ToolKind.todo,
                tool: 'TodoWrite',
                target: 'run related tests',
                input: {'todos': todos},
                output: 'Todos updated',
                expanded: expanded,
                historicalTodo: true,
                onToggle: () => setState(() => expanded = !expanded),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TodoMilestoneRow), findsOneWidget);
      expect(find.textContaining('待办', findRichText: true), findsNothing);
      expect(find.text('run related tests'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('run related tests')).style?.fontSize,
        StepHeader.fontSize,
      );
      expect(find.byType(TodoProgressRing), findsNothing);
      expect(find.text('01'), findsNothing);

      await tester.tap(find.text('run related tests'));
      await tester.pumpAndSettle();

      expect(find.byType(TodoNumberedList), findsOneWidget);
      // A mark and a line each: no numbers.
      expect(find.text('01'), findsNothing);
      expect(find.text('修复行内代码'), findsOneWidget);
    },
  );

  testWidgets('a todo step keeps StepHeader with progress ring '
      'and expands to its list without header height shift', (tester) async {
    final todos = [
      {'content': '修复行内代码', 'status': 'completed'},
      {'content': 'run related tests', 'status': 'in_progress'},
      {'content': '收尾检查', 'status': 'pending'},
    ];

    Widget buildRow({required bool expanded}) => MaterialApp(
      theme: buildAppTheme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: ToolCallRow(
          kind: ToolKind.todo,
          tool: 'TodoWrite',
          target: 'run related tests',
          input: {'todos': todos},
          output: 'Todos updated',
          expanded: expanded,
          onToggle: () {},
        ),
      ),
    );

    await tester.pumpWidget(buildRow(expanded: false));
    await tester.pumpAndSettle();

    expect(find.byType(StepHeader), findsOneWidget);
    expect(find.byType(TodoProgressRing), findsOneWidget);
    expect(find.textContaining('待办 1/3', findRichText: true), findsOneWidget);
    expect(find.text('01'), findsNothing);

    final collapsedHeaderHeight = tester
        .getSize(find.byType(StepHeader))
        .height;

    await tester.pumpWidget(buildRow(expanded: true));
    await tester.pumpAndSettle();

    expect(find.byType(TodoNumberedList), findsOneWidget);
    expect(find.text('01'), findsNothing);
    expect(find.text('修复行内代码'), findsOneWidget);
    expect(
      tester.getSize(find.byType(StepHeader)).height,
      collapsedHeaderHeight,
    );
  });

  testWidgets('non-list todo call keeps checklist icon without progress ring', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: ToolCallRow(
            kind: ToolKind.todo,
            tool: 'TaskCreate',
            target: 'Ship release',
          ),
        ),
      ),
    );

    expect(find.byType(TodoProgressRing), findsNothing);
    expect(find.byIcon(Icons.checklist_rounded), findsOneWidget);
  });

  test('StepFolds shows the latest todo per turn as a step and the '
      'earlier snapshots in the same turn as light milestones', () {
    ToolCallItem makeTodo(int done) => ToolCallItem(
      kind: ToolKind.todo,
      tool: 'TodoWrite',
      target: 'Step ${done + 1}',
      input: {
        'todos': [
          {
            'content': 'Step 1',
            'status': done >= 1 ? 'completed' : 'in_progress',
          },
          {'content': 'Step 2', 'status': done >= 2 ? 'completed' : 'pending'},
        ],
      },
    );

    const read = ToolCallItem(kind: ToolKind.read, target: 'a.dart');
    const grep = ToolCallItem(kind: ToolKind.grep, target: 'foo');

    final items = <ChatItem>[
      UserMessageItem(text: 'Turn 1'),
      read,
      makeTodo(0), // index 2: superseded in turn 1
      grep,
      makeTodo(1), // index 4: latest in turn 1
      UserMessageItem(text: 'Turn 2'),
      makeTodo(0), // index 6: superseded in turn 2
      read,
      grep,
      makeTodo(2), // index 9: latest in turn 2
    ];

    final folds = StepFolds.of(items.length, (i) => items[i], live: true);
    expect(folds.isSupersededTodo(2), isTrue);
    expect(folds.isSupersededTodo(4), isFalse);
    expect(folds.isSupersededTodo(6), isTrue);
    expect(folds.isSupersededTodo(9), isFalse);
    expect(folds.isLiveTodo(4), isFalse);
    expect(folds.isLiveTodo(6), isFalse);
    expect(folds.isLiveTodo(9), isTrue);
    expect(
      StepFolds.of(items.length, (i) => items[i], live: false).isLiveTodo(9),
      isFalse,
    );
    expect(folds.rowAt(2, items[2], (_) => false).item, isTrue);
    expect(folds.rowAt(4, items[4], (_) => false).item, isTrue);
    expect(folds.rowAt(6, items[6], (_) => false).item, isTrue);
    expect(folds.rowAt(9, items[9], (_) => false).item, isTrue);

    expect(folds.stepsAt(2), isNull);
    expect(folds.stepsAt(4), isNull);
    expect(folds.stepsAt(6), isNull);
    expect(folds.stepsAt(9), isNull);
    expect(folds.stepsAt(7), isNotNull);
    expect(folds.stepsAt(8), isNotNull);
  });

  test('ChatCodec round-trips TodoWrite items', () {
    const item = ToolCallItem(
      kind: ToolKind.todo,
      tool: 'TodoWrite',
      target: 'Run tests',
      input: {
        'todos': [
          {'content': 'Fix bug', 'status': 'completed'},
          {'content': 'Skip bench', 'status': 'skipped'},
          {'content': 'Run tests', 'status': 'in_progress'},
          {'content': 'Lint', 'status': 'failed'},
        ],
      },
    );
    final decoded = ChatCodec.decode(ChatCodec.encode(item)) as ToolCallItem;
    expect(todoItems(decoded.tool, decoded.input, decoded.output), const [
      (content: 'Fix bug', status: 'completed'),
      (content: 'Skip bench', status: 'skipped'),
      (content: 'Run tests', status: 'in_progress'),
      (content: 'Lint', status: 'failed'),
    ]);
  });

  test('todoStep counts skipped as resolved and names failed when target is '
      'empty', () {
    final allSettled = todoStep('TodoWrite', const {
      'todos': [
        {'content': 'A', 'status': 'completed'},
        {'content': 'B', 'status': 'skipped'},
      ],
    }, '')!;
    expect(allSettled.verb, 'Todos 2/2');
    expect(allSettled.object, 'All done');

    final failedStep = todoStep('TodoWrite', const {
      'todos': [
        {'content': 'A', 'status': 'completed'},
        {'content': 'B', 'status': 'failed'},
      ],
    }, '')!;
    expect(failedStep.verb, 'Todos 1/2');
    expect(failedStep.object, 'B');
  });

  testWidgets('in-stream todo ring spins while live and unfinished, and stops '
      'when done or no longer live', (tester) async {
    Widget row({
      required bool live,
      required List<Map<String, String>> todos,
    }) => MaterialApp(
      theme: buildAppTheme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ToolCallRow(
          kind: ToolKind.todo,
          tool: 'TodoWrite',
          target: 'Run tests',
          input: {'todos': todos},
          liveTodo: live,
        ),
      ),
    );

    final turning = find.descendant(
      of: find.byType(TodoProgressRing),
      matching: find.byType(Transform),
    );
    double angle() =>
        tester.widget<Transform>(turning.first).transform.storage[1];

    await tester.pumpWidget(
      row(
        live: true,
        todos: const [
          {'content': 'Fix bug', 'status': 'completed'},
          {'content': 'Run tests', 'status': 'in_progress'},
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final before = angle();
    await tester.pump(const Duration(milliseconds: 300));
    expect(angle(), isNot(before));

    // Turn ends: stops spinning.
    await tester.pumpWidget(
      row(
        live: false,
        todos: const [
          {'content': 'Fix bug', 'status': 'completed'},
          {'content': 'Run tests', 'status': 'in_progress'},
        ],
      ),
    );
    await tester.pump();
    expect(turning, findsNothing);

    // Still live, but all resolved: stops spinning.
    await tester.pumpWidget(
      row(
        live: true,
        todos: const [
          {'content': 'Fix bug', 'status': 'completed'},
          {'content': 'Run tests', 'status': 'skipped'},
        ],
      ),
    );
    await tester.pump();
    expect(turning, findsNothing);
  });
}
