import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_settings_guard.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/settings/pages/claude_settings_guard_dialog.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

void main() {
  group('ClaudeSettingsGuard audit & cleanup', () {
    test('detects magpie modelPicker and CLAUDE_CODE_AUTO_COMPACT_WINDOW '
        'and preserves unrelated user settings when cleaned', () {
      const raw = '''
{
  "modelPicker": {
    "options": [
      {
        "description": "via magpie",
        "label": "GPT-6.1 Sol · routing group",
        "model": "auto/gpt-6.1-sol[1m]"
      }
    ]
  },
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "272000"
  },
  "enabledPlugins": {
    "demo@market": true
  },
  "extraKnownMarketplaces": {}
}
''';
      final audit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        raw,
      );
      expect(audit.hasOverrides, isTrue);
      expect(audit.suspectedSource, 'magpie');
      expect(
        audit.overrides.map((o) => o.displayKey),
        containsAll(['modelPicker', 'env.CLAUDE_CODE_AUTO_COMPACT_WINDOW']),
      );

      final cleanedText = ClaudeSettingsGuard.cleanText(raw);
      final cleaned = jsonDecode(cleanedText) as Map<String, Object?>;
      expect(cleaned.containsKey('modelPicker'), isFalse);
      expect(cleaned.containsKey('env'), isFalse);
      expect(cleaned['enabledPlugins'], {'demo@market': true});
      expect(cleaned['extraKnownMarketplaces'], isEmpty);

      final afterAudit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        cleanedText,
      );
      expect(afterAudit.hasOverrides, isFalse);
    });

    test('redacts secrets in previews and signatures and strips all takeover '
        'categories while keeping normal env vars', () {
      const secretToken = 'sk-ant-super-secret-token-9999';
      const raw =
          '''
{
  "availableModels": ["custom-model"],
  "permissions": {
    "allow": ["Bash(git status)"]
  },
  "model": "claude-sonnet-4-6",
  "effortLevel": "high",
  "env": {
    "ANTHROPIC_BASE_URL": "http://127.0.0.1:3425",
    "ANTHROPIC_AUTH_TOKEN": "$secretToken",
    "ANTHROPIC_MODEL": "auto/gpt-6",
    "CLAUDE_CODE_EFFORT_LEVEL": "max",
    "CLAUDE_CODE_USE_BEDROCK": "1",
    "CLAUDE_CODE_USE_VERTEX": "0",
    "HTTP_PROXY": "http://127.0.0.1:7890"
  }
}
''';
      final audit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        raw,
      );
      expect(audit.suspectedSource, 'magpie');
      expect(audit.signature, isNot(contains(secretToken)));
      final byKey = {for (final item in audit.overrides) item.displayKey: item};
      expect(byKey.keys, {
        'env.ANTHROPIC_BASE_URL',
        'env.ANTHROPIC_AUTH_TOKEN',
        'env.CLAUDE_CODE_USE_BEDROCK',
        'availableModels',
        'env.ANTHROPIC_MODEL',
        'env.CLAUDE_CODE_EFFORT_LEVEL',
      });
      expect(byKey['env.ANTHROPIC_AUTH_TOKEN']!.preview, '••••••••');
      expect(
        byKey['env.ANTHROPIC_AUTH_TOKEN']!.kind,
        ClaudeSettingsOverrideKind.gateway,
      );
      expect(byKey['availableModels']!.kind, ClaudeSettingsOverrideKind.model);
      expect(
        byKey['env.CLAUDE_CODE_EFFORT_LEVEL']!.kind,
        ClaudeSettingsOverrideKind.behavior,
      );

      final cleaned = jsonDecode(
        ClaudeSettingsGuard.cleanText(raw),
      ) as Map<String, Object?>;
      expect(cleaned['permissions'], {
        'allow': ['Bash(git status)'],
      });
      expect(cleaned['model'], 'claude-sonnet-4-6');
      expect(cleaned['effortLevel'], 'high');
      expect(cleaned['env'], {
        'CLAUDE_CODE_USE_VERTEX': '0',
        'HTTP_PROXY': 'http://127.0.0.1:7890',
      });
    });

    test('does not flag clean Claude Code settings', () {
      const raw = '''
{
  "permissions": { "allow": ["Read"] },
  "hooks": {},
  "enabledPlugins": {},
  "model": "opus",
  "effortLevel": "medium",
  "env": {
    "CLAUDE_CODE_USE_BEDROCK": "0",
    "CLAUDE_CODE_DISABLE_1M_CONTEXT": "false",
    "DISABLE_TELEMETRY": "1"
  }
}
''';
      final audit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        raw,
      );
      expect(audit.hasOverrides, isFalse);
      expect(audit.signature, isEmpty);
    });

    test('inspect never writes; dismiss suppresses same signature until file '
        'changes; restoreDefaults backs up and cleans', () async {
      final dir = await Directory.systemTemp.createTemp('claude-guard-test');
      addTearDown(() => dir.delete(recursive: true));
      final settingsFile = File(p.join(dir.path, 'settings.json'));
      const original = '''
{
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "272000"
  },
  "enabledPlugins": { "a": true }
}
''';
      await settingsFile.writeAsString(original);

      final storage = GlobalStorage(p.join(dir.path, 'storage.json'));
      await storage.load();
      var writes = 0;
      final guard = ClaudeSettingsGuard(
        readFile: () async =>
            (path: settingsFile.path, text: await settingsFile.readAsString()),
        writeWithBackup: (path, cleaned) async {
          writes++;
          final backup = '$path.bak';
          await File(path).copy(backup);
          await File(path).writeAsString(cleaned);
          return backup;
        },
        storage: storage,
      );

      await guard.inspect();
      expect(writes, 0);
      expect(guard.shouldPrompt, isTrue);

      await guard.dismiss();
      expect(writes, 0);
      expect(guard.shouldPrompt, isFalse);

      // Re-inspecting identical file stays dismissed.
      await guard.inspect();
      expect(guard.shouldPrompt, isFalse);

      // External tool modifies it again -> prompts again.
      await settingsFile.writeAsString('''
{
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "150000"
  },
  "enabledPlugins": { "a": true }
}
''');
      await guard.inspect();
      expect(guard.shouldPrompt, isTrue);

      // Explicit restore writes backup + cleaned file.
      final backup = await guard.restoreDefaults();
      expect(writes, 1);
      expect(backup, '${settingsFile.path}.bak');
      expect(await File(backup!).exists(), isTrue);
      expect(await File(backup).readAsString(), contains('150000'));
      final after =
          jsonDecode(await settingsFile.readAsString()) as Map<String, Object?>;
      expect(after.containsKey('env'), isFalse);
      expect(after['enabledPlugins'], {'a': true});
      expect(guard.audit?.hasOverrides, isFalse);
      expect(guard.shouldPrompt, isFalse);
    });
  });

  group('Claude settings guard dialog & ModelsSettingsPage banner', () {
    Widget wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

    testWidgets('dialog lists overrides, ignores without writing, and restores '
        'when confirmed', (tester) async {
      var disk = '''
{
  "modelPicker": {
    "options": [
      { "description": "via magpie", "model": "auto/gpt-6.1-sol[1m]" }
    ]
  },
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "272000"
  },
  "enabledPlugins": {}
}
''';
      var writes = 0;
      final guard = ClaudeSettingsGuard(
        readFile: () async => (path: '/u/.claude/settings.json', text: disk),
        writeWithBackup: (path, cleaned) async {
          writes++;
          disk = cleaned;
          return '$path.bak';
        },
      );
      await guard.inspect();

      bool? restoredResult;
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                restoredResult = await showClaudeSettingsGuardDialog(
                  context,
                  guard: guard,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );

      // Open dialog and click Ignore -> no writes, dismissed.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('检测到 Claude Code 配置被修改'), findsOneWidget);
      expect(find.text('env.CLAUDE_CODE_AUTO_COMPACT_WINDOW'), findsOneWidget);
      expect(find.text('modelPicker'), findsOneWidget);
      expect(find.textContaining('magpie'), findsWidgets);

      await tester.tap(find.text('暂不处理'));
      await tester.pumpAndSettle();
      expect(writes, 0);
      expect(restoredResult, isFalse);
      expect(guard.shouldPrompt, isFalse);

      // Open again and click Restore Defaults -> cleaned & written.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(writes, 1);
      expect(restoredResult, isTrue);
      expect(guard.audit?.hasOverrides, isFalse);
      final decoded = jsonDecode(disk) as Map<String, Object?>;
      expect(decoded, {'enabledPlugins': <String, Object?>{}});
    });

    testWidgets(
      'Linux: dragging the header over guard dialog moves the window without dismissing',
      (tester) async {
        final calls = <String>[];
        const channel = MethodChannel('baocode/window');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        final guard = ClaudeSettingsGuard(
          readFile: () async => (
            path: '/u/.claude/settings.json',
            text: '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"272000"}}',
          ),
          writeWithBackup: (path, cleaned) async => '$path.bak',
        );
        await guard.inspect();

        await tester.pumpWidget(
          wrap(
            Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showClaudeSettingsGuardDialog(context, guard: guard),
                child: const Text('open'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text('检测到 Claude Code 配置被修改'), findsOneWidget);

        final gesture = await tester.startGesture(
          const Offset(200, 12),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryButton,
        );
        await gesture.moveTo(const Offset(240, 14));
        await gesture.up();
        await tester.pumpAndSettle();

        expect(calls, ['dragWindow']);
        expect(find.text('检测到 Claude Code 配置被修改'), findsOneWidget);

        await tester.tapAt(const Offset(200, 12));
        await tester.pumpAndSettle();
        expect(find.text('检测到 Claude Code 配置被修改'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('ModelsSettingsPage shows banner and hides it after restore', (
      tester,
    ) async {
      var disk = '''
{
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "272000"
  }
}
''';
      final guard = ClaudeSettingsGuard(
        readFile: () async => (path: '/u/.claude/settings.json', text: disk),
        writeWithBackup: (path, cleaned) async {
          disk = cleaned;
          return '$path.bak';
        },
      );
      final providers = ModelProviders.memory();

      await tester.pumpWidget(
        wrap(
          ModelsSettingsPage(
            providers: providers,
            featured: Future.value(const []),
            claudeSettingsGuard: guard,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('查看并恢复'), findsOneWidget);
      await tester.tap(find.text('查看并恢复'));
      await tester.pumpAndSettle();
      expect(find.text('恢复默认'), findsOneWidget);
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();

      expect(find.text('查看并恢复'), findsNothing);
    });

    testWidgets(
      'dialog separates settings.json and OS env overrides and hides restore '
      'when only OS env vars remain',
      (tester) async {
        var disk = '''
{
  "env": {
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "custom-sonnet",
    "ANTHROPIC_DEFAULT_SONNET_MODEL_NAME": "Custom Sonnet",
    "ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION": "Custom desc",
    "ANTHROPIC_DEFAULT_FABLE_MODEL": "custom-fable",
    "ANTHROPIC_DEFAULT_FABLE_MODEL_NAME": "Fable",
    "ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION": "Fable desc"
  },
  "hooks": { "PreToolUse": [] }
}
''';
        final guard = ClaudeSettingsGuard(
          readFile: () async => (path: '/u/.claude/settings.json', text: disk),
          readEnvironment: () => const {
            'ANTHROPIC_BASE_URL': 'https://old-gateway.example.com',
            'ANTHROPIC_AUTH_TOKEN': 'sk-env-secret',
          },
          writeWithBackup: (path, cleaned) async {
            disk = cleaned;
            return '$path.bak';
          },
        );
        final providers = ModelProviders.memory();

        await tester.pumpWidget(
          wrap(
            ModelsSettingsPage(
              providers: providers,
              featured: Future.value(const []),
              claudeSettingsGuard: guard,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both file and env overrides detected in banner.
        expect(find.text('查看并恢复'), findsOneWidget);
        await tester.tap(find.text('查看并恢复'));
        await tester.pumpAndSettle();

        expect(
          find.text('env.ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION'),
          findsOneWidget,
        );
        expect(find.text('本机 / 系统环境变量'), findsOneWidget);
        expect(find.text('ANTHROPIC_BASE_URL'), findsOneWidget);
        expect(find.text('恢复默认'), findsOneWidget);

        // Restoring cleans all ANTHROPIC_DEFAULT_* keys from settings.json,
        // while keeping hooks and leaving OS env vars reported.
        await tester.tap(find.text('恢复默认'));
        await tester.pumpAndSettle();

        final cleaned = jsonDecode(disk) as Map<String, Object?>;
        expect(cleaned.containsKey('env'), isFalse);
        expect(cleaned['hooks'], {'PreToolUse': <Object?>[]});
        expect(guard.audit?.hasFileOverrides, isFalse);
        expect(guard.audit?.hasEnvironmentOverrides, isTrue);

        // Banner switches to env-only view button and dialog hides Restore.
        expect(find.text('查看详情'), findsOneWidget);
        await tester.tap(find.text('查看详情'));
        await tester.pumpAndSettle();
        expect(find.text('恢复默认'), findsNothing);
        expect(find.text('ANTHROPIC_BASE_URL'), findsOneWidget);
      },
    );
  });

  group('Claude settings guard + ClaudeCodeKernel model cache e2e', () {
    const staleCustomModels = <Map<String, Object?>>[
      {
        'value': 'default',
        'displayName': 'Default',
        'description': 'Old custom default',
        'resolvedModel': 'custom-sonnet',
      },
      {
        'value': 'fable',
        'displayName': 'Fable Custom',
        'description': 'From deleted ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION',
      },
    ];

    const cleanOfficialModels = <Map<String, Object?>>[
      {
        'value': 'default',
        'displayName': 'Default (recommended)',
        'description': 'Claude Sonnet 4.6',
      },
      {
        'value': 'opus',
        'displayName': 'Opus',
        'description': 'Claude Opus 4.6',
      },
      {
        'value': 'haiku',
        'displayName': 'Haiku',
        'description': 'Claude Haiku 4.5',
      },
    ];

    test('strips full ANTHROPIC_DEFAULT_* family and keeps safe settings', () {
      const raw = '''
{
  "modelPicker": {
    "replaceBuiltInOptions": true,
    "options": [
      { "model": "custom-1", "label": "Custom 1", "description": "Old" }
    ]
  },
  "env": {
    "ANTHROPIC_BASE_URL": "https://gw.example.com",
    "ANTHROPIC_AUTH_TOKEN": "sk-secret",
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "m-sonnet",
    "ANTHROPIC_DEFAULT_SONNET_MODEL_NAME": "Sonnet Custom",
    "ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION": "Sonnet Desc",
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "m-opus",
    "ANTHROPIC_DEFAULT_OPUS_MODEL_NAME": "Opus Custom",
    "ANTHROPIC_DEFAULT_OPUS_MODEL_DESCRIPTION": "Opus Desc",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "m-haiku",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL_NAME": "Haiku Custom",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL_DESCRIPTION": "Haiku Desc",
    "ANTHROPIC_DEFAULT_FABLE_MODEL": "m-fable",
    "ANTHROPIC_DEFAULT_FABLE_MODEL_NAME": "Fable Custom",
    "ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION": "Fable Desc",
    "CLAUDE_CODE_MAX_CONTEXT_TOKENS": "200000",
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "180000",
    "CLAUDE_CODE_DISABLE_1M_CONTEXT": "1",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
  },
  "permissions": { "deny": ["Bash(rm -rf *)"] },
  "hooks": {}
}
''';
      final audit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        raw,
      );
      expect(audit.hasFileOverrides, isTrue);
      expect(
        audit.fileOverrides.map((e) => e.displayKey),
        containsAll([
          'modelPicker',
          'env.ANTHROPIC_DEFAULT_SONNET_MODEL',
          'env.ANTHROPIC_DEFAULT_SONNET_MODEL_NAME',
          'env.ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION',
          'env.ANTHROPIC_DEFAULT_FABLE_MODEL',
          'env.ANTHROPIC_DEFAULT_FABLE_MODEL_NAME',
          'env.ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION',
          'env.CLAUDE_CODE_MAX_CONTEXT_TOKENS',
          'env.CLAUDE_CODE_AUTO_COMPACT_WINDOW',
          'env.CLAUDE_CODE_DISABLE_1M_CONTEXT',
        ]),
      );
      expect(
        audit.fileOverrides
            .firstWhere(
              (e) => e.displayKey == 'env.ANTHROPIC_DEFAULT_FABLE_MODEL',
            )
            .kind,
        ClaudeSettingsOverrideKind.model,
      );
      final envAudit = ClaudeSettingsGuard.auditText(
        '/u/.claude/settings.json',
        '{}',
        environment: const {'ANTHROPIC_DEFAULT_FABLE_MODEL': 'env-fable'},
      );
      expect(envAudit.hasEnvironmentOverrides, isTrue);
      expect(
        envAudit.environmentOverrides.single.displayKey,
        'ANTHROPIC_DEFAULT_FABLE_MODEL',
      );
      expect(
        envAudit.environmentOverrides.single.kind,
        ClaudeSettingsOverrideKind.model,
      );

      final cleaned = jsonDecode(
        ClaudeSettingsGuard.cleanText(raw),
      ) as Map<String, Object?>;
      expect(cleaned.containsKey('modelPicker'), isFalse);
      expect(cleaned['env'], {'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC': '1'});
      expect(cleaned['permissions'], {
        'deny': ['Bash(rm -rf *)'],
      });
      expect(cleaned['hooks'], isEmpty);
      expect(
        ClaudeSettingsGuard.auditText(
          '/u/.claude/settings.json',
          jsonEncode(cleaned),
        ).hasOverrides,
        isFalse,
      );
    });

    test('restoreDefaults invalidates stale cache, releases old builtin CLI, '
        'and repopulates fresh models from probe', () async {
      final dir = await Directory.systemTemp.createTemp('claude-cache-e2e');
      addTearDown(() async {
        ClaudeCodeKernel.modelCache = null;
        await dir.delete(recursive: true);
      });

      final settingsFile = File(p.join(dir.path, 'settings.json'));
      await settingsFile.writeAsString(
        jsonEncode({
          'env': {
            'ANTHROPIC_DEFAULT_FABLE_MODEL': 'm-fable',
            'ANTHROPIC_DEFAULT_FABLE_MODEL_NAME': 'Fable Custom',
            'ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION': 'Old desc',
          },
        }),
      );

      final storagePath = p.join(dir.path, 'storage.json');
      final storage = GlobalStorage(storagePath);
      await storage.load();
      ClaudeCodeKernel.modelCache = storage;

      final launches = <ClaudeLaunch>[];
      final clis = <FakeCli>[];
      Future<ClaudeCodeTransport> startCli(ClaudeLaunch launch) async {
        launches.add(launch);
        final raw = jsonDecode(await settingsFile.readAsString()) as Map;
        final hasStale =
            (raw['env'] as Map?)?.containsKey(
              'ANTHROPIC_DEFAULT_FABLE_MODEL',
            ) ==
            true;
        final cli = FakeCli(
          answers: {
            'initialize': {
              'commands': const <Object?>[],
              'models': hasStale ? staleCustomModels : cleanOfficialModels,
            },
          },
        );
        clis.add(cli);
        return cli;
      }

      final guard = ClaudeSettingsGuard(
        readFile: () async =>
            (path: settingsFile.path, text: await settingsFile.readAsString()),
        writeWithBackup: (path, cleaned) async {
          final backup = '$path.bak';
          await File(path).copy(backup);
          await File(path).writeAsString(cleaned);
          return backup;
        },
        storage: storage,
        onModelConfigChanged: (fingerprint, {required restored}) =>
            ClaudeCodeKernel.syncModelCache(
              fingerprint: fingerprint,
              forceInvalidate: restored,
            ),
      );

      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: dir.path),
        start: startCli,
        providers: ModelProviders.memory(),
      );
      addTearDown(kernel.dispose);

      // 1. Initial launch caches stale custom models from dirty settings.json.
      await guard.inspect();
      await ClaudeCodeKernel.refreshBuiltinModels();
      kernel.prepare();
      await pumpEventQueue();
      // Wait for async storage.json write triggered by _applyInitialize.
      for (var i = 0; i < 40; i++) {
        if (storage.get<List<Object?>>(ClaudeCodeKernel.modelCacheKey) !=
            null) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(kernel.model.options.map((o) => o.id), ['default', 'fable']);
      expect(
        storage.get<List<Object?>>(ClaudeCodeKernel.modelCacheKey)?.length,
        2,
      );
      final firstCli = clis.last;
      expect(firstCli.closed, isFalse);

      // 2. Restore Defaults cleans settings.json, releases the old CLI process,
      // invalidates storage cache, and probes clean models automatically.
      final backup = await guard.restoreDefaults();
      expect(backup, isNotNull);
      await ClaudeCodeKernel.refreshBuiltinModels();
      await pumpEventQueue();

      expect(firstCli.closed, isTrue);
      expect(launches.last.persist, isFalse);
      expect(kernel.model.options.map((o) => o.id), [
        'default',
        'opus',
        'haiku',
      ]);

      // Verify persisted storage.json now holds the clean models + fingerprint.
      final reloaded = GlobalStorage(storagePath);
      await reloaded.load();
      final saved = reloaded.get<List<Object?>>(ClaudeCodeKernel.modelCacheKey);
      expect(saved, isNotNull);
      expect(saved!.map((e) => (e as Map)['value']), [
        'default',
        'opus',
        'haiku',
      ]);
      expect(
        reloaded.get<String>(ClaudeCodeKernel.modelCacheFingerprintKey),
        guard.audit?.modelConfigFingerprint,
      );
    });

    test('external manual cleanup of settings.json invalidates legacy cache on '
        'restart and repopulates fresh models', () async {
      final dir = await Directory.systemTemp.createTemp('claude-restart-e2e');
      addTearDown(() async {
        ClaudeCodeKernel.modelCache = null;
        await dir.delete(recursive: true);
      });

      final settingsFile = File(p.join(dir.path, 'settings.json'));
      // Simulate user already cleaned settings.json externally, while
      // storage.json still has legacy cached custom models without fingerprint.
      await settingsFile.writeAsString(
        jsonEncode({
          'env': {'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC': '1'},
        }),
      );
      final storagePath = p.join(dir.path, 'storage.json');
      await File(storagePath).writeAsString(
        jsonEncode({ClaudeCodeKernel.modelCacheKey: staleCustomModels}),
      );

      final storage = GlobalStorage(storagePath);
      await storage.load();
      ClaudeCodeKernel.modelCache = storage;

      var probeCalls = 0;
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: dir.path),
        start: (launch) async {
          probeCalls++;
          return FakeCli(
            answers: {
              'initialize': {
                'commands': const <Object?>[],
                'models': cleanOfficialModels,
              },
            },
          );
        },
        providers: ModelProviders.memory(),
      );
      addTearDown(kernel.dispose);

      // Before guard.inspect(), legacy cache is loaded.
      expect(kernel.model.options.map((o) => o.id), ['default', 'fable']);

      final guard = ClaudeSettingsGuard(
        readFile: () async =>
            (path: settingsFile.path, text: await settingsFile.readAsString()),
        storage: storage,
        onModelConfigChanged: (fingerprint, {required restored}) =>
            ClaudeCodeKernel.syncModelCache(
              fingerprint: fingerprint,
              forceInvalidate: restored,
            ),
      );

      // Startup inspect detects missing/mismatched fingerprint -> invalidates
      // stale cache and probes clean models.
      await guard.inspect();
      await ClaudeCodeKernel.refreshBuiltinModels();
      await pumpEventQueue();

      expect(probeCalls, 1);
      expect(kernel.model.options.map((o) => o.id), [
        'default',
        'opus',
        'haiku',
      ]);

      // Re-inspecting with unchanged settings does NOT re-probe.
      await guard.inspect();
      await pumpEventQueue();
      expect(probeCalls, 1);
    });

    test('manual deletion of claudeCode.models falls back to Default and '
        'repopulates when probe succeeds', () async {
      final dir = await Directory.systemTemp.createTemp('claude-deleted-cache');
      addTearDown(() async {
        ClaudeCodeKernel.modelCache = null;
        await dir.delete(recursive: true);
      });

      final settingsFile = File(p.join(dir.path, 'settings.json'));
      await settingsFile.writeAsString('{}');
      final cleanFingerprint = ClaudeSettingsGuard.auditText(
        settingsFile.path,
        '{}',
      ).modelConfigFingerprint;

      final storagePath = p.join(dir.path, 'storage.json');
      // Fingerprint exists, but user deleted `claudeCode.models` manually.
      await File(storagePath).writeAsString(
        jsonEncode({
          ClaudeCodeKernel.modelCacheFingerprintKey: cleanFingerprint,
        }),
      );

      final storage = GlobalStorage(storagePath);
      await storage.load();
      ClaudeCodeKernel.modelCache = storage;

      var failProbe = true;
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: dir.path),
        start: (_) async {
          if (failProbe) throw StateError('cli unavailable');
          return FakeCli(
            answers: {
              'initialize': {
                'commands': const <Object?>[],
                'models': cleanOfficialModels,
              },
            },
          );
        },
        providers: ModelProviders.memory(),
      );
      addTearDown(kernel.dispose);

      // Even before probe succeeds, picker falls back to Default (never empty).
      expect(kernel.model.options.map((o) => o.id), ['default']);

      final guard = ClaudeSettingsGuard(
        readFile: () async =>
            (path: settingsFile.path, text: await settingsFile.readAsString()),
        storage: storage,
        onModelConfigChanged: (fingerprint, {required restored}) =>
            ClaudeCodeKernel.syncModelCache(
              fingerprint: fingerprint,
              forceInvalidate: restored,
            ),
      );

      // Failed probe keeps Default fallback safely.
      await guard.inspect();
      await ClaudeCodeKernel.refreshBuiltinModels();
      await pumpEventQueue();
      expect(kernel.model.options.map((o) => o.id), ['default']);

      // Once CLI is reachable, inspect repopulates the missing cache.
      failProbe = false;
      await guard.inspect();
      await ClaudeCodeKernel.refreshBuiltinModels();
      await pumpEventQueue();
      expect(kernel.model.options.map((o) => o.id), [
        'default',
        'opus',
        'haiku',
      ]);
    });
  });
}
