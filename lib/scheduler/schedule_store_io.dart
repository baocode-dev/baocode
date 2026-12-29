import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../platform/data_dir.dart' show writeFileAtomically;
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Atomic JSON-file persistence for [TaskSchedulerService] at
/// `<dataDir>/schedules.json`.
class FileScheduleStore implements ScheduleStore {
  FileScheduleStore(this.file, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const schemaVersion = 1;

  final File file;
  final DateTime Function() _clock;

  @override
  Future<List<ScheduledTask>> load() async {
    try {
      if (!await file.exists()) return const [];
      final text = await file.readAsString();
      if (text.trim().isEmpty) return const [];
      final decoded = jsonDecode(text);
      if (decoded is! Map || decoded['tasks'] is! List) {
        await _backupCorrupt();
        return const [];
      }
      final rawTasks = decoded['tasks']! as List;
      final tasks = <ScheduledTask>[];
      for (final item in rawTasks) {
        final parsed = ScheduledTask.fromJson(item);
        if (parsed != null) tasks.add(parsed);
      }
      return tasks;
    } on FormatException catch (error) {
      debugPrint('Corrupt scheduled tasks file ${file.path}: $error');
      await _backupCorrupt();
      return const [];
    } on Object catch (error) {
      debugPrint('Failed to load scheduled tasks from ${file.path}: $error');
      return const [];
    }
  }

  /// Best-effort backup of a corrupt `schedules.json` to
  /// `schedules.json.corrupt-<timestamp>` so the next `save()` does not
  /// silently destroy historical schedule data.
  Future<void> _backupCorrupt() async {
    try {
      if (!await file.exists()) return;
      final stamp = _clock().toUtc().millisecondsSinceEpoch;
      final backup = File('${file.path}.corrupt-$stamp');
      await file.copy(backup.path);
    } on Object catch (error) {
      debugPrint('Could not back up corrupt ${file.path}: $error');
    }
  }

  @override
  Future<void> save(List<ScheduledTask> tasks) async {
    await file.parent.create(recursive: true);
    final payload = const JsonEncoder.withIndent('  ').convert({
      'version': schemaVersion,
      'tasks': [for (final task in tasks) task.toJson()],
    });
    await writeFileAtomically(file, '$payload\n');
  }
}
