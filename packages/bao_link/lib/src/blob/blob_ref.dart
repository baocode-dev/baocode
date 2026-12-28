import 'dart:convert';
import 'dart:typed_data';

import 'sha256.dart';

/// Cache accounting pool matching `baocode.v3.BlobPool`.
enum BlobPool {
  /// Avatars, project icons, and thumbnails (default 50 MiB LRU cap).
  avatarsIcons(1, defaultQuotaBytes: 50 * 1024 * 1024),

  /// Chat images, expanded diffs, and large tool outputs (default 150 MiB).
  chatMedia(2, defaultQuotaBytes: 150 * 1024 * 1024),

  /// User-initiated file downloads (excluded from automatic LRU by default).
  downloads(3, defaultQuotaBytes: null),

  /// Remote server binaries and offline bundles (version/quota managed).
  remoteServer(4, defaultQuotaBytes: null);

  const BlobPool(this.wireId, {this.defaultQuotaBytes});

  /// Numeric value matching `baocode.v3.BlobPool` in `blob.proto`.
  final int wireId;

  /// Default automatic LRU budget in bytes, or `null` when unmanaged.
  final int? defaultQuotaBytes;

  static BlobPool fromWireId(int id) => switch (id) {
    1 => BlobPool.avatarsIcons,
    2 => BlobPool.chatMedia,
    3 => BlobPool.downloads,
    4 => BlobPool.remoteServer,
    _ => BlobPool.chatMedia,
  };

  static BlobPool fromName(String? name) => switch (name) {
    'avatarsIcons' || 'thumb_and_icon' => BlobPool.avatarsIcons,
    'chatMedia' || 'media_and_output' => BlobPool.chatMedia,
    'downloads' || 'download' => BlobPool.downloads,
    'remoteServer' || 'server_binary' => BlobPool.remoteServer,
    _ => BlobPool.chatMedia,
  };
}

/// Server-side representation requested over `blob.get` (`baocode.v3.BlobVariant`).
enum BlobVariant {
  /// Small thumbnail (e.g. <= 320 px image) for instant rendering.
  thumb(1, extension: 'thumb'),

  /// Bounded excerpt (text head/tail or first diff lines).
  preview(2, extension: 'preview'),

  /// Exact canonical original bytes matching `BlobRef.sha256`.
  orig(3, extension: 'orig');

  const BlobVariant(this.wireId, {required this.extension});

  /// Numeric value matching `baocode.v3.BlobVariant` in `blob.proto`.
  final int wireId;

  /// Cache key suffix used on disk for derived variants.
  final String extension;

  static BlobVariant fromWireId(int id) => switch (id) {
    1 => BlobVariant.thumb,
    2 => BlobVariant.preview,
    3 => BlobVariant.orig,
    _ => BlobVariant.orig,
  };

  static BlobVariant fromName(String? name) => switch (name) {
    'thumb' => BlobVariant.thumb,
    'preview' => BlobVariant.preview,
    _ => BlobVariant.orig,
  };
}

/// Outer-header encoding matching `baocode.v3.BlobCompression`.
///
/// Chunk frames on `STREAM_KIND_BLOB` always carry raw frame flags (`codec=0`,
/// `RAW_PAYLOAD=1`, `dict_id=0`); stream compression is governed exclusively
/// by this outer field.
enum BlobCompression {
  raw(1),
  zstd(2),
  zstdPatch(3);

  const BlobCompression(this.wireId);

  final int wireId;

  static BlobCompression fromWireId(int id) => switch (id) {
    1 => BlobCompression.raw,
    2 => BlobCompression.zstd,
    3 => BlobCompression.zstdPatch,
    _ => BlobCompression.raw,
  };
}

/// Strict default POSIX file permission for regular data blobs (`0644`).
const int blobModeData = 0x1A4; // 0o644

/// Strict POSIX file permission for verified executable blobs (`0755`).
const int blobModeExecutable = 0x1ED; // 0o755

/// Clamps an advisory [mode] strictly to `0644` or `0755`.
///
/// Always strips setuid (`04000`), setgid (`02000`), sticky (`01000`),
/// group-writable (`00020`), and world-writable (`00002`) bits. Executable
/// permission (`0755`) is granted only when [allowExecutable] is `true` and
/// owner-execute (`00100`) is requested.
int clampPosixMode(int? mode, {bool allowExecutable = false}) {
  if (mode == null) {
    return allowExecutable ? blobModeExecutable : blobModeData;
  }
  final masked = mode & 0x1FF; // Discard setuid/setgid/sticky and higher bits.
  final wantsExec = (masked & 0x040) != 0; // Owner execute (0o100).
  if (allowExecutable && wantsExec) {
    return blobModeExecutable;
  }
  return blobModeData;
}

