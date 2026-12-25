import 'dart:async';
import 'dart:io';

import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:test/test.dart';

void main() {
  group('runCommandOnProcessIsolate', () {
    test('returns stdout, stderr, and exitCode from the process isolate', () async {
      final result = Platform.isWindows
          ? await runCommandOnProcessIsolate('cmd', ['/c', 'echo hello'])
          : await runCommandOnProcessIsolate('/bin/sh', ['-c', 'echo hello; echo err >&2']);
      expect(result.exitCode, 0);
      expect('${result.stdout}'.trim(), 'hello');
      if (!Platform.isWindows) {
        expect('${result.stderr}'.trim(), 'err');
      }
    });

    test('kills the child and throws TimeoutException on timeout', () async {
      await expectLater(
        Platform.isWindows
            ? runCommandOnProcessIsolate(
                'cmd',
                ['/c', 'ping -n 10 127.0.0.1 >nul'],
                timeout: const Duration(milliseconds: 100),
              )
            : runCommandOnProcessIsolate(
                '/bin/sh',
                ['-c', 'sleep 5'],
                timeout: const Duration(milliseconds: 100),
              ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('propagates ProcessException when executable is missing', () async {
      await expectLater(
        runCommandOnProcessIsolate('__baocode_no_such_binary_xyz__', const []),
        throwsA(isA<ProcessException>()),
      );
    });
  });
}
