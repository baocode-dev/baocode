import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        IsolateProcess,
        WatchChange,
        WindowsChildJob,
        isolateProcessJobTerminator,
        stopProcessTree,
        trackManagedChildProcess,
        watchRecursively;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../kernel/claude_code/claude_environment.dart';
import '../../platform/data_dir.dart';
import '../../platform/child_process_registry.dart';
import 'lsp_process.dart';
import 'lsp_workspace_resolver.dart';

/// A language server as a child process.
class _IoLspProcess implements LspProcess {
  _IoLspProcess(this._process) {
    LspProcesses._live.add(this);
    if (_process is! IsolateProcess) {
      _childJob = WindowsChildJob.attach(_process.pid);
      if (_childJob == null) {
        trackManagedChildProcess(_process.pid);
      }
    }
    // Writes to a server that died fail here, not as uncaught errors.
    _process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    unawaited(LspProcesses.registry.add(_process.pid));
    unawaited(
      _process.exitCode.then((_) {
        LspProcesses._live.remove(this);
        final job = _childJob;
        _childJob = null;
        job?.close();
        unawaited(LspProcesses.registry.remove(_process.pid));
      }),
    );
  }

  final Process _process;
  WindowsChildJob? _childJob;
  bool _stopRequested = false;
  bool _stdinClosed = false;
  Future<void>? _closeStdinFuture;

  @override
  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool get stopRequested => _stopRequested;

  @override
  void write(List<int> bytes) {
    if (_stdinClosed) return;
    _process.stdin.add(bytes);
  }

  @override
  Future<void> closeStdin() {
    _stdinClosed = true;
    return _closeStdinFuture ??= _doCloseStdin();
  }

  Future<void> _doCloseStdin() async {
    try {
      await _process.stdin.close();
    } on Object {
      // Gone already.
    }
  }

  @override
  void kill({bool force = false}) {
    _stopRequested = true;
    final childJob = _childJob;
    _childJob = null;
    // Signal the process tree before closing stdin so EOF-triggered self-exit
    // cannot race ahead of descendant discovery or SIGTERM delivery.
    unawaited(
      stopProcessTree(
        _process.pid,
        exited: _process.exitCode.then<void>((_) {}),
        timeout: const Duration(milliseconds: 1500),
        force: force,
        childJob: childJob,
        terminateJob: isolateProcessJobTerminator(_process),
        onSignaled: () => unawaited(closeStdin()),
      ).whenComplete(() {
        childJob?.close();
        unawaited(closeStdin());
      }),
    );
  }

  Future<void> _stop(Duration timeout) async {
    _stopRequested = true;
    final childJob = _childJob;
    _childJob = null;
    await stopProcessTree(
      _process.pid,
      exited: _process.exitCode.then<void>((_) {}),
      timeout: timeout,
      childJob: childJob,
      terminateJob: isolateProcessJobTerminator(_process),
      onSignaled: () => unawaited(closeStdin()),
    );
    childJob?.close();
    await closeStdin();
  }
}

abstract final class LspProcesses {
  /// Where the running servers are kept track of across runs.
  @visibleForTesting
  static ChildProcessRegistry registry = ChildProcessRegistry(
    file: File(DataDirectory.current.processRegistryFile('lsp')),
  );

  static final Set<_IoLspProcess> _live = {};

  static Future<LspProcess> start(LspLaunch launch) async {
    await registry.reaped;
    if (!Directory(launch.workingDirectory).existsSync()) {
      throw LspStartException(
        'The folder is gone',
        detail: launch.workingDirectory,
      );
    }
    final environment = {
      ...await ClaudeEnvironment.of(),
      ...launch.environment,
    };
    final executable = launch.executable;
    try {
      final process = await IsolateProcess.start(
        executable,
        launch.arguments,
        workingDirectory: launch.workingDirectory,
        environment: environment,
        // As for Claude Code: the login shell's environment is the whole of
        // it, except on Windows.
        includeParentEnvironment: Platform.isWindows,
        runInShell:
            Platform.isWindows &&
            RegExp(r'\.(cmd|bat)$', caseSensitive: false).hasMatch(executable),
      );
      return _IoLspProcess(process);
    } on ProcessException catch (error) {
      throw LspStartException(
        '${launch.serverId} could not start',
        detail: error.message,
      );
    }
  }

  /// Ends every server this run started, and waits (up to [timeout] each):
  /// polite first, then killed.
  static Future<void> stopAll({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    await Future.wait([
      for (final process in [..._live]) process._stop(timeout),
    ]);
    // Their entries gone from the list before the app is.
    await registry.flush();
  }

  static Future<void> reapLeftovers() => registry.reaped;

  static Stream<LspFileEvent> watch(String root) {
    if (!FileSystemEntity.isWatchSupported) return const Stream.empty();
    if (Platform.isLinux) {
      // Linux watches one directory per inotify descriptor: skip build
      // artifacts, caches and dependency trees before attaching watches.
      return watchRecursively(
        root,
        skip: (dir) =>
            shouldSkipWatchDirectory(dir, paths: p.context, existsSync: exists),
      ).map(
        (event) => LspFileEvent(event.path, switch (event.change) {
          WatchChange.created => LspFileChangeType.created,
          WatchChange.modified => LspFileChangeType.changed,
          WatchChange.deleted => LspFileChangeType.deleted,
        }),
      );
    }
    return Directory(root)
        .watch(recursive: true)
        .expand(
          (event) => switch (event) {
            FileSystemCreateEvent() => [
              LspFileEvent(event.path, LspFileChangeType.created),
            ],
            FileSystemModifyEvent() => [
              LspFileEvent(event.path, LspFileChangeType.changed),
            ],
            FileSystemDeleteEvent() => [
              LspFileEvent(event.path, LspFileChangeType.deleted),
            ],
            FileSystemMoveEvent(:final destination) => [
              LspFileEvent(event.path, LspFileChangeType.deleted),
              if (destination != null)
                LspFileEvent(destination, LspFileChangeType.created),
            ],
          },
        )
        .where((event) => !isLspWatchExcluded(event.path, paths: p.context))
        .handleError((Object _) {});
  }

  static bool exists(String path) =>
      FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

  static List<String> list(String path) {
    try {
      return [
        for (final entity in Directory(path).listSync())
          p.basename(entity.path),
      ];
    } on FileSystemException {
      return const [];
    }
  }

  static String? readFile(String path, {int maxBytes = 65536}) {
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final raf = file.openSync();
      try {
        final bytes = raf.readSync(maxBytes);
        return utf8.decode(bytes, allowMalformed: true);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return null;
    }
  }

  static int? get ownPid => pid;
}
