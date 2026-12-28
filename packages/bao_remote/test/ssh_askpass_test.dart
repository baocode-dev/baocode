import 'dart:io';

import 'package:bao_remote/src/client/ssh_askpass.dart';
import 'package:bao_remote/src/client/ssh_launcher.dart' show SshTarget;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory sandbox;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('baocode-askpass-test-');
  });

  tearDown(() {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<Directory> createInSandbox() => sandbox.createTemp('root-');

  group('SshAskpass self-healing', () {
    for (final windows in [false, true]) {
      final label = windows ? 'Windows' : 'POSIX';
      final expectedScripts = windows
          ? ['askpass.cmd', 'askpass.ps1']
          : ['askpass.sh'];

      test(
        '$label: recreates root and scripts when entire root dir is deleted between runs',
        () async {
          final askpass = SshAskpass(
            windows: windows,
            createRoot: createInSandbox,
          );
          final target = SshTarget.parse('dev');

          final run1 = await askpass.start(target, (_) async => null);
          final script1 = File(run1.environment['SSH_ASKPASS']!);
          final root1 = script1.parent;
          expect(root1.existsSync(), isTrue);
          for (final name in expectedScripts) {
            expect(File(p.join(root1.path, name)).existsSync(), isTrue);
          }
          await run1.close();

          // Simulate overnight %TEMP% / Storage Sense cleanup wiping root.
          root1.deleteSync(recursive: true);
          expect(root1.existsSync(), isFalse);

          final run2 = await askpass.start(target, (_) async => null);
          addTearDown(run2.close);
          final script2 = File(run2.environment['SSH_ASKPASS']!);
          final root2 = script2.parent;
          expect(root2.path, isNot(root1.path));
          expect(root2.existsSync(), isTrue);
          expect(
            Directory(run2.environment['BAOCODE_ASKPASS_DIR']!).existsSync(),
            isTrue,
          );
          for (final name in expectedScripts) {
            expect(File(p.join(root2.path, name)).existsSync(), isTrue);
          }
        },
      );

      test(
        '$label: recreates root when a helper script file is deleted between runs',
        () async {
          final askpass = SshAskpass(
            windows: windows,
            createRoot: createInSandbox,
          );
          final target = SshTarget.parse('dev');

          final run1 = await askpass.start(target, (_) async => null);
          final root1 = File(run1.environment['SSH_ASKPASS']!).parent;
          await run1.close();

          // Delete only the last helper script (askpass.ps1 on Windows,
          // askpass.sh on POSIX), leaving root directory intact.
          File(p.join(root1.path, expectedScripts.last)).deleteSync();

          final run2 = await askpass.start(target, (_) async => null);
          addTearDown(run2.close);
          final root2 = File(run2.environment['SSH_ASKPASS']!).parent;
          expect(root2.path, isNot(root1.path));
          for (final name in expectedScripts) {
            expect(File(p.join(root2.path, name)).existsSync(), isTrue);
          }
        },
      );
    }

    test('clears failed _root future so subsequent start() succeeds', () async {
      var calls = 0;
      final askpass = SshAskpass(
        windows: true,
        createRoot: () async {
          calls++;
          if (calls == 1) {
            throw const FileSystemException('transient temp failure');
          }
          return createInSandbox();
        },
      );
      final target = SshTarget.parse('dev');

      await expectLater(
        askpass.start(target, (_) async => null),
        throwsA(isA<FileSystemException>()),
      );
      expect(calls, 1);

      final run = await askpass.start(target, (_) async => null);
      addTearDown(run.close);
      expect(calls, 2);
      expect(File(run.environment['SSH_ASKPASS']!).existsSync(), isTrue);
    });

    test('concurrent start() calls after root deletion self-heal and share recreated root', () async {
      var creations = 0;
      final askpass = SshAskpass(
        windows: true,
        createRoot: () {
          creations++;
          return createInSandbox();
        },
      );
      final target = SshTarget.parse('dev');

      final run1 = await askpass.start(target, (_) async => null);
      final root1 = File(run1.environment['SSH_ASKPASS']!).parent;
      await run1.close();
      expect(creations, 1);

      root1.deleteSync(recursive: true);

      final results = await Future.wait([
        askpass.start(target, (_) async => null),
        askpass.start(target, (_) async => null),
      ]);
      for (final run in results) {
        addTearDown(run.close);
      }
      expect(creations, 2);
      final rootA = File(results[0].environment['SSH_ASKPASS']!).parent.path;
      final rootB = File(results[1].environment['SSH_ASKPASS']!).parent.path;
      expect(rootA, rootB);
      expect(rootA, isNot(root1.path));
      expect(File(p.join(rootA, 'askpass.cmd')).existsSync(), isTrue);
      expect(File(p.join(rootA, 'askpass.ps1')).existsSync(), isTrue);
      expect(
        Directory(results[0].environment['BAOCODE_ASKPASS_DIR']!).existsSync(),
        isTrue,
      );
      expect(
        Directory(results[1].environment['BAOCODE_ASKPASS_DIR']!).existsSync(),
        isTrue,
      );
    });
  });
}
