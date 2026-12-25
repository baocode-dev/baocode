import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show VoidCallback, debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show DataDirectory, writeFileAtomically;
import 'scheduler_file.dart';

/// Creates filesystem-backed [SchedulerFileStorage] under
/// `<DataDirectory.current.stateDir>/schedulers` (or [dirPath] when provided).
///
/// Uses [MemorySchedulerFileStorage] under `FLUTTER_TEST` when [dirPath] is
/// omitted so unit/widget tests never pollute the user's real state directory.
SchedulerFileStorage createSchedulerFileStorage({String? dirPath}) {
  if (dirPath == null && Platform.environment.containsKey('FLUTTER_TEST')) {
    return MemorySchedulerFileStorage();
  }
  return FileSchedulerFileStorage(
    dirPath ?? p.join(DataDirectory.current.stateDir, 'schedulers'),
  );
}

class FileSchedulerFileStorage implements SchedulerFileStorage {
  FileSchedulerFileStorage(this.directoryPath);

  @override
  final String directoryPath;

  @override
  Future<String?> readString(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } on FileSystemException catch (error) {
      debugPrint('Failed to read scheduler file ($path): $error');
      return null;
    }
  }

  @override
  Future<void> writeStringAtomic(String path, String contents) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await writeFileAtomically(file, contents);
  }

  @override
  Future<bool> exists(String path) async {
    try {
      return await File(path).exists();
    } on FileSystemException {
      return false;
    }
  }

  @override
  VoidCallback watch(String path, VoidCallback onChanged) {
    final targetName = p.basename(path);
    final parentDir = Directory(p.dirname(path));
    StreamSubscription<FileSystemEvent>? subscription;
    Timer? debounce;
    var cancelled = false;

    void scheduleNotify() {
      if (cancelled) return;
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 40), () {
        if (!cancelled) onChanged();
      });
    }

    Future<void> startWatching() async {
      try {
        if (!await parentDir.exists()) {
          await parentDir.create(recursive: true);
        }
        if (cancelled) return;
        subscription = parentDir.watch().listen(
          (event) {
            if (cancelled) return;
            final movedTo = event is FileSystemMoveEvent
                ? event.destination
                : null;
            if (p.basename(event.path) == targetName ||
                (movedTo != null && p.basename(movedTo) == targetName)) {
              scheduleNotify();
            }
          },
          onError: (Object error) {
            debugPrint('Scheduler file watcher error ($path): $error');
          },
        );
      } on Object catch (error) {
        debugPrint('Failed to watch scheduler directory (${parentDir.path}): $error');
      }
    }

    unawaited(startWatching());

    return () {
      cancelled = true;
      debounce?.cancel();
      debounce = null;
      unawaited(subscription?.cancel());
      subscription = null;
    };
  }
}
