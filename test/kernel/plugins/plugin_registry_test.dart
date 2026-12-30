import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/kernel/agent_kernel.dart' show KernelContext;
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_installer.dart';
import 'package:baocode/kernel/plugins/plugin_registry.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/plugins/plugin_transport_factory_io.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/update/update_settings.dart';
import 'package:baocode/update/update_signature.dart';
import 'package:baocode/update/version.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../tool/bundle_kernel_host.dart' show buildDeterministicTarGz;

class _FakeBun extends BunRuntime {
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
  }) => Future.error(StateError('no runtime'));

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      ensureInstalled();
}

class _FakeAssets implements PluginRuntimeAssets {
  _FakeAssets({
    required this.runtimeVersion,
    required this.runtimeDir,
    this.entries = const [],
    this.onExtract,
  });

  String? runtimeVersion;
  final String runtimeDir;
  final List<CatalogEntry> entries;
  final Future<void> Function(String id, String destDir)? onExtract;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async {
    final ver = runtimeVersion;
    if (ver == null) return null;
    return KernelHostRuntimePaths(
      directory: runtimeDir,
      version: ver,
      runnerPath: p.join(runtimeDir, 'runner.js'),
      sdkPath: p.join(runtimeDir, 'sdk.js'),
      acpPath: p.join(runtimeDir, 'acp.js'),
    );
  }

  @override
  Future<List<CatalogEntry>> loadCatalog() async => entries;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {
    await onExtract!(id, destDir);
  }
}

class _IdleChannel implements PluginTransportChannel {
  final StreamController<String> _out = StreamController.broadcast();
  final StreamController<String> _err = StreamController.broadcast();
  final Completer<int> _exit = Completer<int>();
  bool closed = false;

  @override
  Stream<String> get stdoutLines => _out.stream;
  @override
  Stream<String> get stderrLines => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    final msg = jsonDecode(line) as Map;
    final id = msg['id'];
    if (id != null) {
      final result = msg['method'] == 'plugin/checkHealth'
          ? const {'status': 'ready'}
          : const {'protocolVersion': 2};
      _out.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_out.isClosed) await _out.close();
    if (!_err.isClosed) await _err.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

class _FakeClaudeTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _out.done;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      final id = message['request_id'];
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': const {'commands': <Object?>[], 'models': <Object?>[]},
        },
      });
    }
  }

  @override
  void close() {
    if (!_out.isClosed) unawaited(_out.close());
  }
}

String _pkgJson({
  required String id,
  String version = '0.1.0',
  String entry = './index.js',
  String? minAppVersion,
}) => jsonEncode({
  'name': '@baocode/kernel-$id',
  'version': version,
  'main': entry,
  'baocode': {
    'type': 'kernel',
    'apiVersion': 2,
    'id': id,
    'label': 'Plugin $id',
    'description': 'Test plugin $id',
    'minAppVersion': ?minAppVersion,
  },
});

({Uint8List bytes, String sha256, String rev}) _packPlugin({
  required Directory scratch,
  required String id,
  required String version,
  required String marker,
  String? manifestId,
  String? minAppVersion,
}) {
  final dir = Directory(
    p.join(scratch.path, 'pkg-$id-$version-${marker.hashCode}'),
  )..createSync(recursive: true);
  File(p.join(dir.path, 'package.json')).writeAsStringSync(
    _pkgJson(
      id: manifestId ?? id,
      version: version,
      minAppVersion: minAppVersion,
    ),
  );
  File(p.join(dir.path, 'index.js')).writeAsStringSync(
    'export const MARKER = "$marker"; export default { createSession() { return {}; } };\n',
  );
  final rev = computePluginContentRev(dir.path);
  final bytes = buildDeterministicTarGz(dir, topLevelPrefix: id);
  final sha256 = '${crypto.sha256.convert(bytes)}'.toLowerCase();
  return (bytes: bytes, sha256: sha256, rev: rev);
}

PluginRegistryEntry _signEntry({
  required String seed,
  required int hostApi,
  required String id,
  required String version,
  required String rev,
  required int generation,
  required Uri url,
  required int size,
  required String sha256,
  String? minAppVersion,
}) => PluginRegistryEntry(
  hostApi: hostApi,
  id: id,
  version: version,
  rev: rev,
  generation: generation,
  minAppVersion: minAppVersion,
  url: url,
  size: size,
  sha256: sha256,
  signature: UpdateSignature.sign(
    payload: PluginRegistrySignature.entryPayload(
      hostApi: hostApi,
      id: id,
      rev: rev,
      generation: generation,
      minAppVersion: minAppVersion,
      size: size,
      sha256: sha256,
    ),
    seed: seed,
  ),
);

PluginRegistryIndex _signIndex({
  required String seed,
  required int hostApi,
  required int generation,
  required Map<String, PluginRegistryEntry> plugins,
}) => PluginRegistryIndex(
  hostApi: hostApi,
  generation: generation,
  generatedAt: '2026-12-17T16:00:00Z',
  plugins: plugins,
  signature: UpdateSignature.sign(
    payload: PluginRegistrySignature.indexPayload(
      hostApi: hostApi,
      generation: generation,
      entries: plugins.values,
    ),
    seed: seed,
  ),
);

