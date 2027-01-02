// The chat window's keys as keybindings (see keybindings/chat_keybindings.dart):
// its agents and panes, from anywhere in the window.

import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/keybindings/chat_keybindings.dart';
import 'package:bao_editor/monaco/flutter/keybinding_entry.dart';
import 'package:baocode/keybindings/keybinding_service.dart';
import 'package:baocode/main.dart';
import 'package:baocode/search/search_palette.dart';
import 'package:baocode/workspace/chat_grid.dart';
import 'package:baocode/workspace/window_header/header_menu_bar.dart';
import 'package:baocode/workspace/workspace.dart';

const _window = MethodChannel('baocode/window');

Future<Workspace> pumpApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // What the window is told (the Windows header's controls) goes nowhere.
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _window,
    (call) async => null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _window,
      null,
    ),
  );
  final workspace = Workspace.mock();
  await tester.pumpWidget(BaoCodeApp(workspace: workspace));
  await tester.pump();
  return workspace;
}

/// Presses [key] with the modifiers given.
Future<void> press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
  bool alt = false,
  bool shift = false,
  bool meta = false,
  bool pump = true,
}) async {
  final modifiers = [
    if (control) LogicalKeyboardKey.controlLeft,
    if (alt) LogicalKeyboardKey.altLeft,
    if (shift) LogicalKeyboardKey.shiftLeft,
    if (meta) LogicalKeyboardKey.metaLeft,
  ];
  for (final modifier in modifiers) {
    await tester.sendKeyDownEvent(modifier);
  }
  await tester.sendKeyEvent(key);
  for (final modifier in modifiers.reversed) {
    await tester.sendKeyUpEvent(modifier);
  }
  if (pump) {
    await tester.pump();
    await tester.pump();
  }
}

