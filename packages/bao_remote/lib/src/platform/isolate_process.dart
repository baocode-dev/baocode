import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show WindowsChildJob, trackManagedChildProcess;
import 'package:meta/meta.dart' show visibleForTesting;

import 'process_isolate.dart';

// Backpressure credit thresholds per output stream (stdout / stderr).
const _highWaterBytes = 1024 * 1024;
const _lowWaterBytes = 256 * 1024;
const _highWaterChunks = 64;
const _lowWaterChunks = 16;

// Background -> UI event tags.
const _evStdoutData = 1;
const _evStderrData = 2;
const _evStdoutError = 3;
const _evStderrError = 4;
const _evStdoutDone = 5;
const _evStderrDone = 6;
const _evExit = 7;
const _evFlushReply = 8;
const _evCloseReply = 9;
const _evJobTerminateReply = 10;
const _evFinalized = 11;
const _evTestJobTerminated = 12;
const _evTestJobClosed = 13;

// UI -> Background command tags.
const _cmdWrite = 1;
const _cmdFlush = 2;
const _cmdCloseStdin = 3;
const _cmdKill = 4;
const _cmdTerminateJob = 5;
const _cmdPauseStdout = 7;
const _cmdResumeStdout = 8;
const _cmdCancelStdout = 9;
const _cmdAckStdout = 10;
const _cmdPauseStderr = 11;
const _cmdResumeStderr = 12;
const _cmdCancelStderr = 13;
const _cmdAckStderr = 14;

/// A child [Process] whose OS spawn (`CreateProcessW` on Windows,
/// `fork`/`posix_spawn` on POSIX), pipe pumps, and [WindowsChildJob] ownership
/// live on the shared background `processes` isolate of [onProcessIsolate].
///
/// Starting a process through [IsolateProcess.start] never blocks the caller's
/// isolate (the Flutter UI thread), transfers `stdin`/`stdout`/`stderr` bytes
/// with [TransferableTypedData] (zero redundant byte copies), enforces bounded
/// credit-based backpressure on output streams, and closes all ports,
/// subscriptions, and Win32 Job handles deterministically on exit.
class IsolateProcess implements Process {
  IsolateProcess._(
    this._commands,
    this._events,
    this._unregisterOnIsolateExit,
    this._isDetached,
    this._trackedManagedProcess, {
    required this.pid,
    required this.hasChildJob,
  }) {
    _stdout = _StreamReceiver(
      () => _send((_cmdPauseStdout,)),
      () => _send((_cmdResumeStdout,)),
      () => _send((_cmdCancelStdout,)),
      (bytes, chunks) => _send((_cmdAckStdout, bytes, chunks)),
    );
    _stderr = _StreamReceiver(
      () => _send((_cmdPauseStderr,)),
      () => _send((_cmdResumeStderr,)),
      () => _send((_cmdCancelStderr,)),
      (bytes, chunks) => _send((_cmdAckStderr, bytes, chunks)),
    );
    _stdin = _IsolateStdinSink(this);
    _events
      ..handler = _onEvent
      ..keepIsolateAlive = true;
  }

