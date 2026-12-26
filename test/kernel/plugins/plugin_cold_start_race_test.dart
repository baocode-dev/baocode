import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/plugins/plugin_tools.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  _FakeAssets({this.entries = const []});

  final List<CatalogEntry> entries;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => entries;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

InstalledPluginRecord _record({
  required String id,
  bool enabled = true,
  PluginCliSpec? cli,
}) => InstalledPluginRecord(
  id: id,
  name: '@baocode/kernel-$id',
  version: '0.1.0',
  source: 'file:/synthetic/$id',
  enabled: enabled,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    id: id,
    name: '@baocode/kernel-$id',
    version: '0.1.0',
    label: 'Plugin $id',
    description: 'Synthetic plugin $id',
    entry: './index.js',
    cli: cli,
  ),
);

void main() {
  late Directory tempDir;
  late String kernelsDir;
  late String logsDir;
  late String binDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('plugin_cold_start_race_');
    kernelsDir = p.join(tempDir.path, 'kernels');
    logsDir = p.join(tempDir.path, 'logs');
    binDir = p.join(tempDir.path, 'bin');
    Directory(kernelsDir).createSync(recursive: true);
    Directory(logsDir).createSync(recursive: true);
    Directory(binDir).createSync(recursive: true);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  void writeInstalled(List<InstalledPluginRecord> records) {
    File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'plugins': [for (final r in records) r.toJson()],
      }),
    );
  }

  void writeModelsCache(Map<String, List<Map<String, Object?>>> plugins) {
    File(p.join(kernelsDir, 'models-cache.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'plugins': {
          for (final MapEntry(:key, :value) in plugins.entries)
            key: {'models': value},
        },
      }),
    );
  }

  test(
    'reading enabledPlugins during initialize does not poison cache and '
    'preserves cachedModelsOf after initialization',
    () async {
      writeInstalled([
        _record(id: 'alpha', enabled: true),
        _record(id: 'beta', enabled: false),
      ]);
      writeModelsCache({
        'alpha': [
          {'id': 'alpha-model-1', 'label': 'Alpha Model 1'},
        ],
      });

      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: _FakeBun(),
        kernelsDir: kernelsDir,
        logsDir: logsDir,
        dataDir: tempDir.path,
        runtimeAssets: _FakeAssets(),
        environment: () async => {'PATH': binDir},
      );
      addTearDown(manager.dispose);

      final snapshots = <List<String>>[];
      manager.addListener(() {
        snapshots.add([for (final r in manager.enabledPlugins) r.id]);
      });

      // Kick off cold-start initialization without awaiting it first,
      // mirroring main.dart's unawaited(pluginManager.initialize()).
      final initFuture = manager.initialize();

      // Synchronous read before installed.json finishes loading must return
      // empty transiently without memoizing an empty _enabledPluginsCache.
      expect(manager.initialized, isFalse);
      expect(manager.enabledPlugins, isEmpty);

      await initFuture;

      expect(manager.initialized, isTrue);
      final afterFirst = manager.enabledPlugins;
      final afterSecond = manager.enabledPlugins;
      expect([for (final r in afterFirst) r.id], ['alpha']);
      expect(identical(afterFirst, afterSecond), isTrue);
      expect(snapshots, contains(equals(['alpha'])));
      expect(
        manager.cachedModelsOf('alpha').map((m) => m.id).toList(),
        ['alpha-model-1'],
      );
    },
  );

  test(
    'PluginTools.listOf awaits ready and runs CLI probes during cold start',
    () async {
      final presentBinary = File(p.join(binDir, 'fake-present-cli'))
        ..writeAsStringSync('#!/bin/sh\n');
      expect(presentBinary.existsSync(), isTrue);

      writeInstalled([
        _record(
          id: 'cli-present',
          cli: const PluginCliSpec(binary: 'fake-present-cli'),
        ),
        _record(
          id: 'cli-missing',
          cli: const PluginCliSpec(binary: 'fake-missing-cli-absent'),
        ),
        _record(id: 'no-cli'),
      ]);

      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: _FakeBun(),
        kernelsDir: kernelsDir,
        logsDir: logsDir,
        dataDir: tempDir.path,
        runtimeAssets: _FakeAssets(
          entries: const [
            CatalogEntry(
              id: 'catalog-cli',
              name: '@baocode/kernel-catalog-cli',
              label: 'Catalog CLI',
              description: 'Catalog plugin with CLI spec',
              source: 'bundled:catalog-cli',
              bundled: true,
              cli: PluginCliSpec(binary: 'fake-present-cli'),
            ),
          ],
        ),
        environment: () async => {'PATH': binDir},
      );
      addTearDown(manager.dispose);

      // Call plugin_list concurrently while initialize() is still in flight.
      final initFuture = manager.initialize();
      final result = await PluginTools.listOf(
        const {'include_catalog': true},
        manager: manager,
      );
      await initFuture;

      expect(manager.initialized, isTrue);

      final installed = (result['installed'] as List)
          .cast<Map<String, Object?>>();
      final byId = {for (final item in installed) item['id'] as String: item};

      expect(byId.keys, containsAll(['cli-present', 'cli-missing', 'no-cli']));
      expect(byId['cli-present']!['cliFound'], isTrue);
      expect(
        byId['cli-present']!['cliPath'],
        equals(presentBinary.path),
      );
      expect(byId['cli-missing']!['cliFound'], isFalse);
      expect(byId['cli-missing']!['cliPath'], isNull);
      expect(byId['no-cli']!['cliFound'], isNull);
      expect(byId['no-cli']!['cliPath'], isNull);

      final catalog = (result['catalog'] as List)
          .cast<Map<String, Object?>>();
      final catalogEntry = catalog.singleWhere(
        (item) => item['id'] == 'catalog-cli',
      );
      expect(catalogEntry['cliFound'], isTrue);
      expect(catalogEntry['cliPath'], equals(presentBinary.path));
    },
  );
}
