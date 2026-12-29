import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../channel/channel_setup.dart' show ChannelSetup;
import '../../ide/ide_button.dart';
import '../../ide/ide_dialog.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../models/model_providers.dart' show ModelProviders;
import '../../remote/remote_files.dart' show defaultRemoteConfigHosts;
import '../../remote/remote_host_settings.dart';
import '../../remote/remote_location.dart';
import '../../remote/remote_skills.dart';
import '../../remote/remote_status.dart' show sshErrorText;
import '../../remote/ssh_host.dart';
import '../../remote/ssh_passwords.dart';
import '../../workspace/editor_launcher.dart' show openExternal;
import '../../workspace/ssh_server_edit.dart';
import '../../workspace/workspace.dart';
import '../user_settings.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// Settings → SSH Servers: the servers remote projects connect to, added,
/// edited (the window's form: see [editSshServer]), connected to or
/// disconnected from, and removed; those of `~/.ssh/config` listed as they
/// are there; and whether each one's agents may act on this machine
/// ([RemoteHostSettings.localAccess]).
class SshSettingsPage extends StatefulWidget {
  const SshSettingsPage({
    super.key,
    this.workspace,
    this.settings,
    this.configHosts,
    this.channelBuild = ChannelSetup.channelBuild,
  });

  /// The window's; none under test.
  final Workspace? workspace;

  /// `settings.json`, for remote-wide options (sharing local user skills,
  /// offering remote hosts' built-in Claude Code models); none under test
  /// where not given.
  final UserSettings? settings;

  /// The hosts of `~/.ssh/config`; [defaultRemoteConfigHosts] when not
  /// given.
  final Future<List<String>> Function()? configHosts;

  /// Whether this is the channel build ([ChannelSetup.channelBuild]);
  /// overridable under test.
  final bool channelBuild;

  @override
  State<SshSettingsPage> createState() => _SshSettingsPageState();
}

