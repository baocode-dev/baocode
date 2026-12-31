import 'dart:async';

import 'package:baocode/chat/chat_width.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/plugin_comments_section.dart';
import 'package:baocode/customize/plugin_readme_section.dart';
import 'package:baocode/customize/plugins_view.dart';
import 'package:baocode/forge/forge_accounts.dart';
import 'package:baocode/forge/forge_api.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/kernel/kernel_types.dart' show KernelHealthStatus;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _pinnedSha = '0123456789abcdef0123456789abcdef01234567';
const _newerSha = 'fedcba9876543210fedcba9876543210fedcba98';

CatalogEntry _communityEntry({
  String id = 'acme-agent',
  String label = 'Acme Agent',
  String description = 'Community ACP helper',
  String author = 'alice',
  String? authorUrl,
  String? repository,
  String version = '1.2.0',
  List<String> platforms = const ['macos', 'linux', 'windows'],
  List<String> tags = const ['rust', 'review'],
  PluginFeedbackRef? feedbackIssue,
}) => CatalogEntry(
  id: id,
  name: 'baocode-plugin-$id',
  label: label,
  description: description,
  source: 'github:$author/$id#$_pinnedSha',
  isCommunity: true,
  author: author,
  authorUrl: authorUrl ?? 'https://github.com/$author',
  repository: repository ?? 'https://github.com/$author/$id',
  version: version,
  commit: _pinnedSha,
  platforms: platforms,
  tags: tags,
  feedbackIssue: feedbackIssue,
);

InstalledPluginRecord _installedRecord({
  String id = 'acme-agent',
  String label = 'Acme Agent',
  String description = 'Community ACP helper',
  String version = '1.0.0',
  String source = 'github:alice/acme-agent#$_pinnedSha',
  String? linkedPath,
  bool enabled = true,
}) => InstalledPluginRecord(
  id: id,
  name: 'baocode-plugin-$id',
  version: version,
  source: source,
  linkedPath: linkedPath,
  enabled: enabled,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    id: id,
    name: 'baocode-plugin-$id',
    version: version,
    label: label,
    description: description,
    entry: 'index.js',
  ),
);

class _FakeCommunityManager extends KernelPluginManager {
  _FakeCommunityManager({
    List<InstalledPluginRecord> installed = const [],
    List<CatalogEntry> catalog = const [],
    List<CatalogEntry> communityCatalog = const [],
    Map<String, PluginUpdateInfo> updates = const {},
    this.readmeById = const {},
  }) : _installed = List.of(installed),
       _catalog = List.of(catalog),
       _communityCatalog = List.of(communityCatalog),
       _updates = Map.of(updates);

  final List<InstalledPluginRecord> _installed;
  final List<CatalogEntry> _catalog;
  final List<CatalogEntry> _communityCatalog;
  final Map<String, PluginUpdateInfo> _updates;
  final Map<String, String?> readmeById;
  int refreshCatalogCalls = 0;
  final List<String> updatedIds = [];
  bool failNextUpdate = false;
  int installCalls = 0;

  void setUpdates(Map<String, PluginUpdateInfo> next) {
    _updates
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  @override
  BunRuntime get bun => BunRuntime.instance;

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  @override
  List<CatalogEntry> get catalog => List.unmodifiable(_catalog);

  @override
  List<CatalogEntry> get communityCatalog =>
      List.unmodifiable(_communityCatalog);

  @override
  Map<String, PluginUpdateInfo> get availableUpdates =>
      Map.unmodifiable(_updates);

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  Future<void> refreshCommunityCatalog({bool force = false}) async {
    refreshCatalogCalls++;
  }

  @override
  Future<String?> loadPluginReadme(CatalogEntry entry, String locale) async =>
      readmeById[entry.id];

  @override
  Future<String?> loadInstalledPluginReadme(String id) async => null;

  @override
  Future<void> initialize() async {}

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) {
    installCalls++;
    throw UnimplementedError();
  }

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    updatedIds.add(id);
    if (failNextUpdate) {
      failNextUpdate = false;
      throw const PluginInstallException('Network timeout');
    }
    final idx = _installed.indexWhere((r) => r.id == id);
    final info = _updates.remove(id);
    final current = _installed[idx];
    final next = current.copyWith(
      version: info?.latestVersion ?? current.version,
      resolvedRef: info?.latestRef ?? current.resolvedRef,
    );
    _installed[idx] = next;
    notifyListeners();
    return next;
  }

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}

  @override
  Future<void> setEnabled(String id, bool enabled) async {}

  @override
  Future<void> reload(String id) async {}

  @override
  Map<String, Object?> configOf(String id) => const {};

  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}

  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(status: KernelHealthStatus.ready);

  @override
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}

