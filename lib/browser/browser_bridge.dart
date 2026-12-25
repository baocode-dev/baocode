import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import 'windows_local_app_data.dart'
    if (dart.library.ffi) 'windows_local_app_data_ffi.dart';

/// The user's own browsers, reached through BaoCode's extension in them
/// (browser_extension/): each runs the app's native messaging host
/// (macos/BrowserBridge/host.c, Linux's too; windows/BrowserBridge/host.cpp),
/// which connects to this socket and passes the extension's messages.
/// Agents use the tabs shared there through the tools of browser_tools.dart.
///
/// A message is the browser's way: its length (4 bytes, little-endian),
/// then that much JSON. The app asks `{id, method, params}` (see
/// background.js) and is answered `{id, result}` or `{id, error}`; what
/// happens comes as `{type: "event", event, …}`.
class BrowserBridge extends ChangeNotifier {
  BrowserBridge._();

  static final instance = BrowserBridge._();

  /// The native messaging host's name, as the extension asks for it.
  static const hostName = 'dev.baocode.browser';

  /// The extension's id: the Chrome Web Store's, and the zip's to load
  /// unpacked (its manifest's key), the same (docs/release.md, 11).
  static const extensionIds = ['jfjagocghaaheooicmdnhcholmgdkngk'];

  /// What BaoCode and the extension say to each other: background.js's
  /// BRIDGE, one more with each change the other has to know of. A browser
  /// whose extension says another is not used ([mismatched]).
  static const protocol = 1;

  /// settings.json's `browser.enabled`: whether the agents may use the
  /// user's browsers, as Settings → Browser turns it on or off. Unset: on.
  static const settingKey = 'browser.enabled';

  /// settings.json's `browser.preferred`: the browser (and profile, when
  /// known: `<executable>|<profileDir>`) the agents use by default
  /// ([BrowserConnection.preferenceId]). Unset: the last connected.
  static const preferredKey = 'browser.preferred';

  /// Sets [enabled] from [read] now and whenever [changes] notifies.
  void follow(Listenable changes, Object? Function() read) {
    void update() => enabled = read() != false;
    update();
    changes.addListener(update);
  }

  /// Sets [preferred] from [read] now and whenever [changes] notifies.
  void followPreferred(Listenable changes, Object? Function() read) {
    void update() => preferred = _readPreferred(read());
    update();
    changes.addListener(update);
  }

  static String? _readPreferred(Object? raw) => switch (raw) {
    final String value when value.trim().isNotEmpty => value.trim(),
    final Map<Object?, Object?> map => switch ((
      map['executable'] ?? map['path'],
      map['profileDir'] ?? map['profile'],
    )) {
      (final String exe, final String dir)
          when exe.trim().isNotEmpty && dir.trim().isNotEmpty =>
        '${exe.trim()}|${dir.trim()}',
      (final String exe, _) when exe.trim().isNotEmpty => exe.trim(),
      _ => null,
    },
    _ => null,
  };

  /// The browser (and profile, when known) chosen in Settings → Browser;
  /// null for none chosen, where the last connected is used.
  String? get preferred => _preferred;
  String? _preferred;

  /// Specific connection chosen in the current session, used to disambiguate
  /// when multiple connections share the same [preferred] value (for example
  /// older 0.2.1 extensions that do not send a profile token) or have no
  /// persistable [BrowserConnection.preferenceId].
  int? _selectedId;

  set preferred(String? value) {
    if (_preferred == value) return;
    _preferred = value;
    _selectedId = null;
    notifyListeners();
  }

  /// Chooses [browser] as the default connection and returns its persistable
  /// [BrowserConnection.preferenceId] (or null when kept only for this
  /// session).
  String? select(BrowserConnection browser) {
    final id = browser.preferenceId;
    if (_preferred == id && _selectedId == browser.id) return id;
    _preferred = id;
    _selectedId = browser.id;
    notifyListeners();
    return id;
  }

  /// [preferred] as shown to the user when that browser or profile is not
  /// connected: `/path/to/chrome (Profile 12)`, or the executable path /
  /// browser name when stored by path or opaque profile token.
  String? get preferredLabel {
    final raw = _preferred;
    if (raw == null) return null;
    final parsed = _parsePreferred(raw);
    final target = parsed.executable ?? parsed.browserName;
    if (parsed.profileDir != null) {
      return target == null
          ? parsed.profileDir
          : '$target (${parsed.profileDir})';
    }
    if (parsed.profileToken != null) return target ?? raw;
    return raw;
  }

  /// Where the host finds the app: the same folder for both, the user's
  /// temporary one ([socketFolder] in a test).
  static String get socketPath => p.join(_folder, 'baocode-browser.sock');

  /// Over [loopback], what the host finds the app by instead: the port on
  /// 127.0.0.1 and the token it says first, `<port> <token>`.
  static String get portPath => p.join(_folder, 'baocode-browser.port');

  /// Over [loopback], held while this BaoCode has the browsers: another
  /// that cannot have it leaves them to it.
  static String get _lockPath => p.join(_folder, 'baocode-browser.lock');

  /// The user's own folder for the bridge's socket or port file.
  /// On Windows, `%LOCALAPPDATA%\BaoCode` via `SHGetKnownFolderPath` (the
  /// user's own, immune to differing `TEMP`/`TMP` environment variables across
  /// launchers): as host.cpp finds it; falling back to [Directory.systemTemp]
  /// if unavailable.
  /// On Linux, `$XDG_RUNTIME_DIR` (the user's alone) before `$TMPDIR` or /tmp
  /// (shared with every user): as host.c finds it.
  static String get _folder {
    if (socketFolder case final folder?) return folder;
    if (Platform.isWindows) {
      final local = windowsLocalAppData();
      if (local != null && local.isNotEmpty) return p.join(local, 'BaoCode');
    }
    if (Platform.isLinux) {
      final runtime = Platform.environment['XDG_RUNTIME_DIR'];
      if (runtime != null && runtime.isNotEmpty) return runtime;
    }
    return Directory.systemTemp.path;
  }

  /// A test's own folder for the socket: given as TMPDIR to a browser it
  /// launches, whose host alone finds it there (not the user's browsers').
  @visibleForTesting
  static String? socketFolder;

  /// Whether the hosts connect over TCP, to 127.0.0.1 ([portPath]), rather
  /// than to [socketPath]: on Windows, where Dart has no Unix sockets. Any
  /// program may connect there: a host says the token first, which only the
  /// user can read, or is let go.
  @visibleForTesting
  static bool loopback = Platform.isWindows;

  /// A test's own home, where the browsers' folders are looked for: the
  /// user's are left alone.
  @visibleForTesting
  static String? home;

  /// A test's own `%LOCALAPPDATA%` folder for Windows browser user data.
  @visibleForTesting
  static String? localAppData;

  /// A test's override for the OS layout (`macos`, `linux`, `windows`) used
  /// when locating browser User Data directories.
  @visibleForTesting
  static String? userDataPlatform;

  static String? get _home => home ?? Platform.environment['HOME'];

