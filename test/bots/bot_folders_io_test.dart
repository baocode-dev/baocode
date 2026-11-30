import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/bots/bot_folders_io.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late DataDirectory previous;
  late DataBotFolders folders;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('bot_folders_io_test');
    previous = DataDirectory.current;
    DataDirectory.current = DataDirectory(temp.path);
    folders = DataBotFolders();
  });

  tearDown(() async {
    await DataBotFolders.drainPendingDeletes();
    DataDirectory.current = previous;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('delete removes the path immediately via atomic rename and cleans up '
      'in the background', () async {
    final botDir = p.join(folders.root!, 'mia');
    final nested = File(p.join(botDir, 'node_modules', 'pkg', 'index.js'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('module.exports = 1;');
    final sibling = p.join(folders.root!, 'leo');
    folders.make(sibling);

    expect(folders.folders(), [sibling, botDir]);

    folders.delete(botDir);

    // Immediately gone from its original path and hidden from folders().
    expect(Directory(botDir).existsSync(), isFalse);
    expect(nested.existsSync(), isFalse);
    expect(folders.folders(), [sibling]);

    // Recreating the same bot folder immediately does not race background
    // deletion of the renamed directory.
    folders.make(botDir);
    folders.writeFile(
      p.join(botDir, 'card.txt'),
      Uint8List.fromList([1, 2, 3]),
    );
    expect(folders.readFile(p.join(botDir, 'card.txt')), [1, 2, 3]);

    await DataBotFolders.drainPendingDeletes();

    final entries = Directory(folders.root!)
        .listSync()
        .map((e) => p.basename(e.path))
        .toList();
    expect(entries, unorderedEquals(['leo', 'mia']));
  });

  test('folders() skips and cleans up stale .deleting- directories', () async {
    final live = p.join(folders.root!, 'aria');
    final stale = p.join(folders.root!, '.deleting-stale-123');
    folders.make(live);
    File(p.join(stale, 'leftover.txt'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('old');

    expect(folders.folders(), [live]);

    await DataBotFolders.drainPendingDeletes();
    expect(Directory(stale).existsSync(), isFalse);
    expect(Directory(live).existsSync(), isTrue);
  });

  test('delete on a missing folder is a safe no-op', () async {
    folders.delete(p.join(folders.root!, 'does-not-exist'));
    await DataBotFolders.drainPendingDeletes();
    expect(folders.folders(), isEmpty);
  });
}
