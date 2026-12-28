import 'dart:io';

import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('baocode_move_snapshot_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('moving a dirty file across folders keeps its save snapshot', () async {
    final sourceDir = Directory(p.join(tempDir.path, 'source'))
      ..createSync(recursive: true);
    final targetDir = Directory(p.join(tempDir.path, 'target'))
      ..createSync(recursive: true);
    final source = p.join(sourceDir.path, 'note.lua');
    final target = p.join(targetDir.path, 'note.lua');
    const original = '-- 原始文本\r\nlocal value = 1\r\n';
    const edited = '-- 已修改文本\r\nlocal value = 2\r\n';
    File(source).writeAsBytesSync(TextEncodings.encode(original, 'gbk'));

    final files = IdeFileService(tempDir.path);
    final workspace = IdeWorkspace(tempDir.path, files: files);
    addTearDown(workspace.dispose);

    await workspace.open(source);
    final doc = workspace.active!;
    expect(doc.encoding, 'gbk');
    workspace.edit(source, edited);

    await files.rename(source, target);
    workspace.moved(source, target);

    expect(workspace.active!.path, target);
    expect(workspace.active!.dirty, isTrue);
    expect(workspace.active!.savedText, original);

    await workspace.save(workspace.active!);

    expect(File(target).readAsBytesSync(), TextEncodings.encode(edited, 'gbk'));
    expect(workspace.active!.dirty, isFalse);
  });

  test('renaming a parent folder migrates nested snapshots', () async {
    final oldFolder = Directory(p.join(tempDir.path, 'old'))
      ..createSync(recursive: true);
    final nested = Directory(p.join(oldFolder.path, 'lib'))..createSync();
    final source = p.join(nested.path, 'note.txt');
    const original = 'one\r\ntwo\r\n';
    const edited = 'one\r\ntwo changed\r\n';
    File(source).writeAsStringSync(original);

    final files = IdeFileService(tempDir.path);
    final workspace = IdeWorkspace(tempDir.path, files: files);
    addTearDown(workspace.dispose);

    await workspace.open(source);
    workspace.edit(source, edited);

    final renamed = p.join(tempDir.path, 'new');
    final target = p.join(renamed, 'lib', 'note.txt');
    await files.rename(oldFolder.path, renamed);
    workspace.moved(oldFolder.path, renamed);

    expect(workspace.active!.path, target);
    expect(workspace.active!.dirty, isTrue);
    await workspace.save(workspace.active!);

    expect(File(target).readAsStringSync(), edited);
    expect(workspace.active!.dirty, isFalse);
  });
}
