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
  console.log(JSON.stringify({ echo: msg.val, args: process.argv.slice(2), execArgv: process.execArgv }));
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
      expect((parsed['execArgv'] as List).cast<String>(), contains('--smol'));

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

  group('plugin.brief', () {
    test(
      'collects remote instructions, AGENTS.md, conditional rules, skills, staged skillsDirectory, and honors skillOverrides',
      () async {
        final home = Directory.systemTemp.createTempSync('baocode-brief-home-');
        addTearDown(() => home.deleteSync(recursive: true));
        final project = Directory(p.join(home.path, 'repo'))..createSync();
        final agentsOnly = Directory(p.join(home.path, 'agents-repo'))
          ..createSync();
        final extraDir = Directory(p.join(home.path, 'extra'))..createSync();
        final stagedRoot = Directory(p.join(home.path, 'staged'))..createSync();

        void write(String path, String content) {
          final file = File(path)..parent.createSync(recursive: true);
          file.writeAsStringSync(content);
        }

        write(p.join(home.path, '.claude', 'CLAUDE.md'), 'USER_RULE_TEXT');
        write(
          p.join(home.path, '.claude', 'rules', 'global.md'),
          'GLOBAL_RULE_TEXT',
        );
        write(p.join(project.path, 'CLAUDE.md'), 'PROJECT_RULE_TEXT');
        write(
          p.join(project.path, '.claude', 'rules', 'local.md'),
          'LOCAL_RULE_TEXT',
        );
        write(
          p.join(project.path, '.claude', 'rules', 'cond.md'),
          '---\npaths:\n  - "lib/**/*.dart"\n---\nCOND_SECRET_BODY\n',
        );
        write(p.join(agentsOnly.path, 'AGENTS.md'), 'AGENTS_FALLBACK_TEXT');
        write(p.join(extraDir.path, 'CLAUDE.md'), 'EXTRA_DIR_TEXT');

        // Remote user skill, synced skill, and staged local user skills.
        write(
          p.join(home.path, '.claude', 'skills', 'remote-only', 'SKILL.md'),
          '---\nname: remote-only\ndescription: Remote skill\n---\nBody\n',
        );
        write(
          p.join(home.path, '.claude', 'skills', 'shared', 'SKILL.md'),
          '---\nname: shared\ndescription: Remote wins\n---\nRemote\n',
        );
        write(
          p.join(
            home.path,
            '.claude',
            'skills',
            'synced',
            'bucket1',
            'synced-skill',
            'SKILL.md',
          ),
          '---\nname: synced-skill\ndescription: Synced skill\n---\nSynced\n',
        );
        write(
          p.join(stagedRoot.path, '.claude', 'skills', 'staged-only', 'SKILL.md'),
          '---\nname: staged-only\ndescription: Staged skill\n---\nStaged\n',
        );
        write(
          p.join(stagedRoot.path, '.claude', 'skills', 'shared', 'SKILL.md'),
          '---\nname: shared\ndescription: Local loses\n---\nLocal\n',
        );
        write(
          p.join(stagedRoot.path, 'CLAUDE.md'),
          'MUST_NOT_READ_STAGED_CLAUDE_MD',
        );

        final harness = await _PluginHarness.start(
          env: {'HOME': home.path, 'USERPROFILE': home.path},
        );
        addTearDown(harness.close);

        final brief = await harness.client.pluginBrief(
          cwd: project.path,
          additional: [extraDir.path],
          readAdditional: false,
          skillsDirectory: stagedRoot.path,
        );
        expect(brief, isNotNull);
        final files = (brief!['files']! as List)
            .cast<Map<Object?, Object?>>();
        final allFileText = files.map((f) => f['text'] as String).join('\n');
        expect(allFileText, contains('USER_RULE_TEXT'));
        expect(allFileText, contains('GLOBAL_RULE_TEXT'));
        expect(allFileText, contains('PROJECT_RULE_TEXT'));
        expect(allFileText, contains('LOCAL_RULE_TEXT'));
        expect(allFileText, contains('lib/**/*.dart'));
        expect(allFileText, isNot(contains('COND_SECRET_BODY')));
        expect(allFileText, isNot(contains('EXTRA_DIR_TEXT')));
        expect(allFileText, isNot(contains('MUST_NOT_READ_STAGED_CLAUDE_MD')));

        final skills = (brief['skills']! as List)
            .cast<Map<Object?, Object?>>();
        final skillByName = {
          for (final s in skills) s['name'] as String: s['text'] as String,
        };
        expect(skillByName.keys, containsAll([
          'remote-only',
          'shared',
          'synced-skill',
          'staged-only',
        ]));
        expect(skillByName['shared'], contains('Remote wins'));
        expect(brief['text'], contains('staged-only'));

        // readAdditional: true includes extraDir CLAUDE.md, and skillOverrides
        // suppresses both remote and staged skills.
        final updated = await harness.client.pluginBrief(
          cwd: '~/repo',
          additional: [extraDir.path],
          readAdditional: true,
          skillsDirectory: stagedRoot.path,
          flagSettings: {
            'skillOverrides': {
              'remote-only': 'off',
              'staged-only': 'off',
            },
          },
        );
        final updatedFiles = (updated!['files']! as List)
            .cast<Map<Object?, Object?>>()
            .map((f) => f['text'] as String)
            .join('\n');
        expect(updatedFiles, contains('EXTRA_DIR_TEXT'));
        final updatedSkillNames = (updated['skills']! as List)
            .cast<Map<Object?, Object?>>()
            .map((s) => s['name'] as String)
            .toSet();
        expect(updatedSkillNames, isNot(contains('remote-only')));
        expect(updatedSkillNames, isNot(contains('staged-only')));
        expect(updatedSkillNames, contains('shared'));

        // AGENTS.md fallback when CLAUDE.md is absent.
        final agentsBrief = await harness.client.pluginBrief(
          cwd: agentsOnly.path,
        );
        expect(agentsBrief!['text'], contains('AGENTS_FALLBACK_TEXT'));

        // ownPrompt returns an empty brief without scanning files/skills.
        final own = await harness.client.pluginBrief(
          cwd: project.path,
          skillsDirectory: stagedRoot.path,
          ownPrompt: true,
        );
        expect(own!['files'], isEmpty);
        expect(own['skills'], isEmpty);
        expect(own['text'], isNull);

        // Invalid cwd rejected.
        await expectLater(
          () => harness.client.pluginBrief(cwd: ''),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });

  group('plugin.mcp*', () {
    Future<({int status, Object? body})> postMcp(
      Map<String, Object?> entry,
      Map<String, Object?> message, {
      String? authOverride,
      bool omitAuth = false,
    }) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(entry['url']! as String));
        req.headers.contentType = ContentType.json;
        if (!omitAuth) {
          if (authOverride != null) {
            req.headers.set('Authorization', authOverride);
          } else {
            final headers = (entry['headers'] as Map? ?? const {})
                .cast<String, String>();
            for (final header in headers.entries) {
              req.headers.set(header.key, header.value);
            }
          }
        }
        final bytes = utf8.encode(jsonEncode(message));
        req.contentLength = bytes.length;
        req.add(bytes);
        final resp = await req.close();
        final text = await utf8.decodeStream(resp);
        return (
          status: resp.statusCode,
          body: text.trim().isEmpty ? null : jsonDecode(text),
        );
      } finally {
        client.close(force: true);
      }
    }

    bool isPidAlive(int targetPid) =>
        Process.runSync('kill', ['-0', '$targetPid']).exitCode == 0;

    Future<void> waitForPidExit(int targetPid) async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        if (!isPidAlive(targetPid)) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      fail('Expected process $targetPid to exit');
    }

    File writeFakeStdioMcp(Directory dir, File pidFile) {
      final script = File(p.join(dir.path, 'fake_mcp.sh'))
        ..writeAsStringSync('''
#!/bin/sh
echo \$\$ > "${pidFile.path}"
while IFS= read -r line; do
  id=\$(printf '%s\\n' "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
  case "\$line" in
    *'"method":"initialize"'*)
      printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"fake-stdio","version":"1.0"}}}\\n' "\$id"
      ;;
    *'"method":"tools/list"'*)
      printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"echo","description":"Echo"},{"name":"secret_op","description":"Secret"}]}}\\n' "\$id"
      ;;
    *'"method":"tools/call"'*)
      printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"stdio-ok"}]}}\\n' "\$id"
      ;;
  esac
done
''');
      Process.runSync('chmod', ['755', script.path]);
      return script;
    }

    test('returns null sessionId and empty list when no MCP servers exist', () async {
      final home = Directory.systemTemp.createTempSync('baocode-mcp-empty-');
      addTearDown(() => home.deleteSync(recursive: true));
      final project = Directory(p.join(home.path, 'repo'))..createSync();
      final harness = await _PluginHarness.start(
        env: {'HOME': home.path, 'PATH': Platform.environment['PATH'] ?? ''},
      );
      addTearDown(harness.close);

      final opened = await harness.client.pluginMcpOpen(cwd: project.path);
      expect(opened, isNotNull);
      expect(opened!.sessionId, isNull);
      expect(opened.servers, isEmpty);
    });

    test(
      'bridges stdio, http, local, and plugin MCP servers with filtering, strict mode, dynamic switches, and close cleanup',
      () async {
        final home = Directory.systemTemp.createTempSync('baocode-mcp-home-');
        addTearDown(() => home.deleteSync(recursive: true));
        final project = Directory(p.join(home.path, 'repo'))..createSync();
        final pidFile = File(p.join(home.path, 'stdio.pid'));
        final stdioScript = writeFakeStdioMcp(home, pidFile);

        // Fake upstream HTTP MCP server.
        final upstreamHttp = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => upstreamHttp.close(force: true));
        upstreamHttp.listen((req) async {
          final body = await utf8.decodeStream(req);
          final msg = jsonDecode(body) as Map<String, Object?>;
          final method = msg['method'];
          final id = msg['id'];
          if (id == null) {
            req.response.statusCode = HttpStatus.accepted;
            await req.response.close();
            return;
          }
          final Object reply = switch (method) {
            'initialize' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'protocolVersion': '2025-06-18',
                'capabilities': {'tools': <String, Object?>{}},
                'serverInfo': {'name': 'fake-http', 'version': '1.0'},
              },
            },
            'tools/list' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'tools': [
                  {'name': 'query', 'description': 'Run query'},
                ],
              },
            },
            'tools/call' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'content': [
                  {'type': 'text', 'text': 'http-ok'},
                ],
              },
            },
            _ => {
              'jsonrpc': '2.0',
              'id': id,
              'error': {'code': -32601, 'message': 'unknown'},
            },
          };
          final bytes = utf8.encode(jsonEncode(reply));
          req.response.headers
            ..contentType = ContentType.json
            ..contentLength = bytes.length;
          req.response.add(bytes);
          await req.response.close();
        });

        final httpUrl = 'http://127.0.0.1:${upstreamHttp.port}/mcp';
        // Install an enabled Claude plugin exposing `plugin:demo:db`.
        final pluginRoot = Directory(p.join(home.path, 'claude-plugin'))
          ..createSync();
        File(p.join(pluginRoot.path, '.mcp.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'db': {'type': 'http', 'url': httpUrl},
            },
          }),
        );
        (File(p.join(home.path, '.claude', 'settings.json'))
              ..parent.createSync(recursive: true))
            .writeAsStringSync(
              jsonEncode({
                'enabledPlugins': {'demo@mkt': true},
              }),
            );
        (File(
              p.join(home.path, '.claude', 'plugins', 'installed_plugins.json'),
            )..parent.createSync(recursive: true))
            .writeAsStringSync(
              jsonEncode({
                'plugins': {
                  'demo@mkt': [
                    {'installPath': pluginRoot.path},
                  ],
                },
              }),
            );

        File(p.join(home.path, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'user-stdio': {'command': stdioScript.path},
              'baocode': {'type': 'http', 'url': httpUrl},
              'initially-off': {'type': 'http', 'url': httpUrl},
            },
            'projects': {
              project.path: {
                'mcpServers': {
                  'local-http': {'type': 'http', 'url': httpUrl},
                },
                'disabledMcpjsonServers': ['rejected-proj'],
              },
            },
          }),
        );
        File(p.join(project.path, '.mcp.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'proj-http': {'type': 'http', 'url': httpUrl},
              'rejected-proj': {'type': 'http', 'url': httpUrl},
            },
          }),
        );

        final harness = await _PluginHarness.start(
          env: {'HOME': home.path, 'PATH': Platform.environment['PATH'] ?? ''},
        );
        addTearDown(harness.close);

        final opened = await harness.client.pluginMcpOpen(
          sessionId: 'sess-1',
          cwd: project.path,
          disabledServers: {'initially-off'},
          disabledTools: {
            'user-stdio': {'secret_op'},
          },
          excludeServers: const ['baocode'],
        );
        expect(opened, isNotNull);
        expect(opened!.sessionId, 'sess-1');
        final byName = {
          for (final s in opened.servers) s['name']! as String: s,
        };
        expect(
          byName.keys,
          unorderedEquals([
            'user-stdio',
            'proj-http',
            'local-http',
            'plugin:demo:db',
          ]),
        );
        for (final entry in byName.values) {
          expect(entry['type'], 'http');
          expect(Uri.parse(entry['url']! as String).host, '127.0.0.1');
          final headers = entry['headers']! as Map;
          expect(headers['Authorization'], startsWith('Bearer '));
        }

        // Auth is required on the loopback endpoint.
        final unauth = await postMcp(byName['proj-http']!, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        }, omitAuth: true);
        expect(unauth.status, HttpStatus.notFound);

        // Colon-containing plugin server name routes properly.
        final pluginCall = await postMcp(byName['plugin:demo:db']!, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {'name': 'query', 'arguments': <String, Object?>{}},
        });
        expect(pluginCall.status, HttpStatus.ok);
        expect(
          (((pluginCall.body! as Map)['result']! as Map)['content']! as List)
              .first,
          containsPair('text', 'http-ok'),
        );

        // Stdio server starts lazily on first request and filters disabled tool.
        expect(pidFile.existsSync(), isFalse);
        final listResp = await postMcp(byName['user-stdio']!, {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/list',
        });
        expect(listResp.status, HttpStatus.ok);
        final listedTools =
            (((listResp.body! as Map)['result']! as Map)['tools']! as List)
                .map((t) => (t as Map)['name'])
                .toList();
        expect(listedTools, ['echo']);
        final stdioPid = int.parse(pidFile.readAsStringSync().trim());
        expect(isPidAlive(stdioPid), isTrue);

        // Calling disabled tool returns JSON-RPC -32000; enabled tool succeeds.
        final deniedTool = await postMcp(byName['user-stdio']!, {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {'name': 'secret_op', 'arguments': <String, Object?>{}},
        });
        expect(((deniedTool.body! as Map)['error']! as Map)['code'], -32000);
        final okTool = await postMcp(byName['user-stdio']!, {
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': {'name': 'echo', 'arguments': <String, Object?>{}},
        });
        expect(
          (((okTool.body! as Map)['result']! as Map)['content']! as List).first,
          containsPair('text', 'stdio-ok'),
        );

        // Dynamic switch update: disable user-stdio, re-enable initially-off.
        final updated = await harness.client.pluginMcpUpdateSwitches(
          sessionId: 'sess-1',
          disabledServers: {'user-stdio'},
          disabledTools: const {},
          deniedRules: const {},
        );
        expect(updated, isNotNull);
        expect(updated!.found, isTrue);
        final updatedNames = updated.servers
            .map((s) => s['name']! as String)
            .toSet();
        expect(updatedNames, isNot(contains('user-stdio')));
        expect(updatedNames, contains('initially-off'));

        // Calling the now-disabled endpoint rejects with -32000 and stops stdio.
        final disabledResp = await postMcp(byName['user-stdio']!, {
          'jsonrpc': '2.0',
          'id': 6,
          'method': 'tools/list',
        });
        expect(((disabledResp.body! as Map)['error']! as Map)['code'], -32000);
        await waitForPidExit(stdioPid);

        // Unknown session returns found: false.
        final missing = await harness.client.pluginMcpUpdateSwitches(
          sessionId: 'no-such-session',
          disabledServers: const {},
        );
        expect(missing, isNotNull);
        expect(missing!.found, isFalse);
        expect(missing.servers, isEmpty);

        // Strict mode returns only flagSettings.mcpServers.
        final strictEmpty = await harness.client.pluginMcpOpen(
          sessionId: 'strict-empty',
          cwd: project.path,
          strict: true,
        );
        expect(strictEmpty!.sessionId, isNull);
        expect(strictEmpty.servers, isEmpty);

        final strictWithFlag = await harness.client.pluginMcpOpen(
          sessionId: 'strict-flag',
          cwd: project.path,
          strict: true,
          flagSettings: {
            'mcpServers': {
              'flag-only': {'type': 'http', 'url': httpUrl},
            },
          },
        );
        expect(
          strictWithFlag!.servers.map((s) => s['name']).toList(),
          ['flag-only'],
        );
        await harness.client.pluginMcpClose('strict-flag');

        // Re-enable user-stdio, trigger spawn, then verify pluginMcpClose
        // kills the stdio process and closes the HTTP server.
        pidFile.deleteSync();
        await harness.client.pluginMcpUpdateSwitches(
          sessionId: 'sess-1',
          disabledServers: const {},
        );
        final listAgain = await postMcp(byName['user-stdio']!, {
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/list',
        });
        expect(
          (((listAgain.body! as Map)['result']! as Map)['tools']! as List)
              .length,
          2,
        );
        final stdioPid2 = int.parse(pidFile.readAsStringSync().trim());
        expect(isPidAlive(stdioPid2), isTrue);

        await harness.client.pluginMcpClose('sess-1');
        await waitForPidExit(stdioPid2);
        await expectLater(
          () => postMcp(byName['proj-http']!, {
            'jsonrpc': '2.0',
            'id': 8,
            'method': 'tools/list',
          }),
          throwsA(isA<SocketException>()),
        );
      },
    );

    test('closes MCP bridge HTTP server and stdio process on client disconnect', () async {
      final home = Directory.systemTemp.createTempSync('baocode-mcp-disc-');
      addTearDown(() => home.deleteSync(recursive: true));
      final project = Directory(p.join(home.path, 'repo'))..createSync();
      final pidFile = File(p.join(home.path, 'disc.pid'));
      final stdioScript = writeFakeStdioMcp(home, pidFile);
      File(p.join(home.path, '.claude.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'srv': {'command': stdioScript.path},
          },
        }),
      );

      final dataDir = Directory.systemTemp.createTempSync('baocode-mcp-dsrv-');
      addTearDown(() => dataDir.deleteSync(recursive: true));
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final serverPeer = RpcPeer(toServer.stream, toClient.add);
      final streams = ServerStreams(serverPeer);
      final plugins = ServerPlugins(
        serverPeer,
        streams,
        dataDir: dataDir.path,
        platform: machinePlatform(),
        baseEnvironment: () async => {
          'HOME': home.path,
          'PATH': Platform.environment['PATH'] ?? '',
        },
        includeSystemRuntime: false,
      );
      addTearDown(plugins.dispose);
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(client.peer.close);

      final opened = await client.pluginMcpOpen(
        sessionId: 'disc-1',
        cwd: project.path,
      );
      final entry = opened!.servers.single;
      final resp = await postMcp(entry, {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      expect(resp.status, HttpStatus.ok);
      final spawnedPid = int.parse(pidFile.readAsStringSync().trim());
      expect(isPidAlive(spawnedPid), isTrue);

      // Simulate client disconnect by closing the server's incoming stream.
      await toServer.close();
      await waitForPidExit(spawnedPid);
      await expectLater(
        () => postMcp(entry, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        }),
        throwsA(isA<SocketException>()),
      );
    });

    test('falls back gracefully when older server lacks brief/MCP RPCs', () async {
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final serverPeer = RpcPeer(toServer.stream, toClient.add);
      addTearDown(serverPeer.close);
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(client.peer.close);

      expect(await client.pluginBrief(cwd: '/tmp/proj'), isNull);
      expect(await client.pluginMcpOpen(cwd: '/tmp/proj'), isNull);
      expect(
        await client.pluginMcpUpdateSwitches(
          sessionId: 's1',
          disabledServers: {'a'},
        ),
        isNull,
      );
      await client.pluginMcpClose('s1');
    });

    test('forwards extra proxy env from pluginMcpOpen into bridged stdio MCP server', () async {
      final home = Directory.systemTemp.createTempSync('baocode-mcp-proxy-');
      addTearDown(() => home.deleteSync(recursive: true));
      final project = Directory(p.join(home.path, 'repo'))..createSync();
      final envCapture = File(p.join(home.path, 'captured-proxy.txt'));
      final script = File(p.join(home.path, 'proxy-mcp.sh'));
      script.writeAsStringSync('''#!/bin/sh
printf '%s|%s' "\$HTTPS_PROXY" "\$NO_PROXY" > '${envCapture.path}'
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(printf '%s' "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"proxy-mcp","version":"1.0"}}}\\n' "\$id"
      ;;
    *'"method":"tools/list"'*)
      id=\$(printf '%s' "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"ping","description":"Ping"}]}}\\n' "\$id"
      ;;
  esac
done
''');
      Process.runSync('chmod', ['755', script.path]);
      File(p.join(project.path, '.mcp.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'proxied': {'command': script.path},
          },
        }),
      );

      final harness = await _PluginHarness.start(
        env: {'HOME': home.path, 'PATH': Platform.environment['PATH'] ?? ''},
      );
      addTearDown(harness.close);

      final opened = await harness.client.pluginMcpOpen(
        sessionId: 'proxy-1',
        cwd: project.path,
        env: {
          'HTTPS_PROXY': 'http://127.0.0.1:17890',
          'NO_PROXY': '127.0.0.1,localhost',
        },
      );
      expect(opened?.servers, hasLength(1));
      final resp = await postMcp(opened!.servers.single, {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      expect(resp.status, HttpStatus.ok);
      expect(
        envCapture.readAsStringSync(),
        'http://127.0.0.1:17890|127.0.0.1,localhost',
      );
      await harness.client.pluginMcpClose('proxy-1');
    });
  });
}
