import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/src/client/ssh_askpass.dart';
import 'package:test/test.dart';

/// Bidirectional in-memory fake [Process] that speaks [ResumableChannel] +
/// JSON-RPC `initialize` for fast, cross-platform `_SessionKeeper` tests.
class _FakeProcess implements Process {
  _FakeProcess({
    bool immediateClose = false,
    int closeExitCode = 255,
    bool failWrite = false,
  }) {
    final stdinController = StreamController<List<int>>(sync: true);
    stdinController.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onStdinLine);
    stdin = failWrite
        ? _ThrowingIOSink(stdinController.sink)
        : IOSink(stdinController.sink);
    if (immediateClose) {
      scheduleMicrotask(() => drop(code: closeExitCode));
    }
  }

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  bool _closed = false;

  void Function(String line)? onStdinLine;

  void _onStdinLine(String line) {
    onStdinLine?.call(line);
  }

  void sendStdout(String text) {
    if (!_closed) _stdout.add(utf8.encode(text));
  }

  void sendStderr(String text) {
    if (!_closed) _stderr.add(utf8.encode(text));
  }

  void drop({int code = 255}) {
    if (_closed) return;
    _closed = true;
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    if (!_exitCode.isCompleted) _exitCode.complete(code);
  }

  @override
  late final IOSink stdin;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  int get pid => 12345;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    drop(code: -1);
    return true;
  }
}

class _ThrowingIOSink implements IOSink {
  _ThrowingIOSink(StreamConsumer<List<int>> target) : _inner = IOSink(target);

  final IOSink _inner;

  @override
  void add(List<int> data) => throw const SocketException('Broken pipe');

  @override
  Encoding get encoding => _inner.encoding;

  @override
  set encoding(Encoding value) => _inner.encoding = value;

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) => _inner.addStream(stream);

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> get done => _inner.done;

  @override
  Future<void> flush() => _inner.flush();

  @override
  void write(Object? object) => _inner.write(object);

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _inner.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => _inner.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => _inner.writeln(object);
}

class _DummyBinaries implements RemoteServerBinaries {
  @override
  String get version => '1-test';

  @override
  Future<List<int>?> read(String platform) async => const [];
}

_FakeProcess _oneShot(int code, {String stdout = '', String stderr = ''}) {
  final p = _FakeProcess();
  if (stdout.isNotEmpty) p.sendStdout(stdout);
  if (stderr.isNotEmpty) p.sendStderr(stderr);
  p.drop(code: code);
  return p;
}

/// Attaches a minimal JSON-RPC `initialize` responder to [process] after
/// sending [preamble] (e.g. `BAOCODE-PROBE ...` + `H0\n`).
void _wireInitializeResponder(
  _FakeProcess process, {
  required String preamble,
  required String os,
}) {
  process.onStdinLine = (line) {
    if (!line.startsWith(':')) return;
    final decoded = jsonDecode(line.substring(1)) as Map<String, Object?>;
    final method = decoded['method'];
    if (method == RemoteProtocol.initialize) {
      final hello = RemoteHello(
        protocol: RemoteProtocol.version,
        version: '1-test',
        platform: RemotePlatform(os, 'x64'),
        pid: process.pid,
        home: os == 'win' ? r'C:\Users\test' : '/home/test',
        dataDir: os == 'win' ? r'C:\Users\test\.baocode' : '/home/test/.bc',
      );
      final response = jsonEncode({
        'jsonrpc': '2.0',
        'id': decoded['id'],
        'result': hello.toJson(),
      });
      process.sendStdout(':$response\n');
    } else if (method == RemoteProtocol.shutdown) {
      final response = jsonEncode({
        'jsonrpc': '2.0',
        'id': decoded['id'],
        'result': null,
      });
      process.sendStdout(':$response\n');
      process.drop(code: 0);
    }
  };
  process.sendStdout(preamble);
}

