import 'dart:ui' show AppExitResponse, Rect;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/window/app_windows.dart';
import 'package:baocode/window/code_args.dart';
import 'package:baocode/window/window_frame.dart';
import 'package:baocode/window/window_settings.dart';
import 'package:baocode/workspace/main_window.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';

import 'fake_window_host.dart';

const _screen = ScreenArea('main', Rect.fromLTWH(0, 25, 1440, 875));

/// The app's windows over a fake system; each window's workbench a
/// [FakeDelegate], there as soon as the window is.
class _Harness {
  _Harness(
    WidgetTester tester, {
    bool available = true,
    Map<String, Object?>? kept,
    this.mainWindow = MainWindow.chat,
    bool quitsWithLastWindow = false,
    this.tray = false,
    this.trayIconUp,
    this.requestFiles = const {},
    this.files = const {},
  }) : host = FakeWindowHost(tester.view, available: available),
       store = MemoryPreferenceStore(kept),
       workspace = Workspace.mock(),
       directories = {'/w/a', '/w/b', '/w/c'} {
    windows = AppWindows(
      host: host,
      workspace: workspace,
      l10n: () => englishLocalizations,
      store: store,
      settings: () => settings,
      mainWindow: () => mainWindow,
      updateSetting: (key, value) => written.add((key, value)),
      isDirectory: (path) async => directories.contains(path),
      takeFile: (path) async => requestFiles[path],
      exists: (path) async =>
          directories.contains(path) || files.contains(path),
      hasTray: () => tray,
      ensureTray: () async => trayIconUp ?? tray,
      quit: () async {
        quits++;
        return quitResponse;
      },
      nextFrame: () async {},
      quitsWithLastWindow: quitsWithLastWindow,
    );
    windows.chat.attach(chatDelegate);
    // A window's workbench comes with it (and again with a folder in its
    // place).
    windows.addListener(() {
      for (final window in windows.ideWindows) {
        if (window.delegate == null) {
          final delegate = FakeDelegate(context: context, log: host.log);
          delegates[window.viewId] = delegate;
          window.attach(delegate);
        }
      }
    });
  }

  final FakeWindowHost host;
  final MemoryPreferenceStore store;
  final Workspace workspace;
  late final AppWindows windows;
  final Set<String> directories;
  final Map<String, String> requestFiles;
  final Set<String> files;
  MainWindow mainWindow;
  WindowSettings settings = const WindowSettings(
    ideWindows: IdeWindows.separate,
  );

  /// The settings written back to settings.json.
  final List<(String, Object?)> written = [];
  bool tray;
  bool? trayIconUp;
  int quits = 0;
  AppExitResponse quitResponse = AppExitResponse.exit;

  /// Where dialogs show (see [showDialogs]).
  BuildContext? context;
  late final FakeDelegate chatDelegate = FakeDelegate(context: context);
  final Map<int, FakeDelegate> delegates = {};

  AppWindow window(String? folder) =>
      windows.ideWindows.firstWhere((window) => window.folder == folder);

  FakeDelegate delegateOf(String? folder) => delegates[window(folder).viewId]!;

  List<String?> get folders => [
    for (final window in windows.ideWindows) window.folder,
  ];

  /// The folders of the windows, the one in front first (`chat` for the
  /// chat's, `agent` for an agent's).
  List<String?> get order => [
    for (final window in windows.windows)
      window.isChat
          ? 'chat'
          : window.isAgent
          ? 'agent'
          : window.folder,
  ];

  Future<void> start() async {
    await windows.start();
  }

  /// A navigator for the dialogs to show in, as each window has one.
  Future<void> showDialogs(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            this.context = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    chatDelegate.context = context;
    for (final delegate in delegates.values) {
      delegate.context = context;
    }
  }
}

IdeDocument _doc(String path) => IdeDocument(path, 'text');

