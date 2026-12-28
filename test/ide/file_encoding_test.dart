import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/src/tools/file_state.dart';
import 'package:bao_remote/local.dart' show searchText;
import 'package:bao_remote/search.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/side_panel/file_preview.dart';
import 'package:baocode/ide/file_encoding.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/ide/ide_status_bar.dart' show ideEolEdits, ideEolLabel;
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'workbench/fake_files.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('baocode_encoding_test_');
    FileEncodingOverrides.instance.clear();
    FileEncodingSettings.defaultEncoding.value = TextEncodings.utf8Id;
    FileEncodingSettings.autoGuess.value = true;
  });

  tearDown(() {
    FileEncodingOverrides.instance.clear();
    FileEncodingSettings.defaultEncoding.value = TextEncodings.utf8Id;
    FileEncodingSettings.autoGuess.value = true;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('LocalIdeFileService & IdeWorkspace encoding', () {
    test('auto-detects GBK, preserves GBK and CRLF on edit/save', () async {
      final luaPath = p.join(tempDir.path, 'QFunction-0.lua');
      const original =
          '-- 初始化全局脚本\r\n'
          '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数\r\n'
          '_M.Lib_Player = require("player") -- 玩家属性\r\n';
      File(luaPath).writeAsBytesSync(TextEncodings.encode(original, 'gbk'));

      final files = IdeFileService(tempDir.path);
      final workspace = IdeWorkspace(tempDir.path, files: files);
      addTearDown(workspace.dispose);

      await workspace.open(luaPath);
      final doc = workspace.active!;
      expect(doc.openError, isNull);
      expect(doc.encoding, 'gbk');
      expect(doc.text, original);

      // Edit and save: must stay GBK and CRLF on disk.
      const updated =
          '-- 初始化全局脚本\r\n'
          '_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数库\r\n'
          '_M.Lib_Player = require("player") -- 玩家属性配置\r\n';
      workspace.edit(luaPath, updated);
      await workspace.save(doc);

      final savedBytes = File(luaPath).readAsBytesSync();
      expect(savedBytes, TextEncodings.encode(updated, 'gbk'));
    });

    test(
      'persists LF <-> CRLF line ending changes across save and reload',
      () async {
        final filePath = p.join(tempDir.path, 'main.go');
        const lfText = 'package main\n\nfunc main() {}\n';
        const crlfText = 'package main\r\n\r\nfunc main() {}\r\n';
        File(filePath).writeAsStringSync(lfText);

        final files = IdeFileService(tempDir.path);
        final workspace = IdeWorkspace(tempDir.path, files: files);
        addTearDown(workspace.dispose);

        await workspace.open(filePath);
        final doc = workspace.active!;
        expect(ideEolLabel(doc.model.snapshot), 'LF');

        // Switch LF -> CRLF without editing content, then save and reload.
        expect(
          doc.model.applyOffsetEdits(ideEolEdits(doc.model.snapshot, '\r\n')),
          isTrue,
        );
        expect(ideEolLabel(doc.model.snapshot), 'CRLF');
        expect(doc.dirty, isTrue);

        await workspace.save(doc);
        expect(doc.dirty, isFalse);
        expect(File(filePath).readAsStringSync(), crlfText);

        await workspace.reload([filePath]);
        expect(doc.text, crlfText);
        expect(ideEolLabel(doc.model.snapshot), 'CRLF');

        // Switch CRLF -> LF along with a text edit, then save and reload.
        const editedLf = 'package main\n\nfunc main() { println("ok") }\n';
        workspace.edit(filePath, editedLf);
        await workspace.save(doc);
        expect(File(filePath).readAsStringSync(), editedLf);

        await workspace.reload([filePath]);
        expect(doc.text, editedLf);
        expect(ideEolLabel(doc.model.snapshot), 'LF');
      },
    );

    test('persists mixed line endings normalized to CRLF and detects EOL conflicts', () async {
      final filePath = p.join(tempDir.path, 'mixed.txt');
      File(filePath).writeAsStringSync('one\ntwo\r\nthree\n');

      final files = IdeFileService(tempDir.path);
      final workspace = IdeWorkspace(tempDir.path, files: files);
      addTearDown(workspace.dispose);

      await workspace.open(filePath);
      final doc = workspace.active!;
      expect(ideEolLabel(doc.model.snapshot), 'Mixed');

      // Stale expectedText differing only in line endings is a conflict.
      await expectLater(
        files.write(
          filePath,
          'one\r\ntwo\r\nthree\r\n',
          expectedText: 'one\ntwo\nthree\n',
        ),
        throwsA(isA<IdeFileConflictException>()),
      );

      // Normalize to CRLF and save.
      expect(
        doc.model.applyOffsetEdits(ideEolEdits(doc.model.snapshot, '\r\n')),
        isTrue,
      );
      await workspace.save(doc);
      expect(File(filePath).readAsStringSync(), 'one\r\ntwo\r\nthree\r\n');

      await workspace.reload([filePath]);
      expect(ideEolLabel(doc.model.snapshot), 'CRLF');
    });

    test('opens UTF-8 BOM, UTF-16 LE/BE, Shift JIS, Big5, EUC-KR, Windows-1251/1252', () async {
      final samples = <String, ({String encoding, String text})>{
        'bom.txt': (encoding: 'utf8bom', text: 'UTF-8 BOM 测试\n'),
        'u16le.txt': (encoding: 'utf16le', text: 'UTF-16 LE 文本\r\n'),
        'u16be.txt': (encoding: 'utf16be', text: 'UTF-16 BE 文本\n'),
        'sjis.lua': (
          encoding: 'shiftjis',
          text: '-- 日本語コメント\nprint("こんにちは世界")\n',
        ),
        'big5.txt': (encoding: 'cp950', text: '繁體中文設定檔案：這是伺服器與用戶端的測試模組\n'),
        'euckr.txt': (
          encoding: 'euckr',
          text: '// 한국어 주석\nconsole.log("안녕하세요 한국어 테스트")\n',
        ),
        'win1251.txt': (
          encoding: 'windows1251',
          text: '// Комментарий\nconst msg = "Привет, мир! Проверка кодировки.";\n',
        ),
        'win1252.txt': (
          encoding: 'windows1252',
          text: '// Café résumé naïve über © 2026\n',
        ),
      };

      final files = IdeFileService(tempDir.path);
      final workspace = IdeWorkspace(tempDir.path, files: files);
      addTearDown(workspace.dispose);

      for (final MapEntry(key: name, value: spec) in samples.entries) {
        final filePath = p.join(tempDir.path, name);
        File(filePath)
            .writeAsBytesSync(TextEncodings.encode(spec.text, spec.encoding));
        await workspace.open(filePath);
        final doc = workspace.active!;
        expect(doc.openError, isNull, reason: 'failed to open $name');
        expect(doc.encoding, spec.encoding, reason: 'wrong encoding for $name');
        expect(doc.text, spec.text, reason: 'wrong decoded text for $name');
      }
    });

    test(
      'reopenWithEncoding and saveWithEncoding convert encodings cleanly',
      () async {
        final filePath = p.join(tempDir.path, 'convert.lua');
        const chinese = '-- 服务端脚本：初始化角色属性\nlocal x = 1\n';
        File(filePath).writeAsBytesSync(TextEncodings.encode(chinese, 'gbk'));

        final files = IdeFileService(tempDir.path);
        final workspace = IdeWorkspace(tempDir.path, files: files);
        addTearDown(workspace.dispose);

        await workspace.open(filePath);
        final doc = workspace.active!;
        expect(doc.encoding, 'gbk');
        expect(doc.text, chinese);

        // Reopen as Windows-1252 (user manually overrides).
        await workspace.reopenWithEncoding(doc, 'windows1252');
        expect(doc.encoding, 'windows1252');
        expect(doc.text, isNot(chinese));

        // Reopen with Auto Detect (null) -> back to GBK.
        await workspace.reopenWithEncoding(doc, null);
        expect(doc.encoding, 'gbk');
        expect(doc.text, chinese);

        // Save with Encoding -> convert from GBK to UTF-8 with BOM on disk.
        await workspace.saveWithEncoding(doc, 'utf8bom');
        expect(doc.encoding, 'utf8bom');
        final bomBytes = File(filePath).readAsBytesSync();
        expect(bomBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
        expect(TextEncodings.decode(bomBytes, 'utf8bom'), chinese);

        // Convert back to GBK without editing text.
        await workspace.saveWithEncoding(doc, 'gbk');
        expect(doc.encoding, 'gbk');
        expect(
          File(filePath).readAsBytesSync(),
          TextEncodings.encode(chinese, 'gbk'),
        );
      },
    );

    test('bao_agent FileText preserves GBK encoding on read/edit', () {
      final filePath = p.join(tempDir.path, 'agent_gbk.lua');
      const original = '-- 玩家背包模块\r\nlocal bag = {}\r\n';
      final file = File(filePath)
        ..writeAsBytesSync(TextEncodings.encode(original, 'gbk'));

      final read = readText(file);
      expect(read.encoding, 'gbk');
      expect(read.crlf, isTrue);
      expect(read.text, '-- 玩家背包模块\nlocal bag = {}\n');

      final rewritten = read.encode('-- 玩家背包模块（已更新）\nlocal bag = {}\n');
      expect(
        rewritten,
        TextEncodings.encode('-- 玩家背包模块（已更新）\r\nlocal bag = {}\r\n', 'gbk'),
      );
    });

    test('local text search matches Chinese text inside GBK files', () async {
      final gbkFile = File(p.join(tempDir.path, 'mir.lua'));
      gbkFile.writeAsBytesSync(
        TextEncodings.encode('-- 全局玩家属性配置\nlocal hp = 100\n', 'gbk'),
      );

      final matches = <IdeFileMatches>[];
      await for (final event in searchText(
        tempDir.path,
        const IdeTextQuery('玩家属性'),
      )) {
        if (event is IdeFileMatches) matches.add(event);
      }
      expect(matches, hasLength(1));
      expect(matches.single.matches.single.text, '-- 全局玩家属性配置');
    });

    test(
      'UserSettings files.encoding and files.autoGuessEncoding work',
      () async {
        final settingsFile = File(p.join(tempDir.path, 'settings.json'));
        settingsFile.writeAsStringSync(
          '{"files.encoding": "gbk", "files.autoGuessEncoding": false}',
        );
        final settings = UserSettings(settingsFile.path);
        await settings.load();
        addTearDown(settings.dispose);

        FileEncodingSettings.follow(settings);
        expect(FileEncodingSettings.defaultEncoding.value, 'gbk');
        expect(FileEncodingSettings.autoGuess.value, isFalse);

        // Pure ASCII file adopts configured default encoding (`gbk`).
        final asciiPath = p.join(tempDir.path, 'ascii.lua');
        File(asciiPath).writeAsStringSync('local a = 1\n');
        final files = IdeFileService(tempDir.path);
        final workspace = IdeWorkspace(tempDir.path, files: files);
        addTearDown(workspace.dispose);

        await workspace.open(asciiPath);
        expect(workspace.active!.encoding, 'gbk');
      },
    );
  });

  group('IDE workbench status bar & Change File Encoding command', () {
    testWidgets('status bar shows GBK and converts via Save with Encoding', (
      tester,
    ) async {
      final gbkPath = inRoot('script.lua');
      const source = '-- 服务端配置模块\nlocal ok = true\n';
      final files = _ByteEncodedFiles({
        gbkPath: TextEncodings.encode(source, 'gbk'),
      });
      final workspace = await pumpWorkbench(
        tester,
        const {},
        fileService: files,
        open: ['script.lua'],
      );
      await tester.pump();

      // Status bar displays GBK.
      expect(workspace.active!.encoding, 'gbk');
      expect(workspace.active!.text, source);
      expect(find.text('GBK'), findsOneWidget);

      // Click GBK in status bar -> Step 1: Select Action.
      await tester.tap(find.text('GBK'));
      await tester.pumpAndSettle();
      expect(find.byType(IdeQuickInput), findsOneWidget);
      expect(find.textContaining('Reopen with Encoding'), findsOneWidget);
      expect(find.textContaining('Save with Encoding'), findsOneWidget);

      // Choose Save with Encoding -> Step 2: encoding list (scrolled to active GBK).
      await tester.tap(find.textContaining('Save with Encoding'));
      await tester.pumpAndSettle();
      expect(find.byType(IdeQuickInput), findsOneWidget);
      expect(find.textContaining('Simplified Chinese (GBK)'), findsOneWidget);

      // Filter to UTF-8 with BOM and accept.
      await tester.enterText(
        find.descendant(
          of: find.byType(IdeQuickInput),
          matching: find.byType(TextField),
        ),
        'utf8bom',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('UTF-8 with BOM'), findsOneWidget);

      // Convert to UTF-8 with BOM.
      await tester.tap(find.textContaining('UTF-8 with BOM'));
      await tester.pumpAndSettle();

      expect(workspace.active!.encoding, 'utf8bom');
      expect(find.text('UTF-8 with BOM'), findsOneWidget);
      final diskBytes = files.rawBytes[gbkPath]!;
      expect(diskBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      expect(TextEncodings.decode(diskBytes, 'utf8bom'), source);
    });
  });

  group('Chat side panel FilePreview encoding', () {
    testWidgets('decodes GBK file and exposes encoding in right-click menu', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final gbkPath = inRoot('QFunction-0.lua');
      const source = '-- 玩家登录触发脚本\nlocal name = "测试"\n';
      final files = _ByteEncodedFiles({
        gbkPath: TextEncodings.encode(source, 'gbk'),
      });
      var editEncoding = '';
      var editText = '';
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: FilePreview(
              request: FileOpenRequest(gbkPath),
              files: files,
              root: testRoot,
              onEdit: (edit) {
                editEncoding = edit.encoding;
                editText = edit.controller.document.text;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(editEncoding, 'gbk');
      expect(editText, source);
      expect(find.text('GBK'), findsNothing);

      await tester.tap(
        find.text('QFunction-0.lua'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('Select Encoding (GBK)'), findsOneWidget);
    });
  });
}

/// In-memory byte-backed [IdeEncodedFiles] for fast widget tests (avoids real
/// `dart:io` inside Flutter's `FakeAsync`).
class _ByteEncodedFiles with ReadWriteOnlyFiles implements IdeEncodedFiles {
  _ByteEncodedFiles(this.rawBytes);

  final Map<String, Uint8List> rawBytes;
  final Map<String, String> _encodings = {};

  @override
  Future<List<IdeFile>> list(String directory) async => const [];

  @override
  Future<String> read(String path, {bool force = false}) async =>
      (await readEncoded(path, force: force)).text;

  @override
  Future<DecodedFileText> readEncoded(
    String path, {
    bool force = false,
    String? encoding,
    String defaultEncoding = TextEncodings.utf8Id,
    bool autoGuess = true,
  }) async {
    final bytes = rawBytes[path];
    if (bytes == null) throw IdeFileNotFoundException(path);
    if (!force && encoding == null && isBinaryBytes(bytes)) {
      throw IdeBinaryFileException(path);
    }
    final decoded = decodeTextBytes(
      bytes,
      encoding: encoding,
      defaultEncoding: defaultEncoding,
      autoGuess: autoGuess,
    );
    _encodings[path] = decoded.encoding;
    return decoded;
  }

  @override
  Future<void> write(String path, String text, {String? expectedText}) =>
      writeEncoded(path, text, expectedText: expectedText);

  @override
  Future<void> writeEncoded(
    String path,
    String text, {
    String? expectedText,
    String? encoding,
  }) async {
    final target = encoding ?? _encodings[path] ?? TextEncodings.utf8Id;
    rawBytes[path] = TextEncodings.encode(text, target);
    _encodings[path] = target;
  }
}
