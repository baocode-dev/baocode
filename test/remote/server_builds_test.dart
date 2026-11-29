import 'dart:io';

import 'package:bao_remote/server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Directory root;

  Directory build(String name, int day, {String binary = 'baocode-server'}) {
    final dir = Directory(p.join(root.path, name))..createSync();
    File(p.join(dir.path, binary))
      ..createSync()
      ..setLastModifiedSync(DateTime.utc(2025, 1, day));
    return dir;
  }

  Iterable<String> remaining() =>
      root.listSync(followLinks: false).map((entry) => p.basename(entry.path));

  setUp(() {
    temp = Directory.systemTemp.createTempSync('baocode-server-builds-');
    root = Directory(p.join(temp.path, '.baocode-server'))..createSync();
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('keeps the running build and the two newest other binaries', () async {
    final current = build('current', 5);
    build('a', 4);
    build('c', 2);
    build('b', 3);
    build('d', 1);

    await pruneServerBuildsForExecutable(
      p.join(current.path, 'baocode-server'),
    );

    expect(remaining(), unorderedEquals(['current', 'a', 'b']));
  });

  test('an older running build still counts toward the limit', () async {
    final current = build('current', 1);
    build('newest', 4);
    build('previous', 3);
    build('outdated', 2);

    await pruneServerBuilds(root: root, currentDir: current);

    expect(remaining(), unorderedEquals(['current', 'newest', 'previous']));
  });

  test('keeps all builds at the limit', () async {
    final current = build('current', 3);
    build('one', 1);
    build('two', 2);

    await pruneServerBuilds(root: root, currentDir: current);

    expect(remaining(), unorderedEquals(['current', 'one', 'two']));
  });

  test(
    'leaves reserved directories, incomplete installs, uploads and files alone',
    () async {
      final current = build('current', 3);
      build('data', 1);
      build('run', 1);
      build('old', 1);
      Directory(p.join(root.path, 'partial', 'baocode-server'))
          .createSync(recursive: true);
      final uploading = Directory(p.join(root.path, 'uploading'))..createSync();
      File(p.join(uploading.path, '.upload-deadbeef')).createSync();
      File(p.join(root.path, 'notes')).createSync();

      await pruneServerBuilds(root: root, currentDir: current, keep: 1);

      expect(
        remaining(),
        unorderedEquals([
          'current',
          'data',
          'run',
          'partial',
          'uploading',
          'notes',
        ]),
      );
    },
  );

  test(
    'does not follow links to build directories or binaries',
    () async {
      final current = build('current', 2);
      final alias = Link(p.join(root.path, 'alias'))..createSync(current.path);
      final dir = Directory(p.join(root.path, 'linked-binary'))..createSync();
      final binary = Link(p.join(dir.path, 'baocode-server'))
        ..createSync(p.join(current.path, 'baocode-server'));

      await pruneServerBuilds(root: root, currentDir: current, keep: 1);

      expect(alias.existsSync(), isTrue);
      expect(binary.existsSync(), isTrue);
    },
    skip: Platform.isWindows,
  ); // Creating file symlinks can require privileges.

  test('keeps the running build when referenced through a symlinked directory or root', () async {
    final current = build('current', 1);
    build('old', 2);
    final linkToCurrent = Link(p.join(root.path, 'active'))
      ..createSync(current.path);
    final linkToRoot = Link(p.join(temp.path, 'root-link'))
      ..createSync(root.path);

    await pruneServerBuilds(
      root: Directory(linkToRoot.path),
      currentDir: Directory(linkToCurrent.path),
      keep: 1,
    );

    expect(remaining(), unorderedEquals(['current', 'active']));
  }, skip: Platform.isWindows);

  test('recognizes the Windows server binary', () async {
    final current = build('current', 2, binary: 'baocode-server.exe');
    build('old', 1, binary: 'baocode-server.exe');

    await pruneServerBuilds(root: root, currentDir: current, keep: 1);

    expect(remaining(), ['current']);
  });

  test('outside the install root no sibling builds are removed', () async {
    root = Directory(p.join(temp.path, 'other'))..createSync();
    final current = build('current', 4);
    build('one', 1);
    build('two', 2);
    build('three', 3);

    await pruneServerBuildsForExecutable(
      p.join(current.path, 'baocode-server'),
    );

    expect(remaining(), unorderedEquals(['current', 'one', 'two', 'three']));
  });

  test(
    'non-server executables or executables in reserved folders do not prune',
    () async {
      final current = build('current', 4);
      build('one', 1);
      build('two', 2);
      build('three', 3);
      final dataDir = build('data', 5);

      await pruneServerBuildsForExecutable(p.join(current.path, 'dart'));
      await pruneServerBuildsForExecutable(
        p.join(dataDir.path, 'baocode-server'),
      );
      await pruneServerBuildsForExecutable('');

      expect(
        remaining(),
        unorderedEquals(['current', 'one', 'two', 'three', 'data']),
      );
    },
  );

  test('one locked build does not stop later deletions', () async {
    final current = build('current', 3);
    final locked = build('locked', 2);
    build('old', 1);

    await pruneServerBuilds(
      root: root,
      currentDir: current,
      keep: 1,
      delete: (dir) async {
        if (p.equals(dir.path, locked.path)) {
          throw FileSystemException('Locked', dir.path);
        }
        await dir.delete(recursive: true);
      },
    );

    expect(remaining(), unorderedEquals(['current', 'locked']));
  });

  test('breaks timestamp ties by descending directory name', () async {
    final current = build('current', 2);
    build('a', 1);
    build('b', 1);

    await pruneServerBuilds(root: root, currentDir: current, keep: 2);

    expect(remaining(), unorderedEquals(['current', 'b']));
  });

  test('a nonpositive limit still keeps the running build', () async {
    final current = build('current', 2);
    for (final keep in [0, -1]) {
      build('old', 1);
      await pruneServerBuilds(root: root, currentDir: current, keep: keep);
      expect(remaining(), ['current']);
    }
  });

  test('a missing install root does not prevent startup', () async {
    final current = build('current', 1);
    root.deleteSync(recursive: true);

    await expectLater(
      pruneServerBuilds(root: root, currentDir: current),
      completes,
    );
  });

  test(
    'an unreadable sibling directory does not block pruning other builds',
    () async {
      final current = build('current', 3);
      final unreadable = build('unreadable', 2);
      build('old', 1);
      Process.runSync('chmod', ['000', unreadable.path]);
      addTearDown(() => Process.runSync('chmod', ['755', unreadable.path]));

      await pruneServerBuilds(root: root, currentDir: current, keep: 1);

      expect(remaining(), contains('current'));
      expect(remaining(), isNot(contains('old')));
      final uid = (Process.runSync('id', ['-u']).stdout as String).trim();
      if (uid != '0') {
        expect(remaining(), contains('unreadable'));
      }
    },
    skip: Platform.isWindows,
  );
}
