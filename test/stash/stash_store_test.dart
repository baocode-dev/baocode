import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/stash/stash_disk.dart';
import 'package:baocode/stash/stash_note.dart';
import 'package:baocode/stash/stash_settings.dart';
import 'package:baocode/stash/stash_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MergeDisk extends MemoryStashDisk {
  void Function(int id)? beforeWrite;
  void Function(Map<String, Object?> meta)? beforeWriteMeta;
  String? failedAsset;
  final Set<int> failDeleteIds = {};
  final List<int> deletedIds = [];
  final List<String> discarded = [];
  int lockDepth = 0;

  @override
  Future<T> locked<T>(Future<T> Function() body) => super.locked(() async {
    lockDepth++;
    try {
      return await body();
    } finally {
      lockDepth--;
    }
  });

  @override
  Future<void> write(int id, String text) async {
    beforeWrite?.call(id);
    await super.write(id, text);
  }

  @override
  Future<void> writeMeta(Map<String, Object?> meta) async {
    beforeWriteMeta?.call(meta);
    await super.writeMeta(meta);
  }

  @override
  Future<void> delete(int id) async {
    deletedIds.add(id);
    if (failDeleteIds.contains(id)) {
      throw FileSystemException('Busy', '$id');
    }
    await super.delete(id);
  }

  @override
  Future<String> copyAsset(int id, String source) async {
    if (source == failedAsset) throw StateError('Disk full');
    return super.copyAsset(id, source);
  }

  @override
  Future<void> discardAssets(Iterable<String> paths) async {
    discarded.addAll(paths);
    await super.discardAssets(paths);
  }
}

