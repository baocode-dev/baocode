import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_iroh/bao_iroh.dart';

import 'connection.dart';
import 'identity.dart';
import 'node.dart';
import 'pairing.dart';
import 'public_address.dart';

/// Looks up a hostname to its IP addresses (defaults to [InternetAddress.lookup]).
typedef HostLookup = Future<List<InternetAddress>> Function(
  String host, {
  InternetAddressType type,
});

/// Resolves any domain entries (`domain:port`) in [addrs] to literal socket
/// addresses (`ip:port` / `[ipv6]:port`) using OS DNS ([lookupHost]).
///
/// Pure literal IP lists return immediately without invoking [lookupHost].
/// When domains are present, lookups run concurrently with a bounded budget
/// (`min(2s, timeout ~/ 3)` if other paths exist; `min(4s, timeout ~/ 2)` if
/// domains are the only path), stripping IPv6 `%zone` suffixes so Rust's
/// `SocketAddr` parser accepts them.
Future<List<String>> resolveDialAddrs(
  List<String> addrs, {
  required bool hasRelays,
  required Duration timeout,
  HostLookup lookupHost = InternetAddress.lookup,
}) async {
  final parsed = [for (final addr in addrs) PublicAddress.parseWithPort(addr)];
  final domains = <String>{
    for (final entry in parsed)
      if (entry != null && !entry.isIp) entry.host,
  };
  if (domains.isEmpty) return addrs;

  final hasLiteralIp = parsed.any((entry) => entry != null && entry.isIp);
  final hasOtherPath = hasRelays || hasLiteralIp;
  final cap = hasOtherPath
      ? const Duration(seconds: 2)
      : const Duration(seconds: 4);
  final share = hasOtherPath ? timeout ~/ 3 : timeout ~/ 2;
  var budget = share < cap ? share : cap;
  if (budget < const Duration(milliseconds: 1)) {
    budget = const Duration(milliseconds: 1);
  }

  final resolvedByHost = <String, List<InternetAddress>>{};
  await Future.wait([
    for (final host in domains)
      () async {
        try {
          resolvedByHost[host] = await lookupHost(
            host,
            type: InternetAddressType.any,
          ).timeout(budget);
        } on Object {
          resolvedByHost[host] = const [];
        }
      }(),
  ]);

  final out = <String>{};
  for (var i = 0; i < addrs.length; i++) {
    final entry = parsed[i];
    if (entry == null) continue;
    if (entry.isIp) {
      out.add(entry.toString());
      continue;
    }
    final port = entry.port!;
    for (final ip in resolvedByHost[entry.host] ?? const <InternetAddress>[]) {
      final raw = ip.address;
      final zone = raw.indexOf('%');
      final clean = zone == -1 ? raw : raw.substring(0, zone);
      if (clean.isEmpty) continue;
      final formatted =
          ip.type == InternetAddressType.IPv6 || clean.contains(':')
          ? '[$clean]:$port'
          : '$clean:$port';
      out.add(formatted);
    }
  }
  return out.toList();
}

/// The link's ALPN: what both ends speak.
const linkAlpn = 'baocode/link/2';

/// A [LinkNode] over iroh: QUIC, straight to the other end when the
/// network lets it, through a relay when not.
class IrohLinkNode implements LinkNode {
  IrohLinkNode._(this._endpoint, this._lookupHost);

  /// iroh's warnings and errors, forwarded from native code (deduplicated
  /// once a minute per distinct line).
  static void Function(String line)? get onLog => Iroh.onLog;
  static set onLog(void Function(String line)? listener) {
    Iroh.onLog = listener;
  }

  /// Binds as [identity], keeping to [relays]. [port], the UDP port wanted
  /// (another if it is taken, unless [strictPort]); [accept], to take
  /// connections. [direct] false: through relays only (under test).
  /// [portmap] false: disables automatic UPnP / NAT-PMP / PCP port mapping.
  /// [externalAddrs]: static external socket addresses (`ip:port`, `[ip6]:port`)
  /// advertised directly by the endpoint.
  static Future<IrohLinkNode> bind({
    required LinkIdentity identity,
    required List<String> relays,
    int port = 0,
    bool strictPort = false,
    bool accept = false,
    bool direct = true,
    bool portmap = true,
    List<String> externalAddrs = const [],
    HostLookup lookupHost = InternetAddress.lookup,
  }) async => IrohLinkNode._(
    await IrohEndpoint.bind(
      secret: identity.privateKey,
      alpn: linkAlpn,
      relays: relays,
      port: port,
      strictPort: strictPort,
      accept: accept,
      ip: direct,
      portmap: portmap,
      externalAddrs: externalAddrs,
    ),
    lookupHost,
  );

