import 'package:bao_remote/client.dart' show RemoteTarget, SshTarget;
import 'package:path/path.dart' as p;

import '../ide/host_paths.dart';

/// Where a project is: a folder of this machine (its path), a host reached
/// over SSH (`ssh://<host>/<absolute path>`, where `<host>` is an alias of
/// `~/.ssh/config`, `user@host[:port]`, or `wsl+<distribution>`), or a host
/// reached over a peer link (`peer://<peerId>/<absolute path>`, keyed as
/// `peer:<peerId>`).
///
/// The location names the project in the app (the sidebar, what is kept
/// between runs); the services of its host take the path.
///
/// A Windows host's paths are its own (`C:\Users\me\app`), spelled with
/// slashes in a location (`ssh://<host>/C:/Users/me/app` or
/// `peer://<peerId>/C:/Users/me/app`): a path tells by its drive which host's
/// it is ([pathsFor]).
abstract final class RemoteLocation {
  static const scheme = 'ssh://';
  static const peerScheme = 'peer://';
  static const peerPrefix = RemoteTarget.peerPrefix;

  /// Whether [location] is on another machine (SSH, WSL, or peer link).
  static bool isRemote(String location) =>
      location.startsWith(scheme) || location.startsWith(peerScheme);

  /// Whether [location] uses the `peer://` scheme.
  static bool isPeerLocation(String location) =>
      location.startsWith(peerScheme);

  /// Whether [hostOrLocation] names a peer-link host (`peer:<peerId>` or
  /// `peer://<peerId>/...`).
  static bool isPeer(String hostOrLocation) =>
      hostOrLocation.startsWith(peerPrefix) ||
      hostOrLocation.startsWith(peerScheme);

  /// The peer ID of a `peer://<peerId>/...` location or `peer:<peerId>` host;
  /// null otherwise.
  static String? peerIdOf(String hostOrLocation) {
    if (hostOrLocation.startsWith(peerScheme)) {
      final rest = hostOrLocation.substring(peerScheme.length);
      final slash = rest.indexOf('/');
      final id = slash < 0 ? rest : rest.substring(0, slash);
      return id.isEmpty ? null : id;
    }
    return RemoteTarget.peerIdOf(hostOrLocation);
  }

  /// [location]'s host key (`<host>`, `wsl+<distro>`, or `peer:<peerId>`);
  /// null for this machine.
  static String? hostOf(String location) {
    if (location.startsWith(peerScheme)) {
      final id = peerIdOf(location);
      return id == null ? null : RemoteTarget.peerHost(id);
    }
    if (!location.startsWith(scheme)) return null;
    final rest = location.substring(scheme.length);
    final slash = rest.indexOf('/');
    return slash < 0 ? rest : rest.substring(0, slash);
  }

  /// [location]'s path on its host: itself for a local one.
  static String pathOf(String location) {
    final prefix = location.startsWith(peerScheme)
        ? peerScheme
        : location.startsWith(scheme)
        ? scheme
        : null;
    if (prefix == null) return location;
    final rest = location.substring(prefix.length);
    final slash = rest.indexOf('/');
    if (slash < 0) return '/';
    final path = rest.substring(slash);
    if (_windowsInLocation.hasMatch(path)) {
      final drive = path.substring(1);
      return p.windows.normalize(drive.length == 2 ? '$drive\\' : drive);
    }
    return p.posix.normalize(path);
  }

  /// The location of [path] on [host]; [path] itself for none.
  ///
  /// Passing a `peer:<peerId>` host produces `peer://<peerId>/<path>`.
  static String of(String? host, String path) {
    if (host == null) return path;
    final peerId = RemoteTarget.peerIdOf(host);
    final prefix = peerId != null ? '$peerScheme$peerId' : '$scheme$host';
    return isWindowsPath(path)
        ? '$prefix/${p.windows.normalize(path).replaceAll('\\', '/')}'
        : '$prefix${p.posix.normalize(path)}';
  }

  /// How paths are spelled where [location] is: a remote host's own
  /// (POSIX on Linux and macOS, Windows' on Windows), this machine's own
  /// otherwise.
  static p.Context pathsOf(String location) =>
      isRemote(location) ? pathsFor(pathOf(location)) : p.context;

  /// How [path], a remote host's, is spelled (see [hostPathsFor]).
  static p.Context pathsFor(String path) => hostPathsFor(path);
  static final _windowsInLocation = RegExp(r'^/[A-Za-z]:(/|$)');

  /// What the sidebar and titles show of [location]: its folder's name.
  static String nameOf(String location) {
    final name = pathsOf(location).basename(pathOf(location));
    return name.isEmpty ? location : name;
  }

  /// Whether [host] is a WSL distribution of this machine.
  static bool isWsl(String host) => host.startsWith(SshTarget.wslPrefix);

  /// How [host] is reached, as titles and the status bar say it: `WSL`,
  /// `Peer`, or `SSH`.
  static String reachedBy(String host) => isWsl(host)
      ? 'WSL'
      : isPeer(host)
      ? 'Peer'
      : 'SSH';

  /// What [host] is called when the user has not named it: a WSL
  /// distribution by its name, a peer host by its peer ID, any other as
  /// given.
  static String hostName(String host) => isWsl(host)
      ? host.substring(SshTarget.wslPrefix.length)
      : peerIdOf(host) ?? host;
}
