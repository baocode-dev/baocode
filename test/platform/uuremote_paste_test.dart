import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/platform/uuremote_paste.dart' show PasteboardState;
import 'package:baocode/platform/uuremote_paste_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('UuRemotePasteResolver.isSentinelPath', () {
    test('matches macOS UU Remote clipboard sentinel paths', () {
      expect(
        UuRemotePasteResolver.isSentinelPath(
          '/Users/alice/Library/Application Support/'
          'com.netease.uuremote.server/Clipboard/'
          '.uuremote_aeawt112973859705672',
        ),
        isTrue,
      );
      expect(
        UuRemotePasteResolver.isSentinelPath(
          r'C:\temp\com.netease.uuremote.server\Clipboard\.uuremote_123',
        ),
        isTrue,
      );
    });

    test('rejects ordinary files and non-clipboard paths', () {
      expect(
        UuRemotePasteResolver.isSentinelPath('/Users/alice/Desktop/shot.png'),
        isFalse,
      );
      expect(
        UuRemotePasteResolver.isSentinelPath(
          '/Users/alice/Desktop/.uuremote_123',
        ),
        isFalse,
      );
      expect(
        UuRemotePasteResolver.isSentinelPath(
          '/Users/alice/Library/Application Support/'
          'com.netease.uuremote.server/Download/.uuremote_123',
        ),
        isFalse,
      );
      expect(
        UuRemotePasteResolver.isSentinelPath(
          '/Users/alice/Library/Application Support/'
          'com.netease.uuremote.server/Clipboard/photo.png',
        ),
        isFalse,
      );
    });
  });

  group('UuRemotePasteResolver.resolve', () {
    late Directory root;
    late Directory clipboardDir;
    late Directory stagingParent;
    late Directory cacheRoot;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('uuremote_paste_test_');
      clipboardDir = Directory(
        p.join(root.path, 'com.netease.uuremote.server', 'Clipboard'),
      );
      stagingParent = Directory(p.join(root.path, 'home'));
      cacheRoot = Directory(p.join(root.path, 'cache'));
      await clipboardDir.create(recursive: true);
      await stagingParent.create(recursive: true);
      await cacheRoot.create(recursive: true);
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    File createSentinel(String name, {List<int> bytes = const []}) {
      final file = File(p.join(clipboardDir.path, name));
      file.writeAsBytesSync(bytes);
      return file;
    }

    UuRemotePasteResolver makeResolver({
      Duration initialTimeout = const Duration(seconds: 2),
      Duration transferTimeout = const Duration(seconds: 5),
      Future<PasteboardState?> Function()? readPasteboardState,
      Duration pendingClearWindow = const Duration(seconds: 5),
      DateTime Function()? now,
    }) => UuRemotePasteResolver(
      stagingParent: () => stagingParent.path,
      cacheRoot: () => cacheRoot.path,
      readPasteboardState: readPasteboardState,
      pollInterval: const Duration(milliseconds: 15),
      initialTimeout: initialTimeout,
      transferTimeout: transferTimeout,
      settleDuration: const Duration(milliseconds: 50),
      zeroByteSettleDuration: const Duration(milliseconds: 100),
      pendingClearWindow: pendingClearWindow,
      now: now,
    );

    /// Simulates `com.netease.uuremote.server` watching [stagingParent] for a
    /// copied sentinel and replacing it with the real file(s).
    Timer startFakeUuRemote({
      required String sentinelName,
      required Future<void> Function(Directory dir) onTrigger,
      void Function()? onTriggeredCount,
    }) {
      final handled = <String>{};
      return Timer.periodic(const Duration(milliseconds: 10), (timer) async {
        if (!await stagingParent.exists()) return;
        await for (final entity in stagingParent.list(followLinks: false)) {
          if (entity is! Directory || handled.contains(entity.path)) continue;
          final sentinel = File(p.join(entity.path, sentinelName));
          if (!await sentinel.exists()) continue;
          handled.add(entity.path);
          onTriggeredCount?.call();
          await sentinel.delete();
          await onTrigger(entity);
        }
      });
    }

    test(
      'materializes 0-byte sentinel into real image and cleans staging',
      () async {
        final sentinel = createSentinel('.uuremote_aeawt112973859705672');
        final pngBytes = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2];
        final timer = startFakeUuRemote(
          sentinelName: '.uuremote_aeawt112973859705672',
          onTrigger: (dir) async {
            await File(p.join(dir.path, '6cbaa4d82bc8c82b2a4db3fca62e5371.png'))
                .writeAsBytes(pngBytes);
          },
        );
        addTearDown(timer.cancel);

        final resolver = makeResolver();
        final resolved = await resolver.resolve([ComposerFile(sentinel.path)]);

        expect(resolved, hasLength(1));
        expect(resolved.single.directory, isFalse);
        expect(resolved.single.name, '6cbaa4d82bc8c82b2a4db3fca62e5371.png');
        expect(resolved.single.maybeImage, isTrue);
        expect(await File(resolved.single.path).readAsBytes(), pngBytes);
        // Staging folder under $HOME is deleted immediately after moving to cache.
        expect(await stagingParent.list().toList(), isEmpty);
      },
    );

    test(
      'waits for multi-chunk writes to stabilize before returning',
      () async {
        final sentinel = createSentinel('.uuremote_chunked');
        final timer = startFakeUuRemote(
          sentinelName: '.uuremote_chunked',
          onTrigger: (dir) async {
            final target = File(p.join(dir.path, 'large.png'));
            await target.writeAsBytes([1, 2, 3, 4]);
            await Future<void>.delayed(const Duration(milliseconds: 30));
            await target.writeAsBytes([1, 2, 3, 4, 5, 6, 7, 8]);
          },
        );
        addTearDown(timer.cancel);

        final resolver = makeResolver();
        final resolved = await resolver.resolve([ComposerFile(sentinel.path)]);

        expect(resolved, hasLength(1));
        expect(await File(resolved.single.path).readAsBytes(), [
          1,
          2,
          3,
          4,
          5,
          6,
          7,
          8,
        ]);
      },
    );

    test(
      'deduplicates concurrent resolves and caches repeated pastes',
      () async {
        final sentinel = createSentinel('.uuremote_cached');
        var triggerCount = 0;
        final timer = startFakeUuRemote(
          sentinelName: '.uuremote_cached',
          onTriggeredCount: () => triggerCount++,
          onTrigger: (dir) async {
            await Future<void>.delayed(const Duration(milliseconds: 40));
            await File(p.join(dir.path, 'shot.png')).writeAsBytes([9, 8, 7]);
          },
        );
        addTearDown(timer.cancel);

        final resolver = makeResolver();
        final concurrent = await Future.wait([
          resolver.resolve([ComposerFile(sentinel.path)]),
          resolver.resolve([ComposerFile(sentinel.path)]),
        ]);
        final repeated = await resolver.resolve([ComposerFile(sentinel.path)]);

        expect(triggerCount, 1);
        expect(concurrent[0], concurrent[1]);
        expect(repeated, concurrent[0]);
        expect(await File(repeated.single.path).readAsBytes(), [9, 8, 7]);
      },
    );

    test(
      'supports multiple files and folders from a single sentinel',
      () async {
        final sentinel = createSentinel('.uuremote_multi');
        final timer = startFakeUuRemote(
          sentinelName: '.uuremote_multi',
          onTrigger: (dir) async {
            await File(p.join(dir.path, 'a.txt')).writeAsString('hello');
            final sub = Directory(p.join(dir.path, 'docs'));
            await sub.create();
            await File(p.join(sub.path, 'readme.md')).writeAsString('# hi');
          },
        );
        addTearDown(timer.cancel);

        final resolver = makeResolver();
        final resolved = await resolver.resolve([ComposerFile(sentinel.path)]);

        expect(resolved, hasLength(2));
        final byName = {for (final f in resolved) f.name: f};
        expect(byName['a.txt']?.directory, isFalse);
        expect(byName['docs']?.directory, isTrue);
        expect(
          await File(p.join(byName['docs']!.path, 'readme.md')).readAsString(),
          '# hi',
        );
      },
    );

    test(
      'preserves non-sentinel files alongside materialized sentinels',
      () async {
        final ordinary = File(p.join(root.path, 'note.txt'))
          ..writeAsStringSync('keep');
        final sentinel = createSentinel('.uuremote_mixed');
        final timer = startFakeUuRemote(
          sentinelName: '.uuremote_mixed',
          onTrigger: (dir) async {
            await File(p.join(dir.path, 'pic.jpg')).writeAsBytes([0xFF, 0xD8]);
          },
        );
        addTearDown(timer.cancel);

        final resolver = makeResolver();
        final resolved = await resolver.resolve([
          ComposerFile(ordinary.path),
          ComposerFile(sentinel.path),
        ]);

        expect(resolved, hasLength(2));
        expect(resolved[0].path, ordinary.path);
        expect(resolved[1].name, 'pic.jpg');
      },
    );

    test('keeps non-empty sentinel file untouched', () async {
      final nonEmpty = createSentinel('.uuremote_realdata', bytes: [1, 2, 3]);
      final resolver = makeResolver();
      final resolved = await resolver.resolve([ComposerFile(nonEmpty.path)]);

      expect(resolved, [ComposerFile(nonEmpty.path)]);
    });

    test('drops missing sentinel and timed-out sentinel cleanly', () async {
      final missingPath = p.join(clipboardDir.path, '.uuremote_missing');
      final timedOut = createSentinel('.uuremote_timeout');
      final resolver = makeResolver(
        initialTimeout: const Duration(milliseconds: 60),
      );

      expect(await resolver.resolve([ComposerFile(missingPath)]), isEmpty);
      expect(await resolver.resolve([ComposerFile(timedOut.path)]), isEmpty);
      expect(await stagingParent.list().toList(), isEmpty);
    });

    test('serves cached files on repeat paste after UU Remote clears pasteboard', () async {
      final sentinel = createSentinel('.uuremote_clears_pb');
      PasteboardState pb = (changeCount: 100, isEmpty: false);

      final timer = startFakeUuRemote(
        sentinelName: '.uuremote_clears_pb',
        onTrigger: (dir) async {
          await File(p.join(dir.path, 'wechat.png')).writeAsBytes([1, 2, 3]);
          // Mimic UURemoteServer calling NSPasteboard.general.clearContents().
          pb = (changeCount: 101, isEmpty: true);
        },
      );
      addTearDown(timer.cancel);

      final resolver = makeResolver(readPasteboardState: () async => pb);
      final first = await resolver.resolve([ComposerFile(sentinel.path)]);
      expect(first, hasLength(1));
      expect(first.single.name, 'wechat.png');

      // Repeated pastes see an empty pasteboard at changeCount 101.
      expect(await resolver.fallbackIfCleared(), first);
      expect(await resolver.fallbackIfCleared(), first);

      // Copying anything new invalidates the cleared fallback immediately.
      pb = (changeCount: 102, isEmpty: false);
      expect(await resolver.fallbackIfCleared(), isEmpty);

      // Even if the clipboard is later cleared again, the old fallback stays gone.
      pb = (changeCount: 103, isEmpty: true);
      expect(await resolver.fallbackIfCleared(), isEmpty);
    });

    test('promotes pending fallback when UU Remote clears pasteboard slightly after settle', () async {
      final sentinel = createSentinel('.uuremote_late_clear');
      PasteboardState pb = (changeCount: 200, isEmpty: false);

      final timer = startFakeUuRemote(
        sentinelName: '.uuremote_late_clear',
        onTrigger: (dir) async {
          await File(p.join(dir.path, 'late.png')).writeAsBytes([4, 5, 6]);
        },
      );
      addTearDown(timer.cancel);

      final resolver = makeResolver(readPasteboardState: () async => pb);
      final first = await resolver.resolve([ComposerFile(sentinel.path)]);
      expect(first, hasLength(1));

      // UURemoteServer clears the pasteboard after resolve() returned.
      pb = (changeCount: 201, isEmpty: true);
      expect(await resolver.fallbackIfCleared(), first);
      // Now pinned to changeCount 201.
      expect(await resolver.fallbackIfCleared(), first);

      // An unrelated subsequent clear bumps changeCount and invalidates it.
      pb = (changeCount: 202, isEmpty: true);
      expect(await resolver.fallbackIfCleared(), isEmpty);
    });

    test('does not arm cleared fallback if user copied something else during transfer', () async {
      final sentinel = createSentinel('.uuremote_concurrent_copy');
      PasteboardState pb = (changeCount: 300, isEmpty: false);

      final timer = startFakeUuRemote(
        sentinelName: '.uuremote_concurrent_copy',
        onTrigger: (dir) async {
          await File(p.join(dir.path, 'old.png')).writeAsBytes([7, 8, 9]);
          // User copied plain text while transfer was running.
          pb = (changeCount: 301, isEmpty: false);
        },
      );
      addTearDown(timer.cancel);

      final resolver = makeResolver(readPasteboardState: () async => pb);
      final first = await resolver.resolve([ComposerFile(sentinel.path)]);
      expect(first, hasLength(1));
      expect(await resolver.fallbackIfCleared(), isEmpty);

      // Even if the clipboard becomes empty later, old.png must not return.
      pb = (changeCount: 302, isEmpty: true);
      expect(await resolver.fallbackIfCleared(), isEmpty);
    });
  });
}