/// Sanitizes an advisory [filename] for display only.
///
/// Strips directory components and control characters. Callers must NEVER
/// interpolate even the sanitized output into a filesystem path.
String? sanitizeDisplayFilename(String? filename) {
  if (filename == null) return null;
  final trimmed = filename.trim();
  if (trimmed.isEmpty) return null;
  final parts = trimmed.split(RegExp(r'[/\\]+'));
  var leaf = parts.isNotEmpty ? parts.last.trim() : '';
  leaf = leaf.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '');
  if (leaf.isEmpty || leaf == '.' || leaf == '..') return null;
  return leaf.length > 255 ? leaf.substring(0, 255) : leaf;
}

/// Compact content-addressed placeholder replacing large inline payloads in
/// control, push, and session frames (`baocode.v3.BlobRef`).
///
/// Holding a [BlobRef] never grants access by itself; hosts must authorize
/// every `blob.stat` and `blob.get` call against the peer's granted scopes.
final class BlobRef {
  BlobRef({
    required this.sha256,
    required this.size,
    required this.mime,
    this.width,
    this.height,
    Uint8List? thumb,
    this.preview,
    String? filename,
    this.pool = BlobPool.chatMedia,
    this.lineCount,
    this.posixMode,
    this.truncated = false,
  }) : thumb = thumb == null ? null : Uint8List.fromList(thumb),
       filename = sanitizeDisplayFilename(filename) {
    if (!isValidSha256Hex(sha256)) {
      throw ArgumentError.value(
        sha256,
        'sha256',
        'must be 64 lowercase hexadecimal characters',
      );
    }
    if (size < 0) {
      throw ArgumentError.value(size, 'size', 'must be non-negative');
    }
    if (mime.isEmpty) {
      throw ArgumentError.value(mime, 'mime', 'must not be empty');
    }
    if (width != null && width! < 0) {
      throw ArgumentError.value(width, 'width', 'must be non-negative');
    }
    if (height != null && height! < 0) {
      throw ArgumentError.value(height, 'height', 'must be non-negative');
    }
    if (lineCount != null && lineCount! < 0) {
      throw ArgumentError.value(lineCount, 'lineCount', 'must be non-negative');
    }
  }

  /// Lowercase 64-character hex SHA-256 of the canonical original content.
  final String sha256;

  /// Exact uncompressed byte length of the original content.
  final int size;

  /// MIME type (e.g. `image/webp`, `text/plain`, `text/x-diff`).
  final String mime;

  /// Optional pixel width for visual assets.
  final int? width;

  /// Optional pixel height for visual assets.
  final int? height;

  /// Optional compact inline placeholder (e.g. ThumbHash or <= 2 KiB blur).
  final Uint8List? thumb;

  /// Optional short inline preview text for skeleton rendering.
  final String? preview;

  /// Display-only filename hint (never used as a filesystem path).
  final String? filename;

  /// Suggested client CAS eviction pool.
  final BlobPool pool;

  /// Optional line count for text or diff payloads.
  final int? lineCount;

  /// Advisory POSIX permission intent (always clamped by the receiver).
  final int? posixMode;

  /// Whether [preview] was truncated from the full original blob.
  final bool truncated;

  /// Serializes to a compact JSON map suitable for diagnostics or adapters.
  Map<String, Object?> toJson() => {
    'sha256': sha256,
    'size': size,
    'mime': mime,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (thumb != null) 'thumb': base64Encode(thumb!),
    if (preview != null) 'preview': preview,
    if (filename != null) 'filename': filename,
    'pool': pool.name,
    if (lineCount != null) 'lineCount': lineCount,
    if (posixMode != null) 'posixMode': posixMode,
    if (truncated) 'truncated': true,
  };

  /// Parses a [BlobRef] produced by [toJson].
  factory BlobRef.fromJson(Map<String, Object?> json) {
    final rawSha = json['sha256'];
    final rawSize = json['size'];
    final rawMime = json['mime'];
    if (rawSha is! String || !isValidSha256Hex(rawSha)) {
      throw FormatException('Invalid BlobRef.sha256', rawSha);
    }
    if (rawSize is! int || rawSize < 0) {
      throw FormatException('Invalid BlobRef.size', rawSize);
    }
    if (rawMime is! String || rawMime.isEmpty) {
      throw FormatException('Invalid BlobRef.mime', rawMime);
    }
    final rawThumb = json['thumb'];
    Uint8List? thumb;
    if (rawThumb is String) {
      thumb = Uint8List.fromList(base64Decode(rawThumb));
    }
    return BlobRef(
      sha256: rawSha,
      size: rawSize,
      mime: rawMime,
      width: json['width'] as int?,
      height: json['height'] as int?,
      thumb: thumb,
      preview: json['preview'] as String?,
      filename: json['filename'] as String?,
      pool: BlobPool.fromName(json['pool'] as String?),
      lineCount: json['lineCount'] as int?,
      posixMode: json['posixMode'] as int?,
      truncated: json['truncated'] == true,
    );
  }

