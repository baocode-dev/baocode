import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:bao_remote/client.dart';
import 'package:bao_remote/files.dart' show IdeFileNotFoundException;
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:bao_remote/server.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _TestHarness {
  _TestHarness._(this.server, this.client, this.dataDir);

  static Future<_TestHarness> start() async {
    final dataDir = Directory.systemTemp.createTempSync('baocode-agy-test-');
    final toServer = StreamController<String>();
    final toClient = StreamController<String>();
    final server = RemoteServer(
      RpcPeer(toServer.stream, toClient.add),
      dataDir: dataDir.path,
      version: 'test',
    );
    final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
    await client.initialize();
    return _TestHarness._(server, client, dataDir);
  }

  final RemoteServer server;
  final RemoteClient client;
  final Directory dataDir;

  ManagedAgy get managed => ManagedAgy(p.join(dataDir.path, 'antigravity'));

  Future<void> close() async {
    await server.shutdown();
    if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
  }
}

/// Builds a `.tar.gz` archive containing an `antigravity` executable script
/// and returns `(archiveFile, build)`.
(File, AgyBuild) _makeTarGzBuild(
  Directory dir, {
  required String version,
  required String target,
  required String scriptBody,
}) {
  final src = Directory(p.join(dir.path, 'src-$version'))
    ..createSync(recursive: true);
  final bin = File(p.join(src.path, 'antigravity'))
    ..writeAsStringSync(scriptBody);
  if (!Platform.isWindows) {
    Process.runSync('chmod', ['755', bin.path]);
  }
  final archive = File(p.join(dir.path, 'antigravity-$version.tar.gz'));
  final tar = Process.runSync('tar', [
    '-czf',
    archive.path,
    '-C',
    src.path,
    'antigravity',
  ]);
  if (tar.exitCode != 0) {
    fail('tar failed: ${tar.stderr}');
  }
  final digest = sha512.convert(archive.readAsBytesSync()).toString();
  final build = AgyBuild(
    version: version,
    target: target,
    url:
        'https://storage.googleapis.com/antigravity-public/antigravity-cli/$version/antigravity_$target.tar.gz',
    sha512: digest,
  );
  return (archive, build);
}

