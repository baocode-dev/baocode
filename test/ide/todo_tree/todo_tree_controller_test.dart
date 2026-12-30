import 'dart:async';
import 'dart:io';

import 'package:baocode/ide/search/text_search.dart';
import 'package:baocode/ide/todo_tree/todo_tag.dart';
import 'package:baocode/ide/todo_tree/todo_tree_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  group('TodoTreeController filesystem scan', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('baocode_todo_tree_');
    });

    tearDown(() async {
      if (temp.existsSync()) {
        await temp.delete(recursive: true);
      }
    });

    Future<File> writeFile(String relative, String content) async {
      final file = File(p.join(temp.path, relative));
      await file.parent.create(recursive: true);
      return file.writeAsString(content);
    }

    test('scans comments, respects .gitignore, excludes node_modules/.git/.dart_tool', () async {
      await writeFile('.gitignore', 'ignored_dir/\n*.gen.dart\n');
      await writeFile('lib/app.dart', '''
// TODO: wire settings
final todoCount = 1;
const url = "https://todo.example.com";
void run() {
  // FIXME(alice): avoid race
}
''');
      await writeFile('scripts/deploy.sh', '# BUG: check exit code\n');
      await writeFile('ignored_dir/skip.dart', '// TODO: should be ignored\n');
      await writeFile('lib/model.gen.dart', '// FIXME: generated ignored\n');
      await writeFile('node_modules/pkg/index.js', '// TODO: third party\n');
      await writeFile('.git/hooks/pre-commit', '# TODO: git internal\n');
      await writeFile('.dart_tool/cache.dart', '// TODO: build cache\n');

      final controller = TodoTreeController(engine: ideSearchText);
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(controller.totalCount, 3);
      expect(controller.fileCount, 2);

      // By file grouping.
      final byFileGroups = controller.rows
          .whereType<TodoTreeGroupRow>()
          .toList();
      expect(byFileGroups.map((g) => g.label), ['app.dart', 'deploy.sh']);
      expect(byFileGroups.map((g) => g.count), [2, 1]);

      // By tag grouping preserves configured tag order.
      controller.groupMode = TodoGroupMode.byTag;
      final byTagGroups = controller.rows
          .whereType<TodoTreeGroupRow>()
          .toList();
      expect(byTagGroups.map((g) => g.tag), ['TODO', 'FIXME', 'BUG']);
      expect(byTagGroups.map((g) => g.count), [1, 1, 1]);

      // Filter narrows rows cleanly.
      controller.filter = 'alice';
      expect(controller.visibleItemCount, 1);
      expect(controller.visibleGroupCount, 1);

      // Collapse / expand all.
      controller.filter = '';
      controller.collapseAll();
      expect(controller.anyExpanded, isFalse);
      expect(controller.rows.whereType<TodoTreeItemRow>(), isEmpty);
      controller.expandAll();
      expect(controller.anyExpanded, isTrue);
      expect(controller.rows.whereType<TodoTreeItemRow>(), hasLength(3));
    });

    test('full scan matches un-starred multiline block comments and docstrings and filters pseudo-match code lines', () async {
      await writeFile('lib/block.dart', '''
/*
  TODO: inside un-starred block
  todo: lowercase inside block
*/
void main() {
  TODO = 1;
  final note = 2;
  // Note that prose should not match.
}
''');
      await writeFile('scripts/doc.py', '''
"""
FIXME: inside python docstring
"""
BUG = "not a comment"
''');
      await writeFile('lib/fake.dart', '''
void noop() {
  TODO = 42;
  note:
  return;
}
''');

      final controller = TodoTreeController(
        engine: ideSearchText,
        read: (path) => File(path).readAsString(),
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(controller.totalCount, 3);
      expect(controller.fileCount, 2);

      final blockItems =
          controller.itemsByFile[p.join(temp.path, 'lib/block.dart')];
      expect(blockItems, isNotNull);
      expect(blockItems!.map((i) => (i.tag, i.line, i.text)).toList(), [
        ('TODO', 1, 'inside un-starred block'),
        ('TODO', 2, 'lowercase inside block'),
      ]);

      final pyItems =
          controller.itemsByFile[p.join(temp.path, 'scripts/doc.py')];
      expect(pyItems, isNotNull);
      expect(pyItems!.map((i) => (i.tag, i.line, i.text)).toList(), [
        ('FIXME', 1, 'inside python docstring'),
      ]);

      // Pseudo-match code file has zero verified matches.
      expect(
        controller.itemsByFile.containsKey(p.join(temp.path, 'lib/fake.dart')),
        isFalse,
      );
    });

    test('full scan matches starred and un-starred continuation lines after leading code and prose', () async {
      await writeFile('lib/starred.dart', '''
void f() {}
/*
 * TODO: starred continuation
 */
''');
      await writeFile('scripts/after_prose.py', '''
def f():
    """
    Some prose line
    FIXME: after prose
    """
''');
      await writeFile('lib/unstarred_after_prose.dart', '''
void g() {}
/*
 * prose line
   TODO: unstarred after prose
 */
''');

      final controller = TodoTreeController(
        engine: ideSearchText,
        read: (path) => File(path).readAsString(),
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(controller.totalCount, 3);
      expect(controller.fileCount, 3);
      expect(
        controller
            .itemsByFile[p.join(temp.path, 'lib/starred.dart')]
            ?.single
            .text,
        'starred continuation',
      );
      expect(
        controller
            .itemsByFile[p.join(temp.path, 'scripts/after_prose.py')]
            ?.single
            .text,
        'after prose',
      );
      expect(
        controller
            .itemsByFile[p.join(temp.path, 'lib/unstarred_after_prose.dart')]
            ?.single
            .text,
        'unstarred after prose',
      );
    });
  });

  group('TodoTreeController lifecycle, cancellation, and live refresh', () {
    test('stays idle when hidden and scans lazily when shown', () {
      var scans = 0;
      final controller = TodoTreeController(
        engine: (root, query) {
          scans++;
          return Stream.value(const IdeTextSearchComplete(limitHit: false));
        },
      );
      addTearDown(controller.dispose);

      controller.setScope('/proj');
      expect(scans, 0);
      expect(controller.hasScanned, isFalse);

      controller.setVisible(true);
      expect(scans, 1);
      expect(controller.hasScanned, isTrue);
    });

    test(
      'cancels in-flight scan when scope changes and ignores stale results',
      () async {
        final firstStream = StreamController<Object>();
        final secondStream = StreamController<Object>();
        var call = 0;
        var firstCancelled = false;
        firstStream.onCancel = () => firstCancelled = true;

        final controller = TodoTreeController(
          engine: (root, query) {
            call++;
            return call == 1 ? firstStream.stream : secondStream.stream;
          },
        );
        addTearDown(() async {
          controller.dispose();
          await firstStream.close();
          await secondStream.close();
        });

        controller.setVisible(true);
        controller.setScope('/proj-a');
        expect(controller.scanning, isTrue);

        controller.setScope('/proj-b');
        expect(firstCancelled, isTrue);

        // Stale event from cancelled stream is ignored; only proj-b counts.
        secondStream.add(
          const IdeFileMatches('/proj-b/main.dart', [
            IdeTextMatch(0, 0, 7, '// TODO: fresh'),
          ]),
        );
        secondStream.add(const IdeTextSearchComplete(limitHit: false));
        await _waitUntil(() => !controller.scanning);

        expect(controller.totalCount, 1);
        expect(controller.itemsByFile.keys, ['/proj-b/main.dart']);
      },
    );

    test(
      'debounces incremental refreshFiles on save/edit and directory watch',
      () async {
        final files = <String, String>{'/proj/a.dart': '// TODO: initial\n'};
        final watchStreams = <String, StreamController<void>>{};
        var scans = 0;

        final controller = TodoTreeController(
          engine: (root, query) {
            scans++;
            final regex = query.toRegExp();
            final events = <Object>[
              for (final MapEntry(:key, :value) in files.entries)
                if (ideMatchLines(value, regex).isNotEmpty)
                  IdeFileMatches(key, ideMatchLines(value, regex)),
              const IdeTextSearchComplete(limitHit: false),
            ];
            return Stream.fromIterable(events);
          },
          read: (path) async => files[path] ?? '',
          watch: (dir) =>
              (watchStreams[dir] ??= StreamController<void>.broadcast()).stream,
          refreshDebounce: const Duration(milliseconds: 20),
          watchDebounce: const Duration(milliseconds: 30),
        );
        addTearDown(() async {
          controller.dispose();
          for (final c in watchStreams.values) {
            await c.close();
          }
        });

        controller.setVisible(true);
        controller.setScope('/proj');
        await _waitUntil(() => !controller.scanning);
        expect(scans, 1);
        expect(controller.totalCount, 1);

        // Edit open file to add a second todo and a new file with a todo.
        files['/proj/a.dart'] = '// TODO: updated\n// FIXME: second\n';
        files['/proj/b.dart'] = '# BUG: new file\n';
        controller.refreshFiles(['/proj/a.dart', '/proj/b.dart']);
        await _waitUntil(() => controller.totalCount == 3);
        // Incremental refresh does not trigger a full workspace rescan.
        expect(scans, 1);

        // Remove all todos from a.dart: file drops from tree.
        files['/proj/a.dart'] = 'void clean() {}\n';
        controller.refreshFiles(['/proj/a.dart']);
        await _waitUntil(() => controller.totalCount == 1);
        expect(controller.itemsByFile.keys, ['/proj/b.dart']);

        // Custom tag update triggers rescan when visible.
        files['/proj/c.dart'] = '// PERF: optimize hot loop\n';
        controller.setTags([...defaultTodoTags, 'PERF']);
        await _waitUntil(
          () => controller.totalCount == 2 && !controller.scanning,
        );
        expect(scans, 2);
        expect(controller.itemsByFile.containsKey('/proj/c.dart'), isTrue);

        // Watcher triggers rescan while visible.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        files['/proj/d.dart'] = '// NOTE: added externally\n';
        watchStreams['/proj']?.add(null);
        await _waitUntil(
          () => controller.totalCount == 3 && !controller.scanning,
        );
        expect(scans, 3);
      },
    );
  });

  group('TodoTreeController per-workspace ignores', () {
    test('normalizeTodoExcludes, todoExcludeKey, and buildTodoSearchExcludes distinguish directories from files', () {
      expect(
        normalizeTodoExcludes(const [
          '  dist/ ',
          r'dist\',
          './dist///',
          r'src\gen.dart',
          './src/gen.dart',
          '',
          '/',
          '.',
        ]),
        ['dist/', 'src/gen.dart'],
      );

      // Single-root keys: folders end with `/`, files do not, root itself is rejected.
      expect(
        todoExcludeKey('/proj/dist', isDirectory: true, root: '/proj'),
        'dist/',
      );
      expect(
        todoExcludeKey('/proj/src/gen.dart', isDirectory: false, root: '/proj'),
        'src/gen.dart',
      );
      expect(todoExcludeKey('/proj', isDirectory: true, root: '/proj'), '');

      // Multi-root keys are scoped per workspace root folder.
      expect(
        todoExcludeKey(
          '/ws/app/dist',
          isDirectory: true,
          roots: const ['/ws/app', '/ws/pkg'],
        ),
        'app/dist/',
      );
      expect(
        todoExcludeKey(
          '/ws/pkg/src/gen.dart',
          isDirectory: false,
          roots: const ['/ws/app', '/ws/pkg'],
        ),
        'pkg/src/gen.dart',
      );

      // Search excludes are root-anchored (`./...`) and filtered per root in multi-root.
      expect(
        buildTodoSearchExcludes(const ['dist/', 'src/gen.dart']),
        '$defaultTodoExcludes,./dist,./src/gen.dart',
      );
      expect(
        buildTodoSearchExcludes(
          const ['app/dist/', 'pkg/src/gen.dart'],
          targetRoot: '/ws/app',
          roots: const ['/ws/app', '/ws/pkg'],
        ),
        '$defaultTodoExcludes,./dist',
      );
      expect(
        buildTodoSearchExcludes(
          const ['app/dist/', 'pkg/src/gen.dart'],
          targetRoot: '/ws/pkg',
          roots: const ['/ws/app', '/ws/pkg'],
        ),
        '$defaultTodoExcludes,./src/gen.dart',
      );
    });

    test('isTodoPathExcluded handles folders, single files, multi-root, Windows, and SSH without false positives', () {
      const excludes = ['dist/', 'src/gen.dart'];

      // Directory rule `dist/` excludes everything inside `dist/` only.
      expect(
        isTodoPathExcluded(
          '/proj/dist/a.js',
          root: '/proj',
          excludes: excludes,
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          '/proj/dist/sub/b.js',
          root: '/proj',
          excludes: excludes,
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          '/proj/distribute/a.dart',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );
      expect(
        isTodoPathExcluded(
          '/proj/dist.dart',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );
      expect(
        isTodoPathExcluded(
          '/proj/dist',
          isDirectory: false,
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );
      expect(
        isTodoPathExcluded(
          '/proj/packages/web/dist/a.js',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );

      // File rule `src/gen.dart` excludes only that exact file.
      expect(
        isTodoPathExcluded(
          '/proj/src/gen.dart',
          root: '/proj',
          excludes: excludes,
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          '/proj/src/other.dart',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );
      expect(
        isTodoPathExcluded(
          '/proj/src/gen.dart.bak',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );
      expect(
        isTodoPathExcluded(
          '/proj/sub/src/gen.dart',
          root: '/proj',
          excludes: excludes,
        ),
        isFalse,
      );

      // Multi-root workspace isolates ignores per root.
      expect(
        isTodoPathExcluded(
          '/ws/app/dist/bundle.js',
          roots: const ['/ws/app', '/ws/pkg'],
          excludes: const ['app/dist/'],
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          '/ws/pkg/dist/bundle.js',
          roots: const ['/ws/app', '/ws/pkg'],
          excludes: const ['app/dist/'],
        ),
        isFalse,
      );

      // Windows backslash paths (including case-insensitive drive letters).
      expect(
        isTodoPathExcluded(
          r'c:\proj\dist\bundle.js',
          root: r'C:\proj',
          excludes: excludes,
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          r'C:\proj\src\gen.dart',
          root: r'C:\proj',
          excludes: excludes,
        ),
        isTrue,
      );
      expect(
        isTodoPathExcluded(
          r'C:\proj\distribute\ok.dart',
          root: r'C:\proj',
          excludes: excludes,
        ),
        isFalse,
      );

      // Remote SSH POSIX path.
      expect(
        isTodoPathExcluded(
          '/home/dev/repo/dist/out.js',
          root: '/home/dev/repo',
          excludes: excludes,
        ),
        isTrue,
      );
    });

    test('real filesystem scan skips ignored folder and file without harming sibling or prefix-similar paths', () async {
      final temp = await Directory.systemTemp.createTemp('baocode_todo_ign_');
      addTearDown(() async {
        if (temp.existsSync()) await temp.delete(recursive: true);
      });

      Future<void> writeFile(String relative, String content) async {
        final file = File(p.join(temp.path, relative));
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
      }

      await writeFile('lib/app.dart', '// TODO: keep app\n');
      await writeFile('lib/gen.dart', '// TODO: ignore single file\n');
      await writeFile('distribute/keep.dart', '// TODO: keep distribute\n');
      await writeFile('dist.dart', '// TODO: keep dist file\n');
      await writeFile('dist/bundle.js', '// TODO: ignore dist folder\n');
      await writeFile('dist/nested/out.js', '// FIXME: ignore nested dist\n');
      await writeFile('.dart_tool/cache.dart', '// TODO: default exclude\n');

      final queries = <IdeTextQuery>[];
      final controller = TodoTreeController(
        engine: (root, query) {
          queries.add(query);
          return ideSearchText(root, query);
        },
        excludes: const ['dist/', 'lib/gen.dart'],
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(queries, hasLength(1));
      expect(
        queries.single.excludes,
        '$defaultTodoExcludes,./dist,./lib/gen.dart',
      );

      final keptFiles = controller.itemsByFile.keys
          .map(
            (path) => p.relative(path, from: temp.path).replaceAll(r'\', '/'),
          )
          .toSet();
      expect(keptFiles, {'lib/app.dart', 'distribute/keep.dart', 'dist.dart'});
    });

    test('toggleExclude prunes immediately, blocks incremental edits/watch, rescans on un-ignore, and round-trips kept/restore', () async {
      final files = <String, String>{
        '/proj/lib/app.dart': '// TODO: app work\n',
        '/proj/lib/gen.dart': '// TODO: generated file\n',
        '/proj/dist/bundle.js': '// TODO: generated bundle\n',
        '/proj/distribute/helper.dart': '// TODO: helper work\n',
      };
      final watchStreams = <String, StreamController<void>>{};
      var scans = 0;

      final controller = TodoTreeController(
        engine: (root, query) {
          scans++;
          final filter = query.pathFilter();
          final regex = query.toRegExp();
          final events = <Object>[
            for (final MapEntry(:key, :value) in files.entries)
              if (filter(p.posix.relative(key, from: root)) &&
                  ideMatchLines(value, regex).isNotEmpty)
                IdeFileMatches(key, ideMatchLines(value, regex)),
            const IdeTextSearchComplete(limitHit: false),
          ];
          return Stream.fromIterable(events);
        },
        read: (path) async => files[path] ?? '',
        watch: (dir) =>
            (watchStreams[dir] ??= StreamController<void>.broadcast()).stream,
        refreshDebounce: const Duration(milliseconds: 20),
        watchDebounce: const Duration(milliseconds: 30),
      );
      addTearDown(() async {
        controller.dispose();
        for (final c in watchStreams.values) {
          await c.close();
        }
      });

      controller.setVisible(true);
      controller.setScope('/proj');
      await _waitUntil(() => !controller.scanning);
      expect(scans, 1);
      expect(controller.itemsByFile.keys.toSet(), files.keys.toSet());

      // Toggle folder ignore: prunes immediately without redundant full rescan.
      controller.toggleExclude('/proj/dist', isDirectory: true);
      expect(controller.hasExclude('/proj/dist', isDirectory: true), isTrue);
      expect(
        controller.itemsByFile.containsKey('/proj/dist/bundle.js'),
        isFalse,
      );
      expect(
        controller.itemsByFile.containsKey('/proj/distribute/helper.dart'),
        isTrue,
      );
      expect(scans, 1);

      // Toggle single-file ignore: removes only that file, keeps sibling.
      controller.toggleExclude('/proj/lib/gen.dart', isDirectory: false);
      expect(
        controller.hasExclude('/proj/lib/gen.dart', isDirectory: false),
        isTrue,
      );
      expect(controller.itemsByFile.containsKey('/proj/lib/gen.dart'), isFalse);
      expect(controller.itemsByFile.containsKey('/proj/lib/app.dart'), isTrue);

      // Persisted kept state captures both folder and file ignores.
      final kept = controller.kept;
      expect(kept['excludes'], ['dist/', 'lib/gen.dart']);

      // Editing ignored file or file inside ignored folder must never re-add it.
      files['/proj/dist/bundle.js'] = '// TODO: edited in ignored dir\n';
      files['/proj/lib/gen.dart'] = '// FIXME: edited ignored file\n';
      controller.refreshFiles(['/proj/dist/bundle.js', '/proj/lib/gen.dart']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(
        controller.itemsByFile.containsKey('/proj/dist/bundle.js'),
        isFalse,
      );
      expect(controller.itemsByFile.containsKey('/proj/lib/gen.dart'), isFalse);

      // Directory watch rescan also respects ignored entries.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      watchStreams['/proj']?.add(null);
      await _waitUntil(() => scans == 2 && !controller.scanning);
      expect(
        controller.itemsByFile.containsKey('/proj/dist/bundle.js'),
        isFalse,
      );
      expect(controller.itemsByFile.containsKey('/proj/lib/gen.dart'), isFalse);

      // Un-ignoring folder triggers rescan and recovers its items.
      controller.toggleExclude('/proj/dist', isDirectory: true);
      await _waitUntil(() => scans == 3 && !controller.scanning);
      expect(controller.hasExclude('/proj/dist', isDirectory: true), isFalse);
      expect(
        controller.itemsByFile.containsKey('/proj/dist/bundle.js'),
        isTrue,
      );
      expect(controller.itemsByFile.containsKey('/proj/lib/gen.dart'), isFalse);

      // Restoring kept state into a fresh controller preserves ignores.
      final restored = TodoTreeController(root: '/proj')..restore(kept);
      addTearDown(restored.dispose);
      expect(restored.excludes, ['dist/', 'lib/gen.dart']);
      expect(restored.hasExclude('/proj/dist', isDirectory: true), isTrue);
      expect(
        restored.hasExclude('/proj/lib/gen.dart', isDirectory: false),
        isTrue,
      );
    });
  });
}