class _SshSettingsPageState extends State<SshSettingsPage> {
  List<String> _config = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadConfig());
  }

  Future<void> _loadConfig() async {
    final hosts = await (widget.configHosts ?? defaultRemoteConfigHosts)()
        .catchError((Object _) => const <String>[]);
    if (mounted) setState(() => _config = hosts);
  }

  static String? get _configFile {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    return home == null ? null : p.join(home, '.ssh', 'config');
  }

  Future<void> _edit(Workspace workspace, {String? host}) async {
    final result = await editSshServer(
      context,
      workspace,
      host: host,
      configHosts: _config,
    );
    if (result == null || !result.connect) return;
    final ssh = SshHosts.instance[result.host];
    if (ssh.state != SshHostState.connected) ssh.reconnect().ignore();
  }

  Future<void> _disconnect(Workspace? workspace, String host) async {
    final l10n = context.l10n;
    final answer = await showIdeDialog(
      context,
      message: l10n.sshSettingsDisconnectTitle(
        workspace?.hostLabel(host) ?? host,
      ),
      detail: l10n.sshSettingsDisconnectDetail,
      buttons: [l10n.sshSettingsDisconnect],
    );
    if (answer == 0) await SshHosts.instance[host].close();
  }

  Future<void> _remove(Workspace workspace, String host) async {
    final l10n = context.l10n;
    final answer = await showIdeDialog(
      context,
      message: l10n.sidebarRemoveHostTitle(workspace.hostLabel(host)),
      detail: l10n.sidebarRemoveHostMessage,
      buttons: [l10n.sidebarRemove],
    );
    if (answer != 0) return;
    workspace.removeSshHost(host);
    // What the form kept of it goes with it.
    await SshHosts.instance.passwords
        .keep(SshPasswords.serverId(host), null)
        .catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final workspace = widget.workspace;
    if (workspace == null) {
      return SettingsPage(
        title: l10n.settingsSectionSsh,
        description: l10n.sshSettingsDescription,
        children: const [],
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        workspace,
        SshHosts.instance,
        RemoteHostSettings.instance,
        ?widget.settings,
      ]),
      builder: (context, _) {
        // Those the app's form edits: not ~/.ssh/config's, nor WSL's.
        final servers = [
          for (final host in {
            ...workspace.sshServers.keys,
            ...workspace.sshHosts,
          })
            if (workspace.sshServers.containsKey(host) ||
                !_config.contains(host) && !RemoteLocation.isWsl(host))
              host,
        ];
        final configFile = _configFile;
        return SettingsPage(
          title: l10n.settingsSectionSsh,
          description: l10n.sshSettingsDescription,
          children: [
            SettingsGroup(
              title: l10n.sshSettingsServers,
              description: l10n.sshSettingsServersDescription,
              children: [
                for (final host in servers)
                  _HostRow(
                    host: host,
                    label: workspace.hostLabel(host),
                    details: _details(l10n, workspace, host),
                    saved: workspace.sshServers[host],
                    onCoreChanged: (core) {
                      final server = workspace.sshServers[host];
                      if (server == null || server.core == core) return;
                      workspace.saveSshServer(
                        host,
                        SshServer(
                          hostName: server.hostName,
                          user: server.user,
                          port: server.port,
                          auth: server.auth,
                          identityFile: server.identityFile,
                          jump: server.jump,
                          core: core,
                        ),
                        name: workspace.hostLabel(host),
                      );
                    },
                    onEdit: () => unawaited(_edit(workspace, host: host)),
                    onDisconnect: () => unawaited(_disconnect(workspace, host)),
                    onRemove: () => unawaited(_remove(workspace, host)),
                  ),
                SettingsRow(
                  label: servers.isEmpty
                      ? l10n.sshSettingsNone
                      : l10n.sshServerAddTitle,
                  description: l10n.sshServerAddSubtitle,
                  trailing: IdeButton(
                    label: l10n.sshSettingsAdd,
                    onPressed: () => unawaited(_edit(workspace)),
                  ),
                ),
              ],
            ),
            if (_config.isNotEmpty)
              SettingsGroup(
                title: l10n.sshSettingsConfigHosts,
                description: l10n.sshSettingsConfigHostsDescription,
                children: [
                  for (final host in _config)
                    _HostRow(
                      host: host,
                      label: host,
                      details: const [],
                      core: workspace.sshServers.containsKey(host)
                          ? null
                          : RemoteHostSettings.instance.core(host),
                      onCoreChanged: workspace.sshServers.containsKey(host)
                          ? null
                          : (core) =>
                                RemoteHostSettings.instance.setCore(host, core),
                      onDisconnect: () =>
                          unawaited(_disconnect(workspace, host)),
                    ),
                  if (configFile != null && File(configFile).existsSync())
                    SettingsRow(
                      label: '~/.ssh/config',
                      trailing: IdeButton(
                        label: l10n.sshSettingsOpenConfig,
                        secondary: true,
                        onPressed: () => unawaited(openExternal(configFile)),
                      ),
                    ),
                ],
              ),
            if (widget.settings case final settings?)
              SettingsGroup(
                title: l10n.remoteShareUserSkillsGroup,
                children: [
                  SettingsSwitchRow(
                    label: l10n.remoteShareUserSkills,
                    description: l10n.remoteShareUserSkillsDetail,
                    value: RemoteSkillsSetting.enabled(
                      settings[RemoteSkillsSetting.settingKey],
                    ),
                    onChanged: (on) => unawaited(
                      settings
                          .update(
                            RemoteSkillsSetting.settingKey,
                            on ? null : RemoteSkillsSetting.off,
                          )
                          .catchError((Object error) {
                            debugPrint(
                              '${RemoteSkillsSetting.settingKey} not kept: '
                              '$error',
                            );
                          }),
                    ),
                  ),
                ],
              ),
            if (widget.settings case final settings? when !widget.channelBuild)
              SettingsGroup(
                title: l10n.remoteBuiltinModelsGroup,
                children: [
                  SettingsSwitchRow(
                    label: l10n.remoteBuiltinModels,
                    description: l10n.remoteBuiltinModelsDetail,
                    value:
                        settings[ModelProviders.remoteBuiltinHiddenKey] != true,
                    onChanged: (on) => unawaited(
                      settings
                          .update(
                            ModelProviders.remoteBuiltinHiddenKey,
                            on ? null : true,
                          )
                          .catchError((Object error) {
                            debugPrint(
                              '${ModelProviders.remoteBuiltinHiddenKey} not kept: '
                              '$error',
                            );
                          }),
                    ),
                  ),
                ],
              ),
            if ([
                  ...{...servers, ..._config},
                ]
                case final hosts when hosts.isNotEmpty)
              _localAccess(l10n, workspace, hosts),
          ],
        );
      },
    );
  }

  /// Whether each of [hosts]' agents may act on this machine (on unless
  /// turned off), and, where a command card was told to always allow it,
  /// asking again.
  static Widget _localAccess(
    AppLocalizations l10n,
    Workspace workspace,
    List<String> hosts,
  ) {
    final settings = RemoteHostSettings.instance;
    return SettingsGroup(
      title: l10n.remoteLocalAccess,
      description: l10n.remoteLocalAccessDetail,
      children: [
        for (final host in hosts)
          if (settings.runsWithoutAsking(host))
            SettingsRow(
              label: workspace.hostLabel(host),
              description: l10n.remoteLocalAccessNoAsking,
              trailing: SettingsButtons(
                children: [
                  IdeButton(
                    label: l10n.remoteLocalAccessAskAgain,
                    secondary: true,
                    onPressed: () => settings.setRunsWithoutAsking(host, false),
                  ),
                  SettingsSwitch(
                    value: true,
                    semanticLabel: workspace.hostLabel(host),
                    onChanged: (on) => settings.setLocalAccess(host, on),
                  ),
                ],
              ),
            )
          else
            SettingsSwitchRow(
              label: workspace.hostLabel(host),
              value: settings.localAccess(host),
              onChanged: (on) => settings.setLocalAccess(host, on),
            ),
      ],
    );
  }

  /// What [host] is, as saved: its address (where it is called otherwise),
  /// how it signs in, the jump it goes through and its core.
  static List<String> _details(
    AppLocalizations l10n,
    Workspace workspace,
    String host,
  ) {
    final server = workspace.sshServers[host];
    // Its address, unless it is called by it already.
    final label = workspace.hostLabel(host);
    if (server == null) {
      return [if (label != host) host, l10n.sshSettingsTyped];
    }
    return [
      if (label != server.address) server.address,
      switch (server.auth) {
        SshAuth.password => l10n.sshServerAuthPassword,
        SshAuth.key => l10n.sshServerAuthKey,
        SshAuth.auto => l10n.sshServerAuthAuto,
      },
      if (server.jump case final jump?)
        l10n.sshSettingsVia(workspace.hostLabel(jump)),
    ];
  }
}

