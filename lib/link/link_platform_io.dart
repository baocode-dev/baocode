import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_link/bao_link_io.dart';
import 'package:bao_remote/local.dart'
    show onProcessIsolate, runCommandOnProcessIsolate;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../network/network_proxy_io.dart';
import '../network/proxy_settings.dart';
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import 'link_platform.dart';
import 'windows_private_acl_io.dart';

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
    this.enableDualAlpn = true,
    this.enable0Rtt = true,
    this.sessionCachePath,
    this.onIrohNodeBound,
    this.onIrohNodeClosed,
  }) : _proxy = proxy ?? NetworkProxy.instance {
    IrohLinkNode.onLog ??= (line) => appEvent('iroh', line);
    this.onProxyChanged = onProxyChanged;
  }

  final String? path;
  final NetworkProxy _proxy;

  /// Enables dual-ALPN `['baocode/v3', 'baocode/link/2']` binding.
  final bool enableDualAlpn;

  /// Enables TLS 0-RTT ticket acceptance on dual-ALPN bindings.
  final bool enable0Rtt;

  /// Optional path to persist TLS 0-RTT session tickets.
  final String? sessionCachePath;

  /// Invoked when a live [IrohLinkNode] is bound so `DesktopV3Runtime` can
  /// attach a single shared `MeshNode` on top of it. When set, the listener
  /// owns `node.incomingNegotiated` and must forward legacy `baocode/link/2`
  /// connections to `LinkHost.acceptLegacyConnection`.
  void Function(LinkIdentity identity, IrohLinkNode node)? onIrohNodeBound;

  /// Invoked when a previously bound [IrohLinkNode] is closed.
  void Function(IrohLinkNode node)? onIrohNodeClosed;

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
          lower.contains('not supported') ||
          output.contains('功能不正确') ||
          output.contains('不支持该请求');
    }
    return lower.contains('not supported') ||
        lower.contains('function not implemented');
  }

  /// Whether [output] from `icacls` indicates a genuine access denial that
  /// must fail closed without retrying or relaxing permissions.
  @visibleForTesting
  static bool isWindowsAccessDeniedOutput(String output) {
    final lower = output.toLowerCase();
    return lower.contains('access is denied') || output.contains('拒绝访问');
  }

  /// Whether [errorCode] from Win32 security APIs means the volume does not
  /// support NTFS ACLs (`ERROR_INVALID_FUNCTION` / `ERROR_NOT_SUPPORTED`).
  @visibleForTesting
  static bool isUnsupportedWindowsAclErrorCode(int errorCode) =>
      isUnsupportedWin32AclError(errorCode);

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
    await rejectSymlinkPath(file.path);
    await file.parent.create(recursive: true);
    final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
    await writePrivateFileAtomically(file, bytes);
  }

  static int _privateTmpSeq = 0;
  static String? _windowsUserSid;
  static bool _windowsUserSidLookedUp = false;

  /// Wraps an [IrohLinkConnection] with [LinkConnectionHoldOpen] so
  /// `LinkHost` enables NAT `hold_open` keepalives after legacy v2 auth.
  static LinkConnection wrapLegacyHoldOpen(LinkConnection connection) =>
      connection is IrohLinkConnection
      ? _DesktopIrohLinkConnection._(connection)
      : connection;

  static const Set<String> _macOsSystemSymlinks = {'/var', '/tmp', '/etc'};

  /// Rejects paths where the target or any existing ancestor directory is a
  /// symbolic link (checked before creating directories to block dangling
  /// symlink traversal). Allows macOS's immutable root system symlinks
  /// (`/var`, `/tmp`, `/etc`).
  static Future<void> rejectSymlinkPath(String path) async {
    final normalized = p.normalize(p.absolute(path));
    var current = normalized;
    while (true) {
      final isMacOsSystemAlias =
          Platform.isMacOS &&
          current != normalized &&
          _macOsSystemSymlinks.contains(current);
      if (!isMacOsSystemAlias) {
        final type = await FileSystemEntity.type(current, followLinks: false);
        if (type == FileSystemEntityType.link) {
          throw FileSystemException(
            current == normalized
                ? 'Refusing symlink private file'
                : 'Refusing symlink ancestor directory for private file',
            current,
          );
        }
      }
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
  }

  /// Writes private key or policy material atomically with owner-only
  /// permissions set on the temp file before any sensitive bytes are written
  /// (avoiding the plaintext-then-chmod TOCTOU window on Unix) and applies a
  /// user-only SID ACL on Windows. Refuses symlinks and fails closed if
  /// permissions cannot be secured or if the atomic rename fails.
  static Future<void> writePrivateFileAtomically(
    File file,
    List<int> bytes,
  ) async {
    await rejectSymlinkPath(file.path);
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
    try {
      final nativeSid = await onProcessIsolate(
        () async => resolveCurrentWindowsUserSid(),
      );
      if (nativeSid != null && nativeSid.isNotEmpty) {
        return _windowsUserSid = nativeSid;
      }
    } on Object {
      // Fall through to whoami.exe when process isolate lookup fails.
    }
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

  static String _summarizeAclOutput(String output, String path) {
    final cleaned = output
        .replaceAll(path, '<file>')
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .replaceAll('\uFFFD', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return '';
    const maxLen = 160;
    return cleaned.length <= maxLen ? cleaned : cleaned.substring(0, maxLen);
  }

  /// Applies an owner-only protected Windows DACL to [path].
  ///
  /// Uses in-process Win32 `SetNamedSecurityInfoW` first (fast, locale-neutral,
  /// exact Win32 error codes, immune to Windows Server 2019 `icacls` `exit=-1`
  /// quirks) and falls back to `icacls.exe` (with principal and two-step
  /// fallbacks) only when the native API is unavailable. Always fails closed on
  /// genuine access denials or unresolved errors.
  @visibleForTesting
  static Future<void> protectWindowsPrivateFile(
    String path, {
    Future<WindowsAclResult> Function(String path)? nativeRestrict,
    Future<String?> Function()? resolveSid,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runCommand,
    Map<String, String>? environment,
  }) async {
    final normalizedPath = p.normalize(p.absolute(path));
    WindowsAclResult native;
    try {
      native = await (nativeRestrict != null
          ? nativeRestrict(normalizedPath)
          : onProcessIsolate(
              () async => restrictWindowsPrivateFileAcl(normalizedPath),
            ));
    } on Object {
      native = (
        status: WindowsAclStatus.unavailable,
        win32Error: 0,
        detail: 'process isolate unavailable',
      );
    }
    switch (native.status) {
      case WindowsAclStatus.applied:
        return;
      case WindowsAclStatus.unsupportedFilesystem:
        appEvent(
          'link',
          'private file acl unsupported on filesystem '
              '(win32=${native.win32Error}); continuing atomic write',
        );
        debugPrint(
          'private file ACL unsupported on this filesystem '
          '(win32=${native.win32Error}); continuing atomic write',
        );
        return;
      case WindowsAclStatus.accessDenied:
        appEvent(
          'link',
          'private file acl denied (win32=${native.win32Error})',
        );
        throw FileSystemException(
          'Failed to restrict private file ACL (win32=${native.win32Error})',
          path,
        );
      case WindowsAclStatus.unavailable:
        if (native.win32Error != 0) {
          appEvent(
            'link',
            'native private file acl fallback (win32=${native.win32Error})',
          );
        }
        break;
    }

    final env = environment ?? Platform.environment;
    final systemRoot = env['SystemRoot'] ?? r'C:\Windows';
    final icacls = p.join(systemRoot, 'System32', 'icacls.exe');
    final run = runCommand ?? runCommandOnProcessIsolate;
    final sid = await (resolveSid ?? _resolveWindowsUserSid)();
    final principals = <String>[];
    if (sid != null && sid.isNotEmpty) {
      principals.add('*$sid');
    }
    final user = env['USERNAME'];
    if (user != null && user.isNotEmpty) {
      final domain = env['USERDOMAIN'];
      final account = (domain != null && domain.isNotEmpty)
          ? '$domain\\$user'
          : user;
      if (!principals.contains(account)) principals.add(account);
      if (account != user && !principals.contains(user)) principals.add(user);
    }
    if (principals.isEmpty) {
      throw FileSystemException(
        'Cannot resolve current Windows user for private file ACL',
        path,
      );
    }

    var lastExit = -1;
    var lastOutput = '';
    for (final principal in principals) {
      final result = await run(icacls, [
        normalizedPath,
        '/inheritance:r',
        '/grant:r',
        '$principal:(F)',
      ]);
      if (result.exitCode == 0) return;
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
      if (isWindowsAccessDeniedOutput(output)) {
        appEvent('link', 'private file acl exit=${result.exitCode}');
        throw FileSystemException(
          'Failed to restrict private file ACL (exit=${result.exitCode})',
          path,
        );
      }
      lastExit = result.exitCode;
      lastOutput = output;
    }

    // Some Windows Server builds reject combined `/inheritance:r /grant:r`
    // invocations with exit=-1; grant owner access first, then strip inherited
    // ACEs so the temp file is never left orphaned without an owner ACE.
    final primary = principals.first;
    final grantResult = await run(icacls, [
      normalizedPath,
      '/grant:r',
      '$primary:(F)',
    ]);
    if (grantResult.exitCode == 0) {
      final inheritResult = await run(icacls, [
        normalizedPath,
        '/inheritance:r',
      ]);
      if (inheritResult.exitCode == 0) return;
      // `/grant:r` already succeeded, confirming ACLs are active on this
      // volume; failing `/inheritance:r` leaves inherited ACEs intact, so
      // fail closed instead of treating it as an unsupported filesystem.
      lastExit = inheritResult.exitCode;
      lastOutput = '${inheritResult.stdout}\n${inheritResult.stderr}';
    } else {
      final output = '${grantResult.stdout}\n${grantResult.stderr}';
      if (isUnsupportedPermissionError(output, isWindows: true)) {
        appEvent(
          'link',
          'private file acl unsupported on filesystem '
              '(exit=${grantResult.exitCode}); continuing atomic write',
        );
        return;
      }
      lastExit = grantResult.exitCode;
      lastOutput = output;
    }

    final summary = _summarizeAclOutput(lastOutput, normalizedPath);
    appEvent(
      'link',
      'private file acl exit=$lastExit'
          '${summary.isEmpty ? '' : ' ($summary)'}',
    );
    throw FileSystemException(
      'Failed to restrict private file ACL (exit=$lastExit)',
      path,
    );
  }

  static Future<void> _protectPrivateFile(String path) async {
    if (Platform.isWindows) {
      await protectWindowsPrivateFile(path);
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
    final resolvedSessionCache =
        sessionCachePath ??
        (path == null
            ? p.join(DataDirectory.current.stateDir, 'iroh_0rtt_cache.bin')
            : null);
    appEvent(
      'link',
      'bind dual=$enableDualAlpn 0rtt=$enable0Rtt relays=${relays.length} '
          'proxy=${proxyUrl != null ? 'set' : 'direct'}',
    );
    final node = await _DesktopIrohLinkNode.bind(
      identity: identity,
      relays: relays,
      port: port,
      strictPort: strictPort,
      accept: true,
      portmap: portmap,
      externalAddrs: externalAddrs,
      proxyUrl: proxyUrl,
      holdOpen: false,
      enableDualAlpn: enableDualAlpn,
      enable0Rtt: enable0Rtt,
      sessionCachePath: resolvedSessionCache,
      externalAcceptManaged: onIrohNodeBound != null,
    );
    node._onClosedCallback = () => onIrohNodeClosed?.call(node.linkNode);
    onIrohNodeBound?.call(identity, node.linkNode);
    return node;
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

/// Desktop [LinkNode] wrapping a dual-ALPN [IrohLinkNode] so HTTP(S)
/// `proxyUrl`, post-auth `holdOpen`, TLS 0-RTT, and `forceNetworkChange()`
/// work over a single shared endpoint.
class _DesktopIrohLinkNode implements LinkNode, LinkForceNetworkChange {
  _DesktopIrohLinkNode._(this.linkNode, {required this.externalAcceptManaged});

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
    required bool enableDualAlpn,
    required bool enable0Rtt,
    required String? sessionCachePath,
    required bool externalAcceptManaged,
  }) async {
    final node = enableDualAlpn
        ? await IrohLinkNode.bindDual(
            identity: identity,
            relays: relays,
            port: port,
            strictPort: strictPort,
            accept: accept,
            portmap: portmap,
            externalAddrs: externalAddrs,
            proxyUrl: proxyUrl,
            holdOpen: holdOpen,
            enable0Rtt: enable0Rtt,
            sessionCachePath: sessionCachePath,
          )
        : await IrohLinkNode.bind(
            identity: identity,
            relays: relays,
            port: port,
            strictPort: strictPort,
            accept: accept,
            portmap: portmap,
            externalAddrs: externalAddrs,
            proxyUrl: proxyUrl,
            holdOpen: holdOpen,
            enable0Rtt: false,
          );
    return _DesktopIrohLinkNode._(
      node,
      externalAcceptManaged: externalAcceptManaged,
    );
  }

  final IrohLinkNode linkNode;
  final bool externalAcceptManaged;
  void Function()? _onClosedCallback;
  StreamController<LinkConnection>? _incomingController;
  StreamSubscription<NegotiatedLinkConnection>? _incomingSub;
  bool _closed = false;

  @override
  String get id => linkNode.id;

  @override
  late final Stream<LinkConnection> incoming = externalAcceptManaged
      ? const Stream<LinkConnection>.empty()
      : _startLegacyIncomingStream();

  Stream<LinkConnection> _startLegacyIncomingStream() {
    final controller = _incomingController = StreamController<LinkConnection>();
    _incomingSub = linkNode.incomingNegotiated.listen(
      (conn) {
        if (_closed || controller.isClosed) {
          conn.close();
          return;
        }
        if (conn is! NegotiatedV2Connection) {
          // No v3 runtime attached: close unowned v3 inbound cleanly.
          conn.close();
          return;
        }
        final v2Conn = conn.connection;
        if (v2Conn.remote.isNotEmpty) {
          controller.add(_DesktopIrohLinkConnection._(v2Conn));
          return;
        }
        // Confirm concurrently per connection so one slow/stalled handshake
        // never blocks subsequent inbound connections.
        unawaited(
          v2Conn.rawConnection.handshakeConfirmed
              .timeout(const Duration(seconds: 5))
              .then((conf) {
                if (_closed ||
                    controller.isClosed ||
                    v2Conn.isClosed ||
                    !conf.confirmed ||
                    conf.remote.isEmpty) {
                  v2Conn.close();
                  return;
                }
                v2Conn.setConfirmedRemote(conf.remote);
                controller.add(_DesktopIrohLinkConnection._(v2Conn));
              })
              .catchError((_) {
                v2Conn.close();
              }),
        );
      },
      onDone: () {
        if (!controller.isClosed) unawaited(controller.close());
      },
      onError: (_) {},
    );
    return controller.stream;
  }

  @override
  Future<LinkConnection> connect(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final conn = await linkNode.connect(address, timeout: timeout);
    return _DesktopIrohLinkConnection._(conn as IrohLinkConnection);
  }

  @override
  Future<LinkNodeInfo> info() => linkNode.info();

  @override
  Stream<LinkNodeInfo> get changes => linkNode.changes;

  @override
  void networkChanged() => linkNode.networkChanged();

  @override
  Future<void> forceNetworkChange() async {
    await linkNode.forceNetworkChange();
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _incomingSub?.cancel();
    _incomingSub = null;
    if (_incomingController case final controller? when !controller.isClosed) {
      await controller.close();
    }
    _incomingController = null;
    final cb = _onClosedCallback;
    _onClosedCallback = null;
    await linkNode.close();
    cb?.call();
  }
}

class _DesktopIrohLinkConnection
    implements LinkConnection, LinkConnectionHoldOpen {
  _DesktopIrohLinkConnection._(this._connection);

  final IrohLinkConnection _connection;

  @override
  String get remote => _connection.remote;

  @override
  void setHoldOpen(bool enabled) {
    if (!_connection.isClosed) _connection.rawConnection.setHoldOpen(enabled);
  }

  @override
  Future<LinkStream> open() => _connection.open();

  @override
  Stream<LinkStream> get incoming => _connection.incoming;

  @override
  Future<String> get closed => _connection.closed;

  @override
  bool get isClosed => _connection.isClosed;

  @override
  Future<LinkPath> path() => _connection.path();

  @override
  Stream<LinkPath> get paths => _connection.paths;

  @override
  void close([int code = 0]) => _connection.close(code);
}
