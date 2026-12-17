@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show machinePlatform;
import 'package:bao_remote/server.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _PluginHarness {
  _PluginHarness._(this.plugins, this.streams, this.client, this.dataDir);

  static Future<_PluginHarness> start({
    String releaseBaseUrl = ServerPlugins.defaultReleaseBaseUrl,
    bool includeSystemRuntime = false,
    Map<String, String> env = const {},
    int maxUploadBytes = ServerPlugins.defaultMaxUploadBytes,
    RemotePlatform? platform,
  }) async {
    final dataDir = Directory.systemTemp.createTempSync('baocode-srv-plugins-');
    final toServer = StreamController<String>();
    final toClient = StreamController<String>();
    final serverPeer = RpcPeer(toServer.stream, toClient.add);
    final streams = ServerStreams(serverPeer);
    final plugins = ServerPlugins(
      serverPeer,
      streams,
      dataDir: dataDir.path,
      platform: platform ?? machinePlatform(),
      baseEnvironment: () async => env,
      releaseBaseUrl: releaseBaseUrl,
      includeSystemRuntime: includeSystemRuntime,
      maxUploadBytes: maxUploadBytes,
    );
    final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
    return _PluginHarness._(plugins, streams, client, dataDir);
  }

  final ServerPlugins plugins;
  final ServerStreams streams;
  final RemoteClient client;
  final Directory dataDir;

  Future<void> close() async {
    await plugins.dispose();
    await streams.closeAll();
    client.peer.close();
    if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
  }
}

Future<Map<String, Object?>> _uploadBytes(
  RemoteClient client, {
  required String kind,
  required String fileName,
  required List<int> bytes,
  String? id,
  String? version,
  String? destPath,
  String? sha256Hex,
  String? sha512Hex,
  bool installDeps = false,
  int chunkSize = 1024,
}) async {
  final uploadId = await client.pluginUploadBegin(
    kind: kind,
    fileName: fileName,
    size: bytes.length,
    id: id,
    version: version,
    destPath: destPath,
    sha256: sha256Hex,
    sha512: sha512Hex,
    installDeps: installDeps,
  );
  var received = 0;
  for (var offset = 0; offset < bytes.length; offset += chunkSize) {
    final end = (offset + chunkSize).clamp(0, bytes.length);
    received = await client.pluginUploadChunk(
      uploadId,
      bytes.sublist(offset, end),
    );
    expect(received, end);
  }
  return client.pluginUploadCommit(uploadId);
}

