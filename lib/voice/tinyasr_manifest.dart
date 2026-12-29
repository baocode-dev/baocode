import 'tinyasr_catalog.dart';

/// Hard ceiling (512 MiB) on any single compressed or unpacked model artifact.
const int maxTinyAsrArtifactBytes = 512 * 1024 * 1024;

/// Exception thrown when fetching, verifying, or unpacking `tinyasr` models fails.
class VoiceModelException implements Exception {
  const VoiceModelException(this.message, {this.cancelled = false});

  final String message;
  final bool cancelled;

  @override
  String toString() => 'VoiceModelException: $message';
}

/// Cooperative cancellation token for model downloads.
class VoiceDownloadCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final cb in callbacks) {
      cb();
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Progress snapshot reported during model downloads.
class VoiceDownloadProgress {
  const VoiceDownloadProgress({
    required this.fileName,
    required this.displayName,
    required this.receivedBytes,
    required this.totalBytes,
    this.unpacking = false,
  });

  final String fileName;
  final String displayName;
  final int receivedBytes;
  final int totalBytes;
  final bool unpacking;

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// Pointer returned by `https://dl.baocode.dev/models/tinyasr/latest.json`.
class TinyAsrLatest {
  const TinyAsrLatest({
    required this.schemaVersion,
    required this.version,
    required this.manifestUrl,
    required this.manifestSha256,
    required this.upstreamCommit,
    this.publishedAt,
  });

  factory TinyAsrLatest.fromJson(Map<String, Object?> json) {
    final schemaVersion = (json['schemaVersion'] as num?)?.toInt() ?? 1;
    if (schemaVersion != 1) {
      throw VoiceModelException(
        'Unsupported tinyasr latest.json schemaVersion: $schemaVersion',
      );
    }
    final version = _requireNonEmptyString(json, 'version');
    final manifestUrl = _requireNonEmptyString(json, 'manifestUrl');
    final upstreamCommit = _requireNonEmptyString(json, 'upstreamCommit');
    final manifestSha256 = _requireNonEmptyString(
      json,
      'manifestSha256',
    ).toLowerCase();
    if (!isValidSha256Hex(manifestSha256)) {
      throw const VoiceModelException('Invalid manifestSha256 in latest.json');
    }
    final rawPublishedAt = json['publishedAt'];
    return TinyAsrLatest(
      schemaVersion: schemaVersion,
      version: version,
      manifestUrl: manifestUrl,
      manifestSha256: manifestSha256,
      upstreamCommit: upstreamCommit,
      publishedAt: rawPublishedAt is String ? rawPublishedAt : null,
    );
  }

  final int schemaVersion;
  final String version;
  final String manifestUrl;
  final String manifestSha256;
  final String upstreamCommit;
  final String? publishedAt;
}

/// One downloadable `.gz` file in `manifest.json`.
class TinyAsrArtifact {
  const TinyAsrArtifact({
    required this.file,
    required this.unpackedFile,
    required this.size,
    required this.unpackedSize,
    required this.sha256,
    this.name,
    this.langs = const [],
  });

  factory TinyAsrArtifact.fromJson(Map<String, Object?> json) {
    final file = _requireSafeFilename(json, 'file');
    final rawUnpacked = json['unpackedFile'];
    final unpackedRaw = rawUnpacked is String ? rawUnpacked : null;
    final unpackedFile = unpackedRaw != null && unpackedRaw.isNotEmpty
        ? _assertSafeFilename(unpackedRaw, 'unpackedFile')
        : (file.endsWith('.gz') ? file.substring(0, file.length - 3) : file);
    _assertSafeFilename(unpackedFile, 'unpackedFile');
    final size = _parseBoundedSize(json['size'], 'size', file);
    final unpackedSize = _parseBoundedSize(
      json['unpackedSize'],
      'unpackedSize',
      file,
    );
    final sha = _requireNonEmptyString(json, 'sha256').toLowerCase();
    if (!isValidSha256Hex(sha)) {
      throw VoiceModelException('Invalid sha256 for $file');
    }
    final rawLangs = json['langs'];
    final langs = rawLangs is List
        ? [
            for (final item in rawLangs)
              if (item is String) item,
          ]
        : const <String>[];
    final rawName = json['name'];
    return TinyAsrArtifact(
      file: file,
      unpackedFile: unpackedFile,
      size: size,
      unpackedSize: unpackedSize,
      sha256: sha,
      name: rawName is String ? rawName : null,
      langs: langs,
    );
  }

