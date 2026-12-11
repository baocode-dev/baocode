import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bao_bun_runtime_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('resolves explicit BAOCODE_BUN override first', () async {
    final fakeBun = File(p.join(tempDir.path, 'custom-bun'))
      ..writeAsStringSync('#!/bin/sh\necho 1.3.14\n');
    final runtime = BunRuntime(
      environment: {BunRuntime.envVarName: fakeBun.path, 'PATH': ''},
      searchStandardDirs: false,
      allowDownload: false,
    );

    final resolution = await runtime.resolve();
    expect(resolution.source, BunResolutionSource.envOverride);
    expect(resolution.executablePath, p.normalize(fakeBun.absolute.path));
    expect(runtime.hasResolved, isTrue);
  });

  test('throws when BAOCODE_BUN points to a non-existent file', () async {
    final runtime = BunRuntime(
      environment: {
        BunRuntime.envVarName: p.join(tempDir.path, 'missing-bun'),
      },
      searchStandardDirs: false,
      allowDownload: false,
    );

    await expectLater(
      runtime.resolve(),
      throwsA(isA<BunRuntimeException>()),
    );
  });

  test('discovers bun on PATH', () async {
    final binDir = Directory(p.join(tempDir.path, 'bin'))..createSync();
    final exeName = Platform.isWindows ? 'bun.exe' : 'bun';
    final fakeBun = File(p.join(binDir.path, exeName))
      ..writeAsStringSync('#!/bin/sh\necho 1.3.14\n');

    final runtime = BunRuntime(
      environment: {'PATH': binDir.path},
      searchStandardDirs: false,
      allowDownload: false,
    );

    final resolution = await runtime.resolve();
    expect(resolution.source, BunResolutionSource.systemPath);
    expect(resolution.executablePath, p.normalize(fakeBun.absolute.path));
  });

  test(
    'lazily downloads single-file bun with SHA-256 check and hits cache next time',
    () async {
      final payload = utf8.encode('#!/bin/sh\necho "mock-bun-1.3.14"\n');
      final expectedHash = sha256.convert(payload).toString();
      var hits = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        hits++;
        request.response
          ..statusCode = HttpStatus.ok
          ..add(payload);
        await request.response.close();
      });

      final cacheDir = p.join(tempDir.path, 'cache');
      final url = Uri.parse('http://127.0.0.1:${server.port}/bun-bin');
      final runtime = BunRuntime(
        cacheDir: cacheDir,
        version: '1.3.14',
        environment: const {'PATH': ''},
        searchStandardDirs: false,
        downloadSpecResolver: (_, _) => BunDownloadSpec(
          url: url,
          sha256Hex: expectedHash,
        ),
      );

      final downloaded = await runtime.resolve();
      expect(downloaded.source, BunResolutionSource.downloaded);
      expect(File(downloaded.executablePath).existsSync(), isTrue);
      expect(await BunRuntime.sha256File(File(downloaded.executablePath)), expectedHash);
      expect(hits, 1);

      // Reset memoized resolution and verify cache hit without hitting HTTP.
      runtime.reset();
      final cached = await runtime.resolve();
      expect(cached.source, BunResolutionSource.cached);
      expect(cached.executablePath, downloaded.executablePath);
      expect(hits, 1);
    },
  );

  test('rejects download on SHA-256 mismatch and leaves no cached binary', () async {
    final payload = utf8.encode('corrupted-binary');
    final wrongHash = '0' * 64;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..add(payload);
      await request.response.close();
    });

    final cacheDir = p.join(tempDir.path, 'cache');
    final url = Uri.parse('http://127.0.0.1:${server.port}/bun-bad');
    final runtime = BunRuntime(
      cacheDir: cacheDir,
      version: '1.3.14',
      environment: const {'PATH': ''},
      searchStandardDirs: false,
      downloadSpecResolver: (_, _) => BunDownloadSpec(
        url: url,
        sha256Hex: wrongHash,
      ),
    );

    await expectLater(
      runtime.resolve(),
      throwsA(isA<BunIntegrityException>()),
    );
    expect(File(runtime.cachedBinaryPath()).existsSync(), isFalse);
  });
}
