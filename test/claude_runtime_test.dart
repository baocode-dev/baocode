@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart' show RemotePlatform;
import 'package:bao_remote/local.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/claude_install_progress.dart';
import 'package:baocode/kernel/claude_code/claude_path_setting.dart';
import 'package:baocode/kernel/claude_code/local_claude_io.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/remote/remote_status.dart';
import 'package:baocode/settings/pages/general_page.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The Claude Code run on a machine: the newest of the user's builds and
/// the one BaoCode downloaded for them, downloaded where there is none
/// that runs, or only ones too old.
void main() {
  late Directory home;
  late Directory data;
  late _FakeReleases releases;
  late ClaudeRuntime runtime;
  const platform = 'darwin-arm64';

  setUp(() async {
    // flutter_test answers every HttpClient request with a 400.
    HttpOverrides.global = null;
    home = Directory.systemTemp.createTempSync('baocode-runtime-');
    data = Directory(p.join(home.path, 'data'))..createSync();
    releases = await _FakeReleases.start(platform);
    ClaudeRelease.baseOverride = releases.base;
    final environment = {'PATH': '/usr/bin:/bin', 'HOME': home.path};
    CliLocator.candidatesOverride = (_) => const [];
    CliLocator.use(environment);
    runtime = ClaudeRuntime(
      managed: ManagedClaude(p.join(data.path, 'claude')),
      platform: platform,
    );
  });
  tearDown(() async {
    ClaudeRelease.baseOverride = null;
    CliLocator.candidatesOverride = null;
    CliLocator.use(null);
    LocalClaude.runtime = null;
    ClaudePathSetting.current = () => null;
    await releases.close();
    home.deleteSync(recursive: true);
  });

  /// A build of the user's at [name] that says it is [version], and counts
  /// how often it is asked.
  String build(String name, String? version) {
    final file = File(p.join(home.path, name, 'claude'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'echo asked >> "${p.join(home.path, name, 'asked')}"\n'
        '${version == null ? 'exit 3' : 'echo "$version (Claude Code)"'}\n',
      );
    Process.runSync('chmod', ['+x', file.path]);
    return file.path;
  }

  int asked(String name) {
    final file = File(p.join(home.path, name, 'asked'));
    return file.existsSync() ? file.readAsLinesSync().length : 0;
  }

  void install(String version) {
    final managed = runtime.managed;
    managed.binaryOf(version)
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['+x', managed.binaryOf(version).path]);
    File(p.join(managed.directory, 'CURRENT')).writeAsStringSync('$version\n');
  }

  test('the newest of the user\'s builds, the first of them where they '
      'are as new; each asked once', () async {
    final old = build('old', '1.0.5');
    final newer = build('newer', '2.1.0');
    final same = build('same', '2.1.0');
    CliLocator.candidatesOverride = (_) => [old, newer, same];
    expect((await runtime.locate()).executable, newer);
    expect((await runtime.locate()).executable, newer);
    // Kept across runs, by the file.
    final again = ClaudeRuntime(managed: runtime.managed, platform: platform);
    expect((await again.locate()).executable, newer);
    expect([asked('old'), asked('newer'), asked('same')], [1, 1, 1]);
    // Replaced (updated): asked again.
    build('old', '3.0.0');
    expect((await again.locate()).executable, old);
    expect(asked('old'), 2);
  });

  test('a single build is run without being asked', () async {
    final only = build('only', '1.0.0');
    CliLocator.candidatesOverride = (_) => [only];
    expect((await runtime.locate()).executable, only);
    expect(asked('only'), 0);
  });

  for (final (failure, command) in [
    ('a nonzero exit', 'exit 1'),
    ('a timeout', 'exec sleep 30'),
    ('invalid output', 'echo unknown'),
    ('an oversized version component', 'echo 2.1.999999999999999999999'),
  ]) {
    test('the same CLI can report its version after $failure', () async {
      final file = File(p.join(home.path, 'claude'))
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'if [ -f "\$HOME/ready" ]; then echo "2.1.353 (Claude Code)"\n'
          'else $command\nfi\n',
        );
      Process.runSync('chmod', ['+x', file.path]);
      CliLocator.candidatesOverride = (_) => [file.path];
      final cli = await runtime.locate(checkUpdates: false);
      final timeout = ClaudeRuntime.askTimeout;
      addTearDown(() => ClaudeRuntime.askTimeout = timeout);
      ClaudeRuntime.askTimeout = const Duration(milliseconds: 100);
      expect(await runtime.versionOf(cli), isNull);
      ClaudeRuntime.askTimeout = timeout;
      final cache = File(p.join(runtime.managed.directory, 'versions.json'));
      expect(cache.existsSync(), isFalse);

      // The readiness marker changes while the executable keeps its stamp.
      final ready = File(p.join(home.path, 'ready'))..createSync();
      expect(await runtime.versionOf(cli), '2.1.353');
      ready.deleteSync();
      final again = ClaudeRuntime(managed: runtime.managed, platform: platform);
      expect(await again.versionOf(cli), '2.1.353');
    });
  }

  test(
    'legacy invalid entries let the newer user CLI be found again',
    () async {
      final user = build('user', '2.1.353');
      CliLocator.candidatesOverride = (_) => [user];
      final cli = await runtime.locate(checkUpdates: false);
      expect(await runtime.versionOf(cli), '2.1.353');
      final cache = File(p.join(runtime.managed.directory, 'versions.json'));
      final entries = jsonDecode(cache.readAsStringSync()) as Map;
      install('2.1.352');
      const invalidVersions = [null, '', 'unknown', '1.0.0-invalid'];
      for (final invalid in invalidVersions) {
        entries.values.single['version'] = invalid;
        cache.writeAsStringSync(jsonEncode(entries));
        final again = ClaudeRuntime(
          managed: runtime.managed,
          platform: platform,
        );
        final selected = await again.locate(checkUpdates: false);
        expect(selected.executable, user);
        expect(await again.versionOf(selected), '2.1.353');
      }
      expect(asked('user'), 1 + invalidVersions.length);
    },
  );

  test('the one installed where it is newer, its updater off; the user\'s '
      'where it is as new', () async {
    final own = build('own', '2.0.0');
    CliLocator.candidatesOverride = (_) => [own];
    install('2.5.0');
    final cli = await runtime.locate();
    expect(cli.executable, runtime.managed.installed);
    expect(cli.environment['DISABLE_AUTOUPDATER'], '1');
    install('2.0.0');
    expect((await runtime.locate()).executable, own);
  });

  test(
    'one that cannot say its version is passed over for one that can',
    () async {
      final broken = build('broken', null);
      CliLocator.candidatesOverride = (_) => [broken];
      install('1.0.0');
      expect((await runtime.locate()).executable, runtime.managed.installed);
    },
  );

  test(
    'a failed channel check does not opt a user installation into updates',
    () async {
      final user = build('user', '2.1.353');
      CliLocator.candidatesOverride = (_) => [user];
      releases.refuse = true;
      await expectLater(
        runtime.checkUpdate(latest: true),
        throwsA(isA<ClaudeDownloadFailed>()),
      );
      expect(
        File(p.join(runtime.managed.directory, '.channel')).existsSync(),
        isFalse,
      );
      expect((await runtime.locate()).executable, user);
      expect(
        File(p.join(runtime.managed.directory, '.checked')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'daily checks use the saved channel and never roll back a newer build',
    () async {
      install('10.0.0');
      await runtime.checkUpdate(latest: true);
      final next = ClaudeRuntime(managed: runtime.managed, platform: platform);
      expect(next.useLatest, isTrue);
      await next.locate();
      expect(releases.served, ['/latest']);
      final stamp = File(p.join(runtime.managed.directory, '.checked'));
      stamp.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      await next.locate();
      // Join the automatic check already started by locate.
      await next.fetch();
      expect(releases.served, ['/latest', '/latest']);
      expect(next.managed.version, '10.0.0');
      await next.checkUpdate(latest: false);
      expect(next.useLatest, isFalse);
      expect(releases.served.last, '/stable');
      expect(next.managed.version, '10.0.0');
    },
  );

  test('none: the release\'s current one is downloaded, checked, with its '
      'progress, then run', () async {
    final seen = <(int, int)>[];
    final cli = await runtime.locate(
      onDownload: (received, size) => seen.add((received, size)),
    );
    expect(cli.executable, p.join(data.path, 'claude', 'claude-9.9.9'));
    expect(File(cli.executable).readAsBytesSync(), releases.binary);
    expect(seen.first, (0, releases.binary.length));
    expect(seen.last, (releases.binary.length, releases.binary.length));
    // Not without being asked to.
    runtime.managed.binaryOf('9.9.9').deleteSync();
    await expectLater(runtime.locate(), throwsA(isA<ClaudeNotInstalled>()));
  });

  test('one too old is passed over, with all no newer; the current one is '
      'downloaded in their place', () async {
    final newer = build('newer', '1.2.0');
    final old = build('old', '1.1.0');
    CliLocator.candidatesOverride = (_) => [old, newer];
    expect((await runtime.locate()).executable, newer);
    expect(await runtime.rejectTooOld(newer), isTrue);
    final cli = await runtime.locate(onDownload: (_, _) {});
    expect(cli.executable, runtime.managed.installed);
    expect(releases.served, contains('/9.9.9/$platform/claude'));
  });

  test('the installed one too old: a newer one of the release installed '
      'in its place, else none to try', () async {
    install('1.0.0');
    final installed = runtime.managed.installed!;
    expect(await runtime.rejectTooOld(installed), isTrue);
    expect(runtime.managed.version, '9.9.9');
    expect(
      File(installed).existsSync(),
      isFalse,
      reason: 'the one it replaced is removed',
    );
    expect(await runtime.rejectTooOld(runtime.managed.installed!), isFalse);
  });

  test('the one the user named is run as it is, nothing compared; one '
      'not there says how to undo it', () async {
    final named = build('named', '0.1.0');
    install('9.0.0');
    var path = named;
    final runtime = ClaudeRuntime(
      managed: ManagedClaude(p.join(data.path, 'claude')),
      platform: platform,
      named: (_) => (path: path, undo: 'Clear it.'),
    );
    expect((await runtime.locate()).executable, named);
    expect(asked('named'), 0);
    path = p.join(home.path, 'gone');
    await expectLater(
      runtime.locate(onDownload: (_, _) {}),
      throwsA(
        isA<ClaudeUnavailable>()
            .having((e) => e.message, 'message', contains(path))
            .having((e) => e.detail, 'detail', contains('Clear it.')),
      ),
    );
    expect(releases.served, isEmpty);
  });

  test('Settings name the one to run here, `~` the home; '
      'BAOCODE_CLAUDE_PATH in the environment is not read', () async {
    final named = build('named', '0.1.0');
    final other = build('other', '1.0.0');
    CliLocator.candidatesOverride = (_) => [other];
    CliLocator.use({
      'PATH': '/usr/bin:/bin',
      'HOME': home.path,
      'BAOCODE_CLAUDE_PATH': named,
    });
    LocalClaude.runtime = null;
    expect((await LocalClaude.locate(install: false)).executable, other);
    ClaudePathSetting.current = () => '~/named/claude';
    expect((await LocalClaude.locate(install: false)).executable, named);
    ClaudePathSetting.current = () => '~/missing/claude';
    final status = await LocalClaude.status();
    expect(
      status,
      isA<LocalClaudeFailed>().having(
        (s) => s.message,
        'message',
        contains('Settings → General → Claude Code'),
      ),
    );
  });

  test('whether it is installed: the user\'s, the one downloaded, or the '
      'one named; as last looked', () async {
    LocalClaude.runtime = runtime;
    await LocalClaude.lookForInstall();
    expect(LocalClaude.installed(), isFalse);
    install('2.0.0');
    // Not looked again yet.
    expect(LocalClaude.installed(), isFalse);
    await LocalClaude.lookForInstall();
    expect(LocalClaude.installed(), isTrue);

    LocalClaude.runtime = ClaudeRuntime(
      managed: ManagedClaude(p.join(data.path, 'none')),
      platform: platform,
    );
    final own = build('own', '2.0.0');
    CliLocator.candidatesOverride = (_) => [own];
    await LocalClaude.lookForInstall();
    expect(LocalClaude.installed(), isTrue);

    // One named that is not there: none, whatever else there is.
    LocalClaude.runtime = null;
    ClaudePathSetting.current = () => p.join(home.path, 'missing');
    await LocalClaude.lookForInstall();
    expect(LocalClaude.installed(), isFalse);
  });

  test('downloaded ahead, as the CLI is picked: once, where there is '
      'none; its progress cleared after', () async {
    LocalClaude.runtime = runtime;
    expect(await LocalClaude.status(), isA<LocalClaudeMissing>());
    await LocalClaude.install();
    // Installed now: the core, unset, is the CLI from here on.
    expect(LocalClaude.installed(), isTrue);
    expect(await LocalClaude.status(), isA<LocalClaudeFound>());
    expect(LocalClaudeInstall.instance.progress, isNull);
    final served = releases.served.length;
    await LocalClaude.install();
    expect(releases.served, hasLength(served));
  });

  test('its status: the one run, its version, whether BaoCode downloaded '
      'it; none yet', () async {
    LocalClaude.runtime = runtime;
    expect(await LocalClaude.status(), isA<LocalClaudeMissing>());
    install('2.0.0');
    expect(
      await LocalClaude.status(),
      isA<LocalClaudeFound>()
          .having((s) => s.version, 'version', '2.0.0')
          .having((s) => s.downloaded, 'downloaded', isTrue),
    );
    final own = build('own', '2.0.0');
    CliLocator.candidatesOverride = (_) => [own];
    expect(
      await LocalClaude.status(),
      isA<LocalClaudeFound>()
          .having((s) => s.path, 'path', own)
          .having((s) => s.version, 'version', '2.0.0')
          .having((s) => s.downloaded, 'downloaded', isFalse),
    );
  });

  testWidgets('Settings → General: the path set, and the one in use under '
      'it', (tester) async {
    // Tall enough for the Claude Code group, below the chat's.
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> show(LocalClaudeStatus status) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: GeneralSettingsPage(claudeStatus: () async => status),
          ),
        ),
      );
      await tester.pump();
    }

    // The core, unset, with no Claude Code installed: BaoCode's own,
    // nothing downloaded unasked.
    await show(const LocalClaudeMissing());
    expect(find.text('Built-in'), findsOneWidget);
    // With one installed: the CLI.
    ClaudeCore.cliInstalled = () => true;
    addTearDown(() => ClaudeCore.cliInstalled = () => false);
    await show(const LocalClaudeFound('/usr/local/bin/claude', '2.1.3'));
    expect(find.text('Claude Code CLI'), findsOneWidget);
    expect(find.text('Built-in'), findsNothing);
    expect(find.text('Automatic'), findsOneWidget);
    expect(find.text('In use: /usr/local/bin/claude (2.1.3)'), findsOneWidget);
    await show(
      const LocalClaudeFound('/data/claude-2.1.4', '2.1.4', downloaded: true),
    );
    expect(
      find.text('In use: Claude Code 2.1.4, downloaded by BaoCode'),
      findsOneWidget,
    );
    await show(const LocalClaudeMissing());
    expect(find.textContaining('None found yet'), findsOneWidget);
  });

  test('a download refused says how to install it by hand', () async {
    LocalClaude.runtime = runtime;
    releases.refuse = true;
    await expectLater(
      LocalClaude.locate(),
      throwsA(
        isA<ClaudeUnavailable>().having(
          (e) => e.detail,
          'detail',
          contains('https://claude.ai/install.sh'),
        ),
      ),
    );
    expect(LocalClaudeInstall.instance.progress, isNull);
  });

  test('Windows\' builds are named as the release names them', () {
    expect(
      ClaudeRelease.platformOf(const RemotePlatform('win', 'x64')),
      'win32-x64',
    );
    expect(
      ClaudeRelease.platformOf(const RemotePlatform('win', 'arm64')),
      'win32-arm64',
    );
    expect(
      ClaudeRelease.platformOf(
        const RemotePlatform('linux', 'x64', libc: 'musl'),
      ),
      'linux-x64-musl',
    );
    expect(
      ClaudeRelease.platformOf(const RemotePlatform('darwin', 'arm64')),
      'darwin-arm64',
    );
    expect(ClaudeRelease.fileOf('win32-x64'), 'claude.exe');
    expect(ClaudeRelease.fileOf('linux-x64'), 'claude');
  });

  testWidgets('its download\'s progress over the chat of a local project', (
    tester,
  ) async {
    final local = LocalClaudeInstall.instance;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ClaudeInstallBanner(location: home.path, local: local),
        ),
      ),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    local.progress = const ClaudeInstallProgress(50, 200);
    await tester.pump();
    expect(find.text('Downloading Claude Code… 25%'), findsOneWidget);
    local.progress = null;
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  test(
    'CliLocator finds claude in nvm / npm-global fallback directories and adds '
    'its bin folder to PATH',
    () {
      if (Platform.isWindows) return;
      CliLocator.candidatesOverride = null;
      final nvmOld = p.join(
        home.path,
        '.nvm',
        'versions',
        'node',
        'v20.11.0',
        'bin',
        'claude',
      );
      final nvmNew = p.join(
        home.path,
        '.nvm',
        'versions',
        'node',
        'v22.14.0',
        'bin',
        'claude',
      );
      final npmGlobal = p.join(home.path, '.npm-global', 'bin', 'claude');
      for (final filePath in [nvmOld, nvmNew, npmGlobal]) {
        File(filePath)
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/usr/bin/env node\n');
      }
      final found = CliLocator.installed({
        'HOME': home.path,
        'PATH': '/usr/bin:/bin',
      });
      final paths = found.map((c) => c.executable).toList();
      expect(paths, containsAll([npmGlobal, nvmNew, nvmOld]));
      expect(paths.indexOf(nvmNew), lessThan(paths.indexOf(nvmOld)));
      final nvmCli = found.firstWhere((c) => c.executable == nvmNew);
      expect(nvmCli.environment['PATH']!.split(':').first, p.dirname(nvmNew));
    },
  );

  test('ClaudeRuntime.locate refreshes cached login environment when initial '
      'lookup finds nothing', () async {
    if (Platform.isWindows) return;
    CliLocator.candidatesOverride = (env) => [
      for (final dir in (env['PATH'] ?? '').split(':'))
        if (dir.isNotEmpty) '$dir/claude',
    ];
    ClaudeEnvironment.use(null);
    final dir = Directory(p.join(home.path, 'late-bin'))..createSync();
    final markerFile = File(p.join(home.path, 'shell-count'));
    final fakeShell = File(p.join(home.path, 'fake-shell.sh'))
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'count=0\n'
        'if [ -f "${markerFile.path}" ]; then count=\$(cat "${markerFile.path}"); fi\n'
        'count=\$((count + 1))\n'
        'echo \$count > "${markerFile.path}"\n'
        'if [ \$count -eq 1 ]; then export PATH="/usr/bin:/bin"; else export PATH="${dir.path}:/usr/bin:/bin"; fi\n'
        'export HOME="${home.path}"\n'
        'shift; while [ "\$1" != "-c" ] && [ \$# -gt 0 ]; do shift; done; shift\n'
        'eval "\$1"\n',
      );
    Process.runSync('chmod', ['+x', fakeShell.path]);
    ClaudeEnvironment.shellOverride = fakeShell.path;
    addTearDown(() {
      ClaudeEnvironment.shellOverride = null;
      ClaudeEnvironment.use(null);
    });

    // Prime the cached environment before claude is installed.
    final initial = await ClaudeEnvironment.of();
    expect(initial['PATH'], '/usr/bin:/bin');

    // Install claude into late-bin afterwards; locate() refreshes once.
    final installed = build('late-bin', '2.5.0');
    final cli = await runtime.locate();
    expect(cli.executable, installed);
  });
}