/// The agents as the sidebar lists them (Pending on top, then Pinned, then by
/// project with the most recent first).
List<AgentThread> sidebarOrder(Workspace workspace) {
  final threads = [
    for (final thread in workspace.threads)
      if (!thread.archived) thread,
  ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  int pendingRank(AgentThread thread) => switch (thread.indicator) {
    ThreadIndicator.needsInput => 0,
    ThreadIndicator.unread => 1,
    ThreadIndicator.pending => 2,
    _ => 3,
  };
  DateTime pendingAt(AgentThread thread) => switch (thread.indicator) {
    ThreadIndicator.needsInput => thread.needsInputSince ?? thread.updatedAt,
    ThreadIndicator.unread => thread.lastCompletedAt ?? thread.updatedAt,
    ThreadIndicator.pending => thread.pendingSince ?? thread.updatedAt,
    _ => thread.updatedAt,
  };
  final pending =
      [
        for (final thread in threads)
          if (pendingRank(thread) < 3) thread,
      ]..sort((a, b) {
        final byRank = pendingRank(a).compareTo(pendingRank(b));
        if (byRank != 0) return byRank;
        return pendingAt(b).compareTo(pendingAt(a));
      });
  final pendingSet = pending.toSet();
  return [
    ...pending,
    ...threads.where((thread) => thread.pinned && !pendingSet.contains(thread)),
    for (final project in workspace.projects)
      ...threads.where(
        (thread) =>
            !thread.pinned &&
            !pendingSet.contains(thread) &&
            thread.project == project,
      ),
  ];
}

/// Whether the focus is in the input of the agent [thread].
bool inputFocused(WidgetTester tester, AgentThread thread) {
  final screen = find.byWidgetPredicate(
    (widget) =>
        widget is ChatScreen && identical(widget.session, thread.session),
  );
  final editor = find.descendant(
    of: screen,
    matching: find.byType(MarkdownEditor),
  );
  if (editor.evaluate().isEmpty) return false;
  return tester.widget<MarkdownEditor>(editor.first).focusNode!.hasFocus;
}

void main() {
  setUp(() => KeybindingService.instance = KeybindingService());
  tearDown(() => KeybindingService.instance = KeybindingService());

  testWidgets('Ctrl+N starts an agent, its input focused', (tester) async {
    final workspace = await pumpApp(tester);
    final before = workspace.current;
    await press(tester, LogicalKeyboardKey.keyN, control: true);
    final agent = workspace.current!;
    expect(agent, isNot(same(before)));
    expect(agent.session.itemCount, 0);
    expect(inputFocused(tester, agent), isTrue);
  });

  testWidgets('⌘N on macOS', (tester) async {
    final workspace = await pumpApp(tester);
    final before = workspace.current;
    await press(tester, LogicalKeyboardKey.keyN, meta: true);
    expect(workspace.current, isNot(same(before)));
    expect(workspace.current!.session.itemCount, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Ctrl+Tab and Ctrl+Shift+Tab go through the agents as the '
      'sidebar lists them; Alt+2 opens the second', (tester) async {
    final workspace = await pumpApp(tester);
    final order = sidebarOrder(workspace);
    final at = order.indexOf(workspace.current!);
    expect(at, isNonNegative);

    await press(tester, LogicalKeyboardKey.tab, control: true);
    final next = order[(at + 1) % order.length];
    expect(workspace.current, same(next));
    expect(inputFocused(tester, next), isTrue);

    await press(tester, LogicalKeyboardKey.tab, control: true, shift: true);
    expect(workspace.current, same(order[at]));

    await press(tester, LogicalKeyboardKey.digit2, alt: true);
    expect(workspace.current, same(order[1]));
    await press(tester, LogicalKeyboardKey.pageDown, control: true);
    expect(workspace.current, same(order[2]));
  });

  testWidgets('on macOS, ⌃1 opens the first agent and ⇧⌘[ the one before', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final order = sidebarOrder(workspace);
    await press(tester, LogicalKeyboardKey.digit2, control: true);
    expect(workspace.current, same(order[1]));
    await press(
      tester,
      LogicalKeyboardKey.bracketLeft,
      shift: true,
      meta: true,
    );
    expect(workspace.current, same(order[0]));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Ctrl+1 and Ctrl+2 focus the panes, Ctrl+W closes the one '
      'focused', (tester) async {
    final workspace = await pumpApp(tester);
    final first = workspace.selected;
    final other = sidebarOrder(workspace)
        .firstWhere((thread) => !identical(thread, first));
    workspace.openBeside(other, first, PaneSide.right);
    await tester.pump();
    await tester.pump();
    expect(workspace.grid.panes, [first, other]);

    await press(tester, LogicalKeyboardKey.digit1, control: true);
    expect(workspace.current, same(first));
    expect(inputFocused(tester, first), isTrue);
    await press(tester, LogicalKeyboardKey.digit2, control: true);
    expect(workspace.current, same(other));
    expect(inputFocused(tester, other), isTrue);

    await press(tester, LogicalKeyboardKey.keyW, control: true);
    expect(workspace.grid.panes, [first]);
    expect(workspace.current, same(first));
    // The last pane stays.
    await press(tester, LogicalKeyboardKey.keyW, control: true);
    expect(workspace.grid.panes, [first]);
  });

  testWidgets('Ctrl+Shift+F searches the agents in the palette; Ctrl+L '
      'goes back to the chat', (tester) async {
    final workspace = await pumpApp(tester);
    await press(tester, LogicalKeyboardKey.keyF, control: true, shift: true);
    await tester.pumpAndSettle();
    final palette = find.byType(SearchPalette);
    expect(palette, findsOneWidget);
    final input = tester.widget<TextField>(
      find.descendant(of: palette, matching: find.byType(TextField)),
    );
    expect(input.focusNode!.hasFocus, isTrue);
    expect(
      find.descendant(of: palette, matching: find.text('Recent Agents')),
      findsOneWidget,
    );
    // The agents alone: no actions.
    expect(
      find.descendant(
        of: palette,
        matching: find.textContaining('New Chat', findRichText: true),
      ),
      findsNothing,
    );

    await press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(palette, findsNothing);
    await press(tester, LogicalKeyboardKey.keyL, control: true);
    expect(inputFocused(tester, workspace.selected), isTrue);
  });

  testWidgets('a file picked in the palette (Ctrl+P) opens in the agent\'s '
      'side panel, not the IDE', (tester) async {
    final workspace = await pumpApp(tester);
    await press(tester, LogicalKeyboardKey.keyP, control: true);
    await tester.pumpAndSettle();
    final palette = find.byType(SearchPalette);
    const path = '/tmp/baocode-palette/lib/main.dart';
    tester.widget<SearchPalette>(palette).onOpenFile(path);
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(workspace.layout, WorkspaceLayout.chat);
    final view = tester.widget<AgentSidePanelView>(
      find.byType(AgentSidePanelView),
    );
    expect(view.session, same(workspace.current!.session));
    final tabs = view.panel.tabsOf(view.session);
    expect(tabs.section, SidePanelSection.files);
    expect(tabs.active?.path, path);
    expect(view.panel.listShown, isTrue);

    // Manually hiding the file list is respected by Ctrl+P.
    view.panel.toggleList();
    await tester.pumpAndSettle();
    expect(view.panel.listShown, isFalse);
    await press(tester, LogicalKeyboardKey.keyP, control: true);
    await tester.pumpAndSettle();
    tester
        .widget<SearchPalette>(palette)
        .onOpenFile('/tmp/baocode-palette/lib/other.dart');
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(view.panel.listShown, isFalse);
  });

  testWidgets('Ctrl+K Ctrl+T picks the color theme over the chat, as the '
      'palette\'s Color Theme does', (tester) async {
    await pumpApp(tester);
    final picker = find.byType(IdeQuickInput);
    await press(tester, LogicalKeyboardKey.keyK, control: true);
    await press(tester, LogicalKeyboardKey.keyT, control: true);
    await tester.pumpAndSettle();
    expect(picker, findsOneWidget);
    expect(
      tester.widget<IdeQuickInput>(picker).pick?.placeholder,
      startsWith('Select Color Theme'),
    );
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(picker, findsNothing);

    await press(tester, LogicalKeyboardKey.keyP, control: true, shift: true);
    await tester.pumpAndSettle();
    final palette = find.byType(SearchPalette);
    expect(palette, findsOneWidget);
    await tester.enterText(
      find.descendant(of: palette, matching: find.byType(TextField)),
      'Color Theme',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: palette,
            matching: find.textContaining('Color Theme', findRichText: true),
          )
          .last,
    );
    await tester.pumpAndSettle();
    expect(palette, findsNothing);
    expect(picker, findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Linux: dragging the header over Color Theme quick pick drags the window; '
    'clicking it dismisses',
    (tester) async {
      await pumpApp(tester);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_window, (
        call,
      ) async {
        calls.add(call.method);
        return null;
      });

      final picker = find.byType(IdeQuickInput);
      await press(tester, LogicalKeyboardKey.keyK, control: true);
      await press(tester, LogicalKeyboardKey.keyT, control: true);
      await tester.pumpAndSettle();
      expect(picker, findsOneWidget);

      final gesture = await tester.startGesture(
        const Offset(600, 12),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await gesture.moveTo(const Offset(640, 14));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls, contains('dragWindow'));
      expect(picker, findsOneWidget);

      await tester.tapAt(const Offset(600, 12));
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('Ctrl+Alt+I opens the agent in Fast Ide', (tester) async {
    final workspace = await pumpApp(tester);
    await press(
      tester,
      LogicalKeyboardKey.keyI,
      control: true,
      alt: true,
      pump: false,
    );
    expect(workspace.layout, WorkspaceLayout.ide);
    // Not built: the chat's keys are what is tested.
    workspace.layout = WorkspaceLayout.chat;
    await tester.pump();
  });

  testWidgets('a dialog over the window keeps its keys', (tester) async {
    final workspace = await pumpApp(tester);
    final before = workspace.current;
    final sent = before!.session.itemCount;
    unawaitedDialog(tester);
    await tester.pump();
    await tester.pump();
    await press(tester, LogicalKeyboardKey.keyN, control: true);
    await press(tester, LogicalKeyboardKey.tab, control: true);
    await press(tester, LogicalKeyboardKey.enter);
    expect(workspace.current, same(before));
    expect(before.session.itemCount, sent);
  });

  testWidgets('rebound in keybindings.json, New Chat takes its new keys', (
    tester,
  ) async {
    KeybindingService.instance.userEntries = const [
      KeybindingEntry(
        key: 'ctrl+alt+n',
        command: ChatCommandIds.newChat,
        when: 'chatMode',
      ),
      KeybindingEntry(key: 'ctrl+n', command: '-${ChatCommandIds.newChat}'),
    ];
    final workspace = await pumpApp(tester);
    final before = workspace.current;
    await press(tester, LogicalKeyboardKey.keyN, control: true);
    expect(workspace.current, same(before));
    await press(tester, LogicalKeyboardKey.keyN, control: true, alt: true);
    expect(workspace.current, isNot(same(before)));
  });

  testWidgets('the Windows header\'s menus show the keys in effect', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    Future<void> openMenu(String name) async {
      await tester.tap(find.text(name));
      await tester.pump();
    }

    Future<void> closeMenu() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
    }

    await openMenu('File');
    expect(find.byType(HeaderMenuBar), findsOneWidget);
    expect(find.text('New Chat'), findsWidgets);
    expect(find.text('Ctrl+N'), findsOneWidget);
    await closeMenu();
    await openMenu('View');
    expect(find.text('Search Agents'), findsOneWidget);
    expect(find.text('Ctrl+Shift+F'), findsOneWidget);
    expect(find.text('Open in Fast Ide'), findsOneWidget);
    expect(find.text('Ctrl+Alt+I'), findsOneWidget);
    await closeMenu();

    KeybindingService.instance.userEntries = const [
      KeybindingEntry(
        key: 'ctrl+alt+n',
        command: ChatCommandIds.newChat,
        when: 'chatMode',
      ),
    ];
    await tester.pump();
    await openMenu('File');
    expect(find.text('Ctrl+Alt+N'), findsOneWidget);
    expect(find.text('Ctrl+N'), findsNothing);
    // Chosen, it runs (the sidebar's button is the other New Chat).
    final before = workspace.current;
    await tester.tap(find.text('New Chat').last, warnIfMissed: false);
    await tester.pump();
    await tester.pump();
    expect(workspace.current, isNot(same(before)));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  // #1639: a file link in the conversation keeps the side panel's file
  // tree open while the panel shows; a link with the panel not shown opens
  // it for the file alone, its list out of the way.
  testWidgets('a file link in the conversation keeps the side panel\'s file '
      'tree open while the panel shows', (tester) async {
    final workspace = await pumpApp(tester);
    // A small conversation whose turn has a search's matches.
    workspace.select(
      workspace.threads.firstWhere(
        (thread) =>
            thread.title == 'Fix selection jitter in streaming thoughts',
      ),
    );
    await tester.pumpAndSettle();

    // The side panel, its file tree shown.
    await press(tester, LogicalKeyboardKey.keyB, control: true, alt: true);
    await tester.pumpAndSettle();
    final view = tester.widget<AgentSidePanelView>(
      find.byType(AgentSidePanelView),
    );
    expect(view.panel.listShown, isTrue);

    // The turn's steps, opened: the search's matches within, one of them a
    // file the conversation names.
    await tester.tap(find.byType(StepsFoldLine).first);
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) => widget is ToolCallRow && widget.kind == ToolKind.grep,
    );
    await tester.tap(search.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/main.dart:142'));
    await tester.pumpAndSettle();

    // Opened, and the file tree kept as it was.
    final tabs = view.panel.tabsOf(view.session);
    expect(tabs.active?.path, endsWith('lib/main.dart'));
    expect(view.panel.listShown, isTrue);
  });

  testWidgets('a file link in the conversation with the side panel not shown '
      'opens it for the file alone', (tester) async {
    final workspace = await pumpApp(tester);
    workspace.select(
      workspace.threads.firstWhere(
        (thread) =>
            thread.title == 'Fix selection jitter in streaming thoughts',
      ),
    );
    await tester.pumpAndSettle();

    // The panel not shown: the link opens it for the file, its list out of
    // the way.
    await tester.tap(find.byType(StepsFoldLine).first);
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) => widget is ToolCallRow && widget.kind == ToolKind.grep,
    );
    await tester.tap(search.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/main.dart:142'));
    await tester.pumpAndSettle();

    final view = tester.widget<AgentSidePanelView>(
      find.byType(AgentSidePanelView),
    );
    expect(view.panel.isShown, isTrue);
    expect(
      view.panel.tabsOf(view.session).active?.path,
      endsWith('lib/main.dart'),
    );
    expect(view.panel.listShown, isFalse);

    // Expanding the file tree once open keeps it open on subsequent links.
    view.panel.toggleList();
    await tester.pumpAndSettle();
    expect(view.panel.listShown, isTrue);
    await tester.tap(find.text('lib/main.dart:142'));
    await tester.pumpAndSettle();
    expect(view.panel.listShown, isTrue);
  });

  testWidgets('a file link in the conversation respects a file tree hidden '
      'by hand', (tester) async {
    final workspace = await pumpApp(tester);
    workspace.select(
      workspace.threads.firstWhere(
        (thread) =>
            thread.title == 'Fix selection jitter in streaming thoughts',
      ),
    );
    await tester.pumpAndSettle();

    // The panel shown, its file tree hidden by hand.
    await press(tester, LogicalKeyboardKey.keyB, control: true, alt: true);
    await tester.pumpAndSettle();
    final view = tester.widget<AgentSidePanelView>(
      find.byType(AgentSidePanelView),
    );
    view.panel.toggleList();
    await tester.pumpAndSettle();
    expect(view.panel.listShown, isFalse);

    await tester.tap(find.byType(StepsFoldLine).first);
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) => widget is ToolCallRow && widget.kind == ToolKind.grep,
    );
    await tester.tap(search.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/main.dart:142'));
    await tester.pumpAndSettle();

    // The file opened, the file tree kept hidden.
    expect(
      view.panel.tabsOf(view.session).active?.path,
      endsWith('lib/main.dart'),
    );
    expect(view.panel.listShown, isFalse);
  });

  testWidgets('in split view, a file link checks its own pane\'s side panel '
      'visibility rather than the focused pane\'s', (tester) async {
    final workspace = await pumpApp(tester);
    tester.view.physicalSize = const Size(1800, 900);
    await tester.pumpAndSettle();
    final first = workspace.threads.firstWhere(
      (thread) => thread.title == 'Fix selection jitter in streaming thoughts',
    );
    final other = sidebarOrder(workspace)
        .firstWhere((thread) => !identical(thread, first));
    workspace.select(first);
    await tester.pumpAndSettle();

    // Open a second pane beside it; open first's side panel with the file tree
    // visible, while keeping the focused pane (other) with its panel closed.
    workspace.openBeside(other, first, PaneSide.right);
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.digit1, control: true);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyB, control: true, alt: true);
    await tester.pumpAndSettle();

    final view = tester.widget<AgentSidePanelView>(
      find.byType(AgentSidePanelView),
    );
    expect(view.panel.shownIn(first.session), isTrue);
    expect(view.panel.listShown, isTrue);

    // Focus the second pane whose own side panel is closed.
    await press(tester, LogicalKeyboardKey.digit2, control: true);
    await tester.pumpAndSettle();
    expect(workspace.current, same(other));
    expect(view.panel.isShown, isFalse);

    // Opening a file link belonging to `first` while `other` is focused must
    // check `first`'s panel visibility and keep the file tree open.
    final firstChat = tester
        .widgetList<ChatScreen>(find.byType(ChatScreen))
        .firstWhere((screen) => identical(screen.session, first.session));
    firstChat.fileLinks!.open(const FileOpenRequest('/tmp/p/lib/main.dart'));
    await tester.pumpAndSettle();

    expect(
      view.panel.tabsOf(first.session).active?.path,
      endsWith('lib/main.dart'),
    );
    expect(view.panel.listShown, isTrue);
  });
}

/// A dialog with a text field over the window, left open.
void unawaitedDialog(WidgetTester tester) {
  showDialog<void>(
    context: tester.element(find.byType(ChatScreen).first),
    builder: (context) => const Dialog(child: TextField(autofocus: true)),
  );
}
