@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show Shell;
import 'package:bao_remote/client.dart';
import 'package:bao_remote/server.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _Harness {
  _Harness({
    required this.client,
    required this.serverPeer,
    required this.tools,
    required this.bashExe,
    required this.dataDir,
  });

  final RemoteClient client;
  final RpcPeer serverPeer;
  final ServerTools tools;
  final ServerBashExe bashExe;
  final Directory dataDir;

  Future<void> close() async {
    await tools.dispose();
    serverPeer.close();
    client.peer.close();
    if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
  }
}

_Harness _start({
  required bool windows,
  String? arch,
  Map<String, String> env = const {},
  bool Function(String path)? exists,
  int maxCompressedBytes = ServerBashExe.defaultMaxCompressedBytes,
  int maxUnpackedBytes = ServerBashExe.defaultMaxUnpackedBytes,
  Duration timeout = const Duration(seconds: 5),
  Duration uploadTtl = ServerBashExe.defaultUploadTtl,
  bool allowInsecureHttp = false,
}) {
  final dataDir = Directory.systemTemp.createTempSync('bao-bash-exe-test-');
  final toServer = StreamController<String>();
  final toClient = StreamController<String>();
  final serverPeer = RpcPeer(toServer.stream, toClient.add);
  final bashExe = ServerBashExe(
    dataDir: dataDir.path,
    arch: arch,
    windows: windows,
    exists: exists,
    timeout: timeout,
    uploadTtl: uploadTtl,
    maxCompressedBytes: maxCompressedBytes,
    maxUnpackedBytes: maxUnpackedBytes,
    allowInsecureHttp: allowInsecureHttp,
  );
  final tools = ServerTools(
    serverPeer,
    dataDir: dataDir.path,
    bashExe: bashExe,
    environment: () async => env,
    windows: windows,
  );
  final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
  return _Harness(
    client: client,
    serverPeer: serverPeer,
    tools: tools,
    bashExe: bashExe,
    dataDir: dataDir,
  );
}

