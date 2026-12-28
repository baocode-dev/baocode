import 'package:bao_link/bao_link.dart';

import 'link_platform_stub.dart'
    if (dart.library.io) 'link_platform_io.dart'
    as platform;

/// Optional capability implemented by platforms that refresh Git branches
/// asynchronously in the background and want connected bridges notified once
/// a branch value becomes available or changes.
abstract interface class LinkBranchUpdates {
  set onBranchUpdated(void Function()? callback);
}

/// Optional capability implemented by platforms whose proxy configuration
/// changes at runtime and should trigger a gentle endpoint rebind.
abstract interface class LinkProxyUpdates {
  set onProxyChanged(void Function()? callback);
}

/// Optional capability implemented by inbound transport connections that keep
/// NAT `hold_open` keepalive probes disabled until peer authentication
/// succeeds.
abstract interface class LinkConnectionHoldOpen {
  void setHoldOpen(bool enabled);
}

/// Optional capability implemented by dual-ALPN iroh nodes that can force
/// immediate path re-evaluation even when the OS IP address looks unchanged.
abstract interface class LinkForceNetworkChange {
  Future<void> forceNetworkChange();
}

/// This desktop made known on the LAN, until stopped.
abstract interface class LinkAdvertising {
  Future<void> stop();
}

/// What the link needs of the machine: its node on the network, a way to
/// be found on the LAN, a file to keep its key and the phones paired in,
/// and what it is. None on the web.
abstract interface class LinkPlatform {
  /// This machine's; null on the web.
  static LinkPlatform? current() => platform.currentLinkPlatform();

  /// `state/mobile.json` as kept; empty the first time.
  Future<Map<String, Object?>> read();

  /// Kept readable only by the user: it holds the desktop's private key.
  Future<void> write(Map<String, Object?> json);

  /// This desktop on the network as [identity], keeping to [relays],
  /// taking the phones' connections; on [port] (UDP) if it is free, or
  /// only on it when [strictPort]. [portmap] enables automatic UPnP /
  /// NAT-PMP / PCP port mapping; [externalAddrs] advertises static public
  /// socket addresses on the endpoint.
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  });

  /// Makes this desktop known on the LAN as [advert] (DNS-SD, see
  /// [LinkDiscovery]); null where it cannot be.
  Future<LinkAdvertising?> advertise(LinkAdvert advert);

  /// This machine, as phones list it (its relays and addresses left out).
  Future<DeviceInfo> device();

  /// The Git branch checked out in [folder], if it is a repository.
  String? branchOf(String folder);

  /// [body] sent to [url] as JSON (a push to the phones): the answer's
  /// status, and its JSON if it has any. Throws when it is not reached.
  Future<(int, Object?)> postJson(Uri url, Map<String, Object?> body);

  /// Whether the relay at [url] answers now (its `/ping`), for one listed
  /// before the one kept to to be gone back to.
  Future<bool> probeRelay(String url);
}
