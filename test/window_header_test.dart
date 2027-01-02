import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/panels/context_usage_panel.dart';
import 'package:baocode/ide/ide_command_center.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_layout.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/ide/ide_workbench.dart';
import 'package:baocode/ide/lsp_ui/problems_panel.dart';
import 'package:baocode/ide/terminal/terminal_instance.dart';
import 'package:baocode/main.dart';
import 'package:baocode/settings/settings_dialog.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/code_font.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/workspace/back_to_chat_button.dart';
import 'package:baocode/workspace/editor_launcher.dart';
import 'package:baocode/workspace/open_in_editor_button.dart';
import 'package:baocode/workspace/pin_window_button.dart';
import 'package:baocode/chat/floating/floating_registry.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/workspace/window_header/about_dialog.dart';
import 'package:baocode/workspace/window_header/header_menu.dart';
import 'package:baocode/workspace/window_header/header_menu_bar.dart';
import 'package:baocode/workspace/window_header/window_header.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:baocode/update/version.dart';

import 'ide/terminal/fake_pty.dart';
import 'ide/terminal/fake_terminal.dart';

const _window = MethodChannel('baocode/window');

/// The app with the header Windows draws, and what it tells the window.
Future<(Workspace, List<MethodCall>)> pumpWindowsApp(
  WidgetTester tester, {
  TerminalBackend? terminalBackend,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_window, (
    call,
  ) async {
    calls.add(call);
    return null;
  });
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
  return (workspace, calls);
}

final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

