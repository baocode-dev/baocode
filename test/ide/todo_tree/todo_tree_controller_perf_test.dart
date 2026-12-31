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
    test('explicit comments incur zero secondary reads and skip non-block extensions', () async {
      var readCalls = 0;
      final readPaths = <String>[];

      final controller = TodoTreeController(
        engine: (root, query) => Stream.fromIterable(const [
          IdeFileMatches('/repo/lib/a.dart', [
            IdeTextMatch(1, 0, 7, '  // TODO: explicit line comment'),
            IdeTextMatch(5, 0, 8, '  /* FIXME: inline block */'),
          ]),
          IdeFileMatches('/repo/lib/b.dart', [
            IdeTextMatch(3, 0, 7, ' * BUG: starred block line'),
          ]),
          IdeFileMatches('/repo/config/app.yaml', [
            // Bare `note:` in YAML cannot be inside /* ... */ or """ ... """.
            IdeTextMatch(2, 0, 5, '  note: yaml key should not trigger read'),
          ]),
          IdeFileMatches('/repo/scripts/build.sh', [
            IdeTextMatch(0, 0, 6, '# HACK: shell explicit'),
            IdeTextMatch(4, 0, 5, '  note: bare line in shell'),
          ]),
          IdeFileMatches('/repo/lib/block.dart', [
            IdeTextMatch(1, 0, 5, '  TODO: un-starred block line'),
          ]),
          IdeTextSearchComplete(limitHit: false),
        ]),
        read: (path) async {
          readCalls++;
          readPaths.add(path);
          if (path == '/repo/lib/block.dart') {
            return '/*\n  TODO: un-starred block line\n*/\n';
          }
          return '';
        },
      );
      addTearDown(controller.dispose);

      controller.setVisible(true);
      controller.setScope('/repo');
      await _waitUntil(() => controller.hasScanned && !controller.scanning);

      // Only the single file with a bare line in a block-comment-capable
      // language triggered a secondary verification read.
      expect(readCalls, 1);
      expect(readPaths, ['/repo/lib/block.dart']);
      expect(controller.totalCount, 5);
      expect(controller.fileCount, 4);
      expect(
        controller.itemsByFile.containsKey('/repo/config/app.yaml'),
        isFalse,
      );
    });

    test('hiding cancels in-flight scan and tears down watches, then catches up when shown again', () async {
      final firstStream = StreamController<Object>();
      final secondStream = StreamController<Object>();
      var firstCancelled = false;
      firstStream.onCancel = () => firstCancelled = true;
      var scans = 0;

      final activeWatches = <String>{};
      final watchControllers = <String, StreamController<void>>{};

      final controller = TodoTreeController(
        engine: (root, query) {
          scans++;
          return scans == 1 ? firstStream.stream : secondStream.stream;
        },
        watch: (dir) {
          final sc = StreamController<void>.broadcast(
            onListen: () => activeWatches.add(dir),
            onCancel: () => activeWatches.remove(dir),
          );
          watchControllers[dir] = sc;
          return sc.stream;
        },
      );
      addTearDown(() async {
        controller.dispose();
        await firstStream.close();
        await secondStream.close();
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

      // Showing again automatically resumes a clean scan because the previous
      // scan was aborted before finishing.
      controller.setVisible(true);
      expect(scans, 2);
      expect(controller.scanning, isTrue);

      secondStream.add(
        const IdeFileMatches('/repo/lib/app.dart', [
          IdeTextMatch(0, 0, 7, '// TODO: done'),
        ]),
      );
      secondStream.add(const IdeTextSearchComplete(limitHit: false));
      await _waitUntil(() => !controller.scanning);

      // Wait for watch setup, then hide and confirm all watches are released.
      await _waitUntil(() => activeWatches.isNotEmpty);
      controller.setVisible(false);
      await _waitUntil(() => activeWatches.isEmpty);

      // Re-showing a cleanly scanned workspace does NOT trigger a redundant
      // full rescan when nothing changed while hidden.
      controller.setVisible(true);
      expect(scans, 2);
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

      // Stream 1,200 files x 5 items = 6,000 items across several chunks.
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

      // Underlying engine stream was cancelled immediately upon reaching cap.
      expect(streamCancelled, isTrue);
      expect(controller.limitHit, isTrue);
      expect(controller.totalCount, 5000);
      expect(controller.fileCount, 1000);
      // Coalesced notifications stay orders of magnitude below 1,000 files.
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

      // Trigger rapid refresh and then scope switch before old verifier finishes.
      controller.scan('/repo-1');
      controller.setScope('/repo-2');
      expect(cancelled[0], isTrue);
      expect(cancelled[1], isTrue);

      // Complete the stale verifier from repo-1 after repo-2 started.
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

        // Minified line dropped; oversized file skipped full re-parse while
        // keeping its explicit fast-path match.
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

    test('single-directory watch updates incrementally without full rescan, while watch storm coalesces into one rescan', () async {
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

      var fullScans = 0;
      var singleScans = 0;
      final watchStreams = <String, StreamController<void>>{};

      final controller = TodoTreeController(
        engine: (root, query) {
          fullScans++;
          return ideSearchText(root, query);
        },
        verifyFiles: verifyLocalTodoFiles,
        scanFile:
            (path, {required tags, required maxMatches, required maxBytes}) {
              singleScans++;
              return scanLocalTodoFile(
                path,
                tags: tags,
                maxMatches: maxMatches,
                maxBytes: maxBytes,
              );
            },
        listDirectory: listLocalTodoDirectory,
        statFile: fileStamp,
        watch: (dir) =>
            (watchStreams[dir] ??= StreamController<void>.broadcast()).stream,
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
      expect(controller.totalCount, 2);

      // Wait for watches and initial subdir snapshots to attach.
      final libDir = p.join(temp.path, 'lib');
      await _waitUntil(() => watchStreams.containsKey(libDir));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Modify a.dart externally and fire directory watch for `lib` only.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await aFile.writeAsString('// TODO: updated a\n// HACK: added in a\n');
      watchStreams[libDir]!.add(null);

      await _waitUntil(() => controller.totalCount == 3);
      // Handled incrementally: zero full workspace rescan!
      expect(fullScans, 1);
      expect(singleScans, greaterThanOrEqualTo(1));

      // Deleting a file in watched dir drops it without full rescan.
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
      expect(readCount, 0);

      // Hide panel, edit 1 file while hidden -> must not read or rescan yet.
      controller.setVisible(false);
      files['/repo/a.dart'] = '// TODO: a2\n// FIXME: a3\n';
      controller.refreshFiles(['/repo/a.dart']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(scans, 1);
      expect(readCount, 0);

      // Show panel -> catches up incrementally on a.dart without full rescan.
      controller.setVisible(true);
      await _waitUntil(() => controller.totalCount == 3);
      expect(scans, 1);
      expect(readCount, 1);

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

      // Random access at start, middle, and end matches exact group/item order.
      final firstGroup = rows[0] as TodoTreeGroupRow;
      expect(firstGroup.label, 'file_0000.dart');
      expect(firstGroup.count, 5);
      final midRow = rows[6003] as TodoTreeItemRow;
      expect(midRow.item.text, contains('task 1000-2'));
      final lastItem = rows[11999] as TodoTreeItemRow;
      expect(lastItem.item.text, contains('task 1999-4'));

      // Selection & group index lookup work accurately across 12,000 rows.
      controller.select(lastItem);
      expect(controller.selectedIndex, 11999);
      expect(controller.groupRowIndex(lastItem.groupId), 11994);

      // Collapsing one group drops only its 5 children without re-sorting.
      controller.toggleGroup(firstGroup.id);
      expect(controller.rows.length, 11995);
      expect(controller.selectedIndex, 11994);

      // Incremental forward filter narrows cleanly.
      controller.filter = 'tag_';
      expect(controller.visibleItemCount, 10000);
      controller.filter = 'tag_19';
      expect(controller.visibleGroupCount, 100);
      expect(controller.visibleItemCount, 500);
      controller.filter = 'task 1999-4';
      expect(controller.visibleGroupCount, 1);
      expect(controller.visibleItemCount, 1);

      // Group by tag aggregates cleanly on large dataset.
      controller.filter = '';
      controller.groupMode = TodoGroupMode.byTag;
      expect(controller.visibleGroupCount, 2); // TODO & FIXME
      expect(controller.visibleItemCount, 10000);
      expect(controller.rows.length, 10002);

      // Collapse all -> only 2 tag headers remain.
      controller.collapseAll();
      expect(controller.anyExpanded, isFalse);
      expect(controller.rows.length, 2);
      controller.expandAll();
      expect(controller.rows.length, 10002);
    });
  });
}
