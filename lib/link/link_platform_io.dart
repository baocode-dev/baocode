import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_link/bao_link_io.dart';
import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import 'link_platform.dart';

LinkPlatform? currentLinkPlatform() => IoLinkPlatform();

/// This machine's: an iroh node, the data folder's `state/mobile.json`.
class IoLinkPlatform implements LinkPlatform, LinkBranchUpdates {
  /// The file at [path] instead, e.g. under test.
  IoLinkPlatform({this.path, this.onBranchUpdated}) {
    IrohLinkNode.onLog ??= (line) => appEvent('iroh', line);
  }

  final String? path;

  @override
  void Function()? onBranchUpdated;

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
  }) => IrohLinkNode.bind(
    identity: identity,
    relays: relays,
    port: port,
    strictPort: strictPort,
    accept: true,
    portmap: portmap,
    externalAddrs: externalAddrs,
  );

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

  @override
  Future<bool> probeRelay(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(Uri.parse('$url/ping'));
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
