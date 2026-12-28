import 'dart:async';

import '../protocol.dart';
import 'remote_client.dart';

/// Shared host-prefix conventions across SSH, WSL, and peer-link targets.
abstract final class RemoteTarget {
  /// Prefix naming a WSL distribution reached via `wsl.exe` (`wsl+<distro>`).
  static const wslPrefix = 'wsl+';

  /// Prefix naming a desktop/mobile peer host reached over a peer link
  /// (`peer:<peerId>`).
  static const peerPrefix = 'peer:';

  /// Returns whether [host] names a WSL distribution.
  static bool isWsl(String host) => host.startsWith(wslPrefix);

  /// Returns whether [host] names a peer-link host (`peer:<peerId>`).
  static bool isPeer(String host) => host.startsWith(peerPrefix);

  /// Builds the host identifier for a peer with [peerId].
  static String peerHost(String peerId) => '$peerPrefix$peerId';

  /// Extracts the peer ID from a `peer:<peerId>` host identifier, or null.
  static String? peerIdOf(String host) {
    if (!host.startsWith(peerPrefix)) return null;
    final id = host.substring(peerPrefix.length);
    return id.isEmpty ? null : id;
  }
}

/// Transport-agnostic live connection to a remote host's `baocode-server`
/// session (SSH, WSL, or a peer link such as iroh).
///
/// Implementations own the underlying link lifecycle and automatic link
/// recovery while keeping [client] attached to the same remote session.
abstract interface class RemoteTransportConnection {
  /// Host identifier as registered in the app (e.g. `dev`, `wsl+Ubuntu`,
  /// `peer:<peerId>`).
  String get host;

  /// Typed RPC client bound to the remote session.
  RemoteClient get client;

  /// Metadata reported by the remote server during `initialize`.
  RemoteHello get hello;

  /// Completes once the remote session ends or can no longer be resumed.
  Future<void> get done;

  /// Whether the underlying transport link is currently up.
  bool get linked;

  /// Whether automatic reconnection paused pending user action (see
  /// [lastError]) until [retryNow].
  bool get stalled;

  /// Scheduled time of the next reconnect attempt while not [linked].
  DateTime? get retryAt;

  /// Most recent connection or link error, if any.
  Object? get lastError;

  /// Broadcast stream fired whenever [linked], [stalled], or [retryAt] changes.
  Stream<void> get changes;

  /// Recent diagnostic lines emitted by the transport or remote server.
  String get log;

  /// Transfers ownership of a replacement connection opened seamlessly on the
  /// same authenticated transport when the previous remote session was gone.
  RemoteTransportConnection? takeReplacement();

  /// Triggers an immediate reconnection attempt while not [linked].
  Future<void> retryNow();

  /// Ends the remote server (when linked) and tears down the transport link.
  Future<void> close();
}

/// Pluggable backend that connects a named remote host (such as `ssh`, `wsl+`,
/// or `peer:<peerId>`) to a [RemoteTransportConnection].
abstract class RemoteHostConnector {
  /// Returns whether this connector handles [host].
  bool supports(String host);

  /// Establishes a connection to [host], reporting progress text via
  /// [onProgress]. When [interactive] is false, implementations must avoid
  /// blocking on interactive user prompts.
  Future<RemoteTransportConnection> connect(
    String host, {
    void Function(String message)? onProgress,
    bool interactive = true,
  });

  /// Returns true when [error] is permanent and retrying automatically without
  /// user intervention would not succeed.
  bool isPermanentFailure(Object error) => false;
}
