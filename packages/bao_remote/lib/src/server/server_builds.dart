import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

const defaultServerBuildsKeep = 3;

const _installRootName = '.baocode-server';
const _reservedNames = ['data', 'run'];
const _serverBinaryNames = ['baocode-server', 'baocode-server.exe'];

bool _sameName(String a, String b) =>
    Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;

bool _isReservedName(String name) =>
    _reservedNames.any((reserved) => _sameName(name, reserved));

bool _isServerBinaryName(String name) =>
    _serverBinaryNames.any((binary) => _sameName(name, binary));

Future<String?> _tryResolvePath(FileSystemEntity entity) async {
  try {
    return await entity.resolveSymbolicLinks();
  } on FileSystemException {
    return null;
  }
}

/// Prunes sibling builds only when [executable] is a server binary inside a
/// `.baocode-server` install root.
Future<void> pruneServerBuildsForExecutable(
  String executable, {
  int keep = defaultServerBuildsKeep,
}) async {
  if (executable.isEmpty) return;
  final normalized = p.normalize(p.absolute(executable));
  if (!_isServerBinaryName(p.basename(normalized))) return;
  final currentDir = Directory(p.dirname(normalized));
  if (_isReservedName(p.basename(currentDir.path))) return;
  final root = currentDir.parent;
  if (!_sameName(p.basename(root.path), _installRootName)) return;
  await pruneServerBuilds(root: root, currentDir: currentDir, keep: keep);
}

/// Keeps the running build and fills the remaining slots with the newest
/// binaries.
Future<void> pruneServerBuilds({
  required Directory root,
  required Directory currentDir,
  int keep = defaultServerBuildsKeep,
  FutureOr<void> Function(Directory dir)? delete,
}) async {
  delete ??= (dir) => dir.delete(recursive: true);
  try {
    final resolvedCurrentPath = await _tryResolvePath(currentDir);
    final resolvedRootPath = await _tryResolvePath(root);
    final builds = <({Directory dir, String name, DateTime modified})>[];
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (p.equals(entry.path, currentDir.path)) continue;
      if (resolvedRootPath != null &&
          resolvedCurrentPath != null &&
          p.equals(p.join(resolvedRootPath, name), resolvedCurrentPath)) {
        continue;
      }
      if (_isReservedName(name)) continue;
      for (final binary in _serverBinaryNames) {
        final path = p.join(entry.path, binary);
        try {
          if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final stat = await File(path).stat();
          if (stat.type != FileSystemEntityType.file) continue;
          builds.add((dir: entry, name: name, modified: stat.modified));
          break;
        } on FileSystemException {
          // Unreadable or removed concurrently; keep checking other entries.
        }
      }
    }
    builds.sort((a, b) {
      final byTime = b.modified.compareTo(a.modified);
      return byTime != 0 ? byTime : b.name.compareTo(a.name);
    });
    for (final build in builds.skip(keep > 1 ? keep - 1 : 0)) {
      try {
        await delete(build.dir);
      } on FileSystemException {
        // Still running or already removed by another server.
      }
    }
  } on FileSystemException {
    // Cleanup can wait until the next start.
  }
}