  BlobRef copyWith({
    int? width,
    int? height,
    Uint8List? thumb,
    String? preview,
    String? filename,
    BlobPool? pool,
    int? lineCount,
    int? posixMode,
    bool? truncated,
  }) => BlobRef(
    sha256: sha256,
    size: size,
    mime: mime,
    width: width ?? this.width,
    height: height ?? this.height,
    thumb: thumb ?? this.thumb,
    preview: preview ?? this.preview,
    filename: filename ?? this.filename,
    pool: pool ?? this.pool,
    lineCount: lineCount ?? this.lineCount,
    posixMode: posixMode ?? this.posixMode,
    truncated: truncated ?? this.truncated,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BlobRef) return false;
    return sha256 == other.sha256 &&
        size == other.size &&
        mime == other.mime &&
        width == other.width &&
        height == other.height &&
        _bytesEqual(thumb, other.thumb) &&
        preview == other.preview &&
        filename == other.filename &&
        pool == other.pool &&
        lineCount == other.lineCount &&
        posixMode == other.posixMode &&
        truncated == other.truncated;
  }

  @override
  int get hashCode => Object.hash(
    sha256,
    size,
    mime,
    width,
    height,
    thumb == null ? null : Object.hashAll(thumb!),
    preview,
    filename,
    pool,
    lineCount,
    posixMode,
    truncated,
  );

  @override
  String toString() =>
      'BlobRef(sha256: ${sha256.substring(0, 12)}..., size: $size, mime: $mime, pool: ${pool.name})';
}