  bool get supported =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  /// Whether the user lets the agents use the browsers: off, nothing
  /// listens for them, and the browsers find no host to start (it is
  /// removed); the extension says BaoCode is not running.
  bool get enabled => _enabled;
  bool _enabled = true;
  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (value) {
      if (_wanted) unawaited(start());
    } else {
      unawaited(stop());
      unawaited(removeHost());
    }
    notifyListeners();
  }

  /// Whether the agents' tools and the side panel's page are there: once a
  /// browser has connected ([connectedBefore]), never for a user without
  /// the extension, and while [enabled].
  bool get used => enabled && connectedBefore;

  /// Whether a browser has connected, in this run or one before (a mark of
  /// its in the data folder).
  bool get connectedBefore => _used ??= supported && File(_mark).existsSync();
  bool? _used;

  String get _mark => p.join(DataDirectory.current.browserDir, 'connected');

  void _connected() {
    if (_used != true) {
      _used = true;
      try {
        File(_mark)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('');
      } on FileSystemException {
        // Marked next time.
      }
    }
    notifyListeners();
  }

  ServerSocket? _server;
  bool _started = false;

  /// Whether [start] was asked: to start again when [enabled] again.
  bool _wanted = false;

  /// Whether another BaoCode has the socket: its browsers are its.
  bool get otherApp => _otherApp;
  bool _otherApp = false;

  final List<BrowserConnection> _connections = [];
  int _nextConnectionId = 0;

  /// The browsers whose extension is connected, the last to come first.
  List<BrowserConnection> get browsers => [
    for (final connection in _connections.reversed)
      if (connection.browser != null && connection.compatible) connection,
  ];

  /// The browser the agents use by default: [preferred]'s while it is
  /// connected, the last connected otherwise (none chosen, or the one chosen
  /// closed); null when none is.
  BrowserConnection? get active {
    final browsers = this.browsers;
    if (browsers.isEmpty) return null;
    if (chosen case final chosen?) return chosen;
    return browsers.first;
  }

  /// The browser (and profile, when specified) chosen in Settings → Browser
  /// ([preferred]), while it is connected.
  BrowserConnection? get chosen {
    final raw = _preferred;
    if (raw == null) {
      if (_selectedId case final selected?) {
        for (final browser in browsers) {
          if (browser.id == selected) return browser;
        }
      }
      return null;
    }
    final parsed = _parsePreferred(raw);
    BrowserConnection? firstMatch;
    for (final browser in browsers) {
      if (parsed.executable != null &&
          !_samePath(browser.executable, parsed.executable)) {
        continue;
      }
      if (parsed.browserName != null &&
          browser.browserName.toLowerCase() !=
              parsed.browserName!.toLowerCase()) {
        continue;
      }
      if (parsed.profileDir != null &&
          (browser.profileDir ?? '').toLowerCase() !=
              parsed.profileDir!.toLowerCase()) {
        continue;
      }
      if (parsed.profileToken != null &&
          (browser.profileToken ?? '').toLowerCase() !=
              parsed.profileToken!.toLowerCase()) {
        continue;
      }
      if (browser.id == _selectedId) return browser;
      firstMatch ??= browser;
    }
    return firstMatch;
  }

  static const _tokenPreferencePrefix = 'token:';

  static ({
    String? executable,
    String? browserName,
    String? profileDir,
    String? profileToken,
  })
  _parsePreferred(String raw) {
    ({String? dir, String? token}) splitQualifier(String value) {
      if (value.startsWith(_tokenPreferencePrefix)) {
        final token = value.substring(_tokenPreferencePrefix.length).trim();
        if (token.isNotEmpty) return (dir: null, token: token);
      }
      return (dir: value, token: null);
    }

    if (raw.startsWith('|')) {
      final parts = raw.substring(1).split('|');
      if (parts.length >= 2 &&
          parts[0].trim().isNotEmpty &&
          parts[1].trim().isNotEmpty) {
        final qualifier = splitQualifier(parts[1].trim());
        return (
          executable: null,
          browserName: parts[0].trim(),
          profileDir: qualifier.dir,
          profileToken: qualifier.token,
        );
      }
    }
    final bar = raw.lastIndexOf('|');
    if (bar > 0) {
      final right = raw.substring(bar + 1).trim();
      if (right.isNotEmpty && !right.contains('/') && !right.contains('\\')) {
        final qualifier = splitQualifier(right);
        return (
          executable: raw.substring(0, bar).trim(),
          browserName: null,
          profileDir: qualifier.dir,
          profileToken: qualifier.token,
        );
      }
    }
    return (
      executable: raw,
      browserName: null,
      profileDir: null,
      profileToken: null,
    );
  }

  /// Whether [browser] is the default one the agents use now.
  bool isActive(BrowserConnection browser) => identical(active, browser);

  /// A connected [browser]'s label, unique among [browsers]: its
  /// [BrowserConnection.displayName] when that tells it apart, with its
  /// [BrowserConnection.profileDir] or `#id` added when two connections would
  /// otherwise read the same.
  String labelOf(BrowserConnection browser) {
    final peers = browsers;
    final base = browser.displayName;
    if (peers.where((b) => b.displayName == base).length <= 1) return base;
    final dir = browser.profileDir?.trim();
    if (dir != null && dir.isNotEmpty && browser.profileLabel != dir) {
      final withDir =
          '${browser.browserName} '
          '(${[?browser.profileLabel, dir].join(' · ')})';
      if (peers.where((b) {
            final bDir = b.profileDir?.trim();
            final candidate =
                bDir != null && bDir.isNotEmpty && b.profileLabel != bDir
                ? '${b.browserName} (${[?b.profileLabel, bDir].join(' · ')})'
                : b.displayName;
            return candidate == withDir;
          }).length <=
          1) {
        return withDir;
      }
    }
    return '$base #${browser.id}';
  }

  /// Whether [a] and [b] name the same executable: the same path, whatever
  /// the slashes or the case.
  static bool _samePath(String? a, String? b) {
    if (a == null || b == null || a.isEmpty || b.isEmpty) return false;
    String plain(String path) => path.replaceAll('\\', '/').toLowerCase();
    return plain(a) == plain(b);
  }

  /// The browsers whose extension is connected but speaks another
  /// [protocol]: one of them, or BaoCode, has to be updated.
  List<BrowserConnection> get mismatched => [
    for (final connection in _connections.reversed)
      if (connection.browser != null && !connection.compatible) connection,
  ];

  /// What the browsers tell, each with its connection.
  Stream<BrowserEvent> get events => _events.stream;
  final _events = StreamController<BrowserEvent>.broadcast();

  /// Listens for the browsers' hosts, and tells the browsers where the host
  /// is: once a run.
  Future<void> start() {
    _wanted = true;
    return _queue = Zone.root.run(() => _queue.then((_) => _start()));
  }

  /// Lets the browsers go, and the socket.
  Future<void> stop() =>
      _queue = Zone.root.run(() => _queue.then((_) => _stop()));

  /// [start] and [stop], one after the other: the switch turned off and on
  /// again at once binds the socket after it was let go, not before. Chained
  /// in [Zone.root] so real socket I/O is never stranded in a closed widget
  /// test zone.
  Future<void> _queue = Zone.root.run(Future.value);

  Future<void> _start() async {
    if (_started || !supported || !enabled) return;
    _started = true;
    unawaited(installHost());
    final server = await (loopback ? _bindLoopback() : _bindSocket());
    if (server == null) return;
    _server = server;
    server.listen(_accept);
  }

  /// [socketPath]'s, unless another BaoCode answers there.
  Future<ServerSocket?> _bindSocket() async {
    final path = socketPath;
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) {
      try {
        // Another BaoCode's, if it answers: left to it.
        final socket = await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        ).timeout(const Duration(seconds: 1));
        socket.destroy();
        _otherBaoCode();
        return null;
      } on Object {
        // Left by a run that ended.
        try {
          File(path).deleteSync();
        } on FileSystemException {
          // Taken again just now, or not ours to delete: bind says.
        }
      }
    }
    try {
      return await ServerSocket.bind(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
    } on SocketException catch (error) {
      debugPrint('browser bridge: $error');
      return null;
    }
  }

  /// 127.0.0.1's, at a port the system picks, which [portPath] says with a
  /// new token; unless another BaoCode holds [_lockPath]. The file is
  /// written whole and then put in place: a host never reads half of it.
  Future<ServerSocket?> _bindLoopback() async {
    final RandomAccessFile lock;
    try {
      await Directory(_folder).create(recursive: true);
      // Not truncated: another BaoCode may hold it.
      lock = await File(_lockPath).open(mode: FileMode.append);
    } on FileSystemException catch (error) {
      debugPrint('browser bridge: $error');
      return null;
    }
    try {
      await lock.lock(FileLock.exclusive);
    } on FileSystemException {
      await lock.close();
      _otherBaoCode();
      return null;
    }
    ServerSocket? server;
    try {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final random = Random.secure();
      final token = [
        for (var i = 0; i < 32; i++)
          random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();
      final payload = '${server.port} $token';
      final written = File('$portPath.${server.port}');
      try {
        await written.writeAsString(payload, flush: true);
        try {
          await written.rename(portPath);
        } on FileSystemException {
          await File(portPath).writeAsString(payload, flush: true);
        }
      } finally {
        try {
          if (await written.exists()) await written.delete();
        } on FileSystemException {
          // Already renamed or cleaned up.
        }
      }
      _lock = lock;
      _token = token;
      return server;
    } on Object catch (error) {
      debugPrint('browser bridge: $error');
      await server?.close();
      await lock.close();
      return null;
    }
  }

  /// Held over [loopback] while listening: [_lockPath]'s, locked.
  RandomAccessFile? _lock;

  /// What a host says first over [loopback], as [portPath] says it: set
  /// before its server listens, and cleared once it is closed.
  String? _token;

  void _otherBaoCode() {
    _otherApp = true;
    notifyListeners();
  }

  Future<void> _stop() async {
    _started = false;
    _otherApp = false;
    final server = _server;
    _server = null;
    for (final connection in [..._connections]) {
      connection._close();
    }
    // Ours alone: another BaoCode's is left to it. Before the close, which
    // ends later: by then a start again may have bound it anew.
    if (server == null) return;
    final lock = _lock;
    try {
      File(lock != null ? portPath : socketPath).deleteSync();
    } on FileSystemException {
      // Gone.
    }
    await server.close();
    // Over loopback, let go once the port's file is gone: another BaoCode
    // may write its own then.
    _lock = null;
    _token = null;
    await lock?.close();
  }

  void _accept(Socket socket) {
    final connection = BrowserConnection._(
      this,
      socket,
      id: ++_nextConnectionId,
      token: _token,
    );
    _connections.add(connection);
  }

  void _closed(BrowserConnection connection) {
    if (!_connections.remove(connection)) return;
    if (_selectedId == connection.id) _selectedId = null;
    if (connection.browser != null) notifyListeners();
  }

  void _updated() => notifyListeners();

  // --- The host, as the browsers find it: a manifest of its in each
  // browser's folder for them (those the user has), naming the app's: on
  // macOS and Linux, written again each run, the app moved or not. On
  // Windows, the installer's: the browsers' registry keys point to the
  // manifest beside baocode.exe (windows/BrowserBridge, tool/baocode.iss),
  // and stay while BaoCode is installed; turned off, the host finds no
  // BaoCode to connect to, and the extension says so.

  /// The browsers' folders for native messaging hosts' manifests, by the
  /// folder each browser keeps its profile in.
  static List<String> _hostFolders(String home) =>
      Platform.isLinux ? _linuxHostFolders(home) : _macHostFolders(home);

  static List<String> _macHostFolders(String home) => [
    for (final browser in [
      'Google/Chrome',
      'Google/Chrome Beta',
      'Google/Chrome Dev',
      'Google/Chrome Canary',
      'Chromium',
      'Microsoft Edge',
      'Microsoft Edge Beta',
      'Microsoft Edge Dev',
      'Microsoft Edge Canary',
      'BraveSoftware/Brave-Browser',
      'BraveSoftware/Brave-Browser-Beta',
      'Vivaldi',
      'Arc/User Data',
    ])
      p.join(home, 'Library', 'Application Support', browser),
  ];

  /// On Linux, under `$XDG_CONFIG_HOME` (~/.config unset, or in a test's
  /// [home]). Snap's Chromium and Flatpak's browsers keep theirs in their
  /// sandbox, and cannot start a host outside it: [sandboxedBrowsers].
  static List<String> _linuxHostFolders(String home) {
    final xdg = BrowserBridge.home == null
        ? Platform.environment['XDG_CONFIG_HOME']
        : null;
    final config = xdg != null && xdg.isNotEmpty
        ? xdg
        : p.join(home, '.config');
    return [
      for (final browser in [
        'google-chrome',
        'google-chrome-beta',
        'google-chrome-unstable',
        'google-chrome-canary',
        'chromium',
        'microsoft-edge',
        'microsoft-edge-beta',
        'microsoft-edge-dev',
        'BraveSoftware/Brave-Browser',
        'BraveSoftware/Brave-Browser-Beta',
        'BraveSoftware/Brave-Browser-Nightly',
        'vivaldi',
        'vivaldi-snapshot',
        'net.imput.helium',
      ])
        p.join(config, browser),
    ];
  }

  /// Linux browser profile folders scanned for native messaging host manifests.
  @visibleForTesting
  static List<String> linuxHostFolders(String home) => _linuxHostFolders(home);

  /// Whether the user has, on Linux, a browser from Snap or Flatpak, whose
  /// sandbox keeps BaoCode's host out: said in Settings → Browser while
  /// none is connected.
  bool get sandboxedBrowsers {
    final home = _home;
    if (!Platform.isLinux || home == null) return false;
    return [
      p.join(home, 'snap', 'chromium'),
      for (final app in [
        'com.google.Chrome',
        'com.google.ChromeDev',
        'org.chromium.Chromium',
        'io.github.ungoogled_software.ungoogled_chromium',
        'com.microsoft.Edge',
        'com.brave.Browser',
        'com.vivaldi.Vivaldi',
      ])
        p.join(home, '.var', 'app', app),
    ].any((folder) => Directory(folder).existsSync());
  }

  static File _hostManifest(String folder) =>
      File(p.join(folder, 'NativeMessagingHosts', '$hostName.json'));

  /// The host's executable: beside the app's.
  static String get hostExecutable =>
      p.join(p.dirname(Platform.resolvedExecutable), 'baocode-browser-host');

  /// Writes the host's manifest for each browser installed: the browsers
  /// then start it for the extension.
  Future<void> installHost() async {
    final home = _home;
    if (Platform.isWindows ||
        home == null ||
        !File(hostExecutable).existsSync()) {
      return;
    }
    final manifest = const JsonEncoder.withIndent('  ').convert({
      'name': hostName,
      'description': 'BaoCode',
      'path': hostExecutable,
      'type': 'stdio',
      'allowed_origins': [
        for (final id in extensionIds) 'chrome-extension://$id/',
      ],
    });
    for (final folder in _hostFolders(home)) {
      if (!Directory(folder).existsSync()) continue;
      final file = _hostManifest(folder);
      try {
        if (file.existsSync() && file.readAsStringSync() == manifest) {
          continue;
        }
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(manifest);
      } on FileSystemException catch (error) {
        debugPrint('browser bridge: $error');
      }
    }
  }

  /// Takes the host's manifest out of each browser's folder: they start it
  /// no more. Written again by the next [start].
  Future<void> removeHost() async {
    final home = _home;
    if (Platform.isWindows || home == null || !supported) return;
    for (final folder in _hostFolders(home)) {
      try {
        final file = _hostManifest(folder);
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException catch (error) {
        debugPrint('browser bridge: $error');
      }
    }
  }

  /// Candidate Chromium User Data directories for [executable] and [browser],
  /// ordered with the matching browser family first.
  static List<String> _userDataFolders({String? executable, String? browser}) {
    final os = userDataPlatform ?? Platform.operatingSystem;
    final entries = <(List<String>, String)>[];
    switch (os) {
      case 'macos':
        final home = _home;
        if (home != null && home.isNotEmpty) {
          final support = p.join(home, 'Library', 'Application Support');
          entries.addAll([
            (['chrome canary'], p.join(support, 'Google', 'Chrome Canary')),
            (['chrome beta'], p.join(support, 'Google', 'Chrome Beta')),
            (['chrome dev'], p.join(support, 'Google', 'Chrome Dev')),
            (
              ['chrome for testing'],
              p.join(support, 'Google', 'Chrome for Testing'),
            ),
            (
              ['google chrome', 'google/chrome'],
              p.join(support, 'Google', 'Chrome'),
            ),
            (['chromium'], p.join(support, 'Chromium')),
            (['edge canary'], p.join(support, 'Microsoft Edge Canary')),
            (['edge beta'], p.join(support, 'Microsoft Edge Beta')),
            (['edge dev'], p.join(support, 'Microsoft Edge Dev')),
            (['microsoft edge', 'msedge'], p.join(support, 'Microsoft Edge')),
            (
              ['brave-browser-nightly', 'brave browser nightly'],
              p.join(support, 'BraveSoftware', 'Brave-Browser-Nightly'),
            ),
            (
              ['brave-browser-beta', 'brave browser beta'],
              p.join(support, 'BraveSoftware', 'Brave-Browser-Beta'),
            ),
            (['brave'], p.join(support, 'BraveSoftware', 'Brave-Browser')),
            (['vivaldi snapshot'], p.join(support, 'Vivaldi Snapshot')),
            (['vivaldi'], p.join(support, 'Vivaldi')),
            (['arc.app', 'arc'], p.join(support, 'Arc', 'User Data')),
            (
              ['opera gx', 'operagx'],
              p.join(support, 'com.operasoftware.OperaGX'),
            ),
            (['opera'], p.join(support, 'com.operasoftware.Opera')),
            (['yandex'], p.join(support, 'Yandex', 'YandexBrowser')),
            (['whale'], p.join(support, 'Naver', 'Whale')),
          ]);
        }
      case 'linux':
        final home = _home;
        final xdg =
            BrowserBridge.home == null && BrowserBridge.userDataPlatform == null
            ? Platform.environment['XDG_CONFIG_HOME']
            : null;
        final config = xdg != null && xdg.isNotEmpty
            ? xdg
            : (home != null && home.isNotEmpty ? p.join(home, '.config') : '');
        if (config.isNotEmpty) {
          entries.addAll([
            (
              ['chrome-canary', 'chrome canary'],
              p.join(config, 'google-chrome-canary'),
            ),
            (
              ['chrome-beta', 'chrome beta'],
              p.join(config, 'google-chrome-beta'),
            ),
            (
              ['chrome-unstable', 'chrome dev'],
              p.join(config, 'google-chrome-unstable'),
            ),
            (
              ['chrome-for-testing', 'chrome for testing'],
              p.join(config, 'google-chrome-for-testing'),
            ),
            (
              ['google-chrome', 'google/chrome', 'google chrome'],
              p.join(config, 'google-chrome'),
            ),
            (['chromium'], p.join(config, 'chromium')),
            (
              ['microsoft-edge-dev', 'edge dev'],
              p.join(config, 'microsoft-edge-dev'),
            ),
            (
              ['microsoft-edge-beta', 'edge beta'],
              p.join(config, 'microsoft-edge-beta'),
            ),
            (
              ['microsoft-edge', 'microsoft/edge', 'microsoft edge', 'msedge'],
              p.join(config, 'microsoft-edge'),
            ),
            (
              ['brave-browser-nightly'],
              p.join(config, 'BraveSoftware', 'Brave-Browser-Nightly'),
            ),
            (
              ['brave-browser-beta'],
              p.join(config, 'BraveSoftware', 'Brave-Browser-Beta'),
            ),
            (['brave'], p.join(config, 'BraveSoftware', 'Brave-Browser')),
            (['vivaldi-snapshot'], p.join(config, 'vivaldi-snapshot')),
            (['vivaldi'], p.join(config, 'vivaldi')),
            (['helium'], p.join(config, 'net.imput.helium')),
            (['opera'], p.join(config, 'opera')),
            (['yandex'], p.join(config, 'yandex-browser')),
          ]);
        }
      case 'windows':
        if (executable != null && executable.isNotEmpty) {
          final normalized = executable.replaceAll('\\', '/');
          final slash = normalized.lastIndexOf('/');
          if (slash > 0) {
            final appDir = normalized.substring(0, slash);
            final parentSlash = appDir.lastIndexOf('/');
            if (parentSlash > 0) {
              final parent = executable.substring(0, parentSlash);
              entries.add((const [], p.join(parent, 'User Data')));
            }
          }
        }
        final local =
            localAppData ??
            (Platform.isWindows ? windowsLocalAppData() : null) ??
            (BrowserBridge.home == null &&
                    BrowserBridge.userDataPlatform == null
                ? Platform.environment['LOCALAPPDATA']
                : null) ??
            (_home != null ? p.join(_home!, 'AppData', 'Local') : null);
        if (local != null && local.isNotEmpty) {
          entries.addAll([
            (
              ['chrome sxs', 'chrome canary'],
              p.join(local, 'Google', 'Chrome SxS', 'User Data'),
            ),
            (
              ['chrome beta'],
              p.join(local, 'Google', 'Chrome Beta', 'User Data'),
            ),
            (
              ['chrome dev'],
              p.join(local, 'Google', 'Chrome Dev', 'User Data'),
            ),
            (
              ['chrome for testing'],
              p.join(local, 'Google', 'Chrome for Testing', 'User Data'),
            ),
            (
              ['google/chrome', 'google chrome'],
              p.join(local, 'Google', 'Chrome', 'User Data'),
            ),
            (
              ['centbrowser', 'cent browser'],
              p.join(local, 'CentBrowser', 'User Data'),
            ),
            (['chromium'], p.join(local, 'Chromium', 'User Data')),
            (
              ['edge sxs', 'edge canary'],
              p.join(local, 'Microsoft', 'Edge SxS', 'User Data'),
            ),
            (
              ['edge beta'],
              p.join(local, 'Microsoft', 'Edge Beta', 'User Data'),
            ),
            (['edge dev'], p.join(local, 'Microsoft', 'Edge Dev', 'User Data')),
            (
              ['microsoft/edge', 'microsoft edge', 'msedge'],
              p.join(local, 'Microsoft', 'Edge', 'User Data'),
            ),
            (
              ['brave-browser-nightly'],
              p.join(
                local,
                'BraveSoftware',
                'Brave-Browser-Nightly',
                'User Data',
              ),
            ),
            (
              ['brave-browser-beta'],
              p.join(local, 'BraveSoftware', 'Brave-Browser-Beta', 'User Data'),
            ),
            (
              ['brave'],
              p.join(local, 'BraveSoftware', 'Brave-Browser', 'User Data'),
            ),
            (['vivaldi'], p.join(local, 'Vivaldi', 'User Data')),
            (
              ['arc'],
              p.join(
                local,
                'Packages',
                'TheBrowserCompany.Arc_ttt1ap7aakyb4',
                'LocalCache',
                'Local',
                'Arc',
                'User Data',
              ),
            ),
            (['arc'], p.join(local, 'Arc', 'User Data')),
            (
              ['opera gx', 'operagx'],
              p.join(local, 'Opera Software', 'Opera GX Stable'),
            ),
            (['opera'], p.join(local, 'Opera Software', 'Opera Stable')),
            (['yandex'], p.join(local, 'Yandex', 'YandexBrowser', 'User Data')),
            (['whale'], p.join(local, 'Naver', 'Naver Whale', 'User Data')),
            (['qqbrowser'], p.join(local, 'Tencent', 'QQBrowser', 'User Data')),
            (['360chrome'], p.join(local, '360Chrome', 'Chrome', 'User Data')),
            (['360se'], p.join(local, '360se6', 'User Data')),
          ]);
        }
        final roaming =
            BrowserBridge.localAppData == null &&
                BrowserBridge.home == null &&
                BrowserBridge.userDataPlatform == null
            ? Platform.environment['APPDATA']
            : null;
        if (roaming != null && roaming.isNotEmpty) {
          entries.addAll([
            (
              ['opera gx', 'operagx'],
              p.join(roaming, 'Opera Software', 'Opera GX Stable'),
            ),
            (['opera'], p.join(roaming, 'Opera Software', 'Opera Stable')),
          ]);
        }
    }
    final clue = '${executable ?? ''} ${browser ?? ''}'
        .replaceAll('\\', '/')
        .toLowerCase();
    final matched = <String>[];
    final rest = <String>[];
    final seen = <String>{};
    for (final (hints, folder) in entries) {
      if (!seen.add(folder)) continue;
      if (hints.isEmpty || hints.any(clue.contains)) {
        matched.add(folder);
      } else {
        rest.add(folder);
      }
    }
    return [...matched, ...rest];
  }
}

/// A tab of a browser's.
@immutable
class BrowserTab {
  const BrowserTab(this.browser, this.tabId);

  final BrowserConnection browser;
  final int tabId;

  @override
  bool operator ==(Object other) =>
      other is BrowserTab &&
      identical(other.browser, browser) &&
      other.tabId == tabId;

  @override
  int get hashCode => Object.hash(identityHashCode(browser), tabId);
}

/// What a browser told: [event] (`cdp`, `tab`, `closed`, `detached`,
/// `unshared`) and the rest of the message.
class BrowserEvent {
  const BrowserEvent(this.connection, this.event, this.message);

  final BrowserConnection connection;
  final String event;
  final Map<String, Object?> message;

  int? get tabId => message['tabId'] as int?;
}

/// A browser's extension, through its host.
class BrowserConnection {
  BrowserConnection._(
    this._bridge,
    this._socket, {
    required this.id,
    String? token,
  }) : _token = token {
    _socket.listen(
      _read,
      onDone: _close,
      onError: (Object _) => _close(),
      cancelOnError: true,
    );
    if (token != null) _unproven = Timer(const Duration(seconds: 5), _close);
  }

  final BrowserBridge _bridge;
  final Socket _socket;

  /// Monotonic connection number within this [BrowserBridge] session, used to
  /// tell apart two connections that would otherwise share the same label.
  final int id;

  /// Over loopback, the token its host has yet to say, in its hello, before
  /// anything is taken from it: let go in a while without it ([_unproven]).
  String? _token;
  Timer? _unproven;

  /// The most an unproven host's message may be: its hello's.
  static const _helloLimit = 4096;

  /// The extension's origin, as the browser told its host.
  String? origin;

  /// Its name (`Google Chrome`, `Microsoft Edge`…), once the extension
  /// said hello; null till then (its host connects before it).
  String? browser;

  /// The extension's version.
  String? version;

  /// The [BrowserBridge.protocol] the extension speaks: 1 for one from
  /// before it said.
  int protocol = 1;

  bool get compatible => protocol == BrowserBridge.protocol;

  /// What the extension may be asked beyond the first methods (its
  /// CAPABILITIES): `cdp.session`, `call`, `subscribe`, `configure`. A new
  /// one comes with a new version of the extension, the protocol the same:
  /// what uses it asks [can] first.
  Set<String> capabilities = const {};

  bool can(String capability) => capabilities.contains(capability);

  /// Whether the user let the extension reach file:// pages and local files
  /// (its "Allow access to file URLs"): null for one from before it said.
  bool? fileAccess;

  /// The browser's executable, as its host said: the folder tells a browser
  /// that borrows another's name (Cent Browser's extension says Google
  /// Chrome). Null for one from before the host said.
  String? executable;

  /// The browser's engine and its version, as the extension said:
  /// `Chromium 116.0.5845.188` under the browsers here.
  String? engine;

  /// The persistent random mark the extension kept in its profile's IndexedDB,
  /// sent in its `hello` to identify the profile even when its User Data folder
  /// is outside the standard locations; null for older extensions (0.2.1) or
  /// when IndexedDB is unavailable.
  String? profileToken;

  /// A fresh random probe flushed to this profile's IndexedDB right before
  /// `hello`, used to locate [profileDir] in the active WAL log without relying
  /// on compacted `.ldb` segments or risking collisions on cloned profiles.
  String? profileProbe;

  /// The Chromium User Data directory containing [profileDir], once located on
  /// disk; null until resolved or unknown.
  String? userDataDir;

  /// The Chromium profile directory name (`Default`, `Profile 12`…), once
  /// located on disk from [profileProbe] or [profileToken]; null until resolved
  /// or unknown.
  String? profileDir;

  /// The profile's display name (`主号`, `用户1`…), from `Local State`'s
  /// `profile.info_cache` (or `<ProfileDir>/Preferences`).
  String? profileName;

  /// The signed-in account email (`1995kaikai@gmail.com`…), from `Local State`'s
  /// `profile.info_cache` (`user_name`, or `<ProfileDir>/Preferences`).
  String? profileEmail;

  /// The browser's own name, without its profile: its executable's where
  /// that says one (Cent Browser's chrome.exe is not Chrome's), the
  /// extension's brand otherwise.
  String get browserName => _nameOf(executable) ?? browser ?? 'Browser';

  /// The profile's human-readable summary (`主号 · 1995kaikai@gmail.com` or
  /// `主号`), once resolved; null when unknown.
  String? get profileLabel {
    final name = profileName?.trim();
    final email = profileEmail?.trim();
    final parts = [
      if (name != null && name.isNotEmpty) name,
      if (email != null && email.isNotEmpty && email != name) email,
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    final dir = profileDir?.trim();
    if (dir != null && dir.isNotEmpty) return dir;
    return null;
  }

  /// The browser's name, enriched with its profile when known
  /// (`Google Chrome (主号 · 1995kaikai@gmail.com)` or `Google Chrome (主号)`),
  /// falling back to [browserName] for older extensions or unknown folders.
  String get displayName => switch (profileLabel) {
    final profile? => '$browserName ($profile)',
    null => browserName,
  };

  /// The value kept in `settings.json`'s `browser.preferred` to choose this
  /// specific browser and profile (`<executable>|<profileDir>`, or
  /// `<executable>|token:<profileToken>` when the profile folder is unknown, or
  /// `<executable>` alone for older extensions).
  String? get preferenceId {
    final path = executable?.trim();
    final dir = profileDir?.trim();
    final token = profileToken?.trim();
    final qualifier = dir != null && dir.isNotEmpty
        ? dir
        : (token != null && token.isNotEmpty
              ? '${BrowserBridge._tokenPreferencePrefix}$token'
              : null);
    if (path != null && path.isNotEmpty) {
      return qualifier != null ? '$path|$qualifier' : path;
    }
    if (qualifier != null) return '|$browserName|$qualifier';
    return null;
  }

  /// The browsers whose executable says their name, which the extension
  /// may not (Cent Browser's, Google Chrome's): a part of the path, and
  /// the name.
  static const _names = [
    ('centbrowser', 'Cent Browser'),
    ('helium', 'Helium'),
    ('brave', 'Brave'),
    ('vivaldi', 'Vivaldi'),
    ('microsoft edge', 'Microsoft Edge'),
    ('microsoft/edge', 'Microsoft Edge'),
    ('msedge', 'Microsoft Edge'),
    ('google chrome', 'Google Chrome'),
    ('google/chrome', 'Google Chrome'),
    ('google-chrome', 'Google Chrome'),
    ('chromium', 'Chromium'),
    ('arc.app', 'Arc'),
    ('opera', 'Opera'),
    ('qqbrowser', 'QQ Browser'),
    ('360se', '360 Browser'),
    ('360chrome', '360 Browser'),
    ('sogou', 'Sogou Explorer'),
    ('yandex', 'Yandex'),
    ('whale', 'Naver Whale'),
    ('ucbrowser', 'UC Browser'),
  ];

  static String? _nameOf(String? path) {
    if (path == null || path.isEmpty) return null;
    final lower = path.replaceAll('\\', '/').toLowerCase();
    for (final (part, name) in _names) {
      if (lower.contains(part)) return name;
    }
    return null;
  }

  /// What to tell when [fileAccess] is false: only the user can turn it on.
  static const fileAccessHelp =
      'The browser does not let BaoCode\'s extension reach local files. Ask '
      'the user to open chrome://extensions, click Details on BaoCode and '
      'turn on "Allow access to file URLs" (then try again; the extension '
      'reloads).';

  int _lastId = 0;
  final Map<int, Completer<Object?>> _pending = {};
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _closed = false;

  /// Asks the extension [method] (see background.js): its result, or an
  /// error thrown with what it said.
  Future<Object?> request(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
  ]) {
    if (_closed) {
      return Future.error(StateError('The browser is no longer connected.'));
    }
    final id = ++_lastId;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _write({'id': id, 'method': method, 'params': params});
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('The browser did not answer $method.');
      },
    );
  }

  /// Asks a shared tab's page [method] of the DevTools protocol; with
  /// [sessionId], a session of the tab's (a frame's or a worker's, attached
  /// to with Target.setAutoAttach, flatten: [can] `cdp.session`).
  Future<Map<String, Object?>> cdp(
    int tabId,
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
    String? sessionId,
  ]) async {
    final result = await request('cdp', {
      'tabId': tabId,
      'method': method,
      'params': params,
      'sessionId': ?sessionId,
    }, timeout);
    return (result as Map?)?.cast<String, Object?>() ?? {};
  }

  /// Calls the browser's `chrome.<api>` (`tabs.update`, `windows.get`…, of
  /// tabs, windows and tab groups) with [args], as the extension lets it:
  /// on shared tabs alone, answering of them alone ([can] `call`).
  Future<Object?> call(String api, [List<Object?> args = const []]) =>
      request('call', {'api': api, 'args': args});

  /// Has the browser's [events] (`tabs.onActivated`…) told, of the shared
  /// tabs, as `chrome` events ([can] `subscribe`): those it passes on.
  Future<List<String>> subscribe(List<String> events) async => [
    for (final event in await request('subscribe', {'events': events}) as List)
      '$event',
  ];

  /// Tells the extension how BaoCode wants it ([can] `configure`):
  /// `followOpeners`, whether a tab a shared one opens is shared (on).
  Future<void> configure(Map<String, Object?> config) =>
      request('configure', config);

  void _write(Map<String, Object?> message) {
    final body = utf8.encode(jsonEncode(message));
    final header = ByteData(4)..setUint32(0, body.length, Endian.little);
    _socket
      ..add(header.buffer.asUint8List())
      ..add(body);
  }

  /// How many bytes [_buffer] must have for a whole message to be in it:
  /// a header's, then, once that is in, its message's too.
  int _wanted = 4;

  void _read(Uint8List data) {
    _buffer.add(data);
    // Not taking the bytes before a message is all there: taken at every
    // chunk, a big message (a screenshot's, a page's) was copied over and
    // over, seconds of the main thread for some megabytes.
    if (_buffer.length < _wanted) return;
    final bytes = _buffer.takeBytes();
    _wanted = 4;
    var offset = 0;
    while (bytes.length - offset >= 4) {
      final length = ByteData.sublistView(
        bytes,
        offset,
        offset + 4,
      ).getUint32(0, Endian.little);
      if (_token != null && length > _helloLimit) {
        _close();
        return;
      }
      if (bytes.length - offset - 4 < length) {
        _wanted = 4 + length;
        break;
      }
      final body = Uint8List.sublistView(
        bytes,
        offset + 4,
        offset + 4 + length,
      );
      offset += 4 + length;
      try {
        if (jsonDecode(utf8.decode(body))
            case final Map<String, Object?> message) {
          _received(message);
        }
      } on FormatException {
        // Not a message.
      }
      if (_closed) return;
    }
    if (offset < bytes.length) {
      _buffer.add(Uint8List.sublistView(bytes, offset));
    }
  }

  void _received(Map<String, Object?> message) {
    if (_token != null) {
      // Its host's hello first, with the token: else not a host of ours.
      if (message['type'] != 'hello' || message['token'] != _token) {
        _close();
        return;
      }
      _token = null;
      _unproven?.cancel();
    }
    if (message['id'] case final int id when message['type'] == null) {
      final completer = _pending.remove(id);
      if (completer == null) return;
      if (message['error'] case final String error) {
        completer.completeError(BrowserError(error));
      } else {
        completer.complete(message['result']);
      }
      return;
    }
    switch (message['type']) {
      case 'hello' when message['origin'] != null:
        // The host's: who started it, and the browser it runs in.
        origin = message['origin'] as String?;
        final allowed = BrowserBridge.extensionIds.any(
          (id) => origin == 'chrome-extension://$id/',
        );
        if (!allowed) _close();
        if (message['path'] case final String path
            when path.trim().isNotEmpty) {
          executable = path.trim();
        }
      case 'hello':
        browser = message['browser'] as String? ?? 'Browser';
        version = message['version'] as String?;
        fileAccess = message['fileAccess'] as bool?;
        if (message['engine'] case final String engine
            when engine.trim().isNotEmpty) {
          this.engine = engine.trim();
        }
        protocol = (message['protocol'] as num?)?.toInt() ?? 1;
        capabilities = {
          for (final capability in message['capabilities'] as List? ?? [])
            '$capability',
        };
        profileToken = switch (message['profileToken']) {
          final String token when token.trim().length >= 8 => token.trim(),
          _ => null,
        };
        profileProbe = switch (message['profileProbe']) {
          final String probe when probe.trim().length >= 8 => probe.trim(),
          _ => null,
        };
        if (profileToken case final token? when profileProbe == null) {
          _closeDuplicates(profileToken: token);
        }
        _bridge._connected();
        if ((profileProbe ?? profileToken) case final needle?) {
          unawaited(_resolveProfile(needle, token: profileToken));
        }
      case 'event':
        final event = message['event'] as String? ?? '';
        _bridge._events.add(BrowserEvent(this, event, message));
    }
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _unproven?.cancel();
    _socket.destroy();
    for (final completer in _pending.values) {
      completer.completeError(
        StateError('The browser is no longer connected.'),
      );
    }
    _pending.clear();
    _bridge._closed(this);
  }

  void _closeDuplicates({String? profileToken, bool resolvedProfile = false}) {
    for (final existing in [..._bridge._connections]) {
      if (identical(existing, this)) continue;
      final sameResolved =
          resolvedProfile &&
          userDataDir != null &&
          profileDir != null &&
          existing.profileDir?.toLowerCase() == profileDir!.toLowerCase() &&
          BrowserBridge._samePath(existing.userDataDir, userDataDir) &&
          _sameExecutable(existing.executable, executable);
      final sameUnresolvedToken =
          !resolvedProfile &&
          profileToken != null &&
          existing.profileToken == profileToken &&
          existing.profileDir == null &&
          _sameExecutable(existing.executable, executable);
      if (sameResolved || sameUnresolvedToken) {
        existing._close();
      }
    }
  }

  static bool _sameExecutable(String? a, String? b) {
    final aEmpty = a == null || a.isEmpty;
    final bEmpty = b == null || b.isEmpty;
    if (aEmpty && bEmpty) return true;
    return BrowserBridge._samePath(a, b);
  }

  Future<void> _resolveProfile(String needle, {String? token}) async {
    final extIds = <String>[
      if (origin case final String o)
        ?RegExp(r'^chrome-extension://([^/]+)/?$').firstMatch(o)?[1],
      ...BrowserBridge.extensionIds,
    ];
    final seenIds = <String>{};
    final uniqueExtIds = [
      for (final id in extIds)
        if (seenIds.add(id)) id,
    ];
    const retryDelays = [
      Duration(milliseconds: 120),
      Duration(milliseconds: 500),
    ];
    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      if (_closed ||
          (profileProbe ?? profileToken) != needle ||
          profileToken != token) {
        return;
      }
      final folders = BrowserBridge._userDataFolders(
        executable: executable,
        browser: browser,
      );
      if (folders.isEmpty) break;
      _ResolvedProfile? resolved;
      try {
        resolved = await Isolate.run(
          () => _scanProfileToken(
            userDataDirs: folders,
            extensionIds: uniqueExtIds,
            token: needle,
          ),
        ).timeout(const Duration(seconds: 3));
      } on Object {
        break;
      }
      if (_closed ||
          (profileProbe ?? profileToken) != needle ||
          profileToken != token) {
        return;
      }
      if (resolved != null) {
        userDataDir = resolved.userDataDir;
        profileDir = resolved.profileDir;
        profileName = resolved.profileName;
        profileEmail = resolved.profileEmail;
        _closeDuplicates(resolvedProfile: true);
        _bridge._updated();
        return;
      }
      if (attempt < retryDelays.length) {
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
    if (_closed ||
        (profileProbe ?? profileToken) != needle ||
        profileToken != token) {
      return;
    }
    if (profileProbe != null && token != null) {
      _closeDuplicates(profileToken: token);
    }
  }
}