void main() {
  group('Protocol & RpcError', () {
    test('RemoteProtocol.version is 13 and AgyUnavailable round-trips', () {
      expect(RemoteProtocol.version, 13);
      const original = AgyUnavailable(
        'Sign in required',
        notInstalled: true,
        signIn: true,
        detail: 'No cached token',
      );
      final encoded = RpcError.from(original).toJson();
      final decoded = RpcError.fromJson(encoded).toException();
      expect(decoded, isA<AgyUnavailable>());
      final error = decoded as AgyUnavailable;
      expect(error.message, 'Sign in required');
      expect(error.notInstalled, isTrue);
      expect(error.signIn, isTrue);
      expect(error.detail, 'No cached token');
    });
  });

  group('ServerAgyRuntime environment & proxy helpers', () {
    test(
      'injects headless Linux file token storage and disables auto-update',
      () {
        final headless = ServerAgyRuntime.buildProcessEnvironment(
          {'PATH': '/usr/bin'},
          {'HTTPS_PROXY': 'http://127.0.0.1:7890'},
          isLinux: true,
        );
        expect(headless['AGY_CLI_DISABLE_AUTO_UPDATE'], 'true');
        expect(headless['AGY_CLI_FORCE_FILE_TOKEN_STORAGE'], '1');
        expect(headless['HTTPS_PROXY'], 'http://127.0.0.1:7890');

        final desktopLinux = ServerAgyRuntime.buildProcessEnvironment(
          {'DISPLAY': ':0'},
          const {},
          isLinux: true,
        );
        expect(
          desktopLinux.containsKey('AGY_CLI_FORCE_FILE_TOKEN_STORAGE'),
          isFalse,
        );

        final explicitLinux = ServerAgyRuntime.buildProcessEnvironment(
          const {},
          {'AGY_CLI_FORCE_FILE_TOKEN_STORAGE': '0'},
          isLinux: true,
        );
        expect(explicitLinux['AGY_CLI_FORCE_FILE_TOKEN_STORAGE'], '0');

        final macos = ServerAgyRuntime.buildProcessEnvironment(
          const {},
          const {},
          isLinux: false,
        );
        expect(macos['AGY_CLI_DISABLE_AUTO_UPDATE'], 'true');
        expect(macos.containsKey('AGY_CLI_FORCE_FILE_TOKEN_STORAGE'), isFalse);
      },
    );

    test('findProxyForEnvironment honors HTTP_PROXY, HTTPS_PROXY, ALL_PROXY, NO_PROXY', () {
      expect(ServerAgyRuntime.findProxyForEnvironment(const {}), isNull);

      final fromHttps = ServerAgyRuntime.findProxyForEnvironment({
        'HTTPS_PROXY': 'http://proxy.internal:8080',
        'NO_PROXY': 'bypass.local,.corp.test',
      })!;
      expect(
        fromHttps(Uri.parse('https://storage.googleapis.com/a')),
        contains('PROXY proxy.internal:8080'),
      );
      expect(fromHttps(Uri.parse('https://bypass.local/a')), 'DIRECT');
      expect(fromHttps(Uri.parse('https://api.corp.test/a')), 'DIRECT');

      final fromAll = ServerAgyRuntime.findProxyForEnvironment({
        'ALL_PROXY': 'http://127.0.0.1:7890',
      })!;
      expect(
        fromAll(Uri.parse('https://example.com')),
        contains('PROXY 127.0.0.1:7890'),
      );
      expect(
        fromAll(Uri.parse('http://example.com')),
        contains('PROXY 127.0.0.1:7890'),
      );
    });
  });

  group('AgyCommandLine.parse', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('agy-cli-parse-');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('parses all ClaudeLaunch flags, settings, mcp-config, and prompt splitting', () {
      final settingsFile = File(p.join(tempDir.path, 'settings.json'))
        ..writeAsStringSync(
          jsonEncode({
            'effortLevel': 'high',
            'env': {'FOO': 'bar'},
          }),
        );
      final promptFile = File(p.join(tempDir.path, 'prompt.txt'))
        ..writeAsStringSync(
          '${AgyLaunchOptions.defaultAppendedSystemPrompt}\n\nExtra workspace instructions.',
        );

      final parsed = AgyCommandLine.parse(
        [
          '-p',
          '--print',
          '--verbose',
          '--include-partial-messages',
          '--replay-user-messages',
          '--allow-dangerously-skip-permissions',
          '--permission-prompt-tool',
          'stdio',
          '--thinking-display',
          'summarized',
          '--input-format',
          'stream-json',
          '--output-format',
          'stream-json',
          '--permission-mode',
          'acceptEdits',
          '--model',
          'gemini-3.8-flash',
          '--effort',
          'high',
          '--autocompact',
          '250000',
          '-r',
          'sess-42',
          '--add-dir',
          '/extra/one',
          '--add-dir',
          '/extra/two',
          '--settings',
          settingsFile.path,
          '--settings',
          jsonEncode({'extraKey': true}),
          '--no-session-persistence',
          '--mcp-config',
          jsonEncode({
            'mcpServers': {
              'baocode': {'type': 'sdk', 'name': 'baocode'},
              'ext': {
                'command': 'node',
                'args': ['server.js'],
              },
            },
          }),
          '--strict-mcp-config',
          '--allowedTools',
          'mcp__baocode,Read',
          '--tools',
          'Read,Edit',
          '--append-system-prompt-file',
          promptFile.path,
          '--agy-root',
          '/srv/agy',
        ],
        cwd: '/repo',
        environment: {'HOME': '/home/dev'},
      );

      expect(parsed.agyRoot, '/srv/agy');
      expect(parsed.inputFormat, 'stream-json');
      expect(parsed.outputFormat, 'stream-json');
      final o = parsed.options;
      expect(o.cwd, '/repo');
      expect(o.resume, 'sess-42');
      expect(o.model, 'gemini-3.8-flash');
      expect(o.permissionMode, 'acceptEdits');
      expect(o.effort, 'high');
      expect(o.autocompact, 250000);
      expect(o.persist, isFalse);
      expect(o.directories, ['/extra/one', '/extra/two']);
      expect(o.sdkServers, ['baocode']);
      expect(o.flagSettings['effortLevel'], 'high');
      expect(o.flagSettings['extraKey'], isTrue);
      expect((o.flagSettings['mcpServers'] as Map).containsKey('ext'), isTrue);
      expect(
        (o.flagSettings['mcpServers'] as Map).containsKey('baocode'),
        isFalse,
      );
      expect(
        (o.flagSettings['permissions'] as Map)['allow'],
        containsAll(['mcp__baocode', 'Read']),
      );
      expect(
        o.appendedSystemPrompt,
        AgyLaunchOptions.defaultAppendedSystemPrompt,
      );
      expect(o.instructions, 'Extra workspace instructions.');
    });

    test('preserves custom --append-system-prompt without default prefix as instructions', () {
      final parsed = AgyCommandLine.parse(
        [
          '--dangerously-skip-permissions',
          '--append-system-prompt',
          'Custom prompt without default header',
        ],
        cwd: '/repo',
        environment: const {},
      );
      expect(parsed.options.permissionMode, 'bypassPermissions');
      expect(
        parsed.options.appendedSystemPrompt,
        AgyLaunchOptions.defaultAppendedSystemPrompt,
      );
      expect(
        parsed.options.instructions,
        'Custom prompt without default header',
      );
    });

    test('supports --system-prompt and --system-prompt-file', () {
      final sysFile = File(p.join(tempDir.path, 'sys.txt'))
        ..writeAsStringSync('Bot system instructions');
      final parsed = AgyCommandLine.parse(
        ['--system-prompt-file', sysFile.path],
        cwd: '/repo',
        environment: const {},
      );
      expect(parsed.options.instructions, 'Bot system instructions');
    });
  });

  group('RemoteServer <-> RemoteClient Antigravity RPCs', () {
    late _TestHarness harness;
    late Directory workDir;
    late String target;

    setUp(() async {
      ManagedAgy.systemCandidatesOverride = (_) => const [];
      harness = await _TestHarness.start();
      workDir = Directory.systemTemp.createTempSync('baocode-agy-work-');
      target = AgyRelease.targetOf(harness.client.hello!.platform);
    });

    tearDown(() async {
      ManagedAgy.systemCandidatesOverride = null;
      AgyRelease.feedOverride = null;
      AgyRelease.downloadsPrefixOverride = null;
      ServerAgy.selfCommand = null;
      await harness.close();
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    test(
      'prefers existing system-installed antigravity binary over managed copy',
      () async {
        final sysBin = File(p.join(workDir.path, 'antigravity'))
          ..writeAsStringSync('''#!/bin/sh
if [ "\$1" = "--version" ]; then
  echo "antigravity 3.1.4"
  exit 0
fi
if [ "\$1" = "models" ]; then
  printf 'system-model\\tSystem Model\\n'
  exit 0
fi
''');
        if (!Platform.isWindows) {
          Process.runSync('chmod', ['755', sysBin.path]);
        }
        ManagedAgy.systemCandidatesOverride = (_) => [sysBin.path];

        expect(await harness.client.agyVersion(), '3.1.4');
        final models = await harness.client.agyModels();
        expect(models.map((m) => m.id).toList(), ['system-model']);
      },
    );

    test(
      'agyInstall honors fast probeTimeoutMs when direct feed stalls',
      () async {
        final stalled = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => stalled.close(force: true));
        stalled.listen((req) {
          // Deliberately never reply so probeTimeout triggers quickly.
        });
        AgyRelease.feedOverride = 'http://127.0.0.1:${stalled.port}/manifests';

        final sw = Stopwatch()..start();
        await expectLater(
          harness.client.agyInstall(
            probeTimeout: const Duration(milliseconds: 250),
          ),
          throwsA(isA<AgyUnavailable>()),
        );
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(2500));
      },
    );

    test('agyVersion is null before install and startClaude(core: agy) throws typed errors', () async {
      expect(await harness.client.agyVersion(), isNull);

      await expectLater(
        harness.client.startClaude(
          cwd: p.join(workDir.path, 'missing'),
          arguments: const [],
          core: 'agy',
        ),
        throwsA(isA<IdeFileNotFoundException>()),
      );

      await expectLater(
        harness.client.startClaude(
          cwd: workDir.path,
          arguments: const [],
          core: 'agy',
        ),
        throwsA(
          isA<AgyUnavailable>().having(
            (e) => e.notInstalled,
            'notInstalled',
            isTrue,
          ),
        ),
      );
    });

    test(
      'agyUpload verifies SHA-512, unpacks .tar.gz in chunks, and installs',
      () async {
        final (archive, build) = _makeTarGzBuild(
          workDir,
          version: '1.8.0',
          target: target,
          scriptBody: '#!/bin/sh\necho "mock-agy 1.8.0"\n',
        );

        // Wrong target rejected.
        final wrongTargetBuild = AgyBuild(
          version: build.version,
          target: target == 'linux_amd64' ? 'darwin_arm64' : 'linux_amd64',
          url: build.url,
          sha512: build.sha512,
        );
        await expectLater(
          harness.client.agyUpload(wrongTargetBuild, archive),
          throwsA(isA<AgyUnavailable>()),
        );

        // Wrong SHA-512 rejected.
        final badShaBuild = AgyBuild(
          version: build.version,
          target: build.target,
          url: build.url,
          sha512: '0' * 128,
        );
        await expectLater(
          harness.client.agyUpload(badShaBuild, archive, chunkSize: 128),
          throwsA(
            isA<AgyUnavailable>().having(
              (e) => e.detail,
              'detail',
              contains('checksum'),
            ),
          ),
        );

        // Valid chunked upload succeeds.
        final progress = <(int, int)>[];
        final installedVersion = await harness.client.agyUpload(
          build,
          archive,
          chunkSize: 128,
          onProgress: (sent, size) => progress.add((sent, size)),
        );
        expect(installedVersion, '1.8.0');
        expect(await harness.client.agyVersion(), '1.8.0');
        expect(progress, isNotEmpty);
        expect(progress.last.$1, archive.lengthSync());
        expect(progress.last.$2, archive.lengthSync());

        final exe = await harness.managed.executable();
        final run = Process.runSync(exe, const []);
        expect(run.exitCode, 0);
        expect('${run.stdout}'.trim(), 'mock-agy 1.8.0');
      },
      skip: Platform.isWindows ? 'POSIX shell/tar test' : false,
    );

    test(
      'agyLatestVersion and agyInstall fetch from release feed with progress',
      () async {
        final (archive, tarBuild) = _makeTarGzBuild(
          workDir,
          version: '1.9.2',
          target: target,
          scriptBody: '#!/bin/sh\necho "installed-via-feed"\n',
        );
        final archiveBytes = archive.readAsBytesSync();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final baseUrl = 'http://127.0.0.1:${server.port}';
        server.listen((request) async {
          final res = request.response;
          if (request.uri.path == '/manifests/$target.json') {
            res.write(
              jsonEncode({
                'version': '1.9.2',
                'url': '$baseUrl/downloads/1.9.2/antigravity_$target.tar.gz',
                'sha512': tarBuild.sha512,
              }),
            );
          } else if (request.uri.path ==
              '/downloads/1.9.2/antigravity_$target.tar.gz') {
            res.contentLength = archiveBytes.length;
            res.add(archiveBytes);
          } else {
            res.statusCode = HttpStatus.notFound;
          }
          await res.close();
        });

        AgyRelease.feedOverride = '$baseUrl/manifests';
        AgyRelease.downloadsPrefixOverride = '$baseUrl/downloads/';

        expect(await harness.client.agyLatestVersion(), '1.9.2');

        final progress = <(int, int)>[];
        await harness.client.agyInstall(
          onProgress: (received, total) => progress.add((received, total)),
        );
        expect(await harness.client.agyVersion(), '1.9.2');
        expect(progress, isNotEmpty);
        expect(progress.last.$1, archiveBytes.length);
        expect(progress.last.$2, archiveBytes.length);
      },
      skip: Platform.isWindows ? 'POSIX shell/tar test' : false,
    );

    test(
      'agyModels parses models and maps unauthenticated output to signIn error',
      () async {
        final (archive1, build1) = _makeTarGzBuild(
          workDir,
          version: '1.8.1',
          target: target,
          scriptBody: '''#!/bin/sh
if [ "\$1" = "models" ]; then
  printf 'gemini-3.8-flash-low\tGemini 3.8 Flash (Low)\\n'
  printf 'gemini-3.8-flash-high\tGemini 3.8 Flash (High)\\n'
  printf 'claude-sonnet-4\tClaude Sonnet 4\\n'
  exit 0
fi
exit 1
''',
        );
        await harness.client.agyUpload(build1, archive1);

        final models = await harness.client.agyModels();
        expect(models, [
          const AgyModel(
            'gemini-3.8-flash',
            'Gemini 3.8 Flash',
            efforts: ['low', 'high'],
          ),
          const AgyModel('claude-sonnet-4', 'Claude Sonnet 4'),
        ]);

        // Replace with unauthenticated mock.
        final (archive2, build2) = _makeTarGzBuild(
          workDir,
          version: '1.8.2',
          target: target,
          scriptBody: '''#!/bin/sh
if [ "\$1" = "models" ]; then
  echo "Error: Please sign in first" >&2
  exit 1
fi
exit 1
''',
        );
        await harness.client.agyUpload(build2, archive2);

        await expectLater(
          harness.client.agyModels(),
          throwsA(
            isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue),
          ),
        );
      },
      skip: Platform.isWindows ? 'POSIX shell/tar test' : false,
    );

    test('agySignIn streams line + URL events, accepts authCode, and kills process on cancel', () async {
      final markerFile = File(p.join(workDir.path, 'login-pid.txt'));
      final codeFile = File(p.join(workDir.path, 'received-code.txt'));
      final (archive, build) = _makeTarGzBuild(
        workDir,
        version: '1.8.3',
        target: target,
        scriptBody:
            '''#!/bin/sh
if [ "\$1" = "acp" ] && [ "\$2" = "--login" ]; then
  echo \$\$ > "${markerFile.path}"
  if [ "\$MOCK_MODE" = "cancel" ]; then
    echo "Open https://accounts.google.com/o/oauth2/v2/auth?client_id=abc&redirect_uri=urn%3Aietf%3Awg%3Aoauth%3A2.0%3Aoob"
    sleep 30
    exit 0
  fi
  echo "Please open https://accounts.google.com/o/oauth2/v2/auth?client_id=abc&redirect_uri=http%3A%2F%2F127.0.0.1%3A45678%2Foauth2callback."
  IFS= read -r code
  echo "\$code" > "${codeFile.path}"
  if [ "\$code" = "expected-code-99" ]; then
    echo "Signed in!"
    exit 0
  fi
  echo "Invalid code" >&2
  exit 1
fi
exit 1
''',
      );
      await harness.client.agyUpload(build, archive);

      // 1. Happy path: loopback URL + code submission + done.
      final events = <Map<String, Object?>>[];
      final urlReceived = Completer<void>();
      final done = Completer<void>();
      final sub = harness.client.agySignIn().listen(
        (event) {
          events.add(event);
          if (event['type'] == 'url' && !urlReceived.isCompleted) {
            urlReceived.complete();
          }
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        onError: (Object error) {
          if (!done.isCompleted) done.completeError(error);
        },
      );
      await urlReceived.future.timeout(const Duration(seconds: 5));
      final urlEvent = events.firstWhere((e) => e['type'] == 'url');
      expect(
        urlEvent['url'],
        'https://accounts.google.com/o/oauth2/v2/auth?client_id=abc&redirect_uri=http%3A%2F%2F127.0.0.1%3A45678%2Foauth2callback',
      );
      expect(urlEvent['callbackPort'], 45678);
      expect(urlEvent['needsCode'], isFalse);

      await harness.client.agySubmitAuthCode('expected-code-99');
      await done.future.timeout(const Duration(seconds: 5));
      await sub.cancel();

      expect(codeFile.readAsStringSync().trim(), 'expected-code-99');
      expect(events.any((e) => e['type'] == 'line'), isTrue);
      expect(events.last, {'type': 'done'});

      // 2. Cancel path: OOB URL (needsCode: true) + cancelling stream kills process.
      if (markerFile.existsSync()) markerFile.deleteSync();
      final cancelUrl = Completer<Map<String, Object?>>();
      final cancelSub = harness.client
          .agySignIn(environment: const {'MOCK_MODE': 'cancel'})
          .listen((event) {
            if (event['type'] == 'url' && !cancelUrl.isCompleted) {
              cancelUrl.complete(event);
            }
          });
      final oobEvent = await cancelUrl.future.timeout(
        const Duration(seconds: 5),
      );
      expect(oobEvent['callbackPort'], isNull);
      expect(oobEvent['needsCode'], isTrue);
      final loginPid = int.parse(markerFile.readAsStringSync().trim());
      await cancelSub.cancel();

      // Wait briefly and verify the process exited.
      var alive = true;
      for (var i = 0; i < 30; i++) {
        final check = Process.runSync('kill', ['-0', '$loginPid']);
        if (check.exitCode != 0) {
          alive = false;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(alive, isFalse);
    }, skip: Platform.isWindows ? 'POSIX shell/tar test' : false);

    test('agySignOut sends ACP logout', () async {
      final logoutLog = File(p.join(workDir.path, 'logout.log'));
      final (archive, build) = _makeTarGzBuild(
        workDir,
        version: '1.8.4',
        target: target,
        scriptBody:
            '''#!/bin/sh
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1}}\\n' "\$id"
      ;;
    *'"method":"logout"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "logged-out" > "${logoutLog.path}"
      printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "\$id"
      ;;
  esac
done
''',
      );
      await harness.client.agyUpload(build, archive);
      await harness.client.agySignOut();
      expect(logoutLog.existsSync(), isTrue);
      expect(logoutLog.readAsStringSync().trim(), 'logged-out');
    }, skip: Platform.isWindows ? 'POSIX shell/tar test' : false);

    test('agySignOut blocks credential reimport if ACP logout fails', () async {
      final managed = harness.managed;
      final userHome = p.join(workDir.path, 'user-home');
      final token = File(
        p.join(managed.home, 'antigravity-cli', 'antigravity-oauth-token'),
      );
      final marker = File(
        p.join(managed.root, ServerAgyRuntime.signedOutMarkerName),
      );
      final (archive, build) = _makeTarGzBuild(
        workDir,
        version: '1.8.4',
        target: target,
        scriptBody:
            '''#!/bin/sh
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1}}\\n' "\$id"
      ;;
    *'"method":"logout"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      /bin/rm "${token.path}"
      printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32603,"message":"Logout failed"}}\\n' "\$id"
      ;;
  esac
done
''',
      );
      await harness.client.agyUpload(build, archive);
      token.parent.createSync(recursive: true);
      token.writeAsStringSync(
        jsonEncode({
          'id_token_email': 'alice@example.com',
          'token': {'refresh_token': 'original'},
        }),
      );
      final runtime = ServerAgyRuntime(
        managed: managed,
        platform: harness.client.hello!.platform,
        baseEnvironment: () async => {
          'HOME': userHome,
          'PATH': '/usr/bin:/bin',
          'SSH_TTY': '/dev/pts/0',
        },
      );
      addTearDown(runtime.stopAll);

      await expectLater(
        runtime.signOut(),
        throwsA(
          isA<AgyUnavailable>().having(
            (error) => error.message,
            'message',
            'Signing out of Antigravity did not finish',
          ),
        ),
      );
      expect(token.existsSync(), isFalse);
      expect(jsonDecode(marker.readAsStringSync()), {
        'account': sha256.convert(utf8.encode('alice@example.com')).toString(),
      });

      final companion = File(
        p.join(userHome, '.gemini', 'jetski-standalone-oauth-token'),
      );
      companion.parent.createSync(recursive: true);
      companion
        ..writeAsStringSync(
          jsonEncode({
            'id_token_email': 'ALICE@example.com',
            'token': {'refresh_token': 'rotated'},
          }),
        )
        ..setLastModifiedSync(
          marker.lastModifiedSync().add(const Duration(minutes: 1)),
        );
      expect((await runtime.syncCredentials()).changed, isFalse);
      expect(token.existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'POSIX shell/tar test' : false);

    test('agySwarmSnapshot, agySwarmTranscript, and agyDeleteSession', () async {
      const swarmId = '11111111-2222-3333-4444-555555555555';
      const workerConvId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
      final swarmDir = Directory(
        p.join(harness.managed.brainDir, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
        jsonEncode({
          'title': 'Remote Swarm Test',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'status': 'working',
            },
            'worker-a': {
              'conversation_id': workerConvId,
              'role': 'worker',
              'status': 'waiting',
              'model': 'gemini-3.8-flash',
            },
          },
        }),
      );
      File(p.join(swarmDir.path, 'board.jsonl')).writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': '@worker-a run checks', 'time': '2026-11-28 21:00:00'})}\n',
      );
      final transcriptFile = File(
        p.join(
          harness.managed.brainDir,
          workerConvId,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      )..parent.createSync(recursive: true);
      transcriptFile.writeAsStringSync(
        '${jsonEncode({'step_index': 1, 'type': 'PLANNER_RESPONSE', 'thinking': 'Checking files', 'content': 'All good', 'created_at': '2026-11-28T21:00:01Z'})}\n',
      );

      expect(await harness.client.agySwarmSnapshot('missing-swarm'), isNull);

      final snapshot = await harness.client.agySwarmSnapshot(swarmId);
      expect(snapshot, isNotNull);
      expect(snapshot!.swarmId, swarmId);
      expect(snapshot.title, 'Remote Swarm Test');
      expect(snapshot.members.length, 2);
      expect(snapshot.messages.length, 1);
      expect(snapshot.messages.first.text, '@worker-a run checks');

      final steps = await harness.client.agySwarmTranscript(workerConvId);
      expect(steps, isNotEmpty);

      // Delete session removes its brain directory.
      await harness.client.agyDeleteSession(swarmId);
      expect(
        Directory(p.join(harness.managed.brainDir, swarmId)).existsSync(),
        isFalse,
      );
    });

    test('claudeDelete cleans up linked antigravity-session data', () async {
      const claudeId = 'claude-session-for-agy-cleanup';
      const agyId = '22222222-3333-4444-5555-666666666666';
      final agyBrain = Directory(p.join(harness.managed.brainDir, agyId))
        ..createSync(recursive: true);

      // Write a session file under the resolved Claude config directory.
      final configDir = await ClaudeEnvironment.configDir();
      final projectDir = Directory(
        p.join(configDir, 'projects', 'server-agy-test-tmp'),
      )..createSync(recursive: true);
      final sessionFile = File(p.join(projectDir.path, '$claudeId.jsonl'))
        ..writeAsStringSync(
          '${jsonEncode({'type': AgyTransportCore.syncType, 'agySessionId': agyId})}\n',
        );
      addTearDown(() {
        if (sessionFile.existsSync()) sessionFile.deleteSync();
        if (projectDir.existsSync() && projectDir.listSync().isEmpty) {
          projectDir.deleteSync();
        }
      });

      await harness.client.claudeDelete(claudeId);
      expect(sessionFile.existsSync(), isFalse);
      expect(agyBrain.existsSync(), isFalse);
    });

    test('claudeDelete deletes session even with invalid UTF-8 and nested agy brain files', () async {
      const claudeId = 'claude-session-invalid-utf8';
      const agyId = '33333333-4444-5555-6666-777777777777';
      final agyBrain = Directory(
        p.join(harness.managed.brainDir, agyId, 'nested'),
      )..createSync(recursive: true);
      File(p.join(agyBrain.path, 'note.txt')).writeAsStringSync('hi');

      final configDir = await ClaudeEnvironment.configDir();
      final projectDir = Directory(
        p.join(configDir, 'projects', 'server-agy-test-utf8'),
      )..createSync(recursive: true);
      final sessionFile = File(p.join(projectDir.path, '$claudeId.jsonl'))
        ..writeAsBytesSync([
          0xff,
          0xfe,
          ...utf8.encode(
            '\n${jsonEncode({'type': AgyTransportCore.syncType, 'agySessionId': agyId})}\n',
          ),
        ]);
      addTearDown(() {
        if (sessionFile.existsSync()) sessionFile.deleteSync();
        if (projectDir.existsSync() && projectDir.listSync().isEmpty) {
          projectDir.deleteSync();
        }
      });

      await harness.client.claudeDelete(claudeId);
      expect(sessionFile.existsSync(), isFalse);
      expect(
        Directory(p.join(harness.managed.brainDir, agyId)).existsSync(),
        isFalse,
      );
    });

    test(
      'end-to-end baocode_server.dart agy with mock antigravity ACP script',
      () async {
        final (archive, build) = _makeTarGzBuild(
          workDir,
          version: '1.9.0',
          target: target,
          scriptBody: '''#!/bin/sh
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1}}\\n' "\$id"
      ;;
    *'"method":"session/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"sessions":[]}}\\n' "\$id"
      ;;
    *'"method":"session/new"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"12345678-1111-2222-3333-444444444444"}}\\n' "\$id"
      ;;
    *'"method":"session/set_config_option"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "\$id"
      ;;
    *'"method":"session/prompt"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"12345678-1111-2222-3333-444444444444","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello from remote agy!"}}}}\\n'
      printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"end_turn"}}\\n' "\$id"
      ;;
  esac
done
''',
        );
        await harness.client.agyUpload(build, archive);

        // Point ServerAgy.selfCommand to `dart bin/baocode_server.dart`.
        final serverScript = p.normalize(
          p.join(Directory.current.path, 'bin', 'baocode_server.dart'),
        );
        final resolvedScript = File(serverScript).existsSync()
            ? serverScript
            : p.normalize(
                p.join(
                  Directory.current.path,
                  'packages',
                  'bao_remote',
                  'bin',
                  'baocode_server.dart',
                ),
              );
        expect(File(resolvedScript).existsSync(), isTrue);
        ServerAgy.selfCommand = () => [
          Platform.resolvedExecutable,
          resolvedScript,
        ];

        final claudeConfigDir = Directory(p.join(workDir.path, 'claude-cfg'))
          ..createSync(recursive: true);

        final proc = await harness.client.startClaude(
          cwd: workDir.path,
          core: 'agy',
          arguments: const [
            '-p',
            '--input-format',
            'stream-json',
            '--output-format',
            'stream-json',
            '--verbose',
            '--model',
            'gemini-3.8-flash',
            '--no-session-persistence',
          ],
          environment: {
            'CLAUDE_CONFIG_DIR': claudeConfigDir.path,
            'BAOCODE_AGY_IGNORE_SYSTEM': '1',
          },
        );

        final received = <Map<String, Object?>>[];
        final initDone = Completer<void>();
        final resultDone = Completer<Map<String, Object?>>();
        final stderrBuf = StringBuffer();

        proc.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(stderrBuf.write);
        proc.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen((line) {
              if (line.trim().isEmpty) return;
              final msg = (jsonDecode(line) as Map).cast<String, Object?>();
              received.add(msg);
              if (msg['type'] == 'control_response' && !initDone.isCompleted) {
                initDone.complete();
              }
              if (msg['type'] == 'result' && !resultDone.isCompleted) {
                resultDone.complete(msg);
              }
            });

        void send(Map<String, Object?> msg) =>
            proc.write(utf8.encode('${jsonEncode(msg)}\n'));

        send({
          'type': 'control_request',
          'request_id': 'req-1',
          'request': {'subtype': 'initialize'},
        });
        await initDone.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () => fail('Init timed out; stderr: $stderrBuf'),
        );

        send({
          'type': 'user',
          'uuid': 'user-1',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Say hi'},
            ],
          },
        });
        final result = await resultDone.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () => fail('Turn timed out; stderr: $stderrBuf'),
        );
        expect(result['is_error'], isNot(true));

        final assistantTexts = [
          for (final msg in received)
            if (msg['type'] == 'assistant')
              for (final block
                  in ((msg['message'] as Map?)?['content'] as List? ??
                      const []))
                if (block is Map && block['type'] == 'text') block['text'],
        ];
        expect(assistantTexts.join(), contains('Hello from remote agy!'));
        // Never emit transport_exit over stdout (parent synthesizes it).
        expect(received.any((m) => m['type'] == 'transport_exit'), isFalse);

        await proc.closeStdin();
        final exitCode = await proc.exitCode.timeout(
          const Duration(seconds: 10),
        );
        expect(exitCode, 0);
      },
      skip: Platform.isWindows ? 'POSIX shell/tar test' : false,
    );
  });

  group('parseAgyAccountFromLog & runAgyModels', () {
    test('extracts email from applyAuthResult and OAuth success lines', () {
      const log = '''
I1129 23:35:22.152389 1 server_oauth.go:221] applyAuthResult: email=alice@gmail.com, authMethod=consumer, quotaProject=
I1129 23:35:22.152395 1 server_oauth.go:226] OAuth: authenticated successfully as alice@gmail.com
''';
      expect(parseAgyAccountFromLog(log), 'alice@gmail.com');

      const oauthOnly = '''
I1129 23:35:22.152395 1 server_oauth.go:226] OAuth: authenticated successfully as bob@example.org.
''';
      expect(parseAgyAccountFromLog(oauthOnly), 'bob@example.org');

      const refreshed = '''
I1129 23:35:22.152389 1 server_oauth.go:221] applyAuthResult: email=old@gmail.com, authMethod=consumer, quotaProject=
I1129 23:35:23.152389 1 server_oauth.go:221] applyAuthResult: email=new@gmail.com, authMethod=consumer, quotaProject=
''';
      expect(parseAgyAccountFromLog(refreshed), 'new@gmail.com');

      const noEmail = '''
I1129 23:35:22.152389 1 server_oauth.go:221] applyAuthResult: email=, authMethod=api_key, quotaProject=
''';
      expect(parseAgyAccountFromLog(noEmail), isNull);
      expect(parseAgyAccountFromLog('unrelated log line'), isNull);
    });

    test('runAgyModels reads signed-in account from --log-file and falls back when unsupported', () async {
      final tmp = Directory.systemTemp.createTempSync('agy-models-probe-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final withLog = File(p.join(tmp.path, 'agy-with-log'))
        ..writeAsStringSync('''#!/bin/sh
if [ "\$AGY_CLI_DISABLE_AUTO_UPDATE" != "true" ]; then
  echo "expected AGY_CLI_DISABLE_AUTO_UPDATE=true, got: \$AGY_CLI_DISABLE_AUTO_UPDATE" >&2
  exit 3
fi
if [ "\$1" = "--log-file" ] && [ "\$3" = "models" ]; then
  printf 'I1129 23:35:22.152389 1 server_oauth.go:221] applyAuthResult: email=carol@gmail.com, authMethod=consumer, quotaProject=\\n' > "\$2"
  printf 'gemini-4-neon-low\\tGemini 4 Neon (Low)\\n'
  printf 'gemini-4-neon-high\\tGemini 4 Neon (High)\\n'
  exit 0
fi
exit 1
''');
      Process.runSync('chmod', ['+x', withLog.path]);

      final res1 = await runAgyModels(
        executable: withLog.path,
        environment: const {},
      );
      expect(res1.account, 'carol@gmail.com');
      expect(res1.models, [
        const AgyModel(
          'gemini-4-neon',
          'Gemini 4 Neon',
          efforts: ['low', 'high'],
        ),
      ]);

      final legacy = File(p.join(tmp.path, 'agy-legacy'))
        ..writeAsStringSync('''#!/bin/sh
if [ "\$1" = "models" ]; then
  printf 'claude-sonnet-5-5\\tClaude Sonnet 5.5\\n'
  exit 0
fi
echo "flag provided but not defined: -log-file" >&2
exit 2
''');
      Process.runSync('chmod', ['+x', legacy.path]);

      final res2 = await runAgyModels(
        executable: legacy.path,
        environment: const {},
      );
      expect(res2.account, isNull);
      expect(res2.models, [
        const AgyModel('claude-sonnet-5-5', 'Claude Sonnet 5.5'),
      ]);
    }, skip: Platform.isWindows ? 'POSIX shell test' : false);

    test('runAgyModels maps ~/.gemini to geminiDir when file token storage is active and keeps HOME untouched otherwise', () async {
      final tmp = Directory.systemTemp.createTempSync('agy-gemini-home-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final origHome = Directory(p.join(tmp.path, 'orig-home'))..createSync();
      final managedHome = Directory(p.join(tmp.path, 'managed-home'))
        ..createSync();
      final tokenFile =
          File(
              p.join(
                managedHome.path,
                'antigravity-cli',
                'antigravity-oauth-token',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('mock-oauth-token');
      final envDump = File(p.join(tmp.path, 'env.txt'));

      final script = File(p.join(tmp.path, 'agy-file-token'))
        ..writeAsStringSync('''#!/bin/sh
printf 'HOME=%s\\nXDG_CONFIG_HOME=%s\\n' "\$HOME" "\$XDG_CONFIG_HOME" > "${envDump.path}"
if [ -f "\$HOME/.gemini/antigravity-cli/antigravity-oauth-token" ]; then
  printf 'gemini-4-neon-high\\tGemini 4 Neon (High)\\n'
  exit 0
fi
echo "Error: Please sign in to view available models." >&2
exit 1
''');
      Process.runSync('chmod', ['+x', script.path]);

      // 1. Headless Linux (AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1): redirects HOME
      // so ~/.gemini resolves to managedHome while preserving XDG_CONFIG_HOME.
      final resForced = await runAgyModels(
        executable: script.path,
        environment: {
          'HOME': origHome.path,
          'AGY_CLI_FORCE_FILE_TOKEN_STORAGE': '1',
        },
        geminiDir: managedHome.path,
      );
      expect(resForced.models.single.id, 'gemini-4-neon-high');
      final dump1 = envDump.readAsStringSync();
      expect(dump1, contains('XDG_CONFIG_HOME=${origHome.path}/.config'));
      final usedHome = RegExp(
        r'^HOME=(.+)$',
        multiLine: true,
      ).firstMatch(dump1)!.group(1)!;
      expect(usedHome, isNot(origHome.path));
      // Temp HOME must be cleaned up without touching managedHome contents.
      expect(Directory(usedHome).existsSync(), isFalse);
      expect(tokenFile.existsSync(), isTrue);

      // 2. Existing file token in managedHome even without env var still redirects.
      final resTokenFile = await runAgyModels(
        executable: script.path,
        environment: {'HOME': origHome.path},
        geminiDir: managedHome.path,
      );
      expect(resTokenFile.models.single.id, 'gemini-4-neon-high');

      // 3. No AGY_CLI_FORCE_FILE_TOKEN_STORAGE and no token file (e.g. macOS
      // Keychain / desktop keyring): HOME must stay untouched.
      tokenFile.deleteSync();
      await expectLater(
        runAgyModels(
          executable: script.path,
          environment: {'HOME': origHome.path},
          geminiDir: managedHome.path,
        ),
        throwsA(
          isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue),
        ),
      );
      expect(envDump.readAsStringSync(), contains('HOME=${origHome.path}\n'));
    }, skip: Platform.isWindows ? 'POSIX shell test' : false);

    test('isAgySignInRequired matches auth required phrases without false positives', () {
      expect(isAgySignInRequired('Authentication required'), isTrue);
      expect(isAgySignInRequired('auth required'), isTrue);
      expect(isAgySignInRequired('Not authenticated'), isTrue);
      expect(isAgySignInRequired('Please sign in first'), isTrue);
      expect(isAgySignInRequired('Please log in to continue'), isTrue);
      expect(isAgySignInRequired('User is not logged in'), isTrue);
      expect(isAgySignInRequired('Account logged out'), isTrue);
      expect(isAgySignInRequired('Error logged to /tmp/agy.log'), isFalse);
      expect(isAgySignInRequired('Network connection reset'), isFalse);
    });

    test('runAgyModels maps "Authentication required" output to signIn AgyUnavailable', () async {
      final tmp = Directory.systemTemp.createTempSync('agy-models-auth-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final script = File(p.join(tmp.path, 'agy-auth-req'))
        ..writeAsStringSync('''#!/bin/sh
echo "Authentication required" >&2
exit 1
''');
      Process.runSync('chmod', ['+x', script.path]);

      await expectLater(
        runAgyModels(executable: script.path, environment: const {}),
        throwsA(
          isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue),
        ),
      );
    }, skip: Platform.isWindows ? 'POSIX shell test' : false);

    group('SSH file OAuth token sync', () {
      String tokenJson({
        required String email,
        required String refresh,
        String access = 'access-1',
      }) => jsonEncode({
        'token': {
          'access_token': access,
          'token_type': 'Bearer',
          'refresh_token': refresh,
          'expiry': '2026-12-02T10:00:00Z',
          'expires_in': 3600,
        },
        'auth_method': 'oauth',
        'id_token_email': email,
      });

      test('usesFileTokenStorage detects SSH sessions and forced file storage on POSIX only', () {
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {}, isWindows: false),
          isFalse,
        );
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {
            'SSH_CONNECTION': '10.0.0.1 12345 10.0.0.2 22',
          }, isWindows: false),
          isTrue,
        );
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {
            'SSH_CLIENT': '10.0.0.1 12345 22',
          }, isWindows: false),
          isTrue,
        );
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {
            'SSH_TTY': '/dev/ttys001',
          }, isWindows: false),
          isTrue,
        );
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {
            'AGY_CLI_FORCE_FILE_TOKEN_STORAGE': '1',
          }, isWindows: false),
          isTrue,
        );
        expect(
          ServerAgyRuntime.usesFileTokenStorage(const {
            'SSH_CONNECTION': '10.0.0.1 12345 10.0.0.2 22',
          }, isWindows: true),
          isFalse,
        );
      });

      test('seeds missing token, ignores same-account refreshes, and propagates newer account switches', () {
        final tmp = Directory.systemTemp.createTempSync('agy-token-sync-');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final userHome = Directory(p.join(tmp.path, 'user-home'))..createSync();
        final root = Directory(p.join(tmp.path, 'baocode-agy'))..createSync();
        final geminiDir = p.join(root.path, 'home');
        final env = {
          'HOME': userHome.path,
          'SSH_CONNECTION': '10.0.0.1 55555 10.0.0.2 22',
        };

        final srcToken =
            File(
                p.join(
                  userHome.path,
                  '.gemini',
                  'antigravity-cli',
                  'antigravity-oauth-token',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(
                tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
              );
        final srcCompanion =
            File(
              p.join(userHome.path, '.gemini', 'jetski-standalone-oauth-token'),
            )..writeAsStringSync(
              tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
            );
        final now = DateTime.now().toUtc();
        final t1 = now.subtract(const Duration(minutes: 10));
        srcToken.setLastModifiedSync(t1);
        srcCompanion.setLastModifiedSync(t1);

        final dstToken = File(
          p.join(geminiDir, 'antigravity-cli', 'antigravity-oauth-token'),
        );
        final dstCompanion = File(
          p.join(geminiDir, 'jetski-standalone-oauth-token'),
        );

        // 1. Non-SSH desktop session does not touch isolated geminiDir.
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: {'HOME': userHome.path},
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );
        expect(dstToken.existsSync(), isFalse);

        // 2. First SSH sync seeds both primary and companion tokens (not a switch).
        final seeded = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(seeded.changed, isTrue);
        expect(seeded.switched, isFalse);
        expect(seeded.account, 'alice@example.com');
        expect(dstToken.existsSync(), isTrue);
        expect(dstCompanion.existsSync(), isTrue);
        expect(dstToken.readAsStringSync(), contains('alice@example.com'));

        // 3. Access-token refresh / periodic touch for the SAME account is a no-op.
        final t2 = t1.add(const Duration(minutes: 5));
        srcToken
          ..writeAsStringSync(
            tokenJson(
              email: 'alice@example.com',
              refresh: 'ref-alice',
              access: 'access-2',
            ),
          )
          ..setLastModifiedSync(t2);
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: env,
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );

        // 4. Remote account switch (new email/refresh_token + newer mtime) propagates.
        final t3 = DateTime.now().toUtc().add(const Duration(seconds: 10));
        srcToken
          ..writeAsStringSync(
            tokenJson(email: 'bob@example.com', refresh: 'ref-bob'),
          )
          ..setLastModifiedSync(t3);
        srcCompanion
          ..writeAsStringSync(
            tokenJson(email: 'bob@example.com', refresh: 'ref-bob'),
          )
          ..setLastModifiedSync(t3);
        final switched = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(switched.changed, isTrue);
        expect(switched.switched, isTrue);
        expect(switched.account, 'bob@example.com');
        expect(dstToken.readAsStringSync(), contains('bob@example.com'));
        expect(dstCompanion.readAsStringSync(), contains('bob@example.com'));

        // 5. Newer BaoCode sign-in is never clobbered by an older ~/.gemini file.
        final t4 = t3.add(const Duration(minutes: 5));
        dstToken
          ..writeAsStringSync(
            tokenJson(email: 'carol@example.com', refresh: 'ref-carol'),
          )
          ..setLastModifiedSync(t4);
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: env,
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );
        expect(dstToken.readAsStringSync(), contains('carol@example.com'));
      });

      test('maskEmail masks email local parts cleanly', () {
        expect(maskEmail('alice.smith@gmail.com'), 'al***th@gmail.com');
        expect(maskEmail('k96986555@gmail.com'), 'k9***55@gmail.com');
        expect(maskEmail('abcd@gmail.com'), 'a***d@gmail.com');
        expect(maskEmail('bob@gmail.com'), 'b***@gmail.com');
        expect(maskEmail('a@gmail.com'), 'a***@gmail.com');
        expect(maskEmail('plain-user'), 'plain-user');
      });

      test('respects explicit sign-out until a newer different account appears or sign-in clears it', () {
        final tmp = Directory.systemTemp.createTempSync('agy-token-signout-');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final userHome = Directory(p.join(tmp.path, 'user-home'))..createSync();
        final root = Directory(p.join(tmp.path, 'baocode-agy'))..createSync();
        final geminiDir = p.join(root.path, 'home');
        final env = {
          'HOME': userHome.path,
          'SSH_CONNECTION': '10.0.0.1 55555 10.0.0.2 22',
        };

        final srcToken =
            File(
                p.join(
                  userHome.path,
                  '.gemini',
                  'antigravity-cli',
                  'antigravity-oauth-token',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(
                tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
              );
        final dstToken = File(
          p.join(geminiDir, 'antigravity-cli', 'antigravity-oauth-token'),
        )..parent.createSync(recursive: true);
        dstToken.writeAsBytesSync(srcToken.readAsBytesSync());

        // Explicit sign-out writes marker and blocks re-importing alice.
        ServerAgyRuntime.markSignedOut(
          environment: env,
          root: root.path,
          geminiDir: geminiDir,
          isWindows: false,
        );
        dstToken.deleteSync();
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: env,
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );
        expect(dstToken.existsSync(), isFalse);

        // Token rotation and casing changes do not make this a new account.
        srcToken
          ..writeAsStringSync(
            tokenJson(email: 'ALICE@example.com', refresh: 'ref-alice-rotated'),
          )
          ..setLastModifiedSync(
            DateTime.now().toUtc().add(const Duration(seconds: 10)),
          );
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: env,
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );

        // Switching to a newer, different account clears the marker and syncs.
        srcToken
          ..writeAsStringSync(
            tokenJson(email: 'dave@example.com', refresh: 'ref-dave'),
          )
          ..setLastModifiedSync(
            DateTime.now().toUtc().add(const Duration(seconds: 20)),
          );
        final resynced = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(resynced.changed, isTrue);
        expect(resynced.account, 'dave@example.com');
        expect(dstToken.readAsStringSync(), contains('dave@example.com'));
        expect(
          File(p.join(root.path, ServerAgyRuntime.signedOutMarkerName))
              .existsSync(),
          isFalse,
        );
      });

      test('falls back to jetski-standalone-oauth-token when primary file is missing and respects sign-out', () {
        final tmp = Directory.systemTemp.createTempSync(
          'agy-token-companion-fallback-',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));

        final userHome = Directory(p.join(tmp.path, 'user-home'))..createSync();
        final root = Directory(p.join(tmp.path, 'baocode-agy'))..createSync();
        final geminiDir = p.join(root.path, 'home');
        final env = {
          'HOME': userHome.path,
          'SSH_CONNECTION': '10.0.0.1 55555 10.0.0.2 22',
        };

        final now = DateTime.now().toUtc();
        final t1 = now.subtract(const Duration(minutes: 10));
        final t2 = now.subtract(const Duration(minutes: 5));

        final userCompanion =
            File(
                p.join(
                  userHome.path,
                  '.gemini',
                  'jetski-standalone-oauth-token',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(
                tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
              )
              ..setLastModifiedSync(t1);
        final localCompanion =
            File(p.join(geminiDir, 'jetski-standalone-oauth-token'))
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(
                tokenJson(email: 'bob@example.com', refresh: 'ref-bob'),
              )
              ..setLastModifiedSync(t2);
        final dstToken = File(
          p.join(geminiDir, 'antigravity-cli', 'antigravity-oauth-token'),
        );

        // 1. Picks newer local companion token without clobbering it with older ~/.gemini companion.
        final seeded = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(seeded.changed, isTrue);
        expect(seeded.switched, isFalse);
        expect(seeded.account, 'bob@example.com');
        expect(dstToken.readAsStringSync(), contains('bob@example.com'));
        expect(localCompanion.readAsStringSync(), contains('bob@example.com'));

        // 2. Explicit sign-out with geminiDir blocks re-importing bob's companion token.
        ServerAgyRuntime.markSignedOut(
          environment: env,
          root: root.path,
          geminiDir: geminiDir,
          isWindows: false,
        );
        dstToken.deleteSync();
        expect(
          ServerAgyRuntime.syncUserFileTokens(
            environment: env,
            geminiDir: geminiDir,
            root: root.path,
            isWindows: false,
          ).changed,
          isFalse,
        );
        expect(dstToken.existsSync(), isFalse);

        // 3. A newer ~/.gemini companion for a different account clears the marker and syncs both files.
        userCompanion
          ..writeAsStringSync(
            tokenJson(email: 'carol@example.com', refresh: 'ref-carol'),
          )
          ..setLastModifiedSync(
            DateTime.now().toUtc().add(const Duration(seconds: 15)),
          );
        final resynced = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(resynced.changed, isTrue);
        expect(resynced.account, 'carol@example.com');
        expect(dstToken.readAsStringSync(), contains('carol@example.com'));
        expect(
          localCompanion.readAsStringSync(),
          contains('carol@example.com'),
        );
        if (!Platform.isWindows) {
          expect(dstToken.statSync().mode & 0x1ff, 0x180); // 0600
          expect(localCompanion.statSync().mode & 0x1ff, 0x180);
        }

        // Primary selection must not clobber a newer isolated companion.
        localCompanion
          ..writeAsStringSync(
            tokenJson(email: 'bob@example.com', refresh: 'ref-bob-new'),
          )
          ..setLastModifiedSync(
            DateTime.now().toUtc().add(const Duration(seconds: 25)),
          );
        File(
            p.join(
              userHome.path,
              '.gemini',
              'antigravity-cli',
              'antigravity-oauth-token',
            ),
          )
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            tokenJson(email: 'dave@example.com', refresh: 'ref-dave'),
          )
          ..setLastModifiedSync(
            DateTime.now().toUtc().add(const Duration(seconds: 30)),
          );
        final primarySwitch = ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root.path,
          isWindows: false,
        );
        expect(primarySwitch.changed, isTrue);
        expect(primarySwitch.switched, isTrue);
        expect(primarySwitch.account, 'dave@example.com');
        expect(dstToken.readAsStringSync(), contains('dave@example.com'));
        expect(localCompanion.readAsStringSync(), contains('ref-bob-new'));
      });

      test('unknown sign-out account requires explicit sign-in', () {
        final tmp = Directory.systemTemp.createTempSync('agy-unknown-account-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final env = {'HOME': tmp.path, 'SSH_TTY': '/dev/pts/0'};
        final root = p.join(tmp.path, 'baocode-agy');
        final geminiDir = p.join(root, 'home');
        final companion = File(
          p.join(tmp.path, '.gemini', 'jetski-standalone-oauth-token'),
        );
        ServerAgyRuntime.markSignedOut(
          environment: env,
          root: root,
          geminiDir: geminiDir,
          isWindows: false,
        );
        companion.parent.createSync(recursive: true);
        companion
          ..writeAsStringSync(
            tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
          )
          ..setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
        AgyCredentialSyncResult sync() => ServerAgyRuntime.syncUserFileTokens(
          environment: env,
          geminiDir: geminiDir,
          root: root,
          isWindows: false,
        );
        expect(sync().changed, isFalse);
        ServerAgyRuntime.clearSignedOut(root);
        expect(sync().changed, isTrue);
      });

      test('reports a primary account switch even if the companion cannot be written', () {
        final tmp = Directory.systemTemp.createTempSync('agy-companion-fail-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final root = p.join(tmp.path, 'baocode-agy');
        final geminiDir = p.join(root, 'home');
        final target = File(
          p.join(geminiDir, 'antigravity-cli', 'antigravity-oauth-token'),
        )..parent.createSync(recursive: true);
        target
          ..writeAsStringSync(
            tokenJson(email: 'alice@example.com', refresh: 'alice'),
          )
          ..setLastModifiedSync(
            DateTime.now().subtract(const Duration(minutes: 1)),
          );
        final source = File(
          p.join(tmp.path, '.gemini', 'jetski-standalone-oauth-token'),
        )..parent.createSync(recursive: true);
        source.writeAsStringSync(
          tokenJson(email: 'bob@example.com', refresh: 'bob'),
        );

        final result = ServerAgyRuntime.syncUserFileTokens(
          environment: {'HOME': tmp.path, 'SSH_TTY': '/dev/pts/0'},
          geminiDir: geminiDir,
          root: root,
          isWindows: false,
          restrictFile: (path) =>
              p.dirname(path) == target.parent.path &&
              Process.runSync('chmod', ['600', path]).exitCode == 0,
        );
        expect(result.changed, isTrue);
        expect(result.switched, isTrue);
        expect(result.account, 'bob@example.com');
        expect(target.readAsStringSync(), source.readAsStringSync());
        expect(
          Directory(geminiDir).listSync().map((file) => p.basename(file.path)),
          unorderedEquals(['antigravity-cli']),
        );
      }, skip: Platform.isWindows);

      test('permission failure leaves no credential or temporary file', () {
        final tmp = Directory.systemTemp.createTempSync('agy-private-file-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final root = p.join(tmp.path, 'baocode-agy');
        final geminiDir = p.join(root, 'home');
        final companion = File(
          p.join(tmp.path, '.gemini', 'jetski-standalone-oauth-token'),
        )..parent.createSync(recursive: true);
        companion.writeAsStringSync(
          tokenJson(email: 'alice@example.com', refresh: 'ref-alice'),
        );
        final target = File(
          p.join(geminiDir, 'antigravity-cli', 'antigravity-oauth-token'),
        );
        var attempted = false;
        final result = ServerAgyRuntime.syncUserFileTokens(
          environment: {'HOME': tmp.path, 'SSH_TTY': '/dev/pts/0'},
          geminiDir: geminiDir,
          root: root,
          isWindows: false,
          restrictFile: (_) {
            attempted = true;
            return false;
          },
        );
        expect(attempted, isTrue);
        expect(result.changed, isFalse);
        expect(target.existsSync(), isFalse);
        expect(target.parent.listSync(), isEmpty);
      }, skip: Platform.isWindows);
    });
  });
}
