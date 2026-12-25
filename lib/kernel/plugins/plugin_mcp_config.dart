import 'dart:io';

import 'package:path/path.dart' as p;

import 'kernel_plugin_manager.dart';

const _claudePluginRoot = r'${CLAUDE_PLUGIN_ROOT}';
const _baoPluginRoot = r'${BAOCODE_PLUGIN_ROOT}';

/// Collects validated `baocode.mcpServers` configurations from all enabled
/// BaoCode plugins on [manager] (defaulting to [KernelPluginManager.current]).
///
/// Each server is keyed as `plugin:<pluginId>:<key>` to match Claude Code's
/// plugin MCP namespace. `${CLAUDE_PLUGIN_ROOT}` and `${BAOCODE_PLUGIN_ROOT}`
/// placeholders are expanded to the plugin's canonical install directory, and
/// any `cwd`, `command`, or `args` path that traverses or symlinks outside that
/// directory causes that server entry to be skipped.
///
/// Plugin OS-keychain secrets are never injected here; `${VAR}` references in
/// `env`, `headers`, or `url` remain untouched for `McpBridge` to expand from
/// the non-secret command environment.
Map<String, Map<String, Object?>> enabledPluginMcpServers([
  KernelPluginManager? manager,
]) {
  final current = manager ?? KernelPluginManager.current;
  if (current == null) return const {};
  final out = <String, Map<String, Object?>>{};
  for (final record in current.enabledPlugins) {
    final declared = record.manifest.mcpServers;
    if (declared.isEmpty) continue;
    final pkgDir = current.installDirOf(record.id);
    if (pkgDir == null || pkgDir.isEmpty) continue;
    final String realRoot;
    try {
      final dir = Directory(pkgDir);
      if (!dir.existsSync()) continue;
      realRoot = dir.resolveSymbolicLinksSync();
    } on FileSystemException {
      continue;
    }
    for (final MapEntry(:key, :value) in declared.entries) {
      final name = key.trim();
      if (name.isEmpty || value is! Map) continue;
      final sanitized = sanitizePluginMcpConfig(
        value.cast<Object?, Object?>(),
        packageRoot: realRoot,
        label: 'mcpServers.$name',
      );
      if (sanitized == null) continue;
      out['plugin:${record.id}:$name'] = sanitized;
    }
  }
  return out;
}

/// Validates and expands a single plugin MCP server config against canonical
/// [packageRoot], returning `null` if the config is invalid or escapes
/// [packageRoot].
Map<String, Object?>? sanitizePluginMcpConfig(
  Map<Object?, Object?> raw, {
  required String packageRoot,
  String label = 'mcpServers',
}) {
  final rawType = raw['type'] is String ? (raw['type']! as String).trim() : null;
  if (rawType == 'sdk') return null;

  final out = <String, Object?>{
    for (final MapEntry(:key, :value) in raw.entries)
      if (key is String) key: value,
  };

  final rawUrl = raw['url'];
  final isRemoteType =
      rawType == 'http' ||
      rawType == 'streamable-http' ||
      rawType == 'sse' ||
      (rawType == null && rawUrl != null);
  if (isRemoteType) {
    if (rawUrl is! String || rawUrl.trim().isEmpty) return null;
    final trimmed = rawUrl.trim();
    if (!trimmed.startsWith(r'${')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return null;
      }
    }
    out['url'] = trimmed;
    if (raw['headers'] case final Map<Object?, Object?> headers) {
      out['headers'] = <String, String>{
        for (final MapEntry(:key, :value) in headers.entries)
          if (key is String && key.trim().isNotEmpty && value != null)
            key.trim(): '$value',
      };
    }
    return out;
  }

  final rawCommand = raw['command'];
  if (rawCommand is! String || rawCommand.trim().isEmpty) return null;
  final command = _resolvePathLike(
    rawCommand.trim(),
    packageRoot,
    label: '$label.command',
    allowBareOrAbsolute: true,
    allowRootItself: false,
  );
  if (command == null) return null;
  out['command'] = command;

  if (raw['args'] != null) {
    if (raw['args'] is! List) return null;
    final args = <String>[];
    for (final item in raw['args']! as List<Object?>) {
      if (item == null) continue;
      final resolved = _resolveArg('$item', packageRoot, label: '$label.args');
      if (resolved == null) return null;
      args.add(resolved);
    }
    out['args'] = args;
  }

  if (raw['cwd'] != null) {
    if (raw['cwd'] is! String || (raw['cwd']! as String).trim().isEmpty) {
      return null;
    }
    final resolvedCwd = _resolvePathLike(
      (raw['cwd']! as String).trim(),
      packageRoot,
      label: '$label.cwd',
      allowBareOrAbsolute: false,
      allowRootItself: true,
    );
    if (resolvedCwd == null) return null;
    out['cwd'] = resolvedCwd;
  }

  if (raw['env'] case final Map<Object?, Object?> env) {
    out['env'] = <String, String>{
      for (final MapEntry(:key, :value) in env.entries)
        if (key is String && key.trim().isNotEmpty && value != null)
          key.trim(): _expandRootInEnv('$value', packageRoot),
    };
  }
  return out;
}

