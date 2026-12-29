import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../kernel/plugins/bun_runtime.dart';
import '../platform/data_dir.dart';
import '../workspace/workspace.dart';
import 'builtin_scheduler.dart';
import 'schedule_cli_installer.dart';
import 'schedule_control_server.dart';
import 'schedule_store_io.dart';
import 'task_scheduler_service.dart';
import 'workspace_schedule_dispatcher.dart';

Future<BuiltinScheduler?> startBuiltinScheduler({
  String? dataDir,
  BunRuntime? bun,
  DateTime Function()? clock,
  bool registerAsCurrent = true,
}) => IoBuiltinScheduler.start(
  dataDir: dataDir,
  bun: bun,
  clock: clock,
  registerAsCurrent: registerAsCurrent,
);

/// Desktop [BuiltinScheduler] backed by `<dataDir>/schedules.json`,
/// `<dataDir>/bin/baocode-schedule`, and a loopback-only
/// [ScheduleControlServer].
class IoBuiltinScheduler extends BuiltinScheduler {
  IoBuiltinScheduler._({
    required this.binDir,
    required this.service,
    required this._server,
    this._bun,
    this._lastBunExecutable,
  }) {
    _bun?.addListener(_onBunChanged);
  }

  @override
  final String binDir;

  @override
  final TaskSchedulerService service;

  final ScheduleControlServer _server;
  final BunRuntime? _bun;
  String? _lastBunExecutable;
  WorkspaceScheduleDispatcher? _workspaceDispatcher;
  bool _stopped = false;

  /// Exposed for desktop/integration tests inspecting the bound loopback
  /// control server.
  ScheduleControlServer get server => _server;

  @override
  bool get isRunning => !_stopped && !_server.isClosed;

  @override
  String get baseUrl => _server.baseUrl;

  static Future<IoBuiltinScheduler> start({
    String? dataDir,
    BunRuntime? bun,
    DateTime Function()? clock,
    bool registerAsCurrent = true,
  }) async {
    final root = dataDir ?? DataDirectory.current.path;
    final binDir = p.join(root, 'bin');
    final schedulesFile = File(p.join(root, 'schedules.json'));

    final bunRuntime = bun ?? BunRuntime.instance;
    final bunExe = bunRuntime.current?.executable;
    await ScheduleCliInstaller.materialize(binDir, bunExecutable: bunExe);

    final service = TaskSchedulerService(
      store: FileScheduleStore(schedulesFile),
      clock: clock,
    );
    await service.load();

    IoBuiltinScheduler? instance;
    final server = await ScheduleControlServer.start(
      service,
      resolveSessionId: (cwd) =>
          instance?._workspaceDispatcher?.resolveSessionIdForCwd(cwd),
    );
    instance = IoBuiltinScheduler._(
      binDir: binDir,
      service: service,
      server: server,
      bun: bunRuntime,
      lastBunExecutable: bunExe,
    );
    if (registerAsCurrent) {
      BuiltinScheduler.current = instance;
    }
    return instance;
  }

  void _onBunChanged() {
    if (_stopped) return;
    final nextExe = _bun?.current?.executable;
    if (nextExe == null || nextExe.isEmpty || nextExe == _lastBunExecutable) {
      return;
    }
    _lastBunExecutable = nextExe;
    unawaited(
      ScheduleCliInstaller.materialize(
        binDir,
        bunExecutable: nextExe,
      ).catchError((Object error) {
        debugPrint('Failed to refresh baocode-schedule wrapper: $error');
        return binDir;
      }),
    );
  }

  @override
  Map<String, String> buildEnvironmentOverlay({
    Map<String, String> baseEnvironment = const {},
    String? sessionId,
  }) {
    if (!isRunning) return const {};
    return BuiltinScheduler.buildOverlay(
      binDir: binDir,
      url: _server.baseUrl,
      token: _server.token,
      baseEnvironment: baseEnvironment,
      sessionId: sessionId,
      isWindows: Platform.isWindows,
    );
  }

  @override
  void attachWorkspace(Workspace workspace) {
    if (_stopped) return;
    _workspaceDispatcher?.dispose();
    final dispatcher = WorkspaceScheduleDispatcher(
      workspace: workspace,
      onSessionIdle: service.wakeSoon,
    );
    _workspaceDispatcher = dispatcher;
    service.dispatcher = dispatcher.dispatch;
  }

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _bun?.removeListener(_onBunChanged);
    _workspaceDispatcher?.dispose();
    _workspaceDispatcher = null;
    service.dispatcher = null;
    if (identical(BuiltinScheduler.current, this)) {
      BuiltinScheduler.current = null;
    }
    await _server.close();
    await service.flush();
    service.dispose();
  }
}
