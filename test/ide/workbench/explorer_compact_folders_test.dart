import 'dart:async';

import 'package:baocode/ide/explorer_compact_folders.dart';
import 'package:baocode/ide/explorer_excludes.dart';
import 'package:baocode/ide/ide_explorer.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fake_files.dart';

/// Compact folders (`explorer.compactFolders`): single-child folder chains are
/// compressed into one row (`java/com/example`), split/merged live, and each
/// segment supports targeted selection, context menu, create, rename and
/// keyboard navigation.
void main() {
  tearDown(() => ExplorerCompactFolders.on.value = true);

  group('ExplorerCompactFolders setting', () {
    test('parses, writes and toggles', () {
      expect(ExplorerCompactFolders.parse(null), isTrue);
      expect(ExplorerCompactFolders.parse(true), isTrue);
      expect(ExplorerCompactFolders.parse('false'), isTrue);
      expect(ExplorerCompactFolders.parse(false), isFalse);
      expect(ExplorerCompactFolders.setting(true), isNull);
      expect(ExplorerCompactFolders.setting(false), isFalse);

      ExplorerCompactFolders.on.value = true;
      ExplorerCompactFolders.toggle();
      expect(ExplorerCompactFolders.on.value, isFalse);
      ExplorerCompactFolders.toggle();
      expect(ExplorerCompactFolders.on.value, isTrue);
    });
  });

  group('IdeExplorerController compaction', () {
    Future<IdeExplorerController> makeController(
      Map<String, String> files, {
      IdeExplorerExcludes excludes = IdeExplorerExcludes.none,
      bool? compactFolders,
      List<String> roots = const [],
      Stream<void> Function(String directory)? watch,
    }) async {
      final explorer = IdeExplorerController(
        root: testRoot,
        files: TreeFiles({
          for (final MapEntry(:key, :value) in files.entries)
            inRoot(key): value,
        }),
        paths: p.posix,
        excludes: excludes,
        compactFolders: compactFolders,
        roots: [for (final r in roots) inRoot(r)],
        watch: watch ?? (_) => const Stream.empty(),
      );
      addTearDown(explorer.dispose);
      await Future<void>.delayed(Duration.zero);
      return explorer;
    }

    test('compresses single-child folder chains when expanded and stops at '
        'branches', () async {
      final explorer = await makeController({
        'src/main/java/com/example/App.java': 'class App {}',
        'src/main/resources/app.yml': 'port: 8080',
        'README.md': 'hi',
      });

      // Initially only the root is loaded; src is not expanded yet.
      expect(
        [for (final r in explorer.rows) (r.name, r.depth)],
        [('src', 0), ('README.md', 0)],
      );

      // Expanding src compacts src/main and stops where java and resources
      // branch.
      await explorer.expand(inRoot('src'));
      expect(
        [for (final r in explorer.rows) (r.name, r.depth, r.expanded)],
        [
          ('src/main', 0, true),
          ('java', 1, false),
          ('resources', 1, false),
          ('README.md', 0, false),
        ],
      );
      final srcMain = explorer.rows.first;
      expect(srcMain.isCompacted, isTrue);
      expect(srcMain.path, inRoot('src/main'));
      expect(srcMain.topPath, inRoot('src'));
      expect([for (final s in srcMain.segments) s.name], ['src', 'main']);

      // Expanding java compacts java/com/example and shows App.java beneath it.
      await explorer.expand(inRoot('src/main/java'));
      expect(
        [for (final r in explorer.rows) (r.name, r.depth, r.expanded)],
        [
          ('src/main', 0, true),
          ('java/com/example', 1, true),
          ('App.java', 2, false),
          ('resources', 1, false),
          ('README.md', 0, false),
        ],
      );
    });

    test('collapsing keeps the compacted label and re-expanding restores '
        'children', () async {
      final explorer = await makeController({
        'java/com/example/App.java': 'class App {}',
      });
      await explorer.expand(inRoot('java'));
      expect(
        [for (final r in explorer.rows) r.name],
        ['java/com/example', 'App.java'],
      );

      explorer.collapse(inRoot('java/com/example'));
      expect(
        [for (final r in explorer.rows) (r.name, r.expanded)],
        [('java/com/example', false)],
      );

      await explorer.expand(inRoot('java/com/example'));
      expect(
        [for (final r in explorer.rows) (r.name, r.expanded)],
        [('java/com/example', true), ('App.java', false)],
      );
    });

    test(
      'toggling compactFolders expands and re-compacts immediately',
      () async {
        final explorer = await makeController({
          'java/com/example/App.java': 'class App {}',
        });
        await explorer.expand(inRoot('java'));
        expect(
          [for (final r in explorer.rows) (r.name, r.depth)],
          [('java/com/example', 0), ('App.java', 1)],
        );

        ExplorerCompactFolders.on.value = false;
        expect(
          [for (final r in explorer.rows) (r.name, r.depth)],
          [('java', 0), ('com', 1), ('example', 2), ('App.java', 3)],
        );

        ExplorerCompactFolders.on.value = true;
        expect(
          [for (final r in explorer.rows) (r.name, r.depth)],
          [('java/com/example', 0), ('App.java', 1)],
        );
      },
    );

    test(
      'respects explorer.exclude when checking single child folder',
      () async {
        final explorer = await makeController({
          'java/.DS_Store': '',
          'java/com/example/App.java': 'class App {}',
        }, excludes: const IdeExplorerExcludes(['.DS_Store']));
        await explorer.expand(inRoot('java'));
        expect(
          [for (final r in explorer.rows) (r.name, r.depth)],
          [('java/com/example', 0), ('App.java', 1)],
        );
      },
    );

    test(
      'reveal compacts ancestor single-child folders and selects target',
      () async {
        final explorer = await makeController({
          'java/com/example/App.java': 'class App {}',
        });
        await explorer.reveal(inRoot('java/com/example/App.java'));
        expect(
          [for (final r in explorer.rows) (r.name, r.depth)],
          [('java/com/example', 0), ('App.java', 1)],
        );
        expect(explorer.selected, inRoot('java/com/example/App.java'));
      },
    );

    test('splits and re-merges live when files are added or removed via '
        'watcher', () async {
      const settle = Duration(milliseconds: 300);
      final files = TreeFiles({
        inRoot('java/com/example/App.java'): 'class App {}',
      });
      final watches = <String, StreamController<void>>{};
      final explorer = IdeExplorerController(
        root: testRoot,
        files: files,
        paths: p.posix,
        watch: (directory) =>
            (watches[directory] = StreamController<void>()).stream,
      );
      addTearDown(explorer.dispose);
      await Future<void>.delayed(Duration.zero);

      await explorer.expand(inRoot('java'));
      expect(
        [for (final r in explorer.rows) r.name],
        ['java/com/example', 'App.java'],
      );

      // Adding a sibling file inside java/com splits the chain there.
      files.contents[inRoot('java/com/note.txt')] = 'hi';
      watches[inRoot('java/com')]!.add(null);
      await Future<void>.delayed(settle);
      expect(
        [for (final r in explorer.rows) (r.name, r.depth)],
        [('java/com', 0), ('example', 1), ('App.java', 2), ('note.txt', 1)],
      );

      // Removing that sibling merges the chain back.
      files.contents.remove(inRoot('java/com/note.txt'));
      watches[inRoot('java/com')]!.add(null);
      await Future<void>.delayed(settle);
      expect(
        [for (final r in explorer.rows) (r.name, r.depth)],
        [('java/com/example', 0), ('App.java', 1)],
      );
    });

    test('does not compact multi-root workspace root rows', () async {
      final explorer = await makeController(
        {'app/src/main/App.java': 'class App {}'},
        roots: ['app'],
      );
      await explorer.expand(inRoot('app/src'));
      expect(
        [for (final r in explorer.rows) (r.name, r.depth, r.isRoot)],
        [('app', 0, true), ('src/main', 1, false), ('App.java', 2, false)],
      );
    });
  });

  group('IdeExplorer compacted UI interactions', () {
    const javaFiles = {
      'src/main/java/com/example/App.java': 'class App {}',
      'src/main/resources/app.yml': 'port: 8080',
    };

    IdeExplorerController controllerOf(WidgetTester tester) =>
        tester.widget<IdeExplorer>(find.byType(IdeExplorer)).controller;

    TreeFiles filesOf(WidgetTester tester) =>
        controllerOf(tester).files as TreeFiles;

    Finder explorerRow(String text) => find.descendant(
      of: find.byType(IdeExplorer),
      matching: find.text(text),
    );

    /// Returns the global position of the middle of [segmentName] inside a
    /// compacted row whose full label is [fullLabel].
    Offset segmentCenter(
      WidgetTester tester,
      String fullLabel,
      String segmentName,
    ) {
      final finder = explorerRow(fullLabel);
      expect(finder, findsOneWidget);
      final render = tester.renderObject(finder) as RenderParagraph;
      final start = fullLabel.indexOf(segmentName);
      expect(start, isNonNegative);
      final left = render
          .getOffsetForCaret(TextPosition(offset: start), Rect.zero)
          .dx;
      final right = render
          .getOffsetForCaret(
            TextPosition(offset: start + segmentName.length),
            Rect.zero,
          )
          .dx;
      return render.localToGlobal(
        Offset((left + right) / 2, render.size.height / 2),
      );
    }

    Future<void> typeInInput(WidgetTester tester, String text) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(IdeInputBox),
          matching: find.byType(EditableText),
        ),
        text,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('clicking an intermediate segment selects it without '
        'collapsing, and F2 renames only that segment', (tester) async {
      await pumpWorkbench(tester, javaFiles);
      await tester.pumpAndSettle();

      // Expand src -> src/main, then java -> java/com/example.
      await tester.tap(
        find.descendant(
          of: find.byType(IdeExplorer),
          matching: find.text('src'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('src/main'), findsOneWidget);
      expect(controllerOf(tester).selected, inRoot('src/main'));

      await tester.tap(
        find.descendant(
          of: find.byType(IdeExplorer),
          matching: find.text('java'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('java/com/example'), findsOneWidget);
      expect(find.text('App.java'), findsOneWidget);

      // Click intermediate segment "com": selects it without collapsing.
      await tester.tapAt(segmentCenter(tester, 'java/com/example', 'com'));
      await tester.pumpAndSettle();
      expect(controllerOf(tester).selected, inRoot('src/main/java/com'));
      expect(find.text('App.java'), findsOneWidget);

      // F2 renames only "com" to "org", keeping "java/" and "/example" shown.
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(IdeInputBox),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.controller.text, 'com');
      expect(find.text('java/'), findsOneWidget);
      expect(find.text('/example'), findsOneWidget);

      await typeInInput(tester, 'org');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        filesOf(tester).contents
            .containsKey(inRoot('src/main/java/org/example/App.java')),
        isTrue,
      );
      expect(find.text('java/org/example'), findsOneWidget);
      expect(find.text('App.java'), findsOneWidget);
    });

    testWidgets('right-clicking an intermediate segment -> New File splits '
        'the chain and creates inside that segment', (tester) async {
      await pumpWorkbench(tester, javaFiles);
      await tester.pumpAndSettle();

      await controllerOf(tester).expand(inRoot('src'));
      await controllerOf(tester).expand(inRoot('src/main/java'));
      await tester.pumpAndSettle();
      expect(find.text('java/com/example'), findsOneWidget);

      // Right-click on "com" segment -> New File...
      await tester.tapAt(
        segmentCenter(tester, 'java/com/example', 'com'),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('New File...'));
      await tester.pumpAndSettle();

      // The chain temporarily splits at java/com so the input sits under it.
      expect(find.text('java/com'), findsOneWidget);
      expect(find.text('example'), findsOneWidget);
      expect(find.byType(IdeInputBox), findsOneWidget);

      // Escaping cancels and re-merges java/com/example.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('java/com/example'), findsOneWidget);

      // Creating a file inside "com" permanently splits java/com.
      await tester.tapAt(
        segmentCenter(tester, 'java/com/example', 'com'),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('New File...'));
      await tester.pumpAndSettle();
      await typeInInput(tester, 'hello.txt');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        filesOf(tester).contents
            .containsKey(inRoot('src/main/java/com/hello.txt')),
        isTrue,
      );
      expect(explorerRow('java/com'), findsOneWidget);
      expect(explorerRow('hello.txt'), findsOneWidget);
    });

    testWidgets('Left arrow navigates from compacted child back to compacted '
        'parent, and Delete names only the targeted segment', (tester) async {
      await pumpWorkbench(tester, javaFiles);
      await tester.pumpAndSettle();

      await controllerOf(tester).expand(inRoot('src'));
      await controllerOf(tester).expand(inRoot('src/main/java'));
      await tester.pumpAndSettle();

      // Focus App.java, then press Left -> jumps to java/com/example.
      await tester.tap(explorerRow('App.java'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
        controllerOf(tester).selected,
        inRoot('src/main/java/com/example'),
      );

      // Press Left again -> collapses java/com/example.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(explorerRow('App.java'), findsNothing);

      // Press Left once more -> jumps to parent compacted row src/main.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(controllerOf(tester).selected, inRoot('src/main'));

      // Delete on src/main asks about 'main', not 'src/main'.
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(
        find.text(
          "Are you sure you want to permanently delete 'main' and its "
          'contents?',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
  });
}