  final IrohEndpoint _endpoint;
  final HostLookup _lookupHost;

  @override
  String get id => _endpoint.id;

  @override
  late final Stream<LinkConnection> incoming = _endpoint.incoming.map(
    IrohLinkConnection._,
  );

  @override
  Future<LinkConnection> connect(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final watch = Stopwatch()..start();
    final addrs = await resolveDialAddrs(
      address.addrs,
      hasRelays: address.relays.isNotEmpty,
      timeout: timeout,
      lookupHost: _lookupHost,
    );
    if (addrs.isEmpty && address.relays.isEmpty) {
      throw const LinkClosedException('nowhere to reach it');
    }
    final remaining = timeout - watch.elapsed;
    final connectTimeout = remaining > const Duration(milliseconds: 1)
        ? remaining
        : const Duration(milliseconds: 1);
    try {
      return IrohLinkConnection._(
        await _endpoint.connect(
          IrohAddr(address.id, relays: address.relays, addrs: addrs),
          timeout: connectTimeout,
        ),
      );
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    }
  }

  @override
  Future<LinkNodeInfo> info() async => _info(await _endpoint.info());

  @override
  late final Stream<LinkNodeInfo> changes = _endpoint
      .watch()
      .map(_info)
      .asBroadcastStream();

  static LinkNodeInfo _info(IrohEndpointInfo info) => LinkNodeInfo(
    id: info.id,
    addrs: info.addrs,
    relays: info.relays,
    home: [
      for (final status in info.home)
        LinkRelayStatus(
          status.url,
          connected: status.connected,
          error: status.error,
          denied: status.denied,
        ),
    ],
    port: [
      for (final socket in info.bound)
        ?int.tryParse(socket.substring(socket.lastIndexOf(':') + 1)),
    ].firstOrNull,
  );

  @override
  void networkChanged() => _endpoint.networkChanged();

  @override
  Future<void> close() => _endpoint.close();
}

class IrohLinkConnection implements LinkConnection {
  IrohLinkConnection._(this._connection);

  final IrohConnection _connection;

  @override
  String get remote => _connection.remote;

  @override
  Future<LinkStream> open() async {
    try {
      return _IrohLinkStream(await _connection.open());
    } on Object catch (error) {
      throw LinkClosedException('$error');
    }
  }

  @override
  late final Stream<LinkStream> incoming = _connection.incoming.map(
    _IrohLinkStream.new,
  );

  @override
  Future<String> get closed => _connection.closed;

  @override
  bool get isClosed => _connection.isClosed;

  @override
  Future<LinkPath> path() async {
    try {
      return _path(await _connection.info());
    } on Object {
      return LinkPath.none;
    }
  }

  @override
  Stream<LinkPath> get paths async* {
    LinkPath? last;
    await for (final info in _connection.watch()) {
      final path = _path(info);
      if (path != last) yield last = path;
    }
  }

  static LinkPath _path(IrohPathInfo info) => switch (info.selected) {
    null => LinkPath.none,
    final IrohPath path when path.isRelay => LinkPath(
      LinkPathKind.relay,
      rtt: path.rtt,
      relay: path.addr,
    ),
    final IrohPath path => LinkPath(
      isLanAddress(path.addr) ? LinkPathKind.lan : LinkPathKind.direct,
      rtt: path.rtt,
      addr: path.addr,
    ),
  };

  @override
  void close([int code = 0]) {
    if (!_connection.isClosed) _connection.close(code);
  }
}

class _IrohLinkStream implements LinkStream {
  _IrohLinkStream(this._stream);

  final IrohStream _stream;
  bool _received = false;
  bool _sent = false;

  @override
  late final Stream<Uint8List> messages = _stream.messages
      .handleError((Object error) {
        _received = true;
        _releaseIfDone();
        throw LinkClosedException(switch (error) {
          IrohClosedException(:final reason) => reason,
          _ => '$error',
        });
      })
      .transform(
        StreamTransformer.fromHandlers(
          handleDone: (sink) {
            _received = true;
            _releaseIfDone();
            sink.close();
          },
        ),
      );

  @override
  Future<void> send(Uint8List message) async {
    try {
      await _stream.send(message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    }
  }

  @override
  Future<void> sendRaw(Uint8List message) async {
    try {
      await _stream.sendRaw(message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    }
  }

  @override
  Future<void> finish() async {
    await _stream.finish();
    _sent = true;
    _releaseIfDone();
  }

  @override
  void reset() {
    _stream
      ..reset()
      ..release();
  }

  /// Both ways done: the native side let go of.
  void _releaseIfDone() {
    if (_received && _sent) _stream.release();
  }
}
