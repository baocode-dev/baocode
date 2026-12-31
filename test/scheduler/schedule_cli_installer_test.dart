import 'dart:io';

import 'package:baocode/scheduler/schedule_cli_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(() async => temp = await Directory.systemTemp.createTemp('bc_shim_'));
  tearDown(() => temp.delete(recursive: true));

  /// Materializes the wrappers as on Windows and returns the POSIX one.
  Future<File> posixWrapper(String? bunExecutable) async {
    await ScheduleCliInstaller.materialize(
      temp.path,
      bunExecutable: bunExecutable,
      windows: true,
    );
    return File(p.join(temp.path, ScheduleCliInstaller.posixWrapperName));
  }

  test('names a Windows Bun path with forward slashes', () async {
    final wrapper = await posixWrapper(r"C:\Users\O'Brien\应用 data\bun.exe");

    expect(
      await wrapper.readAsString(),
      contains(r"BUNDLED_BUN='C:/Users/O'\''Brien/应用 data/bun.exe'"),
    );
  });

  test('keeps backslashes in a POSIX Bun path', () {
    expect(
      ScheduleCliInstaller.buildPosixWrapper(bunExecutable: r'/opt/a\b/bun'),
      contains(r"BUNDLED_BUN='/opt/a\b/bun'"),
    );
  });

  // Git for Windows' bash accepts `\` in `exec`; its dash does not, and nor
  // does BaoCode Bash's `exec`.
  final git = _gitForWindows();
  for (final shell in ['sh.exe', 'dash.exe']) {
    group(
      'run by Git for Windows $shell',
      skip: git == null ? 'needs Git for Windows' : false,
      () {
        /// A stand-in runtime at a path with a space, a quote and non-ASCII.
        Future<String> fakeBun() async {
          final dir = await Directory(p.join(temp.path, "o'brien 应用 dir"))
              .create();
          final bun = File(p.join(dir.path, 'bun'));
          await bun.writeAsString('#!/bin/sh\necho "fake-bun \$2"\n');
          expect(bun.path, contains(r'\'));
          return bun.path;
        }

        Future<ProcessResult> list(File wrapper, {String override = ''}) {
          final tools = p.join(git!, 'usr', 'bin');
          return Process.run(
            p.join(tools, shell),
            [wrapper.path.replaceAll(r'\', '/'), 'list'],
            environment: {
              'PATH': '$tools;${Platform.environment['PATH']}',
              'BAOCODE_BUN_PATH': override,
            },
          );
        }

        test('starts the bundled Bun', () async {
          final result = await list(await posixWrapper(await fakeBun()));

          expect(result.stderr, isEmpty);
          expect(result.stdout, 'fake-bun list\n');
        });

        test('starts the Bun named by BAOCODE_BUN_PATH', () async {
          final result = await list(
            await posixWrapper(null),
            override: await fakeBun(),
          );

          expect(result.stderr, isEmpty);
          expect(result.stdout, 'fake-bun list\n');
        });
      },
    );
  }
}

String? _gitForWindows() {
  if (!Platform.isWindows) return null;
  final found = Process.runSync('where', ['git']);
  for (final line in '${found.stdout}'.split('\n')) {
    final root = p.dirname(p.dirname(line.trim()));
    if (File(p.join(root, 'usr', 'bin', 'dash.exe')).existsSync()) return root;
  }
  return null;
}
