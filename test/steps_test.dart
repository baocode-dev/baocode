import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart'
    show TodoNumberedList, TodoProgressRing, todoOpenIcon;
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/edit_detail.dart';
import 'package:baocode/ide/ide_code_diff.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart';
import 'package:baocode/chat/widgets/agent_message_card.dart';
import 'package:baocode/chat/widgets/agent_step.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/shell_highlight.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/chat/widgets/step_header.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/chat/widgets/wheel_latch.dart';
import 'package:baocode/ide/terminal/terminal_colors.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/theme/app_theme.dart';

/// [item] as the history shows it, opened or not; taps toggle it.
Future<void> pumpStep(WidgetTester tester, ChatItem item) async {
  var expanded = defaultExpanded(item);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ChatItemView(
            item: item,
            expanded: expanded,
            onToggle: () => setState(() => expanded = !expanded),
          ),
        ),
      ),
    ),
  );
}

Finder header(String text) => find.text(text, findRichText: true);

void main() {
  group('steps', () {
    testWidgets("a subagent's message: a card under its name, not the "
        "user's bubble, and not to be edited", (tester) async {
      var edits = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: const UserMessageItem(
                text: 'B is **done**.',
                fromAgent: 'Count entries',
              ),
              onEdit: () => edits++,
            ),
          ),
        ),
      );
      expect(find.byType(AgentMessageCard), findsOneWidget);
      expect(find.byType(UserMessageBubble), findsNothing);
      expect(find.byIcon(Icons.south_west_rounded), findsOneWidget);
      expect(find.byType(ChatKernelAvatar), findsOneWidget);
      expect(find.text('Count entries'), findsOneWidget);
      expect(find.text('B is done.'), findsNothing);
      expect(find.textContaining('<agent-message'), findsNothing);
      await tester.tap(find.text('Count entries'));
      await tester.pump();
      expect(find.text('B is done.'), findsOneWidget);
      expect(edits, 0);
    });

    testWidgets('a command: its description, opening to the command and '
        'what it printed', (tester) async {
      await pumpStep(
        tester,
        const TerminalItem(
          command: 'flutter --version',
          description: 'Check the Flutter version',
          output: 'Flutter 3.47.5\n',
        ),
      );
      expect(header('Ran Check the Flutter version'), findsOneWidget);
      expect(find.textContaining('Flutter 3.47.5'), findsNothing);
      // No mark of success or failure.
      expect(find.textContaining('Success'), findsNothing);

      await tester.tap(header('Ran Check the Flutter version'));
      await tester.pump();
      expect(find.text(r'$ flutter --version', findRichText: true), findsOne);
      expect(find.text('Flutter 3.47.5'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);

      await tester.tap(header('Ran Check the Flutter version'));
      await tester.pump();
      expect(find.text('Flutter 3.47.5'), findsNothing);
    });

    testWidgets('a running command stays closed; still coming, it has '
        'nothing to open to', (tester) async {
      await pumpStep(
        tester,
        const TerminalItem(
          command: 'sleep 30',
          output: '',
          status: CommandStatus.running,
        ),
      );
      expect(find.text('Running sleep 30'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);

      // Its command not streamed in yet: no box, even opened.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: TerminalItem(
                command: '',
                output: '',
                status: CommandStatus.running,
              ),
              expanded: true,
            ),
          ),
        ),
      );
      expect(find.text('Running'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    });

    testWidgets('a running command shimmers; opened, its menu can move it '
        'to the background', (tester) async {
      var moved = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: const TerminalItem(
                command: 'sleep 30',
                output: '',
                status: CommandStatus.running,
              ),
              expanded: true,
              onMoveToBackground: () => moved = true,
            ),
          ),
        ),
      );
      expect(find.text('Running sleep 30'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Copy command'), findsOneWidget);
      await tester.tap(find.text('Move to background'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(moved, isTrue);
    });

    testWidgets('a command\'s output shows as a terminal does: in color, '
        'what it wrote over as it ended; copied without escapes', (
      tester,
    ) async {
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: TerminalItem(
                command: 'npm test',
                output:
                    '\x1b[32m✓\x1b[0m passes\n'
                    '\x1b[1;31m✗ fails\x1b[0m\n'
                    ' 10%\r 50%\r100%\n',
              ),
              expanded: true,
            ),
          ),
        ),
      );
      const shown = '✓ passes\n✗ fails\n100%';
      final output = find.text(shown, findRichText: true);
      expect(output, findsOneWidget);
      final spans = <String, TextStyle?>{};
      tester.widget<RichText>(output).text.visitChildren((span) {
        if (span is TextSpan && span.text != null) {
          spans[span.text!] = span.style;
        }
        return true;
      });
      expect(spans['✓']?.color, TerminalColors.ansi[2]);
      expect(spans[' passes\n'], isNull);
      // Bold red, brightened.
      expect(spans['✗ fails\n']?.color, TerminalColors.ansi[9]);
      expect(spans['✗ fails\n']?.fontWeight, FontWeight.bold);
      expect(spans['100%'], isNull);
      // In the step's font, as plain output.
      expect(tester.widget<Text>(find.text(shown)).style, stepMono);
      for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
        expect(text.text.toPlainText(), isNot(matches('[\x1b\r]')));
      }

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Copy output'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(copied, shown);
    });

    testWidgets('plain output shows as it is', (tester) async {
      await pumpStep(
        tester,
        const TerminalItem(command: 'ls', output: 'a.txt\tb.txt\n\n'),
      );
      await tester.tap(header('Ran ls'));
      await tester.pump();
      final text = tester.widget<Text>(find.text('a.txt\tb.txt'));
      expect(text.data, 'a.txt\tb.txt');
      expect(text.style, stepMono);
    });

    const edit = CodeDiffItem(
      fileName: 'main.dart',
      directory: 'lib',
      lines: [
        DiffLine(DiffLineType.removed, 3, 'old line'),
        DiffLine(DiffLineType.added, 3, 'new line'),
      ],
      added: 12,
      removed: 1,
    );

    testWidgets('an edit: a card of its file and counts over the diff, '
        'always open', (tester) async {
      await pumpStep(tester, edit);
      expect(find.byType(StepHeader), findsNothing);
      expect(header('Edited main.dart'), findsNothing);
      expect(find.text('main.dart'), findsOneWidget);
      expect(find.text('+12 -1', findRichText: true), findsOneWidget);
      expect(
        tester.widget<IdeCodeDiff>(find.byType(IdeCodeDiff)).modified,
        'new line',
      );
      expect(
        chatItemPlainText(edit),
        'main.dart +12 -1\n3 - old line\n3 + new line',
      );
    });

    testWidgets('an edit, compact (the default): one line with its counts, '
        'opening to the diff', (tester) async {
      EditDetail.current.value = EditDetail.compact;
      addTearDown(() => EditDetail.current.value = EditDetail.card);
      await pumpStep(tester, edit);
      expect(header('Edited main.dart'), findsOneWidget);
      expect(find.text('+12 -1', findRichText: true), findsOneWidget);
      expect(find.byType(IdeCodeDiff), findsNothing);
      expect(chatItemPlainText(edit), 'Edited main.dart +12 -1');
      await tester.tap(header('Edited main.dart'));
      await tester.pump();
      expect(find.byType(IdeCodeDiff), findsOneWidget);
    });

    testWidgets('an edit leaves out a count of none', (tester) async {
      await pumpStep(
        tester,
        const CodeDiffItem(
          fileName: 'demo.txt',
          directory: '',
          lines: [DiffLine(DiffLineType.added, 1, 'hello')],
          added: 5,
          removed: 0,
        ),
      );
      expect(find.text('+5', findRichText: true), findsOneWidget);
      expect(find.textContaining('-0', findRichText: true), findsNothing);
    });

    testWidgets('failed and denied Write/Edit tool calls show failure state '
        'instead of Wrote/Edited', (tester) async {
      const writeDenied = ToolCallItem(
        kind: ToolKind.edit,
        tool: 'Write',
        target: 'SimulatorConfig.cs',
        path: 'SimulatorConfig.cs',
        status: ToolStatus.denied,
        output: 'permission check failed: user denied permission',
      );
      await pumpStep(tester, writeDenied);
      expect(header('Write denied SimulatorConfig.cs'), findsOneWidget);
      expect(find.byIcon(Icons.block_rounded), findsOneWidget);
      expect(chatItemPlainText(writeDenied), 'Write denied SimulatorConfig.cs');
      await tester.tap(header('Write denied SimulatorConfig.cs'));
      await tester.pump();
      expect(
        find.text('permission check failed: user denied permission'),
        findsOneWidget,
      );

      const editFailed = ToolCallItem(
        kind: ToolKind.edit,
        tool: 'Edit',
        target: 'app.csproj',
        path: 'app.csproj',
        status: ToolStatus.failed,
        output: 'target not found',
      );
      await pumpStep(tester, editFailed);
      expect(header('Edit failed app.csproj'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(chatItemPlainText(editFailed), 'Edit failed app.csproj');

      const writeFailed = ToolCallItem(
        kind: ToolKind.edit,
        tool: 'Write',
        target: 'notes.txt',
        path: 'notes.txt',
        status: ToolStatus.failed,
        output: 'disk full',
      );
      await pumpStep(tester, writeFailed);
      expect(header('Write failed notes.txt'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(chatItemPlainText(writeFailed), 'Write failed notes.txt');

      const editDenied = ToolCallItem(
        kind: ToolKind.edit,
        tool: 'Edit',
        target: 'main.dart',
        path: 'lib/main.dart',
        status: ToolStatus.denied,
        output: 'denied',
      );
      await pumpStep(tester, editDenied);
      expect(header('Edit denied main.dart'), findsOneWidget);
      expect(find.byIcon(Icons.block_rounded), findsOneWidget);
      expect(chatItemPlainText(editDenied), 'Edit denied main.dart');
    });

    testWidgets('a search opens to its matches; a read does not open', (
      tester,
    ) async {
      await pumpStep(
        tester,
        const ToolCallItem(
          kind: ToolKind.grep,
          target: 'SuperListView',
          detail: '2 results',
          results: ['lib/a.dart:3', 'lib/b.dart:9'],
        ),
      );
      expect(header('Grepped SuperListView 2 results'), findsOneWidget);
      await tester.tap(header('Grepped SuperListView 2 results'));
      await tester.pump();
      expect(find.text('lib/a.dart:3\nlib/b.dart:9'), findsOneWidget);

      await pumpStep(
        tester,
        const ToolCallItem(
          kind: ToolKind.read,
          target: 'main.dart',
          path: 'lib/main.dart',
        ),
      );
      final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await hover.addPointer(
        location: tester.getCenter(header('Read main.dart')),
      );
      addTearDown(hover.removePointer);
      await tester.pump();
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    });

    testWidgets(
      'StepHeader reserves chevron slot so hovering never shifts text or trailing widget',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 240,
                child: StepHeader(
                  verb: 'Ran',
                  object:
                      'a very long command description that truncates inside the narrow column',
                  trailing: const Text('tail'),
                  onToggle: () {},
                ),
              ),
            ),
          ),
        );

        final tailBefore = tester.getRect(find.text('tail'));
        final textBefore = tester.getRect(
          find.textContaining('Ran', findRichText: true),
        );

        final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await hover.addPointer(location: Offset.zero);
        addTearDown(hover.removePointer);
        await hover.moveTo(tester.getCenter(find.byType(StepHeader)));
        await tester.pump();

        expect(tester.getRect(find.text('tail')), tailBefore);
        expect(
          tester.getRect(find.textContaining('Ran', findRichText: true)),
          textBefore,
        );
      },
    );

    testWidgets('a thought counts its time while it streams, from 1s', (
      tester,
    ) async {
      await pumpStep(
        tester,
        ThinkingItem(text: '', tokens: 0, startedAt: DateTime.now()),
      );
      expect(find.text('Thinking 1s'), findsOneWidget);
      await pumpStep(
        tester,
        ThinkingItem(
          text: '',
          tokens: 0,
          startedAt: DateTime.now().subtract(const Duration(seconds: 3)),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining(RegExp(r'^Thinking [34]s$')), findsOneWidget);
    });

    testWidgets('a thought under a second is brief; tokens are not shown', (
      tester,
    ) async {
      await pumpStep(
        tester,
        const ThinkingItem(text: 'Quick check.', tokens: 40, seconds: 0),
      );
      expect(header('Thought briefly'), findsOneWidget);
      expect(find.textContaining('tokens', findRichText: true), findsNothing);
    });

    testWidgets('a summarized thought is headed by its bold title alone, and '
        'opens to the rest', (tester) async {
      await pumpStep(
        tester,
        const ThinkingItem(
          text:
              '**Planning the fix**\n\nFirst read the kernel.\n\n'
              '**Checking tests**\n\nThen run them.\n\n',
          tokens: 40,
          seconds: 4,
        ),
      );
      // Headed by its latest part's title; open, its parts' titles are
      // lines of it.
      expect(header('Checking tests'), findsOneWidget);
      expect(find.textContaining('Thought'), findsNothing);
      await tester.tap(header('Checking tests'));
      await tester.pump();
      expect(
        find.text(
          'Planning the fix\n\nFirst read the kernel.\n\n'
          'Checking tests\n\nThen run them.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a summarized thought shows its title while it streams in', (
      tester,
    ) async {
      await pumpStep(tester, const ThinkingItem(text: '**Reading', tokens: 4));
      expect(header('Reading'), findsOneWidget);
      expect(find.textContaining('Thinking'), findsNothing);
    });

    testWidgets('a subagent: a line, how it went after its description once '
        'done, opening on a click or Enter', (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: const AgentItem(
                id: 'toolu_1',
                description: 'Find the kernel files',
                agentType: 'Explore',
                status: CommandStatus.succeeded,
                toolUses: 2,
                tokens: 8200,
                duration: Duration(seconds: 74),
                children: [
                  ToolCallItem(kind: ToolKind.read, target: 'kernel.dart'),
                ],
                result: '## Found\n- them.',
              ),
              onOpen: () => opened++,
            ),
          ),
        ),
      );
      expect(find.text('Find the kernel files'), findsOneWidget);
      expect(
        find.text('· Explore · 1m 14s · 2 tools · 8.2k tokens'),
        findsOneWidget,
      );
      // The rest is in its own conversation.
      expect(find.textContaining('Found'), findsNothing);
      expect(find.textContaining('Read kernel.dart'), findsNothing);

      await tester.tap(find.text('Find the kernel files'));
      expect(opened, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, 2);
    });

    testWidgets('a running subagent shimmers; stopping it does not open it', (
      tester,
    ) async {
      var opened = 0;
      var stopped = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: AgentItem(
                id: 'toolu_1',
                description: 'Compare the games',
                agentType: 'Explore',
                activity: 'Reading game.js',
                startedAt: DateTime.now().subtract(const Duration(seconds: 69)),
              ),
              onOpen: () => opened++,
              onStop: () => stopped++,
            ),
          ),
        ),
      );
      expect(find.byType(ShimmerText), findsOneWidget);
      // What it is doing, before any step of its shows; how it went only
      // once done.
      expect(find.text('· Reading game.js'), findsOneWidget);
      expect(find.textContaining('Explore'), findsNothing);
      await tester.tap(find.byIcon(Icons.stop_rounded));
      expect((stopped, opened), (1, 0));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a subagent\'s card keeps its height whatever it did last', (
      tester,
    ) async {
      Future<double> height(List<ChatItem> children) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: ChatItemView(
                  item: AgentItem(
                    id: 'toolu_1',
                    description: 'Look around',
                    children: children,
                  ),
                ),
              ),
            ),
          ),
        );
        return tester.getSize(find.byType(AgentStep)).height;
      }

      final nothing = await height(const []);
      expect(
        await height(const [AssistantTextItem('Let me look 🙂')]),
        nothing,
      );
      expect(
        await height(const [TerminalItem(command: '看一下 ls', output: '')]),
        nothing,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a subagent\'s last step flips up to the next, each staying '
        'a while', (tester) async {
      Future<void> show(List<String> commands) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: AgentItem(
                id: 'toolu_1',
                description: 'Look around',
                children: [
                  for (final command in commands)
                    TerminalItem(
                      command: command,
                      output: '',
                      status: CommandStatus.succeeded,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      Finder line(String command) => find.text('· Ran $command');

      await show(['ls']);
      expect(line('ls'), findsOneWidget);

      // The next comes up as the last goes: both, for the flip.
      await show(['ls', 'pwd']);
      await tester.pump(const Duration(milliseconds: 100));
      expect(line('ls'), findsOneWidget);
      expect(line('pwd'), findsOneWidget);
      expect(find.byType(Transform), findsWidgets);
      await tester.pump(const Duration(milliseconds: 300));
      expect(line('ls'), findsNothing);

      // Two more while it stays: the last of them only, once it has.
      await show(['ls', 'pwd', 'cd a']);
      await show(['ls', 'pwd', 'cd a', 'cd b']);
      await tester.pump();
      expect(line('pwd'), findsOneWidget);
      expect(line('cd b'), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 400));
      expect(line('cd a'), findsNothing);
      expect(line('cd b'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a message to an agent: SessionStep-style plain-text row with '
        'leading icon, verb, muted kernel icon, peer name, and expandable body', (
      tester,
    ) async {
      await pumpStep(
        tester,
        const ToolCallItem(
          kind: ToolKind.message,
          tool: 'SendMessage',
          input: {'to': 'worker-1', 'message': 'Report back\nwith details'},
          target: 'Report back with details',
          output: 'Report back\nwith details',
        ),
      );
      expect(find.byType(AgentMessageBlock), findsOneWidget);
      expect(find.byIcon(Icons.north_east_rounded), findsOneWidget);
      expect(find.byType(ChatKernelAvatar), findsOneWidget);
      expect(find.text('worker-1'), findsOneWidget);
      expect(find.text('Report back\nwith details'), findsNothing);

      await tester.tap(find.text('worker-1'));
      await tester.pump();
      expect(find.text('Report back\nwith details'), findsOneWidget);
    });

    testWidgets('todos written: their count and the one in progress, opening '
        'to the list, each item marked', (tester) async {
      await pumpStep(
        tester,
        const ToolCallItem(
          kind: ToolKind.todo,
          tool: 'TodoWrite',
          input: {
            'todos': [
              {'content': 'Read it', 'status': 'completed'},
              {'content': 'Fix it', 'status': 'in_progress'},
              {'content': 'Test it', 'status': 'pending'},
            ],
          },
          target: 'Fix it',
          output: '☒ Read it\n◐ Fix it\n☐ Test it',
        ),
      );
      expect(header('Todos 1/3 Fix it'), findsOneWidget);
      await tester.tap(header('Todos 1/3 Fix it'));
      await tester.pump();
      expect(find.text('Read it'), findsOneWidget);
      expect(find.text('Test it'), findsOneWidget);
      expect(find.textContaining('☒'), findsNothing);
      final rings = tester
          .widgetList<TodoProgressRing>(
            find.descendant(
              of: find.byType(TodoNumberedList),
              matching: find.byType(TodoProgressRing),
            ),
          )
          .toList();
      expect(rings, hasLength(2));
      expect((rings[0].done, rings[0].total), (1, 1));
      expect(
        (rings[1].done, rings[1].total, rings[1].hasInProgress),
        (0, 1, true),
      );
      expect(
        [
          for (final svg in tester.widgetList<SvgPicture>(
            find.byType(SvgPicture),
          ))
            (svg.bytesLoader as SvgAssetLoader).assetName,
        ],
        [todoOpenIcon],
      );
    });

    testWidgets('a proposed goal offers to set it, once', (tester) async {
      final set = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatItemView(
              item: const ToolCallItem(
                kind: ToolKind.goal,
                target: 'tests pass and lint is clean',
                output: 'tests pass\nand lint is clean',
              ),
              onSetGoal: set.add,
            ),
          ),
        ),
      );
      expect(header('Proposed a goal tests pass and lint is clean'), findsOne);
      await tester.tap(find.text('Set as goal'));
      await tester.pump();
      expect(set, ['tests pass\nand lint is clean']);
      expect(find.text('Set as goal'), findsNothing);
      expect(find.text('Goal set'), findsOneWidget);
    });

    test('the shell highlighter colors programs, strings and options', () {
      final spans = highlightShell(
        'cd /tmp && grep -rn "metadata" .gitignore | head -5',
      );
      Color? colorOf(String text) =>
          spans.firstWhere((span) => span.text!.trim() == text).style?.color;
      // The terminal's: Dark 2026 sets no `terminal.ansi*`, which the
      // registry has no default for either, and must not draw them clear;
      // at the terminal's minimum contrast on the step's box.
      Color ansi(int index) =>
          terminalContrast(TerminalColors.ansi[index], AppColors.code);
      expect(colorOf('cd'), ansi(3));
      expect(colorOf('grep'), ansi(3));
      expect(colorOf('head'), ansi(3));
      expect(colorOf('"metadata"'), ansi(5));
      expect(colorOf('-rn'), ansi(6));
      expect(ansi(5), isNot(TerminalColors.ansi[5]));
      expect(
        spans.map((span) => span.text).join(),
        'cd /tmp && grep -rn "metadata" .gitignore | head -5',
      );
    });
  });

  testWidgets('a running task\'s stop sits at the end of its row, what it '
      'did last after its description', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: ActivityStrip(
              tasks: [
                KernelTask(
                  id: 't1',
                  description: '比较三份飞机大战代码',
                  kind: KernelTaskKind.agent,
                  status: CommandStatus.running,
                  startedAt: DateTime.now(),
                ),
              ],
              changes: const [],
              onStopTask: (_) {},
              onKeep: () {},
              detailOf: (_) => 'Read game.js',
            ),
          ),
        ),
      ),
    );
    final stop = tester.getRect(find.byIcon(Icons.stop_rounded));
    final strip = tester.getRect(find.byType(ActivityStrip));
    // The strip's margin and border, the row's margin and padding.
    expect(stop.right, strip.right - (10 + 1 + 3 + 10));
    final description = tester.getRect(find.text('比较三份飞机大战代码'));
    final detail = tester.getRect(find.text('· Read game.js'));
    expect(detail.left, greaterThan(description.right));
    expect(
      tester.getRect(find.textContaining('Running')).left,
      greaterThan(detail.right),
    );
    // The ticking clock stopped.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('narrow, the changes\' label gives way to their buttons', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            // Too narrow for the whole label in the test font.
            width: 440,
            child: ActivityStrip(
              tasks: const [],
              changes: const [
                FileChange(path: '/a/clauding.html', added: 119, removed: 0),
              ],
              onUndo: () {},
              onKeep: () {},
            ),
          ),
        ),
      ),
    );
    // No overflow, and the buttons still against the end.
    final keep = tester.getRect(
      find.ancestor(
        of: find.text('Keep all'),
        matching: find.byType(FittedBox),
      ),
    );
    final strip = tester.getRect(find.byType(ActivityStrip));
    expect(keep.right, strip.right - (10 + 1 + 3 + 10));
    expect(
      tester.getRect(find.text('-0')).right,
      lessThan(tester.getRect(find.text('Undo all')).left),
    );
  });

  testWidgets('more than three subagents come under a count, which folds '
      'them', (tester) async {
    Future<void> pump(int count) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: ActivityStrip(
              tasks: [
                for (var i = 0; i < count; i++)
                  KernelTask(
                    id: 'a$i',
                    description: 'agent $i',
                    kind: KernelTaskKind.agent,
                    status: CommandStatus.running,
                    startedAt: DateTime.now(),
                  ),
              ],
              changes: const [],
              onKeep: () {},
            ),
          ),
        ),
      ),
    );
    await pump(3);
    expect(find.text('agent 2'), findsOneWidget);
    expect(find.textContaining('subagents running'), findsNothing);
    await pump(4);
    expect(find.text('4 subagents running'), findsOneWidget);
    expect(find.text('agent 0'), findsOneWidget);
    await tester.tap(find.text('4 subagents running'));
    await tester.pump();
    expect(find.text('agent 0'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('many running tasks scroll within the strip', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 600,
              child: ActivityStrip(
                tasks: [
                  for (var i = 0; i < 10; i++)
                    KernelTask(
                      id: 't$i',
                      description: 'task $i',
                      kind: KernelTaskKind.command,
                      status: CommandStatus.running,
                      startedAt: DateTime.now(),
                    ),
                ],
                changes: const [],
                onKeep: () {},
              ),
            ),
          ),
        ),
      ),
    );
    // Under a line counting them, shown.
    expect(find.text('10 background tasks running'), findsOneWidget);
    // That line and four rows, the strip's padding and its border.
    expect(tester.getSize(find.byType(ActivityStrip)).height, 26 * 5 + 4 + 2);
    expect(find.text('task 0').hitTestable(), findsOneWidget);
    expect(find.text('task 9').hitTestable(), findsNothing);

    await tester.drag(find.text('task 0'), const Offset(0, -400));
    await tester.pump();
    expect(find.text('task 9').hitTestable(), findsOneWidget);
    // Folded under it, clicked.
    await tester.tap(find.text('10 background tasks running'));
    await tester.pump();
    expect(find.text('task 0'), findsNothing);
    // The ticking clock stopped.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('live output stays where it was once it stops following its '
      'end', (tester) async {
    Future<void> pump({required bool followEnd, int lines = 40}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topCenter,
              child: StepBody(
                followEnd: followEnd,
                child: Column(
                  children: [
                    for (var i = 0; i < lines; i++)
                      SizedBox(height: 20, child: Text('line $i')),
                  ],
                ),
              ),
            ),
          ),
        );
    ScrollPosition position() =>
        tester.state<ScrollableState>(find.byType(Scrollable)).position;

    await pump(followEnd: true);
    expect(find.text('line 39').hitTestable(), findsOneWidget);
    // The command ended: still its end, not its start.
    await pump(followEnd: false);
    expect(find.text('line 39').hitTestable(), findsOneWidget);
    expect(find.text('line 0').hitTestable(), findsNothing);
    expect(position().pixels, position().maxScrollExtent);

    // Following its end, it printed more as it ended: its new end.
    await pump(followEnd: true);
    await pump(followEnd: false, lines: 45);
    await tester.pump();
    expect(find.text('line 44').hitTestable(), findsOneWidget);
    expect(position().pixels, position().maxScrollExtent);

    // Scrolled up a little while it ran: what was in view stays put.
    await pump(followEnd: true, lines: 45);
    position().jumpTo(100);
    await tester.pump();
    final shown = find.text('line 39').hitTestable();
    expect(shown, findsOneWidget);
    final top = tester.getTopLeft(shown).dy;
    await pump(followEnd: false, lines: 50);
    await tester.pump();
    expect(tester.getTopLeft(find.text('line 39')).dy, top);
  });

  group('wheel latch', () {
    late ScrollController outer;
    late ScrollController inner;

    Future<void> pumpNested(
      WidgetTester tester, {
      bool innerReversed = false,
    }) async {
      outer = ScrollController();
      inner = ScrollController();
      addTearDown(outer.dispose);
      addTearDown(inner.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ListView(
            controller: outer,
            children: [
              const SizedBox(height: 100),
              SizedBox(
                height: 200,
                child: SingleChildScrollView(
                  controller: inner,
                  reverse: innerReversed,
                  child: const WheelLatch(child: SizedBox(height: 400)),
                ),
              ),
              const SizedBox(height: 2000),
            ],
          ),
        ),
      );
    }

    var clock = Duration.zero;
    Future<void> wheel(
      WidgetTester tester,
      Offset at,
      double dy, {
      double dx = 0,
      Duration elapsed = const Duration(milliseconds: 50),
    }) async {
      clock += elapsed;
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(at, timeStamp: clock));
      await tester.sendEventToBinding(
        pointer.scroll(Offset(dx, dy), timeStamp: clock),
      );
      await tester.pump();
    }

    void pause() => clock += const Duration(seconds: 1);

    testWidgets('a gesture over the inner view stays there past its end', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      const over = Offset(400, 200);
      for (var i = 0; i < 6; i++) {
        await wheel(tester, over, 60);
      }
      expect(inner.offset, 200);
      expect(outer.offset, 0);

      // A new gesture, the inner view at its end: the outer view scrolls.
      pause();
      await wheel(tester, over, 60);
      expect(outer.offset, greaterThan(0));
    });

    testWidgets('a gesture begun outside keeps to the outer view over the '
        'inner one', (tester) async {
      await pumpNested(tester);
      pause();
      await wheel(tester, const Offset(400, 50), 20);
      expect(outer.offset, 20);
      // The inner view now under the pointer, in the same gesture.
      await wheel(tester, const Offset(400, 200), 30);
      expect(inner.offset, 0);
      expect(outer.offset, 50);
    });

    for (final elapsed in [Duration.zero, const Duration(milliseconds: 10)]) {
      for (final dy in [3.0, -3.0]) {
        testWidgets('a zero-delta start leaves the inner gesture undecided '
            '($elapsed, $dy)', (tester) async {
          await pumpNested(tester);
          inner.jumpTo(20);
          await tester.pump();
          pause();
          const over = Offset(400, 200);
          await wheel(tester, over, 0);
          await wheel(tester, over, dy, elapsed: elapsed);
          expect(inner.offset, 20 + dy);
          expect(outer.offset, 0);
        });
      }
    }

    testWidgets('a zero-delta event outside does not claim an inner start', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      await wheel(tester, const Offset(400, 50), 0);
      await wheel(tester, const Offset(400, 200), 30);
      expect(inner.offset, 30);
      expect(outer.offset, 0);
    });

    testWidgets('zero-delta events do not transfer an outer gesture inward', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      await wheel(tester, const Offset(400, 50), 20);
      const over = Offset(400, 200);
      await wheel(tester, over, 0);
      await wheel(tester, over, 30, elapsed: Duration.zero);
      expect(inner.offset, 0);
      expect(outer.offset, 50);
    });

    testWidgets('a zero-delta event at the inner end does not release it', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      const over = Offset(400, 200);
      await wheel(tester, over, 200);
      await wheel(tester, over, 0);
      await wheel(tester, over, 30);
      expect(inner.offset, 200);
      expect(outer.offset, 0);
    });

    testWidgets('zero-delta events do not extend an old gesture', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      await wheel(tester, const Offset(400, 50), 20);
      const over = Offset(400, 200);
      await wheel(tester, over, 0, elapsed: const Duration(milliseconds: 250));
      await wheel(tester, over, 30, elapsed: const Duration(milliseconds: 100));
      expect(inner.offset, 30);
      expect(outer.offset, 20);
    });

    testWidgets('horizontal wheel events still mark an outer gesture', (
      tester,
    ) async {
      await pumpNested(tester);
      pause();
      await wheel(tester, const Offset(400, 50), 0, dx: 20);
      await wheel(tester, const Offset(400, 200), 30);
      expect(inner.offset, 0);
      expect(outer.offset, 30);
    });

    testWidgets('a reversed inner view (live output) scrolls the way the '
        'wheel goes', (tester) async {
      await pumpNested(tester, innerReversed: true);
      pause();
      const over = Offset(400, 200);
      // Wheel up: toward the start, which in a reversed view is further on.
      await wheel(tester, over, -60);
      expect(inner.offset, 60);
      expect(outer.offset, 0);
      // Wheel down, back to the end it opened at.
      await wheel(tester, over, 60);
      expect(inner.offset, 0);

      // Already at that end: a new gesture down scrolls the outer view.
      pause();
      await wheel(tester, over, 60);
      expect(inner.offset, 0);
      expect(outer.offset, 60);
    });
  });
}
