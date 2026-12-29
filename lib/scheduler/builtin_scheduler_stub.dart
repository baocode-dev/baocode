import '../kernel/plugins/bun_runtime.dart';
import 'builtin_scheduler.dart';

Future<BuiltinScheduler?> startBuiltinScheduler({
  String? dataDir,
  BunRuntime? bun,
  DateTime Function()? clock,
  bool registerAsCurrent = true,
}) async => null;
