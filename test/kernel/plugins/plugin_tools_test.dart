import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart' show KernelCapability;
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_skill.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/l10n/app_localizations_vi.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/kernel/plugins/plugin_tools.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _forbiddenUserFacing = RegExp(
  r'\bbunx?(?:\.exe)?\b|--ignore-scripts|\bkernel\b|内核',
  caseSensitive: false,
);

const _simpleSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<circle cx="12" cy="12" r="10" fill="#3B82F6"/></svg>';

const _darkSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<circle cx="12" cy="12" r="10" fill="#F8FAFC"/></svg>';

void _expectNoForbiddenTerms(String text) {
  expect(
    _forbiddenUserFacing.hasMatch(text),
    isFalse,
    reason: 'Unexpected internal term in user-facing text: $text',
  );
}

InstalledPluginRecord _makeRecord({
  required String id,
  String? name,
  String? label,
  String version = '0.1.0',
  String source = 'file:/tmp/example',
  bool enabled = true,
  String? linkedPath,
  PluginCliSpec? cli,
  List<PluginConfigField> configSchema = const [],
}) => InstalledPluginRecord(
  id: id,
  name: name ?? 'baocode-plugin-$id',
  version: version,
  source: source,
  enabled: enabled,
  linkedPath: linkedPath,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    id: id,
    name: name ?? 'baocode-plugin-$id',
    version: version,
    label: label ?? id,
    description: 'Test plugin $id',
    entry: 'src/index.ts',
    cli: cli,
    configSchema: configSchema,
  ),
);

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager({
    List<InstalledPluginRecord>? installed,
    List<CatalogEntry>? catalog,
    Map<String, PluginCliProbe>? cliProbes,
  }) : _installed = List.of(installed ?? const []),
       _catalog = List.of(catalog ?? const []),
       _cliProbes = Map.of(cliProbes ?? const {});

  final List<InstalledPluginRecord> _installed;
  final List<CatalogEntry> _catalog;
  final Map<String, PluginCliProbe> _cliProbes;

  final List<PluginSource> installedSources = [];
  final List<({String id, bool enabled})> enabledCalls = [];
  final List<String> reloadCalls = [];
  final List<({String id, String? cwd})> refreshModelCalls = [];
  final List<({String id, bool deleteData})> uninstallCalls = [];
  int secretsReadCount = 0;

  Future<InstalledPluginRecord> Function(PluginSource source)? onInstall;
  Future<void> Function(String id)? onReload;
  Future<PluginHealthCheck> Function(String id)? onCheckHealth;
  Future<void> Function(String id, String? cwd)? onRefreshModels;
  Future<Map<String, String>> Function(String id)? onSecretsOf;
  final Map<String, String> logsById = {};
  final Map<String, Map<String, Object?>> configById = {};
  final Map<String, Map<String, String>> secretsById = {};
  final Map<String, List<KernelOption>> modelsById = {};
  final Map<String, String> modelErrorsById = {};

  @override
  BunRuntime get bun => BunRuntime.instance;

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  @override
  List<CatalogEntry> get catalog => List.unmodifiable(_catalog);

  @override
  Map<String, PluginCliProbe> get cliProbes => Map.unmodifiable(_cliProbes);

  @override
  bool get initialized => true;

  @override
  Future<void> initialize() async {}

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      modelsById[pluginId] ?? const [];

  @override
  String? modelLoadError(String pluginId, {String? host}) =>
      modelErrorsById[pluginId];

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    installedSources.add(source);
    if (onInstall != null) {
      final record = await onInstall!(source);
      _upsert(record);
      return record;
    }
    final record = switch (source) {
      BundledPluginSource(:final id) => _makeRecord(
        id: id,
        source: source.canonical,
      ),
      LocalPluginSource(:final path, :final link) => _makeRecord(
        id: 'local-demo',
        label: 'Local Demo',
        source: source.canonical,
        linkedPath: link ? path : null,
      ),
      GitHubPluginSource(:final repo) => _makeRecord(
        id: repo,
        source: source.canonical,
      ),
      NpmPluginSource(:final spec) => _makeRecord(
        id: 'npm-demo',
        name: spec,
        source: source.canonical,
      ),
    };
    _upsert(record);
    return record;
  }

  void _upsert(InstalledPluginRecord record) {
    final idx = _installed.indexWhere((r) => r.id == record.id);
    if (idx >= 0) {
      _installed[idx] = record;
    } else {
      _installed.add(record);
    }
  }

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) async => installedById(id)!;

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {
    uninstallCalls.add((id: id, deleteData: deleteData));
    _installed.removeWhere((r) => r.id == id);
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    enabledCalls.add((id: id, enabled: enabled));
    final idx = _installed.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      _installed[idx] = _installed[idx].copyWith(enabled: enabled);
    }
  }

  @override
  Future<void> reload(String id) async {
    reloadCalls.add(id);
    if (onReload != null) {
      await onReload!(id);
      return;
    }
    final idx = _installed.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      _installed[idx] = _installed[idx].copyWith(version: '0.2.0');
    }
  }

  @override
  Map<String, Object?> configOf(String id) => configById[id] ?? const {};

  @override
  Future<Map<String, String>> secretsOf(String id) async {
    secretsReadCount++;
    if (onSecretsOf != null) return onSecretsOf!(id);
    return secretsById[id] ?? const {};
  }

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {
    configById[id] = Map.of(values);
  }

  @override
  Future<PluginHealthCheck> checkHealth(String id) async {
    if (onCheckHealth != null) return onCheckHealth!(id);
    return const PluginHealthCheck(
      status: KernelHealthStatus.ready,
      message: 'CLI is ready.',
      version: '1.2.3',
    );
  }

  @override
  Future<void> refreshPluginModels(String pluginId, {String? cwd}) async {
    refreshModelCalls.add((id: pluginId, cwd: cwd));
    if (onRefreshModels != null) await onRefreshModels!(pluginId, cwd);
  }

  @override
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => logsById[id] ?? '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}

