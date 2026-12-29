import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/protocol.dart' show RemoteException;
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_manifest.dart';
import 'package:baocode/kernel/plugins/plugin_model_proxy_grants.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/usage/ui/usage_dashboard.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Directory kernelsDir;
  late ModelProviders previousProviders;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('baocode-1883-plugin-proxy-');
    kernelsDir = Directory(p.join(temp.path, 'kernels'))..createSync();
    previousProviders = ModelProviders.current;
    ModelProviders.current = ModelProviders.memory(
      providers: [
        const ModelProvider(
          id: 'openai',
          name: 'OpenAI',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'https://api.openai.com/v1',
          models: [ProviderModel(id: 'gpt-5', label: 'GPT-5')],
        ),
        const ModelProvider(
          id: 'deepseek',
          name: 'DeepSeek',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'https://api.deepseek.com/v1',
          models: [ProviderModel(id: 'deepseek-chat')],
        ),
      ],
    );
  });

  tearDown(() {
    ModelProviders.current = previousProviders;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  InstalledPluginRecord makeRecord(String id, {bool usesAppModels = true}) =>
      InstalledPluginRecord(
        id: id,
        name: '@baocode/kernel-$id',
        version: '1.0.0',
        source: 'local:/tmp/$id',
        enabled: true,
        installedAt: DateTime(2026),
        manifest: KernelPluginManifest(
          id: id,
          name: '@baocode/kernel-$id',
          version: '1.0.0',
          label: id == 'opencode' ? 'OpenCode' : id,
          description: '$id plugin',
          entry: 'src/index.ts',
          usesAppModels: usesAppModels,
        ),
      );

  Future<void> writeInstalled(List<InstalledPluginRecord> records) async {
    final file = File(p.join(kernelsDir.path, 'installed.json'));
    await file.writeAsString(
      jsonEncode({
        'version': 1,
        'plugins': [for (final r in records) r.toJson()],
      }),
    );
  }

  test('KernelPluginManifest parses and serializes usesAppModels', () {
    final withoutFlag = KernelPluginManifest.parse({
      'name': '@baocode/kernel-plain',
      'version': '1.0.0',
      'baocode': {
        'type': 'kernel',
        'apiVersion': 2,
        'id': 'plain',
        'label': 'Plain',
        'entry': 'index.js',
      },
    });
    expect(withoutFlag.usesAppModels, isFalse);
    expect(withoutFlag.toJson().containsKey('usesAppModels'), isFalse);

    final withFlag = KernelPluginManifest.parse({
      'name': '@baocode/kernel-oc',
      'version': '1.0.0',
      'baocode': {
        'type': 'kernel',
        'apiVersion': 2,
        'id': 'oc',
        'label': 'OpenCode',
        'entry': 'index.js',
        'usesAppModels': true,
      },
    });
    expect(withFlag.usesAppModels, isTrue);
    expect(withFlag.toJson()['usesAppModels'], isTrue);
    expect(
      KernelPluginManifest.fromJson(withFlag.toJson()).usesAppModels,
      isTrue,
    );
  });

  test('grants store persists granted/refused atomically without tokens and '
      'fails closed on corrupt JSON', () async {
    final store = PluginModelProxyGrantsStore(kernelsDir.path);
    await store.setGranted('opencode', {'openai'});
    await store.setRefused('denied-plugin');

    final raw = await store.file.readAsString();
    expect(raw, isNot(contains('bcplg_')));
    expect(raw, isNot(contains('token')));

    final reloaded = PluginModelProxyGrantsStore(kernelsDir.path);
    await reloaded.load();
    expect(reloaded.allowedProvidersOf('opencode'), {'openai'});
    expect(
      reloaded['denied-plugin']?.state,
      PluginModelProxyGrantState.refused,
    );

    await store.file.writeAsString('{broken json');
    await reloaded.load();
    expect(reloaded.entries, isEmpty);
  });

  test('resolveModelProxy enforces -32001, single-flight consent, refused '
      'suppression, restart persistence, and lifecycle revocation', () async {
    await writeInstalled([
      makeRecord('opencode', usesAppModels: true),
      makeRecord('plain', usesAppModels: false),
    ]);

    final manager = IoKernelPluginManager(
      kernelsDir: kernelsDir.path,
      logsDir: p.join(temp.path, 'logs'),
      dataDir: temp.path,
    );
    addTearDown(manager.dispose);
    await manager.initialize();

    // Undeclared plugin fails closed with -32001.
    await expectLater(
      () => manager.resolveModelProxy('plain', prompt: true, isRemote: false),
      throwsA(
        isA<RemoteException>()
            .having((e) => e.code, 'code', -32001)
            .having(
              (e) => e.message,
              'message',
              contains('PERMISSION_NOT_DECLARED'),
            ),
      ),
    );

    // Remote plugin gets null.
    expect(
      await manager.resolveModelProxy('opencode', prompt: true, isRemote: true),
      isNull,
    );

    // 5 concurrent calls trigger consent modal exactly ONCE.
    var promptCalls = 0;
    final gate = Completer<Set<String>?>();
    manager.modelProxyConsentHandler = (req) {
      promptCalls++;
      return gate.future;
    };

    final futures = [
      for (var i = 0; i < 5; i++)
        manager.resolveModelProxy('opencode', prompt: true, isRemote: false),
    ];
    gate.complete({'openai'});
    final results = await Future.wait(futures);
    expect(promptCalls, 1);
    for (final res in results) {
      expect(res, isNotNull);
      expect(res!['token'], startsWith('bcplg_'));
      final providers = (res['providers']! as List).cast<Map>();
      expect(providers.map((e) => e['id']), ['openai']);
    }

    // Restart loads persisted grant without re-prompting.
    final manager2 = IoKernelPluginManager(
      kernelsDir: kernelsDir.path,
      logsDir: p.join(temp.path, 'logs'),
      dataDir: temp.path,
    );
    addTearDown(manager2.dispose);
    await manager2.initialize();
    var reprompted = false;
    manager2.modelProxyConsentHandler = (_) async {
      reprompted = true;
      return {'openai', 'deepseek'};
    };
    final afterRestart = await manager2.resolveModelProxy(
      'opencode',
      prompt: false,
      isRemote: false,
    );
    expect(reprompted, isFalse);
    expect(afterRestart, isNotNull);
    expect(
      ((afterRestart!['providers']! as List).cast<Map>()).map((e) => e['id']),
      ['openai'],
    );

    // Disabling keeps grant policy; uninstall removes it.
    await manager2.setEnabled('opencode', false);
    expect(manager2.modelProxyAllowedProvidersOf('opencode'), {'openai'});
    expect(
      await manager2.resolveModelProxy(
        'opencode',
        prompt: true,
        isRemote: false,
      ),
      isNull,
    );

    // Refusal is persisted and never auto-prompts again.
    await writeInstalled([makeRecord('refuser', usesAppModels: true)]);
    final manager3 = IoKernelPluginManager(
      kernelsDir: kernelsDir.path,
      logsDir: p.join(temp.path, 'logs'),
      dataDir: temp.path,
    );
    addTearDown(manager3.dispose);
    await manager3.initialize();
    var refusePrompts = 0;
    manager3.modelProxyConsentHandler = (_) async {
      refusePrompts++;
      return null;
    };
    expect(
      await manager3.resolveModelProxy(
        'refuser',
        prompt: true,
        isRemote: false,
      ),
      isNull,
    );
    expect(
      await manager3.resolveModelProxy(
        'refuser',
        prompt: true,
        isRemote: false,
      ),
      isNull,
    );
    expect(refusePrompts, 1);
  });

  testWidgets('usageSessionLabel preserves plugin:<id> instead of truncating '
      'to 8 characters', (tester) async {
    late String labelFallback;
    late String labelKept;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            labelFallback = usageSessionLabel(context, 'plugin:antigravity');
            labelKept = usageSessionLabel(
              context,
              'plugin:opencode',
              kept: 'OpenCode',
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(labelFallback, 'plugin:antigravity');
    expect(labelKept, 'OpenCode');
  });
}
