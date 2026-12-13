/// Web stub: no local Claude Code settings file exists.
Future<({String path, String text})?> readClaudeSettingsFile() async => null;

Future<String> writeClaudeSettingsWithBackup(
  String path,
  String cleanedText,
) async => '$path.bak';
