import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/data_dir.dart';
import 'community_plugins_catalog.dart';
import 'plugin_manifest.dart';

const _connectTimeout = Duration(seconds: 5);
const _readTimeout = Duration(seconds: 8);
const _totalDeadline = Duration(seconds: 20);
const _maxRedirects = 3;
const _maxIndexBytes = 512 * 1024;
const _maxIconBytes = 256 * 1024;
const _maxReadmeBytes = 256 * 1024;

String _defaultCacheDir() =>
    p.join(DataDirectory.current.cacheDir, 'community-plugins');

HttpClient _defaultHttpClient() =>
    HttpClient()..findProxy = NetworkProxy.instance.findProxy;

/// Reads the last cached community plugin `index.json` from disk without
/// hitting the network.
Future<CommunityCatalogResult> readCachedCommunityCatalog({
  String? cacheDir,
  Set<String> officialIds = const {},
}) async {
  final dir = cacheDir ?? _defaultCacheDir();
  final indexFile = File(p.join(dir, 'index.json'));
  final iconsPath = p.join(dir, 'icons');
  final text = await _readTextBounded(indexFile, _maxIndexBytes);
  if (text == null) {
    return (entries: const <CatalogEntry>[], iconDir: null, fromCache: true);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return (entries: const <CatalogEntry>[], iconDir: null, fromCache: true);
  }
  final entries = CommunityPluginsCatalog.parseList(
    decoded,
    officialIds: officialIds,
  );
  final hasIconsDir = Directory(iconsPath).existsSync();
  return (
    entries: entries,
    iconDir: hasIconsDir ? iconsPath : null,
    fromCache: true,
  );
}

/// Fetches the community plugin catalog from [primaryFeed] (BaoCode website),
/// falling back automatically to [fallbackFeed] (GitHub Raw) and finally to
/// the local disk cache.
Future<CommunityCatalogResult> fetchCommunityCatalog({
  Uri? primaryFeed,
  Uri? fallbackFeed,
  String? cacheDir,
  Set<String> officialIds = const {},
  HttpClient Function()? client,
}) async {
  final primary = primaryFeed ?? CommunityPluginsCatalog.primaryFeed;
  final fallback = fallbackFeed ?? CommunityPluginsCatalog.fallbackFeed;
  final dir = cacheDir ?? _defaultCacheDir();
  final iconsDir = p.join(dir, 'icons');
  final indexFile = File(p.join(dir, 'index.json'));

  final httpClient = (client ?? _defaultHttpClient)()
    ..connectionTimeout = _connectTimeout;
  try {
    Future<({List<CatalogEntry> entries, String raw})?> tryFeed(Uri uri) async {
      try {
        final bytes = await _getBytes(httpClient, uri, _maxIndexBytes);
        if (bytes == null) return null;
        final text = utf8.decode(bytes, allowMalformed: true);
        final decoded = jsonDecode(text);
        final parsed = CommunityPluginsCatalog.parseList(
          decoded,
          officialIds: officialIds,
        );
        if (parsed.isEmpty) return null;
        return (entries: parsed, raw: text);
      } on Object {
        return null;
      }
    }

    Uri winningFeed = primary;
    Uri otherFeed = fallback;
    var fetched = await tryFeed(primary);
    if (fetched == null && fallback != primary) {
      fetched = await tryFeed(fallback);
      if (fetched != null) {
        winningFeed = fallback;
        otherFeed = primary;
      }
    }
    if (fetched == null) {
      return await readCachedCommunityCatalog(
        cacheDir: dir,
        officialIds: officialIds,
      );
    }

    await Directory(dir).create(recursive: true);
    await Directory(iconsDir).create(recursive: true);
    final prevText = await _readTextBounded(indexFile, _maxIndexBytes);
    final changed = prevText != fetched.raw;

    await Future.wait([
      for (final entry in fetched.entries)
        ..._iconDownloadFutures(
          entry,
          client: httpClient,
          iconsDir: iconsDir,
          winningFeed: winningFeed,
          otherFeed: otherFeed,
          forceRedownload: changed,
        ),
    ]);

    if (changed) {
      await writeFileAtomically(indexFile, fetched.raw);
    }
    return (entries: fetched.entries, iconDir: iconsDir, fromCache: false);
  } on Object {
    return readCachedCommunityCatalog(cacheDir: dir, officialIds: officialIds);
  } finally {
    httpClient.close(force: true);
  }
}

