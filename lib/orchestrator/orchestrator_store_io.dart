import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show DataDirectory, writeFileAtomically;
import 'orchestrator_store.dart';

/// Creates atomic JSON file storage under `<DataDirectory.stateDir>/orchestrator_modes.json`
/// (or at [filePath] when explicitly provided, e.g. in tests).
OrchestratorModeStorage createOrchestratorModeStorage({String? filePath}) =>
    FileOrchestratorModeStorage(
      filePath ?? p.join(DataDirectory.current.stateDir, 'orchestrator_modes.json'),
    );

/// Atomic file-backed persistence for saved [OrchestratorMode] definitions.
class FileOrchestratorModeStorage implements OrchestratorModeStorage {
  const FileOrchestratorModeStorage(this.path);

  final String path;

  @override
  Future<String?> read() async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } on FileSystemException catch (error) {
      debugPrint('Failed to read orchestrator modes ($path): $error');
      return null;
    }
  }

  @override
  Future<void> write(String contents) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await writeFileAtomically(file, contents);
  }
}
