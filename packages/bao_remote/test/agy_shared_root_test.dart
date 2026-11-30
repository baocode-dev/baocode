import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:bao_remote/local.dart' show AppPaths;
import 'package:bao_remote/server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void _writeFakeInstall(
  String agyRoot, {
  required String version,
  String binaryContent = '#!/bin/sh\necho "agy"\n',
  String? authToken,
  String? topLevelMarker,
}) {
  final managed = ManagedAgy(agyRoot);
  final exe = File(managed.executableOf(version))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(binaryContent);
  if (!Platform.isWindows) {
    Process.runSync('chmod', ['755', exe.path]);
  }
  File(p.join(managed.binDir, 'current'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(version);
  if (authToken != null) {
    File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'token': authToken}));
  }
  if (topLevelMarker != null) {
    File(p.join(agyRoot, 'current'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(topLevelMarker);
  }
}

(RpcPeer, RpcPeer) _inMemoryPeers() {
  final aToB = StreamController<String>();
  final bToA = StreamController<String>();
  final client = RpcPeer(bToA.stream, aToB.add);
  final server = RpcPeer(aToB.stream, bToA.add);
  return (client, server);
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('agy-shared-root-test-');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('resolveGuiDataDir', () {
    test('falls back to AppPaths.dataDir when no override is configured', () {
      final home = p.join(tempDir.path, 'home');
      final env = {
        'HOME': home,
        'USERPROFILE': home,
        'APPDATA': p.join(home, 'AppData', 'Roaming'),
      };
      expect(resolveGuiDataDir(env), equals(AppPaths.dataDir(env)));
    });

    test('respects BAOCODE_DATA_DIR over config-dir.json and default', () {
      final home = p.join(tempDir.path, 'home');
      final pointerTarget = p.join(tempDir.path, 'from-pointer');
      final envTarget = p.join(tempDir.path, 'from-env');

      File(p.join(home, '.baocode', 'config-dir.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({'dataDir': pointerTarget}));

      final env = {
        'HOME': home,
        'USERPROFILE': home,
        'BAOCODE_DATA_DIR': envTarget,
      };
      expect(resolveGuiDataDir(env), equals(p.normalize(envTarget)));
    });

    test('expands leading ~ in BAOCODE_DATA_DIR and config-dir.json', () {
      final home = p.join(tempDir.path, 'home');
      final envWithTilde = {
        'HOME': home,
        'USERPROFILE': home,
        'BAOCODE_DATA_DIR': '~/custom-data',
      };
      expect(
        resolveGuiDataDir(envWithTilde),
        equals(p.normalize(p.join(home, 'custom-data'))),
      );

      File(p.join(home, '.baocode', 'config-dir.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({'dataDir': '~/pointer-data'}));

      final envWithPointer = {'HOME': home, 'USERPROFILE': home};
      expect(
        resolveGuiDataDir(envWithPointer),
        equals(p.normalize(p.join(home, 'pointer-data'))),
      );
    });

    test(
      'ignores malformed or relative config-dir.json and falls back to default',
      () {
        final home = p.join(tempDir.path, 'home');
        final pointerFile = File(p.join(home, '.baocode', 'config-dir.json'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('{not-valid-json');

        final env = {
          'HOME': home,
          'USERPROFILE': home,
          'APPDATA': p.join(home, 'AppData', 'Roaming'),
        };
        expect(resolveGuiDataDir(env), equals(AppPaths.dataDir(env)));

        pointerFile.writeAsStringSync(jsonEncode({'dataDir': 'relative/path'}));
        expect(resolveGuiDataDir(env), equals(AppPaths.dataDir(env)));
      },
    );
  });

  group('resolveSharedAgyRoot', () {
    test('uses GUI dataDir/antigravity when serverDataDir is the default', () {
      final home = p.join(tempDir.path, 'home');
      final defaultServerData = p.join(home, '.baocode-server', 'data');
      final env = {
        'HOME': home,
        'USERPROFILE': home,
        'APPDATA': p.join(home, 'AppData', 'Roaming'),
      };

      final resolved = resolveSharedAgyRoot(
        serverDataDir: defaultServerData,
        defaultServerDataDir: defaultServerData,
        environment: env,
      );
      expect(resolved, equals(p.join(AppPaths.dataDir(env), 'antigravity')));
    });

    test(
      'respects BAOCODE_DATA_DIR and config-dir.json for default serverDataDir',
      () {
        final home = p.join(tempDir.path, 'home');
        final defaultServerData = p.join(home, '.baocode-server', 'data');
        final customGuiDir = p.join(tempDir.path, 'gui-data');

        File(p.join(home, '.baocode', 'config-dir.json'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(jsonEncode({'dataDir': customGuiDir}));

        final env = {'HOME': home, 'USERPROFILE': home};
        expect(
          resolveSharedAgyRoot(
            serverDataDir: defaultServerData,
            defaultServerDataDir: defaultServerData,
            environment: env,
          ),
          equals(p.join(customGuiDir, 'antigravity')),
        );

        final envOverrideDir = p.join(tempDir.path, 'env-gui-data');
        expect(
          resolveSharedAgyRoot(
            serverDataDir: defaultServerData,
            defaultServerDataDir: defaultServerData,
            environment: {...env, 'BAOCODE_DATA_DIR': envOverrideDir},
          ),
          equals(p.join(envOverrideDir, 'antigravity')),
        );
      },
    );

    test(
      'keeps custom --data isolated from GUI storage and skips adoption',
      () {
        final home = p.join(tempDir.path, 'home');
        final defaultServerData = p.join(home, '.baocode-server', 'data');
        final customServerData = p.join(tempDir.path, 'isolated-test-data');
        final guiData = p.join(tempDir.path, 'gui-data');
        _writeFakeInstall(
          p.join(customServerData, 'antigravity'),
          version: '1.6.0',
          authToken: 'isolated-token',
        );

        final resolved = resolveSharedAgyRoot(
          serverDataDir: customServerData,
          defaultServerDataDir: defaultServerData,
          environment: {'HOME': home, 'USERPROFILE': home},
          guiDataDir: guiData,
        );

        expect(resolved, equals(p.join(customServerData, 'antigravity')));
        expect(Directory(p.join(guiData, 'antigravity')).existsSync(), isFalse);
        expect(ManagedAgy(resolved).versionSync(), equals('1.6.0'));
      },
    );

    test('adopts legacy default server antigravity into shared GUI root', () {
      final home = p.join(tempDir.path, 'home');
      final defaultServerData = p.join(home, '.baocode-server', 'data');
      final guiData = p.join(tempDir.path, 'gui-data');
      _writeFakeInstall(
        p.join(defaultServerData, 'antigravity'),
        version: '1.7.0',
        authToken: 'ssh-login-token',
      );

      final resolved = resolveSharedAgyRoot(
        serverDataDir: p.join(home, '.baocode-server', '.', 'data'),
        defaultServerDataDir: defaultServerData,
        environment: {'HOME': home, 'USERPROFILE': home},
        guiDataDir: guiData,
      );

      expect(resolved, equals(p.join(guiData, 'antigravity')));
      final managed = ManagedAgy(resolved);
      expect(managed.versionSync(), equals('1.7.0'));
      final oauth = File(p.join(managed.home, 'antigravity-cli', 'oauth.json'));
      expect(oauth.existsSync(), isTrue);
      expect(
        (jsonDecode(oauth.readAsStringSync()) as Map)['token'],
        equals('ssh-login-token'),
      );
    });
  });

  group('adoptLegacyAgyRoot', () {
    test(
      'migrates bin, home, and top-level marker files when target is empty',
      () {
        final legacy = p.join(tempDir.path, 'legacy');
        final target = p.join(tempDir.path, 'target');
        _writeFakeInstall(
          legacy,
          version: '1.8.0',
          authToken: 'legacy-token',
          topLevelMarker: '1.8.0',
        );

        adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

        final managed = ManagedAgy(target);
        expect(managed.versionSync(), equals('1.8.0'));
        expect(
          File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
              .readAsStringSync(),
          contains('legacy-token'),
        );
        expect(
          File(p.join(target, 'current')).readAsStringSync(),
          equals('1.8.0'),
        );
      },
    );

    test(
      'never overwrites existing target binary, login, or top-level marker',
      () {
        final legacy = p.join(tempDir.path, 'legacy');
        final target = p.join(tempDir.path, 'target');
        _writeFakeInstall(
          legacy,
          version: '1.5.0',
          authToken: 'old-ssh-token',
          topLevelMarker: '1.5.0',
        );
        _writeFakeInstall(
          target,
          version: '1.9.0',
          authToken: 'existing-gui-token',
          topLevelMarker: '1.9.0',
        );

        adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

        final managed = ManagedAgy(target);
        expect(managed.versionSync(), equals('1.9.0'));
        expect(
          File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
              .readAsStringSync(),
          contains('existing-gui-token'),
        );
        expect(
          File(p.join(target, 'current')).readAsStringSync(),
          equals('1.9.0'),
        );
      },
    );

    test('handles partial state: target has bin only -> adopts home only', () {
      final legacy = p.join(tempDir.path, 'legacy');
      final target = p.join(tempDir.path, 'target');
      _writeFakeInstall(legacy, version: '1.5.0', authToken: 'ssh-token');
      _writeFakeInstall(target, version: '1.9.0');

      adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

      final managed = ManagedAgy(target);
      expect(managed.versionSync(), equals('1.9.0'));
      expect(
        File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
            .readAsStringSync(),
        contains('ssh-token'),
      );
    });

    test('handles partial state: target has home only -> adopts bin only', () {
      final legacy = p.join(tempDir.path, 'legacy');
      final target = p.join(tempDir.path, 'target');
      _writeFakeInstall(legacy, version: '1.6.5', authToken: 'ssh-token');
      File(p.join(target, 'home', 'antigravity-cli', 'oauth.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({'token': 'gui-token'}));

      adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

      final managed = ManagedAgy(target);
      expect(managed.versionSync(), equals('1.6.5'));
      expect(
        File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
            .readAsStringSync(),
        contains('gui-token'),
      );
    });

    test('adopts into target that only has empty directory skeletons', () {
      final legacy = p.join(tempDir.path, 'legacy');
      final target = p.join(tempDir.path, 'target');
      _writeFakeInstall(legacy, version: '1.7.2', authToken: 'ssh-token');
      Directory(p.join(target, 'home', 'antigravity-cli'))
          .createSync(recursive: true);
      Directory(p.join(target, 'bin')).createSync(recursive: true);

      adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

      final managed = ManagedAgy(target);
      expect(managed.versionSync(), equals('1.7.2'));
      expect(
        File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
            .readAsStringSync(),
        contains('ssh-token'),
      );
    });

    test('copy fallback preserves POSIX executable bits when rename fails', () {
      final legacy = p.join(tempDir.path, 'legacy-ro');
      final target = p.join(tempDir.path, 'target-copy');
      _writeFakeInstall(legacy, version: '1.8.1', authToken: 'ro-token');
      // Make legacy directory read-only so Directory.renameSync fails with
      // EACCES and forces the non-overwriting recursive copy fallback.
      Process.runSync('chmod', ['555', legacy]);
      addTearDown(() => Process.runSync('chmod', ['755', legacy]));

      adoptLegacyAgyRoot(legacyRoot: legacy, targetRoot: target);

      final managed = ManagedAgy(target);
      expect(managed.versionSync(), equals('1.8.1'));
      final copiedExe = File(managed.executableOf('1.8.1'));
      expect(copiedExe.existsSync(), isTrue);
      expect(copiedExe.statSync().mode & 0x49, isNonZero);
      expect(
        File(p.join(managed.home, 'antigravity-cli', 'oauth.json'))
            .readAsStringSync(),
        contains('ro-token'),
      );
    }, skip: Platform.isWindows ? 'POSIX chmod test' : null);
  });

  group('RemoteServer agyRoot wiring', () {
    test(
      'uses custom agyRoot when provided instead of dataDir/antigravity',
      () async {
        final prevOverride = ManagedAgy.systemCandidatesOverride;
        ManagedAgy.systemCandidatesOverride = (_) => const [];
        addTearDown(() => ManagedAgy.systemCandidatesOverride = prevOverride);

        final serverData = p.join(tempDir.path, 'server-data');
        final sharedAgy = p.join(tempDir.path, 'shared-gui', 'antigravity');
        _writeFakeInstall(sharedAgy, version: '2.0.1');

        final (client, serverPeer) = _inMemoryPeers();
        final server = RemoteServer(
          serverPeer,
          dataDir: serverData,
          agyRoot: sharedAgy,
        );
        addTearDown(server.shutdown);

        expect(server.agyRoot, equals(sharedAgy));
        final version = await client.request(RemoteProtocol.agyVersion);
        expect(version, equals('2.0.1'));
      },
    );

    test('defaults agyRoot to dataDir/antigravity when omitted', () async {
      final prevOverride = ManagedAgy.systemCandidatesOverride;
      ManagedAgy.systemCandidatesOverride = (_) => const [];
      addTearDown(() => ManagedAgy.systemCandidatesOverride = prevOverride);

      final serverData = p.join(tempDir.path, 'server-data-default');
      _writeFakeInstall(p.join(serverData, 'antigravity'), version: '2.0.2');

      final (client, serverPeer) = _inMemoryPeers();
      final server = RemoteServer(serverPeer, dataDir: serverData);
      addTearDown(server.shutdown);

      expect(server.agyRoot, equals(p.join(serverData, 'antigravity')));
      final version = await client.request(RemoteProtocol.agyVersion);
      expect(version, equals('2.0.2'));
    });
  });
}