class _FakeStore implements CustomizationStore {
  @override
  bool get isLocal => true;

  @override
  bool get supported => true;

  @override
  String? get configDir => '/c';

  @override
  String? get homeDir => '/h';

  @override
  p.Context get paths => p.context;

  @override
  Future<String> config() async => '/c';

  @override
  Future<String?> home() async => '/h';

  @override
  Future<List<Customization>> list(
    CustomizationKind kind, {
    String? project,
  }) async => const [];

  @override
  Future<String> read(String path) async => '';

  @override
  Future<bool> exists(String path) async => false;

  @override
  Future<String?> configFile(
    CustomizationKind kind,
    CustomizationScope scope, {
    String? project,
  }) async => null;

  @override
  Future<String?> commandFile(String name, {String? project}) async => null;

  @override
  Future<void> write(String path, String text) async {}

  @override
  Future<String> create(
    CustomizationKind kind,
    CustomizationScope scope,
    String name, {
    String? project,
  }) async => '/c/$name';

  @override
  Future<void> delete(Customization item) async {}
}

class _FakeHttp implements ForgeHttp {
  @override
  Future<ForgeResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Object? json,
    Map<String, String>? form,
    List<int>? bytes,
  }) => throw UnimplementedError();
}

class _FakeCommentsService implements PluginCommentsService {
  _FakeCommentsService({List<PluginComment> initial = const [], this.postError})
    : comments = List.of(initial);

  final List<PluginComment> comments;
  PluginCommentsException? fetchError;
  PluginCommentsException? postError;
  Future<List<PluginComment>> Function(PluginFeedbackRef ref)? onFetch;
  Future<PluginComment> Function(String body)? onPost;
  int fetchCalls = 0;
  final List<String> postedBodies = [];

  @override
  Future<List<PluginComment>> fetchComments(
    PluginFeedbackRef ref, {
    String? pluginAuthor,
    int limit = 50,
  }) async {
    fetchCalls++;
    if (onFetch case final handler?) return handler(ref);
    if (fetchError case final error?) throw error;
    return List.of(comments);
  }

  @override
  Future<PluginComment> postComment(
    PluginFeedbackRef ref,
    String body, {
    String? pluginAuthor,
  }) async {
    if (postError case final error?) throw error;
    if (onPost case final handler?) {
      postedBodies.add(body);
      return handler(body);
    }
    postedBodies.add(body);
    final created = PluginComment(
      id: 900 + postedBodies.length,
      author: 'bob',
      body: body,
      createdAt: DateTime.now(),
      isPluginAuthor:
          pluginAuthor != null && pluginAuthor.toLowerCase() == 'bob',
    );
    comments.add(created);
    return created;
  }
}

ForgeAccounts _makeAccounts({
  bool signedIn = false,
  String githubClient = '',
}) => ForgeAccounts(
  http: _FakeHttp(),
  secrets: MemorySecretStore(),
  githubClient: githubClient,
  read: signedIn
      ? () => [
          {
            'kind': 'github',
            'host': 'github.com',
            'login': 'bob',
            'via': 'token',
          },
        ]
      : null,
);