/// Fetches the localized README markdown for [entry] from [primaryFeed],
/// falling back to [fallbackFeed] and finally to the local disk cache.
Future<String?> fetchCommunityReadme(
  CatalogEntry entry,
  String locale, {
  Uri? primaryFeed,
  Uri? fallbackFeed,
  String? cacheDir,
  HttpClient Function()? client,
}) async {
  final rel = entry.readmeFor(locale);
  if (rel == null || !CommunityPluginsCatalog.isSafeDocPath(rel)) {
    return null;
  }
  final primary = primaryFeed ?? CommunityPluginsCatalog.primaryFeed;
  final fallback = fallbackFeed ?? CommunityPluginsCatalog.fallbackFeed;
  final dir = cacheDir ?? _defaultCacheDir();

  final String cachePath;
  try {
    cachePath = KernelPluginManifest.resolveContainedPath(
      dir,
      rel,
      label: 'readme',
    );
  } on FormatException {
    return null;
  }
  final cacheFile = File(cachePath);

  final httpClient = (client ?? _defaultHttpClient)()
    ..connectionTimeout = _connectTimeout;
  try {
    Future<Uint8List?> tryUrl(Uri feed) async {
      try {
        return await _getBytes(httpClient, feed.resolve(rel), _maxReadmeBytes);
      } on Object {
        return null;
      }
    }

    var bytes = await tryUrl(primary);
    if (bytes == null && fallback != primary) {
      bytes = await tryUrl(fallback);
    }
    if (bytes != null) {
      await Directory(dir).create(recursive: true);
      if (_isSafeWriteTarget(dir, cachePath)) {
        await cacheFile.parent.create(recursive: true);
        if (_isSafeWriteTarget(dir, cachePath)) {
          await writeBytesAtomically(cacheFile, bytes);
        }
      }
      return utf8.decode(bytes, allowMalformed: true);
    }
    return await _readContainedText(dir, cachePath, _maxReadmeBytes);
  } on Object {
    return _readContainedText(dir, cachePath, _maxReadmeBytes);
  } finally {
    httpClient.close(force: true);
  }
}

/// Safely reads `<installDir>/README.md` (rejecting symlinks escaping
/// [installDir] and files larger than 256 KB).
Future<String?> readInstalledPluginReadme(String installDir) async {
  if (installDir.trim().isEmpty) return null;
  try {
    final rootDir = Directory(installDir);
    if (!rootDir.existsSync()) return null;
    final realRoot = rootDir.resolveSymbolicLinksSync();
    final targetPath = p.join(installDir, 'README.md');
    final entityType = FileSystemEntity.typeSync(
      targetPath,
      followLinks: false,
    );
    if (entityType == FileSystemEntityType.notFound) return null;
    final realTarget = File(targetPath).resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realTarget)) return null;
    if (FileSystemEntity.typeSync(realTarget) != FileSystemEntityType.file) {
      return null;
    }
    return await _readTextBounded(File(realTarget), _maxReadmeBytes);
  } on Object {
    return null;
  }
}

List<Future<void>> _iconDownloadFutures(
  CatalogEntry entry, {
  required HttpClient client,
  required String iconsDir,
  required Uri winningFeed,
  required Uri otherFeed,
  required bool forceRedownload,
}) {
  final icon = entry.icon;
  if (icon is! FilePluginIcon) return const [];
  final paths = <String>[icon.path, ?icon.darkRelativePath];
  return [
    for (final rel in paths)
      _downloadIcon(
        rel,
        client: client,
        iconsDir: iconsDir,
        winningFeed: winningFeed,
        otherFeed: otherFeed,
        forceRedownload: forceRedownload,
      ),
  ];
}

Future<void> _downloadIcon(
  String rel, {
  required HttpClient client,
  required String iconsDir,
  required Uri winningFeed,
  required Uri otherFeed,
  required bool forceRedownload,
}) async {
  final subRel = CommunityPluginsCatalog.iconRelativeToIconsDir(rel);
  if (subRel == null) return;
  final String destPath;
  try {
    destPath = KernelPluginManifest.resolveContainedPath(
      iconsDir,
      subRel,
      label: 'community icon',
    );
  } on FormatException {
    return;
  }
  final destFile = File(destPath);
  if (!forceRedownload && destFile.existsSync()) return;

  Future<Uint8List?> tryUrl(Uri feed) async {
    try {
      return await _getBytes(client, feed.resolve(rel), _maxIconBytes);
    } on Object {
      return null;
    }
  }

  try {
    var bytes = await tryUrl(winningFeed);
    if (bytes == null && otherFeed != winningFeed) {
      bytes = await tryUrl(otherFeed);
    }
    if (bytes == null) return;
    if (!_isSafeWriteTarget(iconsDir, destPath)) return;
    await destFile.parent.create(recursive: true);
    if (!_isSafeWriteTarget(iconsDir, destPath)) return;
    await writeBytesAtomically(destFile, bytes);
  } on Object {
    // Keep any previous cached icon intact.
  }
}

