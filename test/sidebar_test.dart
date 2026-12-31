import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as paths;
import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/chat/composer/file_drop.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/chat/widgets/hover_scroll_text.dart';
import 'package:baocode/chat/widgets/inline_rename_field.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/ide/ide_command_center.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_commands.dart' show ideUsesMacKeys;
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/keybindings/keybinding_service.dart';
import 'package:bao_editor/monaco/flutter/keybinding_entry.dart';
import 'package:baocode/main.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/search/search_palette.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_times.dart';
import 'package:baocode/theme/code_font.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/svg_icons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/agent_title.dart' show AgentTitler;
import 'package:baocode/workspace/chat_grid_view.dart';
import 'package:baocode/workspace/chat_drag.dart';
import 'package:baocode/workspace/editor_launcher.dart';
import 'package:baocode/workspace/open_in_editor_button.dart';
import 'package:baocode/workspace/pin_window_button.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';

Future<Workspace> pumpApp(WidgetTester tester, {double width = 1400}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final workspace = Workspace.mock();
  await tester.pumpWidget(BaoCodeApp(workspace: workspace));
  await tester.pump();
  return workspace;
}

Finder inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

Future<void> dropAt(
  Offset position,
  List<ComposerFile> files, {
  Offset? hover,
}) async {
  Future<Object?> send(String method, Offset at) => FileDrops.handle(
    MethodCall(method, {
      'x': at.dx,
      'y': at.dy,
      'files': [
        for (final file in files)
          {'path': file.path, 'directory': file.directory},
      ],
    }),
  );
  if (hover != null) expect(await send('dragUpdate', hover), isTrue);
  expect(await send('drop', position), isTrue);
}

List<List<ComposerFile>> recordWindowDrops() {
  final previous = FileDrops.unhandledDropOf(0);
  addTearDown(() => FileDrops.setUnhandledDrop(0, previous));
  final drops = <List<ComposerFile>>[];
  FileDrops.setUnhandledDrop(0, (files) {
    drops.add(files);
    return true;
  });
  return drops;
}

String chatTitle(WidgetTester tester) =>
    tester.widget<ChatScreen>(find.byType(ChatScreen)).title;

AgentThread threadNamed(Workspace workspace, String title) =>
    workspace.threads.firstWhere((thread) => thread.title == title);

/// Sessions Claude Code (the mock) keeps, in their projects.
class KeptCatalog implements SessionCatalog {
  KeptCatalog(this.records);

  final List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final path in {for (final record in records) record.cwd})
      ProjectRecord(
        path: path,
        sessions: [
          for (final record in records)
            if (record.cwd == path) record,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}

/// A session titled `Chat <id>`, last active [minutesAgo].
SessionRecord kept(String id, String cwd, int minutesAgo) => SessionRecord(
  id: id,
  title: 'Chat $id',
  updatedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)),
  cwd: cwd,
);

/// The app over the sessions [catalog] keeps, loaded.
Future<Workspace> pumpKept(
  WidgetTester tester,
  KeptCatalog catalog, {
  PreferenceStore? preferences,
  AgentTitler? titler,
  Future<List<Map<String, Object?>>> Function(SessionRecord)? readHistory,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late final KernelDescriptor claude;
  claude = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    catalog: catalog,
    create: (context) => ClaudeCodeKernel(
      claude,
      context,
      start: MockClaudeCodeTransport.start,
      readHistory: readHistory,
    ),
  );
  final workspace = Workspace(
    kernels: [claude],
    preferences: preferences,
    titler: titler,
  );
  await tester.pumpWidget(BaoCodeApp(workspace: workspace));
  await tester.runAsync(workspace.load);
  await tester.pump();
  return workspace;
}

AgentThread keptThread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((thread) => thread.record?.id == id);

Future<void> clickChat(
  WidgetTester tester,
  String title, {
  LogicalKeyboardKey? holding,
}) async {
  if (holding != null) await tester.sendKeyDownEvent(holding);
  await tester.tap(inSidebar(find.text(title)));
  if (holding != null) await tester.sendKeyUpEvent(holding);
  await tester.pump();
}

LogicalKeyboardKey get multiSelectKey => ideUsesMacKeys
    ? LogicalKeyboardKey.metaLeft
    : LogicalKeyboardKey.controlLeft;

double top(WidgetTester tester, String text) =>
    tester.getTopLeft(inSidebar(find.text(text))).dy;

/// Drags with the mouse from [from] to where [to] is once the drag has
/// begun (the place to pin shows then), a few steps on the way.
Future<void> mouseDrag(
  WidgetTester tester,
  Offset from,
  Offset Function() to,
) async {
  final gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.moveBy(const Offset(0, -8));
  await tester.pump();
  from = from + const Offset(0, -8);
  final end = to();
  for (var i = 1; i <= 5; i++) {
    await gesture.moveTo(Offset.lerp(from, end, i / 5)!);
    await tester.pump();
  }
  await gesture.up();
  await tester.pump();
}

/// Right clicks [label] in the sidebar and picks [item] from its menu.
Future<void> pickFromMenu(
  WidgetTester tester,
  String label,
  String item,
) async {
  await tester.tap(inSidebar(find.text(label)), buttons: kSecondaryButton);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text(item));
  await tester.pump(const Duration(milliseconds: 300));
}

