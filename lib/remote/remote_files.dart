// The hosts to pick one from in the remote host dialog, for a folder of one
// opened (Open Remote Project…) or a file there opened in this machine's
// window (Open Remote File…): the one picked then connected to and browsed
// in the remote browser (remote_browser.dart).

import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../l10n/l10n.dart';
import 'remote_browser.dart';
import 'remote_location.dart';
import 'ssh_host.dart';
import 'ssh_server_form.dart' show SshServerFormResult;

/// The command browsing a remote host for a file to open.
const openRemoteFileCommandId = 'baocode.remote.openFile';

/// Where the hosts to pick from come from when not given: `~/.ssh/config`;
/// replaceable under test.
Future<List<String>> Function() defaultRemoteConfigHosts = sshConfigHosts;

/// This machine's WSL distributions to pick from (none off Windows);
/// replaceable under test.
Future<List<String>> Function() defaultWslHosts = wslHosts;

/// Parsed summary of one concrete `Host` block in `~/.ssh/config`, used to
/// display real target details without asking ssh to connect.
class SshConfigHostInfo {
  const SshConfigHostInfo({
    this.hostName,
    this.user,
    this.port,
    this.proxyJump,
    this.identityFile,
  });

  final String? hostName;
  final String? user;
  final String? port;
  final String? proxyJump;
  final String? identityFile;

  /// `user@hostName[:port]` when at least [hostName] or [user] is set.
  String? get formattedAddress {
    final host = hostName;
    if (host == null && user == null) return null;
    final base = host ?? '';
    final withUser = user != null && user!.isNotEmpty
        ? (base.isEmpty ? user! : '$user@$base')
        : base;
    if (withUser.isEmpty) return null;
    if (port != null && port!.isNotEmpty && port != '22') {
      return '$withUser:$port';
    }
    return withUser;
  }
}

/// Path to `~/.ssh/config` when it exists on disk, else null.
String? sshConfigFilePath() {
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home == null || home.isEmpty) return null;
  final file = p.join(home, '.ssh', 'config');
  return File(file).existsSync() ? file : null;
}

/// Reads basic `HostName` / `User` / `Port` / `ProxyJump` / `IdentityFile`
/// metadata for concrete `Host` entries in `~/.ssh/config` (and its includes).
Map<String, SshConfigHostInfo> readSshConfigDetails({String? home}) {
  home ??= Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home == null || home.isEmpty) return const {};
  final dir = p.join(home, '.ssh');
  final map = <String, _MutableConfigInfo>{};
  _readConfigDetailsIn(p.join(dir, 'config'), dir, {}, 0, map);
  return {
    for (final entry in map.entries)
      entry.key: SshConfigHostInfo(
        hostName: entry.value.hostName,
        user: entry.value.user,
        port: entry.value.port,
        proxyJump: entry.value.proxyJump,
        identityFile: entry.value.identityFile,
      ),
  };
}

class _MutableConfigInfo {
  String? hostName;
  String? user;
  String? port;
  String? proxyJump;
  String? identityFile;
}

void _readConfigDetailsIn(
  String path,
  String sshDir,
  Set<String> seen,
  int depth,
  Map<String, _MutableConfigInfo> out,
) {
  if (depth > 8 || !seen.add(path)) return;
  final String text;
  try {
    text = File(path).readAsStringSync();
  } on FileSystemException {
    return;
  }
  var active = const <String>[];
  for (final (keyword, values) in sshConfigLines(text)) {
    if (keyword == 'host') {
      active = values.where(isConcreteHost).toList();
      for (final h in active) {
        out.putIfAbsent(h, _MutableConfigInfo.new);
      }
    } else if (keyword == 'include') {
      for (final pattern in values) {
        final expanded = pattern.startsWith('~/')
            ? p.join(p.dirname(sshDir), pattern.substring(2))
            : p.isAbsolute(pattern)
            ? pattern
            : p.join(sshDir, pattern);
        final name = p.basename(expanded);
        final files = <String>[];
        if (!name.contains(RegExp(r'[*?]'))) {
          files.add(expanded);
        } else {
          final regExp = RegExp(
            '^${RegExp.escape(name).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
          );
          try {
            for (final entity in Directory(p.dirname(expanded)).listSync()) {
              if (entity is File && regExp.hasMatch(p.basename(entity.path))) {
                files.add(entity.path);
              }
            }
            files.sort();
          } on FileSystemException {
            // Ignore unreadable include directories.
          }
        }
        for (final file in files) {
          _readConfigDetailsIn(file, sshDir, seen, depth + 1, out);
        }
      }
    } else if (active.isNotEmpty && values.isNotEmpty) {
      final first = values.first;
      for (final h in active) {
        final info = out[h]!;
        switch (keyword) {
          case 'hostname':
            info.hostName ??= first;
          case 'user':
            info.user ??= first;
          case 'port':
            info.port ??= first;
          case 'proxyjump':
            info.proxyJump ??= values.join(', ');
          case 'identityfile':
            info.identityFile ??= first;
        }
      }
    }
  }
}

