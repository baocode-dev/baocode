import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_iroh/bao_iroh.dart';
import 'package:bao_proto/bao_proto.dart';

import 'connection.dart';
import 'identity.dart';
import 'node.dart';
import 'pairing.dart';
import 'public_address.dart';
import 'v3/iroh_v3_transport.dart';
import 'v3/v3_handshake.dart';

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

/// The legacy link v2 ALPN.
const linkAlpn = 'baocode/link/2';

/// Protocol v3 ALPN (`baocode/v3`).
const linkV3Alpn = alpnV3;

/// Default dual-ALPN offer list preferring Protocol v3 with seamless fallback
/// to legacy `baocode/link/2`.
const linkDualAlpns = [alpnV3, linkAlpn];

/// Result of dual-ALPN negotiation on an [IrohLinkNode].
sealed class NegotiatedLinkConnection {
  const NegotiatedLinkConnection();

  String get remote;
  String get negotiatedAlpn;
  bool get isV3;
  void close([int code = 0]);
}

/// Negotiated `baocode/v3` connection backed by [IrohV3Connection].
final class NegotiatedV3Connection extends NegotiatedLinkConnection {
  const NegotiatedV3Connection(this.connection);

  final IrohV3Connection connection;

  @override
  String get remote => connection.remote;

  @override
  String get negotiatedAlpn => connection.negotiatedAlpn;

  @override
  bool get isV3 => true;

  @override
  void close([int code = 0]) => connection.close(code);
}

/// Negotiated legacy `baocode/link/2` fallback connection.
final class NegotiatedV2Connection extends NegotiatedLinkConnection {
  const NegotiatedV2Connection(this.connection);

  final IrohLinkConnection connection;

  @override
  String get remote => connection.remote;

  @override
  String get negotiatedAlpn => linkAlpn;

  @override
  bool get isV3 => false;

  @override
  void close([int code = 0]) => connection.close(code);
}

/// A [LinkNode] over iroh: QUIC, straight to the other end when the
/// network lets it, through a relay when not.
///
/// Supports both legacy `baocode/link/2` and dual-ALPN
/// `['baocode/v3', 'baocode/link/2']` operation with TLS 0-RTT and automatic
/// downgrade via [V3AlpnNegotiator].
class IrohLinkNode implements LinkNode {
  IrohLinkNode._(
    this._endpoint,
    this._lookupHost, {
    required this.supportsV3,
    required this._alpnNegotiator,
  });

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
  ///
  /// Defaults to legacy [linkAlpn] so existing v2 callers remain unchanged;
  /// pass `alpns: linkDualAlpns` (or use [bindDual]) to enable dual-ALPN
  /// `['baocode/v3', 'baocode/link/2']`.
  static Future<IrohLinkNode> bind({
    required LinkIdentity identity,
    required List<String> relays,
    String alpn = linkAlpn,
    List<String>? alpns,
    bool enable0Rtt = false,
    String? sessionCachePath,
    bool holdOpen = true,
    int port = 0,
    bool strictPort = false,
    bool accept = false,
    bool direct = true,
    bool portmap = true,
    String? proxyUrl,
    List<String> externalAddrs = const [],
    List<String> allowedDirectAddrs = const [],
    V3AlpnNegotiator? alpnNegotiator,
    HostLookup lookupHost = InternetAddress.lookup,
  }) async {
    final effectiveSupportsV3 =
        alpn == linkV3Alpn || (alpns?.contains(linkV3Alpn) ?? false);
    final endpoint = await IrohEndpoint.bind(
      secret: identity.privateKey,
      alpn: alpn,
      alpns: alpns,
      proxyUrl: proxyUrl,
      enable0Rtt: enable0Rtt,
      sessionCachePath: sessionCachePath,
      holdOpen: holdOpen,
      relays: relays,
      port: port,
      strictPort: strictPort,
      accept: accept,
      ip: direct,
      portmap: portmap,
      externalAddrs: externalAddrs,
      allowedDirectAddrs: allowedDirectAddrs,
    );
    return IrohLinkNode._(
      endpoint,
      lookupHost,
      supportsV3: effectiveSupportsV3,
      alpnNegotiator: alpnNegotiator ?? V3AlpnNegotiator(),
    );
  }

