import 'dart:async';

import 'package:baocode/ide/git/git_repository.dart';
import 'package:baocode/ide/git/git_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fake_git.dart';

void main() {
  late FakeGit git;
  late StreamController<String> changes;
  late IdeGitRepository repository;

  setUp(() async {
    git = FakeGit('/project');
    changes = StreamController<String>();
    repository = IdeGitRepository(
      IdeGitService(git.root, runner: git.run, watcher: (_) => changes.stream),
      refreshDelay: const Duration(milliseconds: 50),
    );
    await repository.refresh();
    git.calls.clear();
  });

  tearDown(() async {
    repository.dispose();
    await changes.close();
  });

  int statusReads() => git.callsTo('status').length;

  test('a repository Git refuses to read is kept as the reason, and marking '
      'it safe reads it', () async {
    // From the start refused: the folder Git named is another user's
    // (read at once, as the view does), not one that was read before.
    git.refusedOwnership = true;
    final refused = IdeGitRepository(
      IdeGitService(git.root, runner: git.run, watcher: (_) => changes.stream),
      refreshDelay: const Duration(milliseconds: 50),
    );
    addTearDown(refused.dispose);
    await refused.refresh();
    expect(refused.loaded, isTrue);
    expect(refused.isRepository, isFalse);
    final refusal = refused.ownershipRefusal;
    // The root as the service spells it: this machine's separators.
    expect(refusal?.root, p.normalize(git.root));

    await refused.markSafe(refusal!);

    expect(refused.ownershipRefusal, isNull);
    expect(refused.isRepository, isTrue);
    expect(refused.state?.head.branch, 'main');
  });

  test('files that keep changing do not hold the status back', () async {
    final ticker = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => changes.add(''),
    );
    addTearDown(ticker.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(statusReads(), greaterThanOrEqualTo(1));
  });

  test('a burst of changes reads the status once', () async {
    for (var i = 0; i < 20; i++) {
      changes.add('');
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(statusReads(), 1);
  });

  test('what changes in an ignored folder does not read the status; '
      'what changes beside it does', () async {
    git.status = '## main\x00!! build/\x00';
    await repository.refresh();
    git.calls.clear();
    for (var i = 0; i < 20; i++) {
      changes.add('/project/build/out/$i.o');
    }
    changes.add('/project/build');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(statusReads(), 0);

    changes.add('/project/lib/a.dart');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(statusReads(), 1);
  });

  test('refreshes asked while one waits to start are that one', () async {
    final release = Completer<void>();
    git.hold = (arguments) =>
        arguments.first == 'status' ? release.future : null;
    final running = repository.refresh();
    await Future<void>.delayed(Duration.zero);
    final waiting = [repository.refresh(), repository.refresh()];
    expect(identical(waiting[0], waiting[1]), isTrue);
    git.hold = null;
    release.complete();
    await running;
    await Future.wait(waiting);
    expect(statusReads(), 2);
  });

  test('a watch error reads the status again', () async {
    changes.addError(Exception('overflow'));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(statusReads(), 1);
  });

  test(
    'an operation forces a fresh status after a queued watcher refresh',
    () async {
      git.status = '## main...origin/main [behind 1]\x00';
      await repository.refresh();
      final statusRelease = Completer<void>();
      final pullRelease = Completer<void>();
      git.hold = (arguments) {
        if (arguments.first == 'status') return statusRelease.future;
        if (arguments.first == 'pull') return pullRelease.future;
        return null;
      };

      changes.add('');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final syncing = repository.sync();
      await Future<void>.delayed(Duration.zero);
      statusRelease.complete();
      await Future<void>.delayed(Duration.zero);
      git.status = '## main...origin/main\x00';
      pullRelease.complete();
      await syncing;

      expect(repository.state!.head.behind, 0);
    },
  );

  group('a push refused because the remote moved on', () {
    test('is recognized from Git\'s rejection text', () {
      expect(
        isGitPushRejected(
          'Cannot push.\n! [rejected] main -> main (fetch first)\n'
          'error: failed to push some refs',
        ),
        isTrue,
      );
      expect(
        isGitPushRejected(
          'Cannot push.\nerror: non-fast-forward updates were rejected',
        ),
        isTrue,
      );
      expect(
        isGitPushRejected('Cannot push.\n! [rejected] main -> main (先获取)'),
        isTrue,
      );
      expect(
        isGitPushRejected('Cannot push.\n提示：更新被拒绝，因为您当前分支的最新提交落后于其对应的远程分支。'),
        isTrue,
      );
      expect(isGitPushRejected('Cannot push. No such remote.'), isFalse);
    });
  });

  group('automatic fetch', () {
    tearDown(() {
      GitAutoFetchSetting.interval.value = Duration.zero;
    });

    test('parses and serializes git.autofetchInterval settings', () {
      expect(GitAutoFetchSetting.defaultInterval, Duration.zero);
      expect(GitAutoFetchSetting.parse(null), Duration.zero);
      expect(GitAutoFetchSetting.parse(0), Duration.zero);
      expect(GitAutoFetchSetting.parse(-10), Duration.zero);
      expect(GitAutoFetchSetting.parse(false), Duration.zero);
      expect(GitAutoFetchSetting.parse(60), const Duration(seconds: 60));
      expect(GitAutoFetchSetting.setting(Duration.zero), isNull);
      expect(GitAutoFetchSetting.setting(const Duration(minutes: 3)), 180);
      expect(GitAutoFetchSetting.setting(const Duration(minutes: 5)), 300);
    });

    test('fetches only the tracking remote non-interactively without flipping busy and refreshes behind', () async {
      GitAutoFetchSetting.interval.value = const Duration(milliseconds: 40);
      git.remotes = 'origin\nupstream\n';
      git.status = '## main...upstream/main\x00';
      var sawBusy = false;
      final auto = IdeGitRepository(
        IdeGitService(
          git.root,
          runner: git.run,
          watcher: (_) => changes.stream,
        ),
        refreshDelay: const Duration(milliseconds: 10),
      );
      addTearDown(auto.dispose);
      auto.addListener(() {
        if (auto.busy) sawBusy = true;
      });
      await auto.refresh();
      git.calls.clear();
      git.environments.clear();

      git.status = '## main...upstream/main [behind 1]\x00';
      await Future<void>.delayed(const Duration(milliseconds: 140));

      expect(git.callsTo('fetch'), isNotEmpty);
      expect(git.callsTo('fetch').first, [
        '-c',
        'credential.interactive=false',
        '-c',
        'core.askPass=',
        'fetch',
        '--prune',
        'upstream',
      ]);
      expect(git.environments, isNotEmpty);
      expect(git.environments.first, nonInteractiveGitEnvironment);
      expect(auto.state!.head.behind, 1);
      expect(sawBusy, isFalse);
    });

    test('a branch with no upstream is not fetched', () async {
      GitAutoFetchSetting.interval.value = const Duration(milliseconds: 40);
      git.status = '## main\x00';
      final auto = IdeGitRepository(
        IdeGitService(git.root, runner: git.run),
        refreshDelay: const Duration(milliseconds: 10),
      );
      addTearDown(auto.dispose);
      await auto.refresh();
      git.calls.clear();

      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(git.callsTo('fetch'), isEmpty);
    });

    test('fetch failure stays quiet and does not overwrite error', () async {
      GitAutoFetchSetting.interval.value = const Duration(milliseconds: 40);
      git.status = '## main...origin/main\x00';
      git.answers['fetch'] = const IdeGitOutput(
        128,
        '',
        'fatal: unable to access remote: Could not resolve host',
      );
      final auto = IdeGitRepository(
        IdeGitService(git.root, runner: git.run),
        refreshDelay: const Duration(milliseconds: 10),
      );
      addTearDown(auto.dispose);
      await auto.refresh();
      git.calls.clear();

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(git.callsTo('fetch'), isNotEmpty);
      expect(auto.error, isNull);
    });

    test('slow fetch does not pile up overlapping fetches', () async {
      GitAutoFetchSetting.interval.value = const Duration(milliseconds: 30);
      git.status = '## main...origin/main\x00';
      final release = Completer<void>();
      git.hold = (arguments) =>
          FakeGit.subcommand(arguments) == 'fetch' ? release.future : null;
      final auto = IdeGitRepository(
        IdeGitService(git.root, runner: git.run),
        refreshDelay: const Duration(milliseconds: 10),
      );
      addTearDown(auto.dispose);
      await auto.refresh();
      git.calls.clear();

      // Wait several intervals while the first fetch is still blocked.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(git.callsTo('fetch'), hasLength(1));

      git.hold = null;
      release.complete();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(git.callsTo('fetch').length, greaterThanOrEqualTo(2));
    });
  });

  group('past the status limit', () {
    String huge() => [
      '## main\x00',
      for (var i = 0; i <= IdeGitService.statusLimit; i++) '?? many/f$i\x00',
    ].join();

    test('only its first changes are kept, and file changes no longer read '
        'it until a refresh finds fewer', () async {
      final changes = StreamController<String>.broadcast();
      addTearDown(changes.close);
      final repository = IdeGitRepository(
        IdeGitService(
          git.root,
          runner: git.run,
          watcher: (_) => changes.stream,
        ),
        refreshDelay: const Duration(milliseconds: 20),
      );
      addTearDown(repository.dispose);
      git.status = huge();
      await repository.refresh();
      expect(repository.state!.didHitLimit, isTrue);
      expect(repository.state!.count, IdeGitService.statusLimit);
      expect(changes.hasListener, isFalse);

      git.calls.clear();
      changes.add('');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(statusReads(), 0);

      git.status = '## main\x00?? one\x00';
      await repository.refresh();
      expect(repository.state!.didHitLimit, isFalse);
      expect(changes.hasListener, isTrue);
      changes.add('');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(statusReads(), 2);
    });

    test(
      'Commit everything stages the whole tree, not the changes known',
      () async {
        git.status = huge();
        await repository.refresh();
        await repository.commitEverything('All');
        expect(git.callsTo('add'), [
          ['add', '-A', '--', '.'],
        ]);
      },
    );
  });

  group('multi-branch graph filter', () {
    Future<List<String>> waitForLog() async {
      // Accessing graph kicks off loading when stale.
      repository.graph;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      return git.callsTo('log').last;
    }

    test('toggles several branches, replaces Current Branch preset, '
        'and resets when all are unchecked', () async {
      git.status = '## main...origin/main\x00';
      await repository.refresh();
      git.calls.clear();

      expect(repository.graphBranches, isEmpty);
      expect(
        await waitForLog(),
        containsAll(['HEAD', '--branches', '--remotes']),
      );

      // Current Branch preset expands to HEAD + upstream.
      repository.graphBranch = ideGraphCurrentBranch;
      var args = await waitForLog();
      expect(args, containsAll(['HEAD', 'refs/remotes/origin/main']));
      expect(args, isNot(contains('--branches')));

      // Toggling a specific ref leaves the Current Branch preset for it alone.
      repository.toggleGraphBranch('refs/heads/feature');
      expect(repository.graphBranches, ['refs/heads/feature']);
      expect(repository.graphBranch, 'refs/heads/feature');
      args = await waitForLog();
      expect(args, contains('refs/heads/feature'));
      expect(args, isNot(contains('HEAD')));

      // Toggling another ref shows both together.
      repository.toggleGraphBranch('refs/remotes/origin/other');
      expect(repository.graphBranches, [
        'refs/heads/feature',
        'refs/remotes/origin/other',
      ]);
      expect(repository.graphBranch, isNull);
      args = await waitForLog();
      expect(
        args,
        containsAll(['refs/heads/feature', 'refs/remotes/origin/other']),
      );

      // Unchecking every selected ref falls back to All Branches.
      repository.toggleGraphBranch('refs/heads/feature');
      repository.toggleGraphBranch('refs/remotes/origin/other');
      expect(repository.graphBranches, isEmpty);
      args = await waitForLog();
      expect(args, containsAll(['HEAD', '--branches', '--remotes']));
    });

    test('toggling a branch leaves range mode', () async {
      repository.graphBranch = ideGraphRange(
        'refs/heads/main',
        'refs/heads/feature',
      );
      expect(ideGraphRangeOf(repository.graphBranch), isNotNull);

      repository.toggleGraphBranch('refs/heads/other');
      expect(repository.graphBranches, ['refs/heads/other']);
      expect(ideGraphRangeOf(repository.graphBranch), isNull);
    });
  });
}