/// One host listed in [RemoteHostPickRequest].
class RemoteHostEntry {
  const RemoteHostEntry({
    required this.host,
    required this.label,
    required this.address,
    this.icon,
    this.editable = false,
    this.server,
    this.configInfo,
    this.isConfig = false,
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

  /// Saved [SshServer] configuration when managed by BaoCode.
  final SshServer? server;

  /// Parsed details from `~/.ssh/config` when available.
  final SshConfigHostInfo? configInfo;

  /// True when this host originates from `~/.ssh/config`.
  final bool isConfig;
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
    this.refreshListenable,
    this.loadAdded,
    this.loadConfig,
    this.loadWsl,
    this.onSaveServer,
    this.onRemove,
    this.onDisconnect,
    this.onOpenConfig,
    this.coreOf,
    this.onCoreChanged,
    this.labelOf,
    this.hasPasswordOf,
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

  /// Legacy callback when the user chooses to add a new SSH server and
  /// [onSaveServer] is not wired for inline editing.
  final ValueChanged<String?>? onAdd;

  /// Legacy callback when the user edits an [RemoteHostEntry.editable] host
  /// and [onSaveServer] is not wired for inline editing.
  final ValueChanged<String>? onEdit;

  /// Optional listenable (e.g. `Workspace`) notifying when hosts change so
  /// the unified dialog refreshes in place.
  final Listenable? refreshListenable;
  final List<RemoteHostEntry> Function()? loadAdded;
  final List<RemoteHostEntry> Function()? loadConfig;
  final List<RemoteHostEntry> Function()? loadWsl;

  /// Saves an added/edited SSH server inline and returns its persisted host id.
  final Future<String?> Function(SshServerFormResult result)? onSaveServer;

  /// Removes a saved host inline; returns true when removed.
  final Future<bool> Function(String host)? onRemove;

  /// Disconnects an active SSH host connection inline.
  final Future<void> Function(String host)? onDisconnect;

  /// Opens `~/.ssh/config` in the user's editor.
  final VoidCallback? onOpenConfig;

  /// Reads / writes the preferred core for `~/.ssh/config` hosts inline.
  final SshCore Function(String host)? coreOf;
  final void Function(String host, SshCore core)? onCoreChanged;

  /// Resolves a host's display name (used for jump host choices).
  final String Function(String host)? labelOf;

  /// Checks whether [host] has a password stored in the system keychain.
  final Future<bool> Function(String host)? hasPasswordOf;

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
  final SshServer? Function(String host)? serverOf;
  final ValueChanged<String?>? onAdd;
  final ValueChanged<String>? onEdit;
  final Listenable? refreshListenable;
  final Future<String?> Function(SshServerFormResult result)? onSaveServer;
  final Future<bool> Function(String host)? onRemove;
  final Future<void> Function(String host)? onDisconnect;
  final VoidCallback? onOpenConfig;
  final SshCore Function(String host)? coreOf;
  final void Function(String host, SshCore core)? onCoreChanged;
  final Future<bool> Function(String host)? hasPasswordOf;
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
    final details = known.isEmpty || _configHosts != sshConfigHosts
        ? const <String, SshConfigHostInfo>{}
        : readSshConfigDetails();

    RemoteHostEntry entryFor(
      String host, {
      required bool editable,
      required bool isConfig,
    }) {
      final server = serverOf?.call(host);
      final configInfo = details[host];
      final label = labelOf?.call(host) ?? RemoteLocation.hostName(host);
      final rawAddress = addressOf?.call(host) ?? RemoteLocation.hostName(host);
      final address = rawAddress == label && configInfo?.formattedAddress != null
          ? configInfo!.formattedAddress!
          : rawAddress;
      return RemoteHostEntry(
        host: host,
        label: label,
        address: address,
        icon: iconOf?.call(host),
        editable: editable,
        server: server,
        configInfo: configInfo,
        isConfig: isConfig,
      );
    }

    List<RemoteHostEntry> buildAdded() {
      final currentAdded = [...(addedHosts?.call() ?? added)];
      return [
        for (final host in currentAdded)
          // Those of ~/.ssh/config are edited there; WSL's are not servers.
          entryFor(
            host,
            editable: !known.contains(host) && !RemoteLocation.isWsl(host),
            isConfig: known.contains(host),
          ),
      ];
    }

    List<RemoteHostEntry> buildConfig() {
      final currentAdded = {...(addedHosts?.call() ?? added)};
      return [
        for (final host in known)
          if (!currentAdded.contains(host))
            entryFor(host, editable: false, isConfig: true),
      ];
    }

    List<RemoteHostEntry> buildWsl() {
      final currentAdded = {...(addedHosts?.call() ?? added)};
      return [
        for (final host in wsl)
          if (!currentAdded.contains(host))
            entryFor(host, editable: false, isConfig: false),
      ];
    }

    final initialAdded = buildAdded();
    final initialConfig = buildConfig();
    final initialWsl = buildWsl();

    show(
      RemoteHostPickRequest(
        title: title,
        subtitle: subtitle,
        placeholder: placeholder,
        added: initialAdded,
        config: initialConfig,
        wsl: initialWsl,
        knownHosts: {
          ...known,
          for (final e in initialAdded) e.host,
          ...wsl,
        },
        hosts: hosts,
        onPick: onPick,
        onAdd: onAdd,
        onEdit: onEdit,
        refreshListenable: refreshListenable,
        loadAdded: addedHosts != null ? buildAdded : null,
        loadConfig: addedHosts != null ? buildConfig : null,
        loadWsl: addedHosts != null ? buildWsl : null,
        onSaveServer: onSaveServer,
        onRemove: onRemove,
        onDisconnect: onDisconnect,
        onOpenConfig: onOpenConfig,
        coreOf: coreOf,
        onCoreChanged: onCoreChanged,
        labelOf: labelOf,
        hasPasswordOf: hasPasswordOf,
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
