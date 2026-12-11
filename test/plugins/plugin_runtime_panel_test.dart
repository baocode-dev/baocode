import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/customize_view.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/plugins/plugin_models.dart';
import 'package:baocode/plugins/plugin_runtime_io.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakePluginController implements PluginController {
  _FakePluginController(this._plugins);

  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  List<ManagedPlugin> _plugins;
  String? _registryUrl;

  @override
  PluginHostStatus get status => PluginHostStatus.running;

  @override
  Listenable get changes => _revision;

  @override
  bool get supported => true;

  @override
  bool get isReloading => false;

  @override
  String? get lastError => null;

  @override
  Map<String, String> get manifestErrors => const {};

  @override
  String? get userPluginsDir => '/tmp/user-plugins';

  @override
  String? get bundledPluginsDir => '/app/Resources/plugins';

  @override
  List<ManagedPlugin> get managedPlugins => _plugins;

  @override
  String? get registryUrl => _registryUrl;

  void _bump() => _revision.value++;

  @override
  Future<void> refresh() async => _bump();

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled) async {
    _plugins = [
      for (final p in _plugins)
        if (p.id == pluginId) p.copyWith(enabled: enabled) else p,
    ];
    _bump();
  }

  @override
  Future<void> setPluginConfigField(
    String pluginId,
    String key,
    Object? value,
  ) async {
    _plugins = [
      for (final p in _plugins)
        if (p.id != pluginId)
          p
        else
          () {
            final overrides = Map<String, Object?>.of(p.userConfigOverrides);
            if (value == null || p.defaultConfig[key] == value) {
              overrides.remove(key);
            } else {
              overrides[key] = value;
            }
            return p.copyWith(
              userConfigOverrides: overrides,
              effectiveConfig: {...p.defaultConfig, ...overrides},
            );
          }(),
    ];
    _bump();
  }

  @override
  Future<void> resetPluginConfig(String pluginId) async {
    _plugins = [
      for (final p in _plugins)
        if (p.id == pluginId)
          p.copyWith(
            userConfigOverrides: const {},
            effectiveConfig: p.defaultConfig,
          )
        else
          p,
    ];
    _bump();
  }

  @override
  Future<ManagedPlugin> installFromDirectory(String sourcePath) async {
    final added = ManagedPlugin(
      id: p.basename(sourcePath),
      name: 'Installed ${p.basename(sourcePath)}',
      version: '1.0.0',
      main: 'index.ts',
      rootDir: sourcePath,
      manifestPath: p.join(sourcePath, 'plugin.json'),
      enabled: true,
      origin: PluginOrigin.installed,
      modelProviders: const ['echo'],
    );
    _plugins = [..._plugins, added];
    _bump();
    return added;
  }

  @override
  Future<void> uninstallPlugin(String pluginId) async {
    _plugins = [
      for (final p in _plugins)
        if (p.id != pluginId) p,
    ];
    _bump();
  }

  @override
  Future<void> setRegistryUrl(String? url) async {
    _registryUrl = url;
    _bump();
  }
}

class _SimpleSkillStore implements CustomizationStore {
  final Map<String, String> files = {
    '/c/skills/uda-query/SKILL.md':
        '---\nname: uda-query\ndescription: Query UDA data warehouse\n---\n\nBody\n',
  };

  @override
  String? get configDir => '/c';
  @override
  String? get homeDir => null;
  @override
  bool get supported => true;
  @override
  bool get isLocal => true;
  @override
  p.Context get paths => p.context;
  @override
  Future<String> config() async => '/c';
  @override
  Future<String?> home() async => null;

  @override
  Future<List<Customization>> list(
    CustomizationKind kind, {
    String? project,
  }) async => [
    if (kind == CustomizationKind.skills)
      for (final entry in files.entries)
        Customization(
          kind: CustomizationKind.skills,
          scope: CustomizationScope.user,
          name: parseFrontMatter(entry.value)['name'] ?? entry.key,
          description: describeMarkdown(entry.value),
          path: entry.key,
          removePath: p.dirname(entry.key),
        ),
  ];

