import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/ide/ide_commands.dart' show ideUsesMacKeys;
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_attention.dart';
import 'package:baocode/sidebar/thread_tag_picker.dart';
import 'package:baocode/sidebar/thread_tag_view.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/thread_tag.dart';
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

SessionRecord _kept(String id, int minutesAgo, {String cwd = '/tmp/project'}) =>
    SessionRecord(
      id: id,
      title: 'Chat $id',
      updatedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)),
      cwd: cwd,
    );

Future<Workspace> _pumpApp(
  WidgetTester tester, {
  PreferenceStore? preferences,
  List<SessionRecord>? records,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(ThreadTagPicker.close);

  final catalog = _KeptCatalog(
    records ?? [_kept('a1', 1), _kept('a2', 2), _kept('a3', 3)],
  );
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

Finder _inMenuTags(Finder finder) =>
    find.descendant(of: find.byType(ThreadTagMenuSection), matching: finder);

Finder _semanticButton(Finder scope, String label) => find.descendant(
  of: scope,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is Semantics &&
        widget.properties.button == true &&
        widget.properties.label == label,
  ),
);

Finder _pickerButton(String label) =>
    _semanticButton(find.byType(ThreadTagPicker), label);

Finder _menuTagButton(String label) =>
    _semanticButton(find.byType(ThreadTagMenuSection), label);

Finder _filterTagButton(String label) =>
    _semanticButton(find.byType(ThreadTagFilterPanel), label);

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((t) => t.record?.id == id);

Future<void> _settleMenu(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

LogicalKeyboardKey get _multiSelectKey => ideUsesMacKeys
    ? LogicalKeyboardKey.metaLeft
    : LogicalKeyboardKey.controlLeft;

void main() {
  group('Sidebar thread row tags & hover tooltip', () {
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

    testWidgets(
      'hover preview tooltip keeps tag pills at natural content width instead of stretching',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        workspace.createThreadTag(
          label: 'Ship',
          color: 'terminal.ansiCyan',
          attachTo: [t1],
        );
        workspace.createThreadTag(
          label: 'P0',
          color: 'charts.red',
          attachTo: [t1],
        );
        await tester.pump();

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(_inSidebar(find.text('Chat a1'))));
        await tester.pump(ideHoverDelay + const Duration(milliseconds: 100));

        final hoverBox = find.byType(IdeHoverBox);
        expect(hoverBox, findsOneWidget);
        final hoverRect = tester.getRect(hoverBox);

        final chips = find.descendant(
          of: hoverBox,
          matching: find.byType(ThreadTagChip),
        );
        expect(chips, findsNWidgets(2));

        final shipRect = tester.getRect(chips.at(0));
        final p0Rect = tester.getRect(chips.at(1));

        // Pills shrink tightly to content width rather than filling the tooltip.
        expect(shipRect.width, lessThan(hoverRect.width * 0.5));
        expect(p0Rect.width, lessThan(hoverRect.width * 0.5));
        // Both tags flow side-by-side on the same horizontal row.
        expect(shipRect.right, lessThanOrEqualTo(p0Rect.left));
        expect((shipRect.center.dy - p0Rect.center.dy).abs(), lessThan(2));

        await mouse.moveTo(Offset.zero);
        await tester.pump(const Duration(milliseconds: 200));
      },
    );

    testWidgets(
      'ThreadTagChip stays compact in finite-width Wrap and ellipsizes cleanly when narrow',
      (tester) async {
        const shortTag = ThreadTag(id: 's', label: 'Bug', color: 'charts.red');
        const longTag = ThreadTag(
          id: 'l',
          label: 'ExtremelyLongConversationTagNameThatShouldTruncate',
          color: 'charts.blue',
        );

        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 320,
                    child: Wrap(
                      spacing: 4,
                      children: [
                        ThreadTagChip(tag: shortTag, maxLabelWidth: 160),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 64,
                    child: Wrap(
                      children: [
                        ThreadTagChip(tag: longTag, maxLabelWidth: 160),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final shortRect = tester.getRect(find.byType(ThreadTagChip).at(0));
        final longRect = tester.getRect(find.byType(ThreadTagChip).at(1));
        expect(shortRect.width, lessThan(100));
        expect(longRect.width, lessThanOrEqualTo(64));
      },
    );
  });

  group('Context menu inline tags and ThreadTagPicker popover', () {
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
        expect(find.byType(ThreadTagMenuSection), findsNothing);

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
      'right-click embeds compact natural-width tag pills directly with one-click toggle and close',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final bug = workspace.createThreadTag(
          label: 'Bug',
          color: 'charts.red',
          attachTo: [t1],
        );
        final review = workspace.createThreadTag(
          label: 'Review',
          color: 'charts.blue',
        );
        workspace.createThreadTag(color: 'charts.green');
        await tester.pump();

        // Right-click t2 -> tags appear immediately inline (no secondary submenu).
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ThreadTagMenuSection), findsOneWidget);
        expect(_menuTagButton('Bug'), findsOneWidget);
        expect(_menuTagButton('Review'), findsOneWidget);
        expect(_menuTagButton('Green'), findsOneWidget);
        expect(_menuTagButton('New Tag…'), findsOneWidget);
        expect(_menuTagButton('Edit Tags…'), findsOneWidget);

        // Verify natural-width horizontal wrap layout (not full-width bars).
        final sectionRect = tester.getRect(find.byType(ThreadTagMenuSection));
        final bugRect = tester.getRect(_menuTagButton('Bug'));
        final reviewRect = tester.getRect(_menuTagButton('Review'));
        expect(bugRect.width, lessThan(sectionRect.width * 0.5));
        expect(reviewRect.width, lessThan(sectionRect.width * 0.6));
        expect(bugRect.right, lessThan(reviewRect.left));
        expect((bugRect.center.dy - reviewRect.center.dy).abs(), lessThan(2));

        // Single-click 'Bug' applies immediately and closes the context menu.
        await tester.tap(_menuTagButton('Bug'));
        await _settleMenu(tester);
        expect(workspace.hasThreadTag(t2, bug.id), isTrue);
        expect(find.byType(ThreadTagMenuSection), findsNothing);

        // Right-click t2 again -> 'Bug' shows checked state; clicking again untoggles and closes.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await _settleMenu(tester);
        expect(
          find.descendant(
            of: _menuTagButton('Bug'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _menuTagButton('Review'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsNothing,
        );

        await tester.tap(_menuTagButton('Bug'));
        await _settleMenu(tester);
        expect(workspace.hasThreadTag(t2, bug.id), isFalse);
        expect(workspace.hasThreadTag(t2, review.id), isFalse);
        expect(find.byType(ThreadTagMenuSection), findsNothing);
      },
    );

    testWidgets(
      'right-click inline + and edit buttons open ThreadTagPicker in create and manage modes',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t2 = _thread(workspace, 'a2');
        workspace.createThreadTag(label: 'Bug', color: 'charts.red');
        await tester.pump();

        // Click '+' ('New Tag…') -> closes menu, opens picker with closeOnCreate=true.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await _settleMenu(tester);
        await tester.tap(_menuTagButton('New Tag…'));
        await _settleMenu(tester);
        expect(find.byType(ThreadTagMenuSection), findsNothing);
        expect(find.byType(ThreadTagPicker), findsOneWidget);

        await tester.enterText(_inPicker(find.byType(TextField)), 'Hotfix');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(find.byType(ThreadTagPicker), findsNothing);
        expect(workspace.tagsOf(t2).map((t) => t.label), ['Hotfix']);

        // Click edit icon ('Edit Tags…') -> opens picker in manage mode (stays open).
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(_menuTagButton('Edit Tags…'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ThreadTagPicker), findsOneWidget);

        // Existing chips inside ThreadTagPicker also stay compact, never stretched.
        final pickerRect = tester.getRect(find.byType(ThreadTagPicker));
        final bugPickerChip = _inPicker(find.byType(ThreadTagChip)).first;
        expect(
          tester.getRect(bugPickerChip).width,
          lessThan(pickerRect.width * 0.5),
        );

        await tester.enterText(_inPicker(find.byType(TextField)), 'Release');
        await tester.pump();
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
          containsAll(['Hotfix', 'Release']),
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

        // Open Edit Tags… popover directly from the inline tag header on t1.
        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(_menuTagButton('Edit Tags…'));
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
      'edits convert between dot and text tags, hover delete and tap-outside work',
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

        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(_menuTagButton('Edit Tags…'));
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
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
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
      'multi-select context menu shows partial state and toggles tag across all selected threads',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final tag = workspace.createThreadTag(
          label: 'Ship',
          color: 'charts.green',
          attachTo: [t1],
        );
        await tester.pump();

        await tester.tap(_inSidebar(find.text('Chat a1')));
        await tester.pump();
        await tester.sendKeyDownEvent(_multiSelectKey);
        await tester.tap(_inSidebar(find.text('Chat a2')));
        await tester.sendKeyUpEvent(_multiSelectKey);
        await tester.pump();

        // Only t1 has 'Ship' -> partial indicator shown inline; click applies to both.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: _menuTagButton('Ship'),
            matching: find.byIcon(Icons.remove_rounded),
          ),
          findsOneWidget,
        );
        await tester.tap(_menuTagButton('Ship'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(workspace.hasThreadTag(t1, tag.id), isTrue);
        expect(workspace.hasThreadTag(t2, tag.id), isTrue);

        // Both have 'Ship' -> checked indicator shown; click removes from both.
        await tester.tap(
          _inSidebar(find.text('Chat a2')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: _menuTagButton('Ship'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        await tester.tap(_menuTagButton('Ship'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(workspace.hasThreadTag(t1, tag.id), isFalse);
        expect(workspace.hasThreadTag(t2, tag.id), isFalse);
      },
    );

    testWidgets(
      'many tags and very long labels stay bounded, scrollable, and never overflow',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        for (var i = 1; i <= 14; i++) {
          workspace.createThreadTag(
            label: i == 1 ? 'SuperLongConversationTagLabelXYZ' : 'Tag $i',
            color: ThreadTag.palette[i % ThreadTag.palette.length],
            attachTo: i == 1 ? [t1] : const [],
          );
        }
        await tester.pump();

        await tester.tap(
          _inSidebar(find.text('Chat a1')),
          buttons: kSecondaryButton,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.byType(ThreadTagMenuSection), findsOneWidget);

        final sectionRect = tester.getRect(find.byType(ThreadTagMenuSection));
        final scrollRect = tester.getRect(
          _inMenuTags(find.byType(SingleChildScrollView)),
        );
        expect(
          scrollRect.height,
          lessThanOrEqualTo(ThreadTagMenuSection.maxTagsHeight + 1),
        );

        // Long pill fits strictly inside the section width without overflowing.
        final longPillRect = tester.getRect(
          _menuTagButton('SuperLongConversationTagLabelXYZ'),
        );
        expect(longPillRect.right, lessThanOrEqualTo(sectionRect.right));
        expect(longPillRect.left, greaterThanOrEqualTo(sectionRect.left));

        // Header actions remain pinned above the scrollable tag list.
        final newBtnRect = tester.getRect(_menuTagButton('New Tag…'));
        expect(newBtnRect.bottom, lessThanOrEqualTo(scrollRect.top + 1));
      },
    );

    testWidgets(
      'ThreadTagMenuSection handles narrow constraints with long tags cleanly',
      (tester) async {
        const tags = [
          ThreadTag(
            id: '1',
            label: 'VeryLongTagNameInsideNarrowMenuBox',
            color: 'charts.blue',
          ),
          ThreadTag(id: '2', label: 'P0', color: 'charts.red'),
          ThreadTag(id: '3', color: 'charts.green'),
        ];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 132,
                child: ThreadTagMenuSection(
                  tags: tags,
                  isSelected: (tag) => tag.id == '1' || tag.id == '3',
                  onToggle: (_) {},
                  onCreate: () {},
                  onEdit: () {},
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final sectionRect = tester.getRect(find.byType(ThreadTagMenuSection));
        final p0Rect = tester.getRect(_menuTagButton('P0'));
        expect(p0Rect.width, lessThan(sectionRect.width * 0.6));
      },
    );
  });

  group('Grouping dropdown two-column tag filter', () {
    testWidgets(
      'omits right tag column when workspace has no tags and reveals two-column layout once tags exist',
      (tester) async {
        final workspace = await _pumpApp(tester);

        // No tags yet -> single-column grouping menu without ThreadTagFilterPanel.
        await tester.tap(_inSidebar(find.bySemanticsLabel('By project')));
        await _settleMenu(tester);
        expect(find.text('Folder tree'), findsOneWidget);
        expect(find.text('Recent activity'), findsOneWidget);
        expect(find.byType(ThreadTagFilterPanel), findsNothing);

        // Dismiss menu, create tags, reopen -> two-column layout with natural-width tag pills.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settleMenu(tester);
        workspace.createThreadTag(label: 'Bug', color: 'charts.red');
        workspace.createThreadTag(label: 'Ship', color: 'charts.green');
        workspace.createThreadTag(color: 'charts.blue');
        await tester.pump();

        await tester.tap(_inSidebar(find.bySemanticsLabel('By project')));
        await _settleMenu(tester);
        expect(find.text('Folder tree'), findsOneWidget);
        expect(find.text('Manual'), findsOneWidget);
        expect(find.byType(ThreadTagFilterPanel), findsOneWidget);
        expect(_filterTagButton('All'), findsOneWidget);
        expect(_filterTagButton('Bug'), findsOneWidget);
        expect(_filterTagButton('Ship'), findsOneWidget);
        expect(_filterTagButton('Blue'), findsOneWidget);

        // Right column sits to the right of left column items.
        final leftRect = tester.getRect(find.text('Folder tree'));
        final panelRect = tester.getRect(find.byType(ThreadTagFilterPanel));
        expect(panelRect.left, greaterThan(leftRect.right));

        // Colored tag pill inside right column keeps natural content width (never stretched).
        final bugChip = find.descendant(
          of: _filterTagButton('Bug'),
          matching: find.byType(ThreadTagChip),
        );
        expect(bugChip, findsOneWidget);
        expect(tester.getRect(bugChip).width, lessThan(panelRect.width * 0.55));
      },
    );

    testWidgets(
      'supports All / multi-select / last-uncheck fallback while keeping dropdown open and showing active count',
      (tester) async {
        final workspace = await _pumpApp(tester);
        final t1 = _thread(workspace, 'a1');
        final t2 = _thread(workspace, 'a2');
        final bug = workspace.createThreadTag(
          label: 'Bug',
          color: 'charts.red',
          attachTo: [t1],
        );
        final ship = workspace.createThreadTag(
          label: 'Ship',
          color: 'charts.green',
          attachTo: [t2],
        );
        final empty = workspace.createThreadTag(
          label: 'Unused',
          color: 'charts.purple',
        );
        await tester.pump();

        await tester.tap(_inSidebar(find.bySemanticsLabel('By project')));
        await _settleMenu(tester);

        // Initially "All" is checked and all 3 chats (including untagged a3) are shown.
        expect(
          find.descendant(
            of: _filterTagButton('All'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(_inSidebar(find.text('Chat a1')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a2')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a3')), findsOneWidget);

        // Tap 'Bug' -> popover stays open, filters to a1, trigger displays active count '1'.
        await tester.tap(_filterTagButton('Bug'));
        await tester.pump();
        expect(find.byType(ThreadTagFilterPanel), findsOneWidget);
        expect(workspace.sidebarTagFilter, {bug.id});
        expect(_inSidebar(find.text('1')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a1')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a2')), findsNothing);
        expect(_inSidebar(find.text('Chat a3')), findsNothing);
        expect(
          find.descendant(
            of: _filterTagButton('All'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: _filterTagButton('Bug'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );

        // Tap 'Ship' -> popover STILL stays open, multi-select union shows a1 + a2 (not a3).
        await tester.tap(_filterTagButton('Ship'));
        await tester.pump();
        expect(find.byType(ThreadTagFilterPanel), findsOneWidget);
        expect(workspace.sidebarTagFilter, {bug.id, ship.id});
        expect(_inSidebar(find.text('2')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a1')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a2')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a3')), findsNothing);

        // Untoggle 'Bug', then untoggle 'Ship' -> returns automatically to "All".
        await tester.tap(_filterTagButton('Bug'));
        await tester.pump();
        expect(workspace.sidebarTagFilter, {ship.id});
        expect(_inSidebar(find.text('1')), findsOneWidget);

        await tester.tap(_filterTagButton('Ship'));
        await tester.pump();
        expect(workspace.hasSidebarTagFilter, isFalse);
        expect(_inSidebar(find.text('1')), findsNothing);
        expect(
          find.descendant(
            of: _filterTagButton('All'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(_inSidebar(find.text('Chat a3')), findsOneWidget);

        // Select 'Bug', then tap 'All' -> clears back to "All" while menu remains open.
        await tester.tap(_filterTagButton('Bug'));
        await tester.pump();
        expect(workspace.sidebarTagFilter, {bug.id});
        await tester.tap(_filterTagButton('All'));
        await tester.pump();
        expect(find.byType(ThreadTagFilterPanel), findsOneWidget);
        expect(workspace.hasSidebarTagFilter, isFalse);

        // Filter by tag with 0 matching threads -> shows empty state + 1-click Clear filter.
        await tester.tap(_filterTagButton('Unused'));
        await tester.pump();
        expect(workspace.sidebarTagFilter, {empty.id});
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settleMenu(tester);
        expect(
          _inSidebar(find.text('No conversations match the selected tags')),
          findsOneWidget,
        );
        await tester.tap(_inSidebar(find.text('Clear filter')));
        await tester.pump();
        expect(workspace.hasSidebarTagFilter, isFalse);
        expect(_inSidebar(find.text('Chat a1')), findsOneWidget);
        expect(_inSidebar(find.text('Chat a3')), findsOneWidget);
      },
    );

    testWidgets(
      'composes tag filtering across all 4 grouping modes, pinned threads, priority attention, and deleting active tag',
      (tester) async {
        final workspace = await _pumpApp(
          tester,
          records: [
            _kept('p1', 1, cwd: '/tmp/work/alpha'),
            _kept('p2', 2, cwd: '/tmp/work/alpha'),
            _kept('b1', 3, cwd: '/tmp/work/beta'),
            _kept('b2', 60 * 48, cwd: '/tmp/work/beta'),
          ],
        );
        final p1 = _thread(workspace, 'p1');
        final b1 = _thread(workspace, 'b1');

        workspace.setPinned(p1, true);
        final hot = workspace.createThreadTag(
          label: 'Hot',
          color: 'charts.red',
          attachTo: [p1, b1],
        );
        workspace.toggleSidebarTagFilter(hot.id);
        await tester.pump();

        // 1. Project grouping: pinned p1 + beta/b1 shown; p2 & b2 hidden.
        expect(_inSidebar(find.textContaining('Chat p1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat p2')), findsNothing);
        expect(_inSidebar(find.textContaining('Chat b2')), findsNothing);

        // 2. Folders grouping: keeps filtered threads only.
        workspace.sidebarGrouping = SidebarGrouping.folders.name;
        await tester.pump();
        expect(_inSidebar(find.textContaining('Chat p1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat p2')), findsNothing);

        // 3. Date grouping: keeps filtered threads only.
        workspace.sidebarGrouping = SidebarGrouping.time.name;
        await tester.pump();
        expect(_inSidebar(find.textContaining('Chat p1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat p2')), findsNothing);
        expect(_inSidebar(find.textContaining('Chat b2')), findsNothing);

        // 4. Status grouping: keeps filtered threads only.
        workspace.sidebarGrouping = SidebarGrouping.status.name;
        await tester.pump();
        expect(_inSidebar(find.textContaining('Chat p1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat p2')), findsNothing);

        // 5. Priority attention popover respects active tag filter + project filter + search.
        await tester.tap(find.byKey(sidebarAttentionButtonKey));
        await _settleMenu(tester);
        Finder inAttention(Finder f) => find.descendant(
          of: find.byKey(sidebarAttentionPopoverKey),
          matching: f,
        );
        expect(inAttention(find.text('Chat p1')), findsOneWidget);
        expect(inAttention(find.text('Chat b1')), findsOneWidget);
        expect(inAttention(find.text('Chat p2')), findsNothing);

        // Stack project filter chip ('beta') on top of tag filter.
        await tester.tap(
          inAttention(
            find.byKey(
              const ValueKey('sidebar-attention-project-/tmp/work/beta'),
            ),
          ),
        );
        await tester.pump();
        expect(inAttention(find.text('Chat b1')), findsOneWidget);
        expect(inAttention(find.text('Chat p1')), findsNothing);

        // Stack search query on top of project + tag filter.
        await tester.enterText(
          find.byKey(sidebarAttentionSearchFieldKey),
          'b1',
        );
        await tester.pump();
        expect(inAttention(find.text('Chat b1')), findsOneWidget);
        await tester.tap(find.byKey(sidebarAttentionFilterAllKey));
        await tester.pump();
        await tester.enterText(find.byKey(sidebarAttentionSearchFieldKey), '');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settleMenu(tester);

        // 6. Deleting the active tag automatically resets to "All" and restores every thread.
        workspace.deleteThreadTag(hot.id);
        await tester.pump();
        expect(workspace.hasSidebarTagFilter, isFalse);
        expect(_inSidebar(find.textContaining('Chat p1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat p2')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b1')), findsOneWidget);
        expect(_inSidebar(find.textContaining('Chat b2')), findsOneWidget);
      },
    );

    testWidgets(
      'caps right tag filter column height and scrolls cleanly when more than 8 tags exist',
      (tester) async {
        final workspace = await _pumpApp(tester);
        for (var i = 1; i <= 12; i++) {
          workspace.createThreadTag(
            label: i == 1 ? 'VeryLongFilterTagNameExceedingColumn' : 'Tag $i',
            color: ThreadTag.palette[i % ThreadTag.palette.length],
          );
        }
        await tester.pump();

        await tester.tap(_inSidebar(find.bySemanticsLabel('By project')));
        await _settleMenu(tester);
        expect(tester.takeException(), isNull);

        final panel = find.byType(ThreadTagFilterPanel);
        expect(panel, findsOneWidget);
        final scroll = find.descendant(
          of: panel,
          matching: find.byType(SingleChildScrollView),
        );
        expect(
          tester.getRect(scroll).height,
          lessThanOrEqualTo(ThreadTagFilterPanel.maxListHeight + 1),
        );
      },
    );
  });
}
