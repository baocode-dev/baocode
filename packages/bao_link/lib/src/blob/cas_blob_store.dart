import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'blob_ref.dart';
import 'sha256.dart';

/// Base exception for all CAS blob storage and transfer errors.
class BlobException implements Exception {
  const BlobException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Thrown when a requested blob is missing or unauthorized for the peer.
///
/// Hosts intentionally use the same error for both cases so unauthorized peers
/// cannot probe whether a hash exists in the store.
class BlobNotFoundException extends BlobException {
  const BlobNotFoundException(this.sha256) : super('Blob not found: $sha256');

  final String sha256;
}

/// Thrown when committed bytes fail SHA-256 verification.
class BlobHashMismatchException extends BlobException {
  const BlobHashMismatchException({
    required this.expected,
    required this.actual,
  }) : super('SHA-256 mismatch: expected $expected, got $actual');

  final String expected;
  final String actual;
}

/// Thrown when a resume upload offset does not match the persisted `.part` size.
class BlobOffsetMismatchException extends BlobException {
  const BlobOffsetMismatchException({
    required this.expectedOffset,
    required this.requestedOffset,
  }) : super(
         'Resume offset mismatch: expected $expectedOffset, got $requestedOffset',
       );

  final int expectedOffset;
  final int requestedOffset;
}

/// Thrown when a blob parameter fails validation (hash, path, size, range).
class BlobInvalidArgumentException extends BlobException {
  const BlobInvalidArgumentException(super.message);
}

/// Thrown when an upload exceeds its declared size or store limit.
class BlobSizeLimitException extends BlobException {
  const BlobSizeLimitException(super.message);
}

/// Thrown when an in-flight transfer is cancelled via a cancel token.
class BlobCancelledException extends BlobException {
  const BlobCancelledException([super.message = 'Blob transfer cancelled']);
}

/// Thrown when a peer sends a malformed `STREAM_KIND_BLOB` frame or sequence.
class BlobProtocolException extends BlobException {
  const BlobProtocolException(super.message);
}

/// Authorization policy checked on every `stat` and `openRead` operation.
///
/// Holding a hash never implies access rights. Implementations must return
/// `false` for any hash not reachable from an AuthGuard scope granted to
/// [peerId].
abstract interface class BlobScopeAuthorizer {
  bool canAccess(String peerId, String sha256);
}

/// Authorizer that permits access to every valid blob hash (for local/test use).
final class AllowAllBlobAuthorizer implements BlobScopeAuthorizer {
  const AllowAllBlobAuthorizer();

  @override
  bool canAccess(String peerId, String sha256) => true;
}

/// Authorizer that denies all access by default.
final class DenyAllBlobAuthorizer implements BlobScopeAuthorizer {
  const DenyAllBlobAuthorizer();

  @override
  bool canAccess(String peerId, String sha256) => false;
}

/// In-memory per-peer allowlist authorizer for testing and simple hosts.
final class ScopedMapBlobAuthorizer implements BlobScopeAuthorizer {
  ScopedMapBlobAuthorizer([Map<String, Set<String>>? initial]) {
    if (initial != null) {
      for (final entry in initial.entries) {
        _grants[entry.key] = Set<String>.from(entry.value);
      }
    }
  }

  final Map<String, Set<String>> _grants = {};

  void grant(String peerId, String sha256) {
    _grants.putIfAbsent(peerId, () => <String>{}).add(sha256);
  }

  void revoke(String peerId, [String? sha256]) {
    if (sha256 == null) {
      _grants.remove(peerId);
      return;
    }
    _grants[peerId]?.remove(sha256);
  }

  @override
  bool canAccess(String peerId, String sha256) =>
      _grants[peerId]?.contains(sha256) ?? false;
}

/// Result returned by an injected [ThumbnailGenerator].
final class BlobThumbnail {
  BlobThumbnail({
    required Uint8List bytes,
    this.mime = 'image/webp',
    this.width,
    this.height,
  }) : bytes = Uint8List.fromList(bytes);

  final Uint8List bytes;
  final String mime;
  final int? width;
  final int? height;
}

/// Callback that generates a thumbnail variant on demand from [origFile].
typedef ThumbnailGenerator = FutureOr<BlobThumbnail?> Function(
  String sha256,
  File origFile,
  String mime,
);

/// Callback that generates a preview variant on demand from [origFile].
typedef PreviewGenerator = FutureOr<Uint8List?> Function(
  String sha256,
  File origFile,
  String mime,
);

/// Optional hook for applying a clamped POSIX mode to a committed file.
typedef PosixModeApplier = Future<void> Function(File file, int clampedMode);

/// Partial upload state owned exclusively by one `(peerId, sha256)` pair.
final class BlobPartialState {
  const BlobPartialState({
    required this.sha256,
    required this.receivedOffset,
    required this.expectedSize,
  });

  final String sha256;
  final int receivedOffset;
  final int expectedSize;

  Map<String, Object?> toJson() => {
    'sha256': sha256,
    'receivedOffset': receivedOffset,
    'expectedSize': expectedSize,
  };

  factory BlobPartialState.fromJson(Map<String, Object?> json) {
    final sha256 = json['sha256'];
    final received = json['receivedOffset'];
    final expected = json['expectedSize'];
    if (sha256 is! String || !isValidSha256Hex(sha256)) {
      throw FormatException('Invalid partial sha256', sha256);
    }
    if (received is! int || received < 0) {
      throw FormatException('Invalid partial receivedOffset', received);
    }
    if (expected is! int || expected < 0) {
      throw FormatException('Invalid partial expectedSize', expected);
    }
    return BlobPartialState(
      sha256: sha256,
      receivedOffset: received,
      expectedSize: expected,
    );
  }
}

/// Result of a batch `blob.stat` query scoped to a single requesting peer.
final class BlobStatResult {
  const BlobStatResult({
    this.have = const [],
    this.partial = const [],
    this.missing = const [],
  });

