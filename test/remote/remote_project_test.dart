@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/files.dart' show IdeFileExistsException;
import 'package:bao_remote/local.dart' show ClaudeEnvironment, CliLocator;
import 'package:bao_agent/testing.dart';
import 'package:bao_remote/server.dart' show ServerClaude;
import 'package:baocode/chat/panels/health_banner.dart';
import 'package:baocode/ide/git/git_model.dart' show IdeGitGroup;
import 'package:baocode/ide/ide_status_bar.dart';
import 'package:baocode/ide/terminal/links/terminal_link_parsing.dart';
import 'package:baocode/ide/lsp/lsp_manager.dart';
import 'package:baocode/ide/lsp/language_features.dart';
import 'package:baocode/ide/lsp/lsp_server_definition.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/launch_environment.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/remote/open_remote.dart';
import 'package:baocode/remote/project_host.dart';
import 'package:baocode/remote/remote_browser.dart';
import 'package:baocode/remote/remote_files.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/remote_services.dart';
import 'package:baocode/remote/remote_status.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../fixtures/lsp/fake_lsp.dart'
    show FakeCatalog, dartExecutable, fakeServer;
import 'remote_harness.dart';

/// A remote project as the app has it: its location, its host's
/// connection (lost and made again), and the IDE's and Claude Code's
/// services there, over servers in memory.
void main() {
  late Directory dataDir;
  late Directory project;
  late String root;
  late MemoryConnector connector;
  late SshHosts hosts;
  final previous = SshHosts.instance;

  setUp(() {
    dataDir = Directory.systemTemp.createTempSync('baocode-remote-data-');
    project = Directory.systemTemp.createTempSync('baocode-remote-project-');
    root = project.resolveSymbolicLinksSync();
    connector = MemoryConnector(dataDir.path);
    hosts = SshHosts.instance = SshHosts(connect: connector.call);
  });
  tearDown(() async {
    await hosts.closeAll();
    SshHosts.instance = previous;
    ClaudeEnvironment.use(null);
    CliLocator.use(null);
    for (final dir in [dataDir, project]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  group('locations', () {
    test('a remote project is its host and its path there', () {
      const location = 'ssh://me@10.0.0.2:2222/home/me/app/';
      expect(RemoteLocation.isRemote(location), isTrue);
      expect(RemoteLocation.hostOf(location), 'me@10.0.0.2:2222');
      expect(RemoteLocation.pathOf(location), '/home/me/app');
      expect(RemoteLocation.nameOf(location), 'app');
      expect(RemoteLocation.of('dev', '/srv//x/'), 'ssh://dev/srv/x');
      expect(RemoteLocation.of(null, '/Users/me/x'), '/Users/me/x');
      expect(RemoteLocation.hostOf('/Users/me/x'), isNull);
      expect(RemoteLocation.pathOf('/Users/me/x'), '/Users/me/x');
      expect(RemoteLocation.pathOf('ssh://dev'), '/');
    });

    test("a Windows host's paths are its own, with slashes in a location", () {
      const location = 'ssh://win/C:/Users/me/app';
      expect(RemoteLocation.of('win', r'C:\Users\me\app\'), location);
      expect(RemoteLocation.pathOf(location), r'C:\Users\me\app');
      expect(RemoteLocation.pathOf('ssh://win/D:'), r'D:\');
      expect(RemoteLocation.pathsOf(location), p.windows);
      expect(RemoteLocation.nameOf(location), 'app');
      expect(RemoteLocation.pathsOf('ssh://dev/home/me'), p.posix);
      expect(RemoteLocation.pathsFor(r'C:\x'), p.windows);
      expect(RemoteLocation.pathsFor(r'\\server\share'), p.windows);
      expect(RemoteLocation.pathsFor('/C:/x'), p.posix);
      final project = Project.at(location);
      expect(project.name, 'app');
      expect(project.root, r'C:\Users\me\app');
    });

    test("a Windows host's Git spells its paths so before it connects", () {
      // Never connects: its hello, which says it is Windows, never comes.
      final host = SshHost(
        'win',
        connect: (_, {onProgress}) => Completer<SshConnection>().future,
      );
      addTearDown(host.dispose);
      expect(host.paths, p.posix);
      final git = remoteGitService(host, r'C:\Users\me\app');
      expect(git.pathContext.style, p.windows.style);
      expect(git.pathContext.normalize('C:/Users/me/app'), r'C:\Users\me\app');
    });

    test('projects are told apart by host and path', () {
      final remote = Project.at('ssh://dev/home/me/app');
      expect(remote.name, 'app');
      expect(remote.host, 'dev');
      expect(remote.root, '/home/me/app');
      expect(remote, Project.at('ssh://dev/home/me/app'));
      expect(remote == Project.at('ssh://prod/home/me/app'), isFalse);
      expect(remote == Project.at('/home/me/app'), isFalse);
      final local = Project.at('/home/me/app');
      expect(local.host, isNull);
      expect(local.root, '/home/me/app');
    });

    test('a project is on this machine, or on its SSH host', () {
      expect(ProjectHost.of('/x'), isA<LocalHost>());
      final host = ProjectHost.of('ssh://dev/x');
      expect(host, same(hosts['dev']));
      expect(host.paths, p.posix);
      expect(host.pathOf('ssh://dev/x/y'), '/x/y');
    });
  });

  group('the connection', () {
    test('made once for all of a host, and again once lost', () async {
      final host = hosts['dev'];
      final states = <SshHostState>[];
      host.addListener(() => states.add(host.state));
      final first = await host.ready;
      expect(host.state, SshHostState.connected);
      expect(await host.ready, same(first));
      expect(connector.attempts, 1);
      expect(hosts.connected, [host]);

      final reconnected = host.reconnected.first;
      await connector.links.single.drop();
      final second = await reconnected;
      expect(second, isNot(same(first)));
      expect(host.state, SshHostState.connected);
      expect(connector.attempts, 2);
      expect(
        states,
        containsAllInOrder([
          SshHostState.connecting,
          SshHostState.connected,
          SshHostState.reconnecting,
          SshHostState.connected,
        ]),
      );
    });

    test('a refused key is not tried again alone; Reconnect does', () async {
      connector.failure = const SshConnectException(
        SshFailure.authentication,
        'The host refused the key',
      );
      final host = hosts['dev'];
      await expectLater(host.ready, throwsA(isA<SshConnectException>()));
      expect(host.state, SshHostState.failed);
      expect(host.error, isA<SshConnectException>());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(connector.attempts, 1);

      // Nor by each part of a project asking for it (its sessions, files,
      // git…, all restored at start): the user is not asked to sign in
      // again and again.
      for (var i = 0; i < 3; i++) {
        await expectLater(host.ready, throwsA(isA<SshConnectException>()));
      }
      expect(connector.attempts, 1);
      expect(host.state, SshHostState.failed);

      connector.failure = null;
      await host.reconnect();
      expect(host.state, SshHostState.connected);
      expect(host.error, isNull);
    });

    test('lost and not back at once: tried again, later each time', () async {
      final host = SshHost(
        'dev',
        connect: connector.call,
        maxBackoff: const Duration(milliseconds: 1),
      );
      addTearDown(host.close);
      await host.ready;
      var scheduled = 0;
      host.addListener(() {
        if (host.retryAt != null) scheduled++;
      });
      connector.failure = const SshConnectException(
        SshFailure.unreachable,
        'The host could not be reached.',
      );
      await connector.links.single.drop();
      await until(() => connector.attempts >= 3);
      expect(host.state, SshHostState.reconnecting);
      expect(scheduled, greaterThan(0));
      connector.failure = null;
      await until(() => host.state == SshHostState.connected);
    });

    test('lost for a while: down, not still connecting; back: not', () async {
      final host = SshHost(
        'dev',
        connect: connector.call,
        maxBackoff: const Duration(milliseconds: 1),
        downAfter: const Duration(milliseconds: 100),
      );
      addTearDown(host.close);
      await host.ready;
      expect(host.down, isFalse);
      connector.failure = const SshConnectException(
        SshFailure.unreachable,
        'The host could not be reached.',
      );
      await connector.links.single.drop();
      await until(() => host.state == SshHostState.reconnecting);
      // Lost a moment: just being made again.
      expect(host.down, isFalse);
      var told = false;
      host.addListener(() => told |= host.down);
      await until(() => host.down);
      expect(told, isTrue, reason: 'listeners are told it is down');
      expect(host.state, SshHostState.reconnecting);

      connector.failure = null;
      await until(() => host.state == SshHostState.connected);
      expect(host.down, isFalse);
    });

    test('retryDelay preserves sub-second/fractional maxBackoff and avoids '
        'overflow', () {
      const halfSecond = Duration(milliseconds: 500);
      const oneAndHalf = Duration(milliseconds: 1500);
      const oneMinute = Duration(minutes: 1);

      expect(SshHost.retryDelay(0, halfSecond), Duration.zero);
      expect(
        SshHost.retryDelay(5, oneMinute, immediately: true),
        Duration.zero,
      );
      expect(SshHost.retryDelay(1, halfSecond), halfSecond);
      expect(SshHost.retryDelay(1, oneAndHalf), const Duration(seconds: 1));
      expect(SshHost.retryDelay(2, oneAndHalf), oneAndHalf);
      for (final failures in [31, 45, 64, 100]) {
        expect(SshHost.retryDelay(failures, halfSecond), halfSecond);
        expect(SshHost.retryDelay(failures, oneAndHalf), oneAndHalf);
        expect(SshHost.retryDelay(failures, oneMinute), oneMinute);
      }
    });

    test(
      'deduplicates SshHost and SshHosts notifyListeners when observable state '
      'is unchanged',
      () async {
        final link = await MemoryLink.open(dataDir.path);
        final fake = _ObservableConnection(SshTarget.parse('dev'), link);
        addTearDown(fake.dispose);

        final localHosts = SshHosts(connect: (_, {onProgress}) async => fake);
        addTearDown(localHosts.closeAll);

        final host = localHosts['dev'];
        await host.ready;

        var hostNotifications = 0;
        var hostsNotifications = 0;
        host.addListener(() => hostNotifications++);
        localHosts.addListener(() => hostsNotifications++);

        // Repeated connected events with no state change emit 0 notifications.
        for (var i = 0; i < 20; i++) {
          fake.emitChange();
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(hostNotifications, 0);
        expect(hostsNotifications, 0);

        // Transition to reconnecting with an error + retryAt: emits once.
        final baseTime = DateTime.utc(2026, 12, 28, 12, 0, 10, 100);
        fake
          ..linked = false
          ..lastError = const SshConnectException(
            SshFailure.unreachable,
            'Lost link',
            detail: 'timeout',
          )
          ..retryAt = baseTime;
        fake.emitChange();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(hostNotifications, 1);
        expect(hostsNotifications, 1);

        // 50 redundant link changes within the same second with an equivalent
        // SshConnectException instance must not fire redundant notifications.
        for (var i = 0; i < 50; i++) {
          fake
            ..lastError = SshConnectException(
              SshFailure.unreachable,
              'Lost link',
              detail: 'timeout',
            )
            ..retryAt = baseTime.add(Duration(milliseconds: i * 10));
          fake.emitChange();
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(hostNotifications, 1);
        expect(hostsNotifications, 1);

        // Moving retryAt to the next second notifies once.
        fake.retryAt = baseTime.add(const Duration(seconds: 1));
        fake.emitChange();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(hostNotifications, 2);
        expect(hostsNotifications, 2);

        // Transitioning to stalled/failed notifies once; repeats stay quiet.
        fake
          ..stalled = true
          ..retryAt = null;
        fake.emitChange();
        fake.emitChange();
        fake.emitChange();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(hostNotifications, 3);
        expect(hostsNotifications, 3);
      },
    );

    test('a project\'s sessions are listed once its host is reached', () async {
      final mock = MockKernels.claudeCode;
      final workspace = Workspace(
        projects: const [],
        kernels: [
          KernelDescriptor(
            id: mock.id,
            label: mock.label,
            icon: mock.icon,
            description: mock.description,
            create: mock.create,
            catalog: _HostCatalog(),
          ),
        ],
      );
      addTearDown(workspace.dispose);
      connector.failure = const SshConnectException(
        SshFailure.unreachable,
        'The host could not be reached.',
      );
      workspace.openFolder(RemoteLocation.of('dev', root));
      await until(() => hosts['dev'].state == SshHostState.failed);
      expect(
        workspace.threads.where((thread) => thread.record != null),
        isEmpty,
      );

      connector.failure = null;
      await hosts['dev'].reconnect();
      await until(
        () => workspace.threads.any((thread) => thread.title == 'Kept there'),
      );
    });

    test('load connects only the active sidebar host and defers other remote '
        'hosts until switched to', () async {
      final mock = MockKernels.claudeCode;
      final store = MemoryPreferenceStore({
        'sidebar': {
          'folders': [
            RemoteLocation.of('box-a', root),
            RemoteLocation.of('box-b', root),
          ],
          'sshHosts': ['box-a', 'box-b'],
          'host': 'box-a',
        },
      });
      final workspace = Workspace(
        projects: const [],
        preferences: store,
        kernels: [
          KernelDescriptor(
            id: mock.id,
            label: mock.label,
            icon: mock.icon,
            description: mock.description,
            create: mock.create,
            catalog: _HostCatalog(),
          ),
        ],
      );
      addTearDown(workspace.dispose);
      await workspace.load();
      await until(() => hosts['box-a'].state == SshHostState.connected);
      // Unselected remote host must remain idle (never dialed at startup).
      expect(hosts['box-b'].state, SshHostState.idle);

      // Switching the sidebar to box-b triggers on-demand connection & listing.
      workspace.sidebarHost = 'box-b';
      await until(() => hosts['box-b'].state == SshHostState.connected);
      await until(
        () => workspace.threads.any((t) => t.project.host == 'box-b'),
      );
    });

    testWidgets('one that fails is said over the chat, and retried there', (
      tester,
    ) async {
      final location = RemoteLocation.of('dev', root);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                SshHostBanner(location: location),
                SshHostBanner(location: root),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(HealthBanner), findsNothing);

      connector.failure = const SshConnectException(
        SshFailure.server,
        'The BaoCode server for Linux x64 could not be downloaded',
        detail: 'https://dl.baocode.dev/x.gz: HTTP 404',
      );
      await tester.runAsync(
        () => hosts['dev'].ready.then((_) {}, onError: (_) {}),
      );
      await tester.pump();
      expect(
        find.text(
          'Could not connect to dev: '
          'The BaoCode server for Linux x64 could not be downloaded',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Details'));
      await tester.pump();
      expect(
        find.text('https://dl.baocode.dev/x.gz: HTTP 404'),
        findsOneWidget,
      );

      connector.failure = null;
      await tester.tap(find.text('Retry'));
      await tester.runAsync(
        () => until(() => hosts['dev'].state == SshHostState.connected),
      );
      await tester.pump();
      expect(find.byType(HealthBanner), findsNothing);
    });

    testWidgets('one lost for a while is said over the chat, though tried '
        'again by itself', (tester) async {
      hosts = SshHosts.instance = SshHosts(
        connect: connector.call,
        downAfter: const Duration(milliseconds: 100),
      );
      final location = RemoteLocation.of('dev', root);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SshHostBanner(location: location)),
        ),
      );
      await tester.runAsync(() => hosts['dev'].ready);
      connector.failure = const SshConnectException(
        SshFailure.unreachable,
        'The host could not be reached.',
      );
      await tester.runAsync(() async {
        await connector.links.single.drop();
        await until(() => hosts['dev'].state == SshHostState.reconnecting);
      });
      await tester.pump();
      expect(find.byType(HealthBanner), findsNothing);

      await tester.runAsync(() => until(() => hosts['dev'].down));
      await tester.pump();
      expect(
        find.textContaining('The connection to dev is lost'),
        findsOneWidget,
      );

      connector.failure = null;
      await tester.tap(find.text('Retry'));
      await tester.runAsync(
        () => until(() => hosts['dev'].state == SshHostState.connected),
      );
      await tester.pump();
      expect(find.byType(HealthBanner), findsNothing);
    });
  });

  group('the IDE', () {
    String at(String name) => p.join(root, name);

    test(
      'files read, written, listed, and watched across a reconnect',
      () async {
        final host = hosts['dev'];
        final files = host.files(root) as RemoteIdeFileService;
        File(at('a.txt')).writeAsStringSync('one');
        Directory(at('src')).createSync();
        expect(await files.read(at('a.txt')), 'one');
        await files.write(at('a.txt'), 'two', expectedText: 'one');
        expect(File(at('a.txt')).readAsStringSync(), 'two');
        expect(
          [for (final f in await files.list(root)) f.name],
          ['src', 'a.txt'],
        );
        expect(
          await files.readBytes(at('a.txt')),
          Uint8List.fromList(utf8.encode('two')),
        );
        // A pasted picture, uploaded beside the document; never over a file.
        await files.writeBytes(at('shot.png'), Uint8List.fromList([1, 2, 3]));
        expect(File(at('shot.png')).readAsBytesSync(), [1, 2, 3]);
        await expectLater(
          files.writeBytes(at('a.txt'), Uint8List.fromList([9])),
          throwsA(isA<IdeFileExistsException>()),
        );
        expect(File(at('a.txt')).readAsStringSync(), 'two');
        File(at('shot.png')).deleteSync();
        final listing = await files.listProject(root);
        expect(listing.paths, [at('a.txt')]);

        var changes = 0;
        final watching = files.watchDirectory(root).listen((_) => changes++);
        addTearDown(watching.cancel);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        File(at('b.txt')).writeAsStringSync('new');
        await until(() => changes > 0);
        // Lost: once back, told (it may have changed meanwhile), and watched
        // again.
        final before = changes;
        final reconnected = host.reconnected.first;
        await connector.links.single.drop();
        await reconnected;
        await until(() => changes > before);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final after = changes;
        File(at('c.txt')).writeAsStringSync('newer');
        await until(() => changes > after);
      },
    );

    test('a folder watched while the host could not be reached: told '
        'once it is, to be read again', () async {
      connector.failure = const SshConnectException(
        SshFailure.server,
        'The BaoCode server could not be downloaded',
      );
      final host = hosts['dev'];
      final files = host.files(root) as RemoteIdeFileService;
      await expectLater(files.list(root), throwsA(isA<SshConnectException>()));
      var changes = 0;
      final watching = files.watchDirectory(root).listen((_) => changes++);
      addTearDown(watching.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(changes, 0);

      connector.failure = null;
      await host.reconnect();
      await until(() => changes > 0);
      expect(await files.list(root), isEmpty);
    });

    test('Git runs there', () async {
      Process.runSync('git', ['init', '-q'], workingDirectory: root);
      File(at('a.txt')).writeAsStringSync('x');
      final git = remoteGitService(hosts['dev'], root);
      expect(await git.repositoryRoot(), root);
      final state = (await git.status())!;
      expect(state.root, root);
      expect([for (final r in state.resources) r.path], [at('a.txt')]);
      await git.stage(null);
      final staged = (await git.status())!;
      expect(staged.resources.single.group, IdeGitGroup.staged);
    });

    test('a terminal there: its links use the host\'s paths; stat tells a '
        'file from a folder', () async {
      final host = hosts['dev'];
      await host.ready;
      final backend = remoteTerminalBackend(host);
      expect(
        backend.os!(),
        Platform.isWindows
            ? OperatingSystem.windows
            : Platform.isMacOS
            ? OperatingSystem.macintosh
            : OperatingSystem.linux,
      );
      expect(backend.userHome!(), host.home);
      File(at('a.txt')).writeAsStringSync('x');
      Directory(at('src')).createSync();
      expect(await backend.linkStat!(at('a.txt')), isFalse);
      expect(await backend.linkStat!(at('src')), isTrue);
      expect(await backend.linkStat!(at('missing')), isNull);
    });

    test('a terminal there: its shell, its size, its nonce', () async {
      final backend = remoteTerminalBackend(hosts['dev']);
      expect(backend.supported, isTrue);
      final launch = await backend.launch(
        root,
        columns: 100,
        rows: 30,
        shell: (executable: '/bin/sh', arguments: const []),
      );
      final nonce = launch.environment!['VSCODE_NONCE']!;
      expect(nonce, isNotEmpty);
      final pty = await backend.start(launch);
      expect(RemotePtyAdapter.open, greaterThan(0));
      final output = StringBuffer();
      pty.output.listen((data) => output.write(utf8.decode(data)));
      pty.write(
        Uint8List.fromList(
          utf8.encode('echo "[\$((6*7))] \$(pwd)"; stty size; exit 3\n'),
        ),
      );
      expect(await pty.exitCode.timeout(const Duration(seconds: 10)), 3);
      expect(output.toString(), contains('[42] $root'));
      expect(output.toString(), contains('30 100'));
      final profiles = await backend.detectProfiles();
      expect(profiles.systemShell.executable, startsWith('/'));
    });

    test('a language server runs there: its root found there, the server '
        'its process, and started again after a reconnect', () async {
      final host = hosts['dev'];
      Directory(at('pkg/lib')).createSync(recursive: true);
      File(at('pkg/marker.yaml')).writeAsStringSync('');
      final path = at('pkg/lib/a.fake');
      File(path).writeAsStringSync('hello');
      final manager = LspManager(
        root,
        FakeCatalog([fakeServer('fake')], rootMarkers: ['marker.yaml']),
        _DartProvider(),
        startProcess: remoteLspStarter(host),
        watchDirectory: remoteLspWatcher(host),
        pathExists: (path) async => await (await host.ready).stat(path) != null,
        listDirectory: (dir) async => (await host.ready).entries(dir),
        paths: p.posix,
        processId: () => host.hello?.pid,
        shutdownTimeout: const Duration(seconds: 2),
      );
      addTearDown(manager.shutdown);
      final reconnected = host.reconnected.listen(
        (_) => manager.restartServers(),
      );
      addTearDown(reconnected.cancel);

      manager.openDocument(path, 'hello');
      Future<void> running() => until(
        () =>
            manager.statusFor(path).firstOrNull?.state ==
            LanguageServerState.running,
        timeout: const Duration(seconds: 30),
      );
      await running();
      Future<Map<String, Object?>> state() async =>
          (await manager
                  .clientFor('fake', path: path)!
                  .request('fake/state', {}))!
              as Map<String, Object?>;
      final initialize = (await state())['initializeParams']! as Map;
      expect(initialize['rootUri'], Uri.directory(at('pkg')).toString());
      expect(initialize['processId'], host.hello!.pid);

      // Edited, unsaved, then the connection goes: started again with it.
      manager.changeDocument(path, 'hello again', version: 2);
      final back = host.reconnected.first;
      await connector.links.single.drop();
      await back;
      await until(
        () =>
            manager.statusFor(path).firstOrNull?.state !=
            LanguageServerState.running,
      );
      await running();
      final docs = (await state())['docs']! as Map;
      expect(docs[Uri.file(path).toString()], 'hello again');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Claude Code', () {
    late Directory home;
    late File fake;
    late Directory config;

    setUp(() {
      // The CLI there, asked for.
      ClaudeCore.current = () => ClaudeCore.cli;
      addTearDown(() => ClaudeCore.current = () => ClaudeCore.fallback);
      home = Directory.systemTemp.createTempSync('baocode-remote-home-');
      config = Directory(p.join(home.path, '.claude'))..createSync();
      fake = File(p.join(home.path, 'fake-claude'))
        ..writeAsStringSync(r'''#!/bin/sh
settings=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--settings" ]; then settings="$arg"; fi
  prev="$arg"
done
dir=$(dirname "$0")
printf '%s\n' "$@" > "$dir/args"
pwd > "$dir/pwd"
printf '%s' "${CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS-unset}" > "$dir/events"
printf '%s' "$settings" > "$dir/settings-path"
if [ -n "$settings" ] && [ -f "$settings" ]; then cp "$settings" "$dir/settings"; fi
echo '{"type":"system"}'
read line
printf '%s\n' "$line"
''');
      Process.runSync('chmod', ['+x', fake.path]);
      final environment = {
        'PATH': '/usr/bin:/bin',
        'HOME': home.path,
        'BAOCODE_CLAUDE_PATH': fake.path,
        'BAOCODE_CLAUDE_DATA_PATH': config.path,
        'CLAUDE_CONFIG_DIR': config.path,
      };
      CliLocator.use(environment);
      ClaudeEnvironment.use(environment);
    });
    tearDown(() => home.deleteSync(recursive: true));

    test('runs there; a key in its flag settings is in a file there, gone '
        'with it, never on its command line', () async {
      final location = RemoteLocation.of('dev', root);
      final transport = await startClaude(
        ClaudeLaunch(
          cwd: location,
          model: 'opus',
          env: const {
            'ANTHROPIC_API_KEY': 'sk-secret',
            'ANTHROPIC_BASE_URL': 'https://api.example.com',
          },
        ),
      );
      expect(transport, isA<RemoteClaudeTransport>());
      final messages = <Map<String, Object?>>[];
      final done = Completer<void>();
      transport.messages.listen(messages.add, onDone: done.complete);
      await until(() => messages.isNotEmpty);
      transport.write({'type': 'user', 'text': 'hi'});
      await done.future.timeout(const Duration(seconds: 10));

      String read(String name) =>
          File(p.join(home.path, name)).readAsStringSync().trim();
      final args = read('args').split('\n');
      expect(args, containsAllInOrder(['--model', 'opus']));
      expect(args.join(' '), isNot(contains('sk-secret')));
      expect(read('pwd'), root);
      expect(read('events'), '1');
      expect(jsonDecode(read('settings')), {
        'env': {
          ...ClaudeLaunch.unsetEnvironment,
          'ANTHROPIC_API_KEY': 'sk-secret',
          'ANTHROPIC_BASE_URL': 'https://api.example.com',
        },
      });
      expect(messages[1], {'type': 'user', 'text': 'hi'});
      expect(messages.last['type'], ClaudeExit.type);
      expect(messages.last['code'], 0);
      final settingsFile = read('settings-path');
      expect(settingsFile, isNot(startsWith(home.path)));
      await until(() => !File(settingsFile).existsSync());
    });

    test('a model proxy here is reached from there through a forwarded '
        'port', () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      proxy.listen((request) async {
        request.response.write('proxied ${request.uri.path}');
        await request.response.close();
      });
      final client = await hosts['dev'].ready;
      final env = await remoteModelEnvironment(client, {
        'ANTHROPIC_BASE_URL': 'http://127.0.0.1:${proxy.port}/p/openai',
        'ANTHROPIC_AUTH_TOKEN': 'token',
      });
      final rewritten = Uri.parse(env!['ANTHROPIC_BASE_URL']!);
      expect(rewritten.port, isNot(proxy.port));
      expect(rewritten.path, '/p/openai');
      expect(env['ANTHROPIC_AUTH_TOKEN'], 'token');
      // The same port each time for the connection.
      final again = await remoteModelEnvironment(client, {
        'ANTHROPIC_BASE_URL': 'http://localhost:${proxy.port}',
      });
      expect(Uri.parse(again!['ANTHROPIC_BASE_URL']!).port, rewritten.port);
      final http = HttpClient();
      addTearDown(http.close);
      final request = await http.getUrl(rewritten.replace(path: '/v1/x'));
      final response = await request.close();
      expect(await utf8.decodeStream(response), 'proxied /v1/x');
      // A provider elsewhere is left as it is.
      expect(
        await remoteModelEnvironment(client, {
          'ANTHROPIC_BASE_URL': 'https://api.example.com',
        }),
        {'ANTHROPIC_BASE_URL': 'https://api.example.com'},
      );
    }, skip: _httpOverridden());

    test(
      'its sessions there are the project\'s, read and deleted there',
      () async {
        final sessions = Directory(
          p.join(config.path, 'projects', root.replaceAll('/', '-')),
        )..createSync(recursive: true);
        final file = File(p.join(sessions.path, 'abc.jsonl'))
          ..writeAsStringSync(
            '${jsonEncode({
              'type': 'user',
              'uuid': 'u1',
              'sessionId': 'abc',
              'cwd': root,
              'timestamp': '2026-10-01T10:00:00Z',
              'message': {'role': 'user', 'content': 'Fix the remote bug'},
            })}\n',
          );
        const catalog = ClaudeCatalog();
        final location = RemoteLocation.of('dev', root);
        final listed = await catalog.sessionsIn(location);
        expect([for (final s in listed) s.id], ['abc']);
        expect(listed.single.cwd, location);
        final history = await readClaudeHistory(listed.single);
        expect(history, isNotEmpty);
        await catalog.delete('abc');
        expect(file.existsSync(), isFalse);
        expect(await claudeUsageOffByAt(location), isNull);
      },
    );

    test('sessions match whether the remote project is opened via symlink or physical path', () async {
      final linkDir = Directory.systemTemp.createTempSync(
        'baocode-remote-link-',
      );
      addTearDown(() => linkDir.deleteSync(recursive: true));
      final symlink = Link(
        p.join(linkDir.resolveSymbolicLinksSync(), 'home-link'),
      )..createSync(root);

      void writeRemoteSession(
        String folder,
        String id,
        String cwd,
        String text,
        String timestamp,
      ) {
        File(p.join(config.path, 'projects', folder, '$id.jsonl'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '${jsonEncode({
              'type': 'user',
              'uuid': 'u-$id',
              'sessionId': id,
              'cwd': cwd,
              'timestamp': timestamp,
              'message': {'role': 'user', 'content': text},
            })}\n',
          );
      }

      // Session recorded by Claude Code CLI with physical cwd.
      writeRemoteSession(
        root.replaceAll('/', '-'),
        'phys-only',
        root,
        'Recorded under physical path',
        '2026-10-01T10:00:00Z',
      );
      // Duplicate id across both dirs: newer copy should win.
      writeRemoteSession(
        root.replaceAll('/', '-'),
        'dup',
        root,
        'Older physical copy',
        '2026-10-02T10:00:00Z',
      );
      writeRemoteSession(
        symlink.path.replaceAll('/', '-'),
        'dup',
        symlink.path,
        'Newer symlink copy',
        '2026-10-03T10:00:00Z',
      );
      // Session recorded with symlink cwd.
      writeRemoteSession(
        symlink.path.replaceAll('/', '-'),
        'link-only',
        symlink.path,
        'Recorded under symlink path',
        '2026-10-04T10:00:00Z',
      );

      const catalog = ClaudeCatalog();
      final viaSymlink = RemoteLocation.of('dev', symlink.path);
      final viaPhysical = RemoteLocation.of('dev', root);

      final fromSymlink = await catalog.sessionsIn(viaSymlink);
      expect(
        [for (final s in fromSymlink) s.id],
        ['link-only', 'dup', 'phys-only'],
      );
      expect(fromSymlink[1].title, 'Newer symlink copy');
      expect(fromSymlink.every((s) => s.cwd == viaSymlink), isTrue);
      expect(await readClaudeHistory(fromSymlink.last), isNotEmpty);

      final fromPhysical = await catalog.sessionsIn(viaPhysical);
      expect(
        [for (final s in fromPhysical) s.id],
        ['link-only', 'dup', 'phys-only'],
      );
      expect(fromPhysical.every((s) => s.cwd == viaPhysical), isTrue);

      // Deleting a session discovered through the symlink removes it on the host.
      await catalog.delete('phys-only');
      expect(
        File(
          p.join(
            config.path,
            'projects',
            root.replaceAll('/', '-'),
            'phys-only.jsonl',
          ),
        ).existsSync(),
        isFalse,
      );

      // Deleting a remote session that was never returned by sessionsIn
      // (e.g. created during the current run) still deletes it on the host.
      writeRemoteSession(
        root.replaceAll('/', '-'),
        'created-this-run',
        root,
        'Fresh remote session',
        '2026-10-05T10:00:00Z',
      );
      final freshFile = File(
        p.join(
          config.path,
          'projects',
          root.replaceAll('/', '-'),
          'created-this-run.jsonl',
        ),
      );
      expect(freshFile.existsSync(), isTrue);
      await catalog.deleteIn('created-this-run', viaPhysical);
      expect(freshFile.existsSync(), isFalse);
    });

    test('a build named by BAOCODE_CLAUDE_PATH that is not there: says '
        'so, nothing installed instead', () async {
      final environment = {
        'PATH': '/usr/bin:/bin',
        'HOME': home.path,
        'BAOCODE_CLAUDE_PATH': p.join(home.path, 'missing'),
      };
      CliLocator.use(environment);
      ClaudeEnvironment.use(environment);
      await expectLater(
        startClaude(ClaudeLaunch(cwd: RemoteLocation.of('dev', root))),
        throwsA(
          isA<ClaudeUnavailable>()
              .having((e) => e.message, 'message', contains('dev'))
              .having(
                (e) => e.detail,
                'detail',
                contains(ServerClaude.pathVariable),
              ),
        ),
      );
      expect(hosts['dev'].installingClaude, isNull);
      expect(Directory(p.join(dataDir.path, 'claude')).existsSync(), isFalse);
    });
  });

  group('Claude Code on the built-in core', () {
    late Directory home;
    late FakeApi api;
    final self = ServerClaude.selfCommand;

    setUp(() async {
      home = Directory.systemTemp.createTempSync('baocode-remote-core-');
      api = await FakeApi.start(errands: (_) => Reply.text('A title'));
      ClaudeCore.current = () => ClaudeCore.builtin;
      // On the host, as its server saved in the app says.
      hosts.savedServers = () => {
        'dev': const SshServer(hostName: 'dev', core: SshCore.builtin),
      };
      // The server, from its source, run as the core.
      ServerClaude.selfCommand = () => [
        p.join(p.dirname(Platform.resolvedExecutable), 'dart'),
        p.absolute('packages/bao_remote/bin/baocode_server.dart'),
      ];
      if (!File(ServerClaude.selfCommand().first).existsSync()) {
        ServerClaude.selfCommand = () => [
          'dart',
          p.absolute('packages/bao_remote/bin/baocode_server.dart'),
        ];
      }
    });
    tearDown(() async {
      ClaudeCore.current = () => ClaudeCore.fallback;
      ServerClaude.selfCommand = self;
      await api.close();
      home.deleteSync(recursive: true);
    });

    Map<String, String> hostEnvironment({bool key = true}) => {
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      'HOME': home.path,
      'BAOCODE_CLAUDE_DATA_PATH': p.join(home.path, '.claude'),
      if (key) ...{
        'ANTHROPIC_API_KEY': 'sk-host',
        'ANTHROPIC_BASE_URL': api.baseUrl,
      },
    };

    test('runs there: the server run as the core, its session kept there '
        'as the CLI keeps one', () async {
      ClaudeEnvironment.use(hostEnvironment());
      api.model.script.addAll([
        Reply.tool('Write', {
          'file_path': p.join(root, 'there.txt'),
          'content': 'from the core\n',
        }),
        Reply.text('written there'),
      ]);
      final location = RemoteLocation.of('dev', root);
      // On an upstream of this machine's Settings → Models, over the
      // host's own key.
      final transport = await startClaude(
        ClaudeLaunch(
          cwd: location,
          permissionMode: 'acceptEdits',
          model: 'claude-sonnet-4-5',
          env: launchEnvironment(
            provider: ModelProvider(
              id: 'up',
              name: 'Upstream',
              baseUrl: api.baseUrl,
              auth: ProviderAuth.apiKey,
            ),
            model: 'claude-sonnet-4-5',
            key: 'sk-upstream',
          ),
        ),
      );
      expect(transport, isA<RemoteClaudeTransport>());
      final messages = <Map<String, Object?>>[];
      transport.messages.listen(messages.add);
      transport
        ..write({
          'type': 'control_request',
          'request_id': 'init',
          'request': {'subtype': 'initialize'},
        })
        ..write({
          'type': 'user',
          'message': {'role': 'user', 'content': 'write there.txt'},
        });
      await until(
        () => messages.any((m) => m['type'] == 'result'),
        timeout: const Duration(seconds: 90),
      );
      final result = messages.firstWhere((m) => m['type'] == 'result');
      expect(result['result'], 'written there');
      expect(
        File(p.join(root, 'there.txt')).readAsStringSync(),
        'from the core\n',
      );
      expect(api.headers.map((h) => h['x-api-key']).toSet(), {'sk-upstream'});
      expect(api.model.requests.map((r) => r.body['model']).toSet(), {
        'claude-sonnet-4-5',
      });
      final init = messages.firstWhere(
        (m) => m['type'] == 'system' && m['subtype'] == 'init',
      );
      expect(init['cwd'], root);
      transport.close();
      await transport.exited.timeout(const Duration(seconds: 20));
      final sessions = await const ClaudeCatalog().sessionsIn(location);
      expect([for (final s in sessions) s.id], [init['session_id']]);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('no upstream: not started there on the host\'s own setup, nor '
        'its CLI', () async {
      final fake = File(p.join(home.path, 'fake-claude'))
        ..writeAsStringSync('#!/bin/sh\ntouch "${home.path}/cli-ran"\n');
      Process.runSync('chmod', ['+x', fake.path]);
      final environment = {
        ...hostEnvironment(),
        'BAOCODE_CLAUDE_PATH': fake.path,
      };
      CliLocator.use(environment);
      ClaudeEnvironment.use(environment);
      await expectLater(
        startClaude(ClaudeLaunch(cwd: RemoteLocation.of('dev', root))),
        throwsA(
          isA<ClaudeUnavailable>().having(
            (error) => error.message,
            'message',
            remoteClaudeNoModel('dev'),
          ),
        ),
      );
      expect(File(p.join(home.path, 'cli-ran')).existsSync(), isFalse);
      expect(api.headers, isEmpty);
    });
  });

  group('Open Remote Project', () {
    test('a host, then a folder there, then opened', () async {
      Directory(p.join(root, 'app')).createSync();
      final shown = <RemoteHostPickRequest>[];
      final browser = _Browser();
      String? opened;
      final flow = OpenRemoteFlow(
        show: shown.add,
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (location) => opened = location,
        hosts: hosts,
        configHosts: () async => ['dev', 'prod'],
      );
      await flow.start();
      final hostsPick = shown.single;
      expect(hostsPick.added, isEmpty);
      expect(hostsPick.config.map((e) => e.label), ['dev', 'prod']);
      expect(hostsPick.wsl, isEmpty);
      expect(hostsPick.knownHosts, {'dev', 'prod'});

      hostsPick.onPick(hostsPick.config.first.host);
      // The browser, for a folder of dev: connected to, at its home first.
      await until(() => browser.requests.isNotEmpty);
      final request = browser.requests.single;
      expect(request.host, 'dev');
      expect(request.files, isFalse);
      final model = RemoteBrowserModel(request);
      addTearDown(model.dispose);
      await model.connect();
      expect(model.phase, RemoteBrowserPhase.ready);
      expect(model.directory, model.home);
      expect(await model.goTo(root), isNull);
      expect(model.visible.map((e) => e.name), ['app']);
      model.select('app');
      expect(model.target, p.join(root, 'app'));
      browser.answer(model.target);
      await until(() => opened != null);
      expect(opened, RemoteLocation.of('dev', p.join(root, 'app')));
    });

    test('a folder read that takes a while says so, its entries in its '
        'place once read', () async {
      // A host whose replies take a while; fast ones show no wait at all.
      connector.replyDelay = const Duration(milliseconds: 300);
      remoteReadingDelay = const Duration(milliseconds: 50);
      addTearDown(() => remoteReadingDelay = const Duration(milliseconds: 200));
      Directory(p.join(root, 'app')).createSync();
      final browser = _Browser();
      final flow = OpenRemoteFlow(
        show: (_) {},
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        hosts: hosts,
        configHosts: () async => ['dev'],
      );
      flow.startAt('dev');
      final model = RemoteBrowserModel(browser.requests.single);
      addTearDown(model.dispose);
      await model.connect();
      final going = model.goTo(root);
      await until(() => model.readingShown);
      expect(model.visible, isEmpty);
      await going;
      expect(model.readingShown, isFalse);
      expect(model.visible.map((e) => e.name), ['app']);
    });

    test('the hosts added come first, by their names and icons; then '
        "~/.ssh/config's", () async {
      final shown = <RemoteHostPickRequest>[];
      final browser = _Browser();
      String? connected;
      final flow = OpenRemoteFlow(
        show: shown.add,
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        onConnected: (host) => connected = host,
        added: ['me@box:2222', 'dev'],
        labelOf: (host) => host == 'me@box:2222' ? 'Ubuntu' : host,
        iconOf: (host) => host == 'me@box:2222' ? const Text('🐧') : null,
        hosts: hosts,
        configHosts: () async => ['dev', 'prod'],
      );
      await flow.start();
      final pick = shown.single;
      expect(pick.added.map((e) => e.label), ['Ubuntu', 'dev']);
      expect(pick.config.map((e) => e.label), ['prod']);
      final ubuntu = pick.added.first;
      expect(ubuntu.address, 'me@box:2222');
      expect(ubuntu.icon, isA<Text>());
      // Its address is already known.
      expect(pick.knownHosts, contains('me@box:2222'));

      pick.onPick(pick.added.elementAt(1).host);
      await until(() => browser.requests.isNotEmpty);
      // Connected as the browser connects.
      expect(connected, isNull);
      await browser.requests.single.connect();
      expect(connected, 'dev');
    });

    test("this machine's WSL distributions last, by their names; not "
        'edited', () async {
      final before = defaultWslHosts;
      defaultWslHosts = () async => ['wsl+Ubuntu-24.04', 'wsl+Debian'];
      addTearDown(() => defaultWslHosts = before);
      final shown = <RemoteHostPickRequest>[];
      final browser = _Browser();
      final flow = OpenRemoteFlow(
        show: shown.add,
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        onEdit: (_) {},
        added: ['wsl+Debian'],
        hosts: hosts,
        configHosts: () async => ['dev'],
      );
      await flow.start();
      final pick = shown.single;
      expect(pick.added.map((e) => e.label), ['Debian']);
      expect(pick.added.single.editable, isFalse);
      expect(pick.config.map((e) => e.label), ['dev']);
      expect(pick.wsl.map((e) => e.label), ['Ubuntu-24.04']);
      final ubuntu = pick.wsl.single;
      expect(ubuntu.address, 'Ubuntu-24.04');
      expect(ubuntu.editable, isFalse);
      expect(ubuntu.icon, isNull);
      pick.onPick(ubuntu.host);
      await until(() => browser.requests.isNotEmpty);
      expect(browser.requests.single.host, 'wsl+Ubuntu-24.04');
    });

    test('a server added, what was typed given; those added edited, '
        "not ~/.ssh/config's; addedHosts refreshes on reopen", () async {
      final shown = <RemoteHostPickRequest>[];
      final adding = <String?>[];
      final editing = <String>[];
      final dynamicAdded = ['me@box:2222', 'dev'];
      final flow = OpenRemoteFlow(
        show: shown.add,
        browse: _Browser().call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        addedHosts: () => dynamicAdded,
        addressOf: (host) => host == 'me@box:2222' ? 'me@10.0.0.9' : host,
        labelOf: (host) => host == 'me@box:2222' ? 'Ubuntu' : host,
        onAdd: adding.add,
        onEdit: editing.add,
        hosts: hosts,
        configHosts: () async => ['dev', 'prod'],
      );
      await flow.start();
      final pick = shown.single;
      // Where it is now, as saved.
      final ubuntu = pick.added.firstWhere((item) => item.label == 'Ubuntu');
      expect(ubuntu.address, 'me@10.0.0.9');
      expect(ubuntu.editable, isTrue);
      pick.onEdit!(ubuntu.host);
      expect(editing, ['me@box:2222']);
      expect(
        pick.added.firstWhere((item) => item.label == 'dev').editable,
        isFalse,
      );
      expect(
        pick.config.firstWhere((item) => item.label == 'prod').editable,
        isFalse,
      );
      pick.onAdd!(null);
      pick.onAdd!('me@new');
      expect(adding, [null, 'me@new']);

      // Reopening picks up newly saved hosts from addedHosts.
      dynamicAdded.add('me@new');
      await flow.start();
      expect(shown.last.added.map((e) => e.host), [
        'me@box:2222',
        'dev',
        'me@new',
      ]);
    });

    test('a changed host key: forgotten when asked, then connected again; '
        "a server refusing to sign in, edited", () async {
      connector.failure = const SshConnectException(
        SshFailure.hostKeyChanged,
        'The host key changed.',
      );
      final browser = _Browser();
      final forgotten = <String>[];
      final editing = <String>[];
      final flow = OpenRemoteFlow(
        show: (_) {},
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        onEdit: editing.add,
        onForgetHostKey: (host) async {
          forgotten.add(host);
          connector.failure = const SshConnectException(
            SshFailure.authentication,
            'The host refused to sign in.',
          );
          return true;
        },
        hosts: hosts,
        configHosts: () async => const [],
      );
      flow.startAt('me@moved');
      final model = RemoteBrowserModel(browser.requests.single);
      addTearDown(model.dispose);
      await model.connect();
      expect(model.phase, RemoteBrowserPhase.failed);
      expect(
        sshErrorText(model.connectError, englishLocalizations).$1,
        startsWith("The server's key changed"),
      );
      // No Retry (the dialog's for none but closing actions), nor Edit.
      final changed = model.failureActions;
      expect(changed.map((action) => action.label), [
        'Remove the Old Key and Connect',
      ]);
      expect(changed.single.closes, isFalse);
      expect(await changed.single.run(), isTrue);
      expect(forgotten, ['me@moved']);
      await model.connect();
      expect(
        sshErrorText(model.connectError, englishLocalizations).$1,
        startsWith('The server refused to sign in'),
      );
      final edit = model.failureActions.single;
      expect(edit.label, 'Edit');
      expect(edit.closes, isTrue);
      await edit.run();
      expect(editing, ['me@moved']);
    });

    test('a host that cannot be reached: why, and Retry', () async {
      connector.failure = const SshConnectException(
        SshFailure.unreachable,
        'The host could not be reached.',
        detail: 'ssh: Could not resolve hostname nowhere',
      );
      final shown = <RemoteHostPickRequest>[];
      final browser = _Browser();
      final flow = OpenRemoteFlow(
        show: shown.add,
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        hosts: hosts,
        configHosts: () async => const [],
      );
      await flow.start();
      shown.single.onPick('nowhere');
      await until(() => browser.requests.isNotEmpty);
      final model = RemoteBrowserModel(browser.requests.single);
      addTearDown(model.dispose);
      await model.connect();
      final (message, detail) = sshErrorText(
        model.connectError,
        englishLocalizations,
      );
      expect(
        message,
        'The server could not be reached: check the address, port and network.',
      );
      expect(detail, contains('nowhere'));
      // Nothing but Retry, the dialog's own.
      expect(model.failureActions, isEmpty);
      connector.failure = null;
      await model.connect();
      expect(model.phase, RemoteBrowserPhase.ready);
    });
  });

  group('Open Remote File', () {
    test('a host, then a file there, then opened', () async {
      Directory(p.join(root, 'lib')).createSync();
      Directory(p.join(root, 'app')).createSync();
      File(p.join(root, 'lib', 'a.dart')).writeAsStringSync('a');
      File(p.join(root, 'lib', 'sub.dart')).writeAsStringSync('b');
      File(p.join(root, 'notes.md')).writeAsStringSync('');
      final shown = <RemoteHostPickRequest>[];
      final browser = _Browser();
      String? opened;
      final flow = OpenRemoteFileFlow(
        show: shown.add,
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (location) => opened = location,
        hosts: hosts,
        configHosts: () async => ['dev', 'prod'],
      );
      await flow.start();
      final hostsPick = shown.single;
      expect(hostsPick.config.map((e) => e.label), ['dev', 'prod']);

      hostsPick.onPick(hostsPick.config.first.host);
      await until(() => browser.requests.isNotEmpty);
      final request = browser.requests.single;
      expect(request.files, isTrue);
      final model = RemoteBrowserModel(request);
      addTearDown(model.dispose);
      await model.connect();
      await model.goTo(root);
      // Folders before files; a folder is walked into, a file picked.
      expect(model.visible.map((e) => e.name), ['app', 'lib', 'notes.md']);
      model.select('lib');
      expect(model.target, isNull);
      await model.open(model.pathOf('lib'));
      expect(model.visible.map((e) => e.name), ['a.dart', 'sub.dart']);
      model.select('a.dart');
      browser.answer(model.target);
      await until(() => opened != null);
      expect(opened, RemoteLocation.of('dev', p.join(root, 'lib', 'a.dart')));
    });

    test('a path typed: a file selected where it is, a folder walked '
        'into; one not there said', () async {
      Directory(p.join(root, 'lib')).createSync();
      File(p.join(root, 'lib', 'a.dart')).writeAsStringSync('a');
      final browser = _Browser();
      final flow = OpenRemoteFileFlow(
        show: (_) {},
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        hosts: hosts,
        configHosts: () async => const [],
      );
      unawaited(flow.open('dev', directory: root));
      final model = RemoteBrowserModel(browser.requests.single);
      addTearDown(model.dispose);
      await model.connect();
      expect(model.directory, root);
      final file = p.join(root, 'lib', 'a.dart');
      expect(await model.goTo(file), isNull);
      expect(model.directory, p.join(root, 'lib'));
      expect(model.target, file);

      expect(await model.goTo(root), isNull);
      expect(model.directory, root);
      // Relative to where it is.
      expect(await model.goTo('lib'), isNull);
      expect(model.directory, p.join(root, 'lib'));
      expect(await model.goTo('nowhere'), p.join(root, 'lib', 'nowhere'));
      expect(model.directory, p.join(root, 'lib'));
      // The way back, and forward again.
      await model.back();
      expect(model.directory, root);
      await model.forward();
      expect(model.directory, p.join(root, 'lib'));
      await model.up();
      expect(model.directory, root);
      expect(model.selected, 'lib');
    });
  });

  group('the remote browser', () {
    test('hidden entries left out until asked; a new folder made and '
        'selected', () async {
      Directory(p.join(root, 'app')).createSync();
      Directory(p.join(root, '.cache')).createSync();
      final browser = _Browser();
      OpenRemoteFlow(
        show: (_) {},
        browse: browser.call,
        l10n: englishLocalizations,
        onOpen: (_) {},
        hosts: hosts,
        configHosts: () async => const [],
      ).startAt('dev');
      final model = RemoteBrowserModel(browser.requests.single);
      addTearDown(model.dispose);
      await model.connect();
      await model.goTo(root);
      expect(model.visible.map((e) => e.name), ['app']);
      expect(model.hiddenCount, 1);
      model.view = const RemoteBrowserView(hidden: true);
      expect(model.visible.map((e) => e.name), ['.cache', 'app']);

      // Filtered: the first match selected, for Enter.
      model.filter = 'AP';
      expect(model.visible.map((e) => e.name), ['app']);
      expect(model.selected, 'app');
      expect(model.target, p.join(root, 'app'));
      model.filter = '';

      final name = model.freeName('app');
      expect(name, 'app 2');
      await model.makeFolder(name);
      expect(Directory(p.join(root, 'app 2')).existsSync(), isTrue);
      expect(model.selected, 'app 2');
      expect(model.target, p.join(root, 'app 2'));
      model.select(null);
      // Nothing selected: the folder it is in.
      expect(model.target, root);
    });

    test('saving: files listed beside the folders, one clicked its name '
        'taken; where to save, the name where it is', () async {
      Directory(p.join(root, 'src')).createSync();
      File(p.join(root, 'notes.md')).writeAsStringSync('');
      final model = RemoteBrowserModel(
        RemoteBrowseRequest(
          host: 'dev',
          saveName: 'Untitled-1',
          directory: root,
          connect: hosts['dev'].reconnect,
        ),
      );
      addTearDown(model.dispose);
      await model.connect();
      expect(model.directory, root);
      expect(model.visible.map((e) => e.name), ['src', 'notes.md']);
      expect(model.name, 'Untitled-1');
      expect(model.target, p.join(root, 'Untitled-1'));

      // A folder selected keeps the name; a file gives its own.
      model.select('src');
      expect(model.name, 'Untitled-1');
      model.select('notes.md');
      expect(model.name, 'notes.md');
      expect(model.entryNamed('notes.md')?.isDirectory, isFalse);
      expect(model.entryNamed('src')?.isDirectory, isTrue);
      expect(model.entryNamed('new.md'), isNull);

      model.name = '  ';
      expect(model.target, isNull);
    });

    test('recent locations: the latest first, each once, so many kept', () {
      final model = RemoteBrowserModel(
        RemoteBrowseRequest(
          host: 'dev',
          connect: () => throw UnimplementedError(),
        ),
        locations: ['/a', '/b'],
      );
      addTearDown(model.dispose);
      model
        ..remember('/b')
        ..remember('/c');
      expect(model.locations, ['/c', '/b', '/a']);
      for (var i = 0; i < 30; i++) {
        model.remember('/x$i');
      }
      expect(model.locations, hasLength(remoteRecentLocationsKept));
      expect(model.locations.first, '/x29');
    });

    test('names sorted as Finder sorts them', () {
      final names = ['file10', 'File2', 'file1', 'b', 'A'];
      expect(names..sort(compareNames), ['A', 'b', 'file1', 'File2', 'file10']);
    });
  });

  group('the status bar\'s remote entry', () {
    testWidgets('shows the state, and opens the remote menu when clicked', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: SizedBox()),
        ),
      );
      final context = tester.element(find.byType(SizedBox));
      // Idle (never asked for): the state alone, not clickable.
      final plain = SshStatusIndicator(hosts['dev']).item(context);
      expect(plain.text, 'SSH: dev (disconnected)');
      expect(plain.onTapRect, isNull);
      expect(plain.tooltip, isNot(contains('Click for')));
      // A WSL distribution: by its name.
      expect(
        SshStatusIndicator(hosts['wsl+Ubuntu']).item(context).text,
        'WSL: Ubuntu (disconnected)',
      );
      expect(
        claudeInstallText(
          englishLocalizations,
          'wsl+Ubuntu',
          const ClaudeInstallProgress(0, null),
        ),
        englishLocalizations.remoteInstallingClaude('Ubuntu'),
      );

      // Connected: the system there, as its server says.
      await tester.runAsync(() => hosts['dev'].reconnect());
      expect(
        SshStatusIndicator(hosts['dev']).item(context).tooltip,
        contains(
          englishLocalizations.remoteStatusSystem(
            systemName(hosts['dev'].hello!.platform),
          ),
        ),
      );
      expect(systemName(const RemotePlatform('win', 'x64')), 'Windows x64');
      expect(systemName(const RemotePlatform('win', 'arm64')), 'Windows arm64');
      expect(
        systemName(const RemotePlatform('linux', 'x64', libc: 'musl')),
        'Linux x64',
      );

      // Installing Claude Code there: how far once its size is known.
      hosts['dev'].installingClaude = const ClaudeInstallProgress(10, null);
      expect(
        SshStatusIndicator(hosts['dev']).item(context).text,
        'SSH: dev (installing Claude Code...)',
      );
      hosts['dev'].installingClaude = const ClaudeInstallProgress(50, 100);
      expect(
        SshStatusIndicator(hosts['dev']).item(context).text,
        'SSH: dev (installing Claude Code 50%)',
      );
      hosts['dev'].installingClaude = null;
      await tester.runAsync(() => hosts['dev'].close());

      // With the menu: the same state, clickable, its tooltip saying so.
      Rect? chosen;
      final host = hosts['dev'];
      final item = SshStatusIndicator(
        host,
        onChoose: (rect) => chosen = rect,
      ).item(context);
      expect(item.text, plain.text);
      expect(item.tooltip, contains('Click for the hosts'));
      expect(item.onTapRect, isNotNull);
      final rect = Rect.fromLTWH(1, 2, 3, 4);
      item.onTapRect!(rect);
      expect(chosen, rect);
    });

    testWidgets('the entry clicked hands its rect to onTapRect', (
      tester,
    ) async {
      Rect? tapped;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: IdeStatusBar(
                left: [
                  IdeStatusBarItem(
                    'SSH: dev',
                    onTapRect: (rect) => tapped = rect,
                  ),
                ],
                right: const [],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('SSH: dev'));
      await tester.pump();
      expect(tapped, isNotNull);
      expect(tapped!.isEmpty, isFalse);
    });
  });
}

/// Finds `dart` for every server: the fake one.
class _DartProvider implements LspServerProvider {
  @override
  Future<LspServerLocation> locate(LspServerDefinition server) async =>
      LspServerFound(dartExecutable);

  @override
  Future<void> install(
    String package, {
    void Function(String message)? onProgress,
  }) async {}
}

/// Under flutter_test every HttpClient request gets a 400, unless the test
/// clears the override (see remote_lsp_test.dart): skipped then.
Object _httpOverridden() {
  HttpOverrides.global = null;
  return false;
}

/// The sessions on the host its folder is on: one, once it is reached.
class _HostCatalog implements SessionCatalog {
  @override
  Future<List<ProjectRecord>> projects() async => const [];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    await SshHosts.instance[RemoteLocation.hostOf(cwd)!].ready;
    return [
      SessionRecord(
        id: 'kept-${RemoteLocation.hostOf(cwd) ?? 'local'}',
        title: 'Kept there',
        updatedAt: DateTime(2026, 10, 7),
        cwd: cwd,
      ),
    ];
  }

  @override
  Future<void> delete(String id) async {}
}

