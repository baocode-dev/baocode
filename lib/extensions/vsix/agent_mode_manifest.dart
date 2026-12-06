import 'package:path/path.dart' as p;

/// 可安装的声明与实际加载使用同一校验，避免显示支持却加载不了模式。
Iterable<Map<String, Object?>> agentModeDeclarations(
  Map<String, Object?> manifest,
) sync* {
  final contributes = manifest['contributes'];
  if (contributes is! Map) return;
  final nested = contributes['bao'];
  for (final entries in [
    contributes['baoAgentModes'],
    if (nested is Map) nested['agentModes'],
  ]) {
    if (entries is! List) continue;
    for (final entry in entries) {
      if (entry is! Map || entry.keys.any((key) => key is! String)) continue;
      final id = entry['id'];
      final label = entry['label'];
      final prompt = entry['prompt'];
      if (id is! String ||
          !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(id) ||
          label is! String ||
          label.trim().isEmpty ||
          prompt is! String ||
          agentModePromptPath(prompt) == null) {
        continue;
      }
      if (entry['promptMode'] != null &&
          entry['promptMode'] != 'append' &&
          entry['promptMode'] != 'replace') {
        continue;
      }
      var valid = true;
      for (final key in ['icon', 'description', 'permissionMode']) {
        if (entry[key] != null && entry[key] is! String) valid = false;
      }
      for (final key in ['tools', 'kernels']) {
        final value = entry[key];
        if (value != null &&
            (value is! List ||
                value.any((item) => item is! String || item.trim().isEmpty))) {
          valid = false;
        }
      }
      for (final key in ['folderInstructions', 'userServers']) {
        if (entry[key] != null && entry[key] is! bool) valid = false;
      }
      if (valid) yield entry.cast<String, Object?>();
    }
  }
}

/// 包路径采用相对路径，同时排除 Windows 驱动器、UNC、流名及两种分隔符逃逸。
String? agentModePromptPath(String path) {
  final relative = path.trim().replaceAll('\\', '/');
  if (relative.isEmpty ||
      relative.contains(':') ||
      relative.contains('\u0000') ||
      relative.startsWith('/') ||
      relative.split('/').contains('..')) {
    return null;
  }
  final normalized = p.posix.normalize(relative);
  return normalized == '.' ? null : normalized;
}