void main() {
  testWidgets('the header opens the current session\'s project, as the '
      'session changes', (tester) async {
    final (workspace, _) = await pumpWindowsApp(tester);
    final other = workspace.threads.firstWhere(
      (thread) => thread.project != workspace.current!.project,
    );
    workspace.select(other);
    await tester.pump();
    final button = tester.widget<OpenInEditorButton>(
      find.descendant(
        of: find.byType(WindowHeader),
        matching: find.byType(OpenInEditorButton),
      ),
    );
    expect(button.project, other.project);
  }, variant: _windows);

  testWidgets('on Linux the header is drawn too, and the app moves the '
      'window by it and runs its buttons itself', (tester) async {
    final (_, calls) = await pumpWindowsApp(tester);
    expect(find.byType(WindowHeader), findsOneWidget);
    // No caption of the system's to hit-test.
    expect(calls.where((call) => call.method == 'setHitTestAreas'), isEmpty);
    List<Object?> commands() => [
      for (final call in calls)
        if (call.method == 'windowCommand') call.arguments,
    ];
    await tester.tap(find.byIcon(Codicons.chromeMinimize));
    await tester.tap(find.byIcon(Codicons.chromeMaximize));
    await tester.tap(find.byIcon(Codicons.chromeClose));
    expect(commands(), ['minimize', 'maximize', 'close']);

    // An empty stretch of the header: a drag moves the window, a double click
    // maximizes.
    final center = tester.getRect(find.byType(IdeCommandCenter));
    final empty = Offset(center.right + 40, AppMetrics.headerHeight / 2);
    final drag = await tester.startGesture(
      empty,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(10, 0));
    await drag.moveBy(const Offset(50, 20));
    await drag.up();
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    final drags = calls.where((call) => call.method == 'dragWindow');
    expect(drags, hasLength(1));
    expect((drags.single.arguments as Map)['time'], isA<int>());
    await tester.tapAt(empty, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(empty, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'handleTitleDoubleClick'),
      hasLength(1),
    );

    // Maximized, as the window says: its button offers the way back.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _window.name,
      _window.codec.encodeMethodCall(const MethodCall('maximized', true)),
      (_) {},
    );
    await tester.pump();
    expect(find.byIcon(Codicons.chromeRestore), findsOneWidget);
    await tester.pump(kDoubleTapTimeout);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the window hears where the header\'s controls are whenever '
      'they move, and only then', (tester) async {
    final (workspace, calls) = await pumpWindowsApp(tester);
    List<MethodCall> reports() =>
        calls.where((call) => call.method == 'setHitTestAreas').toList();
    expect(reports(), hasLength(1));
    await tester.pump();
    await tester.pump();
    expect(reports(), hasLength(1));

    // A longer label: the editor button, and the pin beside it, move left.
    workspace.preferredEditor = Editor.terminal;
    await tester.pump();
    await tester.pump();
    expect(reports(), hasLength(2));
    List<Object?> controls(MethodCall call) =>
        (call.arguments as Map)['controls'] as List<Object?>;
    expect(controls(reports().last), isNot(controls(reports().first)));
  }, variant: _windows);

  testWidgets('zoomed in, the window leaves the editor button to Flutter as '
      'it is drawn: its chevron too, not dragging the window', (tester) async {
    CodeFont.uiScale.value = 125;
    addTearDown(() => CodeFont.uiScale.value = CodeFont.defaultUiScale);
    final (_, calls) = await pumpWindowsApp(tester);
    await tester.pump();
    final button = tester.getRect(
      find.descendant(
        of: find.byType(WindowHeader),
        matching: find.byType(OpenInEditorButton),
      ),
    );
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    final controls = [
      for (final control in (report.arguments as Map)['controls'] as List)
        Rect.fromLTWH(
          (control as Map)['left'] as double,
          control['top'] as double,
          control['width'] as double,
          control['height'] as double,
        ),
    ];
    expect(
      controls.where(
        (control) => control.contains(button.centerRight - const Offset(2, 0)),
      ),
      isNotEmpty,
    );
    expect(controls, contains(rectMoreOrLessEquals(button)));
  }, variant: _windows);

  testWidgets('Back to Chat takes Open in Fast Ide\'s place as it is, so '
      'the switch does not jump', (tester) async {
    final (workspace, _) = await pumpWindowsApp(tester);
    workspace.preferredEditor = Editor.fastIde;
    await tester.pump();
    final header = find.byType(WindowHeader);
    final open = tester.getRect(
      find.descendant(of: header, matching: find.byType(OpenInEditorButton)),
    );

    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    final back = tester.getRect(
      find.descendant(of: header, matching: find.byType(BackToChatButton)),
    );
    expect(back, open);
  }, variant: _windows);

  testWidgets('over the IDE it is the IDE\'s title bar, and over the '
      'conversations their window\'s top: no line under it either way; the '
      'way back to the chat on the right', (tester) async {
    final (workspace, calls) = await pumpWindowsApp(tester);
    final header = find.byType(WindowHeader);
    // A line along its foot, of anything in it as wide as it.
    bool line() {
      final width = tester.getSize(header).width;
      final boxes = find.descendant(
        of: header,
        matching: find.byType(DecoratedBox),
      );
      return boxes.evaluate().any(
        (element) =>
            (element.size?.width ?? 0) >= width - .5 &&
            switch ((element.widget as DecoratedBox).decoration) {
              BoxDecoration(border: Border(:final bottom)) =>
                bottom != BorderSide.none,
              _ => false,
            },
      );
    }

    final back = find.descendant(
      of: header,
      matching: find.byType(BackToChatButton),
    );
    expect(line(), isFalse);
    expect(back, findsNothing);

    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    expect(line(), isFalse);
    expect(back, findsOneWidget);
    final button = tester.getRect(back);
    expect(button.height, 22);
    expect(button.center.dy, tester.getRect(header).center.dy);
    // The window leaves it to Flutter, rather than dragging by it.
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    expect(
      (report.arguments as Map)['controls'],
      contains(
        equals({
          'left': button.left,
          'top': button.top,
          'width': button.width,
          'height': button.height,
        }),
      ),
    );

    await tester.tap(back);
    await tester.pump();
    expect(workspace.layout, WorkspaceLayout.chat);
    await tester.pump();
    expect(back, findsNothing);
  }, variant: _windows);

  testWidgets('over the IDE, its search box and Go Back and Go Forward are '
      'in the middle, as on its own title bar (#539)', (tester) async {
    final (workspace, calls) = await pumpWindowsApp(tester);
    final center = find.descendant(
      of: find.byType(WindowHeader),
      matching: find.byType(IdeCommandCenter),
    );
    expect(center, findsOneWidget);

    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    expect(center, findsOneWidget);
    // The IDE draws no title bar of its own under it.
    expect(find.byType(IdeCommandCenter), findsOneWidget);
    final strip = tester.getRect(find.byType(WindowHeader));
    expect(tester.getCenter(center).dx, closeTo(strip.center.dx, 60));
    // Nowhere to go yet.
    final arrows = tester.widgetList<IdeActionButton>(
      find.descendant(of: center, matching: find.byType(IdeActionButton)),
    );
    expect(arrows.map((arrow) => arrow.onPressed), everyElement(isNull));
    // The window leaves it to Flutter, rather than dragging by it.
    final rect = tester.getRect(center);
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    expect(
      (report.arguments as Map)['controls'],
      contains(
        equals({
          'left': rect.left,
          'top': rect.top,
          'width': rect.width,
          'height': rect.height,
        }),
      ),
    );

    await tester.tap(
      find.descendant(of: center, matching: find.byType(Text)).first,
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(IdeQuickInput), findsOneWidget);
  }, variant: _windows);

  testWidgets('narrow, the session\'s title is in the header, as macOS\'s '
      'title bar has it: the menus folded into one button, the window\'s '
      'color all across as around the conversation\'s card, no line', (
    tester,
  ) async {
    final (workspace, _) = await pumpWindowsApp(tester);
    tester.view.physicalSize = const Size(520, 760);
    await tester.pump();
    await tester.pump();
    final header = find.byType(WindowHeader);
    final title = workspace.current!.title;
    final inHeader = find.descendant(of: header, matching: find.text(title));
    expect(inHeader, findsOneWidget);
    // Not again in a row of the chat's own.
    expect(
      find.descendant(of: find.byType(ChatScreen), matching: find.text(title)),
      findsNothing,
    );
    expect(
      find.descendant(of: header, matching: find.text('File')),
      findsNothing,
    );
    final decoration =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: header,
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(decoration.border, isNull);
    final material = tester.widget<Material>(
      find.descendant(of: header, matching: find.byType(Material)).first,
    );
    // Not the card's own: the strip and the window around the card are one.
    expect(material.color, AppColors.sidebarSurface);
    // The sidebar's toggle first, as by macOS's traffic lights, then the
    // menus' button, then the title.
    final menu = find.descendant(
      of: header,
      matching: find.widgetWithIcon(SidebarIconButton, Codicons.menu),
    );
    final toggle = find.descendant(
      of: header,
      matching: find.widgetWithIcon(
        SidebarIconButton,
        Codicons.layoutSidebarLeftOff,
      ),
    );
    expect(
      tester.getRect(menu).left,
      greaterThan(tester.getRect(toggle).right),
    );
    expect(
      tester.getRect(inHeader).left,
      greaterThan(tester.getRect(menu).right),
    );

    // The menus, and a menu's commands beside it.
    await tester.tap(menu);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('File'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Close Window'), findsOneWidget);

    // Wide again: the menu bar, the title back in the chat.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(inHeader, findsNothing);
    expect(
      find.descendant(of: header, matching: find.text('File')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(ChatScreen), matching: find.text(title)),
      findsOneWidget,
    );
  }, variant: _windows);

  testWidgets('under the settings, the header\'s left is theirs: the chat\'s '
      'toggle, menus and title give way to the settings\' list toggle, '
      'with no row of its own under the header', (tester) async {
    final (workspace, calls) = await pumpWindowsApp(tester);
    tester.view.physicalSize = const Size(520, 760);
    await tester.pump();
    await tester.pump();
    final header = find.byType(WindowHeader);
    final title = find.descendant(
      of: header,
      matching: find.text(workspace.current!.title),
    );
    final menu = find.descendant(
      of: header,
      matching: find.widgetWithIcon(SidebarIconButton, Codicons.menu),
    );
    expect(title, findsOneWidget);
    expect(menu, findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final dialog = find.byType(SettingsDialog);
    expect(dialog, findsOneWidget);
    expect(title, findsNothing);
    expect(menu, findsNothing);
    for (final icon in [
      Codicons.layoutSidebarLeft,
      Codicons.layoutSidebarLeftOff,
    ]) {
      expect(
        find.descendant(
          of: header,
          matching: find.widgetWithIcon(SidebarIconButton, icon),
        ),
        findsNothing,
      );
    }

    // The settings' toggle, where the chat's was, in the header's strip.
    final toggle = find.descendant(
      of: dialog,
      matching: find.widgetWithIcon(
        SidebarIconButton,
        Codicons.layoutSidebarLeftOff,
      ),
    );
    expect(toggle, findsOneWidget);
    final rect = tester.getRect(toggle);
    expect(rect.left, WindowHeader.settingsToggleLeft);
    expect(rect.center.dy, tester.getRect(header).center.dy);
    // The window leaves it to Flutter, rather than dragging by it.
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    expect(
      (report.arguments as Map)['controls'],
      contains(
        equals({
          'left': rect.left,
          'top': rect.top,
          'width': rect.width,
          'height': rect.height,
        }),
      ),
    );

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.state<SettingsDialogState>(dialog).navShown, isTrue);

    // Closed: the chat's again.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(title, findsOneWidget);
    expect(menu, findsOneWidget);
  }, variant: _windows);

  testWidgets('under the settings, the header\'s right has the window\'s '
      'buttons alone: the IDE\'s tools under their barrier are not shown', (
    tester,
  ) async {
    // #312: the IDE's layout toggles, the pin and Back to Chat showed over
    // the settings, and a click on them did nothing.
    final (workspace, calls) = await pumpWindowsApp(tester);
    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    final header = find.byType(WindowHeader);
    Finder inHeader(Type type) =>
        find.descendant(of: header, matching: find.byType(type));
    final tools = [IdeLayoutToggle, PinWindowButton, BackToChatButton];
    for (final type in tools) {
      expect(inHeader(type), findsWidgets);
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsOneWidget);
    for (final type in tools) {
      expect(inHeader(type), findsNothing);
    }
    // The window drags by where they were: only the settings' list toggle
    // is left to Flutter.
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    expect((report.arguments as Map)['controls'], hasLength(1));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
    for (final type in tools) {
      expect(inHeader(type), findsWidgets);
    }
  }, variant: _windows);

  testWidgets('the sidebar toggle comes after the menus, in the IDE\'s '
      'layout icons', (tester) async {
    await pumpWindowsApp(tester);
    final header = find.byType(WindowHeader);
    final menus = find.descendant(
      of: header,
      matching: find.byType(HeaderMenuBar),
    );
    // The sidebar's, not the side panel's.
    final toggle = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SidebarIconButton &&
            widget.command == 'workbench.action.toggleSidebarVisibility',
      ),
    );
    IconData icon() => tester.widget<SidebarIconButton>(toggle).icon;
    expect(
      tester.getRect(toggle).left,
      greaterThan(tester.getRect(menus).right),
    );
    expect(icon(), Codicons.layoutSidebarLeft);
    await tester.tap(toggle);
    await tester.pump();
    expect(icon(), Codicons.layoutSidebarLeftOff);
  }, variant: _windows);

  testWidgets('where the window has not the room for the sidebar and the '
      'side panel, the one asked for last stays: the other gives way to the '
      'window until it widens, to the one asked for until asked again', (
    tester,
  ) async {
    await pumpWindowsApp(tester);
    final header = find.byType(WindowHeader);
    final sidebarToggle = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SidebarIconButton &&
            widget.command == 'workbench.action.toggleSidebarVisibility',
      ),
    );
    // On the conversation's card; in the header where that has the title,
    // the window narrow.
    final panelToggle = find.byType(SidePanelToggle);
    final sash = find.byKey(const ValueKey('side-panel-sash'));
    Future<void> resize(double width) async {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder toggle) async {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }

    /// Whether the sidebar is docked and the panel shows, as the toggles
    /// have them and as laid out.
    (bool, bool) shown() {
      final sidebar =
          tester.widget<SidebarIconButton>(sidebarToggle).icon ==
          Codicons.layoutSidebarLeft;
      final panel = tester.widget<SidePanelToggle>(panelToggle).shown;
      expect(sash.evaluate().isNotEmpty, panel);
      // The conversation at the sidebar's right, or at the window's left.
      expect(tester.getRect(find.byType(ChatScreen)).left > 100, sidebar);
      return (sidebar, panel);
    }

    await tap(panelToggle);
    expect(shown(), (true, true));

    // The panel asked for last, the sidebar gives way to a narrow window,
    // and is back as it widens.
    await resize(800);
    expect(shown(), (false, true));
    await resize(1400);
    expect(shown(), (true, true));

    // Asked for, the sidebar stays and the panel closes, until asked again.
    await resize(800);
    await tap(sidebarToggle);
    expect(shown(), (true, false));
    await resize(1400);
    expect(shown(), (true, false));

    // As the panel, asked for again: the sidebar closes.
    await resize(800);
    await tap(panelToggle);
    expect(shown(), (false, true));
    await resize(1400);
    expect(shown(), (false, true));

    // The sidebar asked for last, the panel gives way to a narrow window.
    await tap(sidebarToggle);
    expect(shown(), (true, true));
    await resize(800);
    expect(shown(), (true, false));
    await resize(1400);
    expect(shown(), (true, true));
  }, variant: _windows);

  // #1150: the window made narrow, the conversation keeps it all.
  testWidgets('the window too narrow for the side panel beside the '
      'conversation: its toggle off while it gives way, and on again as the '
      'window widens; asked for meanwhile, it is over the conversation', (
    tester,
  ) async {
    await pumpWindowsApp(tester);
    final panelToggle = find.byType(SidePanelToggle);
    final panelView = find.byType(AgentSidePanelView);
    Future<void> resize(double width) async {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
    }

    bool toggleOn() => tester.widget<SidePanelToggle>(panelToggle.first).shown;

    await resize(1400);
    await tester.tap(panelToggle.first);
    await tester.pumpAndSettle();
    expect((toggleOn(), panelView.evaluate().length), (true, 1));

    await resize(600);
    expect((toggleOn(), panelView.evaluate().length), (false, 0));
    expect(tester.getSize(find.byType(ChatScreen)).width, greaterThan(500));
    await resize(1400);
    expect((toggleOn(), panelView.evaluate().length), (true, 1));

    await resize(600);
    await tester.tap(panelToggle.first);
    await tester.pumpAndSettle();
    expect((toggleOn(), panelView.evaluate().length), (true, 1));
  }, variant: _windows);

  testWidgets('over the IDE, the IDE\'s layout toggles as on its own title '
      'bar: the side bar\'s after the menus, the panel\'s and the chat\'s on '
      'the right; no editor to open the project in', (tester) async {
    final (workspace, calls) = await pumpWindowsApp(tester);
    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    final header = find.byType(WindowHeader);
    final layout = tester
        .widget<IdeWorkbench>(find.byType(IdeWorkbench))
        .workspace
        .layout;
    Finder toggle(String tooltip) =>
        find.descendant(of: header, matching: find.byTooltip(tooltip));
    final sidebar = toggle('Toggle Primary Side Bar (Ctrl+B)');
    final panel = toggle('Toggle Panel (Ctrl+`)');
    final chat = toggle('Toggle Chat (Ctrl+J)');
    List<IconData> icons() => [
      for (final toggle in [sidebar, panel, chat])
        tester
            .widget<Icon>(
              find.descendant(of: toggle, matching: find.byType(Icon)),
            )
            .icon!,
    ];

    final menus = find.descendant(
      of: header,
      matching: find.byType(HeaderMenuBar),
    );
    final pin = find.descendant(
      of: header,
      matching: find.byType(PinWindowButton),
    );
    expect(
      tester.getRect(sidebar).left,
      greaterThan(tester.getRect(menus).right),
    );
    expect(
      tester.getRect(panel).right,
      lessThanOrEqualTo(tester.getRect(chat).left),
    );
    expect(tester.getRect(chat).right, lessThan(tester.getRect(pin).left));
    expect(
      find.descendant(of: header, matching: find.byType(OpenInEditorButton)),
      findsNothing,
    );
    expect(icons(), [
      Codicons.layoutSidebarLeft,
      Codicons.layoutPanelOff,
      Codicons.layoutSidebarRight,
    ]);
    expect(find.text('Explorer'), findsOneWidget);
    expect(find.text('PROBLEMS'), findsNothing);

    // The IDE follows them.
    for (final toggle in [sidebar, panel, chat]) {
      await tester.tap(toggle);
      await tester.pump();
    }
    expect(layout.sidebar, isFalse);
    expect(layout.panel, IdePanelTab.problems);
    expect(layout.chat, isFalse);
    expect(icons(), [
      Codicons.layoutSidebarLeftOff,
      Codicons.layoutPanel,
      Codicons.layoutSidebarRightOff,
    ]);
    expect(find.text('Explorer'), findsNothing);
    expect(find.text('PROBLEMS'), findsOneWidget);

    // The window leaves them to Flutter, rather than dragging by them.
    await tester.pump();
    final report = calls.lastWhere((call) => call.method == 'setHitTestAreas');
    for (final toggle in [sidebar, panel, chat]) {
      final rect = tester.getRect(
        find.ancestor(of: toggle, matching: find.byType(IdeLayoutToggle)),
      );
      expect(
        (report.arguments as Map)['controls'],
        contains(
          equals({
            'left': rect.left,
            'top': rect.top,
            'width': rect.width,
            'height': rect.height,
          }),
        ),
      );
    }
  }, variant: _windows);

  testWidgets('with terminals, the panel toggles open on TERMINAL, a '
      'terminal of its own made; the app has none unless given them', (
    tester,
  ) async {
    final ptys = <FakePty>[];
    final (workspace, _) = await pumpWindowsApp(
      tester,
      terminalBackend: fakeTerminalBackend(ptys),
    );
    workspace.layout = WorkspaceLayout.ide;
    await tester.pump();
    await tester.pump();
    final layout = tester
        .widget<IdeWorkbench>(find.byType(IdeWorkbench))
        .workspace
        .layout;
    await tester.tap(
      find.descendant(
        of: find.byType(WindowHeader),
        matching: find.byTooltip('Toggle Panel (Ctrl+`)'),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(layout.panel, IdePanelTab.terminal);
    expect(find.text('TERMINAL'), findsOneWidget);
    expect(ptys, hasLength(1));
    expect(ptys.single.launch!.executable, '/bin/zsh');
  }, variant: _windows);

  testWidgets('View → Context Panel opens the chat\'s, wherever the focus '
      'is', (tester) async {
    await pumpWindowsApp(tester);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(find.byType(ContextUsagePanel), findsNothing);
    await tester.tap(find.text('View'));
    await tester.pump();
    await tester.tap(find.text('Context Panel'));
    await tester.pump();
    expect(find.byType(ContextUsagePanel), findsOneWidget);
  }, variant: _windows);

  testWidgets('code falls back to a monospaced font Windows has', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Text('x', style: TextStyle(fontFamily: AppFonts.mono)),
        ),
      ),
    );
    final style = tester
        .renderObject<RenderParagraph>(find.text('x'))
        .text
        .style!;
    expect(style.fontFamily, AppFonts.mono);
    expect(style.fontFamilyFallback, contains('Consolas'));
  }, variant: _windows);

  testWidgets('Chinese falls back to the font Windows itself links to', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(body: Text('x')),
      ),
    );
    final style = tester
        .renderObject<RenderParagraph>(find.text('x'))
        .text
        .style!;
    // The monospaced families carry no Han glyphs, so YaHei has to be in the
    // chain and reachable — i.e. after them, not before.
    final fallbacks = style.fontFamilyFallback!;
    expect(fallbacks, contains('Microsoft YaHei UI'));
    expect(
      fallbacks.indexOf('Microsoft YaHei UI'),
      greaterThan(fallbacks.indexOf('Consolas')),
    );
  }, variant: _windows);

  testWidgets('on macOS the window\'s buttons are at its right, in the IDE '
      'title bar\'s order; the conversation\'s on its card, under them', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(BaoCodeApp(workspace: Workspace.mock()));
    await tester.pump();
    Rect rectOf(Type type) => tester.getRect(find.byType(type).first);
    final sidePanel = rectOf(SidePanelToggle);
    final pin = rectOf(PinWindowButton);
    final open = rectOf(OpenInEditorButton);
    // The pin, then the editor's button last, as the IDE's pin and Back to
    // Chat; the side panel's toggle, as its chat toggle, the conversation's:
    // along the top of its card, under them, at its right end.
    expect(pin.right, lessThan(open.left));
    final card = tester.getRect(
      find.descendant(
        of: find.byType(ChatScreen),
        matching: find.byType(Island),
      ),
    );
    expect(sidePanel.top, greaterThan(card.top));
    expect(sidePanel.bottom, lessThan(card.top + ChatScreen.cardHeaderHeight));
    expect(sidePanel.top, greaterThan(open.bottom));
    // Its right edge on the rail's under it.
    expect(sidePanel.right, card.right - AgentSidePanelArea.railRight);
    // At the window's end, as far from it as the IDE's Back to Chat (the
    // card's gap counted in): not its column's.
    expect(open.right, 1400 - 8);
    expect(
      open.right,
      greaterThan(tester.getRect(find.byType(ChatComposer)).right),
    );
    // Sidebar toggle button and icon match Fast IDE's position pixel-for-pixel,
    // verified against the real codicon font at non-100% UI scale.
    await tester.runAsync(() async {
      final bytes = File('assets/codicons/codicon.ttf').readAsBytesSync();
      final loader = FontLoader('codicon')
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    });
    CodeFont.uiScale.value = 90;
    addTearDown(() => CodeFont.uiScale.value = 100);
    tester.view.physicalSize = const Size(2800, 1800);
    tester.view.devicePixelRatio = 2.0;
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Codicons.layoutSidebarLeft));
    await tester.pumpAndSettle();

    Future<List<int>> captureIconRows() async {
      final boundary = tester.renderObject(
        find.byType(RepaintBoundary).first,
      ) as RenderRepaintBoundary;
      final rows = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final rgba = data!.buffer.asUint8List();
        final w = image.width;
        final out = <int>[];
        for (var y = 0; y < 54; y++) {
          var rowSum = 0;
          for (var x = 150; x < 200; x++) {
            rowSum += rgba[(y * w + x) * 4];
          }
          out.add(rowSum);
        }
        image.dispose();
        return out;
      });
      return rows!;
    }

    final wsBtn = tester.getRect(find.byType(IdeActionButton).first);
    final wsRows = await captureIconRows();

    final ws = tester.widget<BaoCodeApp>(find.byType(BaoCodeApp)).workspace!;
    ws.layout = WorkspaceLayout.ide;
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(IdeLayoutToggle),
        matching: find.byIcon(Codicons.layoutSidebarLeft),
      ),
    );
    await tester.pumpAndSettle();
    final ideBtn = tester.getRect(
      find.descendant(
        of: find.byType(IdeLayoutToggle).first,
        matching: find.byType(IdeActionButton),
      ),
    );
    final ideRows = await captureIconRows();
    expect(wsBtn, ideBtn);
    expect(wsRows, ideRows);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('About shows the app icon and the version this build is', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAboutBaoCode(context),
            child: const Text('About'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    // version.dart's, which tool/bump_version.dart keeps with pubspec.yaml.
    expect(find.text(currentAppVersion.marketing), findsOneWidget);
    final icon = tester.widget<Image>(find.byType(Image));
    expect((icon.image as AssetImage).assetName, aboutIconAsset);
    expect(File(aboutIconAsset).existsSync(), isTrue);
  });

  testWidgets('disposing an open HeaderMenuBar unregisters its popover '
      'without throwing when another popover opens', (tester) async {
    FloatingRegistry.reset();
    addTearDown(FloatingRegistry.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: HeaderMenuBar(
            items: (menu) => [HeaderMenuItem('Action', onSelected: () {})],
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('File'));
    await tester.pump();
    expect(FloatingRegistry.isPopoverOpen, isTrue);

    // Unmount while the menu is still open (e.g., IDE window closed).
    await tester.pumpWidget(const SizedBox.shrink());
    expect(FloatingRegistry.isPopoverOpen, isFalse);

    // Opening another popover afterwards must not call setState on the
    // disposed HeaderMenuBar state.
    final other = Object();
    var dismissed = false;
    FloatingRegistry.openPopover(other, () => dismissed = true);
    expect(FloatingRegistry.isPopoverOpen, isTrue);
    expect(dismissed, isFalse);
    FloatingRegistry.closePopover(other);
  });

  testWidgets(
    'Windows wide and narrow (480px/520px) headers lay out without overflow and exclude nav and bookmark from hit-test',
    (tester) async {
      final (workspace, calls) = await pumpWindowsApp(tester);
      final header = find.byType(WindowHeader);

      List<Rect> reportedControls() {
        final report = calls.lastWhere(
          (call) => call.method == 'setHitTestAreas',
        );
        return [
          for (final c in (report.arguments as Map)['controls'] as List)
            Rect.fromLTWH(
              (c as Map)['left'] as double,
              c['top'] as double,
              c['width'] as double,
              c['height'] as double,
            ),
        ];
      }

      // Wide (1400px): IdeCommandCenter (containing back/forward) is reported.
      final wideCenter = tester.getRect(
        find.descendant(of: header, matching: find.byType(IdeCommandCenter)),
      );
      expect(reportedControls(), contains(rectMoreOrLessEquals(wideCenter)));

      // Narrow (520px and 480px): nav, compact OpenInEditorButton, bookmark,
      // and readable conversation title fit with zero overflow and report
      // hit-test exclusion rects.
      for (final width in [520.0, 480.0]) {
        tester.view.physicalSize = Size(width, 760);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        final titleFinder = find.descendant(
          of: header,
          matching: find.text(workspace.current!.title),
        );
        expect(titleFinder, findsOneWidget);
        expect(tester.getSize(titleFinder).width, greaterThan(40));

        final navFinder = find.descendant(
          of: header,
          matching: find.byType(IdeNavigationButtons),
        );
        final bookmarkFinder = find.descendant(
          of: header,
          matching: find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key as ValueKey<String>).value.startsWith(
                  'chat-bookmark-button-',
                ),
          ),
        );
        expect(navFinder, findsOneWidget);
        expect(bookmarkFinder, findsOneWidget);

        final navRect = tester.getRect(navFinder);
        final bookmarkRect = tester.getRect(bookmarkFinder);
        final controls = reportedControls();
        expect(controls, contains(rectMoreOrLessEquals(navRect)));
        expect(
          controls.any(
            (c) =>
                c.contains(bookmarkRect.topLeft) &&
                c.contains(bookmarkRect.bottomRight - const Offset(0.5, 0.5)),
          ),
          isTrue,
        );
      }
    },
    variant: _windows,
  );
}
