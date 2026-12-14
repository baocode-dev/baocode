import 'dart:async';
import 'dart:io';

import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/antigravity/agy_runtime_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('baocode-agy-cache-');
    final versionDir = Directory(p.join(tempDir.path, 'bin', '1.5.20'))
      ..createSync(recursive: true);
    File(p.join(tempDir.path, 'bin', 'current')).writeAsStringSync('1.5.20');
    final exeName = Platform.isWindows ? 'antigravity.exe' : 'antigravity';
    File(p.join(versionDir.path, exeName)).writeAsStringSync('');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'persists account and models to disk and reuses cache across restarts',
    () async {
      var calls = 0;
      const firstModels = [
        AgyModel('gemini-4-neon', 'Gemini 4 Neon', efforts: ['low', 'high']),
      ];
      const refreshedModels = [
        AgyModel('gemini-4-neon', 'Gemini 4 Neon', efforts: ['low', 'high']),
        AgyModel('claude-sonnet-5-5', 'Claude Sonnet 5.5'),
      ];

      final runtime1 = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runModels:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              calls++;
              return (models: firstModels, account: 'alice@gmail.com');
            },
      );

      expect(runtime1.cachedModels, isNull);
      expect(runtime1.signedInAccount, isNull);

      final listed = await runtime1.models();
      expect(listed, firstModels);
      expect(calls, 1);
      expect(runtime1.signedInAccount, 'alice@gmail.com');
      expect(runtime1.cachedModels, firstModels);

      // Second call in the same process uses memory cache.
      expect(await runtime1.models(), firstModels);
      expect(calls, 1);

      // Fresh LocalAgyRuntime (simulating app restart) reads disk cache without
      // invoking the CLI.
      final runtime2 = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runModels:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              calls++;
              return (models: refreshedModels, account: 'bob@gmail.com');
            },
      );

      expect(runtime2.signedInAccount, 'alice@gmail.com');
      expect(runtime2.cachedModels, firstModels);
      expect(await runtime2.models(), firstModels);
      expect(calls, 1);

      // Explicit refresh re-runs the CLI and updates disk cache.
      expect(await runtime2.models(refresh: true), refreshedModels);
      expect(calls, 2);
      expect(runtime2.signedInAccount, 'bob@gmail.com');
      expect(runtime2.cachedModels, refreshedModels);

      final runtime3 = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runModels:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              fail('should read refreshed disk cache');
            },
      );
      expect(runtime3.signedInAccount, 'bob@gmail.com');
      expect(runtime3.cachedModels, refreshedModels);
    },
  );

  test('clears memory and disk cache when refresh reports sign-out', () async {
    await AgyAccountCache(tempDir.path).write(
      const AgyModelsCache(
        models: [AgyModel('gemini-4-neon', 'Gemini 4 Neon')],
        account: 'alice@gmail.com',
      ),
    );
    final runtime = LocalAgyRuntime(
      root: tempDir.path,
      environment: () async => const {},
      runModels:
          ({
            required executable,
            required environment,
            timeout = const Duration(seconds: 60),
          }) async {
            throw const AgyUnavailable('Sign in to Antigravity', signIn: true);
          },
    );

    expect(runtime.signedInAccount, 'alice@gmail.com');
    await expectLater(
      runtime.models(refresh: true),
      throwsA(isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue)),
    );
    expect(runtime.signedInAccount, isNull);
    expect(runtime.cachedModels, isNull);
    expect(AgyAccountCache(tempDir.path).file.existsSync(), isFalse);
  });

  test(
    'deduplicates concurrent models() calls and ignores malformed cache',
    () async {
      AgyAccountCache(tempDir.path).file.writeAsStringSync('{not valid json');
      final gate = Completer<void>();
      var calls = 0;
      final runtime = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runModels:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              calls++;
              await gate.future;
              return (
                models: const [AgyModel('gemini-4-neon', 'Gemini 4 Neon')],
                account: 'alice@gmail.com',
              );
            },
      );

      expect(runtime.cachedModels, isNull);
      final f1 = runtime.models();
      final f2 = runtime.models();
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(calls, 1);
      expect(results[0], hasLength(1));
      expect(results[1], hasLength(1));
    },
  );
}