  /// Convenience binder enabling dual-ALPN `['baocode/v3', 'baocode/link/2']`
  /// and TLS 0-RTT ticket acceptance.
  static Future<IrohLinkNode> bindDual({
    required LinkIdentity identity,
    required List<String> relays,
    bool enable0Rtt = true,
    String? sessionCachePath,
    bool holdOpen = true,
    int port = 0,
    bool strictPort = false,
    bool accept = true,
    bool direct = true,
    bool portmap = true,
    String? proxyUrl,
    List<String> externalAddrs = const [],
    List<String> allowedDirectAddrs = const [],
    V3AlpnNegotiator? alpnNegotiator,
    HostLookup lookupHost = InternetAddress.lookup,
  }) => bind(
    identity: identity,
    relays: relays,
    alpn: linkV3Alpn,
    alpns: linkDualAlpns,
    enable0Rtt: enable0Rtt,
    sessionCachePath: sessionCachePath,
    holdOpen: holdOpen,
    port: port,
    strictPort: strictPort,
    accept: accept,
    direct: direct,
    portmap: portmap,
    proxyUrl: proxyUrl,
    externalAddrs: externalAddrs,
    allowedDirectAddrs: allowedDirectAddrs,
    alpnNegotiator: alpnNegotiator,
    lookupHost: lookupHost,
  );

  final IrohEndpoint _endpoint;
  final HostLookup _lookupHost;
  final V3AlpnNegotiator _alpnNegotiator;

  /// Whether this endpoint is configured to speak `baocode/v3`.
  final bool supportsV3;

  /// Underlying native [IrohEndpoint].
  IrohEndpoint get endpoint => _endpoint;

  /// Dual-ALPN downgrade and TTL recovery cache used by [connectNegotiated].
  V3AlpnNegotiator get alpnNegotiator => _alpnNegotiator;

  @override
  String get id => _endpoint.id;

  @override
  late final Stream<LinkConnection> incoming = _endpoint.incoming.map(
    IrohLinkConnection._,
  );

  /// Accepts inbound connections classified by the TLS-negotiated ALPN
  /// (`baocode/v3` -> [NegotiatedV3Connection], `baocode/link/2` ->
  /// [NegotiatedV2Connection]). Shares the single underlying accept queue with
  /// [incoming]; do not listen to both on the same node.
  late final Stream<NegotiatedLinkConnection> incomingNegotiated = _endpoint
      .incoming
      .map(
        (connection) => connection.isV3
            ? NegotiatedV3Connection(IrohV3Connection(connection))
            : NegotiatedV2Connection(IrohLinkConnection._(connection)),
      );

  Future<(IrohAddr, Duration)> _resolveAddr(
    LinkAddress address,
    Duration timeout,
  ) async {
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
    return (
      IrohAddr(address.id, relays: address.relays, addrs: addrs),
      connectTimeout,
    );
  }

  @override
  Future<LinkConnection> connect(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final (irohAddr, connectTimeout) = await _resolveAddr(address, timeout);
    try {
      return IrohLinkConnection._(
        await _endpoint.connect(
          irohAddr,
          alpn: linkAlpn,
          timeout: connectTimeout,
        ),
      );
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    }
  }

  /// Dials [address] directly using `baocode/v3`.
  Future<IrohV3Connection> connectV3(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final (irohAddr, connectTimeout) = await _resolveAddr(address, timeout);
    try {
      final raw = await _endpoint.connect(
        irohAddr,
        alpn: linkV3Alpn,
        timeout: connectTimeout,
      );
      if (!raw.isV3) {
        raw.close();
        throw LinkClosedException(
          'Peer negotiated unexpected ALPN: ${raw.alpn}',
        );
      }
      _alpnNegotiator.recordNegotiated(address.id, raw.alpn);
      return IrohV3Connection(raw);
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    }
  }

