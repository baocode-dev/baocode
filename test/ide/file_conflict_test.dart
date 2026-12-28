import 'dart:io';

import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/ide/ide_workbench.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'workbench/fake_files.dart';

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 80 && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _triggerSaveConflict(
  WidgetTester tester,
  IdeWorkbenchState state,
  IdeWorkspace workspace,
) async {
  expect(state.runCommand('workbench.action.files.save'), isTrue);
  await _pumpUntil(
    tester,
    () => workspace.notifications.notifications.isNotEmpty,
  );
  await _pumpFrames(tester);
  expect(workspace.notifications.notifications, hasLength(1));
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('baocode_file_conflict_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('external change blocks normal save; compare, disk view and explicit overwrite preserve edits', () async {
    final path = p.join(tempDir.path, 'note.lua');
    const original =
        '-- 初始化全局脚本\r\n'
        '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数\r\n';
    const diskEdit =
        '-- 磁盘外部修改\r\n'
        '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数库\r\n';
    const diskEdit2 =
        '-- 磁盘第二次修改\r\n'
        '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数库二\r\n';
    const mine =
        '-- 我的未保存编辑\r\n'
        '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数库修改\r\n';
    File(path).writeAsBytesSync(TextEncodings.encode(original, 'gbk'));

    final files = IdeFileService(tempDir.path);
    final workspace = IdeWorkspace(tempDir.path, files: files);
    addTearDown(workspace.dispose);

    await workspace.open(path);
    final doc = workspace.active!;
    expect(doc.encoding, 'gbk');
    workspace.edit(path, mine);
    File(path).writeAsBytesSync(TextEncodings.encode(diskEdit, 'gbk'));

    await expectLater(
      workspace.save(doc),
      throwsA(isA<IdeFileConflictException>()),
    );
    expect(File(path).readAsBytesSync(), TextEncodings.encode(diskEdit, 'gbk'));
    expect(doc.text, mine);
    expect(doc.dirty, isTrue);
    expect(doc.encoding, 'gbk');

    await workspace.compareWithDisk(doc, label: 'disk-compare');
    final diff = workspace.documents.singleWhere((d) => d.diff != null);
    expect(diff.path, path);
    expect(diff.text, mine);
    expect(diff.diff!.text.value, diskEdit);
    expect(doc.dirty, isTrue);
    expect(doc.encoding, 'gbk');

    File(path).writeAsBytesSync(TextEncodings.encode(diskEdit2, 'gbk'));
    await workspace.compareWithDisk(doc, label: 'disk-compare');
    for (var i = 0; i < 50 && diff.diff!.text.value != diskEdit2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(diff.diff!.text.value, diskEdit2);
    expect(diff.text, mine);
    expect(doc.encoding, 'gbk');

    await workspace.openDiskVersion(doc, label: 'disk-only');
    final revision = workspace.documents.singleWhere(
      (d) => d.label == 'disk-only',
    );
    expect(revision.text, diskEdit2);
    expect(revision.readOnly, isTrue);
    expect(doc.text, mine);
    expect(doc.dirty, isTrue);
    expect(doc.encoding, 'gbk');

    await expectLater(
      workspace.save(doc),
      throwsA(isA<IdeFileConflictException>()),
    );
    expect(
      File(path).readAsBytesSync(),
      TextEncodings.encode(diskEdit2, 'gbk'),
    );
    expect(doc.dirty, isTrue);

    await workspace.overwriteConflict(doc);
    expect(File(path).readAsBytesSync(), TextEncodings.encode(mine, 'gbk'));
    expect(doc.text, mine);
    expect(doc.dirty, isFalse);

    workspace.edit(path, '-- 后续保存\r\n');
    await workspace.save(doc);
    expect(
      File(path).readAsBytesSync(),
      TextEncodings.encode('-- 后续保存\r\n', 'gbk'),
    );
  });

  testWidgets(
    'conflict notification offers compare, disk, overwrite and keep editing; overwrite asks first',
    (tester) async {
      final workspace = await pumpWorkbench(
        tester,
        {'a.txt': 'disk'},
        open: ['a.txt'],
      );
      final path = inRoot('a.txt');
      final contents = (workspace.files as TreeFiles).contents;
      final l10n = englishLocalizations;

      workspace.edit(path, 'mine');
      contents[path] = 'theirs';
      await tester.pump();
      final state = tester.state<IdeWorkbenchState>(find.byType(IdeWorkbench));

      await _triggerSaveConflict(tester, state, workspace);

      final conflict = workspace.notifications.notifications.single;
      expect(conflict.severity, IdeSeverity.error);
      expect(conflict.message, l10n.fileErrorConflict(path));
      expect(conflict.primary.map((action) => action.label), [
        l10n.fileConflictCompare,
        l10n.fileConflictOverwrite,
      ]);
      expect(conflict.secondary.map((action) => action.label), [
        l10n.fileConflictViewDisk,
        l10n.fileConflictKeepEditing,
      ]);
      expect(contents[path], 'theirs');
      expect(workspace.active!.text, 'mine');

      await tester.tap(find.text(l10n.fileConflictCompare));
      await _pumpUntil(
        tester,
        () => workspace.documents.any((doc) => doc.diff != null),
      );
      final diff = workspace.documents.singleWhere((doc) => doc.diff != null);
      expect(diff.text, 'mine');
      expect(diff.diff!.text.value, 'theirs');
      expect(contents[path], 'theirs');

      workspace.select(path);
      await tester.pump();
      await _triggerSaveConflict(tester, state, workspace);
      await tester.tap(find.byTooltip(l10n.notificationsMoreActions));
      await _pumpFrames(tester);
      expect(find.text(l10n.fileConflictViewDisk), findsOneWidget);
      await tester.tap(find.text(l10n.fileConflictViewDisk));
      await _pumpUntil(
        tester,
        () => workspace.documents.any(
          (doc) => doc.label == l10n.fileConflictDiskLabel,
        ),
      );
      final diskView = workspace.documents.singleWhere(
        (doc) => doc.label == l10n.fileConflictDiskLabel,
      );
      expect(diskView.text, 'theirs');
      expect(diskView.readOnly, isTrue);
      expect(workspace.active, same(diskView));
      expect(
        workspace.documents
            .singleWhere(
              (doc) =>
                  doc.path == path && doc.label == null && doc.diff == null,
            )
            .text,
        'mine',
      );

      workspace.select(path);
      await tester.pump();
      await _triggerSaveConflict(tester, state, workspace);

      workspace.select(diff.key);
      await tester.pump();
      expect(workspace.active, same(diff));
      await tester.tap(find.byTooltip(l10n.notificationsMoreActions));
      await _pumpFrames(tester);
      expect(find.text(l10n.fileConflictKeepEditing), findsOneWidget);
      await tester.tap(find.text(l10n.fileConflictKeepEditing));
      await _pumpUntil(
        tester,
        () => workspace.active?.path == path && workspace.active?.diff == null,
      );
      expect(workspace.active?.path, path);
      expect(workspace.active?.diff, isNull);
      expect(workspace.active?.text, 'mine');
      expect(contents[path], 'theirs');

      await _triggerSaveConflict(tester, state, workspace);
      await tester.tap(find.text(l10n.fileConflictOverwrite));
      await _pumpUntil(
        tester,
        () => find
            .text(l10n.fileConflictOverwriteTitle('a.txt'))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text(l10n.fileConflictOverwriteTitle('a.txt')),
        findsOneWidget,
      );
      expect(find.text(l10n.fileConflictOverwriteDetail), findsOneWidget);
      expect(contents[path], 'theirs');
      await tester.tap(find.text(l10n.commonCancel));
      await _pumpUntil(
        tester,
        () => find
            .text(l10n.fileConflictOverwriteTitle('a.txt'))
            .evaluate()
            .isEmpty,
      );
      expect(contents[path], 'theirs');
      expect(workspace.active?.text, 'mine');
      expect(workspace.active?.dirty, isTrue);

      await _triggerSaveConflict(tester, state, workspace);
      await tester.tap(find.text(l10n.fileConflictOverwrite));
      await _pumpUntil(
        tester,
        () => find
            .text(l10n.fileConflictOverwriteTitle('a.txt'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.text(l10n.fileConflictOverwriteConfirm));
      await _pumpUntil(tester, () => contents[path] == 'mine');

      expect(contents[path], 'mine');
      expect(workspace.active?.dirty, isFalse);
    },
  );
}
