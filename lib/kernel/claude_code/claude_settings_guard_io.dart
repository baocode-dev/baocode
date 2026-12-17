import 'dart:io';

import 'package:path/path.dart' as p;

import 'claude_environment.dart';

/// Returns the current process environment map.
Map<String, String> readProcessEnvironment() => Platform.environment;

/// Reads `~/.claude/settings.json` (respecting `CLAUDE_CONFIG_DIR`) as raw
/// text, or returns null if the file does not exist or cannot be read.
Future<({String path, String text})?> readClaudeSettingsFile() async {
  try {
    final dir = await ClaudeEnvironment.configDir();
    if (dir.isEmpty) return null;
    final filePath = p.join(dir, 'settings.json');
    final file = File(filePath);
    if (!await file.exists()) return null;
    final text = await file.readAsString();
    return (path: filePath, text: text);
  } on Object {
    return null;
  }
}

/// Backs up [path] to `<path>.bak` and atomically writes [cleanedText] in its
/// place. Returns the backup path.
Future<String> writeClaudeSettingsWithBackup(
  String path,
  String cleanedText,
) async {
  final file = File(path);
  final backupPath = '$path.bak';
  if (await file.exists()) {
    await file.copy(backupPath);
  }
  await file.writeAsString(cleanedText);
  return backupPath;
}
