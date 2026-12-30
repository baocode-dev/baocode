import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show DataDirectory, writeFileAtomically;
import 'orchestrator_board.dart';

/// Creates append-only JSONL storage under
/// `<DataDirectory.current.stateDir>/orchestrator/<key>.board.jsonl`.
///
/// Uses [MemoryOrchestratorBoardStorage] under `FLUTTER_TEST` when no explicit
/// [dirPath] is supplied so tests never pollute the user's real state folder.
OrchestratorBoardStorage createOrchestratorBoardStorage({String? dirPath}) {
  if (dirPath == null && Platform.environment.containsKey('FLUTTER_TEST')) {
    return MemoryOrchestratorBoardStorage();
  }
  return FileOrchestratorBoardStorage(
    dirPath ?? p.join(DataDirectory.current.stateDir, 'orchestrator'),
  );
}

/// Disk-backed append-only JSONL storage with a process-wide async per-path
/// mutex serializing all reads and appends to the same board file.
class FileOrchestratorBoardStorage implements OrchestratorBoardStorage {
  const FileOrchestratorBoardStorage(this.dirPath);

  final String dirPath;

  static final Map<String, Future<void>> _pathLocks = {};

  static String _safeKey(String key) =>
      key.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  @override
  String pathForKey(String key) =>
      p.join(dirPath, '${_safeKey(key)}.board.jsonl');

  String _rawPathFor(String filename) => p.join(dirPath, _safeKey(filename));

  Future<T> _withLock<T>(String path, Future<T> Function() action) {
    final previous = _pathLocks[path] ?? Future<void>.value();
    final completer = Completer<void>();
    final next = previous
        .catchError((_) {})
        .whenComplete(() => completer.future);
    _pathLocks[path] = next;

    return previous.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
        if (identical(_pathLocks[path], next)) {
          _pathLocks.remove(path);
        }
      }
    });
  }

  @override
  Future<bool> exists(String key) async {
    final path = pathForKey(key);
    return _withLock(path, () async {
      try {
        return await File(path).exists();
      } on FileSystemException {
        return false;
      }
    });
  }

  @override
  Future<List<String>> readLines(String key) {
    final path = pathForKey(key);
    return _withLock(path, () async {
      try {
        final file = File(path);
        if (!await file.exists()) return const <String>[];
        return await file.readAsLines();
      } on FileSystemException catch (error) {
        debugPrint('Failed to read orchestrator board ($path): $error');
        return const <String>[];
      }
    });
  }

  @override
  Future<void> appendLine(String key, String line) {
    final path = pathForKey(key);
    final sanitized = line.replaceAll('\r', '').replaceAll('\n', '');
    return _withLock(path, () async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsString(
          '$sanitized\n',
          mode: FileMode.append,
          flush: true,
        );
      } on FileSystemException catch (error) {
        debugPrint('Failed to append orchestrator board ($path): $error');
      }
    });
  }

  @override
  Future<String?> readRaw(String filename) {
    final path = _rawPathFor(filename);
    return _withLock(path, () async {
      try {
        final file = File(path);
        if (!await file.exists()) return null;
        return await file.readAsString();
      } on FileSystemException catch (error) {
        debugPrint('Failed to read orchestrator file ($path): $error');
        return null;
      }
    });
  }

  @override
  Future<void> writeRaw(String filename, String contents) {
    final path = _rawPathFor(filename);
    return _withLock(path, () async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        await writeFileAtomically(file, contents);
      } on FileSystemException catch (error) {
        debugPrint('Failed to write orchestrator file ($path): $error');
      }
    });
  }
}

/// Canonicalizes [rawPath] by folding `.` / `..` / duplicate slashes and
/// resolving symlinks through the nearest existing ancestor (falling back to
/// normalized lexical form if resolution fails).
String resolveRealPathSync(String rawPath) {
  final slashPath = rawPath.trim().replaceAll('\\', '/');
  if (slashPath.isEmpty) return '';
  final normalized = p.posix.normalize(slashPath);
  if (slashPath.contains('*') || slashPath.contains('?')) {
    return normalized;
  }
  try {
    final isPosixAbs = normalized.startsWith('/');
    final isWinAbs = RegExp(r'^[A-Za-z]:/').hasMatch(normalized);
    if (!isPosixAbs && !isWinAbs) {
      return normalized;
    }
    var current = p.normalize(normalized);
    final suffix = <String>[];
    while (true) {
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        try {
          final resolved = File(current)
              .resolveSymbolicLinksSync()
              .replaceAll('\\', '/');
          final joined = suffix.isEmpty
              ? resolved
              : '$resolved/${suffix.reversed.join('/')}';
          return p.posix.normalize(joined);
        } on FileSystemException {
          // Dangling symlink leaf: keep walking up so ancestor symlinks
          // (e.g. /tmp -> /private/tmp) are still resolved.
          final parent = p.dirname(current);
          if (parent == current) break;
          suffix.add(p.basename(current));
          current = parent;
          continue;
        }
      }
      final parent = p.dirname(current);
      if (parent == current) break;
      suffix.add(p.basename(current));
      current = parent;
    }
  } on Object {
    // Fall back to lexical normalization when FS inspection fails.
  }
  return normalized;
}
