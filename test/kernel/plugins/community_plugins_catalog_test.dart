import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_installer.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _commitV1 = 'abcdef1234567890abcdef1234567890abcdef12';
const _commitV2 = '2222222222222222222222222222222222222222';

Map<String, Object?> _validCommunityJson({
  String id = 'workbuddy',
  String source = 'github:alice/baocode-workbuddy#$_commitV1',
  String? remoteSource,
  String? commit = _commitV1,
  String version = '1.0.0',
  String repository = 'https://github.com/alice/baocode-workbuddy',
  String authorUrl = 'https://github.com/alice',
  Object? icon = const {'svg': 'icons/workbuddy.svg'},
  Object? readme = const {
    'en': 'docs/workbuddy.en.md',
    'zh': 'docs/workbuddy.zh.md',
  },
  Object? feedbackIssue = const {
    'owner': 'baocode-dev',
    'repo': 'baocode',
    'number': 42,
  },
}) => {
  'id': id,
  'name': 'baocode-plugin-$id',
  'label': {'en': 'WorkBuddy', 'zh': '工作伙伴'},
  'description': {'en': 'Community agent', 'zh': '社区智能体'},
  'source': source,
  'remoteSource': ?remoteSource,
  'commit': ?commit,
  'version': version,
  'author': 'Alice',
  'authorUrl': authorUrl,
  'repository': repository,
  'platforms': ['macos', 'Linux'],
  'icon': ?icon,
  'readme': ?readme,
  'feedbackIssue': ?feedbackIssue,
  'tags': ['coding', 'acp'],
};

class _FakeBun extends BunRuntime {
  @override
  BunInstall? get current => null;
  @override
  bool get downloading => false;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  String? configuredPath;
  @override
  Future<BunInstall?> detect() async => null;
  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) => Future.error(StateError('no runtime'));
  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      ensureInstalled();
}

class _FakeAssets implements PluginRuntimeAssets {
  _FakeAssets(this.entries);

  final List<CatalogEntry> entries;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => entries;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

class _FakeInstaller extends PluginInstaller {
  _FakeInstaller({required super.kernelsDir, required super.runtimeAssets})
    : super(bunRuntime: _FakeBun());

  final List<PluginSource> installedSources = [];
  String nextVersion = '1.1.0';
  String? nextRef = _commitV2;

  @override
  Future<PluginInstallResult> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
    Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
    verifyStaged,
    Future<void> Function(String id)? beforeReplace,
    bool enabled = true,
  }) async {
    installedSources.add(source);
    final id = switch (source) {
      GitHubPluginSource(:final subdir) => subdir ?? 'workbuddy',
      BundledPluginSource(:final id) => id,
      _ => 'workbuddy',
    };
    await beforeReplace?.call(id);
    final ref = source is GitHubPluginSource
        ? (source.ref ?? nextRef)
        : nextRef;
    final manifest = KernelPluginManifest(
      id: id,
      name: 'baocode-plugin-$id',
      version: nextVersion,
      label: 'WorkBuddy',
      description: 'Community agent',
      entry: 'src/index.ts',
    );
    final dir = p.join(installedRoot, id);
    await Directory(dir).create(recursive: true);
    return PluginInstallResult(
      installDir: dir,
      record: InstalledPluginRecord(
        id: id,
        name: manifest.name,
        version: manifest.version,
        source: source.canonical,
        resolvedRef: ref,
        enabled: enabled,
        installedAt: DateTime.utc(2026, 12, 30),
        manifest: manifest,
      ),
    );
  }

  @override
  Future<void> uninstall(
    InstalledPluginRecord record, {
    bool deleteData = false,
  }) async {}
}

