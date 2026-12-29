import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_modal.dart';
import 'package:baocode/ide/ide_spinning.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/remote/remote_files.dart';
import 'package:baocode/remote/remote_host_dialog.dart';
import 'package:baocode/remote/remote_host_settings.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/remote/ssh_server_form.dart';
import 'package:baocode/settings/pages/settings_widgets.dart'
    show SettingsSwitch;
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'remote_harness.dart';

void main() {
  late RemoteHostSettings previousHostSettings;
  late Directory hostSettingsDir;
  late RemoteHostSettings hostSettings;

  setUp(() {
    previousHostSettings = RemoteHostSettings.instance;
    hostSettingsDir = Directory.systemTemp.createTempSync(
      'baocode-remote-dialog-settings-',
    );
    hostSettings = RemoteHostSettings.instance = RemoteHostSettings(
      file: p.join(hostSettingsDir.path, 'remote-hosts.json'),
    );
  });

  tearDown(() {
    RemoteHostSettings.instance = previousHostSettings;
    if (hostSettingsDir.existsSync()) {
      hostSettingsDir.deleteSync(recursive: true);
    }
  });

  Future<void> openDialog(
    WidgetTester tester,
    RemoteHostPickRequest request, {
    Size size = const Size(1200, 900),
    bool channelBuild = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    unawaited(
      showRemoteHostDialog(context, request, channelBuild: channelBuild),
    );
    await tester.pumpAndSettle();
  }

  RemoteHostPickRequest makeRequest({
    List<RemoteHostEntry> added = const [],
    List<RemoteHostEntry> config = const [],
    List<RemoteHostEntry> wsl = const [],
    SshHosts? hosts,
    required ValueChanged<String> onPick,
    ValueChanged<String?>? onAdd,
    ValueChanged<String>? onEdit,
    Listenable? refreshListenable,
    List<RemoteHostEntry> Function()? loadAdded,
    Future<String?> Function(SshServerFormResult result)? onSaveServer,
    Future<bool> Function(String host)? onRemove,
    Future<void> Function(String host)? onDisconnect,
    VoidCallback? onOpenConfig,
    SshCore Function(String host)? coreOf,
    void Function(String host, SshCore core)? onCoreChanged,
  }) => RemoteHostPickRequest(
    title: englishLocalizations.remoteHostDialogTitle,
    subtitle: englishLocalizations.remoteHostDialogSubtitle,
    placeholder: englishLocalizations.remoteHostSearchPlaceholder,
    added: added,
    config: config,
    wsl: wsl,
    knownHosts: {
      for (final e in [...added, ...config, ...wsl]) e.host,
    },
    hosts: hosts ?? SshHosts(),
    onPick: onPick,
    onAdd: onAdd,
    onEdit: onEdit,
    refreshListenable: refreshListenable,
    loadAdded: loadAdded,
    onSaveServer: onSaveServer,
    onRemove: onRemove,
    onDisconnect: onDisconnect,
    onOpenConfig: onOpenConfig,
    coreOf: coreOf,
    onCoreChanged: onCoreChanged,
  );

  Finder searchInput() => find.byWidgetPredicate(
    (w) =>
        w is IdeInputBox &&
        w.placeholder == englishLocalizations.remoteHostSearchPlaceholder,
  );

  Finder topAddButton() => find.byWidgetPredicate(
    (w) =>
        w is IdeActionButton &&
        w.icon == Codicons.add &&
        w.tooltip == englishLocalizations.sshServerAddTitle,
  );

  Finder connectButton() => find.byWidgetPredicate(
    (w) => w is IdeButton && w.label == englishLocalizations.sshSettingsConnect,
  );

  testWidgets('renders island master-detail with added, ~/.ssh/config, and '
      'WSL sections, deduplicates, selects on tap, and connects on Connect', (
    tester,
  ) async {
    final picked = <String>[];
    final requests = <RemoteHostPickRequest>[];
    final hosts = SshHosts();
    addTearDown(hosts.closeAll);

    final picker = RemoteHostPicker(
      show: requests.add,
      l10n: englishLocalizations,
      title: englishLocalizations.remoteHostDialogTitle,
      subtitle: englishLocalizations.remoteHostDialogSubtitle,
      placeholder: englishLocalizations.remoteHostSearchPlaceholder,
      added: const ['me@box:2222', 'dev', 'wsl+Debian'],
      labelOf: (h) => switch (h) {
        'me@box:2222' => 'Ubuntu Prod',
        _ => RemoteLocation.hostName(h),
      },
      addressOf: (h) =>
          h == 'me@box:2222' ? 'me@10.0.0.9:2222' : RemoteLocation.hostName(h),
      iconOf: (h) => h == 'me@box:2222' ? const Text('🐧') : null,
      onPick: picked.add,
      onAdd: (_) {},
      onEdit: (_) {},
      hosts: hosts,
      configHosts: () async => const ['dev', 'staging'],
      wslHosts: () async => const ['wsl+Debian', 'wsl+Ubuntu-24.04'],
    );
    await picker.start();

    await openDialog(tester, requests.single);

    expect(find.byType(IdeModalIslandCard), findsOneWidget);
    expect(find.text('Open Remote Project'), findsOneWidget);
    expect(find.text('~/.ssh/config'), findsOneWidget);
    expect(find.text('WSL'), findsWidgets);

    expect(find.text('Ubuntu Prod'), findsWidgets);
    expect(find.text('me@10.0.0.9:2222'), findsWidgets);
    expect(find.text('🐧'), findsOneWidget);
    // Deduplicated: dev is only in Added, Debian is only in Added.
    expect(find.text('dev'), findsOneWidget);
    expect(find.text('staging'), findsOneWidget);
    expect(find.text('Debian'), findsOneWidget);
    expect(find.text('Ubuntu-24.04'), findsOneWidget);

    // Single tap selects staging into the right island card.
    await tester.tap(find.text('staging'));
    await tester.pump();
    expect(picked, isEmpty);
    expect(
      find.descendant(
        of: find.byType(IdeModalIslandCard),
        matching: find.text('staging'),
      ),
      findsWidgets,
    );

    // Connect button connects to selected host.
    await tester.tap(connectButton());
    await tester.pumpAndSettle();

    expect(picked, ['staging']);
    expect(find.byType(RemoteHostDialog), findsNothing);
  });

  testWidgets('displays live connection status for connected and connecting '
      'hosts', (tester) async {
    final dataDir = Directory.systemTemp.createTempSync(
      'baocode-remote-dialog-',
    );
    addTearDown(() {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
    final connectingGate = Completer<SshConnection>();
    final connector = MemoryConnector(dataDir.path);
    final hosts = SshHosts(
      connect: (target, {onProgress}) {
        if (target.text == 'slow') return connectingGate.future;
        return connector(target, onProgress: onProgress);
      },
    );
    addTearDown(() async {
      if (!connectingGate.isCompleted) {
        connectingGate.completeError(
          const SshConnectException(SshFailure.unreachable, 'cancelled'),
        );
      }
      await hosts.closeAll();
    });

    await tester.runAsync(() => hosts['dev'].ready);
    final slowFuture = hosts['slow'].ready.catchError((Object _) {
      throw StateError('ignored');
    });
    unawaited(slowFuture.catchError((Object _) => throw StateError('ignored')));

    await openDialog(
      tester,
      makeRequest(
        added: const [
          RemoteHostEntry(host: 'dev', label: 'dev', address: 'dev'),
          RemoteHostEntry(host: 'slow', label: 'slow', address: 'slow'),
        ],
        hosts: hosts,
        onPick: (_) {},
      ),
    );
    await tester.pump();

    // First host ('dev') is selected and shows Connected in the detail header,
    // while 'slow' shows its live spinner in the sidebar.
    expect(
      find.text(englishLocalizations.sidebarHostConnected),
      findsOneWidget,
    );
    expect(find.byType(IdeSpinning), findsOneWidget);

    // Selecting 'slow' shows Connecting... in the detail header.
    await tester.tap(find.text('slow'));
    await tester.pump();
    expect(
      find.text(englishLocalizations.sidebarHostConnecting),
      findsOneWidget,
    );
  });

  testWidgets('filters hosts by label, address, and source tabs, and folds '
      'Git hosts by default', (tester) async {
    await openDialog(
      tester,
      makeRequest(
        added: const [
          RemoteHostEntry(
            host: 'box1',
            label: 'Alpha Server',
            address: 'root@10.0.1.5',
            editable: true,
          ),
          RemoteHostEntry(
            host: 'box2',
            label: 'Beta Worker',
            address: 'deploy@192.168.1.9',
            editable: true,
          ),
        ],
        config: const [
          RemoteHostEntry(
            host: 'prod-eu',
            label: 'prod-eu',
            address: 'prod-eu',
            isConfig: true,
          ),
          RemoteHostEntry(
            host: 'github.com',
            label: 'github.com',
            address: 'github.com',
            isConfig: true,
          ),
          RemoteHostEntry(
            host: 'gitlab.com',
            label: 'gitlab.com',
            address: 'gitlab.com',
            isConfig: true,
          ),
          RemoteHostEntry(
            host: 'yukework.com',
            label: 'yukework.com',
            address: 'git@git.yukework.com',
            isConfig: true,
            configInfo: SshConfigHostInfo(
              hostName: 'git.yukework.com',
              user: 'git',
            ),
          ),
        ],
        onPick: (_) {},
        onAdd: (_) {},
      ),
    );

    // Filter tabs stay on a single horizontal row (never stacked vertically).
    final allY = tester
        .getTopLeft(find.text(englishLocalizations.paletteFilterAll))
        .dy;
    final configY = tester
        .getTopLeft(find.text(englishLocalizations.remoteFilterConfig))
        .dy;
    expect(configY, allY);

    // Git hosts (including git@git.* corporate servers) are hidden by default
    // with no clutter row.
    expect(find.text('github.com'), findsNothing);
    expect(find.text('gitlab.com'), findsNothing);
    expect(find.text('yukework.com'), findsNothing);
    expect(
      find.text(englishLocalizations.remoteGitHostsCollapsed(3)),
      findsNothing,
    );

    // Source filter tab switches to Config only.
    await tester.tap(find.text(englishLocalizations.remoteFilterConfig));
    await tester.pump();
    expect(find.text('Alpha Server'), findsNothing);
    expect(find.text('prod-eu'), findsWidgets);

    // Back to All.
    await tester.tap(find.text(englishLocalizations.paletteFilterAll));
    await tester.pump();

    // Filter by label.
    await tester.enterText(searchInput(), 'alpha');
    await tester.pump();
    expect(find.text('Alpha Server'), findsWidgets);
    expect(find.text('Beta Worker'), findsNothing);
    expect(find.text('prod-eu'), findsNothing);

    // Filter by address.
    await tester.enterText(searchInput(), '192.168.1.9');
    await tester.pump();
    expect(find.text('Alpha Server'), findsNothing);
    expect(find.text('Beta Worker'), findsWidgets);

    // Clear search button restores all rows.
    final clearBtn = find.byWidgetPredicate(
      (w) =>
          w is IdeActionButton &&
          w.tooltip == englishLocalizations.remoteClearSearch,
    );
    expect(clearBtn, findsOneWidget);
    await tester.tap(clearBtn);
    await tester.pump();
    expect(find.text('Alpha Server'), findsWidgets);
    expect(find.text('Beta Worker'), findsWidgets);
    expect(find.text('prod-eu'), findsWidgets);
  });

  testWidgets('supports direct user@host[:port] quick connect and shows '
      'validation for invalid host', (tester) async {
    final picked = <String>[];
    await openDialog(
      tester,
      makeRequest(
        added: const [
          RemoteHostEntry(
            host: 'me@existing:2222',
            label: 'Existing',
            address: 'me@existing:2222',
          ),
        ],
        onPick: picked.add,
        onAdd: (_) {},
      ),
    );

    // Typing an already known host id does not duplicate a direct-connect row.
    await tester.enterText(searchInput(), 'me@existing:2222');
    await tester.pump();
    expect(
      find.text(englishLocalizations.remoteConnectTo('me@existing:2222')),
      findsNothing,
    );
    expect(find.text('Existing'), findsWidgets);

    // Typing an invalid host with no matching entries shows validation feedback
    // and disables Connect.
    await tester.enterText(searchInput(), '-oProxyCommand=bad');
    await tester.pump();
    expect(find.text(englishLocalizations.remoteNoMatchingHosts), findsWidgets);
    expect(find.text(englishLocalizations.remoteInvalidHost), findsOneWidget);
    final btn = tester.widget<IdeButton>(connectButton());
    expect(btn.onPressed, isNull);

    // Typing a valid unknown target shows direct connect row and connects on tap.
    await tester.enterText(searchInput(), 'admin@10.2.3.4:2200');
    await tester.pump();
    final directText = englishLocalizations.remoteConnectTo(
      'admin@10.2.3.4:2200',
    );
    expect(find.text(directText), findsWidgets);
    await tester.tap(find.text(directText).first);
    await tester.pumpAndSettle();

    expect(picked, ['admin@10.2.3.4:2200']);
    expect(find.byType(RemoteHostDialog), findsNothing);
  });

  testWidgets('legacy Add and Edit callbacks work when inline save is not '
      'wired', (tester) async {
    final addedArgs = <String?>[];
    final edited = <String>[];
    final req = makeRequest(
      added: const [
        RemoteHostEntry(
          host: 'me@box:2222',
          label: 'My Server',
          address: 'me@box:2222',
          editable: true,
        ),
        RemoteHostEntry(
          host: 'config-in-added',
          label: 'config-in-added',
          address: 'config-in-added',
          editable: false,
          isConfig: true,
        ),
      ],
      onPick: (_) {},
      onAdd: addedArgs.add,
      onEdit: edited.add,
    );

    // Without typed text -> null.
    await openDialog(tester, req);
    await tester.tap(topAddButton());
    await tester.pumpAndSettle();
    expect(addedArgs, [null]);
    expect(find.byType(RemoteHostDialog), findsNothing);

    // With typed text -> prefilled address.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'me@new:2222');
    await tester.pump();
    await tester.tap(topAddButton());
    await tester.pumpAndSettle();
    expect(addedArgs, [null, 'me@new:2222']);

    // Edit button appears for editable host in detail header, not for config host.
    await openDialog(tester, req);
    final editBtn = find.byWidgetPredicate(
      (w) =>
          w is IdeActionButton &&
          w.icon == Codicons.edit &&
          w.tooltip == englishLocalizations.remoteEditServer,
    );
    expect(editBtn, findsOneWidget);
    await tester.tap(find.text('config-in-added'));
    await tester.pump();
    expect(editBtn, findsNothing);

    await tester.tap(find.text('My Server'));
    await tester.pump();
    await tester.tap(editBtn);
    await tester.pumpAndSettle();
    expect(edited, ['me@box:2222']);
  });

  testWidgets('inline management supports adding, editing, saving, removing '
      'saved servers, and changing ~/.ssh/config core in place', (
    tester,
  ) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    final saved = <String, SshServer>{
      'root@10.0.0.1': const SshServer(
        hostName: '10.0.0.1',
        user: 'root',
        auth: SshAuth.password,
      ),
    };
    final names = <String, String>{'root@10.0.0.1': 'Prod Box'};
    final cores = <String, SshCore>{'dev': SshCore.auto};
    final picked = <String>[];
    var openedConfig = false;

    List<RemoteHostEntry> loadAdded() => [
      for (final entry in saved.entries)
        RemoteHostEntry(
          host: entry.key,
          label: names[entry.key] ?? entry.value.address,
          address: entry.value.address,
          editable: true,
          server: entry.value,
        ),
    ];

    await openDialog(
      tester,
      makeRequest(
        added: loadAdded(),
        config: const [
          RemoteHostEntry(
            host: 'dev',
            label: 'dev',
            address: 'ubuntu@10.0.0.8',
            isConfig: true,
            configInfo: SshConfigHostInfo(
              hostName: '10.0.0.8',
              user: 'ubuntu',
              port: '2222',
            ),
          ),
        ],
        refreshListenable: notifier,
        loadAdded: loadAdded,
        onPick: picked.add,
        onSaveServer: (result) async {
          saved[result.host] = result.server;
          if (result.name != null) names[result.host] = result.name!;
          notifier.notifyListeners();
          return result.host;
        },
        onRemove: (host) async {
          saved.remove(host);
          names.remove(host);
          notifier.notifyListeners();
          return true;
        },
        onOpenConfig: () => openedConfig = true,
        coreOf: (host) => cores[host] ?? SshCore.auto,
        onCoreChanged: (host, core) {
          cores[host] = core;
          notifier.notifyListeners();
        },
      ),
    );

    // Editable saved server renders embedded SshServerFormFields inline.
    expect(find.byType(SshServerFormFields), findsOneWidget);

    // Click '+' switches right island card to Add SSH Server inline without closing.
    await tester.tap(topAddButton());
    await tester.pump();
    expect(find.byType(RemoteHostDialog), findsOneWidget);
    expect(find.text(englishLocalizations.sshServerAddTitle), findsOneWidget);

    // Enter new server host & name, click Save (stays in dialog & lists new host).
    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is IdeInputBox &&
            w.semanticsLabel == englishLocalizations.sshServerHost,
      ),
      'ops@10.0.0.2:2200',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is IdeInputBox &&
            w.semanticsLabel == englishLocalizations.sshServerName,
      ),
      'Staging Box',
    );
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is IdeButton && w.label == englishLocalizations.sshServerSave,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(RemoteHostDialog), findsOneWidget);
    expect(saved.containsKey('ops@10.0.0.2:2200'), isTrue);
    expect(find.text('Staging Box'), findsWidgets);

    // Remove the newly added server inline, and verify the header trailing
    // button sits flush right (aligned with the footer Connect button).
    final removeButton = find.byWidgetPredicate(
      (w) =>
          w is IdeActionButton &&
          w.icon == Codicons.trash &&
          w.tooltip == englishLocalizations.sidebarRemove,
    );
    expect(
      tester.getTopRight(removeButton).dx,
      moreOrLessEquals(tester.getTopRight(connectButton()).dx, epsilon: 1),
    );
    await tester.tap(removeButton);
    await tester.pumpAndSettle();
    expect(saved.containsKey('ops@10.0.0.2:2200'), isFalse);

    // Select ~/.ssh/config host -> displays parsed details, inline core switch, and Open config.
    await tester.tap(find.text('dev'));
    await tester.pump();
    expect(find.text('10.0.0.8'), findsOneWidget);
    expect(find.text('2222'), findsOneWidget);
    await tester.tap(
      find.text(englishLocalizations.generalSettingsClaudeCoreCli),
    );
    await tester.pump();
    expect(cores['dev'], SshCore.cli);

    await tester.tap(find.text(englishLocalizations.remoteOpenSshConfig).first);
    await tester.pump();
    expect(openedConfig, isTrue);
    expect(picked, isEmpty);
  });

  testWidgets('renders empty state with Add SSH Server button when no hosts '
      'exist', (tester) async {
    final addedArgs = <String?>[];
    await openDialog(tester, makeRequest(onPick: (_) {}, onAdd: addedArgs.add));

    expect(find.text(englishLocalizations.remoteNoHosts), findsOneWidget);
    expect(find.text(englishLocalizations.sshServerAddTitle), findsOneWidget);
    final btn = tester.widget<IdeButton>(connectButton());
    expect(btn.onPressed, isNull);

    await tester.tap(find.text(englishLocalizations.sshServerAddTitle));
    await tester.pumpAndSettle();
    expect(addedArgs, [null]);
  });

  testWidgets('keyboard navigation moves selection with arrows, connects on '
      'Enter, and closes on Escape', (tester) async {
    final picked = <String>[];
    final req = makeRequest(
      added: const [
        RemoteHostEntry(host: 'first', label: 'First', address: 'first'),
        RemoteHostEntry(host: 'second', label: 'Second', address: 'second'),
      ],
      config: const [
        RemoteHostEntry(host: 'third', label: 'Third', address: 'third'),
      ],
      onPick: picked.add,
    );

    // ArrowDown twice -> selects 'third', ArrowUp once -> selects 'second', Enter connects.
    await openDialog(tester, req);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(picked, ['second']);
    expect(find.byType(RemoteHostDialog), findsNothing);

    // Escape closes without picking.
    await openDialog(tester, req);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(picked, ['second']);
    expect(find.byType(RemoteHostDialog), findsNothing);
  });

  testWidgets('Enter picks matching host before direct connect, avoids '
      'duplicate direct connect for edited address, and direct-connects on '
      'unknown target', (tester) async {
    final picked = <String>[];
    final req = makeRequest(
      added: const [
        RemoteHostEntry(
          host: 'me@box:2222',
          label: 'Alpha Server',
          address: 'me@10.0.0.9:2222',
          editable: true,
        ),
      ],
      wsl: const [
        RemoteHostEntry(
          host: 'wsl+Ubuntu-24.04',
          label: 'Ubuntu-24.04',
          address: 'Ubuntu-24.04',
        ),
      ],
      onPick: picked.add,
      onAdd: (_) {},
    );

    // (a1) Filtering by label ('alpha') + Enter connects to matching host, not raw 'alpha'.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'alpha');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['me@box:2222']);

    // (a2) Filtering by WSL distro name ('Ubuntu-24.04') + Enter connects to WSL host.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'Ubuntu-24.04');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['me@box:2222', 'wsl+Ubuntu-24.04']);

    // (a3) ArrowDown past matching host reaches direct-connect row below.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'alpha');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['me@box:2222', 'wsl+Ubuntu-24.04', 'alpha']);

    // (b) Typing an edited host's address does not duplicate a direct-connect row.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'me@10.0.0.9:2222');
    await tester.pump();
    expect(
      find.text(englishLocalizations.remoteConnectTo('me@10.0.0.9:2222')),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['me@box:2222', 'wsl+Ubuntu-24.04', 'alpha', 'me@box:2222']);

    // (c) Typing an unknown valid user@host:port + Enter connects directly.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'admin@10.2.3.4:2200');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, [
      'me@box:2222',
      'wsl+Ubuntu-24.04',
      'alpha',
      'me@box:2222',
      'admin@10.2.3.4:2200',
    ]);
  });

  testWidgets('renders cleanly in light and dark themes with long names and '
      'narrow viewport without overflow', (tester) async {
    final themes = WorkbenchThemeService.instance;
    await tester.runAsync(themes.initialize);
    final originalTheme = themes.colorThemeSetting;
    addTearDown(
      () => tester.runAsync(() => themes.setColorTheme(originalTheme)),
    );

    final req = makeRequest(
      added: const [
        RemoteHostEntry(
          host: 'verylonguser@super-long-production-cluster-hostname.internal.example.com:22222',
          label:
              'Super Long Production Kubernetes Control Plane Cluster Node 01',
          address: 'verylonguser@super-long-production-cluster-hostname.internal.example.com:22222',
          editable: true,
        ),
      ],
      config: const [
        RemoteHostEntry(
          host: 'bastion-very-long-config-alias-name-for-overflow-check',
          label: 'bastion-very-long-config-alias-name-for-overflow-check',
          address: 'bastion-very-long-config-alias-name-for-overflow-check',
        ),
      ],
      onPick: (_) {},
      onAdd: (_) {},
      onEdit: (_) {},
    );

    for (final themeName in ['Bao Dark', 'Bao Light']) {
      await tester.runAsync(() => themes.setColorTheme(themeName));
      await openDialog(tester, req, size: const Size(420, 560));
      expect(tester.takeException(), isNull);
      expect(find.byType(RemoteHostDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('per-host showClaudeModels toggle works for saved servers, '
      '~/.ssh/config hosts, and WSL, hides for built-in core and channel '
      'builds', (tester) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    final saved = <String, SshServer>{
      'root@10.0.0.1': const SshServer(
        hostName: '10.0.0.1',
        user: 'root',
        auth: SshAuth.password,
        core: SshCore.auto,
      ),
    };
    final cores = <String, SshCore>{'dev': SshCore.auto};
    final savedShowClaude = <String, bool>{};

    List<RemoteHostEntry> loadAdded() => [
      for (final entry in saved.entries)
        RemoteHostEntry(
          host: entry.key,
          label: 'Prod Box',
          address: entry.value.address,
          editable: true,
          server: entry.value,
        ),
    ];

    final request = makeRequest(
      added: loadAdded(),
      config: const [
        RemoteHostEntry(
          host: 'dev',
          label: 'dev',
          address: 'ubuntu@10.0.0.8',
          isConfig: true,
          configInfo: SshConfigHostInfo(hostName: '10.0.0.8', user: 'ubuntu'),
        ),
      ],
      wsl: const [
        RemoteHostEntry(
          host: 'wsl+Ubuntu-24.04',
          label: 'Ubuntu-24.04',
          address: 'Ubuntu-24.04',
        ),
      ],
      refreshListenable: notifier,
      loadAdded: loadAdded,
      onPick: (_) {},
      onSaveServer: (result) async {
        saved[result.host] = result.server;
        savedShowClaude[result.host] = result.showClaudeModels;
        hostSettings.setShowClaudeModels(result.host, result.showClaudeModels);
        notifier.notifyListeners();
        return result.host;
      },
      coreOf: (host) => cores[host] ?? SshCore.auto,
      onCoreChanged: (host, core) {
        cores[host] = core;
        notifier.notifyListeners();
      },
    );

    await openDialog(tester, request);

    final modelToggle = find.byType(SettingsSwitch);

    // 1. Saved server (inline SshServerFormFields): defaults on, hides on
    // Built-in core, marks dirty and saves false on toggle.
    expect(modelToggle, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isTrue);

    final builtinSegment = find.text(
      englishLocalizations.generalSettingsClaudeCoreBuiltin,
    );
    final cliSegment = find.text(
      englishLocalizations.generalSettingsClaudeCoreCli,
    );
    await tester.ensureVisible(builtinSegment);
    await tester.pump();
    await tester.tap(builtinSegment);
    await tester.pump();
    expect(modelToggle, findsNothing);

    await tester.ensureVisible(cliSegment);
    await tester.pump();
    await tester.tap(cliSegment);
    await tester.pump();
    expect(modelToggle, findsOneWidget);

    await tester.ensureVisible(modelToggle);
    await tester.pump();
    await tester.tap(modelToggle);
    await tester.pump();
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isFalse);

    final saveBtn = find.byWidgetPredicate(
      (w) => w is IdeButton && w.label == englishLocalizations.sshServerSave,
    );
    expect(tester.widget<IdeButton>(saveBtn).onPressed, isNotNull);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(savedShowClaude['root@10.0.0.1'], isFalse);
    expect(hostSettings.showClaudeModels('root@10.0.0.1'), isFalse);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isFalse);

    // 2. ~/.ssh/config host: toggles RemoteHostSettings immediately and hides
    // when switching core to Built-in.
    await tester.tap(find.text('dev'));
    await tester.pump();
    expect(modelToggle, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isTrue);

    await tester.ensureVisible(modelToggle);
    await tester.pump();
    await tester.tap(modelToggle);
    await tester.pump();
    expect(hostSettings.showClaudeModels('dev'), isFalse);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isFalse);

    await tester.ensureVisible(builtinSegment);
    await tester.pump();
    await tester.tap(builtinSegment);
    await tester.pump();
    expect(modelToggle, findsNothing);

    await tester.ensureVisible(cliSegment);
    await tester.pump();
    await tester.tap(cliSegment);
    await tester.pump();
    expect(modelToggle, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isFalse);

    // 3. WSL host: shows toggle and writes directly to RemoteHostSettings.
    await tester.tap(find.text('Ubuntu-24.04'));
    await tester.pump();
    expect(modelToggle, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isTrue);

    await tester.ensureVisible(modelToggle);
    await tester.pump();
    await tester.tap(modelToggle);
    await tester.pump();
    expect(hostSettings.showClaudeModels('wsl+Ubuntu-24.04'), isFalse);
    expect(tester.widget<SettingsSwitch>(modelToggle).value, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // 4. Channel builds hide the toggle across all host panes.
    await openDialog(tester, request, channelBuild: true);
    expect(modelToggle, findsNothing);
    await tester.tap(find.text('dev'));
    await tester.pump();
    expect(modelToggle, findsNothing);
    await tester.tap(find.text('Ubuntu-24.04'));
    await tester.pump();
    expect(modelToggle, findsNothing);
  });
}
