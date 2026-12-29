import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeProcess implements Process {
  _FakeProcess() {
    final stdinController = StreamController<List<int>>(sync: true);
    stdinController.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => onStdinLine?.call(line));
    stdin = IOSink(stdinController.sink);
  }

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  bool _closed = false;

  void Function(String line)? onStdinLine;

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
  int get pid => 23456;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    drop(code: -1);
    return true;
  }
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

void _wireInitializeResponder(
  _FakeProcess process, {
  required String preamble,
}) {
  process.onStdinLine = (line) {
    if (!line.startsWith(':')) return;
    final decoded = jsonDecode(line.substring(1)) as Map<String, Object?>;
    final method = decoded['method'];
    if (method == RemoteProtocol.initialize) {
      final hello = RemoteHello(
        protocol: RemoteProtocol.version,
        version: '1-test',
        platform: const RemotePlatform('linux', 'x64'),
        pid: process.pid,
        home: '/root',
        dataDir: '/root/.baocode',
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
  group('SshHost missing-server recovery', () {
    test('auto-redial server_missing triggers full re-bootstrap and emits '
        'reconnected', () async {
      final processes = <_FakeProcess>[];
      var bootstrapCalls = 0;
      var resumeCalls = 0;

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        maxBackoff: const Duration(milliseconds: 20),
        useDynamicForward: false,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname colab\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          if (arguments.last == 'sh -s') {
            bootstrapCalls++;
            final proc = _FakeProcess();
            processes.add(proc);
            _wireInitializeResponder(
              proc,
              preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
            );
            return proc;
          }
          resumeCalls++;
          return _oneShot(
            ResumableChannel.goneExitCode,
            stdout: '${ResumableChannel.goneLine}\n',
            stderr: 'baocode-server: session gone (cause=server_missing)\n',
          );
        },
      );

      final host = SshHost(
        'colab',
        connect: launcher.connect,
        maxBackoff: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        await host.close();
        host.dispose();
      });

      final firstClient = await host.ready;
      expect(bootstrapCalls, 1);
      expect(host.state, SshHostState.connected);

      final reconnected = host.reconnected.first;
      processes.first.drop(code: 255);
      final nextClient = await reconnected.timeout(const Duration(seconds: 5));

      expect(identical(nextClient, firstClient), isFalse);
      expect(resumeCalls, 1);
      expect(bootstrapCalls, 2);
      expect(host.state, SshHostState.connected);
    });

    test('manual reconnect() on a stalled connection recovers cleanly when '
        'retryNow hits server_missing', () async {
      final processes = <_FakeProcess>[];
      var bootstrapCalls = 0;
      var resumeCalls = 0;
      var failResumeAsUnreachable = true;
      final interactiveModes = <bool>[];

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _DummyBinaries(),
        maxBackoff: const Duration(milliseconds: 20),
        maxAutoRedials: 1,
        useDynamicForward: false,
        start: (executable, arguments, {environment}) async {
          if (arguments.first == '-G') {
            return _oneShot(
              0,
              stdout:
                  'hostname colab\nport 22\nstricthostkeychecking accept-new\n',
            );
          }
          if (arguments.last == 'sh -s') {
            bootstrapCalls++;
            final proc = _FakeProcess();
            processes.add(proc);
            _wireInitializeResponder(
              proc,
              preamble: 'BAOCODE-PROBE Linux x86_64\nBAOCODE-READY\nH0\n',
            );
            return proc;
          }
          resumeCalls++;
          if (failResumeAsUnreachable) {
            return _oneShot(255, stderr: 'Connection refused\n');
          }
          return _oneShot(
            ResumableChannel.goneExitCode,
            stdout: '${ResumableChannel.goneLine}\n',
            stderr: 'baocode-server: session gone (cause=server_missing)\n',
          );
        },
      );

      final host = SshHost(
        'colab',
        connect: launcher.connect,
        connectWithMode: (target, {onProgress, required interactive}) {
          interactiveModes.add(interactive);
          return launcher.connect(
            target,
            onProgress: onProgress,
            interactive: interactive,
          );
        },
        maxBackoff: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        await host.close();
        host.dispose();
      });

      final firstClient = await host.ready;
      expect(bootstrapCalls, 1);

      // First drop stalls after maxAutoRedials=1 unreachable failures.
      final failedState = Completer<void>();
      void onHostChange() {
        if (host.state == SshHostState.failed && !failedState.isCompleted) {
          failedState.complete();
        }
      }

      host.addListener(onHostChange);
      processes.first.drop(code: 255);
      await failedState.future.timeout(const Duration(seconds: 5));
      host.removeListener(onHostChange);
      expect(host.state, SshHostState.failed);
      expect(resumeCalls, 1);

      // Now the replacement VM is reachable, without baocode-server installed.
      // Manual reconnect() must fall back to a fresh interactive bootstrap
      // instead of throwing RpcClosed.
      failResumeAsUnreachable = false;
      final nextClient = await host.reconnect().timeout(
        const Duration(seconds: 5),
      );

      expect(identical(nextClient, firstClient), isFalse);
      expect(resumeCalls, 2);
      expect(bootstrapCalls, 2);
      expect(interactiveModes, [true, true]);
      expect(host.state, SshHostState.connected);
    });
  });
}
