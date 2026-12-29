import '../kernel/plugins/bun_runtime.dart';
import '../workspace/workspace.dart';
import 'builtin_scheduler_stub.dart'
    if (dart.library.io) 'builtin_scheduler_io.dart'
    as platform;
import 'task_scheduler_service.dart';

/// Environment variables injected into all local kernel and plugin processes
/// for BaoCode's built-in CLI scheduler (`baocode-schedule`).
abstract final class ScheduleEnvironmentVariables {
  static const url = 'BAOCODE_SCHEDULE_URL';
  static const token = 'BAOCODE_SCHEDULE_TOKEN';
  static const sessionId = 'BAOCODE_SESSION_ID';
}

/// Application-wide runtime facade for BaoCode's built-in CLI scheduler.
///
/// Desktop starts this in `main()` via [start] and attaches [Workspace] once
/// restored. Web builds and unit tests that do not start the scheduler see
/// [current] == `null` and [isAvailable] == `false`.
abstract class BuiltinScheduler {
  static BuiltinScheduler? current;

  /// Whether a live local scheduler control server is running and ready to
  /// accept `baocode-schedule` CLI invocations.
  static bool get isAvailable => current?.isRunning ?? false;

  /// Starts the desktop scheduler runtime (persistence, CLI materialization,
  /// and loopback control server) and registers it as [current] unless
  /// [registerAsCurrent] is false. Returns `null` on unsupported platforms
  /// (web).
  static Future<BuiltinScheduler?> start({
    String? dataDir,
    BunRuntime? bun,
    DateTime Function()? clock,
    bool registerAsCurrent = true,
  }) => platform.startBuiltinScheduler(
    dataDir: dataDir,
    bun: bun,
    clock: clock,
    registerAsCurrent: registerAsCurrent,
  );

  /// Stops [current] if running and clears it.
  static Future<void> stopCurrent() async {
    final active = current;
    if (active == null) return;
    current = null;
    await active.stop();
  }

  /// Returns environment variables to merge into a local kernel or plugin
  /// child process, prepending `<dataDir>/bin` to `PATH` and supplying
  /// `BAOCODE_SCHEDULE_URL`, `BAOCODE_SCHEDULE_TOKEN`, optional
  /// `BAOCODE_SESSION_ID`, and loopback `NO_PROXY`/`no_proxy`.
  ///
  /// Returns an empty map when the scheduler is not running.
  static Map<String, String> environmentOverlay({
    Map<String, String> baseEnvironment = const {},
    String? sessionId,
  }) {
    final active = current;
    if (active == null || !active.isRunning) return const {};
    return active.buildEnvironmentOverlay(
      baseEnvironment: baseEnvironment,
      sessionId: sessionId,
    );
  }

  /// Pure helper building the child-process environment overlay.
  static Map<String, String> buildOverlay({
    required String binDir,
    required String url,
    required String token,
    Map<String, String> baseEnvironment = const {},
    String? sessionId,
    required bool isWindows,
  }) {
    final pathKey = isWindows
        ? baseEnvironment.keys.firstWhere(
            (key) => key.toUpperCase() == 'PATH',
            orElse: () => 'PATH',
          )
        : 'PATH';
    final separator = isWindows ? ';' : ':';
    final existingPath = baseEnvironment[pathKey] ?? '';
    final updatedPath = _prependPath(
      existingPath,
      binDir,
      separator: separator,
      caseInsensitive: isWindows,
    );

    final noProxy = _mergeLoopbackNoProxy(
      baseEnvironment['NO_PROXY'] ?? baseEnvironment['no_proxy'],
    );

    final trimmedSessionId = sessionId?.trim();
    return {
      pathKey: updatedPath,
      ScheduleEnvironmentVariables.url: url,
      ScheduleEnvironmentVariables.token: token,
      if (trimmedSessionId != null && trimmedSessionId.isNotEmpty)
        ScheduleEnvironmentVariables.sessionId: trimmedSessionId,
      'NO_PROXY': noProxy,
      'no_proxy': noProxy,
    };
  }

  static String _prependPath(
    String existing,
    String dir, {
    required String separator,
    required bool caseInsensitive,
  }) {
    final trimmedDir = dir.trim();
    if (trimmedDir.isEmpty) return existing;
    if (existing.isEmpty) return trimmedDir;
    final normTarget = _normalizePathEntry(
      trimmedDir,
      caseInsensitive: caseInsensitive,
    );
    final entries = existing.split(separator);
    final kept = <String>[trimmedDir];
    for (final entry in entries) {
      if (entry.isEmpty) continue;
      if (_normalizePathEntry(entry, caseInsensitive: caseInsensitive) ==
          normTarget) {
        continue;
      }
      kept.add(entry);
    }
    return kept.join(separator);
  }

  static String _normalizePathEntry(
    String value, {
    required bool caseInsensitive,
  }) {
    var trimmed = value.trim();
    while (trimmed.length > 1 &&
        (trimmed.endsWith('/') || trimmed.endsWith(r'\'))) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return caseInsensitive ? trimmed.toLowerCase() : trimmed;
  }

  static String _mergeLoopbackNoProxy(String? existing) {
    final entries = <String>{
      if (existing != null && existing.trim().isNotEmpty)
        for (final part in existing.split(','))
          if (part.trim().isNotEmpty) part.trim(),
      '127.0.0.1',
      'localhost',
    };
    return entries.join(',');
  }

  bool get isRunning;
  String get binDir;
  String get baseUrl;
  TaskSchedulerService get service;

  Map<String, String> buildEnvironmentOverlay({
    Map<String, String> baseEnvironment = const {},
    String? sessionId,
  });

  void attachWorkspace(Workspace workspace);

  Future<void> stop();
}
