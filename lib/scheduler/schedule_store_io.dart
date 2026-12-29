import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../platform/data_dir.dart' show writeFileAtomically;
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Atomic JSON-file persistence for [TaskSchedulerService] at
/// `<dataDir>/schedules.json`.
class FileScheduleStore implements ScheduleStore {
  FileScheduleStore(this.file);

  static const schemaVersion = 1;

  final File file;

  @override
  Future<List<ScheduledTask>> load() async {
    try {
      if (!await file.exists()) return const [];
      final text = await file.readAsString();
      if (text.trim().isEmpty) return const [];
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const [];
      final rawTasks = decoded['tasks'];
      if (rawTasks is! List) return const [];
      final tasks = <ScheduledTask>[];
      for (final item in rawTasks) {
        final parsed = ScheduledTask.fromJson(item);
        if (parsed != null) tasks.add(parsed);
      }
      return tasks;
    } on Object catch (error) {
      debugPrint('Failed to load scheduled tasks from ${file.path}: $error');
      return const [];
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