Uint8List _makeTarGz(Directory workDir, Map<String, String> files) {
  final src = Directory.systemTemp.createTempSync('tar-src-');
  final archive = File(
    p.join(workDir.path, 'arch-${DateTime.now().microsecondsSinceEpoch}.tgz'),
  );
  try {
    for (final entry in files.entries) {
      final file = File(p.join(src.path, entry.key));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
    final res = Process.runSync('tar', [
      '-czf',
      archive.path,
      '-C',
      src.path,
      '.',
    ]);
    if (res.exitCode != 0) fail('tar failed: ${res.stderr}');
    return archive.readAsBytesSync();
  } finally {
    src.deleteSync(recursive: true);
    if (archive.existsSync()) archive.deleteSync();
  }
}

Uint8List _makeZipWithFakeBun(
  Directory workDir,
  String target, {
  String version = '1.4.2',
  String? body,
}) {
  final src = Directory.systemTemp.createTempSync('zip-src-');
  final archive = File(
    p.join(workDir.path, 'bun-${DateTime.now().microsecondsSinceEpoch}.zip'),
  );
  try {
    final binDir = Directory(p.join(src.path, 'bun-$target'))..createSync();
    final bin = File(p.join(binDir.path, 'bun'))
      ..writeAsStringSync(
        body ??
            '#!/bin/sh\nif [ "\$1" = "--version" ]; then echo "$version"; exit 0; fi\nexit 0\n',
      );
    Process.runSync('chmod', ['755', bin.path]);
    final res = Process.runSync('zip', [
      '-qr',
      archive.path,
      'bun-$target',
    ], workingDirectory: src.path);
    if (res.exitCode != 0) fail('zip failed: ${res.stderr}');
    return archive.readAsBytesSync();
  } finally {
    src.deleteSync(recursive: true);
    if (archive.existsSync()) archive.deleteSync();
  }
}

String? _findRealBun() {
  final candidates = [
    '/Users/leokun/.bun/bin/bun',
    if (Platform.environment['HOME'] case final home? when home.isNotEmpty)
      p.join(home, '.bun', 'bin', 'bun'),
    '/opt/homebrew/bin/bun',
    '/usr/local/bin/bun',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  final which = Process.runSync('which', ['bun']);
  if (which.exitCode == 0) {
    final path = (which.stdout as String).trim();
    if (path.isNotEmpty && File(path).existsSync()) return path;
  }
  return null;
}

List<FileSystemEntity> _uploadPartFiles(Directory dataDir) {
  final dir = Directory(p.join(dataDir.path, 'kernels', 'uploads'));
  if (!dir.existsSync()) return const [];
  return dir
      .listSync(followLinks: false)
      .where((e) => e.path.endsWith('.part'))
      .toList();
}

void main() {
  test('RemoteProtocol.version is 15', () {
    expect(RemoteProtocol.version, 15);
  });

  test('pluginStatus reports empty initial state', () async {
    final harness = await _PluginHarness.start();
    addTearDown(harness.close);

    final status = await harness.client.pluginStatus();
    expect(status['runtimeReady'], isFalse);
    expect(status['runtimeVersion'], isNull);
    expect(status['runtimeHash'], isNull);
    expect(status['syncedPlugins'], isEmpty);
    expect(status['dataDir'], harness.dataDir.path);
    expect(status['platform'], anyOf('macos', 'linux', 'windows'));
    expect(status['arch'], isNotEmpty);
  });

  group('pluginUpload*', () {
    test('uploads asset in chunks with valid SHA-256 and SHA-512', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final payload = Uint8List.fromList(
        List<int>.generate(5000, (i) => (i * 31) & 0xff),
      );
      final dest = p.join(
        harness.dataDir.path,
        'antigravity',
        'bin',
        'cli.bin',
      );
      final result = await _uploadBytes(
        harness.client,
        kind: 'asset',
        fileName: 'cli.bin',
        bytes: payload,
        destPath: dest,
        sha256Hex: '${sha256.convert(payload)}',
        sha512Hex: '${sha512.convert(payload)}',
        chunkSize: 700,
      );

      final savedPath = result['path'] as String;
      expect(File(savedPath).readAsBytesSync(), payload);
      expect(result['hash'], '${sha256.convert(payload)}');
      expect(_uploadPartFiles(harness.dataDir), isEmpty);
    });

    test('rejects SHA-256 mismatch and cleans up temp file', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final payload = utf8.encode('hello world');
      final dest = p.join(harness.dataDir.path, 'kernels', 'assets', 'a.bin');
      await expectLater(
        () => _uploadBytes(
          harness.client,
          kind: 'asset',
          fileName: 'a.bin',
          bytes: payload,
          destPath: dest,
          sha256Hex: '0' * 64,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(File(dest).existsSync(), isFalse);
      expect(_uploadPartFiles(harness.dataDir), isEmpty);
    });

    test('rejects SHA-512 mismatch and cleans up temp file', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final payload = utf8.encode('hello world');
      final dest = p.join(harness.dataDir.path, 'kernels', 'assets', 'b.bin');
      await expectLater(
        () => _uploadBytes(
          harness.client,
          kind: 'asset',
          fileName: 'b.bin',
          bytes: payload,
          destPath: dest,
          sha512Hex: 'f' * 128,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(File(dest).existsSync(), isFalse);
      expect(_uploadPartFiles(harness.dataDir), isEmpty);
    });

    test('rejects chunk overflow and size mismatch and cleans up', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final id1 = await harness.client.pluginUploadBegin(
        kind: 'asset',
        fileName: 'short.bin',
        size: 4,
      );
      await expectLater(
        () => harness.client.pluginUploadChunk(id1, [1, 2, 3, 4, 5]),
        throwsA(isA<FormatException>()),
      );
      expect(_uploadPartFiles(harness.dataDir), isEmpty);

      final id2 = await harness.client.pluginUploadBegin(
        kind: 'asset',
        fileName: 'partial.bin',
        size: 10,
      );
      await harness.client.pluginUploadChunk(id2, [1, 2, 3]);
      await expectLater(
        () => harness.client.pluginUploadCommit(id2),
        throwsA(isA<FormatException>()),
      );
      expect(_uploadPartFiles(harness.dataDir), isEmpty);
    });

    test('abort flag removes pending temp file', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final id = await harness.client.pluginUploadBegin(
        kind: 'asset',
        fileName: 'aborted.bin',
        size: 100,
      );
      await harness.client.pluginUploadChunk(id, [1, 2, 3, 4]);
      expect(_uploadPartFiles(harness.dataDir), hasLength(1));

      await harness.client.pluginUploadCommit(id, abort: true);
      expect(_uploadPartFiles(harness.dataDir), isEmpty);
    });

    test('rejects commit while a chunk write is still in progress', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final payload = Uint8List.fromList(
        List<int>.generate(2 * 1024 * 1024, (i) => i & 0xff),
      );
      final id = await harness.client.pluginUploadBegin(
        kind: 'asset',
        fileName: 'concurrent.bin',
        size: payload.length,
        sha256: '${sha256.convert(payload)}',
      );
      final chunkFuture = harness.client.pluginUploadChunk(id, payload);
      final commitEarly = harness.client.pluginUploadCommit(id);
      await expectLater(commitEarly, throwsA(isA<RemoteException>()));
      expect(await chunkFuture, payload.length);

      // Upload remains intact after rejecting the premature commit.
      final committed = await harness.client.pluginUploadCommit(id);
      expect(File(committed['path'] as String).lengthSync(), payload.length);
    });

    test('enforces maxUploadBytes cap', () async {
      final harness = await _PluginHarness.start(maxUploadBytes: 16);
      addTearDown(harness.close);

      await expectLater(
        () => harness.client.pluginUploadBegin(
          kind: 'asset',
          fileName: 'big.bin',
          size: 32,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects path traversal, symlinks, and reserved dirs', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final outside = Directory.systemTemp.createTempSync('baocode-outside-');
      addTearDown(() => outside.deleteSync(recursive: true));

      final escapeLink = Link(p.join(harness.dataDir.path, 'escape'))
        ..createSync(outside.path);
      final danglingLink = Link(p.join(harness.dataDir.path, 'dangling'))
        ..createSync(p.join(outside.path, 'does-not-exist'));
      final targetFileLink = Link(p.join(harness.dataDir.path, 'filelink'))
        ..createSync(p.join(outside.path, 'secret'));

      final badDests = [
        p.join(outside.path, 'evil.bin'),
        p.join(harness.dataDir.path, '..', 'evil.bin'),
        '../../antigravity/evil.bin',
        '../runtime/evil.bin',
        p.join(escapeLink.path, 'evil.bin'),
        p.join(danglingLink.path, 'evil.bin'),
        targetFileLink.path,
        harness.dataDir.path,
        p.join(harness.dataDir.path, 'kernels', 'runtime', 'runner.js'),
        p.join(harness.dataDir.path, 'kernels', 'installed', 'foo', 'x.js'),
        p.join(harness.dataDir.path, 'kernels', 'tools', 'bun', 'x'),
        p.join(harness.dataDir.path, 'kernels', 'uploads', 'x'),
      ];
      for (final dest in badDests) {
        await expectLater(
          () => harness.client.pluginUploadBegin(
            kind: 'asset',
            fileName: 'evil.bin',
            destPath: dest,
            size: 1,
          ),
          throwsA(isA<FormatException>()),
          reason: 'Expected rejection for destPath=$dest',
        );
      }

      for (final badName in ['.', '..', '-flag', 'a/b', r'a\b', '']) {
        await expectLater(
          () => harness.client.pluginUploadBegin(
            kind: 'asset',
            fileName: badName,
            size: 1,
          ),
          throwsA(isA<FormatException>()),
          reason: 'Expected rejection for fileName=$badName',
        );
      }
      for (final badId in ['.', '..', '-bad', 'a/b', r'a\b', 'BAD']) {
        await expectLater(
          () => harness.client.pluginUploadBegin(
            kind: 'plugin',
            id: badId,
            fileName: 'p.tar.gz',
            size: 1,
          ),
          throwsA(isA<FormatException>()),
          reason: 'Expected rejection for id=$badId',
        );
      }
    });

    test('uploads hostRuntime, plugin, and runtime archives', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final work = Directory.systemTemp.createTempSync('baocode-pack-');
      addTearDown(() => work.deleteSync(recursive: true));

      final runtimeTar = _makeTarGz(work, {
        'runner.js': 'export {};',
        'sdk.js': 'export {};',
        'acp.js': 'export {};',
      });
      final rtHash = '${sha256.convert(runtimeTar)}';
      final rtRes = await _uploadBytes(
        harness.client,
        kind: 'hostRuntime',
        fileName: 'host-runtime.tar.gz',
        bytes: runtimeTar,
        sha256Hex: rtHash,
        version: '1.0.0',
      );
      expect(rtRes['hash'], rtHash);

      // Missing acp.js rejected.
      final badRuntimeTar = _makeTarGz(work, {'runner.js': 'x'});
      await expectLater(
        () => _uploadBytes(
          harness.client,
          kind: 'hostRuntime',
          fileName: 'bad.tar.gz',
          bytes: badRuntimeTar,
        ),
        throwsA(isA<FormatException>()),
      );

      final pluginTar = _makeTarGz(work, {
        'package.json': '{"name":"demo","version":"0.1.0"}',
        'src/index.ts': 'console.log("ok");',
      });
      final plugHash = '${sha256.convert(pluginTar)}';
      final plugRes = await _uploadBytes(
        harness.client,
        kind: 'plugin',
        id: 'demo-plugin',
        fileName: 'demo-plugin.tar.gz',
        bytes: pluginTar,
        sha256Hex: plugHash,
      );
      expect(plugRes['hash'], plugHash);

      final target = ServerPlugins.runtimeTargetFor(machinePlatform())!;
      final bunZip = _makeZipWithFakeBun(work, target, version: '1.4.2');
      final bunRes = await _uploadBytes(
        harness.client,
        kind: 'runtime',
        version: '1.4.2',
        fileName: 'bun-$target.zip',
        bytes: bunZip,
        sha256Hex: '${sha256.convert(bunZip)}',
      );
      expect(bunRes['version'], '1.4.2');

      final status = await harness.client.pluginStatus();
      expect(status['runtimeReady'], isTrue);
      expect(status['runtimeVersion'], '1.4.2');
      expect(status['runtimeHash'], rtHash);
      expect(status['syncedPlugins'], {'demo-plugin': plugHash});
    });

    test(
      'installDeps invokes runtime with --production --ignore-scripts',
      () async {
        final work = Directory.systemTemp.createTempSync('baocode-deps-');
        addTearDown(() => work.deleteSync(recursive: true));
        final argsLog = File(p.join(work.path, 'args.txt'));
        final fakeBinDir = Directory(p.join(work.path, 'bin'))..createSync();
        final fakeBun = File(p.join(fakeBinDir.path, 'bun'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'if [ "\$1" = "--version" ]; then echo "1.4.2"; exit 0; fi\n'
            'printf "%s\\n" "\$@" > "${argsLog.path}"\n'
            'exit 0\n',
          );
        Process.runSync('chmod', ['755', fakeBun.path]);

        final harness = await _PluginHarness.start(
          includeSystemRuntime: true,
          env: {'PATH': fakeBinDir.path},
        );
        addTearDown(harness.close);

        final pluginTar = _makeTarGz(work, {
          'package.json': '{"name":"deps-demo","dependencies":{"foo":"1.0.0"}}',
        });
        await _uploadBytes(
          harness.client,
          kind: 'plugin',
          id: 'deps-demo',
          fileName: 'deps-demo.tar.gz',
          bytes: pluginTar,
          installDeps: true,
        );
        expect(argsLog.readAsStringSync().trim().split('\n'), [
          'install',
          '--production',
          '--ignore-scripts',
          '--no-save',
        ]);
      },
    );

    test('rejects tar archive containing escaping symlink', () async {
      final harness = await _PluginHarness.start();
      addTearDown(harness.close);

      final work = Directory.systemTemp.createTempSync('baocode-sym-');
      addTearDown(() => work.deleteSync(recursive: true));
      final src = Directory(p.join(work.path, 'src'))..createSync();
      Link(p.join(src.path, 'evil')).createSync('../../../../etc/passwd');
      final archive = File(p.join(work.path, 'evil.tar.gz'));
      Process.runSync('tar', ['-czf', archive.path, '-C', src.path, 'evil']);

      await expectLater(
        () => _uploadBytes(
          harness.client,
          kind: 'plugin',
          id: 'evil-plugin',
          fileName: 'evil.tar.gz',
          bytes: archive.readAsBytesSync(),
        ),
        throwsA(isA<Object>()),
      );
      expect(
        Directory(
          p.join(harness.dataDir.path, 'kernels', 'installed', 'evil-plugin'),
        ).existsSync(),
        isFalse,
      );
    });
  });

  group('pluginEnsureRuntime', () {
    test('detects system runtime in ~/.bun/bin without network', () async {
      final home = Directory.systemTemp.createTempSync('baocode-home-');
      addTearDown(() => home.deleteSync(recursive: true));
      final bunBin = File(p.join(home.path, '.bun', 'bin', 'bun'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\necho "1.9.9"\n');
      Process.runSync('chmod', ['755', bunBin.path]);

      final harness = await _PluginHarness.start(
        includeSystemRuntime: true,
        env: {'HOME': home.path, 'PATH': '/nonexistent'},
        releaseBaseUrl: 'http://127.0.0.1:1',
      );
      addTearDown(harness.close);

      final result = await harness.client.pluginEnsureRuntime(version: '1.4.2');
      expect(result['ready'], isTrue);
      expect(result['version'], '1.9.9');
    });

    test('direct download hit verifies SHA-256 and installs', () async {
      final work = Directory.systemTemp.createTempSync('baocode-http-');
      addTearDown(() => work.deleteSync(recursive: true));
      final target = ServerPlugins.runtimeTargetFor(machinePlatform())!;
      final asset = 'bun-$target.zip';
      final zipBytes = _makeZipWithFakeBun(work, target, version: '1.4.2');
      final digest = '${sha256.convert(zipBytes)}';

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/bun-v1.4.2/SHASUMS256.txt') {
          req.response.write('$digest  $asset\n');
        } else if (req.uri.path == '/bun-v1.4.2/$asset') {
          req.response.contentLength = zipBytes.length;
          req.response.add(zipBytes);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final harness = await _PluginHarness.start(
        releaseBaseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(harness.close);

      final result = await harness.client.pluginEnsureRuntime(
        version: '1.4.2',
        directProbeMs: 2000,
      );
      expect(result['ready'], isTrue);
      expect(result['version'], '1.4.2');
      expect((await harness.client.pluginStatus())['runtimeReady'], isTrue);
    });

    test('returns needsUpload when direct probe times out', () async {
      final target = ServerPlugins.runtimeTargetFor(machinePlatform())!;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        req.response.statusCode = HttpStatus.ok;
        await req.response.close().catchError((Object _) {});
      });

      final harness = await _PluginHarness.start(
        releaseBaseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(harness.close);

      final result = await harness.client.pluginEnsureRuntime(
        version: '1.4.2',
        directProbeMs: 200,
      );
      expect(result['ready'], isFalse);
      expect(result['needsUpload'], isTrue);
      expect(result['target'], target);
    });

    test('returns needsUpload on SHA-256 mismatch', () async {
      final work = Directory.systemTemp.createTempSync('baocode-badsha-');
      addTearDown(() => work.deleteSync(recursive: true));
      final target = ServerPlugins.runtimeTargetFor(machinePlatform())!;
      final asset = 'bun-$target.zip';
      final zipBytes = _makeZipWithFakeBun(work, target, version: '1.4.2');

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/bun-v1.4.2/SHASUMS256.txt') {
          req.response.write('${'0' * 64}  $asset\n');
        } else if (req.uri.path == '/bun-v1.4.2/$asset') {
          req.response.add(zipBytes);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final harness = await _PluginHarness.start(
        releaseBaseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(harness.close);

      final result = await harness.client.pluginEnsureRuntime(
        version: '1.4.2',
        directProbeMs: 2000,
      );
      expect(result['ready'], isFalse);
      expect(result['needsUpload'], isTrue);
      expect(result['target'], target);
    });
  });

  group('pluginStart / pluginWrite / pluginClose', () {
    test('runs echo script with real Bun and stops cleanly', () async {
      final bun = _findRealBun();
      if (bun == null) return;

      final harness = await _PluginHarness.start(
        includeSystemRuntime: true,
        env: {
          ...Platform.environment,
          ServerPlugins.runtimeEnvOverrideKey: bun,
        },
      );
      addTearDown(harness.close);

      final work = Directory.systemTemp.createTempSync('baocode-run-');
      addTearDown(() => work.deleteSync(recursive: true));

      final runtimeTar = _makeTarGz(work, {
        'runner.js': '''
import { createInterface } from "node:readline";
console.error("runner-ready:" + process.env.TEST_MARKER);
const rl = createInterface({ input: process.stdin });
for await (const line of rl) {
  const msg = JSON.parse(line);
  if (msg.cmd === "quit") process.exit(0);
  console.log(JSON.stringify({ echo: msg.val, args: process.argv.slice(2) }));
}
''',
        'sdk.js': 'export {};',
        'acp.js': 'export {};',
      });
      final rtRes = await _uploadBytes(
        harness.client,
        kind: 'hostRuntime',
        fileName: 'rt.tar.gz',
        bytes: runtimeTar,
      );
      final pluginTar = _makeTarGz(work, {
        'package.json': '{"name":"echo"}',
        'src/index.ts': 'export default {};',
      });
      await _uploadBytes(
        harness.client,
        kind: 'plugin',
        id: 'echo',
        fileName: 'echo.tar.gz',
        bytes: pluginTar,
      );

      // Traversal entry rejected.
      await expectLater(
        () => harness.client.pluginStart(
          pluginId: 'echo',
          entry: '../runner.js',
          runtimeHash: rtRes['hash'] as String,
        ),
        throwsA(isA<FormatException>()),
      );

      final proc = await harness.client.pluginStart(
        pluginId: 'echo',
        entry: 'src/index.ts',
        runtimeHash: rtRes['hash'] as String,
        env: {'TEST_MARKER': 'ok123'},
        extraArgs: ['--flag', 'val'],
      );
      expect(proc.pid, greaterThan(0));

      final stdoutLines = <String>[];
      final stderrLines = <String>[];
      final gotEcho = Completer<void>();
      final outSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            stdoutLines.add(line);
            if (!gotEcho.isCompleted) gotEcho.complete();
          });
      final errSub = proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(stderrLines.add);

      proc.writeLine(jsonEncode({'val': 'hello'}));
      await gotEcho.future.timeout(const Duration(seconds: 5));
      final parsed = jsonDecode(stdoutLines.single) as Map<String, Object?>;
      expect(parsed['echo'], 'hello');
      final args = (parsed['args'] as List).cast<String>();
      expect(args, containsAllInOrder(['--entry', 'src/index.ts']));
      expect(args.sublist(args.length - 2), ['--flag', 'val']);

      proc.writeLine(jsonEncode({'cmd': 'quit'}));
      expect(
        await proc.exitCode.timeout(const Duration(seconds: 5)),
        equals(0),
      );
      expect(stderrLines, contains('runner-ready:ok123'));
      await outSub.cancel();
      await errSub.cancel();
      await proc.close();

      // Long-running process terminated by pluginClose.
      final sleeper = await harness.client.pluginStart(
        pluginId: 'echo',
        entry: 'src/index.ts',
        runtimeHash: rtRes['hash'] as String,
      );
      await sleeper.close().timeout(const Duration(seconds: 5));
      await sleeper.exitCode.timeout(const Duration(seconds: 5));
    });

    test('RemoteServer registers plugin handlers', () async {
      final dataDir = Directory.systemTemp.createTempSync('baocode-rs-');
      addTearDown(() => dataDir.deleteSync(recursive: true));
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final server = RemoteServer(
        RpcPeer(toServer.stream, toClient.add),
        dataDir: dataDir.path,
        version: 'test',
      );
      addTearDown(server.shutdown);
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      await client.initialize();
      final status = await client.pluginStatus();
      expect(status['dataDir'], dataDir.path);
    });
  });
}