/// The remote browser as the flows see it: the requests it was shown for,
/// each answered by the test.
class _Browser {
  final requests = <RemoteBrowseRequest>[];
  final _answers = <Completer<String?>>[];

  Future<String?> call(RemoteBrowseRequest request) {
    requests.add(request);
    final answer = Completer<String?>();
    _answers.add(answer);
    return answer.future;
  }

  void answer(String? path) => _answers.last.complete(path);
}

class _ObservableConnection implements SshConnection {
  _ObservableConnection(this.target, this._link);

  @override
  final SshTarget target;

  @override
  String get host => target.text;

  final MemoryLink _link;
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  RemoteClient get client => _link.client;

  @override
  RemoteHello get hello => _link.client.hello!;

  @override
  Future<void> get done => _link.client.peer.done;

  @override
  bool linked = true;

  @override
  bool stalled = false;

  @override
  DateTime? retryAt;

  @override
  SshConnectException? lastError;

  @override
  SshConnection? get replacement => null;

  @override
  SshConnection? takeReplacement() => null;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  int get debugLinkListenerCount => 0;

  @override
  String get log => '';

  @override
  Future<void> retryNow() async {}

  void emitChange() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Future<void> close() async {
    await _link.server.shutdown();
    await _link.drop();
    await dispose();
  }

  Future<void> dispose() async {
    if (!_changes.isClosed) await _changes.close();
  }
}