  final List<String> have;
  final List<BlobPartialState> partial;
  final List<String> missing;

  Map<String, Object?> toJson() => {
    'have': have,
    'partial': [for (final p in partial) p.toJson()],
    'missing': missing,
  };

  factory BlobStatResult.fromJson(Map<String, Object?> json) {
    final rawHave = json['have'];
    final rawPartial = json['partial'];
    final rawMissing = json['missing'];
    return BlobStatResult(
      have: rawHave is List ? rawHave.whereType<String>().toList() : const [],
      partial: rawPartial is List
          ? [
              for (final item in rawPartial)
                if (item is Map<String, Object?>)
                  BlobPartialState.fromJson(item),
            ]
          : const [],
      missing: rawMissing is List
          ? rawMissing.whereType<String>().toList()
          : const [],
    );
  }
}

/// Metadata for an indexed blob object stored in [CasBlobStore].
final class BlobEntryMeta {
  BlobEntryMeta({
    required this.sha256,
    required this.size,
    required this.mime,
    required this.pool,
    required this.posixMode,
    required this.lastAccessSeq,
    required this.lastAccessMs,
    required this.createdAtMs,
  });

  final String sha256;
  final int size;
  String mime;
  BlobPool pool;
  int posixMode;
  int lastAccessSeq;
  int lastAccessMs;
  final int createdAtMs;

  Map<String, Object?> toJson() => {
    'sha256': sha256,
    'size': size,
    'mime': mime,
    'pool': pool.name,
    'posixMode': posixMode,
    'lastAccessSeq': lastAccessSeq,
    'lastAccessMs': lastAccessMs,
    'createdAtMs': createdAtMs,
  };

  static BlobEntryMeta? fromJson(Map<String, Object?> json) {
    final sha = json['sha256'];
    final size = json['size'];
    if (sha is! String || !isValidSha256Hex(sha)) return null;
    if (size is! int || size < 0) return null;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    return BlobEntryMeta(
      sha256: sha,
      size: size,
      mime: (json['mime'] as String?) ?? 'application/octet-stream',
      pool: BlobPool.fromName(json['pool'] as String?),
      posixMode: clampPosixMode(json['posixMode'] as int?),
      lastAccessSeq: (json['lastAccessSeq'] as int?) ?? 0,
      lastAccessMs: (json['lastAccessMs'] as int?) ?? nowMs,
      createdAtMs: (json['createdAtMs'] as int?) ?? nowMs,
    );
  }
}

/// Result returned when a [BlobPutSession] commits cleanly.
final class BlobCommitResult {
  const BlobCommitResult({
    required this.sha256,
    required this.size,
    required this.posixMode,
    required this.pool,
    required this.alreadyExisted,
  });

  final String sha256;
  final int size;
  final int posixMode;
  final BlobPool pool;
  final bool alreadyExisted;
}

/// Summary returned by [CasBlobStore.evictPool].
final class BlobEvictionReport {
  const BlobEvictionReport({
    required this.pool,
    required this.evictedHashes,
    required this.freedBytes,
    required this.remainingBytes,
  });

  final BlobPool pool;
  final List<String> evictedHashes;
  final int freedBytes;
  final int remainingBytes;
}

/// Descriptor returned by [CasBlobStore.openRead].
final class BlobReadStream {
  const BlobReadStream({
    required this.sha256,
    required this.variant,
    required this.totalSize,
    required this.offset,
    required this.length,
    required this.mime,
    required this.stream,
    required this._onRelease,
  });

  final String sha256;
  final BlobVariant variant;
  final int totalSize;
  final int offset;
  final int length;
  final String mime;
  final Stream<Uint8List> stream;
  final void Function() _onRelease;

  /// Releases the underlying reader hold idempotently.
  ///
  /// Call this if the caller aborts before listening to [stream] (for example
  /// if sending a response header fails).
  void release() => _onRelease();
}

/// Active resumable upload session scoped strictly to `(peerId, sha256)`.
final class BlobPutSession {
  BlobPutSession._({
    required this._store,
    required this.peerId,
    required this.peerKey,
    required this.sha256,
    required this.expectedSize,
    required this.mime,
    required this.pool,
    required this.posixMode,
    required this.partFile,
    required this.metaFile,
    required int initialOffset,
  }) : _bytesWritten = initialOffset;

  /// Minimum bytes appended between periodic `.meta` sidecar updates.
  static const int _metaSyncByteInterval = 1024 * 1024;

  /// Minimum wall-clock time between periodic `.meta` sidecar updates.
  static const Duration _metaSyncTimeInterval = Duration(milliseconds: 500);

  final CasBlobStore _store;
  final String peerId;
  final String peerKey;
  final String sha256;
  final int expectedSize;
  final String mime;
  final BlobPool pool;
  final int posixMode;
  final File partFile;
  final File metaFile;

  RandomAccessFile? _raf;
  int _bytesWritten;
  int _lastMetaBytes = 0;
  DateTime? _lastMetaAt;
  bool _closed = false;
  Future<void> _opChain = Future<void>.value();

  /// Number of bytes durably written in the `.part` file so far.
  int get bytesWritten => _bytesWritten;

  /// Remaining bytes needed before [commit] can succeed.
  int get remainingBytes => expectedSize - _bytesWritten;

  bool get isClosed => _closed;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opChain = _opChain.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<void> _open() async {
    await partFile.parent.create(recursive: true);
    _raf = await partFile.open(mode: FileMode.writeOnlyAppend);
    await _raf!.setPosition(_bytesWritten);
    await _writeMeta();
  }

  /// Appends [chunk] sequentially to the peer-isolated `.part` file.
  Future<void> writeChunk(List<int> chunk) => _serialized(() async {
    if (_closed) {
      throw StateError('BlobPutSession is already closed');
    }
    if (chunk.isEmpty) return;
    if (_bytesWritten + chunk.length > expectedSize) {
      throw BlobSizeLimitException(
        'Chunk overflows expected size $expectedSize '
        '(current: $_bytesWritten, chunk: ${chunk.length})',
      );
    }
    final raf = _raf!;
    await raf.writeFrom(chunk);
    _bytesWritten += chunk.length;
    await _maybeWriteMeta();
  });

