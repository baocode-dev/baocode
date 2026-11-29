// The hosts to pick one from in the remote host dialog, for a folder of one
// opened (Open Remote Project…) or a file there opened in this machine's
// window (Open Remote File…): the one picked then connected to and browsed
// in the remote browser (remote_browser.dart).

import 'dart:async';

import 'package:bao_remote/client.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import 'remote_browser.dart';
import 'remote_location.dart';
import 'ssh_host.dart';

/// The command browsing a remote host for a file to open.
const openRemoteFileCommandId = 'baocode.remote.openFile';

/// Where the hosts to pick from come from when not given: `~/.ssh/config`;
/// replaceable under test.
Future<List<String>> Function() defaultRemoteConfigHosts = sshConfigHosts;

/// This machine's WSL distributions to pick from (none off Windows);
/// replaceable under test.
Future<List<String>> Function() defaultWslHosts = wslHosts;

/// One host listed in [RemoteHostPickRequest].
class RemoteHostEntry {
  const RemoteHostEntry({
    required this.host,
    required this.label,
    required this.address,
    this.icon,
    this.editable = false,
  });

  /// The host identifier given to [RemoteHostPickRequest.onPick] and
  /// [RemoteHostPickRequest.onEdit] (e.g. `dev`, `me@box:2222`, `wsl+Ubuntu`).
  final String host;

  /// Display name shown prominently on the row.
  final String label;

  /// Target address shown below [label] when different from it, and matched
  /// when filtering.
  final String address;

  /// Custom icon (e.g. workspace project icon); defaults to a remote or
  /// Linux icon in the dialog when null.
  final Widget? icon;

  /// Whether this host can be edited in the SSH server form (true for added
  /// hosts not from `~/.ssh/config` and not WSL distributions).
  final bool editable;
}

/// What the remote host picker dialog shows and calls back with.
class RemoteHostPickRequest {
  const RemoteHostPickRequest({
    required this.title,
    required this.subtitle,
    required this.placeholder,
    required this.added,
    required this.config,
    required this.wsl,
    required this.knownHosts,
    required this.hosts,
    required this.onPick,
    this.onAdd,
    this.onEdit,
  });

  final String title;
  final String subtitle;
  final String placeholder;

  /// The user's added hosts (listed first).
  final List<RemoteHostEntry> added;

  /// Hosts from `~/.ssh/config` not already in [added].
  final List<RemoteHostEntry> config;

  /// WSL distributions not already in [added].
  final List<RemoteHostEntry> wsl;

  /// Every known host id (`added`, `~/.ssh/config`, and WSL) so typing an
  /// existing host id filters to it instead of duplicating a direct-connect
  /// action.
  final Set<String> knownHosts;

  /// Live SSH host registry listened to for connection state.
  final SshHosts hosts;

  /// Called when a host (existing or directly typed) is chosen to connect.
  final ValueChanged<String> onPick;

  /// Called when the user chooses to add a new SSH server, with whatever
  /// non-empty search text was typed (or null).
  final ValueChanged<String?>? onAdd;

  /// Called when the user edits an [RemoteHostEntry.editable] host.
  final ValueChanged<String>? onEdit;

  /// True when there are no added, config, or WSL hosts to list.
  bool get isEmpty => added.isEmpty && config.isEmpty && wsl.isEmpty;
}

/// Presents [request] to let the user pick or add a remote host (see
/// `showRemoteHostDialog`).
typedef RemoteHostPick = void Function(RemoteHostPickRequest request);

/// Collects the hosts to pick from and passes a [RemoteHostPickRequest] to
/// [show]: the user's added hosts first (by the names [labelOf] and icons
/// [iconOf] given them, at the addresses [addressOf] says), then
/// `~/.ssh/config`'s, and this machine's WSL distributions last. Each host
/// picked is given to [onPick]; a server is added with [onAdd] (what was
/// typed, if anything), and an added host not of `~/.ssh/config` or WSL is
/// edited with [onEdit].
class RemoteHostPicker {
  RemoteHostPicker({
    required this.show,
    required this.l10n,
    required this.onPick,
    required this.title,
    required this.subtitle,
    required this.placeholder,
    this.added = const [],
    this.addedHosts,
    this.labelOf,
    this.addressOf,
    this.iconOf,
    this.onAdd,
    this.onEdit,
    SshHosts? hosts,
    Future<List<String>> Function()? configHosts,
    Future<List<String>> Function()? wslHosts,
  }) : hosts = hosts ?? SshHosts.instance,
       _configHosts = configHosts ?? defaultRemoteConfigHosts,
       _wslHosts = wslHosts ?? defaultWslHosts;

