import 'dart:io';

import 'package:baocode/forge/forge_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('parseGitConfigRemotes', () {
    test('parses sections, quotes, comments, continuations and legacy syntax', () {
      const config = '''
# top comment
[core]
\trepositoryformatversion = 0
\turl = https://ignored.example.com/not-a-remote.git

[remote "upstream"]
\tURL = https://gitlab.com/team/app.git ; inline comment

[REMOTE "origin"]
\turl = "git@github.com:baocode-dev/\\
baocode.git" # trailing comment
\tfetch = +refs/heads/*:refs/remotes/origin/*

[remote.mirror]
\turl = https://gitee.com/baocode/mirror.git

[remote "quoted \\"name\\""] url = https://github.com/o/quoted.git

[include]
\tpath = extra.gitconfig
''';
      final parsed = parseGitConfigRemotes(config);
      expect(parsed.remotes, [
        ('upstream', 'https://gitlab.com/team/app.git'),
        ('origin', 'git@github.com:baocode-dev/baocode.git'),
        ('mirror', 'https://gitee.com/baocode/mirror.git'),
        ('quoted "name"', 'https://github.com/o/quoted.git'),
      ]);
      expect(parsed.includes, ['extra.gitconfig']);
    });
  });

  group('gitRemoteUrls', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('baocode-forge-io-');
    });

    tearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    test('reads remotes from .git/config with origin first, from root or subdir', () async {
      final repo = Directory(p.join(temp.path, 'repo'));
      final gitDir = Directory(p.join(repo.path, '.git'));
      final nested = Directory(p.join(repo.path, 'lib', 'src'));
      await gitDir.create(recursive: true);
      await nested.create(recursive: true);
      await File(p.join(gitDir.path, 'config')).writeAsString('''
[remote "upstream"]
  url = https://github.com/upstream/project.git
[remote "origin"]
  url = git@github.com:me/project.git
''');

      expect(await gitRemoteUrls(repo.path), [
        'git@github.com:me/project.git',
        'https://github.com/upstream/project.git',
      ]);
      expect(await gitRemoteUrls(nested.path), [
        'git@github.com:me/project.git',
        'https://github.com/upstream/project.git',
      ]);
    });

    test('resolves worktree .git file via commondir', () async {
      final mainGit = Directory(p.join(temp.path, 'main', '.git'));
      final wtGit = Directory(p.join(mainGit.path, 'worktrees', 'feat'));
      final wtDir = Directory(p.join(temp.path, 'wt-feat'));
      await wtGit.create(recursive: true);
      await wtDir.create(recursive: true);
      await File(p.join(mainGit.path, 'config')).writeAsString('''
[remote "origin"]
  url = https://github.com/baocode-dev/baocode.git
''');
      await File(p.join(wtGit.path, 'commondir')).writeAsString('../..\n');
      await File(p.join(wtDir.path, '.git')).writeAsString(
        'gitdir: ${p.relative(wtGit.path, from: wtDir.path)}\n',
      );

      expect(await gitRemoteUrls(wtDir.path), [
        'https://github.com/baocode-dev/baocode.git',
      ]);
    });

    test('resolves submodule .git file directly', () async {
      final modGit = Directory(p.join(temp.path, 'parent', '.git', 'modules', 'sub'));
      final subDir = Directory(p.join(temp.path, 'parent', 'sub'));
      await modGit.create(recursive: true);
      await subDir.create(recursive: true);
      await File(p.join(modGit.path, 'config')).writeAsString('''
[remote "origin"]
  url = git@gitlab.com:g/sub.git
''');
      await File(p.join(subDir.path, '.git')).writeAsString(
        'gitdir: ../.git/modules/sub\n',
      );

      expect(await gitRemoteUrls(subDir.path), ['git@gitlab.com:g/sub.git']);
    });

    test('follows [include] path without infinite recursion', () async {
      final repo = Directory(p.join(temp.path, 'inc'));
      final gitDir = Directory(p.join(repo.path, '.git'));
      await gitDir.create(recursive: true);
      await File(p.join(gitDir.path, 'config')).writeAsString('''
[include]
  path = remotes.inc
''');
      await File(p.join(gitDir.path, 'remotes.inc')).writeAsString('''
[include]
  path = config
[remote "origin"]
  url = https://github.com/o/included.git
''');

      expect(await gitRemoteUrls(repo.path), [
        'https://github.com/o/included.git',
      ]);
    });

    test('supports bare repositories and returns empty for non-repos or missing paths', () async {
      final bare = Directory(p.join(temp.path, 'bare.git'));
      await bare.create(recursive: true);
      await File(p.join(bare.path, 'HEAD')).writeAsString('ref: refs/heads/main\n');
      await File(p.join(bare.path, 'config')).writeAsString('''
[remote "origin"]
  url = https://github.com/o/bare.git
''');
      expect(await gitRemoteUrls(bare.path), ['https://github.com/o/bare.git']);

      final plain = Directory(p.join(temp.path, 'plain'));
      await plain.create(recursive: true);
      expect(await gitRemoteUrls(plain.path), isEmpty);
      expect(await gitRemoteUrls(p.join(temp.path, 'does-not-exist')), isEmpty);
      expect(await gitRemoteUrls(''), isEmpty);
    });
  });
}