/// downloads.claude.ai as the installer reads it: `/stable`, a version's
/// `manifest.json`, and its build for [platform].
class _FakeReleases {
  _FakeReleases._(this._server, this.platform);

  static Future<_FakeReleases> start(String platform) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final releases = _FakeReleases._(server, platform);
    server.listen(releases._serve);
    return releases;
  }

  final HttpServer _server;
  final String platform;
  final List<String> served = [];
  final List<int> binary = utf8.encode('#!/bin/sh\necho "9.9.9"\n');

  /// Every request refused, as for a machine without the internet.
  bool refuse = false;

  String get base => 'http://127.0.0.1:${_server.port}';

  Future<void> _serve(HttpRequest request) async {
    final path = request.uri.path;
    final response = request.response;
    if (refuse) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }
    served.add(path);
    if (path == '/stable' || path == '/latest') {
      response.write('9.9.9\n');
    } else if (path == '/9.9.9/manifest.json') {
      response.write(
        jsonEncode({
          'version': '9.9.9',
          'platforms': {
            platform: {
              'checksum': sha256.convert(binary).toString(),
              'size': binary.length,
            },
          },
        }),
      );
    } else if (path == '/9.9.9/$platform/claude') {
      response.add(binary);
    } else {
      response.statusCode = HttpStatus.notFound;
    }
    await response.close();
  }

  Future<void> close() => _server.close(force: true);
}
