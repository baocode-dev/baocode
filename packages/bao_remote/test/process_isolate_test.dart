import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/local.dart'
    show
        IsolateProcess,
        isolateProcessJobTerminator,
        killProcessIsolateForTesting,
        runCommandOnProcessIsolate,
        startDetachedOnProcessIsolate,
        stopProcessTree;
import 'package:test/test.dart';

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('runCommandOnProcessIsolate', () {
    test(
      'returns stdout, stderr, and exitCode from the process isolate',
      () async {
        final result = Platform.isWindows
            ? await runCommandOnProcessIsolate('cmd', ['/c', 'echo hello'])
            : await runCommandOnProcessIsolate('/bin/sh', [
                '-c',
                'echo hello; echo err >&2',
              ]);
        expect(result.exitCode, 0);
        expect('${result.stdout}'.trim(), 'hello');
        if (!Platform.isWindows) {
          expect('${result.stderr}'.trim(), 'err');
        }
      },
    );

    test('kills the child and throws TimeoutException on timeout', () async {
      await expectLater(
        Platform.isWindows
            ? runCommandOnProcessIsolate('cmd', [
                '/c',
                'ping -n 10 127.0.0.1 >nul',
              ], timeout: const Duration(milliseconds: 100))
            : runCommandOnProcessIsolate('/bin/sh', [
                '-c',
                'sleep 5',
              ], timeout: const Duration(milliseconds: 100)),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('propagates ProcessException when executable is missing', () async {
      await expectLater(
        runCommandOnProcessIsolate('__baocode_no_such_binary_xyz__', const []),
        throwsA(isA<ProcessException>()),
      );
    });

    test(
      'returns after post-exit drain grace when a grandchild keeps stdio open',
      () async {
        int? grandchildPid;
        addTearDown(() {
          if (grandchildPid case final pid?) {
            Process.killPid(pid, ProcessSignal.sigkill);
          }
        });
        final watch = Stopwatch()..start();
        final result = await runCommandOnProcessIsolate('/bin/sh', [
          '-c',
          'sleep 15 & echo \$!; echo parent-done',
        ], timeout: const Duration(seconds: 10));
        watch.stop();

        final lines = '${result.stdout}'.trim().split('\n');
        grandchildPid = int.tryParse(lines.first.trim());
        expect(result.exitCode, 0);
        expect(lines, contains('parent-done'));
        expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
      },
      skip: Platform.isWindows ? 'POSIX background grandchild fixture' : null,
    );
  });

  group('IsolateProcess', () {
    test(
      'streams bidirectional stdin/stdout/stderr, honors graceful stdin EOF, '
      'and finalizes ports cleanly on exit',
      () async {
        final process = Platform.isWindows
            ? await IsolateProcess.start('cmd', ['/c', 'findstr "^"'])
            : await IsolateProcess.start('/bin/sh', [
                '-c',
                'echo boot-err >&2; while IFS= read -r line; do echo "echo:\$line"; done; exit 7',
              ]);
        expect(process, isA<IsolateProcess>());
        expect(process.pid, greaterThan(0));

        final stdoutFuture = process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .toList();
        final stderrFuture = process.stderr.transform(utf8.decoder).join();

        process.stdin.writeln('alpha');
        unawaited(process.stdin.flush().catchError((Object _) {}));
        process.stdin.writeln('beta');
        await process.stdin.flush();
        await process.stdin.close();

        // Writing after close throws StateError, matching dart:io IOSink.
        expect(() => process.stdin.writeln('gamma'), throwsStateError);

        final code = await process.exitCode;
        final outLines = await stdoutFuture;
        final errText = await stderrFuture;

        if (!Platform.isWindows) {
          expect(code, 7);
          expect(outLines, ['echo:alpha', 'echo:beta']);
          expect(errText.trim(), 'boot-err');
        } else {
          expect(outLines, ['alpha', 'beta']);
        }

        final iso = process as IsolateProcess;
        await _waitUntil(() => iso.isFinalizedForTesting);
        expect(iso.isFinalizedForTesting, isTrue);
      },
    );

    test('transfers >2 MiB payload across backpressure window without data loss '
        'and supports pause/resume', () async {
      // Generate ~2.4 MiB of deterministic lines (> 1 MiB high-water mark).
      const lines = 24000;
      final process = await IsolateProcess.start('/bin/sh', [
        '-c',
        'awk "BEGIN { for (i = 0; i < $lines; i++) printf \\"line-%06d-%080d\\\\n\\", i, i }"',
      ]);
      final iso = process as IsolateProcess;
      final received = BytesBuilder(copy: false);
      final done = Completer<void>();
      var pausedOnce = false;

      late final StreamSubscription<List<int>> sub;
      sub = process.stdout.listen(
        (chunk) {
          received.add(chunk);
          if (!pausedOnce && received.length > 512 * 1024) {
            pausedOnce = true;
            sub.pause();
            Timer(const Duration(milliseconds: 30), sub.resume);
          }
        },
        onDone: done.complete,
        onError: done.completeError,
      );
      unawaited(process.stderr.drain<void>());

      await done.future;
      expect(await process.exitCode, 0);
      expect(pausedOnce, isTrue);

      final bytes = received.takeBytes();
      expect(bytes.length, greaterThan(2 * 1024 * 1024));
      final text = utf8.decode(bytes);
      final parsed = const LineSplitter().convert(text);
      expect(parsed.length, lines);
      expect(parsed.first, startsWith('line-000000-'));
      expect(parsed.last, startsWith('line-023999-'));

      await _waitUntil(() => iso.isFinalizedForTesting);
    }, skip: Platform.isWindows ? 'POSIX awk fixture' : null);

    test(
      'cleans up subscriptions and ports when killed or cancelled mid-run',
      () async {
        final process = Platform.isWindows
            ? await IsolateProcess.start('cmd', [
                '/c',
                'ping -n 30 127.0.0.1 >nul',
              ])
            : await IsolateProcess.start('/bin/sh', ['-c', 'sleep 30']);
        final iso = process as IsolateProcess;

        final sub = process.stdout.listen((_) {});
        await sub.cancel();

        expect(process.kill(ProcessSignal.sigkill), isTrue);
        await process.exitCode.timeout(const Duration(seconds: 5));
        expect(process.kill(), isFalse);
        await _waitUntil(() => iso.isFinalizedForTesting);
      },
    );

    test(
      'propagates ProcessException and leaks no port on missing binary',
      () async {
        await expectLater(
          IsolateProcess.start('__baocode_missing_isolate_proc__', const []),
          throwsA(isA<ProcessException>()),
        );
      },
    );

    test('binds WindowsChildJob lifecycle: auto-closes on natural exit and '
        'terminates idempotently via stopProcessTree', () async {
      // 1. Natural exit closes the child job exactly once without terminate.
      final natural = await IsolateProcess.startWithSimulatedChildJobForTesting(
        Platform.isWindows ? 'cmd' : '/bin/sh',
        Platform.isWindows ? ['/c', 'echo ok'] : ['-c', 'echo ok'],
      );
      expect(natural.hasChildJob, isTrue);
      expect(await natural.exitCode, 0);
      await _waitUntil(() => natural.isFinalizedForTesting);
      expect(natural.childJobCloseCountForTesting, 1);
      expect(natural.childJobTerminateCountForTesting, 0);

      // 2. Explicit termination via terminateChildJob / stopProcessTree
      // terminates and closes once, and subsequent calls are idempotent.
      final killed = await IsolateProcess.startWithSimulatedChildJobForTesting(
        Platform.isWindows ? 'cmd' : '/bin/sh',
        Platform.isWindows
            ? ['/c', 'ping -n 20 127.0.0.1 >nul']
            : ['-c', 'sleep 20'],
      );
      expect(killed.hasChildJob, isTrue);
      final terminator = isolateProcessJobTerminator(killed);
      expect(terminator, isNotNull);
      expect(await terminator!(), isTrue);
      expect(await terminator(), isFalse);

      await stopProcessTree(
        killed.pid,
        exited: killed.exitCode.then<void>((_) {}),
        force: true,
        terminateJob: terminator,
      );
      await _waitUntil(() => killed.isFinalizedForTesting);
      expect(killed.childJobTerminateCountForTesting, 1);
      expect(killed.childJobCloseCountForTesting, 1);
    });

    test(
      'startDetachedOnProcessIsolate starts detached child off-thread',
      () async {
        final pid = Platform.isWindows
            ? await startDetachedOnProcessIsolate('cmd', ['/c', 'exit', '0'])
            : await startDetachedOnProcessIsolate('/bin/sh', ['-c', 'exit 0']);
        expect(pid, greaterThan(0));
      },
    );

    test(
      'supports ProcessStartMode.detachedWithStdio without touching exitCode',
      () async {
        final process = Platform.isWindows
            ? await IsolateProcess.start(
                'cmd',
                ['/c', 'echo detached-ok'],
                mode: ProcessStartMode.detachedWithStdio,
                attachChildJob: false,
              )
            : await IsolateProcess.start(
                '/bin/sh',
                ['-c', 'echo detached-ok'],
                mode: ProcessStartMode.detachedWithStdio,
                attachChildJob: false,
              );
        final iso = process as IsolateProcess;
        expect(iso.hasChildJob, isFalse);
        expect(iso.trackedManagedProcessForTesting, isFalse);
        unawaited(process.stdin.close().catchError((Object _) {}));
        unawaited(process.stderr.drain<void>());
        final out = await process.stdout.transform(utf8.decoder).join();
        expect(out.trim(), 'detached-ok');
        await expectLater(process.exitCode, throwsUnsupportedError);
        await _waitUntil(() => iso.isFinalizedForTesting);
      },
    );

    test('detachedWithStdio and attachChildJob:false never bind a child job or '
        'tracked managed process', () async {
      // Even with default attachChildJob: true, detachedWithStdio must never
      // bind KILL_ON_JOB_CLOSE or trackManagedChildProcess.
      final detached = Platform.isWindows
          ? await IsolateProcess.start('cmd', [
              '/c',
              'echo detached-default',
            ], mode: ProcessStartMode.detachedWithStdio)
          : await IsolateProcess.start('/bin/sh', [
              '-c',
              'echo detached-default',
            ], mode: ProcessStartMode.detachedWithStdio);
      final detachedIso = detached as IsolateProcess;
      expect(detachedIso.hasChildJob, isFalse);
      expect(detachedIso.trackedManagedProcessForTesting, isFalse);
      unawaited(detached.stdin.close().catchError((Object _) {}));
      unawaited(detached.stderr.drain<void>());
      await detached.stdout.drain<void>();
      await _waitUntil(() => detachedIso.isFinalizedForTesting);

      // Normal mode with attachChildJob: false also opts out of both.
      final untracked = Platform.isWindows
          ? await IsolateProcess.start('cmd', [
              '/c',
              'echo untracked',
            ], attachChildJob: false)
          : await IsolateProcess.start('/bin/sh', [
              '-c',
              'echo untracked',
            ], attachChildJob: false);
      final untrackedIso = untracked as IsolateProcess;
      expect(untrackedIso.hasChildJob, isFalse);
      expect(untrackedIso.trackedManagedProcessForTesting, isFalse);
      unawaited(untracked.stdout.drain<void>());
      unawaited(untracked.stderr.drain<void>());
      expect(await untracked.exitCode, 0);
      await _waitUntil(() => untrackedIso.isFinalizedForTesting);
    });

    test('early-exit EPIPE on stdin.close() causes zero uncaught async errors '
        'when callers only catch stdin.close()', () async {
      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          final payload = Uint8List(256 * 1024)..fillRange(0, 256 * 1024, 65);
          for (var round = 0; round < 2; round++) {
            final process = Platform.isWindows
                ? await IsolateProcess.start('cmd', ['/c', 'exit', '0'])
                : await IsolateProcess.start('/bin/sh', ['-c', 'exit 0']);
            final iso = process as IsolateProcess;
            if (round == 0) {
              expect(await process.exitCode, 0);
            }
            process.stdin.add(payload);
            // Intentionally do NOT attach an error handler to stdin.done:
            // matches existing callers that only catch stdin.close().
            unawaited(process.stdin.close().catchError((Object _) {}));
            unawaited(process.stdout.drain<void>());
            unawaited(process.stderr.drain<void>());
            expect(await process.exitCode, 0);
            await _waitUntil(() => iso.isFinalizedForTesting);
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        },
        (error, stack) {
          uncaught.add(error);
        },
      );
      expect(uncaught, isEmpty);
    });

    test('normal exit drains high-water output on an unlistened stream without '
        're-pausing and finalizes ports cleanly', () async {
      // Write > 1 MiB (exceeds _highWaterBytes) with a small tail that fits
      // in the OS pipe buffer so the child exits while _bpPaused is active
      // and no UI listener is attached.
      final process = await IsolateProcess.start('/bin/sh', [
        '-c',
        'awk "BEGIN { s = sprintf(\\"%01024d\\", 0); '
            'for (i = 0; i < 1028; i++) printf \\"%s\\", s }"',
      ]);
      final iso = process as IsolateProcess;
      expect(await process.exitCode, 0);
      await _waitUntil(() => iso.isFinalizedForTesting);
      expect(iso.isFinalizedForTesting, isTrue);
    }, skip: Platform.isWindows ? 'POSIX awk fixture' : null);

    test('recovers cleanly when the background processes isolate dies unexpectedly '
        'and respawns for subsequent processes', () async {
      final process = Platform.isWindows
          ? await IsolateProcess.start('cmd', [
              '/c',
              'ping -n 20 127.0.0.1 >nul',
            ])
          : await IsolateProcess.start('/bin/sh', ['-c', 'sleep 20']);
      final iso = process as IsolateProcess;
      addTearDown(() async {
        await stopProcessTree(process.pid, force: true);
      });

      final stdoutDone = Completer<void>();
      final stderrDone = Completer<void>();
      final outSub = process.stdout.listen(
        (_) {},
        onDone: () {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
      );
      final errSub = process.stderr.listen(
        (_) {},
        onDone: () {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
      );
      addTearDown(() async {
        await outSub.cancel();
        await errSub.cancel();
      });

      await killProcessIsolateForTesting();

      expect(await process.exitCode.timeout(const Duration(seconds: 5)), -1);
      await stdoutDone.future.timeout(const Duration(seconds: 5));
      await stderrDone.future.timeout(const Duration(seconds: 5));
      await process.stdin.done.timeout(const Duration(seconds: 5));
      await process.stdin.flush().timeout(const Duration(seconds: 5));
      await process.stdin.close().timeout(const Duration(seconds: 5));
      expect(
        await iso.terminateChildJob().timeout(const Duration(seconds: 5)),
        isFalse,
      );
      expect(iso.isFinalizedForTesting, isTrue);

      // Next process start automatically respawns a fresh processes isolate.
      final respawned = Platform.isWindows
          ? await IsolateProcess.start('cmd', ['/c', 'echo respawned'])
          : await IsolateProcess.start('/bin/sh', ['-c', 'echo respawned']);
      final respawnedIso = respawned as IsolateProcess;
      final out = await respawned.stdout.transform(utf8.decoder).join();
      unawaited(respawned.stderr.drain<void>());
      expect(await respawned.exitCode, 0);
      expect(out.trim(), 'respawned');
      await _waitUntil(() => respawnedIso.isFinalizedForTesting);
    });
  });
}
