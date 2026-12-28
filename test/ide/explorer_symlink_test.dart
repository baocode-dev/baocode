import 'dart:typed_data';

import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_explorer.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'workbench/fake_files.dart';

/// Listings that already carry link fields, so the row does not need a
/// real symlink on disk.
class _LinkFiles implements IdeFileService {
  _LinkFiles(this.entries);

  final Map<String, List<IdeFile>> entries;

  @override
  Future<List<IdeFile>> list(String directory) async =>
      entries[directory] ?? const [];

  @override
  Future<String> read(String path, {bool force = false}) =>
      throw UnimplementedError();

  @override
  Future<void> write(String path, String text, {String? expectedText}) =>
      throw UnimplementedError();

  @override
  Future<void> create(String path, {bool directory = false}) =>
      throw UnimplementedError();

  @override
  Future<void> rename(String from, String to) => throw UnimplementedError();

  @override
  Future<void> copy(String from, String to) => throw UnimplementedError();

  @override
  Future<void> delete(String path) => throw UnimplementedError();

  @override
  Future<void> writeBytes(String path, Uint8List bytes) =>
      throw UnimplementedError();
}

void main() {
  IdeFile link(
    String relative, {
    required bool directory,
    String? target,
    bool broken = false,
  }) => IdeFile(
    inRoot(relative),
    p.posix.basename(relative),
    isDirectory: directory,
    isSymbolicLink: true,
    linkTarget: target,
    linkBroken: broken,
  );

  test(
    'rows keep symlink fields, including inside a compacted chain',
    () async {
      final parent = inRoot('parent');
      final explorer = IdeExplorerController(
        root: testRoot,
        files: _LinkFiles({
          testRoot: [
            IdeFile(parent, 'parent', isDirectory: true),
            link('gone', directory: false, target: 'missing', broken: true),
          ],
          parent: [link('parent/linkdir', directory: true, target: '/tmp/sub')],
          inRoot('parent/linkdir'): [
            IdeFile(
              inRoot('parent/linkdir/inside.txt'),
              'inside.txt',
              isDirectory: false,
            ),
          ],
        }),
        paths: p.posix,
        compactFolders: true,
        watch: (_) => const Stream.empty(),
      );
      addTearDown(explorer.dispose);
      await Future<void>.delayed(Duration.zero);

      final gone = explorer.rows.singleWhere((row) => row.name == 'gone');
      expect(gone.isDirectory, isFalse);
      expect(gone.isSymbolicLink, isTrue);
      expect(gone.linkTarget, 'missing');
      expect(gone.linkBroken, isTrue);

      await explorer.expand(parent);
      final compacted = explorer.rows.singleWhere(
        (row) => row.name == 'parent/linkdir',
      );
      expect(compacted.isDirectory, isTrue);
      expect(compacted.isSymbolicLink, isTrue);
      expect(compacted.linkTarget, '/tmp/sub');
      expect(compacted.linkBroken, isFalse);
      expect(explorer.rows.map((row) => row.name), contains('inside.txt'));
    },
  );

  testWidgets('a symlink shows a link mark, a broken one is dimmed, '
      'and the tooltip names the target', (tester) async {
    final linkDir = inRoot('linkdir');
    final controller = IdeExplorerController(
      root: testRoot,
      files: _LinkFiles({
        testRoot: [
          link('file-link', directory: false, target: '/tmp/real.txt'),
          link('linkdir', directory: true, target: '/tmp/sub'),
          link('gone', directory: false, target: 'missing', broken: true),
          IdeFile(inRoot('plain.txt'), 'plain.txt', isDirectory: false),
        ],
        linkDir: [
          IdeFile(
            p.posix.join(linkDir, 'inside.txt'),
            'inside.txt',
            isDirectory: false,
          ),
        ],
      }),
      paths: p.posix,
      compactFolders: false,
      watch: (_) => const Stream.empty(),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: IdeExplorer(controller: controller, onOpen: (_, _) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder rowOf(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(IdeListRow));
    expect(
      find.descendant(
        of: rowOf('file-link'),
        matching: find.byIcon(Codicons.link),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: rowOf('linkdir'),
        matching: find.byIcon(Codicons.link),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: rowOf('gone'), matching: find.byIcon(Codicons.link)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: rowOf('plain.txt'),
        matching: find.byIcon(Codicons.link),
      ),
      findsNothing,
    );

    final gone = tester.widget<Text>(find.text('gone')).style!.color!;
    final plain = tester.widget<Text>(find.text('plain.txt')).style!.color!;
    expect(gone.a, lessThan(plain.a));

    String? tip(String name) => tester
        .widget<IdeHover>(
          find.ancestor(of: find.text(name), matching: find.byType(IdeHover)),
        )
        .message;
    expect(tip('file-link'), contains('Symbolic link'));
    expect(tip('file-link'), contains('/tmp/real.txt'));
    expect(tip('linkdir'), contains('/tmp/sub'));
    expect(tip('gone'), contains('Broken symbolic link'));
    expect(tip('gone'), contains('missing'));
    expect(tip('plain.txt'), isNot(contains('Symbolic link')));

    await tester.tap(find.text('linkdir'));
    await tester.pumpAndSettle();
    expect(find.text('inside.txt'), findsOneWidget);
  });
}