/// Runs the mock script until it asks its question.
Future<void> runUntilQuestion(WidgetTester tester, ChatSession session) async {
  for (var i = 0; i < 400 && session.pendingInteraction == null; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(session.pendingInteraction, isNotNull);
}

void main() {
  testWidgets('folder tree places a workspace beside its member project', (
    tester,
  ) async {
    final parent = paths.absolute('work', 'alpha');
    final member = paths.join(parent, 'client');
    final other = paths.absolute('work', 'beta');
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a', member, 1), kept('b', other, 2)]),
      preferences: MemoryPreferenceStore({
        'workspaces': [
          {
            'id': 'single',
            'name': 'Client workspace',
            'path': paths.absolute('storage', 'single'),
            'folders': [member],
          },
          {
            'id': 'multi',
            'name': 'Combined workspace',
            'path': paths.absolute('storage', 'multi'),
            'folders': [member, other],
          },
        ],
      }),
    );
    workspace.sidebarGrouping = 'folders';
    await tester.pump();
    Finder label(String name) => inSidebar(find.text(name));
    expect(label('Client workspace'), findsOneWidget);
    expect(label('client'), findsOneWidget);
    expect(label('alpha'), findsOneWidget);
    await tester.tap(label('alpha'));
    await tester.pump();
    expect(label('Client workspace'), findsNothing);
    expect(label('client'), findsNothing);
    expect(label('Combined workspace'), findsOneWidget);
    expect(label('beta'), findsOneWidget);
    await tester.tap(label('alpha'));
    await tester.pump();
    expect(label('Client workspace'), findsOneWidget);
    expect(label('Chat a'), findsOneWidget);
  });

  testWidgets('folder tree folds paths and retains nested project chats', (
    tester,
  ) async {
    final root = paths.absolute('work', 'alpha');
    final client = paths.join(root, 'client');
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a', paths.join(client, 'one'), 1),
        kept('b', paths.join(client, 'two'), 2),
        kept('c', client, 3),
        kept('d', paths.join(root, 'server'), 4),
        kept('e', paths.absolute('work', 'beta'), 5),
      ]),
    );
    workspace.sidebarGrouping = 'folders';
    await tester.pump();
    Finder label(String text) => inSidebar(find.text(text));
    expect(label('alpha'), findsOneWidget);
    expect(label('client'), findsOneWidget);
    expect(
      tester.getTopLeft(label('one')).dx,
      greaterThan(tester.getTopLeft(label('client')).dx),
    );
    await tester.tap(label('client'));
    await tester.pump();
    expect(label('two'), findsNothing);
    expect(label('server'), findsOneWidget);
    await tester.tap(label('alpha'));
    await tester.pump();
    expect(label('client'), findsNothing);
    expect(label('beta'), findsOneWidget);
    await tester.tap(label('alpha'));
    await tester.pump();
    expect(label('one'), findsNothing);
    await tester.tap(label('client'));
    await tester.pump();
    expect(label('Chat a'), findsOneWidget);
    workspace.sidebarGrouping = 'project';
    await tester.pump();
    expect(label('alpha'), findsNothing);
    expect(label('two'), findsOneWidget);
  });

  testWidgets('folder tree filters visibleThreads when parent folder folds', (
    tester,
  ) async {
    final root = paths.absolute('work', 'alpha');
    final client = paths.join(root, 'client');
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a', paths.join(client, 'one'), 1),
        kept('b', paths.join(client, 'two'), 2),
        kept('c', paths.absolute('work', 'beta'), 3),
      ]),
    );
    workspace.sidebarGrouping = 'folders';
    await tester.pump();
    List<String?> visibleIds() => tester
        .widget<Sidebar>(find.byType(Sidebar))
        .link!
        .visibleThreads!
        .map((thread) => thread.record?.id)
        .toList();
    expect(visibleIds(), containsAll(['a', 'b', 'c']));
    await tester.tap(inSidebar(find.text('client')));
    await tester.pump();
    expect(visibleIds(), isNot(contains('a')));
    expect(visibleIds(), isNot(contains('b')));
    expect(visibleIds(), contains('c'));
    await tester.tap(inSidebar(find.text('client')));
    await tester.pump();
    expect(visibleIds(), containsAll(['a', 'b', 'c']));
    await tester.tap(inSidebar(find.text('work')));
    await tester.pump();
    expect(visibleIds(), isNot(contains('a')));
    expect(visibleIds(), isNot(contains('b')));
    expect(visibleIds(), isNot(contains('c')));
    await tester.tap(inSidebar(find.text('work')));
    await tester.pump();
    expect(visibleIds(), containsAll(['a', 'b', 'c']));
  });

  testWidgets(
    'folder tree header aggregates counts, statuses, located highlight, '
    'hover feedback, and path tooltip',
    (tester) async {
      final root = paths.absolute('work', 'alpha');
      final one = paths.join(root, 'one');
      final two = paths.join(root, 'two');
      final other = paths.absolute('work', 'beta');
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          kept('a', one, 1),
          kept('b', one, 2),
          kept('c', two, 3),
          kept('d', other, 4),
        ]),
      );
      workspace.sidebarGrouping = 'folders';
      workspace.select(keptThread(workspace, 'b'));
      await tester.pumpAndSettle();

      final alphaLabel = inSidebar(find.text('alpha'));
      final alphaSurface = find.ancestor(
        of: alphaLabel,
        matching: find.byType(OpticalControlSurface),
      );
      expect(
        tester.widget<OpticalControlSurface>(alphaSurface).enabled,
        isTrue,
      );

      // Hover feedback + full path tooltip.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(alphaLabel));
      await tester.pump(ideHoverDelay + const Duration(milliseconds: 150));
      expect(
        tester.widget<OpticalControlSurface>(alphaSurface).hovered,
        isTrue,
      );
      expect(find.text(root), findsOneWidget);
      await mouse.removePointer();
      await tester.pump();

      // Start a descendant running and fold alpha.
      final threadC = keptThread(workspace, 'c');
      threadC.session.send(const ComposerMessage(text: 'working'));
      await tester.pump();
      expect(threadC.shownStatus, ThreadStatus.running);
      await tester.tap(alphaLabel);
      await tester.pump();

      final alphaHeader = find.ancestor(
        of: alphaLabel,
        matching: find.byType(OpticalControlSurface),
      );
      expect(
        find.descendant(of: alphaHeader, matching: find.text('3')),
        findsOneWidget,
      );
      expect(
        tester.widget<OpticalControlSurface>(alphaHeader).selected,
        isTrue,
      );
      expect(
        find.descendant(
          of: alphaHeader,
          matching: find.byType(StatusIndicator),
        ),
        findsOneWidget,
      );
      threadC.session.stop();
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets('folder tree aligns selection slide with indented rows', (
    tester,
  ) async {
    final root = paths.absolute('work', 'alpha');
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a', paths.join(root, 'one'), 1),
        kept('b', paths.join(root, 'two'), 2),
        kept('c', paths.absolute('work', 'beta'), 3),
      ]),
    );
    workspace.sidebarGrouping = 'folders';
    await tester.pumpAndSettle();

    Finder rowOf(String title) => find.ancestor(
      of: inSidebar(find.text(title)),
      matching: find.byType(IdeListRow),
    );
    final slideFill = inSidebar(
      find.byKey(const ValueKey('sidebar.selectionSlide.fill')),
    );

    await tester.tap(inSidebar(find.text('Chat a')));
    await tester.pumpAndSettle();
    final rectA = tester.getRect(rowOf('Chat a'));
    final rectC = tester.getRect(rowOf('Chat c'));
    expect(rectA.left, greaterThan(rectC.left));

    // Slide from indented Chat a to outer Chat c starts aligned with Chat a.
    await tester.tap(inSidebar(find.text('Chat c')));
    await tester.pump();
    final slideRect = tester.getRect(slideFill);
    expect(slideRect.left, closeTo(rectA.left, 0.5));
    expect(slideRect.right, closeTo(rectA.right, 0.5));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final midRect = tester.getRect(slideFill);
    expect(midRect.left, lessThan(slideRect.left - 0.5));
    expect(midRect.left, greaterThan(rectC.left + 0.5));

    await tester.pumpAndSettle();
    expect(slideFill, findsNothing);
  });

  testWidgets('folder tree normalizes Windows separators and drive casing', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a', r'c:/work/alpha/one', 1),
        kept('b', r'C:\work\alpha\two', 2),
        kept('c', r'c:\work/beta', 3),
      ]),
    );
    workspace.sidebarGrouping = 'folders';
    await tester.pump();

    Finder label(String text) => inSidebar(find.text(text));
    expect(label('alpha'), findsOneWidget);
    expect(label('one'), findsOneWidget);
    expect(label(Project.at(r'C:\work\alpha\two').name), findsOneWidget);
    expect(label('beta'), findsOneWidget);
    double left(String name) => tester.getTopLeft(label(name)).dx;
    expect(left('alpha'), left('beta'));
    expect(left('one'), greaterThan(left('alpha')));
    expect(
      tester.widget<Text>(label('alpha')).style,
      tester.widget<Text>(label('beta')).style,
    );

    await tester.tap(label('alpha'));
    await tester.pump();
    expect(left('alpha'), left('beta'));
    expect(label('one'), findsNothing);
    expect(label(Project.at(r'C:\work\alpha\two').name), findsNothing);
    expect(label('beta'), findsOneWidget);
    expect(
      workspace.isCollapsed(Workspace.folderGroup(r'c:/work/alpha/')),
      isTrue,
    );
    expect(
      workspace.isCollapsed(Workspace.folderGroup(r'C:\work\alpha')),
      isTrue,
    );
  });

  testWidgets('folder tree aggregates child project summary on parent project '
      'fold', (tester) async {
    final parent = paths.absolute('work', 'alpha');
    final child = paths.join(parent, 'client');
    final other = paths.absolute('work', 'beta');
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('own', parent, 1),
        kept('c1', child, 2),
        kept('c2', child, 3),
        kept('b', other, 4),
      ]),
    );
    workspace.sidebarGrouping = 'folders';
    // Current session lives inside the nested child project.
    workspace.select(keptThread(workspace, 'c1'));
    await tester.pumpAndSettle();

    // Start another descendant thread running.
    final threadC2 = keptThread(workspace, 'c2');
    threadC2.session.send(const ComposerMessage(text: 'working'));
    await tester.pump();
    expect(threadC2.shownStatus, ThreadStatus.running);

    final parentLabel = inSidebar(find.text('alpha'));
    await tester.tap(parentLabel);
    await tester.pump();

    expect(inSidebar(find.text('client')), findsNothing);
    expect(inSidebar(find.text('Chat own')), findsNothing);
    expect(inSidebar(find.text('Chat c1')), findsNothing);
    final parentHeader = find.ancestor(
      of: parentLabel,
      matching: find.byType(OpticalControlSurface),
    );
    // Count includes own (1) + child project (2) = 3.
    expect(
      find.descendant(of: parentHeader, matching: find.text('3')),
      findsOneWidget,
    );
    expect(tester.widget<OpticalControlSurface>(parentHeader).selected, isTrue);
    expect(
      find.descendant(of: parentHeader, matching: find.byType(StatusIndicator)),
      findsOneWidget,
    );

    threadC2.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('prunes stale folder collapsed keys on refresh', (tester) async {
    final keepRoot = paths.absolute('work', 'alpha');
    final keepMember = paths.join(keepRoot, 'one');
    final keepSibling = paths.join(keepRoot, 'two');
    final staleFolder = Workspace.folderGroup(paths.absolute('work', 'gone'));
    final legacyWindows = 'folder:c:/work/alpha';
    final keepFolder = Workspace.folderGroup(keepRoot);
    final store = MemoryPreferenceStore({
      'sidebar': {
        'collapsed': [keepFolder, staleFolder, legacyWindows],
      },
    });
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a', keepMember, 1), kept('b', keepSibling, 2)]),
      preferences: store,
    );
    expect(workspace.isCollapsed(keepFolder), isTrue);
    expect(workspace.isCollapsed(staleFolder), isFalse);
    expect(workspace.isCollapsed(legacyWindows), isFalse);
  });

  testWidgets('lists agents by project and opens the one clicked', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    expect(inSidebar(find.text('baocode')), findsOneWidget);
    expect(inSidebar(find.text('cursor-docs')), findsOneWidget);
    expect(inSidebar(find.text('api-gateway')), findsOneWidget);
    // Pinned agents sit above the projects.
    expect(inSidebar(find.text('Pinned')), findsOneWidget);
    expect(
      tester.getTopLeft(inSidebar(find.text('Pinned'))).dy,
      lessThan(tester.getTopLeft(inSidebar(find.text('baocode'))).dy),
    );
    expect(chatTitle(tester), 'Optimize virtual list scrolling');

    await tester.tap(inSidebar(find.textContaining('Rate limit per API key')));
    await tester.pump();
    expect(chatTitle(tester), 'Rate limit per API key');
    expect(workspace.selected.title, 'Rate limit per API key');

    // Collapsing a project hides its agents and shows how many there are.
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(
      inSidebar(find.textContaining('Rate limit per API key')),
      findsNothing,
    );
    expect(inSidebar(find.text('3')), findsOneWidget);
  });

  testWidgets('New Chat takes a folder only when it opens a local project', (
    tester,
  ) async {
    final workspace = await pumpKept(tester, KeptCatalog([]));
    final drops = recordWindowDrops();
    final folder = ComposerFile(paths.absolute('drop-first'), directory: true);
    Offset button() => tester.getCenter(inSidebar(find.text('New Chat')));

    await dropAt(button(), [folder]);
    await tester.pump();
    expect(workspace.projects.single.path, folder.path);
    expect(workspace.threads, isEmpty);
    expect(drops, isEmpty);

    final other = ComposerFile(paths.absolute('drop-other'), directory: true);
    await dropAt(button(), [other]);
    expect(drops, [
      [other],
    ]);
    expect(workspace.projects.single.path, folder.path);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'the project list adds distinct folders without switching chats',
    (tester) async {
      final workspace = await pumpApp(tester);
      final drops = recordWindowDrops();
      final current = workspace.selected;
      final threads = workspace.threads;
      final before = workspace.projects.map((project) => project.path);
      final a = paths.absolute('drop-a');
      final b = paths.absolute('drop-b');

      await dropAt(tester.getCenter(inSidebar(find.text('baocode'))), [
        ComposerFile(paths.join(a, 'child', '..'), directory: true),
        ComposerFile(b, directory: true),
        ComposerFile(a, directory: true),
      ]);
      await tester.pump();
      await dropAt(tester.getCenter(inSidebar(find.text('drop-a'))), [
        ComposerFile(paths.join(a, '.'), directory: true),
      ]);
      await tester.pump();

      expect(
        workspace.projects.map((project) => project.path),
        unorderedEquals([...before, a, b]),
      );
      expect(inSidebar(find.text('drop-a')), findsOneWidget);
      expect(inSidebar(find.text('drop-b')), findsOneWidget);
      expect(drops, isEmpty);
      expect(workspace.threads, threads);
      expect(workspace.current, same(current));
      expect(workspace.layout, WorkspaceLayout.chat);
      expect(chatTitle(tester), current.title);
    },
  );

  testWidgets('project rows forward only files to the window in drop order', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final drops = recordWindowDrops();
    final before = workspace.projects.map((project) => project.path);
    final first = ComposerFile(paths.absolute('first.txt'));
    final second = ComposerFile(paths.absolute('second.txt'));
    final folder = ComposerFile(paths.absolute('drop-mixed'), directory: true);
    Offset row() => tester.getCenter(inSidebar(find.text('baocode')));

    await dropAt(row(), [first, folder, second]);
    await tester.pump();
    expect(
      workspace.projects.map((project) => project.path),
      unorderedEquals([...before, folder.path]),
    );
    expect(drops, [
      [first, second],
    ]);
    final projects = workspace.projects;
    await dropAt(row(), [second]);
    await tester.pump();
    expect(drops, [
      [first, second],
      [second],
    ]);
    expect(workspace.projects, projects);
  });

  testWidgets('only the project list takes folders, including blank space', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1)]),
    );
    final drops = recordWindowDrops();
    final folder = ComposerFile(paths.absolute('drop-blank'), directory: true);
    final list = tester.getRect(inSidebar(find.byType(ListView)));
    await dropAt(list.bottomCenter - const Offset(0, 24), [folder]);
    await tester.pump();
    expect(inSidebar(find.text('drop-blank')), findsOneWidget);
    expect(drops, isEmpty);

    final projects = workspace.projects;
    final outside = ComposerFile(
      paths.absolute('drop-outside'),
      directory: true,
    );
    // The last drag update was over the list, but release is outside it.
    await dropAt(
      tester.getCenter(inSidebar(find.bySemanticsLabel('By project'))),
      [outside],
      hover: tester.getCenter(inSidebar(find.text('drop-blank'))),
    );
    await tester.pump();
    expect(drops, [
      [outside],
    ]);

    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    await dropAt(list.center, [outside]);
    expect(drops, [
      [outside],
      [outside],
    ]);
    expect(workspace.projects, projects);

    workspace.sidebarGrouping = SidebarGrouping.folders.name;
    await tester.pump();
    await dropAt(list.center, [outside]);
    await tester.pump();
    expect(
      workspace.projects.map((project) => project.path),
      contains(outside.path),
    );
    expect(drops, hasLength(2));
  });

  testWidgets('dropping a hidden project restores it; hiding skips it', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1), kept('b1', '/work/b', 2)]),
    );
    final drops = recordWindowDrops();
    final a = workspace.projects.firstWhere((p) => p.path == '/work/a');
    final b = workspace.projects.firstWhere((p) => p.path == '/work/b');
    final list = tester.getRect(inSidebar(find.byType(ListView)));

    workspace.hideProject(a);
    await tester.pump();
    expect(inSidebar(find.text('a')), findsNothing);

    await dropAt(list.center, [const ComposerFile('/work/a', directory: true)]);
    await tester.pump();
    expect(workspace.isHidden(a), isFalse);
    expect(inSidebar(find.text('a')), findsOneWidget);
    expect(drops, isEmpty);

    // While a project is in its delayed-hide window, dropping it is skipped.
    final cancel = workspace.hideProjectLater(b);
    await tester.pump();
    expect(workspace.isHidden(b), isTrue);
    await dropAt(list.center, [const ComposerFile('/work/b', directory: true)]);
    await tester.pump();
    expect(workspace.isHidden(b), isTrue);
    expect(inSidebar(find.text('b')), findsNothing);
    cancel();
    await tester.pump();
    expect(workspace.isHidden(b), isFalse);
  });

  testWidgets('dropping multiple new folders preserves drop order and drive', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1)]),
    );
    final first = paths.absolute('drop-first-order');
    final second = paths.absolute('drop-second-order');
    final list = tester.getRect(inSidebar(find.byType(ListView)));

    await dropAt(list.center, [
      ComposerFile(first, directory: true),
      ComposerFile(second, directory: true),
      ComposerFile(first, directory: true),
    ]);
    await tester.pump();

    final projectPaths = workspace.projects.map((p) => p.path).toList();
    expect(projectPaths.take(2), [first, second]);

    workspace.addProjectFolders([r'c:\work\win-proj']);
    expect(workspace.projects.first.path, r'C:\work\win-proj');
  });

  testWidgets('dropping an app folder neither lists nor persists it', (
    tester,
  ) async {
    final store = MemoryPreferenceStore();
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1)]),
      preferences: store,
    );
    final appRoot = paths.absolute('app-internal-root');
    final botDir = paths.join(appRoot, 'bots', 'helper');
    workspace.appFolderRoot = appRoot;
    final drops = recordWindowDrops();
    final list = tester.getRect(inSidebar(find.byType(ListView)));

    await dropAt(list.center, [
      ComposerFile(appRoot, directory: true),
      ComposerFile(botDir, directory: true),
    ]);
    await tester.pump();

    expect(
      workspace.projects.map((p) => p.path),
      isNot(anyOf(contains(appRoot), contains(botDir))),
    );
    final sidebar = store.preferences['sidebar'] as Map<String, Object?>?;
    final folders = (sidebar?['folders'] as List<Object?>?) ?? const [];
    expect(folders, isNot(anyOf(contains(appRoot), contains(botDir))));
    expect(drops, isEmpty);
  });

  testWidgets('SSH host view forwards dropped local folders to the window', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1)]),
    );
    final list = tester.getRect(inSidebar(find.byType(ListView)));
    workspace.addSshHost('devbox');
    workspace.sidebarHost = 'devbox';
    await tester.pump();
    expect(workspace.listsHost(null), isFalse);
    expect(inSidebar(find.byType(FileDropRegion)), findsNothing);

    final drops = recordWindowDrops();
    final folder = ComposerFile(paths.absolute('drop-remote'), directory: true);
    final before = workspace.projects.map((p) => p.path).toList();

    await dropAt(list.center, [folder]);
    await tester.pump();

    expect(drops, [
      [folder],
    ]);
    expect(workspace.projects.map((p) => p.path).toList(), before);
  });

  testWidgets('enabled New Chat folder drop overlay lets taps pass through', (
    tester,
  ) async {
    const windowChannel = MethodChannel('baocode/window');
    var picked = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          if (call.method == 'pickDirectory') {
            picked++;
            return null;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowChannel, null),
    );

    final empty = await pumpKept(tester, KeptCatalog([]));
    expect(empty.sidebarProjectsHere, isEmpty);
    expect(inSidebar(find.byType(FileDropRegion)), findsWidgets);

    await tester.tap(inSidebar(find.text('New Chat')));
    await tester.pump();
    expect(picked, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'enabled list folder drop overlay lets project taps pass through',
    (tester) async {
      await pumpKept(
        tester,
        KeptCatalog([kept('a1', '/work/a', 1), kept('b1', '/work/b', 2)]),
      );
      expect(inSidebar(find.byType(FileDropRegion)), findsOneWidget);
      expect(inSidebar(find.text('Chat a1')), findsOneWidget);

      await tester.tap(inSidebar(find.text('a')));
      await tester.pump();
      expect(inSidebar(find.text('Chat a1')), findsNothing);

      await tester.tap(inSidebar(find.text('a')));
      await tester.pump();
      expect(inSidebar(find.text('Chat a1')), findsOneWidget);
    },
  );

  testWidgets('folder drop highlight shows on drag over and clears on exit', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/work/a', 1)]),
    );
    final list = tester.getRect(inSidebar(find.byType(ListView)));
    final folder = ComposerFile(paths.absolute('drop-hover'), directory: true);
    Finder dropHighlight() => inSidebar(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border is Border &&
            (widget.decoration as BoxDecoration).color != null,
      ),
    );
    final baseCount = tester.widgetList(dropHighlight()).length;

    await FileDrops.handle(
      MethodCall('dragUpdate', {
        'x': list.center.dx,
        'y': list.center.dy,
        'files': [
          {'path': folder.path, 'directory': true},
        ],
      }),
    );
    await tester.pump();
    expect(tester.widgetList(dropHighlight()).length, baseCount + 1);

    await FileDrops.handle(const MethodCall('dragExit'));
    await tester.pump();
    expect(tester.widgetList(dropHighlight()).length, baseCount);

    // Highlight also clears when the target becomes disabled mid-drag.
    await FileDrops.handle(
      MethodCall('dragUpdate', {
        'x': list.center.dx,
        'y': list.center.dy,
        'files': [
          {'path': folder.path, 'directory': true},
        ],
      }),
    );
    await tester.pump();
    expect(tester.widgetList(dropHighlight()).length, baseCount + 1);

    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    expect(tester.widgetList(dropHighlight()).length, baseCount);
  });

  testWidgets('typed in the focused list, speed search finds a project; '
      "typed in the chat, the pointer over the list, it is the chat's", (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    Text header() => tester.widget<Text>(inSidebar(find.text('api-gateway')));
    bool highlighted() => (header().textSpan! as TextSpan).children != null;
    Future<void> type(String keys) async {
      for (final key in keys.split('')) {
        await tester.sendKeyEvent(switch (key) {
          'g' => LogicalKeyboardKey.keyG,
          'w' => LogicalKeyboardKey.keyW,
          _ => throw ArgumentError(key),
        });
        await tester.pump();
      }
    }

    // The chat's input has the keys: the pointer moved over the sidebar,
    // what is typed is still the chat's.
    final input = FocusManager.instance.primaryFocus;
    expect(input?.debugLabel, 'Composer');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(900, 450));
    await tester.pump();
    await mouse.moveTo(tester.getCenter(inSidebar(find.text('baocode'))));
    await tester.pump();
    await type('g');
    expect(inSidebar(find.text('g')), findsNothing);
    expect(FocusManager.instance.primaryFocus, input);

    // A project clicked (folded, to be unfolded once found): the list has
    // the keys, and what is typed searches.
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(
      inSidebar(find.textContaining('Rate limit per API key')),
      findsNothing,
    );
    await type('gw');
    expect(inSidebar(find.text('gw')), findsOneWidget);
    expect(highlighted(), isTrue);
    // Only the projects it matches are listed.
    expect(inSidebar(find.text('baocode')), findsNothing);
    expect(inSidebar(find.text('cursor-docs')), findsNothing);
    expect(inSidebar(find.text('Pinned')), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(inSidebar(find.text('gw')), findsNothing);
    expect(highlighted(), isFalse);
    expect(inSidebar(find.text('baocode')), findsOneWidget);
    expect(inSidebar(find.text('Pinned')), findsOneWidget);

    // Deleted back to nothing, the list is as it was.
    await type('gw');
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
    }
    expect(inSidebar(find.text('baocode')), findsOneWidget);
    expect(inSidebar(find.text('g')), findsNothing);
    await type('gw');
    expect(inSidebar(find.text('baocode')), findsNothing);

    // Enter goes into it, unfolded, its first agent focused; Enter again
    // opens that one.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(inSidebar(find.text('gw')), findsNothing);
    expect(
      inSidebar(find.textContaining('Rate limit per API key')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(workspace.selected.project.name, 'api-gateway');
  });

  testWidgets('a new agent is named by its first message', (tester) async {
    final workspace = await pumpApp(tester);
    await tester.tap(inSidebar(find.text('New Chat')));
    await tester.pump();
    final thread = workspace.selected;
    expect(thread.project.name, 'baocode');
    expect(chatTitle(tester), 'New Chat');

    // Asking again reuses the untouched one.
    await tester.tap(inSidebar(find.text('New Chat')).first);
    await tester.pump();
    expect(workspace.threads.where((t) => t.title == 'New Chat'), hasLength(1));

    thread.session.send(const ComposerMessage(text: '整理一下测试\n第二行'));
    await tester.pump();
    expect(chatTitle(tester), '整理一下测试');
    expect(inSidebar(find.byType(PixelLoader)), findsOneWidget);
    thread.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('shows which background agents need attention', (tester) async {
    final workspace = await pumpApp(tester);
    final background = threadNamed(workspace, 'Rate limit per API key');
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await tester.pump();
    expect(background.status, ThreadStatus.running);

    Finder told(String label) => find.descendant(
      of: find.byType(Sidebar),
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == label,
      ),
    );
    // Folded away at work, its project's header spins as its row would.
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(told('Running 1'), findsOneWidget);
    expect(
      find.descendant(
        of: told('Running 1'),
        matching: find.byType(PixelLoader),
      ),
      findsOneWidget,
    );
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();

    await runUntilQuestion(tester, background.session);
    expect(background.status, ThreadStatus.needsInput);

    // Folded away, its project's header shows its dot, after the name.
    Finder dot() => told('Needs input 1');
    expect(dot(), findsNothing);
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(dot(), findsOneWidget);
    final name = tester.getRect(inSidebar(find.text('api-gateway')));
    final at = tester.getRect(dot());
    expect(at.left, greaterThan(name.right));
    expect(at.left - name.right, lessThan(12));
    expect(at.center.dy, moreOrLessEquals(name.center.dy, epsilon: 1));
    // The count at the end of the row; the name whole, the room between
    // them not split with it.
    expect(
      tester.getRect(find.byType(Sidebar)).right -
          tester.getRect(inSidebar(find.text('3'))).right,
      lessThan(20),
    );
    expect(
      tester
          .renderObject<RenderParagraph>(inSidebar(find.text('api-gateway')))
          .didExceedMaxLines,
      isFalse,
    );
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(dot(), findsNothing);

    // Grouped by status, it is at the top.
    await tester.tap(inSidebar(find.bySemanticsLabel('By project')));
    await tester.pump();
    await tester.tap(find.text('Status'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(inSidebar(find.text('Needs input')), findsOneWidget);
    expect(
      tester.getTopLeft(inSidebar(find.text('Needs input'))).dy,
      lessThan(tester.getTopLeft(inSidebar(find.text('Done'))).dy),
    );

    // It finishes out of view: unread until opened.
    background.session.answer(
      const QuestionAnswer([
        ['随内容自动增高，最多 8 行'],
      ]),
    );
    for (var i = 0; i < 200 && background.session.isStreaming; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(background.status, ThreadStatus.unread);
    expect(inSidebar(find.text('Unread')), findsOneWidget);
    await tester.tap(inSidebar(find.textContaining('Rate limit per API key')));
    await tester.pump();
    expect(background.status, ThreadStatus.idle);
    // Its background task settles.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('groups by date; Search finds agents in the palette', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    // The mock's times are ages back from now, so their calendar days depend
    // on the time of day: its only unpinned thread of a day ago (a day and
    // six hours) is two days ago before 6 am. One today, one yesterday.
    final now = DateTime.now();
    threadNamed(workspace, 'Rate limit per API key').updatedAt = now;
    threadNamed(workspace, 'Migrate auth middleware to JWT').updatedAt =
        DateTime(now.year, now.month, now.day - 1, 12);
    await tester.tap(inSidebar(find.bySemanticsLabel('By project')));
    await tester.pump();
    await tester.tap(find.text('Date'));
    await tester.pump(const Duration(milliseconds: 200));
    for (final label in ['Today', 'Yesterday', 'Previous 7 days', 'Older']) {
      expect(inSidebar(find.text(label)), findsOneWidget);
    }

    await tester.tap(
      find.descendant(
        of: find.byType(IdeCommandCenter),
        matching: find.text('Search'),
      ),
    );
    await tester.pumpAndSettle();
    final palette = find.byType(SearchPalette);
    Finder inPalette(Finder finder) =>
        find.descendant(of: palette, matching: finder);
    await tester.enterText(
      inPalette(find.byType(TextField)),
      'nothing like it',
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(inPalette(find.text('No results')), findsOneWidget);

    await tester.enterText(inPalette(find.byType(TextField)), 'flaky');
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      inPalette(
        find.textContaining('Flaky integration test on CI', findRichText: true),
      ),
      findsWidgets,
    );
    expect(
      inPalette(find.textContaining('Rate limit', findRichText: true)),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(palette, findsNothing);
    expect(workspace.selected.title, 'Flaky integration test on CI');
  });

  testWidgets('renames, pins, archives and deletes from the menu', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final thread = threadNamed(workspace, 'Rate limit per API key');
    Finder row() => inSidebar(find.textContaining(thread.title));

    Future<void> menu(String action) async {
      await tester.tap(row(), buttons: kSecondaryButton);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text(action));
      await tester.pump(const Duration(milliseconds: 200));
    }

    await menu('Rename');
    await tester.enterText(inSidebar(find.byType(TextField)).last, 'Throttle');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(thread.title, 'Throttle');
    expect(row(), findsOneWidget);

    await menu('Pin');
    expect(thread.pinned, isTrue);
    expect(
      tester.getTopLeft(row()).dy,
      lessThan(tester.getTopLeft(inSidebar(find.text('baocode'))).dy),
    );

    await menu('Archive');
    expect(thread.archived, isTrue);
    expect(row(), findsNothing);
    await tester.tap(inSidebar(find.text('Archived · 1')));
    await tester.pump();
    expect(row(), findsOneWidget);

    // Gone at once, deleted a moment later: called off meanwhile, nothing
    // of it changed.
    await menu('Delete');
    expect(workspace.threads, isNot(contains(thread)));
    expect(row(), findsNothing);
    expect(find.text('Deleted “Throttle”'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Undo'), findsNothing);
    expect(workspace.threads, contains(thread));
    expect(thread.archived, isTrue);
    expect(row(), findsOneWidget);

    // Left be: deleted for good.
    await menu('Delete');
    await tester.pump(Workspace.deleteDelay);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Undo'), findsNothing);
    expect(workspace.threads, isNot(contains(thread)));
    expect(row(), findsNothing);
  });

  testWidgets('the archived button\'s menu unarchives them all, or deletes '
      'them all a moment later', (tester) async {
    final workspace = await pumpApp(tester);
    final archived = workspace.threads.skip(1).take(2).toList();
    void archive() {
      for (final thread in archived) {
        workspace.setArchived(thread, true);
      }
    }

    Future<void> menu(String action) async {
      await tester.tap(
        inSidebar(find.text('Archived · 2')),
        buttons: kSecondaryButton,
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text(action));
      await tester.pump(const Duration(milliseconds: 300));
    }

    archive();
    await tester.pump();
    await menu('Unarchive All');
    expect(archived.where((thread) => thread.archived), isEmpty);
    expect(inSidebar(find.textContaining('Archived')), findsNothing);

    archive();
    await tester.pump();
    await menu('Delete All Archived');
    for (final thread in archived) {
      expect(workspace.threads, isNot(contains(thread)));
    }
    expect(workspace.threads, isNotEmpty);
    expect(inSidebar(find.textContaining('Archived')), findsNothing);
    expect(find.text('Deleted 2 agents'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(archived.every((thread) => thread.archived), isTrue);
    expect(inSidebar(find.text('Archived · 2')), findsOneWidget);
    await menu('Delete All Archived');
    await tester.pump(Workspace.deleteDelay);
    await tester.pump(const Duration(milliseconds: 300));
    for (final thread in archived) {
      expect(workspace.threads, isNot(contains(thread)));
    }
  });

  testWidgets('shown, the archived agents\' heading has the same menu, on a '
      'right click or its … button (#90)', (tester) async {
    final workspace = await pumpApp(tester);
    final archived = workspace.threads.skip(1).take(2).toList();
    final heading = inSidebar(
      find.text('${archived.first.project.name} · archived'),
    );
    Future<void> archiveAndShow() async {
      for (final thread in archived) {
        workspace.setArchived(thread, true);
      }
      await tester.pump();
      await tester.tap(inSidebar(find.text('Archived · 2')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(heading, findsOneWidget);
    }

    await archiveAndShow();
    await tester.tap(heading, buttons: kSecondaryButton);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Delete All Archived'), findsOneWidget);
    await tester.tap(find.text('Unarchive All'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(archived.where((thread) => thread.archived), isEmpty);

    // Hovered, its … button opens it too.
    await archiveAndShow();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(heading));
    await tester.pump();
    await tester.tap(inSidebar(find.byIcon(Icons.more_horiz_rounded)));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Delete All Archived'));
    await tester.pump(Workspace.deleteDelay);
    await tester.pump(const Duration(milliseconds: 300));
    for (final thread in archived) {
      expect(workspace.threads, isNot(contains(thread)));
    }
  });

  testWidgets('an agent\'s menu copies its session id, once it has one', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pickFromMenu(tester, 'Chat a2', 'Copy session ID');
    expect(copied, ['a2']);

    // A new agent has no session until its first message.
    workspace.create(project: workspace.projects.single);
    workspace.rename(workspace.selected, 'Fresh');
    await tester.pump();
    expect(workspace.selected.id, isNull);
    await tester.tap(inSidebar(find.text('Fresh')), buttons: kSecondaryButton);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Copy session ID'), findsNothing);
  });

  testWidgets('the archived agents of a project taken off the sidebar are '
      'listed', (tester) async {
    final records = [
      for (var i = 0; i < 12; i++) kept('monad$i', r'C:\monad', 60 * (i + 1)),
      kept('here0', r'C:\here', 1),
    ];
    final store = MemoryPreferenceStore({
      'sidebar': {
        'showArchived': true,
        'archived': [for (final record in records) record.id],
        // As "Remove from List" leaves a project: hidden, but its archived
        // agents are still counted by the footer.
        'hiddenProjects': {r'C:\monad': DateTime.now().toIso8601String()},
      },
    });
    final workspace = await pumpKept(
      tester,
      KeptCatalog(records),
      preferences: store,
    );
    expect(workspace.threads.where((thread) => thread.archived), hasLength(13));

    // Not listed under a project of its own, but among the archived ones,
    // under a heading of its folder, as any there.
    expect(inSidebar(find.text(r'C:\here · archived')), findsOneWidget);
    expect(inSidebar(find.text(r'C:\monad · archived')), findsOneWidget);
    expect(inSidebar(find.text('Chat here0')), findsOneWidget);
    expect(inSidebar(find.text('Chat monad0')), findsOneWidget);
    expect(inSidebar(find.text(r'C:\monad')), findsNothing);
  });

  testWidgets('shown, the archived agents are scrolled to', (tester) async {
    final workspace = await pumpApp(tester);
    // Too short for them all.
    tester.view.physicalSize = const Size(1400, 480);
    final archived = workspace.threads.skip(1).toList();
    for (final thread in archived) {
      workspace.setArchived(thread, true);
    }
    await tester.pump();
    await tester.tap(inSidebar(find.text('Archived · ${archived.length}')));
    await tester.pumpAndSettle();
    final list = tester.state<ScrollableState>(
      inSidebar(find.byType(Scrollable)).last,
    );
    expect(list.position.maxScrollExtent, greaterThan(0));
    expect(list.position.pixels, list.position.maxScrollExtent);
  });

  testWidgets('shown from the top of a long list, the archived agents are '
      'scrolled to', (tester) async {
    // Far more than shows: the archived rows are not built until scrolled to.
    final records = [
      for (var p = 0; p < 12; p++)
        for (var i = 0; i < 8; i++)
          kept('p${p}t$i', '/proj$p', 60 * (p * 8 + i + 1)),
    ];
    final store = MemoryPreferenceStore({
      'sidebar': {
        'archived': [for (var i = 0; i < 7; i++) records[i * 10].id],
      },
    });
    await pumpKept(tester, KeptCatalog(records), preferences: store);
    await tester.tap(inSidebar(find.text('Archived · 7')));
    await tester.pumpAndSettle();
    final scrollable = inSidebar(find.byType(Scrollable)).last;
    final list = tester.state<ScrollableState>(scrollable);
    expect(list.position.pixels, list.position.maxScrollExtent);
    expect(
      tester
          .getRect(scrollable)
          .contains(
            tester.getCenter(
              inSidebar(find.textContaining(' · archived')).first,
            ),
          ),
      isTrue,
    );
  });

  testWidgets('hovered, a row offers pin and archive in place of its time', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final thread = threadNamed(workspace, 'Rate limit per API key');
    Finder row() => inSidebar(find.textContaining(thread.title));
    // No kernel mark on the rows.
    expect(inSidebar(find.byIcon(thread.kernel.icon)), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    Future<void> hover() async {
      await mouse.moveTo(tester.getCenter(row()));
      await tester.pump();
    }

    expect(inSidebar(find.text('55m')), findsOneWidget);
    final titleTop = tester.getTopLeft(row()).dy;
    await hover();
    expect(tester.getTopLeft(row()).dy, titleTop);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(tester.getTopLeft(row()).dy, titleTop);
    await hover();
    expect(inSidebar(find.text('55m')), findsNothing);
    expect(inSidebar(find.byIcon(Icons.push_pin_outlined)), findsOneWidget);
    expect(inSidebar(find.byIcon(Icons.inventory_2_outlined)), findsOneWidget);
    final rowBounds = tester.getRect(
      find.ancestor(of: row(), matching: find.byType(IdeListRow)),
    );
    for (final icon in [Icons.push_pin_outlined, Icons.inventory_2_outlined]) {
      final button = find.ancestor(
        of: inSidebar(find.byIcon(icon)),
        matching: find.byType(SidebarIconButton),
      );
      final bounds = tester.getRect(button);
      expect(bounds.top, greaterThanOrEqualTo(rowBounds.top));
      expect(bounds.bottom, lessThanOrEqualTo(rowBounds.bottom));
    }

    // Pinned, it looks the same: the pin shows only on hover, filled.
    await tester.tap(inSidebar(find.byIcon(Icons.push_pin_outlined)));
    await tester.pump();
    expect(thread.pinned, isTrue);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(inSidebar(find.byIcon(Icons.push_pin)), findsNothing);
    await hover();
    expect(inSidebar(find.byIcon(Icons.push_pin)), findsOneWidget);

    await tester.tap(inSidebar(find.byIcon(Icons.inventory_2_outlined)));
    await tester.pump();
    expect(thread.archived, isTrue);
    expect(thread.pinned, isFalse);
  });

  testWidgets('with the times turned off in the settings, the rows show none', (
    tester,
  ) async {
    addTearDown(() => SidebarTimes.shown.value = true);
    await pumpApp(tester);
    expect(inSidebar(find.text('55m')), findsOneWidget);

    SidebarTimes.shown.value = false;
    await tester.pump();
    expect(inSidebar(find.text('55m')), findsNothing);

    SidebarTimes.shown.value = true;
    await tester.pump();
    expect(inSidebar(find.text('55m')), findsOneWidget);
  });

  testWidgets('a clipped mixed-language title stays on its baseline when '
      'hover actions appear', (tester) async {
    final workspace = await pumpApp(tester);
    const title = '修复侧边栏 hover 文字跳动 🧪 — a long conversation title';
    workspace.rename(threadNamed(workspace, 'Rate limit per API key'), title);
    final border = Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400);
    await tester.dragFrom(border, const Offset(-100, 0));
    await tester.pumpAndSettle();
    final label = inSidebar(find.text(title));
    double baseline() {
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final glyph = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          )
          .first;
      return paragraph.localToGlobal(Offset(0, glyph.bottom)).dy;
    }

    final before = baseline();
    final height = tester.getSize(label).height;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    for (var i = 0; i < 3; i++) {
      await mouse.moveTo(tester.getCenter(label));
      await tester.pump();
      expect(
        inSidebar(find.byIcon(Icons.inventory_2_outlined)),
        findsOneWidget,
      );
      expect(baseline(), before);
      expect(tester.getSize(label).height, height);
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(baseline(), before);
    }
  });

  testWidgets('the open chat keeps its selection outline after the list '
      'loses focus', (tester) async {
    await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final title = inSidebar(find.text('Chat a1'));
    final row = find.ancestor(of: title, matching: find.byType(IdeListRow));
    await tester.tap(title);
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(tester.widget<IdeListRow>(row).focused, isFalse);
    expect(tester.widget<IdeListRow>(row).selected, isTrue);
    final container = tester
        .widgetList<Container>(
          find.descendant(of: row, matching: find.byType(Container)),
        )
        .firstWhere((widget) => widget.decoration != null);
    final outline = container.foregroundDecoration as BoxDecoration?;
    expect(outline?.border, isNotNull);
  });

  testWidgets('the selection follows the agent opened from elsewhere, a new '
      'one too', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    IdeListRow rowOf(Finder title) => tester.widget<IdeListRow>(
      find.ancestor(of: title, matching: find.byType(IdeListRow)),
    );
    final a1 = inSidebar(find.text('Chat a1'));
    final a2 = inSidebar(find.text('Chat a2'));
    await tester.tap(a1);
    await tester.pumpAndSettle();
    expect(rowOf(a1).selected, isTrue);

    workspace.select(keptThread(workspace, 'a2'));
    await tester.pumpAndSettle();
    expect(rowOf(a1).selected, isFalse);
    expect(rowOf(a2).selected, isTrue);

    final created = workspace.create(project: workspace.selected.project);
    await tester.pumpAndSettle();
    expect(workspace.selected, same(created));
    expect(rowOf(a2).selected, isFalse);
    final rows = tester.widgetList<IdeListRow>(
      inSidebar(find.byType(IdeListRow)),
    );
    expect(rows.where((row) => row.selected), hasLength(1));
  });

  testWidgets('selected rows use the explorer colors as focus moves and '
      'Escape clears the highlight', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    final title = inSidebar(find.textContaining(RegExp(r'^Chat a1\s')));
    final row = find.ancestor(of: title, matching: find.byType(IdeListRow));
    BoxDecoration decoration() =>
        tester
                .widgetList<Container>(
                  find.descendant(of: row, matching: find.byType(Container)),
                )
                .firstWhere((widget) => widget.decoration != null)
                .decoration!
            as BoxDecoration;
    void expectForeground(Color color) {
      final text = tester.widget<Text>(title);
      expect(text.style!.color, color);
      final spans = (text.textSpan! as TextSpan).children!
          .whereType<TextSpan>();
      expect(spans.last.style!.color, color);
    }

    workspace.select(keptThread(workspace, 'a1'));
    await tester.pumpAndSettle();
    // Modifier clicks leave focus in the list.
    await tester.sendKeyDownEvent(multiSelectKey);
    await tester.tap(title);
    await tester.sendKeyUpEvent(multiSelectKey);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(tester.widget<IdeListRow>(row).focused, isTrue);
    expect(decoration().color, IdeListColors.activeSelection);
    expectForeground(IdeListColors.activeSelectionForeground);

    final listFocus = FocusManager.instance.primaryFocus!;
    listFocus.unfocus();
    await tester.pump();
    expect(tester.widget<IdeListRow>(row).focused, isFalse);
    expect(decoration().color, IdeListColors.activeSelection);
    expectForeground(IdeListColors.activeSelectionForeground);
    expect(tester.getSize(row).height, IdeListColors.rowHeight);
    expect(decoration().borderRadius, BorderRadius.circular(Islands.rowRadius));

    listFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.widget<IdeListRow>(row).selected, isFalse);
    expect(decoration().color, isNull);
    expect(
      find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Positioned && widget.left == 0 && widget.width == 2,
        ),
      ),
      findsNothing,
    );
  });

  testWidgets('high contrast themes outline the hovered row, as the IDE '
      'lists do', (tester) async {
    final themes = WorkbenchThemeService.instance;
    final before = themes.colorTheme;
    addTearDown(
      () => themes.restore(
        setting: before.settingsId,
        data: before.isLoaded ? before.toStorage() : null,
      ),
    );
    await tester.runAsync(
      () => themes.setColorTheme('Default High Contrast', preview: true),
    );
    final outline = themes.colors.get('contrastActiveBorder');
    expect(outline, isNotNull);
    final workspace = await pumpApp(tester);
    final thread = threadNamed(workspace, 'Rate limit per API key');
    Color? rowOutline() {
      final row = tester
          .widgetList<Container>(
            find.ancestor(
              of: inSidebar(find.textContaining(thread.title)),
              matching: find.byType(Container),
            ),
          )
          .firstWhere((container) => container.decoration != null);
      final decoration = row.foregroundDecoration as BoxDecoration?;
      return (decoration?.border as Border?)?.top.color;
    }

    expect(rowOutline(), isNull);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(
      location: tester.getCenter(inSidebar(find.textContaining(thread.title))),
    );
    await tester.pump();
    expect(rowOutline(), outline);
  });

  testWidgets('its icon buttons have the workbench hover, with the key that '
      'does the same', (tester) async {
    await pumpApp(tester);
    final button = find.bySemanticsLabel('Hide sidebar');
    expect(button, findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: tester.getCenter(button));
    await tester.pump();
    await tester.pump(ideHoverDelay + const Duration(milliseconds: 150));
    expect(
      find.ancestor(
        of: find.text('Hide sidebar (Ctrl+B)'),
        matching: find.byType(IdeHoverBox),
      ),
      findsOneWidget,
    );
  });

  testWidgets('deleting the open agent opens the most recent one', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final open = workspace.selected;
    workspace.delete(open);
    await tester.pump();
    expect(workspace.selected.title, 'Sticky user message on scroll');
    expect(chatTitle(tester), 'Sticky user message on scroll');
  });

  testWidgets('the sidebar at the window\'s right, as the layout has it: '
      'the conversations at its left, under the traffic lights; hidden, its '
      'toggle at their title bar\'s right', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final workspace = Workspace.mock()
      ..keepSidePanelView({'layout': ChatLayout.chatPanelSidebar.name});
    await tester.pumpWidget(BaoCodeApp(workspace: workspace));
    await tester.pump();
    final sidebar = tester.getRect(find.byType(Sidebar));
    final chat = tester.getRect(find.byType(ChatScreen));
    expect(sidebar.right, 1400);
    expect(sidebar.width, 260);
    expect(chat.right, sidebar.left);
    expect(chat.left, Islands.gap);
    IconData icon(String tooltip) => tester
        .widget<SidebarIconButton>(
          find.byWidgetPredicate(
            (widget) =>
                widget is SidebarIconButton && widget.tooltip == tooltip,
          ),
        )
        .icon;
    expect(icon('Hide sidebar'), Codicons.layoutSidebarRight);

    await tester.tap(find.bySemanticsLabel('Hide sidebar'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(ChatScreen)).right, 1400 - Islands.gap);
    expect(icon('Show sidebar'), Codicons.layoutSidebarRightOff);
    // At the right of the title bar.
    expect(
      tester.getCenter(find.bySemanticsLabel('Show sidebar')).dx,
      greaterThan(1400 - 100),
    );
    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(Sidebar)).right, 1400);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('⌘B hides and shows the sidebar', (tester) async {
    await pumpApp(tester);
    expect(tester.getSize(find.byType(Sidebar)).width, 260);
    final chatLeft = tester.getTopLeft(find.byType(ChatScreen)).dx;
    // Its toggles have the IDE's layout icons, open or not.
    IconData icon(String tooltip) => tester
        .widget<SidebarIconButton>(
          find.byWidgetPredicate(
            (widget) =>
                widget is SidebarIconButton && widget.tooltip == tooltip,
          ),
        )
        .icon;
    expect(icon('Hide sidebar'), Codicons.layoutSidebarLeft);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(ChatScreen)).dx, lessThan(chatLeft));
    expect(find.bySemanticsLabel('Show sidebar'), findsOneWidget);
    expect(icon('Show sidebar'), Codicons.layoutSidebarLeftOff);

    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(ChatScreen)).dx, chatLeft);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('drags the border to resize', (tester) async {
    await pumpApp(tester);
    final border = Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400);
    await tester.dragFrom(border, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(Sidebar)).width, closeTo(340, 20));
    await tester.dragFrom(border + const Offset(80, 0), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(Sidebar)).width, 200);
  });

  testWidgets('in a narrow window it is a drawer', (tester) async {
    final workspace = await pumpApp(tester, width: 700);
    expect(find.byType(Sidebar), findsNothing);
    final chatWidth = tester.getSize(find.byType(ChatScreen)).width;
    // The window's, less the gaps about its card.
    expect(chatWidth, 700 - 2 * Islands.gap);

    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ChatScreen)).width, chatWidth);

    // Opening an agent closes it.
    await tester.tap(inSidebar(find.textContaining('Rate limit per API key')));
    await tester.pumpAndSettle();
    expect(workspace.selected.title, 'Rate limit per API key');
    expect(find.byType(Sidebar), findsNothing);
  });

  testWidgets('double clicks rename an agent, in the list or the title', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final thread = threadNamed(workspace, 'Rate limit per API key');
    final row = inSidebar(find.textContaining('Rate limit per API key'));

    // The first click opens it straight away; the second renames.
    await tester.tap(row);
    await tester.pump();
    expect(workspace.selected, thread);
    await tester.tap(row);
    await tester.pump();
    await tester.enterText(inSidebar(find.byType(TextField)).last, 'Quota');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(thread.title, 'Quota');

    // The title bar's title at its left, not the conversation's column.
    final title = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.text('Quota'),
    );
    expect(
      tester.getTopLeft(title).dx,
      tester.getTopLeft(find.byType(ChatScreen)).dx + 12,
    );
    await tester.tap(title);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(title);
    await tester.pump();
    final field = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.byType(TextField),
    );
    await tester.enterText(field.first, 'Quota per key');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(thread.title, 'Quota per key');
    expect(inSidebar(find.textContaining('Quota per key')), findsOneWidget);
    // The double tap's timers run out.
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a click on another agent between two makes no double click', (
    tester,
  ) async {
    final workspace = await pumpApp(tester);
    final first = threadNamed(workspace, 'Rate limit per API key');
    final firstRow = inSidebar(find.textContaining('Rate limit per API key'));
    final other = workspace.threads.firstWhere(
      (thread) =>
          thread != first &&
          !thread.archived &&
          inSidebar(find.text(thread.title)).evaluate().isNotEmpty,
    );

    await tester.tap(firstRow);
    await tester.pump();
    await tester.tap(inSidebar(find.text(other.title)));
    await tester.pump();
    expect(workspace.selected, other);
    // Back at once: it opens, no rename.
    await tester.tap(firstRow);
    await tester.pump();
    expect(workspace.selected, first);
    expect(inSidebar(find.byType(TextField)), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('the chevron switches the editor; the button opens it', (
    tester,
  ) async {
    final opened = <Editor>[];
    OpenInEditorButton.launch = (editor, path) async {
      opened.add(editor);
      return true;
    };
    addTearDown(() => OpenInEditorButton.launch = openInEditor);
    final workspace = await pumpApp(tester);
    // The Fast Ide, until another is picked.
    expect(find.bySemanticsLabel('Open in Fast Ide'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Choose editor'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Zed'));
    await tester.pump(const Duration(milliseconds: 200));
    // Picking only switches: nothing opens until the button is pressed.
    expect(workspace.preferredEditor, Editor.zed);
    expect(opened, isEmpty);
    await tester.tap(find.bySemanticsLabel('Open in Zed'));
    await tester.pump();
    expect(opened, [Editor.zed]);
    // The Fast Ide is one of the choices: kept, and opened as the layout.
    await tester.tap(find.bySemanticsLabel('Choose editor'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Fast Ide'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(workspace.preferredEditor, Editor.fastIde);
    expect(workspace.layout, WorkspaceLayout.chat);
    await tester.tap(find.bySemanticsLabel('Open in Fast Ide'));
    await tester.pump();
    expect(workspace.layout, WorkspaceLayout.ide);
    expect(opened, [Editor.zed]);
    workspace.layout = WorkspaceLayout.chat;
    await tester.pump();
  });

  testWidgets('an opened agent shows its stuck message from the first frame', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(inSidebar(find.textContaining('Rate limit per API key')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey(('sticky', 0))).hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(UserMessageBubble).hitTestable(), findsNWidgets(2));
  });

  testWidgets('past its limit, the border waits for the pointer to return', (
    tester,
  ) async {
    await pumpApp(tester);
    double width() => tester.getSize(find.byType(Sidebar)).width;
    final gesture = await tester.startGesture(const Offset(262, 400));
    // Follows the pointer exactly, slop included.
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(width(), 300);
    // Far past the maximum (420), then back part of the way: still at max.
    await gesture.moveBy(const Offset(300, 0));
    await tester.pump();
    expect(width(), 420);
    await gesture.moveBy(const Offset(-150, 0));
    await tester.pump();
    expect(width(), 420);
    // Back past the border: follows again.
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(width(), 350);
    // Same below the minimum (200).
    await gesture.moveBy(const Offset(-400, 0));
    await tester.pump();
    expect(width(), 200);
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(width(), 200);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('the pin keeps the window on top', (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('baocode/window'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    await pumpApp(tester);
    final pin = find.byType(PinWindowButton);
    // Left of the editor button.
    expect(
      tester.getTopRight(pin).dx,
      lessThan(tester.getTopLeft(find.bySemanticsLabel('Open in Fast Ide')).dx),
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(pin));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Pin window on top'), findsOneWidget);
    await mouse.removePointer();
    await tester.pump(const Duration(milliseconds: 300));

    // The pin's calls, the window's appearance aside.
    Iterable<MethodCall> onTop() =>
        calls.where((call) => call.method == 'setAlwaysOnTop');
    await tester.tap(pin);
    await tester.pump();
    expect(onTop().single.arguments, isTrue);
    expect(tester.widget<PinWindowButton>(pin).pinned, isTrue);

    // Stays pinned in another agent.
    await tester.tap(inSidebar(find.textContaining('Rate limit per API key')));
    await tester.pump();
    expect(tester.widget<PinWindowButton>(pin).pinned, isTrue);
    await tester.tap(pin);
    await tester.pump();
    expect(onTop().last.arguments, isFalse);
    await tester.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the pin is disabled where the window cannot stay on top', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.byType(PinWindowButton));
    await tester.pump();
    expect(
      tester.widget<PinWindowButton>(find.byType(PinWindowButton)).pinned,
      isFalse,
    );
  });

  testWidgets('the drawer resizes too, sharing its width with the docked '
      'sidebar', (tester) async {
    await pumpApp(tester);
    double width() => tester.getSize(find.byType(Sidebar)).width;
    var border = Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400);
    await tester.dragFrom(border, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(width(), 320);

    // Narrow window: the drawer opens at that width.
    tester.view.physicalSize = const Size(700, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(width(), 320);
    expect(tester.getTopLeft(find.byType(Sidebar)).dx, 0);

    // Its border drags like the docked one, and a click on it keeps the
    // drawer open.
    border = Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400);
    await tester.tapAt(border);
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    final gesture = await tester.startGesture(border);
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(width(), 240);
    await gesture.moveBy(const Offset(-200, 0));
    await tester.pump();
    expect(width(), 200);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);

    // Back to a wide window: docked at the new width.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(width(), 200);
  });

  testWidgets('collapsed groups stay so across a narrow window', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(inSidebar(find.text('api-gateway')));
    await tester.pump();
    expect(
      inSidebar(find.textContaining('Rate limit per API key')),
      findsNothing,
    );

    // Narrow, with the drawer closed, there is no sidebar; wide again, it
    // is built anew.
    tester.view.physicalSize = const Size(700, 900);
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsNothing);
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(
      inSidebar(find.textContaining('Rate limit per API key')),
      findsNothing,
    );
    expect(inSidebar(find.text('3')), findsOneWidget);
  });

  testWidgets('never wider than the window less 20', (tester) async {
    await pumpApp(tester);
    double width() => tester.getSize(find.byType(Sidebar)).width;
    await tester.dragFrom(
      Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400),
      const Offset(400, 0),
    );
    await tester.pumpAndSettle();
    expect(width(), 420);

    // A narrow browser window: the drawer is capped, and cannot be dragged
    // past the cap (its border would leave the window).
    tester.view.physicalSize = const Size(380, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(width(), 360);
    final border = Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400);
    expect(border.dx, lessThan(380));
    final gesture = await tester.startGesture(border);
    await gesture.moveBy(const Offset(15, 0));
    await tester.pump();
    expect(width(), 360);
    await gesture.moveBy(const Offset(-75, 0));
    await tester.pump();
    expect(width(), 300);
    await gesture.up();
    await tester.pumpAndSettle();

    // What was set within the cap is kept.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(width(), 300);
  });

  testWidgets('an open drawer follows the window as it grows', (tester) async {
    await pumpApp(tester);
    await tester.dragFrom(
      Offset(tester.getTopRight(find.byType(Sidebar)).dx + 2, 400),
      const Offset(400, 0),
    );
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(380, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(Sidebar)).width, 360);

    // Resizing the window: every frame fits, at the new width at once.
    for (final width in <double>[400, 420, 460, 600]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(Sidebar)).width,
        (width - 20).clamp(0.0, 420.0),
      );
    }
  });

  testWidgets('a project shows its five most recent agents, the rest on '
      'asking', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 1; i <= 7; i++) kept('a$i', '/tmp/a', i)]),
    );
    final group = Workspace.projectGroup('/tmp/a');
    // The new agent and four more; pinned ones would not count.
    expect(inSidebar(find.text('New Chat')), findsNWidgets(2));
    expect(inSidebar(find.text('Chat a4')), findsOneWidget);
    expect(inSidebar(find.text('Chat a5')), findsNothing);
    expect(inSidebar(find.text('Show more (3)')), findsOneWidget);

    await tester.tap(inSidebar(find.text('Show more (3)')));
    await tester.pump();
    expect(inSidebar(find.text('Chat a7')), findsOneWidget);
    expect(workspace.isExpanded(group), isTrue);
    await tester.tap(inSidebar(find.text('Show less')));
    await tester.pump();
    expect(inSidebar(find.text('Chat a7')), findsNothing);
    expect(workspace.isExpanded(group), isFalse);

    // The open one shows wherever it is.
    workspace.select(keptThread(workspace, 'a7'));
    await tester.pump();
    expect(inSidebar(find.text('Chat a7')), findsOneWidget);
    expect(inSidebar(find.text('Chat a6')), findsNothing);
    expect(inSidebar(find.text('Show more (1)')), findsOneWidget);
    // Keys go through the rows shown.
    expect(
      tester
          .widget<Sidebar>(find.byType(Sidebar))
          .link!
          .visibleThreads!
          .map((thread) => thread.record?.id),
      ['a1', 'a2', 'a3', 'a4', 'a5', 'a7'],
    );
  });

  testWidgets('an agent at work shows past the five most recent', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 1; i <= 7; i++) kept('a$i', '/tmp/a', i)]),
    );
    expect(inSidebar(find.text('Chat a7')), findsNothing);
    final working = keptThread(workspace, 'a7');
    working.session.send(const ComposerMessage(text: 'go'));
    await tester.pump();
    expect(working.shownStatus, ThreadStatus.running);
    // Long at work, the others touched since: the oldest.
    working.updatedAt = DateTime(2000);
    workspace.rename(keptThread(workspace, 'a1'), 'Chat a1');
    await tester.pump();
    expect(inSidebar(find.text('Chat a7')), findsOneWidget);
    expect(inSidebar(find.text('Chat a6')), findsNothing);
    working.session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the only project has a plain header that does not fold', (
    tester,
  ) async {
    await pumpKept(tester, KeptCatalog([kept('a1', '/tmp/a', 1)]));
    expect(inSidebar(find.byIcon(Icons.chevron_right_rounded)), findsNothing);
    await tester.tap(inSidebar(find.text('a')));
    await tester.pump();
    expect(inSidebar(find.text('Chat a1')), findsOneWidget);
  });

  testWidgets('a new agent is listed only while it shows', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1)]),
    );
    final created = workspace.selected;
    expect(created.untouched, isTrue);
    expect(inSidebar(find.text('New Chat')), findsNWidgets(2));

    await tester.tap(inSidebar(find.text('Chat a1')));
    await tester.pump();
    expect(workspace.threads, contains(created));
    expect(inSidebar(find.text('New Chat')), findsOneWidget);

    // Asked for again, it is the same one.
    await tester.tap(inSidebar(find.text('New Chat')));
    await tester.pump();
    expect(workspace.selected, same(created));
    expect(inSidebar(find.text('New Chat')), findsNWidgets(2));
  });

  testWidgets('a project and an agent show what their rows have no room '
      'for when hovered', (tester) async {
    await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('b1', '/tmp/b', 2)]),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(inSidebar(find.text('b'))));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('/tmp/b'), findsOneWidget);
    // In the window's overlay, not the error style of text with no
    // Material above it.
    expect(
      find.ancestor(of: find.text('/tmp/b'), matching: find.byType(Material)),
      findsOneWidget,
    );

    await mouse.moveTo(tester.getCenter(inSidebar(find.text('Chat b1'))));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Chat b1'), findsNWidgets(2));
    expect(find.text('/tmp/b'), findsOneWidget);
  });

  testWidgets('Collapse All folds every project, Expand All unfolds them '
      '(#300)', (tester) async {
    await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('b1', '/tmp/b', 2)]),
    );
    final collapse = inSidebar(
      find.byWidgetPredicate(
        (w) => w is SidebarIconButton && w.icon == SvgIcons.collapseAll,
      ),
    );
    expect(collapse, findsOneWidget);
    expect(inSidebar(find.text('Chat a1')), findsOneWidget);

    await tester.tap(collapse);
    await tester.pump();
    expect(inSidebar(find.text('Chat a1')), findsNothing);
    expect(inSidebar(find.text('Chat b1')), findsNothing);

    final expand = inSidebar(
      find.byWidgetPredicate(
        (w) => w is SidebarIconButton && w.icon == SvgIcons.expandAll,
      ),
    );
    await tester.tap(expand);
    await tester.pump();
    expect(inSidebar(find.text('Chat a1')), findsOneWidget);
    expect(inSidebar(find.text('Chat b1')), findsOneWidget);
  });

  testWidgets('an agent\'s hover says the model it runs on (#245)', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('b1', '/tmp/b', 2)]),
    );
    final thread = workspace.threads.firstWhere((t) => t.title == 'Chat b1');
    final models = thread.session.models!;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(inSidebar(find.text('Chat b1'))));
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.text(
        'Model: ${[?models.selected.group?.label, models.selected.label].join(' · ')}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a project header has a menu of what can be done there', (
    tester,
  ) async {
    final catalog = KeptCatalog([
      kept('a1', '/tmp/a', 1),
      kept('a2', '/tmp/a', 2),
      kept('b1', '/tmp/b', 3),
    ]);
    final workspace = await pumpKept(tester, catalog);
    final launched = <(Editor, String)>[];
    final launch = Sidebar.launch;
    Sidebar.launch = (editor, path) async {
      launched.add((editor, path));
      return true;
    };
    addTearDown(() => Sidebar.launch = launch);
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pickFromMenu(tester, 'b', 'New Chat Here');
    expect(workspace.selected.project.path, '/tmp/b');
    expect(workspace.selected.untouched, isTrue);

    await pickFromMenu(tester, 'b', 'Show in Finder');
    expect(launched, [(Editor.folder, '/tmp/b')]);

    workspace.preferredEditor = Editor.vscode;
    await tester.pump();
    await pickFromMenu(tester, 'b', 'Open in VS Code');
    expect(launched.last, (Editor.vscode, '/tmp/b'));

    // The Fast Ide opens the project's folder, not the one it had open.
    workspace
      ..preferredEditor = Editor.fastIde
      ..openIdeFolder('/tmp/a')
      ..select(keptThread(workspace, 'a1'));
    await tester.pump();
    await pickFromMenu(tester, 'b', 'Open in Fast Ide');
    expect(workspace.layout, WorkspaceLayout.ide);
    expect(workspace.ideFolder, '/tmp/b');
    workspace.layout = WorkspaceLayout.chat;
    await tester.pump();
    // With the current agent's chat there, when it is the project's.
    workspace.select(keptThread(workspace, 'a1'));
    await tester.pump();
    await pickFromMenu(tester, 'a', 'Open in Fast Ide');
    expect(workspace.ideFolder, '/tmp/a');
    expect(workspace.ideChat('/tmp/a'), same(keptThread(workspace, 'a1')));
    workspace.layout = WorkspaceLayout.chat;
    await tester.pump();

    await pickFromMenu(tester, 'a', 'Copy path');
    expect(copied, ['/tmp/a']);

    // Ordered by time already: nothing to go back to.
    await tester.tap(inSidebar(find.text('a')), buttons: kSecondaryButton);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Sort by Time'), findsNothing);
    await tester.tap(find.text('Archive All'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(keptThread(workspace, 'a1').archived, isTrue);
    expect(keptThread(workspace, 'a2').archived, isTrue);
    expect(inSidebar(find.text('Chat a1')), findsNothing);
    // Nothing of it left to list, the folder goes with them (#862).
    expect(inSidebar(find.text('a')), findsNothing);
    expect(workspace.isHidden(keptThread(workspace, 'a1').project), isTrue);

    // Off the list at once, done a moment later: called off meanwhile...
    await pickFromMenu(tester, 'b', 'Remove from List');
    expect(inSidebar(find.text('b')), findsNothing);
    expect(find.text('Removed “b” from the list'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(inSidebar(find.text('b')), findsOneWidget);

    // ...else, a moment later, until it is opened again...
    await pickFromMenu(tester, 'b', 'Remove from List');
    await tester.pump(Workspace.deleteDelay);
    await tester.pump(const Duration(milliseconds: 300));
    expect(inSidebar(find.text('b')), findsNothing);
    expect(inSidebar(find.text('Chat b1')), findsNothing);
    await tester.runAsync(() => workspace.openFolder('/tmp/b'));
    await tester.pump();
    expect(inSidebar(find.text('b')), findsOneWidget);
    expect(inSidebar(find.text('Chat b1')), findsOneWidget);

    // ...or a session there is new.
    await pickFromMenu(tester, 'b', 'Remove from List');
    await tester.pump(Workspace.deleteDelay);
    await tester.pump(const Duration(milliseconds: 300));
    workspace.select(keptThread(workspace, 'a1'));
    await tester.runAsync(workspace.refresh);
    await tester.pump();
    expect(inSidebar(find.text('Chat b1')), findsNothing);
    catalog.records.add(
      SessionRecord(
        id: 'b2',
        title: 'Chat b2',
        updatedAt: DateTime.now().add(const Duration(minutes: 1)),
        cwd: '/tmp/b',
      ),
    );
    await tester.runAsync(workspace.refresh);
    await tester.pump();
    expect(inSidebar(find.text('Chat b2')), findsOneWidget);
    expect(workspace.isHidden(keptThread(workspace, 'b2').project), isFalse);
  });

  testWidgets('pinned projects stay on top, dragged among themselves; kept '
      'between runs', (tester) async {
    final store = MemoryPreferenceStore();
    final catalog = KeptCatalog([
      kept('a1', '/tmp/a', 1),
      kept('b1', '/tmp/b', 2),
      kept('c1', '/tmp/c', 3),
    ]);
    var workspace = await pumpKept(tester, catalog, preferences: store);
    List<String> order() => [
      for (final project in workspace.sidebarProjectsHere) project.name,
    ];
    // The headers' pins, not the menu's.
    final pin = inSidebar(
      find.byWidgetPredicate(
        (widget) =>
            widget is Icon &&
            widget.icon == Icons.push_pin &&
            widget.size == 11,
      ),
    );
    expect(pin, findsNothing);

    await pickFromMenu(tester, 'a', 'Pin');
    expect(order().first, 'a');
    expect(top(tester, 'a'), lessThan(top(tester, 'b')));
    expect(top(tester, 'a'), lessThan(top(tester, 'c')));
    expect(pin, findsOneWidget);

    // Not above the pinned one, nor it below the others.
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('c'))),
      () => tester.getTopLeft(inSidebar(find.text('a'))) + const Offset(20, 2),
    );
    expect(order().first, 'a');
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('a'))),
      () => tester.getCenter(inSidebar(find.text('Chat c1'))),
    );
    expect(order().first, 'a');

    // The last pinned on top of those pinned.
    await pickFromMenu(tester, 'b', 'Pin');
    expect(order().take(2), ['b', 'a']);
    expect(pin, findsNWidgets(2));

    // The next run.
    await tester.pumpWidget(const SizedBox());
    workspace = await pumpKept(tester, catalog, preferences: store);
    expect(order(), ['b', 'a', 'c']);

    await pickFromMenu(tester, 'b', 'Unpin');
    expect(order(), ['a', 'b', 'c']);
    expect(pin, findsOneWidget);
  });

  testWidgets('projects follow their latest agent until dragged; the '
      'grouping menu switches back', (tester) async {
    final store = MemoryPreferenceStore();
    final catalog = KeptCatalog([
      kept('a1', '/tmp/a', 30),
      kept('b1', '/tmp/b', 10),
      kept('c1', '/tmp/c', 20),
    ]);
    var workspace = await pumpKept(tester, catalog, preferences: store);
    List<String> order() => [
      for (final project in workspace.sidebarProjectsHere) project.name,
    ];
    Future<void> pick(String item) async {
      await tester.tap(inSidebar(find.bySemanticsLabel('By project')));
      await tester.pump();
      await tester.tap(find.text(item));
      await tester.pump(const Duration(milliseconds: 200));
    }

    expect(workspace.projectSort, ProjectSort.recent);
    expect(order(), ['b', 'c', 'a']);

    // Dragged on top: in the user's order from then on.
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('a'))),
      () => tester.getTopLeft(inSidebar(find.text('b'))) + const Offset(20, 2),
    );
    expect(workspace.projectSort, ProjectSort.manual);
    expect(order(), ['a', 'b', 'c']);

    await pick('Recent activity');
    expect(order(), ['b', 'c', 'a']);
    // The order dragged is kept for when it is back.
    await pick('Manual');
    expect(order(), ['a', 'b', 'c']);

    // The next run.
    await tester.pumpWidget(const SizedBox());
    workspace = await pumpKept(tester, catalog, preferences: store);
    expect(workspace.projectSort, ProjectSort.manual);
    expect(order(), ['a', 'b', 'c']);

    // Grouped by date, there is no project order to pick.
    await pick('Date');
    await tester.tap(inSidebar(find.bySemanticsLabel('By date')));
    await tester.pump();
    expect(find.text('Manual'), findsNothing);
  });

  testWidgets('agents and projects keep the order they are dragged to', (
    tester,
  ) async {
    final store = MemoryPreferenceStore();
    final catalog = KeptCatalog([
      kept('a1', '/tmp/a', 1),
      kept('a2', '/tmp/a', 2),
      kept('a3', '/tmp/a', 3),
      kept('b1', '/tmp/b', 4),
    ]);
    var workspace = await pumpKept(tester, catalog, preferences: store);
    workspace.select(keptThread(workspace, 'a1'));
    await tester.pump();
    Project project(String path) =>
        workspace.projects.firstWhere((project) => project.path == path);

    // Above a1.
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('Chat a3'))),
      () =>
          tester.getTopLeft(inSidebar(find.text('Chat a1'))) +
          const Offset(20, 0),
    );
    expect(top(tester, 'Chat a3'), lessThan(top(tester, 'Chat a1')));
    expect(workspace.isManuallyOrdered(project('/tmp/a')), isTrue);
    // A drag no longer shows beside the conversations.
    expect(workspace.grid.length, 1);

    // Onto the place to pin it, there while it is dragged.
    final from = tester.getCenter(inSidebar(find.text('Chat a2')));
    final gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(inSidebar(find.text('Drop here to pin')), findsOneWidget);
    await gesture.moveTo(
      tester.getCenter(inSidebar(find.text('Drop here to pin'))),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(keptThread(workspace, 'a2').pinned, isTrue);
    expect(inSidebar(find.text('Drop here to pin')), findsNothing);

    // Project b above a.
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('b'))),
      () => tester.getTopLeft(inSidebar(find.text('a'))) + const Offset(20, 2),
    );
    expect(top(tester, 'b'), lessThan(top(tester, 'a')));

    // The next run.
    await tester.pumpWidget(const SizedBox());
    workspace = await pumpKept(tester, catalog, preferences: store);
    workspace.select(keptThread(workspace, 'a1'));
    await tester.pump();
    expect(top(tester, 'Chat a3'), lessThan(top(tester, 'Chat a1')));
    expect(top(tester, 'b'), lessThan(top(tester, 'a')));
    expect(keptThread(workspace, 'a2').pinned, isTrue);
    // The pinned row names its project too.
    expect(
      tester.getTopLeft(inSidebar(find.textContaining('Chat a2'))).dy,
      lessThan(top(tester, 'b')),
    );

    // By time again.
    await pickFromMenu(tester, 'a', 'Sort by Time');
    expect(top(tester, 'Chat a1'), lessThan(top(tester, 'Chat a3')));
    expect(workspace.isManuallyOrdered(project('/tmp/a')), isFalse);
  });

  testWidgets('the pinned agents keep the order they are dragged to', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final [a1, a2] = [keptThread(workspace, 'a1'), keptThread(workspace, 'a2')];
    workspace
      ..setPinned(a2, true)
      ..setPinned(a1, true);
    await tester.pump();
    // Their rows name the project too (`Chat a1  a`).
    Finder row(String title) => inSidebar(find.textContaining(title));
    double rowTop(String title) => tester.getTopLeft(row(title)).dy;
    // The last pinned on top.
    expect(rowTop('Chat a1'), lessThan(rowTop('Chat a2')));

    await mouseDrag(
      tester,
      tester.getCenter(row('Chat a2')),
      () => tester.getTopLeft(row('Chat a1')) + const Offset(20, 2),
    );
    expect(rowTop('Chat a2'), lessThan(rowTop('Chat a1')));
    expect(workspace.inPinnedOrder([a1, a2]), [a2, a1]);
  });

  testWidgets(
    'leaving the window during a chat drag removes its cursor layer',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
      );
      final drag = tester
          .widget<ChatDragLayer>(find.byType(ChatDragLayer))
          .drag;
      final gesture = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat a2'))),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
      expect(drag.thread, keptThread(workspace, 'a2'));
      Finder grabbingCursor() => find.descendant(
        of: find.byType(ChatDragLayer),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is MouseRegion &&
              widget.cursor == SystemMouseCursors.grabbing,
        ),
      );
      expect(grabbingCursor(), findsOneWidget);

      await gesture.removePointer();
      await tester.pump();
      expect(drag.thread, isNull);
      expect(drag.drop, isNull);
      expect(workspace.grid.length, 1);
      expect(grabbingCursor(), findsNothing);
    },
  );

  testWidgets('the dragged chat follows the pointer in a zoomed window', (
    tester,
  ) async {
    CodeFont.uiScale.value = 150;
    addTearDown(() => CodeFont.uiScale.value = CodeFont.defaultUiScale);
    await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final start = tester.getCenter(inSidebar(find.text('Chat a2')));
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -10));
    await tester.pump();
    final at = start + const Offset(300, 120);
    await gesture.moveTo(at);
    await tester.pump();
    final chip = find.descendant(
      of: find.byType(ChatDragLayer),
      matching: find.byType(IgnorePointer),
    );
    // Just below and right of the pointer, in the window's pixels.
    final topLeft = tester.getTopLeft(chip);
    expect(topLeft.dx, closeTo(at.dx + 12 * 1.5, 0.5));
    expect(topLeft.dy, closeTo(at.dy + 10 * 1.5, 0.5));
    await gesture.up();
    await tester.pump();
  });

  testWidgets('losing window focus cancels a chat drag', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final drag = tester.widget<ChatDragLayer>(find.byType(ChatDragLayer)).drag;
    final gesture = await tester.startGesture(
      tester.getCenter(inSidebar(find.text('Chat a2'))),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(drag.thread, keptThread(workspace, 'a2'));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(drag.thread, isNull);
    expect(workspace.grid.length, 1);
    await gesture.up();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('a fresh press releases a drag whose original pointer was lost', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final a1 = keptThread(workspace, 'a1');
    final a2 = keptThread(workspace, 'a2');
    workspace.select(a1);
    await tester.pump();
    final drag = tester.widget<ChatDragLayer>(find.byType(ChatDragLayer)).drag;
    final original = await tester.startGesture(
      tester.getCenter(inSidebar(find.text('Chat a2'))),
      kind: PointerDeviceKind.mouse,
    );
    await original.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(drag.thread, a2);
    // The original pointer never sends up, cancel or removed. Its topmost
    // cursor layer currently intercepts the entire window.
    final next = await tester.startGesture(
      tester.getCenter(inSidebar(find.text('Chat a2'))),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(drag.thread, isNull);
    expect(drag.drop, isNull);
    await next.up();
    await tester.pump();
    expect(workspace.selected, a1);
    await original.up();
    await tester.tap(inSidebar(find.text('Chat a2')));
    await tester.pump();
    expect(workspace.selected, a2);
  });

  testWidgets('a long sidebar builds only rows near its scroll position', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        for (var i = 0; i < 1200; i++) kept('t$i', '/tmp/a', i + 1),
      ]),
    );
    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    expect(
      inSidebar(find.byType(ChatDragSource)).evaluate().length,
      lessThan(90),
    );
    expect(
      inSidebar(find.textContaining(RegExp(r'^Chat t0\s'))),
      findsOneWidget,
    );
    expect(
      inSidebar(find.textContaining(RegExp(r'^Chat t1199\s'))),
      findsNothing,
    );

    final list = tester.state<ScrollableState>(
      inSidebar(find.byType(Scrollable)).last,
    );
    for (var i = 0; i < 4; i++) {
      list.position.jumpTo(list.position.maxScrollExtent);
      await tester.pump();
    }
    expect(
      inSidebar(find.textContaining(RegExp(r'^Chat t1199\s'))),
      findsOneWidget,
    );
    expect(
      inSidebar(find.byType(ChatDragSource)).evaluate().length,
      lessThan(90),
    );
  });

  testWidgets('the list wheel scrolls and keyboard navigation reveals virtual '
      'rows without opening them', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 0; i < 120; i++) kept('t$i', '/tmp/a', i + 1)]),
    );
    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    final first = inSidebar(find.textContaining(RegExp(r'^Chat t0\s')));
    await tester.sendKeyDownEvent(multiSelectKey);
    await tester.tap(first);
    await tester.sendKeyUpEvent(multiSelectKey);
    await tester.pump();
    final open = workspace.selected;
    final scrollable = inSidebar(find.byType(Scrollable)).last;
    final list = tester.state<ScrollableState>(scrollable);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(first),
        scrollDelta: const Offset(0, 300),
      ),
    );
    await tester.pumpAndSettle();
    expect(list.position.pixels, greaterThan(0));

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    final last = inSidebar(find.textContaining(RegExp(r'^Chat t119\s')));
    expect(last, findsOneWidget);
    expect(tester.getRect(scrollable).contains(tester.getCenter(last)), isTrue);
    expect(workspace.selected, same(open));

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(
      tester.getRect(scrollable).contains(tester.getCenter(first)),
      isTrue,
    );
    final atFirst = list.position.pixels;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    expect(list.position.pixels, greaterThan(atFirst));
    expect(workspace.selected, same(open));
  });

  for (final overHeader in [false, true]) {
    testWidgets(
      'trackpad pans over ${overHeader ? 'project headers' : 'chat rows'} '
      'scroll without starting a reorder',
      (tester) async {
        final workspace = await pumpKept(
          tester,
          KeptCatalog([
            for (var p = 0; p < 16; p++)
              for (var i = 0; i < 5; i++)
                kept('p${p}t$i', '/proj$p', p * 5 + i + 1),
          ]),
        );
        final scrollable = inSidebar(find.byType(Scrollable)).last;
        final position = tester.state<ScrollableState>(scrollable).position;
        final drag = tester
            .widget<ChatDragLayer>(find.byType(ChatDragLayer))
            .drag;
        final order = workspace.sidebarProjectsHere.toList();
        final open = workspace.selected;
        for (var attempt = 0; attempt < 3; attempt++) {
          position.jumpTo(0);
          await tester.pump();
          final target = inSidebar(
            find.text(overHeader ? 'proj1' : 'Chat p1t0'),
          );
          final at = tester.getCenter(target);
          final pointer = TestPointer(20 + attempt, PointerDeviceKind.trackpad);
          await tester.sendEventToBinding(pointer.panZoomStart(at));
          for (var i = 1; i <= 8; i++) {
            await tester.sendEventToBinding(
              pointer.panZoomUpdate(
                at,
                pan: Offset(0, -20.0 * i),
                timeStamp: Duration(milliseconds: i * 16),
              ),
            );
            await tester.pump(const Duration(milliseconds: 16));
            expect(drag.thread, isNull);
          }
          await tester.sendEventToBinding(
            pointer.panZoomEnd(timeStamp: const Duration(milliseconds: 144)),
          );
          await tester.pumpAndSettle();
          expect(position.pixels, greaterThan(50));
          expect(workspace.sidebarProjectsHere, orderedEquals(order));
          expect(workspace.selected, same(open));
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }

  testWidgets('the sidebar honors custom list navigation keys', (tester) async {
    final previous = KeybindingService.instance;
    KeybindingService.instance = KeybindingService()
      ..userEntries = const [
        KeybindingEntry(
          command: 'list.focusDown',
          key: 'j',
          when: 'listFocus && !inputFocus',
        ),
      ];
    addTearDown(() => KeybindingService.instance = previous);
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    await clickChat(tester, 'Chat a1', holding: multiSelectKey);
    final open = workspace.selected;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.pump();
    final next = find.ancestor(
      of: inSidebar(find.text('Chat a2')),
      matching: find.byType(IdeListRow),
    );
    expect(tester.widget<IdeListRow>(next).focusedItem, isTrue);
    expect(workspace.selected, same(open));
  });

  testWidgets('dragging near the list edge scrolls and stops on release', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 0; i < 120; i++) kept('t$i', '/tmp/a', i + 1)]),
    );
    workspace.sidebarGrouping = SidebarGrouping.time.name;
    await tester.pump();
    final scrollable = inSidebar(find.byType(Scrollable)).last;
    final list = tester.state<ScrollableState>(scrollable);
    final first = inSidebar(find.textContaining(RegExp(r'^Chat t0\s')));
    final gesture = await tester.startGesture(
      tester.getCenter(first),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pump();
    await gesture.moveTo(
      tester.getRect(scrollable).bottomCenter - const Offset(25, 5),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(list.position.pixels, greaterThan(0));
    await gesture.up();
    await tester.pump();
    final stopped = list.position.pixels;
    await tester.pump(const Duration(milliseconds: 100));
    expect(list.position.pixels, stopped);
  });

  testWidgets(
    'modifier clicks select without opening and drag a block in row order',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([for (var i = 1; i <= 4; i++) kept('a$i', '/tmp/a', i)]),
      );
      final a1 = keptThread(workspace, 'a1');
      final a2 = keptThread(workspace, 'a2');
      final a3 = keptThread(workspace, 'a3');
      final a4 = keptThread(workspace, 'a4');
      await clickChat(tester, 'Chat a2');
      await clickChat(tester, 'Chat a4', holding: multiSelectKey);
      expect(workspace.selected, a2);

      final drag = tester
          .widget<ChatDragLayer>(find.byType(ChatDragLayer))
          .drag;
      final gesture = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat a4'))),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, -8));
      await tester.pump();
      expect(drag.threads, [a2, a4]);
      await gesture.moveTo(
        tester.getTopLeft(inSidebar(find.text('Chat a1'))) +
            const Offset(20, 2),
      );
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(workspace.inProjectOrder(a1.project, [a1, a2, a3, a4]), [
        a2,
        a4,
        a1,
        a3,
      ]);
      expect(workspace.grid.length, 1);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets('a batch drag cannot open only its first chat in the grid', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
      ]),
    );
    await clickChat(tester, 'Chat a2');
    await clickChat(tester, 'Chat a3', holding: multiSelectKey);
    final drag = tester.widget<ChatDragLayer>(find.byType(ChatDragLayer)).drag;
    final gesture = await tester.startGesture(
      tester.getCenter(inSidebar(find.text('Chat a3'))),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -8));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byType(ChatGridView)));
    await tester.pump();
    expect(drag.drop, isNull);
    await gesture.up();
    await tester.pump();
    expect(workspace.grid.length, 1);
  });

  testWidgets(
    'Shift clicks and arrows extend selection without opening chats',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([for (var i = 1; i <= 4; i++) kept('a$i', '/tmp/a', i)]),
      );
      await clickChat(tester, 'Chat a1');
      await clickChat(tester, 'Chat a3', holding: LogicalKeyboardKey.shiftLeft);
      expect(workspace.selected, keptThread(workspace, 'a1'));
      final drag = tester
          .widget<ChatDragLayer>(find.byType(ChatDragLayer))
          .drag;
      final arrow = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat a2'))),
        kind: PointerDeviceKind.mouse,
      );
      await arrow.moveBy(const Offset(0, -8));
      await tester.pump();
      expect(drag.threads.map((thread) => thread.id), ['a1', 'a2', 'a3']);
      await arrow.up();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      final extended = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat a4'))),
        kind: PointerDeviceKind.mouse,
      );
      await extended.moveBy(const Offset(0, -8));
      await tester.pump();
      expect(drag.threads.map((thread) => thread.id), ['a1', 'a2', 'a3', 'a4']);
      await extended.up();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      final cleared = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat a4'))),
        kind: PointerDeviceKind.mouse,
      );
      await cleared.moveBy(const Offset(0, -8));
      await tester.pump();
      expect(drag.threads.map((thread) => thread.id), ['a4']);
      await cleared.up();
    },
  );

  testWidgets('select all is scoped to the focused sidebar and shown rows', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 1; i <= 8; i++) kept('a$i', '/tmp/a', i)]),
    );
    await clickChat(tester, 'Chat a1');
    // Modifier selection keeps focus in the list; plain opening focuses chat.
    await clickChat(tester, 'Chat a2', holding: multiSelectKey);
    await tester.sendKeyDownEvent(multiSelectKey);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(multiSelectKey);
    await tester.pump();
    final shown = tester
        .widget<Sidebar>(find.byType(Sidebar))
        .link!
        .visibleThreads!;
    final drag = tester.widget<ChatDragLayer>(find.byType(ChatDragLayer)).drag;
    final gesture = await tester.startGesture(
      tester.getCenter(inSidebar(find.text('Chat a2'))),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -8));
    await tester.pump();
    expect(drag.threads, shown);
    expect(drag.threads, isNot(contains(keptThread(workspace, 'a8'))));
    await gesture.up();
    expect(workspace.selected, keptThread(workspace, 'a1'));
  });

  testWidgets('a pinned batch returns to its project in the same order', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 1; i <= 4; i++) kept('a$i', '/tmp/a', i)]),
    );
    await clickChat(tester, 'Chat a2');
    await clickChat(tester, 'Chat a3', holding: multiSelectKey);
    await tester.tap(
      inSidebar(find.text('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    await tester.tap(find.text('Pin 2 Agents'));
    await tester.pump();
    final pinned = workspace.inPinnedOrder([
      keptThread(workspace, 'a2'),
      keptThread(workspace, 'a3'),
    ]);
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.textContaining('Chat a2'))),
      () =>
          tester.getTopLeft(inSidebar(find.text('Chat a1'))) +
          const Offset(20, 2),
    );
    expect(pinned.every((thread) => !thread.pinned), isTrue);
    expect(
      workspace.inProjectOrder(pinned.first.project, [
        for (var i = 1; i <= 4; i++) keptThread(workspace, 'a$i'),
      ]),
      [...pinned, keptThread(workspace, 'a1'), keptThread(workspace, 'a4')],
    );
  });

  testWidgets('scrolled rows use data coordinates for a batch reorder', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 0; i < 160; i++) kept('t$i', '/tmp/a', i + 1)]),
    );
    workspace.toggleExpanded(Workspace.projectGroup('/tmp/a'));
    await tester.pump();
    final list = tester.state<ScrollableState>(
      inSidebar(find.byType(Scrollable)).last,
    );
    list.position.jumpTo(IdeListColors.rowHeight * 90);
    await tester.pump();
    await clickChat(tester, 'Chat t100');
    await clickChat(tester, 'Chat t101', holding: multiSelectKey);
    await mouseDrag(
      tester,
      tester.getCenter(inSidebar(find.text('Chat t100'))),
      () =>
          tester.getTopLeft(inSidebar(find.text('Chat t95'))) +
          const Offset(20, 2),
    );
    final project = keptThread(workspace, 't0').project;
    final ordered = workspace.inProjectOrder(project, [
      for (var i = 0; i < 160; i++) keptThread(workspace, 't$i'),
    ]);
    expect(
      ordered.indexOf(keptThread(workspace, 't101')),
      ordered.indexOf(keptThread(workspace, 't100')) + 1,
    );
    expect(
      ordered.indexOf(keptThread(workspace, 't95')),
      ordered.indexOf(keptThread(workspace, 't101')) + 1,
    );
  });

  testWidgets('a selected context menu pins and archives the whole selection', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
      ]),
    );
    await clickChat(tester, 'Chat a2');
    await clickChat(tester, 'Chat a3', holding: multiSelectKey);
    await tester.tap(
      inSidebar(find.text('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    await tester.tap(find.text('Pin 2 Agents'));
    await tester.pump();
    expect(keptThread(workspace, 'a2').pinned, isTrue);
    expect(keptThread(workspace, 'a3').pinned, isTrue);

    await tester.tap(
      inSidebar(find.textContaining('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    await tester.tap(find.text('Archive 2 Agents'));
    await tester.pump();
    expect(keptThread(workspace, 'a2').archived, isTrue);
    expect(keptThread(workspace, 'a3').archived, isTrue);
  });

  testWidgets('the context menu can unpin and restore a selected batch', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
      ]),
    );
    await clickChat(tester, 'Chat a2');
    await clickChat(tester, 'Chat a3', holding: multiSelectKey);
    await tester.tap(
      inSidebar(find.text('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    // Only what is done to them all, saying how many.
    expect(find.text('Rename'), findsNothing);
    expect(find.text('Fork'), findsNothing);
    await tester.tap(find.text('Pin 2 Agents'));
    await tester.pump();
    await tester.tap(
      inSidebar(find.textContaining('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    await tester.tap(find.text('Unpin 2 Agents'));
    await tester.pump();
    expect(keptThread(workspace, 'a2').pinned, isFalse);
    expect(keptThread(workspace, 'a3').pinned, isFalse);

    await tester.tap(
      inSidebar(find.text('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    await tester.tap(find.text('Archive 2 Agents'));
    await tester.pump();
    await tester.tap(inSidebar(find.text('Archived · 2')));
    await tester.pumpAndSettle();
    await tester.tap(inSidebar(find.textContaining('Chat a2')));
    await tester.pump();
    await tester.sendKeyDownEvent(multiSelectKey);
    await tester.tap(inSidebar(find.textContaining('Chat a3')));
    await tester.sendKeyUpEvent(multiSelectKey);
    await tester.pump();
    await tester.tap(
      inSidebar(find.textContaining('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    expect(keptThread(workspace, 'a2').archived, isTrue);
    expect(keptThread(workspace, 'a3').archived, isTrue);
    expect(find.text('Unarchive 2 Agents'), findsOneWidget);
    await tester.tap(find.text('Unarchive 2 Agents'));
    await tester.pump();
    expect(keptThread(workspace, 'a2').archived, isFalse);
    expect(keptThread(workspace, 'a3').archived, isFalse);
  });

  testWidgets('closing the context menu keeps the active chat selected and '
      'preserves multi-selection', (tester) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
      ]),
    );
    IdeListRow rowOf(String title) => tester.widget<IdeListRow>(
      find.ancestor(
        of: inSidebar(find.text(title)),
        matching: find.byType(IdeListRow),
      ),
    );

    // Single selection: right-clicking another row highlights it temporarily
    // without replacing the active chat selection.
    await clickChat(tester, 'Chat a1');
    await tester.pumpAndSettle();
    expect(rowOf('Chat a1').selected, isTrue);
    expect(rowOf('Chat a2').selected, isFalse);

    await tester.tap(
      inSidebar(find.text('Chat a2')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Rename'), findsOneWidget);
    expect(workspace.selected, same(keptThread(workspace, 'a1')));
    expect(rowOf('Chat a1').selected, isTrue);
    expect(rowOf('Chat a2').selected, isFalse);
    expect(rowOf('Chat a2').highlighted, isTrue);

    // Clicking outside closes the menu and clears the temporary highlight.
    await tester.tapAt(const Offset(500, 300));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    expect(workspace.selected, same(keptThread(workspace, 'a1')));
    expect(rowOf('Chat a1').selected, isTrue);
    expect(rowOf('Chat a2').selected, isFalse);
    expect(rowOf('Chat a2').highlighted, isFalse);

    // Escape closes the menu without clearing the active chat selection.
    await tester.tap(
      inSidebar(find.text('Chat a2')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Rename'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    expect(workspace.selected, same(keptThread(workspace, 'a1')));
    expect(rowOf('Chat a1').selected, isTrue);
    expect(rowOf('Chat a2').selected, isFalse);
    expect(rowOf('Chat a2').highlighted, isFalse);

    // Multi-selection: right-clicking outside targets only that row and keeps
    // the existing multi-selection intact; right-clicking inside targets the
    // whole batch.
    await clickChat(tester, 'Chat a2');
    await clickChat(tester, 'Chat a3', holding: multiSelectKey);
    await tester.pumpAndSettle();
    expect(rowOf('Chat a2').selected, isTrue);
    expect(rowOf('Chat a3').selected, isTrue);

    await tester.tap(
      inSidebar(find.text('Chat a1')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Pin 2 Agents'), findsNothing);
    expect(rowOf('Chat a1').selected, isFalse);
    expect(rowOf('Chat a1').highlighted, isTrue);
    expect(rowOf('Chat a2').selected, isTrue);
    expect(rowOf('Chat a3').selected, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    expect(rowOf('Chat a1').highlighted, isFalse);
    expect(rowOf('Chat a2').selected, isTrue);
    expect(rowOf('Chat a3').selected, isTrue);

    await tester.tap(
      inSidebar(find.text('Chat a3')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Pin 2 Agents'), findsOneWidget);
    expect(find.text('Rename'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Pin 2 Agents'), findsNothing);
    expect(rowOf('Chat a2').selected, isTrue);
    expect(rowOf('Chat a3').selected, isTrue);

    // When list selection is empty and unfocused (fallback highlight on the
    // active chat), right-clicking another row keeps that fallback highlight.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final activeTitle = workspace.selected.title;
    final otherTitle = activeTitle == 'Chat a1' ? 'Chat a2' : 'Chat a1';
    expect(rowOf(activeTitle).focused, isFalse);
    expect(rowOf(activeTitle).selected, isTrue);
    await tester.tap(
      inSidebar(find.text(otherTitle)),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Rename'), findsOneWidget);
    expect(rowOf(activeTitle).selected, isTrue);
    expect(rowOf(otherTitle).selected, isFalse);
    expect(rowOf(otherTitle).highlighted, isTrue);
    await tester.tapAt(const Offset(500, 300));
    await tester.pumpAndSettle();
    expect(rowOf(activeTitle).selected, isTrue);
    expect(rowOf(otherTitle).selected, isFalse);
    expect(rowOf(otherTitle).highlighted, isFalse);
  });

  testWidgets(
    'a mixed-project batch can pin but cannot move into one project',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          kept('a1', '/tmp/a', 1),
          kept('a2', '/tmp/a', 2),
          kept('b1', '/tmp/b', 3),
        ]),
      );
      await clickChat(tester, 'Chat a1');
      await clickChat(tester, 'Chat b1', holding: multiSelectKey);
      final gesture = await tester.startGesture(
        tester.getCenter(inSidebar(find.text('Chat b1'))),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, -8));
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(inSidebar(find.text('Drop here to pin'))),
      );
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(keptThread(workspace, 'a1').pinned, isTrue);
      expect(keptThread(workspace, 'b1').pinned, isTrue);

      await mouseDrag(
        tester,
        tester.getCenter(inSidebar(find.textContaining('Chat b1'))),
        () =>
            tester.getTopLeft(inSidebar(find.text('Chat a2'))) +
            const Offset(20, 2),
      );
      expect(keptThread(workspace, 'a1').pinned, isTrue);
      expect(keptThread(workspace, 'b1').pinned, isTrue);
      expect(
        workspace.isManuallyOrdered(keptThread(workspace, 'a2').project),
        isFalse,
      );
    },
  );

  testWidgets(
    'a batch deletion asks nothing, and deletes only the chats selected',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          kept('a1', '/tmp/a', 1),
          kept('a2', '/tmp/a', 2),
          kept('a3', '/tmp/a', 3),
        ]),
      );
      await clickChat(tester, 'Chat a2');
      await clickChat(tester, 'Chat a3', holding: multiSelectKey);
      await tester.tap(
        inSidebar(find.text('Chat a3')),
        buttons: kSecondaryButton,
      );
      await tester.pump();
      await tester.tap(find.text('Delete 2 Agents'));
      await tester.pump();
      expect(find.text('Deleted 2 agents'), findsOneWidget);
      await tester.pump(Workspace.deleteDelay);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        workspace.threads.map((thread) => thread.record?.id),
        contains('a1'),
      );
      expect(
        workspace.threads.map((thread) => thread.record?.id),
        isNot(contains('a2')),
      );
      expect(
        workspace.threads.map((thread) => thread.record?.id),
        isNot(contains('a3')),
      );
    },
  );

  testWidgets('switching the selected agent slides the highlight smoothly', (
    tester,
  ) async {
    await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
        kept('a4', '/tmp/a', 4),
      ]),
    );
    Finder rowOf(String title) => find.ancestor(
      of: inSidebar(find.text(title)),
      matching: find.byType(IdeListRow),
    );
    final slideFill = inSidebar(
      find.byKey(const ValueKey('sidebar.selectionSlide.fill')),
    );
    final slideOutline = inSidebar(
      find.byKey(const ValueKey('sidebar.selectionSlide.outline')),
    );

    // Start settled on a1.
    await tester.tap(inSidebar(find.text('Chat a1')));
    await tester.pumpAndSettle();
    expect(slideFill, findsNothing);
    final topA1 = tester.getTopLeft(rowOf('Chat a1')).dy;
    final topA4 = tester.getTopLeft(rowOf('Chat a4')).dy;
    expect(topA4, greaterThan(topA1));

    // Clicking a4 starts the slide at a1 and hides a4's static selection box.
    await tester.tap(inSidebar(find.text('Chat a4')));
    await tester.pump();
    expect(slideFill, findsOneWidget);
    expect(slideOutline, findsOneWidget);
    expect(tester.widget<IdeListRow>(rowOf('Chat a4')).paintSelection, isFalse);
    expect(tester.getTopLeft(slideFill).dy, closeTo(topA1, 0.5));

    // Mid-animation, the highlight is between a1 and a4.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final midY = tester.getTopLeft(slideFill).dy;
    expect(midY, greaterThan(topA1 + 1));
    expect(midY, lessThan(topA4 - 1));

    // Settled, the overlay disappears and a4 paints its own highlight again.
    await tester.pumpAndSettle();
    expect(slideFill, findsNothing);
    expect(slideOutline, findsNothing);
    expect(tester.widget<IdeListRow>(rowOf('Chat a4')).selected, isTrue);
    expect(tester.widget<IdeListRow>(rowOf('Chat a4')).paintSelection, isTrue);
  });

  testWidgets('rapid keyboard navigation retargets the sliding highlight and '
      'multi-select cancels it', (tester) async {
    await pumpKept(
      tester,
      KeptCatalog([
        kept('a1', '/tmp/a', 1),
        kept('a2', '/tmp/a', 2),
        kept('a3', '/tmp/a', 3),
        kept('a4', '/tmp/a', 4),
      ]),
    );
    Finder rowOf(String title) => find.ancestor(
      of: inSidebar(find.text(title)),
      matching: find.byType(IdeListRow),
    );
    final slideFill = inSidebar(
      find.byKey(const ValueKey('sidebar.selectionSlide.fill')),
    );

    // Open a1 so the initial untouched chat is dismissed and a1 is row 0,
    // then focus the sidebar list on a1.
    await clickChat(tester, 'Chat a1');
    await tester.pumpAndSettle();
    await clickChat(tester, 'Chat a2', holding: multiSelectKey);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    final topA1 = tester.getTopLeft(rowOf('Chat a1')).dy;
    final topA2 = tester.getTopLeft(rowOf('Chat a2')).dy;
    final topA4 = tester.getTopLeft(rowOf('Chat a4')).dy;

    // Move down to a2, advance halfway, then press End to jump to a4.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final midFirst = tester.getTopLeft(slideFill).dy;
    expect(midFirst, greaterThan(topA1));
    expect(midFirst, lessThan(topA2));

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    // Retargets from the in-flight position without snapping back to a1.
    expect(tester.getTopLeft(slideFill).dy, closeTo(midFirst, 0.5));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final midSecond = tester.getTopLeft(slideFill).dy;
    expect(midSecond, greaterThan(midFirst));
    expect(midSecond, lessThan(topA4));

    // Extending selection into multi-select immediately cancels the slide.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(slideFill, findsNothing);
    expect(tester.widget<IdeListRow>(rowOf('Chat a3')).paintSelection, isTrue);
    expect(tester.widget<IdeListRow>(rowOf('Chat a4')).paintSelection, isTrue);
  });

  testWidgets('selection slide respects reduced motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
    );
    final slideFill = inSidebar(
      find.byKey(const ValueKey('sidebar.selectionSlide.fill')),
    );
    await tester.tap(inSidebar(find.text('Chat a1')));
    await tester.pump();
    await tester.tap(inSidebar(find.text('Chat a2')));
    await tester.pump();
    expect(slideFill, findsNothing);
    final rowA2 = find.ancestor(
      of: inSidebar(find.text('Chat a2')),
      matching: find.byType(IdeListRow),
    );
    expect(tester.widget<IdeListRow>(rowA2).paintSelection, isTrue);
  });

  testWidgets(
    'an expanded long project scrolls in a capped section leaving up to six other projects visible',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          for (var i = 0; i < 40; i++) kept('a$i', '/tmp/p0', i + 1),
          for (var p = 1; p <= 7; p++) kept('o$p', '/tmp/p$p', 100 + p),
        ]),
      );
      for (var p = 1; p <= 7; p++) {
        workspace.toggleCollapsed(Workspace.projectGroup('/tmp/p$p'));
      }
      await tester.pump();

      await tester.tap(inSidebar(find.textContaining('Show more')));
      await tester.pumpAndSettle();

      final group0 = Workspace.projectGroup('/tmp/p0');
      final sectionFinder = inSidebar(
        find.byKey(ValueKey('sidebar.sectionList.$group0')),
      );
      expect(sectionFinder, findsOneWidget);
      expect(inSidebar(find.text('Show less')), findsOneWidget);

      // Up to six other projects stay directly visible beneath the expanded one.
      final sidebarBottom = tester.getBottomLeft(find.byType(Sidebar)).dy;
      for (var p = 1; p <= 6; p++) {
        final header = inSidebar(find.text('p$p'));
        expect(header, findsOneWidget);
        expect(tester.getBottomLeft(header).dy, lessThan(sidebarBottom));
      }

      // Scrolling over the section scrolls the section first, keeping the outer
      // list anchored; once the section hits its bottom, further wheel events
      // chain to the outer list.
      final outerScrollable = tester.state<ScrollableState>(
        inSidebar(find.byType(Scrollable)).first,
      );
      final innerScrollable = tester.state<ScrollableState>(
        find.descendant(of: sectionFinder, matching: find.byType(Scrollable)),
      );
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      final center = tester.getCenter(sectionFinder);
      await tester.sendEventToBinding(pointer.hover(center));
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(innerScrollable.position.pixels, greaterThan(0));
      expect(outerScrollable.position.pixels, 0);

      innerScrollable.position.jumpTo(innerScrollable.position.maxScrollExtent);
      await tester.pump();
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(outerScrollable.position.pixels, greaterThan(0));

      // Collapsing back via Show less removes the capped section.
      await tester.tap(inSidebar(find.text('Show less')));
      await tester.pumpAndSettle();
      expect(sectionFinder, findsNothing);
    },
  );

  testWidgets(
    'selecting and reordering inside a capped project section reveal and map rows accurately',
    (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          for (var i = 0; i < 40; i++) kept('a$i', '/tmp/p0', i + 1),
          for (var p = 1; p <= 6; p++) kept('o$p', '/tmp/p$p', 100 + p),
        ]),
      );
      final group0 = Workspace.projectGroup('/tmp/p0');
      workspace.toggleExpanded(group0);
      await tester.pumpAndSettle();

      final sectionFinder = inSidebar(
        find.byKey(ValueKey('sidebar.sectionList.$group0')),
      );
      expect(sectionFinder, findsOneWidget);

      // Selecting an off-screen agent scrolls the inner section to reveal it.
      workspace.select(keptThread(workspace, 'a35'));
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Chat a35')), findsOneWidget);

      // Reordering inside the scrolled section uses inner scroll coordinates.
      await clickChat(tester, 'Chat a35');
      await mouseDrag(
        tester,
        tester.getCenter(inSidebar(find.text('Chat a35'))),
        () =>
            tester.getTopLeft(inSidebar(find.text('Chat a32'))) +
            const Offset(20, 2),
      );
      final project = keptThread(workspace, 'a0').project;
      final ordered = workspace.inProjectOrder(project, [
        for (var i = 0; i < 40; i++) keptThread(workspace, 'a$i'),
      ]);
      expect(
        ordered.indexOf(keptThread(workspace, 'a35')),
        lessThan(ordered.indexOf(keptThread(workspace, 'a32'))),
      );
    },
  );

  testWidgets('a lone project is not height-capped when expanded', (
    tester,
  ) async {
    final workspace = await pumpKept(
      tester,
      KeptCatalog([for (var i = 0; i < 40; i++) kept('a$i', '/tmp/p0', i + 1)]),
    );
    final group0 = Workspace.projectGroup('/tmp/p0');
    workspace.toggleExpanded(group0);
    await tester.pumpAndSettle();
    expect(
      inSidebar(find.byKey(ValueKey('sidebar.sectionList.$group0'))),
      findsNothing,
    );
  });

  testWidgets(
    'hovering a conversation row immediately scrolls overflowing titles (project and pinned) and stops on exit',
    (tester) async {
      const longProjectTitle =
          'ERP system workspace migration kickoff with extended verification checklist';
      const longPinnedTitle =
          'Pinned conversation title far too long for sidebar row width';
      final now = DateTime.now();
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          SessionRecord(
            id: 'long-proj',
            title: longProjectTitle,
            updatedAt: now.subtract(const Duration(minutes: 2)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'short-proj',
            title: 'Short title',
            updatedAt: now.subtract(const Duration(minutes: 3)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'long-pinned',
            title: longPinnedTitle,
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/alpha',
          ),
        ]),
      );
      workspace.setPinned(keptThread(workspace, 'long-pinned'), true);
      await tester.pump();

      Finder scrollForRow(Finder textFinder) {
        final row = find.ancestor(
          of: inSidebar(textFinder),
          matching: find.byType(IdeListRow),
        );
        return find.descendant(
          of: find.descendant(of: row, matching: find.byType(HoverScrollText)),
          matching: find.byType(SingleChildScrollView),
        );
      }

      // Not hovered: no horizontal scroll view mounted.
      expect(scrollForRow(find.text(longProjectTitle)), findsNothing);
      expect(scrollForRow(find.textContaining(longPinnedTitle)), findsNothing);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);

      // Hovering overflowing project row begins scrolling immediately.
      await mouse.moveTo(
        tester.getCenter(inSidebar(find.text(longProjectTitle))),
      );
      await tester.pump();
      await tester.pump();
      final projScroll = scrollForRow(find.text(longProjectTitle));
      expect(projScroll, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.widget<SingleChildScrollView>(projScroll).controller!.offset,
        greaterThan(0),
      );

      // Hovering overflowing pinned row (rich title + project label) scrolls too.
      await mouse.moveTo(
        tester.getCenter(inSidebar(find.textContaining(longPinnedTitle))),
      );
      await tester.pump();
      await tester.pump();
      expect(projScroll, findsNothing);
      final pinnedScroll = scrollForRow(find.textContaining(longPinnedTitle));
      expect(pinnedScroll, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.widget<SingleChildScrollView>(pinnedScroll).controller!.offset,
        greaterThan(0),
      );

      // Short title row does not scroll when hovered.
      await mouse.moveTo(tester.getCenter(inSidebar(find.text('Short title'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(pinnedScroll, findsNothing);
      expect(scrollForRow(find.text('Short title')), findsNothing);

      // Leaving sidebar leaves all rows truncated cleanly.
      await mouse.moveTo(const Offset(900, 450));
      await tester.pump();
    },
  );

  testWidgets(
    'nested child conversations draw middle and last tree connector lines and update on fold or detach',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      late final KernelDescriptor claude;
      claude = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: KeptCatalog([
          SessionRecord(
            id: 'parent',
            title: 'Parent thread',
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'child-1',
            title: 'First child',
            updatedAt: now.subtract(const Duration(minutes: 2)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'child-2',
            title: 'Second child',
            updatedAt: now.subtract(const Duration(minutes: 3)),
            cwd: '/tmp/alpha',
          ),
        ]),
        create: (context) => ClaudeCodeKernel(
          claude,
          context,
          start: MockClaudeCodeTransport.start,
        ),
      );
      final workspace = Workspace(kernels: [claude]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 260,
              child: Sidebar(workspace: workspace, onCollapse: () {}),
            ),
          ),
        ),
      );
      await tester.runAsync(workspace.load);
      await tester.pump();

      final parent = keptThread(workspace, 'parent');
      final child1 = keptThread(workspace, 'child-1');
      final child2 = keptThread(workspace, 'child-2');
      workspace.attachSideForTesting(child1, parent, at: 'item-1');
      workspace.attachSideForTesting(child2, parent, at: 'item-2');
      await tester.pump();

      SidebarAsideTreeLinePainter? painterFor(String title) {
        final row = find.ancestor(
          of: inSidebar(find.text(title)),
          matching: find.byType(IdeListRow),
        );
        final paint = find.ancestor(
          of: row,
          matching: find.byType(CustomPaint),
        );
        for (final widget in tester.widgetList<CustomPaint>(paint)) {
          if (widget.foregroundPainter
              case final SidebarAsideTreeLinePainter p) {
            return p;
          }
        }
        return null;
      }

      // Parent has no tree line; children get middle and last connectors.
      expect(painterFor('Parent thread'), isNull);
      expect(painterFor('First child')?.line, SidebarAsideLine.middle);
      expect(painterFor('Second child')?.line, SidebarAsideLine.last);

      // Tree trunk sits inside the indent between parent and child titles.
      final sidebarLeft = tester.getTopLeft(find.byType(Sidebar)).dx;
      final parentX =
          tester.getTopLeft(inSidebar(find.text('Parent thread'))).dx -
          sidebarLeft;
      final child1X =
          tester.getTopLeft(inSidebar(find.text('First child'))).dx -
          sidebarLeft;
      final child2X =
          tester.getTopLeft(inSidebar(find.text('Second child'))).dx -
          sidebarLeft;
      expect(child1X, greaterThan(parentX));
      expect(child2X, equals(child1X));
      expect(SidebarAsideTreeLinePainter.trunkX, greaterThan(parentX));
      expect(SidebarAsideTreeLinePainter.branchEndX, lessThan(child1X));

      // Folding asides while keeping the first child open turns it into last.
      workspace.select(child1);
      workspace.toggleAsidesFolded(parent);
      await tester.pump();
      expect(inSidebar(find.text('Second child')), findsNothing);
      expect(painterFor('First child')?.line, SidebarAsideLine.last);

      // Unfolding restores middle/last, and detaching removes the connector.
      workspace.toggleAsidesFolded(parent);
      await tester.pump();
      expect(painterFor('First child')?.line, SidebarAsideLine.middle);
      expect(painterFor('Second child')?.line, SidebarAsideLine.last);

      workspace.detach(child1);
      await tester.pump();
      expect(painterFor('First child'), isNull);
      expect(
        tester.getTopLeft(inSidebar(find.text('First child'))).dx - sidebarLeft,
        equals(parentX),
      );
      expect(painterFor('Second child')?.line, SidebarAsideLine.last);
    },
  );

  testWidgets(
    'sidebar shows running spinner throughout orchestrator mode while '
    'coordinator or any worker runs',
    (tester) async {
      final previousHostBuilder = OrchestratorRuntime.defaultHostBuilder;
      addTearDown(() {
        OrchestratorRuntime.defaultHostBuilder = previousHostBuilder;
      });

      final workspace = await pumpApp(tester);
      late WorkspaceOrchestratorHost orchHost;
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) {
        orchHost = WorkspaceOrchestratorHost(
          workspace: workspace,
          coordinatorSessionId: sessionId,
          cwd: cwd,
          stallDelay: const Duration(seconds: 60),
          liveThrottleDuration: Duration.zero,
        );
        return orchHost;
      };

      final coord = workspace.selected;
      final coordRow = find.ancestor(
        of: inSidebar(find.text(coord.title)),
        matching: find.byType(IdeListRow),
      );
      Finder coordLoader() =>
          find.descendant(of: coordRow, matching: find.byType(PixelLoader));

      // Entering orchestrator mode before any turn/worker runs stays idle.
      coord.session.enterOrchestratorMode();
      await tester.pump();
      expect(coord.session.isOrchestratorMode, isTrue);
      expect(coord.runsInBackground, isFalse);
      expect(coord.shownStatus, ThreadStatus.idle);
      expect(coordLoader(), findsNothing);

      // Coordinator streaming shows the sidebar spinner.
      coord.session.send(const ComposerMessage(text: '并行处理两个子任务'));
      await tester.pump();
      expect(coord.status, ThreadStatus.running);
      expect(coord.shownStatus, ThreadStatus.running);
      expect(coordLoader(), findsOneWidget);

      // Stopping coordinator before spawning workers returns the row to idle.
      coord.session.stop();
      for (var i = 0; i < 20 && coord.session.isStreaming; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump();
      expect(coord.session.isStreaming, isFalse);
      expect(coord.status, isNot(ThreadStatus.running));
      expect(coord.runsInBackground, isFalse);
      expect(coord.shownStatus, ThreadStatus.idle);
      expect(coordLoader(), findsNothing);

      // Spawn a hidden worker with a distinct session id and start its turn
      // while coordinator is idle (mirroring coordinator finishing its turn
      // and waiting for board wake).
      final workerKernel = _OrchSidebarWorkerKernel('orch-worker-sidebar-1');
      final workerDesc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt,
        description: '',
        create: (_) => workerKernel,
      );
      final worker = workspace.startAgent(
        coord.project,
        kernel: workerDesc,
        hideFromSidebar: true,
        parentSessionId: coord.id,
      );
      final workerSessionId =
          worker.session.sessionId ?? 'orch-worker-sidebar-1';
      await coord.session.orchestrator.recordSpawn(
        name: 'worker-1',
        sessionId: workerSessionId,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Implement fix',
      );
      orchHost.attachWorkerThread('worker-1', worker);
      worker.session.send(const ComposerMessage(text: '开始执行子任务'));
      await tester.pump();
      expect(workspace.listsInSidebar(worker), isFalse);
      expect(workspace.listsInSidebar(coord), isTrue);
      expect(coord.session.isStreaming, isFalse);
      expect(coord.status, isNot(ThreadStatus.running));
      expect(coord.session.hasRunningOrchestratorMembers, isTrue);
      expect(coord.runsInBackground, isTrue);
      expect(coord.shownStatus, ThreadStatus.running);
      expect(coordLoader(), findsOneWidget);

      // Stopping all workers clears the sidebar spinner once worker stops.
      coord.session.stopOrchestratorMembers();
      await tester.pump();
      expect(coord.session.hasRunningOrchestratorMembers, isFalse);
      expect(coord.runsInBackground, isFalse);
      expect(coord.shownStatus, ThreadStatus.idle);
      expect(coordLoader(), findsNothing);

      // Waking the worker while coordinator is idle brings the spinner back.
      worker.session.send(const ComposerMessage(text: '继续第二阶段'));
      await tester.pump();
      expect(coord.session.isStreaming, isFalse);
      expect(coord.runsInBackground, isTrue);
      expect(coord.shownStatus, ThreadStatus.running);
      expect(coordLoader(), findsOneWidget);

      // Exiting orchestrator mode while a worker is still live keeps showing
      // running until that worker actually stops.
      coord.session.exitOrchestratorMode();
      await tester.pump();
      expect(coord.session.isOrchestratorMode, isFalse);
      expect(coord.shownStatus, ThreadStatus.running);
      expect(coordLoader(), findsOneWidget);

      workerKernel.finishLastTurn();
      await tester.pump();
      expect(coord.runsInBackground, isFalse);
      expect(coord.shownStatus, ThreadStatus.idle);
      expect(coordLoader(), findsNothing);
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets('sidebar inline rename summarizes into the field and saves on '
      'Enter (#1640)', (tester) async {
    final summary = Completer<String?>();
    final asked = <String>[];
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1)]),
      readHistory: (_) async => [
        {
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Fix login redirect loop'},
            ],
          },
          'uuid': 'u1',
          'sessionId': 'a1',
          'cwd': '/tmp/a',
          'timestamp': '2026-10-01T00:00:00.000Z',
        },
      ],
      titler: (message, {model, location, session}) {
        asked.add(message);
        return summary.future;
      },
    );
    final thread = keptThread(workspace, 'a1');
    await tester.tap(
      inSidebar(find.text('Chat a1')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Summarize into a new title'), findsOneWidget);
    await tester.tap(find.text('Rename'));
    await tester.pump();

    final sparkle = find.descendant(
      of: inSidebar(find.byType(InlineRenameField)),
      matching: find.byIcon(Codicons.sparkle),
    );
    expect(sparkle, findsOneWidget);
    await tester.tap(sparkle);
    await tester.pump();
    expect(inSidebar(find.byIcon(Codicons.loading)), findsOneWidget);

    summary.complete('Login redirect fix');
    await tester.pump();
    final field = tester.widget<TextField>(
      inSidebar(find.byType(TextField)).last,
    );
    expect(field.controller!.text, 'Login redirect fix');
    expect(asked, ['Fix login redirect loop']);
    // Kept in the field until submitted.
    expect(thread.title, 'Chat a1');

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(thread.title, 'Login redirect fix');
    thread.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('sidebar context menu regenerates title directly, waits for '
      'closed history, guards duplicate taps, and handles failures (#1640)', (
    tester,
  ) async {
    var calls = 0;
    final pending = <Completer<String?>>[];
    final historyGate = Completer<List<Map<String, Object?>>>();
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1), kept('a2', '/tmp/a', 2)]),
      readHistory: (_) => historyGate.future,
      titler: (message, {model, location, session}) {
        calls++;
        final completer = Completer<String?>();
        pending.add(completer);
        return completer.future;
      },
    );
    final thread = keptThread(workspace, 'a1');
    expect(thread.isOpen, isFalse);

    // Right-clicking unopened a1 offers summarize without opening it first.
    expect(thread.isOpen, isFalse);
    await tester.tap(
      inSidebar(find.text('Chat a1')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Summarize into a new title'), findsOneWidget);
    expect(thread.isOpen, isFalse);

    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(thread.isOpen, isTrue);
    expect(inSidebar(find.byIcon(Codicons.loading)), findsOneWidget);

    // Re-opening the menu while generating shows Summarizing… and ignores tap.
    await tester.tap(
      inSidebar(find.text('Chat a1')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Summarizing…'), findsOneWidget);
    await tester.tap(find.text('Summarizing…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    historyGate.complete([
      {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Improve sidebar title menu'},
          ],
        },
        'uuid': 'u1',
        'sessionId': 'a1',
        'cwd': '/tmp/a',
        'timestamp': '2026-10-01T00:00:00.000Z',
      },
    ]);
    await tester.pump();
    expect(calls, 1);

    pending.last.complete('Sidebar title menu');
    await tester.pump();
    expect(thread.title, 'Sidebar title menu');
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);

    // Null or error leaves the current title intact, shows a notice toast, and
    // clears the spinner.
    await tester.tap(
      inSidebar(find.text('Sidebar title menu')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(calls, 2);
    pending.last.complete(null);
    await tester.pump();
    expect(thread.title, 'Sidebar title menu');
    expect(find.text('No title could be had. Try again'), findsOneWidget);
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);

    await tester.tap(
      inSidebar(find.text('Sidebar title menu')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(calls, 3);
    pending.last.completeError(StateError('boom'));
    await tester.pump();
    expect(thread.title, 'Sidebar title menu');
    expect(find.text('No title could be had. Try again'), findsOneWidget);
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);

    // A manual rename while regeneration is in flight is not overwritten.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(
      inSidebar(find.text('Sidebar title menu')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(calls, 4);
    workspace.rename(thread, 'Manual user title');
    await tester.pump();
    pending.last.complete('Stale generated title');
    await tester.pump();
    expect(thread.title, 'Manual user title');
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);

    // Wait for the previous menu fade-out to complete.
    await tester.pump(const Duration(milliseconds: 200));
    // Multi-selection hides the single-thread summarize action.
    await clickChat(tester, 'Manual user title');
    await tester.pump();
    await tester.sendKeyDownEvent(multiSelectKey);
    await clickChat(tester, 'Chat a2');
    await tester.sendKeyUpEvent(multiSelectKey);
    await tester.pump();
    await tester.tap(
      inSidebar(find.text('Chat a2')),
      buttons: kSecondaryButton,
    );
    await tester.pump();
    expect(find.text('Summarize into a new title'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    thread.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('hides summarize action and sparkle without titler or on an '
      'empty chat in both sidebar and title bar (#1640)', (tester) async {
    final workspace = await pumpApp(tester);
    final thread = threadNamed(workspace, 'Rate limit per API key');
    await tester.tap(
      inSidebar(find.textContaining(thread.title)),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Summarize into a new title'), findsNothing);
    await tester.tap(find.text('Rename'));
    await tester.pump();
    expect(
      find.descendant(
        of: inSidebar(find.byType(InlineRenameField)),
        matching: find.byIcon(Codicons.sparkle),
      ),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // Top title bar matches when titler is null.
    await clickChat(tester, thread.title);
    await tester.pump();
    final title = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.text(thread.title),
    );
    await tester.tap(title);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(title);
    await tester.pump();
    expect(
      find.descendant(
        of: find.descendant(
          of: find.byType(ChatScreen),
          matching: find.byType(InlineRenameField),
        ),
        matching: find.byIcon(Codicons.sparkle),
      ),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('hides summarize action and sparkle on an empty chat even with '
      'a titler configured (#1640)', (tester) async {
    final withTitler = await pumpKept(
      tester,
      KeptCatalog([kept('a1', '/tmp/a', 1)]),
      titler: (message, {model, location, session}) async => 'Unused',
    );
    final empty = withTitler.create(project: const Project('a', '/tmp/a'));
    withTitler.rename(empty, 'Empty chat');
    withTitler.select(empty);
    await tester.pump();
    await tester.tap(
      inSidebar(find.textContaining('Empty chat')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Summarize into a new title'), findsNothing);
    await tester.tap(find.text('Rename'));
    await tester.pump();
    expect(
      find.descendant(
        of: inSidebar(find.byType(InlineRenameField)),
        matching: find.byIcon(Codicons.sparkle),
      ),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // Top title bar matches on the same empty chat.
    final title = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.text('Empty chat'),
    );
    await tester.tap(title);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(title);
    await tester.pump();
    expect(
      find.descendant(
        of: find.descendant(
          of: find.byType(ChatScreen),
          matching: find.byType(InlineRenameField),
        ),
        matching: find.byIcon(Codicons.sparkle),
      ),
      findsNothing,
    );
    empty.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('regenerated title survives non-manual title updates, keeps '
      'running status and aside indent intact, and yields to manual rename '
      '(#1640)', (tester) async {
    final pending = <Completer<String?>>[];
    final workspace = await pumpKept(
      tester,
      KeptCatalog([kept('parent', '/tmp/a', 1), kept('aside-1', '/tmp/a', 2)]),
      readHistory: (_) async => [
        {
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Investigate sidebar title replay'},
            ],
          },
          'uuid': 'u1',
          'sessionId': 'aside-1',
          'cwd': '/tmp/a',
          'timestamp': '2026-10-01T00:00:00.000Z',
        },
      ],
      titler: (message, {model, location, session}) {
        final completer = Completer<String?>();
        pending.add(completer);
        return completer.future;
      },
    );

    // 1. A non-manual automatic title update arriving while regeneration is
    // in flight must not cause the user-requested title to be discarded, and
    // a running thread must keep its leading running indicator alongside the
    // trailing regeneration spinner.
    final fresh = workspace.create(project: const Project('a', '/tmp/a'));
    fresh.session.send(
      const ComposerMessage(text: 'Investigate sidebar title race'),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    // Once its CLI tells its id, _titleAfter enters [titler].
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(pending.length, 1);
    expect(fresh.status, ThreadStatus.running);
    expect(fresh.title, 'Investigate sidebar title race');

    await tester.tap(
      inSidebar(find.text('Investigate sidebar title race')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(pending.length, 2);
    // Leading PixelLoader and trailing loading spinner are both visible.
    expect(inSidebar(find.byType(PixelLoader)), findsOneWidget);
    expect(inSidebar(find.byIcon(Codicons.loading)), findsOneWidget);

    // Automatic titler finishes first and updates thread.title (non-manual).
    pending[0].complete('Auto first title');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(fresh.title, 'Auto first title');

    // User-triggered regeneration finishes next and must still apply.
    pending[1].complete('User regenerated title');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(fresh.title, 'User regenerated title');
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);
    fresh.session.stop();
    await tester.pump();

    // 2. Regenerating an idle aside row must not shift its title indent, and
    // an explicit manual rename in flight must still prevent overwriting.
    final parent = keptThread(workspace, 'parent');
    final aside = keptThread(workspace, 'aside-1');
    workspace.attachSideForTesting(aside, parent, at: 'item-1');
    await tester.pump();

    final asideDxBefore = tester
        .getTopLeft(inSidebar(find.text('Chat aside-1')))
        .dx;
    await tester.tap(
      inSidebar(find.text('Chat aside-1')),
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Summarize into a new title'));
    await tester.pump();
    expect(pending.length, 3);
    expect(inSidebar(find.byIcon(Codicons.loading)), findsOneWidget);
    expect(
      tester.getTopLeft(inSidebar(find.text('Chat aside-1'))).dx,
      asideDxBefore,
    );

    workspace.rename(aside, 'Pinned manual name');
    await tester.pump();
    pending[2].complete('Stale aside title');
    await tester.pump();
    expect(aside.title, 'Pinned manual name');
    expect(inSidebar(find.byIcon(Codicons.loading)), findsNothing);

    aside.session.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'workspace removal uses remove icon/copy and undo toasts state session retention',
    (tester) async {
      final member = paths.absolute('work', 'client');
      final other = paths.absolute('work', 'beta');
      final spacePath = paths.absolute('storage', 'ws1');
      const longTitle =
          'Investigate a very long session title that would truncate inline toast text';
      final workspace = await pumpKept(
        tester,
        KeptCatalog([
          SessionRecord(
            id: 'a',
            title: longTitle,
            updatedAt: DateTime.now().subtract(const Duration(minutes: 1)),
            cwd: member,
          ),
          SessionRecord(
            id: 'b',
            title: 'Beta chat',
            updatedAt: DateTime.now().subtract(const Duration(minutes: 2)),
            cwd: other,
          ),
        ]),
        preferences: MemoryPreferenceStore({
          'workspaces': [
            {
              'id': 'ws1',
              'name': 'Client workspace',
              'path': spacePath,
              'folders': [member],
            },
          ],
        }),
      );
      workspace.sidebarGrouping = 'project';
      await tester.pump();

      // Workspace menu uses Remove Workspace + non-destructive icon, never a
      // delete trash icon.
      await tester.tap(
        inSidebar(find.text('Client workspace')),
        buttons: kSecondaryButton,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Remove Workspace'), findsOneWidget);
      expect(find.text('Delete Workspace'), findsNothing);
      final removeWorkspaceRow = find.ancestor(
        of: find.text('Remove Workspace'),
        matching: find.byType(Row),
      );
      expect(
        find.descendant(
          of: removeWorkspaceRow.first,
          matching: find.byIcon(Icons.visibility_off_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: removeWorkspaceRow.first,
          matching: find.byIcon(Icons.delete_outline_rounded),
        ),
        findsNothing,
      );

      // Removing a workspace shows the kept-sessions detail and can be undone.
      await tester.tap(find.text('Remove Workspace'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Removed workspace “Client workspace”'), findsOneWidget);
      expect(find.text('Folders and sessions are kept'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(inSidebar(find.text('Client workspace')), findsOneWidget);
      expect(workspace.workspaces, hasLength(1));

      // Letting the undo window elapse forgets the workspace while keeping its
      // member folder sessions intact.
      await pickFromMenu(tester, 'Client workspace', 'Remove Workspace');
      await tester.pump(Workspace.deleteDelay);
      await tester.pump(const Duration(milliseconds: 300));
      expect(workspace.workspaces, isEmpty);
      expect(inSidebar(find.text('Client workspace')), findsNothing);
      expect(workspace.threads.any((t) => t.record?.id == 'a'), isTrue);

      // Removing a project from the list also clarifies sessions are kept.
      await pickFromMenu(tester, 'beta', 'Remove from List');
      expect(find.text('Removed “beta” from the list'), findsOneWidget);
      expect(find.text('Folders and sessions are kept'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(inSidebar(find.text('beta')), findsOneWidget);

      // Deleting a session clarifies that session history will be deleted even
      // when the title itself is long.
      await tester.tap(
        inSidebar(find.text(longTitle)),
        buttons: kSecondaryButton,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Delete'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Deleted “$longTitle”'), findsOneWidget);
      expect(find.text('Session history will be deleted'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(inSidebar(find.text(longTitle)), findsOneWidget);
    },
  );
}

class _OrchSidebarWorkerKernel implements AgentKernel {
  _OrchSidebarWorkerKernel(this.sessionId);

  @override
  final String sessionId;

  @override
  late final KernelDescriptor descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.bolt,
    description: '',
    create: (_) => this,
  );

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();
  int _seq = 0;
  String? _activeTurnId;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  void send(KernelTurn turn) {
    _activeTurnId = turn.id;
    _events.add(TurnStarted(++_seq, turn.id));
  }

  void finishLastTurn() {
    final turnId = _activeTurnId;
    if (turnId == null || _events.isClosed) return;
    _activeTurnId = null;
    _events.add(TurnEnded(++_seq, turnId));
  }

  @override
  void cancel() {
    final turnId = _activeTurnId;
    if (turnId == null || _events.isClosed) return;
    _activeTurnId = null;
    _events.add(TurnEnded(++_seq, turnId, interrupted: true));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void restart() {}

  @override
  Future<void> get stopped => _stopped.future;

  @override
  void dispose() {
    if (!_stopped.isCompleted) _stopped.complete();
    unawaited(_events.close());
  }
}
