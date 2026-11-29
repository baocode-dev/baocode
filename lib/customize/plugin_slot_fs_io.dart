import 'dart:io';

import 'package:path/path.dart' as p;

/// Whether [PluginSlotBar] should auto-load from the host's default
/// [CustomizationStore]. Disabled under `flutter test` so unrelated composer
/// widget tests do not probe `~/.claude` or spawn login-shell env lookups.
bool get defaultPluginSlotsEnabled =>
    !Platform.environment.containsKey('FLUTTER_TEST');

/// Verifies that [target] (already lexically confined within [configDir])
/// stays within [configDir] and outside protected entries after resolving
/// symbolic links, rejecting dangling links along the relative path.
Future<String?> verifyLocalPluginConfigPath(
  String target, {
  required String configDir,
  required bool Function(String segment) isProtected,
  required p.Context paths,
}) async {
  final root = paths.normalize(paths.absolute(configDir));
  final normTarget = paths.normalize(paths.absolute(target));
  if (!paths.isWithin(root, normTarget)) return null;

  final realRoot = await _resolveRealPath(root, paths);
  if (realRoot == null) return null;

  final relSegs = paths.split(paths.relative(normTarget, from: root));
  var cur = root;
  for (final seg in relSegs) {
    cur = paths.join(cur, seg);
    final type = await FileSystemEntity.type(cur, followLinks: false);
    if (type == FileSystemEntityType.notFound) break;
    if (type == FileSystemEntityType.link) {
      final resolved = await _resolveExisting(cur, paths);
      if (resolved == null ||
          !_isAllowedRealPath(resolved, realRoot, isProtected, paths)) {
        return null;
      }
    }
  }

  final realTarget = await _resolveRealPath(normTarget, paths);
  if (realTarget == null ||
      !_isAllowedRealPath(realTarget, realRoot, isProtected, paths)) {
    return null;
  }
  return realTarget;
}

Future<String?> _resolveExisting(String path, p.Context paths) async {
  try {
    return paths.normalize(await File(path).resolveSymbolicLinks());
  } on FileSystemException {
    return null;
  }
}

/// Resolves [path] to its canonical path by resolving its deepest existing
/// ancestor and re-appending any non-existent tail segments.
/// Returns null if the deepest existing component is a broken symlink or
/// cannot be resolved.
Future<String?> _resolveRealPath(String path, p.Context paths) async {
  var cur = paths.normalize(paths.absolute(path));
  final missing = <String>[];
  while (true) {
    final type = await FileSystemEntity.type(cur, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      final resolved = await _resolveExisting(cur, paths);
      if (resolved == null) return null;
      if (missing.isEmpty) return resolved;
      return paths.normalize(paths.joinAll([resolved, ...missing.reversed]));
    }
    final parent = paths.dirname(cur);
    if (parent == cur) return null;
    missing.add(paths.basename(cur));
    cur = parent;
  }
}

bool _isAllowedRealPath(
  String candidate,
  String realRoot,
  bool Function(String segment) isProtected,
  p.Context paths,
) {
  if (!paths.isWithin(realRoot, candidate)) return false;
  final segs = paths.split(paths.relative(candidate, from: realRoot));
  return segs.isNotEmpty && !isProtected(segs.first);
}