  /// Dials [address] attempting TLS 0-RTT on `baocode/v3`, sending an initial
  /// 1-byte `StreamKind` prefix frame (or caller-supplied [initialPayload])
  /// inside the 0-RTT flight when a cached TLS ticket is available.
  Future<(IrohV3Connection, IrohV3FramedStream?)> connect0RttV3(
    LinkAddress address, {
    StreamKind initialKind = StreamKind.STREAM_KIND_CONTROL,
    QuicPriority initialPriority = QuicPriority.QUIC_PRIORITY_CRITICAL,
    List<int>? initialPayload,
    int initialFlags = IrohFrameV3Flags.rawPayload,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final (irohAddr, connectTimeout) = await _resolveAddr(address, timeout);
    final payload = initialPayload ?? Uint8List.fromList([initialKind.value]);
    try {
      final (rawConn, rawStream) = await _endpoint.connect0RttV3(
        irohAddr,
        alpn: linkV3Alpn,
        initialV3Payload: payload,
        initialV3Flags: initialFlags,
        timeout: connectTimeout,
      );
      _alpnNegotiator.recordNegotiated(address.id, rawConn.alpn);
      final v3Conn = IrohV3Connection(rawConn);
      final v3Stream = rawStream == null
          ? null
          : v3Conn.wrapInitial0RttFramed(rawStream, priority: initialPriority);
      return (v3Conn, v3Stream);
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    }
  }

  /// Dials [address] using dual-ALPN negotiation (`['baocode/v3',
  /// 'baocode/link/2']`), automatically downgrading to `baocode/link/2` when
  /// the remote peer does not support Protocol v3 and caching the fallback TTL.
  Future<NegotiatedLinkConnection> connectNegotiated(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
    bool use0Rtt = false,
  }) async {
    final (irohAddr, connectTimeout) = await _resolveAddr(address, timeout);
    final dialWatch = Stopwatch()..start();
    final attemptedAlpns = <String>{};
    Object? overallLastError;
    IrohConnection? accepted;

    final AlpnNegotiationResult result;
    try {
      result = await _alpnNegotiator.negotiate(address.id, (offered) async {
        Object? lastError;
        for (final alpn in offered) {
          if (attemptedAlpns.contains(alpn)) continue;
          final remaining = connectTimeout - dialWatch.elapsed;
          if (remaining <= Duration.zero) {
            throw overallLastError ??
                lastError ??
                const LinkClosedException('negotiation timed out');
          }
          attemptedAlpns.add(alpn);
          try {
            final conn = (use0Rtt && alpn == linkV3Alpn)
                ? await _endpoint.connect0Rtt(
                    irohAddr,
                    alpn: alpn,
                    timeout: remaining,
                  )
                : await _endpoint.connect(
                    irohAddr,
                    alpn: alpn,
                    timeout: remaining,
                  );
            accepted = conn;
            return conn.alpn.isEmpty ? alpn : conn.alpn;
          } on Object catch (error) {
            lastError = error;
            overallLastError = error;
          }
        }
        if (lastError != null) throw lastError;
        if (overallLastError != null) throw overallLastError!;
        throw const LinkClosedException('no ALPN succeeded');
      });
    } on IrohException catch (error) {
      throw LinkClosedException(error.message);
    } on IrohClosedException catch (error) {
      throw LinkClosedException(error.reason);
    }

    final conn = accepted;
    if (conn == null) {
      throw const LinkClosedException('ALPN negotiation returned no link');
    }
    if (result.isV3 && conn.isV3) {
      return NegotiatedV3Connection(IrohV3Connection(conn));
    }
    if (result.isV2 || conn.alpn == linkAlpn) {
      return NegotiatedV2Connection(IrohLinkConnection._(conn));
    }
    conn.close();
    throw LinkClosedException(
      'Incompatible ALPN negotiated: ${result.negotiatedAlpn}',
    );
  }

  /// Forces native path re-evaluation, clears stale blackhole penalties, and
  /// refreshes relays immediately even when the OS IP address looks unchanged.
  Future<IrohForceNetworkChangeResult> forceNetworkChange() =>
      _endpoint.forceNetworkChange();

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
  String? _confirmedRemote;

  /// Underlying native [IrohConnection] (e.g. for post-auth `setHoldOpen`).
  IrohConnection get rawConnection => _connection;

  /// Records the verified remote device ID exactly once after TLS handshake
  /// confirmation when an inbound connection arrived with an empty
  /// pre-confirmation ID.
  void setConfirmedRemote(String remoteId) {
    if (remoteId.isNotEmpty &&
        _confirmedRemote == null &&
        _connection.remote.isEmpty) {
      _confirmedRemote = remoteId;
    }
  }

  @override
  String get remote => _confirmedRemote ?? _connection.remote;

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
