import 'dart:async';
import 'dart:io';

import 'package:baocode/ide/file_service.dart' show fileStamp;
import 'package:baocode/ide/search/text_search.dart';
import 'package:baocode/ide/todo_tree/todo_local.dart';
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
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('TodoTreeController large-workspace performance & lifecycle', () {
    test('skips secondary reads for non-block extensions, verifies block-capable files off-isolate with zero nested false positives, and matches no-space *TODO continuations', () async {
      final diskContents = <String, String>{
        '/repo/lib/a.dart':
            '  // TODO: explicit line comment\n  /* FIXME: inline block */\n',
        '/repo/lib/star_nospace.dart': '/*\n *TODO: no-space star continuation\n**FIXME: double-star continuation\n*/\n',
        '/repo/lib/nested_block.dart':
            '/*\n// TODO: nested inside block comment\n*/\n',
        '/repo/scripts/doc_nested.py': '"""\n// TODO: sample inside docstring\n# TODO: hash inside docstring\n * TODO: bullet inside docstring\n"""\n',
        '/repo/lib/block.dart': '/*\n  TODO: un-starred block line\n*/\n',
      };
      var fallbackReads = 0;
      final verifiedPaths = <String>[];

      final controller = TodoTreeController(
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/repo/config/app.yaml', [
            IdeTextMatch(2, 0, 5, '  note: yaml key should not trigger read'),
          ]),
          IdeFileMatches('/repo/scripts/build.sh', [
            IdeTextMatch(0, 0, 6, '# HACK: shell explicit'),
            IdeTextMatch(4, 0, 5, '  note: bare line in shell'),
          ]),
          IdeFileMatches('/repo/lib/a.dart', [
            IdeTextMatch(0, 0, 7, '  // TODO: explicit line comment'),
            IdeTextMatch(1, 0, 8, '  /* FIXME: inline block */'),
          ]),
          IdeFileMatches('/repo/lib/star_nospace.dart', [
            IdeTextMatch(1, 0, 7, ' *TODO: no-space star continuation'),
            IdeTextMatch(2, 0, 8, '**FIXME: double-star continuation'),
          ]),
          IdeFileMatches('/repo/lib/nested_block.dart', [
            IdeTextMatch(1, 0, 7, '// TODO: nested inside block comment'),
          ]),
          IdeFileMatches('/repo/scripts/doc_nested.py', [
            IdeTextMatch(1, 0, 7, '// TODO: sample inside docstring'),
            IdeTextMatch(2, 0, 7, '# TODO: hash inside docstring'),
            IdeTextMatch(3, 0, 7, ' * TODO: bullet inside docstring'),
          ]),
          IdeFileMatches('/repo/lib/block.dart', [
            IdeTextMatch(1, 0, 5, '  TODO: un-starred block line'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        read: (path) async {
          fallbackReads++;
          return diskContents[path] ?? '';
        },
        verifyFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async {
              verifiedPaths.addAll(paths);
              final matcher = TodoCommentMatcher(tags);
              return {
                for (final path in paths)
                  path: () {
                    final text = diskContents[path];
                    if (text == null) {
                      return const TodoLocalVerifyResult.missing();
                    }
                    if (!TodoCommentMatcher.hasBlockCommentDelimiter(text)) {
                      return const TodoLocalVerifyResult.noBlockComment();
                    }
                    return TodoLocalVerifyResult.matched(
                      matcher.matchText(text, maxMatches: maxMatchesPerFile),
                    );
                  }(),
              };
            },
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      // Non-block formats (.yaml, .sh) never triggered off-isolate verification.
      expect(verifiedPaths, isNot(contains('/repo/config/app.yaml')));
      expect(verifiedPaths, isNot(contains('/repo/scripts/build.sh')));
      // Off-isolate verifier handled all block-capable files with 0 fallback reads.
      expect(fallbackReads, 0);

      // Nested comments inside /* ... */ and """ ... """ produce zero false positives.
      expect(
        controller.itemsByFile.containsKey('/repo/lib/nested_block.dart'),
        isFalse,
      );
      expect(
        controller.itemsByFile.containsKey('/repo/scripts/doc_nested.py'),
        isFalse,
      );
      expect(
        controller.itemsByFile.containsKey('/repo/config/app.yaml'),
        isFalse,
      );

      // No-space `*TODO:` / `**FIXME:` continuations are accurately discovered.
      expect(
        controller.itemsByFile['/repo/lib/star_nospace.dart']
            ?.map((i) => (i.tag, i.line, i.text))
            .toList(),
        [
          ('TODO', 1, 'no-space star continuation'),
          ('FIXME', 2, 'double-star continuation'),
        ],
      );
      expect(
        controller.itemsByFile['/repo/lib/block.dart']?.single.text,
        'un-starred block line',
      );
      expect(
        controller.itemsByFile['/repo/scripts/build.sh']?.single.tag,
        'HACK',
      );
      expect(controller.totalCount, 6);
    });

    test('high-risk bare hits retain reserved verification budget even after many explicit hits', () async {
      final readPaths = <String>[];
      final controller = TodoTreeController(
        maxVerifyFilesPerScan: 8, // 6 regular + 2 reserved high-risk
        engine: (root, query) => Stream.fromIterable([
          for (var i = 0; i < 10; i++)
            IdeFileMatches('/repo/lib/explicit_$i.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: explicit $i'),
            ]),
          const IdeFileMatches('/repo/lib/bare_real.dart', [
            IdeTextMatch(1, 0, 5, '  TODO: inside block'),
          ]),
          const IdeFileMatches('/repo/lib/bare_fake.dart', [
            IdeTextMatch(1, 0, 5, '  note: dart named arg'),
          ]),
          const IdeTextSearchComplete(limitHit: false),
        ]),
        read: (path) async {
          readPaths.add(path);
          if (path == '/repo/lib/bare_real.dart') {
            return '/*\n  TODO: inside block\n*/\n';
          }
          if (path == '/repo/lib/bare_fake.dart') {
            return 'void f() { g(note: 1); }\n';
          }
          return '// TODO: explicit\n';
        },
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      // Total reads strictly capped at 8, and both high-risk bare files were
      // verified using the reserved quota slice.
      expect(readPaths.length, 8);
      expect(readPaths, contains('/repo/lib/bare_real.dart'));
      expect(readPaths, contains('/repo/lib/bare_fake.dart'));
      expect(
        controller.itemsByFile.containsKey('/repo/lib/bare_real.dart'),
        isTrue,
      );
      expect(
        controller.itemsByFile.containsKey('/repo/lib/bare_fake.dart'),
        isFalse,
      );
      // Explicit hits past the verification budget degrade gracefully to directItems.
      expect(controller.fileCount, 11);
    });

    test('P0 regression: SSH/Web verifyFiles returning null with multi-batch fallback reads never deadlocks scanning', () async {
      // Simulate SSH / Web: verifyFiles is wired (as in TodoTreeService) and
      // returns null so entries fall back to bounded concurrent `read` calls.
      // Emit > 24 files across two chunks while the first batch's reads are
      // still pending so both queues are simultaneously active.
      final stream = StreamController<Object>();
      final readCompleters = <String, Completer<String>>{};
      var batchCalls = 0;

      final controller = TodoTreeController(
        maxConcurrentReads: 4,
        engine: (root, query) => stream.stream,
        verifyFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async {
              batchCalls++;
              return null; // Force fallbackReadQueue (remote SSH / Web path).
            },
        read: (path) {
          final c = Completer<String>();
          readCompleters[path] = c;
          return c.future;
        },
      );
      addTearDown(() async {
        controller.dispose();
        await stream.close();
      });

      controller.setVisible(true);
      controller.setScope('/ssh/repo');

      // Batch 1 (24 files -> fills pendingVerifyQueue to verifyBatchSize and
      // flushes into fallbackReadQueue, occupying all 4 activeReads slots).
      for (var i = 0; i < 24; i++) {
        stream.add(
          IdeFileMatches('/ssh/repo/f_$i.dart', [
            IdeTextMatch(1, 0, 7, '  TODO: remote $i'),
          ]),
        );
      }
      await _waitUntil(() => readCompleters.length == 4);

      // Batch 2 arrives and stream completes while Batch 1 reads are still in flight.
      for (var i = 24; i < 36; i++) {
        stream.add(
          IdeFileMatches('/ssh/repo/f_$i.dart', [
            IdeTextMatch(1, 0, 7, '  TODO: remote $i'),
          ]),
        );
      }
      stream.add(const IdeTextSearchComplete(limitHit: false));

      // Drain all reads as they become active; must NEVER deadlock.
      var completed = 0;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (controller.scanning) {
        if (DateTime.now().isAfter(deadline)) {
          fail(
            'Deadlock detected: scanning stuck true after completing $completed/36 reads (batches=$batchCalls)',
          );
        }
        for (final entry in readCompleters.entries.toList()) {
          if (!entry.value.isCompleted) {
            final idx = entry.key.split('_').last.split('.').first;
            entry.value.complete('/*\n  TODO: remote $idx\n*/\n');
            completed++;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(controller.scanning, isFalse);
      expect(completed, 36);
      expect(controller.fileCount, 36);
      expect(controller.totalCount, 36);
    });

    test('hiding cancels in-flight scan, preserves pending watch dirtiness, tears down watches, and catches up on external changes when shown again', () async {
      final firstStream = StreamController<Object>();
      final secondStream = StreamController<Object>();
      final thirdStream = StreamController<Object>();
      var firstCancelled = false;
      firstStream.onCancel = () => firstCancelled = true;
      var scans = 0;

      final activeWatches = <String>{};
      final watchControllers = <String, StreamController<void>>{};

      final controller = TodoTreeController(
        engine: (root, query) {
          scans++;
          return switch (scans) {
            1 => firstStream.stream,
            2 => secondStream.stream,
            _ => thirdStream.stream,
          };
        },
        watch: (dir) {
          final sc = StreamController<void>.broadcast(
            onListen: () => activeWatches.add(dir),
            onCancel: () => activeWatches.remove(dir),
          );
          watchControllers[dir] = sc;
          return sc.stream;
        },
        watchDebounce: const Duration(milliseconds: 500),
      );
      addTearDown(() async {
        controller.dispose();
        await firstStream.close();
        await secondStream.close();
        await thirdStream.close();
        for (final c in watchControllers.values) {
          await c.close();
        }
      });

      controller.setVisible(true);
      controller.setScope('/repo');
      expect(scans, 1);
      expect(controller.scanning, isTrue);

      // Hiding mid-scan immediately cancels the underlying search stream.
      controller.setVisible(false);
      expect(firstCancelled, isTrue);
      expect(controller.scanning, isFalse);

      // Showing again automatically resumes a clean scan.
      controller.setVisible(true);
      expect(scans, 2);
      secondStream.add(
        const IdeFileMatches('/repo/lib/app.dart', [
          IdeTextMatch(0, 0, 7, '// TODO: before hide'),
        ]),
      );
      secondStream.add(const IdeTextSearchComplete(limitHit: false));
      await _waitUntil(() => !controller.scanning);

      // Wait for watches to attach, emit a watch event (still inside 500ms
      // debounce window), then hide immediately before debounce fires.
      await _waitUntil(() => activeWatches.isNotEmpty);
      watchControllers['/repo']?.add(null);
      controller.setVisible(false);
      await _waitUntil(() => activeWatches.isEmpty);

      // Re-showing MUST catch up (neither swallowing the pending watch event
      // nor staying blind to external disk edits while watches were down).
      controller.setVisible(true);
      expect(scans, 3);
      thirdStream.add(
        const IdeFileMatches('/repo/lib/app.dart', [
          IdeTextMatch(0, 0, 7, '// TODO: updated externally while hidden'),
        ]),
      );
      thirdStream.add(const IdeTextSearchComplete(limitHit: false));
      await _waitUntil(() => !controller.scanning);
      expect(
        controller.itemsByFile['/repo/lib/app.dart']?.single.text,
        'updated externally while hidden',
      );
    });

    test('hiding then editing/adding old-mtime file on disk updates cleanly on re-show via lightweight incremental dir check without full rescan', () async {
      final temp = await Directory.systemTemp.createTemp('baocode_todo_hide_');
      addTearDown(() async {
        if (temp.existsSync()) await temp.delete(recursive: true);
      });

      Future<File> writeFile(String rel, String content) async {
        final file = File(p.join(temp.path, rel));
        await file.parent.create(recursive: true);
        return file.writeAsString(content);
      }

      final aFile = await writeFile('lib/a.dart', '// TODO: before hide\n');
      final watchStreams = <String, StreamController<void>>{};
      final activeWatches = <String>{};
      var fullScans = 0;

      final controller = TodoTreeController(
        engine: (root, query) {
          fullScans++;
          return ideSearchText(root, query);
        },
        verifyFiles: verifyLocalTodoFiles,
        scanFiles: scanLocalTodoFiles,
        listDirectory: listLocalTodoDirectory,
        statFile: fileStamp,
        watch: (dir) {
          final sc = watchStreams[dir] ??= StreamController<void>.broadcast(
            onListen: () => activeWatches.add(dir),
            onCancel: () => activeWatches.remove(dir),
          );
          return sc.stream;
        },
        watchDebounce: const Duration(milliseconds: 30),
      );
      addTearDown(() async {
        controller.dispose();
        for (final c in watchStreams.values) {
          await c.close();
        }
      });

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);
      expect(fullScans, 1);
      expect(controller.totalCount, 1);

      final libDir = p.join(temp.path, 'lib');
      await _waitUntil(() => activeWatches.contains(libDir));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Hide: all watches are released.
      controller.setVisible(false);
      await _waitUntil(() => activeWatches.isEmpty);

      // While hidden, externally modify a.dart AND drop a brand-new file with
      // an OLD mtime (simulating `mv` / `cp -p` / `git checkout`).
      await aFile.writeAsString('// TODO: modified while hidden\n');
      final oldMtimeFile = await writeFile(
        'lib/restored.dart',
        '// FIXME: restored with old mtime\n',
      );
      await oldMtimeFile.setLastModified(
        DateTime.now().subtract(const Duration(days: 3)),
      );

      // Show again: incremental check catches both without full workspace rescan.
      controller.setVisible(true);
      await _waitUntil(() => controller.totalCount == 2);
      expect(fullScans, 1);
      expect(
        controller.itemsByFile[aFile.path]?.single.text,
        'modified while hidden',
      );
      expect(
        controller.itemsByFile[oldMtimeFile.path]?.single.text,
        'restored with old mtime',
      );
    });

    test('coalesces streaming notifications for 1,200 files / 6,000 todos and cancels engine at maxResults', () async {
      final stream = StreamController<Object>();
      var streamCancelled = false;
      stream.onCancel = () => streamCancelled = true;

      var notifications = 0;
      final controller = TodoTreeController(
        maxResults: 5000,
        streamFlushInterval: const Duration(milliseconds: 80),
        engine: (root, query) => stream.stream,
      );
      addTearDown(() async {
        controller.dispose();
        await stream.close();
      });
      controller.addListener(() => notifications++);

      controller.setVisible(true);
      controller.setScope('/mega');

      for (var f = 0; f < 1200; f++) {
        if (streamCancelled) break;
        stream.add(
          IdeFileMatches('/mega/pkg_${f ~/ 40}/file_$f.dart', [
            for (var k = 0; k < 5; k++)
              IdeTextMatch(k * 5, 0, 7, '// TODO: item $f-$k'),
          ]),
        );
        if (f % 300 == 299) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
      }

      await _waitUntil(() => !controller.scanning);

      expect(streamCancelled, isTrue);
      expect(controller.limitHit, isTrue);
      expect(controller.totalCount, 5000);
      expect(controller.fileCount, 1000);
      expect(notifications, lessThanOrEqualTo(10));
    });

    test('rapid consecutive scans and scope changes cancel stale streams and ignore stale async verifiers', () async {
      final streams = <StreamController<Object>>[];
      final cancelled = <bool>[];
      final verifyCompleters =
          <Completer<Map<String, TodoLocalVerifyResult>?>>[];

      final controller = TodoTreeController(
        engine: (root, query) {
          final idx = streams.length;
          cancelled.add(false);
          final sc = StreamController<Object>();
          sc.onCancel = () => cancelled[idx] = true;
          streams.add(sc);
          return sc.stream;
        },
        verifyFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) {
              final c = Completer<Map<String, TodoLocalVerifyResult>?>();
              verifyCompleters.add(c);
              return c.future;
            },
      );
      addTearDown(() async {
        controller.dispose();
        for (final s in streams) {
          await s.close();
        }
      });

      controller.setVisible(true);
      controller.setScope('/repo-1');
      streams[0].add(
        const IdeFileMatches('/repo-1/a.dart', [
          IdeTextMatch(1, 0, 5, '  TODO: stale block'),
        ]),
      );
      streams[0].add(const IdeTextSearchComplete(limitHit: false));
      await _waitUntil(() => verifyCompleters.length == 1);

      controller.scan('/repo-1');
      controller.setScope('/repo-2');
      expect(cancelled[0], isTrue);
      expect(cancelled[1], isTrue);

      verifyCompleters[0].complete({
        '/repo-1/a.dart': const TodoLocalVerifyResult.matched([
          TodoCommentMatch(
            tag: 'TODO',
            line: 1,
            tagStart: 2,
            tagEnd: 6,
            text: 'stale block',
            lineText: '  TODO: stale block',
          ),
        ]),
      });

      streams[2].add(
        const IdeFileMatches('/repo-2/fresh.dart', [
          IdeTextMatch(0, 0, 7, '// FIXME: fresh repo-2'),
        ]),
      );
      streams[2].add(const IdeTextSearchComplete(limitHit: false));
      await _waitUntil(() => verifyCompleters.length == 2);
      verifyCompleters[1].complete({
        '/repo-2/fresh.dart': const TodoLocalVerifyResult.noBlockComment(),
      });
      await _waitUntil(() => !controller.scanning);

      expect(controller.itemsByFile.keys, ['/repo-2/fresh.dart']);
      expect(controller.totalCount, 1);
    });

    test(
      'skips ultra-long minified lines and oversized verification files safely',
      () async {
        final hugeLine = '${'x' * 60000}// TODO: minified bundle';
        final oversizedContent =
            '/*\n  TODO: huge file\n*/\n${'a' * (200 * 1024)}';

        final controller = TodoTreeController(
          maxVerifyFileBytes: 64 * 1024,
          engine: (root, query) => Stream.fromIterable([
            IdeFileMatches('/repo/dist/bundle.min.js', [
              IdeTextMatch(0, 60000, 60007, hugeLine),
            ]),
            const IdeFileMatches('/repo/lib/big.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: explicit kept'),
              IdeTextMatch(1, 0, 5, '  TODO: bare inside oversized'),
            ]),
            const IdeTextSearchComplete(limitHit: false),
          ]),
          read: (path) async => oversizedContent,
        );
        addTearDown(controller.dispose);

        controller.setVisible(true);
        controller.setScope('/repo');
        await _waitUntil(() => controller.hasScanned && !controller.scanning);

        expect(
          controller.itemsByFile.containsKey('/repo/dist/bundle.min.js'),
          isFalse,
        );
        expect(controller.itemsByFile['/repo/lib/big.dart']?.length, 1);
        expect(
          controller.itemsByFile['/repo/lib/big.dart']?.single.text,
          'explicit kept',
        );
      },
    );

    test('single-directory watch updates incrementally, clears ghost todos on deleted subdir, and coalesces watch storm into one rescan', () async {
      final temp = await Directory.systemTemp.createTemp('baocode_todo_watch_');
      addTearDown(() async {
        if (temp.existsSync()) await temp.delete(recursive: true);
      });

      Future<File> writeFile(String rel, String content) async {
        final file = File(p.join(temp.path, rel));
        await file.parent.create(recursive: true);
        return file.writeAsString(content);
      }

      final aFile = await writeFile('lib/a.dart', '// TODO: initial a\n');
      await writeFile('lib/untouched.dart', 'void untouched() {}\n');
      await writeFile('other/b.dart', '// FIXME: initial b\n');
      await writeFile(
        'sub/nested/ghost.dart',
        '// BUG: inside removable dir\n',
      );

      var fullScans = 0;
      var batchScans = 0;
      final watchStreams = <String, StreamController<void>>{};
      final activeWatches = <String>{};

      final controller = TodoTreeController(
        engine: (root, query) {
          fullScans++;
          return ideSearchText(root, query);
        },
        verifyFiles: verifyLocalTodoFiles,
        scanFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) {
              batchScans++;
              return scanLocalTodoFiles(
                paths,
                tags: tags,
                maxMatchesPerFile: maxMatchesPerFile,
                maxBytes: maxBytes,
              );
            },
        listDirectory: listLocalTodoDirectory,
        statFile: fileStamp,
        watch: (dir) {
          final sc = watchStreams[dir] ??= StreamController<void>.broadcast(
            onListen: () => activeWatches.add(dir),
            onCancel: () => activeWatches.remove(dir),
          );
          return sc.stream;
        },
        watchDebounce: const Duration(milliseconds: 30),
        maxIncrementalWatchDirs: 2,
      );
      addTearDown(() async {
        controller.dispose();
        for (final c in watchStreams.values) {
          await c.close();
        }
      });

      controller.setVisible(true);
      controller.setScope(temp.path);
      await _waitUntil(() => controller.hasScanned && !controller.scanning);
      expect(fullScans, 1);
      expect(controller.totalCount, 3);

      final libDir = p.join(temp.path, 'lib');
      final subNestedDir = p.join(temp.path, 'sub', 'nested');
      await _waitUntil(
        () =>
            activeWatches.contains(libDir) &&
            activeWatches.contains(subNestedDir),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Modify a.dart externally and fire directory watch for `lib` only.
      await aFile.writeAsString('// TODO: updated a\n// HACK: added in a\n');
      watchStreams[libDir]!.add(null);
      await _waitUntil(() => controller.totalCount == 4);
      expect(fullScans, 1);
      expect(batchScans, greaterThanOrEqualTo(1));

      // Delete the whole `sub/` directory and fire ONLY parent root watch ->
      // ghost todos under `sub/nested/ghost.dart` and its watch must be purged!
      await Directory(p.join(temp.path, 'sub')).delete(recursive: true);
      watchStreams[temp.path]!.add(null);
      await _waitUntil(() => controller.totalCount == 3);
      expect(fullScans, 1);
      expect(
        controller.itemsByFile.containsKey(
          p.join(temp.path, 'sub', 'nested', 'ghost.dart'),
        ),
        isFalse,
      );
      expect(activeWatches.contains(subNestedDir), isFalse);

      // Deleting a direct file in watched dir drops it without full rescan.
      await aFile.delete();
      watchStreams[libDir]!.add(null);
      await _waitUntil(() => controller.totalCount == 1);
      expect(fullScans, 1);
      expect(controller.itemsByFile.containsKey(aFile.path), isFalse);

      // Watch storm across > maxIncrementalWatchDirs directories coalesces into
      // exactly one full workspace rescan.
      await writeFile('other/c.dart', '// BUG: storm file\n');
      final otherDir = p.join(temp.path, 'other');
      watchStreams[temp.path]?.add(null);
      watchStreams[libDir]?.add(null);
      watchStreams[otherDir]?.add(null);
      await _waitUntil(() => fullScans == 2 && !controller.scanning);
      expect(controller.totalCount, 2);
    });

    test('conservatively rescans when watch fires before async subdir baseline initializes', () async {
      var fullScans = 0;
      final watchStreams = <String, StreamController<void>>{};
      final initListCompleter =
          Completer<({bool exists, List<TodoDirEntry> entries})?>();
      var listCalls = 0;

      final controller = TodoTreeController(
        engine: (root, query) {
          fullScans++;
          return Stream.fromIterable(const [
            IdeFileMatches('/repo/a.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: root'),
            ]),
            IdeTextSearchComplete(limitHit: false),
          ]);
        },
        listDirectory: (dir) {
          listCalls++;
          // First call is async baseline initialization (hold it pending).
          if (listCalls == 1) return initListCompleter.future;
          // Second call is watch flush seeing a newly created subdirectory.
          return Future.value((
            exists: true,
            entries: const [
              TodoDirEntry(path: '/repo/a.dart', isDirectory: false),
              TodoDirEntry(path: '/repo/new_sub', isDirectory: true),
            ],
          ));
        },
        watch: (dir) =>
            (watchStreams[dir] ??= StreamController<void>.broadcast()).stream,
        watchDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        controller.dispose();
        if (!initListCompleter.isCompleted) initListCompleter.complete(null);
        for (final c in watchStreams.values) {
          await c.close();
        }
      });

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => !controller.scanning);
      await _waitUntil(() => watchStreams.containsKey('/repo'));

      // Fire watch BEFORE baseline initListCompleter completes.
      watchStreams['/repo']!.add(null);
      await _waitUntil(() => fullScans == 2 && !controller.scanning);
      expect(fullScans, 2);
    });

    test('P2 regressions: batch scanFiles coalesces multi-file refresh, binary clears old todos, and stamp race does not cache stale stamp', () async {
      var batchScanCalls = 0;
      var lastBatchSize = 0;
      var fileText = '// TODO: v1\n';
      var currentStamp = (1000000, 12);
      var readCount = 0;

      final controller = TodoTreeController(
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/repo/a.dart', [
            IdeTextMatch(0, 0, 7, '// TODO: v1'),
          ]),
          IdeFileMatches('/repo/b.dart', [
            IdeTextMatch(0, 0, 7, '// TODO: b1'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        scanFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async {
              batchScanCalls++;
              lastBatchSize = paths.length;
              final out = <String, TodoLocalVerifyResult>{};
              for (final path in paths) {
                if (path == '/repo/b.dart') {
                  // File turned binary -> old todo must be removed.
                  out[path] = const TodoLocalVerifyResult.binary();
                } else {
                  readCount++;
                  final text = fileText;
                  // Simulate concurrent edit during read on first refresh.
                  if (readCount == 1) {
                    currentStamp = (2000000, 12);
                    fileText = '// TODO: v2\n';
                  }
                  out[path] = TodoLocalVerifyResult.matched(
                    TodoCommentMatcher(tags).matchText(text),
                  );
                }
              }
              return out;
            },
        statFile: (path) async => currentStamp,
        listDirectory: (dir) async => (
          exists: true,
          entries: const [
            TodoDirEntry(path: '/repo/a.dart', isDirectory: false),
          ],
        ),
        watch: (dir) => const Stream.empty(),
        refreshDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => !controller.scanning);
      expect(controller.totalCount, 2);

      // Multi-file refresh coalesces into a single batch scanFiles call.
      controller.refreshFiles(['/repo/a.dart', '/repo/b.dart']);
      await _waitUntil(() => batchScanCalls == 1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lastBatchSize, 2);
      // Binary file b.dart had its old todo removed cleanly.
      expect(controller.itemsByFile.containsKey('/repo/b.dart'), isFalse);
      // Because a.dart changed mid-read, its stamp was NOT cached; a subsequent
      // refresh picks up v2 without being skipped.
      controller.refreshFiles(['/repo/a.dart']);
      await _waitUntil(
        () => controller.itemsByFile['/repo/a.dart']?.single.text == 'v2',
      );
      expect(controller.itemsByFile['/repo/a.dart']?.single.text, 'v2');
    });

    test('hidden small refreshFiles catch up incrementally on show without full rescan; huge batch rescans once', () async {
      final files = <String, String>{
        '/repo/a.dart': '// TODO: a1\n',
        '/repo/b.dart': '// TODO: b1\n',
      };
      var scans = 0;
      var readCount = 0;

      final controller = TodoTreeController(
        engine: (root, query) {
          scans++;
          final re = query.toRegExp();
          return Stream.fromIterable([
            for (final MapEntry(:key, :value) in files.entries)
              if (ideMatchLines(value, re).isNotEmpty)
                IdeFileMatches(key, ideMatchLines(value, re)),
            const IdeTextSearchComplete(limitHit: false),
          ]);
        },
        read: (path) async {
          readCount++;
          return files[path] ?? '';
        },
        refreshDebounce: const Duration(milliseconds: 20),
        maxIncrementalRefreshFiles: 3,
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => !controller.scanning);
      expect(scans, 1);
      final readsAfterInitial = readCount;

      // Hide panel, edit 1 file while hidden -> must not read or rescan yet.
      controller.setVisible(false);
      files['/repo/a.dart'] = '// TODO: a2\n// FIXME: a3\n';
      controller.refreshFiles(['/repo/a.dart']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(scans, 1);
      expect(readCount, readsAfterInitial);

      // Show panel -> catches up incrementally on a.dart without full rescan.
      controller.setVisible(true);
      await _waitUntil(() => controller.totalCount == 3);
      expect(scans, 1);
      expect(readCount, readsAfterInitial + 1);

      // Massive burst (> maxIncrementalRefreshFiles) coalesces to one rescan.
      controller.refreshFiles([for (var i = 0; i < 10; i++) '/repo/f$i.dart']);
      await _waitUntil(() => scans == 2 && !controller.scanning);
      expect(scans, 2);
    });

    test('virtualized TodoTreeRowList handles 2,000 files / 10,000 todos with O(1) lookup and fast filtering', () async {
      final controller = TodoTreeController(
        maxResults: 12000,
        engine: (root, query) => Stream.fromIterable([
          for (var f = 0; f < 2000; f++)
            IdeFileMatches(
              '/repo/pkg_${(f ~/ 50).toString().padLeft(2, '0')}/file_${f.toString().padLeft(4, '0')}.dart',
              [
                for (var k = 0; k < 5; k++)
                  IdeTextMatch(
                    k * 10,
                    0,
                    7,
                    '// ${k.isEven ? 'TODO' : 'FIXME'}: task $f-$k tag_${f % 20}',
                  ),
              ],
            ),
          const IdeTextSearchComplete(limitHit: false),
        ]),
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(controller.fileCount, 2000);
      expect(controller.totalCount, 10000);

      final rows = controller.rows;
      expect(rows, isA<TodoTreeRowList>());
      expect(rows.length, 12000); // 2,000 group rows + 10,000 item rows
      expect(controller.visibleGroupCount, 2000);
      expect(controller.visibleItemCount, 10000);
      expect(controller.anyExpanded, isTrue);

      final firstGroup = rows[0] as TodoTreeGroupRow;
      expect(firstGroup.label, 'file_0000.dart');
      expect(firstGroup.count, 5);
      final midRow = rows[6003] as TodoTreeItemRow;
      expect(midRow.item.text, contains('task 1000-2'));
      final lastItem = rows[11999] as TodoTreeItemRow;
      expect(lastItem.item.text, contains('task 1999-4'));

      controller.select(lastItem);
      expect(controller.selectedIndex, 11999);
      expect(controller.groupRowIndex(lastItem.groupId), 11994);

      controller.toggleGroup(firstGroup.id);
      expect(controller.rows.length, 11995);
      expect(controller.selectedIndex, 11994);

      controller.filter = 'tag_';
      expect(controller.visibleItemCount, 10000);
      controller.filter = 'tag_19';
      expect(controller.visibleGroupCount, 100);
      expect(controller.visibleItemCount, 500);
      controller.filter = 'task 1999-4';
      expect(controller.visibleGroupCount, 1);
      expect(controller.visibleItemCount, 1);

      controller.filter = '';
      controller.groupMode = TodoGroupMode.byTag;
      expect(controller.visibleGroupCount, 2);
      expect(controller.visibleItemCount, 10000);
      expect(controller.rows.length, 10002);

      controller.collapseAll();
      expect(controller.anyExpanded, isFalse);
      expect(controller.rows.length, 2);
      controller.expandAll();
      expect(controller.rows.length, 10002);
    });

    test('P1 regression: incremental refreshFiles on >maxVerifyFileBytes file preserves existing todos instead of wiping them', () async {
      final oversizedText = '// TODO: kept in huge file\n${'a' * (128 * 1024)}';
      var returnBinary = false;
      var readFallbackCalls = 0;

      // Case A: off-isolate scanFiles returns `skipped` for oversized file.
      final batchController = TodoTreeController(
        maxVerifyFileBytes: 64 * 1024,
        refreshDebounce: const Duration(milliseconds: 20),
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/repo/lib/huge.dart', [
            IdeTextMatch(0, 0, 7, '// TODO: kept in huge file'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        verifyFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async => {
              for (final p in paths) p: const TodoLocalVerifyResult.skipped(),
            },
        scanFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async => {
              for (final p in paths)
                p: returnBinary
                    ? const TodoLocalVerifyResult.binary()
                    : const TodoLocalVerifyResult.skipped(),
            },
        read: (path) async {
          readFallbackCalls++;
          return oversizedText;
        },
      );
      addTearDown(batchController.dispose);

      batchController.setVisible(true);
      batchController.setScope('/repo');
      await _waitUntil(() => !batchController.scanning);
      expect(batchController.totalCount, 1);
      expect(
        batchController.itemsByFile['/repo/lib/huge.dart']?.single.text,
        'kept in huge file',
      );

      // Incremental refresh on oversized file keeps existing todos and avoids
      // falling back into `LocalFiles.read`.
      batchController.refreshFiles(['/repo/lib/huge.dart']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(readFallbackCalls, 0);
      expect(batchController.totalCount, 1);
      expect(
        batchController.itemsByFile['/repo/lib/huge.dart']?.single.text,
        'kept in huge file',
      );

      // When file actually becomes binary, old todos ARE cleared.
      returnBinary = true;
      batchController.refreshFiles(['/repo/lib/huge.dart']);
      await _waitUntil(() => batchController.totalCount == 0);
      expect(
        batchController.itemsByFile.containsKey('/repo/lib/huge.dart'),
        isFalse,
      );

      // Case B: reader-only path (e.g. remote SSH) returns >maxVerifyFileBytes.
      final readerController = TodoTreeController(
        maxVerifyFileBytes: 64 * 1024,
        refreshDebounce: const Duration(milliseconds: 20),
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/ssh/huge.dart', [
            IdeTextMatch(0, 0, 7, '// TODO: kept over ssh'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        read: (path) async => oversizedText,
      );
      addTearDown(readerController.dispose);

      readerController.setVisible(true);
      readerController.setScope('/ssh');
      await _waitUntil(() => !readerController.scanning);
      expect(readerController.totalCount, 1);

      readerController.refreshFiles(['/ssh/huge.dart']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(readerController.totalCount, 1);
      expect(
        readerController.itemsByFile['/ssh/huge.dart']?.single.text,
        'kept over ssh',
      );
    });

    test('P2 regression: .toml multiline strings produce zero false positives while keeping real # TODO comments', () async {
      const tomlContent = '''
title = "demo"
desc = """
# TODO: inside toml triple-double string
"""
other = \'\'\'
# FIXME: inside toml triple-single string
\'\'\'
# TODO: real toml comment
''';
      var verified = false;
      final controller = TodoTreeController(
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/repo/Cargo.toml', [
            IdeTextMatch(2, 0, 7, '# TODO: inside toml triple-double string'),
            IdeTextMatch(5, 0, 8, '# FIXME: inside toml triple-single string'),
            IdeTextMatch(7, 0, 7, '# TODO: real toml comment'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        verifyFiles:
            (
              paths, {
              required tags,
              required maxMatchesPerFile,
              required maxBytes,
            }) async {
              verified = paths.contains('/repo/Cargo.toml');
              final matcher = TodoCommentMatcher(tags);
              return {
                '/repo/Cargo.toml': TodoLocalVerifyResult.matched(
                  matcher.matchText(tomlContent, maxMatches: maxMatchesPerFile),
                ),
              };
            },
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      expect(verified, isTrue);
      expect(controller.totalCount, 1);
      expect(
        controller.itemsByFile['/repo/Cargo.toml']?.single.text,
        'real toml comment',
      );
    });

    test('P3 regressions: scan onError invalidates in-flight verifiers and closed watch stream self-heals on next sync', () async {
      // 1) Scan onError increments generation so late verifier results are ignored.
      final errStream = StreamController<Object>();
      final lateVerify = Completer<Map<String, TodoLocalVerifyResult>?>();
      final errController = TodoTreeController(
        engine: (root, query) => errStream.stream,
        verifyFiles: (
          paths, {
          required tags,
          required maxMatchesPerFile,
          required maxBytes,
        }) => lateVerify.future,
      );
      addTearDown(() async {
        errController.dispose();
        await errStream.close();
      });

      errController.setVisible(true);
      errController.setScope('/repo');
      errStream.add(
        const IdeFileMatches('/repo/a.dart', [
          IdeTextMatch(0, 0, 7, '// TODO: before error'),
        ]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      errStream.addError(StateError('remote stream dropped'));
      await _waitUntil(() => !errController.scanning);
      expect(errController.error, contains('remote stream dropped'));

      lateVerify.complete({
        '/repo/a.dart': const TodoLocalVerifyResult.matched([
          TodoCommentMatch(
            tag: 'TODO',
            line: 0,
            tagStart: 3,
            tagEnd: 7,
            text: 'before error',
            lineText: '// TODO: before error',
          ),
        ]),
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(errController.totalCount, 0);

      // 2) Closed watch subscription removes its stale entry so future watch
      // setup can re-attach a live stream.
      var watchSubscriptions = 0;
      var scans = 0;
      late StreamController<void> firstWatch;
      late StreamController<void> secondWatch;
      final watchController = TodoTreeController(
        engine: (root, query) {
          scans++;
          return Stream.fromIterable(const [
            IdeFileMatches('/repo/a.dart', [
              IdeTextMatch(0, 0, 7, '// TODO: keep'),
            ]),
            IdeTextSearchComplete(limitHit: false),
          ]);
        },
        read: (path) async => '// TODO: refreshed\n',
        watch: (dir) {
          watchSubscriptions++;
          if (watchSubscriptions == 1) {
            firstWatch = StreamController<void>();
            return firstWatch.stream;
          }
          secondWatch = StreamController<void>();
          return secondWatch.stream;
        },
        refreshDebounce: const Duration(milliseconds: 20),
        watchDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        watchController.dispose();
        await firstWatch.close();
        if (watchSubscriptions >= 2) await secondWatch.close();
      });

      watchController.setVisible(true);
      watchController.setScope('/repo');
      await _waitUntil(() => watchSubscriptions == 1);

      // Simulate remote disconnect / directory recreate closing the stream.
      await firstWatch.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Next watch setup (triggered by an incremental refresh) re-subscribes.
      watchController.refreshFiles(['/repo/a.dart']);
      await _waitUntil(() => watchSubscriptions == 2);

      // New watch stream is alive and triggers rescan on event.
      secondWatch.add(null);
      await _waitUntil(() => scans == 2 && !watchController.scanning);
      expect(scans, 2);
    });
  });
}
