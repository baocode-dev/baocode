import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../network/network_proxy_io.dart';
import '../platform/data_dir.dart' show DataDirectory, writeFileAtomically;
import 'tinyasr_catalog.dart';
import 'tinyasr_manifest.dart';

export 'tinyasr_manifest.dart';

/// Manages on-demand downloading, integrity verification, gzip unpacking, and
/// caching of `dkaraush/tinyasr` models from BaoCode's official CDN.
///
/// All HTTP requests resolve and route through BaoCode's [NetworkProxy].
class TinyAsrModelManager implements VoiceModelStore {
  TinyAsrModelManager({
    String? modelsDir,
    this.latestUrl = TinyAsrCatalog.defaultLatestUrl,
    HttpClient Function()? clientFactory,
    Future<void> Function()? resolveProxy,
    this.timeout = const Duration(seconds: 60),
    this.allowInsecureLoopback = false,
  }) : _modelsDirOverride = modelsDir,
       _clientFactory = clientFactory ?? defaultProxiedHttpClient,
       _resolveProxy = resolveProxy ?? _defaultResolveProxy;

  /// Creates an [HttpClient] wired to BaoCode's [NetworkProxy.instance.findProxy].
  static HttpClient defaultProxiedHttpClient() =>
      HttpClient()..findProxy = NetworkProxy.instance.findProxy;

  static Future<void> _defaultResolveProxy() async {
    await NetworkProxy.instance.resolve();
  }

  final String? _modelsDirOverride;
  final String latestUrl;
  final HttpClient Function() _clientFactory;
  final Future<void> Function() _resolveProxy;
  final Duration timeout;
  final bool allowInsecureLoopback;

  TinyAsrManifest? _manifest;
  Future<TinyAsrManifest>? _manifestInFlight;
  final Map<String, Future<File>> _artifactInFlight = {};
  int _tmpSeq = 0;

  String get modelsDir =>
      _modelsDirOverride ?? DataDirectory.current.tinyasrModelsDir;

  File get _cachedManifestFile => _safeFileInModelsDir('manifest.json');

  File _safeFileInModelsDir(String fileName, {bool allowLeadingDot = false}) {
    final valid = allowLeadingDot
        ? (fileName.startsWith('.') &&
              isSafeModelFilename(fileName.substring(1)))
        : isSafeModelFilename(fileName);
    if (!valid) {
      throw VoiceModelException('Unsafe model filename: $fileName');
    }
    final root = p.normalize(p.absolute(modelsDir));
    final resolved = p.normalize(p.join(root, fileName));
    if (!p.isWithin(root, resolved)) {
      throw VoiceModelException(
        'Model path escaped cache directory: $fileName',
      );
    }
    return File(resolved);
  }

  File _metaFileFor(String unpackedFile) =>
      _safeFileInModelsDir('.$unpackedFile.meta.json', allowLeadingDot: true);

  @override
  Future<TinyAsrReadyFiles> ensureCoreAndLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    final manifest = await getManifest(cancel: cancel);
    final initialLang = TinyAsrCatalog.resolveInitialLanguage(
      savedLanguage: savedLanguage,
      uiLocaleTag: uiLocaleTag,
      languageMap: manifest.languageMap.isNotEmpty
          ? manifest.languageMap
          : TinyAsrCatalog.defaultLanguageMap,
    );
    final asrArtifact =
        manifest.modelForLanguage(initialLang) ??
        manifest.modelForLanguage('en') ??
        manifest.models.first;

    final lidFile = await ensureArtifact(
      manifest,
      manifest.tinylid,
      displayName: 'Language ID',
      cancel: cancel,
      onProgress: onProgress,
    );
    final vadFile = await ensureArtifact(
      manifest,
      manifest.vad,
      displayName: 'VAD',
      cancel: cancel,
      onProgress: onProgress,
    );
    final paraFile = await ensureArtifact(
      manifest,
      manifest.paragraph,
      displayName: 'Punctuation',
      cancel: cancel,
      onProgress: onProgress,
    );
    final asrFile = await ensureArtifact(
      manifest,
      asrArtifact,
      displayName: TinyAsrCatalog.displayName(initialLang),
      cancel: cancel,
      onProgress: onProgress,
    );

