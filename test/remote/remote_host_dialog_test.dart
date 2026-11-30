import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_spinning.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/remote/remote_files.dart';
import 'package:baocode/remote/remote_host_dialog.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_harness.dart';

void main() {
  Future<void> openDialog(
    WidgetTester tester,
    RemoteHostPickRequest request, {
    Size size = const Size(1200, 900),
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
    unawaited(showRemoteHostDialog(context, request));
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
  );

  Finder searchInput() => find.byType(IdeInputBox);

  testWidgets('renders added, ~/.ssh/config, and WSL sections with '
      'deduplication and connects on click', (tester) async {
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

    expect(find.text('Open Remote Project'), findsOneWidget);
    expect(find.text('Added'), findsOneWidget);
    expect(find.text('~/.ssh/config'), findsOneWidget);
    expect(find.text('WSL'), findsOneWidget);

    expect(find.text('Ubuntu Prod'), findsOneWidget);
    expect(find.text('me@10.0.0.9:2222'), findsOneWidget);
    expect(find.text('🐧'), findsOneWidget);
    // Deduplicated: dev is only in Added, Debian is only in Added.
    expect(find.text('dev'), findsOneWidget);
    expect(find.text('staging'), findsOneWidget);
    expect(find.text('Debian'), findsOneWidget);
    expect(find.text('Ubuntu-24.04'), findsOneWidget);

    await tester.tap(find.text('staging'));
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

    expect(
      find.text(englishLocalizations.sidebarHostConnected),
      findsOneWidget,
    );
    expect(
      find.text(englishLocalizations.sidebarHostConnecting),
      findsOneWidget,
    );
    expect(find.byType(IdeSpinning), findsOneWidget);
  });

  testWidgets('filters hosts by label and address and clears search', (
    tester,
  ) async {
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
          ),
        ],
        onPick: (_) {},
        onAdd: (_) {},
      ),
    );

    // Filter by label.
    await tester.enterText(searchInput(), 'alpha');
    await tester.pump();
    expect(find.text('Alpha Server'), findsOneWidget);
    expect(find.text('Beta Worker'), findsNothing);
    expect(find.text('prod-eu'), findsNothing);

    // Filter by address.
    await tester.enterText(searchInput(), '192.168.1.9');
    await tester.pump();
    expect(find.text('Alpha Server'), findsNothing);
    expect(find.text('Beta Worker'), findsOneWidget);

    // Clear search button restores all rows.
    final clearBtn = find.byWidgetPredicate(
      (w) =>
          w is IdeActionButton &&
          w.tooltip == englishLocalizations.remoteClearSearch,
    );
    expect(clearBtn, findsOneWidget);
    await tester.tap(clearBtn);
    await tester.pump();
    expect(find.text('Alpha Server'), findsOneWidget);
    expect(find.text('Beta Worker'), findsOneWidget);
    expect(find.text('prod-eu'), findsOneWidget);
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
    expect(find.text('Existing'), findsOneWidget);

    // Typing an invalid host with no matching entries shows validation feedback
    // and disables Connect.
    await tester.enterText(searchInput(), '-oProxyCommand=bad');
    await tester.pump();
    expect(
      find.text(englishLocalizations.remoteNoMatchingHosts),
      findsOneWidget,
    );
    expect(find.text(englishLocalizations.remoteInvalidHost), findsOneWidget);
    final connectButton = tester.widget<IdeButton>(
      find.byWidgetPredicate(
        (w) =>
            w is IdeButton &&
            w.label == englishLocalizations.sshSettingsConnect,
      ),
    );
    expect(connectButton.onPressed, isNull);

    // Typing a valid unknown target shows direct connect card and connects on tap.
    await tester.enterText(searchInput(), 'admin@10.2.3.4:2200');
    await tester.pump();
    final directText = englishLocalizations.remoteConnectTo(
      'admin@10.2.3.4:2200',
    );
    expect(find.text(directText), findsOneWidget);
    await tester.tap(find.text(directText));
    await tester.pumpAndSettle();

    expect(picked, ['admin@10.2.3.4:2200']);
    expect(find.byType(RemoteHostDialog), findsNothing);
  });

  testWidgets('Add SSH Server button passes null or typed search text', (
    tester,
  ) async {
    final addedArgs = <String?>[];
    final req = makeRequest(
      added: const [RemoteHostEntry(host: 'dev', label: 'dev', address: 'dev')],
      onPick: (_) {},
      onAdd: addedArgs.add,
    );

    // Without typed text -> null.
    await openDialog(tester, req);
    await tester.tap(find.text(englishLocalizations.sshServerAddTitle));
    await tester.pumpAndSettle();
    expect(addedArgs, [null]);
    expect(find.byType(RemoteHostDialog), findsNothing);

    // With typed text -> prefilled address.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'me@new:2222');
    await tester.pump();
    await tester.tap(find.text(englishLocalizations.sshServerAddTitle));
    await tester.pumpAndSettle();
    expect(addedArgs, [null, 'me@new:2222']);
  });

  testWidgets('Edit button appears only for editable hosts and invokes onEdit '
      'without connecting', (tester) async {
    final picked = <String>[];
    final edited = <String>[];
    await openDialog(
      tester,
      makeRequest(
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
          ),
        ],
        config: const [
          RemoteHostEntry(
            host: 'ssh-cfg',
            label: 'ssh-cfg',
            address: 'ssh-cfg',
            editable: false,
          ),
        ],
        wsl: const [
          RemoteHostEntry(
            host: 'wsl+Ubuntu',
            label: 'Ubuntu',
            address: 'Ubuntu',
            editable: false,
          ),
        ],
        onPick: picked.add,
        onEdit: edited.add,
      ),
    );

    final editButtons = find.byWidgetPredicate(
      (w) =>
          w is IdeActionButton &&
          w.icon == Codicons.edit &&
          w.tooltip == englishLocalizations.remoteEditServer,
    );
    expect(editButtons, findsOneWidget);

    await tester.tap(editButtons);
    await tester.pumpAndSettle();

    expect(edited, ['me@box:2222']);
    expect(picked, isEmpty);
    expect(find.byType(RemoteHostDialog), findsNothing);
  });

  testWidgets('renders empty state with Add SSH Server button when no hosts '
      'exist', (tester) async {
    final addedArgs = <String?>[];
    await openDialog(tester, makeRequest(onPick: (_) {}, onAdd: addedArgs.add));

    expect(find.text(englishLocalizations.remoteNoHosts), findsOneWidget);
    // Exactly one Add SSH Server button (no duplicate in top bar).
    expect(find.text(englishLocalizations.sshServerAddTitle), findsOneWidget);
    final connectButton = tester.widget<IdeButton>(
      find.byWidgetPredicate(
        (w) =>
            w is IdeButton &&
            w.label == englishLocalizations.sshSettingsConnect,
      ),
    );
    expect(connectButton.onPressed, isNull);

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

    // (a3) ArrowDown past matching host reaches direct-connect card below.
    await openDialog(tester, req);
    await tester.enterText(searchInput(), 'alpha');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['me@box:2222', 'wsl+Ubuntu-24.04', 'alpha']);

    // (b) Typing an edited host's address does not duplicate a direct-connect card.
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
}
