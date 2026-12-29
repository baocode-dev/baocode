import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/ide/ide_commands.dart' show ideUsesMacKeys;
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/thread_tag_picker.dart';
import 'package:baocode/sidebar/thread_tag_view.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _KeptCatalog implements SessionCatalog {
  _KeptCatalog(this.records);

  final List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final path in {for (final r in records) r.cwd})
      ProjectRecord(
        path: path,
        sessions: [
          for (final r in records)
            if (r.cwd == path) r,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}

SessionRecord _kept(String id, int minutesAgo) => SessionRecord(
  id: id,
  title: 'Chat $id',
  updatedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)),
  cwd: '/tmp/project',
);

Future<Workspace> _pumpApp(
  WidgetTester tester, {
  PreferenceStore? preferences,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(ThreadTagPicker.close);

  final catalog = _KeptCatalog([
    _kept('a1', 1),
    _kept('a2', 2),
    _kept('a3', 3),
  ]);
  late final KernelDescriptor claude;
  claude = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    catalog: catalog,
    create: (context) =>
        ClaudeCodeKernel(claude, context, start: MockClaudeCodeTransport.start),
  );
  final workspace = Workspace(kernels: [claude], preferences: preferences);
  await tester.pumpWidget(BaoCodeApp(workspace: workspace));
  await tester.runAsync(workspace.load);
  await tester.pump();
  return workspace;
}

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

Finder _inPicker(Finder finder) =>
    find.descendant(of: find.byType(ThreadTagPicker), matching: finder);

Finder _pickerButton(String label) => _inPicker(
  find.byWidgetPredicate(
    (widget) =>
        widget is Semantics &&
        widget.properties.button == true &&
        widget.properties.label == label,
  ),
);

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((t) => t.record?.id == id);

LogicalKeyboardKey get _multiSelectKey => ideUsesMacKeys
    ? LogicalKeyboardKey.metaLeft
    : LogicalKeyboardKey.controlLeft;