void main() {
  group('without windows of its own', () {
    testWidgets('the IDE shows in the main window; its entries go there', (
      tester,
    ) async {
      final harness = _Harness(tester, available: false);
      await harness.start();
      expect(harness.windows.multi, isFalse);
      expect(harness.workspace.ideWindows, isNull);

      await harness.windows.showFolder('/w/a');
      expect(harness.chatDelegate.folders, ['/w/a']);
      await harness.windows.handleCode(
        CodeArgs.parse(['-g', '/w/x.txt:4'], cwd: '/'),
      );
      expect(harness.chatDelegate.opened, [
        [const CodeTarget('/w/x.txt', line: 4, local: true)],
      ]);
      expect(harness.host.created, isEmpty);
    });
  });

  group('opening', () {
    testWidgets('a folder opens its window once; again, that one comes in '
        'front', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      expect(harness.windows.multi, isTrue);

      final a = await harness.windows.showFolder('/w/a');
      await harness.windows.showFolder('/w/b');
      expect(harness.folders, ['/w/a', '/w/b']);
      expect(harness.host.titles[a!.viewId], 'a — BaoCode');
      expect(harness.order, ['/w/b', '/w/a', 'chat']);

      expect(await harness.windows.showFolder('/w/a'), same(a));
      expect(harness.host.created, hasLength(2));
      expect(harness.order, ['/w/a', '/w/b', 'chat']);
      expect(harness.host.focused, a.viewId);
      // The Window menu, the Dock's and the tray's list them.
      expect(
        [for (final entry in harness.host.menu) entry.title],
        ['Chat', 'a', 'b'],
      );
    });

    testWidgets('Open in Fast Ide: the folder\'s window, the agent its tab', (
      tester,
    ) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = harness.workspace.threads.first;
      harness.workspace.openInIde(thread);
      await tester.pump();

      final window = harness.window(thread.project.path);
      expect(harness.delegates[window.viewId]!.agents, [thread]);
      expect(harness.workspace.ideChats(thread.project.path), contains(thread));
      // Its chat shows in the IDE's window, and in the chat's.
      expect(harness.workspace.isShown(thread), isTrue);

      harness.workspace.openInIde(thread);
      await tester.pump();
      expect(harness.host.created, hasLength(1));
    });

    testWidgets('New Window opens an empty one, its welcome', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      await harness.windows.newWindow();
      await harness.windows.newWindow();
      expect(harness.folders, [null, null]);
      expect(harness.host.created.first.title, 'Welcome — BaoCode');
    });

    testWidgets('a workspace window is named by its workspace, not its folder '
        'id', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final workspace = harness.workspace.createWorkspace('中台综合项目', [
        '/w/a',
        '/w/b',
      ])!;
      harness.directories.add(workspace.path);
      final window = (await harness.windows.showFolder(workspace.path))!;
      String menuTitle() => harness.host.menu
          .firstWhere((entry) => entry.viewId == window.viewId)
          .title;
      expect(harness.host.created.last.title, '中台综合项目 — BaoCode');
      expect(menuTitle(), '中台综合项目');

      // Renamed, its window and its menu entry follow.
      harness.workspace.updateWorkspace(workspace, name: '综合项目管理');
      await tester.pump();
      expect(harness.host.titles[window.viewId], '综合项目管理 — BaoCode');
      expect(menuTitle(), '综合项目管理');
    });

    testWidgets('window.newWindowDimensions: inherit, below and right of the '
        'one in front; maximized', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      harness.host.screenAreas = const [_screen];
      harness.host.frames[0] = const WindowFrame(
        Rect.fromLTWH(100, 100, 800, 600),
        screen: 'main',
      );
      harness.settings = const WindowSettings(
        ideWindows: IdeWindows.separate,
        newWindowDimensions: NewWindowDimensions.inherit,
      );
      await harness.windows.newWindow();
      expect(
        harness.host.created.last.frame,
        const WindowFrame(Rect.fromLTWH(130, 130, 800, 600), screen: 'main'),
      );

      harness.settings = const WindowSettings(
        ideWindows: IdeWindows.separate,
        newWindowDimensions: NewWindowDimensions.maximized,
      );
      await harness.windows.newWindow();
      expect(harness.host.created.last.frame!.maximized, isTrue);

      harness.settings = const WindowSettings(ideWindows: IdeWindows.separate);
      await harness.windows.newWindow();
      expect(harness.host.created.last.frame, isNull);
    });
  });

  group('the code command', () {
    Future<_Harness> started(WidgetTester tester) async {
      final harness = _Harness(tester);
      await harness.start();
      return harness;
    }

    Future<void> code(_Harness harness, List<String> args) =>
        harness.windows.handleCode(CodeArgs.parse(args, cwd: '/w'));

    testWidgets('code --version and the like (tools asking in the '
        'background) open no window', (tester) async {
      final harness = await started(tester);
      await code(harness, ['--version']);
      await code(harness, ['--list-extensions']);
      await code(harness, ['--install-extension', 'anthropic.claude-code']);
      expect(harness.host.created, isEmpty);
    });

    testWidgets('code <folder>: its window, opened once', (tester) async {
      final harness = await started(tester);
      await code(harness, ['a']);
      await code(harness, ['b']);
      await code(harness, ['a']);
      expect(harness.folders, ['/w/a', '/w/b']);
      expect(harness.order.first, '/w/a');
    });

    testWidgets(
      'code reopens a saved SSH project, focuses it once open, and rejects '
      'unknown or hidden ones',
      (tester) async {
        final harness = await started(tester);
        const saved = 'ssh://dev:2222/srv/my app#1+';
        const hidden = 'ssh://dev:2222/srv/hidden';
        harness.workspace.noteIdeFolder(saved);
        harness.workspace.noteIdeFolder(hidden);
        harness.workspace.hideProject(const Project('hidden', hidden));

        await code(harness, [saved]);
        expect(harness.folders, [saved]);
        expect(harness.host.created, hasLength(1));

        // Open a local window, then reopen the saved SSH project: focuses the
        // existing window instead of opening a second one.
        await code(harness, ['a']);
        expect(harness.order.first, '/w/a');
        await code(harness, [saved]);
        expect(harness.folders, [saved, '/w/a']);
        expect(harness.order.first, saved);

        // Unknown and hidden remote locations are ignored without opening a
        // new window.
        await code(harness, ['ssh://dev:2222/srv/other']);
        await code(harness, [hidden]);
        expect(harness.folders, [saved, '/w/a']);

        // A mixed request still opens valid local targets.
        await code(harness, ['ssh://dev:2222/srv/other', 'b']);
        expect(harness.folders, [saved, '/w/a', '/w/b']);
      },
    );

    testWidgets(
      'code opens a saved recent remote file without marking it local',
      (tester) async {
        final harness = await started(tester);
        const saved = 'ssh://dev:2222/srv/app';
        const remoteFile = 'ssh://dev:2222/srv/app/lib/main.dart';
        harness.workspace.noteIdeFolder(saved);
        harness.workspace.addRecentFile(remoteFile);

        await code(harness, [saved]);
        await code(harness, [remoteFile]);
        expect(harness.delegateOf(saved).opened, [
          [const CodeTarget(remoteFile)],
        ]);

        // An unknown remote file is rejected.
        await code(harness, ['ssh://dev:2222/srv/app/lib/other.dart']);
        expect(harness.delegateOf(saved).opened, hasLength(1));
      },
    );

    testWidgets(
      'cold launch for a rejected SSH request shows the chat window instead '
      'of leaving the app windowless',
      (tester) async {
        final harness = await started(tester);
        await harness.windows.prepareLaunch(request: LaunchRequest.ide);
        await harness.windows.restore();
        expect(harness.windows.chat.shown, isFalse);

        await code(harness, ['ssh://unknown/srv/app']);
        expect(harness.folders, isEmpty);
        expect(harness.windows.chat.shown, isTrue);
      },
    );

    testWidgets('code <file>: the window that has it, at the line', (
      tester,
    ) async {
      final harness = await started(tester);
      await code(harness, ['a']);
      await code(harness, ['b']);
      await code(harness, ['-g', 'a/lib/main.dart:3:4']);
      expect(harness.delegateOf('/w/a').opened, [
        [
          const CodeTarget(
            '/w/a/lib/main.dart',
            line: 3,
            column: 4,
            local: true,
          ),
        ],
      ]);
      expect(harness.order.first, '/w/a');
      expect(harness.workspace.recentFiles.first, '/w/a/lib/main.dart');
    });

    testWidgets('code <file>:line:col without -g (as launch-editor gives '
        'it): the file at the line, unless one has that name', (tester) async {
      final harness = _Harness(
        tester,
        files: const {'/w/a/x.vue', '/w/a/y.txt:2'},
      );
      await harness.start();
      await code(harness, ['a']);
      await code(harness, ['a/x.vue:58:11', 'a/y.txt:2', 'a/z.txt:3']);
      expect(harness.delegateOf('/w/a').opened, [
        [
          const CodeTarget('/w/a/x.vue', line: 58, column: 11, local: true),
          const CodeTarget('/w/a/y.txt:2', local: true),
          const CodeTarget('/w/a/z.txt:3', local: true),
        ],
      ]);
    });

    testWidgets('code <file> no window has: the one last in front; with none, '
        'a new one', (tester) async {
      final harness = await started(tester);
      await code(harness, ['/tmp/notes.txt']);
      expect(harness.folders, [null]);
      expect(harness.delegateOf(null).opened, [
        [const CodeTarget('/tmp/notes.txt', local: true)],
      ]);

      await code(harness, ['a']);
      await code(harness, ['/tmp/todo.txt']);
      expect(harness.delegateOf('/w/a').opened, [
        [const CodeTarget('/tmp/todo.txt', local: true)],
      ]);
      expect(harness.host.created, hasLength(2));
    });

    testWidgets('code -n <file>: a new window; code -n: an empty one', (
      tester,
    ) async {
      final harness = await started(tester);
      await code(harness, ['a']);
      await code(harness, ['-n', 'a/x.dart']);
      expect(harness.folders, ['/w/a', null]);
      expect(harness.delegateOf(null).opened, [
        [const CodeTarget('/w/a/x.dart', local: true)],
      ]);
      expect(harness.delegateOf('/w/a').opened, isEmpty);

      await code(harness, ['-n']);
      expect(harness.folders, ['/w/a', null, null]);
    });

    testWidgets('code -r <folder>: in the window last in front', (
      tester,
    ) async {
      final harness = await started(tester);
      await code(harness, ['a']);
      final window = harness.window('/w/a');
      await code(harness, ['-r', 'b']);
      expect(harness.folders, ['/w/b']);
      expect(window.folder, '/w/b');
      expect(harness.host.created, hasLength(1));
      expect(harness.host.titles[window.viewId], 'b — BaoCode');

      // A file, there too, though another window had it.
      await code(harness, ['c']);
      harness.windows.focus(window);
      await code(harness, ['-r', 'c/x.dart']);
      expect(harness.delegateOf('/w/b').opened, [
        [const CodeTarget('/w/c/x.dart', local: true)],
      ]);
    });

    testWidgets('code alone: the window last in front, or a new one', (
      tester,
    ) async {
      final harness = await started(tester);
      await code(harness, []);
      expect(harness.folders, [null]);
      await code(harness, ['a']);
      harness.windows.showChat();
      await code(harness, []);
      expect(harness.host.created, hasLength(2));
      expect(harness.order.first, '/w/a');
    });

    testWidgets('code in a remote host\'s terminal: its folders and files '
        'there, told apart by the host', (tester) async {
      final harness = await started(tester);
      const types = {
        '/srv/app': 'directory',
        '/srv/app/x.vue': 'file',
        '/srv/app/y.txt': 'file',
      };
      Future<String?> remote(List<String> args) =>
          harness.windows.handleRemoteCode(
            'dev@box',
            '/srv',
            args,
            stat: (path) async => types[path],
          );

      expect(await remote(['app']), isNull);
      await tester.pump();
      expect(harness.folders, ['ssh://dev@box/srv/app']);

      // `file:line:col` without -g, as launch-editor gives it.
      expect(await remote(['app/x.vue:58:11', 'app/y.txt']), isNull);
      await tester.pump();
      expect(harness.delegateOf('ssh://dev@box/srv/app').opened, [
        [
          const CodeTarget('ssh://dev@box/srv/app/x.vue', line: 58, column: 11),
          const CodeTarget('ssh://dev@box/srv/app/y.txt'),
        ],
      ]);

      // Said back to the terminal, nothing opened.
      expect(await remote(['--version']), contains('only opens'));
      expect(harness.host.created, hasLength(1));
    });

    testWidgets('requests: the marker and arguments (Windows), the script\'s '
        'file (macOS), plain paths (the Dock, Finder)', (tester) async {
      final harness = _Harness(
        tester,
        requestFiles: {'/tmp/1.baocode-cli': '/w\n-g\nb/y.dart:9\n'},
      );
      await harness.start();
      await harness.windows.openRequested([CodeArgs.requestMarker, '/w', 'a']);
      expect(harness.folders, ['/w/a']);

      await harness.windows.openRequested(['/tmp/1.baocode-cli', '/w/c']);
      expect(harness.folders, ['/w/a', '/w/c']);
      // The request first: its file to the window last in front, a's.
      expect(harness.delegateOf('/w/a').opened, [
        [const CodeTarget('/w/b/y.dart', line: 9, local: true)],
      ]);
    });

    testWidgets('dropped on a window: a folder opens its own, a file opens '
        'there', (tester) async {
      final harness = await started(tester);
      await code(harness, ['a']);
      final a = harness.window('/w/a');
      expect(
        harness.windows.dropped(a.viewId, const [
          ComposerFile('/w/b', directory: true),
          ComposerFile('/tmp/z.txt'),
        ]),
        isTrue,
      );
      await tester.pump();
      expect(harness.folders, ['/w/a', '/w/b']);
      expect(harness.delegateOf('/w/a').opened, [
        [const CodeTarget('/tmp/z.txt', local: true)],
      ]);
    });

    testWidgets('local file dropped on an SSH window opens there as local', (
      tester,
    ) async {
      final harness = await started(tester);
      await harness.windows.showFolder('ssh://dev@box/srv/app');
      final remote = harness.window('ssh://dev@box/srv/app');
      expect(
        harness.windows.dropped(remote.viewId, const [
          ComposerFile('/Users/me/profile.conf'),
        ]),
        isTrue,
      );
      await tester.pump();
      expect(harness.delegateOf('ssh://dev@box/srv/app').opened, [
        [const CodeTarget('/Users/me/profile.conf', local: true)],
      ]);
    });
  });

  group('Open with BaoCode', () {
    String agentTitle(String title) => '$title — BaoCode';

    testWidgets('a folder: a new agent in it, as its project, in a new '
        'narrow window of its own, each time', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      await harness.windows.showFolder('/w/b');
      final created = harness.host.created.length;
      await harness.windows.openRequested([
        CodeArgs.agentRequestMarker,
        '/w/a',
      ]);
      final window = harness.windows.agentWindows.single;
      final thread = window.thread!;
      expect(thread.project.path, '/w/a');
      expect(thread.session.draft.pendingFiles, isEmpty);
      // Not the chat's window, nor its panes.
      expect(harness.chatDelegate.agents, isEmpty);
      expect(harness.workspace.current, isNot(same(thread)));
      expect(harness.workspace.isShown(thread), isTrue);
      expect(harness.host.created, hasLength(created + 1));
      expect(harness.host.created.last.width, AppWindows.agentWidth);
      expect(
        harness.host.created.last.title,
        agentTitle(englishLocalizations.agentUntitled),
      );
      expect(harness.order.first, 'agent');
      expect(harness.host.focused, window.viewId);

      // Again, the same folder: another window, another agent.
      await harness.windows.openAgent(['/w/a']);
      expect(harness.windows.agentWindows, hasLength(2));
      expect(harness.windows.agentWindows.last.thread, isNot(same(thread)));
      expect(harness.host.created, hasLength(created + 2));
      expect(
        [for (final entry in harness.host.menu) entry.title],
        [
          'Chat',
          'b',
          englishLocalizations.agentUntitled,
          englishLocalizations.agentUntitled,
        ],
      );
    });

    testWidgets('a file: in the composer, as if pasted; the agent in the '
        'project it is in, else in its folder', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = (await harness.windows.openAgent([
        '~/code/baocode/lib/main.dart',
      ]))!;
      expect(thread.project.path, '~/code/baocode');
      expect(thread.session.draft.pendingFiles, const [
        ComposerFile('~/code/baocode/lib/main.dart'),
      ]);

      final loose = (await harness.windows.openAgent(['/tmp/notes/a.md']))!;
      expect(loose.project.path, '/tmp/notes');
      expect(loose.session.draft.pendingFiles, const [
        ComposerFile('/tmp/notes/a.md'),
      ]);
      expect(harness.windows.agentWindows, hasLength(2));
    });

    testWidgets('its window titled as its agent is; closed, a new agent '
        'nothing was sent to is dropped, one sent to stays', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final untouched = (await harness.windows.openAgent(['/w/a']))!;
      final named = (await harness.windows.openAgent(['/w/a']))!;
      final [first, second] = harness.windows.agentWindows;
      harness.workspace.rename(named, 'Fix the build');
      expect(harness.host.titles[second.viewId], agentTitle('Fix the build'));
      expect(harness.host.menu.last.title, 'Fix the build');

      expect(await harness.windows.requestClose(first), isTrue);
      expect(await harness.windows.requestClose(second), isTrue);
      expect(
        harness.host.log,
        containsAllInOrder(['close ${first.viewId}', 'close ${second.viewId}']),
      );
      expect(harness.windows.agentWindows, isEmpty);
      expect(harness.workspace.threads, isNot(contains(untouched)));
      expect(harness.workspace.threads, contains(named));
      // Not opened again at the next launch.
      await harness.windows.saved;
      expect(harness.store.preferences['windows'], [
        {'chat': true},
      ]);
    });

    testWidgets('its agent deleted, its window goes', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = (await harness.windows.openAgent(['/w/a']))!;
      final window = harness.windows.agentWindows.single;
      harness.workspace.rename(thread, 'Old');
      harness.workspace.delete(thread);
      await tester.pump();
      expect(harness.windows.agentWindows, isEmpty);
      expect(harness.host.log, contains('close ${window.viewId}'));
    });

    testWidgets('picked again (a notification), its own window comes in '
        'front', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = (await harness.windows.openAgent(['/w/a']))!;
      final window = harness.windows.agentWindows.single;
      harness.windows.showChat();
      harness.windows.showAgent(thread);
      expect(harness.host.focused, window.viewId);
      expect(harness.chatDelegate.agents, isEmpty);
    });

    testWidgets('Windows, started for it: closing its window quits the app; '
        'quitting closes it first', (tester) async {
      final harness = _Harness(tester, quitsWithLastWindow: true);
      await harness.start();
      await harness.windows.prepareLaunch(request: LaunchRequest.agent);
      await harness.windows.restore();
      await harness.windows.openAgent(['/w/a']);
      final window = harness.windows.agentWindows.single;
      await harness.windows.requestClose(window);
      expect(harness.quits, 1);

      await harness.windows.openAgent(['/w/b']);
      final again = harness.windows.agentWindows.single;
      harness.host.log.clear();
      await harness.windows.closeForQuit();
      expect(harness.host.log, ['close ${again.viewId}']);
      expect(harness.windows.agentWindows, isEmpty);
    });

    testWidgets('without windows, in the chat\'s', (tester) async {
      final harness = _Harness(tester, available: false);
      await harness.start();
      final thread = (await harness.windows.openAgent(['/w/a']))!;
      expect(harness.chatDelegate.agents, [thread]);
      expect(harness.workspace.current, same(thread));
      expect(harness.host.created, isEmpty);
    });
  });

  testWidgets('Open with Fast Ide (`--baocode-cli <path> -n <path>`): a file '
      'in a new window, its folder\'s open or not', (tester) async {
    final harness = _Harness(tester);
    await harness.start();
    await harness.windows.showFolder('/w/a');
    await harness.windows.openRequested([
      CodeArgs.requestMarker,
      '/w/a/x.dart',
      '-n',
      '/w/a/x.dart',
    ]);
    expect(harness.folders, ['/w/a', null]);
    expect(harness.delegateOf(null).opened, [
      [const CodeTarget('/w/a/x.dart', local: true)],
    ]);
    expect(harness.delegateOf('/w/a').opened, isEmpty);
  });

  group('Open Folder in a window', () {
    testWidgets('replaces its folder; a folder open elsewhere comes in front '
        'instead', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.windows.showFolder('/w/b');
      final generation = a.generation;
      final before = harness.delegateOf('/w/a');

      await harness.windows.replaceFolder(a, '/w/c');
      expect(a.folder, '/w/c');
      expect(a.generation, generation + 1);
      expect(harness.delegates[a.viewId], isNot(same(before)));
      expect(harness.order.first, '/w/c');

      await harness.windows.replaceFolder(a, '/w/b');
      expect(a.folder, '/w/c');
      expect(harness.order.first, '/w/b');
      expect(harness.host.created, hasLength(2));
    });

    testWidgets('with unsaved files, asks first', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.showDialogs(tester);
      harness.delegateOf('/w/a').unsaved = [_doc('/w/a/x.dart')];

      var replacing = harness.windows.replaceFolder(a, '/w/b');
      await tester.pump();
      expect(
        find.text('Do you want to save the changes you made to x.dart?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await replacing;
      expect(a.folder, '/w/a');

      replacing = harness.windows.replaceFolder(a, '/w/b');
      await tester.pump();
      await tester.tap(find.text("Don't Save"));
      await tester.pump();
      await replacing;
      expect(a.folder, '/w/b');
    });
  });

  group('closing a window', () {
    testWidgets('unsaved files: Save saves, then it closes', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.showDialogs(tester);
      final doc = _doc('/w/a/x.dart');
      final delegate = harness.delegateOf('/w/a')..unsaved = [doc];

      final closing = harness.windows.requestClose(a);
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(await closing, isTrue);
      expect(delegate.saved, [doc]);
      expect(harness.folders, isEmpty);
      expect(harness.host.log, contains('close ${a.viewId}'));
    });

    testWidgets('unsaved files: Cancel keeps it; Don\'t Save closes', (
      tester,
    ) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.showDialogs(tester);
      final delegate = harness.delegateOf('/w/a')
        ..unsaved = [_doc('/w/a/x.dart'), _doc('/w/a/y.dart')];

      var closing = harness.windows.requestClose(a);
      await tester.pump();
      expect(
        find.text('Do you want to save the changes to the following 2 files?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(await closing, isFalse);
      expect(harness.folders, ['/w/a']);

      closing = harness.windows.requestClose(a);
      await tester.pump();
      await tester.tap(find.text("Don't Save"));
      await tester.pump();
      expect(await closing, isTrue);
      expect(delegate.saved, isEmpty);
      expect(harness.folders, isEmpty);
    });

    testWidgets('running terminals ask, as terminal.integrated.confirmOnExit '
        'says', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.showDialogs(tester);
      harness.delegateOf('/w/a').terminals = true;

      // Not asked by default.
      harness.settings = const WindowSettings(
        ideWindows: IdeWindows.separate,
        terminalConfirmOnExit: TerminalConfirmOnExit.always,
      );
      final closing = harness.windows.requestClose(a);
      await tester.pump();
      expect(
        find.text(
          "Do you want to terminate the running processes in the window's "
          'terminals?',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Terminate'));
      await tester.pump();
      expect(await closing, isTrue);

      final b = (await harness.windows.showFolder('/w/b'))!;
      harness.delegateOf('/w/b')
        ..terminals = true
        ..context = harness.context;
      harness.settings = const WindowSettings(ideWindows: IdeWindows.separate);
      expect(await harness.windows.requestClose(b), isTrue);
    });

    testWidgets('window.confirmBeforeClose keyboardOnly: asks when a shortcut '
        'closes it', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.showDialogs(tester);
      harness.settings = const WindowSettings(
        ideWindows: IdeWindows.separate,
        confirmBeforeClose: ConfirmBeforeClose.keyboardOnly,
      );
      final closing = harness.windows.requestClose(a, byKeyboard: true);
      await tester.pump();
      expect(
        find.text('Are you sure you want to close the window?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(await closing, isFalse);
      // Its close button does not ask.
      expect(await harness.windows.requestClose(a), isTrue);
    });

    testWidgets('the system\'s close (its button, Alt+F4) asks the same way', (
      tester,
    ) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      harness.host.events!.windowCloseRequested(a.viewId);
      await tester.pump();
      expect(harness.folders, isEmpty);
    });

    testWidgets('macOS: one in full screen leaves it before it closes, then '
        'the window it covered comes in front (#148)', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      harness.windows.showChat();
      final a = (await harness.windows.showFolder('/w/a'))!;
      harness.host
        ..fullScreen.add(a.viewId)
        ..log.clear();
      expect(await harness.windows.requestClose(a), isTrue);
      expect(harness.host.log, [
        'leaveFullScreen ${a.viewId}',
        'close ${a.viewId}',
        'focus 0',
      ]);

      // Not in full screen, as before: the system's next window in front.
      final b = (await harness.windows.showFolder('/w/b'))!;
      harness.host.log.clear();
      await harness.windows.requestClose(b);
      expect(harness.host.log, ['close ${b.viewId}']);
    });

    testWidgets('the chat\'s window hides; the one behind it comes in front', (
      tester,
    ) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      harness.windows.showChat();
      expect(await harness.windows.requestClose(harness.windows.chat), isTrue);
      expect(harness.windows.chat.shown, isFalse);
      expect(harness.host.log, contains('hide 0'));
      expect(harness.windows.active, same(a));
      expect(harness.workspace.ideWindows, isNotNull);

      // Show Chat Window brings it back.
      harness.windows.showChat();
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.focused, 0);
    });

    testWidgets('Windows: the last window closed quits, unless the tray '
        'keeps the app', (tester) async {
      final harness = _Harness(tester, quitsWithLastWindow: true, tray: true);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.windows.requestClose(harness.windows.chat);
      await harness.windows.requestClose(a);
      expect(harness.quits, 0);

      harness.tray = false;
      final b = (await harness.windows.showFolder('/w/b'))!;
      await harness.windows.requestClose(harness.windows.chat);
      expect(harness.quits, 0);
      harness.quitResponse = AppExitResponse.cancel;
      await harness.windows.requestClose(b);
      expect(harness.quits, 1);
      // Not quit: the chat's window again.
      expect(harness.windows.chat.shown, isTrue);
    });

    testWidgets('Windows: closing the last window without a tray icon '
        'minimizes chat instead of hiding it', (tester) async {
      final harness = _Harness(
        tester,
        quitsWithLastWindow: true,
        tray: true,
        trayIconUp: false,
      );
      await harness.start();
      await harness.windows.requestClose(harness.windows.chat);
      expect(harness.quits, 0);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.log, contains('minimize 0'));
      expect(harness.host.log, isNot(contains('hide 0')));

      // With an IDE window open, chat still hides while the IDE stays up;
      // closing that last IDE window without a tray icon leaves chat on the
      // taskbar instead of stranding the app with no windows.
      final a = (await harness.windows.showFolder('/w/a'))!;
      harness.host.log.clear();
      await harness.windows.requestClose(harness.windows.chat);
      expect(harness.windows.chat.shown, isFalse);
      expect(harness.host.log, contains('hide 0'));

      harness.host.log.clear();
      await harness.windows.requestClose(a);
      expect(harness.quits, 0);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.log, contains('minimize 0'));
    });

    testWidgets('macOS: the last window closed does not quit', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.windows.requestClose(harness.windows.chat);
      await harness.windows.requestClose(a);
      expect(harness.quits, 0);
    });
  });

  testWidgets('quitting asks about the unsaved files of all windows at once, '
      'then about the agents and terminals at work', (tester) async {
    final harness = _Harness(tester);
    await harness.start();
    await harness.windows.showFolder('/w/a');
    await harness.windows.showFolder('/w/b');
    await harness.showDialogs(tester);
    harness.delegateOf('/w/a').unsaved = [_doc('/w/a/x.dart')];
    harness.delegateOf('/w/b').unsaved = [_doc('/w/b/y.dart')];
    harness.delegateOf('/w/a').terminals = true;

    final quitting = harness.windows.confirmQuit();
    await tester.pump();
    expect(
      find.text('Do you want to save the changes to the following 2 files?'),
      findsOneWidget,
    );
    expect(find.textContaining('x.dart'), findsOneWidget);
    expect(find.textContaining('y.dart'), findsOneWidget);
    await tester.tap(find.text('Save All'));
    await tester.pump();
    expect(harness.delegateOf('/w/a').saved, hasLength(1));
    expect(harness.delegateOf('/w/b').saved, hasLength(1));
    // Asked in the window in front: b's.
    expect(harness.host.focused, harness.window('/w/b').viewId);

    expect(find.text('Quit BaoCode?'), findsOneWidget);
    await tester.tap(find.text('Quit'));
    await tester.pump();
    expect(await quitting, isTrue);
  });

  testWidgets('quitting with nothing at work does not ask', (tester) async {
    final harness = _Harness(tester);
    await harness.start();
    await harness.windows.showFolder('/w/a');
    await harness.showDialogs(tester);
    expect(await harness.windows.confirmQuit(), isTrue);
    expect(find.text('Quit BaoCode?'), findsNothing);
  });

  testWidgets('quitting from the tray, everything hidden, shows the window '
      'it asks in', (tester) async {
    final harness = _Harness(tester, quitsWithLastWindow: true, tray: true);
    await harness.start();
    await harness.showDialogs(tester);
    harness.chatDelegate.terminals = true;
    await harness.windows.requestClose(harness.windows.chat);
    expect(harness.windows.windows.where((w) => w.shown), isEmpty);

    final quitting = harness.windows.confirmQuit();
    await tester.pump();
    expect(find.text('Quit BaoCode?'), findsOneWidget);
    expect(harness.windows.chat.shown, isTrue);
    expect(harness.host.focused, 0);
    await tester.tap(find.text('Quit'));
    await tester.pump();
    expect(await quitting, isTrue);
  });

  testWidgets('the tray\'s Quit quits as the app does', (tester) async {
    final harness = _Harness(tester, quitsWithLastWindow: true, tray: true);
    await harness.start();
    harness.host.events!.quitRequested();
    await tester.pump();
    expect(harness.quits, 1);
  });

  testWidgets('Windows: quitting asks the app, then has the system close '
      'the windows (not the engine\'s exitApplication, which hangs)', (
    tester,
  ) async {
    final host = FakeWindowHost(tester.view);
    final windows = AppWindows(
      host: host,
      workspace: Workspace.mock(),
      l10n: () => englishLocalizations,
      settings: () => const WindowSettings(ideWindows: IdeWindows.separate),
    );
    var answer = AppExitResponse.cancel;
    final listener = AppLifecycleListener(onExitRequested: () async => answer);
    addTearDown(listener.dispose);
    await windows.start();

    windows.quitRequested();
    await tester.pump();
    expect(host.log, isNot(contains('quit')));

    answer = AppExitResponse.exit;
    windows.quitRequested();
    await tester.pump();
    expect(host.log, contains('quit'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows: quitting closes the IDE\'s windows first (left to '
      'the main window\'s going, a view still drawn hangs the engine), '
      'kept for the next launch as they were; asked once', (tester) async {
    final host = FakeWindowHost(tester.view);
    final store = MemoryPreferenceStore();
    final windows = AppWindows(
      host: host,
      workspace: Workspace.mock(),
      l10n: () => englishLocalizations,
      store: store,
      settings: () => const WindowSettings(ideWindows: IdeWindows.separate),
      nextFrame: () async {},
    );
    var asked = 0;
    final listener = AppLifecycleListener(
      onExitRequested: () async {
        asked++;
        return AppExitResponse.exit;
      },
    );
    addTearDown(listener.dispose);
    await windows.start();
    final a = (await windows.newWindow())!;
    final b = (await windows.newWindow())!;
    host.events!.windowFocused(b.viewId);
    await windows.saved;
    final kept = store.preferences['windows'];
    expect(kept, hasLength(3));
    host.log.clear();

    // The taskbar's Close all windows: the last of them quits, as may the
    // tray's Quit beside it.
    windows.quitRequested();
    windows.quitRequested();
    await tester.pump();
    expect(asked, 1);
    expect(host.log, ['close ${a.viewId}', 'close ${b.viewId}', 'quit']);
    expect(windows.ideWindows, isEmpty);
    await windows.saved;
    expect(store.preferences['windows'], kept);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('quitting, cancelled at the unsaved files, does not quit', (
    tester,
  ) async {
    final harness = _Harness(tester);
    await harness.start();
    await harness.windows.showFolder('/w/a');
    await harness.showDialogs(tester);
    harness.delegateOf('/w/a').unsaved = [_doc('/w/a/x.dart')];
    final quitting = harness.windows.confirmQuit();
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(await quitting, isFalse);
    expect(find.text('Quit BaoCode?'), findsNothing);
  });

  group('restoring', () {
    Map<String, Object?> kept({bool chatShown = true, String? leftIn}) => {
      'version': 1,
      'windows': [
        {
          'folder': '/w/a',
          // Where a screen no longer is.
          'frame': {
            'x': 3000,
            'y': 200,
            'width': 800,
            'height': 600,
            'screen': 'gone',
          },
        },
        {'chat': true},
        {'folder': null},
        {'folder': '/w/gone'},
        {'folder': '/w/b'},
      ],
      'chatShown': chatShown,
      'leftIn': ?leftIn,
    };

    Future<_Harness> restored(
      WidgetTester tester, {
      RestoreWindows restore = RestoreWindows.all,
      MainWindow main = MainWindow.ide,
      bool chatShown = true,
      String? leftIn,
    }) async {
      final harness =
          _Harness(
              tester,
              kept: kept(chatShown: chatShown, leftIn: leftIn),
              mainWindow: main,
            )
            ..settings = WindowSettings(
              ideWindows: IdeWindows.separate,
              restoreWindows: restore,
            );
      harness.host.screenAreas = const [_screen];
      await harness.start();
      await harness.windows.prepareLaunch();
      await harness.windows.restore();
      return harness;
    }

    testWidgets('to the IDE, all: its windows as they were, the one in front '
        'again; one off the screens moved back; a folder gone left out; '
        'the chat not shown', (tester) async {
      final harness = await restored(tester);
      expect(harness.folders, ['/w/b', null, '/w/a']);
      expect(harness.order.first, '/w/a');
      expect(harness.host.focused, harness.window('/w/a').viewId);
      final frame = harness.host.created.last.frame!;
      expect(frame.screen, 'main');
      expect(frame.bounds, const Rect.fromLTWH(640, 200, 800, 600));
      expect(harness.windows.chat.shown, isFalse);
      expect(harness.host.log.first, 'hide 0');
      expect(harness.host.mainShownAtLaunch, isFalse);
    });

    testWidgets('folders: those with a folder', (tester) async {
      final harness = await restored(tester, restore: RestoreWindows.folders);
      expect(harness.folders, ['/w/b', '/w/a']);
    });

    testWidgets('one: the one in front', (tester) async {
      final harness = await restored(tester, restore: RestoreWindows.one);
      expect(harness.folders, ['/w/a']);
    });

    testWidgets('started for an agent (Open with BaoCode): its window '
        'alone, the chat\'s not shown', (tester) async {
      final harness = _Harness(
        tester,
        kept: kept(),
        mainWindow: MainWindow.chat,
      )..host.screenAreas = const [_screen];
      await harness.start();
      await harness.windows.prepareLaunch(request: LaunchRequest.agent);
      expect(harness.host.mainShownAtLaunch, isFalse);
      await harness.windows.restore();
      await harness.windows.openRequested([
        CodeArgs.agentRequestMarker,
        '/w/a',
      ]);
      expect(harness.folders, isEmpty);
      expect(harness.windows.agentWindows, hasLength(1));
      expect(harness.windows.chat.shown, isFalse);
      // The next launch, as the setting says.
      expect(harness.host.mainShownAtLaunch, isTrue);
    });

    testWidgets('started for paths (Open with Fast Ide, `code`): what they '
        'open alone, the chat not shown', (tester) async {
      final harness = _Harness(
        tester,
        kept: kept(),
        mainWindow: MainWindow.chat,
      )..host.screenAreas = const [_screen];
      await harness.start();
      await harness.windows.prepareLaunch(request: LaunchRequest.ide);
      expect(harness.host.mainShownAtLaunch, isFalse);
      await harness.windows.restore();
      await harness.windows.openRequested(['/w/c']);
      expect(harness.folders, ['/w/c']);
      expect(harness.windows.chat.shown, isFalse);
      expect(harness.host.mainShownAtLaunch, isTrue);
    });

    testWidgets('started for a file (dropped on the Dock\'s icon): its new '
        'window shows once the file is open in it, not its welcome page '
        'first', (tester) async {
      final harness = _Harness(
        tester,
        kept: kept(),
        mainWindow: MainWindow.chat,
      )..host.screenAreas = const [_screen];
      await harness.start();
      await harness.windows.prepareLaunch(request: LaunchRequest.ide);
      await harness.windows.restore();
      harness.host.log.clear();
      await harness.windows.openRequested(['/w/x.txt']);
      expect(harness.folders, [null]);
      final viewId = harness.window(null).viewId;
      final log = harness.host.log;
      expect(log, containsAllInOrder(['open /w/x.txt', 'focus $viewId']));
      expect(log.where((entry) => entry == 'focus $viewId'), hasLength(1));
      expect(harness.windows.chat.shown, isFalse);
    });

    testWidgets('none: an empty window, the chat still not shown', (
      tester,
    ) async {
      final harness = await restored(tester, restore: RestoreWindows.none);
      expect(harness.folders, [null]);
      expect(harness.windows.chat.shown, isFalse);
    });

    testWidgets('to the chat: its window alone, none of the IDE\'s', (
      tester,
    ) async {
      final harness = await restored(tester, main: MainWindow.chat);
      expect(harness.folders, isEmpty);
      expect(harness.host.created, isEmpty);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.mainShownAtLaunch, isTrue);
    });

    testWidgets('where it was left (the default): the IDE, if it was', (
      tester,
    ) async {
      final harness = await restored(
        tester,
        main: MainWindow.fallback,
        leftIn: 'ide',
      );
      expect(harness.folders, ['/w/b', null, '/w/a']);
      expect(harness.windows.chat.shown, isFalse);
    });

    testWidgets('where it was left: the chat alone, if it was, though the '
        'IDE\'s windows were open too', (tester) async {
      final harness = await restored(
        tester,
        main: MainWindow.last,
        leftIn: 'chat',
      );
      expect(harness.folders, isEmpty);
      expect(harness.windows.chat.shown, isTrue);
    });

    testWidgets('where it was left, kept before it was: the IDE when the chat '
        'was hidden', (tester) async {
      final harness = await restored(
        tester,
        main: MainWindow.last,
        chatShown: false,
      );
      expect(harness.folders, ['/w/b', null, '/w/a']);
      expect(harness.windows.chat.shown, isFalse);
    });

    testWidgets('kept as they move, open and close, the one in front first, '
        'and where the app is left', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.windows.newWindow();
      const frame = WindowFrame(Rect.fromLTWH(1, 2, 300, 400), screen: 'm');
      harness.host.events!.windowFrameChanged(a.viewId, frame);
      harness.host.events!.windowFocused(a.viewId);
      await harness.windows.saved;
      expect(harness.store.preferences['windows'], [
        {'folder': '/w/a', 'frame': frame.toJson()},
        {'folder': null},
        {'chat': true},
      ]);
      expect(harness.store.preferences['chatShown'], isTrue);
      expect(harness.store.preferences['leftIn'], 'ide');

      harness.host.events!.windowFocused(harness.windows.chat.viewId);
      await harness.windows.saved;
      expect(harness.store.preferences['leftIn'], 'chat');
    });

    testWidgets('the IDE\'s last window closed with the chat hidden (on '
        'Windows, quitting): still left in the IDE', (tester) async {
      final harness = _Harness(tester, mainWindow: MainWindow.last);
      await harness.start();
      final a = (await harness.windows.showFolder('/w/a'))!;
      await harness.windows.requestClose(harness.windows.chat);
      expect(await harness.windows.requestClose(a), isTrue);
      await harness.windows.saved;
      expect(harness.store.preferences['leftIn'], 'ide');
      expect(harness.host.mainShownAtLaunch, isFalse);
    });
  });

  group('the first run with windows', () {
    Future<_Harness> migrated(
      WidgetTester tester, {
      required MainWindow main,
      required bool ideShown,
    }) async {
      final harness = _Harness(tester, mainWindow: main);
      // As the run before left it: the IDE in the main window.
      harness.workspace.openIdeFolder('/w/a');
      if (ideShown) harness.workspace.layout = WorkspaceLayout.ide;
      await harness.start();
      await harness.windows.prepareLaunch();
      await harness.windows.restore();
      return harness;
    }

    testWidgets('mainWindow chat: the chat alone, the IDE\'s folder not '
        'opened', (tester) async {
      final harness = await migrated(
        tester,
        main: MainWindow.chat,
        ideShown: true,
      );
      expect(harness.folders, isEmpty);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.workspace.ideFolder, isNull);
      expect(harness.workspace.layout, WorkspaceLayout.chat);
    });

    testWidgets('mainWindow ide: the IDE\'s folder in its window, though it '
        'was not shown', (tester) async {
      final harness = await migrated(
        tester,
        main: MainWindow.ide,
        ideShown: false,
      );
      expect(harness.folders, ['/w/a']);
      expect(harness.windows.chat.shown, isFalse);
    });

    testWidgets('mainWindow last, the IDE shown: its window alone', (
      tester,
    ) async {
      final harness = await migrated(
        tester,
        main: MainWindow.last,
        ideShown: true,
      );
      expect(harness.folders, ['/w/a']);
      expect(harness.windows.chat.shown, isFalse);
      expect(harness.host.mainShownAtLaunch, isFalse);
    });

    testWidgets('mainWindow ide, no folder: an empty window', (tester) async {
      final harness = _Harness(tester, mainWindow: MainWindow.ide);
      await harness.start();
      await harness.windows.prepareLaunch();
      await harness.windows.restore();
      expect(harness.folders, [null]);
      expect(harness.windows.chat.shown, isFalse);
    });
  });

  group('notifications', () {
    testWidgets('an agent that is a tab of an IDE window: that window, the '
        'tab shown', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = harness.workspace.threads.first;
      harness.workspace.openInIde(thread);
      await tester.pump();
      await harness.windows.showFolder('/w/b');
      final window = harness.window(thread.project.path);
      final delegate = harness.delegates[window.viewId]!..agents.clear();

      harness.windows.showAgent(thread);
      await tester.pump();
      expect(harness.order.first, thread.project.path);
      expect(harness.host.focused, window.viewId);
      expect(delegate.agents, [thread]);
      expect(harness.chatDelegate.agents, isEmpty);
    });

    testWidgets('any other: the chat\'s window', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      final thread = harness.workspace.threads.first;
      await harness.windows.showFolder('/w/a');
      harness.windows.showAgent(thread);
      await tester.pump();
      expect(harness.order.first, 'chat');
      expect(harness.host.focused, 0);
      expect(harness.chatDelegate.agents, [thread]);
    });
  });

  testWidgets('Switch Window: all windows, the one in front first, the '
      'chat\'s among them; the one behind picked', (tester) async {
    final harness = _Harness(tester);
    await harness.start();
    await harness.windows.showFolder('/w/a');
    final b = (await harness.windows.showFolder('/w/b'))!;
    harness.windows.switchWindow(b);
    final pick = harness.delegateOf('/w/b').pick!;
    final items = pick.items.cast<IdeQuickPickItem>();
    expect([for (final item in items) item.label], ['b', 'a', 'Chat']);
    expect(items.first.description, 'Current  /w/b');
    expect(pick.activeItems!.single.label, 'a');

    pick.onDidAccept!(items.last);
    expect(harness.order.first, 'chat');
    expect(harness.host.focused, 0);
  });

  testWidgets('unsaved files mark the window (the dot in its close button) '
      'and the menus\' lists', (tester) async {
    final harness = _Harness(tester);
    await harness.start();
    final a = (await harness.windows.showFolder('/w/a'))!;
    harness.windows.setEdited(a, true);
    expect(harness.host.edited[a.viewId], isTrue);
    expect(harness.host.menu.last.edited, isTrue);
    harness.windows.setEdited(a, false);
    expect(harness.host.edited[a.viewId], isFalse);
  });

  group('window.ideWindows: the IDE in the main window', () {
    const inMain = WindowSettings(ideWindows: IdeWindows.mainWindow);

    testWidgets('its entries go to the main window; the chat\'s window is '
        'still the app\'s to show, hide and bring in front', (tester) async {
      final harness = _Harness(tester)..settings = inMain;
      await harness.start();
      expect(harness.windows.started, isTrue);
      expect(harness.windows.multi, isFalse);
      expect(harness.workspace.ideWindows, isNull);

      await harness.windows.showFolder('/w/a');
      expect(harness.chatDelegate.folders, ['/w/a']);
      expect(harness.host.created, isEmpty);
      expect(harness.host.focused, 0);
      await harness.windows.openFiles([const CodeTarget('/w/x.txt')]);
      expect(harness.chatDelegate.opened, [
        [const CodeTarget('/w/x.txt')],
      ]);

      // Its close button hides it; a notification brings it back.
      expect(await harness.windows.requestClose(harness.windows.chat), isTrue);
      expect(harness.host.log, contains('hide 0'));
      expect(harness.windows.chat.shown, isFalse);
      final thread = harness.workspace.threads.first;
      harness.windows.showAgent(thread);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.chatDelegate.agents, [thread]);
    });

    testWidgets('New Window (⇧⌘N): the IDE\'s empty window, in the main one', (
      tester,
    ) async {
      final harness = _Harness(tester)..settings = inMain;
      await harness.start();
      harness.workspace.openIdeFolder('/w/a');
      await harness.windows.newWindow();
      expect(harness.workspace.ideFolder, isNull);
      expect(harness.workspace.recentFolders.first, '/w/a');
      expect(harness.chatDelegate.folders, [null]);
      expect(harness.host.created, isEmpty);
    });

    testWidgets('at launch: the main window alone, shown, with the folder of '
        'the IDE\'s window last in front', (tester) async {
      final harness = _Harness(
        tester,
        mainWindow: MainWindow.ide,
        kept: {
          'version': 1,
          'windows': [
            {'folder': '/w/b'},
            {'chat': true},
            {'folder': '/w/a'},
          ],
          'chatShown': false,
        },
      )..settings = inMain;
      await harness.start();
      await harness.windows.prepareLaunch();
      await harness.windows.restore();
      expect(harness.host.created, isEmpty);
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.mainShownAtLaunch, isTrue);
      expect(harness.workspace.ideFolder, '/w/b');
    });

    testWidgets('switched to: the IDE\'s windows close, the main window takes '
        'the folder of the one in front', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      await harness.windows.showFolder('/w/a');
      await harness.windows.showFolder('/w/b');
      final views = [for (final w in harness.windows.ideWindows) w.viewId];

      harness.settings = inMain;
      harness.windows.settingsChanged();
      await tester.pump();
      expect(harness.windows.multi, isFalse);
      expect(harness.windows.ideWindows, isEmpty);
      for (final view in views) {
        expect(harness.host.log, contains('close $view'));
      }
      expect(harness.workspace.ideWindows, isNull);
      expect(harness.workspace.ideFolder, '/w/b');
      expect(harness.workspace.layout, WorkspaceLayout.ide);
      expect(harness.host.focused, 0);
      expect(harness.host.mainShownAtLaunch, isTrue);
      expect(harness.written, isEmpty);
    });

    testWidgets('switched to, unsaved files cancelled: the windows stay, the '
        'setting is written back, not asked again', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      await harness.windows.showFolder('/w/a');
      await harness.showDialogs(tester);
      harness.delegateOf('/w/a').unsaved = [_doc('/w/a/x.dart')];

      harness.settings = inMain;
      harness.windows.settingsChanged();
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(harness.windows.multi, isTrue);
      expect(harness.folders, ['/w/a']);
      expect(harness.written, [
        (WindowSettings.ideWindowsKey, IdeWindows.separate.name),
      ]);

      // Before the setting is back.
      harness.windows.settingsChanged();
      await tester.pump();
      expect(find.text('Cancel'), findsNothing);
    });

    testWidgets('switched back: the main window\'s IDE, if it showed, opens '
        'a window of its own', (tester) async {
      final harness = _Harness(tester)..settings = inMain;
      await harness.start();
      harness.workspace.openIdeFolder('/w/a');
      harness.workspace.layout = WorkspaceLayout.ide;

      harness.settings = const WindowSettings(ideWindows: IdeWindows.separate);
      harness.windows.settingsChanged();
      await tester.pump();
      expect(harness.windows.multi, isTrue);
      expect(harness.workspace.ideWindows, isNotNull);
      expect(harness.folders, ['/w/a']);
      expect(harness.workspace.ideFolder, isNull);
      expect(harness.workspace.layout, WorkspaceLayout.chat);
    });
  });

  group('the app\'s icon clicked with no window shown', () {
    testWidgets('mainWindow ide: the IDE\'s window last in front, or a new '
        'one', (tester) async {
      final harness = _Harness(tester, mainWindow: MainWindow.ide);
      await harness.start();
      harness.host.events!.reopenRequested();
      await tester.pump();
      expect(harness.folders, [null]);
      expect(harness.windows.chat.shown, isTrue);

      final a = (await harness.windows.showFolder('/w/a'))!;
      harness.windows.focus(harness.windows.chat);
      harness.host.events!.reopenRequested();
      await tester.pump();
      expect(harness.host.created, hasLength(2));
      expect(harness.host.focused, a.viewId);
    });

    testWidgets('otherwise: the chat\'s window', (tester) async {
      final harness = _Harness(tester);
      await harness.start();
      await harness.windows.showFolder('/w/a');
      await harness.windows.requestClose(harness.windows.chat);
      harness.host.events!.reopenRequested();
      expect(harness.windows.chat.shown, isTrue);
      expect(harness.host.focused, 0);
      expect(harness.host.created, hasLength(1));
    });
  });

  test('the defaults: the IDE in the main window, folders and files in the '
      'current one, the last active window back at launch, no asking', () {
    final settings = WindowSettings.parse(const {});
    expect(settings.ideWindows, IdeWindows.mainWindow);
    // Written before the default changed, the main window still; separate
    // windows were never written, the default then.
    expect(
      WindowSettings.parse(const {WindowSettings.ideWindowsKey: 'mainWindow'})
          .ideWindows,
      IdeWindows.mainWindow,
    );
    expect(
      WindowSettings.parse(const {WindowSettings.ideWindowsKey: 'separate'})
          .ideWindows,
      IdeWindows.separate,
    );
    expect(settings.openFoldersInNewWindow, OpenInNewWindow.off);
    expect(settings.openFilesInNewWindow, OpenInNewWindow.off);
    expect(settings.restoreWindows, RestoreWindows.one);
    expect(settings.newWindowDimensions, NewWindowDimensions.defaultSize);
    expect(settings.confirmBeforeClose, ConfirmBeforeClose.never);
    // VS Code's `default` is the same as `off`: ⌘ (Ctrl) for a new one.
    final vscode = WindowSettings.parse(const {
      WindowSettings.openFoldersKey: 'default',
    });
    expect(vscode.folderInNewWindow(), isFalse);
    expect(vscode.folderInNewWindow(held: true), isTrue);
  });
}
