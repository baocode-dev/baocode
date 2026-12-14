import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/claude_code/claude_settings_guard.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/settings/pages/claude_settings_guard_dialog.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  });
}