  /// Flushes buffered writes to the OS file descriptor.
  Future<void> flush() => _serialized(() async {
    if (_closed) return;
    await _raf?.flush();
    await _writeMeta();
  });

  /// Verifies total length and SHA-256 of the `.part` file, applies the
  /// clamped POSIX mode, and atomically commits into `blobs/<aa>/<sha256>`.
  ///
  /// On length or hash mismatch, deletes the `.part` and `.meta` files before
  /// throwing so corrupted data is never left behind.
  Future<BlobCommitResult> commit() => _serialized(() async {
    if (_closed) {
      throw StateError('BlobPutSession is already closed');
    }
    _closed = true;
    try {
      await _raf?.flush();
      await _raf?.close();
      _raf = null;

      if (_bytesWritten != expectedSize) {
        await _deletePartFiles();
        throw BlobSizeLimitException(
          'Incomplete upload for $sha256: expected $expectedSize bytes, '
          'received $_bytesWritten bytes',
        );
      }

      final stat = await partFile.stat();
      if (stat.size != expectedSize) {
        await _deletePartFiles();
        throw BlobSizeLimitException(
          'Part file size mismatch for $sha256: expected $expectedSize, '
          'on disk ${stat.size}',
        );
      }

      final actualHash = await sha256FileHex(partFile);
      if (actualHash != sha256) {
        await _deletePartFiles();
        throw BlobHashMismatchException(expected: sha256, actual: actualHash);
      }

      final result = await _store._commitVerifiedFile(
        source: partFile,
        sha256: sha256,
        size: expectedSize,
        mime: mime,
        pool: pool,
        posixMode: posixMode,
      );
      await _safeDelete(metaFile);
      return result;
    } finally {
      if (_raf != null) {
        try {
          await _raf!.close();
        } on Object {
          // Ignore close errors during failure unwinding.
        }
        _raf = null;
      }
      _store._releaseActivePart(peerKey);
    }
  });

  /// Aborts this upload session.
  ///
  /// When [deletePart] is `false` (default), the `.part` file and `.meta`
  /// sidecar remain on disk so the same peer can resume later.
  Future<void> abort({bool deletePart = false}) => _serialized(() async {
    if (_closed) return;
    _closed = true;
    try {
      await _raf?.flush();
      await _raf?.close();
    } on Object {
      // Best-effort cleanup.
    } finally {
      _raf = null;
      if (deletePart) {
        await _deletePartFiles();
      } else {
        await _writeMeta();
      }
      _store._releaseActivePart(peerKey);
    }
  });

  Future<void> _maybeWriteMeta() async {
    final now = _store._now().toUtc();
    final elapsed = _lastMetaAt == null
        ? _metaSyncTimeInterval
        : now.difference(_lastMetaAt!);
    final bytesDelta = _bytesWritten - _lastMetaBytes;
    if (bytesDelta >= _metaSyncByteInterval ||
        elapsed >= _metaSyncTimeInterval) {
      await _writeMeta();
    }
  }

  Future<void> _writeMeta() async {
    final now = _store._now().toUtc();
    final nowMs = now.millisecondsSinceEpoch;
    final payload = jsonEncode({
      'sha256': sha256,
      'expectedSize': expectedSize,
      'mime': mime,
      'pool': pool.name,
      'posixMode': posixMode,
      'updatedAtMs': nowMs,
    });
    final tmp = File('${metaFile.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await _atomicRename(tmp, metaFile);
    _lastMetaBytes = _bytesWritten;
    _lastMetaAt = now;
  }

  Future<void> _deletePartFiles() async {
    await _safeDelete(partFile);
    await _safeDelete(metaFile);
    await _safeDelete(File('${metaFile.path}.tmp'));
    await _store._pruneEmptyDir(partFile.parent);
  }
}

/// Asynchronous disk-backed Content-Addressed Storage (CAS) engine.
///
/// Disk layout:
/// ```text
/// <rootDir>/
///   blobs/<aa>/<sha256>                 // Immutable verified originals
///   variants/<aa>/<sha256>.<variant>    // Cached thumb / preview derivatives
///   parts/<peerHash>/<sha256>.part      // Per-peer isolated staging uploads
///   parts/<peerHash>/<sha256>.meta      // Resume metadata & expiry timestamp
///   index.json                          // Lightweight persisted LRU metadata
/// ```
///
/// Security invariants (see `docs/protocol-v3.md` §6.3):
/// - Every `stat` and `openRead` verifies [authorizer] before revealing
///   existence; unauthorized hashes report as `missing` / throw
///   [BlobNotFoundException].
/// - Partial uploads and resume offsets are strictly isolated by
///   `SHA-256("baocode/blob-part-peer/v1:" || peerId)`.
/// - Client-supplied filenames are never interpolated into filesystem paths.
/// - POSIX permissions are clamped strictly to `0644` or `0755`.
final class CasBlobStore {
  CasBlobStore({
    required this.rootDir,
    BlobScopeAuthorizer? authorizer,
    Map<BlobPool, int?>? poolQuotas,
    this.thumbnailGenerator,
    this.previewGenerator,
    PosixModeApplier? posixModeApplier,
    DateTime Function()? clock,
    this.maxBlobSizeBytes = 512 * 1024 * 1024,
    this.partMaxAge = const Duration(hours: 24),
  }) : authorizer = authorizer ?? const DenyAllBlobAuthorizer(),
       _poolQuotas = {
         for (final pool in BlobPool.values)
           pool: (poolQuotas != null && poolQuotas.containsKey(pool))
               ? poolQuotas[pool]
               : pool.defaultQuotaBytes,
       },
       _posixModeApplier = posixModeApplier ?? _defaultApplyPosixMode,
       _clock = clock ?? DateTime.now;

