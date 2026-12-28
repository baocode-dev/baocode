import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:bao_iroh/bao_iroh.dart';
import 'package:bao_link/bao_link_io.dart';
import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../network/network_proxy_io.dart';
import '../network/proxy_settings.dart';
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import 'link_platform.dart';

LinkPlatform? currentLinkPlatform() => IoLinkPlatform();

/// This machine's: an iroh node, the data folder's `state/mobile.json`.
class IoLinkPlatform
    implements LinkPlatform, LinkBranchUpdates, LinkProxyUpdates {
  /// The file at [path] instead, e.g. under test.
  IoLinkPlatform({
    this.path,
    this.onBranchUpdated,
    void Function()? onProxyChanged,
    NetworkProxy? proxy,
  }) : _proxy = proxy ?? NetworkProxy.instance {
    IrohLinkNode.onLog ??= (line) => appEvent('iroh', line);
    this.onProxyChanged = onProxyChanged;
  }

  final String? path;
  final NetworkProxy _proxy;

  @override
  void Function()? onBranchUpdated;

  void Function()? _onProxyChanged;
  bool _listeningProxy = false;
  int _proxyWatchGen = 0;
  List<String>? _boundRelays;
  String? _boundProxyUrl;

  @override
  set onProxyChanged(void Function()? callback) {
    _proxyWatchGen++;
    _onProxyChanged = callback;
    if (callback != null && !_listeningProxy) {
      _listeningProxy = true;
      _proxy.routeChanges.addListener(_handleProxyRouteChange);
    } else if (callback == null && _listeningProxy) {
      _listeningProxy = false;
      _proxy.routeChanges.removeListener(_handleProxyRouteChange);
    }
  }

  void _handleProxyRouteChange() {
    final relays = _boundRelays;
    if (relays == null || relays.isEmpty || _onProxyChanged == null) return;
    final gen = ++_proxyWatchGen;
    unawaited(() async {
      try {
        final route = await _proxy.resolve(
          maxAge: NetworkProxy.connectionMaxAge,
        );
        if (gen != _proxyWatchGen || _onProxyChanged == null) return;
        final activeRelays = _boundRelays;
        if (activeRelays == null || activeRelays.isEmpty) return;
        final nextProxy = resolveRelayProxyUrl(route, activeRelays);
        if (nextProxy == _boundProxyUrl) return;
        _boundProxyUrl = nextProxy;
        appEvent(
          'link',
          'proxy changed for relay (proxy=${nextProxy != null ? 'set' : 'direct'})',
        );
        _onProxyChanged?.call();
      } on Object catch (error) {
        appEvent('link', 'proxy route resolve failed: $error');
      }
    }());
  }

  /// Validates that [rawProxyUrl] uses an `http://` or `https://` scheme
  /// (the only proxy schemes accepted by `iroh-relay`), returning the trimmed
  /// URL or `null` otherwise.
  @visibleForTesting
  static String? sanitizeHttpProxyUrl(String? rawProxyUrl) {
    final trimmed = rawProxyUrl?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    return trimmed;
  }

  /// Resolves the HTTP(S) CONNECT proxy URL for [relays] using [route],
  /// honoring `NO_PROXY` and filtering out non-HTTP(S) schemes so `bao_iroh`
  /// never rejects unsupported proxy strings (such as `socks5://`).
  @visibleForTesting
  static String? resolveRelayProxyUrl(ProxyRoute route, List<String> relays) {
    if (relays.isEmpty) return null;
    final uri = Uri.tryParse(relays.first);
    if (uri == null || uri.host.isEmpty) return null;
    final server = route.serverFor(uri);
    if (server == null) return null;
    return sanitizeHttpProxyUrl(server.url);
  }

  /// Whether [output] from `chmod`/`icacls` indicates a filesystem that does
  /// not support POSIX mode bits or Windows ACLs (e.g. exFAT/FAT32/vfat).
  @visibleForTesting
  static bool isUnsupportedPermissionError(
    String output, {
    required bool isWindows,
  }) {
    final lower = output.toLowerCase();
    if (isWindows) {
      return lower.contains('incorrect function') ||
          lower.contains('not supported');
    }
    return lower.contains('not supported') ||
        lower.contains('function not implemented');
  }

  File get _file =>
      File(path ?? p.join(DataDirectory.current.stateDir, 'mobile.json'));

  @override
  Future<Map<String, Object?>> read() async {
    try {
      final file = _file;
      if (!await file.exists()) return const {};
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, Object?> ? decoded : const {};
    } on Object {
      return const {};
    }
  }

  @override
  Future<void> write(Map<String, Object?> json) async {
    final file = _file;
    await file.parent.create(recursive: true);
    final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
    await _writePrivateFileAtomically(file, bytes);
  }

  static int _privateTmpSeq = 0;
  static String? _windowsUserSid;
  static bool _windowsUserSidLookedUp = false;

  /// Writes private key material atomically with owner-only permissions set
  /// on the temp file before any secret bytes are written (avoiding the
  /// plaintext-then-chmod TOCTOU window on Unix) and applies a user-only SID
  /// ACL on Windows. Fails closed if permissions cannot be secured or if the
  /// atomic rename fails (never falls back to non-atomic plaintext overwrite).
  static Future<void> _writePrivateFileAtomically(
    File file,
    List<int> bytes,
  ) async {
    final aside = File('${file.path}.$pid.${_privateTmpSeq++}.tmp');
    try {
      await aside.create(exclusive: true);
      await _protectPrivateFile(aside.path);
      await aside.writeAsBytes(bytes, flush: true);
      FileSystemException? lastError;
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          await aside.rename(file.path);
          return;
        } on FileSystemException catch (error) {
          lastError = error;
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        }
      }
      throw lastError!;
    } finally {
      try {
        if (await aside.exists()) await aside.delete();
      } on FileSystemException {
        // Gone already, or a later sweep finds it.
      }
    }
  }

  static Future<String?> _resolveWindowsUserSid() async {
    if (_windowsUserSidLookedUp) return _windowsUserSid;
    _windowsUserSidLookedUp = true;
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final whoami = p.join(systemRoot, 'System32', 'whoami.exe');
    try {
      final result = await runCommandOnProcessIsolate(whoami, [
        '/user',
        '/fo',
        'csv',
        '/nh',
      ]);
      if (result.exitCode != 0) return null;
      final out = '${result.stdout}'.trim();
      final match = RegExp(r'(S-1-\d+(?:-\d+)+)').firstMatch(out);
      return _windowsUserSid = match?.group(1);
    } on Object {
      return null;
    }
  }

  static Future<void> _protectPrivateFile(String path) async {
    if (Platform.isWindows) {
      final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final icacls = p.join(systemRoot, 'System32', 'icacls.exe');
      final sid = await _resolveWindowsUserSid();
      final String principal;
      if (sid != null) {
        principal = '*$sid';
      } else {
        final user = Platform.environment['USERNAME'];
        if (user == null || user.isEmpty) {
          throw FileSystemException(
            'Cannot resolve current Windows user for private file ACL',
            path,
          );
        }
        final domain = Platform.environment['USERDOMAIN'];
        principal = (domain != null && domain.isNotEmpty)
            ? '$domain\\$user'
            : user;
      }
      final result = await runCommandOnProcessIsolate(icacls, [
        path,
        '/inheritance:r',
        '/grant:r',
        '$principal:F',
      ]);
      if (result.exitCode != 0) {
        final output = '${result.stdout}\n${result.stderr}';
        if (isUnsupportedPermissionError(output, isWindows: true)) {
          appEvent(
            'link',
            'private file acl unsupported on filesystem '
                '(exit=${result.exitCode}); continuing atomic write',
          );
          debugPrint(
            'mobile.json ACL unsupported on this filesystem '
            '(exit=${result.exitCode}); continuing atomic write',
          );
          return;
        }
        appEvent('link', 'private file acl exit=${result.exitCode}');
        throw FileSystemException(
          'Failed to restrict private file ACL (exit=${result.exitCode})',
          path,
        );
      }
      return;
    }
    // BSD chmod on macOS treats `--` as a filename; always normalize to an
    // absolute path and only pass `--` on GNU/non-macOS platforms.
    final absPath = p.absolute(path);
    final result = await runCommandOnProcessIsolate(
      Platform.isMacOS ? '/bin/chmod' : 'chmod',
      ['600', if (!Platform.isMacOS) '--', absPath],
    );
    if (result.exitCode != 0) {
      final output = '${result.stdout}\n${result.stderr}';
      if (isUnsupportedPermissionError(output, isWindows: false)) {
        appEvent(
          'link',
          'private file chmod unsupported on filesystem '
              '(exit=${result.exitCode}); continuing atomic write',
        );
        debugPrint(
          'mobile.json chmod unsupported on this filesystem '
          '(exit=${result.exitCode}); continuing atomic write',
        );
        return;
      }
      appEvent('link', 'private file chmod exit=${result.exitCode}');
      throw FileSystemException(
        'Failed to restrict private file permissions (exit=${result.exitCode})',
        path,
      );
    }
  }

  @override
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  }) async {
    final route = await _proxy.resolve(maxAge: NetworkProxy.connectionMaxAge);
    final proxyUrl = resolveRelayProxyUrl(route, relays);
    _boundRelays = List.unmodifiable(relays);
    _boundProxyUrl = proxyUrl;
    appEvent(
      'link',
      'bind relays=${relays.length} proxy=${proxyUrl != null ? 'set' : 'direct'}',
    );
    return _DesktopIrohLinkNode.bind(
      identity: identity,
      relays: relays,
      port: port,
      strictPort: strictPort,
      accept: true,
      portmap: portmap,
      externalAddrs: externalAddrs,
      proxyUrl: proxyUrl,
      holdOpen: false,
    );
  }

  @override
  Future<LinkAdvertising?> advertise(LinkAdvert advert) async {
    try {
      final broadcast = BonsoirBroadcast(
        printLogs: false,
        service: BonsoirService(
          name: advert.name.isEmpty ? 'BaoCode' : advert.name,
          type: LinkDiscovery.type,
          port: advert.port,
          attributes: advert.attributes,
        ),
      );
      await broadcast.initialize();
      await broadcast.start();
      return _Advertising(broadcast);
    } on Object catch (error) {
      // Not found on the LAN, then: the addresses kept still work.
      debugPrint('Not advertised on the LAN: $error');
      return null;
    }
  }

  DeviceInfo? _device;

  @override
  Future<DeviceInfo> device() async => _device ??= DeviceInfo(
    name: await _name(),
    kind: Platform.isMacOS
        ? 'mac'
        : Platform.isWindows
        ? 'windows'
        : 'linux',
    system: await _system(),
    laptop: await _laptop(),
  );

  static Future<String?> _run(String command, List<String> arguments) async {
    try {
      final result = await runCommandOnProcessIsolate(command, arguments);
      if (result.exitCode != 0) return null;
      final out = '${result.stdout}'.trim();
      return out.isEmpty ? null : out;
    } on Object {
      return null;
    }
  }

  /// The name the user gave the computer: macOS's Computer Name (with its
  /// spaces and apostrophes), else the host's.
  static Future<String> _name() async {
    if (Platform.isMacOS) {
      if (await _run('scutil', ['--get', 'ComputerName']) case final name?) {
        return name;
      }
    }
    if (Platform.isWindows) {
      if (Platform.environment['COMPUTERNAME'] case final name?) return name;
    }
    final host = Platform.localHostname;
    return host.endsWith('.local')
        ? host.substring(0, host.length - '.local'.length)
        : host;
  }

  /// `macOS 26.1`, `Windows 11 Pro`, `Ubuntu 24.04 LTS`.
  static Future<String> _system() async {
    if (Platform.isMacOS) {
      final version = await _run('sw_vers', ['-productVersion']);
      return version == null ? 'macOS' : 'macOS $version';
    }
    final version = Platform.operatingSystemVersion;
    if (Platform.isWindows) {
      // `"Windows 10 Pro" 10.0 (Build 26100)`: 11 from build 22000.
      final name = RegExp(r'"([^"]+)"').firstMatch(version)?[1] ?? 'Windows';
      final build = int.tryParse(
        RegExp(r'Build (\d+)').firstMatch(version)?[1] ?? '',
      );
      return build != null && build >= 22000
          ? name.replaceFirst('Windows 10', 'Windows 11')
          : name;
    }
    try {
      for (final line in await File('/etc/os-release').readAsLines()) {
        if (line.startsWith('PRETTY_NAME=')) {
          return line.substring('PRETTY_NAME='.length).replaceAll('"', '');
        }
      }
    } on Object {
      // Not there.
    }
    return 'Linux';
  }

  static Future<bool> _laptop() async {
    if (Platform.isMacOS) {
      final model = await _run('sysctl', ['-n', 'hw.model']);
      return model?.contains('Book') ?? true;
    }
    return false;
  }

  final Map<String, (DateTime, String?)> _branches = {};
  final Set<String> _branchRefreshing = {};

  @override
  Future<(int, Object?)> postJson(Uri url, Map<String, Object?> body) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.postUrl(url)
        ..headers.contentType = ContentType.json
        ..add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final text = await response.transform(utf8.decoder).join();
      Object? json;
      try {
        json = text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        json = null;
      }
      return (response.statusCode, json);
    } finally {
      client.close();
    }
  }

  /// Resolves the relay health-check `/ping` URI without introducing `//ping`.
  @visibleForTesting
  static Uri? resolveProbeUri(String url) {
    final base = Uri.tryParse(url);
    if (base == null || base.host.isEmpty) return null;
    return base.resolve('/ping');
  }

  static ProxyServer? _matchingProxyServer(
    ProxyRoute route,
    String host,
    int port,
  ) {
    final lowerHost = host.toLowerCase();
    for (final server in [route.https, route.http]) {
      if (server == null) continue;
      if (server.host.toLowerCase() == lowerHost && server.port == port) {
        return server;
      }
    }
    return null;
  }

  @override
  Future<bool> probeRelay(String url) async {
    final uri = resolveProbeUri(url);
    if (uri == null) return false;
    final route = await _proxy.resolve(maxAge: NetworkProxy.connectionMaxAge);
    final attempted = <String>{};
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    client
      ..findProxy = (targetUri) {
        final proxyUrl = resolveRelayProxyUrl(route, [targetUri.toString()]);
        if (proxyUrl == null) return 'DIRECT';
        return route.serverFor(targetUri)?.directive ?? 'DIRECT';
      }
      ..authenticateProxy = (host, port, scheme, realm) async {
        if (scheme.toLowerCase() != 'basic') return false;
        final realmKey = realm ?? '';
        if (!attempted.add('$host:$port:$realmKey')) return false;
        final server = _matchingProxyServer(route, host, port);
        final username = server?.username;
        if (server == null || username == null || username.isEmpty) {
          return false;
        }
        client.addProxyCredentials(
          host,
          port,
          realmKey,
          HttpClientBasicCredentials(username, server.password ?? ''),
        );
        return true;
      };
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      await response.drain<void>();
      return response.statusCode == 200;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  @override
  String? branchOf(String folder) {
    final now = DateTime.now();
    final cached = _branches[folder];
    final stale =
        cached == null ||
        now.difference(cached.$1) >= const Duration(seconds: 20);
    if (stale && _branchRefreshing.add(folder)) {
      unawaited(_refreshBranch(folder));
    }
    return cached?.$2;
  }

  Future<void> _refreshBranch(String folder) async {
    try {
      final previous = _branches[folder];
      final branch = await _readBranchAsync(folder);
      _branches[folder] = (DateTime.now(), branch);
      if (previous == null || previous.$2 != branch) {
        onBranchUpdated?.call();
      }
    } finally {
      _branchRefreshing.remove(folder);
    }
  }

  /// What `.git/HEAD` says: the branch, or the commit when detached. A
  /// worktree's `.git` is a file saying where its own folder is.
  static Future<String?> _readBranchAsync(String folder) async {
    try {
      var git = p.join(folder, '.git');
      if (await FileSystemEntity.isFile(git)) {
        final line = (await File(git).readAsString()).trim();
        if (!line.startsWith('gitdir:')) return null;
        git = p.normalize(
          p.join(folder, line.substring('gitdir:'.length).trim()),
        );
      }
      final head = File(p.join(git, 'HEAD'));
      if (!await head.exists()) return null;
      final text = (await head.readAsString()).trim();
      const prefix = 'ref: refs/heads/';
      if (text.startsWith(prefix)) return text.substring(prefix.length);
      return text.length >= 7 ? text.substring(0, 7) : null;
    } on Object {
      return null;
    }
  }
}

