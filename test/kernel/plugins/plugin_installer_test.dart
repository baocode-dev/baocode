import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/feature_plugins.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_icon.dart';
import 'package:baocode/kernel/plugins/plugin_installer.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets_io.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/tool_plugins/tool_plugins.dart';
import 'package:baocode/tool_plugins/tool_runtime.dart';
import 'package:bao_remote/lsp_install.dart' show CommandResult, CommandRunner;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeBun extends BunRuntime {
  _FakeBun({this.install});

  final BunInstall? install;
  int ensureCalls = 0;

  @override
  BunInstall? get current => install;
  @override
  bool get downloading => false;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  String? configuredPath;

  @override
  Future<BunInstall?> detect() async => install;

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) async {
    ensureCalls++;
    final value = install;
    if (value == null) throw StateError('No Bun configured in test');
    return value;
  }

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      ensureInstalled(onProgress: onProgress);
}

class _FakeAssets implements PluginRuntimeAssets {
  _FakeAssets({this.entries = const [], this.onExtract});

  final List<CatalogEntry> entries;
  final Future<void> Function(String id, String destDir)? onExtract;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => entries;

  @override
  Future<List<CatalogEntry>?> refreshCatalog() async => null;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {
    if (onExtract != null) return onExtract!(id, destDir);
    throw UnimplementedError();
  }
}

class _DelayedCatalog extends _FakeAssets {
  final reading = Completer<void>();
  final resume = Completer<void>();
  var downloads = 0;

  @override
  Future<List<CatalogEntry>> loadCatalog() async {
    reading.complete();
    await resume.future;
    return CatalogEntry.parseList([
      {'id': 'old', 'label': 'Old', 'source': 'github:o/r/old'},
    ]);
  }

  @override
  Future<List<CatalogEntry>?> refreshCatalog() async {
    if (++downloads > 1) return null;
    return CatalogEntry.parseList([
      {'id': 'fresh', 'label': 'Fresh', 'source': 'github:o/r/fresh'},
    ]);
  }
}

class _FakeRunner implements CommandRunner {
  _FakeRunner(this.handler);

  final Future<CommandResult> Function(
    String exe,
    List<String> args,
    String? cwd,
  )
  handler;
  final List<(String, List<String>)> calls = [];
  final List<Map<String, String>?> envs = [];

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    calls.add((executable, List.of(arguments)));
    envs.add(environment == null ? null : Map.of(environment));
    return handler(executable, arguments, workingDirectory);
  }
}

Uint8List _buildTarGz(
  List<({String name, String content, int typeFlag, String linkName})> entries,
) {
  final out = BytesBuilder(copy: false);
  for (final entry in entries) {
    final data = utf8.encode(entry.content);
    final header = Uint8List(512);
    void writeStr(int off, int len, String v) {
      final b = utf8.encode(v);
      header.setRange(off, off + (b.length < len ? b.length : len), b);
    }

    void writeOct(int off, int len, int v) {
      writeStr(off, len - 1, v.toRadixString(8).padLeft(len - 1, '0'));
      header[off + len - 1] = 0;
    }

    writeStr(0, 100, entry.name);
    writeOct(100, 8, 0x1a4);
    writeOct(108, 8, 0);
    writeOct(116, 8, 0);
    writeOct(124, 12, entry.typeFlag == 0x30 ? data.length : 0);
    writeOct(136, 12, 0);
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = entry.typeFlag;
    writeStr(157, 100, entry.linkName);
    writeStr(257, 6, 'ustar\x00');
    writeStr(263, 2, '00');
    var sum = 0;
    for (final b in header) {
      sum += b;
    }
    writeStr(148, 6, sum.toRadixString(8).padLeft(6, '0'));
    header[154] = 0;
    header[155] = 0x20;
    out.add(header);
    if (entry.typeFlag == 0x30) {
      out.add(data);
      final rem = data.length % 512;
      if (rem != 0) out.add(Uint8List(512 - rem));
    }
  }
  out.add(Uint8List(1024));
  return Uint8List.fromList(gzip.encode(out.takeBytes()));
}

String _pkgJson({
  String id = 'sample',
  String version = '1.0.0',
  bool withDep = false,
}) => jsonEncode({
  'name': '@acme/kernel-$id',
  'version': version,
  'type': 'module',
  if (withDep) 'dependencies': {'tiny-dep': '1.0.0'},
  'baocode': {
    'type': 'kernel',
    'apiVersion': 1,
    'id': id,
    'label': 'Sample $version',
    'description': 'Test plugin',
    'entry': './index.ts',
    'capabilities': ['model'],
    'configSchema': {
      'endpoint': {'type': 'string', 'title': 'Endpoint'},
      'apiKey': {'type': 'string', 'title': 'API key', 'secret': true},
    },
  },
});

/// A tool's runtime that keeps nothing and asks for nothing.
class _NoRuntime extends ToolRuntime {
  @override
  String? get folder => null;

  @override
  String? get version => null;

  @override
  bool get downloading => false;

  @override
  String? get error => null;

  @override
  Future<void> follow() async {}
}