  final Directory rootDir;
  final BlobScopeAuthorizer authorizer;
  final Map<BlobPool, int?> _poolQuotas;
  final ThumbnailGenerator? thumbnailGenerator;
  final PreviewGenerator? previewGenerator;
  final PosixModeApplier _posixModeApplier;
  final DateTime Function() _clock;

  /// Hard upper bound accepted on any single upload (default 512 MiB).
  final int maxBlobSizeBytes;

  /// Age after which abandoned `.part` staging files are purged (default 24 h).
  final Duration partMaxAge;

  final Map<String, BlobEntryMeta> _entries = {};
  final Map<String, int> _activeReaders = {};
  final Set<String> _activeParts = {};
  final Map<String, Future<void>> _inflightVariantGen = {};

  int _nextAccessSeq = 1;
  bool _initialized = false;
  Future<void>? _initFuture;
  bool _closed = false;
  Future<void>? _persistInFlight;
  bool _persistDirty = false;
  Future<void> _evictChain = Future<void>.value();
  int _tmpCounter = 0;

  Directory get _blobsDir => Directory('${rootDir.path}/blobs');
  Directory get _variantsDir => Directory('${rootDir.path}/variants');
  Directory get _partsDir => Directory('${rootDir.path}/parts');
  File get _indexFile => File('${rootDir.path}/index.json');

  DateTime _now() => _clock();

  /// Creates directories, loads the persisted LRU index, reconciles missing
  /// files, and optionally removes expired `.part` files.
  ///
  /// Concurrent calls share the same initialization future so `_loadIndex`
  /// never runs twice.
  Future<void> init({bool cleanupExpired = true}) {
    if (_initialized) return Future<void>.value();
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _doInit(cleanupExpired: cleanupExpired);
    _initFuture = future;
    return future.whenComplete(() {
      if (!_initialized) {
        _initFuture = null;
      }
    });
  }

  Future<void> _doInit({required bool cleanupExpired}) async {
    await _blobsDir.create(recursive: true);
    await _variantsDir.create(recursive: true);
    await _partsDir.create(recursive: true);
    await _loadIndex();
    if (cleanupExpired) {
      await cleanupExpiredParts();
    }
    _initialized = true;
  }

  Future<void> _ensureInit() async {
    if (!_initialized) {
      await init(cleanupExpired: false);
    }
  }

  /// Returns the canonical disk path for a verified original blob.
  File blobFile(String sha256) {
    _assertValidSha256(sha256);
    return File('${_blobsDir.path}/${sha256.substring(0, 2)}/$sha256');
  }

  /// Returns the canonical disk path for a cached derived variant.
  File variantFile(String sha256, BlobVariant variant) {
    _assertValidSha256(sha256);
    if (variant == BlobVariant.orig) return blobFile(sha256);
    return File(
      '${_variantsDir.path}/${sha256.substring(0, 2)}/$sha256.${variant.extension}',
    );
  }

  /// Computes the isolated directory key for [peerId]'s `.part` staging files.
  static String peerPartitionKey(String peerId) =>
      sha256Hex(utf8.encode('baocode/blob-part-peer/v1:$peerId'));

  /// Returns the isolated `.part` path for `(peerId, sha256)`.
  File partFile(String peerId, String sha256) {
    _assertValidSha256(sha256);
    final peerHash = peerPartitionKey(peerId);
    return File('${_partsDir.path}/$peerHash/$sha256.part');
  }

  File _partMetaFile(String peerId, String sha256) {
    final peerHash = peerPartitionKey(peerId);
    return File('${_partsDir.path}/$peerHash/$sha256.meta');
  }

  /// Returns the total indexed byte usage for [pool].
  int poolUsageBytes(BlobPool pool) {
    var total = 0;
    for (final entry in _entries.values) {
      if (entry.pool == pool) total += entry.size;
    }
    return total;
  }

  /// Returns the configured quota in bytes for [pool], or `null` if unmanaged.
  int? poolQuotaBytes(BlobPool pool) => _poolQuotas[pool];

  /// Returns immutable metadata for [sha256] when indexed (internal/host use).
  BlobEntryMeta? lookupMeta(String sha256) => _entries[sha256];

  /// Returns the current persisted byte length of `(peerId, sha256).part`.
  Future<int> partLength(String peerId, String sha256) async {
    await _ensureInit();
    _assertValidSha256(sha256);
    final file = partFile(peerId, sha256);
    if (!await file.exists()) return 0;
    return (await file.stat()).size;
  }

  /// Checks which hashes in [hashes] are present, partially uploaded by
  /// [peerId], or missing.
  ///
  /// Unauthorized hashes are never reported in `have` (they fall through to
  /// `missing` unless [peerId] itself owns an active `.part` file for them).
  Future<BlobStatResult> stat(String peerId, Iterable<String> hashes) async {
    await _ensureInit();
    final have = <String>[];
    final partial = <BlobPartialState>[];
    final missing = <String>[];
    final seen = <String>{};

    for (final rawHash in hashes) {
      if (!seen.add(rawHash)) continue;
      if (!isValidSha256Hex(rawHash)) {
        missing.add(rawHash);
        continue;
      }

      final allowed = authorizer.canAccess(peerId, rawHash);
      if (allowed && await blobFile(rawHash).exists()) {
        have.add(rawHash);
        continue;
      }

      final part = await _readPartialState(peerId, rawHash);
      if (part != null) {
        partial.add(part);
      } else {
        missing.add(rawHash);
      }
    }

    return BlobStatResult(have: have, partial: partial, missing: missing);
  }

