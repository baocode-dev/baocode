// The chat window's terminal panel, under the conversations (see
// workspace/chat_terminal.dart): its toggles, its keys, and the project
// its terminals start in.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/monaco/flutter/keybinding_entry.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/side_panel/session_panel_isolation_setting.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/terminal/terminal_instance.dart';
import 'package:baocode/ide/terminal/terminal_widget.dart';
import 'package:baocode/keybindings/keybinding_service.dart';
import 'package:baocode/main.dart';
import 'package:baocode/workspace/chat_grid.dart';
import 'package:baocode/workspace/chat_grid_view.dart';
import 'package:baocode/workspace/chat_quota_bar.dart';
import 'package:baocode/workspace/chat_terminal.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/workspace/window_header/window_header.dart';
import 'package:baocode/workspace/workspace.dart';

import '../chat_split_test.dart' show dragTitle;
import '../ide/terminal/fake_pty.dart';
import '../ide/terminal/fake_terminal.dart';
import 'chat_window_keys_test.dart' show press;

const _window = MethodChannel('baocode/window');

Future<Workspace> _pumpApp(
  WidgetTester tester, {
  required TerminalBackend terminalBackend,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
  await tester.pumpWidget(
    BaoCodeApp(workspace: workspace, terminalBackend: terminalBackend),
  );
  await tester.pump();
  return workspace;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);
final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

Finder get _panel => find.byKey(const ValueKey('chat-terminal-panel'));

/// The title bar's button (the panel's own Hide is another).
Finder get _toggle => find.byType(ChatTerminalToggle);

/// Whether the button says it hides the panel (its icon, its hover).
bool _toggleShown(WidgetTester tester) =>
    tester.widget<ChatTerminalToggle>(_toggle).shown;

ChatTerminals _terminals(WidgetTester tester) => tester
    .widget<ChatTerminalArea>(find.byType(ChatTerminalArea).first)
    .terminals;

/// The pane showing [root]'s terminals.
Finder _areaOf(String root) => find.byWidgetPredicate(
  (widget) => widget is ChatTerminalArea && widget.root == root,
);

/// The terminal button in the title bar of the pane titled [title].
Finder _toggleIn(String title) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is ChatScreen && widget.title == title,
  ),
  matching: _toggle,
);

