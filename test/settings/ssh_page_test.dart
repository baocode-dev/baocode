import 'dart:async';
import 'dart:io';

import 'package:bao_remote/claude.dart' show ClaudeUnavailable;
import 'package:bao_remote/client.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/remote/remote_host_settings.dart';
import 'package:baocode/remote/remote_skills.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/remote/ssh_passwords.dart';
import 'package:baocode/remote/ssh_server_form.dart';
import 'package:baocode/settings/pages/settings_widgets.dart';
import 'package:baocode/settings/pages/ssh_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../remote/remote_harness.dart';

/// Settings → SSH Servers: the servers the app's form edits, added,
/// edited and removed there; ~/.ssh/config's listed as they are; and
/// whether each one's agents may act on this machine.
void main() {
  final previous = (SshHosts.instance, RemoteHostSettings.instance);
  late Workspace workspace;
  late MemorySecretStore secrets;
  late Directory dir;
  late RemoteHostSettings settings;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('baocode-ssh-page-');
    settings = RemoteHostSettings.instance = RemoteHostSettings(
      file: p.join(dir.path, 'remote-hosts.json'),
    );
    secrets = MemorySecretStore();
    SshHosts.instance = SshHosts(
      passwords: SshPasswords(secrets: secrets),
      // Never connected here.
      connect: (target, {onProgress}) => Completer<SshConnection>().future,
    );
    workspace = Workspace(preferences: MemoryPreferenceStore())
      ..saveSshServer(
        'prod',
        const SshServer(
          hostName: '10.0.0.5',
          user: 'deploy',
          auth: SshAuth.password,
          jump: 'bastion',
          core: SshCore.builtin,
        ),
        name: 'Production',
      )
      ..addSshHost('me@typed')
      ..addSshHost('bastion');
    SshHosts.instance.savedServers = () => workspace.sshServers;
  });
  tearDown(() {
    SshHosts.instance = previous.$1;
    RemoteHostSettings.instance = previous.$2;
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: SshSettingsPage(
            workspace: workspace,
            configHosts: () async => ['bastion', 'gpu'],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the servers as saved; ~/.ssh/config\'s apart, not edited '
      'here', (tester) async {
    await pumpPage(tester);
    // Each host is named under servers/config, remote Claude Code models, and
    // whether it may act on this machine.
    expect(find.text('Production'), findsNWidgets(3));
    expect(
      find.text(
        'Not connected · deploy@10.0.0.5 · Password · through bastion · '
        'Core: Built-in',
      ),
      findsOneWidget,
    );
    expect(find.text('Not connected · As typed'), findsOneWidget);
    expect(find.text('Hosts of ~/.ssh/config'), findsOneWidget);
    // bastion is ~/.ssh/config's: listed there alone, with no Edit.
    expect(find.text('bastion'), findsNWidgets(3));
    expect(find.text('gpu'), findsNWidgets(3));
    expect(find.text('Edit…'), findsNWidgets(2));
  });

  testWidgets('edited with the form: what it saves is kept', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Edit…').first);
    await tester.pumpAndSettle();
    expect(find.text('Edit Production'), findsOneWidget);
    await tester.tap(find.text('Automatic').last);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(workspace.sshServers['prod']!.core, SshCore.auto);
    expect(
      find.text(
        'Not connected · deploy@10.0.0.5 · Password · through bastion · '
        'Core: Automatic',
      ),
      findsOneWidget,
    );
  });

  testWidgets('~/.ssh/config host core is picked and kept in '
      'RemoteHostSettings', (tester) async {
    await pumpPage(tester);
    expect(settings.core('gpu'), SshCore.auto);
    final gpuDropdown = find.bySemanticsLabel('gpu, Core: Automatic');
    expect(gpuDropdown, findsOneWidget);

    await tester.tap(gpuDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Built-in'));
    await tester.pumpAndSettle();

    expect(settings.core('gpu'), SshCore.builtin);
    expect(settings.core('bastion'), SshCore.auto);
    expect(find.bySemanticsLabel('gpu, Core: Built-in'), findsOneWidget);
    expect(find.bySemanticsLabel('bastion, Core: Automatic'), findsOneWidget);
  });

  testWidgets(
    'older V15 server without claude/update keeps SSH and Core available',
    (tester) async {
      final connector = MemoryConnector(dir.path);
      final hosts = SshHosts.instance = SshHosts(connect: connector.call);
      settings.setCore('gpu', SshCore.cli);
      final gpu = hosts['gpu'];
      await tester.runAsync(() async {
        final client = await gpu.ready;
        expect(client.hello!.protocol, 15);
        connector.links.single.server.peer.handlers.remove(
          RemoteProtocol.claudeUpdate,
        );
        expect(await client.claudeUpdate(), isNull);
        expect(await client.claudeUpdate(check: true), isNull);
      });
      await pumpPage(tester);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(gpu.state, SshHostState.connected);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('CLI Updates'), findsNothing);
      await tester.tap(find.bySemanticsLabel('gpu, Core: Claude Code CLI'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Built-in'));
      await tester.pumpAndSettle();
      expect(settings.core('gpu'), SshCore.builtin);
      await tester.runAsync(gpu.close);
    },
  );

  testWidgets('a version error keeps the manual check available', (
    tester,
  ) async {
    final connector = MemoryConnector(dir.path);
    final hosts = SshHosts.instance = SshHosts(connect: connector.call);
    settings.setCore('gpu', SshCore.cli);
    final gpu = hosts['gpu'];
    await tester.runAsync(() => gpu.ready);
    connector.links.single.server.peer.handlers[RemoteProtocol.claudeUpdate] =
        (params, _) async {
          if (params case {'check': true}) {
            return {'latest': false, 'version': '2.1.353'};
          }
          throw const ClaudeUnavailable('Version probe failed');
        };
    await pumpPage(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.textContaining('Version probe failed'), findsOneWidget);
    final updates = find.bySemanticsLabel('gpu, CLI Updates');
    await tester.tap(updates);
    await tester.pumpAndSettle();
    expect(find.text('Only Stable'), findsNothing);
    await tester.tap(find.text('Check for Updates'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.1.353'), findsOneWidget);
    expect(find.textContaining('Version probe failed'), findsNothing);
    await tester.tap(updates);
    await tester.pumpAndSettle();
    expect(find.text('Only Stable'), findsOneWidget);
    await tester.runAsync(gpu.close);
    await tester.pumpAndSettle();
  });

  testWidgets('only a connected CLI has channel and manual checks', (
    tester,
  ) async {
    final connector = MemoryConnector(dir.path);
    final hosts = SshHosts.instance = SshHosts(connect: connector.call);
    settings.setCore('gpu', SshCore.cli);
    final gpu = hosts['gpu'];
    await tester.runAsync(() async {
      await gpu.ready;
    });
    final checks = <Map>[];
    var latest = false;
    connector.links.single.server.peer.handlers[RemoteProtocol.claudeUpdate] =
        (params, _) async {
          final args = params as Map;
          if (args['check'] == true) {
            checks.add(args);
            latest = args['latest'] as bool? ?? latest;
          }
          return {'managed': true, 'latest': latest, 'version': '2.1.357'};
        };
    await pumpPage(tester);
    Future<void> settleRpc() async {
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    await settleRpc();
    final menu = find.bySemanticsLabel('gpu, Core: Claude Code CLI');
    expect(find.textContaining('2.1.357'), findsOneWidget);
    Future<void> openUpdates() async {
      await tester.tap(find.bySemanticsLabel('gpu, CLI Updates'));
      await tester.pumpAndSettle();
      for (final label in [
        'Only Stable',
        'Always Latest',
        'Check for Updates',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      double top(String label) => tester.getTopLeft(find.text(label)).dy;
      double left(String label) => tester.getTopLeft(find.text(label)).dx;
      const heading = 'Auto-Update Channel';
      expect(top(heading), lessThan(top('Only Stable')));
      expect(left(heading), left('Check for Updates'));
      expect(left('Only Stable') - left(heading), 20);
      expect(
        left(heading) -
            tester
                .getTopLeft(
                  find
                      .ancestor(
                        of: find.text(heading),
                        matching: find.byType(GestureDetector),
                      )
                      .first,
                )
                .dx,
        lessThanOrEqualTo(10),
      );
      expect(left('Only Stable'), left('Always Latest'));
      expect(top('Only Stable'), lessThan(top('Always Latest')));
      expect(top('Always Latest'), lessThan(top('Check for Updates')));
    }

    expect(checks, isEmpty);
    await openUpdates();
    await tester.tap(find.text('Always Latest'));
    await settleRpc();
    expect(checks.single['latest'], true);
    await openUpdates();
    await tester.tap(find.text('Check for Updates'));
    await settleRpc();
    expect(checks.last, {'check': true});
    expect(checks.length, 2);
    await openUpdates();
    expect(find.text('Always Latest'), findsOneWidget);
    await tester.runAsync(gpu.close);
    await tester.pumpAndSettle();
    expect(find.text('CLI Updates'), findsNothing);
    expect(find.text('Always Latest'), findsNothing);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('CLI Updates'), findsNothing);
    expect(find.text('Check for Updates'), findsNothing);
    expect(find.textContaining('2.1.357'), findsNothing);
  });

  testWidgets('added from the page', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Add Server…'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) => widget is IdeInputBox && widget.semanticsLabel == 'Host',
      ),
      'root@new.example',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) =>
            widget is IdeInputBox && widget.semanticsLabel == 'Password',
      ),
      'hunter2',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(workspace.sshServers['root@new.example']!.hostName, 'new.example');
    expect(
      await secrets.read(SshPasswords.serverId('root@new.example')),
      'hunter2',
    );
    expect(find.text('root@new.example'), findsNWidgets(3));
  });

  testWidgets('removed, once asked: its password with it', (tester) async {
    await secrets.write(SshPasswords.serverId('prod'), 'secret');
    await pumpPage(tester);
    await tester.tap(find.text('Remove').first);
    await tester.pumpAndSettle();
    expect(find.text('Remove Production?'), findsOneWidget);
    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();
    expect(workspace.sshServers, isNot(contains('prod')));
    expect(find.text('Production'), findsNothing);
    expect(await secrets.read(SshPasswords.serverId('prod')), isNull);
  });

  testWidgets('each host\'s agents may act on this machine until turned '
      'off; one always allowed asked again', (tester) async {
    await pumpPage(tester);
    expect(find.text('Allow Remote Agents to Act on This Computer'), findsOne);
    expect(settings.localAccess('gpu'), isTrue);
    await tester.tap(find.text('gpu').last);
    await tester.pump();
    expect(settings.localAccess('gpu'), isFalse);
    expect(settings.localAccess('prod'), isTrue);

    settings.setRunsWithoutAsking('prod', true);
    await tester.pump();
    expect(find.text('Runs commands without asking'), findsOneWidget);
    await tester.tap(find.text('Ask Each Time'));
    await tester.pump();
    expect(settings.runsWithoutAsking('prod'), isFalse);
    expect(settings.localAccess('prod'), isTrue);
    expect(find.text('Ask Each Time'), findsNothing);
  });

  testWidgets('sharing local user skills is on by default and toggles in '
      'settings.json', (tester) async {
    final userSettings = UserSettings(p.join(dir.path, 'settings.json'));
    addTearDown(userSettings.dispose);
    await tester.runAsync(() => userSettings.load());

    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 100; i++) {
        if (done()) {
          await tester.pump();
          return;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      fail('timed out');
    }

    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: SshSettingsPage(
            workspace: workspace,
            settings: userSettings,
            configHosts: () async => ['bastion'],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Share Local User Skills'), findsOneWidget);
    expect(
      RemoteSkillsSetting.enabled(userSettings[RemoteSkillsSetting.settingKey]),
      isTrue,
    );

    await tester.tap(find.text('Share Local User Skills'));
    await settle(() => userSettings[RemoteSkillsSetting.settingKey] == false);
    expect(
      RemoteSkillsSetting.enabled(userSettings[RemoteSkillsSetting.settingKey]),
      isFalse,
    );

    await tester.tap(find.text('Share Local User Skills'));
    await settle(
      () => !userSettings.values.containsKey(RemoteSkillsSetting.settingKey),
    );
    expect(
      RemoteSkillsSetting.enabled(userSettings[RemoteSkillsSetting.settingKey]),
      isTrue,
    );
  });

  testWidgets(
    'remote Claude Code models group renders per host, persists independently '
    'in RemoteHostSettings, and hints when a host uses built-in core',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: SshSettingsPage(
              workspace: workspace,
              configHosts: () async => ['bastion', 'gpu'],
              channelBuild: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final groupFinder = find.byWidgetPredicate(
        (widget) =>
            widget is SettingsGroup &&
            widget.title == 'Show Remote Claude Code Models',
      );
      expect(groupFinder, findsOneWidget);
      expect(
        find.descendant(of: groupFinder, matching: find.text('Production')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: groupFinder, matching: find.text('me@typed')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: groupFinder, matching: find.text('bastion')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: groupFinder, matching: find.text('gpu')),
        findsOneWidget,
      );

      // Only `prod` uses built-in core, so only its row shows the hint.
      final prodRow = tester.widget<SettingsSwitchRow>(
        find.descendant(
          of: groupFinder,
          matching: find.byWidgetPredicate(
            (w) => w is SettingsSwitchRow && w.label == 'Production',
          ),
        ),
      );
      final gpuRow = tester.widget<SettingsSwitchRow>(
        find.descendant(
          of: groupFinder,
          matching: find.byWidgetPredicate(
            (w) => w is SettingsSwitchRow && w.label == 'gpu',
          ),
        ),
      );
      expect(
        prodRow.description,
        'Uses the built-in core, which already hides the server’s own Claude '
        'Code models.',
      );
      expect(gpuRow.description, isNull);
      expect(settings.showClaudeModels('gpu'), isTrue);
      expect(settings.showClaudeModels('bastion'), isTrue);

      // Toggle `gpu` off without touching `bastion`, `prod`, or localAccess.
      await tester.tap(
        find.descendant(of: groupFinder, matching: find.text('gpu')),
      );
      await tester.pump();
      expect(settings.showClaudeModels('gpu'), isFalse);
      expect(settings.showClaudeModels('bastion'), isTrue);
      expect(settings.showClaudeModels('prod'), isTrue);
      expect(settings.localAccess('gpu'), isTrue);

      // Persisted to remote-hosts.json.
      final reloaded = RemoteHostSettings(
        file: p.join(dir.path, 'remote-hosts.json'),
      );
      expect(reloaded.showClaudeModels('gpu'), isFalse);
      expect(reloaded.showClaudeModels('bastion'), isTrue);

      // Toggle `gpu` back on.
      await tester.tap(
        find.descendant(of: groupFinder, matching: find.text('gpu')),
      );
      await tester.pump();
      expect(settings.showClaudeModels('gpu'), isTrue);
    },
  );

  testWidgets('editing a server persists its showClaudeModels choice to '
      'RemoteHostSettings', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Edit…').first);
    await tester.pumpAndSettle();
    // `prod` starts on built-in core -> toggle is hidden until core changes.
    final formSwitch = find.descendant(
      of: find.byType(SshServerForm),
      matching: find.byType(SettingsSwitch),
    );
    expect(formSwitch, findsNothing);
    await tester.tap(find.text('Automatic').last);
    await tester.pump();
    expect(formSwitch, findsOneWidget);
    await tester.tap(formSwitch);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(workspace.sshServers['prod']!.core, SshCore.auto);
    expect(settings.showClaudeModels('prod'), isFalse);
    expect(settings.showClaudeModels('gpu'), isTrue);
  });

  testWidgets('remote Claude Code models group is hidden in channel builds '
      'and when no hosts exist', (tester) async {
    final userSettings = UserSettings(p.join(dir.path, 'settings.json'));
    addTearDown(userSettings.dispose);
    await tester.runAsync(() => userSettings.load());

    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: SshSettingsPage(
            workspace: workspace,
            settings: userSettings,
            configHosts: () async => ['bastion'],
            channelBuild: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Share Local User Skills'), findsOneWidget);
    expect(find.text('Show Remote Claude Code Models'), findsNothing);
    expect(
      find.text('Allow Remote Agents to Act on This Computer'),
      findsOneWidget,
    );

    // Non-channel build with no hosts also omits the per-host models group.
    final emptyWorkspace = Workspace(preferences: MemoryPreferenceStore());
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: SshSettingsPage(
            key: const ValueKey('empty'),
            workspace: emptyWorkspace,
            settings: userSettings,
            configHosts: () async => const [],
            channelBuild: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Show Remote Claude Code Models'), findsNothing);
  });
}
