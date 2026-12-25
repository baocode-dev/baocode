import 'scheduler_file.dart';

/// Non-IO / web fallback for [SchedulerFileStorage].
SchedulerFileStorage createSchedulerFileStorage({String? dirPath}) =>
    MemorySchedulerFileStorage(directoryPath: dirPath ?? '/memory/schedulers');
