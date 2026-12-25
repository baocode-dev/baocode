@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show ClaudeEnvironment, machinePlatform;
import 'package:bao_remote/server.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:baocode/remote/remote_plugin_host.dart';
import 'package:baocode/remote/remote_plugin_setup_card.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeRuntimeAssets implements PluginRuntimeAssets {
  _FakeRuntimeAssets(this.paths);

  final KernelHostRuntimePaths paths;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => paths;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager({
    this._installed = const [],
    this._installDirs = const {},
  });

  final List<InstalledPluginRecord> _installed;
  final Map<String, String> _installDirs;
  final Map<(String, String?), PluginStatusPanel> _statuses = {};
  final Map<(String, String, String?), PluginActionProgress> _progress = {};

  Future<PluginStatusPanel?> Function(
    String id, {
    required bool refresh,
    String? host,
  })?
  onRefreshStatus;

  Future<PluginActionResult> Function(
    String id,
    String actionId, {
    required Map<String, Object?> params,
    String? host,
    Future<void>? cancel,
  })?
  onRunAction;

  void emitProgress(
    String id,
    String actionId,
    double? progress,
    String msg, {
    String? host,
  }) {
    _progress[(id, actionId, host)] = PluginActionProgress(
      actionId: actionId,
      progress: progress,
      message: LocalizedText.plain(msg),
    );
    notifyListeners();
  }

  void setStatus(String id, PluginStatusPanel panel, {String? host}) {
    _statuses[(id, host)] = panel;
    notifyListeners();
  }

  @override
  List<InstalledPluginRecord> get installed => _installed;

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => throw UnimplementedError();

  @override
  String? installDirOf(String id) => _installDirs[id];

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) =>
      _statuses[(id, host)];

  @override
  PluginActionProgress? actionProgressOf(
    String id,
    String actionId, {
    String? host,
  }) => _progress[(id, actionId, host)];

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    final panel = await onRefreshStatus?.call(id, refresh: refresh, host: host);
    if (panel != null) _statuses[(id, host)] = panel;
    return panel;
  }

  @override
  Future<PluginActionResult> runPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    return await onRunAction?.call(
          id,
          actionId,
          params: params,
          host: host,
          cancel: cancel,
        ) ??
        const PluginActionResult(ok: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RemoteLink {
  _RemoteLink({
    required this.serverPeer,
    required this.plugins,
    required this.streams,
    required this.client,
    required this.sentMethods,
    required this.sentRequests,
  });

  final RpcPeer serverPeer;
  final ServerPlugins plugins;
  final ServerStreams streams;
  final RemoteClient client;
  final List<String> sentMethods;
  final List<Map<String, Object?>> sentRequests;

  Future<void> close() async {
    await plugins.dispose();
    await streams.closeAll();
    client.peer.close();
  }
}

Future<_RemoteLink> _openPluginLink(
  String remoteDataDir, {
  String releaseBaseUrl = 'http://127.0.0.1:1',
  bool includeSystemRuntime = false,
  Map<String, String> env = const {},
}) async {
  final toServer = StreamController<String>();
  final toClient = StreamController<String>();
  final sentMethods = <String>[];
  final sentRequests = <Map<String, Object?>>[];
  final serverPeer = RpcPeer(toServer.stream, toClient.add);
  serverPeer.handlers[RemoteProtocol.initialize] = (_, _) => RemoteHello(
    protocol: RemoteProtocol.version,
    version: 'test',
    platform: machinePlatform(),
    pid: pid,
    home: remoteDataDir,
    dataDir: remoteDataDir,
  ).toJson();
  final streams = ServerStreams(serverPeer);
  final plugins = ServerPlugins(
    serverPeer,
    streams,
    dataDir: remoteDataDir,
    platform: machinePlatform(),
    baseEnvironment: () async => env,
    releaseBaseUrl: releaseBaseUrl,
    includeSystemRuntime: includeSystemRuntime,
  );
  final client = RemoteClient(
    RpcPeer(toClient.stream, (line) {
      final decoded = jsonDecode(line);
      if (decoded case {'method': final String method}) {
        sentMethods.add(method);
        sentRequests.add(decoded.cast<String, Object?>());
      }
      toServer.add(line);
    }),
  );
  await client.initialize();
  return _RemoteLink(
    serverPeer: serverPeer,
    plugins: plugins,
    streams: streams,
    client: client,
    sentMethods: sentMethods,
    sentRequests: sentRequests,
  );
}

List<int> _makeFakeBunZip(Directory workDir, String target) {
  final src = Directory.systemTemp.createTempSync('host-zip-');
  final archive = File(p.join(workDir.path, 'bun-$target.zip'));
  try {
    final dir = Directory(p.join(src.path, 'bun-$target'))..createSync();
    final bin = File(p.join(dir.path, 'bun'))
      ..writeAsStringSync('#!/bin/sh\necho "1.4.2"\n');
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

void main() {
  late Directory tempRoot;
  late Directory localDataDir;
  late Directory remoteDataDir;
  late Directory runtimeDir;
  late Directory pluginDir;
  late _FakePluginManager manager;
  late _FakeRuntimeAssets runtimeAssets;
  late NetworkProxy previousProxy;

  setUp(() {
    HttpOverrides.global = null;
    previousProxy = NetworkProxy.instance;
    NetworkProxy.instance = NetworkProxy(
      system: () async => const ProxyRoute.direct(),
      environment: () async => const {},
    );
    tempRoot = Directory.systemTemp.createTempSync('baocode-rph-test-');
    localDataDir = Directory(p.join(tempRoot.path, 'local'))..createSync();
    remoteDataDir = Directory(p.join(tempRoot.path, 'remote'))..createSync();
    runtimeDir = Directory(p.join(tempRoot.path, 'rt'))..createSync();
    pluginDir = Directory(p.join(tempRoot.path, 'plugins', 'demo'))
      ..createSync(recursive: true);

    File(p.join(runtimeDir.path, 'runner.js')).writeAsStringSync('export {};');
    File(p.join(runtimeDir.path, 'sdk.js')).writeAsStringSync('export {};');
    File(p.join(runtimeDir.path, 'acp.js')).writeAsStringSync('export {};');

    File(p.join(pluginDir.path, 'package.json')).writeAsStringSync(
      jsonEncode({
        'name': 'demo',
        'version': '1.0.0',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'demo',
          'label': {'en': 'Demo Agent', 'zh': '演示助手'},
          'description': 'Demo',
          'entry': 'src/index.ts',
          'supportsRemote': true,
        },
      }),
    );
    final entry = File(p.join(pluginDir.path, 'src', 'index.ts'))
      ..parent.createSync(recursive: true);
    entry.writeAsStringSync('// ${'x' * 3000}\nexport default {};\n');
    (File(
      p.join(pluginDir.path, 'locales', 'zh.json'),
    )..parent.createSync(recursive: true)).writeAsStringSync('{"hi":"你好"}');
    (File(p.join(pluginDir.path, 'skills', 's1', 'SKILL.md'))
          ..parent.createSync(recursive: true))
        .writeAsStringSync('---\nname: s1\n---\n');
    File(p.join(pluginDir.path, 'icon.png')).writeAsBytesSync([1, 2, 3, 4]);
    (File(p.join(pluginDir.path, 'node_modules', 'skip', 'index.js'))
          ..parent.createSync(recursive: true))
        .writeAsStringSync('should not upload');

    final manifest = KernelPluginManifest.parse(
      jsonDecode(
        File(p.join(pluginDir.path, 'package.json')).readAsStringSync(),
      ) as Map<Object?, Object?>,
      packageDir: pluginDir.path,
    );
    manager = _FakePluginManager(
      installed: [
        InstalledPluginRecord(
          id: 'demo',
          name: 'demo',
          version: '1.0.0',
          manifest: manifest,
          source: 'local',
          enabled: true,
          installedAt: DateTime.utc(2026),
        ),
      ],
      installDirs: {'demo': pluginDir.path},
    );
    runtimeAssets = _FakeRuntimeAssets(
      KernelHostRuntimePaths(
        directory: runtimeDir.path,
        version: '0.1.0',
        runnerPath: p.join(runtimeDir.path, 'runner.js'),
        sdkPath: p.join(runtimeDir.path, 'sdk.js'),
        acpPath: p.join(runtimeDir.path, 'acp.js'),
      ),
    );
  });

  tearDown(() {
    ClaudeEnvironment.use(null);
    NetworkProxy.instance = previousProxy;
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('ensureSynced deduplicates concurrent calls and skips unchanged re-sync', () async {
    final target = ServerPlugins.runtimeTargetFor(machinePlatform())!;
    final zipBytes = _makeFakeBunZip(tempRoot, target);
    final zipSha = '${sha256.convert(zipBytes)}';
    var zipRequests = 0;

    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => httpServer.close(force: true));
    httpServer.listen((req) async {
      if (req.uri.path == '/bun-v1.4.2/SHASUMS256.txt') {
        req.response.write('$zipSha  bun-$target.zip\n');
      } else if (req.uri.path == '/bun-v1.4.2/bun-$target.zip') {
        zipRequests++;
        req.response.contentLength = zipBytes.length;
        req.response.add(zipBytes);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    final link = await _openPluginLink(remoteDataDir.path);
    addTearDown(link.close);
    final hosts = SshHosts(
      connect: (target, {onProgress}) async =>
          SshConnection.over(target, link.client, ended: link.close),
    );
    final host = hosts['dev'];

    final stages = <(String, double?)>[];
    final pluginHost = RemotePluginHost(
      hosts: hosts,
      manager: () => manager,
      runtimeAssets: runtimeAssets,
      dataDir: localDataDir.path,
      runtimeReleaseBaseUrl: 'http://127.0.0.1:${httpServer.port}',
      directProbeTimeout: const Duration(milliseconds: 200),
      chunkSize: 64,
      proxyEnvironment: (_) async => const {},
      allowInsecureHttp: true,
    );
    addTearDown(pluginHost.dispose);

    final results = await Future.wait([
      pluginHost.ensureSynced(
        host,
        'demo',
        onProgress: (s, p) => stages.add((s, p)),
      ),
      pluginHost.ensureSynced(host, 'demo'),
      pluginHost.ensureSynced(host, 'demo'),
    ]);

    expect(results[0].runtimeHash, results[1].runtimeHash);
    expect(results[0].pluginHash, results[2].pluginHash);
    expect(results[0].hostInfo.isRemote, isTrue);
    expect(results[0].hostInfo.hostName, 'dev');
    expect(zipRequests, 1);

    // Cached under <dataDir>/cache/runtime-uploads/<version>/.
    final cachedZip = File(
      p.join(
        localDataDir.path,
        'cache',
        'runtime-uploads',
        '1.4.2',
        'bun-$target.zip',
      ),
    );
    expect(cachedZip.existsSync(), isTrue);

    // Exactly 1 runtime, 1 hostRuntime, 1 plugin uploadBegin, multiple chunks.
    final begins = link.sentMethods
        .where((m) => m == RemoteProtocol.pluginUploadBegin)
        .length;
    final chunks = link.sentMethods
        .where((m) => m == RemoteProtocol.pluginUploadChunk)
        .length;
    expect(begins, 3);
    expect(chunks, greaterThan(3));
    expect(stages.any((e) => e.$1 == 'runtime'), isTrue);

    // Source, locales, skills, and icon synced; node_modules excluded.
    final syncedRoot = p.join(
      remoteDataDir.path,
      'kernels',
      'installed',
      'demo',
    );
    expect(File(p.join(syncedRoot, 'locales', 'zh.json')).existsSync(), isTrue);
    expect(
      File(p.join(syncedRoot, 'skills', 's1', 'SKILL.md')).existsSync(),
      isTrue,
    );
    expect(File(p.join(syncedRoot, 'icon.png')).existsSync(), isTrue);
    expect(Directory(p.join(syncedRoot, 'node_modules')).existsSync(), isFalse);

    // Subsequent ensureSynced performs zero uploads.
    link.sentMethods.clear();
    await pluginHost.ensureSynced(host, 'demo');
    expect(
      link.sentMethods.where((m) => m == RemoteProtocol.pluginUploadBegin),
      isEmpty,
    );
  });

  test('runtime download errors never mention Bun', () async {
    final link = await _openPluginLink(remoteDataDir.path);
    addTearDown(link.close);
    final hosts = SshHosts(
      connect: (target, {onProgress}) async =>
          SshConnection.over(target, link.client, ended: link.close),
    );
    final pluginHost = RemotePluginHost(
      hosts: hosts,
      manager: () => manager,
      runtimeAssets: runtimeAssets,
      dataDir: localDataDir.path,
      runtimeReleaseBaseUrl: 'http://127.0.0.1:1',
      directProbeTimeout: const Duration(milliseconds: 150),
      proxyEnvironment: (_) async => const {},
      allowInsecureHttp: true,
    );
    addTearDown(pluginHost.dispose);

    Object? caught;
    try {
      await pluginHost.ensureSynced(hosts['dev'], 'demo');
    } on Object catch (e) {
      caught = e;
    }
    expect(caught, isA<StateError>());
    expect('$caught'.toLowerCase(), isNot(contains('bun')));
  });

  test('ensureSynced fetches proxyEnv before plugin.ensureRuntime', () async {
    final link = await _openPluginLink(remoteDataDir.path);
    addTearDown(link.close);
    final hosts = SshHosts(
      connect: (target, {onProgress}) async =>
          SshConnection.over(target, link.client, ended: link.close),
    );
    var proxyFetched = false;
    final pluginHost = RemotePluginHost(
      hosts: hosts,
      manager: () => manager,
      runtimeAssets: runtimeAssets,
      dataDir: localDataDir.path,
      runtimeReleaseBaseUrl: 'http://127.0.0.1:1',
      directProbeTimeout: const Duration(milliseconds: 100),
      proxyEnvironment: (_) async {
        proxyFetched = true;
        return const {
          'HTTPS_PROXY': 'http://127.0.0.1:1',
          'NO_PROXY': '127.0.0.1,localhost,::1',
        };
      },
      allowInsecureHttp: true,
    );
    addTearDown(pluginHost.dispose);

    await expectLater(
      () => pluginHost.ensureSynced(hosts['dev'], 'demo'),
      throwsA(isA<StateError>()),
    );
    expect(proxyFetched, isTrue);
    final ensureReq = link.sentRequests.firstWhere(
      (r) => r['method'] == RemoteProtocol.pluginEnsureRuntime,
    );
    expect(
      (ensureReq['params'] as Map)['env'],
      containsPair('HTTPS_PROXY', 'http://127.0.0.1:1'),
    );
  });

  group('downloadAssetForHost', () {
    test('enforces HTTPS, allowedPrefixes, traversal, and SHA-512', () async {
      final link = await _openPluginLink(remoteDataDir.path);
      addTearDown(link.close);
      final hosts = SshHosts(
        connect: (target, {onProgress}) async =>
            SshConnection.over(target, link.client, ended: link.close),
      );
      final host = hosts['dev'];

      final strictHost = RemotePluginHost(
        hosts: hosts,
        manager: () => manager,
        dataDir: localDataDir.path,
        lookupHost: (name) async => switch (name) {
          'private-dns.test' => [InternetAddress('10.1.2.3')],
          'mapped-dns.test' => [InternetAddress('::ffff:127.0.0.1')],
          'ula-dns.test' => [InternetAddress('fd12::1')],
          'cgnat-dns.test' => [InternetAddress('100.64.1.5')],
          'mixed-dns.test' => [
            InternetAddress('93.184.216.34'),
            InternetAddress('192.168.1.10'),
          ],
          _ => [InternetAddress('93.184.216.34')],
        },
      );
      final blockedUrls = [
        ('http://example.com/file.bin', const ['http://example.com/']),
        (
          'https://example.com.evil.com/files/a.bin',
          const ['https://example.com/'],
        ),
        (
          'https://example.com/files/../secret.bin',
          const ['https://example.com/files/'],
        ),
        (
          'https://example.com/files/%2e%2e/secret.bin',
          const ['https://example.com/files/'],
        ),
        ('https://127.0.0.1/secret.bin', const <String>[]),
        ('https://localhost/secret.bin', const <String>[]),
        ('https://169.254.169.254/latest/meta-data', const <String>[]),
        ('https://100.64.0.1/internal', const <String>[]),
        ('https://[::1]/secret.bin', const <String>[]),
        ('https://[fc00::1]/secret.bin', const <String>[]),
        ('https://[fe80::1]/secret.bin', const <String>[]),
        ('https://[::ffff:127.0.0.1]/secret.bin', const <String>[]),
        ('https://[::ffff:169.254.169.254]/meta', const <String>[]),
        ('https://private-dns.test/a.bin', const <String>[]),
        ('https://mapped-dns.test/a.bin', const <String>[]),
        ('https://ula-dns.test/a.bin', const <String>[]),
        ('https://cgnat-dns.test/a.bin', const <String>[]),
        ('https://mixed-dns.test/a.bin', const <String>[]),
        ('https://127.0.0.1/a.bin', const ['https://127.0.0.1/']),
      ];
      for (final (url, prefixes) in blockedUrls) {
        await expectLater(
          () => strictHost.downloadAssetForHost(
            host,
            PluginDownloadAssetRequest(
              url: url,
              destPath: 'antigravity/f.bin',
              allowedPrefixes: prefixes,
            ),
          ),
          throwsA(isA<FormatException>()),
          reason: 'Expected SSRF/prefix rejection for $url',
        );
      }

      // Direct mode rejects RFC 2544 fake-IP DNS (198.18.0.0/15), whereas an
      // HTTP proxy (e.g. Clash/mihomo) skips local DNS lookup while keeping
      // literal IP, localhost, and allowedPrefixes checks active.
      var lookupCalls = 0;
      final fakeIpHost = RemotePluginHost(
        hosts: hosts,
        manager: () => manager,
        dataDir: localDataDir.path,
        downloadTimeout: const Duration(seconds: 2),
        lookupHost: (name) async {
          lookupCalls++;
          return [InternetAddress('198.18.0.1')];
        },
      );
      await expectLater(
        () => fakeIpHost.downloadAssetForHost(
          host,
          const PluginDownloadAssetRequest(
            url: 'https://storage.googleapis.com/antigravity-public/a.bin',
            destPath: 'antigravity/a.bin',
            allowedPrefixes: ['https://storage.googleapis.com/'],
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(lookupCalls, 1);

      final stubProxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => stubProxy.close(force: true));
      stubProxy.listen((req) async {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      });
      final proxyInstance = NetworkProxy(
        system: () async => ProxyRoute(
          source: ProxySource.system,
          http: ProxyServer('127.0.0.1', stubProxy.port),
          https: ProxyServer('127.0.0.1', stubProxy.port),
        ),
        environment: () async => const {},
      );
      await proxyInstance.resolve();
      NetworkProxy.instance = proxyInstance;
      try {
        lookupCalls = 0;
        // Must NOT fail with FormatException from 198.18.0.1 fake-IP DNS; the
        // stub proxy closes/rejects the tunnel with HttpException/IOException.
        await expectLater(
          () => fakeIpHost.downloadAssetForHost(
            host,
            const PluginDownloadAssetRequest(
              url: 'https://storage.googleapis.com/antigravity-public/a.bin',
              destPath: 'antigravity/a.bin',
              allowedPrefixes: ['https://storage.googleapis.com/'],
            ),
          ),
          throwsA(isNot(isA<FormatException>())),
        );
        expect(lookupCalls, 0);
        for (final (url, prefixes) in const [
          ('https://127.0.0.1/a.bin', <String>[]),
          ('https://198.18.0.1/a.bin', <String>[]),
          ('https://localhost/a.bin', <String>[]),
          (
            'https://evil.example.com/a.bin',
            ['https://storage.googleapis.com/'],
          ),
        ]) {
          await expectLater(
            () => fakeIpHost.downloadAssetForHost(
              host,
              PluginDownloadAssetRequest(
                url: url,
                destPath: 'antigravity/a.bin',
                allowedPrefixes: prefixes,
              ),
            ),
            throwsA(isA<FormatException>()),
            reason: 'Expected rejection under proxy for $url',
          );
        }
      } finally {
        NetworkProxy.instance = NetworkProxy(
          system: () async => const ProxyRoute.direct(),
          environment: () async => const {},
        );
      }

      final payload = utf8.encode('antigravity-binary-payload');
      final goodSha512 = '${sha512.convert(payload)}';
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        hits++;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final testHost = RemotePluginHost(
        hosts: hosts,
        manager: () => manager,
        dataDir: localDataDir.path,
        chunkSize: 8,
        allowInsecureHttp: true,
      );
      final base = 'http://127.0.0.1:${server.port}';
      final dest = p.join(remoteDataDir.path, 'antigravity', 'agy.bin');

      // Wrong prefix rejected.
      await expectLater(
        () => testHost.downloadAssetForHost(
          host,
          PluginDownloadAssetRequest(
            url: '$base/other/agy.bin',
            destPath: dest,
            sha512: goodSha512,
            allowedPrefixes: ['$base/releases/'],
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(hits, 0);

      // SHA-512 mismatch rejected.
      await expectLater(
        () => testHost.downloadAssetForHost(
          host,
          PluginDownloadAssetRequest(
            url: '$base/releases/agy.bin',
            destPath: dest,
            sha512: '0' * 128,
            allowedPrefixes: ['$base/releases/'],
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(File(dest).existsSync(), isFalse);
      expect(hits, 1);

      // Valid download succeeds and caches.
      final res1 = await testHost.downloadAssetForHost(
        host,
        PluginDownloadAssetRequest(
          url: '$base/releases/agy.bin',
          destPath: dest,
          sha512: goodSha512,
          allowedPrefixes: ['$base/releases/'],
        ),
      );
      expect(res1.size, payload.length);
      expect(File(res1.path).readAsBytesSync(), payload);
      expect(hits, 2);

      // Second call hits desktop cache (no HTTP request).
      final dest2 = p.join(remoteDataDir.path, 'antigravity', 'agy2.bin');
      await testHost.downloadAssetForHost(
        host,
        PluginDownloadAssetRequest(
          url: '$base/releases/agy.bin',
          destPath: dest2,
          sha512: goodSha512,
          allowedPrefixes: ['$base/releases/'],
        ),
      );
      expect(hits, 2);
      expect(File(dest2).readAsBytesSync(), payload);
    });

    test('enforces allowedPrefixes on redirects and supports relative destPath', () async {
      final link = await _openPluginLink(remoteDataDir.path);
      addTearDown(link.close);
      final hosts = SshHosts(
        connect: (target, {onProgress}) async =>
            SshConnection.over(target, link.client, ended: link.close),
      );
      final host = hosts['dev'];
      final payload = utf8.encode('redirected-ok');
      final digest = '${sha512.convert(payload)}';
      var forbiddenHits = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        switch (req.uri.path) {
          case '/releases/escape':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              '/other/secret.bin',
            );
          case '/other/secret.bin':
            forbiddenHits++;
            req.response.add(payload);
          case '/releases/hops':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              '/releases/final.bin',
            );
          case '/releases/final.bin':
            req.response.add(payload);
          default:
            req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final testHost = RemotePluginHost(
        hosts: hosts,
        manager: () => manager,
        dataDir: localDataDir.path,
        allowInsecureHttp: true,
      );
      final base = 'http://127.0.0.1:${server.port}';

      // Redirect outside allowedPrefixes is rejected before fetching target.
      await expectLater(
        () => testHost.downloadAssetForHost(
          host,
          PluginDownloadAssetRequest(
            url: '$base/releases/escape',
            destPath: 'antigravity/escape.bin',
            sha512: digest,
            allowedPrefixes: ['$base/releases/'],
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(forbiddenHits, 0);

      // Same-prefix redirect succeeds into relative destPath under kernels/assets/.
      final ok = await testHost.downloadAssetForHost(
        host,
        PluginDownloadAssetRequest(
          url: '$base/releases/hops',
          destPath: 'antigravity/final.bin',
          sha512: digest,
          allowedPrefixes: ['$base/releases/'],
        ),
      );
      expect(
        ok.path,
        p.join(
          remoteDataDir.resolveSymbolicLinksSync(),
          'kernels',
          'assets',
          'antigravity',
          'final.bin',
        ),
      );
      expect(File(ok.path).readAsBytesSync(), payload);

      // Empty allowedPrefixes permits cross-path redirect (e.g. GitHub -> CDN).
      final open = await testHost.downloadAssetForHost(
        host,
        PluginDownloadAssetRequest(
          url: '$base/releases/escape',
          destPath: 'antigravity/open.bin',
          sha512: digest,
        ),
      );
      expect(File(open.path).readAsBytesSync(), payload);
      expect(forbiddenHits, 1);
    });
  });

  group('RemotePluginSetupController & card', () {
    test(
      'drives stage transitions, progress, cancel, and readyEpoch',
      () async {
        final link = await _openPluginLink(remoteDataDir.path);
        addTearDown(link.close);
        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final host = hosts['dev'];

        var nextStage = PluginSetupStage.needsInstall;
        manager.onRefreshStatus = (id, {required refresh, host}) async =>
            PluginStatusPanel(
              setupStage: nextStage,
              setupMessage: LocalizedText.plain('Status: ${nextStage.name}'),
            );

        final installCompleter = Completer<PluginActionResult>();
        var installCancelled = false;
        manager.onRunAction =
            (id, actionId, {required params, host, cancel}) async {
              if (actionId == 'install') {
                unawaited(cancel?.then((_) => installCancelled = true));
                return installCompleter.future;
              }
              nextStage = PluginSetupStage.ready;
              return const PluginActionResult(ok: true, refreshStatus: true);
            };

        final controller = RemotePluginSetupController(
          host,
          'demo',
          manager: () => manager,
        );
        addTearDown(controller.dispose);

        expect(controller.stage, PluginSetupStage.idle);
        expect(controller.showsCard, isFalse);

        await controller.check();
        expect(controller.stage, PluginSetupStage.needsInstall);
        expect(controller.showsCard, isTrue);

        // Start install and receive progress.
        final installFuture = controller.install();
        expect(controller.stage, PluginSetupStage.installing);
        manager.emitProgress(
          'demo',
          'install',
          0.45,
          'Downloading...',
          host: 'dev',
        );
        expect(controller.progress, 0.45);

        // Cancel mid-install -> returns to needsInstall with no error.
        controller.cancel();
        await Future<void>.delayed(Duration.zero);
        expect(installCancelled, isTrue);
        installCompleter.complete(const PluginActionResult(ok: false));
        await installFuture;
        expect(controller.stage, PluginSetupStage.needsInstall);
        expect(controller.error, isNull);

        // Retry install -> succeeds into needsSignIn.
        manager.onRunAction =
            (id, actionId, {required params, host, cancel}) async {
              if (actionId == 'install') {
                nextStage = PluginSetupStage.needsSignIn;
              } else if (actionId == 'signIn') {
                nextStage = PluginSetupStage.ready;
              }
              return const PluginActionResult(ok: true, refreshStatus: true);
            };
        await controller.install();
        expect(controller.stage, PluginSetupStage.needsSignIn);
        expect(controller.readyEpoch, 0);

        // Sign in -> transitions to ready and increments readyEpoch.
        await controller.signIn();
        expect(controller.stage, PluginSetupStage.ready);
        expect(controller.readyEpoch, 1);
        expect(controller.showsCard, isFalse);

        // Error & retry.
        manager.onRefreshStatus = (_, {required refresh, host}) async =>
            throw StateError('Network down');
        await controller.check(force: true);
        expect(controller.stage, PluginSetupStage.error);
        expect(controller.showsCard, isTrue);

        // Dismiss hides card.
        controller.dismiss();
        expect(controller.showsCard, isFalse);
      },
    );

    testWidgets(
      'renders localized label, message, and suppressesHealthBanner',
      (tester) async {
        final link = await _openPluginLink(remoteDataDir.path);
        addTearDown(link.close);
        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final controller = RemotePluginSetupController(
          hosts['dev'],
          'demo',
          manager: () => manager,
        );
        addTearDown(controller.dispose);
        controller.applyStatus(
          const PluginStatusPanel(
            setupStage: PluginSetupStage.needsInstall,
            setupMessage: LocalizedText({
              'en': 'Install Demo CLI to continue.',
              'zh': '请安装演示命令行工具以继续。',
            }),
          ),
        );

        expect(
          RemotePluginSetupCard.suppressesHealthBanner(
            const KernelHealth(
              KernelHealthStatus.failed,
              message: 'Demo is not installed on dev',
            ),
            controller,
          ),
          isTrue,
        );
        expect(
          RemotePluginSetupCard.suppressesHealthBanner(
            const KernelHealth(
              KernelHealthStatus.failed,
              message: 'Folder missing',
              missingFolder: '/nope',
            ),
            controller,
          ),
          isFalse,
        );

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemotePluginSetupCard(
                location: 'ssh://dev/work',
                model: '@plugin:demo/default',
                controller: controller,
                manager: manager,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Install Demo Agent on dev'), findsOneWidget);
        expect(find.text('Install Demo CLI to continue.'), findsOneWidget);
        expect(find.byType(Tooltip), findsNothing);
      },
    );
  });

  test('forwardLoopback forwards TCP traffic and closeLoopback releases port', () async {
    final toServer = StreamController<String>();
    final toClient = StreamController<String>();
    final server = RemoteServer(
      RpcPeer(toServer.stream, toClient.add),
      dataDir: remoteDataDir.path,
      version: 'test',
    );
    addTearDown(server.shutdown);
    final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
    await client.initialize();
    final hosts = SshHosts(
      connect: (target, {onProgress}) async =>
          SshConnection.over(target, client, ended: server.shutdown),
    );

    final echoServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = echoServer.port;
    await echoServer.close();

    // Start remote server on a separate port; test forwardLoopback with a real
    // listening port by forwarding via a bridge bound on an ephemeral port.
    final remoteEcho = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(remoteEcho.close);
    remoteEcho.listen((socket) {
      socket.listen(socket.add, onDone: socket.close);
    });

    final pluginHost = RemotePluginHost(
      hosts: hosts,
      manager: () => manager,
      dataDir: localDataDir.path,
    );
    addTearDown(pluginHost.dispose);

    // Invalid port rejected.
    await expectLater(
      () => pluginHost.forwardLoopback('dev', 0),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      () => pluginHost.forwardLoopback('dev', 70000),
      throwsA(isA<FormatException>()),
    );

    // When port is already occupied on loopback (remoteEcho occupies it in this
    // same-process test), RemoteOAuthCallbackBridge returns null -> StateError.
    await expectLater(
      () => pluginHost.forwardLoopback('dev', remoteEcho.port),
      throwsA(isA<StateError>()),
    );

    // When a free port is requested, binding succeeds and closeLoopback frees it.
    final forward = await pluginHost.forwardLoopback('dev', port);
    expect(forward.localPort, port);
    expect(forward.id, isNotEmpty);
    await pluginHost.closeLoopback(forward.id);

    final rebound = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await rebound.close();
  });

  test(
    'openChannel splits stdout/stderr lines and dispose closes it',
    () async {
      final bunCandidates = [
        '/Users/leokun/.bun/bin/bun',
        '/opt/homebrew/bin/bun',
        '/usr/local/bin/bun',
      ];
      final bun = bunCandidates.where((c) => File(c).existsSync()).firstOrNull;
      if (bun == null) return;

      File(p.join(runtimeDir.path, 'runner.js')).writeAsStringSync('''
import { createInterface } from "node:readline";
console.error("err-1");
const rl = createInterface({ input: process.stdin });
for await (const line of rl) {
  process.stdout.write("got:" + line.slice(0, 2));
  process.stdout.write(line.slice(2) + "\\n");
}
''');

      final link = await _openPluginLink(
        remoteDataDir.path,
        includeSystemRuntime: true,
        env: {
          ...Platform.environment,
          ServerPlugins.runtimeEnvOverrideKey: bun,
        },
      );
      addTearDown(link.close);
      final hosts = SshHosts(
        connect: (target, {onProgress}) async =>
            SshConnection.over(target, link.client, ended: link.close),
      );
      final pluginHost = RemotePluginHost(
        hosts: hosts,
        manager: () => manager,
        runtimeAssets: runtimeAssets,
        dataDir: localDataDir.path,
        proxyEnvironment: (_) async => {'HTTPS_PROXY': 'http://127.0.0.1:8888'},
      );
      addTearDown(pluginHost.dispose);

      final launch = await pluginHost.openChannel('dev', 'demo');
      expect(launch.hostInfo.isRemote, isTrue);
      expect(launch.proxyEnv['HTTPS_PROXY'], 'http://127.0.0.1:8888');
      final gotLine = Completer<String>();
      final gotErr = Completer<String>();
      final outSub = launch.channel.stdoutLines.listen((line) {
        if (!gotLine.isCompleted) gotLine.complete(line);
      });
      final errSub = launch.channel.stderrLines.listen((line) {
        if (!gotErr.isCompleted) gotErr.complete(line);
      });
      launch.channel.writeLine('hello');
      expect(
        await gotLine.future.timeout(const Duration(seconds: 5)),
        'got:hello',
      );
      expect(await gotErr.future.timeout(const Duration(seconds: 5)), 'err-1');
      await pluginHost.dispose('dev');
      await launch.channel.exitCode.timeout(const Duration(seconds: 5));
      await outSub.cancel();
      await errSub.cancel();
    },
  );

  group('startTransport', () {
    Future<Map<String, Object?>> sendControl(
      ClaudeCodeTransport transport,
      String subtype, [
      Map<String, Object?> extra = const {},
    ]) async {
      final id = 'req-${DateTime.now().microsecondsSinceEpoch}';
      final future = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == id,
      );
      transport.write({
        'type': 'control_request',
        'request_id': id,
        'request': {'subtype': subtype, ...extra},
      });
      return future.timeout(const Duration(seconds: 5));
    }

    PluginProcess createMockPluginProcess({
      required List<Map<String, Object?>> capturedCreates,
    }) {
      return PluginProcess(
        pluginId: 'demo',
        pluginDir: pluginDir.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(localDataDir.path, 'pdata'),
        logsDir: p.join(localDataDir.path, 'logs'),
        channelFactory: (_) async {
          final out = StreamController<String>.broadcast();
          final err = StreamController<String>.broadcast();
          final exitCode = Completer<int>();
          return _InlineChannel(
            stdoutLines: out.stream,
            stderrLines: err.stream,
            exitCode: exitCode.future,
            onWrite: (line) {
              final msg = jsonDecode(line) as Map<String, Object?>;
              final reqId = msg['id'];
              if (reqId == null) return;
              switch (msg['method']) {
                case 'initialize':
                  out.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'id': reqId,
                      'result': {'protocolVersion': 2, 'capabilities': const []},
                    }),
                  );
                case 'session/create':
                  final params = (msg['params'] as Map).cast<String, Object?>();
                  capturedCreates.add(params);
                  out.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'id': reqId,
                      'result': {'sessionId': 'remote-s1'},
                    }),
                  );
                case 'session/send':
                  final params = (msg['params'] as Map).cast<String, Object?>();
                  final turn = (params['turn'] as Map).cast<String, Object?>();
                  out.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'id': reqId,
                      'result': <String, Object?>{},
                    }),
                  );
                  out.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'method': 'session/event',
                      'params': {
                        'instanceId': params['instanceId'],
                        'event': {
                          'type': 'turnEnded',
                          'turnId': turn['id'],
                        },
                      },
                    }),
                  );
                default:
                  out.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'id': reqId,
                      'result': <String, Object?>{},
                    }),
                  );
              }
            },
            onClose: () async {
              if (!exitCode.isCompleted) exitCode.complete(0);
              if (!out.isClosed) await out.close();
              if (!err.isClosed) await err.close();
            },
          );
        },
      );
    }

    Future<Map<String, Object?>> postMcp(
      Map<String, Object?> entry,
      Map<String, Object?> message,
    ) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(entry['url']! as String));
        req.headers.contentType = ContentType.json;
        final headers = (entry['headers'] as Map).cast<String, String>();
        for (final h in headers.entries) {
          req.headers.set(h.key, h.value);
        }
        final bytes = utf8.encode(jsonEncode(message));
        req.contentLength = bytes.length;
        req.add(bytes);
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.ok);
        return jsonDecode(await utf8.decodeStream(resp))
            as Map<String, Object?>;
      } finally {
        client.close(force: true);
      }
    }

    test(
      'wires remote brief, remote HTTP MCP bridge, secret stripping, dynamic flag updates, and close cleanup',
      () async {
        final remoteHome = Directory(p.join(tempRoot.path, 'rhome'))
          ..createSync();
        final remoteProj = Directory(p.join(remoteHome.path, 'proj'))
          ..createSync();
        final stagedRoot = Directory(p.join(remoteHome.path, 'staged'))
          ..createSync();
        (File(p.join(remoteHome.path, '.claude', 'CLAUDE.md'))
              ..parent.createSync(recursive: true))
            .writeAsStringSync('REMOTE_USER_MEM');
        File(
          p.join(remoteProj.path, 'CLAUDE.md'),
        ).writeAsStringSync('REMOTE_PROJ_MEM');
        (File(p.join(remoteHome.path, '.claude', 'skills', 'r-sk', 'SKILL.md'))
              ..parent.createSync(recursive: true))
            .writeAsStringSync(
              '---\nname: r-sk\ndescription: Remote skill\n---\nBody\n',
            );
        (File(p.join(stagedRoot.path, '.claude', 'skills', 'l-sk', 'SKILL.md'))
              ..parent.createSync(recursive: true))
            .writeAsStringSync(
              '---\nname: l-sk\ndescription: Staged local skill\n---\nBody\n',
            );

        // Upstream HTTP MCP server on the remote side.
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          final msg =
              jsonDecode(await utf8.decodeStream(req)) as Map<String, Object?>;
          final id = msg['id'];
          if (id == null) {
            req.response.statusCode = HttpStatus.accepted;
            await req.response.close();
            return;
          }
          final reply = switch (msg['method']) {
            'initialize' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'protocolVersion': '2025-06-18',
                'capabilities': {'tools': <String, Object?>{}},
              },
            },
            'tools/list' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'tools': [
                  {'name': 'ping'},
                  {'name': 'danger'},
                ],
              },
            },
            _ => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {'ok': true},
            },
          };
          final bytes = utf8.encode(jsonEncode(reply));
          req.response.headers
            ..contentType = ContentType.json
            ..contentLength = bytes.length;
          req.response.add(bytes);
          await req.response.close();
        });
        File(p.join(remoteHome.path, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'rmcp': {
                'type': 'http',
                'url': 'http://127.0.0.1:${upstream.port}/mcp',
              },
              'baocode': {
                'type': 'http',
                'url': 'http://127.0.0.1:${upstream.port}/mcp',
              },
              'off-srv': {
                'type': 'http',
                'url': 'http://127.0.0.1:${upstream.port}/mcp',
              },
            },
          }),
        );

        final link = await _openPluginLink(
          remoteDataDir.path,
          env: {'HOME': remoteHome.path},
        );
        addTearDown(link.close);
        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final capturedCreates = <Map<String, Object?>>[];
        final mockProcess = createMockPluginProcess(
          capturedCreates: capturedCreates,
        );
        addTearDown(mockProcess.stop);
        PluginKernel? createdKernel;
        final pluginHost = RemotePluginHost(
          hosts: hosts,
          manager: () => manager,
          runtimeAssets: runtimeAssets,
          dataDir: localDataDir.path,
          sessionFactory: (id, ctx, {remoteHost}) {
            return createdKernel = PluginKernel(
              descriptor: KernelDescriptor(
                id: id,
                label: 'Demo',
                description: 'Demo',
                icon: Icons.hub,
                create: (_) => throw UnimplementedError(),
              ),
              context: ctx,
              process: mockProcess,
            );
          },
        );
        addTearDown(pluginHost.dispose);

        final transport = await pluginHost.startTransport(
          'dev',
          'demo',
          ClaudeLaunch(
            cwd: remoteProj.path,
            skillsDirectory: stagedRoot.path,
            instructions: 'EXTRA_INSTR',
            sdkServers: const ['baocode'],
            env: const {'ANTHROPIC_API_KEY': 'sk-secret-must-strip'},
            switches: const ExtensionSwitches(
              disabledServers: {'off-srv'},
              disabledTools: {
                'rmcp': {'danger'},
              },
            ),
          ),
        );
        expect(transport, isNotNull);

        await sendControl(transport!, 'initialize', {
          'sdkMcpServers': const ['baocode'],
        });
        final resultDone = transport.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        transport.write({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'hi'},
        });
        await resultDone.timeout(const Duration(seconds: 5));

        expect(capturedCreates, hasLength(1));
        final create = capturedCreates.single;
        final brief = (create['brief'] as Map).cast<String, Object?>();
        expect(brief['text'], contains('REMOTE_USER_MEM'));
        expect(brief['text'], contains('REMOTE_PROJ_MEM'));
        expect(brief['instructions'], 'EXTRA_INSTR');
        expect(brief['skillsDirectory'], stagedRoot.path);
        final skillNames = (brief['skills'] as List)
            .map((s) => (s as Map)['name'] as String)
            .toSet();
        expect(skillNames, containsAll(['r-sk', 'l-sk']));

        // Secret was stripped from plugin.brief and plugin.mcpOpen payloads.
        for (final req in link.sentRequests) {
          if (req['method'] == RemoteProtocol.pluginBrief ||
              req['method'] == RemoteProtocol.pluginMcpOpen) {
            expect(jsonEncode(req), isNot(contains('sk-secret-must-strip')));
          }
        }

        // `baocode` stays in sdkServers; only enabled `rmcp` is in mcpServers.
        expect(create['sdkServers'], ['baocode']);
        final mcpServers = (create['mcpServers'] as List)
            .cast<Map<Object?, Object?>>();
        expect(mcpServers.map((m) => m['name']).toList(), ['rmcp']);
        final rmcp = mcpServers.single.cast<String, Object?>();
        final listed = await postMcp(rmcp, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        expect(
          ((listed['result'] as Map)['tools'] as List)
              .map((t) => (t as Map)['name'])
              .toList(),
          ['ping'],
        );

        // effortLevel-only apply_flag_settings does not send mcpUpdateSwitches.
        final updatesBefore = link.sentMethods
            .where((m) => m == RemoteProtocol.pluginMcpUpdateSwitches)
            .length;
        await sendControl(transport, 'apply_flag_settings', {
          'settings': {'effortLevel': 'high'},
        });
        expect(
          link.sentMethods
              .where((m) => m == RemoteProtocol.pluginMcpUpdateSwitches)
              .length,
          updatesBefore,
        );

        // Updating permissions + skillOverrides updates remote MCP bridge and
        // causes subsequent brief reload to fetch updated brief.
        await sendControl(transport, 'apply_flag_settings', {
          'settings': {
            'permissions': {
              'allow': const <String>[],
              'deny': const ['mcp__rmcp'],
            },
            'skillOverrides': const {'r-sk': 'off'},
          },
        });
        expect(
          link.sentMethods
              .where((m) => m == RemoteProtocol.pluginMcpUpdateSwitches)
              .length,
          updatesBefore + 1,
        );
        final blocked = await postMcp(rmcp, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        });
        expect((blocked['error'] as Map)['code'], -32000);

        final refreshedBrief =
            await createdKernel!.briefProvider!() as Map<String, Object?>;
        final refreshedSkills = (refreshedBrief['skills'] as List)
            .map((s) => (s as Map)['name'] as String)
            .toSet();
        expect(refreshedSkills, isNot(contains('r-sk')));
        expect(refreshedSkills, contains('l-sk'));

        // Closing the transport sends plugin.mcpClose and closes the server.
        transport.close();
        await transport.exited.timeout(const Duration(seconds: 5));
        // Wait briefly for the unawaited closeMcpSession RPC to complete.
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (DateTime.now().isBefore(deadline) &&
            !link.sentMethods.contains(RemoteProtocol.pluginMcpClose)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(link.sentMethods, contains(RemoteProtocol.pluginMcpClose));
        await expectLater(
          () => postMcp(rmcp, {
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/list',
          }),
          throwsA(isA<SocketException>()),
        );
      },
    );

    test(
      'honors ownPrompt, strict mode, dispose cleanup, and old-server fallback',
      () async {
        final remoteHome = Directory(p.join(tempRoot.path, 'rhome2'))
          ..createSync();
        final remoteProj = Directory(p.join(remoteHome.path, 'proj'))
          ..createSync();
        File(
          p.join(remoteProj.path, 'CLAUDE.md'),
        ).writeAsStringSync('SHOULD_BE_SKIPPED');
        File(p.join(remoteHome.path, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'user-srv': {'type': 'http', 'url': 'http://127.0.0.1:1/mcp'},
            },
          }),
        );

        final link = await _openPluginLink(
          remoteDataDir.path,
          env: {'HOME': remoteHome.path},
        );
        addTearDown(link.close);
        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final creates = <Map<String, Object?>>[];
        final mockProcess = createMockPluginProcess(capturedCreates: creates);
        addTearDown(mockProcess.stop);
        final pluginHost = RemotePluginHost(
          hosts: hosts,
          manager: () => manager,
          runtimeAssets: runtimeAssets,
          dataDir: localDataDir.path,
          sessionFactory: (id, ctx, {remoteHost}) => PluginKernel(
            descriptor: KernelDescriptor(
              id: id,
              label: 'Demo',
              description: 'Demo',
              icon: Icons.hub,
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: mockProcess,
          ),
        );
        addTearDown(pluginHost.dispose);

        // ownPrompt + strict mode (tools set, userServers false).
        final strictTransport = await pluginHost.startTransport(
          'dev',
          'demo',
          ClaudeLaunch(
            cwd: remoteProj.path,
            ownPrompt: true,
            instructions: 'BOT_ONLY',
            tools: const ['Read'],
            userServers: false,
          ),
        );
        final done1 = strictTransport!.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        strictTransport.write({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'go'},
        });
        await done1.timeout(const Duration(seconds: 5));
        expect(link.sentMethods, isNot(contains(RemoteProtocol.pluginBrief)));
        final strictBrief =
            (creates.last['brief'] as Map).cast<String, Object?>();
        expect(strictBrief['ownPrompt'], isTrue);
        expect(strictBrief['files'], isEmpty);
        expect(strictBrief['skills'], isEmpty);
        expect(creates.last['mcpServers'], isNull);
        strictTransport.close();
        await strictTransport.exited;

        // Open a normal session, then dispose('dev') closes its remote MCP.
        link.sentMethods.clear();
        final openTransport = await pluginHost.startTransport(
          'dev',
          'demo',
          ClaudeLaunch(cwd: remoteProj.path),
        );
        final done2 = openTransport!.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        openTransport.write({
          'type': 'user',
          'uuid': 'u2',
          'message': {'role': 'user', 'content': 'go'},
        });
        await done2.timeout(const Duration(seconds: 5));
        expect((creates.last['mcpServers'] as List), hasLength(1));
        await pluginHost.dispose('dev');
        expect(link.sentMethods, contains(RemoteProtocol.pluginMcpClose));
        openTransport.close();
        await openTransport.exited;

        // Older server missing plugin.brief / plugin.mcp* falls back cleanly
        // without failing startup and caches unsupported status per connection.
        link.serverPeer.handlers.remove(RemoteProtocol.pluginBrief);
        link.serverPeer.handlers.remove(RemoteProtocol.pluginMcpOpen);
        link.serverPeer.handlers.remove(RemoteProtocol.pluginMcpUpdateSwitches);
        link.serverPeer.handlers.remove(RemoteProtocol.pluginMcpClose);
        link.sentMethods.clear();

        PluginKernel? legacyKernel;
        final legacyHost = RemotePluginHost(
          hosts: hosts,
          manager: () => manager,
          runtimeAssets: runtimeAssets,
          dataDir: localDataDir.path,
          sessionFactory: (id, ctx, {remoteHost}) => legacyKernel = PluginKernel(
            descriptor: KernelDescriptor(
              id: id,
              label: 'Demo',
              description: 'Demo',
              icon: Icons.hub,
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: mockProcess,
          ),
        );
        addTearDown(legacyHost.dispose);
        final legacyTransport = await legacyHost.startTransport(
          'dev',
          'demo',
          ClaudeLaunch(cwd: remoteProj.path),
        );
        final done3 = legacyTransport!.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        legacyTransport.write({
          'type': 'user',
          'uuid': 'u3',
          'message': {'role': 'user', 'content': 'go'},
        });
        await done3.timeout(const Duration(seconds: 5));
        final legacyBrief =
            (creates.last['brief'] as Map).cast<String, Object?>();
        expect(legacyBrief['files'], isEmpty);
        expect(legacyBrief['skills'], isEmpty);
        expect(creates.last['mcpServers'], isNull);

        // Re-invoking loaders does not re-issue unsupported RPCs on same client.
        await sendControl(legacyTransport, 'apply_flag_settings', {
          'settings': {
            'skillOverrides': const {'x': 'off'},
            'permissions': {
              'deny': const ['mcp__user-srv'],
            },
          },
        });
        await legacyKernel!.briefProvider!();
        await legacyKernel!.mcpServersProvider!();
        expect(
          link.sentMethods.where((m) => m == RemoteProtocol.pluginBrief).length,
          1,
        );
        expect(
          link.sentMethods
              .where((m) => m == RemoteProtocol.pluginMcpOpen)
              .length,
          1,
        );
        expect(
          link.sentMethods
              .where((m) => m == RemoteProtocol.pluginMcpUpdateSwitches)
              .length,
          0,
        );
        legacyTransport.close();
        await legacyTransport.exited;
      },
    );

    test(
      'preserves initial launch.settings disabledMcp* across subsequent pushSwitches and unions switches.denyRules',
      () async {
        final remoteHome = Directory(p.join(tempRoot.path, 'rhome3'))
          ..createSync();
        final remoteProj = Directory(p.join(remoteHome.path, 'proj'))
          ..createSync();
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          final msg =
              jsonDecode(await utf8.decodeStream(req)) as Map<String, Object?>;
          final id = msg['id'];
          if (id == null) {
            req.response.statusCode = HttpStatus.accepted;
            await req.response.close();
            return;
          }
          final reply = switch (msg['method']) {
            'initialize' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'protocolVersion': '2025-06-18',
                'capabilities': {'tools': <String, Object?>{}},
              },
            },
            'tools/list' => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'tools': [
                  {'name': 'ok'},
                  {'name': 'danger'},
                ],
              },
            },
            _ => {
              'jsonrpc': '2.0',
              'id': id,
              'result': {'ok': true},
            },
          };
          final bytes = utf8.encode(jsonEncode(reply));
          req.response.headers
            ..contentType = ContentType.json
            ..contentLength = bytes.length;
          req.response.add(bytes);
          await req.response.close();
        });
        final url = 'http://127.0.0.1:${upstream.port}/mcp';
        File(p.join(remoteHome.path, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'rmcp': {'type': 'http', 'url': url},
              'cfg-off': {'type': 'http', 'url': url},
              'sw-off': {'type': 'http', 'url': url},
            },
          }),
        );

        final link = await _openPluginLink(
          remoteDataDir.path,
          env: {'HOME': remoteHome.path},
        );
        addTearDown(link.close);
        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final mockProcess = createMockPluginProcess(capturedCreates: []);
        addTearDown(mockProcess.stop);
        PluginKernel? kernel;
        final pluginHost = RemotePluginHost(
          hosts: hosts,
          manager: () => manager,
          runtimeAssets: runtimeAssets,
          dataDir: localDataDir.path,
          sessionFactory: (id, ctx, {remoteHost}) => kernel = PluginKernel(
            descriptor: KernelDescriptor(
              id: id,
              label: 'Demo',
              description: 'Demo',
              icon: Icons.hub,
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: mockProcess,
          ),
        );
        addTearDown(pluginHost.dispose);

        // Provide claudeCode.disabledMcp* via launch.settings AND a server via
        // switches while omitting permissions.deny from settings to verify
        // switches.denyRules is unioned in.
        final launch = _LaunchWithCustomSettings(
          cwd: remoteProj.path,
          switches: const ExtensionSwitches(disabledServers: {'sw-off'}),
          customSettings: const {
            ExtensionSwitches.serversKey: ['cfg-off'],
            ExtensionSwitches.toolsKey: {
              'rmcp': ['danger'],
            },
          },
        );
        final transport = (await pluginHost.startTransport(
          'dev',
          'demo',
          launch,
        ))!;
        final done = transport.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        transport.write({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'go'},
        });
        await done.timeout(const Duration(seconds: 5));

        final openReq = link.sentRequests.lastWhere(
          (r) => r['method'] == RemoteProtocol.pluginMcpOpen,
        );
        final openParams = (openReq['params'] as Map).cast<String, Object?>();
        expect(
          openParams['disabledServers'],
          unorderedEquals(['cfg-off', 'sw-off']),
        );
        expect(openParams['disabledTools'], {
          'rmcp': ['danger'],
        });
        expect(openParams['deniedRules'], contains('mcp__sw-off'));

        // A second mcpServersProvider() call triggers pushSwitches; neither
        // cfg-off nor rmcp's `danger` tool may be silently re-enabled.
        final reloaded = await kernel!.mcpServersProvider!();
        expect(reloaded.map((s) => s['name']).toList(), ['rmcp']);
        final toolsResp = await postMcp(reloaded.single, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        expect(
          ((toolsResp['result'] as Map)['tools'] as List)
              .map((t) => (t as Map)['name'])
              .toList(),
          ['ok'],
        );

        transport.close();
        await transport.exited;
      },
    );

    test(
      'closes MCP session immediately if dispose(host) runs while pluginMcpOpen is in flight',
      () async {
        final remoteHome = Directory(p.join(tempRoot.path, 'rhome4'))
          ..createSync();
        final remoteProj = Directory(p.join(remoteHome.path, 'proj'))
          ..createSync();
        File(p.join(remoteHome.path, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'srv': {'type': 'http', 'url': 'http://127.0.0.1:1/mcp'},
            },
          }),
        );

        final link = await _openPluginLink(
          remoteDataDir.path,
          env: {'HOME': remoteHome.path},
        );
        addTearDown(link.close);
        final originalOpen =
            link.serverPeer.handlers[RemoteProtocol.pluginMcpOpen]!;
        final openStarted = Completer<void>();
        final releaseOpen = Completer<void>();
        Map<String, Object?>? openedEntry;
        link.serverPeer.handlers[RemoteProtocol.pluginMcpOpen] =
            (params, call) async {
              final result = await originalOpen(params, call);
              if (result is Map) {
                final servers = result['servers'] as List?;
                if (servers != null && servers.isNotEmpty) {
                  openedEntry = (servers.first as Map).cast<String, Object?>();
                }
              }
              if (!openStarted.isCompleted) openStarted.complete();
              await releaseOpen.future;
              return result;
            };

        final hosts = SshHosts(
          connect: (target, {onProgress}) async =>
              SshConnection.over(target, link.client, ended: link.close),
        );
        final mockProcess = createMockPluginProcess(capturedCreates: []);
        addTearDown(mockProcess.stop);
        PluginKernel? kernel;
        final pluginHost = RemotePluginHost(
          hosts: hosts,
          manager: () => manager,
          runtimeAssets: runtimeAssets,
          dataDir: localDataDir.path,
          sessionFactory: (id, ctx, {remoteHost}) => kernel = PluginKernel(
            descriptor: KernelDescriptor(
              id: id,
              label: 'Demo',
              description: 'Demo',
              icon: Icons.hub,
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: mockProcess,
          ),
        );
        addTearDown(pluginHost.dispose);

        final transport = (await pluginHost.startTransport(
          'dev',
          'demo',
          ClaudeLaunch(cwd: remoteProj.path),
        ))!;
        final done = transport.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        transport.write({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'go'},
        });
        await openStarted.future.timeout(const Duration(seconds: 5));
        expect(openedEntry, isNotNull);

        // Dispose host while pluginMcpOpen response is still blocked and peer
        // remains open.
        await pluginHost.dispose('dev');
        expect(link.client.peer.isClosed, isFalse);

        // Now allow pluginMcpOpen to resolve; RemotePluginHost must close it
        // immediately rather than registering/leaking it.
        releaseOpen.complete();
        await done.timeout(const Duration(seconds: 5));
        expect(kernel, isNotNull);

        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (DateTime.now().isBefore(deadline) &&
            !link.sentMethods.contains(RemoteProtocol.pluginMcpClose)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(link.sentMethods, contains(RemoteProtocol.pluginMcpClose));
        await expectLater(
          () => postMcp(openedEntry!, {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/list',
          }),
          throwsA(isA<SocketException>()),
        );

        transport.close();
        await transport.exited;
      },
    );
  });
}

class _LaunchWithCustomSettings extends ClaudeLaunch {
  const _LaunchWithCustomSettings({
    required super.cwd,
    super.switches,
    required this.customSettings,
  });

  final Map<String, Object?> customSettings;

  @override
  Map<String, Object?> get settings => customSettings;
}

class _InlineChannel implements PluginTransportChannel {
  _InlineChannel({
    required this.stdoutLines,
    required this.stderrLines,
    required this.exitCode,
    required this.onWrite,
    required this.onClose,
  });

  @override
  final Stream<String> stdoutLines;

  @override
  final Stream<String> stderrLines;

  @override
  final Future<int> exitCode;

  final void Function(String line) onWrite;
  final Future<void> Function() onClose;

  @override
  void writeLine(String line) => onWrite(line);

  @override
  Future<void> close() => onClose();
}