  /// Opens a verified blob (or derived variant) for streaming read.
  ///
  /// Always enforces [authorizer]; unauthorized or absent hashes both throw
  /// [BlobNotFoundException]. Refreshes the entry's LRU recency on every hit.
  Future<BlobReadStream> openRead(
    String peerId,
    String sha256, {
    BlobVariant variant = BlobVariant.orig,
    int offset = 0,
    int? length,
  }) async {
    await _ensureInit();
    if (!isValidSha256Hex(sha256)) {
      throw BlobNotFoundException(sha256);
    }
    if (offset < 0) {
      throw BlobInvalidArgumentException(
        'offset must be non-negative: $offset',
      );
    }
    if (length != null && length < 0) {
      throw BlobInvalidArgumentException(
        'length must be non-negative: $length',
      );
    }
    if (!authorizer.canAccess(peerId, sha256)) {
      throw BlobNotFoundException(sha256);
    }

    // Increment active reader count synchronously before any filesystem await
    // so concurrent eviction cannot delete this blob mid-open.
    _activeReaders[sha256] = (_activeReaders[sha256] ?? 0) + 1;
    var released = false;
    void releaseReader() {
      if (released) return;
      released = true;
      final next = (_activeReaders[sha256] ?? 1) - 1;
      if (next <= 0) {
        _activeReaders.remove(sha256);
      } else {
        _activeReaders[sha256] = next;
      }
    }

    try {
      final orig = blobFile(sha256);
      if (!await orig.exists()) {
        _entries.remove(sha256);
        _schedulePersistIndex();
        throw BlobNotFoundException(sha256);
      }

      // Refresh LRU order on every authorized read hit.
      _touchEntry(sha256, await orig.stat());

      File target = orig;
      var mime = _entries[sha256]?.mime ?? 'application/octet-stream';

      if (variant != BlobVariant.orig) {
        final resolved = await _ensureVariant(sha256, orig, mime, variant);
        if (resolved == null) {
          throw BlobNotFoundException(sha256);
        }
        target = resolved.$1;
        mime = resolved.$2;
      }

      final totalSize = (await target.stat()).size;
      if (offset > totalSize) {
        throw BlobInvalidArgumentException(
          'Range offset $offset exceeds blob size $totalSize',
        );
      }
      final remaining = totalSize - offset;
      final readLen = length == null
          ? remaining
          : (length < remaining ? length : remaining);
      final end = offset + readLen;

      final rawStream = readLen == 0
          ? const Stream<Uint8List>.empty()
          : target.openRead(offset, end).map((chunk) {
              return chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
            });

      return BlobReadStream(
        sha256: sha256,
        variant: variant,
        totalSize: totalSize,
        offset: offset,
        length: readLen,
        mime: mime,
        stream: _trackReaderLifecycle(rawStream, releaseReader),
        onRelease: releaseReader,
      );
    } on Object {
      releaseReader();
      rethrow;
    }
  }

  /// Stores local [bytes] directly into the CAS after computing or verifying
  /// SHA-256, applies the clamped POSIX mode, updates LRU, and evicts if over
  /// the pool quota.
  Future<BlobCommitResult> putLocal(
    Uint8List bytes, {
    String? expectedSha256,
    String mime = 'application/octet-stream',
    BlobPool pool = BlobPool.chatMedia,
    int? posixMode,
    bool allowExecutable = false,
  }) async {
    await _ensureInit();
    if (bytes.length > maxBlobSizeBytes) {
      throw BlobSizeLimitException(
        'Blob size ${bytes.length} exceeds limit $maxBlobSizeBytes',
      );
    }
    final actualHash = sha256Hex(bytes);
    if (expectedSha256 != null) {
      _assertValidSha256(expectedSha256);
      if (actualHash != expectedSha256) {
        throw BlobHashMismatchException(
          expected: expectedSha256,
          actual: actualHash,
        );
      }
    }
    final clamped = clampPosixMode(
      posixMode,
      allowExecutable: allowExecutable || pool == BlobPool.remoteServer,
    );
    final targetDir = Directory(
      '${_blobsDir.path}/${actualHash.substring(0, 2)}',
    );
    await targetDir.create(recursive: true);
    final tmp = File('${targetDir.path}/.$actualHash.${_tmpCounter++}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    return _commitVerifiedFile(
      source: tmp,
      sha256: actualHash,
      size: bytes.length,
      mime: mime,
      pool: pool,
      posixMode: clamped,
    );
  }

  /// Starts or resumes a peer-isolated upload session for `(peerId, sha256)`.
  ///
  /// Strictly enforces `offset == currentPartLength` so resumed writes never
  /// create gaps or silently overwrite prior bytes.
  Future<BlobPutSession> beginOrResumePut({
    required String peerId,
    required String sha256,
    required int expectedSize,
    required int offset,
    String mime = 'application/octet-stream',
    BlobPool pool = BlobPool.chatMedia,
    int? posixMode,
    bool allowExecutable = false,
  }) async {
    _assertValidSha256(sha256);
    if (expectedSize < 0) {
      throw BlobInvalidArgumentException(
        'expectedSize must be non-negative: $expectedSize',
      );
    }
    if (expectedSize > maxBlobSizeBytes) {
      throw BlobSizeLimitException(
        'expectedSize $expectedSize exceeds maxBlobSizeBytes $maxBlobSizeBytes',
      );
    }
    if (offset < 0 || offset > expectedSize) {
      throw BlobInvalidArgumentException(
        'offset $offset out of range [0, $expectedSize]',
      );
    }

    final peerHash = peerPartitionKey(peerId);
    final partKey = '$peerHash/$sha256';
    // Reserve the slot synchronously before the first await so concurrent
    // calls for the same (peerId, sha256) cannot open duplicate writers.
    if (!_activeParts.add(partKey)) {
      throw StateError(
        'An upload session is already active for this (peerId, sha256)',
      );
    }

    try {
      await _ensureInit();

      final pFile = partFile(peerId, sha256);
      final mFile = _partMetaFile(peerId, sha256);
      final currentLen = await pFile.exists() ? (await pFile.stat()).size : 0;

      if (offset != currentLen) {
        throw BlobOffsetMismatchException(
          expectedOffset: currentLen,
          requestedOffset: offset,
        );
      }

      if (currentLen > 0 && await mFile.exists()) {
        final meta = await _readMetaJson(mFile);
        final prevExpected = meta?['expectedSize'];
        if (prevExpected is int && prevExpected != expectedSize) {
          throw BlobInvalidArgumentException(
            'Resume expectedSize $expectedSize disagrees with existing part '
            'expectedSize $prevExpected',
          );
        }
      }

      // Executable permission is granted strictly by the explicit caller
      // parameter, never inferred from the requested pool name.
      final clamped = clampPosixMode(
        posixMode,
        allowExecutable: allowExecutable,
      );

      final session = BlobPutSession._(
        store: this,
        peerId: peerId,
        peerKey: partKey,
        sha256: sha256,
        expectedSize: expectedSize,
        mime: mime,
        pool: pool,
        posixMode: clamped,
        partFile: pFile,
        metaFile: mFile,
        initialOffset: currentLen,
      );
      await session._open();
      return session;
    } on Object {
      _activeParts.remove(partKey);
      rethrow;
    }
  }