void main() {
  final previousHttpOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousHttpOverrides);

  group('PluginRegistry & BundledPluginRef', () {
    test('signs, verifies, and rejects tampered index or entry', () {
      final seed = UpdateSignature.generateSeed();
      final pub = UpdateSignature.publicKeyOf(seed);
      final sha = 'a' * 64;
      final url = Uri.parse(
        'https://dl.baocode.dev/plugins/api-1/codex-0123456789abcdef.tar.gz',
      );
      final entry = _signEntry(
        seed: seed,
        hostApi: 1,
        id: 'codex',
        version: '0.1.0',
        rev: '0123456789abcdef',
        generation: 100,
        url: url,
        size: 123,
        sha256: sha,
        minAppVersion: '2.0.14',
      );
      expect(entry.verifySignature(publicKey: pub), isTrue);

      final index = _signIndex(
        seed: seed,
        hostApi: 1,
        generation: 100,
        plugins: {'codex': entry},
      );
      final manifestUrl = defaultPluginRegistryIndexUrl(hostApi: 1);
      final parsed = PluginRegistryIndex.fromJson(
        index.toJson(),
        manifestUrl: manifestUrl,
      );
      expect(parsed.verifySignature(publicKey: pub), isTrue);

      // Domain separation: UpdateSignature.payload cannot verify as plugin.
      final appSig = UpdateSignature.sign(
        payload: UpdateSignature.payload(
          version: '0.1.0',
          platform: 'codex',
          size: 123,
          sha256: sha,
        ),
        seed: seed,
      );
      final forged = PluginRegistryEntry(
        hostApi: 1,
        id: 'codex',
        version: '0.1.0',
        rev: '0123456789abcdef',
        generation: 100,
        url: url,
        size: 123,
        sha256: sha,
        signature: appSig,
      );
      expect(forged.verifySignature(publicKey: pub), isFalse);

      // Tampered minAppVersion fails signature verification.
      final tamperedJson = index.toJson();
      ((tamperedJson['plugins']! as Map)['codex']! as Map)['minAppVersion'] =
          '1.0.0';
      final tampered = PluginRegistryIndex.fromJson(
        tamperedJson,
        manifestUrl: manifestUrl,
      );
      expect(tampered.verifySignature(publicKey: pub), isFalse);

      // Disallowed host rejected on default manifest URL.
      final evilJson = index.toJson();
      ((evilJson['plugins']! as Map)['codex']! as Map)['url'] =
          'https://evil.example.com/codex.tar.gz';
      expect(
        () => PluginRegistryIndex.fromJson(evilJson, manifestUrl: manifestUrl),
        throwsA(isA<PluginRegistryException>()),
      );
    });

    test('parses BundledPluginRef and rejects legacy bare bundled', () {
      expect(BundledPluginRef.tryParse(null), isNull);
      expect(BundledPluginRef.tryParse('bundled'), isNull);
      expect(BundledPluginRef.tryParse('main'), isNull);

      final b = BundledPluginRef.tryParse(
        BundledPluginRef.bundled(2, 'abc12345', rev: '0123456789abcdef'),
      )!;
      expect(b.isRegistry, isFalse);
      expect(b.hostApi, 2);
      expect(b.runtimeVersion, 'abc12345');
      expect(b.generation, 0);
      expect(b.rev, '0123456789abcdef');

      final r = BundledPluginRef.tryParse(
        BundledPluginRef.registry(2, 'abc12345', 4200, 'fedcba9876543210'),
      )!;
      expect(r.isRegistry, isTrue);
      expect(r.hostApi, 2);
      expect(r.runtimeVersion, 'abc12345');
      expect(r.generation, 4200);
      expect(r.rev, 'fedcba9876543210');
    });

    test('detects only unpinned legacy official GitHub source', () {
      expect(
        isLegacyOfficialGitHubSource(
          'github:baocode-dev/baocode/kernels/plugins/codex',
          'codex',
        ),
        isTrue,
      );
      expect(
        isLegacyOfficialGitHubSource(
          'github:baocode-dev/baocode/kernels/plugins/codex@my-branch',
          'codex',
        ),
        isFalse,
      );
      expect(
        isLegacyOfficialGitHubSource(
          'github:someone-else/baocode/kernels/plugins/codex',
          'codex',
        ),
        isFalse,
      );
      expect(
        isLegacyOfficialGitHubSource(
          'github:baocode-dev/baocode/kernels/plugins/pi',
          'codex',
        ),
        isFalse,
      );
    });

    test(
      'computePluginContentRev is deterministic and ignores test/node_modules',
      () {
        final tmp = Directory.systemTemp.createTempSync('plug-rev-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        File(p.join(tmp.path, 'index.js')).writeAsStringSync('console.log(1);');
        File(p.join(tmp.path, 'package.json')).writeAsStringSync('{}');
        final rev1 = computePluginContentRev(tmp.path);
        Directory(p.join(tmp.path, 'node_modules', 'x'))
            .createSync(recursive: true);
        File(p.join(tmp.path, 'node_modules', 'x', 'a.js'))
            .writeAsStringSync('x');
        Directory(p.join(tmp.path, 'test')).createSync();
        File(p.join(tmp.path, 'test', 't.test.ts')).writeAsStringSync('t');
        expect(computePluginContentRev(tmp.path), rev1);
        File(p.join(tmp.path, 'index.js')).writeAsStringSync('console.log(2);');
        expect(computePluginContentRev(tmp.path), isNot(rev1));
      },
    );
  });

  group('minAppVersion & verifyStaged', () {
    test(
      'parses, serializes, and enforces minAppVersion before replace',
      () async {
        final tmp = Directory.systemTemp.createTempSync('plug-minver-');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final valid = KernelPluginManifest.parse(
          jsonDecode(_pkgJson(id: 'demo', minAppVersion: '2.1.0')) as Map,
        );
        expect(valid.minAppVersion, '2.1.0');
        expect(
          valid.isCompatibleWithApp(AppVersion.parse('2.0.14+47')),
          isFalse,
        );
        expect(valid.isCompatibleWithApp(AppVersion.parse('2.1.0')), isTrue);
        expect(valid.isCompatibleWithApp(AppVersion.parse('2.1.0+1')), isTrue);
        expect(
          KernelPluginManifest.fromJson(valid.toJson()).minAppVersion,
          '2.1.0',
        );
        expect(
          () => KernelPluginManifest.parse(
            jsonDecode(_pkgJson(id: 'demo', minAppVersion: 'not-a-ver')) as Map,
          ),
          throwsFormatException,
        );

        final src = Directory(p.join(tmp.path, 'src'))..createSync();
        File(p.join(src.path, 'package.json')).writeAsStringSync(
          _pkgJson(id: 'demo', version: '2.0.0', minAppVersion: '9.0.0'),
        );
        File(p.join(src.path, 'index.js'))
            .writeAsStringSync('export default {};');

        final installer = PluginInstaller(
          kernelsDir: p.join(tmp.path, 'kernels'),
          bunRuntime: _FakeBun(),
          runtimeAssets: _FakeAssets(
            runtimeVersion: 'r1',
            runtimeDir: tmp.path,
          ),
          appVersion: AppVersion.parse('2.0.14+47'),
        );
        var beforeReplaceCalled = false;
        await expectLater(
          installer.install(
            LocalPluginSource(src.path, link: false),
            beforeReplace: (_) async => beforeReplaceCalled = true,
          ),
          throwsA(
            isA<PluginInstallException>().having(
              (e) => e.message,
              'message',
              contains('9.0.0'),
            ),
          ),
        );
        expect(beforeReplaceCalled, isFalse);
        expect(
          Directory(p.join(tmp.path, 'kernels', 'installed', 'demo'))
              .existsSync(),
          isFalse,
        );
      },
    );

    test('verifyStaged failure blocks update without stopping or touching existing install', () async {
      final tmp = Directory.systemTemp.createTempSync('plug-verify-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final src = Directory(p.join(tmp.path, 'src'))..createSync();
      File(p.join(src.path, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'demo', version: '1.0.0'));
      File(p.join(src.path, 'index.js'))
          .writeAsStringSync('export default "v1";');

      final installer = PluginInstaller(
        kernelsDir: p.join(tmp.path, 'kernels'),
        bunRuntime: _FakeBun(),
        runtimeAssets: _FakeAssets(runtimeVersion: 'r1', runtimeDir: tmp.path),
      );
      await installer.install(LocalPluginSource(src.path, link: false));

      File(p.join(src.path, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'demo', version: '2.0.0'));
      File(p.join(src.path, 'index.js'))
          .writeAsStringSync('throw new Error("boom");');

      var beforeReplaceCalled = false;
      await expectLater(
        installer.install(
          LocalPluginSource(src.path, link: false),
          verifyStaged: (_, _) async => throw StateError('handshake failed'),
          beforeReplace: (_) async => beforeReplaceCalled = true,
        ),
        throwsA(isA<PluginInstallException>()),
      );
      expect(beforeReplaceCalled, isFalse);
      expect(
        File(p.join(tmp.path, 'kernels', 'installed', 'demo', 'index.js'))
            .readAsStringSync(),
        'export default "v1";',
      );
    });
  });

  group('IoKernelPluginManager startup sync & signed hot updates', () {
    test('syncs legacy, runtime-updated, hostApi-bumped, and legacy GitHub installs; leaves linked and pinned untouched', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final tmp = Directory.systemTemp.createTempSync('plug-sync-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final kernelsDir = p.join(tmp.path, 'kernels');
      Directory(p.join(kernelsDir, 'installed')).createSync(recursive: true);

      final linkedDir = Directory(p.join(tmp.path, 'linked-dev'))..createSync();
      File(p.join(linkedDir.path, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'pi', version: '0.9.9-dev'));
      File(p.join(linkedDir.path, 'index.js')).writeAsStringSync('// dev');

      void seedInstalled(String id, String version) {
        final d = Directory(p.join(kernelsDir, 'installed', id))
          ..createSync(recursive: true);
        File(p.join(d.path, 'package.json'))
            .writeAsStringSync(_pkgJson(id: id, version: version));
        File(p.join(d.path, 'index.js')).writeAsStringSync('// $version');
      }

      seedInstalled('codex', '0.1.0-old');
      seedInstalled('gemini', '0.1.0-old');
      seedInstalled('amp', '0.1.0-old');
      seedInstalled('crush', '0.1.0-old');
      seedInstalled('droid', '0.1.0-pinned');

      InstalledPluginRecord rec(
        String id,
        String version,
        String source,
        String? ref, {
        bool enabled = true,
        String? linkedPath,
      }) => InstalledPluginRecord(
        id: id,
        name: '@baocode/kernel-$id',
        version: version,
        source: source,
        resolvedRef: ref,
        enabled: enabled,
        linkedPath: linkedPath,
        installedAt: DateTime.utc(2026, 1, 1),
        manifest: KernelPluginManifest.parse(
          jsonDecode(_pkgJson(id: id, version: version)) as Map,
        ),
      );

      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'registryHostApi': 1,
          'registryGeneration': 9999,
          'plugins': [
            rec(
              'codex',
              '0.1.0-old',
              'bundled:codex',
              'bundled',
              enabled: false,
            ).toJson(),
            rec(
              'gemini',
              '0.1.0-old',
              'github:baocode-dev/baocode/kernels/plugins/gemini',
              'main',
            ).toJson(),
            rec(
              'amp',
              '0.1.0-old',
              'bundled:amp',
              BundledPluginRef.bundled(1, 'rt-old', rev: '1111111111111111'),
            ).toJson(),
            rec(
              'crush',
              '0.1.0-old',
              'bundled:crush',
              BundledPluginRef.registry(1, 'rt-new', 500, '2222222222222222'),
            ).toJson(),
            rec(
              'droid',
              '0.1.0-pinned',
              'github:baocode-dev/baocode/kernels/plugins/droid@feat',
              'feat',
            ).toJson(),
            rec(
              'pi',
              '0.9.9-dev',
              'local:${linkedDir.path}',
              null,
              linkedPath: linkedDir.path,
            ).toJson(),
          ],
        }),
      );

      final extracted = <String>[];
      final assets = _FakeAssets(
        runtimeVersion: 'rt-new',
        runtimeDir: tmp.path,
        entries: [
          for (final id in const [
            'codex',
            'gemini',
            'amp',
            'crush',
            'droid',
            'pi',
          ])
            CatalogEntry(
              id: id,
              name: '@baocode/kernel-$id',
              label: id,
              description: id,
              source: 'bundled:$id',
              bundled: true,
            ),
        ],
        onExtract: (id, destDir) async {
          extracted.add(id);
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: '1.0.0-bundled'));
          File(p.join(destDir, 'index.js')).writeAsStringSync('// bundled-$id');
        },
      );

      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: assets,
        hostApi: 2, // Bumped from 1 -> 2, so even crush on rt-new resets.
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();
      expect(extracted, unorderedEquals(['codex', 'gemini', 'amp', 'crush']));

      final byId = {for (final r in manager.installed) r.id: r};
      expect(byId['codex']!.enabled, isFalse); // preserved
      expect(byId['codex']!.version, '1.0.0-bundled');
      expect(byId['gemini']!.source, 'bundled:gemini'); // migrated back
      expect(byId['gemini']!.resolvedRef, startsWith('bundled:api2:rt-new:'));
      expect(byId['amp']!.resolvedRef, startsWith('bundled:api2:rt-new:'));
      expect(byId['crush']!.resolvedRef, startsWith('bundled:api2:rt-new:'));
      expect(
        byId['droid']!.source,
        'github:baocode-dev/baocode/kernels/plugins/droid@feat',
      );
      expect(byId['pi']!.isLinked, isTrue);
      expect(byId['pi']!.version, '0.9.9-dev');
    });

    test('background checkRegistryUpdates applies verified hotfix, respects baseline, rollback, minAppVersion, busy sessions, and update.mode=none', () async {
      final saved = List.of(KernelRegistry.all);
      addTearDown(() => KernelRegistry.use(saved));

      final tmp = Directory.systemTemp.createTempSync('plug-hot-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final seed = UpdateSignature.generateSeed();
      final pub = UpdateSignature.publicKeyOf(seed);

      final v2Codex = _packPlugin(
        scratch: tmp,
        id: 'codex',
        version: '0.1.1',
        marker: 'hotfix-2',
      );
      final v2Gemini = _packPlugin(
        scratch: tmp,
        id: 'gemini',
        version: '0.1.1',
        marker: 'too-new',
        minAppVersion: '9.0.0',
      );
      final v2Pi = _packPlugin(
        scratch: tmp,
        id: 'pi',
        version: '0.1.1',
        marker: 'busy-pi',
      );

      late HttpServer server;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final base = 'http://127.0.0.1:${server.port}';
      final indexUrl = Uri.parse('$base/api-1/index.json');

      PluginRegistryIndex? servedIndex;
      server.listen((req) {
        if (req.uri.path == '/api-1/index.json') {
          if (servedIndex == null) {
            req.response
              ..statusCode = HttpStatus.notFound
              ..close();
            return;
          }
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(servedIndex.toJson()))
            ..close();
          return;
        }
        if (req.uri.path == '/api-1/codex-${v2Codex.rev}.tar.gz') {
          req.response
            ..add(v2Codex.bytes)
            ..close();
          return;
        }
        if (req.uri.path == '/api-1/gemini-${v2Gemini.rev}.tar.gz') {
          req.response
            ..add(v2Gemini.bytes)
            ..close();
          return;
        }
        if (req.uri.path == '/api-1/pi-${v2Pi.rev}.tar.gz') {
          req.response
            ..add(v2Pi.bytes)
            ..close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
      });

      final assets = _FakeAssets(
        runtimeVersion: 'rt1',
        runtimeDir: tmp.path,
        entries: [
          for (final id in const ['codex', 'gemini', 'pi'])
            CatalogEntry(
              id: id,
              name: '@baocode/kernel-$id',
              label: id,
              description: id,
              source: 'bundled:$id',
              bundled: true,
            ),
        ],
        onExtract: (id, destDir) async {
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: '0.1.0'));
          File(p.join(destDir, 'index.js')).writeAsStringSync(
            'export const MARKER = "bundled-$id"; export default {};\n',
          );
        },
      );

      final kernelsDir = p.join(tmp.path, 'kernels');
      final bun = _FakeBun();
      final settings = UserSettings(
        p.join(tmp.path, 'settings.json'),
        debounce: Duration.zero,
      );
      await settings.update(UpdateMode.settingKey, UpdateMode.automatic.value);
      var failVerify = false;
      final installer = PluginInstaller(
        kernelsDir: kernelsDir,
        bunRuntime: bun,
        runtimeAssets: assets,
        client: HttpClient.new,
        appVersion: AppVersion.parse('2.0.14+47'),
        hostApi: 1,
        environment: () async => const {},
      );
      final manager = IoKernelPluginManager(
        settings: settings,
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: assets,
        installer: installer,
        appVersion: AppVersion.parse('2.0.14+47'),
        hostApi: 1,
        baselineGeneration: 1000,
        pluginRegistryUrl: indexUrl,
        registryPublicKey: pub,
        channelFactoryFor: (_) =>
            (_) async => _IdleChannel(),
        verifyStaged: (_, _) async {
          if (failVerify) throw StateError('bad plugin');
        },
        environment: () async => const {},
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      await manager.initialize();
      await manager.install(const BundledPluginSource('codex'));
      await manager.install(const BundledPluginSource('gemini'));
      await manager.install(const BundledPluginSource('pi'));

      // Start an active session on pi so background update must skip it.
      final piSession = manager.createSession(
        'pi',
        const KernelContext(cwd: '/tmp'),
      )!;
      piSession.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 1. 404 returns empty cleanly.
      expect(await manager.checkRegistryUpdates(), isEmpty);

      // 2. Older generation (<= baseline 1000) is ignored (no test-build downgrade).
      servedIndex = _signIndex(
        seed: seed,
        hostApi: 1,
        generation: 1000,
        plugins: {
          'codex': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'codex',
            version: '0.1.1',
            rev: v2Codex.rev,
            generation: 1000,
            url: Uri.parse('$base/api-1/codex-${v2Codex.rev}.tar.gz'),
            size: v2Codex.bytes.length,
            sha256: v2Codex.sha256,
          ),
        },
      );
      expect(await manager.checkRegistryUpdates(), isEmpty);

      // 3. Newer generation (2000), but verifyStaged fails -> codex untouched.
      servedIndex = _signIndex(
        seed: seed,
        hostApi: 1,
        generation: 2000,
        plugins: {
          'codex': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'codex',
            version: '0.1.1',
            rev: v2Codex.rev,
            generation: 2000,
            url: Uri.parse('$base/api-1/codex-${v2Codex.rev}.tar.gz'),
            size: v2Codex.bytes.length,
            sha256: v2Codex.sha256,
          ),
          'gemini': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'gemini',
            version: '0.1.1',
            rev: v2Gemini.rev,
            generation: 2000,
            minAppVersion: '9.0.0',
            url: Uri.parse('$base/api-1/gemini-${v2Gemini.rev}.tar.gz'),
            size: v2Gemini.bytes.length,
            sha256: v2Gemini.sha256,
          ),
          'pi': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'pi',
            version: '0.1.1',
            rev: v2Pi.rev,
            generation: 2000,
            url: Uri.parse('$base/api-1/pi-${v2Pi.rev}.tar.gz'),
            size: v2Pi.bytes.length,
            sha256: v2Pi.sha256,
          ),
        },
      );
      failVerify = true;
      expect(await manager.checkRegistryUpdates(), isEmpty);
      expect(
        manager.installed.firstWhere((r) => r.id == 'codex').version,
        '0.1.0',
      );

      // 4. verifyStaged passes -> codex updates; gemini skipped (minAppVersion); pi skipped (busy).
      failVerify = false;
      final applied = await manager.checkRegistryUpdates();
      expect(applied.map((r) => r.id), ['codex']);
      final codexRec = manager.installed.firstWhere((r) => r.id == 'codex');
      expect(codexRec.source, 'bundled:codex');
      expect(
        codexRec.resolvedRef,
        BundledPluginRef.registry(1, 'rt1', 2000, v2Codex.rev),
      );
      expect(
        File(p.join(manager.installDirOf('codex')!, 'index.js'))
            .readAsStringSync(),
        contains('hotfix-2'),
      );
      expect(
        manager.installed.firstWhere((r) => r.id == 'gemini').version,
        '0.1.0',
      );
      expect(
        manager.installed.firstWhere((r) => r.id == 'pi').version,
        '0.1.0',
      );

      // 5. Manual update on gemini surfaces clear minAppVersion error.
      await expectLater(
        manager.update('gemini'),
        throwsA(
          isA<PluginInstallException>().having(
            (e) => e.message,
            'message',
            contains('9.0.0'),
          ),
        ),
      );

      // 6. Manual update on codex when registry is 404 keeps the registry hotfix (no downgrade).
      servedIndex = null;
      final kept = await manager.update('codex');
      expect(kept.resolvedRef, codexRec.resolvedRef);

      // 7. update.mode = none blocks background checks even when pi becomes idle.
      piSession.dispose();
      await settings.update(UpdateMode.settingKey, UpdateMode.none.value);
      servedIndex = _signIndex(
        seed: seed,
        hostApi: 1,
        generation: 3000,
        plugins: {
          'pi': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'pi',
            version: '0.1.1',
            rev: v2Pi.rev,
            generation: 3000,
            url: Uri.parse('$base/api-1/pi-${v2Pi.rev}.tar.gz'),
            size: v2Pi.bytes.length,
            sha256: v2Pi.sha256,
          ),
        },
      );
      expect(await manager.checkRegistryUpdates(), isEmpty);
      expect(manager.availableUpdates['pi']?.isCommunity, isFalse);

      // 8. Re-enabling automatic mode applies pi hotfix now that it is idle.
      await settings.update(UpdateMode.settingKey, UpdateMode.automatic.value);
      final appliedPi = await manager.checkRegistryUpdates();
      expect(appliedPi.map((r) => r.id), ['pi']);
      expect(manager.availableUpdates.containsKey('pi'), isFalse);

      // 9. Replaying older index generation (2000 < 3000) is ignored.
      final rollbackCodex = _packPlugin(
        scratch: tmp,
        id: 'codex',
        version: '0.0.1',
        marker: 'old',
      );
      servedIndex = _signIndex(
        seed: seed,
        hostApi: 1,
        generation: 2000,
        plugins: {
          'codex': _signEntry(
            seed: seed,
            hostApi: 1,
            id: 'codex',
            version: '0.0.1',
            rev: rollbackCodex.rev,
            generation: 2000,
            url: Uri.parse('$base/api-1/codex-${rollbackCodex.rev}.tar.gz'),
            size: rollbackCodex.bytes.length,
            sha256: rollbackCodex.sha256,
          ),
        },
      );
      expect(await manager.checkRegistryUpdates(), isEmpty);
      expect(
        manager.installed.firstWhere((r) => r.id == 'codex').version,
        '0.1.1',
      );
    });

    test('startPluginTransport, checkHealth, and ClaudeCodeKernel wait for in-flight startup bundled sync', () async {
      final tmp = Directory.systemTemp.createTempSync('plug-race-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final kernelsDir = p.join(tmp.path, 'kernels');
      final installedDir = p.join(kernelsDir, 'installed', 'antigravity');
      Directory(installedDir).createSync(recursive: true);
      File(p.join(installedDir, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'antigravity', version: '0.1.0-old'));
      File(p.join(installedDir, 'index.js')).writeAsStringSync('// old-plugin');

      final oldRecord = InstalledPluginRecord(
        id: 'antigravity',
        name: '@baocode/kernel-antigravity',
        version: '0.1.0-old',
        source: 'bundled:antigravity',
        resolvedRef: BundledPluginRef.bundled(
          1,
          'rt-old',
          rev: '1111111111111111',
        ),
        enabled: true,
        installedAt: DateTime.utc(2026, 12, 18),
        manifest: KernelPluginManifest.parse(
          jsonDecode(_pkgJson(id: 'antigravity', version: '0.1.0-old'))
              as Map<Object?, Object?>,
        ),
      );
      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [oldRecord.toJson()],
        }),
      );

      final extractStarted = Completer<void>();
      final allowExtract = Completer<void>();
      final assets = _FakeAssets(
        runtimeVersion: 'rt-new',
        runtimeDir: tmp.path,
        entries: const [
          CatalogEntry(
            id: 'antigravity',
            name: '@baocode/kernel-antigravity',
            label: 'Antigravity',
            description: 'Antigravity',
            source: 'bundled:antigravity',
            bundled: true,
          ),
        ],
        onExtract: (id, destDir) async {
          if (!extractStarted.isCompleted) extractStarted.complete();
          await allowExtract.future;
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: '0.1.0-new'));
          File(p.join(destDir, 'index.js')).writeAsStringSync('// new-plugin');
        },
      );

      final observedAtSpawn = <String>[];
      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: assets,
        hostApi: 1,
        environment: () async => const {},
        channelFactoryFor: (_) => (req) async {
          observedAtSpawn.add(
            File(p.join(req.pluginDir, 'index.js')).readAsStringSync(),
          );
          return _IdleChannel();
        },
      );
      final prevManager = KernelPluginManager.current;
      KernelPluginManager.current = manager;
      addTearDown(() async {
        KernelPluginManager.current = prevManager;
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      // Kick off startup initialization without awaiting it (like main.dart).
      final initFuture = manager.initialize();
      await extractStarted.future;

      // At this point `_loadInstalled()` already exposed the stale record while
      // `_syncBundledPluginsOnStartup()` is still extracting the new bundle.
      expect(manager.initialized, isFalse);
      expect(manager.installedById('antigravity')?.version, '0.1.0-old');

      // Concurrently start a transport, check health, and prepare a kernel on
      // `@plugin:antigravity/...`.
      var transportResolved = false;
      final transportFuture =
          startPluginTransport(
            'antigravity',
            ClaudeLaunch(cwd: tmp.path, pluginId: 'antigravity'),
          ).then((t) {
            transportResolved = true;
            return t;
          });
      var healthResolved = false;
      final healthFuture = manager.checkHealth('antigravity').then((h) {
        healthResolved = true;
        return h;
      });
      final kernelLaunches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        KernelContext(
          cwd: tmp.path,
          settings: const {'model': '@plugin:antigravity/gemini-4-neon'},
        ),
        providers: ModelProviders.memory(),
        start: (launch) async {
          kernelLaunches.add(launch);
          return _FakeClaudeTransport();
        },
      );
      addTearDown(kernel.dispose);
      kernel.prepare();

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transportResolved, isFalse);
      expect(healthResolved, isFalse);
      expect(kernelLaunches, isEmpty);
      expect(observedAtSpawn, isEmpty);

      // Finish startup sync; all waiters should proceed against the synced code.
      allowExtract.complete();
      await initFuture;
      final transport = await transportFuture;
      addTearDown(transport.close);
      final health = await healthFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(health.status.name, 'ready');
      expect(observedAtSpawn, ['// new-plugin']);
      expect(manager.installedById('antigravity')?.version, '0.1.0-new');
      expect(kernelLaunches, hasLength(1));
      expect(kernelLaunches.single.pluginId, 'antigravity');
    });

    test('_syncBundledPluginsOnStartup stops any pre-existing process before replacing its directory', () async {
      final tmp = Directory.systemTemp.createTempSync('plug-sync-stop-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final kernelsDir = p.join(tmp.path, 'kernels');
      final installedDir = p.join(kernelsDir, 'installed', 'antigravity');
      Directory(installedDir).createSync(recursive: true);
      File(p.join(installedDir, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'antigravity', version: '0.1.0-old'));
      File(p.join(installedDir, 'index.js')).writeAsStringSync('// old-plugin');

      final oldRecord = InstalledPluginRecord(
        id: 'antigravity',
        name: '@baocode/kernel-antigravity',
        version: '0.1.0-old',
        source: 'bundled:antigravity',
        resolvedRef: BundledPluginRef.bundled(
          1,
          'rt-old',
          rev: '1111111111111111',
        ),
        enabled: true,
        installedAt: DateTime.utc(2026, 12, 18),
        manifest: KernelPluginManifest.parse(
          jsonDecode(_pkgJson(id: 'antigravity', version: '0.1.0-old'))
              as Map<Object?, Object?>,
        ),
      );
      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [oldRecord.toJson()],
        }),
      );

      final extractStarted = Completer<void>();
      final allowExtract = Completer<void>();
      final assets = _FakeAssets(
        runtimeVersion: 'rt-new',
        runtimeDir: tmp.path,
        entries: const [
          CatalogEntry(
            id: 'antigravity',
            name: '@baocode/kernel-antigravity',
            label: 'Antigravity',
            description: 'Antigravity',
            source: 'bundled:antigravity',
            bundled: true,
          ),
        ],
        onExtract: (id, destDir) async {
          if (!extractStarted.isCompleted) extractStarted.complete();
          await allowExtract.future;
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: '0.1.0-new'));
          File(p.join(destDir, 'index.js')).writeAsStringSync('// new-plugin');
        },
      );

      final channels = <_IdleChannel>[];
      final observedAtSpawn = <String>[];
      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: assets,
        hostApi: 1,
        environment: () async => const {},
        channelFactoryFor: (_) => (req) async {
          observedAtSpawn.add(
            File(p.join(req.pluginDir, 'index.js')).readAsStringSync(),
          );
          final ch = _IdleChannel();
          channels.add(ch);
          return ch;
        },
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      final initFuture = manager.initialize();
      await extractStarted.future;

      // Simulate a direct synchronous caller spawning a process before sync finishes.
      final earlySession = manager.createSession(
        'antigravity',
        KernelContext(cwd: tmp.path),
      )!;
      addTearDown(earlySession.dispose);
      expect(await earlySession.ensureCreated(), isTrue);
      expect(channels, hasLength(1));
      expect(channels.single.closed, isFalse);
      expect(observedAtSpawn, ['// old-plugin']);

      // Completing startup sync must stop and drop the stale process before replacing.
      allowExtract.complete();
      await initFuture;
      expect(channels.single.closed, isTrue);

      // Next call spawns a fresh process reading the synced package directory.
      final health = await manager.checkHealth('antigravity');
      expect(health.status.name, 'ready');
      expect(channels, hasLength(2));
      expect(observedAtSpawn, ['// old-plugin', '// new-plugin']);
    });

    test('ClaudeCodeKernel, refreshPluginModels/Quota/Status wait even before _loadInstalled finishes, and dispose during ready spawns no process', () async {
      final tmp = Directory.systemTemp.createTempSync('plug-early-race-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final kernelsDir = p.join(tmp.path, 'kernels');
      final installedDir = p.join(kernelsDir, 'installed', 'antigravity');
      Directory(installedDir).createSync(recursive: true);
      File(p.join(installedDir, 'package.json'))
          .writeAsStringSync(_pkgJson(id: 'antigravity', version: '0.1.0-old'));
      File(p.join(installedDir, 'index.js')).writeAsStringSync('// old-plugin');

      final oldRecord = InstalledPluginRecord(
        id: 'antigravity',
        name: '@baocode/kernel-antigravity',
        version: '0.1.0-old',
        source: 'bundled:antigravity',
        resolvedRef: BundledPluginRef.bundled(
          1,
          'rt-old',
          rev: '1111111111111111',
        ),
        enabled: true,
        installedAt: DateTime.utc(2026, 12, 18),
        manifest: KernelPluginManifest.parse(
          jsonDecode(_pkgJson(id: 'antigravity', version: '0.1.0-old'))
              as Map<Object?, Object?>,
        ),
      );
      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [oldRecord.toJson()],
        }),
      );

      final allowExtract = Completer<void>();
      final assets = _FakeAssets(
        runtimeVersion: 'rt-new',
        runtimeDir: tmp.path,
        entries: const [
          CatalogEntry(
            id: 'antigravity',
            name: '@baocode/kernel-antigravity',
            label: 'Antigravity',
            description: 'Antigravity',
            source: 'bundled:antigravity',
            bundled: true,
          ),
        ],
        onExtract: (id, destDir) async {
          await allowExtract.future;
          Directory(destDir).createSync(recursive: true);
          File(p.join(destDir, 'package.json'))
              .writeAsStringSync(_pkgJson(id: id, version: '0.1.0-new'));
          File(p.join(destDir, 'index.js')).writeAsStringSync('// new-plugin');
        },
      );

      final observedAtSpawn = <String>[];
      final bun = _FakeBun();
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: assets,
        hostApi: 1,
        environment: () async => const {},
        channelFactoryFor: (_) => (req) async {
          observedAtSpawn.add(
            File(p.join(req.pluginDir, 'index.js')).readAsStringSync(),
          );
          return _IdleChannel();
        },
      );
      final prevManager = KernelPluginManager.current;
      KernelPluginManager.current = manager;
      addTearDown(() async {
        KernelPluginManager.current = prevManager;
        await manager.disposeAll();
        manager.dispose();
        bun.dispose();
      });

      // Start initialize() and IMMEDIATELY call prepare/refresh before
      // `_loadInstalled()` has even read installed.json (`installed` is empty).
      final initFuture = manager.initialize();
      expect(manager.installed, isEmpty);

      final kernelLaunches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        KernelContext(
          cwd: tmp.path,
          settings: const {'model': '@plugin:antigravity/gemini-4-neon'},
        ),
        providers: ModelProviders.memory(),
        start: (launch) async {
          kernelLaunches.add(launch);
          return _FakeClaudeTransport();
        },
      );
      addTearDown(kernel.dispose);
      kernel.prepare();
      final statusFuture = manager.refreshPluginStatus('antigravity');
      final quotaFuture = manager.refreshPluginQuota('antigravity');

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kernelLaunches, isEmpty);
      expect(observedAtSpawn, isEmpty);

      allowExtract.complete();
      await initFuture;
      await statusFuture;
      await quotaFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Kernel must NOT fall back to Claude Code; it must launch antigravity.
      expect(kernelLaunches, hasLength(1));
      expect(kernelLaunches.single.pluginId, 'antigravity');
      expect(observedAtSpawn, ['// new-plugin']);

      // Disposing a manager while callers are awaiting `ready` must not spawn.
      final extract2Started = Completer<void>();
      final allowExtract2 = Completer<void>();
      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [oldRecord.toJson()],
        }),
      );
      var spawnsAfterDispose = 0;
      final bun2 = _FakeBun();
      final manager2 = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: bun2,
        kernelsDir: kernelsDir,
        logsDir: p.join(tmp.path, 'logs'),
        runtimeAssets: _FakeAssets(
          runtimeVersion: 'rt-new',
          runtimeDir: tmp.path,
          entries: const [
            CatalogEntry(
              id: 'antigravity',
              name: '@baocode/kernel-antigravity',
              label: 'Antigravity',
              description: 'Antigravity',
              source: 'bundled:antigravity',
              bundled: true,
            ),
          ],
          onExtract: (id, destDir) async {
            if (!extract2Started.isCompleted) extract2Started.complete();
            await allowExtract2.future;
            Directory(destDir).createSync(recursive: true);
            File(p.join(destDir, 'package.json'))
                .writeAsStringSync(_pkgJson(id: id, version: '0.1.0-new'));
            File(p.join(destDir, 'index.js'))
                .writeAsStringSync('// new-plugin');
          },
        ),
        hostApi: 1,
        environment: () async => const {},
        channelFactoryFor: (_) => (_) async {
          spawnsAfterDispose++;
          return _IdleChannel();
        },
      );
      addTearDown(bun2.dispose);

      final init2 = manager2.initialize();
      await extract2Started.future;
      final healthAfterDispose = manager2.checkHealth('antigravity');
      final warmAfterDispose = manager2.warmPlugin('antigravity');
      await manager2.disposeAll();
      manager2.dispose();
      allowExtract2.complete();
      await init2;
      final h = await healthAfterDispose;
      await warmAfterDispose;
      expect(h.status.name, 'failed');
      expect(spawnsAfterDispose, 0);
    });
  });
}
