import 'package:bao_editor/monaco/flutter/editor_document_model.dart';
import 'package:bao_editor/monaco/flutter/editor_surface.dart';
import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';
import 'package:baocode/ide/ide_code_editor.dart';
import 'package:baocode/ide/ide_explorer.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/lsp/lsp_protocol.dart';
import 'package:baocode/ide/search/text_search.dart';
import 'package:baocode/ide/services/configuration.dart';
import 'package:baocode/ide/services/layout.dart';
import 'package:baocode/ide/services/todo_tree.dart';
import 'package:baocode/ide/todo_tree/ide_todo_tree_view.dart';
import 'package:baocode/ide/todo_tree/todo_tag.dart';
import 'package:baocode/ide/todo_tree/todo_tree_controller.dart';
import 'package:baocode/ide/workbench/actions.dart';
import 'package:baocode/ide/workbench/context_keys.dart';
import 'package:baocode/ide/workbench/contributions/todo_tree.dart';
import 'package:baocode/ide/workbench/services.dart';
import 'package:baocode/ide/workbench/storage.dart';
import 'package:baocode/ide/workbench/views.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../workbench/fake_files.dart';
import '../workbench/services/fake_host.dart';

void main() {
  group('IdeTodoTreeView widget', () {
    testWidgets(
      'renders grouped tree, switches grouping, jumps on tap, edits custom tags',
      (tester) async {
        final controller = TodoTreeController(
          engine: (root, query) => Stream.fromIterable(const [
            IdeFileMatches('/repo/lib/foo.dart', [
              IdeTextMatch(2, 0, 7, '  // TODO: first task'),
              IdeTextMatch(9, 0, 8, '  // FIXME: fix crash'),
            ]),
            IdeFileMatches('/repo/lib/bar.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: second task'),
            ]),
            IdeTextSearchComplete(limitHit: false),
          ]),
        );
        addTearDown(controller.dispose);

        final opened = <(String, LspRange, bool)>[];
        List<String>? updatedTags;
        var resetCalled = false;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                height: 500,
                child: IdeTodoTreeView(
                  controller: controller,
                  root: '/repo',
                  onOpen: (path, range, {required focusEditor}) async {
                    opened.add((path, range, focusEditor));
                  },
                  onUpdateTags: (tags) {
                    updatedTags = tags;
                    controller.setTags(tags);
                  },
                  onResetTags: () {
                    resetCalled = true;
                    controller.setTags(defaultTodoTags);
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Default: grouped by file with per-group counts.
        expect(find.text('Todo Tree'), findsOneWidget);
        expect(find.textContaining('foo.dart'), findsOneWidget);
        expect(find.textContaining('bar.dart'), findsOneWidget);
        expect(find.text('first task'), findsOneWidget);
        expect(find.text('fix crash'), findsOneWidget);
        expect(find.text('second task'), findsOneWidget);

        // Click an item -> jumps to exact file, line (0-based 2), and tag column (5..9).
        await tester.tap(find.text('first task'));
        await tester.pump();
        expect(opened, hasLength(1));
        expect(opened.first.$1, '/repo/lib/foo.dart');
        expect(opened.first.$2.start, const LspPosition(2, 5));
        expect(opened.first.$2.end, const LspPosition(2, 9));
        expect(opened.first.$3, isFalse);

        // Toggle grouping to By Tag.
        await tester.tap(find.byKey(const ValueKey('todoTree.toggleGroup')));
        await tester.pump();
        expect(controller.groupMode, TodoGroupMode.byTag);
        expect(find.text('foo.dart:3'), findsOneWidget);
        expect(find.text('bar.dart:1'), findsOneWidget);

        // Open inline custom tag editor, apply custom tags, and reset.
        await tester.tap(find.byKey(const ValueKey('todoTree.configureTags')));
        await tester.pump();
        final tagFields = find.byType(EditableText);
        await tester.enterText(tagFields.last, 'TODO, PERF');
        await tester.tap(find.byKey(const ValueKey('todoTree.applyTags')));
        await tester.pumpAndSettle();
        expect(updatedTags, ['TODO', 'PERF']);

        await tester.tap(find.byKey(const ValueKey('todoTree.configureTags')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('todoTree.resetTags')));
        await tester.pumpAndSettle();
        expect(resetCalled, isTrue);
        expect(controller.tags, defaultTodoTags);
      },
    );

    testWidgets(
      'file group context menu ignores single file or parent subdirectory and shows excluded empty hint',
      (tester) async {
        final controller = TodoTreeController(
          engine: (root, query) => Stream.fromIterable(const [
            IdeFileMatches('/repo/root_file.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: root task'),
            ]),
            IdeFileMatches('/repo/dist/a.js', [
              IdeTextMatch(0, 0, 7, '// TODO: dist a'),
            ]),
            IdeFileMatches('/repo/dist/b.js', [
              IdeTextMatch(0, 0, 7, '// TODO: dist b'),
            ]),
            IdeTextSearchComplete(limitHit: false),
          ]),
        )..setVisible(true);
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                height: 500,
                child: IdeTodoTreeView(
                  controller: controller,
                  root: '/repo',
                  onOpen: (path, range, {required focusEditor}) async {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Right-click file in subdirectory -> offers both file ignore and folder ignore.
        await tester.tap(
          find.textContaining('a.js'),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('Ignore in Todo Tree'), findsOneWidget);
        expect(find.text("Ignore Folder 'dist' in Todo Tree"), findsOneWidget);

        // Ignore single file `dist/a.js`: removes only a.js, keeps b.js.
        await tester.tap(find.text('Ignore in Todo Tree'));
        await tester.pumpAndSettle();
        expect(controller.excludes, ['dist/a.js']);
        expect(find.text('dist a'), findsNothing);
        expect(find.text('dist b'), findsOneWidget);

        // Right-click `b.js` -> ignore folder `dist`: removes b.js as well.
        await tester.tap(
          find.textContaining('b.js'),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text("Ignore Folder 'dist' in Todo Tree"));
        await tester.pumpAndSettle();
        expect(controller.excludes, ['dist/a.js', 'dist/']);
        expect(find.text('dist b'), findsNothing);
        expect(find.text('root task'), findsOneWidget);

        // Right-click file directly at workspace root -> no "Ignore Folder" option.
        await tester.tap(
          find.textContaining('root_file.dart'),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('Ignore in Todo Tree'), findsOneWidget);
        expect(find.textContaining('Ignore Folder'), findsNothing);

        // Ignoring the last remaining file shows the excluded empty hint.
        await tester.tap(find.text('Ignore in Todo Tree'));
        await tester.pumpAndSettle();
        expect(
          find.text('No TODO comments found (some items are ignored).'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'IdeExplorer context menu toggles Ignore/Include in Todo Tree for folders and files and omits it when unwired',
      (tester) async {
        final files = TreeFiles({
          inRoot('dist/bundle.js'): '// TODO: dist',
          inRoot('lib/app.dart'): '// TODO: app',
          inRoot('README.md'): '// TODO: readme',
        });
        final explorer = IdeExplorerController(
          files: files,
          root: testRoot,
          watch: (_) => const Stream.empty(),
          paths: p.posix,
          compactFolders: false,
        );
        final todoController = TodoTreeController(root: testRoot);
        addTearDown(() {
          explorer.dispose();
          todoController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 400,
                child: IdeExplorer(
                  controller: explorer,
                  onOpen: (_, _) {},
                  isTodoExcluded: todoController.hasExclude,
                  onToggleTodoExclude: todoController.toggleExclude,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Folder toggle: Ignore -> Include -> Ignore.
        await tester.tap(find.text('dist'), buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(find.text('Ignore in Todo Tree'), findsOneWidget);
        await tester.tap(find.text('Ignore in Todo Tree'));
        await tester.pumpAndSettle();
        expect(todoController.excludes, ['dist/']);

        await tester.tap(find.text('dist'), buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(find.text('Include in Todo Tree'), findsOneWidget);
        await tester.tap(find.text('Include in Todo Tree'));
        await tester.pumpAndSettle();
        expect(todoController.excludes, isEmpty);

        // File toggle: Ignore -> Include.
        await tester.tap(
          find.text('README.md'),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('Ignore in Todo Tree'), findsOneWidget);
        await tester.tap(find.text('Ignore in Todo Tree'));
        await tester.pumpAndSettle();
        expect(todoController.excludes, ['README.md']);

        await tester.tap(
          find.text('README.md'),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('Include in Todo Tree'), findsOneWidget);
        await tester.tap(find.text('Include in Todo Tree'));
        await tester.pumpAndSettle();
        expect(todoController.excludes, isEmpty);

        // Unwired IdeExplorer (e.g. Chat side panel) shows no Todo Tree menu item.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 400,
                child: IdeExplorer(controller: explorer, onOpen: (_, _) {}),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('dist'), buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(find.text('Ignore in Todo Tree'), findsNothing);
        expect(find.text('Include in Todo Tree'), findsNothing);
      },
    );
  });

  group('Editor inline comment tag highlights', () {
    testWidgets(
      'IdeCodeEditor passes Todo comment tag decorations to EditorSurface',
      (tester) async {
        const code =
            '// TODO: refactor\nfinal todoCount = 1;\n// PERF: cache\n';
        final editorController = EditorSurfaceController(
          document: EditorDocumentModel(code),
        );
        addTearDown(editorController.dispose);

        Widget buildEditor(List<String> tags) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 300,
              child: IdeCodeEditor(
                controller: editorController,
                path: '/repo/sample.dart',
                todoTags: tags,
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildEditor(defaultTodoTags));
        await tester.pump();

        var surface = tester.widget<EditorSurface>(find.byType(EditorSurface));
        expect(surface.decorations, hasLength(1));
        expect(
          code.substring(
            surface.decorations.first.start,
            surface.decorations.first.end,
          ),
          'TODO',
        );

        // Custom tag highlights immediately when tag list updates.
        await tester.pumpWidget(buildEditor(const ['TODO', 'PERF']));
        await tester.pump();

        surface = tester.widget<EditorSurface>(find.byType(EditorSurface));
        expect(surface.decorations, hasLength(2));
        expect(
          code.substring(
            surface.decorations[1].start,
            surface.decorations[1].end,
          ),
          'PERF',
        );
      },
    );
  });

  group('TodoTreeService & TodoTreeContribution', () {
    test(
      'lazy-scans on show, persists groupMode, and syncs config tags',
      () async {
        var scans = 0;
        final workspace = IdeWorkspace(
          testRoot,
          files: TreeFiles({inRoot('a.dart'): '// TODO: check'}),
        );
        final host = FakeWorkbenchHost();
        final layout = LayoutService(host: host, layout: () => workspace.layout)
          ..attach(workspace.layout);
        final config = ConfigurationService(settings: () => null);
        var storageChanges = 0;
        final storage = WorkbenchStorage(onChanged: () => storageChanges++);
        final service = TodoTreeService(
          host: host,
          layout: layout,
          config: config,
          workspace: () => workspace,
          textSearch: () => (root, query) {
            scans++;
            return Stream.value(const IdeTextSearchComplete(limitHit: false));
          },
          storage: storage,
        );
        storage.register(service);

        final services = WorkbenchServices()
          ..add(ActionRegistry())
          ..add(ContextKeyService())
          ..add(layout)
          ..add(config)
          ..add(service);
        final contribution = TodoTreeContribution(services);
        addTearDown(() {
          contribution.dispose();
          services.dispose();
          workspace.dispose();
        });

        // Idle while Explorer is active.
        expect(scans, 0);
        expect(
          services.get<ContextKeyService>().getValue('todoTreeVisible'),
          isFalse,
        );

        // Opening Todo Tree triggers lazy scan.
        layout.showView(IdeSideView.todoTree);
        expect(scans, 1);
        expect(
          services.get<ContextKeyService>().getValue('todoTreeVisible'),
          isTrue,
        );

        // Switching group mode via command persists to view state.
        services
            .get<ActionRegistry>()
            .byId('todoTree.groupByTag')!
            .run(services, null);
        expect(service.controller.groupMode, TodoGroupMode.byTag);
        expect(storageChanges, greaterThan(0));

        final saved = <String, Object?>{};
        service.saveState(saved);
        expect(saved['todoTree'], {'groupMode': 'byTag'});

        // Custom tags flow through ConfigurationService.
        service.setTags(const ['TODO', 'REVIEW']);
        expect(config.todoTags, ['TODO', 'REVIEW']);
        expect(service.controller.tags, ['TODO', 'REVIEW']);
        expect(scans, 2);
        await Future<void>.delayed(Duration.zero);
        expect(service.controller.scanning, isFalse);

        // Toggling folder and file ignores persists via WorkbenchStorageParticipant
        // without triggering a redundant rescan while idle.
        final changesBeforeToggle = storageChanges;
        service.togglePathExcluded(inRoot('dist'), isDirectory: true);
        service.togglePathExcluded(inRoot('src/gen.dart'), isDirectory: false);
        expect(
          service.isPathExcluded(inRoot('dist'), isDirectory: true),
          isTrue,
        );
        expect(
          service.isPathExcluded(inRoot('src/gen.dart'), isDirectory: false),
          isTrue,
        );
        expect(storageChanges, greaterThan(changesBeforeToggle));
        expect(scans, 2);

        final persisted = <String, Object?>{};
        service.saveState(persisted);
        expect(persisted['todoTree'], {
          'groupMode': 'byTag',
          'excludes': ['dist/', 'src/gen.dart'],
        });

        // Restoring persisted state does not spuriously mark storage dirty.
        final changesBeforeRestore = storageChanges;
        service.restoreState(persisted);
        expect(storageChanges, changesBeforeRestore);
        expect(service.controller.excludes, ['dist/', 'src/gen.dart']);

        // Un-ignoring folder triggers rescan when visible and updates storage.
        service.togglePathExcluded(inRoot('dist'), isDirectory: true);
        expect(
          service.isPathExcluded(inRoot('dist'), isDirectory: true),
          isFalse,
        );
        expect(scans, 3);
      },
    );

    test(
      'empty-window open files and documentsChanged respect ignored files',
      () async {
        final files = TreeFiles({
          inRoot('lib/app.dart'): '// TODO: visible open doc\n',
          inRoot('dist/bundle.js'): '// TODO: ignored open doc\n',
        });
        final workspace = IdeWorkspace('', hasFolder: false, files: files);
        final host = FakeWorkbenchHost();
        final layout = LayoutService(host: host, layout: () => workspace.layout)
          ..attach(workspace.layout);
        final config = ConfigurationService(settings: () => null);
        final storage = WorkbenchStorage();
        final service = TodoTreeService(
          host: host,
          layout: layout,
          config: config,
          workspace: () => workspace,
          textSearch: () => ideSearchText,
          storage: storage,
        );
        addTearDown(() {
          service.dispose();
          layout.dispose();
          config.dispose();
          workspace.dispose();
        });

        await workspace.open(inRoot('lib/app.dart'));
        await workspace.open(inRoot('dist/bundle.js'));
        service.togglePathExcluded(
          inRoot('dist/bundle.js'),
          isDirectory: false,
        );

        layout.showView(IdeSideView.todoTree);
        service.refresh();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(service.controller.itemsByFile.keys, [inRoot('lib/app.dart')]);

        // Editing the ignored open document must not pull it into Todo Tree.
        service.documentsChanged();
        workspace.edit(inRoot('dist/bundle.js'), '// FIXME: still ignored\n');
        service.documentsChanged();
        await Future<void>.delayed(const Duration(milliseconds: 350));

        expect(service.controller.itemsByFile.keys, [inRoot('lib/app.dart')]);
      },
    );

    test('scans un-starred multiline comments in empty-window open files and skips untouched open documents on documentsChanged', () async {
      final files = TreeFiles({
        inRoot('a.dart'):
            'void f() {}\n/*\n * prose line\n   TODO: open block\n*/\n',
        inRoot('b.dart'): 'void g() {}\n/*\n * FIXME: untouched\n */\n',
        inRoot('c.py'): 'def f():\n    """\n    Some prose line\n    BUG: after prose\n    """\n',
      });
      final workspace = IdeWorkspace('', hasFolder: false, files: files);
      final host = FakeWorkbenchHost();
      final layout = LayoutService(host: host, layout: () => workspace.layout)
        ..attach(workspace.layout);
      final config = ConfigurationService(settings: () => null);
      final storage = WorkbenchStorage();
      final service = TodoTreeService(
        host: host,
        layout: layout,
        config: config,
        workspace: () => workspace,
        textSearch: () => ideSearchText,
        storage: storage,
      );
      addTearDown(() {
        service.dispose();
        layout.dispose();
        workspace.dispose();
      });

      await workspace.open(inRoot('a.dart'));
      await workspace.open(inRoot('b.dart'));
      await workspace.open(inRoot('c.py'));

      // Empty-window scan finds starred and un-starred continuations after code/prose.
      layout.showView(IdeSideView.todoTree);
      service.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(service.controller.totalCount, 3);
      expect(
        service.controller.itemsByFile[inRoot('a.dart')]?.single.text,
        'open block',
      );
      expect(
        service.controller.itemsByFile[inRoot('b.dart')]?.single.text,
        'untouched',
      );
      expect(
        service.controller.itemsByFile[inRoot('c.py')]?.single.text,
        'after prose',
      );

      // Prime tracked snapshots, then edit only a.dart.
      service.documentsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      var notifications = 0;
      service.controller.addListener(() => notifications++);

      // Calling documentsChanged with no snapshot changes does nothing.
      service.documentsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(notifications, 0);

      // Editing only a.dart refreshes a.dart without disturbing b.dart.
      workspace.edit(inRoot('a.dart'), '/*\n  TODO: edited block\n*/\n');
      service.documentsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(notifications, greaterThan(0));
      expect(
        service.controller.itemsByFile[inRoot('a.dart')]?.single.text,
        'edited block',
      );
      expect(
        service.controller.itemsByFile[inRoot('b.dart')]?.single.text,
        'untouched',
      );
    });
  });
}
