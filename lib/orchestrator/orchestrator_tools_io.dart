import 'dart:async';
import 'dart:io';

import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show writeFileAtomically;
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

/// Writes `SKILL.md` for [OrchestratorSkill] into
/// `<configDir>/skills/baocode-orchestrator/` when missing or managed & stale.
Future<void> installOrchestratorSkill({String? configDir}) async {
  try {
    final root = configDir ?? await ClaudeEnvironment.configDir();
    final file = File(
      p.join(root, 'skills', OrchestratorSkill.name, 'SKILL.md'),
    );
    final existing = await file.exists() ? await file.readAsString() : null;
    final text = OrchestratorSkill.text();
    if (!OrchestratorSkill.stale(existing, text)) return;
    await file.parent.create(recursive: true);
    await writeFileAtomically(file, text);
  } on Object catch (error) {
    debugPrint('The orchestrator skill was not written: $error');
  }
}
