import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'blob_ref.dart';
import 'cas_blob_store.dart';
import 'sha256.dart';

/// Abstraction matching `IrohRawStream` so `BlobTransferSession` plugs
/// directly onto `STREAM_KIND_BLOB` raw QUIC streams without extra adapters.
abstract interface class BlobByteChannel {
  Future<void> write(List<int> data);
  Future<Uint8List?> read({int maxBytes = 65536});
  Future<void> finish();
  void reset();
}

/// Cooperative cancellation token for `blob.get` and `blob.put` transfers.
final class BlobCancelToken {
  final Completer<Object?> _completer = Completer<Object?>();
  bool _cancelled = false;
  Object? _reason;

  bool get isCancelled => _cancelled;
  Object? get reason => _reason;
  Future<Object?> get whenCancelled => _completer.future;

  void cancel([Object? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    _completer.complete(reason);
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw BlobCancelledException(
        _reason == null ? 'Blob transfer cancelled' : '$_reason',
      );
    }
  }
}

/// Progress snapshot emitted after each transferred chunk.
final class BlobProgress {
  const BlobProgress({
    required this.transferredBytes,
    required this.totalBytes,
    required this.chunkBytes,
  });

  final int transferredBytes;
  final int totalBytes;
  final int chunkBytes;

  double get fraction =>
      totalBytes <= 0 ? 1.0 : (transferredBytes / totalBytes).clamp(0.0, 1.0);
}

/// Operation discriminator encoded in `BlobTransferCodec` control frames.
enum BlobControlOp {
  statRequest('blob.stat.req'),
  statResponse('blob.stat.res'),
  getRequest('blob.get.req'),
  getHeader('blob.get.hdr'),
  putHeader('blob.put.hdr'),
  putAck('blob.put.ack'),
  error('blob.error');

  const BlobControlOp(this.wireName);

  final String wireName;

  static BlobControlOp fromWireName(String name) => switch (name) {
    'blob.stat.req' => BlobControlOp.statRequest,
    'blob.stat.res' => BlobControlOp.statResponse,
    'blob.get.req' => BlobControlOp.getRequest,
    'blob.get.hdr' => BlobControlOp.getHeader,
    'blob.put.hdr' => BlobControlOp.putHeader,
    'blob.put.ack' => BlobControlOp.putAck,
    'blob.error' => BlobControlOp.error,
    _ => throw BlobProtocolException('Unknown blob control op: $name'),
  };
}

/// Decoded `STREAM_KIND_BLOB` frame header + payload.
final class BlobWireFrame {
  const BlobWireFrame({
    required this.flags,
    required this.dictId,
    required this.body,
  });

  final int flags;
  final int dictId;
  final Uint8List body;

  bool get isRawPayload => (flags & BlobTransferCodec.flagRawPayload) != 0;
  bool get isEndOfStream => (flags & BlobTransferCodec.flagEndOfStream) != 0;
  int get codecBits => flags & BlobTransferCodec.flagCodecMask;
}

/// Decoded response header preceding raw chunk frames on `blob.get`.
final class BlobGetResponseHeader {
  const BlobGetResponseHeader({
    required this.sha256,
    required this.variant,
    required this.totalSize,
    required this.offset,
    required this.length,
    required this.mime,
    required this.compression,
    required this.chunkSize,
  });

  final String sha256;
  final BlobVariant variant;
  final int totalSize;
  final int offset;
  final int length;
  final String mime;
  final BlobCompression compression;
  final int chunkSize;

  Map<String, Object?> toJson() => {
    'op': BlobControlOp.getHeader.wireName,
    'sha256': sha256,
    'variant': variant.name,
    'totalSize': totalSize,
    'offset': offset,
    'length': length,
    'mime': mime,
    'compression': compression.wireId,
    'chunkSize': chunkSize,
  };

  factory BlobGetResponseHeader.fromJson(
    Map<String, Object?> json,
  ) => BlobGetResponseHeader(
    sha256: json['sha256'] as String? ?? '',
    variant: BlobVariant.fromName(json['variant'] as String?),
    totalSize: json['totalSize'] as int? ?? 0,
    offset: json['offset'] as int? ?? 0,
    length: json['length'] as int? ?? 0,
    mime: json['mime'] as String? ?? 'application/octet-stream',
    compression: BlobCompression.fromWireId(json['compression'] as int? ?? 1),
    chunkSize: json['chunkSize'] as int? ?? BlobTransferCodec.defaultChunkSize,
  );
}

/// Acknowledgment returned after `blob.put` (or instant-dedup `stat` hit).
final class BlobPutAck {
  const BlobPutAck({
    required this.ok,
    required this.sha256,
    required this.persistedBytes,
    this.alreadyHad = false,
    this.errorMessage,
    this.fallbackFullUpload = false,
    this.expectedOffset,
  });

  final bool ok;
  final String sha256;
  final int persistedBytes;
  final bool alreadyHad;
  final String? errorMessage;
  final bool fallbackFullUpload;
  final int? expectedOffset;