  /// Removes any `.part` staging files for `(peerId, sha256)` owned by [peerId].
  Future<void> discardPart(String peerId, String sha256) async {
    await _ensureInit();
    _assertValidSha256(sha256);
    final pFile = partFile(peerId, sha256);
    final mFile = _partMetaFile(peerId, sha256);
    await _safeDelete(pFile);
    await _safeDelete(mFile);
    await _safeDelete(File('${mFile.path}.tmp'));
    await _pruneEmptyDir(pFile.parent);
  }

  /// Removes all abandoned `.part` staging files older than [maxAge] (defaults
  /// to [partMaxAge], 24 hours). Returns the number of expired `.part` files
  /// deleted.
  Future<int> cleanupExpiredParts({Duration? maxAge}) async {
    if (!await _partsDir.exists()) return 0;
    final threshold = maxAge ?? partMaxAge;
    final now = _now().toUtc();
    var removed = 0;

    await for (final peerEntity in _partsDir.list(followLinks: false)) {
      if (peerEntity is! Directory) continue;
      final peerHash = _basename(peerEntity.path);
      await for (final fileEntity in peerEntity.list(followLinks: false)) {
        if (fileEntity is! File || !fileEntity.path.endsWith('.part')) continue;
        final name = _basename(fileEntity.path);
        final sha256 = name.substring(0, name.length - '.part'.length);
        final partKey = '$peerHash/$sha256';
        if (_activeParts.contains(partKey)) continue;

        final metaFile = File('${peerEntity.path}/$sha256.meta');
        DateTime updatedAt;
        final meta = await _readMetaJson(metaFile);
        final updatedMs = meta?['updatedAtMs'];
        if (updatedMs is int) {
          updatedAt = DateTime.fromMillisecondsSinceEpoch(
            updatedMs,
            isUtc: true,
          );
        } else {
          updatedAt = (await fileEntity.stat()).modified.toUtc();
        }

        if (now.difference(updatedAt) > threshold) {
          await _safeDelete(fileEntity);
          await _safeDelete(metaFile);
          await _safeDelete(File('${metaFile.path}.tmp'));
          removed++;
        }
      }
      await _pruneEmptyDir(peerEntity);
    }

    return removed;
  }