bool _isSafeWriteTarget(String rootDir, String targetPath) {
  try {
    final realRoot = Directory(rootDir).resolveSymbolicLinksSync();
    final absRoot = p.normalize(p.absolute(rootDir));
    var current = p.normalize(p.absolute(p.dirname(targetPath)));
    while (current != absRoot) {
      if (!p.isWithin(absRoot, current)) return false;
      if (FileSystemEntity.isLinkSync(current)) return false;
      if (Directory(current).existsSync()) {
        final realCurrent = Directory(current).resolveSymbolicLinksSync();
        if (realCurrent != realRoot && !p.isWithin(realRoot, realCurrent)) {
          return false;
        }
        break;
      }
      final parent = p.dirname(current);
      if (parent == current) return false;
      current = parent;
    }
    if (FileSystemEntity.isLinkSync(targetPath)) return false;
    return true;
  } on Object {
    return false;
  }
}

Future<String?> _readContainedText(
  String rootDir,
  String targetPath,
  int maxBytes,
) async {
  try {
    if (!Directory(rootDir).existsSync()) return null;
    final realRoot = Directory(rootDir).resolveSymbolicLinksSync();
    if (FileSystemEntity.typeSync(targetPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    final realTarget = File(targetPath).resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realTarget)) return null;
    if (FileSystemEntity.typeSync(realTarget) != FileSystemEntityType.file) {
      return null;
    }
    return await _readTextBounded(File(realTarget), maxBytes);
  } on Object {
    return null;
  }
}

Future<String?> _readTextBounded(File file, int maxBytes) async {
  try {
    if (!await file.exists()) return null;
    final stat = await file.stat();
    if (stat.size > maxBytes) return null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead()) {
      builder.add(chunk);
      if (builder.length > maxBytes) return null;
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  } on Object {
    return null;
  }
}

Future<void> _safeDrain(HttpClientResponse response) async {
  try {
    await response.drain<void>().timeout(_readTimeout);
  } on Object {
    // Ignore drain failures on rejected or redirected responses.
  }
}

bool _isRedirectStatus(int statusCode) =>
    statusCode == HttpStatus.movedPermanently ||
    statusCode == HttpStatus.found ||
    statusCode == HttpStatus.seeOther ||
    statusCode == HttpStatus.temporaryRedirect ||
    statusCode == HttpStatus.permanentRedirect;

Future<Uint8List?> _getBytes(HttpClient client, Uri url, int maxBytes) async {
  final deadline = DateTime.now().add(_totalDeadline);
  Duration remaining() {
    final rem = deadline.difference(DateTime.now());
    if (rem <= Duration.zero) {
      throw TimeoutException('Request exceeded total deadline.');
    }
    return rem < _readTimeout ? rem : _readTimeout;
  }

  var currentUrl = url;
  for (var hop = 0; hop <= _maxRedirects; hop++) {
    final request = await client.getUrl(currentUrl).timeout(remaining());
    request.followRedirects = false;
    request.headers.set(HttpHeaders.userAgentHeader, 'BaoCode');
    final response = await request.close().timeout(remaining());

    if (_isRedirectStatus(response.statusCode)) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      await _safeDrain(response);
      if (location == null || location.isEmpty || hop >= _maxRedirects) {
        return null;
      }
      final next = currentUrl.resolve(location);
      if (!next.isScheme('https') ||
          next.host.isEmpty ||
          next.userInfo.isNotEmpty) {
        return null;
      }
      currentUrl = next;
      continue;
    }

    if (response.statusCode != HttpStatus.ok) {
      await _safeDrain(response);
      return null;
    }
    if (response.contentLength > maxBytes) {
      await _safeDrain(response);
      return null;
    }

    final totalRem = deadline.difference(DateTime.now());
    if (totalRem <= Duration.zero) {
      await _safeDrain(response);
      return null;
    }
    Future<Uint8List?> readBody() async {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_readTimeout)) {
        if (DateTime.now().isAfter(deadline)) return null;
        builder.add(chunk);
        if (builder.length > maxBytes) return null;
      }
      return builder.takeBytes();
    }

    return await readBody().timeout(totalRem);
  }
  return null;
}