bool _bytesEqual(Uint8List? a, Uint8List? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Extracted deterministic preview snippet and metadata.
final class BlobPreviewExcerpt {
  const BlobPreviewExcerpt({
    required this.text,
    required this.lineCount,
    required this.truncated,
  });

  final String text;
  final int lineCount;
  final bool truncated;
}

/// Deterministic control-frame payload clipping helpers shared by codecs and
/// brokers so large outputs are uniformly offloaded to [BlobRef].
abstract final class BlobSummaryExtractor {
  /// Default byte threshold above which text outputs should become [BlobRef]s.
  static const int textOffloadThresholdBytes = 4 * 1024;

  /// Default head/tail byte count kept in a truncated text preview.
  static const int textPreviewEdgeBytes = 1024;

  /// Default line threshold above which diffs should become [BlobRef]s.
  static const int diffOffloadThresholdLines = 80;

  /// Default number of leading lines kept in a truncated diff preview.
  static const int diffPreviewLines = 20;

  /// Default maximum inline thumbnail placeholder size in bytes.
  static const int maxInlineThumbBytes = 2 * 1024;

  /// Separator inserted between the head and tail excerpts of truncated text.
  static const String truncationMarker = '\n...\n';

  /// Returns `true` when UTF-8 encoded [text] exceeds [thresholdBytes].
  static bool shouldOffloadText(
    String text, {
    int thresholdBytes = textOffloadThresholdBytes,
  }) => utf8.encode(text).length > thresholdBytes;

  /// Returns `true` when [diff] has more than [maxLines] lines.
  static bool shouldOffloadDiff(
    String diff, {
    int maxLines = diffOffloadThresholdLines,
  }) => countLines(diff) > maxLines;

  /// Counts logical lines in [text] (`0` for empty input).
  static int countLines(String text) {
    if (text.isEmpty) return 0;
    var lines = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        if (i < text.length - 1) lines++;
      }
    }
    return lines;
  }

  /// Extracts a UTF-8-safe head+tail preview from [text].
  ///
  /// When [bytes] fits within `headBytes + tailBytes`, returns the full text
  /// with `truncated = false`. Otherwise returns up to [headBytes] from the
  /// start and [tailBytes] from the end separated by [truncationMarker],
  /// backing off across multi-byte UTF-8 boundaries so no code point is split.
  static BlobPreviewExcerpt extractTextPreview(
    String text, {
    int headBytes = textPreviewEdgeBytes,
    int tailBytes = textPreviewEdgeBytes,
  }) {
    if (headBytes < 0 || tailBytes < 0) {
      throw ArgumentError('headBytes and tailBytes must be non-negative');
    }
    final bytes = utf8.encode(text);
    final lines = countLines(text);
    if (bytes.length <= headBytes + tailBytes) {
      return BlobPreviewExcerpt(text: text, lineCount: lines, truncated: false);
    }
    final headEnd = _utf8HeadBoundary(bytes, headBytes);
    final tailStart = _utf8TailBoundary(bytes, bytes.length - tailBytes);
    final head = utf8.decode(bytes.sublist(0, headEnd), allowMalformed: true);
    final tail = tailBytes == 0
        ? ''
        : utf8.decode(bytes.sublist(tailStart), allowMalformed: true);
    final combined = tail.isEmpty ? '$head...' : '$head$truncationMarker$tail';
    return BlobPreviewExcerpt(
      text: combined,
      lineCount: lines,
      truncated: true,
    );
  }

  /// Extracts the first [maxLines] lines from a diff string deterministically.
  static BlobPreviewExcerpt extractDiffPreview(
    String diff, {
    int maxLines = diffPreviewLines,
  }) {
    if (maxLines < 0) {
      throw ArgumentError.value(maxLines, 'maxLines', 'must be non-negative');
    }
    final totalLines = countLines(diff);
    if (totalLines <= maxLines) {
      return BlobPreviewExcerpt(
        text: diff,
        lineCount: totalLines,
        truncated: false,
      );
    }
    if (maxLines == 0) {
      return BlobPreviewExcerpt(
        text: '',
        lineCount: totalLines,
        truncated: true,
      );
    }
    final out = StringBuffer();
    var seen = 0;
    var start = 0;
    while (seen < maxLines && start < diff.length) {
      final nl = diff.indexOf('\n', start);
      if (nl < 0) {
        out.write(diff.substring(start));
        seen++;
        break;
      }
      out.write(diff.substring(start, nl));
      seen++;
      if (seen < maxLines) out.write('\n');
      start = nl + 1;
    }
    return BlobPreviewExcerpt(
      text: out.toString(),
      lineCount: totalLines,
      truncated: true,
    );
  }

  /// Builds a deterministic [BlobRef] for a text payload.
  static BlobRef buildTextBlobRef(
    String text, {
    String mime = 'text/plain',
    String? filename,
    BlobPool pool = BlobPool.chatMedia,
    int headBytes = textPreviewEdgeBytes,
    int tailBytes = textPreviewEdgeBytes,
  }) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final excerpt = extractTextPreview(
      text,
      headBytes: headBytes,
      tailBytes: tailBytes,
    );
    return BlobRef(
      sha256: sha256Hex(bytes),
      size: bytes.length,
      mime: mime,
      preview: excerpt.text,
      filename: filename,
      pool: pool,
      lineCount: excerpt.lineCount,
      posixMode: blobModeData,
      truncated: excerpt.truncated,
    );
  }

  /// Builds a deterministic [BlobRef] for a diff payload.
  static BlobRef buildDiffBlobRef(
    String diff, {
    String mime = 'text/x-diff',
    String? filename,
    BlobPool pool = BlobPool.chatMedia,
    int maxPreviewLines = diffPreviewLines,
  }) {
    final bytes = Uint8List.fromList(utf8.encode(diff));
    final excerpt = extractDiffPreview(diff, maxLines: maxPreviewLines);
    return BlobRef(
      sha256: sha256Hex(bytes),
      size: bytes.length,
      mime: mime,
      preview: excerpt.text,
      filename: filename,
      pool: pool,
      lineCount: excerpt.lineCount,
      posixMode: blobModeData,
      truncated: excerpt.truncated,
    );
  }

  /// Builds a deterministic [BlobRef] for image bytes.
  ///
  /// Drops [thumb] if it exceeds [maxInlineThumbBytes] so control frames stay
  /// compact.
  static BlobRef buildImageBlobRef(
    Uint8List bytes, {
    required String mime,
    int? width,
    int? height,
    Uint8List? thumb,
    String? filename,
    BlobPool pool = BlobPool.chatMedia,
  }) {
    final safeThumb = (thumb != null && thumb.length <= maxInlineThumbBytes)
        ? thumb
        : null;
    return BlobRef(
      sha256: sha256Hex(bytes),
      size: bytes.length,
      mime: mime,
      width: width,
      height: height,
      thumb: safeThumb,
      filename: filename,
      pool: pool,
      posixMode: blobModeData,
    );
  }

  static int _utf8HeadBoundary(List<int> bytes, int maxLen) {
    if (maxLen >= bytes.length) return bytes.length;
    var end = maxLen;
    // Step back over trailing UTF-8 continuation bytes (10xxxxxx).
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return end;
  }

  static int _utf8TailBoundary(List<int> bytes, int start) {
    if (start <= 0) return 0;
    var pos = start;
    // Advance past leading UTF-8 continuation bytes (10xxxxxx).
    while (pos < bytes.length && (bytes[pos] & 0xC0) == 0x80) {
      pos++;
    }
    return pos;
  }
}
