import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../images/image_tools.dart' show ImageModel, imageSlug;
import '../models/image_api.dart';
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../models/model_runtime.dart' show UpstreamException, generateImages;
import '../platform/data_dir.dart';

/// Error thrown when importing or generating a privacy screen asset fails.
class PrivacyScreenStoreError implements Exception {
  const PrivacyScreenStoreError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Result of generating a privacy screen image via an upstream image model.
class GeneratedPrivacyScreenImage {
  const GeneratedPrivacyScreenImage({
    required this.path,
    required this.bytes,
    required this.mediaType,
    required this.modelLabel,
    required this.modelRef,
    this.revisedPrompt,
  });

  final String path;
  final Uint8List bytes;
  final String mediaType;
  final String modelLabel;
  final String modelRef;
  final String? revisedPrompt;
}

/// Manages persisted local assets (custom images, AI-generated wallpapers, and
/// agent-generated HTML screens) for BaoCode's remote privacy screen under
/// `<stateDir>/privacy-screen/`.
class PrivacyScreenStore {
  PrivacyScreenStore({String? directory}) : _directoryOverride = directory;

  static final PrivacyScreenStore instance = PrivacyScreenStore();

  static const int maxImageBytes = 25 << 20; // 25 MB
  static const int maxHtmlBytes = 5 << 20; // 5 MB
  static const int _maxKeptFiles = 6;

  static const Set<String> allowedImageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
    '.heic',
    '.heif',
    '.tiff',
    '.tif',
  };

  static const Set<String> allowedHtmlExtensions = {'.html', '.htm'};

  final String? _directoryOverride;

  String get directory =>
      _directoryOverride ??
      p.join(DataDirectory.current.stateDir, 'privacy-screen');

  static bool isImagePath(String path) =>
      allowedImageExtensions.contains(p.extension(path).toLowerCase());

  static bool isHtmlPath(String path) =>
      allowedHtmlExtensions.contains(p.extension(path).toLowerCase());