  /// Starts [executable] with [arguments] on the shared background process
  /// isolate and returns a streaming [Process] handle.
  ///
  /// When [attachChildJob] is `true` (default for [ProcessStartMode.normal]),
  /// the background isolate attaches a dedicated `KILL_ON_JOB_CLOSE`
  /// [WindowsChildJob] immediately after `Process.start` returns (falling back
  /// to [trackManagedChildProcess] if job attachment is unavailable).
  ///
  /// If the shared background isolate cannot be spawned, falls back cleanly to
  /// calling [Process.start] directly so callers never lose functionality.
  static Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
    bool attachChildJob = true,
  }) async {
    if (mode == ProcessStartMode.detached ||
        mode == ProcessStartMode.inheritStdio) {
      return Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
        runInShell: runInShell,
        mode: mode,
      );
    }
    return _startOnIsolate(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
      mode: mode,
      attachChildJob: attachChildJob && mode == ProcessStartMode.normal,
      simulateChildJob: false,
    );
  }

  /// Starts an [IsolateProcess] with a synthetic [WindowsChildJob.forTest]
  /// attached inside the background isolate so cross-isolate job lifecycle and
  /// cleanup can be verified on every OS.
  @visibleForTesting
  static Future<IsolateProcess> startWithSimulatedChildJobForTesting(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
  }) async {
    final process = await _startOnIsolate(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
      mode: ProcessStartMode.normal,
      attachChildJob: true,
      simulateChildJob: true,
    );
    return process as IsolateProcess;
  }

  static Future<Process> _startOnIsolate(
    String executable,
    List<String> arguments, {
    required String? workingDirectory,
    required Map<String, String>? environment,
    required bool includeParentEnvironment,
    required bool runInShell,
    required ProcessStartMode mode,
    required bool attachChildJob,
    required bool simulateChildJob,
  }) async {
    if (!await ensureProcessIsolateStarted()) {
      // Fall back to direct Process.start without creating an unowned
      // WindowsChildJob handle or tracking detached/untracked processes; normal
      // callers own fallback job/tracking on `process is! IsolateProcess`.
      return Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
        runInShell: runInShell,
        mode: mode,
      );
    }

    final events = RawReceivePort();
    // Hold early events until the IsolateProcess instance installs its handler.
    final earlyEvents = <Object?>[];
    events
      ..keepIsolateAlive = true
      ..handler = earlyEvents.add;

    final argsCopy = List<String>.of(arguments);
    final envCopy = environment == null
        ? null
        : Map<String, String>.of(environment);
    final modeCode = _encodeStartMode(mode);
    final eventSendPort = events.sendPort;

    final ({
      int pid,
      bool hasChildJob,
      bool trackedManagedProcess,
      SendPort commands,
    })
    started;
    try {
      started = await onProcessIsolate(
        () => _spawnManagedProcess(
          eventSendPort,
          executable,
          argsCopy,
          workingDirectory: workingDirectory,
          environment: envCopy,
          includeParentEnvironment: includeParentEnvironment,
          runInShell: runInShell,
          modeCode: modeCode,
          attachChildJob: attachChildJob,
          simulateChildJob: simulateChildJob,
        ),
      );
    } on Object {
      events.close();
      rethrow;
    }

    late final IsolateProcess process;
    final unregister = registerProcessIsolateExitListener(
      () => process._onIsolateDied(),
    );
    process = IsolateProcess._(
      started.commands,
      events,
      unregister,
      mode == ProcessStartMode.detachedWithStdio,
      started.trackedManagedProcess,
      pid: started.pid,
      hasChildJob: started.hasChildJob,
    );
    for (final event in earlyEvents) {
      process._onEvent(event);
    }
    earlyEvents.clear();
    return process;
  }

  @override
  final int pid;

  /// Whether the background isolate attached a dedicated [WindowsChildJob] for
  /// this process.
  final bool hasChildJob;

  /// Whether the background isolate enrolled this process in the fallback
  /// global `trackManagedChildProcess` job (for tests).
  @visibleForTesting
  bool get trackedManagedProcessForTesting => _trackedManagedProcess;

  final bool _trackedManagedProcess;

  /// Test counters incremented when the simulated background [WindowsChildJob]
  /// terminates or closes.
  @visibleForTesting
  int get childJobTerminateCountForTesting => _testJobTerminateCount;

  @visibleForTesting
  int get childJobCloseCountForTesting => _testJobCloseCount;

  /// Whether the UI-side event port has been closed after full finalization.
  @visibleForTesting
  bool get isFinalizedForTesting => _finalized;

  final SendPort _commands;
  final RawReceivePort _events;
  final bool _isDetached;
  void Function()? _unregisterOnIsolateExit;

  late final _StreamReceiver _stdout;
  late final _StreamReceiver _stderr;
  late final _IsolateStdinSink _stdin;

  final Completer<int> _exitCode = Completer<int>();
  final Map<int, Completer<void>> _pendingVoid = {};
  final Map<int, Completer<bool>> _pendingBool = {};
  int _nextReqId = 1;
  bool _exited = false;
  bool _finalized = false;
  int _testJobTerminateCount = 0;
  int _testJobCloseCount = 0;

  @override
  Future<int> get exitCode => _isDetached
      ? Future<int>.error(
          UnsupportedError('Cannot get exitCode of detached process'),
        )
      : _exitCode.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => _stdin;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exited || _finalized) return false;
    _send((_cmdKill, signal.signalNumber));
    return true;
  }

  /// Atomically terminates the background-owned [WindowsChildJob] (if any) and
  /// closes its handle. Idempotent; returns `false` when no job is attached or
  /// the process has already finalized.
  Future<bool> terminateChildJob() {
    if (!hasChildJob || _finalized) return Future<bool>.value(false);
    final reqId = _nextReqId++;
    final completer = _pendingBool[reqId] = Completer<bool>();
    _send((_cmdTerminateJob, reqId));
    return completer.future;
  }

  void _send(Object message) {
    if (_finalized) return;
    _commands.send(message);
  }

  Future<void> _requestFlush() {
    if (_finalized) return Future<void>.value();
    final reqId = _nextReqId++;
    final completer = _pendingVoid[reqId] = Completer<void>();
    _send((_cmdFlush, reqId));
    return completer.future;
  }

  Future<void> _requestCloseStdin() {
    if (_finalized) return Future<void>.value();
    final reqId = _nextReqId++;
    final completer = _pendingVoid[reqId] = Completer<void>();
    _send((_cmdCloseStdin, reqId));
    return completer.future;
  }

  void _onEvent(Object? message) {
    if (_finalized) return;
    switch (message) {
      case (_evStdoutData, final TransferableTypedData data, final int len):
        _stdout.addData(data.materialize().asUint8List(), len);
      case (_evStderrData, final TransferableTypedData data, final int len):
        _stderr.addData(data.materialize().asUint8List(), len);
      case (_evStdoutError, final String error):
        _stdout.addError(FileSystemException(error));
      case (_evStderrError, final String error):
        _stderr.addError(FileSystemException(error));
      case (_evStdoutDone,):
        _stdout.close();
      case (_evStderrDone,):
        _stderr.close();
      case (_evExit, final int code):
        _exited = true;
        if (!_exitCode.isCompleted) _exitCode.complete(code);
      case (_evFlushReply, final int reqId, final String? error):
        final done = _pendingVoid.remove(reqId);
        if (done != null && !done.isCompleted) {
          if (error != null) {
            done.completeError(FileSystemException(error));
          } else {
            done.complete();
          }
        }
      case (_evCloseReply, final int reqId, final String? error):
        final done = _pendingVoid.remove(reqId);
        if (done != null && !done.isCompleted) {
          if (error != null) {
            done.completeError(FileSystemException(error));
          } else {
            done.complete();
          }
        }
      case (_evJobTerminateReply, final int reqId, final bool ok):
        final done = _pendingBool.remove(reqId);
        if (done != null && !done.isCompleted) done.complete(ok);
      case (_evTestJobTerminated,):
        _testJobTerminateCount++;
      case (_evTestJobClosed,):
        _testJobCloseCount++;
      case (_evFinalized,):
        _finalize();
    }
  }

  void _onIsolateDied() {
    if (_finalized) return;
    _exited = true;
    if (!_exitCode.isCompleted) _exitCode.complete(-1);
    _finalize();
  }

  void _finalize() {
    if (_finalized) return;
    _finalized = true;
    _unregisterOnIsolateExit?.call();
    _unregisterOnIsolateExit = null;
    _stdout.close();
    _stderr.close();
    _stdin._onFinalized();
    for (final completer in _pendingVoid.values) {
      if (!completer.isCompleted) completer.complete();
    }
    _pendingVoid.clear();
    for (final completer in _pendingBool.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingBool.clear();
    _events.close();
  }
}