  /// Evicts least-recently-used entries in [pool] until usage is at or below
  /// its configured quota (or [overrideQuotaBytes]).
  ///
  /// Serialized across concurrent callers; entries marked for eviction are
  /// removed synchronously from the index before deleting files on disk.
  /// [keepSha256] protects a freshly committed object from immediate eviction.
  Future<BlobEvictionReport> evictPool(
    BlobPool pool, {
    int? overrideQuotaBytes,
    String? keepSha256,
  }) {
    final completer = Completer<BlobEvictionReport>();
    _evictChain = _evictChain.then((_) async {
      try {
        completer.complete(
          await _evictPoolLocked(
            pool,
            overrideQuotaBytes: overrideQuotaBytes,
            keepSha256: keepSha256,
          ),
        );
      } on Object catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<BlobEvictionReport> _evictPoolLocked(
    BlobPool pool, {
    int? overrideQuotaBytes,
    String? keepSha256,
  }) async {
    await _ensureInit();
    final quota = overrideQuotaBytes ?? _poolQuotas[pool];
    var total = poolUsageBytes(pool);
    if (quota == null || total <= quota) {
      return BlobEvictionReport(
        pool: pool,
        evictedHashes: const [],
        freedBytes: 0,
        remainingBytes: total,
      );
    }

    final candidates =
        _entries.values.where((e) => e.pool == pool).toList(growable: false)
          ..sort((a, b) => a.lastAccessSeq.compareTo(b.lastAccessSeq));

    final evicted = <String>[];
    var freed = 0;

    // Synchronously detach victims from `_entries` before awaiting disk IO so
    // concurrent reads/evictions cannot observe or double-count them.
    for (final entry in candidates) {
      if (total <= quota) break;
      if (entry.sha256 == keepSha256) continue;
      if ((_activeReaders[entry.sha256] ?? 0) > 0) continue;
      if (_entries.remove(entry.sha256) == null) continue;
      total -= entry.size;
      freed += entry.size;
      evicted.add(entry.sha256);
    }

    for (final sha in evicted) {
      await _deleteBlobAndVariants(sha);
    }

    if (evicted.isNotEmpty) {
      await flushIndex();
    }

    return BlobEvictionReport(
      pool: pool,
      evictedHashes: evicted,
      freedBytes: freed,
      remainingBytes: total,
    );
  }

  /// Forces any pending LRU index writes to disk immediately.
  Future<void> flushIndex() async {
    _persistDirty = true;
    while (_persistDirty) {
      if (_persistInFlight != null) {
        await _persistInFlight;
        continue;
      }
      _persistDirty = false;
      final future = _writeIndexSnapshot();
      _persistInFlight = future;
      try {
        await future;
      } finally {
        _persistInFlight = null;
      }
    }
  }

  /// Flushes any pending index writes and stops future background persistence.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await flushIndex();
  }

  Future<BlobCommitResult> _commitVerifiedFile({
    required File source,
    required String sha256,
    required int size,
    required String mime,
    required BlobPool pool,
    required int posixMode,
  }) async {
    final target = blobFile(sha256);
    await target.parent.create(recursive: true);
    final existed = await target.exists();

    await _posixModeApplier(source, posixMode);

    if (existed) {
      // Content is identical (verified by SHA-256); discard duplicate temp file.
      await _safeDelete(source);
    } else {
      await _atomicRename(source, target);
    }

    final nowMs = _now().toUtc().millisecondsSinceEpoch;
    final seq = _nextAccessSeq++;
    final existing = _entries[sha256];
    if (existing != null) {
      existing
        ..lastAccessSeq = seq
        ..lastAccessMs = nowMs;
      if (existing.mime == 'application/octet-stream' &&
          mime != 'application/octet-stream') {
        existing.mime = mime;
      }
    } else {
      _entries[sha256] = BlobEntryMeta(
        sha256: sha256,
        size: size,
        mime: mime,
        pool: pool,
        posixMode: posixMode,
        lastAccessSeq: seq,
        lastAccessMs: nowMs,
        createdAtMs: nowMs,
      );
    }

    final effectivePool = _entries[sha256]!.pool;
    await evictPool(effectivePool, keepSha256: sha256);
    _schedulePersistIndex();

    return BlobCommitResult(
      sha256: sha256,
      size: size,
      posixMode: posixMode,
      pool: effectivePool,
      alreadyExisted: existed,
    );
  }

  Future<(File, String)?> _ensureVariant(
    String sha256,
    File origFile,
    String origMime,
    BlobVariant variant,
  ) async {
    final cached = variantFile(sha256, variant);
    final mimeFile = File('${cached.path}.mime');
    if (await cached.exists()) {
      final cachedMime = await mimeFile.exists()
          ? (await mimeFile.readAsString()).trim()
          : _defaultVariantMime(variant, origMime);
      return (cached, cachedMime.isEmpty ? origMime : cachedMime);
    }

    final inflightKey = '$sha256.${variant.extension}';
    final pending = _inflightVariantGen[inflightKey];
    if (pending != null) {
      await pending;
      if (await cached.exists()) {
        final cachedMime = await mimeFile.exists()
            ? (await mimeFile.readAsString()).trim()
            : _defaultVariantMime(variant, origMime);
        return (cached, cachedMime.isEmpty ? origMime : cachedMime);
      }
      return null;
    }

    final completer = Completer<void>();
    _inflightVariantGen[inflightKey] = completer.future;
    try {
      Uint8List? bytes;
      String variantMime;
      if (variant == BlobVariant.thumb) {
        final gen = thumbnailGenerator;
        if (gen == null) return null;
        final thumb = await gen(sha256, origFile, origMime);
        if (thumb == null) return null;
        bytes = thumb.bytes;
        variantMime = thumb.mime;
      } else {
        final gen = previewGenerator;
        if (gen != null) {
          bytes = await gen(sha256, origFile, origMime);
          variantMime = origMime;
        } else if (origMime.startsWith('text/')) {
          final text = await origFile.readAsString();
          final excerpt = origMime == 'text/x-diff'
              ? BlobSummaryExtractor.extractDiffPreview(text)
              : BlobSummaryExtractor.extractTextPreview(text);
          bytes = Uint8List.fromList(utf8.encode(excerpt.text));
          variantMime = origMime;
        } else {
          return null;
        }
        if (bytes == null) return null;
      }

      await cached.parent.create(recursive: true);
      final tmp = File('${cached.path}.${_tmpCounter++}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await _posixModeApplier(tmp, blobModeData);
      await _atomicRename(tmp, cached);
      final tmpMime = File('${mimeFile.path}.${_tmpCounter++}.tmp');
      await tmpMime.writeAsString(variantMime, flush: true);
      await _atomicRename(tmpMime, mimeFile);
      return (cached, variantMime);
    } finally {
      _inflightVariantGen.remove(inflightKey);
      completer.complete();
    }
  }

  String _defaultVariantMime(BlobVariant variant, String origMime) {
    if (variant == BlobVariant.thumb) return 'image/webp';
    return origMime;
  }

  void _touchEntry(String sha256, FileStat stat) {
    final nowMs = _now().toUtc().millisecondsSinceEpoch;
    final entry = _entries[sha256];
    if (entry != null) {
      entry
        ..lastAccessSeq = _nextAccessSeq++
        ..lastAccessMs = nowMs;
    } else {
      _entries[sha256] = BlobEntryMeta(
        sha256: sha256,
        size: stat.size,
        mime: 'application/octet-stream',
        pool: BlobPool.chatMedia,
        posixMode: blobModeData,
        lastAccessSeq: _nextAccessSeq++,
        lastAccessMs: nowMs,
        createdAtMs: nowMs,
      );
    }
    _schedulePersistIndex();
  }

  Stream<Uint8List> _trackReaderLifecycle(
    Stream<Uint8List> source,
    void Function() release,
  ) {
    late final StreamController<Uint8List> controller;
    StreamSubscription<Uint8List>? sub;
    controller = StreamController<Uint8List>(
      onListen: () {
        sub = source.listen(
          controller.add,
          onError: controller.addError,
          onDone: () {
            release();
            unawaited(controller.close());
          },
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () async {
        release();
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  void _releaseActivePart(String peerKey) {
    _activeParts.remove(peerKey);
  }

  Future<BlobPartialState?> _readPartialState(
    String peerId,
    String sha256,
  ) async {
    final pFile = partFile(peerId, sha256);
    if (!await pFile.exists()) return null;
    final received = (await pFile.stat()).size;
    final meta = await _readMetaJson(_partMetaFile(peerId, sha256));
    final expected = meta?['expectedSize'];
    return BlobPartialState(
      sha256: sha256,
      receivedOffset: received,
      expectedSize: expected is int ? expected : 0,
    );
  }

  Future<Map<String, Object?>?> _readMetaJson(File file) async {
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, Object?> ? decoded : null;
    } on Object {
      return null;
    }
  }

  Future<void> _deleteBlobAndVariants(String sha256) async {
    final bFile = blobFile(sha256);
    await _safeDelete(bFile);
    await _pruneEmptyDir(bFile.parent);
    for (final variant in const [BlobVariant.thumb, BlobVariant.preview]) {
      final vFile = variantFile(sha256, variant);
      await _safeDelete(vFile);
      await _safeDelete(File('${vFile.path}.mime'));
      await _pruneEmptyDir(vFile.parent);
    }
  }

  void _schedulePersistIndex() {
    if (_closed) return;
    _persistDirty = true;
    if (_persistInFlight != null) return;
    _persistDirty = false;
    final future = _writeIndexSnapshot();
    _persistInFlight = future;
    unawaited(
      future.whenComplete(() {
        _persistInFlight = null;
        if (!_closed && _persistDirty) {
          _schedulePersistIndex();
        }
      }),
    );
  }

  Future<void> _writeIndexSnapshot() async {
    final snapshot = jsonEncode({
      'version': 1,
      'nextAccessSeq': _nextAccessSeq,
      'entries': [for (final e in _entries.values) e.toJson()],
    });
    final tmp = File('${_indexFile.path}.${_tmpCounter++}.tmp');
    await tmp.writeAsString(snapshot, flush: true);
    await _atomicRename(tmp, _indexFile);
  }

  Future<void> _loadIndex() async {
    if (!await _indexFile.exists()) {
      await _rebuildIndexFromDisk();
      return;
    }
    try {
      final raw = jsonDecode(await _indexFile.readAsString());
      if (raw is! Map<String, Object?>) {
        await _rebuildIndexFromDisk();
        return;
      }
      final savedSeq = raw['nextAccessSeq'];
      if (savedSeq is int && savedSeq > _nextAccessSeq) {
        _nextAccessSeq = savedSeq;
      }
      final list = raw['entries'];
      if (list is! List) {
        await _rebuildIndexFromDisk();
        return;
      }
      for (final item in list) {
        if (item is! Map<String, Object?>) continue;
        final meta = BlobEntryMeta.fromJson(item);
        if (meta == null) continue;
        if (!await blobFile(meta.sha256).exists()) continue;
        _entries[meta.sha256] = meta;
        if (meta.lastAccessSeq >= _nextAccessSeq) {
          _nextAccessSeq = meta.lastAccessSeq + 1;
        }
      }
    } on Object {
      // Rebuild index from disk so surviving blobs stay under LRU accounting.
      _entries.clear();
      await _rebuildIndexFromDisk();
    }
  }

  Future<void> _rebuildIndexFromDisk() async {
    if (!await _blobsDir.exists()) return;
    final discovered = <(String sha256, int size, DateTime modified)>[];
    await for (final bucket in _blobsDir.list(followLinks: false)) {
      if (bucket is! Directory) continue;
      final prefix = _basename(bucket.path);
      if (prefix.length != 2) continue;
      await for (final entity in bucket.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _basename(entity.path);
        if (!isValidSha256Hex(name) || !name.startsWith(prefix)) continue;
        try {
          final st = await entity.stat();
          discovered.add((name, st.size, st.modified.toUtc()));
        } on Object {
          // Skip files removed concurrently during recovery scan.
        }
      }
    }
    discovered.sort((a, b) => a.$3.compareTo(b.$3));
    for (final item in discovered) {
      final tsMs = item.$3.millisecondsSinceEpoch;
      _entries[item.$1] = BlobEntryMeta(
        sha256: item.$1,
        size: item.$2,
        mime: 'application/octet-stream',
        pool: BlobPool.chatMedia,
        posixMode: blobModeData,
        lastAccessSeq: _nextAccessSeq++,
        lastAccessMs: tsMs,
        createdAtMs: tsMs,
      );
    }
    if (discovered.isNotEmpty) {
      await _writeIndexSnapshot();
    }
  }

  Future<void> _pruneEmptyDir(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      final isEmpty = await dir.list(followLinks: false).isEmpty;
      if (isEmpty) {
        await dir.delete();
      }
    } on Object {
      // Directory may have been repopulated concurrently.
    }
  }
}

void _assertValidSha256(String sha256) {
  if (!isValidSha256Hex(sha256)) {
    throw BlobInvalidArgumentException(
      'Invalid SHA-256 hex digest (expected 64 lowercase hex chars): $sha256',
    );
  }
}

String _basename(String path) {
  final idx = path.lastIndexOf(RegExp(r'[/\\]'));
  return idx < 0 ? path : path.substring(idx + 1);
}

Future<void> _safeDelete(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } on Object {
    // Ignore missing/already-removed files.
  }
}

Future<void> _atomicRename(File source, File target) async {
  try {
    await source.rename(target.path);
  } on FileSystemException {
    // Windows does not always overwrite an existing target on rename.
    if (await target.exists()) {
      await target.delete();
    }
    await source.rename(target.path);
  }
}

Future<void> _defaultApplyPosixMode(File file, int clampedMode) async {
  if (Platform.isWindows) return;
  try {
    final absPath = file.absolute.path;
    if (!absPath.startsWith('/')) return;
    final stat = await file.stat();
    if ((stat.mode & 0xFFF) == clampedMode) return;
    final octal = clampedMode.toRadixString(8).padLeft(4, '0');
    // macOS BSD chmod rejects '--' and exits 1; GNU chmod accepts '--'.
    final args = Platform.isMacOS ? [octal, absPath] : ['--', octal, absPath];
    await Process.run('chmod', args);
  } on Object {
    // Best-effort when chmod is unavailable in restricted environments.
  }
}
