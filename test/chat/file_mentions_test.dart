import 'dart:async';

import 'package:baocode/chat/composer/composer_mock_data.dart';
import 'package:baocode/chat/composer/file_mentions.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_quick_open.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../ide/workbench/fake_files.dart';

void main() {
  final paths = p.Context(style: p.Style.posix);
  const workspace = '/ws';
  const app = '/code/app';
  const lib = '/code/lib';

  final files = TreeFiles({
    '$app/pages/order/fridge-confirm.vue': '',
    '$app/pages/order/list.vue': '',
    '$lib/src/fridge.dart': '',
    '/home/me/notes/todo.md': '',
    '/home/me/notes/.hidden': '',
    '/home/me/Notebook.txt': '',
  });

  FileMentions mentions({
    List<String>? roots,
    String root = app,
    String? Function()? home,
  }) {
    final index = IdeFileIndex(
      files,
      root,
      roots: roots,
      pathContext: paths,
      lister: (files, folder) async => IdeFileListing(
        [
          for (final path in (files as TreeFiles).contents.keys)
            if (paths.isWithin(folder, path)) path,
        ]..sort(),
      ),
    );
    addTearDown(index.dispose);
    return FileMentions(
      files: files,
      paths: paths,
      index: index,
      home: home ?? () => '/home/me',
    );
  }

  test('finds a workspace folder\'s files the kernel does not see', () async {
    final found = await mentions(roots: [app, lib])
        .suggest('fridge-confirm', root: workspace, kernel: (_) async => []);
    expect(found.first.label, 'fridge-confirm.vue');
    expect(found.first.detail, 'app/pages/order');
    // Outside the conversation's directory: by its absolute path.
    expect(found.first.value, '$app/pages/order/fridge-confirm.vue');
  });

  test('an @ alone offers a workspace\'s folders', () async {
    final found = await mentions(roots: [app, lib])
        .suggest('', root: workspace);
    expect(found.map((s) => (s.kind, s.label, s.value)), [
      (SuggestionKind.folder, 'app', app),
      (SuggestionKind.folder, 'lib', lib),
    ]);
  });

  test('finds folders by their names, among the files, a folder first '
      'where they match as well (#223)', () async {
    final found = await mentions().suggest(
      'order',
      root: app,
      kernel: (_) async => [],
    );
    expect(found.first.kind, SuggestionKind.folder);
    expect(found.first.label, 'order');
    expect(found.first.detail, 'pages');
    expect(found.first.value, 'pages/order');
    // Each once; files whose folders alone match after.
    expect(found.where((s) => s.label == 'order'), hasLength(1));
    expect(
      found.skip(1).map((s) => s.label),
      containsAll(['fridge-confirm.vue', 'list.vue']),
    );
    // The project's own folder is not one of them.
    expect(
      (await mentions().suggest(
        'app',
        root: app,
        kernel: (_) async => [],
      )).where((s) => s.kind == SuggestionKind.folder),
      isEmpty,
    );
  });

  test('refers to a file in the conversation\'s directory from it', () async {
    final mention = mentions();
    await mention.index.refresh();
    final found = await mention.suggest(
      'list.vue',
      root: app,
      kernel: (_) async => [const FileSuggestion('pages/')],
    );
    expect(found.map((s) => s.value), ['pages/order/list.vue', 'pages']);
    expect(found.last.kind, SuggestionKind.folder);
  });

  test('keeps the kernel\'s files not listed, once', () async {
    final mention = mentions();
    await mention.index.refresh();
    final found = await mention.suggest(
      'fridge',
      root: app,
      kernel: (_) async => [
        const FileSuggestion('pages/order/fridge-confirm.vue'),
        const FileSuggestion('build/fridge.js'),
      ],
    );
    expect(found.map((s) => s.value), [
      'pages/order/fridge-confirm.vue',
      'build/fridge.js',
    ]);
  });

  test('while first listed, the kernel\'s alone', () async {
    final found = await mentions().suggest(
      'fridge',
      root: app,
      kernel: (_) async => [const FileSuggestion('build/fridge.js')],
    );
    expect(found.map((s) => s.value), ['build/fridge.js']);
  });

  test('a kernel that fails still leaves the listing\'s', () async {
    final found = await mentions().suggest(
      'confirm',
      root: app,
      kernel: (_) async => throw StateError('compacting'),
    );
    expect(found.single.label, 'fridge-confirm.vue');
  });

  test('completes a path from a root, anywhere', () async {
    final found = await mentions().suggest('/home/me/no', root: app);
    expect(found.map((s) => s.label), ['notes', 'Notebook.txt']);
    expect(found.first.kind, SuggestionKind.folder);
    expect(found.first.value, '/home/me/notes');
    expect(found.first.detail, '/home/me');
  });

  test('completes from the home folder, hidden files when asked', () async {
    final mention = mentions();
    expect((await mention.suggest('~/notes/', root: app)).map((s) => s.value), [
      '/home/me/notes/todo.md',
    ]);
    expect(
      (await mention.suggest('~/notes/.h', root: app)).map((s) => s.value),
      ['/home/me/notes/.hidden'],
    );
  });

  test('resolves ~ dynamically once a remote host learns its home', () async {
    String? remoteHome;
    var kernelCalled = false;
    final mention = mentions(home: () => remoteHome);
    expect(
      await mention.suggest(
        '~/',
        root: app,
        kernel: (_) async {
          kernelCalled = true;
          return [const FileSuggestion('pages/')];
        },
      ),
      isEmpty,
    );
    expect(kernelCalled, isFalse);

    remoteHome = '/home/me';
    final found = await mention.suggest('~/', root: app);
    expect(found.map((s) => (s.kind, s.label, s.detail)), [
      (SuggestionKind.folder, 'notes', '~'),
      (SuggestionKind.file, 'Notebook.txt', '~'),
    ]);

    // Repeated slashes after ~ stay under home, and .. segments normalize.
    final doubleSlash = await mention.suggest('~//', root: app);
    expect(doubleSlash.map((s) => s.value), [
      '/home/me/notes',
      '/home/me/Notebook.txt',
    ]);
    final normalized = await mention.suggest('~/notes/../', root: app);
    expect(normalized.map((s) => s.value), [
      '/home/me/notes',
      '/home/me/Notebook.txt',
    ]);
  });

  test('lists direct entries for relative directory paths', () async {
    final mention = mentions();
    final pages = await mention.suggest('pages/', root: app);
    expect(pages.map((s) => (s.kind, s.label, s.value)), [
      (SuggestionKind.folder, 'order', 'pages/order'),
    ]);

    final order = await mention.suggest('pages/order/', root: app);
    expect(order.map((s) => s.value), [
      'pages/order/fridge-confirm.vue',
      'pages/order/list.vue',
    ]);

    final dot = await mention.suggest('./', root: app);
    expect(dot.map((s) => (s.kind, s.label, s.detail)), [
      (SuggestionKind.folder, 'pages', '.'),
    ]);

    final parent = await mention.suggest('../', root: app);
    expect(parent.map((s) => (s.kind, s.label, s.detail)), [
      (SuggestionKind.folder, 'app', '..'),
      (SuggestionKind.folder, 'lib', '..'),
    ]);
  });

  test('finds hidden and unindexed files via relative prefix fallback', () async {
    final allFiles = TreeFiles({
      '$app/pages/order/list.vue': '',
      '$app/pages/order/.hidden': '',
      '$app/.config/settings.json': '',
      '$app/src/app.config/other.dart': '',
    });
    final index = IdeFileIndex(
      allFiles,
      app,
      pathContext: paths,
      // Exclude dotfiles and .config from the project index.
      lister: (_, _) async => IdeFileListing([
        '$app/pages/order/list.vue',
        '$app/src/app.config/other.dart',
      ]),
    );
    addTearDown(index.dispose);
    final mention = FileMentions(
      files: allFiles,
      paths: paths,
      index: index,
      home: () => '/home/me',
    );

    // Even though list.vue contains '.', typing pages/order/. surfaces .hidden
    // first.
    final dot = await mention.suggest('pages/order/.', root: app);
    expect(dot.first.value, 'pages/order/.hidden');

    final hidden = await mention.suggest('pages/order/.h', root: app);
    expect(hidden.map((s) => s.value), ['pages/order/.hidden']);

    // Unindexed hidden directory prefix works even when another indexed path
    // contains '.config'.
    final config = await mention.suggest('.config/set', root: app);
    expect(config.first.value, '.config/settings.json');
  });

  test(
    'normalizes Windows paths and keeps leading / from escaping root',
    () async {
      final winPaths = p.Context(style: p.Style.windows);
      const winRoot = r'C:\code\app';
      const winHome = r'C:\Users\me';
      final winFiles = _PathContextFiles(winPaths, {
        r'C:\code\app\pages\order\list.vue',
        r'C:\code\lib\util.dart',
        r'C:\Users\me\docs\todo.md',
        r'C:\top.txt',
      });
      final index = IdeFileIndex(
        winFiles,
        winRoot,
        pathContext: winPaths,
        lister: (_, _) async =>
            IdeFileListing([r'C:\code\app\pages\order\list.vue']),
      );
      addTearDown(index.dispose);
      final mention = FileMentions(
        files: winFiles,
        paths: winPaths,
        index: index,
        home: () => winHome,
      );

      // Forward-slash ~/docs/ normalizes to clean Windows separators.
      final homeDocs = await mention.suggest('~/docs/', root: winRoot);
      expect(homeDocs.map((s) => (s.label, s.detail, s.value)), [
        ('todo.md', '~/docs', r'C:\Users\me\docs\todo.md'),
      ]);

      final backslashHome = await mention.suggest(r'~\', root: winRoot);
      expect(backslashHome.map((s) => (s.kind, s.label, s.detail)), [
        (SuggestionKind.folder, 'docs', '~'),
      ]);

      final drive = await mention.suggest(r'C:\', root: winRoot);
      expect(drive.map((s) => (s.label, s.detail)), [
        ('code', r'C:\'),
        ('Users', r'C:\'),
        ('top.txt', r'C:\'),
      ]);

      final rel = await mention.suggest(r'pages\', root: winRoot);
      expect(rel.map((s) => (s.kind, s.label, s.value)), [
        (SuggestionKind.folder, 'order', r'pages\order'),
      ]);

      final parent = await mention.suggest(r'..\', root: winRoot);
      expect(parent.map((s) => (s.label, s.detail)), [
        ('app', '..'),
        ('lib', '..'),
      ]);

      // Leading / on Windows stays in the project index instead of listing C:\.
      final slash = await mention.suggest('/', root: winRoot);
      expect(slash.map((s) => s.value), [r'pages\order\list.vue']);
    },
  );

  test(
    'finds empty and gitignored root folders and files by plain name (#1441)',
    () async {
      final allFiles = TreeFiles({
        '$app/lib/builder.dart': '',
        '$app/build/app.js': '',
        '$app/.env': '',
      })..folders.add('$app/empty');
      final index = IdeFileIndex(
        allFiles,
        app,
        pathContext: paths,
        // Simulate git ls-files excluding build/, .env, and empty folders.
        lister: (_, _) async => IdeFileListing(['$app/lib/builder.dart']),
      );
      addTearDown(index.dispose);
      final mention = FileMentions(
        files: allFiles,
        paths: paths,
        index: index,
        home: () => '/home/me',
      );

      final empty = await mention.suggest('empty', root: app);
      expect(empty.map((s) => (s.kind, s.label, s.detail, s.value)), [
        (SuggestionKind.folder, 'empty', '', 'empty'),
      ]);

      // Ignored root folder still ranks ahead of indexed prefix matches.
      final build = await mention.suggest('build', root: app);
      expect(build.first.kind, SuggestionKind.folder);
      expect(build.first.label, 'build');
      expect(build.first.value, 'build');
      expect(build.map((s) => s.value), contains('lib/builder.dart'));

      // Hidden root entries appear only when the query starts with '.'.
      expect(await mention.suggest('env', root: app), isEmpty);
      final env = await mention.suggest('.env', root: app);
      expect(env.map((s) => (s.kind, s.value)), [
        (SuggestionKind.file, '.env'),
      ]);
    },
  );

  test(
    'caches directory listings across keystrokes, coalesces concurrent calls, '
    'expires past TTL, and retries after failures (#1441)',
    () async {
      var now = DateTime(2026, 1, 1, 12);
      final flakyFiles = _CountingFiles(paths, {
        '$app/notes/alpha.md',
        '$app/notes/alpine.md',
      });
      final index = IdeFileIndex(
        flakyFiles,
        app,
        pathContext: paths,
        lister: (_, _) async => IdeFileListing(const []),
      );
      addTearDown(index.dispose);
      final mention = FileMentions(
        files: flakyFiles,
        paths: paths,
        index: index,
        home: () => '/home/me',
        now: () => now,
      );

      // Consecutive keystrokes share a single directory list call.
      await mention.suggest('./no', root: app);
      await mention.suggest('./not', root: app);
      await mention.suggest('./note', root: app);
      expect(flakyFiles.listCalls, 1);

      // Concurrent requests while in flight also share one call.
      final gate = Completer<void>();
      flakyFiles.gate = gate.future;
      final sub = mention.suggest('notes/a', root: app);
      final sub2 = mention.suggest('notes/al', root: app);
      await Future<void>.delayed(Duration.zero);
      expect(flakyFiles.listCalls, 2);
      gate.complete();
      flakyFiles.gate = null;
      expect((await sub).map((s) => s.label), ['alpha.md', 'alpine.md']);
      expect((await sub2).map((s) => s.label), ['alpha.md', 'alpine.md']);
      expect(flakyFiles.listCalls, 2);

      // Past TTL, the directory is listed again.
      now = now.add(const Duration(seconds: 6));
      await mention.suggest('./no', root: app);
      expect(flakyFiles.listCalls, 3);

      // Failures are not cached so the next attempt retries.
      flakyFiles.failNext = true;
      now = now.add(const Duration(seconds: 6));
      expect(await mention.suggest('./no', root: app), isEmpty);
      expect(flakyFiles.listCalls, 4);
      final recovered = await mention.suggest('./no', root: app);
      expect(recovered.map((s) => s.label), ['notes']);
      expect(flakyFiles.listCalls, 5);
    },
  );
}

class _CountingFiles extends _PathContextFiles {
  _CountingFiles(super.paths, super.files);

  Future<void>? gate;
  bool failNext = false;

  @override
  Future<List<IdeFile>> list(String directory) async {
    listCalls++;
    if (gate case final wait?) await wait;
    if (failNext) {
      failNext = false;
      throw StateError('transient ssh failure');
    }
    return super.list(directory);
  }
}

class _PathContextFiles extends TreeFiles {
  _PathContextFiles(this.paths, Iterable<String> files)
    : super({for (final f in files) f: ''});

  final p.Context paths;

  @override
  Future<List<IdeFile>> list(String directory) async {
    final children = <String, bool>{};
    for (final path in contents.keys) {
      if (!paths.isWithin(directory, path)) continue;
      final first = paths.split(paths.relative(path, from: directory)).first;
      final child = paths.join(directory, first);
      children[child] = child != path;
    }
    final entries = [
      for (final MapEntry(key: path, value: isDirectory) in children.entries)
        IdeFile(path, paths.basename(path), isDirectory: isDirectory),
    ];
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }
}