typedef _ResolvedProfile = ({
  String userDataDir,
  String profileDir,
  String? profileName,
  String? profileEmail,
});

/// Scans [userDataDirs] off the UI isolate for the unique profile whose
/// extension IndexedDB files (LevelDB or SQLite) hold [token] (in ASCII or
/// UTF-16), then reads its name and email from `Local State` (or
/// `<ProfileDir>/Preferences`). Returns null if absent or ambiguous across
/// multiple profile directories.
_ResolvedProfile? _scanProfileToken({
  required List<String> userDataDirs,
  required List<String> extensionIds,
  required String token,
}) {
  if (token.isEmpty || token.length > 256) return null;
  final ascii = Uint8List.fromList(utf8.encode(token));
  final units = token.codeUnits;
  final utf16Le = Uint8List(units.length * 2);
  final utf16Be = Uint8List(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    utf16Le[i * 2] = u & 0xFF;
    utf16Le[i * 2 + 1] = (u >> 8) & 0xFF;
    utf16Be[i * 2] = (u >> 8) & 0xFF;
    utf16Be[i * 2 + 1] = u & 0xFF;
  }

  const maxFileBytes = 4 << 20; // 4 MB per LevelDB segment
  const maxTotalBytes = 32 << 20; // 32 MB total scan budget
  var scannedBytes = 0;
  ({String userDataDir, String profileDir})? match;

  bool matchesToken(Uint8List bytes) =>
      _containsBytes(bytes, ascii) ||
      _containsBytes(bytes, utf16Le) ||
      _containsBytes(bytes, utf16Be);

  int fileRank(String path) {
    final lower = p.basename(path).toLowerCase();
    return lower.endsWith('.log') || lower.endsWith('.sqlite-wal') ? 0 : 1;
  }

  for (final userDataPath in userDataDirs) {
    if (scannedBytes >= maxTotalBytes) break;
    final userDataDir = Directory(userDataPath);
    if (!userDataDir.existsSync()) continue;
    List<FileSystemEntity> children;
    try {
      children = userDataDir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final child in children) {
      if (scannedBytes >= maxTotalBytes) break;
      if (child is! Directory) continue;
      final idbRoot = Directory(p.join(child.path, 'IndexedDB'));
      if (!idbRoot.existsSync()) continue;
      final files = <File>[];
      for (final extId in extensionIds) {
        final prefix = 'chrome-extension_${extId}_0.indexeddb';
        final leveldb = Directory(p.join(idbRoot.path, '$prefix.leveldb'));
        if (leveldb.existsSync()) {
          try {
            for (final entry in leveldb.listSync(followLinks: false)) {
              if (entry is! File) continue;
              final lower = p.basename(entry.path).toLowerCase();
              if (lower.endsWith('.log') ||
                  lower.endsWith('.ldb') ||
                  lower.endsWith('.sst')) {
                files.add(entry);
              }
            }
          } on FileSystemException {
            // Ignore unreadable segments.
          }
        }
        for (final suffix in const ['.sqlite-wal', '.sqlite']) {
          final sqlite = File(p.join(idbRoot.path, '$prefix$suffix'));
          if (sqlite.existsSync()) files.add(sqlite);
        }
      }
      if (files.isEmpty) continue;
      // Check active WAL segments (`.log`, `.sqlite-wal`) before compacted
      // files, newest filename first.
      files.sort((a, b) {
        final rank = fileRank(a.path).compareTo(fileRank(b.path));
        if (rank != 0) return rank;
        return p
            .basename(b.path)
            .toLowerCase()
            .compareTo(p.basename(a.path).toLowerCase());
      });
      for (final file in files) {
        if (scannedBytes >= maxTotalBytes) break;
        final bytes = _readCappedBytes(file, maxFileBytes);
        if (bytes == null || bytes.isEmpty) continue;
        scannedBytes += bytes.length;
        if (matchesToken(bytes)) {
          if (match != null) return null;
          match = (
            userDataDir: userDataDir.path,
            profileDir: p.basename(child.path),
          );
          break;
        }
      }
    }
  }
  if (match == null) return null;
  final meta = _readProfileMetadata(match.userDataDir, match.profileDir);
  return (
    userDataDir: match.userDataDir,
    profileDir: match.profileDir,
    profileName: meta.name,
    profileEmail: meta.email,
  );
}