void main() {
  group('_SessionKeeper redial error handling and listener cleanup', () {
    test('POSIX redial catches non-SshConnectException, applies backoff, trips '
        'maxAutoRedials, and leaks zero linkChanges listeners', () async {
      late _FakeProcess initialProcess;
      var resumeAttempts = 0;
      final attemptTimes = <DateTime>[];
      final logs = <String>[];

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        maxBackoff: const Duration(milliseconds: 50),
        maxAutoRedials: 3,
        useDynamicForward: false,
        log: logs.add,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname dev\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          if (arguments.last == 'sh -s') {
            initialProcess = _FakeProcess();
            _wireInitializeResponder(
              initialProcess,
              preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
              os: 'linux',
            );
            return initialProcess;
          }
          resumeAttempts++;
          attemptTimes.add(DateTime.now());
          // Throw a non-SshConnectException (the exact failure mode that
          // previously bypassed catch and spun at 0ms).
          throw const PathNotFoundException(
            '/tmp/missing/0',
            OSError('No such file or directory', 2),
          );
        },
      );

      final connection = await launcher.connect(SshTarget.parse('dev'));
      addTearDown(connection.close);
      expect(connection.linked, isTrue);
      expect(connection.debugLinkListenerCount, 1);

      final stalled = connection.changes.firstWhere((_) => connection.stalled);
      initialProcess.drop(code: 255);
      await stalled.timeout(const Duration(seconds: 10));

      // Circuit breaker tripped after exactly maxAutoRedials attempts (no
      // infinite spin loop).
      expect(resumeAttempts, 3);
      expect(connection.stalled, isTrue);
      expect(connection.lastError, isNotNull);
      expect(connection.debugLinkListenerCount, 1);
      expect(
        logs.any((l) => l.contains('redial error') && l.contains('stalled=')),
        isTrue,
      );
      // Backoff elapsed between attempts 1->2 and 2->3 (at least ~40ms each
      // with maxBackoff=50ms, proving no 0ms spin loop).
      expect(
        attemptTimes[2].difference(attemptTimes[0]).inMilliseconds,
        greaterThanOrEqualTo(60),
      );
      // Ensure no further attempts fire after stalling.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(resumeAttempts, 3);
      expect(connection.debugLinkListenerCount, 1);
    });

    test('Windows redial catches non-SshConnectException during dial(), trips '
        'maxAutoRedials, and leaks zero linkChanges listeners', () async {
      late _FakeProcess initialForward;
      var redialAttempts = 0;
      final attemptTimes = <DateTime>[];
      final logs = <String>[];

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        maxBackoff: const Duration(milliseconds: 50),
        maxAutoRedials: 3,
        log: logs.add,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname win\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          final last = arguments.last;
          if (last == 'sh -s') {
            return _oneShot(
              1,
              stderr:
                  "'sh' is not recognized as an internal or external command",
            );
          }
          if (last.startsWith('powershell ')) {
            if (last ==
                SshLauncher.powershellCommand(
                  SshLauncher(
                    ssh: 'fake-ssh',
                    binaries: _DummyBinaries(),
                  ).windowsProbeScript,
                )) {
              return _oneShot(
                0,
                stdout: 'BAOCODE-PROBE Windows AMD64\nBAOCODE-PRESENT\n',
              );
            }
            return _oneShot(0, stdout: 'BAOCODE-SESSION 4242 deadbeef\n');
          }
          if (arguments.contains('-W')) {
            if (redialAttempts == 0 && !logs.any((l) => l.contains('drop'))) {
              initialForward = _FakeProcess();
              _wireInitializeResponder(
                initialForward,
                preamble: 'H0\n',
                os: 'win',
              );
              return initialForward;
            }
            redialAttempts++;
            attemptTimes.add(DateTime.now());
            throw const PathNotFoundException(
              r'C:\Users\deleted\Temp\baocode-askpass\0',
              OSError('The system cannot find the path specified.', 3),
            );
          }
          throw StateError('Unexpected ssh args: $arguments');
        },
      );

      final connection = await launcher.connect(SshTarget.parse('win'));
      addTearDown(connection.close);
      expect(connection.linked, isTrue);
      expect(connection.debugLinkListenerCount, 1);

      final stalled = connection.changes.firstWhere((_) => connection.stalled);
      // Exit 255 = connection lost (not daemon gone).
      initialForward.drop(code: 255);
      await stalled.timeout(const Duration(seconds: 10));

      expect(redialAttempts, 3);
      expect(connection.stalled, isTrue);
      expect(connection.lastError, isNotNull);
      expect(connection.debugLinkListenerCount, 1);
      expect(
        logs.any(
          (l) =>
              l.contains('redial error') &&
              l.contains('PathNotFoundException') &&
              !l.contains(r'C:\Users\deleted'),
        ),
        isTrue,
        reason: 'logs must record the error type without leaking local paths',
      );
      expect(
        attemptTimes[2].difference(attemptTimes[0]).inMilliseconds,
        greaterThanOrEqualTo(60),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(redialAttempts, 3);
      expect(connection.debugLinkListenerCount, 1);
    });

    test(
      'Windows redial leaks zero linkChanges listeners when gone wins races',
      () async {
        late _FakeProcess initialForward;
        var forwardCalls = 0;

        final launcher = SshLauncher(
          ssh: 'fake-ssh',
          binaries: _DummyBinaries(),
          maxBackoff: const Duration(milliseconds: 20),
          maxAutoRedials: 4,
          start: (executable, arguments, {environment}) async {
            if (arguments.first == '-G') {
              return _oneShot(
                0,
                stdout:
                    'hostname win\nport 22\nstricthostkeychecking accept-new\n',
              );
            }
            final last = arguments.last;
            if (last == 'sh -s') {
              return _oneShot(
                1,
                stderr:
                    "'sh' is not recognized as an internal or external command",
              );
            }
            if (last.startsWith('powershell ')) {
              if (last ==
                  SshLauncher.powershellCommand(
                    SshLauncher(
                      ssh: 'fake-ssh',
                      binaries: _DummyBinaries(),
                    ).windowsProbeScript,
                  )) {
                return _oneShot(
                  0,
                  stdout: 'BAOCODE-PROBE Windows AMD64\nBAOCODE-PRESENT\n',
                );
              }
              return _oneShot(0, stdout: 'BAOCODE-SESSION 4242 deadbeef\n');
            }
            if (arguments.contains('-W')) {
              forwardCalls++;
              if (forwardCalls == 1) {
                initialForward = _FakeProcess();
                _wireInitializeResponder(
                  initialForward,
                  preamble: 'H0\n',
                  os: 'win',
                );
                return initialForward;
              }
              // Immediately exit 255 without sending H0 so `gone` wins the
              // Future.any([linked, gone]) race every time.
              return _FakeProcess(immediateClose: true, closeExitCode: 255);
            }
            throw StateError('Unexpected ssh args: $arguments');
          },
        );

        final connection = await launcher.connect(SshTarget.parse('win'));
        addTearDown(connection.close);
        expect(connection.debugLinkListenerCount, 1);

        final stalled = connection.changes.firstWhere(
          (_) => connection.stalled,
        );
        initialForward.drop(code: 255);
        await stalled.timeout(const Duration(seconds: 10));

        expect(forwardCalls, 5); // 1 initial + 4 redials
        expect(connection.stalled, isTrue);
        expect(connection.debugLinkListenerCount, 1);
      },
    );

    test(
      'POSIX redial leaks zero linkChanges listeners when gone wins after H0',
      () async {
        late _FakeProcess initialProcess;
        var resumeCalls = 0;

        final launcher = SshLauncher(
          ssh: 'fake-ssh',
          binaries: _DummyBinaries(),
          maxBackoff: const Duration(milliseconds: 20),
          maxAutoRedials: 4,
          useDynamicForward: false,
          start: (executable, arguments, {environment}) async {
            if (arguments.first == '-G') {
              return _oneShot(
                0,
                stdout:
                    'hostname dev\nport 22\nstricthostkeychecking accept-new\n',
              );
            }
            if (arguments.last == 'sh -s') {
              initialProcess = _FakeProcess();
              _wireInitializeResponder(
                initialProcess,
                preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
                os: 'linux',
              );
              return initialProcess;
            }
            resumeCalls++;
            // Emit H0 so _redialPosix enters the stdio attach + _LinkWaiter
            // branch, while stdin write fails immediately so `gone` wins the
            // race before the link ever becomes live.
            final proc = _FakeProcess(failWrite: true);
            proc.sendStdout('H0\n');
            proc.sendStderr('Connection reset by peer\n');
            proc.drop(code: 255);
            return proc;
          },
        );

        final connection = await launcher.connect(SshTarget.parse('dev'));
        addTearDown(connection.close);
        expect(connection.debugLinkListenerCount, 1);

        final stalled = connection.changes.firstWhere(
          (_) => connection.stalled,
        );
        initialProcess.drop(code: 255);
        await stalled.timeout(const Duration(seconds: 10));

        expect(resumeCalls, 4);
        expect(connection.stalled, isTrue);
        expect(connection.debugLinkListenerCount, 1);
      },
    );

    test('SshAskpass root wipe between initial connect and redial self-heals cleanly', () async {
      final sandbox = Directory.systemTemp.createTempSync(
        'baocode-askpass-redial-',
      );
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final askpass = SshAskpass(
        windows: false,
        createRoot: () => sandbox.createTemp('askpass-'),
      );

      late _FakeProcess initialProcess;
      String? firstAskpassScript;
      String? secondAskpassScript;

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        askpass: askpass,
        prompter: (_) async => 'unused',
        maxBackoff: const Duration(milliseconds: 20),
        useDynamicForward: false,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname dev\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          if (arguments.last == 'sh -s') {
            firstAskpassScript = environment?['SSH_ASKPASS'];
            initialProcess = _FakeProcess();
            _wireInitializeResponder(
              initialProcess,
              preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
              os: 'linux',
            );
            return initialProcess;
          }
          secondAskpassScript = environment?['SSH_ASKPASS'];
          final resumed = _FakeProcess();
          _wireInitializeResponder(resumed, preamble: 'H0\n', os: 'linux');
          return resumed;
        },
      );

      final connection = await launcher.connect(SshTarget.parse('dev'));
      addTearDown(connection.close);
      expect(firstAskpassScript, isNotNull);

      // Wipe the entire askpass root folder before dropping the link.
      File(firstAskpassScript!).parent.deleteSync(recursive: true);

      final relinked = connection.changes.firstWhere((_) => connection.linked);
      initialProcess.drop(code: 255);
      await relinked.timeout(const Duration(seconds: 10));

      expect(connection.linked, isTrue);
      expect(secondAskpassScript, isNotNull);
      expect(secondAskpassScript, isNot(firstAskpassScript));
      expect(File(secondAskpassScript!).existsSync(), isTrue);
      expect(connection.debugLinkListenerCount, 1);
    });

    test('resumeCommand is shell-safe and signals server_missing when binary '
        'is absent or returns 126/127', () {
      final launcher = SshLauncher(ssh: 'fake-ssh', binaries: _DummyBinaries());
      final cmd = launcher.resumeCommand('old123', 'new456', tcp: true);
      expect(cmd, startsWith("sh -c '"));
      expect(cmd, endsWith("'"));
      final inner = cmd.substring("sh -c '".length, cmd.length - 1);
      // Shell-safety contract: must pass cleanly through sh/bash/zsh/fish/csh/tcsh.
      expect(inner, isNot(contains("'")));
      expect(inner, isNot(contains(r'\')));
      expect(inner, isNot(contains('!')));
      expect(inner, isNot(contains('\n')));
      expect(inner, contains('if [ -x ${launcher.serverPath} ]; then'));
      expect(inner, contains('BAOCODE-REBORN new456'));
      expect(inner, contains(ResumableChannel.goneLine));
      expect(inner, contains('cause=server_missing'));
      expect(inner, contains('126'));
      expect(inner, contains('127'));
      expect(
        SshLauncher.goneCause(
          'baocode-server: session gone (cause=server_missing)\n',
        ),
        'server_missing',
      );
    });

    test('POSIX redial ends session immediately with cause=server_missing '
        'when remote binary is gone instead of looping', () async {
      late _FakeProcess initialProcess;
      var resumeCalls = 0;
      final logs = <String>[];

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        maxBackoff: const Duration(milliseconds: 20),
        maxAutoRedials: 5,
        useDynamicForward: false,
        log: logs.add,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname dev\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          if (arguments.last == 'sh -s') {
            initialProcess = _FakeProcess();
            _wireInitializeResponder(
              initialProcess,
              preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
              os: 'linux',
            );
            return initialProcess;
          }
          resumeCalls++;
          // Simulates resumeCommand's missing-server branch (BAOCODE-GONE +
          // stderr cause=server_missing + exit 3 + EOF without BAOCODE-REBORN).
          return _oneShot(
            ResumableChannel.goneExitCode,
            stdout: '${ResumableChannel.goneLine}\n',
            stderr: 'baocode-server: session gone (cause=server_missing)\n',
          );
        },
      );

      final connection = await launcher.connect(SshTarget.parse('dev'));
      addTearDown(connection.close);

      final elapsed = Stopwatch()..start();
      initialProcess.drop(code: 255);
      // Must finish promptly (well under the 15s BAOCODE-REBORN wait).
      await connection.done.timeout(const Duration(seconds: 5));
      elapsed.stop();

      expect(resumeCalls, 1);
      expect(connection.stalled, isFalse);
      expect(connection.replacement, isNull);
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 5)));
      expect(
        logs.any(
          (l) =>
              l.contains('session ended') &&
              l.contains('reason=gone') &&
              l.contains('cause=server_missing'),
        ),
        isTrue,
        reason: 'logs were:\n${logs.join('\n')}',
      );
    });
  });
}