  @override
  Future<String> read(String path) async => files[path]!;
  @override
  Future<bool> exists(String path) async => files.containsKey(path);
  @override
  Future<String?> configFile(
    CustomizationKind kind,
    CustomizationScope scope, {
    String? project,
  }) async => null;
  @override
  Future<String?> commandFile(String name, {String? project}) async => null;
  @override
  Future<void> write(String path, String text) async => files[path] = text;
  @override
  Future<String> create(
    CustomizationKind kind,
    CustomizationScope scope,
    String name, {
    String? project,
  }) async {
    final path = '/c/skills/$name/SKILL.md';
    files[path] = template(kind, name);
    return path;
  }

  @override
  Future<void> delete(Customization item) async => files.remove(item.path);
}

void main() {
  group('Bundled plugin & host.ts path resolution', () {
    test('resolves Contents/Resources in packaged macOS .app bundle', () async {
      final temp = await Directory.systemTemp.createTemp('baocode-bundle-test-');
      addTearDown(() => temp.delete(recursive: true));

      final exe = File(
        p.join(temp.path, 'BaoCode.app', 'Contents', 'MacOS', 'BaoCode'),
      )..createSync(recursive: true);
      final bundledPlugins = Directory(
        p.join(temp.path, 'BaoCode.app', 'Contents', 'Resources', 'plugins'),
      )..createSync(recursive: true);
      final hostTs = File(
        p.join(
          temp.path,
          'BaoCode.app',
          'Contents',
          'Resources',
          'plugin-sdk',
          'host.ts',
        ),
      )..createSync(recursive: true);

      expect(
        PluginRuntime.defaultBundledPluginsDir(
          environment: const {},
          executable: exe.path,
          current: '/',
        ),
        p.normalize(bundledPlugins.path),
      );
      expect(
        PluginHost.defaultHostScriptPath(
          environment: const {},
          executable: exe.path,
          current: '/',
        ),
        p.normalize(hostTs.path),
      );
    });

    test('walks up from build/ executable when flutter run resets CWD to /', () async {
      final temp = await Directory.systemTemp.createTemp('baocode-devrun-test-');
      addTearDown(() => temp.delete(recursive: true));

      final repoPlugins = Directory(p.join(temp.path, 'plugins'))
        ..createSync(recursive: true);
      final repoHostTs = File(
        p.join(temp.path, 'packages', 'bao_plugin_host', 'sdk', 'host.ts'),
      )..createSync(recursive: true);
      final exe = File(
        p.join(
          temp.path,
          'build',
          'macos',
          'Build',
          'Products',
          'Debug',
          'BaoCode.app',
          'Contents',
          'MacOS',
          'BaoCode',
        ),
      )..createSync(recursive: true);

      expect(
        PluginRuntime.defaultBundledPluginsDir(
          environment: const {},
          executable: exe.path,
          current: '/',
        ),
        p.normalize(repoPlugins.path),
      );
      expect(
        PluginHost.defaultHostScriptPath(
          environment: const {},
          executable: exe.path,
          current: '/',
        ),
        p.normalize(repoHostTs.path),
      );
    });
  });

  group('PluginRuntime management & hot settings sync', () {
    test('discovers built-in vs overriding plugins, persists toggles/configs, '
        'and installs/uninstalls local folders', () async {
      final temp = await Directory.systemTemp.createTemp('baocode-runtime-mgr-');
      addTearDown(() => temp.delete(recursive: true));

      final bundledDir = Directory(p.join(temp.path, 'bundled'))..createSync();
      final userDir = Directory(p.join(temp.path, 'user'))..createSync();
      final stateDir = Directory(p.join(temp.path, 'state'))..createSync();
      final settingsFile = p.join(temp.path, 'settings.json');
      final settings = UserSettings(settingsFile, debounce: Duration.zero);
      await settings.load();
      addTearDown(settings.dispose);

      // Seed one built-in plugin.
      final builtinCodex = Directory(p.join(bundledDir.path, 'codex'))
        ..createSync();
      File(p.join(builtinCodex.path, 'plugin.json')).writeAsStringSync(
        jsonEncode({
          'id': 'codex',
          'name': 'Codex',
          'version': '0.1.0',
          'main': 'index.ts',
          'contributes': {
            'kernels': ['codex'],
          },
          'defaultConfig': {'useProxy': false, 'executable': 'codex'},
        }),
      );
      File(p.join(builtinCodex.path, 'index.ts')).writeAsStringSync('');

      final runtime = PluginRuntime(
        bundledPluginsDir: () => bundledDir.path,
        pluginsDir: () => userDir.path,
        stateDir: () => stateDir.path,
        syncKernelRegistry: false,
      );
      addTearDown(runtime.dispose);

      await runtime.discoverOnly(settings: settings);
      expect(runtime.managedPlugins, hasLength(1));
      expect(runtime.managedPlugins.single.origin, PluginOrigin.builtin);
      expect(runtime.managedPlugins.single.enabled, isTrue);

      // Disable plugin -> persists to settings.json.
      await runtime.setPluginEnabled('codex', false, settings: settings);
      expect(runtime.managedPlugins.single.enabled, isFalse);
      expect(settings[PluginRuntime.disabledSettingKey], ['codex']);

      // Re-enable -> clears empty disabled key from settings.json.
      await runtime.setPluginEnabled('codex', true, settings: settings);
      expect(runtime.managedPlugins.single.enabled, isTrue);
      expect(settings[PluginRuntime.disabledSettingKey], isNull);

      // Update config field -> persists override and merges effectiveConfig.
      await runtime.setPluginConfigField(
        'codex',
        'useProxy',
        true,
        settings: settings,
      );
      expect(runtime.managedPlugins.single.effectiveConfig['useProxy'], isTrue);
      expect(runtime.managedPlugins.single.hasUserOverrides, isTrue);

      await runtime.resetPluginConfig('codex', settings: settings);
      expect(runtime.managedPlugins.single.hasUserOverrides, isFalse);

      // Install a user override for 'codex' from an external directory.
      final externalSrc = Directory(p.join(temp.path, 'ext-codex'))
        ..createSync();
      File(p.join(externalSrc.path, 'plugin.json')).writeAsStringSync(
        jsonEncode({
          'id': 'codex',
          'name': 'Codex Custom',
          'version': '0.2.0',
          'main': 'index.ts',
          'contributes': {
            'kernels': ['codex'],
          },
        }),
      );
      File(p.join(externalSrc.path, 'index.ts')).writeAsStringSync('');

      final installed = await runtime.installFromDirectory(externalSrc.path);
      expect(installed.origin, PluginOrigin.overridingBuiltin);
      expect(installed.version, '0.2.0');

      // Uninstalling the override restores the built-in plugin!
      await runtime.uninstallPlugin('codex');
      expect(runtime.managedPlugins.single.origin, PluginOrigin.builtin);
      expect(runtime.managedPlugins.single.version, '0.1.0');
    });
  });

  group('Unified Plugins Panel UI', () {
    testWidgets('renders built-in runtime plugins + skills together, edits '
        'schema config, and displays official repository catalog', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final tempRegistry = Directory.systemTemp.createTempSync(
        'baocode-official-reg-',
      );
      addTearDown(() => tempRegistry.deleteSync(recursive: true));
      File(p.join(tempRegistry.path, 'registry.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [
            {
              'id': 'deploy-guard',
              'name': 'deploy-guard',
              'version': '1.2.0',
              'kind': 'skill',
              'category': 'skill',
              'description': 'Official production release guardrails',
              'markdownPath': 'skills/deploy-guard/SKILL.md',
            },
          ],
        }),
      );
      Directory(
        p.join(tempRegistry.path, 'skills', 'deploy-guard'),
      ).createSync(recursive: true);
      File(
        p.join(tempRegistry.path, 'skills', 'deploy-guard', 'SKILL.md'),
      ).writeAsStringSync(
        '---\nname: deploy-guard\ndescription: Official production release guardrails\n---\n\nGuardrails\n',
      );

      final fakePlugins = _FakePluginController([
        const ManagedPlugin(
          id: 'antigravity-acp',
          name: 'Antigravity (ACP)',
          version: '0.1.0',
          main: 'index.ts',
          rootDir: '/app/Resources/plugins/antigravity-acp',
          manifestPath: '/app/Resources/plugins/antigravity-acp/plugin.json',
          description: 'Unprivileged Antigravity CLI agent kernel',
          icon: 'sparkle',
          enabled: true,
          origin: PluginOrigin.builtin,
          kernels: ['antigravity-acp'],
          configSchema: {
            'type': 'object',
            'properties': {
              'approvesAll': {
                'type': 'boolean',
                'default': false,
                'description': 'Automatically approve all permissions.',
              },
              'cancelGraceMs': {
                'type': 'number',
                'default': 15000,
                'description': 'Grace timeout in milliseconds.',
              },
            },
          },
          defaultConfig: {'approvesAll': false, 'cancelGraceMs': 15000},
          effectiveConfig: {'approvesAll': false, 'cancelGraceMs': 15000},
        ),
      ]);
      final store = _SimpleSkillStore();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomizeView(
              store: store,
              plugins: fakePlugins,
              projects: const [],
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default tab is Plugins (card grid): shows built-in runtime plugin card
      // cleanly + official header, while skills live under the Skills list tab.
      expect(find.text('Installed'), findsNothing);
      expect(find.text('Plugins'), findsWidgets);
      expect(find.text('Skills'), findsOneWidget);
      expect(find.text('BaoCode Official Plugin Repository'), findsOneWidget);
      expect(find.text('Antigravity (ACP)'), findsOneWidget);
      expect(
        find.text('Unprivileged Antigravity CLI agent kernel'),
        findsOneWidget,
      );
      expect(find.text('Host running'), findsNothing);
      expect(find.text('Built-in'), findsNothing);
      expect(find.text('v0.1.0'), findsNothing);

      // Toggle runtime plugin switch off and back on.
      Finder switchOf(String label) => find.byWidgetPredicate(
        (w) => w is IdeSwitch && w.semanticLabel == label,
      );
      expect(tester.widget<IdeSwitch>(switchOf('Antigravity (ACP)')).value, isTrue);
      await tester.tap(switchOf('Antigravity (ACP)'));
      await tester.pumpAndSettle();
      expect(fakePlugins.managedPlugins.single.enabled, isFalse);
      await tester.tap(switchOf('Antigravity (ACP)'));
      await tester.pumpAndSettle();
      expect(fakePlugins.managedPlugins.single.enabled, isTrue);

      // Open runtime plugin detail view and toggle boolean schema config field.
      await tester.tap(find.text('Antigravity (ACP)'));
      await tester.pumpAndSettle();
      expect(find.text('v0.1.0'), findsOneWidget);
      expect(find.text('approvesAll'), findsOneWidget);
      expect(find.text('cancelGraceMs'), findsOneWidget);
      await tester.tap(switchOf('approvesAll'));
      await tester.pumpAndSettle();
      expect(
        fakePlugins.managedPlugins.single.effectiveConfig['approvesAll'],
        isTrue,
      );
      expect(find.text('Reset Defaults'), findsOneWidget);

      // Return to list, connect local official registry source, and install
      // official skill plugin via minimalist `+` icon.
      await tester.tap(find.byIcon(Codicons.arrowLeft));
      await tester.pumpAndSettle();
      await fakePlugins.setRegistryUrl(tempRegistry.path);
      await tester.pumpAndSettle();
      expect(find.text('deploy-guard'), findsOneWidget);
      expect(
        find.text('Official production release guardrails'),
        findsOneWidget,
      );
      await tester.tap(find.byIcon(Icons.add_rounded).last);
      await tester.pumpAndSettle();
      expect(store.files, contains('/c/skills/deploy-guard/SKILL.md'));

      // Switch to Skills chip -> shows existing & newly installed skills.
      await tester.tap(find.text('Skills'));
      await tester.pumpAndSettle();
      expect(find.text('uda-query'), findsOneWidget);
      expect(find.text('Query UDA data warehouse'), findsOneWidget);
      expect(find.text('deploy-guard'), findsOneWidget);
    });
  });
}