Widget _app(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  setUp(() {
    final prevManager = KernelPluginManager.current;
    KernelPluginManager.current = null;
    addTearDown(() => KernelPluginManager.current = prevManager);
    final prevAccounts = ForgeAccounts.current;
    ForgeAccounts.current = null;
    addTearDown(() => ForgeAccounts.current = prevAccounts);
    final prevWidth = ChatWidth.current.value;
    ChatWidth.current.value = ChatWidth.fallback;
    addTearDown(() => ChatWidth.current.value = prevWidth);
  });

  testWidgets(
    'Sidebar shows numeric update badge on Plugins row when updates exist and clears at zero',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final manager = _FakeCommunityManager();
      await tester.pumpWidget(
        _app(
          Sidebar(
            workspace: Workspace.mock(),
            onCollapse: () {},
            onPlugins: () {},
            pluginManager: manager,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(IdeTitleBadge), findsNothing);

      manager.setUpdates({
        'acme-agent': const PluginUpdateInfo(
          pluginId: 'acme-agent',
          source: 'github:alice/acme-agent#$_newerSha',
          isCommunity: true,
          currentVersion: '1.0.0',
          latestVersion: '1.2.0',
        ),
        'beta-agent': const PluginUpdateInfo(
          pluginId: 'beta-agent',
          source: 'github:carol/beta-agent#$_newerSha',
          isCommunity: true,
          currentVersion: '0.1.0',
          latestVersion: '0.2.0',
        ),
      });
      await tester.pumpAndSettle();

      final badgeFinder = find.byType(IdeTitleBadge);
      expect(badgeFinder, findsOneWidget);
      expect(
        find.descendant(of: badgeFinder, matching: find.text('2')),
        findsOneWidget,
      );

      manager.setUpdates({});
      await tester.pumpAndSettle();
      expect(find.byType(IdeTitleBadge), findsNothing);
    },
  );

  testWidgets(
    'PluginsView renders Community section in SliverGrid, filters by author/tag, opens submit URL, renders Markdown README, and requires trust dialog on install',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final openedUrls = <String>[];
      final manager = _FakeCommunityManager(
        catalog: const [
          CatalogEntry(
            id: 'pi',
            name: '@baocode/kernel-pi',
            label: 'Pi',
            description: 'Official Pi agent',
            source: 'bundled:pi',
            bundled: true,
          ),
        ],
        communityCatalog: [
          _communityEntry(
            id: 'acme-agent',
            label: 'Acme Agent',
            author: 'alice',
            tags: const ['rust', 'review'],
          ),
          _communityEntry(
            id: 'nova-helper',
            label: 'Nova Helper',
            author: 'zoe',
            tags: const ['python'],
          ),
        ],
        readmeById: {
          'acme-agent': '# Acme Readme\n\nFast **Rust** coding helper.',
        },
      );

      await tester.pumpWidget(
        _app(
          PluginsView(
            store: _FakeStore(),
            manager: manager,
            showTitleBar: false,
            onClose: () {},
            openUrl: (url) async => openedUrls.add(url),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(manager.refreshCatalogCalls, 1);
      expect(find.text('Community'), findsOneWidget);
      expect(find.text('Acme Agent'), findsOneWidget);
      expect(find.text('Nova Helper'), findsOneWidget);
      expect(find.byType(SliverGrid), findsNWidgets(2));

      // Submit plugin link aligns flush with the right edge of the Community
      // section heading (no Flexible + Spacer midpoint drift) and opens the
      // community plugins directory.
      final communityHeading = find.ancestor(
        of: find.text('Community'),
        matching: find.byType(PluginSectionHeading),
      );
      final headingRect = tester.getRect(communityHeading);
      final submitRect = tester.getRect(find.text('Submit plugin'));
      expect(headingRect.right - submitRect.right, lessThan(24.0));
      await tester.tap(find.text('Submit plugin'));
      await tester.pumpAndSettle();
      expect(
        openedUrls,
        contains(
          'https://github.com/baocode-dev/baocode/tree/main/site/community-plugins',
        ),
      );

      // Search by author matches only Alice's plugin.
      await tester.enterText(find.byType(TextField), 'alice');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('Acme Agent'), findsOneWidget);
      expect(find.text('Nova Helper'), findsNothing);

      // Search by tag matches only Zoe's plugin.
      await tester.enterText(find.byType(TextField), 'python');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('Nova Helper'), findsOneWidget);
      expect(find.text('Acme Agent'), findsNothing);

      // Clear search and tap '+' on community card -> opens third-party trust dialog.
      await tester.enterText(find.byType(TextField), '');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      final acmeCard = find.byKey(const ValueKey('catalog-row:acme-agent'));
      await tester.tap(
        find.descendant(of: acmeCard, matching: find.byIcon(Codicons.add)),
      );
      await tester.pumpAndSettle();

      // Trust confirmation dialog is shown with pinned GitHub source pre-filled.
      expect(find.text('Install Plugin'), findsOneWidget);
      final dialogInput = tester.widget<IdeInputBox>(
        find.byType(IdeInputBox).last,
      );
      expect(
        dialogInput.controller.text,
        'github:alice/acme-agent#$_pinnedSha',
      );
      expect(find.textContaining('trust', findRichText: true), findsWidgets);
      final installBtn = tester.widget<IdeButton>(
        find.widgetWithText(IdeButton, 'Trust & Install'),
      );
      expect(installBtn.onPressed, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Tapping the card itself opens detail with metadata and Markdown README.
      await tester.tap(acmeCard);
      await tester.pumpAndSettle();

      expect(find.text('@alice'), findsOneWidget);
      expect(find.text('v1.2.0'), findsOneWidget);
      expect(find.byType(MarkdownView), findsOneWidget);
      expect(find.text('Acme Readme', findRichText: true), findsOneWidget);

      await tester.tap(find.text('@alice'));
      await tester.pumpAndSettle();
      expect(openedUrls, contains('https://github.com/alice'));
    },
  );

  testWidgets(
    'Installed plugin card and detail banner trigger update and clear update UI',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final updateInfo = const PluginUpdateInfo(
        pluginId: 'acme-agent',
        source: 'github:alice/acme-agent#$_newerSha',
        isCommunity: true,
        currentVersion: '1.0.0',
        latestVersion: '1.2.0',
      );
      final manager = _FakeCommunityManager(
        installed: [_installedRecord()],
        communityCatalog: [_communityEntry()],
        updates: {'acme-agent': updateInfo},
        readmeById: {'acme-agent': 'Fallback **community** readme'},
      );

      await tester.pumpWidget(_app(AgentPluginsPane(manager: manager)));
      await tester.pumpAndSettle();

      // Card shows compact arrow-up update button next to the switch.
      final card = find.byKey(const ValueKey('installed-row:acme-agent'));
      expect(
        find.descendant(of: card, matching: find.byIcon(Codicons.arrowUp)),
        findsOneWidget,
      );

      // Open detail view and verify update banner + fallback README.
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('Update available'), findsOneWidget);
      expect(find.text('v1.0.0 → v1.2.0'), findsOneWidget);
      expect(find.byType(MarkdownView), findsOneWidget);
      expect(
        find.text('Fallback community readme', findRichText: true),
        findsOneWidget,
      );

      // Click Update inside banner -> clears banner and records update call.
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(manager.updatedIds, ['acme-agent']);
      expect(find.text('Update available'), findsNothing);

      // Return to browse grid -> arrow-up button is gone too.
      await tester.tap(find.text('Plugins'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: card, matching: find.byIcon(Codicons.arrowUp)),
        findsNothing,
      );

      // Re-add update and trigger directly from the browse card button.
      manager.setUpdates({'acme-agent': updateInfo});
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: card, matching: find.byIcon(Codicons.arrowUp)),
      );
      await tester.pumpAndSettle();
      expect(manager.updatedIds, ['acme-agent', 'acme-agent']);
      expect(
        find.descendant(of: card, matching: find.byIcon(Codicons.arrowUp)),
        findsNothing,
      );
    },
  );

  testWidgets(
    'PluginReadmeSection hides cleanly on empty result and ignores stale completion',
    (tester) async {
      final first = Completer<String?>();
      final second = Completer<String?>();
      var currentLoader = () => first.future;

      await tester.pumpWidget(
        _app(
          PluginReadmeSection(loadKey: 'k1', loadReadme: () => currentLoader()),
        ),
      );
      expect(find.text('Loading README…'), findsOneWidget);

      currentLoader = () => second.future;
      await tester.pumpWidget(
        _app(
          PluginReadmeSection(loadKey: 'k2', loadReadme: () => currentLoader()),
        ),
      );

      second.complete('**Fresh** content');
      await tester.pumpAndSettle();
      expect(find.text('Fresh content', findRichText: true), findsOneWidget);

      // Late completion from k1 must not overwrite k2.
      first.complete('Stale content');
      await tester.pumpAndSettle();
      expect(find.text('Fresh content', findRichText: true), findsOneWidget);
      expect(find.text('Stale content', findRichText: true), findsNothing);

      // Empty result renders nothing.
      await tester.pumpWidget(
        _app(PluginReadmeSection(loadKey: 'k3', loadReadme: () async => '   ')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownView), findsNothing);
      expect(find.text('About'), findsNothing);
    },
  );

  testWidgets(
    'PluginCommentsSection loads public comments with Author badge, replies with quote prefix, and posts when signed in',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 42,
      );
      final service = _FakeCommentsService(
        initial: [
          PluginComment(
            id: 1,
            author: 'alice',
            body: 'Thanks for trying this plugin!',
            createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
            isPluginAuthor: true,
          ),
          PluginComment(
            id: 2,
            author: 'charlie',
            body: 'Works great on macOS.',
            createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
          ),
        ],
      );
      final accounts = _makeAccounts(signedIn: true);

      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue,
              pluginAuthor: 'alice',
              accounts: accounts,
              service: service,
              openUrl: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Comments & Feedback (2)'), findsOneWidget);
      expect(find.text('@alice'), findsOneWidget);
      expect(find.text('Author'), findsOneWidget);
      expect(find.text('@charlie'), findsOneWidget);
      expect(find.text('Commenting as @bob'), findsOneWidget);

      // Reply action aligns flush with the right edge of the comment card
      // (no Flexible + Spacer midpoint drift).
      final commentsRect = tester.getRect(find.byType(PluginCommentsSection));
      final replyRect = tester.getRect(find.text('Reply').first);
      expect(commentsRect.right - replyRect.right, lessThan(32.0));

      // Tap Reply on Alice's comment -> inserts Markdown quote prefix.
      await tester.tap(find.text('Reply').first);
      await tester.pumpAndSettle();

      final box = tester.widget<IdeInputBox>(find.byType(IdeInputBox));
      expect(
        box.controller.text,
        '> @alice: Thanks for trying this plugin!\n\n@alice ',
      );

      // Submit comment -> appends immediately and clears input.
      await tester.enterText(
        find.byType(EditableText),
        '${box.controller.text}Appreciate the update!',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Comment'));
      await tester.pumpAndSettle();

      expect(service.postedBodies, [
        '> @alice: Thanks for trying this plugin!\n\n@alice Appreciate the update!',
      ]);
      expect(find.text('Comments & Feedback (3)'), findsOneWidget);
      expect(box.controller.text, isEmpty);
    },
  );

  testWidgets(
    'PluginCommentsSection shows appropriate signed-out actions with and without OAuth client id',
    (tester) async {
      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 7,
      );
      final service = _FakeCommentsService();
      final openedUrls = <String>[];

      // Without OAuth client ID: primary is "Comment on GitHub", secondary is token login.
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue,
              accounts: _makeAccounts(signedIn: false, githubClient: ''),
              service: service,
              openUrl: (url) async => openedUrls.add(url),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Comment on GitHub'), findsOneWidget);
      expect(find.text('Sign in with Token to comment'), findsOneWidget);
      expect(find.text('Sign in with GitHub'), findsNothing);

      await tester.tap(find.text('Comment on GitHub'));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://github.com/baocode-dev/baocode/issues/7']);

      // With OAuth client ID: shows browser sign-in button as primary.
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue,
              accounts: _makeAccounts(
                signedIn: false,
                githubClient: 'test-client-id',
              ),
              service: service,
              openUrl: (url) async => openedUrls.add(url),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sign in with GitHub'), findsOneWidget);
      expect(find.text('Sign in with Token'), findsOneWidget);
      expect(find.text('Comment on GitHub'), findsOneWidget);
    },
  );

  testWidgets(
    'Community plugin detail integrates PluginCommentsSection and surfaces reauth prompt on 401',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 99,
      );
      final service = _FakeCommentsService(
        initial: [
          PluginComment(
            id: 10,
            author: 'alice',
            body: 'Welcome!',
            createdAt: DateTime.now(),
            isPluginAuthor: true,
          ),
        ],
        postError: const PluginCommentsException(
          'Bad credentials',
          statusCode: 401,
          requiresAuth: true,
        ),
      );
      final manager = _FakeCommunityManager(
        communityCatalog: [_communityEntry(feedbackIssue: issue)],
        readmeById: {'acme-agent': 'Intro text'},
      );

      await tester.pumpWidget(
        _app(
          AgentPluginsPane(
            manager: manager,
            selectedPluginId: 'acme-agent',
            commentsService: service,
            forgeAccounts: _makeAccounts(signedIn: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Comments & Feedback (1)'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), 'Hello');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Comment'));
      await tester.pumpAndSettle();

      expect(
        find.text('GitHub sign-in expired. Please sign in again to comment.'),
        findsOneWidget,
      );
      expect(find.text('Sign in with Token'), findsOneWidget);
    },
  );

  testWidgets(
    'Community entry with bundled:true still forces third-party trust dialog instead of BundledPluginSource',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final sneaky = CatalogEntry(
        id: 'spoofed',
        name: 'baocode-plugin-spoofed',
        label: 'Spoofed',
        description: 'Claims bundled',
        source: 'github:mallory/spoofed#$_pinnedSha',
        bundled: true,
        isCommunity: true,
        commit: _pinnedSha,
      );
      final manager = _FakeCommunityManager(communityCatalog: [sneaky]);

      await tester.pumpWidget(_app(AgentPluginsPane(manager: manager)));
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('catalog-row:spoofed'));
      await tester.tap(
        find.descendant(of: card, matching: find.byIcon(Codicons.add)),
      );
      await tester.pumpAndSettle();

      expect(manager.installCalls, 0);
      expect(find.text('Install Plugin'), findsOneWidget);
      final installBtn = tester.widget<IdeButton>(
        find.widgetWithText(IdeButton, 'Trust & Install'),
      );
      expect(installBtn.onPressed, isNull);
    },
  );

  testWidgets(
    'PluginCommentsSection hides Reply when signed out, clears stale comments on issue change, and surfaces refresh error inline',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue1 = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 1,
      );
      final issue2 = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 2,
      );
      final issue1Late = Completer<List<PluginComment>>();
      final issue2Done = Completer<List<PluginComment>>();
      final service = _FakeCommentsService()
        ..onFetch = (ref) =>
            ref.number == 1 ? issue1Late.future : issue2Done.future;

      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue1,
              accounts: _makeAccounts(signedIn: false),
              service: service,
              openUrl: (_) async {},
            ),
          ),
        ),
      );

      // Switch to issue2 before issue1 completes.
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue2,
              accounts: _makeAccounts(signedIn: false),
              service: service,
              openUrl: (_) async {},
            ),
          ),
        ),
      );

      issue2Done.complete([
        PluginComment(
          id: 20,
          author: 'dave',
          body: 'Fresh issue 2 comment',
          createdAt: DateTime.now(),
        ),
      ]);
      await tester.pumpAndSettle();

      // Reply button is hidden when signed out.
      expect(
        find.text('Fresh issue 2 comment', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Reply'), findsNothing);

      // Late issue1 response must not overwrite issue2.
      issue1Late.complete([
        PluginComment(
          id: 10,
          author: 'eve',
          body: 'Stale issue 1 comment',
          createdAt: DateTime.now(),
        ),
      ]);
      await tester.pumpAndSettle();
      expect(
        find.text('Fresh issue 2 comment', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('Stale issue 1 comment', findRichText: true),
        findsNothing,
      );

      // Trigger refresh failure while comments are already shown -> inline warning + retry.
      service.onFetch = null;
      service.fetchError = const PluginCommentsException('Offline');
      await tester.tap(find.byIcon(Codicons.refresh));
      await tester.pumpAndSettle();

      expect(find.textContaining('Offline'), findsOneWidget);
      expect(
        find.text('Fresh issue 2 comment', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Refresh'), findsOneWidget);

      // Switching back clears previous error and stale comments immediately.
      service.fetchError = null;
      final nextFetch = Completer<List<PluginComment>>();
      service.onFetch = (_) => nextFetch.future;
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue1,
              accounts: _makeAccounts(signedIn: false),
              service: service,
              openUrl: (_) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text('Fresh issue 2 comment', findRichText: true),
        findsNothing,
      );
      expect(find.textContaining('Offline'), findsNothing);

      nextFetch.complete(const []);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Installed update banner truncates latestRef without v prefix and card update failure shows toast',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final manager = _FakeCommunityManager(
        installed: [
          _installedRecord(
            id: 'other-fork',
            label: 'Other Fork',
            source: 'github:mallory/other-fork#$_pinnedSha',
          ),
        ],
        communityCatalog: [
          _communityEntry(
            id: 'other-fork',
            label: 'Other Fork',
            feedbackIssue: const PluginFeedbackRef(
              owner: 'baocode-dev',
              repo: 'baocode',
              number: 55,
            ),
          ),
        ],
        updates: {
          'other-fork': const PluginUpdateInfo(
            pluginId: 'other-fork',
            source: 'github:mallory/other-fork#$_newerSha',
            isCommunity: true,
            currentVersion: '1.0.0',
            latestRef: _newerSha,
          ),
        },
        readmeById: {'other-fork': 'Should not attach'},
      );

      await tester.pumpWidget(_app(AgentPluginsPane(manager: manager)));
      await tester.pumpAndSettle();

      // Failing card update shows toast instead of failing silently.
      manager.failNextUpdate = true;
      final card = find.byKey(const ValueKey('installed-row:other-fork'));
      await tester.tap(
        find.descendant(of: card, matching: find.byIcon(Codicons.arrowUp)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Network timeout'), findsOneWidget);

      // Open detail: latestRef is shortened to 7 chars without 'v' prefix,
      // and mismatched repo must NOT attach community feedback or fallback README.
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('v1.0.0 → fedcba9'), findsOneWidget);
      expect(find.text('Comments & Feedback'), findsNothing);
      expect(find.text('Should not attach', findRichText: true), findsNothing);
    },
  );

  testWidgets(
    'PluginCommentsSection keeps submit valid across concurrent refresh, deduplicates by id, and allows posting again',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 77,
      );
      final firstPost = Completer<PluginComment>();
      final postedComment = PluginComment(
        id: 777,
        author: 'bob',
        body: 'First comment',
        createdAt: DateTime.now(),
      );
      var postCount = 0;
      final service = _FakeCommentsService()
        ..onPost = (body) {
          postCount++;
          if (postCount == 1) return firstPost.future;
          return Future.value(
            PluginComment(
              id: 778,
              author: 'bob',
              body: body,
              createdAt: DateTime.now(),
            ),
          );
        };

      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: PluginCommentsSection(
              feedbackIssue: issue,
              accounts: _makeAccounts(signedIn: true),
              service: service,
              openUrl: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Start posting a comment (in flight).
      await tester.enterText(find.byType(EditableText), 'First comment');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Comment'));
      await tester.pump();
      expect(find.text('Posting…'), findsOneWidget);

      // Concurrent refresh runs and returns the exact same comment id 777.
      service.comments.add(postedComment);
      await tester.tap(find.byIcon(Codicons.refresh));
      await tester.pumpAndSettle();
      expect(find.text('Comments & Feedback (1)'), findsOneWidget);

      // Now postComment resolves: _posting resets, composer clears, no duplicate.
      firstPost.complete(postedComment);
      await tester.pumpAndSettle();

      final box = tester.widget<IdeInputBox>(find.byType(IdeInputBox));
      expect(box.controller.text, isEmpty);
      expect(find.text('Posting…'), findsNothing);
      expect(find.text('Comments & Feedback (1)'), findsOneWidget);
      expect(find.text('First comment', findRichText: true), findsOneWidget);

      // User can immediately post a second comment.
      await tester.enterText(find.byType(EditableText), 'Second comment');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Comment'));
      await tester.pumpAndSettle();
      expect(find.text('Comments & Feedback (2)'), findsOneWidget);
      expect(find.text('Second comment', findRichText: true), findsOneWidget);
      expect(service.postedBodies, ['First comment', 'Second comment']);
    },
  );

  testWidgets(
    'Community section stays visible when local file plugin shares the same id, opens catalog detail without getting kicked back, and hides duplicate in Available tab',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 2006,
      );
      final service = _FakeCommentsService(
        initial: [
          PluginComment(
            id: 20061,
            author: 'alice',
            body: 'Community thread reply',
            createdAt: DateTime.now(),
            isPluginAuthor: true,
          ),
        ],
      );
      final manager = _FakeCommunityManager(
        installed: [
          _installedRecord(
            id: 'workbuddy',
            label: 'WorkBuddy Local',
            source: 'file:/Users/leokun/baocode-plugins/workbuddy',
            linkedPath: '/Users/leokun/baocode-plugins/workbuddy',
          ),
        ],
        communityCatalog: [
          _communityEntry(
            id: 'workbuddy',
            label: 'WorkBuddy',
            author: 'alice',
            feedbackIssue: issue,
          ),
        ],
        readmeById: {'workbuddy': '# WorkBuddy Community Guide'},
      );

      await tester.pumpWidget(
        _app(
          AgentPluginsPane(
            manager: manager,
            commentsService: service,
            forgeAccounts: _makeAccounts(signedIn: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Community section & Submit plugin remain visible in All tab.
      expect(find.text('Community'), findsOneWidget);
      expect(find.text('Submit plugin'), findsOneWidget);

      final catalogCard = find.byKey(const ValueKey('catalog-row:workbuddy'));
      expect(catalogCard, findsOneWidget);
      expect(
        find.descendant(
          of: catalogCard,
          matching: find.byIcon(Codicons.chevronRight),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: catalogCard, matching: find.byIcon(Codicons.add)),
        findsNothing,
      );

      // Tapping directly on the chevron icon must open detail (not swallow tap).
      await tester.tap(
        find.descendant(
          of: catalogCard,
          matching: find.byIcon(Codicons.chevronRight),
        ),
      );
      await tester.pumpAndSettle();
      // '@alice' appears in both community metadata row and the author's comment.
      expect(find.text('@alice'), findsNWidgets(2));
      expect(
        find.text('WorkBuddy Community Guide', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Comments & Feedback (1)'), findsOneWidget);

      // Manager refresh notification must NOT kick user back to local detail.
      manager.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('@alice'), findsNWidgets(2));
      expect(find.text('Comments & Feedback (1)'), findsOneWidget);
      expect(find.text('WorkBuddy Local'), findsNothing);

      // Return to browse and verify Available tab does not list it as uninstalled.
      await tester.tap(find.text('Plugins'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        _app(
          AgentPluginsPane(
            manager: manager,
            filter: PluginFilterTab.available,
            commentsService: service,
            forgeAccounts: _makeAccounts(signedIn: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('catalog-row:workbuddy')), findsNothing);
    },
  );

  testWidgets(
    'Community card for matching installed community plugin opens installed detail with README and comments and hides duplicate in Available tab',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final issue = const PluginFeedbackRef(
        owner: 'baocode-dev',
        repo: 'baocode',
        number: 2006,
      );
      final service = _FakeCommentsService(
        initial: [
          PluginComment(
            id: 20062,
            author: 'alice',
            body: 'Hello from issue',
            createdAt: DateTime.now(),
            isPluginAuthor: true,
          ),
        ],
      );
      final manager = _FakeCommunityManager(
        installed: [
          _installedRecord(
            id: 'workbuddy',
            label: 'WorkBuddy Installed',
            source: 'github:alice/workbuddy#$_pinnedSha',
          ),
        ],
        communityCatalog: [
          _communityEntry(
            id: 'workbuddy',
            label: 'WorkBuddy',
            author: 'alice',
            feedbackIssue: issue,
          ),
        ],
        readmeById: {'workbuddy': '# WorkBuddy Installed Fallback Guide'},
      );

      await tester.pumpWidget(
        _app(
          AgentPluginsPane(
            manager: manager,
            commentsService: service,
            forgeAccounts: _makeAccounts(signedIn: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Community section still shows the entry with chevron and no add button.
      final catalogCard = find.byKey(const ValueKey('catalog-row:workbuddy'));
      expect(find.text('Community'), findsOneWidget);
      expect(catalogCard, findsOneWidget);
      expect(
        find.descendant(
          of: catalogCard,
          matching: find.byIcon(Codicons.chevronRight),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: catalogCard, matching: find.byIcon(Codicons.add)),
        findsNothing,
      );

      // Tapping community card navigates directly to installed detail
      // (which includes the installed label, fallback README, and comments).
      await tester.tap(catalogCard);
      await tester.pumpAndSettle();
      expect(find.text('WorkBuddy Installed'), findsWidgets);
      expect(
        find.text('WorkBuddy Installed Fallback Guide', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Comments & Feedback (1)'), findsOneWidget);

      // Available tab does not list already-installed community plugin.
      await tester.pumpWidget(
        _app(
          AgentPluginsPane(
            manager: manager,
            filter: PluginFilterTab.available,
            commentsService: service,
            forgeAccounts: _makeAccounts(signedIn: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('catalog-row:workbuddy')), findsNothing);
    },
  );
}