String _coreLabel(AppLocalizations l10n, SshCore core) => switch (core) {
  SshCore.auto => l10n.sshServerCoreAuto,
  SshCore.builtin => l10n.generalSettingsClaudeCoreBuiltin,
  SshCore.cli => l10n.generalSettingsClaudeCoreCli,
};

/// A host: its name, what it is and how its connection is; edited
/// ([onEdit], none for ~/.ssh/config's), its core picked ([core], for
/// ~/.ssh/config's), connected to or disconnected from, and removed
/// ([onRemove]).
class _HostRow extends StatelessWidget {
  const _HostRow({
    required this.host,
    required this.label,
    required this.details,
    required this.onDisconnect,
    this.saved,
    this.core,
    this.onCoreChanged,
    this.onEdit,
    this.onRemove,
  });

  final String host;
  final String label;
  final List<String> details;
  final VoidCallback onDisconnect;
  final SshServer? saved;
  final SshCore? core;
  final ValueChanged<SshCore>? onCoreChanged;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ssh = SshHosts.instance[host];
    return ListenableBuilder(
      listenable: ssh,
      builder: (context, _) {
        final state = ssh.state;
        final status = switch (state) {
          SshHostState.connected => l10n.sidebarHostConnected,
          SshHostState.reconnecting when ssh.down => l10n.sidebarHostDown,
          SshHostState.connecting ||
          SshHostState.reconnecting => l10n.sidebarHostConnecting,
          SshHostState.failed =>
            sshErrorText(ssh.error, l10n).$1 ?? l10n.sidebarHostDisconnected,
          SshHostState.idle => l10n.sidebarHostIdle,
        };
        final connecting =
            state == SshHostState.connecting ||
            state == SshHostState.reconnecting;
        final connected = state == SshHostState.connected;
        final selected = connected ? saved?.core ?? core : core;
        Widget row(String? info, List<IdeMenuEntry> updates) => SettingsRow(
          label: label,
          description: [
            status,
            ?info,
            ...details,
            if (!connected && saved != null)
              l10n.sshSettingsCore(_coreLabel(l10n, saved!.core)),
          ].join(' · '),
          trailing: SettingsButtons(
            children: [
              if (updates.isNotEmpty)
                SettingsDropdown(
                  key: const ValueKey('cli-channel'),
                  current: l10n.sshCliUpdates,
                  semanticLabel: '$label, ${l10n.sshCliUpdates}',
                  entries: () => updates,
                ),
              if ((selected, onCoreChanged) case (
                final core?,
                final onCoreChanged?,
              ))
                SettingsDropdown(
                  current: l10n.sshSettingsCore(_coreLabel(l10n, core)),
                  semanticLabel:
                      '$label, ${l10n.sshSettingsCore(_coreLabel(l10n, core))}',
                  entries: () => [
                    for (final choice in SshCore.values)
                      IdeMenuAction(
                        _coreLabel(l10n, choice),
                        checked: choice == core,
                        onSelected: () => onCoreChanged(choice),
                      ),
                  ],
                ),
              if (onEdit case final onEdit?)
                IdeButton(
                  label: l10n.sshSettingsEdit,
                  secondary: true,
                  onPressed: onEdit,
                ),
              if (state == SshHostState.connected)
                IdeButton(
                  label: l10n.sshSettingsDisconnect,
                  secondary: true,
                  onPressed: onDisconnect,
                )
              else
                IdeButton(
                  label: l10n.sshSettingsConnect,
                  secondary: true,
                  onPressed: connecting ? null : () => ssh.reconnect().ignore(),
                ),
              if (onRemove case final onRemove?)
                IdeButton(
                  label: l10n.sidebarRemove,
                  secondary: true,
                  onPressed: onRemove,
                ),
            ],
          ),
        );
        final client = ssh.client;
        if (connected && selected == SshCore.cli && client != null) {
          return _CliUpdates(key: ObjectKey(client), client: client, row: row);
        }
        return row(null, const []);
      },
    );
  }
}