    return TinyAsrReadyFiles(
      manifest: manifest,
      tinylidPath: lidFile.path,
      vadPath: vadFile.path,
      paragraphPath: paraFile.path,
      asrPath: asrFile.path,
      asrArtifact: asrArtifact,
      initialLanguage: initialLang,
    );
  }

  @override
  Future<({String path, TinyAsrArtifact artifact})?> ensureLanguageModel(
    String langCode, {
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    final manifest = await getManifest(cancel: cancel);
    final artifact = manifest.modelForLanguage(langCode);
    if (artifact == null) return null;
    final file = await ensureArtifact(
      manifest,
      artifact,
      displayName: TinyAsrCatalog.displayName(langCode),
      cancel: cancel,
      onProgress: onProgress,
    );
    return (path: file.path, artifact: artifact);
  }

  /// Checks whether core files and the model for [savedLanguage]/[uiLocaleTag]
  /// are already verified on disk without performing any network I/O.
  Future<bool> isCachedForLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
  }) async {
    final manifest = _manifest ?? await _readCachedManifest();
    if (manifest == null) return false;
    final lang = TinyAsrCatalog.resolveInitialLanguage(
      savedLanguage: savedLanguage,
      uiLocaleTag: uiLocaleTag,
      languageMap: manifest.languageMap.isNotEmpty
          ? manifest.languageMap
          : TinyAsrCatalog.defaultLanguageMap,
    );
    final asr =
        manifest.modelForLanguage(lang) ?? manifest.modelForLanguage('en');
    if (asr == null) return false;
    return await _isArtifactValidOnDisk(manifest.tinylid) &&
        await _isArtifactValidOnDisk(manifest.vad) &&
        await _isArtifactValidOnDisk(manifest.paragraph) &&
        await _isArtifactValidOnDisk(asr);
  }

  /// Loads `latest.json` -> `manifest.json` from CDN (single-flight), falling
  /// back to the on-disk cached manifest if offline and already cached.
  Future<TinyAsrManifest> getManifest({
    VoiceDownloadCancelToken? cancel,
    bool forceRefresh = false,
  }) {
    if (!forceRefresh && _manifest != null) {
      return Future.value(_manifest!);
    }
    return _manifestInFlight ??= _loadManifest(cancel: cancel).whenComplete(() {
      _manifestInFlight = null;
    });
  }

  Future<TinyAsrManifest> _loadManifest({
    VoiceDownloadCancelToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    try {
      final latestUri = _parseSafeUri(latestUrl);
      final latestBytes = await _fetchBytes(latestUri, cancel: cancel);
      final latestJson = jsonDecode(utf8.decode(latestBytes));
      if (latestJson is! Map<String, Object?>) {
        throw const VoiceModelException('Invalid latest.json payload');
      }
      final latest = TinyAsrLatest.fromJson(latestJson);

      final manifestUri = _parseSafeUri(latest.manifestUrl);
      _validateResolvedUri(manifestUri, latestUri);
      final manifestBytes = await _fetchBytes(manifestUri, cancel: cancel);
      final actual = sha256.convert(manifestBytes).toString().toLowerCase();
      if (actual != latest.manifestSha256) {
        throw VoiceModelException(
          'manifest.json checksum mismatch (expected ${latest.manifestSha256}, got $actual)',
        );
      }
      final manifestText = utf8.decode(manifestBytes);
      final manifestJson = jsonDecode(manifestText);
      if (manifestJson is! Map<String, Object?>) {
        throw const VoiceModelException('Invalid manifest.json payload');
      }
      final manifest = TinyAsrManifest.fromJson(manifestJson);
      final baseUri = _parseSafeUri(manifest.baseUrl);
      _validateResolvedUri(baseUri, manifestUri);

      await Directory(modelsDir).create(recursive: true);
      await writeFileAtomically(_cachedManifestFile, manifestText);
      _manifest = manifest;
      return manifest;
    } on VoiceModelException catch (e) {
      if (e.cancelled) rethrow;
      final cached = await _readCachedManifest();
      if (cached != null) {
        _manifest = cached;
        return cached;
      }
      rethrow;
    } on Object catch (e) {
      final cached = await _readCachedManifest();
      if (cached != null) {
        _manifest = cached;
        return cached;
      }
      throw VoiceModelException('Failed to fetch voice model manifest: $e');
    }
  }

  Future<TinyAsrManifest?> _readCachedManifest() async {
    try {
      if (!await _cachedManifestFile.exists()) return null;
      final raw = await _cachedManifestFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      return TinyAsrManifest.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  /// Ensures [artifact] is downloaded, SHA-256 verified, gzip-decompressed,
  /// and atomically placed on disk, deduplicating concurrent requests
  /// (single-flight per unpacked filename).
  Future<File> ensureArtifact(
    TinyAsrManifest manifest,
    TinyAsrArtifact artifact, {
    required String displayName,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    _throwIfCancelled(cancel);
    if (await _isArtifactValidOnDisk(artifact)) {
      return _safeFileInModelsDir(artifact.unpackedFile);
    }

    final existing = _artifactInFlight[artifact.unpackedFile];
    if (existing != null) {
      return _awaitWithCancel(existing, cancel);
    }

    final future = _downloadAndUnpack(
      manifest,
      artifact,
      displayName: displayName,
      cancel: cancel,
      onProgress: onProgress,
    );
    _artifactInFlight[artifact.unpackedFile] = future;
    try {
      return await future;
    } finally {
      if (identical(_artifactInFlight[artifact.unpackedFile], future)) {
        _artifactInFlight.remove(artifact.unpackedFile);
      }
    }
  }

  Future<File> _awaitWithCancel(
    Future<File> shared,
    VoiceDownloadCancelToken? cancel,
  ) {
    if (cancel == null) return shared;
    final completer = Completer<File>();
    void onCancel() {
      if (!completer.isCompleted) {
        completer.completeError(
          const VoiceModelException('Download cancelled', cancelled: true),
        );
      }
    }

    cancel.addListener(onCancel);
    shared.then(
      (file) {
        cancel.removeListener(onCancel);
        if (!completer.isCompleted) completer.complete(file);
      },
      onError: (Object error, StackTrace stack) {
        cancel.removeListener(onCancel);
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    return completer.future;
  }

  Future<bool> _isArtifactValidOnDisk(TinyAsrArtifact artifact) async {
    final target = _safeFileInModelsDir(artifact.unpackedFile);
    final metaFile = _metaFileFor(artifact.unpackedFile);
    try {
      if (!await target.exists() || !await metaFile.exists()) return false;
      final stat = await target.stat();
      if (stat.size <= 0) {
        await _cleanupCorrupt(target, metaFile);
        return false;
      }
      if (artifact.unpackedSize > 0 && stat.size != artifact.unpackedSize) {
        await _cleanupCorrupt(target, metaFile);
        return false;
      }
      final meta = jsonDecode(await metaFile.readAsString());
      if (meta is! Map<String, Object?>) {
        await _cleanupCorrupt(target, metaFile);
        return false;
      }
      if (meta['sha256'] != artifact.sha256 ||
          meta['file'] != artifact.file ||
          meta['unpackedFile'] != artifact.unpackedFile) {
        return false;
      }
      return true;
    } on Object {
      await _cleanupCorrupt(target, metaFile);
      return false;
    }
  }

  Future<void> _cleanupCorrupt(File target, File metaFile) async {
    for (final f in [target, metaFile]) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // Best-effort cleanup.
      }
    }
  }

  Future<File> _downloadAndUnpack(
    TinyAsrManifest manifest,
    TinyAsrArtifact artifact, {
    required String displayName,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    _throwIfCancelled(cancel);
    await Directory(modelsDir).create(recursive: true);

    final baseUri = _parseSafeUri(manifest.baseUrl);
    final url = baseUri.resolve(artifact.file);
    _validateResolvedUri(url, baseUri);

    final seq = _tmpSeq++;
    final gzTmp = _safeFileInModelsDir(
      '.${artifact.file}.$pid.$seq.download.tmp',
      allowLeadingDot: true,
    );
    final unpackTmp = _safeFileInModelsDir(
      '.${artifact.unpackedFile}.$pid.$seq.unpack.tmp',
      allowLeadingDot: true,
    );
    final target = _safeFileInModelsDir(artifact.unpackedFile);
    final metaFile = _metaFileFor(artifact.unpackedFile);

    await _resolveProxy();
    _throwIfCancelled(cancel);

    final client = _clientFactory();
    client.connectionTimeout = timeout;
    void abortClient() => client.close(force: true);
    cancel?.addListener(abortClient);

    try {
      final response = await _openSafeGetResponse(
        client,
        url,
        originUri: baseUri,
        identityEncoding: true,
        cancel: cancel,
      );
      if (response.statusCode != HttpStatus.ok) {
        throw VoiceModelException(
          'HTTP ${response.statusCode} downloading ${artifact.file}',
        );
      }

      final total = artifact.size > 0
          ? artifact.size
          : (response.contentLength > 0 ? response.contentLength : 0);
      var received = 0;
      onProgress?.call(
        VoiceDownloadProgress(
          fileName: artifact.file,
          displayName: displayName,
          receivedBytes: 0,
          totalBytes: total,
        ),
      );

      final maxCompressedBytes = artifact.size > 0
          ? math.min(artifact.size, maxTinyAsrArtifactBytes)
          : maxTinyAsrArtifactBytes;
      final digestSink = _SingleDigestSink();
      final hashSink = sha256.startChunkedConversion(digestSink);
      final gzOut = gzTmp.openWrite();
      try {
        await for (final chunk in response) {
          _throwIfCancelled(cancel);
          received += chunk.length;
          if (received > maxCompressedBytes) {
            throw VoiceModelException(
              'Download exceeded size limit for ${artifact.file} '
              '($received > $maxCompressedBytes)',
            );
          }
          gzOut.add(chunk);
          hashSink.add(chunk);
          onProgress?.call(
            VoiceDownloadProgress(
              fileName: artifact.file,
              displayName: displayName,
              receivedBytes: received,
              totalBytes: total,
            ),
          );
        }
        await gzOut.flush();
      } finally {
        await gzOut.close();
      }
      hashSink.close();
      _throwIfCancelled(cancel);

      if (received == 0) {
        throw VoiceModelException('Empty download for ${artifact.file}');
      }
      if (artifact.size > 0 && received != artifact.size) {
        throw VoiceModelException(
          'Size mismatch for ${artifact.file}: expected ${artifact.size}, got $received',
        );
      }
      final actualSha = digestSink.value.toString().toLowerCase();
      if (actualSha != artifact.sha256) {
        throw VoiceModelException(
          'SHA-256 mismatch for ${artifact.file}: expected ${artifact.sha256}, got $actualSha',
        );
      }

      onProgress?.call(
        VoiceDownloadProgress(
          fileName: artifact.file,
          displayName: displayName,
          receivedBytes: total > 0 ? total : received,
          totalBytes: total > 0 ? total : received,
          unpacking: true,
        ),
      );

      final maxUnpackedBytes = artifact.unpackedSize > 0
          ? math.min(artifact.unpackedSize, maxTinyAsrArtifactBytes)
          : maxTinyAsrArtifactBytes;
      await _unpackArtifact(
        gzTmp,
        unpackTmp,
        maxBytes: maxUnpackedBytes,
        cancel: cancel,
      );
      _throwIfCancelled(cancel);

      final unpackedStat = await unpackTmp.stat();
      if (unpackedStat.size <= 0) {
        throw VoiceModelException('Unpacked ${artifact.unpackedFile} is empty');
      }
      if (artifact.unpackedSize > 0 &&
          unpackedStat.size != artifact.unpackedSize) {
        throw VoiceModelException(
          'Unpacked size mismatch for ${artifact.unpackedFile}: '
          'expected ${artifact.unpackedSize}, got ${unpackedStat.size}',
        );
      }

      try {
        await unpackTmp.rename(target.path);
      } on FileSystemException {
        if (await target.exists()) await target.delete();
        await unpackTmp.rename(target.path);
      }

      await writeFileAtomically(
        metaFile,
        jsonEncode({
          'version': manifest.version,
          'file': artifact.file,
          'unpackedFile': artifact.unpackedFile,
          'sha256': artifact.sha256,
          'size': received,
          'unpackedSize': unpackedStat.size,
        }),
      );
      return target;
    } on VoiceModelException {
      rethrow;
    } on Object catch (error) {
      if (cancel?.isCancelled ?? false) {
        throw const VoiceModelException('Download cancelled', cancelled: true);
      }
      throw VoiceModelException('Failed to download ${artifact.file}: $error');
    } finally {
      cancel?.removeListener(abortClient);
      client.close(force: true);
      for (final tmp in [gzTmp, unpackTmp]) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on FileSystemException {
          // Best-effort cleanup.
        }
      }
    }
  }

  static const int _maxManifestBytes = 4 * 1024 * 1024;
  static const int _maxRedirects = 3;

  Future<HttpClientResponse> _openSafeGetResponse(
    HttpClient client,
    Uri initialUri, {
    required Uri originUri,
    bool identityEncoding = false,
    VoiceDownloadCancelToken? cancel,
  }) async {
    var current = initialUri;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      _throwIfCancelled(cancel);
      final request = await client.getUrl(current).timeout(timeout);
      request.followRedirects = false;
      if (identityEncoding) {
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      }
      final response = await request.close().timeout(timeout);
      final code = response.statusCode;
      final isRedirect =
          code == HttpStatus.movedPermanently ||
          code == HttpStatus.found ||
          code == HttpStatus.seeOther ||
          code == HttpStatus.temporaryRedirect ||
          code == HttpStatus.permanentRedirect;
      if (!isRedirect) return response;

      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>();
      if (location == null || location.trim().isEmpty) {
        throw VoiceModelException(
          'HTTP $code redirect missing Location header for $current',
        );
      }
      if (hop >= _maxRedirects) {
        throw VoiceModelException('Too many redirects fetching $initialUri');
      }
      final next = _parseSafeUri(current.resolve(location.trim()).toString());
      _validateResolvedUri(next, originUri);
      current = next;
    }
    throw VoiceModelException('Too many redirects fetching $initialUri');
  }

  Future<void> _unpackArtifact(
    File source,
    File destination, {
    required int maxBytes,
    VoiceDownloadCancelToken? cancel,
  }) async {
    final raf = await source.open();
    final header = await raf.read(2);
    await raf.close();
    final isGzip = header.length == 2 && header[0] == 0x1f && header[1] == 0x8b;

    var written = 0;
    final out = destination.openWrite();
    try {
      final stream = isGzip
          ? source.openRead().transform(gzip.decoder)
          : source.openRead();
      await for (final chunk in stream) {
        _throwIfCancelled(cancel);
        written += chunk.length;
        if (written > maxBytes) {
          throw VoiceModelException(
            'Unpacked artifact exceeded size limit ($written > $maxBytes)',
          );
        }
        out.add(chunk);
      }
      await out.flush();
    } finally {
      await out.close();
    }
  }

  Future<List<int>> _fetchBytes(
    Uri uri, {
    VoiceDownloadCancelToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    await _resolveProxy();
    _throwIfCancelled(cancel);

    final client = _clientFactory();
    client.connectionTimeout = timeout;
    void abortClient() => client.close(force: true);
    cancel?.addListener(abortClient);
    try {
      final response = await _openSafeGetResponse(
        client,
        uri,
        originUri: uri,
        cancel: cancel,
      );
      if (response.statusCode != HttpStatus.ok) {
        throw VoiceModelException('HTTP ${response.statusCode} fetching $uri');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        _throwIfCancelled(cancel);
        if (builder.length + chunk.length > _maxManifestBytes) {
          throw VoiceModelException(
            'Metadata response too large fetching $uri',
          );
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } on VoiceModelException {
      rethrow;
    } on Object catch (error) {
      if (cancel?.isCancelled ?? false) {
        throw const VoiceModelException('Download cancelled', cancelled: true);
      }
      throw VoiceModelException('Network error fetching $uri: $error');
    } finally {
      cancel?.removeListener(abortClient);
      client.close(force: true);
    }
  }

  Uri _parseSafeUri(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw VoiceModelException('Invalid model URL: $raw');
    }
    if (uri.userInfo.isNotEmpty) {
      throw VoiceModelException('Model URL must not contain credentials: $raw');
    }
    final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost';
    if (uri.scheme != 'https' &&
        !(allowInsecureLoopback && uri.scheme == 'http' && isLoopback)) {
      throw VoiceModelException('Model URL must use HTTPS: $raw');
    }
    return uri;
  }

  void _validateResolvedUri(Uri resolved, Uri base) {
    if (resolved.scheme != base.scheme ||
        resolved.host != base.host ||
        resolved.port != base.port) {
      throw VoiceModelException(
        'Resolved artifact URL escaped CDN origin: $resolved',
      );
    }
  }

  static void _throwIfCancelled(VoiceDownloadCancelToken? cancel) {
    if (cancel?.isCancelled ?? false) {
      throw const VoiceModelException('Download cancelled', cancelled: true);
    }
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}
