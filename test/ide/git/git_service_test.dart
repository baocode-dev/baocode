@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_remote/local.dart' show runGit;
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/ide/git/git_model.dart';
import 'package:baocode/ide/git/git_repository.dart';
import 'package:baocode/ide/git/git_service.dart';
import 'package:path/path.dart' as p;

/// Runs local Git (no network) in a temporary repository whose own config
/// keeps the user's hooks, signing and templates out.
void main() {
  final hasGit = () {
    try {
      return Process.runSync('git', ['--version']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }();

  late Directory temp;
  late String root;

  Future<void> git(List<String> arguments) async {
    final result = await Process.run('git', arguments, workingDirectory: root);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  Future<void> write(String relative, String text) async {
    final file = File(p.join(root, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  /// A runner answering by [answer], its commands kept in [calls].
  IdeGitRunner answering(
    List<List<String>> calls,
    IdeGitOutput Function(List<String> arguments) answer,
  ) =>
      (
        arguments, {
        required workingDirectory,
        limit,
        stdin,
        environment,
      }) async {
        calls.add(arguments);
        return answer(arguments);
      };

  /// Gives the repository's `.git` to SYSTEM, as a reinstall, an account
  /// switch or a restore does; false where that cannot be done here (not
  /// Windows, or no administrator rights). The owner goes back before
  /// tearDown deletes the folder: a `.git` of another user's cannot be.
  Future<bool> giveGitFolderToSystem() async {
    if (!Platform.isWindows) return false;
    final owned = await Process.run('icacls', [
      p.join(root, '.git'),
      '/setowner',
      'NT AUTHORITY\\SYSTEM',
    ]);
    if (owned.exitCode != 0) return false;
    final user = Platform.environment['USERNAME'] ?? '';
    if (user.isNotEmpty) {
      addTearDown(
        () => Process.run('icacls', [
          p.join(root, '.git'),
          '/setowner',
          user,
          '/T',
        ]),
      );
    }
    return true;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('baocode_git_');
    root = p.normalize((await temp.resolveSymbolicLinks()));
    // Not `init -b` (Git 2.28+): the tests run on older Gits too (#311).
    await git(['init', '-q']);
    await git(['symbolic-ref', 'HEAD', 'refs/heads/main']);
    final hooks = await Directory(p.join(root, '.no-hooks')).create();
    for (final (key, value) in [
      ('user.name', 'Ada'),
      ('user.email', 'ada@example.com'),
      ('commit.gpgsign', 'false'),
      ('core.hooksPath', hooks.path),
    ]) {
      await git(['config', key, value]);
    }
    await write('.gitignore', '.no-hooks/\nbuild/\n');
    await write('lib/a.dart', 'a\n');
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Initial commit']);
  });

  tearDown(() => temp.delete(recursive: true));

  test('a worktree as the folder stands: staged, changed, new, gone and '
      'linked, as they are here; what is ignored left out', () async {
    for (final name in ['staged', 'changed', 'gone', 'kind/file']) {
      await write(name, 'old\n');
    }
    await write('run.sh', 'old\n');
    final outside = await Directory.systemTemp.createTemp('baocode_out_');
    addTearDown(() => outside.delete(recursive: true));
    final theirs = File(p.join(outside.path, 'file'))
      ..writeAsStringSync('theirs\n');
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', p.join(root, 'run.sh')]);
      await Link(p.join(root, 'shared')).create(outside.path);
    }
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'More']);
    await write('staged', 'new\n');
    await git(['add', 'staged']);
    await write('staged', 'newer\n');
    await write('changed', 'new\n');
    await write('run.sh', 'new\n');
    await File(p.join(root, 'gone')).delete();
    // A folder that is a file now.
    await Directory(p.join(root, 'kind')).delete(recursive: true);
    await write('kind', 'a file\n');
    await write('new/one 新.txt', 'fresh\n');
    await write('build/out.js', 'x');
    if (!Platform.isWindows) {
      await Link(p.join(root, 'link')).create('changed');
      // A link that is a folder now: nothing is written where it led.
      await Link(p.join(root, 'shared')).delete();
      await write('shared/file', 'ours\n');
    }
    // Another repository in it is its own.
    await write('nested/file', 'x');
    await Process.run('git', ['init', '-q', p.join(root, 'nested')]);

    Future<String> told(String at) async {
      final result = await Process.run('git', [
        '-c',
        'core.quotePath=false',
        'status',
        '--porcelain',
        '--untracked-files=all',
      ], workingDirectory: at);
      return '${result.stdout}'.replaceAll('?? nested/\n', '');
    }

    final here = await told(root);
    final copy = '$root-copy';
    addTearDown(() => Directory(copy).delete(recursive: true));
    final service = IdeGitService(root);
    await service.addWorktree(copy, newBranch: 'copy', asItStands: true);
    expect(await told(copy), here);
    expect(await told(root), here, reason: 'nothing changed here');
    String read(String name) => File(p.join(copy, name)).readAsStringSync();
    expect(
      [read('staged'), read('changed'), read('kind'), read('new/one 新.txt')],
      ['newer\n', 'new\n', 'a file\n', 'fresh\n'],
    );
    final index = await Process.run('git', [
      'show',
      ':staged',
    ], workingDirectory: copy);
    expect(index.stdout, 'new\n');
    expect(Directory(p.join(copy, 'build')).existsSync(), isFalse);
    expect(Directory(p.join(copy, 'nested')).existsSync(), isFalse);
    expect(theirs.readAsStringSync(), 'theirs\n');
    if (!Platform.isWindows) {
      expect(Link(p.join(copy, 'link')).targetSync(), 'changed');
      expect(read('shared/file'), 'ours\n');
    }

    // As before for the branch bar's: of the last commit.
    final plain = '$root-plain';
    addTearDown(() => Directory(plain).delete(recursive: true));
    await service.addWorktree(plain, newBranch: 'plain');
    expect(await told(plain), isEmpty);
  });

  test('status, stage, unstage, discard and commit', () async {
    final service = IdeGitService(p.join(root, 'lib'));
    expect(await service.repositoryRoot(), root);

    await write('lib/a.dart', 'changed\n');
    await write('lib/new.dart', 'new\n');
    await write('build/out.js', 'x');
    var state = (await service.status())!;
    expect(state.head.branch, 'main');
    expect(
      [for (final r in state.resources) (p.basename(r.path), r.status)],
      [('a.dart', IdeGitStatus.modified), ('new.dart', IdeGitStatus.untracked)],
    );
    expect(
      state.decorations.folder(p.join(root, 'build'))!.colorId,
      'gitDecoration.ignoredResourceForeground',
    );

    await service.stage([p.join(root, 'lib/new.dart')]);
    state = (await service.status())!;
    expect(
      state.group(IdeGitGroup.staged).single.status,
      IdeGitStatus.indexAdded,
    );

    await service.unstage([p.join(root, 'lib/new.dart')]);
    state = (await service.status())!;
    expect(state.group(IdeGitGroup.staged), isEmpty);

    await service.discard(state.resources);
    expect(await File(p.join(root, 'lib/a.dart')).readAsString(), 'a\n');
    expect(await File(p.join(root, 'lib/new.dart')).exists(), isFalse);
    expect((await service.status())!.resources, isEmpty);

    await write('lib/a.dart', 'second\n');
    await service.commit('Second commit', all: true);
    final log = await service.log();
    expect(
      [for (final c in log) c.subject],
      ['Second commit', 'Initial commit'],
    );
    expect(log.first.references.single.name, 'main');
    expect(log.first.parentIds, [log.last.id]);

    final history = await service.fileLog(p.join(root, 'lib/a.dart'));
    expect(history, hasLength(2));
    final changes = await service.commitChanges(log.first.id);
    expect(
      [for (final c in changes) (c.path, c.status)],
      [(p.join(root, 'lib/a.dart'), 'M')],
    );
  }, skip: hasGit ? false : 'Git is not installed');

  test('refs, checkout and branch, as Checkout to… runs them', () async {
    final service = IdeGitService(root);
    await write('lib/a.dart', 'second\n');
    await service.commit('Second commit', all: true);
    final second = (await service.revParse('HEAD'))!;
    final first = (await service.revParse('HEAD~'))!;
    await git(['branch', 'older', first]);
    await git(['tag', '-a', 'v1', '-m', 'Version 1', second]);
    // A remote's branch as a fetch would have left it (never fetched).
    await git(['remote', 'add', 'origin', p.join(root, 'nowhere')]);
    await git(['update-ref', 'refs/remotes/origin/topic', first]);

    final refs = await service.refs();
    expect(
      [for (final r in refs) (r.name, r.kind, r.remote)],
      unorderedEquals([
        ('main', IdeGitRefKind.branch, null),
        ('older', IdeGitRefKind.branch, null),
        ('origin/topic', IdeGitRefKind.remote, 'origin'),
        ('v1', IdeGitRefKind.tag, null),
      ]),
    );
    // The last committed first.
    expect(refs.first.name, 'main');
    final main = refs.first;
    expect(main.commit, second);
    expect(main.details!.subject, 'Second commit');
    expect(main.details!.author, 'Ada');
    expect(main.ahead, isNull);
    // An annotated tag: its commit and that commit's details; a root
    // commit has none (upstream `parseRefs` wants its parents).
    final tag = refs.singleWhere((r) => r.name == 'v1');
    expect(tag.commit, second);
    expect(tag.details!.subject, 'Second commit');
    expect(refs.singleWhere((r) => r.name == 'older').details, isNull);

    // Not `git branch --format` (Git 2.13+, #735); a remote's HEAD left out.
    await git([
      'symbolic-ref',
      'refs/remotes/origin/HEAD',
      'refs/remotes/origin/topic',
    ]);
    expect(
      [
        for (final r in await service.branchesContaining(first))
          (r.name, r.kind),
      ],
      [
        ('main', IdeGitRefKind.branch),
        ('older', IdeGitRefKind.branch),
        ('origin/topic', IdeGitRefKind.remote),
      ],
    );
    expect(
      [for (final r in await service.branchesContaining(second)) r.name],
      ['main'],
    );

    // A remote branch is checked out as a new branch tracking it.
    expect(await service.trackingBranches('origin/topic'), isEmpty);
    await service.checkout('origin/topic', track: true);
    expect((await service.status())!.head.branch, 'topic');
    expect(await service.trackingBranches('origin/topic'), ['topic']);

    await service.checkout(second, detached: true);
    expect((await service.status())!.head.branch, isNull);

    await service.branch('feature', ref: 'older');
    expect((await service.status())!.head.branch, 'feature');
    expect(await service.revParse('HEAD'), first);
    await expectLater(
      service.branch('feature', ref: 'HEAD'),
      throwsA(isA<IdeGitException>()),
    );
  }, skip: hasGit ? false : 'Git is not installed');

  test('a status read with a limit stops Git past it', () async {
    for (var i = 0; i < 300; i++) {
      await write('many/f$i.txt', '');
    }
    const status = ['status', '-z', '--porcelain', '--untracked-files=all'];
    final cut = await runGit(status, workingDirectory: root, limit: 100);
    expect(cut.truncated, isTrue);
    expect('\x00'.allMatches(cut.stdout).length, 100);
    expect(cut.stdout, endsWith('\x00'));
    final whole = await runGit(status, workingDirectory: root, limit: 300);
    expect(whole.truncated, isFalse);
    expect('\x00'.allMatches(whole.stdout).length, 300);
  }, skip: hasGit ? false : 'Git is not installed');

  test('outside a repository there is no status', () async {
    final outside = await Directory.systemTemp.createTemp('baocode_nogit_');
    addTearDown(() => outside.delete(recursive: true));
    final service = IdeGitService(outside.path);
    expect(await service.status(), isNull);
  }, skip: hasGit ? false : 'Git is not installed');

  test(
    'a .git another user owns is refused, and marking it safe reads it',
    () async {
      // The real thing, as it happens after a reinstall, an account switch
      // or a restore.
      if (!await giveGitFolderToSystem()) {
        markTestSkipped('Changes the .git owner through icacls.');
        return;
      }

      // Git is the machine's own; its global configuration is this test's,
      // a file by the repository, so marking safe writes none of the
      // user's and the entry goes away with the folder.
      final config = p.join(temp.path, 'gitconfig');
      final service = IdeGitService(
        root,
        runner:
            (
              arguments, {
              required workingDirectory,
              limit,
              stdin,
              environment,
            }) => runGit(
              arguments,
              workingDirectory: workingDirectory,
              limit: limit,
              stdin: stdin,
              environment: {...?environment, 'GIT_CONFIG_GLOBAL': config},
            ),
      );
      final refusal = await service.repositoryRoot().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      expect(refusal, isA<IdeGitDubiousOwnershipException>());
      // Every read of the repository says so, not that there is none.
      await expectLater(
        service.status(),
        throwsA(isA<IdeGitDubiousOwnershipException>()),
      );

      final safe = (refusal! as IdeGitDubiousOwnershipException).root;
      await service.markSafe(safe);

      expect(await service.repositoryRoot(), root);
      expect((await service.status())!.head.branch, 'main');
    },
    skip: hasGit ? false : 'Git is not installed',
  );

  test('a repository Git refuses to read is told apart from no repository, '
      'whatever language Git says it in', () async {
    // The same exit code as no repository; Git translates the message on
    // some systems, so it is not read. With the check off (the `-c`
    // `safe.directory=*` probe), the same command succeeds: that is the
    // difference.
    final calls = <List<String>>[];
    final service = IdeGitService(
      root,
      runner: answering(
        calls,
        (arguments) => arguments.first == '-c'
            ? IdeGitOutput(0, '$root\n')
            : const IdeGitOutput(128, '', 'fatal: 在仓库处检测到可疑的所有权\n'),
      ),
    );
    await expectLater(
      service.repositoryRoot(),
      throwsA(
        isA<IdeGitDubiousOwnershipException>().having(
          (error) => error.root,
          'root',
          root,
        ),
      ),
    );
    expect(calls, [
      ['rev-parse', '--show-toplevel'],
      ['-c', 'safe.directory=*', 'rev-parse', '--show-toplevel'],
    ]);
  });

  test('a folder that is no repository is no repository, even with the check '
      'off', () async {
    final service = IdeGitService(
      root,
      runner: answering(
        [],
        (_) => const IdeGitOutput(128, '', 'fatal: not a git repository'),
      ),
    );
    expect(await service.repositoryRoot(), isNull);
    expect(await service.status(), isNull);
  });

  test('a bare repository is no working tree, not a refusal', () async {
    // `--show-toplevel` fails in a bare repository too; the probe must not
    // take that failure for a refusal.
    final bare = await Directory.systemTemp.createTemp('baocode_bare_');
    addTearDown(() => bare.delete(recursive: true));
    await git(['init', '-q', '--bare', bare.path]);
    final service = IdeGitService(bare.path);
    expect(await service.repositoryRoot(), isNull);
  }, skip: hasGit ? false : 'Git is not installed');

  test(
    "marking it safe adds the entry once, other users' settings kept",
    () async {
      final entries = <String>['D:/someone/else'];
      final calls = <List<String>>[];
      final service = IdeGitService(
        root,
        runner: answering(calls, (arguments) {
          if (arguments case [
            'config',
            '--global',
            '--get-all',
            'safe.directory',
          ]) {
            return IdeGitOutput(0, '${entries.join('\n')}\n');
          }
          if (arguments case [
            'config',
            '--global',
            '--add',
            'safe.directory',
            final path,
          ]) {
            entries.add(path);
          }
          return const IdeGitOutput(0, '');
        }),
      );
      await service.markSafe('D:/project');
      expect(calls.last, [
        'config',
        '--global',
        '--add',
        'safe.directory',
        'D:/project',
      ]);
      expect(entries, ['D:/someone/else', 'D:/project']);
      // Never a wholesale replacement of the user's entries.
      expect(calls.where((call) => call.contains('--replace-all')), isEmpty);
      // Already there: nothing added again.
      await service.markSafe('D:/project');
      expect(calls.where((call) => call.contains('--add')), hasLength(1));
    },
  );

  test(
    "the wildcard is never persisted: it would trust every repository",
    () async {
      final calls = <List<String>>[];
      final service = IdeGitService(
        root,
        runner: answering(calls, (_) => const IdeGitOutput(0, '')),
      );
      for (final path in ['*', '']) {
        await expectLater(
          service.markSafe(path),
          throwsA(isA<IdeGitException>()),
          reason: path,
        );
      }
      expect(calls, isEmpty);
    },
  );

  test('the repository commits everything, untracked files included', () async {
    final repository = IdeGitRepository(
      IdeGitService(root),
      refreshDelay: Duration.zero,
    );
    addTearDown(repository.dispose);
    await repository.refresh();
    expect(repository.isRepository, isTrue);
    await write('lib/b.dart', 'b\n');
    await write('lib/a.dart', 'edited\n');
    await repository.refresh();
    expect(repository.state!.count, 2);
    await repository.commitEverything('Everything');
    expect(repository.state!.count, 0);
    final log = await repository.service.log();
    expect(log.first.subject, 'Everything');
  }, skip: hasGit ? false : 'Git is not installed');

  test('an image is read whole at HEAD and in the index', () async {
    final service = IdeGitService(root);
    // Bytes Git takes for binary, of no multiple of 4, and not deflated
    // much: lines of the binary patch to put together.
    final random = math.Random(7);
    final committed = Uint8List.fromList([
      0x89, 0x50, 0x4e, 0x47, 0, //
      for (var i = 0; i < 70003; i++) random.nextInt(256),
    ]);
    final staged = Uint8List.fromList([0, 1, 2]);
    final image = p.join(root, 'img', 'a b.png');
    await Directory(p.dirname(image)).create();
    await File(image).writeAsBytes(committed);
    await write('img/icon.svg', '<svg>\n</svg>');
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Images']);
    await File(image).writeAsBytes(staged);
    await git(['add', '-A']);
    await File(image).writeAsBytes([9]);

    expect(await service.showBytes('HEAD', image), committed);
    expect(await service.showBytes('', image), staged);
    // Text, where Git takes it for that.
    expect(
      utf8.decode(
        await service.showBytes('HEAD', p.join(root, 'img/icon.svg')),
      ),
      '<svg>\n</svg>',
    );
    await expectLater(
      service.showBytes('HEAD', p.join(root, 'img/none.png')),
      throwsA(isA<IdeGitException>()),
    );
  }, skip: hasGit ? false : 'Git is not installed');

  test('blame gives the commits of the lines on disk', () async {
    final service = IdeGitService(root);
    await write('lib/a.dart', 'a\nb\n');
    final blame = (await service.blame(p.join(root, 'lib/a.dart')))!;
    final commit = blame.singleWhere((b) => !b.uncommitted);
    expect(commit.subject, 'Initial commit');
    expect(commit.authorName, 'Ada');
    expect(commit.authorEmail, 'ada@example.com');
    expect(commit.hash, (await service.revParse('HEAD'))!);
    expect(commit.ranges, [(startLineNumber: 1, endLineNumber: 1)]);
    expect(blame.singleWhere((b) => b.uncommitted).ranges, [
      (startLineNumber: 2, endLineNumber: 2),
    ]);

    await write('lib/new.dart', 'new\n');
    expect(await service.blame(p.join(root, 'lib/new.dart')), isNull);
  }, skip: hasGit ? false : 'Git is not installed');

  test('a rebase goes on with what is checked staged; changes left '
      'unchecked are said to be in the way', () async {
    await git(['checkout', '-q', '-b', 'feature']);
    await write('lib/a.dart', 'feature\n');
    await git(['commit', '-q', '-am', 'Feature']);
    await git(['checkout', '-q', 'main']);
    await write('lib/a.dart', 'main\n');
    await write('lib/b.dart', 'b\n');
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Main']);
    await git(['checkout', '-q', 'feature']);
    final rebase = await Process.run('git', [
      'rebase',
      'main',
    ], workingDirectory: root);
    expect(rebase.exitCode, isNot(0));
    // Resolved on disk, not staged; another file changed besides.
    await write('lib/a.dart', 'both\n');
    await write('lib/b.dart', 'b, edited\n');
    final service = IdeGitService(root);
    final a = p.join(root, 'lib/a.dart');
    await expectLater(
      service.continueOperation(IdeGitOperation.rebase, include: [a]),
      throwsA(
        isA<IdeGitException>().having(
          (e) => e.message,
          'message',
          contains('not checked to be committed'),
        ),
      ),
    );

    await service.continueOperation(
      IdeGitOperation.rebase,
      include: [a, p.join(root, 'lib/b.dart')],
    );
    final state = (await service.status())!;
    // Done, though Git leaves REBASE_HEAD.
    expect(state.operation, isNull);
    expect(state.resources, isEmpty);
    expect([for (final c in await service.log()) c.subject].take(2), [
      'Feature',
      'Main',
    ]);
    expect(await File(a).readAsString(), 'both\n');
  }, skip: hasGit ? false : 'Git is not installed');
}