/// Bound to one live connection. A disconnect closes the menu and discards
/// responses from the previous client.
class _CliUpdates extends StatefulWidget {
  const _CliUpdates({super.key, required this.client, required this.row});
  final RemoteClient client;
  final Widget Function(String?, List<IdeMenuEntry>) row;
  @override
  State<_CliUpdates> createState() => _CliUpdatesState();
}

class _CliUpdatesState extends State<_CliUpdates> {
  ({bool latest, String version})? _status;
  bool _busy = false;
  bool _checked = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool check = false, bool? latest}) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _checked = false;
    });
    try {
      _status = await widget.client.claudeUpdate(check: check, latest: latest);
      _checked = check;
    } on Object catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    final status = _status;
    if (!_busy && status == null && _error == null) {
      return widget.row(null, const []);
    }
    final info = [
      if (status != null) status.version,
      if (_busy)
        t.updateChecking
      else if (_error != null)
        t.updateCheckFailed(_error!)
      else if (_checked)
        t.sshCliCurrent,
    ].join(' · ');
    return widget.row(info, [
      if (status != null) ...[
        IdeMenuAction(t.sshCliAutoChannel, enabled: false, leadingWidth: 6),
        for (final latest in [false, true])
          IdeMenuAction(
            latest ? t.sshCliAlwaysLatest : t.sshCliOnlyStable,
            enabled: !_busy,
            checked: latest == status.latest,
            onSelected: () => unawaited(_load(check: true, latest: latest)),
          ),
        const IdeMenuSeparator(),
      ],
      if (status != null || _error != null)
        IdeMenuAction(
          t.updateCheckNow,
          leadingWidth: 6,
          enabled: !_busy,
          onSelected: () => unawaited(_load(check: true)),
        ),
    ]);
  }
}
