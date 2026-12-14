import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:baocode/link/link_platform.dart';

/// The machine, in memory: its node is on [network], where phones' nodes
/// dial it; what it advertises is in [advertised].
class FakeLinkPlatform implements LinkPlatform {
  Map<String, Object?> kept = {};
  final network = MemoryLinkNetwork();

  /// The node bound last, while it is.
  MemoryLinkNode? node;

  /// What it was bound with last.
  List<String> boundRelays = const [];
  int boundPort = 0;
  bool boundStrictPort = false;
  bool boundPortmap = true;
  List<String> boundExternalAddrs = const [];
  int binds = 0;

  /// Advertised now, the latest last.
  final List<LinkAdvert> advertised = [];

  @override
  Future<Map<String, Object?>> read() async => kept;

  @override
  Future<void> write(Map<String, Object?> json) async => kept = json;

  @override
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  }) async {
    binds++;
    boundRelays = relays;
    boundPort = port;
    boundStrictPort = strictPort;
    boundPortmap = portmap;
    boundExternalAddrs = externalAddrs;
    return node = network.node(identity.id, relays: relays);
  }

  /// A phone on the same network, as [identity].
  MemoryLinkNode phone(LinkIdentity identity) => network.node(identity.id);

  @override
  Future<LinkAdvertising?> advertise(LinkAdvert advert) async {
    advertised.add(advert);
    return _Advertising(() => advertised.remove(advert));
  }

  @override
  Future<DeviceInfo> device() async =>
      const DeviceInfo(name: 'Test Mac', kind: 'mac', system: 'macOS 26.1');

  @override
  String? branchOf(String folder) => 'main';

  /// What was posted ([postJson]), the latest last; answered with
  /// [answer] (204 by default).
  final List<(Uri, Map<String, Object?>)> posted = [];
  (int, Object?) Function(Uri url, Map<String, Object?> body)? answer;

  @override
  Future<(int, Object?)> postJson(Uri url, Map<String, Object?> body) async {
    posted.add((url, body));
    return answer?.call(url, body) ?? (204, null);
  }

  /// The relays probed ([probeRelay]), the latest last; those in
  /// [network]'s [MemoryLinkNetwork.relaysDown] do not answer.
  final List<String> probed = [];

  @override
  Future<bool> probeRelay(String url) async {
    probed.add(url);
    return !network.relaysDown.contains(url);
  }
}

class _Advertising implements LinkAdvertising {
  _Advertising(this._stop);

  final void Function() _stop;

  @override
  Future<void> stop() async => _stop();
}
