/// Web/non-IO stub for plugin MCP tool startup and local filesystem helpers.
void startPluginTools(void Function() register) {}

Future<void> installPluginSkill({String? configDir}) async {}

Future<Map<String, Object?>> validatePluginDirectory(
  String rawPath, {
  String? cwd,
  String? homeDir,
}) async => const {
  'valid': false,
  'errors': ['Plugin validation is only available on desktop.'],
  'warnings': <String>[],
};