  final String file;
  final String unpackedFile;
  final int size;
  final int unpackedSize;
  final String sha256;
  final String? name;
  final List<String> langs;
}

/// Parsed `manifest.json` served by BaoCode's CDN.
class TinyAsrManifest {
  TinyAsrManifest({
    required this.schemaVersion,
    required this.version,
    required this.upstreamCommit,
    required this.baseUrl,
    required this.tinylid,
    required this.vad,
    required this.paragraph,
    required this.models,
    required this.languageMap,
    required this.codeAliases,
    required this.lidThresholds,
    required this.lidMoveThreshold,
  }) : _modelsByFile = {for (final m in models) m.file: m};

  factory TinyAsrManifest.fromJson(Map<String, Object?> json) {
    final schemaVersion = (json['schemaVersion'] as num?)?.toInt() ?? 1;
    if (schemaVersion != 1) {
      throw VoiceModelException(
        'Unsupported tinyasr manifest schemaVersion: $schemaVersion',
      );
    }
    final version = _requireNonEmptyString(json, 'version');
    final upstreamCommit = _requireNonEmptyString(json, 'upstreamCommit');
    var baseUrl = _requireNonEmptyString(json, 'baseUrl');
    if (!baseUrl.endsWith('/')) baseUrl = '$baseUrl/';

    final core = json['core'];
    if (core is! Map<String, Object?>) {
      throw const VoiceModelException('manifest.json missing core section');
    }
    TinyAsrArtifact parseCore(String key) {
      final entry = core[key];
      if (entry is! Map<String, Object?>) {
        throw VoiceModelException('manifest.json missing core.$key');
      }
      return TinyAsrArtifact.fromJson(entry);
    }

    final rawModels = json['models'];
    if (rawModels is! List || rawModels.isEmpty) {
      throw const VoiceModelException('manifest.json missing models list');
    }
    final models = [
      for (final item in rawModels)
        if (item is Map<String, Object?>) TinyAsrArtifact.fromJson(item),
    ];

    final languageMap = <String, String>{};
    final rawLangMap = json['languageMap'];
    if (rawLangMap is Map) {
      for (final entry in rawLangMap.entries) {
        if (entry.key is String && entry.value is String) {
          final safeFile = _assertSafeFilename(
            entry.value as String,
            'languageMap[${entry.key}]',
          );
          languageMap[entry.key as String] = safeFile;
        }
      }
    }

    final codeAliases = <String, String>{...TinyAsrCatalog.defaultCodeAliases};
    final rawAliases = json['codeAliases'];
    if (rawAliases is Map) {
      for (final entry in rawAliases.entries) {
        if (entry.key is String && entry.value is String) {
          codeAliases[entry.key as String] = entry.value as String;
        }
      }
    }

    var lidThresholds = TinyAsrCatalog.defaultLidThresholds;
    var lidMoveThreshold = TinyAsrCatalog.defaultLidMoveThreshold;
    final rawLid = json['lid'];
    if (rawLid is Map<String, Object?>) {
      final rawThr = rawLid['thresholds'];
      if (rawThr is List && rawThr.isNotEmpty) {
        final parsed = <(double, double)>[];
        for (final pair in rawThr) {
          if (pair is List &&
              pair.length == 2 &&
              pair[0] is num &&
              pair[1] is num) {
            parsed.add((
              (pair[0] as num).toDouble(),
              (pair[1] as num).toDouble(),
            ));
          }
        }
        if (parsed.isNotEmpty) lidThresholds = parsed;
      }
      if (rawLid['moveThreshold'] is num) {
        lidMoveThreshold = (rawLid['moveThreshold'] as num).toDouble();
      }
    }

    return TinyAsrManifest(
      schemaVersion: schemaVersion,
      version: version,
      upstreamCommit: upstreamCommit,
      baseUrl: baseUrl,
      tinylid: parseCore('tinylid'),
      vad: parseCore('vad'),
      paragraph: parseCore('paragraph'),
      models: models,
      languageMap: languageMap,
      codeAliases: codeAliases,
      lidThresholds: lidThresholds,
      lidMoveThreshold: lidMoveThreshold,
    );
  }