class _Advertising implements LinkAdvertising {
  _Advertising(this._broadcast);

  final BonsoirBroadcast _broadcast;

  @override
  Future<void> stop() async {
    try {
      await _broadcast.stop();
    } on Object {
      // Gone already.
    }
  }
}

/// Desktop [LinkNode] wrapping [IrohEndpoint] directly so HTTP(S) `proxyUrl`
/// and post-auth `holdOpen` work before `bao_link` re-exposes them.
class _DesktopIrohLinkNode implements LinkNode {
  _DesktopIrohLinkNode._(this._endpoint);

  static Future<_DesktopIrohLinkNode> bind({
    required LinkIdentity identity,
    required List<String> relays,
    required int port,
    required bool strictPort,
    required bool accept,
    required bool portmap,
    required List<String> externalAddrs,
    required String? proxyUrl,
    required bool holdOpen,
  }) async => _DesktopIrohLinkNode._(
    await IrohEndpoint.bind(
      secret: identity.privateKey,
      alpn: linkAlpn,
      relays: relays,
      port: port,
      strictPort: strictPort,
      accept: accept,
      ip: true,
      portmap: portmap,
      externalAddrs: externalAddrs,
      proxyUrl: proxyUrl,
      holdOpen: holdOpen,
    ),
  );