void main() {
  group('Sidebar thread row tags', () {
    testWidgets('untagged rows render zero tag widgets and keep exact height', (
      tester,
    ) async {
      await _pumpApp(tester);
      expect(_inSidebar(find.byType(ThreadTagStrip)), findsNothing);
      expect(_inSidebar(find.byType(ThreadTagChip)), findsNothing);

      final rowBox = tester.getRect(
        find.ancestor(
          of: _inSidebar(find.text('Chat a1')),
          matching: find.byType(IdeListRow),
        ),
      );
      expect(rowBox.height, IdeListColors.rowHeight);
    });

    testWidgets(
      'renders color-only dot and text+background badge after loading slot and before title',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');

        // Start a turn on t1 so StatusIndicator actively shows the loading spinner.
        workspace.select(t1);
        t1.session.send(const ComposerMessage(text: 'working'));
        await tester.pump();

        workspace.createThreadTag(color: 'charts.red', attachTo: [t1]);
        workspace.createThreadTag(
          label: 'Review',
          color: 'charts.blue',
          attachTo: [t2],
        );
        await tester.pump();

        // Verify t1: loading StatusIndicator -> color-only dot -> title.
        final row1 = find.ancestor(
          of: _inSidebar(find.text('Chat a1')),
          matching: find.byType(IdeListRow),
        );
        final statusRect1 = tester.getRect(
          find.descendant(of: row1, matching: find.byType(StatusIndicator)),
        );
        expect(
          find.descendant(of: row1, matching: find.byType(PixelLoader)),
          findsOneWidget,
        );
        final chip1 = find.descendant(
          of: row1,
          matching: find.byType(ThreadTagChip),
        );
        expect(chip1, findsOneWidget);
        expect(
          find.descendant(of: chip1, matching: find.byType(Text)),
          findsNothing,
        );
        final tagRect1 = tester.getRect(chip1);
        final titleRect1 = tester.getRect(_inSidebar(find.text('Chat a1')));

        expect(tagRect1.width, ThreadTagChip.dotSize);
        expect(tagRect1.height, ThreadTagChip.dotSize);
        expect(tagRect1.left, greaterThanOrEqualTo(statusRect1.right));
        expect(tagRect1.right, lessThanOrEqualTo(titleRect1.left));
        expect(tester.getRect(row1).height, IdeListColors.rowHeight);

        // Verify t2: StatusIndicator slot -> text+background pill -> title.
        final row2 = find.ancestor(
          of: _inSidebar(find.text('Chat a2')),
          matching: find.byType(IdeListRow),
        );
        final statusRect2 = tester.getRect(
          find.descendant(of: row2, matching: find.byType(StatusIndicator)),
        );
        final chip2 = find.descendant(
          of: row2,
          matching: find.byType(ThreadTagChip),
        );
        expect(chip2, findsOneWidget);
        expect(
          find.descendant(of: chip2, matching: find.text('Review')),
          findsOneWidget,
        );
        final tagRect2 = tester.getRect(chip2);
        final titleRect2 = tester.getRect(_inSidebar(find.text('Chat a2')));

        expect(tagRect2.left, greaterThanOrEqualTo(statusRect2.right));
        expect(tagRect2.right, lessThanOrEqualTo(titleRect2.left));
        expect(tester.getRect(row2).height, IdeListColors.rowHeight);

        t1.session.stop();
        await tester.pump(const Duration(milliseconds: 500));
      },
    );

    testWidgets('collapses extra tags beyond 3 into a compact +N counter', (
      tester,
    ) async {
      final workspace = await _pumpApp(tester);
      final t1 = _thread(workspace, 'a1');
      workspace.createThreadTag(color: 'charts.red', attachTo: [t1]);
      workspace.createThreadTag(color: 'charts.orange', attachTo: [t1]);
      workspace.createThreadTag(color: 'charts.green', attachTo: [t1]);
      workspace.createThreadTag(color: 'charts.blue', attachTo: [t1]);
      await tester.pump();

      final row1 = find.ancestor(
        of: _inSidebar(find.text('Chat a1')),
        matching: find.byType(IdeListRow),
      );
      expect(
        find.descendant(of: row1, matching: find.byType(ThreadTagChip)),
        findsNWidgets(3),
      );
      expect(
        find.descendant(of: row1, matching: find.text('+1')),
        findsOneWidget,
      );
    });
  });

  group('Context menu and ThreadTagPicker popover', () {
    testWidgets(
      'right-click shows Add Tag when empty, creates color-only dot tag via popover',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');

        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Add Tag…'), findsOneWidget);

        await tester.tap(find.text('Add Tag…'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ThreadTagPicker), findsOneWidget);

        // Pick Green color dot, leave text empty, press Enter -> creates & closes.
        await tester.tap(_pickerButton('Green'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(find.byType(ThreadTagPicker), findsNothing);
        expect(workspace.threadTags, hasLength(1));
        expect(workspace.threadTags.single.isColorOnly, isTrue);
        expect(workspace.threadTags.single.color, 'charts.green');
        expect(workspace.tagsOf(t1), workspace.threadTags);
      },
    );

    testWidgets(
      'right-click Tags submenu lists existing tags with one-click toggle and opens New/Edit popover',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final bug = workspace.createThreadTag(
          label: 'Bug',
          color: 'charts.red',
          attachTo: [t1],
        );
        workspace.createThreadTag(color: 'charts.blue');
        await tester.pump();

        // Right-click t2 -> open Tags submenu -> click Bug to apply immediately.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Tags'), findsOneWidget);

        await tester.tap(find.text('Tags'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('New Tag…'), findsOneWidget);
        expect(find.text('Edit Tags…'), findsOneWidget);
        expect(find.text('Blue'), findsOneWidget);

        // Tap 'Bug' inside the submenu (last match, since t1 also shows a Bug chip).
        await tester.tap(find.text('Bug').last);
        await tester.pump(const Duration(milliseconds: 200));
        expect(workspace.hasThreadTag(t2, bug.id), isTrue);

        // Open Edit Tags… from submenu and create a labeled tag in-place.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Tags'));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Edit Tags…'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ThreadTagPicker), findsOneWidget);

        // Type 'Release', choose Purple, press Enter -> stays open in manage mode.
        await tester.enterText(_inPicker(find.byType(TextField)), 'Release');
        await tester.pump();
        // Footer shows live preview of the text+background tag.
        expect(
          _inPicker(
            find.descendant(
              of: find.byType(ThreadTagChip),
              matching: find.text('Release'),
            ),
          ),
          findsOneWidget,
        );

        await tester.tap(_pickerButton('Purple'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(find.byType(ThreadTagPicker), findsOneWidget);
        expect(
          workspace.tagsOf(t2).map((t) => t.label),
          containsAll(['Bug', 'Release']),
        );

        // Escape closes the popover.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byType(ThreadTagPicker), findsNothing);
      },
    );

    testWidgets(
      'editing and deleting existing tags in ThreadTagPicker updates all tagged threads live',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final tag = workspace.createThreadTag(
          label: 'Urgent',
          color: 'charts.red',
          attachTo: [t1, t2],
        );
        await tester.pump();

        // Open Edit Tags… popover on t1.
        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Tags'));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Edit Tags…'));
        await tester.pump(const Duration(milliseconds: 200));

        // Click the Edit button on the 'Urgent' tag row.
        await tester.tap(_pickerButton('Edit'));
        await tester.pump();
        expect(_inPicker(find.text('Edit Tag')), findsOneWidget);
        expect(_inPicker(find.text('Save')), findsOneWidget);

        // Escape cancels edit mode without closing the popover.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byType(ThreadTagPicker), findsOneWidget);
        expect(_inPicker(find.text('Edit Tag')), findsNothing);

        // Edit again: rename to 'Blocked' and change color to Orange.
        await tester.tap(_pickerButton('Edit'));
        await tester.pump();
        await tester.enterText(_inPicker(find.byType(TextField)), 'Blocked');
        await tester.tap(_pickerButton('Orange'));
        await tester.pump();
        await tester.tap(_pickerButton('Save'));
        await tester.pump();

        expect(workspace.threadTags.single.id, tag.id);
        expect(workspace.threadTags.single.label, 'Blocked');
        expect(workspace.threadTags.single.color, 'charts.orange');
        expect(workspace.tagsOf(t1).single.label, 'Blocked');
        expect(workspace.tagsOf(t2).single.label, 'Blocked');
        expect(_inSidebar(find.text('Blocked')), findsNWidgets(2));

        // Clear removes tags from t1 only.
        await tester.tap(_inPicker(find.text('Clear')));
        await tester.pump();
        expect(workspace.tagsOf(t1), isEmpty);
        expect(workspace.tagsOf(t2), hasLength(1));

        // Right-click tag row inside popover -> Delete removes it everywhere.
        await tester.tap(
          _inPicker(find.text('Blocked')),
          buttons: kSecondaryButton,
        );
        await tester.pump();
        await tester.tap(_inPicker(find.text('Delete')));
        await tester.pump();

        expect(workspace.threadTags, isEmpty);
        expect(workspace.tagsOf(t2), isEmpty);
        expect(_inSidebar(find.text('Blocked')), findsNothing);
      },
    );

    testWidgets(
      'hover opens Tags submenu, edits convert between dot and text tags, hover delete and tap-outside work',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final dot = workspace.createThreadTag(
          color: 'terminal.ansiCyan',
          attachTo: [t1],
        );
        final textTag = workspace.createThreadTag(
          label: 'Docs',
          color: 'charts.yellow',
          attachTo: [t1],
        );
        await tester.pump();

        // Hover over 'Tags' in right-click menu opens submenu without clicking.
        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(find.text('Tags')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Edit Tags…'), findsOneWidget);

        await tester.tap(find.text('Edit Tags…'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ThreadTagPicker), findsOneWidget);

        // Edit 'Docs' and clear its label -> converts into a pure color dot tag.
        await tester.tap(_pickerButton('Edit').last);
        await tester.pump();
        await tester.enterText(_inPicker(find.byType(TextField)), '');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          workspace.threadTags
              .firstWhere((t) => t.id == textTag.id)
              .isColorOnly,
          isTrue,
        );

        // Hover the first tag row to reveal the inline Delete icon button and delete it.
        final firstRow = _inPicker(find.byType(ThreadTagChip)).first;
        await mouse.moveTo(tester.getCenter(firstRow));
        await tester.pump();
        await tester.tap(_pickerButton('Delete'));
        await tester.pump();
        expect(workspace.threadTags.any((t) => t.id == dot.id), isFalse);

        // Tap outside the popover closes it cleanly.
        await tester.tapAt(const Offset(1350, 850));
        await tester.pump();
        expect(find.byType(ThreadTagPicker), findsNothing);
      },
    );

    testWidgets(
      'multi-select context menu toggles an existing tag on all selected threads',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final tag = workspace.createThreadTag(
          label: 'Ship',
          color: 'charts.green',
        );
        await tester.pump();

        await tester.tap(_inSidebar(find.text('Chat a1')));
        await tester.pump();
        await tester.sendKeyDownEvent(_multiSelectKey);
        await tester.tap(_inSidebar(find.text('Chat a2')));
        await tester.sendKeyUpEvent(_multiSelectKey);
        await tester.pump();

        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Tags'));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('Ship'));
        await tester.pump(const Duration(milliseconds: 200));

        expect(workspace.hasThreadTag(t1, tag.id), isTrue);
        expect(workspace.hasThreadTag(t2, tag.id), isTrue);
      },
    );
  });
}
