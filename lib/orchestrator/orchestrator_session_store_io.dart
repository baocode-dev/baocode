import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show DataDirectory, writeFileAtomically;
import 'orchestrator_session_store.dart';

/// Creates atomic per-session JSON storage under
/// `<DataDirectory.stateDir>/orchestrator_sessions/<safeSessionId>.json`.
/// Uses in-memory storage under `FLUTTER_TEST` so unit/widget tests never
/// pollute the user's real state directory.
OrchestratorSessionStorage createOrchestratorSessionStorage({String? dirPath}) {
  if (dirPath == null && Platform.environment.containsKey('FLUTTER_TEST')) {
    return MemoryOrchestratorSessionStorage();
  }
  return FileOrchestratorSessionStorage(
    dirPath ?? p.join(DataDirectory.current.stateDir, 'orchestrator_sessions'),
  );
}

class FileOrchestratorSessionStorage implements OrchestratorSessionStorage {
  const FileOrchestratorSessionStorage(this.dirPath);

  final String dirPath;

  String _filePathFor(String sessionId) {
    final safe = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return p.join(dirPath, '$safe.json');
  }

  @override
  Future<String?> read(String sessionId) async {
    final path = _filePathFor(sessionId);
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } on FileSystemException catch (error) {
      debugPrint('Failed to read orchestrator session ($path): $error');
      return null;
    }
  }

  @override
  Future<void> write(String sessionId, String contents) async {
    final path = _filePathFor(sessionId);
    try {
      final file = File(path);
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, contents);
    } on FileSystemException catch (error) {
      debugPrint('Failed to write orchestrator session ($path): $error');
    }
  }
}