  Map<String, Object?> toJson() => {
    'op': BlobControlOp.putAck.wireName,
    'ok': ok,
    'sha256': sha256,
    'persistedBytes': persistedBytes,
    if (alreadyHad) 'alreadyHad': true,
    if (errorMessage != null) 'errorMessage': errorMessage,
    if (fallbackFullUpload) 'fallbackFullUpload': true,
    if (expectedOffset != null) 'expectedOffset': expectedOffset,
  };

  factory BlobPutAck.fromJson(Map<String, Object?> json) => BlobPutAck(
    ok: json['ok'] == true,
    sha256: json['sha256'] as String? ?? '',
    persistedBytes: json['persistedBytes'] as int? ?? 0,
    alreadyHad: json['alreadyHad'] == true,
    errorMessage: json['errorMessage'] as String?,
    fallbackFullUpload: json['fallbackFullUpload'] == true,
    expectedOffset: json['expectedOffset'] as int?,
  );
}

/// Framing codec implementing `docs/protocol-v3.md` §2.2 & §2.5 for
/// `STREAM_KIND_BLOB`.
///
/// Every stream begins with the 1-byte `0x04` stream kind prefix, followed by
/// 6-byte frame headers (`u32_be body_len | u8 flags | u8 dict_id`).
/// Chunk frames strictly enforce the single-layer compression invariant:
/// `codec = 0`, `FRAME_FLAG_RAW_PAYLOAD = 1`, `dict_id = 0`.
abstract final class BlobTransferCodec {
  /// 1-byte stream prefix for `STREAM_KIND_BLOB`.
  static const int streamKindBlob = 0x04;

  /// Fixed frame header size in bytes.
  static const int frameHeaderLength = 6;

  /// Maximum allowed frame body size (32 MiB protocol ceiling).
  static const int maxFrameBodyLength = 32 * 1024 * 1024;

  /// Flag bitfield masks matching `baocode.v3.FrameFlagBits`.
  static const int flagCodecMask = 0x03;
  static const int codecRaw = 0x00;
  static const int flagRawPayload = 0x04;
  static const int flagEndOfStream = 0x10;

  /// Maximum hashes accepted in a single `blob.stat` batch request.
  static const int maxStatBatchSize = 256;

  /// Recommended chunk sizes from `docs/protocol-v3.md` §2.5.
  static const int defaultChunkSize = 64 * 1024;
  static const int weakLinkMaxChunkSize = 128 * 1024;
  static const int lanMaxChunkSize = 1024 * 1024;

  /// Clamps a requested chunk size to `[1, lanMaxChunkSize]`.
  static int clampChunkSize(int requested) {
    if (requested <= 0) return defaultChunkSize;
    if (requested > lanMaxChunkSize) return lanMaxChunkSize;
    return requested;
  }

  /// Encodes a single framed message with a 6-byte header.
  static Uint8List encodeFrame(
    List<int> body, {
    int flags = codecRaw,
    int dictId = 0,
  }) {
    if (body.length > maxFrameBodyLength) {
      throw BlobProtocolException(
        'Frame body length ${body.length} exceeds limit $maxFrameBodyLength',
      );
    }
    final out = Uint8List(frameHeaderLength + body.length);
    final len = body.length;
    out[0] = (len >>> 24) & 0xff;
    out[1] = (len >>> 16) & 0xff;
    out[2] = (len >>> 8) & 0xff;
    out[3] = len & 0xff;
    out[4] = flags & 0xff;
    out[5] = dictId & 0xff;
    out.setRange(frameHeaderLength, out.length, body);
    return out;
  }

  /// Encodes a raw blob chunk frame obeying §2.5 single-layer compression.
  static Uint8List encodeRawChunkFrame(
    List<int> chunk, {
    bool endOfStream = false,
  }) {
    final flags = flagRawPayload | (endOfStream ? flagEndOfStream : 0);
    return encodeFrame(chunk, flags: flags, dictId: 0);
  }

  /// Encodes a JSON control header frame.
  static Uint8List encodeControlJson(Map<String, Object?> payload) {
    final bytes = utf8.encode(jsonEncode(payload));
    return encodeFrame(bytes, flags: codecRaw, dictId: 0);
  }

  /// Decodes a JSON control payload from a non-raw frame body.
  static Map<String, Object?> decodeControlJson(BlobWireFrame frame) {
    if (frame.isRawPayload ||
        frame.codecBits != codecRaw ||
        frame.dictId != 0) {
      throw BlobProtocolException(
        'Invalid control frame flags=0x${frame.flags.toRadixString(16)}, '
        'dictId=${frame.dictId} (must set RAW_PAYLOAD=0, codec=RAW, dictId=0)',
      );
    }
    try {
      final decoded = jsonDecode(utf8.decode(frame.body));
      if (decoded is! Map<String, Object?>) {
        throw const BlobProtocolException(
          'Control frame must be a JSON object',
        );
      }
      return decoded;
    } on BlobProtocolException {
      rethrow;
    } on Object catch (error) {
      throw BlobProtocolException('Malformed control frame JSON: $error');
    }
  }

