import 'package:baocode/ide/search/ide_search_view.dart';
import 'package:baocode/ide/search/search_tree.dart';
import 'package:baocode/ide/search/text_search.dart';
import 'package:flutter_test/flutter_test.dart';

IdeTextMatch _match(int line, String text) => IdeTextMatch(line, 0, 3, text);

IdeSearchFileResult _file(String path, [int matches = 1]) =>
    IdeSearchFileResult(path, [
      for (var i = 0; i < matches; i++) _match(i, 'foo line $i'),
    ]);

void main() {
  test(
    'compacts single-child folder chains and orders folders before files',
    () {
      final tree = IdeSearchTree(root: '/repo');
      tree.insert(_file('/repo/README.md', 1));
      tree.insert(_file('/repo/lib/ide/search/view.dart', 2));
      tree.insert(_file('/repo/lib/ide/search/tree.dart', 1));

      final rows = IdeSearchRowList.tree(tree, {}, {});
      expect(
        rows.length,
        1 + 1 + 1 + 1 + 2 + 1 + 1,
      ); // folder + 3 files + 4 matches
      final first = rows[0] as IdeSearchFolderRow;
      expect(first.label, 'lib/ide/search');
      expect(first.path, '/repo/lib/ide/search');
      expect(first.depth, 0);

      final treeDart = rows[1] as IdeSearchFileRow;
      expect(treeDart.file.path, '/repo/lib/ide/search/tree.dart');
      expect(treeDart.depth, 1);
      expect(treeDart.parentFolderPath, '/repo/lib/ide/search');

      final match0 = rows[2] as IdeSearchMatchRow;
      expect(match0.depth, 2);
      expect(match0.file.path, '/repo/lib/ide/search/tree.dart');

      final viewDart = rows[3] as IdeSearchFileRow;
      expect(viewDart.file.path, '/repo/lib/ide/search/view.dart');
      expect(viewDart.depth, 1);

      final readme = rows[6] as IdeSearchFileRow;
      expect(readme.file.path, '/repo/README.md');
      expect(readme.depth, 0);
      expect(readme.parentFolderPath, isNull);

      // Adding a sibling file under /repo/lib splits `lib/ide/search` into
      // `lib` -> `ide/search`.
      tree.insert(_file('/repo/lib/main.dart', 1));
      final split = IdeSearchRowList.tree(tree, {}, {});
      final libRow = split[0] as IdeSearchFolderRow;
      expect(libRow.label, 'lib');
      expect(libRow.path, '/repo/lib');
      expect(libRow.depth, 0);
      final ideSearchRow = split[1] as IdeSearchFolderRow;
      expect(ideSearchRow.label, 'ide/search');
      expect(ideSearchRow.path, '/repo/lib/ide/search');
      expect(ideSearchRow.depth, 1);
      expect(ideSearchRow.parentFolderPath, '/repo/lib');

      // Removing the sibling re-compacts back to `lib/ide/search`.
      tree.remove('/repo/lib/main.dart');
      final recompacted = IdeSearchRowList.tree(tree, {}, {});
      expect((recompacted[0] as IdeSearchFolderRow).label, 'lib/ide/search');
    },
  );

  test('multi-root workspace keeps roots uncompacted in configured order '
      'and formats relative folders cleanly', () {
    final tree = IdeSearchTree(
      root: '/ws',
      roots: const ['/code/monad', '/code/baocode.dev'],
    );
    tree.insert(_file('/code/baocode.dev/migrations/0001.sql', 1));
    tree.insert(_file('/code/baocode.dev/README.md', 1));
    tree.insert(_file('/code/monad/lib/ide/search.dart', 1));

    // List-view relative folders use workspace folder prefix, never `../../`.
    expect(
      tree.relativeFolderOf('/code/baocode.dev/migrations/0001.sql'),
      'baocode.dev/migrations',
    );
    expect(tree.relativeFolderOf('/code/baocode.dev/README.md'), 'baocode.dev');
    expect(
      tree.relativeFileOf('/code/monad/lib/ide/search.dart'),
      'monad/lib/ide/search.dart',
    );

    final rows = IdeSearchRowList.tree(tree, {}, {});
    final monad = rows[0] as IdeSearchFolderRow;
    expect(monad.label, 'monad');
    expect(monad.isRoot, isTrue);
    expect(monad.depth, 0);

    final libIde = rows[1] as IdeSearchFolderRow;
    expect(libIde.label, 'lib/ide');
    expect(libIde.isRoot, isFalse);
    expect(libIde.depth, 1);

    final searchDart = rows[2] as IdeSearchFileRow;
    expect(searchDart.file.basename, 'search.dart');
    expect(searchDart.depth, 2);

    // Second root follows in configured order.
    final baocodeDev = rows[4] as IdeSearchFolderRow;
    expect(baocodeDev.label, 'baocode.dev');
    expect(baocodeDev.isRoot, isTrue);
    expect(baocodeDev.depth, 0);
  });

  test('handles Windows paths case-insensitively', () {
    final tree = IdeSearchTree(root: r'C:\Work\App');
    tree.insert(_file(r'c:\work\app\src\ui\main.dart', 1));
    final rows = IdeSearchRowList.tree(tree, {}, {});
    final folder = rows[0] as IdeSearchFolderRow;
    expect(folder.label, 'src/ui');
    expect(folder.path, r'C:\Work\App\src\ui');
    expect((rows[1] as IdeSearchFileRow).file.basename, 'main.dart');
  });

  test(
    'collapseAll, expandAll, anyExpanded, and selectMatch in tree mode',
    () async {
      final session = IdeSearchSession(
        engine: (root, query) => Stream.fromIterable([
          IdeFileMatches('$root/a/b/one.dart', [_match(0, 'foo 1')]),
          IdeFileMatches('$root/c/two.dart', [_match(0, 'foo 2')]),
          const IdeTextSearchComplete(limitHit: false),
        ]),
      );
      addTearDown(session.dispose);
      session
        ..viewAsTree = true
        ..query.text = 'foo';
      session.search('/repo');
      await Future<void>.delayed(Duration.zero);

      expect(session.anyExpanded, isTrue);
      expect(session.rows[0], isA<IdeSearchFolderRow>());
      expect((session.rows[0] as IdeSearchFolderRow).label, 'a/b');

      // Collapse all folds every folder and file; anyExpanded becomes false.
      session.collapseAll();
      expect(session.anyExpanded, isFalse);
      expect(session.rows.length, 2); // `a/b` and `c`

      // F4 (selectMatch) expands ancestor folders and the file.
      final next = session.selectMatch(next: true);
      expect(next?.file.path, '/repo/a/b/one.dart');
      expect(session.selectedIndex, greaterThan(0));
      expect(session.rows[session.selectedIndex], isA<IdeSearchMatchRow>());
      expect(session.anyExpanded, isTrue);

      // Dismissing folder `a/b` removes its files and prunes the folder.
      session.dismissFolder('/repo/a/b');
      expect(session.results.map((f) => f.path), ['/repo/c/two.dart']);
      expect((session.rows[0] as IdeSearchFolderRow).label, 'c');

      session.expandAll();
      expect(session.rows.length, 3); // folder `c`, file `two.dart`, match
    },
  );

  test('compareSearchFileResults puts files before subdirectories and uses '
      'natural numeric ordering', () {
    final files = [
      _file(r'E:\project\bms_platform_front\static\js\vendor.b77c6df7.js'),
      _file(r'E:\project\bms_platform_front\static\js\121.fbf82a70.js'),
      _file(r'E:\project\bms_platform_front\static\js\4.c40039fe.js'),
      _file(r'E:\project\bms_platform_front\static\js\3.61b15c56.js'),
      _file(r'E:\project\bms_platform_front\static\js\0.9ee057e6.js'),
      _file(r'E:\project\bms_platform\contract_rollback.sql'),
      _file(r'E:\project_line65.txt'),
    ]..sort(compareSearchFileResults);

    expect(files.map((f) => f.path).toList(), [
      r'E:\project_line65.txt',
      r'E:\project\bms_platform\contract_rollback.sql',
      r'E:\project\bms_platform_front\static\js\0.9ee057e6.js',
      r'E:\project\bms_platform_front\static\js\3.61b15c56.js',
      r'E:\project\bms_platform_front\static\js\4.c40039fe.js',
      r'E:\project\bms_platform_front\static\js\121.fbf82a70.js',
      r'E:\project\bms_platform_front\static\js\vendor.b77c6df7.js',
    ]);

    // Safe for very long digit runs, leading zeros, and case-insensitive ties.
    final extras = [
      _file('/repo/b.txt'),
      _file('/repo/A.txt'),
      _file('/repo/100000000000000000000.js'),
      _file('/repo/9.js'),
      _file('/repo/02.js'),
      _file('/repo/2.js'),
      _file('/repo/a.txt'),
      _file('/repo/sub/z.txt'),
    ]..sort(compareSearchFileResults);

    expect(extras.map((f) => f.path).toList(), [
      '/repo/02.js',
      '/repo/2.js',
      '/repo/9.js',
      '/repo/100000000000000000000.js',
      '/repo/A.txt',
      '/repo/a.txt',
      '/repo/b.txt',
      '/repo/sub/z.txt',
    ]);
  });

  test('tree mode orders sibling folders and files with natural numeric '
      'comparison', () {
    final tree = IdeSearchTree(root: '/repo');
    tree.insert(_file('/repo/dir10/file.dart', 1));
    tree.insert(_file('/repo/dir2/file121.js', 1));
    tree.insert(_file('/repo/dir2/file3.js', 1));
    tree.insert(_file('/repo/dir2/File3.js', 1));
    tree.insert(_file('/repo/dir2/file03.js', 1));

    final rows = IdeSearchRowList.tree(tree, {}, {});
    final labels = [
      for (var i = 0; i < rows.length; i++)
        if (rows[i] case IdeSearchFolderRow(:final label))
          'dir:$label'
        else if (rows[i] case IdeSearchFileRow(:final file))
          'file:${file.basename}',
    ];
    expect(labels, [
      'dir:dir2',
      'file:File3.js',
      'file:file03.js',
      'file:file3.js',
      'file:file121.js',
      'dir:dir10',
      'file:file.dart',
    ]);
  });

  test('scales cleanly for 1,000 files and 30,000 matches (tree vs list)', () {
    const fileCount = 1000;
    const matchesPerFile = 30;
    final files = <IdeSearchFileResult>[
      for (var i = 0; i < fileCount; i++)
        _file(
          '/repo/pkg_${i % 20}/sub_${(i ~/ 20) % 10}/deep_${(i ~/ 200) % 5}/file_$i.dart',
          matchesPerFile,
        ),
    ];

    final insertWatch = Stopwatch()..start();
    final tree = IdeSearchTree(root: '/repo');
    for (final file in files) {
      tree.insert(file);
    }
    insertWatch.stop();

    final listWatch = Stopwatch()..start();
    final flatRows = IdeSearchRowList.flat(files, const {});
    listWatch.stop();

    final treeWatch = Stopwatch()..start();
    final treeRows = IdeSearchRowList.tree(tree, const {}, const {});
    treeWatch.stop();

    expect(flatRows.length, fileCount * (1 + matchesPerFile));
    expect(treeRows.length, greaterThan(flatRows.length));

    // Simulate viewport scrolling and random lookups across 30k+ rows.
    final lookupWatch = Stopwatch()..start();
    for (var i = 0; i < 5000; i++) {
      final idx = (i * 7) % treeRows.length;
      final row = treeRows[idx];
      expect(row, isNotNull);
    }
    lookupWatch.stop();

    final selectWatch = Stopwatch()..start();
    for (var i = 0; i < 1000; i++) {
      final f = files[i];
      final rowIdx = treeRows.indexOf(
        IdeSearchMatchSelection(f.path, f.matches.last),
      );
      expect(rowIdx, greaterThan(0));
    }
    selectWatch.stop();

    // Generous CI budgets; typical times are single-digit milliseconds.
    expect(insertWatch.elapsedMilliseconds, lessThan(250));
    expect(listWatch.elapsedMilliseconds, lessThan(100));
    expect(treeWatch.elapsedMilliseconds, lessThan(100));
    expect(lookupWatch.elapsedMilliseconds, lessThan(100));
    expect(selectWatch.elapsedMilliseconds, lessThan(100));
  });
}
