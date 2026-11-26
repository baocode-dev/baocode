import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/data_dir.dart';
import 'embedded_browser.dart';

/// The built-in browser's download, for one machine: where it is, how big,
/// what its SHA-256 is.
typedef BrowserPluginFile = ({Uri url, int size, String sha256});

/// The built-in browser as a plugin (Settings → Plugins): the app carries
/// its own part (libbaocef.dylib and the helpers, macos/BaoCef), but not
/// CEF's framework, a hundred-odd MB, which is downloaded from
/// dl.baocode.dev once the user asks for it (macos/BaoCef/package.sh makes
/// it, cef-plugin.yml puts it there), into the data directory's
/// `tools/cef/<version>/`, and turned on and off there. One version, the
/// one the app was built against ([version], macos/BaoCef/cef.sh's).
/// `installed.json` there says which is installed and whether it is on.
/// CEF, once started, stays on the framework it was started with until the
/// app quits: turned off then, the browser goes but its processes stay
/// ([restartNeeded]).
class BrowserPlugin extends ChangeNotifier {
  BrowserPlugin({
    required this.root,
    required this.browser,
    Uri? manifest,
    HttpClient Function()? client,
    String? arch,
    this.timeout = const Duration(seconds: 30),
  }) : manifest = manifest ?? manifestUrl,
       _client = client ?? _proxied,
       _arch = arch ?? _archOf(Abi.current());

  /// The app's, on macOS, in builds with the browser's part; none elsewhere.
  static BrowserPlugin? get current => _current ??= Platform.isMacOS
      ? BrowserPlugin(
          root: p.join(DataDirectory.current.path, 'tools', 'cef'),
          browser: EmbeddedBrowser.instance,
          // For trying a build of the plugin before it is published.
          manifest: switch (Platform.environment['BAOCODE_CEF_MANIFEST']) {
            final String url when url.isNotEmpty => Uri.parse(url),
            _ => null,
          },
        )
      : null;
  static BrowserPlugin? _current;

  /// CEF's version, as macos/BaoCef/cef.sh pins it (without its build):
  /// the one the app's part was built against, the only one it takes.
  static const version = '156.0.31';

  static final manifestUrl = Uri.parse(
    'https://dl.baocode.dev/tools/cef/$version/manifest.json',
  );

  static String? _archOf(Abi abi) => switch (abi) {
    Abi.macosArm64 => 'arm64',
    Abi.macosX64 => 'x64',
    _ => null,
  };

  static HttpClient _proxied() =>
      HttpClient()..findProxy = NetworkProxy.instance.findProxy;

  /// Where the versions are (`<version>/`), and `installed.json`.
  final String root;

  final EmbeddedBrowser browser;

  /// Names the downloads: `{version, files: {arm64|x64: {url, size,
  /// sha256}}}`.
  final Uri manifest;

  final HttpClient Function() _client;

  /// `arm64` or `x64`: the download this machine takes.
  final String? _arch;

  /// For connecting, and for a download that stops sending.
  final Duration timeout;

  File get _record => File(p.join(root, 'installed.json'));

  String get _folder => p.join(root, version);

  /// The framework, where the download unzips it.
  String get framework =>
      p.join(_folder, 'Chromium Embedded Framework.framework');

  /// Whether this app and system can have it (see
  /// [EmbeddedBrowser.supported]): false until [init] says.
  bool get supported => browser.supported && _arch != null;

  /// Whether it is downloaded.
  bool get installed => _installed;
  bool _installed = false;

  /// Whether it is on (the browser shown): once installed, until turned off.
  bool get enabled => _installed && _enabled;
  bool _enabled = false;

  /// Turned off or deleted after CEF started this run: its processes go
  /// once the app quits.
  bool get restartNeeded => browser.running && !enabled;

  /// What it downloads, once [check] has read it.
  BrowserPluginFile? get file => _file;
  BrowserPluginFile? _file;

  bool get busy => _busy;
  bool _busy = false;

  /// How much of it has come (0 to 1), while downloading.
  double? get progress => _progress;
  double? _progress;

  /// Why the last download or change failed.
  String? get error => _error;
  String? _error;

  /// Reads what is installed and, where it is on, gives the browser its
  /// framework; the versions not installed (another version's, one deleted
  /// while CEF ran) are removed. Once.
  Future<void> init() => _inited ??= _init();
  Future<void>? _inited;

  Future<void> _init() async {
    await browser.init();
    if (!supported) return;
    try {
      final json = jsonDecode(await _record.readAsString());
      if (json case {'version': version, 'enabled': final bool enabled}
          when Directory(framework).existsSync()) {
        _installed = true;
        _enabled = enabled;
      }
    } on Object {
      // None, or not one this wrote.
    }
    await _prune(keep: _installed ? version : null);
    if (enabled) await browser.useFramework(framework);
    notifyListeners();
  }