  /// Validates the §2.5 single-layer compression invariant on a chunk frame.
  static void assertValidRawChunkFrame(BlobWireFrame frame) {
    if (!frame.isRawPayload ||
        frame.codecBits != codecRaw ||
        frame.dictId != 0) {
      throw BlobProtocolException(
        'Invalid chunk frame flags=0x${frame.flags.toRadixString(16)}, '
        'dictId=${frame.dictId} (must set RAW_PAYLOAD=1, codec=RAW, dictId=0)',
      );
    }
  }
}

/// Buffered exact-byte reader over an arbitrary [BlobByteChannel].
final class _BufferedChannelReader {
  _BufferedChannelReader(this._channel);

  final BlobByteChannel _channel;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _eof = false;

  Future<Uint8List?> readExact(
    int length, {
    bool allowEofAtStart = false,
  }) async {
    while (_buffer.length < length) {
      if (_eof) {
        if (allowEofAtStart && _buffer.isEmpty) return null;
        throw const BlobProtocolException(
          'Unexpected EOF while reading blob frame',
        );
      }
      final chunk = await _channel.read(maxBytes: 65536);
      if (chunk == null) {
        _eof = true;
        continue;
      }
      if (chunk.isNotEmpty) {
        _buffer.add(chunk);
      }
    }
    final all = _buffer.takeBytes();
    final head = Uint8List.sublistView(all, 0, length);
    if (all.length > length) {
      _buffer.add(Uint8List.sublistView(all, length));
    }
    return Uint8List.fromList(head);
  }

  Future<int> readStreamKindPrefix() async {
    final byte = await readExact(1);
    return byte![0];
  }

  Future<BlobWireFrame?> readFrame({bool allowEof = false}) async {
    final header = await readExact(
      BlobTransferCodec.frameHeaderLength,
      allowEofAtStart: allowEof,
    );
    if (header == null) return null;
    final bodyLen =
        (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
    if (bodyLen > BlobTransferCodec.maxFrameBodyLength) {
      throw BlobProtocolException(
        'Incoming frame body length $bodyLen exceeds limit '
        '${BlobTransferCodec.maxFrameBodyLength}',
      );
    }
    final flags = header[4];
    final dictId = header[5];
    final body = bodyLen == 0 ? Uint8List(0) : (await readExact(bodyLen))!;
    return BlobWireFrame(flags: flags, dictId: dictId, body: body);
  }
}

/// Host-controlled policy governing remote `blob.put` requests.
///
/// Remote peers must never self-authorize executable bits or unbounded cache
/// pools; hosts opt in explicitly per peer via [BlobTransferSession.uploadPolicyForPeer].
final class BlobUploadPolicy {
  const BlobUploadPolicy({
    this.allowedPools = const {BlobPool.avatarsIcons, BlobPool.chatMedia},
    this.defaultPool = BlobPool.chatMedia,
    this.allowExecutable = false,
    this.executablePools,
    this.allowUnboundedPool = false,
    this.maxBlobSizeBytes,
    this.maxBlobSizeBytesByPool,
  });

  /// Pools a remote peer is permitted to upload into.
  final Set<BlobPool> allowedPools;

  /// Fallback pool when a remote peer omits `pool`.
  final BlobPool defaultPool;

  /// Whether the host permits `0755` executable mode on remote uploads.
  final bool allowExecutable;

  /// Pools eligible for `0755` executable mode when [allowExecutable] is true.
  /// Defaults to `{BlobPool.remoteServer}` when omitted so executable bits are
  /// never granted to `avatarsIcons` or `chatMedia` accidentally.
  final Set<BlobPool>? executablePools;

  /// Whether the host permits remote uploads into pools with `null` quota.
  final bool allowUnboundedPool;

  /// Optional per-policy upload size ceiling in bytes.
  final int? maxBlobSizeBytes;

  /// Optional per-pool upload size ceilings overriding [maxBlobSizeBytes].
  final Map<BlobPool, int>? maxBlobSizeBytesByPool;

  /// Whether `0755` executable mode is permitted for uploads into [pool].
  bool allowExecutableFor(BlobPool pool) =>
      allowExecutable &&
      (executablePools?.contains(pool) ?? pool == BlobPool.remoteServer);

  /// Effective upload size ceiling in bytes for [pool], if configured.
  int? maxSizeFor(BlobPool pool) =>
      maxBlobSizeBytesByPool?[pool] ?? maxBlobSizeBytes;
}

/// Client and server protocol state machine for `blob.stat`, `blob.get`, and
/// resumable `blob.put` over [BlobByteChannel].
final class BlobTransferSession {
  const BlobTransferSession({
    this.store,
    this.uploadPolicy = const BlobUploadPolicy(),
    this.uploadPolicyForPeer,
  });

  /// Local store used when serving incoming peer requests.
  final CasBlobStore? store;

  /// Default host policy applied to remote `blob.put` requests.
  final BlobUploadPolicy uploadPolicy;

  /// Optional per-peer override returning the host's [BlobUploadPolicy].
  final BlobUploadPolicy Function(String peerId)? uploadPolicyForPeer;