void main() {
  group('StashNote', () {
    test('round-trips through its file', () {
      final note = StashNote(
        id: 12,
        created: DateTime(2026, 10, 12, 18, 35),
        title: 'SSH 主机列表',
        body: '本机和 SSH 主机都显示\n\n- [ ] ALL',
        status: StashStatus.requirement,
        pinned: true,
        project: '/Users/me/monad',
        threads: [
          StashThreadLink(
            session: 'abc',
            project: '/Users/me/monad',
            title: 'Fix',
            said: 'Done: the hosts are listed.',
            at: DateTime(2026, 10, 12, 19),
          ),
        ],
        source: const StashSource(
          project: '/Users/me/monad',
          branch: 'main',
          thread: 'abc',
        ),
      );
      final back = StashNote.decode(12, note.encode());
      expect(back.title, note.title);
      expect(back.body, note.body);
      expect(back.status, StashStatus.requirement);
      expect(back.pinned, isTrue);
      expect(back.project, '/Users/me/monad');
      expect(back.threads, note.threads);
      expect(back.source, note.source);
      expect(back.created, note.created);
    });

    test('one conversation linked, as it was kept before, is read', () {
      final note = StashNote.decode(
        4,
        '---\nthread: {"project":"/p","session":"s1","title":"Fix"}\n---\n\nx\n',
      );
      expect(note.threads, [
        const StashThreadLink(session: 's1', project: '/p', title: 'Fix'),
      ]);
      // Not yet sent, it was no conversation.
      expect(
        StashNote.decode(
          5,
          '---\nthread: {"project":"/p"}\n---\n\nx\n',
        ).threads,
        isEmpty,
      );
    });

    test('a file without front matter is all text', () {
      final note = StashNote.decode(3, '# Hello\n\nworld\n');
      expect(note.body, '# Hello\n\nworld');
      expect(note.status, StashStatus.collected);
      expect(note.displayTitle, 'Hello');
    });

    test('keeps the original apart from its requirement', () {
      final note = StashNote(id: 1, created: DateTime(2026), body: 'idea');
      note.body = note.withRequirement('背景：…');
      expect(note.original, 'idea');
      expect(note.requirement, '背景：…');
      note.body = note.withRequirement('新的');
      expect(note.original, 'idea');
      expect(note.requirement, '新的');
    });

    test('finds its pictures', () {
      final note = StashNote(
        id: 1,
        created: DateTime(2026),
        body: '![](1/a.png)\n<img src="1/b.png" width="200">',
      );
      expect(note.images, ['1/a.png', '1/b.png']);
    });
  });

  group('StashStore', () {
    late MemoryStashDisk disk;
    late StashStore store;

    setUp(() {
      disk = MemoryStashDisk();
      store = StashStore(disk);
    });

    test('numbers stashes one after another, never again', () async {
      final a = await store.create(body: 'a');
      final b = await store.create(body: 'b');
      expect([a.id, b.id], [1, 2]);
      await store.delete(b.id);
      final c = await store.create(body: 'c');
      expect(c.id, 3);
      expect(disk.files.keys, unorderedEquals([1, 3]));
    });

    test('reads what another app wrote', () async {
      await store.load();
      disk.files[7] = '---\nid: 7\n---\n\nfrom elsewhere\n';
      disk.modified[7] = DateTime.now();
      await store.reload();
      expect(store.byId(7)?.body, 'from elsewhere');
      final next = await store.create();
      expect(next.id, 8);
    });

    test('merges into the lowest number, the others leading to it', () async {
      final a = await store.create(body: 'first');
      final b = await store.create(body: 'second ![](2/x.png)');
      disk.assets['2/x.png'] = Uint8List(3);
      final merged = await store.merge([b.id, a.id]);
      expect(merged!.id, 1);
      expect(merged.body, 'first\n\n---\n\nsecond ![](1/x.png)');
      expect(store.byId(2), same(merged));
      expect(disk.assets.keys, ['1/x.png']);
      expect(disk.files.containsKey(2), isFalse);
      // Kept for the next run.
      final again = StashStore(disk);
      await again.load();
      expect(again.byId(2)?.id, 1);
    });

    test('a failed merge keeps both originals for a retry', () async {
      final disk = _MergeDisk();
      final store = StashStore(disk);
      final a = await store.create(body: 'first ![](1/x.png)');
      final b = await store.create(body: 'second ![](2/x.png)', project: '/p');
      const issue = 'https://github.com/o/r/issues/2';
      const thread = StashThreadLink(session: 's', project: '/p');
      await store.update(b.id, (note) {
        note.pinned = true;
        note.issue = issue;
        note.issues.add(const StashIssueLink(url: issue));
        note.threads.add(thread);
      });
      disk.assets['1/x.png'] = Uint8List.fromList([1]);
      disk.assets['2/x.png'] = Uint8List.fromList([2]);
      final files = {...disk.files};
      final meta = await disk.readMeta();
      var told = 0;
      store.addListener(() => told++);

      final failure = StateError('Disk full');
      disk.beforeWrite = (id) {
        expect(id, a.id);
        expect(disk.files, files);
        expect(disk.meta, meta);
        expect(disk.assets['2/x.png'], [2]);
        expect(a.encode(), files[a.id]);
        throw failure;
      };
      await expectLater(store.merge([a.id, b.id]), throwsA(same(failure)));
      final again = StashStore(disk);
      await again.load();
      for (final loaded in [again, store]) {
        expect(loaded.notes, hasLength(2));
        expect(loaded.byId(a.id)!.encode(), files[a.id]);
        expect(loaded.byId(b.id)!.encode(), files[b.id]);
      }
      expect(told, 0);
      expect(disk.files, files);
      expect(disk.meta, meta);
      expect(disk.assets, {
        '1/x.png': [1],
        '2/x.png': [2],
      });

      disk.beforeWrite = null;
      final merged = (await store.merge([a.id, b.id]))!;
      expect(merged.body, 'first ![](1/x.png)\n\n---\n\nsecond ![](1/x-2.png)');
      expect(merged.issues.single.mergedFrom, b.id);
      expect(merged.threads, [thread]);
      expect(merged.pinned, isTrue);
      expect(merged.project, '/p');
      expect(told, 1);
      expect(store.byId(b.id), same(merged));
      expect(disk.assets, {
        '1/x.png': [1],
        '1/x-2.png': [2],
      });
      expect(await store.merge([a.id, b.id]), same(merged));
    });

    test('a partial copy leaves only the original attachments', () async {
      final disk = _MergeDisk();
      final store = StashStore(disk);
      final a = await store.create(body: 'first');
      final b = await store.create(body: '![](2/x.png) ![](2/y.png)');
      disk.assets['2/x.png'] = Uint8List.fromList([1]);
      disk.assets['2/y.png'] = Uint8List.fromList([2]);
      disk.failedAsset = '2/y.png';
      await expectLater(store.merge([a.id, b.id]), throwsStateError);
      expect(disk.assets, {
        '2/x.png': [1],
        '2/y.png': [2],
      });
      expect(disk.files.keys, unorderedEquals([a.id, b.id]));
      expect(disk.meta['redirects'], isNull);
      expect(store.byId(a.id)!.body, 'first');
    });

    test('restores inside the lock, preserves the original error if restore '
        'fails, and still discards copied assets', () async {
      final disk = _MergeDisk();
      final store = StashStore(disk);
      final a = await store.create(body: 'first');
      final b = await store.create(body: 'second ![](2/x.png)');
      disk.assets['2/x.png'] = Uint8List.fromList([2]);
      final metaFailure = StateError('meta write failed');
      var sawMetaFailure = false;
      var restoreRanInLock = false;
      disk.beforeWriteMeta = (_) {
        sawMetaFailure = true;
        throw metaFailure;
      };
      disk.beforeWrite = (id) {
        if (id == a.id && sawMetaFailure) {
          restoreRanInLock = disk.lockDepth > 0;
          throw StateError('restore write failed');
        }
      };

      await expectLater(store.merge([a.id, b.id]), throwsA(same(metaFailure)));
      expect(restoreRanInLock, isTrue);
      expect(disk.discarded, ['1/x.png']);
      expect(disk.assets, {
        '2/x.png': [2],
      });
      expect(disk.meta['redirects'], isNull);
    });

    test('continues deleting remaining source notes when one delete throws '
        'FileSystemException', () async {
      final disk = _MergeDisk();
      final store = StashStore(disk);
      final a = await store.create(body: 'first');
      final b = await store.create(body: 'second');
      final c = await store.create(body: 'third');
      disk.failDeleteIds.add(b.id);

      final merged = (await store.merge([a.id, b.id, c.id]))!;
      expect(merged.body, 'first\n\n---\n\nsecond\n\n---\n\nthird');
      expect(disk.deletedIds, [b.id, c.id]);
      expect(disk.files.containsKey(b.id), isTrue);
      expect(disk.files.containsKey(c.id), isFalse);
      expect(store.byId(b.id), same(merged));
      expect(store.byId(c.id), same(merged));
    });

    test('merged, the issues each was are kept with it', () async {
      const one = 'https://github.com/o/r/issues/1';
      const two = 'https://github.com/o/r/issues/2';
      final a = await store.create(body: 'Uploads fail');
      final b = await store.create(body: 'Uploads time out');
      await store.update(a.id, (note) {
        note.issue = one;
        note.issues.add(StashIssueLink(url: one));
      });
      await store.update(b.id, (note) {
        note.issue = two;
        note.issues.add(StashIssueLink(url: two));
      });
      final merged = (await store.merge([a.id, b.id]))!;
      expect(merged.issue, one);
      expect([for (final link in merged.issues) link.url], [one, two]);
    });

    test('copies small files, links big ones', () async {
      final a = await store.create();
      disk.sizes['/tmp/small.pdf'] = 10;
      disk.sizes['/tmp/huge.mov'] = stashCopyLimit + 1;
      final small = await store.addFile(a.id, '/tmp/small.pdf');
      expect(small, (path: '1/small.pdf', copied: true, size: 10));
      final huge = await store.addFile(a.id, '/tmp/huge.mov');
      expect(huge?.copied, isFalse);
      expect(huge?.path, '/tmp/huge.mov');
      final copied = await store.addFile(
        a.id,
        '/tmp/huge.mov',
        copyAnyway: true,
      );
      expect(copied?.copied, isTrue);
    });

    test('searches words, titles first, pictures\' text too', () async {
      final a = await store.create(body: 'ssh hosts in the sidebar');
      final b = await store.create(body: 'nothing here ![](2/s.png)');
      store.pictureText[store.absolute('2/s.png')] = 'SSH 主机';
      await store.update(a.id, (note) => note.title = 'SSH');
      expect(store.search('ssh').map((n) => n.id), [a.id, b.id]);
      expect(store.search('sidebar ssh').map((n) => n.id), [a.id]);
      expect(store.search('#2').map((n) => n.id), [b.id]);
      expect(store.search('主机').map((n) => n.id), [b.id]);
    });

    test(
      'sorts them, pinned first, or as dragged, kept for the next',
      () async {
        final a = await store.create(body: 'a');
        final b = await store.create(body: 'b');
        final c = await store.create(body: 'c');
        await store.update(a.id, (note) => note.pinned = true);
        List<int> ids(StashSort sort) => [
          for (final note in store.sorted(store.notes, sort)) note.id,
        ];
        expect(ids(StashSort.number), [a.id, c.id, b.id]);
        expect(ids(StashSort.updated), [a.id, c.id, b.id]);

        await store.reorder([b.id, a.id]);
        // Never dragged: at the top.
        expect(ids(StashSort.manual), [c.id, b.id, a.id]);
        final again = StashStore(disk);
        await again.load();
        expect(again.order, [b.id, a.id]);
      },
    );

    test(
      'a stash is called by its text, else by its pictures\' text',
      () async {
        final pictures = await store.create(body: '![](1/x.png)');
        expect(store.headline(pictures), '');
        var told = 0;
        store.addListener(() => told++);
        store.pictureRead(store.absolute('1/x.png'), '\n  发布清单  \n第二行');
        expect(told, 1);
        expect(store.headline(pictures), '发布清单');
        await store.update(
          pictures.id,
          (note) => note.body = '记一下\n\n![](1/x.png)',
        );
        expect(store.headline(store.byId(pictures.id)!), '记一下');
      },
    );
  });
}
