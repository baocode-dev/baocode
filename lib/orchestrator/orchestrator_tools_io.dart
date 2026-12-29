import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../kernel/claude_code/claude_environment.dart';
import '../platform/data_dir.dart'
    show DataDirectory, removeLegacyManagedSkill, writeFileAtomically;
import 'orchestrator_skill.dart';

bool _started = false;

/// Registers orchestrator MCP tools once on desktop outside `FLUTTER_TEST` and
/// installs/refreshes the built-in `baocode-orchestrator` skill asynchronously.
void startOrchestratorTools(void Function() register) {
  if (_started || Platform.environment.containsKey('FLUTTER_TEST')) return;
  _started = true;
  unawaited(installOrchestratorSkill());
  register();
}

/// Writes `SKILL.md` for [OrchestratorSkill] into BaoCode's managed skills
/// directory
/// (`<DataDirectory>/bundled-skills/.claude/skills/baocode-orchestrator/`), or
/// `<configDir>/skills/baocode-orchestrator/` when [configDir] is supplied.
Future<void> installOrchestratorSkill({String? configDir}) async {
  try {
    final file = File(
      configDir != null
          ? p.join(configDir, 'skills', OrchestratorSkill.name, 'SKILL.md')
          : p.join(
              DataDirectory.current.bundledSkillsDir,
              '.claude',
              'skills',
              OrchestratorSkill.name,
              'SKILL.md',
            ),
    );
    final existing = await file.exists() ? await file.readAsString() : null;
    final text = OrchestratorSkill.text();
    if (OrchestratorSkill.stale(existing, text)) {
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, text);
    }
    if (configDir == null) {
      await removeLegacyManagedSkill(
        legacyConfigDir: await ClaudeEnvironment.configDir(),
        name: OrchestratorSkill.name,
        marker: OrchestratorSkill.marker,
      );
    }
  } on Object catch (error) {
    debugPrint('The orchestrator skill was not written: $error');
  }
}