/// Returns a `terminateJob` callback for [stopProcessTree] when [process] is an
/// [IsolateProcess], or `null` for plain `dart:io` [Process] instances.
Future<bool> Function()? isolateProcessJobTerminator(Process process) =>
    process is IsolateProcess && process.hasChildJob
    ? process.terminateChildJob
    : null;

final class _StreamReceiver {
  _StreamReceiver(this._onPause, this._onResume, this._onCancel, this._onAck) {
    _controller = StreamController<List<int>>(
      onListen: _handleListen,
      onPause: _handlePause,
      onResume: _handleResume,
      onCancel: _handleCancel,
    );
  }

  final void Function() _onPause;
  final void Function() _onResume;
  final void Function() _onCancel;
  final void Function(int bytes, int chunks) _onAck;

  late final StreamController<List<int>> _controller;
  int _pendingAckBytes = 0;
  int _pendingAckChunks = 0;
  bool _ackScheduled = false;
  bool _closed = false;
  bool _cancelled = false;

  Stream<List<int>> get stream => _controller.stream;

  void addData(Uint8List bytes, int len) {
    if (_closed || _cancelled) return;
    _controller.add(bytes);
    _pendingAckBytes += len;
    _pendingAckChunks++;
    _maybeScheduleAck();
  }

  void addError(Object error) {
    if (_closed || _cancelled) return;
    _controller.addError(error);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }

