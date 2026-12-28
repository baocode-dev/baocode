import 'dart:io';

import 'package:baocode/tool_plugins/project_map.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'only tracked source declarations go into the bounded project map',
    () async {
      final dir = Directory.systemTemp.createTempSync('addon-map-');
      addTearDown(() => dir.deleteSync(recursive: true));
      void write(String name, String text) {
        File('${dir.path}/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }

      Future<void> git(List<String> args) async {
        final result = await Process.run(
          'git',
          args,
          workingDirectory: dir.path,
        );
        expect(result.exitCode, 0);
      }

      expect(await projectMap(dir.path), isNull);
      await git(['init', '-q']);
      write('lib/math.ts', 'export function square(x) { return x * x; }');
      write('lib/demo.dart', 'abstract class Example {}');
      write('test/demo.dart', 'class SkipTests {}');
      write('lib/sample.test.ts', 'export function SkipTests() {}');
      await git(['add', '.']);
      write('lib/ignored.py', 'def IgnoreMe(): pass');
      final map = await projectMap(dir.path);
      expect(map, contains('square'));
      expect(map, contains('Example'));
      expect(map, isNot(contains('return')));
      expect(map, isNot(contains('SkipTests')));
      expect(map, isNot(contains('IgnoreMe')));
    },
  );
}
