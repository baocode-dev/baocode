import 'dart:io';

import 'package:baocode/link/link_platform_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'IoLinkPlatform.write stores private key with 0600 permissions and no temp '
    'leftovers',
    () async {
      final dir = await Directory.systemTemp.createTemp('link_plat_io_test');
      addTearDown(() => dir.delete(recursive: true));
      final target = p.join(dir.path, 'state', 'mobile.json');
      final platform = IoLinkPlatform(path: target);

      await platform.write({
        'version': 2,
        'identity': {'privateKey': 'secret'},
      });

      final file = File(target);
      expect(await file.exists(), isTrue);
      final entries = await file.parent.list().toList();
      expect(entries.map((e) => p.basename(e.path)), ['mobile.json']);
      if (!Platform.isWindows) {
        final mode = (await file.stat()).mode & 0x1ff;
        expect(mode, 0x180);
      }
      final readBack = await platform.read();
      expect(readBack['version'], 2);
    },
  );

  test('IoLinkPlatform.branchOf returns cached value immediately and refreshes '
      'HEAD asynchronously', () async {
    final dir = await Directory.systemTemp.createTemp('link_branch_test');
    addTearDown(() => dir.delete(recursive: true));
    final gitDir = Directory(p.join(dir.path, '.git'));
    await gitDir.create(recursive: true);
    await File(p.join(gitDir.path, 'HEAD'))
        .writeAsString('ref: refs/heads/feat/async-head\n');

    var notified = 0;
    final platform = IoLinkPlatform(onBranchUpdated: () => notified++);
    // Cold miss returns null synchronously without blocking on disk I/O.
    expect(platform.branchOf(dir.path), isNull);
    for (var i = 0; i < 50 && platform.branchOf(dir.path) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(platform.branchOf(dir.path), 'feat/async-head');
    expect(notified, greaterThanOrEqualTo(1));

    // Worktree .git file pointing at a separate gitdir with detached HEAD.
    final worktree = await Directory.systemTemp.createTemp('link_wt_test');
    addTearDown(() => worktree.delete(recursive: true));
    final meta = Directory(p.join(dir.path, '.git', 'worktrees', 'wt1'));
    await meta.create(recursive: true);
    await File(p.join(meta.path, 'HEAD'))
        .writeAsString('0123456789abcdef0123456789abcdef01234567\n');
    await File(p.join(worktree.path, '.git'))
        .writeAsString('gitdir: ${meta.path}\n');

    expect(platform.branchOf(worktree.path), isNull);
    for (var i = 0; i < 50 && platform.branchOf(worktree.path) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(platform.branchOf(worktree.path), '0123456');
  });
}