  void _handleListen() {
    _maybeScheduleAck();
  }

  void _handlePause() {
    if (!_closed && !_cancelled) _onPause();
  }

  void _handleResume() {
    if (!_closed && !_cancelled) {
      _onResume();
      _maybeScheduleAck();
    }
  }

  void _handleCancel() {
    _cancelled = true;
    _pendingAckBytes = 0;
    _pendingAckChunks = 0;
    if (!_closed) _onCancel();
  }

  void _maybeScheduleAck() {
    if (_closed || _cancelled || _ackScheduled) return;
    if (_pendingAckChunks == 0) return;
    if (!_controller.hasListener || _controller.isPaused) return;
    _ackScheduled = true;
    scheduleMicrotask(() {
      _ackScheduled = false;
      if (_closed || _cancelled) return;
      if (!_controller.hasListener || _controller.isPaused) return;
      final bytes = _pendingAckBytes;
      final chunks = _pendingAckChunks;
      if (chunks == 0) return;
      _pendingAckBytes = 0;
      _pendingAckChunks = 0;
      _onAck(bytes, chunks);
    });
  }
}

final class _IsolateStdinSink implements IOSink {
  _IsolateStdinSink(this._owner);

  final IsolateProcess _owner;
  final Completer<void> _done = Completer<void>();

  @override
  Encoding encoding = utf8;

  bool _closed = false;
  bool _addingStream = false;

  @override
  Future<void> get done => _done.future;

  void _ensureWritable() {
    if (_closed) throw StateError('StreamSink is closed');
    if (_addingStream) throw StateError('StreamSink is bound to a stream');
  }

  void _writeBytes(List<int> data) {
    if (data.isEmpty || _owner._finalized) return;
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    _owner._send((_cmdWrite, TransferableTypedData.fromList([bytes])));
  }

  @override
  void add(List<int> data) {
    _ensureWritable();
    _writeBytes(data);
  }

  @override
  void write(Object? object) {
    _ensureWritable();
    final text = '$object';
    if (text.isEmpty) return;
    _writeBytes(encoding.encode(text));
  }

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {
    _ensureWritable();
    final iterator = objects.iterator;
    if (!iterator.moveNext()) return;
    if (separator.isEmpty) {
      do {
        write(iterator.current);
      } while (iterator.moveNext());
    } else {
      write(iterator.current);
      while (iterator.moveNext()) {
        write(separator);
        write(iterator.current);
      }
    }
  }

  @override
  void writeln([Object? object = '']) {
    _ensureWritable();
    final text = object == null ? 'null\n' : '$object\n';
    _writeBytes(encoding.encode(text));
  }

  @override
  void writeCharCode(int charCode) {
    write(String.fromCharCode(charCode));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _ensureWritable();
    if (!_done.isCompleted) _done.completeError(error, stackTrace);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    _ensureWritable();
    _addingStream = true;
    var bufferedBytes = 0;
    var bufferedChunks = 0;
    try {
      await for (final chunk in stream) {
        if (_closed || _owner._finalized) break;
        _writeBytes(chunk);
        bufferedBytes += chunk.length;
        bufferedChunks++;
        if (bufferedChunks >= 32 || bufferedBytes >= 256 * 1024) {
          bufferedBytes = 0;
          bufferedChunks = 0;
          await _owner._requestFlush();
        }
      }
    } finally {
      _addingStream = false;
    }
  }