String _expandRootInEnv(String value, String packageRoot) => value
    .replaceAll(_claudePluginRoot, packageRoot)
    .replaceAll(_baoPluginRoot, packageRoot);

bool _hasRootPlaceholder(String value) =>
    value.contains(_claudePluginRoot) || value.contains(_baoPluginRoot);

bool _isRelativePathLike(String value) =>
    value == '.' ||
    value == '..' ||
    value.startsWith('./') ||
    value.startsWith(r'.\') ||
    value.startsWith('../') ||
    value.startsWith(r'..\');

String? _resolveArg(
  String raw,
  String packageRoot, {
  required String label,
}) {
  if (_hasRootPlaceholder(raw)) {
    final eq = raw.indexOf('=');
    if (eq > 0 && !_hasRootPlaceholder(raw.substring(0, eq))) {
      final rhs = raw.substring(eq + 1);
      final resolved = _resolvePathLike(
        rhs,
        packageRoot,
        label: label,
        allowBareOrAbsolute: false,
        allowRootItself: true,
      );
      return resolved == null ? null : '${raw.substring(0, eq + 1)}$resolved';
    }
    return _resolvePathLike(
      raw,
      packageRoot,
      label: label,
      allowBareOrAbsolute: false,
      allowRootItself: true,
    );
  }
  if (_isRelativePathLike(raw)) {
    return _resolvePathLike(
      raw,
      packageRoot,
      label: label,
      allowBareOrAbsolute: false,
      allowRootItself: true,
    );
  }
  return raw;
}

String? _resolvePathLike(
  String raw,
  String packageRoot, {
  required String label,
  required bool allowBareOrAbsolute,
  required bool allowRootItself,
}) {
  if (_hasRootPlaceholder(raw)) {
    final expanded = p.normalize(_expandRootInEnv(raw, packageRoot));
    return _verifyContained(
      expanded,
      packageRoot,
      allowRootItself: allowRootItself,
    );
  }
  final slash = raw.replaceAll('\\', '/');
  if (_isRelativePathLike(raw) || (!allowBareOrAbsolute && !p.isAbsolute(raw))) {
    if (slash == '.' || slash == './') {
      return allowRootItself ? packageRoot : null;
    }
    try {
      final resolved = KernelPluginManifest.resolveContainedPath(
        packageRoot,
        slash,
        label: label,
      );
      return _verifyContained(
        resolved,
        packageRoot,
        allowRootItself: allowRootItself,
      );
    } on FormatException {
      return null;
    }
  }
  if (allowBareOrAbsolute && slash.contains('/') && !p.isAbsolute(raw)) {
    try {
      final resolved = KernelPluginManifest.resolveContainedPath(
        packageRoot,
        slash,
        label: label,
      );
      return _verifyContained(
        resolved,
        packageRoot,
        allowRootItself: allowRootItself,
      );
    } on FormatException {
      return null;
    }
  }
  if (!allowBareOrAbsolute) {
    final normalized = p.normalize(raw);
    return _verifyContained(
      normalized,
      packageRoot,
      allowRootItself: allowRootItself,
    );
  }
  return raw;
}

String? _verifyContained(
  String candidate,
  String packageRoot, {
  required bool allowRootItself,
}) {
  final normalizedRoot = p.normalize(packageRoot);
  final normalized = p.normalize(candidate);
  final withinLexical =
      p.isWithin(normalizedRoot, normalized) ||
      (allowRootItself && p.equals(normalizedRoot, normalized));
  if (!withinLexical) return null;

  // Check symlink containment for the existing target (or nearest existing ancestor).
  var probe = normalized;
  while (true) {
    final type = FileSystemEntity.typeSync(probe, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      try {
        final real = type == FileSystemEntityType.directory
            ? Directory(probe).resolveSymbolicLinksSync()
            : File(probe).resolveSymbolicLinksSync();
        final withinReal =
            p.isWithin(normalizedRoot, real) ||
            (allowRootItself && p.equals(normalizedRoot, real)) ||
            (p.equals(probe, normalizedRoot) && p.equals(real, normalizedRoot));
        if (!withinReal) return null;
        if (probe == normalized) return real;
        return normalized;
      } on FileSystemException {
        return null;
      }
    }
    final parent = p.dirname(probe);
    if (parent == probe || p.equals(probe, normalizedRoot)) return normalized;
    probe = parent;
  }
}
