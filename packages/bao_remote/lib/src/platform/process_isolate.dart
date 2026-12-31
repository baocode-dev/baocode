import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show WindowsChildJob, killTree, trackManagedChildProcess;
import 'package:meta/meta.dart' show visibleForTesting;

export 'isolate_process.dart' show IsolateProcess, isolateProcessJobTerminator;

/// Ensures the shared background `processes` isolate is running; returns
/// `false` if this runtime cannot spawn isolates.
Future<bool> ensureProcessIsolateStarted() async =>
    (await _Starter.shared) != null;

/// Registers [listener] to be notified if the shared background `processes`
/// isolate exits unexpectedly. Returns an unregister callback.
void Function()? registerProcessIsolateExitListener(void Function() listener) =>
    _Starter.registerExitListener(listener);

/// Kills the shared background `processes` isolate to test crash recovery and
/// automatic respawning.
@visibleForTesting
Future<void> killProcessIsolateForTesting() => _Starter.killForTesting();

/// Runs [body], which starts processes, on an isolate of its own, for what
/// it returns or throws (both sent back, so to be sent). A process is
/// started by forking this one, which holds up the isolate that asks for
/// milliseconds each time: in the app, the one the UI is drawn on, and Git
/// is started dozens of times a minute (the checkpoints, the IDE's status,
/// each folder of a workspace). Where no isolate starts, [body] runs here.
Future<T> onProcessIsolate<T>(Future<T> Function() body) async {
  final starter = await _Starter.shared;
  if (starter == null) return body();
  return await starter.run(body) as T;
}

/// Starts a detached child process (`ProcessStartMode.detached`) on the shared
/// background process isolate and returns its PID without blocking the caller's
/// isolate (e.g. Windows `CreateProcessW`).
Future<int> startDetachedOnProcessIsolate(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
  bool runInShell = false,
}) {
  final args = List<String>.of(arguments);
  final env = environment == null ? null : Map<String, String>.of(environment);
  return onProcessIsolate(() async {
    final process = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: env,
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
      mode: ProcessStartMode.detached,
    );
    return process.pid;
  });
}

/// What a process ran to: its exit code, and what it wrote.
typedef ProcessRun = ({int exitCode, Uint8List stdout, String stderr});

/// Runs [executable] to its end on the isolate of [onProcessIsolate]. Past
/// [timeout] it is killed (exit code -1). Throws a [ProcessException] where
/// it cannot be started.
Future<ProcessRun> runProcess(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  Map<String, String> environment = const {},
  List<int>? input,
  required Duration timeout,
}) {
  final bytes = input == null
      ? null
      : TransferableTypedData.fromList([
          input is Uint8List ? input : Uint8List.fromList(input),
        ]);
  return onProcessIsolate(() async {
    final ran = await _run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      input: bytes?.materialize().asUint8List(),
      timeout: timeout,
    );
    return _Sent(
      ran.exitCode,
      TransferableTypedData.fromList([ran.stdout]),
      ran.stderr,
    );
  }).then(
    (sent) => (
      exitCode: sent.exitCode,
      stdout: sent.stdout.materialize().asUint8List(),
      stderr: sent.stderr,
    ),
  );
}

/// Runs [executable] with [arguments] to completion on the isolate of
/// [onProcessIsolate], returning a [ProcessResult] without blocking the
/// caller's isolate (on Windows, `Process.start`/`Process.run` calls
/// `CreateProcessW` synchronously on the calling isolate's thread).
///
/// When [timeout] is given and elapses before the child exits, the child is
/// killed and a [TimeoutException] is thrown.
Future<ProcessResult> runCommandOnProcessIsolate(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
  bool runInShell = false,
  Duration? timeout,
  bool allowMalformedUtf8 = true,
}) {
  final args = List<String>.of(arguments);
  final env = environment == null ? null : Map<String, String>.of(environment);
  return onProcessIsolate(
    () => _runCommand(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: env,
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
      timeout: timeout,
      allowMalformedUtf8: allowMalformedUtf8,
    ),
  );
}

/// Grace window to drain remaining buffered stdio after the child process has
/// exited; prevents detached grandchildren inheriting stdio handles from
/// hanging [runCommandOnProcessIsolate] forever.
const _postExitDrainGrace = Duration(seconds: 2);