  /// Copies a user-selected or agent-created local image into the managed
  /// privacy-screen directory so moving or deleting the source file will not
  /// break future remote sessions.
  Future<String> importImageFile(String sourcePath) async {
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw PrivacyScreenStoreError('Image file not found: $sourcePath');
    }
    final stat = await file.stat();
    if (stat.size <= 0) {
      throw const PrivacyScreenStoreError('Image file is empty.');
    }
    if (stat.size > maxImageBytes) {
      throw const PrivacyScreenStoreError(
        'Image file is too large (limit is 25 MB).',
      );
    }
    final bytes = await file.readAsBytes();
    final detectedType = imageMediaType(bytes);
    final ext = p.extension(sourcePath).toLowerCase();
    if (detectedType == null && !allowedImageExtensions.contains(ext)) {
      throw const PrivacyScreenStoreError(
        'Unsupported image format. Please choose a PNG, JPEG, WebP, GIF, or BMP image.',
      );
    }
    final targetExt = detectedType != null
        ? imageExtension(detectedType)
        : (ext.isNotEmpty ? ext : '.png');
    return _writeManagedBytes(bytes, prefix: 'custom', extension: targetExt);
  }

  /// Copies a local HTML file into the managed privacy-screen directory.
  Future<String> importHtmlFile(String sourcePath) async {
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw PrivacyScreenStoreError('HTML file not found: $sourcePath');
    }
    final stat = await file.stat();
    if (stat.size <= 0) {
      throw const PrivacyScreenStoreError('HTML file is empty.');
    }
    if (stat.size > maxHtmlBytes) {
      throw const PrivacyScreenStoreError(
        'HTML file is too large (limit is 5 MB).',
      );
    }
    final content = await file.readAsString();
    return saveGeneratedHtml(content, prefix: 'custom');
  }

  /// Saves raw self-contained HTML/CSS/SVG/JS content into the managed
  /// privacy-screen directory.
  Future<String> saveGeneratedHtml(
    String html, {
    String prefix = 'agent',
  }) async {
    final trimmed = html.trim();
    if (trimmed.isEmpty) {
      throw const PrivacyScreenStoreError('HTML content cannot be empty.');
    }
    final bytes = Uint8List.fromList(utf8.encode(trimmed));
    if (bytes.length > maxHtmlBytes) {
      throw const PrivacyScreenStoreError(
        'HTML content is too large (limit is 5 MB).',
      );
    }
    return _writeManagedBytes(bytes, prefix: prefix, extension: '.html');
  }

  /// Saves raw image bytes (e.g. from an image generation model) into the
  /// managed privacy-screen directory.
  Future<String> saveImageBytes(Uint8List bytes, {String? prompt}) async {
    if (bytes.isEmpty) {
      throw const PrivacyScreenStoreError('Generated image is empty.');
    }
    if (bytes.length > maxImageBytes) {
      throw const PrivacyScreenStoreError(
        'Generated image exceeds the 25 MB limit.',
      );
    }
    final type = imageMediaType(bytes) ?? 'image/png';
    final ext = imageExtension(type);
    final slug = prompt != null && prompt.trim().isNotEmpty
        ? 'ai-${imageSlug(prompt)}'
        : 'ai';
    return _writeManagedBytes(bytes, prefix: slug, extension: ext);
  }

  /// Generates a 16:9 privacy screen wallpaper using an enabled BaoCode image
  /// model (Settings → Models) and saves it to the managed store.
  Future<GeneratedPrivacyScreenImage> generateWithImageModel({
    required String prompt,
    String? modelName,
    String aspectRatio = '16:9',
    String? sessionId,
    Future<void>? cancelled,
    ModelProviders? providers,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      throw const PrivacyScreenStoreError('Please provide an image prompt.');
    }
    final sourceProviders = providers ?? ModelProviders.current;
    final models = sourceProviders.imageModels;
    if (models.isEmpty) {
      throw const PrivacyScreenStoreError(
        'No image model is enabled in Settings → Models.',
      );
    }

    final selected = _resolveModel(
      models,
      defaultRef: sourceProviders.imageModel,
      requested: modelName,
    );
    final ref = modelRef(selected.provider.id, selected.model.id);

    final request = ImageRequest(
      prompt: trimmed,
      aspectRatio: aspectRatio,
      count: 1,
    );

    final generating = generateImages(
      selected.provider,
      selected.model,
      request,
      session: sessionId,
    );

    final List<GeneratedImage> images;
    try {
      images = await switch (cancelled) {
        final cancel? => Future.any([
          generating,
          cancel.then<List<GeneratedImage>>(
            (_) => throw const PrivacyScreenStoreError('Cancelled.'),
          ),
        ]),
        null => generating,
      };
    } on UpstreamException catch (error) {
      throw PrivacyScreenStoreError(
        '${selected.model.displayName} ($ref) failed: ${error.message}',
      );
    }

    final bytes = images.firstOrNull?.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw const PrivacyScreenStoreError(
        'The image model returned an empty image.',
      );
    }

    final mediaType = imageMediaType(bytes) ?? 'image/png';
    final path = await saveImageBytes(bytes, prompt: trimmed);
    return GeneratedPrivacyScreenImage(
      path: path,
      bytes: bytes,
      mediaType: mediaType,
      modelLabel: '${selected.model.displayName} (${selected.provider.name})',
      modelRef: ref,
      revisedPrompt: images.first.revisedPrompt,
    );
  }

  static ImageModel _resolveModel(
    List<ImageModel> models, {
    String? defaultRef,
    String? requested,
  }) {
    String refOf(ImageModel entry) =>
        modelRef(entry.provider.id, entry.model.id);

    ImageModel? find(String? ref) {
      if (ref == null || ref.trim().isEmpty) return null;
      final needle = ref.trim();
      for (final entry in models) {
        if (refOf(entry) == needle) return entry;
      }
      final byId = [
        for (final entry in models)
          if (entry.model.id == needle) entry,
      ];
      if (byId.length == 1) return byId.first;
      return null;
    }

    if (requested != null && requested.trim().isNotEmpty) {
      return find(requested) ??
          (throw PrivacyScreenStoreError(
            'Image model "$requested" not found. Available: '
            '${models.map(refOf).join(', ')}.',
          ));
    }
    return find(defaultRef) ?? models.first;
  }

  Future<String> _writeManagedBytes(
    Uint8List bytes, {
    required String prefix,
    required String extension,
  }) async {
    final dir = Directory(directory);
    await dir.create(recursive: true);
    final ts = DateTime.now().millisecondsSinceEpoch;
    final cleanPrefix = prefix
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '-')
        .replaceAll(RegExp(r'-+'), '-');
    final fileName =
        '${cleanPrefix.isEmpty ? 'screen' : cleanPrefix}-$ts$extension';
    final targetPath = p.join(dir.path, fileName);
    final tmpPath = '$targetPath.part';
    final tmpFile = File(tmpPath);
    await tmpFile.writeAsBytes(bytes, flush: true);
    await tmpFile.rename(targetPath);
    unawaited(_pruneOldFiles(dir, keepPath: targetPath));
    return targetPath;
  }

  Future<void> _pruneOldFiles(Directory dir, {required String keepPath}) async {
    try {
      final entries = <({File file, DateTime modified})>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.part')) continue;
        final stat = await entity.stat();
        entries.add((file: entity, modified: stat.modified));
      }
      if (entries.length <= _maxKeptFiles) return;
      entries.sort((a, b) => b.modified.compareTo(a.modified));
      for (final entry in entries.skip(_maxKeptFiles)) {
        if (entry.file.path == keepPath) continue;
        try {
          await entry.file.delete();
        } on FileSystemException {
          // Ignore best-effort cleanup errors.
        }
      }
    } on FileSystemException {
      // Ignore best-effort cleanup errors.
    }
  }
}