  /// Reads the manifest, for the download's size: once, unless [force].
  Future<void> check({bool force = false}) async {
    if (!supported || (_file != null && !force)) return;
    try {
      _file = parse(await _fetchJson(manifest), _arch!);
    } on Object catch (error) {
      debugPrint('Browser plugin: no manifest: $error');
    }
    notifyListeners();
  }

  /// The download for [arch] in [json], the manifest; none when it names
  /// none, or names another version.
  @visibleForTesting
  static BrowserPluginFile? parse(Object? json, String arch) {
    if (json case {
      'version': version,
      'files': final Map<Object?, Object?> files,
    }) {
      if (files[arch] case {
        'url': final String url,
        'size': final int size,
        'sha256': final String sha256,
      }) {
        return (url: Uri.parse(url), size: size, sha256: sha256.toLowerCase());
      }
    }
    return null;
  }

  /// Downloads it, checks it, unzips it, and turns it on.
  Future<void> install() => _busyWith(() async {
    _progress = 0;
    notifyListeners();
    // Deleted while CEF ran on it: still there, as it was checked.
    if (!Directory(framework).existsSync() || !browser.running) {
      if (_file == null) await check(force: true);
      final file = _file;
      if (file == null) {
        throw StateError('dl.baocode.dev could not be reached');
      }
      await _download(file);
    }
    _installed = true;
    _enabled = true;
    await _write();
    await _use();
  });

  /// Turns it on or off: off, its tabs close.
  Future<void> setEnabled(bool on) => _busyWith(() async {
    if (!_installed) return;
    _enabled = on;
    await _write();
    await _use();
  });

  /// Deletes it: now, unless CEF runs on it (then once the app starts
  /// again).
  Future<void> uninstall() => _busyWith(() async {
    _installed = false;
    _enabled = false;
    if (await _record.exists()) await _record.delete();
    await _use();
    if (!browser.running) await _prune();
  });

  Future<void> _use() async {
    final ok = await browser.useFramework(enabled ? framework : null);
    if (enabled && !ok) {
      throw StateError('The browser could not take $framework');
    }
  }

  Future<void> _busyWith(Future<void> Function() work) async {
    if (_busy || !supported) return;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await work();
    } on Object catch (error) {
      _error = '$error';
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<void> _write() async {
    await Directory(root).create(recursive: true);
    await _record.writeAsString(
      jsonEncode({'version': version, 'enabled': _enabled}),
      flush: true,
    );
  }

  Future<Object?> _fetchJson(Uri url) async {
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('${response.statusCode}', uri: url);
      }
      return jsonDecode(
        await response.transform(utf8.decoder).join().timeout(timeout),
      );
    } finally {
      client.close();
    }
  }

  /// [file] into `<version>.zip.part` beside the versions, checked as it
  /// comes, then unzipped (ditto, as the Finder does) into `<version>/`.
  Future<void> _download(BrowserPluginFile file) async {
    await Directory(root).create(recursive: true);
    final zip = File(p.join(root, '$version.zip.part'));
    final unzipped = Directory(p.join(root, '$version.part'));
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(file.url);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('${response.statusCode}', uri: file.url);
      }
      final digest = _DigestSink();
      final hashing = crypto.sha256.startChunkedConversion(digest);
      final out = zip.openWrite();
      var length = 0;
      try {
        await for (final chunk in response.timeout(timeout)) {
          hashing.add(chunk);
          out.add(chunk);
          length += chunk.length;
          _progress = (length / file.size).clamp(0, 1).toDouble();
          notifyListeners();
        }
      } finally {
        await out.close();
      }
      hashing.close();
      if (length != file.size || '${digest.value}' != file.sha256) {
        throw StateError(
          'What was downloaded is not the one named (${file.url})',
        );
      }
      if (await unzipped.exists()) await unzipped.delete(recursive: true);
      final result = await Process.run('ditto', [
        '-x',
        '-k',
        zip.path,
        unzipped.path,
      ]);
      if (result.exitCode != 0) {
        throw ProcessException('ditto', const [], '${result.stderr}');
      }
      final folder = Directory(_folder);
      if (await folder.exists()) await folder.delete(recursive: true);
      await unzipped.rename(folder.path);
      if (!Directory(framework).existsSync()) {
        throw StateError('The download has no framework in it');
      }
    } finally {
      client.close();
      if (await zip.exists()) await zip.delete();
      if (await unzipped.exists()) await unzipped.delete(recursive: true);
    }
  }

  /// Removes what is there but [keep]'s folder and the record.
  Future<void> _prune({String? keep}) async {
    final dir = Directory(root);
    if (!await dir.exists()) return;
    await for (final entry in dir.list()) {
      final name = p.basename(entry.path);
      if (name == keep || name == 'installed.json') continue;
      try {
        await entry.delete(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint('Browser plugin: ${entry.path} stays: ${error.message}');
      }
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}