  /// Client: batch-checks which hashes [peer] already has or partially holds.
  Future<BlobStatResult> stat(
    BlobByteChannel channel,
    List<String> sha256List, {
    BlobCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final reader = _BufferedChannelReader(channel);
    await channel.write(const [BlobTransferCodec.streamKindBlob]);
    await channel.write(
      BlobTransferCodec.encodeControlJson({
        'op': BlobControlOp.statRequest.wireName,
        'sha256List': sha256List,
      }),
    );
    await channel.finish();

    final frame = await reader.readFrame();
    if (frame == null) {
      throw const BlobProtocolException('Missing blob.stat response frame');
    }
    final json = BlobTransferCodec.decodeControlJson(frame);
    final op = BlobControlOp.fromWireName(_requireString(json, 'op'));
    if (op == BlobControlOp.error) {
      throw _decodeErrorFrame(json);
    }
    if (op != BlobControlOp.statResponse) {
      throw BlobProtocolException('Expected blob.stat.res, got ${op.wireName}');
    }
    try {
      return BlobStatResult.fromJson(json);
    } on FormatException catch (error) {
      throw BlobProtocolException('Invalid blob.stat response: $error');
    }
  }

  /// Client: downloads a blob (or byte range / variant) into memory.
  ///
  /// Full `orig` fetches (`offset == 0` and `length == null`) always verify
  /// the complete SHA-256 digest inside [getToSink].
  Future<Uint8List> getBytes(
    BlobByteChannel channel, {
    required String sha256,
    BlobVariant variant = BlobVariant.orig,
    int offset = 0,
    int? length,
    int chunkSize = BlobTransferCodec.defaultChunkSize,
    BlobCancelToken? cancelToken,
    void Function(BlobProgress progress)? onProgress,
  }) async {
    final builder = BytesBuilder(copy: false);
    await getToSink(
      channel,
      sha256: sha256,
      variant: variant,
      offset: offset,
      length: length,
      chunkSize: chunkSize,
      onChunk: builder.add,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    return builder.takeBytes();
  }

  /// Client: streams a `blob.get` response chunk-by-chunk into [onChunk].
  ///
  /// Strictly validates `header.sha256`, `header.variant`, `header.offset`,
  /// `header.compression == raw`, and bounds before accepting payload bytes.
  /// Full `orig` requests (`offset == 0` and `length == null`) require
  /// `header.length == header.totalSize` and always verify the full SHA-256.
  Future<BlobGetResponseHeader> getToSink(
    BlobByteChannel channel, {
    required String sha256,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    BlobVariant variant = BlobVariant.orig,
    int offset = 0,
    int? length,
    int chunkSize = BlobTransferCodec.defaultChunkSize,
    BlobCancelToken? cancelToken,
    void Function(BlobProgress progress)? onProgress,
  }) async {
    cancelToken?.throwIfCancelled();
    var transferDone = false;
    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancelled.then((_) {
          if (!transferDone) {
            channel.reset();
          }
        }),
      );
    }

    try {
      final reader = _BufferedChannelReader(channel);
      await channel.write(const [BlobTransferCodec.streamKindBlob]);
      await channel.write(
        BlobTransferCodec.encodeControlJson({
          'op': BlobControlOp.getRequest.wireName,
          'sha256': sha256,
          'variant': variant.name,
          'offset': offset,
          'length': ?length,
          'chunkSize': BlobTransferCodec.clampChunkSize(chunkSize),
        }),
      );
      await channel.finish();

      final headerFrame = await reader.readFrame();
      if (headerFrame == null) {
        throw const BlobProtocolException('Missing blob.get header frame');
      }
      final headerJson = BlobTransferCodec.decodeControlJson(headerFrame);
      final op = BlobControlOp.fromWireName(_requireString(headerJson, 'op'));
      if (op == BlobControlOp.error) {
        throw _decodeErrorFrame(headerJson);
      }
      if (op != BlobControlOp.getHeader) {
        throw BlobProtocolException(
          'Expected blob.get.hdr, got ${op.wireName}',
        );
      }
      final header = _parseGetHeader(headerJson);
      final isFullOrig =
          variant == BlobVariant.orig && offset == 0 && length == null;

      if (header.sha256 != sha256) {
        throw BlobProtocolException(
          'blob.get header sha256 mismatch: expected $sha256, '
          'got ${header.sha256}',
        );
      }
      if (header.variant != variant) {
        throw BlobProtocolException(
          'blob.get header variant mismatch: expected ${variant.name}, '
          'got ${header.variant.name}',
        );
      }
      if (header.offset != offset) {
        throw BlobProtocolException(
          'blob.get header offset mismatch: expected $offset, '
          'got ${header.offset}',
        );
      }
      if (header.compression != BlobCompression.raw) {
        throw BlobProtocolException(
          'Unsupported blob.get compression: ${header.compression.name}',
        );
      }
      if (header.totalSize < 0 ||
          header.length < 0 ||
          header.offset < 0 ||
          header.offset + header.length > header.totalSize) {
        throw BlobProtocolException(
          'Invalid blob.get header range: offset=${header.offset}, '
          'length=${header.length}, totalSize=${header.totalSize}',
        );
      }
      if (isFullOrig && header.length != header.totalSize) {
        throw BlobProtocolException(
          'Full orig blob.get rejected partial header: '
          'length=${header.length}, totalSize=${header.totalSize}',
        );
      }
      if (length != null && header.length > length) {
        throw BlobProtocolException(
          'blob.get header length ${header.length} exceeds requested $length',
        );
      }

      var received = 0;
      final hasher = isFullOrig ? Sha256Sink() : null;

      while (true) {
        if (cancelToken?.isCancelled == true) {
          channel.reset();
          cancelToken!.throwIfCancelled();
        }
        final frame = await reader.readFrame(allowEof: true);
        if (frame == null) break;
        BlobTransferCodec.assertValidRawChunkFrame(frame);
        if (frame.body.isNotEmpty) {
          if (received + frame.body.length > header.length) {
            throw BlobProtocolException(
              'blob.get stream exceeded declared length ${header.length}',
            );
          }
          hasher?.add(frame.body);
          await onChunk(frame.body);
          received += frame.body.length;
          onProgress?.call(
            BlobProgress(
              transferredBytes: received,
              totalBytes: header.length,
              chunkBytes: frame.body.length,
            ),
          );
        }
        if (frame.isEndOfStream) break;
      }

      if (received != header.length) {
        throw BlobProtocolException(
          'Truncated blob.get stream for $sha256: expected ${header.length} '
          'bytes, received $received bytes',
        );
      }
      if (hasher != null) {
        final actual = hasher.finalizeHex();
        if (actual != sha256) {
          throw BlobHashMismatchException(expected: sha256, actual: actual);
        }
      }
      return header;
    } on Object {
      if (cancelToken?.isCancelled == true) {
        cancelToken!.throwIfCancelled();
      }
      rethrow;
    } finally {
      transferDone = true;
    }
  }