  final IrohEndpoint _endpoint;

  @override
  String get id => _endpoint.id;

  @override
  late final Stream<LinkConnection> incoming = _endpoint.incoming.map(
    _DesktopIrohLinkConnection._,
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
    );
    if (addrs.isEmpty && address.relays.isEmpty) {
      throw const LinkClosedException('nowhere to reach it');
    }
    final remaining = timeout - watch.elapsed;
    final connectTimeout = remaining > const Duration(milliseconds: 1)
        ? remaining
        : const Duration(milliseconds: 1);
    try {
      return _DesktopIrohLinkConnection._(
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

class _DesktopIrohLinkConnection
    implements LinkConnection, LinkConnectionHoldOpen {
  _DesktopIrohLinkConnection._(this._connection);

  final IrohConnection _connection;

  @override
  String get remote => _connection.remote;

  @override
  void setHoldOpen(bool enabled) {
    if (!_connection.isClosed) _connection.setHoldOpen(enabled);
  }

  @override
  Future<LinkStream> open() async {
    try {
      return _DesktopIrohLinkStream(await _connection.open());
    } on Object catch (error) {
      throw LinkClosedException('$error');
    }
  }

  @override
  late final Stream<LinkStream> incoming = _connection.incoming.map(
    _DesktopIrohLinkStream.new,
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

class _DesktopIrohLinkStream implements LinkStream {
  _DesktopIrohLinkStream(this._stream);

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

  void _releaseIfDone() {
    if (_received && _sent) _stream.release();
  }
}