Directory _writePlugin(
  Directory parent,
  String dirName, {
  required Map<String, Object?> packageJson,
  Map<String, String> files = const {},
}) {
  final dir = Directory(p.join(parent.path, dirName))
    ..createSync(recursive: true);
  File(p.join(dir.path, 'package.json')).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(packageJson)}\n',
  );
  for (final MapEntry(:key, :value) in files.entries) {
    final file = File(p.join(dir.path, key));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(value);
  }
  return dir;
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('plugin_tools_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
    for (final name in PluginTools.names) {
      ClaudeSdkTools.unregister(name);
    }
  });

  group('PluginSkill', () {
    test('stale tracks null, unchanged, managed, and user-edited text', () {
      final current = PluginSkill.text();
      expect(PluginSkill.stale(null, current), isTrue);
      expect(PluginSkill.stale(current, current), isFalse);
      expect(
        PluginSkill.stale('${PluginSkill.marker}\noutdated', current),
        isTrue,
      );
      expect(
        PluginSkill.stale('# custom skill without marker', current),
        isFalse,
      );
    });

    test(
      'text contains accurate frontmatter, capabilities, helpers, and tools',
      () {
        final text = PluginSkill.text();
        expect(text, startsWith('---\nname: baocode-plugins\ndescription: "'));
        expect(text, contains(PluginSkill.marker));
        expect(text, contains(r'^[a-z0-9][a-z0-9-]{0,62}$'));
        expect(text, contains(r'`${turn.id}:reply`'));
        expect(text, contains('createAcpKernel'));
        expect(text, contains('defineKernel'));
        expect(text, contains('findExecutable'));
        expect(text, contains('parseUnifiedDiff'));
        expect(text, contains('splitPath'));
        expect(text, contains('parseCliArgs'));
        expect(text, contains('turn.notes'));
        expect(text, contains('emit.state({ sessionId'));
        expect(text, contains('workspace:*'));
        expect(text, contains('thesvg-color'));
        expect(text, contains('svgDark'));
        expect(text, contains('claude-code'));
        expect(text, contains('https://github.com/baocode-dev/baocode'));
        expect(text, contains('kernels/plugins/antigravity'));
        expect(text, contains('https://icon-sets.iconify.design'));
        expect(text, contains('api.iconify.design'));
        expect(text, contains('windowsHide: true'));

        expect(text, contains('`accounts`'));
        for (final cap in KernelCapability.values) {
          expect(text, contains('`${cap.name}`'));
        }
        for (final name in PluginTools.names) {
          expect(text, contains('mcp__baocode__$name'));
        }
      },
    );

    test(
      'installSkill writes, updates managed, and preserves manual edits',
      () async {
        final configDir = p.join(tempDir.path, 'claude-config');
        final skillFile = File(
          p.join(configDir, 'skills', PluginSkill.name, 'SKILL.md'),
        );

        await PluginTools.installSkill(configDir: configDir);
        expect(skillFile.existsSync(), isTrue);
        expect(skillFile.readAsStringSync(), PluginSkill.text());

        // Managed outdated file gets overwritten.
        skillFile.writeAsStringSync('${PluginSkill.marker}\nold body\n');
        await PluginTools.installSkill(configDir: configDir);
        expect(skillFile.readAsStringSync(), PluginSkill.text());

        // Unmarked file (user deleted marker) is preserved.
        const custom = '---\nname: baocode-plugins\n---\nMy custom notes.\n';
        skillFile.writeAsStringSync(custom);
        await PluginTools.installSkill(configDir: configDir);
        expect(skillFile.readAsStringSync(), custom);
      },
    );

    test('localized Build-with-Chat prompts put the placeholder on line 1 across all locales', () {
      for (final l10n in [
        AppLocalizationsEn(),
        AppLocalizationsZh(),
        AppLocalizationsVi(),
      ]) {
        final placeholder = l10n.pluginsCreatePromptPlaceholder;
        final prompt = l10n.pluginsCreatePrompt(placeholder);
        final firstLine = prompt.split('\n').first;
        expect(placeholder, isNotEmpty);
        expect(firstLine, contains(placeholder));
        expect(prompt, contains('https://github.com/baocode-dev/baocode'));
        expect(prompt, contains('https://icon-sets.iconify.design'));
        expect(prompt, contains('kernels/plugins/antigravity'));
        expect(prompt, contains('baocode-plugins'));
      }
    });
  });

  group('PluginTools registration & metadata', () {
    test('start is a no-op under FLUTTER_TEST', () async {
      PluginTools.start();
      final response = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      }, const ClaudeSdkCall(cwd: '/tmp'));
      final result = response['result']! as Map<String, Object?>;
      final tools = [
        for (final item in result['tools']! as List<Object?>)
          (item! as Map<String, Object?>)['name'],
      ];
      for (final name in PluginTools.names) {
        expect(tools, isNot(contains(name)));
      }
    });

    test(
      'buildTools exposes all 8 tools with clean descriptions and asksItself',
      () {
        final tools = PluginTools.buildTools(manager: () => null);
        expect([for (final t in tools) t.name], PluginTools.names);
        for (final tool in tools) {
          _expectNoForbiddenTerms(tool.description);
          final expectsSelfAsk =
              tool.name == PluginTools.install ||
              tool.name == PluginTools.uninstall;
          expect(tool.asksItself, expectsSelfAsk, reason: tool.name);
        }
      },
    );

    test('returns clear error when manager is null', () async {
      const expected = 'Plugin manager is not available on this platform.';
      const call = ClaudeSdkCall(cwd: '/tmp');

      expect((await PluginTools.listOf({}, manager: null))['error'], expected);
      expect(
        (await PluginTools.installOf(
          {'source': 'bundled:codex'},
          call,
          manager: null,
        ))['error'],
        expected,
      );
      expect(
        (await PluginTools.setEnabledOf({
          'id': 'a',
          'enabled': true,
        }, manager: null))['error'],
        expected,
      );
      expect(
        (await PluginTools.reloadOf({'id': 'a'}, manager: null))['error'],
        expected,
      );
      expect(
        (await PluginTools.checkOf({'id': 'a'}, call, manager: null))['error'],
        expected,
      );
      expect(
        (await PluginTools.logsOf({'id': 'a'}, manager: null))['error'],
        expected,
      );
      expect(
        (await PluginTools.uninstallOf(
          {'id': 'a'},
          call,
          manager: null,
        ))['error'],
        expected,
      );
    });
  });

  group('plugin_list', () {
    test(
      'lists installed plugins and optional catalog without leaking secrets',
      () async {
        final manager = _FakePluginManager(
          installed: [
            _makeRecord(
              id: 'codex',
              label: 'Codex',
              version: '1.0.0',
              source: 'bundled:codex',
              enabled: true,
              cli: const PluginCliSpec(
                binary: 'codex',
                installCommand: 'npm install -g @openai/codex',
              ),
              configSchema: const [
                PluginConfigField(
                  key: 'apiKey',
                  type: PluginConfigFieldType.string,
                  title: 'API key',
                  secret: true,
                ),
              ],
            ),
            _makeRecord(
              id: 'custom',
              label: 'Custom',
              source: 'file:/work/custom',
              enabled: false,
              linkedPath: '/work/custom',
            ),
          ],
          catalog: const [
            CatalogEntry(
              id: 'codex',
              name: '@baocode/kernel-codex',
              label: 'Codex',
              description: 'OpenAI Codex',
              source: 'bundled:codex',
              bundled: true,
            ),
            CatalogEntry(
              id: 'gemini',
              name: '@baocode/kernel-gemini',
              label: 'Gemini CLI',
              description: 'Google Gemini CLI',
              source: 'bundled:gemini',
              bundled: true,
              cli: PluginCliSpec(
                binary: 'gemini',
                installCommand: 'npm install -g @google/gemini-cli',
              ),
            ),
          ],
          cliProbes: const {
            'codex': PluginCliProbe(
              binary: 'codex',
              available: true,
              executable: '/usr/local/bin/codex',
            ),
          },
        );
        manager.secretsById['codex'] = {'apiKey': 'sk-top-secret-9999'};

        final basic = await PluginTools.listOf({}, manager: manager);
        expect(basic.containsKey('catalog'), isFalse);
        final installed = basic['installed']! as List<Object?>;
        expect(installed, hasLength(2));
        expect(installed[0], {
          'id': 'codex',
          'name': 'baocode-plugin-codex',
          'label': 'Codex',
          'version': '1.0.0',
          'enabled': true,
          'source': 'bundled:codex',
          'isOfficial': true,
          'linkedPath': null,
          'supportsRemote': false,
          'protocolMode': 'events',
          'cliFound': true,
          'cliBinary': 'codex',
          'cliPath': '/usr/local/bin/codex',
          'installCommand': 'npm install -g @openai/codex',
        });
        final second = installed[1]! as Map<String, Object?>;
        expect(second['isOfficial'], isFalse);
        expect(second['linkedPath'], '/work/custom');
        expect(second['enabled'], isFalse);

        final withCatalog = await PluginTools.listOf({
          'include_catalog': true,
        }, manager: manager);
        final encoded = jsonEncode(withCatalog);
        expect(encoded, isNot(contains('sk-top-secret-9999')));
        expect(manager.secretsReadCount, 0);

        final catalog = withCatalog['catalog']! as List<Object?>;
        expect(catalog, hasLength(2));
        expect((catalog[0]! as Map<String, Object?>)['installed'], isTrue);
        expect((catalog[1]! as Map<String, Object?>)['installed'], isFalse);
        expect((catalog[1]! as Map<String, Object?>)['cliBinary'], 'gemini');
      },
    );
  });

  group('plugin_validate', () {
    test('accepts valid TS plugin with icon and svgDark', () async {
      final dir = _writePlugin(
        tempDir,
        'valid-ts',
        packageJson: {
          'name': 'baocode-plugin-demo',
          'version': '0.3.0',
          'type': 'module',
          'files': ['src', 'icon.svg', 'icon-dark.svg'],
          'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'demo-ts',
            'label': 'Demo TS',
            'entry': './src/index.ts',
            'icon': {'svg': './icon.svg', 'svgDark': './icon-dark.svg'},
            'capabilities': ['model', 'images'],
            'configSchema': {
              'apiKey': {'type': 'string', 'secret': true},
              'maxTokens': {'type': 'number'},
            },
          },
        },
        files: {
          'src/index.ts': 'export default { createSession() {} };\n',
          'icon.svg': _simpleSvg,
          'icon-dark.svg': _darkSvg,
        },
      );

      final result = await PluginTools.validateOf({'path': dir.path});
      expect(result['valid'], isTrue);
      expect(result['errors'], isEmpty);
      expect(result['warnings'], isEmpty);
      expect(result['manifest'], {
        'apiVersion': 1,
        'id': 'demo-ts',
        'label': 'Demo TS',
        'version': '0.3.0',
        'entry': 'src/index.ts',
        'protocolMode': 'events',
        'supportsRemote': false,
        'capabilities': ['model', 'images'],
        'hasRuntimeDependencies': false,
      });
    });

    test(
      'accepts valid JS plugin using index.js fallback and cwd resolution',
      () async {
        _writePlugin(
          tempDir,
          'valid-js',
          packageJson: {
            'name': 'baocode-plugin-js',
            'version': '0.1.0',
            'baocode': {
              'type': 'kernel',
              'apiVersion': 1,
              'id': 'demo-js',
              'label': 'Demo JS',
            },
          },
          files: {'index.js': 'module.exports = { createSession() {} };\n'},
        );

        final result = await PluginTools.validateOf({
          'path': './valid-js',
        }, cwd: tempDir.path);
        expect(result['valid'], isTrue);
        expect(
          (result['manifest']! as Map<String, Object?>)['entry'],
          'index.js',
        );
        expect(
          result['warnings']! as List<String>,
          anyElement(contains('No baocode.icon')),
        );
      },
    );

    test('rejects missing entry, workspace:* deps, and reserved id', () async {
      final dir = _writePlugin(
        tempDir,
        'invalid-meta',
        packageJson: {
          'name': 'bad-plugin',
          'dependencies': {'@baocode/kernel-sdk': 'workspace:*'},
          'optionalDependencies': {'other-pkg': 'workspace:^'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'claude-code',
            'label': 'Bad',
            'entry': './src/missing.ts',
          },
        },
      );

      final result = await PluginTools.validateOf({'path': dir.path});
      expect(result['valid'], isFalse);
      final errors = result['errors']! as List<String>;
      expect(errors, anyElement(contains('dependencies.@baocode/kernel-sdk')));
      expect(errors, anyElement(contains('optionalDependencies.other-pkg')));
      expect(errors, anyElement(contains('reserved')));

      final missingEntry = _writePlugin(
        tempDir,
        'missing-entry',
        packageJson: {
          'name': 'missing-entry',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'missing-entry',
            'label': 'Missing',
            'entry': './src/does-not-exist.ts',
          },
        },
      );
      final missingResult = await PluginTools.validateOf({
        'path': missingEntry.path,
      });
      expect(missingResult['valid'], isFalse);
      expect(
        missingResult['errors']! as List<String>,
        anyElement(contains('does not exist')),
      );
    });

    test(
      'rejects path traversal in entry, icon, svgDark, and symlinks',
      () async {
        final outside = File(p.join(tempDir.path, 'outside.ts'))
          ..writeAsStringSync('export default {};');

        final entryTraversal = _writePlugin(
          tempDir,
          'trav-entry',
          packageJson: {
            'name': 'trav-entry',
            'baocode': {
              'type': 'kernel',
              'apiVersion': 1,
              'id': 'trav-entry',
              'label': 'Trav',
              'entry': '../outside.ts',
            },
          },
        );
        expect(
          (await PluginTools.validateOf({
            'path': entryTraversal.path,
          }))['valid'],
          isFalse,
        );

        final darkTraversal = _writePlugin(
          tempDir,
          'trav-dark',
          packageJson: {
            'name': 'trav-dark',
            'baocode': {
              'type': 'kernel',
              'apiVersion': 1,
              'id': 'trav-dark',
              'label': 'Trav Dark',
              'entry': './index.js',
              'icon': {'svg': './icon.svg', 'svgDark': '../outside.ts'},
            },
          },
          files: {'index.js': '', 'icon.svg': _simpleSvg},
        );
        final darkRes = await PluginTools.validateOf({
          'path': darkTraversal.path,
        });
        expect(darkRes['valid'], isFalse);
        expect(
          darkRes['errors']! as List<String>,
          anyElement(contains('escapes')),
        );

        final symlinkDir = _writePlugin(
          tempDir,
          'symlink-entry',
          packageJson: {
            'name': 'symlink-entry',
            'baocode': {
              'type': 'kernel',
              'apiVersion': 1,
              'id': 'symlink-entry',
              'label': 'Symlink',
              'entry': './index.ts',
            },
          },
        );
        Link(p.join(symlinkDir.path, 'index.ts')).createSync(outside.path);
        final symRes = await PluginTools.validateOf({'path': symlinkDir.path});
        expect(symRes['valid'], isFalse);
        expect(
          symRes['errors']! as List<String>,
          anyElement(contains('outside the package directory')),
        );
      },
    );

    test('warns on foreignObject, data:image/, large icon, missing files, and unmarked secrets', () async {
      final padded = ' ' * (70 * 1024);
      final dir = _writePlugin(
        tempDir,
        'warn-plugin',
        packageJson: {
          'name': 'warn-plugin',
          'files': ['src'],
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'warn-plugin',
            'label': 'Warn',
            'entry': './src/index.ts',
            'icon': {'svg': './icon.svg', 'svgDark': './missing-dark.svg'},
            'configSchema': {
              'apiKey': {'type': 'string'},
              'clientToken': {'type': 'string'},
              'maxTokens': {'type': 'string'},
            },
          },
        },
        files: {
          'src/index.ts': 'export default { createSession() {} };',
          'icon.svg':
              '<svg viewBox="0 0 24 24"><foreignObject/>'
              '<image href="data:image/png;base64,AA=="/>$padded</svg>',
        },
      );

      final result = await PluginTools.validateOf({'path': dir.path});
      expect(result['valid'], isFalse);
      final errors = result['errors']! as List<String>;
      expect(errors, anyElement(contains('missing-dark.svg')));

      final warnings = result['warnings']! as List<String>;
      expect(warnings, anyElement(contains('64 KB')));
      expect(warnings, anyElement(contains('<foreignObject>')));
      expect(warnings, anyElement(contains('data:image/')));
      expect(warnings, anyElement(contains('omits "icon.svg"')));
      expect(warnings, anyElement(contains('configSchema.apiKey')));
      expect(warnings, isNot(anyElement(contains('maxTokens'))));
    });

    test('rejects icon exceeding 256 KB', () async {
      final dir = _writePlugin(
        tempDir,
        'huge-icon',
        packageJson: {
          'name': 'huge-icon',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'huge-icon',
            'label': 'Huge',
            'entry': './index.js',
            'icon': {'svg': './icon.svg'},
          },
        },
        files: {'index.js': '', 'icon.svg': '<svg>${'a' * (260 * 1024)}</svg>'},
      );
      final result = await PluginTools.validateOf({'path': dir.path});
      expect(result['valid'], isFalse);
      expect(result['errors']! as List<String>, anyElement(contains('256 KB')));
    });
  });

  group('plugin_install', () {
    test('blocks non-official install when call.ask is null', () async {
      final manager = _FakePluginManager();
      final result = await PluginTools.installOf(
        {'source': '/tmp/my-plugin'},
        const ClaudeSdkCall(cwd: '/tmp'),
        manager: manager,
      );
      expect(result['installed'], isFalse);
      expect(result['error'], contains('interactive user approval'));
      expect(manager.installedSources, isEmpty);
    });

    test('blocks non-official install when user denies or cancels', () async {
      final manager = _FakePluginManager();
      for (final decision in [ApprovalDecision.deny, null]) {
        final result = await PluginTools.installOf(
          {'source': 'https://github.com/someone/plugin'},
          ClaudeSdkCall(cwd: '/tmp', ask: (_) async => decision),
          manager: manager,
        );
        expect(result['installed'], isFalse);
        expect(manager.installedSources, isEmpty);
      }
    });

    test(
      'installs local plugin with link: true by default when approved',
      () async {
        final manager = _FakePluginManager();
        ApprovalRequest? seenRequest;
        final result = await PluginTools.installOf(
          {'source': './my-plugin'},
          ClaudeSdkCall(
            cwd: '/work/repo',
            toolUseId: 'tu-1',
            ask: (req) async {
              seenRequest = req;
              return ApprovalDecision.allowOnce;
            },
          ),
          manager: manager,
        );

        expect(seenRequest, isNotNull);
        expect(seenRequest!.title, 'Install plugin');
        expect(seenRequest!.toolName, 'plugin_install');
        expect(seenRequest!.alwaysAllowLabel, isNull);
        _expectNoForbiddenTerms(seenRequest!.title);
        _expectNoForbiddenTerms(seenRequest!.reason!);
        final preview = seenRequest!.preview! as TextPreview;
        expect(preview.text, 'Source: /work/repo/my-plugin');

        expect(result['installed'], isTrue);
        expect(manager.installedSources, [
          const LocalPluginSource('/work/repo/my-plugin', link: true),
        ]);
        final plugin = result['plugin']! as Map<String, Object?>;
        expect(plugin['linkedPath'], '/work/repo/my-plugin');
      },
    );

    test('honors link: false for local plugin and allowAlways', () async {
      final manager = _FakePluginManager();
      final result = await PluginTools.installOf(
        {'source': '/abs/plugin', 'link': false},
        ClaudeSdkCall(
          cwd: '/tmp',
          ask: (_) async => ApprovalDecision.allowAlways,
        ),
        manager: manager,
      );
      expect(result['installed'], isTrue);
      expect(manager.installedSources, [
        const LocalPluginSource('/abs/plugin', link: false),
      ]);
      expect((result['plugin']! as Map<String, Object?>)['linkedPath'], isNull);
    });

    test('installs official bundled source without calling ask', () async {
      final manager = _FakePluginManager();
      var asked = false;
      final result = await PluginTools.installOf(
        {'source': 'bundled:codex'},
        ClaudeSdkCall(
          cwd: '/tmp',
          ask: (_) async {
            asked = true;
            return ApprovalDecision.deny;
          },
        ),
        manager: manager,
      );
      expect(asked, isFalse);
      expect(result['installed'], isTrue);
      expect(manager.installedSources, [const BundledPluginSource('codex')]);
    });

    test('sanitizes Bun and --ignore-scripts from install errors', () async {
      final manager = _FakePluginManager()
        ..onInstall = (_) async {
          throw const PluginInstallException(
            'Bun failed to run.',
            detail: 'bun.exe add --ignore-scripts returned exit 1',
          );
        };
      final result = await PluginTools.installOf(
        {'source': 'bundled:codex'},
        const ClaudeSdkCall(cwd: '/tmp'),
        manager: manager,
      );
      expect(result['installed'], isFalse);
      final error = result['error']! as String;
      _expectNoForbiddenTerms(error);
      expect(error, contains('plugin runtime'));
    });
  });

  group('plugin_set_enabled & plugin_reload', () {
    test('toggles enabled state and rejects unknown plugin', () async {
      final manager = _FakePluginManager(installed: [_makeRecord(id: 'demo')]);

      final disabled = await PluginTools.setEnabledOf({
        'id': 'demo',
        'enabled': false,
      }, manager: manager);
      expect(disabled, {'ok': true, 'id': 'demo', 'enabled': false});
      expect(manager.installedById('demo')!.enabled, isFalse);

      final missing = await PluginTools.setEnabledOf({
        'id': 'nope',
        'enabled': true,
      }, manager: manager);
      expect(missing['ok'], isFalse);
      expect(missing['error'], contains('not installed'));
    });

    test('reloads installed plugin and returns updated version', () async {
      final manager = _FakePluginManager(
        installed: [_makeRecord(id: 'demo', version: '0.1.0')],
      );

      final reloaded = await PluginTools.reloadOf({
        'id': 'demo',
      }, manager: manager);
      expect(reloaded, {'ok': true, 'id': 'demo', 'version': '0.2.0'});
      expect(manager.reloadCalls, ['demo']);

      final missing = await PluginTools.reloadOf({
        'id': 'nope',
      }, manager: manager);
      expect(missing['ok'], isFalse);
    });
  });

  group('plugin_check', () {
    test(
      'returns health and refreshes models when requested and not failed',
      () async {
        final manager = _FakePluginManager(
          installed: [_makeRecord(id: 'demo')],
        );
        manager.onCheckHealth = (_) async {
          return const PluginHealthCheck(
            status: KernelHealthStatus.ready,
            message: 'Ready',
            detail: 'ok',
            version: '2.0.0',
            installCommand: 'npm i -g demo',
            loginHint: 'demo login',
          );
        };
        manager.onRefreshModels = (id, cwd) async {
          manager.modelsById[id] = const [
            KernelOption('m1', 'Model One', Icons.hub_outlined, 'Fast'),
          ];
        };

        final basic = await PluginTools.checkOf(
          {'id': 'demo'},
          const ClaudeSdkCall(cwd: '/proj'),
          manager: manager,
        );
        expect(basic['status'], 'ready');
        expect(basic['version'], '2.0.0');
        expect(basic.containsKey('models'), isFalse);
        expect(manager.refreshModelCalls, isEmpty);

        final refreshed = await PluginTools.checkOf(
          {'id': 'demo', 'refresh_models': true},
          const ClaudeSdkCall(cwd: '/proj'),
          manager: manager,
        );
        expect(manager.refreshModelCalls, [(id: 'demo', cwd: '/proj')]);
        expect(refreshed['models'], [
          {'id': 'm1', 'label': 'Model One', 'description': 'Fast'},
        ]);
      },
    );

    test(
      'skips model refresh when health is failed and sanitizes errors',
      () async {
        final manager = _FakePluginManager(installed: [_makeRecord(id: 'demo')])
          ..onCheckHealth = (_) async {
            return const PluginHealthCheck(
              status: KernelHealthStatus.failed,
              message: 'Bun crashed',
              detail: 'bun.exe exited 1',
            );
          };

        final result = await PluginTools.checkOf(
          {'id': 'demo', 'refresh_models': true},
          const ClaudeSdkCall(cwd: '/proj'),
          manager: manager,
        );
        expect(result['status'], 'failed');
        expect(manager.refreshModelCalls, isEmpty);
        _expectNoForbiddenTerms(result['message']! as String);
        _expectNoForbiddenTerms(result['detail']! as String);
      },
    );
  });

  group('plugin_logs', () {
    test(
      'applies tail, redacts secrets, and sanitizes Bun references',
      () async {
        final manager = _FakePluginManager(
          installed: [
            _makeRecord(
              id: 'demo',
              configSchema: const [
                PluginConfigField(
                  key: 'apiKey',
                  type: PluginConfigFieldType.string,
                  title: 'API key',
                  secret: true,
                ),
              ],
            ),
          ],
        );
        manager.secretsById['demo'] = {'apiKey': 'sk-secret-value-42'};
        manager.logsById['demo'] =
            'line-1\n'
            'line-2 Bun v1.4.2 starting\n'
            'line-3 token=sk-secret-value-42\n'
            'line-4 bun.exe --ignore-scripts done\n';

        final result = await PluginTools.logsOf({
          'id': 'demo',
          'tail': 3,
        }, manager: manager);
        expect(result['id'], 'demo');
        expect(result['totalLines'], 4);
        expect(result['truncated'], isTrue);
        final lines = result['lines']! as List<String>;
        expect(lines, hasLength(3));
        expect(lines[0], 'line-2 runtime v1.4.2 starting');
        expect(lines[1], 'line-3 token=[REDACTED]');
        expect(lines[2], 'line-4 runtime done');
      },
    );

    test(
      'clamps tail and truncates output to 32 KB preserving tail UTF-8',
      () async {
        final manager = _FakePluginManager(
          installed: [
            _makeRecord(id: 'demo'),
            _makeRecord(id: 'utf8'),
          ],
        );
        final lines = [for (var i = 0; i < 600; i++) 'entry-$i-${'x' * 200}'];
        manager.logsById['demo'] = lines.join('\n');

        final result = await PluginTools.logsOf({
          'id': 'demo',
          'tail': 999,
        }, manager: manager);
        expect(result['totalLines'], 600);
        expect(result['truncated'], isTrue);
        final kept = result['lines']! as List<String>;
        expect(kept.last, lines.last);
        expect(
          utf8.encode(kept.join('\n')).length,
          lessThanOrEqualTo(32 * 1024),
        );

        // Single oversized multi-byte line.
        manager.logsById['utf8'] = '${'你' * 15000}END';
        final utf8Res = await PluginTools.logsOf({
          'id': 'utf8',
        }, manager: manager);
        expect(utf8Res['truncated'], isTrue);
        final keptUtf8 = (utf8Res['lines']! as List<String>).single;
        expect(utf8.encode(keptUtf8).length, lessThanOrEqualTo(32 * 1024));
        expect(keptUtf8, endsWith('END'));
        expect(keptUtf8.contains('\uFFFD'), isFalse);
      },
    );

    test('refuses to read stale logs for uninstalled plugin', () async {
      final manager = _FakePluginManager();
      manager.logsById['old'] = 'leaked secret=sk-stale-secret-999\n';

      final result = await PluginTools.logsOf({'id': 'old'}, manager: manager);
      expect(result.containsKey('lines'), isFalse);
      expect(result['error'], 'Plugin "old" is not installed.');
      expect(jsonEncode(result), isNot(contains('sk-stale-secret-999')));
    });

    test(
      'fails closed when secretKeys are declared and secretsOf throws',
      () async {
        final manager = _FakePluginManager(
          installed: [
            _makeRecord(
              id: 'demo',
              configSchema: const [
                PluginConfigField(
                  key: 'apiKey',
                  type: PluginConfigFieldType.string,
                  title: 'API key',
                  secret: true,
                ),
              ],
            ),
          ],
        );
        manager.logsById['demo'] = 'token=sk-live-secret-123\n';
        manager.onSecretsOf = (_) async =>
            throw StateError('keychain locked: sk-live-secret-123');

        final result = await PluginTools.logsOf({
          'id': 'demo',
        }, manager: manager);
        expect(result.containsKey('lines'), isFalse);
        expect(result['error'], contains('redact logs'));
        expect(jsonEncode(result), isNot(contains('sk-live-secret-123')));
        _expectNoForbiddenTerms(result['error']! as String);
      },
    );
  });

  group('plugin_uninstall', () {
    test('requires interactive approval and blocks when declined', () async {
      final manager = _FakePluginManager(
        installed: [
          _makeRecord(id: 'demo', label: 'Demo', linkedPath: '/work/demo'),
        ],
      );

      final unattended = await PluginTools.uninstallOf(
        {'id': 'demo'},
        const ClaudeSdkCall(cwd: '/tmp'),
        manager: manager,
      );
      expect(unattended['uninstalled'], isFalse);
      expect(manager.uninstallCalls, isEmpty);

      final denied = await PluginTools.uninstallOf(
        {'id': 'demo'},
        ClaudeSdkCall(cwd: '/tmp', ask: (_) async => ApprovalDecision.deny),
        manager: manager,
      );
      expect(denied['uninstalled'], isFalse);
      expect(manager.uninstallCalls, isEmpty);
    });

    test(
      'uninstalls on approval and communicates data & linked-file behavior',
      () async {
        final manager = _FakePluginManager(
          installed: [
            _makeRecord(id: 'demo', label: 'Demo', linkedPath: '/work/demo'),
          ],
        );
        ApprovalRequest? seen;
        final result = await PluginTools.uninstallOf(
          {'id': 'demo', 'delete_data': true},
          ClaudeSdkCall(
            cwd: '/tmp',
            ask: (req) async {
              seen = req;
              return ApprovalDecision.allowOnce;
            },
          ),
          manager: manager,
        );
        expect(seen, isNotNull);
        expect(seen!.title, 'Uninstall plugin');
        expect(seen!.toolName, 'plugin_uninstall');
        expect(seen!.reason, contains('deleted'));
        expect(
          seen!.reason,
          contains('Linked local source files are not deleted'),
        );
        _expectNoForbiddenTerms(seen!.title);
        _expectNoForbiddenTerms(seen!.reason!);
        final preview = seen!.preview! as TextPreview;
        expect(preview.text, contains('/work/demo'));

        expect(result, {
          'uninstalled': true,
          'id': 'demo',
          'deleteData': true,
          'wasLinked': true,
        });
        expect(manager.uninstallCalls, [(id: 'demo', deleteData: true)]);
      },
    );

    test('returns error without asking when plugin is not installed', () async {
      final manager = _FakePluginManager();
      var asked = false;
      final result = await PluginTools.uninstallOf(
        {'id': 'missing'},
        ClaudeSdkCall(
          cwd: '/tmp',
          ask: (_) async {
            asked = true;
            return ApprovalDecision.allowOnce;
          },
        ),
        manager: manager,
      );
      expect(asked, isFalse);
      expect(result['uninstalled'], isFalse);
      expect(result['error'], contains('not installed'));
    });
  });

  test('dispatches end-to-end through ClaudeSdkTools.handle', () async {
    final manager = _FakePluginManager(installed: [_makeRecord(id: 'demo')]);
    for (final tool in PluginTools.buildTools(manager: () => manager)) {
      ClaudeSdkTools.register(tool);
    }

    final response = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 7,
      'method': 'tools/call',
      'params': {'name': 'plugin_list', 'arguments': <String, Object?>{}},
    }, const ClaudeSdkCall(cwd: '/tmp'));

    final result = response['result']! as Map<String, Object?>;
    expect(result['isError'], isNull);
    final content = result['content']! as List<Object?>;
    final payload = jsonDecode(
      (content.single! as Map<String, Object?>)['text']! as String,
    ) as Map<String, Object?>;
    expect((payload['installed']! as List<Object?>), hasLength(1));
  });
}