  /// Client: uploads bytes starting from [resumeOffset] using fixed-size raw
  /// chunk frames and waits for [BlobPutAck].
  Future<BlobPutAck> put(
    BlobByteChannel channel, {
    required String sha256,
    required int totalSize,
    required Stream<List<int>> Function(int offset) openFromOffset,
    int resumeOffset = 0,
    String mime = 'application/octet-stream',
    BlobPool pool = BlobPool.chatMedia,
    int? posixMode,
    String? filename,
    int chunkSize = BlobTransferCodec.defaultChunkSize,
    BlobCancelToken? cancelToken,
    void Function(BlobProgress progress)? onProgress,
  }) async {
    cancelToken?.throwIfCancelled();
    var transferDone = false;
    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancelled.then((_) {
          if (!transferDone) {
            channel.reset();
          }
        }),
      );
    }

    try {
      final safeChunk = BlobTransferCodec.clampChunkSize(chunkSize);
      final reader = _BufferedChannelReader(channel);

      await channel.write(const [BlobTransferCodec.streamKindBlob]);
      await channel.write(
        BlobTransferCodec.encodeControlJson({
          'op': BlobControlOp.putHeader.wireName,
          'sha256': sha256,
          'totalSize': totalSize,
          'offset': resumeOffset,
          'mime': mime,
          'pool': pool.name,
          'compression': BlobCompression.raw.wireId,
          'posixMode': ?posixMode,
          if (filename != null) 'filename': sanitizeDisplayFilename(filename),
          'chunkSize': safeChunk,
        }),
      );

      var sent = resumeOffset;
      final pending = BytesBuilder(copy: false);

      Future<void> flushChunk(Uint8List slice) async {
        if (cancelToken?.isCancelled == true) {
          channel.reset();
          cancelToken!.throwIfCancelled();
        }
        await channel.write(BlobTransferCodec.encodeRawChunkFrame(slice));
        sent += slice.length;
        onProgress?.call(
          BlobProgress(
            transferredBytes: sent,
            totalBytes: totalSize,
            chunkBytes: slice.length,
          ),
        );
      }

      await for (final piece in openFromOffset(resumeOffset)) {
        if (cancelToken?.isCancelled == true) {
          channel.reset();
          cancelToken!.throwIfCancelled();
        }
        if (piece.isEmpty) continue;
        pending.add(piece);
        while (pending.length >= safeChunk) {
          final all = pending.takeBytes();
          final slice = Uint8List.fromList(
            Uint8List.sublistView(all, 0, safeChunk),
          );
          if (all.length > safeChunk) {
            pending.add(Uint8List.sublistView(all, safeChunk));
          }
          await flushChunk(slice);
        }
      }

      if (pending.isNotEmpty) {
        await flushChunk(pending.takeBytes());
      }

      await channel.finish();

      final ackFrame = await reader.readFrame();
      if (ackFrame == null) {
        throw const BlobProtocolException(
          'Missing blob.put acknowledgment frame',
        );
      }
      final json = BlobTransferCodec.decodeControlJson(ackFrame);
      final op = BlobControlOp.fromWireName(_requireString(json, 'op'));
      if (op == BlobControlOp.error) {
        throw _decodeErrorFrame(json);
      }
      if (op != BlobControlOp.putAck) {
        throw BlobProtocolException(
          'Expected blob.put.ack, got ${op.wireName}',
        );
      }
      return BlobPutAck.fromJson(json);
    } on Object {
      if (cancelToken?.isCancelled == true) {
        cancelToken!.throwIfCancelled();
      }
      rethrow;
    } finally {
      transferDone = true;
    }
  }

  /// Client convenience helper: negotiates `blob.stat` first for instant
  /// deduplication or automatic resume offset, then uploads only missing bytes.
  Future<BlobPutAck> putWithStat({
    required BlobByteChannel Function() openChannel,
    required String sha256,
    required int totalSize,
    required Stream<List<int>> Function(int offset) openFromOffset,
    String mime = 'application/octet-stream',
    BlobPool pool = BlobPool.chatMedia,
    int? posixMode,
    String? filename,
    int chunkSize = BlobTransferCodec.defaultChunkSize,
    BlobCancelToken? cancelToken,
    void Function(BlobProgress progress)? onProgress,
  }) async {
    final statResult = await stat(openChannel(), [
      sha256,
    ], cancelToken: cancelToken);
    if (statResult.have.contains(sha256)) {
      return BlobPutAck(
        ok: true,
        sha256: sha256,
        persistedBytes: totalSize,
        alreadyHad: true,
      );
    }
    var resumeOffset = 0;
    for (final p in statResult.partial) {
      if (p.sha256 == sha256 &&
          (p.expectedSize == 0 || p.expectedSize == totalSize) &&
          p.receivedOffset <= totalSize) {
        resumeOffset = p.receivedOffset;
        break;
      }
    }
    return put(
      openChannel(),
      sha256: sha256,
      totalSize: totalSize,
      openFromOffset: openFromOffset,
      resumeOffset: resumeOffset,
      mime: mime,
      pool: pool,
      posixMode: posixMode,
      filename: filename,
      chunkSize: chunkSize,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Server: reads one `STREAM_KIND_BLOB` request from [channel] and serves it
  /// against [store] under [peerId]'s authorization and `.part` isolation.
  Future<void> serve(BlobByteChannel channel, {required String peerId}) async {
    final cas = store;
    if (cas == null) {
      throw StateError(
        'BlobTransferSession.store is required to serve requests',
      );
    }
    final reader = _BufferedChannelReader(channel);
    try {
      final prefix = await reader.readStreamKindPrefix();
      if (prefix != BlobTransferCodec.streamKindBlob) {
        throw BlobProtocolException(
          'Unexpected stream kind 0x${prefix.toRadixString(16)} '
          '(expected 0x04)',
        );
      }
      final frame = await reader.readFrame();
      if (frame == null) {
        throw const BlobProtocolException('Empty blob stream');
      }
      final json = BlobTransferCodec.decodeControlJson(frame);
      final op = BlobControlOp.fromWireName(json['op'] as String? ?? '');
      switch (op) {
        case BlobControlOp.statRequest:
          await _serveStat(channel, cas, peerId, json);
        case BlobControlOp.getRequest:
          await _serveGet(channel, cas, peerId, json);
        case BlobControlOp.putHeader:
          await _servePut(channel, reader, cas, peerId, json);
        case BlobControlOp.statResponse:
        case BlobControlOp.getHeader:
        case BlobControlOp.putAck:
        case BlobControlOp.error:
          throw BlobProtocolException(
            'Unexpected client opening op: ${op.wireName}',
          );
      }
    } on BlobException catch (error) {
      await _writeError(channel, error);
    } finally {
      await channel.finish();
    }
  }

  Future<void> _serveStat(
    BlobByteChannel channel,
    CasBlobStore cas,
    String peerId,
    Map<String, Object?> json,
  ) async {
    final rawList = json['sha256List'];
    if (rawList is! List) {
      throw const BlobProtocolException('blob.stat sha256List must be a list');
    }
    if (rawList.length > BlobTransferCodec.maxStatBatchSize) {
      throw BlobInvalidArgumentException(
        'blob.stat batch size ${rawList.length} exceeds limit '
        '${BlobTransferCodec.maxStatBatchSize}',
      );
    }
    final hashes = <String>[];
    for (final item in rawList) {
      if (item is! String) {
        throw const BlobProtocolException(
          'blob.stat sha256List entries must be strings',
        );
      }
      hashes.add(item);
    }
    final result = await cas.stat(peerId, hashes);
    await channel.write(
      BlobTransferCodec.encodeControlJson({
        'op': BlobControlOp.statResponse.wireName,
        ...result.toJson(),
      }),
    );
  }

  Future<void> _serveGet(
    BlobByteChannel channel,
    CasBlobStore cas,
    String peerId,
    Map<String, Object?> json,
  ) async {
    final sha256 = _requireString(json, 'sha256');
    final variant = BlobVariant.fromName(_optionalString(json, 'variant'));
    final offset = _optionalInt(json, 'offset') ?? 0;
    final length = _optionalInt(json, 'length');
    final chunkSize = BlobTransferCodec.clampChunkSize(
      _optionalInt(json, 'chunkSize') ?? BlobTransferCodec.defaultChunkSize,
    );

    final read = await cas.openRead(
      peerId,
      sha256,
      variant: variant,
      offset: offset,
      length: length,
    );

    try {
      final header = BlobGetResponseHeader(
        sha256: sha256,
        variant: variant,
        totalSize: read.totalSize,
        offset: read.offset,
        length: read.length,
        mime: read.mime,
        compression: BlobCompression.raw,
        chunkSize: chunkSize,
      );
      await channel.write(BlobTransferCodec.encodeControlJson(header.toJson()));

      var remaining = read.length;
      final pending = BytesBuilder(copy: false);
      await for (final chunk in read.stream) {
        if (chunk.isEmpty) continue;
        pending.add(chunk);
        while (pending.length >= chunkSize) {
          final all = pending.takeBytes();
          final slice = Uint8List.fromList(
            Uint8List.sublistView(all, 0, chunkSize),
          );
          remaining -= slice.length;
          if (all.length > chunkSize) {
            pending.add(Uint8List.sublistView(all, chunkSize));
          }
          await channel.write(
            BlobTransferCodec.encodeRawChunkFrame(
              slice,
              endOfStream: remaining == 0,
            ),
          );
        }
      }
      if (pending.isNotEmpty) {
        final tail = pending.takeBytes();
        await channel.write(
          BlobTransferCodec.encodeRawChunkFrame(tail, endOfStream: true),
        );
      }
    } finally {
      // Always release reader hold even if writing the response header fails.
      read.release();
    }
  }

  Future<void> _servePut(
    BlobByteChannel channel,
    _BufferedChannelReader reader,
    CasBlobStore cas,
    String peerId,
    Map<String, Object?> json,
  ) async {
    final sha256 = _requireString(json, 'sha256');
    final totalSize = _requireInt(json, 'totalSize');
    final offset = _optionalInt(json, 'offset') ?? 0;
    final mime = _optionalString(json, 'mime') ?? 'application/octet-stream';
    final compressionId = _optionalInt(json, 'compression');
    if (compressionId != null && compressionId != BlobCompression.raw.wireId) {
      throw BlobProtocolException(
        'Unsupported blob.put compression id $compressionId (only RAW allowed)',
      );
    }

    final policy = uploadPolicyForPeer?.call(peerId) ?? uploadPolicy;
    final rawPool = _optionalString(json, 'pool');
    final pool = rawPool == null ? policy.defaultPool : _parsePool(rawPool);
    if (!policy.allowedPools.contains(pool)) {
      throw BlobInvalidArgumentException(
        'Pool ${pool.name} is not permitted for remote upload',
      );
    }
    if (!policy.allowUnboundedPool && cas.poolQuotaBytes(pool) == null) {
      throw BlobSizeLimitException(
        'Pool ${pool.name} has no quota configured for remote uploads',
      );
    }
    final policyMax = policy.maxSizeFor(pool);
    if (policyMax != null && totalSize > policyMax) {
      throw BlobSizeLimitException(
        'totalSize $totalSize exceeds upload policy limit $policyMax',
      );
    }

    final requestedMode = _optionalInt(json, 'posixMode');
    final canExec = policy.allowExecutableFor(pool);
    // 0o111: owner/group/other execute bits.
    final requestsExec = requestedMode != null && (requestedMode & 0x49) != 0;
    if (requestsExec && !canExec) {
      throw BlobInvalidArgumentException(
        'Executable mode is not permitted for pool ${pool.name}',
      );
    }
    final effectiveMode = canExec
        ? clampPosixMode(requestedMode, allowExecutable: true)
        : blobModeData;

    final BlobPutSession session;
    try {
      session = await cas.beginOrResumePut(
        peerId: peerId,
        sha256: sha256,
        expectedSize: totalSize,
        offset: offset,
        mime: mime,
        pool: pool,
        posixMode: effectiveMode,
        allowExecutable: canExec,
      );
    } on BlobOffsetMismatchException catch (e) {
      await channel.write(
        BlobTransferCodec.encodeControlJson(
          BlobPutAck(
            ok: false,
            sha256: sha256,
            persistedBytes: e.expectedOffset,
            errorMessage: e.message,
            expectedOffset: e.expectedOffset,
          ).toJson(),
        ),
      );
      return;
    }

    var completed = false;
    try {
      while (true) {
        final frame = await reader.readFrame(allowEof: true);
        if (frame == null) break;
        BlobTransferCodec.assertValidRawChunkFrame(frame);
        if (frame.body.isNotEmpty) {
          await session.writeChunk(frame.body);
        }
        if (frame.isEndOfStream) break;
      }

      if (session.remainingBytes == 0) {
        final result = await session.commit();
        completed = true;
        // Only reveal `alreadyHad` when the peer is authorized to access this
        // blob, preventing existence probing via duplicate uploads.
        final revealAlreadyHad =
            result.alreadyExisted && cas.authorizer.canAccess(peerId, sha256);
        await channel.write(
          BlobTransferCodec.encodeControlJson(
            BlobPutAck(
              ok: true,
              sha256: sha256,
              persistedBytes: result.size,
              alreadyHad: revealAlreadyHad,
            ).toJson(),
          ),
        );
      } else {
        // Stream ended cleanly before totalSize (e.g. weak-network drop):
        // preserve `.part` so the peer can resume from `persistedBytes`.
        final persisted = session.bytesWritten;
        await session.abort(deletePart: false);
        completed = true;
        await channel.write(
          BlobTransferCodec.encodeControlJson(
            BlobPutAck(
              ok: false,
              sha256: sha256,
              persistedBytes: persisted,
              errorMessage: 'Incomplete upload; resume from offset $persisted',
              expectedOffset: persisted,
            ).toJson(),
          ),
        );
      }
    } on BlobHashMismatchException catch (e) {
      completed = true;
      await channel.write(
        BlobTransferCodec.encodeControlJson(
          BlobPutAck(
            ok: false,
            sha256: sha256,
            persistedBytes: 0,
            errorMessage: e.message,
            fallbackFullUpload: true,
            expectedOffset: 0,
          ).toJson(),
        ),
      );
    } on Object {
      if (!completed) {
        await session.abort(deletePart: false);
      }
      rethrow;
    }
  }

  Future<void> _writeError(BlobByteChannel channel, BlobException error) async {
    final code = switch (error) {
      BlobNotFoundException() => 'not_found',
      BlobHashMismatchException() => 'hash_mismatch',
      BlobOffsetMismatchException() => 'offset_mismatch',
      BlobInvalidArgumentException() => 'invalid_argument',
      BlobSizeLimitException() => 'size_limit',
      BlobCancelledException() => 'cancelled',
      BlobProtocolException() => 'protocol_error',
      _ => 'internal_error',
    };
    try {
      await channel.write(
        BlobTransferCodec.encodeControlJson({
          'op': BlobControlOp.error.wireName,
          'code': code,
          'message': error.message,
          if (error is BlobNotFoundException) 'sha256': error.sha256,
          if (error is BlobOffsetMismatchException)
            'expectedOffset': error.expectedOffset,
        }),
      );
    } on Object {
      // Peer may already have closed the channel.
    }
  }

  BlobException _decodeErrorFrame(Map<String, Object?> json) {
    final code = _optionalString(json, 'code') ?? 'internal_error';
    final message = _optionalString(json, 'message') ?? 'Blob error';
    return switch (code) {
      'not_found' => BlobNotFoundException(
        _optionalString(json, 'sha256') ?? '',
      ),
      'hash_mismatch' => BlobHashMismatchException(
        expected: '',
        actual: message,
      ),
      'offset_mismatch' => BlobOffsetMismatchException(
        expectedOffset: _optionalInt(json, 'expectedOffset') ?? 0,
        requestedOffset: -1,
      ),
      'invalid_argument' => BlobInvalidArgumentException(message),
      'size_limit' => BlobSizeLimitException(message),
      'cancelled' => BlobCancelledException(message),
      'protocol_error' => BlobProtocolException(message),
      _ => BlobException(message),
    };
  }

  BlobGetResponseHeader _parseGetHeader(Map<String, Object?> json) {
    final compressionId = _optionalInt(json, 'compression') ?? 1;
    final compression = switch (compressionId) {
      1 => BlobCompression.raw,
      2 => BlobCompression.zstd,
      3 => BlobCompression.zstdPatch,
      _ => throw BlobProtocolException(
        'Unknown blob.get compression id: $compressionId',
      ),
    };
    return BlobGetResponseHeader(
      sha256: _requireString(json, 'sha256'),
      variant: BlobVariant.fromName(_optionalString(json, 'variant')),
      totalSize: _requireInt(json, 'totalSize'),
      offset: _optionalInt(json, 'offset') ?? 0,
      length: _requireInt(json, 'length'),
      mime: _optionalString(json, 'mime') ?? 'application/octet-stream',
      compression: compression,
      chunkSize:
          _optionalInt(json, 'chunkSize') ?? BlobTransferCodec.defaultChunkSize,
    );
  }

  BlobPool _parsePool(String rawPool) => switch (rawPool) {
    'avatarsIcons' || 'thumb_and_icon' => BlobPool.avatarsIcons,
    'chatMedia' || 'media_and_output' => BlobPool.chatMedia,
    'downloads' || 'download' => BlobPool.downloads,
    'remoteServer' || 'server_binary' => BlobPool.remoteServer,
    _ => throw BlobProtocolException('Unknown blob pool: $rawPool'),
  };
}

String _requireString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw BlobProtocolException('Field "$key" must be a string');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String) {
    throw BlobProtocolException('Field "$key" must be a string');
  }
  return value;
}

int _requireInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! int) {
    throw BlobProtocolException('Field "$key" must be an integer');
  }
  return value;
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! int) {
    throw BlobProtocolException('Field "$key" must be an integer');
  }
  return value;
}

/// Utility helper that opens a file slice from [offset] as a byte stream.
Stream<List<int>> fileRangeStream(File file, int offset) =>
    file.openRead(offset);