  @override
  Future<void> flush() {
    if (_addingStream) {
      return Future<void>.error(StateError('StreamSink is bound to a stream'));
    }
    if (_closed) return _done.future;
    return _owner._requestFlush();
  }

  @override
  Future<void> close() {
    if (_addingStream) {
      return Future<void>.error(StateError('StreamSink is bound to a stream'));
    }
    if (!_closed) {
      _closed = true;
      unawaited(_doClose());
    }
    return _done.future;
  }

  Future<void> _doClose() async {
    try {
      await _owner._requestCloseStdin();
      if (!_done.isCompleted) _done.complete();
    } on Object catch (error, stack) {
      if (!_done.isCompleted) _done.completeError(error, stack);
    }
  }

  void _onFinalized() {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }
}

// --- Background isolate runtime ----------------------------------------------

int _encodeStartMode(ProcessStartMode mode) {
  if (mode == ProcessStartMode.detached) return 1;
  if (mode == ProcessStartMode.detachedWithStdio) return 2;
  if (mode == ProcessStartMode.inheritStdio) return 3;
  return 0;
}

ProcessStartMode _decodeStartMode(int code) => switch (code) {
  1 => ProcessStartMode.detached,
  2 => ProcessStartMode.detachedWithStdio,
  3 => ProcessStartMode.inheritStdio,
  _ => ProcessStartMode.normal,
};

ProcessSignal _signalFromNumber(int number) {
  if (number == ProcessSignal.sigkill.signalNumber) {
    return ProcessSignal.sigkill;
  }
  if (number == ProcessSignal.sigint.signalNumber) {
    return ProcessSignal.sigint;
  }
  if (number == ProcessSignal.sighup.signalNumber) {
    return ProcessSignal.sighup;
  }
  if (number == ProcessSignal.sigquit.signalNumber) {
    return ProcessSignal.sigquit;
  }
  if (number == ProcessSignal.sigusr1.signalNumber) {
    return ProcessSignal.sigusr1;
  }
  if (number == ProcessSignal.sigusr2.signalNumber) {
    return ProcessSignal.sigusr2;
  }
  return ProcessSignal.sigterm;
}

Future<
  ({int pid, bool hasChildJob, bool trackedManagedProcess, SendPort commands})
>
_spawnManagedProcess(
  SendPort events,
  String executable,
  List<String> arguments, {
  required String? workingDirectory,
  required Map<String, String>? environment,
  required bool includeParentEnvironment,
  required bool runInShell,
  required int modeCode,
  required bool attachChildJob,
  required bool simulateChildJob,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    runInShell: runInShell,
    mode: _decodeStartMode(modeCode),
  );

  final isDetached = modeCode == 2;
  final shouldBindJob = attachChildJob && !isDetached;
  WindowsChildJob? childJob;
  if (shouldBindJob) {
    if (simulateChildJob) {
      childJob = WindowsChildJob.forTest(
        rootPid: process.pid,
        terminateHandle: (_) {
          events.send((_evTestJobTerminated,));
          return true;
        },
        closeHandle: (_) {
          events.send((_evTestJobClosed,));
        },
      );
    } else {
      childJob = WindowsChildJob.attach(process.pid);
    }
  }
  var trackedManagedProcess = false;
  if (shouldBindJob && childJob == null) {
    trackManagedChildProcess(process.pid);
    trackedManagedProcess = true;
  }

  final entry = _BgProcessEntry(
    process,
    events,
    childJob,
    isDetached: isDetached,
  );
  return (
    pid: process.pid,
    hasChildJob: childJob != null,
    trackedManagedProcess: trackedManagedProcess,
    commands: entry.commands.sendPort,
  );
}