void main() {
  group('BaoBashRelease', () {
    Map<String, Object?> manifest(String version, {String? sha256, String? url}) => {
      'version': version,
      'commit': 'deadbeef',
      'files': {
        'x64': {
          'url': url ?? 'https://dl.baocode.dev/tools/bash-exe/$version/x64.exe.gz',
          'size': 12345,
          'sha256': sha256 ?? 'AB' * 32,
          'unpacked': 54321,
        },
        'arm64': {
          'url': 'https://dl.baocode.dev/tools/bash-exe/$version/arm64.exe.gz',
          'size': 11111,
          'sha256': 'cd' * 32,
        },
      },
    };

    test('parses valid manifest entries and normalizes sha256', () {
      final x64 = BaoBashRelease.parse(manifest('0.3.1'), 'x64')!;
      expect(x64.version, '0.3.1');
      expect(x64.size, 12345);
      expect(x64.sha256, 'ab' * 32);
      expect(x64.unpacked, 54321);

      final arm64 = BaoBashRelease.parse(manifest('0.3.1'), 'arm64')!;
      expect(arm64.sha256, 'cd' * 32);
      expect(arm64.unpacked, isNull);
      expect(BaoBashRelease.parse(manifest('0.3.1'), 'riscv64'), isNull);
    });

    test('rejects unsafe versions, malformed urls, and bad shapes', () {
      for (final bad in const ['', '.', '..', '../x', 'a/b', r'a\b', '-0.1', '1.0+meta']) {
        expect(BaoBashRelease.parse(manifest(bad), 'x64'), isNull, reason: bad);
        expect(ServerBashExe.isSafeInstallVersion(bad), isFalse, reason: bad);
      }
      expect(BaoBashRelease.parse(manifest('0.1.0', url: 'not-a-url'), 'x64'), isNull);
      expect(BaoBashRelease.parse('invalid', 'x64'), isNull);
      expect(BaoBashRelease.parse(const {'version': '0.1.0'}, 'x64'), isNull);
    });
  });

  group('verifyAndUnpackBashGz', () {
    final payload = Uint8List.fromList(utf8.encode('MZ-fake-bash-exe-payload' * 100));
    final gz = Uint8List.fromList(gzip.encode(payload));
    final sha = '${crypto.sha256.convert(gz)}';

    test('accepts valid archive and unpacks exact bytes', () {
      final unpacked = verifyAndUnpackBashGz(
        gz,
        expectedSha256: sha.toUpperCase(),
        expectedSize: gz.length,
        expectedUnpacked: payload.length,
      );
      expect(unpacked, payload);
    });

    test('rejects checksum, size, unpacked mismatch, corrupt gzip, and bomb', () {
      expect(
        () => verifyAndUnpackBashGz(gz, expectedSha256: '00' * 32),
        throwsStateError,
      );
      expect(
        () => verifyAndUnpackBashGz(gz, expectedSha256: sha, expectedSize: gz.length + 1),
        throwsStateError,
      );
      expect(
        () => verifyAndUnpackBashGz(
          gz,
          expectedSha256: sha,
          expectedUnpacked: payload.length + 1,
        ),
        throwsStateError,
      );
      final corrupt = Uint8List.fromList(const [1, 2, 3, 4, 5]);
      final corruptSha = '${crypto.sha256.convert(corrupt)}';
      expect(
        () => verifyAndUnpackBashGz(corrupt, expectedSha256: corruptSha),
        throwsStateError,
      );
      expect(
        () => verifyAndUnpackBashGz(
          gz,
          expectedSha256: sha,
          maxUnpackedBytes: 128,
        ),
        throwsStateError,
      );
    });
  });

  group('ServerBashExe lookup and fallback', () {
    test('POSIX immediately returns system shell without download', () async {
      final h = _start(
        windows: false,
        env: const {'SHELL': '/bin/sh'},
        exists: (path) => path == '/bin/sh',
      );
      addTearDown(h.close);

      final info = (await h.client.toolEnsureBash())!;
      expect(info.kind, 'posix');
      expect(info.executable, '/bin/sh');
      expect(info.source, 'system');
      expect(info.note, isNull);
      expect(info.needsUpload, isFalse);
    });

    test('Windows lookup priority: BAOCODE_SHELL > BAOCODE_BASH > dataDir > APPDATA', () async {
      final temp = Directory.systemTemp.createTempSync('bao-bash-prio-');
      addTearDown(() => temp.deleteSync(recursive: true));

      final appData = Directory(p.join(temp.path, 'appdata'))..createSync();
      final appDataExe = File(p.join(appData.path, 'BaoCode', 'tools', 'bash-exe', '0.1.0', 'bash.exe'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(const [1]);
      File(p.join(appData.path, 'BaoCode', 'tools', 'bash-exe', 'installed.json'))
          .writeAsStringSync(jsonEncode({'version': '0.1.0'}));

      // 4. APPDATA
      final h4 = _start(
        windows: true,
        arch: 'x64',
        env: {'APPDATA': appData.path},
      );
      addTearDown(h4.close);
      final r4 = (await h4.client.toolEnsureBash(allowDownload: false))!;
      expect(r4.executable, appDataExe.path);
      expect(r4.source, 'bao-bash');
      expect(r4.version, '0.1.0');
      expect(r4.note, Shell.baoBashNote);

      // 3. dataDir beats APPDATA
      final dataExe = File(p.join(h4.dataDir.path, 'tools', 'bash-exe', '0.2.0', 'bash.exe'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(const [2]);
      File(p.join(h4.dataDir.path, 'tools', 'bash-exe', 'installed.json'))
          .writeAsStringSync(jsonEncode({'version': '0.2.0'}));
      final r3 = (await h4.client.toolEnsureBash(allowDownload: false))!;
      expect(r3.executable, dataExe.path);
      expect(r3.version, '0.2.0');

      // 2. BAOCODE_BASH beats dataDir
      final envBash = File(p.join(temp.path, 'custom-bao-bash.exe'))
        ..writeAsBytesSync(const [3]);
      final r2 = await h4.bashExe.ensure(
        {'APPDATA': appData.path, 'BAOCODE_BASH': envBash.path},
        allowDownload: false,
      );
      expect(r2['executable'], envBash.path);
      expect(r2['source'], 'bao-bash');

      // 1. BAOCODE_SHELL beats BAOCODE_BASH
      final envShell = File(p.join(temp.path, 'pwsh.exe'))
        ..writeAsBytesSync(const [4]);
      final r1 = await h4.bashExe.ensure(
        {
          'APPDATA': appData.path,
          'BAOCODE_BASH': envBash.path,
          'BAOCODE_SHELL': envShell.path,
        },
        allowDownload: false,
      );
      expect(r1['executable'], envShell.path);
      expect(r1['kind'], 'powershell');
      expect(r1['source'], 'env');
      expect(r1['note'], Shell.powershellNote);
    });

    test('Windows fallback order: CLAUDE_CODE_GIT_BASH_PATH > Git Bash > PowerShell > cmd', () async {
      const gitEnv = r'D:\Git\bin\bash.exe';
      const gitStd = r'C:\Program Files\Git\bin\bash.exe';
      const pwsh = r'C:\Tools\pwsh.exe';
      const winPs = r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe';

      Future<Map<String, Object?>> check(
        Map<String, String> env,
        Set<String> present,
      ) async {
        final h = _start(
          windows: true,
          arch: 'x64',
          env: env,
          exists: present.contains,
        );
        try {
          return await h.bashExe.ensure(env, allowDownload: false);
        } finally {
          await h.close();
        }
      }

      final f1 = await check(
        {'CLAUDE_CODE_GIT_BASH_PATH': gitEnv, 'Path': r'C:\Tools'},
        {gitEnv, gitStd, pwsh, winPs},
      );
      expect(f1['needsUpload'], isTrue);
      expect(f1['arch'], 'x64');
      expect(f1['source'], 'git-bash');
      expect(f1['executable'], gitEnv);

      final f2 = await check(
        {'Path': r'C:\Tools'},
        {gitStd, pwsh, winPs},
      );
      expect(f2['source'], 'git-bash');
      expect(f2['executable'], gitStd);

      final f3 = await check({'Path': r'C:\Tools'}, {pwsh, winPs});
      expect(f3['source'], 'powershell');
      expect(f3['kind'], 'powershell');
      expect(f3['executable'], pwsh);
      expect(f3['note'], Shell.powershellNote);

      final f4 = await check(const {}, {winPs});
      expect(f4['source'], 'powershell');
      expect(f4['executable'], winPs);

      final f5 = await check(const {'ComSpec': r'C:\Windows\System32\cmd.exe'}, const {});
      expect(f5['source'], 'cmd');
      expect(f5['kind'], 'cmd');
      expect(f5['executable'], r'C:\Windows\System32\cmd.exe');
    });

    test('unsupported Windows arch returns needsUpload: false', () async {
      final h = _start(windows: true, arch: 'x86', exists: (_) => false);
      addTearDown(h.close);
      final info = (await h.client.toolEnsureBash(allowDownload: true))!;
      expect(info.needsUpload, isFalse);
      expect(info.source, 'cmd');
      expect(info.error, contains('Unsupported'));
    });

    test('sanitizeError strips credentials and query parameters', () {
      final msg = ServerBashExe.sanitizeError(
        StateError('Failed fetching https://user:secret@example.com/a.gz?token=xyz\nstack'),
      );
      expect(msg, isNot(contains('secret')));
      expect(msg, isNot(contains('token=xyz')));
      expect(msg, isNot(contains('stack')));
    });
  });

  group('HTTP download and tool/installBash', () {
    late HttpServer server;
    late Uint8List exe;
    late Uint8List gz;
    late String sha;
    var manifestHits = 0;
    var archiveHits = 0;
    var statusCode = HttpStatus.ok;
    var tamperArchive = false;

    setUp(() async {
      exe = Uint8List.fromList(utf8.encode('fake-win-bash-binary-' * 250));
      gz = Uint8List.fromList(gzip.encode(exe));
      sha = '${crypto.sha256.convert(gz)}';
      manifestHits = 0;
      archiveHits = 0;
      statusCode = HttpStatus.ok;
      tamperArchive = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/latest.json') {
          manifestHits++;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          if (statusCode != HttpStatus.ok) {
            req.response.statusCode = statusCode;
            await req.response.close();
            return;
          }
          req.response
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'version': '1.0.0',
                'files': {
                  'x64': {
                    'url': 'http://127.0.0.1:${server.port}/bash-x64.exe.gz',
                    'size': gz.length,
                    'sha256': sha,
                    'unpacked': exe.length,
                  },
                },
              }),
            );
          await req.response.close();
        } else if (req.uri.path == '/bash-x64.exe.gz') {
          archiveHits++;
          final body = tamperArchive
              ? Uint8List.fromList([...gz.sublist(0, gz.length - 1), gz.last ^ 1])
              : gz;
          req.response
            ..contentLength = body.length
            ..add(body);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });
    });

    tearDown(() => server.close(force: true));

    test('downloads, verifies, atomically installs, prunes old, and deduplicates concurrent ensure', () async {
      final h = _start(windows: true, arch: 'x64', allowInsecureHttp: true);
      addTearDown(h.close);

      // Seed an older version without installed.json to verify pruning.
      final oldDir = Directory(p.join(h.bashExe.installRoot, '0.9.0'))
        ..createSync(recursive: true);

      final url = 'http://127.0.0.1:${server.port}/latest.json';
      final results = await Future.wait([
        h.client.toolEnsureBash(manifestUrl: url),
        h.client.toolEnsureBash(manifestUrl: url),
        h.client.toolEnsureBash(manifestUrl: url),
      ]);

      expect(manifestHits, 1);
      expect(archiveHits, 1);
      for (final info in results) {
        expect(info!.kind, 'bash');
        expect(info.source, 'bao-bash');
        expect(info.version, '1.0.0');
        expect(info.needsUpload, isFalse);
        expect(info.note, Shell.baoBashNote);
      }
      final installedExe = File(results.first!.executable);
      expect(installedExe.readAsBytesSync(), exe);
      expect(h.bashExe.installedIn(h.bashExe.installRoot)?.version, '1.0.0');
      expect(oldDir.existsSync(), isFalse);
      expect(h.bashExe.cachedShell?.baoBash, isTrue);

      // Subsequent ensure returns cached local install without HTTP hit.
      await h.client.toolEnsureBash(manifestUrl: url);
      expect(manifestHits, 1);
    });

    test('returns needsUpload: true + fallback on HTTP failure or checksum mismatch', () async {
      final h = _start(
        windows: true,
        arch: 'x64',
        exists: (_) => false,
        allowInsecureHttp: true,
      );
      addTearDown(h.close);

      statusCode = HttpStatus.internalServerError;
      final url = 'http://127.0.0.1:${server.port}/latest.json?secret=abc';
      final err1 = (await h.client.toolEnsureBash(manifestUrl: url))!;
      expect(err1.needsUpload, isTrue);
      expect(err1.arch, 'x64');
      expect(err1.source, 'cmd');
      expect(err1.error, isNot(contains('secret=abc')));

      statusCode = HttpStatus.ok;
      tamperArchive = true;
      final err2 = (await h.client.toolEnsureBash(manifestUrl: url))!;
      expect(err2.needsUpload, isTrue);
      expect(err2.error, contains('SHA-256'));
      expect(h.bashExe.installedIn(h.bashExe.installRoot), isNull);
    });

    test('single-shot and chunked tool/installBash install and reject bad version/sha/order', () async {
      final h = _start(windows: true, arch: 'x64');
      addTearDown(h.close);

      // Reject version traversal.
      for (final bad in const ['../evil', '..', '.', 'a/b', r'a\b', '-v1', '1.0+meta']) {
        await expectLater(
          () => h.client.toolInstallBash(
            version: bad,
            sha256: sha,
            gzippedBytes: gz,
          ),
          throwsA(
            isA<RemoteException>().having(
              (e) => e.code,
              'code',
              RpcError.invalidParams,
            ),
          ),
          reason: bad,
        );
      }

      // Single-shot SHA mismatch.
      await expectLater(
        () => h.client.toolInstallBash(
          version: '1.0.0',
          sha256: 'ff' * 32,
          gzippedBytes: gz,
        ),
        throwsA(isA<RemoteException>()),
      );
      expect(h.bashExe.installedIn(h.bashExe.installRoot), isNull);

      // Single-shot valid install.
      final single = (await h.client.toolInstallBash(
        version: '1.0.0',
        sha256: sha,
        gzippedBytes: gz,
        unpackedSize: exe.length,
      ))!;
      expect(single.kind, 'bash');
      expect(single.source, 'bao-bash');
      expect(single.version, '1.0.0');
      expect(File(single.executable).readAsBytesSync(), exe);

      // Chunked upload valid install with progress.
      final progress = <int>[];
      final chunked = (await h.client.toolInstallBash(
        version: '1.1.0-rc.1',
        sha256: sha,
        gzippedBytes: gz,
        chunkSize: 17,
        onProgress: (sent, _) => progress.add(sent),
      ))!;
      expect(progress.length, greaterThan(2));
      expect(progress.last, gz.length);
      expect(chunked.version, '1.1.0-rc.1');
      expect(File(chunked.executable).readAsBytesSync(), exe);
      expect(Directory(p.join(h.bashExe.installRoot, '1.0.0')).existsSync(), isFalse);
      final uploadsDir = Directory(p.join(h.bashExe.installRoot, '.uploads'));
      if (uploadsDir.existsSync()) {
        expect(uploadsDir.listSync(), isEmpty);
      }

      // Out-of-order chunk rejected and cleaned up.
      await h.client.peer.request(RemoteProtocol.toolInstallBash, {
        'uploadId': 'bad-order-1',
        'chunkIndex': 0,
        'totalChunks': 2,
        'version': '1.2.0',
        'sha256': sha,
        'dataBase64': base64Encode(gz.sublist(0, 10)),
      });
      await expectLater(
        () => h.client.peer.request(RemoteProtocol.toolInstallBash, {
          'uploadId': 'bad-order-1',
          'chunkIndex': 5,
          'dataBase64': base64Encode(gz.sublist(10)),
        }),
        throwsA(isA<RemoteException>()),
      );
      expect(File(p.join(uploadsDir.path, 'bad-order-1.part')).existsSync(), isFalse);

      // Chunked SHA mismatch rejected and cleaned up.
      await expectLater(
        () => h.client.toolInstallBash(
          version: '1.3.0',
          sha256: '11' * 32,
          gzippedBytes: gz,
          chunkSize: 20,
        ),
        throwsA(isA<RemoteException>()),
      );
      if (uploadsDir.existsSync()) {
        expect(uploadsDir.listSync(), isEmpty);
      }
      // Previous valid version remains active.
      expect(h.bashExe.installedIn(h.bashExe.installRoot)?.version, '1.1.0-rc.1');
    });

    test('rejects plain http:// by default and non-https redirects', () async {
      final h = _start(windows: true, arch: 'x64', exists: (_) => false);
      addTearDown(h.close);

      final url = 'http://127.0.0.1:${server.port}/latest.json';
      final rejected = (await h.client.toolEnsureBash(manifestUrl: url))!;
      expect(rejected.needsUpload, isTrue);
      expect(rejected.error, contains('https'));
      expect(manifestHits, 0);

      // Even with allowInsecureHttp, redirecting to file:// is rejected.
      final redirServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => redirServer.close(force: true));
      redirServer.listen((req) async {
        req.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, 'file:///etc/passwd');
        await req.response.close();
      });
      final hHttp = _start(
        windows: true,
        arch: 'x64',
        exists: (_) => false,
        allowInsecureHttp: true,
      );
      addTearDown(hHttp.close);
      final redirRes = (await hHttp.client.toolEnsureBash(
        manifestUrl: 'http://127.0.0.1:${redirServer.port}/latest.json',
      ))!;
      expect(redirRes.needsUpload, isTrue);
      expect(redirRes.error, contains('https'));
    });

    test('failed concurrent download does not overwrite installed bao-bash cache', () async {
      final h = _start(windows: true, arch: 'x64', allowInsecureHttp: true);
      addTearDown(h.close);

      statusCode = HttpStatus.internalServerError;
      final url = 'http://127.0.0.1:${server.port}/latest.json';
      // Starts download (server delays 50ms on /latest.json before returning 500).
      final ensureFuture = h.client.toolEnsureBash(manifestUrl: url);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Meanwhile install succeeds via upload.
      final installed = (await h.client.toolInstallBash(
        version: '2.0.0',
        sha256: sha,
        gzippedBytes: gz,
      ))!;
      final ensureRes = (await ensureFuture)!;
      expect(ensureRes.needsUpload, isTrue);
      expect(h.bashExe.cachedShell?.baoBash, isTrue);
      expect(h.bashExe.cachedShell?.executable, installed.executable);
    });

    test('abandoned chunked uploads expire after TTL, bad base64 discards slot, abort frees slot, and concurrent chunks serialize', () async {
      final h = _start(
        windows: true,
        arch: 'x64',
        uploadTtl: const Duration(milliseconds: 120),
      );
      addTearDown(h.close);
      final uploadsDir = Directory(p.join(h.bashExe.installRoot, '.uploads'));

      // Bad base64 on chunk 1 discards the pending upload slot and .part file.
      await h.client.peer.request(RemoteProtocol.toolInstallBash, {
        'uploadId': 'bad-b64',
        'chunkIndex': 0,
        'totalChunks': 2,
        'version': '1.0.0',
        'sha256': sha,
        'dataBase64': base64Encode(gz.sublist(0, 10)),
      });
      await expectLater(
        () => h.client.peer.request(RemoteProtocol.toolInstallBash, {
          'uploadId': 'bad-b64',
          'chunkIndex': 1,
          'dataBase64': '!!!not-base64!!!',
        }),
        throwsA(
          isA<RemoteException>().having((e) => e.code, 'code', RpcError.invalidParams),
        ),
      );
      expect(File(p.join(uploadsDir.path, 'bad-b64.part')).existsSync(), isFalse);

      // Fill all 8 slots, confirm 9th is rejected, then wait for TTL expiry.
      for (var i = 0; i < 8; i++) {
        await h.client.peer.request(RemoteProtocol.toolInstallBash, {
          'uploadId': 'stale-$i',
          'chunkIndex': 0,
          'totalChunks': 2,
          'version': '1.0.0',
          'sha256': sha,
          'dataBase64': base64Encode(gz.sublist(0, 4)),
        });
      }
      await expectLater(
        () => h.client.peer.request(RemoteProtocol.toolInstallBash, {
          'uploadId': 'overflow',
          'chunkIndex': 0,
          'totalChunks': 2,
          'dataBase64': base64Encode(gz.sublist(0, 4)),
        }),
        throwsA(isA<RemoteException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (uploadsDir.existsSync()) {
        expect(uploadsDir.listSync(), isEmpty);
      }

      // Concurrent chunks 0..N-1 fired without awaiting each serialize cleanly.
      const chunkSize = 23;
      final totalChunks = (gz.length + chunkSize - 1) ~/ chunkSize;
      final futures = <Future<Object?>>[];
      for (var i = 0; i < totalChunks; i++) {
        final start = i * chunkSize;
        final end = (start + chunkSize).clamp(0, gz.length);
        futures.add(
          h.client.peer.request(RemoteProtocol.toolInstallBash, {
            'uploadId': 'concurrent-1',
            'chunkIndex': i,
            'totalChunks': totalChunks,
            'version': '1.4.0',
            'sha256': sha,
            'dataBase64': base64Encode(gz.sublist(start, end)),
            if (i == totalChunks - 1) 'finish': true,
          }),
        );
      }
      final replies = await Future.wait(futures);
      expect((replies.last as Map)['version'], '1.4.0');
      expect(h.bashExe.installedIn(h.bashExe.installRoot)?.version, '1.4.0');

      // Explicit abort cleans up pending upload immediately.
      await h.client.peer.request(RemoteProtocol.toolInstallBash, {
        'uploadId': 'abort-me',
        'chunkIndex': 0,
        'totalChunks': 2,
        'dataBase64': base64Encode(gz.sublist(0, 4)),
      });
      await h.client.peer.request(RemoteProtocol.toolInstallBash, {
        'uploadId': 'abort-me',
        'abort': true,
      });
      expect(File(p.join(uploadsDir.path, 'abort-me.part')).existsSync(), isFalse);

      // RemoteClient.toolInstallBash sends abort on mid-upload cancellation.
      final cancel = Completer<void>();
      await expectLater(
        () => h.client.toolInstallBash(
          version: '1.5.0',
          sha256: sha,
          gzippedBytes: gz,
          chunkSize: 16,
          cancel: cancel.future,
          onProgress: (sent, _) {
            if (!cancel.isCompleted) cancel.complete();
          },
        ),
        throwsA(isA<RpcCancelled>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (uploadsDir.existsSync()) {
        expect(uploadsDir.listSync(), isEmpty);
      }
    });
  });
}
