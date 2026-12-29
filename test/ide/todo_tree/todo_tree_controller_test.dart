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
}
