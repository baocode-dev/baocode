import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart' show CustomizationKind;
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/process_transport_io.dart';
import 'package:baocode/kernel/plugins/plugin_skill.dart';
import 'package:baocode/kernel/plugins/plugin_tools_io.dart';
import 'package:baocode/orchestrator/orchestrator_skill.dart';
import 'package:baocode/orchestrator/orchestrator_tools_io.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/stash/stash_io.dart';
import 'package:baocode/stash/stash_skill.dart';
import 'package:baocode/usage/usage_skill.dart';
import 'package:baocode/usage/usage_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Directory dataDir;
  late Directory claudeConfigDir;
  late Directory stashRoot;
  late DataDirectory previousDataDir;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('baocode-1828-layer1-');
    dataDir = Directory(p.join(temp.path, 'data'))..createSync();
    claudeConfigDir = Directory(p.join(temp.path, 'claude-config'));
    stashRoot = Directory(p.join(temp.path, 'stash'))..createSync();
    previousDataDir = DataDirectory.current;
    DataDirectory.current = DataDirectory(dataDir.path);
    ProcessTransport.resetOnboardingForTest();
  });

  tearDown(() {
    ProcessTransport.resetOnboardingForTest();
    DataDirectory.current = previousDataDir;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('ensureOnboarding runs once per config location and deduplicates '
      'concurrent calls', () async {
    var calls = 0;
    Future<bool> fakePrepare({Map<String, String>? environment}) async {
      calls++;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return true;
    }

    final envA = {'HOME': p.join(temp.path, 'home-a')};
    final envB = {
      'HOME': p.join(temp.path, 'home-a'),
      'CLAUDE_CONFIG_DIR': p.join(temp.path, 'config-b'),
    };
    await Future.wait([
      ProcessTransport.ensureOnboarding(envA, prepare: fakePrepare),
      ProcessTransport.ensureOnboarding(envA, prepare: fakePrepare),
    ]);
    expect(calls, 1);

    await ProcessTransport.ensureOnboarding(envA, prepare: fakePrepare);
    expect(calls, 1);

    await ProcessTransport.ensureOnboarding(envB, prepare: fakePrepare);
    expect(calls, 2);
  });

  test(
    'all 4 managed skills install under DataDirectory.bundledSkillsDir '
    'without touching ~/.claude/skills and are discoverable by all layers',
    () async {
      expect(DataDirectory.current.existingBundledSkillsDir, isNull);
      expect(DataDirectory.current.existingBundledSkillsPath, isNull);

      await UsageTools.installSkill();
      await installPluginSkill();
      await installOrchestratorSkill();
      await installStashSkill(stashRoot.path);

      // Nothing written to ~/.claude/skills/ or configDir.
      expect(claudeConfigDir.existsSync(), isFalse);

      final bundledRoot = DataDirectory.current.bundledSkillsDir;
      final skillsPath = p.join(bundledRoot, '.claude', 'skills');
      expect(DataDirectory.current.existingBundledSkillsDir, bundledRoot);
      expect(DataDirectory.current.existingBundledSkillsPath, skillsPath);

      final expectedNames = {
        UsageSkill.name,
        PluginSkill.name,
        OrchestratorSkill.name,
        StashSkill.name,
      };
      for (final name in expectedNames) {
        expect(
          File(p.join(skillsPath, name, 'SKILL.md')).existsSync(),
          isTrue,
          reason: 'expected $name/SKILL.md under bundledSkillsDir',
        );
      }

      // Claude Code CLI receives --add-dir <bundledRoot> without marking it as
      // a workspace folder.
      final launch = ClaudeLaunch(
        cwd: temp.path,
        skillsDirectory: DataDirectory.current.existingBundledSkillsDir,
      );
      expect(launch.directories, isEmpty);
      expect(launch.arguments, containsAllInOrder(['--add-dir', bundledRoot]));

      // Built-in bao_agent / ForeignBrief discover all 4 via extraSkillDirs.
      final brief = ForeignBrief.of(
        environment: {
          'HOME': p.join(temp.path, 'empty-home'),
          'CLAUDE_CONFIG_DIR': claudeConfigDir.path,
        },
        cwd: temp.path,
        prepareAutoMemory: false,
        extraSkillDirs: [skillsPath],
      );
      expect(
        brief.skills.map((s) => s.name).toSet(),
        containsAll(expectedNames),
      );
      expect(claudeConfigDir.existsSync(), isFalse);

      // Customize store surfaces all 4 skills and lets a user skill override.
      final userOverrideDir = Directory(
        p.join(claudeConfigDir.path, 'skills', UsageSkill.name),
      )..createSync(recursive: true);
      File(p.join(userOverrideDir.path, 'SKILL.md')).writeAsStringSync(
        '---\nname: ${UsageSkill.name}\ndescription: User override\n---\n',
      );
      final store = CustomizationStore(
        configDir: claudeConfigDir.path,
        homeDir: temp.path,
      );
      final listed = await store.list(CustomizationKind.skills);
      expect(listed.map((s) => s.name).toSet(), containsAll(expectedNames));
      final usageSkill = listed.singleWhere((s) => s.name == UsageSkill.name);
      expect(usageSkill.description, 'User override');
      expect(usageSkill.path, p.join(userOverrideDir.path, 'SKILL.md'));
    },
  );

  test('EngineOptions round-trips extraSkillDirs through JSON', () {
    final opts = EngineOptions(
      cwd: temp.path,
      extraSkillDirs: const ['/a/skills', '/b/skills'],
    );
    final decoded = EngineOptions.fromJson(opts.toJson());
    expect(decoded.extraSkillDirs, ['/a/skills', '/b/skills']);
  });
}
