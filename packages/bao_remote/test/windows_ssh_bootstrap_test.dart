@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:test/test.dart';

class _SshResult implements Process {
  _SshResult(int code, {String output = '', String error = ''})
    : exitCode = Future.value(code),
      stdout = Stream.value(utf8.encode(output)),
      stderr = Stream.value(utf8.encode(error)) {
    final input = StreamController<List<int>>(sync: true);
    input.stream.listen(received.addAll);
    stdin = IOSink(input.sink);
  }

  final received = <int>[];

  @override
  late final IOSink stdin;
  @override
  final Stream<List<int>> stdout;
  @override
  final Stream<List<int>> stderr;
  @override
  final Future<int> exitCode;
  @override
  int get pid => 1;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => false;
}

class _MissingBuild implements RemoteServerBinaries {
  final requested = <String>[];

  @override
  String get version => '1-test';

  @override
  Future<List<int>?> read(String platform) async {
    requested.add(platform);
    return null;
  }
}

void main() {
  final target = SshTarget.parse('windows.example');
  const missingSh = "'sh' is not recognized as an internal or external command";
  final processes = <_SshResult>[];
  _SshResult start(int code, {String output = '', String error = ''}) {
    final process = _SshResult(code, output: output, error: error);
    processes.add(process);
    return process;
  }

  tearDown(() async {
    for (final process in processes) {
      await process.stdin.close();
    }
    processes.clear();
  });

  test('cmd without sh falls back to probing the Windows host', () async {
    final commands = <String>[];
    final binaries = _MissingBuild();
    late _SshResult bootstrap;
    final launcher = SshLauncher(
      ssh: 'fake-ssh',
      binaries: binaries,
      start: (_, args, {environment}) async {
        if (args.first == '-G') return start(0);
        final command = args.last;
        commands.add(command);
        if (command.startsWith('powershell ')) {
          return start(0, output: 'BAOCODE-PROBE Windows AMD64\n');
        }
        // cmd returns 1 for bare sh and 255 for the inline bootstrap.
        return bootstrap = start(
          command == 'sh -s' ? 1 : 255,
          error: missingSh,
        );
      },
    );

    // Stop before uploading. Requesting a build proves PowerShell ran.
    await expectLater(
      launcher.connect(target),
      throwsA(
        isA<SshConnectException>().having(
          (error) => error.message,
          'message',
          contains('no server for Windows x64'),
        ),
      ),
    );
    expect(commands, [
      'sh -s',
      SshLauncher.powershellCommand(launcher.windowsProbeScript),
    ]);
    expect(utf8.decode(bootstrap.received), contains('BAOCODE-PROBE'));
    expect(binaries.requested, ['windows-x64']);
  });

  for (final (error, failure) in [
    ('Permission denied (publickey).', SshFailure.authentication),
    ('Host key verification failed.', SshFailure.hostKey),
    ('Connection refused', SshFailure.unreachable),
  ]) {
    test('does not probe with PowerShell on $failure', () async {
      final commands = <String>[];
      final binaries = _MissingBuild();
      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: binaries,
        start: (_, args, {environment}) async {
          if (args.first == '-G') return start(0);
          commands.add(args.last);
          return start(255, error: error);
        },
      );

      await expectLater(
        launcher.connect(target),
        throwsA(
          isA<SshConnectException>().having(
            (error) => error.failure,
            'failure',
            failure,
          ),
        ),
      );
      expect(commands, ['sh -s']);
      expect(binaries.requested, isEmpty);
    });
  }
}