  final int schemaVersion;
  final String version;
  final String upstreamCommit;
  final String baseUrl;
  final TinyAsrArtifact tinylid;
  final TinyAsrArtifact vad;
  final TinyAsrArtifact paragraph;
  final List<TinyAsrArtifact> models;
  final Map<String, String> languageMap;
  final Map<String, String> codeAliases;
  final List<(double seconds, double minProbability)> lidThresholds;
  final double lidMoveThreshold;

  final Map<String, TinyAsrArtifact> _modelsByFile;

  /// Resolves the recognizer artifact for [langCode] (e.g. `zh` -> `zh.tzf.gz`).
  TinyAsrArtifact? modelForLanguage(String langCode) {
    final base = TinyAsrCatalog.baseLanguage(langCode);
    final file =
        languageMap[langCode] ??
        languageMap[base] ??
        TinyAsrCatalog.defaultLanguageMap[base];
    if (file != null) {
      final direct = _modelsByFile[file];
      if (direct != null) return direct;
    }
    for (final m in models) {
      if (m.langs.any(
        (l) =>
            l.toLowerCase() == langCode.toLowerCase() ||
            TinyAsrCatalog.baseLanguage(l) == base,
      )) {
        return m;
      }
    }
    return null;
  }

  /// Resolves a model artifact by its `.gz` or unpacked filename.
  TinyAsrArtifact? modelByFile(String fileName) {
    final direct = _modelsByFile[fileName];
    if (direct != null) return direct;
    final gz = fileName.endsWith('.gz') ? fileName : '$fileName.gz';
    return _modelsByFile[gz];
  }
}

/// Resolved local paths to core `tinyasr` models plus an initial recognizer.
class TinyAsrReadyFiles {
  const TinyAsrReadyFiles({
    required this.manifest,
    required this.tinylidPath,
    required this.vadPath,
    required this.paragraphPath,
    required this.asrPath,
    required this.asrArtifact,
    required this.initialLanguage,
  });

  final TinyAsrManifest manifest;
  final String tinylidPath;
  final String vadPath;
  final String paragraphPath;
  final String asrPath;
  final TinyAsrArtifact asrArtifact;
  final String initialLanguage;
}

/// Abstract model-store dependency so `VoiceInputController` stays pure Dart
/// and can be tested deterministically without disk/network I/O.
abstract interface class VoiceModelStore {
  Future<TinyAsrReadyFiles> ensureCoreAndLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  });

  Future<({String path, TinyAsrArtifact artifact})?> ensureLanguageModel(
    String langCode, {
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  });
}

String _requireNonEmptyString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.trim().isEmpty) {
    throw VoiceModelException('Missing required string "$key" in manifest');
  }
  return value.trim();
}

String _requireSafeFilename(Map<String, Object?> json, String key) =>
    _assertSafeFilename(_requireNonEmptyString(json, key), key);

String _assertSafeFilename(String name, String field) {
  if (!isSafeModelFilename(name)) {
    throw VoiceModelException('Unsafe filename in "$field": $name');
  }
  return name;
}

int _parseBoundedSize(Object? raw, String field, String file) {
  if (raw == null) return 0;
  if (raw is! num || !raw.isFinite) {
    throw VoiceModelException('Invalid $field for $file');
  }
  final value = raw.toInt();
  if (value != raw || value < 0 || value > maxTinyAsrArtifactBytes) {
    throw VoiceModelException(
      '$field out of bounds for $file: $raw (max $maxTinyAsrArtifactBytes)',
    );
  }
  return value;
}

final _safeFilenamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// Returns whether [name] is a safe bare ASCII filename matching
/// `^[A-Za-z0-9][A-Za-z0-9._-]*$` with no `..` traversal segments (blocks
/// path separators, leading dots, Windows drive prefixes like `D:foo`,
/// NTFS ADS `foo:bar`, and control characters).
bool isSafeModelFilename(String name) =>
    _safeFilenamePattern.hasMatch(name) && !name.contains('..');

final _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

bool isValidSha256Hex(String value) => _sha256Pattern.hasMatch(value);
