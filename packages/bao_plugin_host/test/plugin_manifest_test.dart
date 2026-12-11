import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bao_manifest_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> writePlugin(
    Directory root,
    String folder,
    Map<String, Object?> manifest, {
    String entryContent = 'export function activate() {}',
    bool createEntry = true,
  }) async {
    final pluginDir = Directory(p.join(root.path, folder))..createSync(recursive: true);
    await File(p.join(pluginDir.path, 'plugin.json')).writeAsString(jsonEncode(manifest));
    if (createEntry) {
      final main = '${manifest['main'] ?? 'index.ts'}';
      final entryFile = File(p.join(pluginDir.path, main));
      await entryFile.parent.create(recursive: true);
      await entryFile.writeAsString(entryContent);
    }
  }

  test('scans manifests, merges config defaults, and enforces enabled/disabled', () async {
    await writePlugin(tempDir, 'alpha', {
      'id': 'alpha',
      'name': 'Alpha Plugin',
      'version': '1.0.0',
      'main': 'index.ts',
      'contributes': {
        'models': {
          'providers': ['alpha-llm'],
          'interceptors': ['alpha/*'],
        },
        'kernels': ['alpha-agent'],
      },
      'configSchema': {
        'properties': {
          'timeout': {'type': 'number', 'default': 5000},
          'nested': {
            'type': 'object',
            'default': {'a': 1, 'b': 2},
          },
        },
      },
      'defaultConfig': {'prefix': 'hi'},
    });

    await writePlugin(tempDir, 'beta', {
      'id': 'beta',
      'name': 'Beta Plugin',
      'version': '0.2.0',
      'main': 'src/main.ts',
      'contributes': {'kernels': ['beta-agent']},
    });

    final errors = <String>[];
    final plugins = await PluginScanner.scan(
      PluginDiscoveryConfig(
        searchDirs: [tempDir.path],
        disabledIds: const {'beta'},
        pluginConfigs: const {
          'alpha': {
            'prefix': 'override',
            'nested': {'b': 99},
          },
        },
      ),
      onError: (path, err) => errors.add('$path: $err'),
    );

    expect(errors, isEmpty);
    expect(plugins.map((p) => p.id), ['alpha', 'beta']);

    final alpha = plugins.first;
    expect(alpha.enabled, isTrue);
    expect(alpha.manifest.contributes.modelProviders, ['alpha-llm']);
    expect(alpha.manifest.contributes.modelInterceptors, ['alpha/*']);
    expect(alpha.manifest.contributes.kernels, ['alpha-agent']);
    expect(alpha.config['timeout'], 5000);
    expect(alpha.config['prefix'], 'override');
    expect(alpha.config['nested'], {'a': 1, 'b': 99});

    final beta = plugins.last;
    expect(beta.enabled, isFalse);
  });

  test('rejects path traversal in main and skips invalid siblings cleanly', () async {
    await writePlugin(
      tempDir,
      'evil',
      {
        'id': 'evil',
        'name': 'Evil',
        'version': '1.0.0',
        'main': '../escape.ts',
      },
      createEntry: false,
    );
    await writePlugin(tempDir, 'good', {
      'id': 'good',
      'name': 'Good',
      'version': '1.0.0',
      'main': 'index.ts',
    });

    final errors = <Object>[];
    final plugins = await PluginScanner.scan(
      PluginDiscoveryConfig(searchDirs: [tempDir.path]),
      onError: (_, err) => errors.add(err),
    );

    expect(plugins.map((p) => p.id), ['good']);
    expect(errors, hasLength(1));
    expect(errors.single, isA<PluginManifestException>());
  });

  test('later searchDirs override earlier ones for duplicate plugin id', () async {
    final globalDir = Directory(p.join(tempDir.path, 'global'))..createSync();
    final localDir = Directory(p.join(tempDir.path, 'local'))..createSync();

    await writePlugin(globalDir, 'shared', {
      'id': 'shared',
      'name': 'Global Version',
      'version': '1.0.0',
      'main': 'index.ts',
    });
    await writePlugin(localDir, 'shared', {
      'id': 'shared',
      'name': 'Local Version',
      'version': '2.0.0',
      'main': 'index.ts',
    });

    final plugins = await PluginScanner.scan(
      PluginDiscoveryConfig(
        searchDirs: [globalDir.path, localDir.path],
        enabledIds: const {'shared'},
      ),
    );

    expect(plugins, hasLength(1));
    expect(plugins.single.manifest.version, '2.0.0');
    expect(plugins.single.manifest.name, 'Local Version');
  });
}