Uint8List? _readCappedBytes(File file, int maxBytes) {
  RandomAccessFile? raf;
  try {
    raf = file.openSync();
    final length = raf.lengthSync();
    if (length <= 0) return null;
    if (length <= maxBytes) return raf.readSync(length);
    // If a segment exceeds the cap, inspect both head and tail so recent
    // appends at the end of a WAL log are never missed.
    final half = maxBytes ~/ 2;
    final head = raf.readSync(half);
    raf.setPositionSync(length - half);
    final tail = raf.readSync(half);
    final combined = Uint8List(head.length + tail.length)
      ..setRange(0, head.length, head)
      ..setRange(head.length, head.length + tail.length, tail);
    return combined;
  } on FileSystemException {
    return null;
  } finally {
    try {
      raf?.closeSync();
    } on FileSystemException {
      // Ignore close error.
    }
  }
}

bool _containsBytes(Uint8List haystack, Uint8List needle) {
  final n = needle.length;
  if (n == 0) return true;
  final limit = haystack.length - n;
  if (limit < 0) return false;
  final first = needle[0];
  for (var i = 0; i <= limit; i++) {
    if (haystack[i] != first) continue;
    var j = 1;
    while (j < n && haystack[i + j] == needle[j]) {
      j++;
    }
    if (j == n) return true;
  }
  return false;
}