  final RemoteHostPick show;
  final AppLocalizations l10n;

  /// A host picked: connect to it, then browse (the flow's own).
  final ValueChanged<String> onPick;

  final String title;
  final String subtitle;

  /// Placeholder for the search / quick-connect input.
  final String placeholder;

  /// The hosts the user added (see `Workspace.sshHosts`), listed first.
  /// Prefer [addedHosts] when the list may change between calls to [start].
  final List<String> added;
  final List<String> Function()? addedHosts;
  final String Function(String host)? labelOf;
  final String Function(String host)? addressOf;
  final Widget? Function(String host)? iconOf;
  final ValueChanged<String?>? onAdd;
  final ValueChanged<String>? onEdit;
  final SshHosts hosts;
  final Future<List<String>> Function() _configHosts;
  final Future<List<String>> Function() _wslHosts;

  /// Loads `~/.ssh/config` and WSL hosts, then shows the picker dialog.
  Future<void> start() async {
    Future<List<String>> orNone(Future<List<String>> Function() list) async {
      try {
        return await list();
      } on Object {
        return const [];
      }
    }

    final [known, wsl] = await Future.wait([
      orNone(_configHosts),
      orNone(_wslHosts),
    ]);
    final currentAdded = [...(addedHosts?.call() ?? added)];
    final config = [
      for (final host in known)
        if (!currentAdded.contains(host)) host,
    ];
    final distributions = [
      for (final host in wsl)
        if (!currentAdded.contains(host)) host,
    ];
    RemoteHostEntry entryFor(String host, {required bool editable}) {
      final label = labelOf?.call(host) ?? RemoteLocation.hostName(host);
      final address = addressOf?.call(host) ?? RemoteLocation.hostName(host);
      return RemoteHostEntry(
        host: host,
        label: label,
        address: address,
        icon: iconOf?.call(host),
        editable: editable,
      );
    }

    show(
      RemoteHostPickRequest(
        title: title,
        subtitle: subtitle,
        placeholder: placeholder,
        added: [
          for (final host in currentAdded)
            // Those of ~/.ssh/config are edited there; WSL's are not servers.
            entryFor(
              host,
              editable: !known.contains(host) && !RemoteLocation.isWsl(host),
            ),
        ],
        config: [for (final host in config) entryFor(host, editable: false)],
        wsl: [
          for (final host in distributions) entryFor(host, editable: false),
        ],
        knownHosts: {...known, ...currentAdded, ...distributions},
        hosts: hosts,
        onPick: onPick,
        onAdd: onAdd,
        onEdit: onEdit,
      ),
    );
  }
}

/// The hosts to pick from in the remote host dialog, then a file of the host
/// picked in the remote browser, given to [onOpen] as a location
/// (`ssh://host/absolute-path`).
class OpenRemoteFileFlow {
  OpenRemoteFileFlow({
    required this.show,
    required this.browse,
    required this.l10n,
    required this.onOpen,
    this.added = const [],
    List<String> Function()? addedHosts,
    this.labelOf,
    this.iconOf,
    SshHosts? hosts,
    Future<List<String>> Function()? configHosts,
  }) {
    _picker = RemoteHostPicker(
      show: show,
      l10n: l10n,
      title: l10n.remoteFileHostDialogTitle,
      subtitle: l10n.remoteFileHostDialogSubtitle,
      placeholder: l10n.remoteHostSearchPlaceholder,
      onPick: (host) => Timer.run(() => unawaited(open(host))),
      added: added,
      addedHosts: addedHosts,
      labelOf: labelOf,
      iconOf: iconOf,
      hosts: hosts,
      configHosts: configHosts,
    );
  }

  /// The hosts the user added (see `Workspace.sshHosts`).
  final List<String> added;
  final String Function(String host)? labelOf;
  final Widget? Function(String host)? iconOf;

  final RemoteHostPick show;

  /// Shows the browser for a file of the host (see `showRemoteBrowser`).
  final RemoteBrowse browse;
  final AppLocalizations l10n;
  final ValueChanged<String> onOpen;
  late final RemoteHostPicker _picker;

  /// The hosts to pick from, then a file of the host picked.
  Future<void> start() => _picker.start();

  /// Connects to [host] (its progress shown), then browses [directory]
  /// there (its home when none); the file picked opened.
  Future<void> open(String host, {String? directory}) async {
    final ssh = _picker.hosts[host];
    final path = await browse(
      RemoteBrowseRequest(
        host: host,
        files: true,
        directory: directory,
        connect: ssh.reconnect,
      ),
    );
    if (path != null) onOpen(RemoteLocation.of(host, path));
  }
}
