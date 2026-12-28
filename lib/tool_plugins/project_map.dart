import 'dart:async';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show runGit;
import 'package:path/path.dart' as p;

/// Best-effort index of reusable symbols. Use the same bounded Git runner on
/// either machine. No catalog-provided scripts, file bodies or untracked files.
Future<String?> projectMap(String cwd, {RemoteClient? remote}) async {
  const args = [
    'grep',
    '--no-color',
    '--no-line-number',
    '-z',
    '-I',
    '-o',
    '-E',
    '-e',
    '^(export |default |abstract |public |async |pub )*'
        '(class|interface|function|func|def|struct|enum|type|const|fn|trait|module) '
        '[A-Za-z][A-Za-z0-9_]*',
    '--',
    '*.ts',
    '*.tsx',
    '*.js',
    '*.jsx',
    '*.mjs',
    '*.cjs',
    '*.dart',
    '*.py',
    '*.rs',
    '*.go',
    '*.java',
    '*.kt',
    '*.swift',
    '*.cs',
    '*.rb',
    '*.php',
    ':!*.test.*',
    ':!*.spec.*',
    ':!*_test.*',
    ':!*.g.dart',
    ':!*.d.ts',
  ];
  try {
    final output =
        await (remote == null
                ? runGit(args, workingDirectory: cwd, limit: 1000)
                : remote.git(args, cwd: cwd, limit: 1000))
            .timeout(const Duration(seconds: 3));
    if (output.exitCode != 0 && !output.truncated) return null;
    final folders = <String, Set<String>>{};
    final valid = RegExp(
      r'^([a-zA-Z0-9_./-]+)\x00[ a-zA-Z]+ ([a-zA-Z][a-zA-Z0-9_]*)$',
    );
    final skip = RegExp(
      r'(^|/)(tests?|fixtures|vendor|dist|build|node_modules|generated|coverage)/',
    );
    for (final line in output.stdout.split('\n')) {
      final match = valid.firstMatch(line);
      if (match == null || skip.hasMatch(match[1]!)) continue;
      final dir = p.posix.dirname(match[1]!);
      (folders[dir] ??= {}).add(match[2]!);
    }
    final map = StringBuffer();
    for (final MapEntry(:key, :value) in folders.entries) {
      final line = "$key/  ${value.take(24).join(', ')}";
      if (map.length + line.length + 1 > 2000) continue;
      map.writeln(line);
    }
    return map.isEmpty
        ? null
        : 'Project symbols (partial, reuse where applicable)\n$map';
  } on Exception {
    return null;
  }
}
