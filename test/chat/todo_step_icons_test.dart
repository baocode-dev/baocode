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
    'latest todo renders as unified numbered TodoStepCard and toggles cleanly',
    (tester) async {
      final todos = [
        {
          'content': 'Inspect PR 1440 and translator code',
          'status': 'completed',
        },
        {
          'content': 'Implement fix in translator and proxy',
          'status': 'completed',
        },
        {'content': 'Run related tests and format', 'status': 'in_progress'},
        {'content': 'Push PR and explain rationale', 'status': 'pending'},
      ];

      var expanded = true;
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
                target: 'Run related tests and format',
                input: {'todos': todos},
                output: 'Todos updated',
                expanded: expanded,
                latestTodo: true,
                onToggle: () => setState(() => expanded = !expanded),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TodoStepCard), findsOneWidget);
      expect(find.byType(TodoProgressRing), findsOneWidget);
      expect(find.text('2/4'), findsOneWidget);
      expect(find.text('01'), findsOneWidget);
      expect(find.text('02'), findsOneWidget);
      expect(find.text('03'), findsOneWidget);
      expect(find.text('04'), findsOneWidget);
      expect(find.text('Inspect PR 1440 and translator code'), findsOneWidget);
      expect(find.text('Push PR and explain rationale'), findsOneWidget);

      // Tap card header to collapse.
      await tester.tap(find.text('2/4'));
      await tester.pumpAndSettle();
      expect(find.text('01'), findsNothing);
      expect(find.text('Push PR and explain rationale'), findsNothing);
      expect(find.text('Run related tests and format'), findsOneWidget);

      // Tap again to expand back.
      await tester.tap(find.text('2/4'));
      await tester.pumpAndSettle();
      expect(find.text('04'), findsOneWidget);
    },
  );

  testWidgets(
    'TodoStepCard hugs content up to maxWidth 560, stays stable when toggled, '
    'and shrinks inside narrow columns',
    (tester) async {
      Finder cardContainer() => find
          .descendant(
            of: find.byType(TodoStepCard),
            matching: find.byType(Container),
          )
          .first;

      Widget wrap(Widget child, {double width = 1040}) => MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [child],
              ),
            ),
          ),
        ),
      );

      // 1. Short items hug content (between minWidth and maxWidth) and keep
      // the exact same width when collapsed.
      var expanded = true;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => wrap(
            TodoStepCard(
              todos: const [
                (content: '删除重复的 Issue #1499', status: 'completed'),
                (content: '标记 #1500 并准备收录分支', status: 'completed'),
                (content: '提交 PR 合并并回复 #1500', status: 'completed'),
              ],
              expanded: expanded,
              onToggle: () => setState(() => expanded = !expanded),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final expandedWidth = tester.getSize(cardContainer()).width;
      expect(expandedWidth, greaterThanOrEqualTo(TodoStepCard.minWidth));
      expect(expandedWidth, lessThan(TodoStepCard.maxWidth));

      await tester.tap(find.text('3/3'));
      await tester.pumpAndSettle();
      expect(tester.getSize(cardContainer()).width, expandedWidth);

      // 2. Very long items cap cleanly at TodoStepCard.maxWidth (560).
      await tester.pumpWidget(
        wrap(
          TodoStepCard(
            todos: const [
              (
                content: '这是一条非常非常长的待办条目，用来验证卡片宽度会被稳稳限制在五百六十像素上限以内而不会把整个宽屏撑爆',
                status: 'in_progress',
              ),
            ],
            expanded: true,
            onToggle: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(cardContainer()).width, TodoStepCard.maxWidth);

      // 3. Narrow column (< maxWidth) shrinks card to fit available width.
      await tester.pumpWidget(
        wrap(
          TodoStepCard(
            todos: const [
              (
                content: '这是一条非常非常长的待办条目，用来验证卡片宽度在窄列里能自然收窄不溢出',
                status: 'in_progress',
              ),
            ],
            expanded: true,
            onToggle: () {},
          ),
          width: 360,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(cardContainer()).width, 360);
    },
  );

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
                latestTodo: false,
                historicalTodo: true,
                onToggle: () => setState(() => expanded = !expanded),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TodoStepCard), findsNothing);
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
      expect(find.text('01'), findsOneWidget);
      expect(find.text('02'), findsOneWidget);
      expect(find.text('03'), findsOneWidget);
      expect(find.text('修复行内代码'), findsOneWidget);
    },
  );

  testWidgets('standalone non-latest todo keeps StepHeader with progress ring '
      'and expands to numbered list without header height shift', (
    tester,
  ) async {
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
          latestTodo: false,
          onToggle: () {},
        ),
      ),
    );

    await tester.pumpWidget(buildRow(expanded: false));
    await tester.pumpAndSettle();

    expect(find.byType(TodoStepCard), findsNothing);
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
    expect(find.text('01'), findsOneWidget);
    expect(find.text('02'), findsOneWidget);
    expect(find.text('03'), findsOneWidget);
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
            latestTodo: true,
          ),
        ),
      ),
    );

    expect(find.byType(TodoStepCard), findsNothing);
    expect(find.byType(TodoProgressRing), findsNothing);
    expect(find.byIcon(Icons.checklist_rounded), findsOneWidget);
  });

  test('StepFolds keeps only the latest todo per turn visible and hides '
      'earlier snapshots in the same turn', () {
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
    expect(folds.isLatestTodo(2), isFalse);
    expect(folds.isLatestTodo(4), isTrue);
    expect(folds.isLatestTodo(6), isFalse);
    expect(folds.isLatestTodo(9), isTrue);

    expect(folds.isSupersededTodo(2), isTrue);
    expect(folds.isSupersededTodo(4), isFalse);
    expect(folds.isSupersededTodo(6), isTrue);
    expect(folds.isSupersededTodo(9), isFalse);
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
          {'content': 'Run tests', 'status': 'in_progress'},
        ],
      },
    );
    final decoded = ChatCodec.decode(ChatCodec.encode(item)) as ToolCallItem;
    expect(todoItems(decoded.tool, decoded.input, decoded.output), const [
      (content: 'Fix bug', status: 'completed'),
      (content: 'Run tests', status: 'in_progress'),
    ]);
  });
}
