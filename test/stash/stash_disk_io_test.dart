import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/stash/stash_disk_io.dart';
import 'package:baocode/stash/stash_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('stash_disk'));
  tearDown(() => root.deleteSync(recursive: true));

  test('writes of one stash at once leave the last asked for, whole', () async {
    final disk = FileStashDisk(root.path);
    // Long enough that the writes would overlap.
    final texts = [for (var i = 0; i < 12; i++) '$i ${'x' * 200000}'];
    await Future.wait([for (final text in texts) disk.write(7, text)]);
    expect(await disk.read(7), texts.last);
    // No temporary file left behind.
    expect(root.listSync().map((entity) => p.basename(entity.path)), ['7.md']);
  });

  test('two disks on one folder (two windows) do not share a temporary '
      'file', () async {
    final one = FileStashDisk(root.path);
    final two = FileStashDisk(root.path);
    final a = 'a' * 300000;
    final b = 'b' * 300000;
    await Future.wait([one.write(3, a), two.write(3, b)]);
    // Either one, whole: never the two mixed.
    expect(await one.read(3), anyOf(a, b));
    expect(root.listSync().map((entity) => p.basename(entity.path)), ['3.md']);
  });

  test('a write that fails leaves the next one to go on', () async {
    final disk = FileStashDisk(root.path);
    // A folder where the file goes: the move in place fails.
    Directory(p.join(root.path, '5.md')).createSync();
    await expectLater(
      disk.write(5, 'first'),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      root.listSync().where((entity) => entity.path.endsWith('.tmp')),
      isEmpty,
    );
    Directory(p.join(root.path, '5.md')).deleteSync();
    await disk.write(5, 'second');
    expect(await disk.read(5), 'second');
  });

  test(
    'a failed redirect write restores the exact files before retry',
    () async {
      final disk = FileStashDisk(root.path, (_) => const Stream.empty());
      const original = '---\ncustom: "keep me"\n---\n\nfirst\n';
      await disk.write(1, original);
      await disk.write(2, 'second ![](2/x.png)');
      await disk.write(3, 'third ![](3/x.png)');
      for (final id in [1, 2, 3]) {
        await File(p.join(root.path, '$id.md'))
            .setLastModified(DateTime(2026, 1, id));
        await disk.writeAsset(id, 'x.png', Uint8List.fromList([id]));
      }
      final store = StashStore(disk);
      addTearDown(store.dispose);
      await store.load();

      final blocker = Directory(p.join(root.path, '.stash.json.tmp'));
      await blocker.create();
      await expectLater(
        store.merge([1, 2, 3]),
        throwsA(isA<FileSystemException>()),
      );
      expect(await disk.read(1), original);
      expect(await disk.read(2), 'second ![](2/x.png)');
      expect(await disk.read(3), 'third ![](3/x.png)');
      expect(store.notes, hasLength(3));
      expect(store.byId(1)!.body, 'first');
      for (final id in [1, 2, 3]) {
        expect(await disk.readAsset('$id/x.png'), [id]);
      }
      expect(await disk.readAsset('1/x-2.png'), isNull);
      expect(await disk.readAsset('1/x-3.png'), isNull);

      await blocker.delete();
      await store.merge([1, 2, 3]);
      final again = StashStore(disk);
      addTearDown(again.dispose);
      await again.load();
      expect(
        again.notes.single.body,
        'first\n\n---\n\nsecond ![](1/x-2.png)\n\n---\n\nthird ![](1/x-3.png)',
      );
      expect(again.byId(2), same(again.byId(1)));
      expect(again.byId(3), same(again.byId(1)));
      expect(await disk.readAsset('1/x.png'), [1]);
      for (final id in [2, 3]) {
        expect(await disk.readAsset('1/x-$id.png'), [id]);
        expect(Directory(p.join(root.path, '$id')).existsSync(), isFalse);
      }
    },
  );

  test('discardAssets rejects traversal paths and removes files, directories, '
      'symlinks, and missing entries safely', () async {
    final disk = FileStashDisk(root.path, (_) => const Stream.empty());
    final outside = Directory.systemTemp.createTempSync('stash_outside');
    addTearDown(() => outside.deleteSync(recursive: true));
    final outsideFile = File(p.join(outside.path, 'keep.txt'))
      ..writeAsStringSync('keep');
    final traversal = p.relative(outsideFile.path, from: root.path);

    final assetDir = Directory(p.join(root.path, '1'))..createSync();
    final file = File(p.join(assetDir.path, 'file.txt'))
      ..writeAsStringSync('x');
    final nested = Directory(p.join(assetDir.path, 'sub'))..createSync();
    File(p.join(nested.path, 'inner.txt')).writeAsStringSync('y');
    Link? link;
    try {
      link = Link(p.join(assetDir.path, 'link'))..createSync(outsideFile.path);
    } on FileSystemException {
      // Symlink creation may require elevated privileges on Windows.
    }

    await disk.discardAssets([
      traversal,
      outsideFile.path,
      '',
      '.',
      '1/file.txt',
      '1/sub',
      '1/link',
      '1/missing.txt',
    ]);

    expect(outsideFile.existsSync(), isTrue);
    expect(outsideFile.readAsStringSync(), 'keep');
    expect(file.existsSync(), isFalse);
    expect(nested.existsSync(), isFalse);
    if (link != null) {
      expect(
        FileSystemEntity.typeSync(link.path, followLinks: false),
        FileSystemEntityType.notFound,
      );
    }
    expect(assetDir.existsSync(), isTrue);
  });

  test('a failed merge removes a target asset folder only when created by it '
      'and left empty', () async {
    final disk = FileStashDisk(root.path, (_) => const Stream.empty());
    await disk.write(1, 'first');
    await disk.write(2, 'second ![](2/x.png)');
    await disk.writeAsset(2, 'x.png', Uint8List.fromList([2]));
    final store = StashStore(disk);
    addTearDown(store.dispose);
    await store.load();

    final blocker = Directory(p.join(root.path, '.stash.json.tmp'));
    await blocker.create();
    await expectLater(store.merge([1, 2]), throwsA(isA<FileSystemException>()));
    expect(Directory(p.join(root.path, '1')).existsSync(), isFalse);

    // A pre-existing empty target folder stays after rollback.
    await Directory(p.join(root.path, '1')).create();
    await expectLater(store.merge([1, 2]), throwsA(isA<FileSystemException>()));
    expect(Directory(p.join(root.path, '1')).existsSync(), isTrue);
    expect(await disk.readAsset('1/x.png'), isNull);
  });

  group('changes', () {
    late StreamController<FileSystemEvent> events;
    late FileStashDisk disk;
    late int told;

    setUp(() async {
      events = StreamController<FileSystemEvent>();
      disk = FileStashDisk(root.path, (_) => events.stream);
      told = 0;
      disk.changes.listen((_) => told++);
      await pumpEventQueue();
    });

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 400));

    String at(String name) => p.join(root.path, name);

    test("another's file moved in place (an agent's write on Windows) is "
        'told of', () async {
      events.add(FileSystemMoveEvent(at('2.md.tmp.42.1'), false, at('2.md')));
      await settle();
      expect(told, 1);
    });

    test('its own write moved in place is not, and the next of '
        "another's is", () async {
      await disk.write(4, 'mine');
      events.add(FileSystemMoveEvent(at('4.md.1-0-1.tmp'), false, at('4.md')));
      await settle();
      expect(told, 0);
      events.add(FileSystemModifyEvent(at('4.md'), false, true));
      await settle();
      expect(told, 1);
    });

    test('other files are not', () async {
      events
        ..add(FileSystemCreateEvent(at('.stash.json'), false))
        ..add(FileSystemMoveEvent(at('a.tmp'), false, at('notes.txt')));
      await settle();
      expect(told, 0);
    });
  });
}