void main() {
  testWidgets('the title bar\'s button shows the panel under the chat, a '
      'terminal started in the agent\'s project, and hides it again with '
      'the terminal still running', (tester) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final chat = tester.state(find.byType(ChatScreen).first);
    expect(_panel, findsNothing);

    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(ptys, hasLength(1));
    expect(
      ptys.single.launch!.workingDirectory,
      workspace.current!.project.path,
    );
    // Below the conversation, which kept its state.
    expect(
      tester.getTopLeft(_panel).dy,
      greaterThan(tester.getCenter(find.byType(ChatScreen).first).dy),
    );
    expect(tester.state(find.byType(ChatScreen).first), same(chat));
    expect(_terminals(tester).focused, isTrue);
    expect(_toggleShown(tester), isTrue);

    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_toggleShown(tester), isFalse);
    expect(ptys.single.kills, isEmpty);
    // Running, as closing the window or quitting asks about.
    expect(_terminals(tester).running(childProcesses: false), isTrue);
    expect(tester.state(find.byType(ChatScreen).first), same(chat));

    // Shown again, the same terminal.
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(ptys, hasLength(1));
  }, variant: _mac);

  testWidgets('shown, the conversation\'s branch row is under the panel, '
      'at the window\'s foot; hidden, under the conversation\'s card', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));
    final chat = find.byType(ChatScreen).first;
    Finder below() => find.byType(ChatQuotaBar);
    expect(find.descendant(of: chat, matching: below()), findsOneWidget);
    // Its row down to the window's foot, as the IDE's status bar: no gap
    // under it.
    expect(tester.getRect(chat).bottom, 900);

    await tester.tap(_toggle);
    await _settle(tester);
    expect(find.descendant(of: chat, matching: below()), findsNothing);
    expect(below(), findsOneWidget);
    final panel = tester.getRect(
      find.ancestor(of: _panel, matching: find.byType(Island)).first,
    );
    final row = tester.getRect(below());
    expect(row.top, greaterThanOrEqualTo(panel.bottom));
    expect(row.bottom, lessThanOrEqualTo(900));
    // The conversation on its card still, down to the gap over the panel's.
    final card = find.descendant(of: chat, matching: find.byType(Island));
    expect(card, findsOneWidget);
    expect(tester.getRect(card).bottom, lessThan(panel.top));

    await tester.tap(_toggle);
    await _settle(tester);
    expect(find.descendant(of: chat, matching: below()), findsOneWidget);
  }, variant: _mac);

  testWidgets('⌃` toggles it from the chat and from the terminal, whose '
      'shell never gets the key; other keys are the shell\'s', (tester) async {
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));

    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_terminals(tester).focused, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.keyC, control: true);
    // The chat's keys too (Escape closes a subagent there).
    await press(tester, LogicalKeyboardKey.escape);
    expect(ptys.single.written, '\r\x03\x1b');

    final before = ptys.single.writes.length;
    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(ptys.single.writes, hasLength(before));
  }, variant: _mac);

  testWidgets('it is the IDE\'s Toggle Terminal: its hover names the '
      'command with the key in effect, and the keys rebound for it or for '
      'Toggle Panel Visibility toggle it', (tester) async {
    addTearDown(() => KeybindingService.instance = KeybindingService());
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));
    final hover = tester.widget<IdeHover>(
      find.descendant(of: _toggle, matching: find.byType(IdeHover)),
    );
    expect(hover.message, 'Toggle Terminal (⌃`)');

    KeybindingService.instance.userEntries = const [
      KeybindingEntry(key: 'ctrl+alt+t', command: toggleTerminalCommand),
      KeybindingEntry(key: 'ctrl+alt+p', command: togglePanelCommand),
    ];
    await tester.pump();
    await press(tester, LogicalKeyboardKey.keyT, control: true, alt: true);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyP, control: true, alt: true);
    await _settle(tester);
    expect(_panel, findsNothing);
  }, variant: _mac);

  testWidgets('⌃⇧` makes another terminal; the tabs list them both', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));

    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    await press(
      tester,
      LogicalKeyboardKey.backquote,
      control: true,
      shift: true,
    );
    await _settle(tester);
    expect(ptys, hasLength(2));
    expect(_terminals(tester).current!.instances, hasLength(2));
    expect(ptys.first.written, isNot(contains('`')));
  }, variant: _mac);

  testWidgets('each project has its own terminals: the panel follows the '
      'agent focused', (tester) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    await tester.tap(_toggle);
    await _settle(tester);

    final other = workspace.threads.firstWhere(
      (thread) => thread.project != first.project,
    );
    workspace.select(other);
    await _settle(tester);
    // None are made for it until asked for.
    expect(_panel, findsNothing);
    expect(ptys, hasLength(1));
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(ptys, hasLength(2));
    expect(ptys.last.launch!.workingDirectory, other.project.path);

    workspace.select(first);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_terminals(tester).current!.instances, hasLength(1));
    expect(ptys, hasLength(2));
  }, variant: _mac);

  testWidgets('each pane has its project\'s terminal under it, in its '
      'width, its own button its own: both showing at once', (tester) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final other = workspace.threads.firstWhere(
      (thread) => thread.project != first.project,
    );
    workspace.openBeside(other, first, PaneSide.right);
    await _settle(tester);
    // Focused, the right pane.
    expect(workspace.current, same(other));

    // The left pane's button is the left pane's project's, though another
    // pane has the focus, which stays where it is.
    await tester.tap(_toggleIn(first.title));
    await _settle(tester);
    expect(ptys.single.launch!.workingDirectory, first.project.path);
    expect(workspace.current, same(other));

    // The right pane's, its own: both show, each under its conversation.
    await tester.tap(_toggleIn(other.title));
    await _settle(tester);
    expect(ptys, hasLength(2));
    expect(ptys.last.launch!.workingDirectory, other.project.path);

    final left = tester.getRect(_areaOf(first.project.path));
    final right = tester.getRect(_areaOf(other.project.path));
    expect(left.right, lessThanOrEqualTo(right.left));
    expect(
      left.width,
      lessThan(tester.getRect(find.byType(ChatGridView)).width),
    );
    for (final (root, pane) in [
      (first.project.path, left),
      (other.project.path, right),
    ]) {
      final panel = tester.getRect(
        find.descendant(of: _areaOf(root), matching: _panel),
      );
      expect(panel.left, greaterThanOrEqualTo(pane.left));
      expect(panel.right, lessThanOrEqualTo(pane.right));
    }
  }, variant: _mac);

  testWidgets('two panes of one project show its terminals once, under the '
      'first of them, whose button alone is there', (tester) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final same = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );
    workspace.openBeside(same, first, PaneSide.right);
    await _settle(tester);
    expect(_areaOf(first.project.path), findsOneWidget);
    expect(_toggle, findsOneWidget);

    // Asked for from the right pane, the project's panel shows in the left
    // one, where its terminals are.
    await tester.tap(_toggle);
    await _settle(tester);
    expect(ptys, hasLength(1));
    expect(_panel, findsOneWidget);
    expect(
      find.descendant(of: _areaOf(first.project.path), matching: _panel),
      findsOneWidget,
    );
  }, variant: _mac);

  testWidgets('a pane swapped keeps its terminal view, process and height', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final other = workspace.threads.firstWhere(
      (thread) => thread.project != first.project,
    );
    workspace.openBeside(other, first, PaneSide.right);
    await _settle(tester);
    await tester.tap(_toggleIn(first.title));
    await _settle(tester);
    await tester.tap(_toggleIn(other.title));
    await _settle(tester);
    final terminals = _terminals(tester);
    final service = terminals.serviceOf(first.project.path);
    terminals.setHeight(first.project.path, 180);
    await tester.pump();
    Finder terminalIn(String root) => find.descendant(
      of: _areaOf(root),
      matching: find.byType(TerminalWidget),
    );
    final state = tester.state(terminalIn(first.project.path));
    final original = tester.getRect(_areaOf(first.project.path));
    final destination = tester.getRect(_areaOf(other.project.path));
    final gesture = await dragTitle(tester, first.title, destination.center);
    await gesture.up();
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 120));

    expect(tester.getRect(_areaOf(first.project.path)), destination);
    expect(tester.getRect(_areaOf(other.project.path)), original);
    expect(tester.state(terminalIn(first.project.path)), same(state));
    expect(terminals.serviceOf(first.project.path), same(service));
    expect(terminals.heightOf(first.project.path), 180);
    expect(_panel, findsNWidgets(2));
    expect(ptys, hasLength(2));
    expect(ptys.expand((pty) => pty.kills), isEmpty);
  }, variant: _mac);

  testWidgets('same-project panes swapped still show one shared terminal', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final other = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );
    workspace.openBeside(other, first, PaneSide.right);
    await _settle(tester);
    await tester.tap(_toggleIn(first.title));
    await _settle(tester);
    final service = _terminals(tester).serviceOf(first.project.path);
    final terminalState = tester.state(
      find.descendant(
        of: _areaOf(first.project.path),
        matching: find.byType(TerminalWidget),
      ),
    );
    final destination = tester.getRect(
      find.byWidgetPredicate(
        (widget) => widget is ChatScreen && widget.title == other.title,
      ),
    );
    final gesture = await dragTitle(tester, first.title, destination.center);
    await gesture.up();
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 120));
    expect(_areaOf(first.project.path), findsOneWidget);
    expect(_panel, findsOneWidget);
    expect(_toggleIn(other.title), findsOneWidget);
    expect(
      tester.state(
        find.descendant(
          of: _areaOf(first.project.path),
          matching: find.byType(TerminalWidget),
        ),
      ),
      same(terminalState),
    );
    expect(_terminals(tester).serviceOf(first.project.path), same(service));
    expect(ptys, hasLength(1));
    expect(ptys.single.kills, isEmpty);
  }, variant: _mac);

  testWidgets('its last terminal exited, the panel hides', (tester) async {
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);

    ptys.single.exit();
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_panel, findsNothing);
  }, variant: _mac);

  testWidgets('without terminals (the web) there is no button and no panel', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys, supported: false),
    );
    expect(_toggle, findsNothing);
    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(ptys, isEmpty);
  }, variant: _mac);

  testWidgets('on Windows the button is on the conversation\'s card, as on '
      'macOS, not in the header; and View → Terminal', (tester) async {
    final ptys = <FakePty>[];
    await _pumpApp(tester, terminalBackend: fakeTerminalBackend(ptys));
    expect(
      find.descendant(
        of: find.byType(WindowHeader),
        matching: find.byType(ChatTerminalToggle),
      ),
      findsNothing,
    );
    final toggle = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.byType(ChatTerminalToggle),
    );
    expect(toggle, findsOneWidget);

    await tester.tap(toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);

    await tester.tap(find.text('View'));
    await tester.pump();
    await tester.tap(find.text('Terminal'));
    await _settle(tester);
    expect(_panel, findsNothing);
  }, variant: _windows);

  test('the side panel\'s terminals are its panel\'s, each project\'s own, '
      'and keep the window asking before it closes', () async {
    final started = <FakePty>[];
    final session = Object();
    final terminals = ChatTerminals(
      fakeTerminalBackend(started),
      rootOf: () => '/p',
      sessionOf: () => session,
      pathOf: (root) => '$root-host',
    );
    addTearDown(terminals.dispose);
    final side = terminals.terminalsOf('/p');
    expect(terminals.terminalsOf('/p'), same(side));
    expect(terminals.terminalsOf('/q'), isNot(same(side)));
    expect(terminals.running(childProcesses: false), isFalse);
    // Made on the side panel's page: the panel stays hidden.
    side.create(activate: false);
    await pumpEventQueue();
    expect(started.single.launch!.workingDirectory, '/p-host');
    expect(terminals.current, same(side));
    expect(terminals.shown, isFalse);
    expect(terminals.running(childProcesses: false), isTrue);
  });

  testWidgets('same-project conversations share terminal panel visibility '
      'by default when isolation setting is off', (tester) async {
    expect(SessionPanelIsolationSetting.current(), isFalse);
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final second = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );

    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_toggleShown(tester), isTrue);
    expect(ptys, hasLength(1));
    final service = _terminals(tester).serviceOf(first.project.path);

    // Switching to another conversation of the same project keeps the terminal
    // panel open and reuses the shared TerminalService.
    workspace.select(second);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_toggleShown(tester), isTrue);
    expect(ptys, hasLength(1));
    expect(_terminals(tester).serviceOf(second.project.path), same(service));

    // Hiding in the second conversation hides it for the first as well.
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_toggleShown(tester), isFalse);

    workspace.select(first);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_toggleShown(tester), isFalse);
  }, variant: _mac);

  testWidgets('same-project conversations isolate terminal panel visibility '
      'while sharing the project terminal service when enabled', (
    tester,
  ) async {
    final prevCurrent = SessionPanelIsolationSetting.current;
    SessionPanelIsolationSetting.current = () => true;
    addTearDown(() => SessionPanelIsolationSetting.current = prevCurrent);

    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final second = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );

    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_toggleShown(tester), isTrue);
    expect(ptys, hasLength(1));
    final service = _terminals(tester).serviceOf(first.project.path);

    // Switching to another conversation of the same project hides the panel
    // without killing or duplicating the shared terminal.
    workspace.select(second);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_toggleShown(tester), isFalse);
    expect(ptys, hasLength(1));
    expect(ptys.single.kills, isEmpty);

    // Opening in the second conversation reuses the shared TerminalService.
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_toggleShown(tester), isTrue);
    expect(ptys, hasLength(1));
    expect(_terminals(tester).serviceOf(second.project.path), same(service));

    // Hiding in the second conversation leaves the first conversation open.
    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsNothing);
    workspace.select(first);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    expect(_toggleShown(tester), isTrue);
  }, variant: _mac);

  testWidgets('closing the last terminal clears visibility for all sessions '
      'of that project when isolation is enabled', (tester) async {
    final prevCurrent = SessionPanelIsolationSetting.current;
    SessionPanelIsolationSetting.current = () => true;
    addTearDown(() => SessionPanelIsolationSetting.current = prevCurrent);

    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final second = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );

    await tester.tap(_toggle);
    await _settle(tester);
    expect(_panel, findsOneWidget);

    workspace.select(second);
    await _settle(tester);
    expect(_panel, findsNothing);

    // Exit the project's last terminal while another conversation is focused.
    ptys.single.exit();
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 100));

    // Even if a terminal is later created in the side panel, the first
    // conversation's bottom panel stays closed.
    _terminals(tester).terminalsOf(first.project.path).create(activate: false);
    await _settle(tester);
    workspace.select(first);
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_toggleShown(tester), isFalse);
  }, variant: _mac);

  testWidgets('toggle shortcut acts on the shared panel when focused on the '
      'second pane of the same project', (tester) async {
    final ptys = <FakePty>[];
    final workspace = await _pumpApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    final first = workspace.current!;
    final second = workspace.threads.firstWhere(
      (thread) => thread.project == first.project && !identical(thread, first),
    );
    workspace.openBeside(second, first, PaneSide.right);
    await _settle(tester);
    expect(workspace.current, same(second));

    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    expect(ptys, hasLength(1));
    expect(_panel, findsOneWidget);

    await press(tester, LogicalKeyboardKey.backquote, control: true);
    await _settle(tester);
    expect(_panel, findsNothing);
  }, variant: _mac);

  test('default shared terminal visibility is per project and clears on last '
      'terminal closed', () async {
    final started = <FakePty>[];
    var activeRoot = '/p';
    final first = Object();
    final second = Object();
    var activeSession = first;
    var lastClosedCalls = 0;
    final terminals = ChatTerminals(
      fakeTerminalBackend(started),
      rootOf: () => activeRoot,
      sessionOf: () => activeSession,
    )..onLastClosed = () => lastClosedCalls += 1;
    addTearDown(terminals.dispose);

    terminals.show();
    await pumpEventQueue();
    expect(terminals.shownFor('/p', session: first), isTrue);
    expect(terminals.shownFor('/p', session: second), isTrue);

    activeSession = second;
    expect(terminals.shown, isTrue);

    // Closing the last terminal of the focused project clears shared visibility
    // and fires onLastClosed once.
    final service = terminals.terminalsOf('/p');
    for (final instance in [...service.instances]) {
      service.kill(instance);
    }
    await pumpEventQueue();
    expect(lastClosedCalls, 1);
    service.create(activate: false);
    await pumpEventQueue();
    expect(terminals.shownFor('/p'), isFalse);
    expect(terminals.shownFor('/p', session: first), isFalse);
  });

  test('per-session terminal visibility handles carryOver, unfocused create, '
      'and onLastClosed without affecting other sessions when enabled', () async {
    final started = <FakePty>[];
    var activeRoot = '/p';
    final first = Object();
    final second = Object();
    final reloaded = Object();
    final other = Object();
    var activeSession = first;
    var lastClosedCalls = 0;
    final terminals = ChatTerminals(
      fakeTerminalBackend(started),
      rootOf: () => activeRoot,
      sessionOf: () => activeSession,
      isolatePerSession: () => true,
    )..onLastClosed = () => lastClosedCalls += 1;
    addTearDown(terminals.dispose);

    terminals.show();
    await pumpEventQueue();
    expect(terminals.shownFor('/p', session: first), isTrue);
    expect(terminals.shownFor('/p', session: second), isFalse);

    // Explicitly passing a hidden session of the same project to create() marks
    // that session shown even when another session already has /p open.
    terminals.create(root: '/p', session: second);
    await pumpEventQueue();
    expect(terminals.shownFor('/p', session: second), isTrue);
    expect(terminals.hide(root: '/p', session: second), isFalse);
    expect(terminals.shownFor('/p', session: second), isFalse);
    expect(terminals.shownFor('/p', session: first), isTrue);

    // Reloading a conversation keeps its panel visibility.
    terminals.carryOver(first, reloaded);
    expect(terminals.shownFor('/p', session: reloaded), isTrue);

    // Creating a terminal for another project while focused elsewhere must not
    // overwrite the focused session's visibility.
    activeRoot = '/q';
    activeSession = other;
    terminals.show();
    await pumpEventQueue();
    expect(terminals.shownFor('/q', session: other), isTrue);
    terminals.create(root: '/p', session: first);
    await pumpEventQueue();
    expect(terminals.shownFor('/q', session: other), isTrue);
    expect(terminals.shownFor('/p', session: first), isTrue);

    // Closing the last terminal of /p while a hidden session is active clears
    // all sessions of /p without firing onLastClosed.
    activeRoot = '/p';
    activeSession = second;
    final service = terminals.terminalsOf('/p');
    for (final instance in [...service.instances]) {
      service.kill(instance);
    }
    await pumpEventQueue();
    expect(lastClosedCalls, 0);
    service.create(activate: false);
    await pumpEventQueue();
    expect(terminals.shownFor('/p', session: first), isFalse);
    expect(terminals.shownFor('/p', session: reloaded), isFalse);

    // Closing the last terminal while the active session has it open fires
    // onLastClosed once.
    activeSession = second;
    terminals.show();
    await pumpEventQueue();
    for (final instance in [...service.instances]) {
      service.kill(instance);
    }
    await pumpEventQueue();
    expect(lastClosedCalls, 1);
  });

  test('ChatTerminals smoothly bridges visibility when toggling isolation '
      'at runtime', () async {
    final setting = ValueNotifier<bool>(false);
    final prevCurrent = SessionPanelIsolationSetting.current;
    final prevChanges = SessionPanelIsolationSetting.changes;
    SessionPanelIsolationSetting.current = () => setting.value;
    SessionPanelIsolationSetting.changes = setting;
    addTearDown(() {
      SessionPanelIsolationSetting.current = prevCurrent;
      SessionPanelIsolationSetting.changes = prevChanges;
      setting.dispose();
    });

    final started = <FakePty>[];
    final first = Object();
    final second = Object();
    var activeSession = first;
    final terminals = ChatTerminals(
      fakeTerminalBackend(started),
      rootOf: () => '/p',
      sessionOf: () => activeSession,
    );

    // Shared mode: opening on first shows for both sessions.
    terminals.show();
    await pumpEventQueue();
    expect(terminals.shownFor('/p', session: first), isTrue);
    expect(terminals.shownFor('/p', session: second), isTrue);

    // Enable isolation while on first: first stays shown, second starts hidden.
    setting.value = true;
    expect(terminals.shown, isTrue);
    expect(terminals.shownFor('/p', session: first), isTrue);
    expect(terminals.shownFor('/p', session: second), isFalse);

    // Switch to second (hidden) and disable isolation: shared state adopts
    // second's hidden state without popping open.
    activeSession = second;
    expect(terminals.shown, isFalse);
    setting.value = false;
    expect(terminals.shown, isFalse);
    expect(terminals.shownFor('/p', session: first), isFalse);

    // Switch back to first (currently hidden in shared mode) and re-enable
    // isolation: first stays hidden rather than reviving stale true.
    activeSession = first;
    expect(terminals.shown, isFalse);
    setting.value = true;
    expect(terminals.shown, isFalse);
    expect(terminals.shownFor('/p', session: first), isFalse);

    // Disposing removes the settings listener cleanly.
    terminals.dispose();
    setting.value = false;
  });
}