final class _BgProcessEntry {
  _BgProcessEntry(
    this._process,
    this._events,
    this._childJob, {
    required bool isDetached,
  }) {
    // Prevent broken-pipe stdin errors from crashing the shared isolate.
    _process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    commands
      ..handler = _onCommand
      ..keepIsolateAlive = true;

    _stdoutPump = _BgStreamPump(
      _process.stdout,
      _events,
      _evStdoutData,
      _evStdoutError,
      _evStdoutDone,
      _maybeFinalize,
    );
    _stderrPump = _BgStreamPump(
      _process.stderr,
      _events,
      _evStderrData,
      _evStderrError,
      _evStderrDone,
      _maybeFinalize,
    );

    if (isDetached) {
      // `ProcessStartMode.detachedWithStdio` throws if `exitCode` is accessed;
      // finalize once both stdio streams close/cancel.
      _exited = true;
    } else {
      unawaited(
        _process.exitCode.then(
          (code) {
            _exited = true;
            final job = _childJob;
            _childJob = null;
            job?.close();
            _events.send((_evExit, code));
            _stdoutPump.onProcessExited();
            _stderrPump.onProcessExited();
            _maybeFinalize();
          },
          onError: (Object _) {
            _exited = true;
            final job = _childJob;
            _childJob = null;
            job?.close();
            _events.send((_evExit, -1));
            _stdoutPump.onProcessExited();
            _stderrPump.onProcessExited();
            _maybeFinalize();
          },
        ),
      );
    }
  }

  final Process _process;
  final SendPort _events;
  final RawReceivePort commands = RawReceivePort();
  WindowsChildJob? _childJob;

  late final _BgStreamPump _stdoutPump;
  late final _BgStreamPump _stderrPump;

  bool _exited = false;
  bool _stdinClosed = false;
  bool _finalized = false;
  Future<void> _stdinOps = Future<void>.value();
  int _pendingStdinAsync = 0;

  void _writeToStdin(Uint8List bytes) {
    if (_stdinClosed) return;
    try {
      _process.stdin.add(bytes);
    } on Object {
      // Process exited or pipe broken; handled on flush/close/exit.
    }
  }

  void _onCommand(Object? message) {
    if (_finalized) return;
    switch (message) {
      case (_cmdWrite, final TransferableTypedData data):
        final bytes = data.materialize().asUint8List();
        if (_pendingStdinAsync == 0) {
          _writeToStdin(bytes);
        } else {
          _stdinOps = _stdinOps.then((_) => _writeToStdin(bytes));
        }
      case (_cmdFlush, final int reqId):
        _pendingStdinAsync++;
        _stdinOps = _stdinOps
            .then((_) async {
              if (_stdinClosed) return;
              await _process.stdin.flush();
            })
            .then<void>(
              (_) {
                _pendingStdinAsync--;
                if (!_finalized) _events.send((_evFlushReply, reqId, null));
              },
              onError: (Object error) {
                _pendingStdinAsync--;
                if (!_finalized) _events.send((_evFlushReply, reqId, '$error'));
              },
            );
      case (_cmdCloseStdin, final int reqId):
        _pendingStdinAsync++;
        _stdinOps = _stdinOps
            .then((_) async {
              if (_stdinClosed) return;
              _stdinClosed = true;
              await _process.stdin.close();
            })
            .then<void>(
              (_) {
                _pendingStdinAsync--;
                if (!_finalized) _events.send((_evCloseReply, reqId, null));
              },
              onError: (Object error) {
                _pendingStdinAsync--;
                if (!_finalized) _events.send((_evCloseReply, reqId, '$error'));
              },
            );
      case (_cmdKill, final int signalNumber):
        final signal = _signalFromNumber(signalNumber);
        if (signal == ProcessSignal.sigkill && _childJob != null) {
          final job = _childJob;
          _childJob = null;
          job?.terminateAndClose();
        }
        try {
          _process.kill(signal);
        } on Object {
          // Already exited.
        }
      case (_cmdTerminateJob, final int reqId):
        final job = _childJob;
        _childJob = null;
        final ok = job?.terminateAndClose() ?? false;
        _events.send((_evJobTerminateReply, reqId, ok));
      case (_cmdPauseStdout,):
        _stdoutPump.pauseFromUi();
      case (_cmdResumeStdout,):
        _stdoutPump.resumeFromUi();
      case (_cmdCancelStdout,):
        _stdoutPump.cancelFromUi();
      case (_cmdAckStdout, final int bytes, final int chunks):
        _stdoutPump.ack(bytes, chunks);
      case (_cmdPauseStderr,):
        _stderrPump.pauseFromUi();
      case (_cmdResumeStderr,):
        _stderrPump.resumeFromUi();
      case (_cmdCancelStderr,):
        _stderrPump.cancelFromUi();
      case (_cmdAckStderr, final int bytes, final int chunks):
        _stderrPump.ack(bytes, chunks);
    }
  }