void main() {
  final previousHttpOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousHttpOverrides);

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('baocode-comm-cat-test-');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('CatalogEntry community extensions', () {
    test('remains backward compatible with official catalog entries', () {
      final official = CatalogEntry.fromJson({
        'id': 'codex',
        'label': 'Codex',
        'description': 'OpenAI Codex',
        'source': 'bundled:codex',
        'bundled': true,
      });
      expect(official.isCommunity, isFalse);
      expect(official.author, isNull);
      expect(official.platforms, isEmpty);
      expect(official.supportsPlatform('macos'), isTrue);
      expect(official.readme, isNull);
      expect(official.readmeFor('zh'), isNull);
      expect(official.feedbackIssue, isNull);
      expect(official.tags, isEmpty);
      final encoded = official.toJson();
      expect(encoded.containsKey('isCommunity'), isFalse);
      expect(encoded.containsKey('platforms'), isFalse);
      expect(encoded.containsKey('readme'), isFalse);
      expect(encoded.containsKey('feedbackIssue'), isFalse);
      expect(encoded.containsKey('tags'), isFalse);
    });

    test('round-trips community fields and localizes readme/platforms', () {
      final entry = CatalogEntry.fromJson({
        ..._validCommunityJson(),
        'isCommunity': true,
      });
      expect(entry.isCommunity, isTrue);
      expect(entry.author, 'Alice');
      expect(entry.authorUrl, 'https://github.com/alice');
      expect(entry.repository, 'https://github.com/alice/baocode-workbuddy');
      expect(entry.version, '1.0.0');
      expect(entry.commit, _commitV1);
      expect(entry.supportsPlatform('macos'), isTrue);
      expect(entry.supportsPlatform('linux'), isTrue);
      expect(entry.supportsPlatform('windows'), isFalse);
      expect(entry.readmeFor('zh-CN'), 'docs/workbuddy.zh.md');
      expect(entry.readmeFor('fr'), 'docs/workbuddy.en.md');
      expect(
        entry.feedbackIssue?.htmlUrl,
        Uri.parse('https://github.com/baocode-dev/baocode/issues/42'),
      );
      expect(entry.tags, ['coding', 'acp']);

      final restored = CatalogEntry.fromJson(entry.toJson());
      expect(restored.isCommunity, isTrue);
      expect(restored.feedbackIssue, entry.feedbackIssue);
      expect(restored.readme, entry.readme);
      expect(restored.platforms, entry.platforms);
      expect(restored.tags, entry.tags);
    });

    test('supports plain string readme', () {
      final entry = CatalogEntry.fromJson(
        _validCommunityJson(readme: 'docs/workbuddy.md'),
      );
      expect(entry.readmeFor('en'), 'docs/workbuddy.md');
      expect(entry.readmeFor('zh'), 'docs/workbuddy.md');
    });
  });

  group('CommunityPluginsCatalog.parseList security validation', () {
    test('accepts valid pinned entry and marks isCommunity true', () {
      final entries = CommunityPluginsCatalog.parseList(
        {
          'plugins': [_validCommunityJson()],
        },
        officialIds: {'codex'},
      );
      expect(entries, hasLength(1));
      expect(entries.single.id, 'workbuddy');
      expect(entries.single.isCommunity, isTrue);
      expect(entries.single.commit, _commitV1);
    });

    test('rejects unpinned branches, tags, file:, bundled:, npm:', () {
      final bad = [
        _validCommunityJson(
          id: 'p1',
          source: 'github:alice/repo#main',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p2',
          source: 'github:alice/repo#v1.0.0',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p3',
          source: 'github:alice/repo',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p4',
          source: 'file:/tmp/evil',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p5',
          source: 'bundled:codex',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p6',
          source: 'npm:evil-pkg@1.0.0',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'p7',
          source: 'github:alice/repo#$_commitV1',
          commit: null,
        ),
        _validCommunityJson(
          id: 'p8',
          source: 'github:alice/repo#$_commitV1',
          commit: _commitV1.toUpperCase(),
        ),
        _validCommunityJson(
          id: 'p9',
          source: 'github:alice/repo#$_commitV1',
          commit: '1111111',
        ),
        _validCommunityJson(
          id: 'p10',
          source: 'github:alice/repo#$_commitV1',
          remoteSource: 'github:alice/repo#main',
          commit: _commitV1,
        ),
      ];
      expect(
        CommunityPluginsCatalog.parseList(bad).map((e) => e.id).toList(),
        isEmpty,
      );
    });

    test('rejects reserved claude-code and colliding official ids', () {
      final bad = [
        _validCommunityJson(id: 'claude-code'),
        _validCommunityJson(id: 'codex'),
        _validCommunityJson(id: 'Bad_Id'),
        _validCommunityJson(id: '-leading'),
      ];
      expect(
        CommunityPluginsCatalog.parseList(bad, officialIds: {'codex'}),
        isEmpty,
      );
    });

    test('rejects bundled: true and official GitHub repository sources', () {
      final bad = [
        {..._validCommunityJson(id: 'fake-bundled'), 'bundled': true},
        _validCommunityJson(
          id: 'official-src',
          source: 'github:baocode-dev/baocode#$_commitV1',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'official-src-case',
          source: 'github:BaoCode-Dev/BaoCode#$_commitV1',
          commit: _commitV1,
        ),
        _validCommunityJson(
          id: 'official-remote',
          source: 'github:alice/community-plugin#$_commitV1',
          remoteSource: 'github:baocode-dev/baocode#$_commitV1',
          commit: _commitV1,
        ),
      ];
      expect(
        CommunityPluginsCatalog.parseList(bad).map((e) => e.id).toList(),
        isEmpty,
      );
    });

    test('rejects unsafe icon, readme paths, and non-https URLs', () {
      final bad = [
        _validCommunityJson(id: 'i1', icon: {'svg': '../evil.svg'}),
        _validCommunityJson(id: 'i2', icon: {'svg': 'icons/../evil.svg'}),
        _validCommunityJson(id: 'i3', icon: {'image': 'icons/a.jpg'}),
        _validCommunityJson(id: 'i4', icon: {'svg': 'docs/a.svg'}),
        _validCommunityJson(id: 'i5', icon: {'svg': '/icons/a.svg'}),
        _validCommunityJson(
          id: 'i6',
          icon: {'svg': 'icons/ok.svg', 'svgDark': 'icons/../bad.svg'},
        ),
        _validCommunityJson(id: 'r1', readme: '../README.md'),
        _validCommunityJson(id: 'r2', readme: {'zh': 'docs/../secret.md'}),
        _validCommunityJson(id: 'r3', readme: 'docs/a.txt'),
        _validCommunityJson(id: 'r4', readme: 'icons/a.md'),
        _validCommunityJson(id: 'u1', repository: 'http://github.com/a/b'),
        _validCommunityJson(id: 'u2', authorUrl: 'http://example.com/a'),
        _validCommunityJson(
          id: 'u3',
          repository: 'https://user:pass@github.com/a/b',
        ),
        _validCommunityJson(
          id: 'f1',
          feedbackIssue: {'owner': '../bad', 'repo': 'r', 'number': 1},
        ),
      ];
      expect(
        CommunityPluginsCatalog.parseList(bad).map((e) => e.id).toList(),
        isEmpty,
      );
    });

    test('deduplicates entries by id preserving the first valid one', () {
      final entries = CommunityPluginsCatalog.parseList([
        _validCommunityJson(id: 'dup', version: '1.0.0'),
        _validCommunityJson(
          id: 'dup',
          version: '9.9.9',
          source: 'github:alice/baocode-workbuddy#$_commitV2',
          commit: _commitV2,
        ),
      ]);
      expect(entries, hasLength(1));
      expect(entries.single.version, '1.0.0');
    });
  });

  group('fetchCommunityCatalog & fallback behavior', () {
    test('loads from primary feed, caches index and icon', () async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final fallback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await primary.close(force: true);
        await fallback.close(force: true);
      });
      var fallbackHits = 0;

      primary.listen((req) async {
        if (req.uri.path == '/community-plugins/index.json') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write(
              jsonEncode({
                'plugins': [_validCommunityJson()],
              }),
            );
        } else if (req.uri.path == '/community-plugins/icons/workbuddy.svg') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write('<svg></svg>');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });
      fallback.listen((req) async {
        fallbackHits++;
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });

      final cacheDir = p.join(tempDir.path, 'cache');
      final result = await fetchCommunityCatalog(
        primaryFeed: Uri.parse(
          'http://127.0.0.1:${primary.port}/community-plugins/index.json',
        ),
        fallbackFeed: Uri.parse(
          'http://127.0.0.1:${fallback.port}/community-plugins/index.json',
        ),
        cacheDir: cacheDir,
        client: HttpClient.new,
      );

      expect(result.fromCache, isFalse);
      expect(result.entries, hasLength(1));
      expect(result.entries.single.id, 'workbuddy');
      expect(fallbackHits, 0);
      expect(File(p.join(cacheDir, 'index.json')).existsSync(), isTrue);
      expect(
        File(p.join(cacheDir, 'icons', 'workbuddy.svg')).readAsStringSync(),
        '<svg></svg>',
      );
    });

    test('falls back to GitHub Raw when primary returns 500 or empty', () async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final fallback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await primary.close(force: true);
        await fallback.close(force: true);
      });

      primary.listen((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      fallback.listen((req) async {
        if (req.uri.path == '/site/community-plugins/index.json') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write(
              jsonEncode({
                'plugins': [_validCommunityJson()],
              }),
            );
        } else if (req.uri.path ==
            '/site/community-plugins/icons/workbuddy.svg') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write('<svg id="fb"></svg>');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final cacheDir = p.join(tempDir.path, 'cache-fb');
      final result = await fetchCommunityCatalog(
        primaryFeed: Uri.parse(
          'http://127.0.0.1:${primary.port}/community-plugins/index.json',
        ),
        fallbackFeed: Uri.parse(
          'http://127.0.0.1:${fallback.port}/site/community-plugins/index.json',
        ),
        cacheDir: cacheDir,
        client: HttpClient.new,
      );

      expect(result.fromCache, isFalse);
      expect(result.entries.single.id, 'workbuddy');
      expect(
        File(p.join(cacheDir, 'icons', 'workbuddy.svg')).readAsStringSync(),
        '<svg id="fb"></svg>',
      );
    });

    test('falls back per-icon to alternate feed when winning icon fails', () async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final fallback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await primary.close(force: true);
        await fallback.close(force: true);
      });

      primary.listen((req) async {
        if (req.uri.path == '/community-plugins/index.json') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write(
              jsonEncode({
                'plugins': [_validCommunityJson()],
              }),
            );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });
      fallback.listen((req) async {
        if (req.uri.path == '/site/community-plugins/icons/workbuddy.svg') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write('<svg id="alt"></svg>');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final cacheDir = p.join(tempDir.path, 'cache-icon-alt');
      final result = await fetchCommunityCatalog(
        primaryFeed: Uri.parse(
          'http://127.0.0.1:${primary.port}/community-plugins/index.json',
        ),
        fallbackFeed: Uri.parse(
          'http://127.0.0.1:${fallback.port}/site/community-plugins/index.json',
        ),
        cacheDir: cacheDir,
        client: HttpClient.new,
      );

      expect(result.fromCache, isFalse);
      expect(
        File(p.join(cacheDir, 'icons', 'workbuddy.svg')).readAsStringSync(),
        '<svg id="alt"></svg>',
      );
    });

    test('falls back to disk cache when both feeds fail', () async {
      final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = dead.port;
      await dead.close(force: true);

      final cacheDir = p.join(tempDir.path, 'cache-offline');
      await Directory(p.join(cacheDir, 'icons')).create(recursive: true);
      await File(p.join(cacheDir, 'index.json')).writeAsString(
        jsonEncode({
          'plugins': [_validCommunityJson()],
        }),
      );

      final result = await fetchCommunityCatalog(
        primaryFeed: Uri.parse('http://127.0.0.1:$deadPort/a/index.json'),
        fallbackFeed: Uri.parse('http://127.0.0.1:$deadPort/b/index.json'),
        cacheDir: cacheDir,
        client: HttpClient.new,
      );

      expect(result.fromCache, isTrue);
      expect(result.entries, hasLength(1));
      expect(result.entries.single.id, 'workbuddy');
      expect(result.iconDir, p.join(cacheDir, 'icons'));
    });

    test(
      'fetchCommunityReadme falls back across feeds and disk cache',
      () async {
        final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final fallback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          await primary.close(force: true);
          await fallback.close(force: true);
        });

        primary.listen((req) async {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });
        fallback.listen((req) async {
          if (req.uri.path == '/site/community-plugins/docs/workbuddy.zh.md') {
            req.response
              ..statusCode = HttpStatus.ok
              ..write('# 工作伙伴');
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final entry = CatalogEntry.fromJson(_validCommunityJson());
        final cacheDir = p.join(tempDir.path, 'cache-doc');
        final primaryUri = Uri.parse(
          'http://127.0.0.1:${primary.port}/community-plugins/index.json',
        );
        final fallbackUri = Uri.parse(
          'http://127.0.0.1:${fallback.port}/site/community-plugins/index.json',
        );

        final doc = await fetchCommunityReadme(
          entry,
          'zh-CN',
          primaryFeed: primaryUri,
          fallbackFeed: fallbackUri,
          cacheDir: cacheDir,
          client: HttpClient.new,
        );
        expect(doc, '# 工作伙伴');

        // Now close fallback and verify cache fallback works.
        await fallback.close(force: true);
        final cachedDoc = await fetchCommunityReadme(
          entry,
          'zh-CN',
          primaryFeed: primaryUri,
          fallbackFeed: fallbackUri,
          cacheDir: cacheDir,
          client: HttpClient.new,
        );
        expect(cachedDoc, '# 工作伙伴');
      },
    );

    test(
      'readInstalledPluginReadme blocks symlink escape and oversized files',
      () async {
        final installDir = Directory(p.join(tempDir.path, 'installed-plugin'))
          ..createSync(recursive: true);
        final secretFile = File(p.join(tempDir.path, 'secret.txt'))
          ..writeAsStringSync('top secret');

        // Normal README.md
        final readme = File(p.join(installDir.path, 'README.md'))
          ..writeAsStringSync('# Hello');
        expect(await readInstalledPluginReadme(installDir.path), '# Hello');

        // Oversized README.md (> 256 KB)
        await readme.writeAsBytes(List.filled(256 * 1024 + 1, 65));
        expect(await readInstalledPluginReadme(installDir.path), isNull);

        // Symlink escaping installDir
        await readme.delete();
        await Link(readme.path).create(secretFile.path);
        expect(await readInstalledPluginReadme(installDir.path), isNull);
      },
    );
  });

  group('PluginUpdateInfo helpers', () {
    test('compares semver with pre-release suffixes cleanly', () {
      expect(PluginUpdateInfo.isNewerVersion('1.0.1', '1.0.0'), isTrue);
      expect(PluginUpdateInfo.isNewerVersion('2.0.0', '1.9.9'), isTrue);
      expect(PluginUpdateInfo.isNewerVersion('1.0.0', '1.0.0-beta.1'), isTrue);
      expect(
        PluginUpdateInfo.isNewerVersion('1.0.0-beta.2', '1.0.0-beta.1'),
        isTrue,
      );
      expect(PluginUpdateInfo.isNewerVersion('1.0.0+99', '1.0.0+1'), isFalse);
      expect(PluginUpdateInfo.isNewerVersion('1.0.0', '1.0.1'), isFalse);
      expect(PluginUpdateInfo.isNewerVersion('invalid', '1.0.0'), isFalse);
    });

    test('matches GitHub package owner/repo/subdir case-insensitively', () {
      expect(
        PluginUpdateInfo.isSameGitHubPackage(
          'github:Alice/Repo/sub#$_commitV1',
          'github:alice/repo/sub#$_commitV2',
        ),
        isTrue,
      );
      expect(
        PluginUpdateInfo.isSameGitHubPackage(
          'github:alice/repo/subA#$_commitV1',
          'github:alice/repo/subB#$_commitV2',
        ),
        isFalse,
      );
      expect(
        PluginUpdateInfo.isSameGitHubPackage(
          'github:alice/other#$_commitV1',
          'github:alice/repo#$_commitV2',
        ),
        isFalse,
      );
      expect(
        PluginUpdateInfo.isSameGitHubPackage(
          'file:/local/workbuddy',
          'github:alice/repo#$_commitV2',
        ),
        isFalse,
      );
    });
  });

  group('IoKernelPluginManager community catalog & updates', () {
    test('detects community update, avoids hijacked repo, upgrades and clears badge', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var hits = 0;
      var servedList = <Map<String, Object?>>[
        _validCommunityJson(
          id: 'workbuddy',
          source: 'github:alice/baocode-workbuddy#$_commitV2',
          commit: _commitV2,
          version: '1.1.0',
        ),
        _validCommunityJson(
          id: 'spoofed',
          source: 'github:mallory/spoofed#$_commitV2',
          repository: 'https://github.com/mallory/spoofed',
          commit: _commitV2,
          version: '9.9.9',
        ),
      ];
      server.listen((req) async {
        if (req.uri.path == '/community-plugins/index.json') {
          hits++;
          req.response
            ..statusCode = HttpStatus.ok
            ..write(jsonEncode({'plugins': servedList}));
        } else if (req.uri.path == '/community-plugins/docs/workbuddy.zh.md') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write('# 工作伙伴文档');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final kernelsDir = p.join(tempDir.path, 'kernels');
      final cacheDir = p.join(tempDir.path, 'community-cache');
      final assets = _FakeAssets(const []);
      final installer = _FakeInstaller(
        kernelsDir: kernelsDir,
        runtimeAssets: assets,
      );
      var now = DateTime.utc(2026, 12, 30, 12);

      // Seed installed.json with workbuddy (v1) and spoofed (different repo!).
      await Directory(kernelsDir).create(recursive: true);
      await File(p.join(kernelsDir, 'installed.json')).writeAsString(
        jsonEncode({
          'version': 1,
          'plugins': [
            InstalledPluginRecord(
              id: 'workbuddy',
              name: 'baocode-plugin-workbuddy',
              version: '1.0.0',
              source: 'github:alice/baocode-workbuddy#$_commitV1',
              resolvedRef: _commitV1,
              enabled: true,
              installedAt: now,
              manifest: const KernelPluginManifest(
                id: 'workbuddy',
                name: 'baocode-plugin-workbuddy',
                version: '1.0.0',
                label: 'WorkBuddy',
                description: 'Community agent',
                entry: 'src/index.ts',
              ),
            ).toJson(),
            InstalledPluginRecord(
              id: 'spoofed',
              name: 'spoofed',
              version: '1.0.0',
              source: 'github:original-owner/spoofed#$_commitV1',
              resolvedRef: _commitV1,
              enabled: true,
              installedAt: now,
              manifest: const KernelPluginManifest(
                id: 'spoofed',
                name: 'spoofed',
                version: '1.0.0',
                label: 'Spoofed',
                description: 'Local or different repo plugin',
                entry: 'src/index.ts',
              ),
            ).toJson(),
          ],
        }),
      );

      final feedUri = Uri.parse(
        'http://127.0.0.1:${server.port}/community-plugins/index.json',
      );
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: _FakeBun(),
        kernelsDir: kernelsDir,
        runtimeAssets: assets,
        installer: installer,
        communityPrimaryFeed: feedUri,
        communityFallbackFeed: feedUri,
        communityCacheDir: cacheDir,
        communityHttpClient: HttpClient.new,
        autoCheckCommunity: false,
        clock: () => now,
      );
      addTearDown(manager.dispose);

      await manager.initialize();
      expect(manager.communityCatalog, isEmpty);

      await manager.refreshCommunityCatalog();
      expect(hits, 1);
      expect(manager.communityCatalog, hasLength(2));
      expect(manager.availableUpdateCount, 1);
      expect(manager.availableUpdates.containsKey('workbuddy'), isTrue);
      expect(manager.availableUpdates.containsKey('spoofed'), isFalse);
      expect(
        manager.availableUpdates['workbuddy']!.source,
        'github:alice/baocode-workbuddy#$_commitV2',
      );

      // TTL prevents immediate re-fetch.
      now = now.add(const Duration(minutes: 5));
      await manager.refreshCommunityCatalog();
      expect(hits, 1);

      // Force bypasses TTL.
      await manager.refreshCommunityCatalog(force: true);
      expect(hits, 2);

      // Update upgrades using the pinned v2 source and clears the badge.
      final updated = await manager.update('workbuddy');
      expect(
        installer.installedSources.last.canonical,
        'github:alice/baocode-workbuddy#$_commitV2',
      );
      expect(updated.resolvedRef, _commitV2);
      expect(updated.version, '1.1.0');
      expect(manager.availableUpdateCount, 0);
      expect(manager.availableUpdates, isEmpty);

      // Readme helpers work for both catalog entry and installed directory.
      final remoteReadme = await manager.loadPluginReadme(
        manager.communityCatalog.firstWhere((e) => e.id == 'workbuddy'),
        'zh-CN',
      );
      expect(remoteReadme, '# 工作伙伴文档');
      final installedReadmeFile = File(
        p.join(manager.installDirOf('workbuddy')!, 'README.md'),
      );
      await installedReadmeFile.writeAsString('# Installed WorkBuddy');
      expect(
        await manager.loadInstalledPluginReadme('workbuddy'),
        '# Installed WorkBuddy',
      );

      // Uninstall clears any pending available update badge as well.
      servedList = [
        _validCommunityJson(
          id: 'workbuddy',
          source: 'github:alice/baocode-workbuddy#${'3' * 40}',
          commit: '3' * 40,
          version: '2.0.0',
        ),
      ];
      await manager.checkCommunityUpdates(force: true);
      expect(manager.availableUpdateCount, 1);
      await manager.uninstall('workbuddy');
      expect(manager.availableUpdateCount, 0);
    });

    test('retries immediately after offline cache fallback and prevents same-commit loop or downgrade prompt', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var online = false;
      var hits = 0;
      var servedList = <Map<String, Object?>>[
        _validCommunityJson(
          id: 'same-commit',
          source: 'github:alice/same-commit#$_commitV1',
          repository: 'https://github.com/alice/same-commit',
          commit: _commitV1,
          version: '1.5.0',
        ),
        _validCommunityJson(
          id: 'older-remote',
          source: 'github:alice/older-remote#$_commitV2',
          repository: 'https://github.com/alice/older-remote',
          commit: _commitV2,
          version: '1.0.0',
        ),
      ];
      server.listen((req) async {
        hits++;
        if (!online) {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
          return;
        }
        if (req.uri.path == '/community-plugins/index.json') {
          req.response
            ..statusCode = HttpStatus.ok
            ..write(jsonEncode({'plugins': servedList}));
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final kernelsDir = p.join(tempDir.path, 'kernels-retry');
      final cacheDir = p.join(tempDir.path, 'community-cache-retry');
      await Directory(kernelsDir).create(recursive: true);
      final now = DateTime.utc(2026, 12, 30, 12);
      await File(p.join(kernelsDir, 'installed.json')).writeAsString(
        jsonEncode({
          'version': 1,
          'plugins': [
            InstalledPluginRecord(
              id: 'same-commit',
              name: 'baocode-plugin-same-commit',
              version: '1.0.0',
              source: 'github:alice/same-commit#$_commitV1',
              resolvedRef: _commitV1,
              enabled: true,
              installedAt: now,
              manifest: const KernelPluginManifest(
                id: 'same-commit',
                name: 'baocode-plugin-same-commit',
                version: '1.0.0',
                label: 'Same Commit',
                description: 'Version drift on same commit',
                entry: 'src/index.ts',
              ),
            ).toJson(),
            InstalledPluginRecord(
              id: 'older-remote',
              name: 'baocode-plugin-older-remote',
              version: '2.0.0',
              source: 'github:alice/older-remote#$_commitV1',
              resolvedRef: _commitV1,
              enabled: true,
              installedAt: now,
              manifest: const KernelPluginManifest(
                id: 'older-remote',
                name: 'baocode-plugin-older-remote',
                version: '2.0.0',
                label: 'Older Remote',
                description: 'Local version newer than catalog',
                entry: 'src/index.ts',
              ),
            ).toJson(),
          ],
        }),
      );

      final feedUri = Uri.parse(
        'http://127.0.0.1:${server.port}/community-plugins/index.json',
      );
      final assets = _FakeAssets(const []);
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: _FakeBun(),
        kernelsDir: kernelsDir,
        runtimeAssets: assets,
        installer: _FakeInstaller(
          kernelsDir: kernelsDir,
          runtimeAssets: assets,
        ),
        communityPrimaryFeed: feedUri,
        communityFallbackFeed: feedUri,
        communityCacheDir: cacheDir,
        communityHttpClient: HttpClient.new,
        autoCheckCommunity: false,
        clock: () => now,
      );
      addTearDown(manager.dispose);

      await manager.initialize();

      // Offline failure falls back to cache and must NOT start 15m TTL.
      await manager.refreshCommunityCatalog();
      final hitsAfterOffline = hits;
      expect(hitsAfterOffline, greaterThan(0));
      expect(manager.communityCatalog, isEmpty);

      // Next non-force refresh retries immediately when back online.
      online = true;
      await manager.refreshCommunityCatalog();
      expect(hits, greaterThan(hitsAfterOffline));
      expect(manager.communityCatalog, hasLength(2));

      // Same commit must NOT loop even if catalog version is higher;
      // older catalog version must NOT prompt downgrade even at new commit.
      expect(manager.availableUpdateCount, 0);
      expect(manager.availableUpdates, isEmpty);
    });

    test(
      'rejects unsafe HTTP redirect and ancestor symlink in icon cache',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/redirect/index.json') {
            req.response
              ..statusCode = HttpStatus.found
              ..headers.set(
                HttpHeaders.locationHeader,
                'http://127.0.0.1:${server.port}/target/index.json',
              );
          } else if (req.uri.path == '/sym/index.json') {
            req.response
              ..statusCode = HttpStatus.ok
              ..write(
                jsonEncode({
                  'plugins': [
                    _validCommunityJson(
                      icon: {'svg': 'icons/sub/nested/evil.svg'},
                    ),
                  ],
                }),
              );
          } else if (req.uri.path == '/sym/icons/sub/nested/evil.svg') {
            req.response
              ..statusCode = HttpStatus.ok
              ..write('<svg></svg>');
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.write(
              jsonEncode({
                'plugins': [_validCommunityJson()],
              }),
            );
          }
          await req.response.close();
        });

        final redirectCache = p.join(tempDir.path, 'cache-redirect');
        final redirectResult = await fetchCommunityCatalog(
          primaryFeed: Uri.parse(
            'http://127.0.0.1:${server.port}/redirect/index.json',
          ),
          fallbackFeed: Uri.parse(
            'http://127.0.0.1:${server.port}/redirect/index.json',
          ),
          cacheDir: redirectCache,
          client: HttpClient.new,
        );
        expect(redirectResult.fromCache, isTrue);
        expect(redirectResult.entries, isEmpty);

        // Place an ancestor symlink icons/sub -> outsideDir.
        final outsideDir = Directory(p.join(tempDir.path, 'outside'))
          ..createSync(recursive: true);
        final symCache = p.join(tempDir.path, 'cache-sym');
        final iconsDir = Directory(p.join(symCache, 'icons'))
          ..createSync(recursive: true);
        await Link(p.join(iconsDir.path, 'sub')).create(outsideDir.path);

        final symResult = await fetchCommunityCatalog(
          primaryFeed: Uri.parse(
            'http://127.0.0.1:${server.port}/sym/index.json',
          ),
          fallbackFeed: Uri.parse(
            'http://127.0.0.1:${server.port}/sym/index.json',
          ),
          cacheDir: symCache,
          client: HttpClient.new,
        );
        expect(symResult.fromCache, isFalse);
        expect(
          Directory(p.join(outsideDir.path, 'nested')).existsSync(),
          isFalse,
        );
        expect(
          File(p.join(outsideDir.path, 'nested', 'evil.svg')).existsSync(),
          isFalse,
        );
      },
    );

    test('parses real site/community-plugins/index.json and validates all referenced assets exist', () {
      final baseDir = p.join('site', 'community-plugins');
      final indexFile = File(p.join(baseDir, 'index.json'));
      expect(indexFile.existsSync(), isTrue);

      final decoded = jsonDecode(indexFile.readAsStringSync());
      final entries = CommunityPluginsCatalog.parseList(decoded);
      expect(entries, isNotEmpty);

      final workbuddy = entries.where((e) => e.id == 'workbuddy').firstOrNull;
      expect(workbuddy, isNotNull);
      expect(workbuddy!.isCommunity, isTrue);
      expect(workbuddy.commit, matches(CommunityPluginsCatalog.commitPattern));
      expect(workbuddy.feedbackIssue?.owner, 'baocode-dev');
      expect(workbuddy.feedbackIssue?.repo, 'baocode');
      expect(workbuddy.feedbackIssue?.number, 2006);

      for (final entry in entries) {
        expect(entry.commit, matches(CommunityPluginsCatalog.commitPattern));
        if (entry.icon case FilePluginIcon(
          :final path,
          :final darkRelativePath,
        )) {
          final iconFile = File(p.join(baseDir, path));
          expect(iconFile.existsSync(), isTrue, reason: 'missing icon: $path');
          expect(iconFile.lengthSync(), greaterThan(0));
          if (darkRelativePath case final darkPath?) {
            final darkFile = File(p.join(baseDir, darkPath));
            expect(
              darkFile.existsSync(),
              isTrue,
              reason: 'missing dark icon: $darkPath',
            );
            expect(darkFile.lengthSync(), greaterThan(0));
          }
        }
        if (entry.readme case final readme?) {
          for (final rel in readme.values.values) {
            final docFile = File(p.join(baseDir, rel));
            expect(docFile.existsSync(), isTrue, reason: 'missing doc: $rel');
            expect(docFile.lengthSync(), greaterThan(0));
          }
        }
      }
    });
    test('rejects repository URL that does not match source owner/repo', () {
      final parsed = CommunityPluginsCatalog.parseList([
        _validCommunityJson(
          id: 'mismatch-owner',
          source: 'github:alice/plugin-a#$_commitV1',
          repository: 'https://github.com/mallory/plugin-a',
        ),
        _validCommunityJson(
          id: 'mismatch-repo',
          source: 'github:alice/plugin-a#$_commitV1',
          repository: 'https://github.com/alice/plugin-b',
        ),
        _validCommunityJson(
          id: 'non-github-host',
          source: 'github:alice/plugin-a#$_commitV1',
          repository: 'https://gitlab.com/alice/plugin-a',
        ),
        _validCommunityJson(
          id: 'extra-path',
          source: 'github:alice/plugin-a#$_commitV1',
          repository: 'https://github.com/alice/plugin-a/tree/main',
        ),
        _validCommunityJson(
          id: 'valid-dot-git',
          source: 'github:Alice/Plugin-A#$_commitV1',
          repository: 'https://github.com/alice/plugin-a.git',
        ),
        _validCommunityJson(
          id: 'valid-trailing-slash',
          source: 'github:alice/plugin-b#$_commitV1',
          repository: 'https://github.com/alice/plugin-b/',
        ),
      ]);
      expect(parsed.map((e) => e.id).toList(), [
        'valid-dot-git',
        'valid-trailing-slash',
      ]);
    });
  });
}