void main() {
  final previousOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  group('PluginInstaller', () {
    late Directory temp;
    late String kernelsDir;
    late _FakeBun bun;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('plugin-installer-test-');
      kernelsDir = p.join(temp.path, 'kernels');
      bun = _FakeBun(
        install: const BunInstall(
          executable: '/usr/local/bin/bun',
          version: '1.4.2',
          source: BunSource.system,
        ),
      );
    });

    tearDown(() {
      bun.dispose();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test(
      'installs from GitHub tarball (including subdir) and upgrades',
      () async {
        var version = '1.0.0';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((req) {
          if (req.uri.path == '/repos/acme/mono') {
            req.response
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'default_branch': 'main'}))
              ..close();
            return;
          }
          if (req.uri.path == '/acme/mono/tar.gz/main') {
            final tar = _buildTarGz([
              (
                name: 'mono-main/plugins/sample/package.json',
                content: _pkgJson(version: version),
                typeFlag: 0x30,
                linkName: '',
              ),
              (
                name: 'mono-main/plugins/sample/index.ts',
                content: 'export default { createSession() { return {}; } };',
                typeFlag: 0x30,
                linkName: '',
              ),
            ]);
            req.response
              ..contentLength = tar.length
              ..add(tar)
              ..close();
            return;
          }
          req.response
            ..statusCode = HttpStatus.notFound
            ..close();
        });

        final base = 'http://127.0.0.1:${server.port}';
        final installer = PluginInstaller(
          kernelsDir: kernelsDir,
          bunRuntime: bun,
          runtimeAssets: _FakeAssets(),
          client: HttpClient.new,
          githubApiBaseUrl: base,
          githubCodeloadBaseUrl: base,
          environment: () async => const {},
        );

        final stopped = <String>[];
        final res1 = await installer.install(
          const GitHubPluginSource('acme', 'mono', subdir: 'plugins/sample'),
          beforeReplace: (id) async => stopped.add(id),
        );
        expect(res1.record.id, 'sample');
        expect(res1.record.version, '1.0.0');
        expect(res1.record.resolvedRef, 'main');
        expect(File(p.join(res1.installDir, 'index.ts')).existsSync(), isTrue);
        expect(stopped, ['sample']);
        expect(bun.ensureCalls, 0);

        // Upgrade to 2.0.0.
        version = '2.0.0';
        final res2 = await installer.install(
          const GitHubPluginSource('acme', 'mono', subdir: 'plugins/sample'),
          beforeReplace: (id) async => stopped.add(id),
        );
        expect(res2.record.version, '2.0.0');
        expect(res2.record.manifest.label, 'Sample 2.0.0');
        expect(stopped, ['sample', 'sample']);
      },
    );

    test('rolls back to previous version when atomic swap fails', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) {
        final ver = req.uri.path.endsWith('/v2') ? '2.0.0' : '1.0.0';
        final tar = _buildTarGz([
          (
            name: 'repo-$ver/package.json',
            content: _pkgJson(version: ver),
            typeFlag: 0x30,
            linkName: '',
          ),
          (
            name: 'repo-$ver/index.ts',
            content: '// version $ver',
            typeFlag: 0x30,
            linkName: '',
          ),
        ]);
        req.response
          ..add(tar)
          ..close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      var failMove = false;
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        client: HttpClient.new,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => const {},
        moveDirectory: (from, to) async {
          if (failMove) throw const FileSystemException('simulated failure');
          await Directory(from).rename(to);
        },
      );

      final v1 = await installer.install(
        const GitHubPluginSource('acme', 'repo', ref: 'v1'),
      );
      expect(v1.record.version, '1.0.0');

      failMove = true;
      await expectLater(
        installer.install(const GitHubPluginSource('acme', 'repo', ref: 'v2')),
        throwsA(isA<PluginInstallException>()),
      );

      // Original v1 files remain intact.
      expect(
        File(p.join(v1.installDir, 'index.ts')).readAsStringSync(),
        '// version 1.0.0',
      );
    });

    test('rejects path traversal and escaping symlink in tarball', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) {
        final tar = req.uri.path.endsWith('/traversal')
            ? _buildTarGz([
                (
                  name: '../evil.txt',
                  content: 'pwned',
                  typeFlag: 0x30,
                  linkName: '',
                ),
              ])
            : _buildTarGz([
                (
                  name: 'repo/escape',
                  content: '',
                  typeFlag: 0x32, // symlink
                  linkName: '../../../etc/passwd',
                ),
              ]);
        req.response
          ..add(tar)
          ..close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        client: HttpClient.new,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => const {},
      );

      await expectLater(
        installer.install(
          const GitHubPluginSource('acme', 'repo', ref: 'traversal'),
        ),
        throwsA(
          isA<PluginInstallException>().having(
            (e) => e.message,
            'message',
            contains('escapes'),
          ),
        ),
      );
      await expectLater(
        installer.install(
          const GitHubPluginSource('acme', 'repo', ref: 'symlink'),
        ),
        throwsA(
          isA<PluginInstallException>().having(
            (e) => e.message,
            'message',
            contains('escapes'),
          ),
        ),
      );
    });

    test('passes --ignore-scripts to bun install and disables hooks on git clone fallback', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) {
        if (req.uri.path == '/acme/withdeps/tar.gz/v1') {
          final tar = _buildTarGz([
            (
              name: 'repo/package.json',
              content: _pkgJson(id: 'withdeps', withDep: true),
              typeFlag: 0x30,
              linkName: '',
            ),
            (
              name: 'repo/index.ts',
              content: 'export default { createSession() { return {}; } };',
              typeFlag: 0x30,
              linkName: '',
            ),
          ]);
          req.response
            ..add(tar)
            ..close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
      });

      final runner = _FakeRunner((exe, args, cwd) async {
        if (exe == 'git' && args.contains('clone')) {
          final dest = args.last;
          Directory(dest).createSync(recursive: true);
          File(p.join(dest, 'package.json'))
              .writeAsStringSync(_pkgJson(id: 'priv'));
          File(p.join(dest, 'index.ts')).writeAsStringSync(
            'export default { createSession() { return {}; } };',
          );
          return const CommandResult(0);
        }
        if (exe == 'git' && args.contains('rev-parse')) {
          return const CommandResult(0, stdout: 'deadbeef\n');
        }
        return const CommandResult(0);
      });

      final base = 'http://127.0.0.1:${server.port}';
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        client: HttpClient.new,
        runner: runner,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => const {},
      );

      await installer.install(
        const GitHubPluginSource('acme', 'withdeps', ref: 'v1'),
      );
      expect(
        runner.calls.any(
          (c) =>
              c.$1 == '/usr/local/bin/bun' &&
              c.$2.contains('install') &&
              c.$2.contains('--production') &&
              c.$2.contains('--ignore-scripts'),
        ),
        isTrue,
      );

      final priv = await installer.install(
        const GitHubPluginSource('acme', 'private-repo', ref: 'main'),
      );
      expect(priv.record.id, 'priv');
      expect(priv.record.resolvedRef, 'deadbeef');
      final cloneCall = runner.calls.firstWhere(
        (c) => c.$1 == 'git' && c.$2.contains('clone'),
      );
      expect(cloneCall.$2, contains('core.hooksPath=/dev/null'));
      expect(cloneCall.$2, contains('--'));

      // npm install uses bun add --ignore-scripts --no-save and isolates pkg.
      final npmRunner = _FakeRunner((exe, args, cwd) async {
        if (exe == '/usr/local/bin/bun' && args.first == 'add') {
          final pkgDir = Directory(
            p.join(cwd!, 'node_modules', '@acme', 'kernel-npmdemo'),
          )..createSync(recursive: true);
          File(p.join(pkgDir.path, 'package.json'))
              .writeAsStringSync(_pkgJson(id: 'npmdemo'));
          File(p.join(pkgDir.path, 'index.ts')).writeAsStringSync(
            'export default { createSession() { return {}; } };',
          );
          return const CommandResult(0);
        }
        return const CommandResult(0);
      });
      final npmInstaller = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        runner: npmRunner,
        environment: () async => const {},
      );
      final npmRes = await npmInstaller.install(
        const NpmPluginSource('@acme/kernel-npmdemo@1.0.0'),
      );
      expect(npmRes.record.id, 'npmdemo');
      expect(npmRunner.calls.single.$2, [
        'add',
        '--ignore-scripts',
        '--no-save',
        '@acme/kernel-npmdemo@1.0.0',
      ]);
    });

    test(
      'links local plugin without deleting user directory on uninstall',
      () async {
        final localDir = Directory(p.join(temp.path, 'my-local'))
          ..createSync(recursive: true);
        File(p.join(localDir.path, 'package.json'))
            .writeAsStringSync(_pkgJson(id: 'local-dev'));
        File(p.join(localDir.path, 'index.ts')).writeAsStringSync(
          'export default { createSession() { return {}; } };',
        );

        final installer = PluginInstaller(
          kernelsDir: kernelsDir,
          bunRuntime: bun,
          runtimeAssets: _FakeAssets(),
          environment: () async => const {},
        );
        final res = await installer.install(
          LocalPluginSource(localDir.path, link: true),
        );
        expect(res.record.isLinked, isTrue);
        expect(res.record.linkedPath, localDir.resolveSymbolicLinksSync());

        await installer.uninstall(res.record, deleteData: true);
        expect(localDir.existsSync(), isTrue);
      },
    );

    test('merges proxyEnvironment into git clone, bun add, and bun install commands', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      // 404 forces GitHub install onto the git clone fallback.
      server.listen((req) {
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
      });
      final base = 'http://127.0.0.1:${server.port}';

      final gitRunner = _FakeRunner((exe, args, cwd) async {
        if (exe == 'git' && args.contains('clone')) {
          final targetDir = args.last;
          Directory(targetDir).createSync(recursive: true);
          File(p.join(targetDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: 'git-proxied', withDep: true));
          File(p.join(targetDir, 'index.ts')).writeAsStringSync(
            'export default { createSession() { return {}; } };',
          );
          return const CommandResult(0);
        }
        if (exe == 'git' && args.contains('rev-parse')) {
          return const CommandResult(0, stdout: 'abc123\n');
        }
        return const CommandResult(0);
      });

      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        client: HttpClient.new,
        runner: gitRunner,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => {
          'PATH': '/usr/bin',
          'HTTPS_PROXY': 'http://shell-old:1111',
        },
        proxyEnvironment: () async => {
          'HTTP_PROXY': 'http://127.0.0.1:7890',
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
          'NO_PROXY': '127.0.0.1,localhost',
        },
      );

      await installer.install(const GitHubPluginSource('acme', 'priv'));
      // Expected calls: git clone, git rev-parse, bun install
      expect(gitRunner.calls.length, 3);
      for (final env in gitRunner.envs) {
        expect(env?['HTTP_PROXY'], 'http://127.0.0.1:7890');
        expect(env?['HTTPS_PROXY'], 'http://127.0.0.1:7890');
        expect(env?['NO_PROXY'], '127.0.0.1,localhost');
      }

      // Verify bun add also merges proxyEnvironment (including ProxyMode.off empty overrides).
      final npmRunner = _FakeRunner((exe, args, cwd) async {
        final pkgDir = Directory(
          p.join(cwd!, 'node_modules', '@acme', 'kernel-offproxy'),
        )..createSync(recursive: true);
        File(p.join(pkgDir.path, 'package.json'))
            .writeAsStringSync(_pkgJson(id: 'offproxy'));
        File(p.join(pkgDir.path, 'index.ts')).writeAsStringSync(
          'export default { createSession() { return {}; } };',
        );
        return const CommandResult(0);
      });
      final offInstaller = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: _FakeAssets(),
        runner: npmRunner,
        environment: () async => {
          'PATH': '/usr/bin',
          'HTTPS_PROXY': 'http://shell-old:1111',
        },
        proxyEnvironment: () async => {
          'HTTP_PROXY': '',
          'HTTPS_PROXY': '',
          'ALL_PROXY': '',
          'NO_PROXY': '',
        },
      );

      await offInstaller.install(
        const NpmPluginSource('@acme/kernel-offproxy@1.0.0'),
      );
      expect(npmRunner.envs.single?['HTTPS_PROXY'], '');
      expect(npmRunner.envs.single?['HTTP_PROXY'], '');
      expect(npmRunner.envs.single?['ALL_PROXY'], '');
    });
  });

  group('IoKernelPluginManager lifecycle & config', () {
    test('initializes without spawning runtime, splits secrets, leaves KernelRegistry untouched', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final temp = Directory.systemTemp.createTempSync('kpm-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final localDir = Directory(p.join(temp.path, 'dev-plugin'))
        ..createSync(recursive: true);
      File(p.join(localDir.path, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'dev-p'));
      File(
        p.join(localDir.path, 'index.ts'),
      ).writeAsStringSync('export default { createSession() { return {}; } };');

      final bun = _FakeBun();
      final secrets = MemorySecretStore();
      final manager = IoKernelPluginManager(
        secrets: secrets,
        bun: bun,
        kernelsDir: p.join(temp.path, 'kernels'),
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: _FakeAssets(),
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();
      expect(manager.initialized, isTrue);
      expect(bun.ensureCalls, 0);

      final stages = <String>[];
      await manager.install(
        LocalPluginSource(localDir.path, link: true),
        onProgress: (stage, _) => stages.add(stage),
      );
      expect(stages, containsAll(['installing', 'done']));
      expect(KernelRegistry.all, equals(saved));
      expect(manager.installedById('dev-p'), isNotNull);
      expect(manager.enabledPlugins.map((r) => r.id), ['dev-p']);
      expect(manager.endpointOf('dev-p')?.label, 'Sample 1.0.0');
      expect(bun.ensureCalls, 0);

      // Record & persist models cache.
      manager.recordPluginModels(
        'dev-p',
        const [
          KernelOption('m1', 'Model One', Icons.hub_outlined, 'First model'),
        ],
        efforts: const {
          'm1': [KernelOption('high', 'High', Icons.speed_rounded, '')],
        },
      );
      expect(manager.hasLoadedModels('dev-p'), isTrue);
      expect(manager.cachedModelsOf('dev-p').single.id, 'm1');
      expect(manager.cachedEffortsOf('dev-p')['m1']?.single.id, 'high');

      // Update config & verify secret isolation + merge behavior.
      await manager.updateConfig('dev-p', {
        'endpoint': 'https://api.example.com',
        'apiKey': 'sk-secret-123',
      });
      expect(manager.hasLoadedModels('dev-p'), isFalse);
      expect(manager.configOf('dev-p'), {
        'endpoint': 'https://api.example.com',
      });
      expect(await manager.secretsOf('dev-p'), {'apiKey': 'sk-secret-123'});
      expect(await secrets.read('kernel-plugin:dev-p:apiKey'), 'sk-secret-123');

      // Updating secret alone preserves endpoint.
      await manager.updateConfig('dev-p', {'apiKey': 'sk-secret-456'});
      expect(manager.configOf('dev-p'), {
        'endpoint': 'https://api.example.com',
      });
      expect(await manager.secretsOf('dev-p'), {'apiKey': 'sk-secret-456'});

      // Disable hides from enabledPlugins without deleting.
      await manager.setEnabled('dev-p', false);
      expect(manager.enabledPlugins, isEmpty);
      expect(manager.installed.single.enabled, isFalse);

      // Re-enable and reload after bumping version on disk.
      await manager.setEnabled('dev-p', true);
      expect(manager.enabledPlugins.map((r) => r.id), ['dev-p']);
      File(p.join(localDir.path, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'dev-p', version: '1.1.0'));
      await manager.reload('dev-p');
      expect(manager.installed.single.version, '1.1.0');
      expect(manager.endpointOf('dev-p')?.label, 'Sample 1.1.0');

      // Uninstall clears secrets and cached models when deleteData is true.
      await manager.uninstall('dev-p', deleteData: true);
      expect(manager.installedById('dev-p'), isNull);
      expect(manager.cachedModelsOf('dev-p'), isEmpty);
      expect(manager.cachedEffortsOf('dev-p'), isEmpty);
      expect(await secrets.read('kernel-plugin:dev-p:apiKey'), isNull);
      expect(bun.ensureCalls, 0);
    });

    test('extracts bundled catalog icons and resolves catalogIconOf', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final temp = Directory.systemTemp.createTempSync('kpm-icons-test-');
      addTearDown(() => temp.deleteSync(recursive: true));

      final hostDir = Directory(p.join(temp.path, 'host'))
        ..createSync(recursive: true);
      const tinySvg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
          '<path fill="#111111" d="M0 0h24v24H0z"/></svg>';
      const tinyDarkSvg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
          '<path fill="#ffffff" d="M0 0h24v24H0z"/></svg>';
      const monoSvg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
          '<path fill="currentColor" d="M0 0h24v24H0z"/></svg>';
      final oversized = 'a' * (300 * 1024);
      final archive = _buildTarGz([
        (
          name: 'opencode/package.json',
          content: _pkgJson(id: 'opencode'),
          typeFlag: 0x30,
          linkName: '',
        ),
        (
          name: 'opencode/index.ts',
          content: 'export default { createSession() { return {}; } };',
          typeFlag: 0x30,
          linkName: '',
        ),
        (
          name: 'opencode/icon.svg',
          content: tinySvg,
          typeFlag: 0x30,
          linkName: '',
        ),
        (
          name: 'opencode/icon-dark.svg',
          content: tinyDarkSvg,
          typeFlag: 0x30,
          linkName: '',
        ),
        (name: 'mono/icon.svg', content: monoSvg, typeFlag: 0x30, linkName: ''),
        (
          name: 'mono/icon-dark.svg',
          content: oversized,
          typeFlag: 0x30,
          linkName: '',
        ),
        (
          name: 'huge/icon.svg',
          content: oversized,
          typeFlag: 0x30,
          linkName: '',
        ),
      ]);
      File(p.join(hostDir.path, 'bundled.tar.gz')).writeAsBytesSync(archive);
      File(p.join(hostDir.path, 'catalog.json')).writeAsStringSync(
        jsonEncode([
          {
            'id': 'opencode',
            'label': 'OpenCode',
            'icon': {'svg': './icon.svg', 'svgDark': './icon-dark.svg'},
            'source': 'github:baocode-dev/baocode/kernels/plugins/opencode',
            'bundled': true,
          },
          {
            'id': 'codex',
            'label': 'Codex',
            'icon': {'brand': 'openai'},
            'source': 'github:baocode-dev/baocode/kernels/plugins/codex',
            'bundled': true,
          },
          {
            'id': 'huge',
            'label': 'Huge',
            'icon': {'svg': './icon.svg'},
            'source': 'bundled:huge',
            'bundled': true,
          },
          {
            'id': 'mono',
            'label': 'Mono',
            'icon': {'svg': './icon.svg', 'svgDark': './icon-dark.svg'},
            'source': 'bundled:mono',
            'bundled': true,
          },
        ]),
      );

      final kernelsDir = p.join(temp.path, 'kernels');
      final assets = IoPluginRuntimeAssets(
        kernelsDir: kernelsDir,
        hostDirOverride: hostDir.path,
      );
      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: assets,
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();
      expect(manager.catalogIconDir, isNotNull);
      expect(
        File(p.join(manager.catalogIconDir!, 'opencode.svg')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(manager.catalogIconDir!, 'opencode-dark.svg')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(manager.catalogIconDir!, 'mono.svg')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(manager.catalogIconDir!, 'mono-dark.svg')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(manager.catalogIconDir!, 'huge.svg')).existsSync(),
        isFalse,
      );

      final openCodeIcon = manager.catalogIconOf(manager.catalog[0]);
      expect(openCodeIcon, isNotNull);
      final openCodeLight = openCodeIcon!(16, Colors.black) as SvgPicture;
      final openCodeDark = openCodeIcon(16, Colors.white) as SvgPicture;
      expect(
        p.basename((openCodeLight.bytesLoader as SvgFileLoader).file.path),
        'opencode.svg',
      );
      expect(
        p.basename((openCodeDark.bytesLoader as SvgFileLoader).file.path),
        'opencode-dark.svg',
      );
      expect(openCodeLight.colorFilter, isNull);
      expect(openCodeDark.colorFilter, isNull);
      expect(
        manager.catalog[0].updateSource,
        'github:baocode-dev/baocode/kernels/plugins/opencode',
      );

      final codexIcon = manager.catalogIconOf(manager.catalog[1]);
      expect(codexIcon, isNotNull);
      expect(codexIcon!(16, Colors.white), isA<Widget>());

      expect(manager.catalogIconOf(manager.catalog[2]), isNull);
      expect(manager.catalog[2].updateSource, isNull);

      // Monochrome SVG receives a srcIn ColorFilter and falls back to primary
      // when its dark variant was oversized and skipped.
      final monoIcon = manager.catalogIconOf(manager.catalog[3]);
      expect(monoIcon, isNotNull);
      final monoWidget = monoIcon!(16, Colors.white) as SvgPicture;
      expect(
        p.basename((monoWidget.bytesLoader as SvgFileLoader).file.path),
        'mono.svg',
      );
      expect(
        monoWidget.colorFilter,
        const ColorFilter.mode(Colors.white, BlendMode.srcIn),
      );

      // Symlinked icon-dark.svg is skipped when staging from a plugins dir, and
      // buildPluginIcon rejects an escaping dark symlink (falling back to light).
      final devHost = Directory(p.join(temp.path, 'dev-host'))
        ..createSync(recursive: true);
      final outsideFile = File(p.join(temp.path, 'outside.svg'))
        ..writeAsStringSync(tinyDarkSvg);
      final devPlug = Directory(p.join(devHost.path, 'plugins', 'sym'))
        ..createSync(recursive: true);
      File(p.join(devPlug.path, 'icon.svg')).writeAsStringSync(tinySvg);
      Link(p.join(devPlug.path, 'icon-dark.svg')).createSync(outsideFile.path);
      final devAssets = IoPluginRuntimeAssets(
        kernelsDir: p.join(temp.path, 'kernels-dev'),
        hostDirOverride: devHost.path,
      );
      final devIconsDir = await devAssets.ensureCatalogIcons();
      expect(devIconsDir, isNotNull);
      expect(File(p.join(devIconsDir!, 'sym.svg')).existsSync(), isTrue);
      expect(File(p.join(devIconsDir, 'sym-dark.svg')).existsSync(), isFalse);

      final symBuilder = buildPluginIcon(
        const FilePluginIcon(
          './icon.svg',
          isSvg: true,
          darkRelativePath: './icon-dark.svg',
        ),
        packageDir: devPlug.path,
      );
      expect(symBuilder, isNotNull);
      final symWidget = symBuilder!(16, Colors.white) as SvgPicture;
      expect(
        p.basename((symWidget.bytesLoader as SvgFileLoader).file.path),
        'icon.svg',
      );

      // forceMonochrome tints explicit-color SVGs unless overridden to false.
      final forced = buildPluginIcon(
        const FilePluginIcon('./icon.svg', isSvg: true),
        packageDir: devPlug.path,
        forceMonochrome: true,
      )!;
      expect(
        (forced(16, Colors.black) as SvgPicture).colorFilter,
        const ColorFilter.mode(Colors.black, BlendMode.srcIn),
      );
      final overridden = buildPluginIcon(
        const FilePluginIcon('./icon.svg', isSvg: true, monochrome: false),
        packageDir: devPlug.path,
        forceMonochrome: true,
      )!;
      expect((overridden(16, Colors.black) as SvgPicture).colorFilter, isNull);

      // Repeated lookups hit the resolved-icon cache; invalidating picks up
      // on-disk updates (e.g. plugin reload or hot update).
      final cachedA = buildPluginIcon(
        const FilePluginIcon('./icon.svg', isSvg: true),
        packageDir: devPlug.path,
      );
      final cachedB = buildPluginIcon(
        const FilePluginIcon('./icon.svg', isSvg: true),
        packageDir: devPlug.path,
      );
      expect(identical(cachedA, cachedB), isTrue);
      expect((cachedA!(16, Colors.white) as SvgPicture).colorFilter, isNull);

      File(p.join(devPlug.path, 'icon.svg')).writeAsStringSync(monoSvg);
      invalidatePluginIconCache(devPlug.path);
      final refreshed = buildPluginIcon(
        const FilePluginIcon('./icon.svg', isSvg: true),
        packageDir: devPlug.path,
      );
      expect(identical(cachedA, refreshed), isFalse);
      expect(
        (refreshed!(16, Colors.white) as SvgPicture).colorFilter,
        const ColorFilter.mode(Colors.white, BlendMode.srcIn),
      );
    });

    test('updating a bundled install never pulls raw GitHub main and stays bundled', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final temp = Directory.systemTemp.createTempSync('kpm-update-test-');
      addTearDown(() => temp.deleteSync(recursive: true));

      var githubHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) {
        githubHits++;
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
      });

      var extractedVersion = '0.1.0';
      final assets = _FakeAssets(
        entries: const [
          CatalogEntry(
            id: 'demo',
            name: '@baocode/kernel-demo',
            label: 'Demo',
            description: 'Demo',
            source: 'bundled:demo',
            remoteSource: 'github:baocode-dev/baocode/kernels/plugins/demo',
            bundled: true,
          ),
        ],
        onExtract: (id, destDir) async {
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: extractedVersion));
          File(p.join(destDir, 'index.ts')).writeAsStringSync(
            'export default { createSession() { return {}; } };',
          );
        },
      );
      final kernelsDir = p.join(temp.path, 'kernels');
      final bun = _FakeBun();
      final base = 'http://127.0.0.1:${server.port}';
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: assets,
        client: HttpClient.new,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => const {},
      );
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: assets,
        installer: installer,
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();
      final initial = await manager.install(const BundledPluginSource('demo'));
      expect(initial.version, '0.1.0');
      expect(initial.source, 'bundled:demo');
      expect(initial.resolvedRef, startsWith('bundled:api1:'));

      extractedVersion = '0.2.0';
      final updated = await manager.update('demo');
      expect(githubHits, 0);
      expect(updated.version, '0.2.0');
      expect(updated.source, 'bundled:demo');
      expect(updated.resolvedRef, startsWith('bundled:api1:'));
    });

    test('rejects update that changes plugin id, ignores unknown updateConfig, and honors missing explicit binaryPath', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final temp = Directory.systemTemp.createTempSync('kpm-sec-test-');
      addTearDown(() => temp.deleteSync(recursive: true));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      var returnHijackedId = false;
      server.listen((req) {
        if (req.uri.path == '/repos/acme/demo') {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..close();
          return;
        }
        if (req.uri.path == '/acme/demo/tar.gz/HEAD') {
          final tar = _buildTarGz([
            (
              name: 'demo/package.json',
              content: _pkgJson(
                id: returnHijackedId ? 'other-plugin' : 'demo',
                version: returnHijackedId ? '2.0.0' : '1.0.0',
              ),
              typeFlag: 0x30,
              linkName: '',
            ),
            (
              name: 'demo/index.ts',
              content: 'export default { createSession() { return {}; } };',
              typeFlag: 0x30,
              linkName: '',
            ),
          ]);
          req.response
            ..add(tar)
            ..close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
      });

      final binDir = Directory(p.join(temp.path, 'bin'))
        ..createSync(recursive: true);
      File(p.join(binDir.path, 'demo-cli')).writeAsStringSync('#!/bin/sh\n');

      final kernelsDir = p.join(temp.path, 'kernels');
      final bun = _FakeBun();
      final base = 'http://127.0.0.1:${server.port}';
      final assets = _FakeAssets(
        entries: const [
          CatalogEntry(
            id: 'demo',
            name: '@acme/kernel-demo',
            label: 'Demo',
            description: 'Demo',
            source: 'github:acme/demo',
            cli: PluginCliSpec(binary: 'demo-cli'),
          ),
        ],
      );
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: assets,
        client: HttpClient.new,
        githubApiBaseUrl: base,
        githubCodeloadBaseUrl: base,
        environment: () async => {'PATH': binDir.path},
      );
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: assets,
        installer: installer,
        environment: () async => {'PATH': binDir.path},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();

      // Unknown plugin id in updateConfig is ignored (no plain persistence).
      await manager.updateConfig('nonexistent', {'apiKey': 'leak'});
      expect(manager.configOf('nonexistent'), isEmpty);

      // API 403 still tries codeload HEAD before git fallback.
      final installed = await manager.install(
        const GitHubPluginSource('acme', 'demo'),
      );
      expect(installed.id, 'demo');
      expect(installed.resolvedRef, 'HEAD');

      // Upstream changing baocode.id on update is rejected.
      returnHijackedId = true;
      await expectLater(
        manager.update('demo'),
        throwsA(
          isA<PluginInstallException>().having(
            (e) => e.message,
            'message',
            contains('changed id'),
          ),
        ),
      );
      expect(
        Directory(p.join(kernelsDir, 'installed', 'other-plugin')).existsSync(),
        isFalse,
      );

      // Missing explicit binaryPath must not fall through to PATH.
      await manager.probeClis();
      expect(manager.cliProbes['demo']?.available, isTrue);
      await manager.updateConfig('demo', {
        'binaryPath': p.join(temp.path, 'does-not-exist', 'demo-cli'),
      });
      await manager.probeClis();
      expect(manager.cliProbes['demo']?.available, isFalse);
    });

    test('early refresh shares the startup download and cannot be overwritten by stale cache', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));
      final temp = Directory.systemTemp.createTempSync('kpm-early-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final assets = _DelayedCatalog();
      final bun = _FakeBun();
      addTearDown(bun.dispose);
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: p.join(temp.path, 'kernels'),
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: assets,
        environment: () async => const {},
      );
      addTearDown(manager.dispose);
      final init = manager.initialize();
      await assets.reading.future;
      final refresh = manager.refreshCatalog();
      await Future<void>.delayed(Duration.zero);
      assets.resume.complete();
      await init;
      expect(await refresh, isTrue);
      expect(manager.catalog.map((entry) => entry.id), ['fresh']);
      expect(assets.downloads, 1);
    });

    test('downloads catalog.json and its icons from the plugins repository, '
        'keeping the last copy when offline', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">'
          '<rect width="16" height="16"/></svg>';
      final temp = Directory.systemTemp.createTempSync('kpm-catalog-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final kernelsDir = p.join(temp.path, 'kernels');
      var interrupt = false;
      var duplicate = false;
      var oversizedIcon = false;
      final requested = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        requested.add(req.uri.path);
        if (oversizedIcon && req.uri.path == '/demo/icon-dark.svg') {
          req.response.add(List.filled(maxPluginIconBytes, 32));
          req.response.add([32]);
          await req.response.close();
          return;
        }
        if (interrupt && req.uri.path.startsWith('/demo/')) {
          // Lose the staged directory after the manifest has been written.
          for (final dir in Directory(
            kernelsDir,
          ).listSync().whereType<Directory>()) {
            if (p.basename(dir.path).startsWith('.catalog.staging-')) {
              dir.deleteSync(recursive: true);
            }
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final body = switch (req.uri.path) {
          '/catalog.json' => jsonEncode([
            if (duplicate)
              {'id': 'demo', 'label': 'Other', 'source': 'github:o/r/demo'},
            {
              'id': 'demo',
              'label': 'Demo',
              'source': 'github:owner/repo/demo',
              'icon': {'svg': './icon.svg', 'svgDark': './icon-dark.svg'},
            },
            {
              'id': 'evil',
              'label': 'Evil',
              'source': 'github:owner/repo/evil',
              'icon': {'svg': '../../escape.svg'},
            },
          ]),
          '/demo/icon.svg' || '/demo/icon-dark.svg' || '/escape.svg' => svg,
          _ => null,
        };
        req.response.statusCode = body == null
            ? HttpStatus.notFound
            : HttpStatus.ok;
        if (body != null) req.response.write(body);
        await req.response.close();
      });

      IoPluginRuntimeAssets assetsAt(String baseUrl) => IoPluginRuntimeAssets(
        kernelsDir: kernelsDir,
        environment: const {},
        client: HttpClient.new,
        catalogBaseUrl: baseUrl,
      );
      final assets = assetsAt('http://127.0.0.1:${server.port}');
      expect(await assets.loadCatalog(), isEmpty);
      expect(await assets.ensureCatalogIcons(), isNull);

      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: assets,
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      // initialize shows the (empty) cache, then swaps in the download.
      await manager.initialize();
      for (var i = 0; i < 500 && manager.catalog.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.catalog.map((e) => e.id), ['demo', 'evil']);
      final iconDir = manager.catalogIconDir!;
      expect(
        Directory(iconDir).listSync().map((e) => p.basename(e.path)).toSet(),
        {'catalog.json', 'demo.svg', 'demo-dark.svg'},
      );
      expect(requested, isNot(contains('/escape.svg')));

      final iconBuilder = manager.catalogIconOf(manager.catalog.first)!;
      final light = iconBuilder(16, Colors.black) as SvgPicture;
      final dark = iconBuilder(16, Colors.white) as SvgPicture;
      expect(
        p.basename((light.bytesLoader as SvgFileLoader).file.path),
        'demo.svg',
      );
      expect(
        p.basename((dark.bytesLoader as SvgFileLoader).file.path),
        'demo-dark.svg',
      );

      duplicate = true;
      expect(await manager.refreshCatalog(), isFalse);
      expect((await assets.loadCatalog()).map((e) => e.label), [
        'Demo',
        'Evil',
      ]);
      duplicate = false;
      oversizedIcon = true;
      expect(await manager.refreshCatalog(), isTrue);
      expect(File(p.join(iconDir, 'demo-dark.svg')).existsSync(), isFalse);
      expect(File(p.join(iconDir, 'demo.svg')).existsSync(), isTrue);
      oversizedIcon = false;

      // A failed final rename must also preserve the copy on disk.
      interrupt = true;
      expect(await manager.refreshCatalog(), isFalse);
      expect((await assets.loadCatalog()).map((e) => e.id), ['demo', 'evil']);
      expect(File(p.join(iconDir, 'demo.svg')).existsSync(), isTrue);

      // Offline: the download fails and the last copy stays.
      final offline = assetsAt('http://127.0.0.1:1');
      expect(await offline.refreshCatalog(), isNull);
      expect((await offline.loadCatalog()).map((e) => e.id), ['demo', 'evil']);
      expect(await offline.ensureCatalogIcons(), iconDir);
    });

    test('the catalog\'s tools and features are listed apart from its '
        'kernels, their pictures downloaded with the others; the tools are '
        'offered as it comes, and from the last copy when offline', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));
      FeaturePlugins.restore(const [], (_) {});

      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">'
          '<rect width="16" height="16"/></svg>';
      final catalog = [
        {'id': 'demo', 'label': 'Demo', 'source': 'github:owner/repo/demo'},
        {
          'id': 'schedule',
          'type': 'feature',
          'label': {'en': 'Scheduled tasks'},
        },
        {
          'id': 'squeeze',
          'type': 'tool',
          'label': 'Squeeze',
          'icon': {'svg': './icon.svg'},
          'tool': {
            'binary': 'squeeze',
            'release': {
              'base':
                  'https://github.com/owner/squeeze/releases/latest/download',
              'assets': {'darwin-arm64': 'squeeze.tar.gz'},
            },
          },
        },
      ];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = switch (req.uri.path) {
          '/catalog.json' => jsonEncode(catalog),
          '/squeeze/icon.svg' => svg,
          _ => null,
        };
        req.response.statusCode = body == null
            ? HttpStatus.notFound
            : HttpStatus.ok;
        if (body != null) req.response.write(body);
        await req.response.close();
      });

      final temp = Directory.systemTemp.createTempSync('kpm-listings-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final kernelsDir = p.join(temp.path, 'kernels');
      final bun = _FakeBun();
      addTearDown(bun.dispose);
      IoKernelPluginManager managerAt(String baseUrl) {
        final manager = IoKernelPluginManager(
          secrets: MemorySecretStore(),
          bun: bun,
          kernelsDir: kernelsDir,
          logsDir: p.join(temp.path, 'logs'),
          runtimeAssets: IoPluginRuntimeAssets(
            kernelsDir: kernelsDir,
            environment: const {},
            client: HttpClient.new,
            catalogBaseUrl: baseUrl,
          ),
          environment: () async => const {},
        );
        addTearDown(() async {
          await manager.disposeAll();
          manager.dispose();
        });
        return manager;
      }

      final manager = managerAt('http://127.0.0.1:${server.port}');
      final tools = ToolPlugins(manager, runtime: (_, _) => _NoRuntime());
      addTearDown(tools.dispose);
      await manager.initialize();
      for (var i = 0; i < 500 && manager.listings.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Nothing that is not a kernel is among what is installed and probed.
      expect(manager.catalog.map((e) => e.id), ['demo']);
      expect(manager.listings.map((e) => (e.id, e.type)), [
        ('schedule', CatalogEntryType.feature),
        ('squeeze', CatalogEntryType.tool),
      ]);
      expect(
        File(p.join(manager.catalogIconDir!, 'squeeze.svg')).existsSync(),
        isTrue,
      );

      // The tool is offered, under its own picture, off; the part of the
      // app the catalog lists is the app's to register, not the catalog's.
      final offered = FeaturePlugins.all.single;
      expect(offered.id, 'squeeze');
      expect(offered.iconBuilder, isNotNull);
      expect(FeaturePlugins.isOn('squeeze'), isFalse);

      // The app started again with no network: offered still.
      tools.dispose();
      expect(FeaturePlugins.all, isEmpty);
      final offline = managerAt('http://127.0.0.1:1');
      final again = ToolPlugins(offline, runtime: (_, _) => _NoRuntime());
      addTearDown(again.dispose);
      await offline.initialize();
      expect(offline.listings.map((e) => e.id), ['schedule', 'squeeze']);
      expect(FeaturePlugins.all.single.id, 'squeeze');
    });

    test('the catalog that could not be had as the app started is asked for '
        'again, and no more once it is had or the manager is gone', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      var asked = 0;
      var failing = 2;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/catalog.json') {
          asked++;
          if (asked > failing) {
            req.response.write(
              jsonEncode([
                {'id': 'demo', 'label': 'Demo', 'source': 'github:o/r/demo'},
              ]),
            );
          } else {
            // A network that lets the try down.
            req.response.statusCode = HttpStatus.serviceUnavailable;
          }
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final temp = Directory.systemTemp.createTempSync('kpm-retry-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final bun = _FakeBun();
      addTearDown(bun.dispose);
      IoKernelPluginManager managerIn(String folder) => IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: p.join(temp.path, folder),
        logsDir: p.join(temp.path, 'logs'),
        runtimeAssets: IoPluginRuntimeAssets(
          kernelsDir: p.join(temp.path, folder),
          environment: const {},
          client: HttpClient.new,
          catalogBaseUrl: 'http://127.0.0.1:${server.port}',
        ),
        environment: () async => const {},
        catalogRetries: const [
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
        ],
      );

      // Twice let down, had on the third try: shown with nobody asking.
      final manager = managerIn('a');
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
      });
      await manager.initialize();
      expect(manager.catalog, isEmpty);
      for (var i = 0; i < 500 && manager.catalog.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.catalog.map((e) => e.id), ['demo']);
      expect(asked, 3);
      // Had: not asked for again.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(asked, 3);

      // A manual success also cancels a pending startup retry.
      asked = 0;
      failing = 1;
      final manual = managerIn('manual');
      addTearDown(manual.dispose);
      await manual.initialize();
      expect(await manual.refreshCatalog(), isFalse); // shared with startup
      expect(await manual.refreshCatalog(), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(asked, 2);

      // Never had: the tries there are, then no more.
      asked = 0;
      failing = 1 << 30;
      final unlucky = managerIn('b');
      await unlucky.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(asked, 4);
      expect(unlucky.catalog, isEmpty);

      // Gone before its next try: that one is not made.
      asked = 0;
      final gone = managerIn('c');
      await gone.initialize();
      for (var i = 0; i < 500 && asked == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await gone.disposeAll();
      gone.dispose();
      final then = asked;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(asked, then);
      await unlucky.disposeAll();
      unlucky.dispose();
    });

    test('persists models-cache.json across restart, emits runtime stage and friendly error on runtime failure, and fires currentChanges', () async {
      final temp = Directory.systemTemp.createTempSync('kpm-cache-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final kernelsDir = p.join(temp.path, 'kernels');
      final logsDir = p.join(temp.path, 'logs');
      final localDir = Directory(p.join(temp.path, 'dep-plugin'))
        ..createSync(recursive: true);
      File(p.join(localDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'dep-plugin',
          'version': '1.0.0',
          'main': 'index.ts',
          'dependencies': {'left-pad': '^1.0.0'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'dep-p',
            'label': 'Dep Plugin',
          },
        }),
      );
      File(p.join(localDir.path, 'index.ts'))
          .writeAsStringSync('export default {};');

      final failingBun = _FakeBun();
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: failingBun,
        runtimeAssets: _FakeAssets(),
        environment: () async => const {},
      );
      await expectLater(
        installer.install(LocalPluginSource(localDir.path, link: false)),
        throwsA(
          isA<PluginInstallException>().having(
            (e) => e.message,
            'message',
            allOf(
              equals('Could not prepare the plugin runtime.'),
              isNot(matches(RegExp('bun', caseSensitive: false))),
            ),
          ),
        ),
      );

      final progressBun = _ProgressBun();
      final stages = <String>[];
      final okInstaller = PluginInstaller(
        kernelsDir: p.join(temp.path, 'kernels2'),
        bunRuntime: progressBun,
        runtimeAssets: _FakeAssets(),
        runner: _OkRunner(),
        environment: () async => const {},
      );
      await okInstaller.install(
        LocalPluginSource(localDir.path, link: false),
        onProgress: (stage, _) {
          if (stages.isEmpty || stages.last != stage) stages.add(stage);
        },
      );
      const allowed = {
        'runtime',
        'fetching',
        'extracting',
        'dependencies',
        'installing',
        'done',
      };
      expect(
        stages,
        containsAll(['runtime', 'dependencies', 'installing', 'done']),
      );
      expect(stages.every(allowed.contains), isTrue);

      // Model cache round-trip + currentChanges notification.
      final prevCurrent = KernelPluginManager.current;
      var currentNotifications = 0;
      void onCurrent() => currentNotifications++;
      KernelPluginManager.currentChanges.addListener(onCurrent);
      addTearDown(() {
        KernelPluginManager.currentChanges.removeListener(onCurrent);
        KernelPluginManager.current = prevCurrent;
      });

      final m1 = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: failingBun,
        kernelsDir: kernelsDir,
        logsDir: logsDir,
        runtimeAssets: _FakeAssets(),
        environment: () async => const {},
      );
      KernelPluginManager.current = m1;
      expect(currentNotifications, 1);
      await m1.initialize();
      await m1.install(LocalPluginSource(localDir.path, link: true));
      m1.recordPluginModels(
        'dep-p',
        const [KernelOption('fast', 'Fast', Icons.hub_outlined, 'Quick')],
        efforts: const {
          '*': [KernelOption('low', 'Low', Icons.speed_rounded, '')],
        },
      );
      await m1.disposeAll();
      m1.dispose();

      final m2 = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: failingBun,
        kernelsDir: kernelsDir,
        logsDir: logsDir,
        runtimeAssets: _FakeAssets(),
        environment: () async => const {},
      );
      addTearDown(() async {
        await m2.disposeAll();
        m2.dispose();
        failingBun.dispose();
        progressBun.dispose();
      });
      await m2.initialize();
      expect(m2.cachedModelsOf('dep-p').single.id, 'fast');
      expect(m2.cachedEffortsOf('dep-p')['*']?.single.id, 'low');
      expect(m2.hasLoadedModels('dep-p'), isFalse);

      // refreshPluginModels never throws and sanitizes runtime errors.
      await m2.refreshPluginModels('dep-p', cwd: temp.path);
      expect(m2.isLoadingModels('dep-p'), isFalse);
      expect(
        m2.modelLoadError('dep-p'),
        'Could not prepare the plugin runtime.',
      );
      expect(
        m2.modelLoadError('dep-p'),
        isNot(matches(RegExp('bun', caseSensitive: false))),
      );
      // checkHealth also wraps runtime failures cleanly without mentioning Bun.
      final health = await m2.checkHealth('dep-p');
      expect(health.status, KernelHealthStatus.failed);
      expect(health.message, 'Could not prepare the plugin runtime.');

      // PluginInstallException.message mentioning bun is also sanitized.
      final leakyBun = _ThrowingBun(
        const PluginInstallException('Failed to spawn bun runtime'),
      );
      final m3 = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: leakyBun,
        kernelsDir: kernelsDir,
        logsDir: logsDir,
        runtimeAssets: _FakeAssets(),
        environment: () async => const {},
      );
      addTearDown(() async {
        await m3.disposeAll();
        m3.dispose();
        leakyBun.dispose();
      });
      await m3.initialize();
      await m3.refreshPluginModels('dep-p', cwd: temp.path);
      expect(
        m3.modelLoadError('dep-p'),
        'Could not prepare the plugin runtime.',
      );
    });
  });
}

class _ProgressBun extends BunRuntime {
  @override
  BunInstall? get current => null;
  @override
  bool get downloading => false;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  String? configuredPath;
  @override
  Future<BunInstall?> detect() async => null;
  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.5);
    return const BunInstall(
      executable: '/fake/bun',
      version: '1.4.2',
      source: BunSource.managed,
    );
  }

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      ensureInstalled(onProgress: onProgress);
}

class _ThrowingBun extends _FakeBun {
  _ThrowingBun(this.failure);

  final Object failure;

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) async => throw failure;
}

class _OkRunner implements CommandRunner {
  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async => const CommandResult(0);
}