({String? name, String? email}) _readProfileMetadata(
  String userDataPath,
  String profileDir,
) {
  const maxJsonBytes = 16 << 20;
  String? nonEmpty(Object? value) => switch (value) {
    final String text when text.trim().isNotEmpty => text.trim(),
    _ => null,
  };

  Map<String, Object?>? readJson(String path) {
    final file = File(path);
    final bytes = _readCappedBytes(file, maxJsonBytes);
    if (bytes == null) return null;
    try {
      if (bytes.length == maxJsonBytes && file.lengthSync() > maxJsonBytes) {
        return null;
      }
      if (jsonDecode(utf8.decode(bytes, allowMalformed: true))
          case final Map<String, Object?> map) {
        return map;
      }
    } on Object {
      return null;
    }
    return null;
  }

  String? name;
  String? email;

  if (readJson(p.join(userDataPath, 'Local State')) case final localState?) {
    final profile = localState['profile'];
    final cache = profile is Map ? profile['info_cache'] : null;
    final entry = cache is Map ? cache[profileDir] : null;
    if (entry is Map) {
      name =
          nonEmpty(entry['name']) ??
          nonEmpty(entry['shortcut_name']) ??
          nonEmpty(entry['gaia_name']);
      email = nonEmpty(entry['user_name']);
    }
  }

  if (name == null || email == null) {
    if (readJson(p.join(userDataPath, profileDir, 'Preferences'))
        case final prefs?) {
      final profile = prefs['profile'];
      if (profile is Map) {
        name ??= nonEmpty(profile['name']);
        email ??= nonEmpty(profile['user_name']);
      }
      if (email == null && prefs['account_info'] is List) {
        for (final item in prefs['account_info'] as List) {
          if (item is Map) {
            email = nonEmpty(item['email']);
            if (email != null) break;
          }
        }
      }
      if (email == null) {
        final services = (prefs['google'] is Map)
            ? (prefs['google'] as Map)['services']
            : null;
        if (services is Map) {
          email =
              nonEmpty(services['username']) ??
              nonEmpty(services['last_username']);
        }
      }
    }
  }

  return (name: name, email: email);
}

/// What the extension answered for a request it could not do.
class BrowserError implements Exception {
  const BrowserError(this.message);

  final String message;

  @override
  String toString() => message;
}