Future<ProcessResult> _runCommand(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  required bool includeParentEnvironment,
  required bool runInShell,
  required Duration? timeout,
  required bool allowMalformedUtf8,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    runInShell: runInShell,
  );
  final childJob = WindowsChildJob.attach(process.pid);
  if (childJob == null) {
    trackManagedChildProcess(process.pid);
  }
  final decoder = Utf8Decoder(allowMalformed: allowMalformedUtf8);
  final stdoutBuf = StringBuffer();
  final stderrBuf = StringBuffer();
  final stdoutDone = Completer<void>();
  final stderrDone = Completer<void>();
  final stdoutSub = process.stdout
      .transform(decoder)
      .listen(
        stdoutBuf.write,
        onError: (Object error, StackTrace stack) {
          if (!stdoutDone.isCompleted) stdoutDone.completeError(error, stack);
        },
        onDone: () {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
        cancelOnError: true,
      );
  final stderrSub = process.stderr
      .transform(decoder)
      .listen(
        stderrBuf.write,
        onError: (Object error, StackTrace stack) {
          if (!stderrDone.isCompleted) stderrDone.completeError(error, stack);
        },
        onDone: () {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
        cancelOnError: true,
      );
  unawaited(process.stdin.close().catchError((Object _) {}));
  final int exitCode;
  try {
    if (timeout != null) {
      try {
        exitCode = await process.exitCode.timeout(timeout);
      } on TimeoutException {
        if (!(childJob?.terminateAndClose() ?? false)) {
          unawaited(
            killTree(
              process.pid,
              force: true,
              exited: process.exitCode.then<void>((_) {}),
            ),
          );
        }
        unawaited(stdoutDone.future.catchError((Object _) {}));
        unawaited(stderrDone.future.catchError((Object _) {}));
        unawaited(stdoutSub.cancel());
        unawaited(stderrSub.cancel());
        rethrow;
      }
    } else {
      exitCode = await process.exitCode;
    }
    try {
      await Future.wait<void>([stdoutDone.future, stderrDone.future])
          .timeout(_postExitDrainGrace);
    } on TimeoutException {
      unawaited(stdoutDone.future.catchError((Object _) {}));
      unawaited(stderrDone.future.catchError((Object _) {}));
      unawaited(stdoutSub.cancel());
      unawaited(stderrSub.cancel());
    }
    return ProcessResult(
      process.pid,
      exitCode,
      stdoutBuf.toString(),
      stderrBuf.toString(),
    );
  } finally {
    childJob?.close();
  }
}

/// A [ProcessRun] on its way, its output not copied.
final class _Sent {
  const _Sent(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final TransferableTypedData stdout;
  final String stderr;
}

Future<ProcessRun> _run(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
  required Uint8List? input,
  required Duration timeout,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
  );
  final childJob = WindowsChildJob.attach(process.pid);
  if (childJob == null) {
    trackManagedChildProcess(process.pid);
  }
  try {
    final stdout = BytesBuilder(copy: false);
    final stderr = StringBuffer();
    final reading = Future.wait([
      process.stdout.listen(stdout.add).asFuture<void>(),
      process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderr.write)
          .asFuture<void>(),
    ]);
    // It may be done before it read it all.
    unawaited(process.stdin.done.catchError((Object _) {}));
    if (input != null) process.stdin.add(input);
    unawaited(process.stdin.close().catchError((Object _) {}));
    final code = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        if (!(childJob?.terminateAndClose() ?? false)) {
          unawaited(
            killTree(
              process.pid,
              force: true,
              exited: process.exitCode.then<void>((_) {}),
            ),
          );
        }
        return -1;
      },
    );
    await reading;
    return (exitCode: code, stdout: stdout.takeBytes(), stderr: '$stderr');
  } finally {
    childJob?.close();
  }
}

/// The isolate the processes are started from.
final class _Starter {
  _Starter._();

  static Future<_Starter?>? _starting;
  static final Set<void Function()> _exitListeners = {};

  /// Null where no isolate starts.
  static Future<_Starter?> get shared => _starting ??= _spawn();

  static void Function() registerExitListener(void Function() listener) {
    _exitListeners.add(listener);
    return () => _exitListeners.remove(listener);
  }

  final _replies = RawReceivePort();
  final _requests = Completer<SendPort>();
  final _pending = <int, Completer<Object?>>{};
  Isolate? _isolate;
  bool _exited = false;
  int _next = 0;

  static Future<void> killForTesting() async {
    final future = _starting;
    if (future == null) return;
    final starter = await future;
    if (starter == null || starter._exited) return;
    final isolate = starter._isolate;
    if (isolate == null) return;
    final exited = Completer<void>();
    late final void Function() unregister;
    unregister = registerExitListener(() {
      unregister();
      if (!exited.isCompleted) exited.complete();
    });
    isolate.kill(priority: Isolate.immediate);
    await exited.future;
  }

  static Future<_Starter?> _spawn() async {
    final starter = _Starter._();
    starter._replies
      ..handler = starter._reply
      ..keepIsolateAlive = false;
    try {
      final isolate = await Isolate.spawn(
        _serve,
        starter._replies.sendPort,
        debugName: 'processes',
        errorsAreFatal: false,
      );
      starter._isolate = isolate;
      isolate.addOnExitListener(starter._replies.sendPort);
    } on Object {
      starter._replies.close();
      return null;
    }
    return starter;
  }

  Future<Object?> run(Future<Object?> Function() body) async {
    final id = _next++;
    // Waited for, a process keeps this isolate (a command line's) on.
    _replies.keepIsolateAlive = true;
    try {
      final requests = await _requests.future;
      final done = _pending[id] = Completer<Object?>();
      requests.send((id, body));
      return await done.future;
    } finally {
      _pending.remove(id);
      _replies.keepIsolateAlive = _pending.isNotEmpty;
    }
  }

  void _reply(Object? message) {
    switch (message) {
      case final SendPort requests:
        _requests.complete(requests);
      case (final int id, true, final Object? value):
        _pending.remove(id)?.complete(value);
      case (final int id, false, final Object error, final String stack):
        _pending.remove(id)?.completeError(error, StackTrace.fromString(stack));
      case null:
        // Gone (it should not be): the next run from another.
        _exited = true;
        _isolate = null;
        _starting = null;
        _replies.close();
        const gone = ProcessException('', [], 'Not started');
        for (final done in _pending.values) {
          done.completeError(gone);
        }
        _pending.clear();
        if (!_requests.isCompleted) _requests.completeError(gone);
        for (final listener in List.of(_exitListeners)) {
          listener();
        }
    }
  }
}

void _serve(SendPort replies) {
  final requests = RawReceivePort();
  requests.handler = (Object? message) {
    if (message case (final int id, final Future<Object?> Function() body)) {
      Future.sync(body)
          .then((value) => replies.send((id, true, value)))
          .catchError((Object error, StackTrace stack) {
            try {
              replies.send((id, false, error, '$stack'));
            } on Object {
              // Not to be sent: what it says.
              replies.send((id, false, '$error', '$stack'));
            }
          });
    }
  };
  replies.send(requests.sendPort);
}
