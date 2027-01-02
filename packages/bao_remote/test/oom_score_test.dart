import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:bao_remote/server.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('oom_score_test_');
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  File scoreFile(String content) {
    final file = File('${temp.path}/oom_score_adj');
    file.writeAsStringSync(content);
    return file;
  }

  group('resetInheritedNegativeOomScoreAdj', () {
    for (final inherited in [-1000, -200]) {
      test('resets $inherited to 0 and returns it', () {
        final file = scoreFile('$inherited\n');
        final result = resetInheritedNegativeOomScoreAdj(
          path: file.path,
          isLinux: true,
        );
        expect(result, inherited);
        expect(file.readAsStringSync(), '0');
      });
    }

    for (final value in [0, 100, 500]) {
      test('leaves non-negative $value untouched', () {
        final file = scoreFile('$value\n');
        final result = resetInheritedNegativeOomScoreAdj(
          path: file.path,
          isLinux: true,
        );
        expect(result, isNull);
        expect(file.readAsStringSync(), '$value\n');
      });
    }

    test('skips on non-Linux', () {
      final file = scoreFile('-1000\n');
      final result = resetInheritedNegativeOomScoreAdj(
        path: file.path,
        isLinux: false,
      );
      expect(result, isNull);
      expect(file.readAsStringSync(), '-1000\n');
    });

    test('ignores missing file, non-numeric content, and directories', () {
      expect(
        resetInheritedNegativeOomScoreAdj(
          path: '${temp.path}/missing',
          isLinux: true,
        ),
        isNull,
      );
      final garbage = scoreFile('not-a-number\n');
      expect(
        resetInheritedNegativeOomScoreAdj(path: garbage.path, isLinux: true),
        isNull,
      );
      expect(garbage.readAsStringSync(), 'not-a-number\n');
      expect(
        resetInheritedNegativeOomScoreAdj(path: temp.path, isLinux: true),
        isNull,
      );
    });
  });

  test('Linux child process resets itself and its descendants', () async {
    final packageConfig = await Isolate.packageConfig;
    final procFile = File('/proc/self/oom_score_adj');
    if (!Platform.isLinux || packageConfig == null || !procFile.existsSync()) {
      return;
    }
    final hostScore = int.parse(procFile.readAsStringSync().trim());
    final script = File('${temp.path}/reset_oom_adj.dart')
      ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import 'package:bao_remote/server.dart';

void main() {
  final before = File('/proc/self/oom_score_adj').readAsStringSync().trim();
  final reset = resetInheritedNegativeOomScoreAdj();
  final after = File('/proc/self/oom_score_adj').readAsStringSync().trim();
  final child = Process.runSync(
    '/bin/sh',
    ['-c', 'cat /proc/self/oom_score_adj'],
  ).stdout.toString().trim();
  stdout.writeln(jsonEncode({
    'before': before,
    'reset': reset,
    'after': after,
    'child': child,
  }));
}
''');
    final result = Process.runSync(Platform.resolvedExecutable, [
      '--packages=${packageConfig.toFilePath()}',
      script.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final data =
        jsonDecode(result.stdout.toString().trim()) as Map<String, dynamic>;
    expect(data['before'], '$hostScore');
    if (hostScore < 0) {
      expect(data['reset'], hostScore);
      expect(data['after'], '0');
      expect(data['child'], '0');
    } else {
      expect(data['reset'], isNull);
      expect(data['after'], '$hostScore');
      expect(data['child'], '$hostScore');
    }
  });
}
