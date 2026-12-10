import 'dart:async';

import 'package:baocode/ide/git/git_repository.dart';
import 'package:baocode/ide/git/git_service.dart';
import 'package:baocode/ide/git/repository_scan.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../git/fake_git.dart';
import 'fake_files.dart';

class _Repository extends IdeGitRepository {
  _Repository(FakeGit fake)
    : super(
        IdeGitService(
          fake.root,
          runner: fake.run,
          watcher: (_) => const Stream.empty(),
        ),
        refreshDelay: Duration.zero,
      );

  int disposals = 0;

  @override
  void dispose() {
    disposals++;
    super.dispose();
  }
}

class _Repositories {
  final fakes = <String, FakeGit>{};
  final opened = <(String, _Repository)>[];

  FakeGit at(String path) => fakes[path] ??= FakeGit(path);

  _Repository open(String path) {
    final repository = _Repository(at(path));
    opened.add((path, repository));
    return repository;
  }
}

void main() {
  test(
    'rescan discovers new repositories and retains objects and selection',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final app = inRoot('app');
      final api = inRoot('api');
      var found = <String>[];
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => found,
          open: repositories.open,
        ),
      );
      addTearDown(workspace.dispose);
      await pumpEventQueue();
      expect(workspace.repositories, isEmpty);

      found = [app];
      await workspace.rescanRepositories();
      final appGit = workspace.repositories.single.$2;
      expect(appGit.loaded, isTrue);
      expect(appGit.isRepository, isTrue);
      workspace.selectRepository(appGit);

      found = [app, api, app];
      await workspace.rescanRepositories();
      expect(
        [for (final (path, _) in workspace.repositories) path],
        [app, api],
      );
      expect(workspace.repositories.first.$2, same(appGit));
      expect(workspace.git, same(appGit));
      expect(workspace.repositories.last.$2.loaded, isTrue);
      await workspace.rescanRepositories();
      expect(
        [for (final (path, _) in repositories.opened) path],
        [testRoot, app, api],
      );
      expect(workspace.git, same(appGit));
    },
  );

  test(
    'rescan removes deleted repositories and releases their objects once',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final app = inRoot('app');
      final api = inRoot('api');
      var found = [app, api];
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => found,
          open: repositories.open,
        ),
      );
      addTearDown(workspace.dispose);
      await pumpEventQueue();
      final appGit = workspace.repositories.first.$2 as _Repository;
      final apiGit = workspace.repositories.last.$2 as _Repository;
      workspace.selectRepository(appGit);
      found = [api];
      await workspace.rescanRepositories();
      expect(workspace.repositories.single.$2, same(apiGit));
      expect(workspace.git, same(apiGit));
      expect(appGit.disposals, 1);
      expect(apiGit.disposals, 0);
    },
  );

  test(
    'a failed scan preserves the previous list and may be retried',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final app = inRoot('app');
      final failure = StateError('Directory is unavailable');
      var fail = false;
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async {
            if (fail) throw failure;
            return [app];
          },
          open: repositories.open,
        ),
      );
      addTearDown(workspace.dispose);
      await pumpEventQueue();
      final original = workspace.repositories.single.$2 as _Repository;
      workspace.selectRepository(original);
      fail = true;
      await expectLater(workspace.rescanRepositories(), throwsA(same(failure)));
      expect(workspace.repositories.single.$2, same(original));
      expect(workspace.git, same(original));
      expect(original.disposals, 0);
      fail = false;
      await workspace.rescanRepositories();
      expect(workspace.repositories.single.$2, same(original));
    },
  );

  test(
    'concurrent rescans share work and initial results cannot overwrite them',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final initial = Completer<List<String>>();
      final rescanned = Completer<List<String>>();
      var scans = 0;
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) => ++scans == 1 ? initial.future : rescanned.future,
          open: repositories.open,
        ),
      );
      addTearDown(workspace.dispose);
      final first = workspace.rescanRepositories();
      final second = workspace.rescanRepositories();
      expect(first, same(second));
      await pumpEventQueue();
      expect(scans, 2);
      rescanned.complete([inRoot('new')]);
      await first;
      initial.complete([inRoot('old')]);
      await pumpEventQueue();
      expect(workspace.repositories.single.$1, inRoot('new'));
      expect(
        [for (final (path, _) in repositories.opened) path],
        [testRoot, inRoot('new')],
      );
    },
  );

  test('a new repository status must load before rescan completes', () async {
    final repositories = _Repositories();
    repositories.at(testRoot).isRepository = false;
    final app = inRoot('app');
    final status = Completer<void>();
    repositories.at(app).hold = (arguments) =>
        FakeGit.subcommand(arguments) == 'status' ? status.future : null;
    var found = <String>[];
    final workspace = IdeWorkspace(
      testRoot,
      files: TreeFiles(const {}),
      git: repositories.open(testRoot),
      repositoryDetection: IdeRepositoryDetection(
        find: (_) async => found,
        open: repositories.open,
      ),
    );
    addTearDown(workspace.dispose);
    await pumpEventQueue();
    found = [app];
    var done = false;
    final rescan = workspace.rescanRepositories().then((_) => done = true);
    await pumpEventQueue();
    expect(done, isFalse);
    expect(workspace.repositories, isEmpty);
    status.complete();
    await rescan;
    expect(workspace.repositories.single.$2.state, isNotNull);
  });

  test('removing a root ignores its in-flight rescan result', () async {
    final repositories = _Repositories();
    final site = inRoot('site');
    final api = inRoot('api');
    final theme = inRoot('site/theme');
    final newRepository = inRoot('site/new');
    final pending = Completer<List<String>>();
    var holdSite = false;
    final workspace = IdeWorkspace(
      '/workspace',
      files: TreeFiles(const {}),
      roots: [site, api],
      gitOf: repositories.open,
      repositoryDetection: IdeRepositoryDetection(
        find: (folder) async {
          if (folder != site) return [];
          return holdSite ? pending.future : [theme];
        },
        open: repositories.open,
      ),
    );
    addTearDown(workspace.dispose);
    await pumpEventQueue();
    holdSite = true;
    final rescan = workspace.rescanRepositories();
    await pumpEventQueue();
    workspace.roots = [api];
    pending.complete([newRepository]);
    await rescan;
    expect([for (final (path, _) in workspace.repositories) path], [api]);
    expect(
      repositories.opened.any((entry) => entry.$1 == newRepository),
      isFalse,
    );
    expect(
      repositories.opened.firstWhere((entry) => entry.$1 == theme).$2.disposals,
      1,
    );
  });

  test(
    'overlapping roots share discovered repositories and release them once',
    () async {
      final repositories = _Repositories();
      final app = inRoot('app');
      final package = inRoot('app/package');
      var found = [package, package];
      final workspace = IdeWorkspace(
        '/workspace',
        files: TreeFiles(const {}),
        roots: [testRoot, app],
        gitOf: repositories.open,
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => found,
          open: repositories.open,
        ),
      );
      await pumpEventQueue();
      expect(
        workspace.repositories.where((entry) => entry.$1 == package),
        hasLength(1),
      );
      final packageGit = workspace.repositories
          .firstWhere((entry) => entry.$1 == package)
          .$2;
      await workspace.rescanRepositories();
      expect(
        workspace.repositories.where((entry) => entry.$1 == package),
        hasLength(1),
      );
      expect(
        workspace.repositories.firstWhere((entry) => entry.$1 == package).$2,
        same(packageGit),
      );
      workspace.roots = [app];
      expect((packageGit as _Repository).disposals, 0);
      found = [];
      await workspace.rescanRepositories();
      expect(packageGit.disposals, 1);
      workspace.dispose();
      expect(
        repositories.opened.every((entry) => entry.$2.disposals == 1),
        isTrue,
      );
    },
  );

  test(
    'opening one new repository fails without replacing the old list',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final app = inRoot('app');
      final added = inRoot('added');
      final broken = inRoot('broken');
      final failure = StateError('Cannot open repository');
      var found = [app];
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => found,
          open: (path) {
            if (path == broken) throw failure;
            return repositories.open(path);
          },
        ),
      );
      addTearDown(workspace.dispose);
      await pumpEventQueue();
      final original = workspace.repositories.single.$2 as _Repository;
      workspace.selectRepository(original);
      found = [app, added, broken];
      await expectLater(workspace.rescanRepositories(), throwsA(same(failure)));
      expect(workspace.repositories.single.$2, same(original));
      expect(workspace.git, same(original));
      expect(original.disposals, 0);
      expect(
        repositories.opened
            .firstWhere((entry) => entry.$1 == added)
            .$2
            .disposals,
        1,
      );
    },
  );

  test(
    'failed initial status of a new repository preserves the old list',
    () async {
      final repositories = _Repositories();
      repositories.at(testRoot).isRepository = false;
      final app = inRoot('app');
      final broken = inRoot('broken');
      repositories.at(broken).answers['status'] = const IdeGitOutput(
        128,
        '',
        'fatal: Permission denied',
      );
      var found = [app];
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => found,
          open: repositories.open,
        ),
      );
      addTearDown(workspace.dispose);
      await pumpEventQueue();
      final original = workspace.repositories.single.$2 as _Repository;
      found = [app, broken];
      await expectLater(workspace.rescanRepositories(), throwsA(isNotNull));
      expect(workspace.repositories.single.$2, same(original));
      expect(original.disposals, 0);
      expect(
        repositories.opened
            .firstWhere((entry) => entry.$1 == broken)
            .$2
            .disposals,
        1,
      );
    },
  );

  test(
    'disposed workspaces do not open repositories from a pending scan',
    () async {
      final repositories = _Repositories();
      final pending = Completer<List<String>>();
      final workspace = IdeWorkspace(
        testRoot,
        files: TreeFiles(const {}),
        git: repositories.open(testRoot),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) => pending.future,
          open: repositories.open,
        ),
      );
      workspace.dispose();
      pending.complete([inRoot('late')]);
      await pumpEventQueue();
      expect(repositories.opened, hasLength(1));
    },
  );
}
