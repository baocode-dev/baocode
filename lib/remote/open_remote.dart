// Open Remote Project…: a host from added servers, ~/.ssh/config, WSL, or one
// typed directly picked in the remote host dialog, then connected to and a
// folder there picked in the remote browser, and opened.

import 'dart:async';

import 'package:bao_remote/client.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../theme/codicons.dart';
import 'remote_browser.dart';
import 'remote_files.dart';
import 'remote_location.dart';
import 'ssh_host.dart';
import 'ssh_server_form.dart' show SshServerFormResult;

/// The command's id, in the palettes and on the start page.
const openRemoteFolderCommandId = 'baocode.remote.openFolder';

/// Walks the user through opening a remote project: [show] shows the host
/// picker dialog; [onOpen] is given the project's location.
class OpenRemoteFlow {
  OpenRemoteFlow({
    required this.show,
    required this.browse,
    required this.l10n,
    required this.onOpen,
    this.onConnected,
    this.added = const [],
    this.addedHosts,
    String Function(String host)? labelOf,
    this.addressOf,
    this.iconOf,
    this.serverOf,
    this.onAdd,
    this.onEdit,
    this.refreshListenable,
    this.onSaveServer,
    this.onRemove,
    this.onDisconnect,
    this.onOpenConfig,
    this.coreOf,
    this.onCoreChanged,
    this.hasPasswordOf,
    this.onForgetHostKey,
    SshHosts? hosts,
    this.configHosts,
  }) : hosts = hosts ?? SshHosts.instance,
       labelOf = labelOf ?? RemoteLocation.hostName;

  /// Where the hosts to pick from come from when not given: `~/.ssh/config`;
  /// replaceable under test (see [defaultRemoteConfigHosts]).
  @visibleForTesting
  static Future<List<String>> Function() get defaultConfigHosts =>
      defaultRemoteConfigHosts;
  static set defaultConfigHosts(Future<List<String>> Function() value) =>
      defaultRemoteConfigHosts = value;

  final RemoteHostPick show;

  /// Shows the browser for a folder of the host picked (see
  /// `showRemoteBrowser`).
  final RemoteBrowse browse;
  final AppLocalizations l10n;
  final ValueChanged<String> onOpen;

  /// A host connected to, before a folder there is picked (or not).
  final ValueChanged<String>? onConnected;

  /// The hosts the user added (see `Workspace.sshHosts`): listed first, by
  /// the names ([labelOf]) and icons ([iconOf]) given them.
  final List<String> added;

  /// Dynamic source of added hosts, read each time [start] runs (so hosts
  /// saved in the server form appear immediately when the picker reopens).
  final List<String> Function()? addedHosts;
  final String Function(String host) labelOf;
  final String Function(String host)? addressOf;
  final Widget? Function(String host)? iconOf;
  final SshServer? Function(String host)? serverOf;

  /// Adds a server (see [RemoteHostPicker.onAdd]).
  final ValueChanged<String?>? onAdd;

  /// Edits an added host's server (see [RemoteHostPicker.onEdit]); offered
  /// too when connecting to it failed.
  final ValueChanged<String>? onEdit;

  final Listenable? refreshListenable;
  final Future<String?> Function(SshServerFormResult result)? onSaveServer;
  final Future<bool> Function(String host)? onRemove;
  final Future<void> Function(String host)? onDisconnect;
  final VoidCallback? onOpenConfig;
  final SshCore Function(String host)? coreOf;
  final void Function(String host, SshCore core)? onCoreChanged;
  final Future<bool> Function(String host)? hasPasswordOf;

  /// Asks to forget the host key known for a host whose key changed, and
  /// does (see [SshHosts.forgetHostKey]): whether it did, to connect again.
  final Future<bool> Function(String host)? onForgetHostKey;
  final SshHosts hosts;
  final Future<List<String>> Function()? configHosts;

  /// The hosts to pick from (see [RemoteHostPicker]).
  Future<void> start() => RemoteHostPicker(
    show: show,
    l10n: l10n,
    title: l10n.remoteHostDialogTitle,
    subtitle: l10n.remoteHostDialogSubtitle,
    placeholder: l10n.remoteHostSearchPlaceholder,
    onPick: (host) => _connect(host),
    added: added,
    addedHosts: addedHosts,
    labelOf: labelOf,
    addressOf: addressOf,
    iconOf: iconOf,
    serverOf: serverOf,
    onAdd: onAdd,
    onEdit: onEdit,
    refreshListenable: refreshListenable,
    onSaveServer: onSaveServer,
    onRemove: onRemove,
    onDisconnect: onDisconnect,
    onOpenConfig: onOpenConfig,
    coreOf: coreOf,
    onCoreChanged: onCoreChanged,
    hasPasswordOf: hasPasswordOf,
    hosts: hosts,
    configHosts: configHosts,
  ).start();

  /// Opens a folder of [host], known already: connects (its progress
  /// shown), then browses [directory] there, else its home.
  void startAt(String host, {String? directory}) =>
      _connect(host, now: true, directory: directory);

  /// The browser for a folder of [host], connecting to it first (once the
  /// host picker has hidden, unless [now]): the folder picked opened.
  void _connect(String host, {bool now = false, String? directory}) {
    final ssh = hosts[host];
    void run() => unawaited(() async {
      final path = await browse(
        RemoteBrowseRequest(
          host: host,
          directory: directory,
          connect: () async {
            final client = await ssh.reconnect();
            onConnected?.call(host);
            return client;
          },
          failureActions: (error) => _failureActions(host, error),
        ),
      );
      if (path != null) onOpen(RemoteLocation.of(host, path));
    }());
    now ? run() : Timer.run(run);
  }

  /// What may be done as connecting to [host] failed with [error], beside
  /// Retry: a changed key forgotten, then connected again; its own server
  /// (not one of ~/.ssh/config) edited, refusing or out of reach.
  Future<List<RemoteBrowseAction>> _failureActions(
    String host,
    Object error,
  ) async {
    final failure = error is SshConnectException ? error.failure : null;
    final forget = onForgetHostKey;
    final edit = onEdit;
    final editable =
        edit != null &&
        switch (failure) {
          SshFailure.authentication || SshFailure.unreachable => true,
          _ => false,
        } &&
        !(await (configHosts ?? defaultRemoteConfigHosts)().catchError(
          (Object _) => const <String>[],
        )).contains(host);
    return [
      if (failure == SshFailure.hostKeyChanged && forget != null)
        RemoteBrowseAction(
          l10n.remoteForgetHostKey,
          icon: Codicons.key,
          run: () => forget(host),
        ),
      if (editable)
        RemoteBrowseAction(
          l10n.remoteEditServer,
          icon: Codicons.edit,
          closes: true,
          run: () async {
            edit(host);
            return false;
          },
        ),
    ];
  }
}