  void _maybeFinalize() {
    if (_finalized) return;
    if (!_exited || !_stdoutPump.isDone || !_stderrPump.isDone) return;
    _finalized = true;
    final job = _childJob;
    _childJob = null;
    job?.close();
    if (!_stdinClosed) {
      _stdinClosed = true;
      unawaited(
        _stdinOps.then((_) => _process.stdin.close()).catchError((Object _) {}),
      );
    }
    commands.close();
    _events.send((_evFinalized,));
  }
}

final class _BgStreamPump {
  _BgStreamPump(
    Stream<List<int>> source,
    this._events,
    this._dataTag,
    this._errorTag,
    this._doneTag,
    this._onDone,
  ) {
    _sub = source.listen(
      _onData,
      onError: _onError,
      onDone: _handleDone,
      cancelOnError: false,
    );
  }

  final SendPort _events;
  final int _dataTag;
  final int _errorTag;
  final int _doneTag;
  final void Function() _onDone;

  StreamSubscription<List<int>>? _sub;
  int _inFlightBytes = 0;
  int _inFlightChunks = 0;
  bool _bpPaused = false;
  bool _uiPaused = false;
  bool _drainingAfterExit = false;
  bool _done = false;
  bool _cancelled = false;

  bool get isDone => _done;

  void _onData(List<int> chunk) {
    if (_cancelled || _done) return;
    final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    _events.send((
      _dataTag,
      TransferableTypedData.fromList([bytes]),
      bytes.length,
    ));
    _inFlightBytes += bytes.length;
    _inFlightChunks++;
    if (!_drainingAfterExit &&
        !_bpPaused &&
        (_inFlightBytes >= _highWaterBytes ||
            _inFlightChunks >= _highWaterChunks)) {
      _bpPaused = true;
      if (!_uiPaused) _sub?.pause();
    }
  }

  void _onError(Object error) {
    if (_cancelled || _done) return;
    _events.send((_errorTag, '$error'));
  }

  void _handleDone() {
    if (_done) return;
    _done = true;
    _sub = null;
    if (!_cancelled) _events.send((_doneTag,));
    _onDone();
  }

  void ack(int bytes, int chunks) {
    if (_done || _cancelled) return;
    _inFlightBytes = (_inFlightBytes - bytes).clamp(0, 1 << 30);
    _inFlightChunks = (_inFlightChunks - chunks).clamp(0, 1 << 30);
    if (_bpPaused &&
        _inFlightBytes <= _lowWaterBytes &&
        _inFlightChunks <= _lowWaterChunks) {
      _bpPaused = false;
      if (!_uiPaused) _sub?.resume();
    }
  }

  void pauseFromUi() {
    if (_done || _cancelled || _uiPaused) return;
    _uiPaused = true;
    if (!_bpPaused) _sub?.pause();
  }

  void resumeFromUi() {
    if (_done || _cancelled || !_uiPaused) return;
    _uiPaused = false;
    if (!_bpPaused) _sub?.resume();
  }

  void cancelFromUi() {
    if (_cancelled) return;
    _cancelled = true;
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
    if (!_done) {
      _done = true;
      _onDone();
    }
  }

  void onProcessExited() {
    // Once the child process has exited, any remaining OS pipe buffer is
    // bounded; enter drain mode so backpressure never re-pauses mid-drain and
    // ports finalize deterministically even if no UI listener ever attached.
    if (_done || _cancelled) return;
    _drainingAfterExit = true;
    if (_bpPaused) {
      _bpPaused = false;
      if (!_uiPaused) _sub?.resume();
    }
  }
}
