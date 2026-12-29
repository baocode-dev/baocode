import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_link/blob.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/digests.dart' as nacl;

/// Deterministic pseudo-random byte generator for repeatable tests.
Uint8List _patternBytes(int length, {int seed = 42}) {
  final rng = Random(seed);
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

/// In-memory bidirectional raw byte pipe modeling `IrohRawStream`.
final class _MemoryRawPipe implements BlobByteChannel {
  _MemoryRawPipe._(
    this._inbox,
    this._outbox,
    this._onWrite,
    this._onFinish,
    this._onReset,
    this._maxReadSplit,
  );

  final _PipeQueue _inbox;
  final _PipeQueue _outbox;
  final void Function(List<int> bytes)? _onWrite;
  final VoidCallback? _onFinish;
  final VoidCallback? _onReset;
  final int? _maxReadSplit;
  bool _writeFinished = false;
  int bytesWritten = 0;

  static (_MemoryRawPipe client, _MemoryRawPipe server) pair({
    void Function(List<int> bytes)? onClientWrite,
    int? maxReadSplit,
  }) {
    final c2s = _PipeQueue();
    final s2c = _PipeQueue();
    late final _MemoryRawPipe client;
    late final _MemoryRawPipe server;
    client = _MemoryRawPipe._(s2c, c2s, onClientWrite, () => c2s.close(), () {
      c2s.reset(const BlobException('reset by client'));
      s2c.reset(const BlobException('reset by client'));
    }, maxReadSplit);
    server = _MemoryRawPipe._(c2s, s2c, null, () => s2c.close(), () {
      c2s.reset(const BlobException('reset by server'));
      s2c.reset(const BlobException('reset by server'));
    }, maxReadSplit);
    return (client, server);
  }

  @override
  Future<void> write(List<int> data) async {
    if (_writeFinished) {
      throw const BlobException('Channel already finished');
    }
    final copy = Uint8List.fromList(data);
    bytesWritten += copy.length;
    _onWrite?.call(copy);
    _outbox.push(copy);
  }

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) {
    final limit = _maxReadSplit != null && _maxReadSplit < maxBytes
        ? _maxReadSplit
        : maxBytes;
    return _inbox.pop(limit);
  }

  @override
  Future<void> finish() async {
    if (_writeFinished) return;
    _writeFinished = true;
    _onFinish?.call();
  }

  @override
  void reset() {
    _writeFinished = true;
    _onReset?.call();
  }
}

typedef VoidCallback = void Function();

final class _PipeQueue {
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final List<Completer<void>> _waiters = [];
  bool _closed = false;
  Object? _error;

  void push(Uint8List data) {
    if (_closed || _error != null || data.isEmpty) return;
    _buffer.add(data);
    _wakeAll();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _wakeAll();
  }

  void reset(Object error) {
    if (_error != null) return;
    _error = error;
    _closed = true;
    _wakeAll();
  }

  void _wakeAll() {
    final waiters = List<Completer<void>>.from(_waiters);
    _waiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete();
    }
  }

  Future<Uint8List?> pop(int maxBytes) async {
    while (_buffer.isEmpty) {
      if (_error != null) throw _error!;
      if (_closed) return null;
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
    final all = _buffer.takeBytes();
    if (all.length <= maxBytes) {
      return all;
    }
    final head = Uint8List.fromList(Uint8List.sublistView(all, 0, maxBytes));
    _buffer.add(Uint8List.sublistView(all, maxBytes));
    return head;
  }
}

/// Wrapper pipe that intentionally drops writes after [dropAfterBytes].
final class _FlakyWriteChannel implements BlobByteChannel {
  _FlakyWriteChannel(this._inner, {required this.dropAfterBytes});

  final BlobByteChannel _inner;
  final int dropAfterBytes;
  int _sent = 0;

  @override
  Future<void> write(List<int> data) async {
    // Allow prefix + opening control frame (first frame) and drop mid-payload.
    if (_sent >= dropAfterBytes) {
      await _inner.finish();
      throw const BlobException('Simulated weak-network drop');
    }
    _sent += data.length;
    await _inner.write(data);
  }

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}

void main() {
  late Directory tempDir;
  final List<CasBlobStore> openStores = [];

  Future<CasBlobStore> makeStore({
    BlobScopeAuthorizer? authorizer,
    Map<BlobPool, int?>? poolQuotas,
    ThumbnailGenerator? thumbnailGenerator,
    PosixModeApplier? posixModeApplier,
    DateTime Function()? clock,
  }) async {
    final store = CasBlobStore(
      rootDir: tempDir,
      authorizer: authorizer,
      poolQuotas: poolQuotas,
      thumbnailGenerator: thumbnailGenerator,
      posixModeApplier: posixModeApplier,
      clock: clock,
    );
    await store.init();
    openStores.add(store);
    return store;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bao_blob_test_');
  });

  tearDown(() async {
    for (final store in openStores) {
      await store.close();
    }
    openStores.clear();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Sha256Sink', () {
    test('matches pinenacl Hash.sha256 across block boundaries', () {
      final lengths = [
        0,
        1,
        3,
        55,
        56,
        63,
        64,
        65,
        119,
        120,
        128,
        1000,
        131073,
      ];
      for (final len in lengths) {
        final data = _patternBytes(len, seed: len + 7);
        final expected = bytesToHex(nacl.Hash.sha256(data));
        expect(sha256Hex(data), expected, reason: 'one-shot len=$len');

        // Incremental feeding with awkward chunk sizes.
        final sink = Sha256Sink();
        var pos = 0;
        var step = 1;
        while (pos < data.length) {
          final end = pos + step > data.length ? data.length : pos + step;
          sink.add(data, pos, end);
          pos = end;
          step = (step * 3) % 71 + 1;
        }
        expect(sink.finalizeHex(), expected, reason: 'streaming len=$len');
      }
    });

    test('validates strict 64-char lowercase hex SHA-256', () {
      final valid = sha256Hex(utf8.encode('bao'));
      expect(isValidSha256Hex(valid), isTrue);
      expect(isValidSha256Hex(valid.toUpperCase()), isFalse);
      expect(isValidSha256Hex(valid.substring(0, 63)), isFalse);
      expect(isValidSha256Hex('${valid}a'), isFalse);
      expect(isValidSha256Hex('${valid.substring(0, 63)}g'), isFalse);
    });

    test('sha256FileHex matches in-memory digest', () async {
      final file = File('${tempDir.path}/sample.bin');
      final data = _patternBytes(256 * 1024 + 13, seed: 99);
      await file.writeAsBytes(data);
      expect(await sha256FileHex(file), sha256Hex(data));
    });
  });

  group('BlobRef and BlobSummaryExtractor', () {
    test('round-trips BlobRef JSON and sanitizes filename', () {
      final data = utf8.encode('hello world');
      final ref = BlobRef(
        sha256: sha256Hex(data),
        size: data.length,
        mime: 'text/plain',
        width: 128,
        height: 64,
        thumb: Uint8List.fromList([1, 2, 3, 4]),
        preview: 'hello world',
        filename: '../../secret/\x00report.txt',
        pool: BlobPool.avatarsIcons,
        lineCount: 1,
        posixMode: blobModeData,
        truncated: false,
      );
      expect(ref.filename, 'report.txt');
      expect(BlobRef.fromJson(ref.toJson()), equals(ref));
      expect(sanitizeDisplayFilename('..'), isNull);
      expect(sanitizeDisplayFilename('.'), isNull);
      expect(sanitizeDisplayFilename('   '), isNull);
    });

    test('clamps posixMode strictly to 0644 or 0755', () {
      // Dangerous modes: setuid, setgid, sticky, world-writable, group-writable.
      expect(clampPosixMode(0xFFF, allowExecutable: false), blobModeData);
      expect(clampPosixMode(0xFFF, allowExecutable: true), blobModeExecutable);
      expect(clampPosixMode(0x9ED, allowExecutable: true), blobModeExecutable);
      expect(
        clampPosixMode(0x1B6, allowExecutable: true),
        blobModeData,
      ); // 0666 -> 0644
      expect(
        clampPosixMode(0x1FF, allowExecutable: false),
        blobModeData,
      ); // 0777 -> 0644
      expect(
        clampPosixMode(0x1B4, allowExecutable: true),
        blobModeData,
      ); // 0664 -> 0644
      expect(
        clampPosixMode(0x1ED, allowExecutable: true),
        blobModeExecutable,
      ); // 0755
      expect(clampPosixMode(null, allowExecutable: false), blobModeData);
      expect(clampPosixMode(null, allowExecutable: true), blobModeExecutable);
    });

    test('extracts >4 KiB text head+tail preview safely across UTF-8', () {
      final unit = 'ALPHA-0123456789-\u{754C}\u{1F31F}\n';
      final longText = unit * 400; // > 4 KiB with multi-byte UTF-8.
      expect(BlobSummaryExtractor.shouldOffloadText(longText), isTrue);
      final ref = BlobSummaryExtractor.buildTextBlobRef(longText);
      expect(ref.truncated, isTrue);
      expect(ref.preview, contains(BlobSummaryExtractor.truncationMarker));
      expect(ref.preview!.startsWith('ALPHA-0123456789-'), isTrue);
      expect(ref.preview!.endsWith('\u{754C}\u{1F31F}\n'), isTrue);
      // Must re-encode cleanly without replacement chars (U+FFFD).
      expect(ref.preview, isNot(contains('\uFFFD')));
      expect(ref.size, utf8.encode(longText).length);
      expect(ref.sha256, sha256Hex(utf8.encode(longText)));

      final shortText = 'short output';
      expect(BlobSummaryExtractor.shouldOffloadText(shortText), isFalse);
      final shortRef = BlobSummaryExtractor.buildTextBlobRef(shortText);
      expect(shortRef.truncated, isFalse);
      expect(shortRef.preview, shortText);
    });

    test('extracts first 20 lines for diffs > 80 lines', () {
      final diff = [for (var i = 1; i <= 100; i++) '+line $i'].join('\n');
      expect(BlobSummaryExtractor.shouldOffloadDiff(diff), isTrue);
      final ref = BlobSummaryExtractor.buildDiffBlobRef(diff);
      expect(ref.truncated, isTrue);
      expect(ref.lineCount, 100);
      final previewLines = ref.preview!.split('\n');
      expect(previewLines.length, 20);
      expect(previewLines.first, '+line 1');
      expect(previewLines.last, '+line 20');
    });

    test('drops oversized inline thumbnail placeholder', () {
      final image = _patternBytes(5000, seed: 3);
      final tinyThumb = _patternBytes(32, seed: 4);
      final hugeThumb = _patternBytes(4096, seed: 5);

      final okRef = BlobSummaryExtractor.buildImageBlobRef(
        image,
        mime: 'image/webp',
        width: 640,
        height: 480,
        thumb: tinyThumb,
      );
      expect(okRef.thumb, equals(tinyThumb));

      final strippedRef = BlobSummaryExtractor.buildImageBlobRef(
        image,
        mime: 'image/webp',
        thumb: hugeThumb,
      );
      expect(strippedRef.thumb, isNull);
    });
  });

  group('CasBlobStore', () {
    test('stores in bucketed layout and verifies SHA-256 on commit', () async {
      final store = await makeStore();

      final data = _patternBytes(100 * 1024, seed: 11);
      final hash = sha256Hex(data);

      final session = await store.beginOrResumePut(
        peerId: 'peer-a',
        sha256: hash,
        expectedSize: data.length,
        offset: 0,
        mime: 'application/octet-stream',
        pool: BlobPool.chatMedia,
        posixMode: 0xFFF, // Must be clamped to 0644.
      );
      await session.writeChunk(data.sublist(0, 64 * 1024));
      await session.writeChunk(data.sublist(64 * 1024));
      final committed = await session.commit();

      expect(committed.sha256, hash);
      expect(committed.size, data.length);
      expect(committed.posixMode, blobModeData);
      expect(committed.alreadyExisted, isFalse);

      final expectedFile = File(
        '${tempDir.path}/blobs/${hash.substring(0, 2)}/$hash',
      );
      expect(await expectedFile.exists(), isTrue);
      expect(await store.partFile('peer-a', hash).exists(), isFalse);
      if (!Platform.isWindows) {
        final stat = await expectedFile.stat();
        expect(stat.mode & 0xFFF, blobModeData);
      }
    });

    test('rejects tampered upload and deletes .part file', () async {
      final store = await makeStore();

      final data = _patternBytes(4096, seed: 12);
      final expectedHash = sha256Hex(data);
      final corrupted = Uint8List.fromList(data)..[123] ^= 0xFF;

      final session = await store.beginOrResumePut(
        peerId: 'peer-a',
        sha256: expectedHash,
        expectedSize: data.length,
        offset: 0,
      );
      await session.writeChunk(corrupted);

      await expectLater(
        session.commit(),
        throwsA(isA<BlobHashMismatchException>()),
      );
      expect(await store.partFile('peer-a', expectedHash).exists(), isFalse);
      expect(await store.blobFile(expectedHash).exists(), isFalse);
    });

    test('enforces cross-peer authorization without leaking existence', () async {
      final auth = ScopedMapBlobAuthorizer();
      final store = await makeStore(authorizer: auth);

      final secret = _patternBytes(2048, seed: 13);
      final secretHash = sha256Hex(secret);
      final absentHash = sha256Hex(utf8.encode('does-not-exist'));

      await store.putLocal(secret, mime: 'text/plain');
      auth.grant('peer-owner', secretHash);

      // Authorized owner sees `have` and can read.
      final ownerStat = await store.stat('peer-owner', [
        secretHash,
        absentHash,
      ]);
      expect(ownerStat.have, [secretHash]);
      expect(ownerStat.missing, [absentHash]);

      final ownerRead = await store.openRead('peer-owner', secretHash);
      final ownerBytes = await _collect(ownerRead.stream);
      expect(ownerBytes, equals(secret));

      // Unauthorized peer gets identical `missing` and `BlobNotFoundException`.
      final intruderStat = await store.stat('peer-intruder', [
        secretHash,
        absentHash,
      ]);
      expect(intruderStat.have, isEmpty);
      expect(intruderStat.partial, isEmpty);
      expect(intruderStat.missing, [secretHash, absentHash]);

      await expectLater(
        store.openRead('peer-intruder', secretHash),
        throwsA(isA<BlobNotFoundException>()),
      );
      await expectLater(
        store.openRead('peer-intruder', absentHash),
        throwsA(isA<BlobNotFoundException>()),
      );
    });

    test('isolates .part staging per peer and enforces strict resume offset', () async {
      final store = await makeStore();

      final data = _patternBytes(192 * 1024, seed: 14);
      final hash = sha256Hex(data);
      const peerA = '../../etc/passwd'; // Traversal attempt must be hashed.
      const peerB = 'peer-b';

      // Verify peerA partition key contains only safe hex characters.
      final peerAPart = store.partFile(peerA, hash);
      expect(peerAPart.path.startsWith('${tempDir.path}/parts/'), isTrue);
      expect(isValidSha256Hex(CasBlobStore.peerPartitionKey(peerA)), isTrue);

      // Peer A uploads first 64 KiB and pauses.
      final s1 = await store.beginOrResumePut(
        peerId: peerA,
        sha256: hash,
        expectedSize: data.length,
        offset: 0,
      );
      await s1.writeChunk(data.sublist(0, 64 * 1024));
      await s1.abort(deletePart: false);

      // Peer B must NOT see Peer A's partial upload.
      final statB = await store.stat(peerB, [hash]);
      expect(statB.partial, isEmpty);
      expect(statB.missing, [hash]);

      // Peer B starting from Peer A's offset must fail with expectedOffset = 0.
      await expectLater(
        store.beginOrResumePut(
          peerId: peerB,
          sha256: hash,
          expectedSize: data.length,
          offset: 64 * 1024,
        ),
        throwsA(
          isA<BlobOffsetMismatchException>().having(
            (e) => e.expectedOffset,
            'expectedOffset',
            0,
          ),
        ),
      );

      // Peer A sees its own partial offset and rejects mismatched offset.
      final statA = await store.stat(peerA, [hash]);
      expect(statA.partial.length, 1);
      expect(statA.partial.first.receivedOffset, 64 * 1024);
      expect(statA.partial.first.expectedSize, data.length);

      await expectLater(
        store.beginOrResumePut(
          peerId: peerA,
          sha256: hash,
          expectedSize: data.length,
          offset: 0,
        ),
        throwsA(
          isA<BlobOffsetMismatchException>().having(
            (e) => e.expectedOffset,
            'expectedOffset',
            64 * 1024,
          ),
        ),
      );

      // Peer A resumes across two more segments and commits.
      final s2 = await store.beginOrResumePut(
        peerId: peerA,
        sha256: hash,
        expectedSize: data.length,
        offset: 64 * 1024,
      );
      await s2.writeChunk(data.sublist(64 * 1024, 128 * 1024));
      await s2.abort(deletePart: false);

      final s3 = await store.beginOrResumePut(
        peerId: peerA,
        sha256: hash,
        expectedSize: data.length,
        offset: 128 * 1024,
      );
      await s3.writeChunk(data.sublist(128 * 1024));
      final committed = await s3.commit();
      expect(committed.sha256, hash);
      expect(committed.size, data.length);
    });

    test('cleans up .part staging files older than 24 hours', () async {
      var now = DateTime.utc(2026, 12, 28, 12, 0);
      final store = await makeStore(clock: () => now);

      final oldData = _patternBytes(1024, seed: 20);
      final oldHash = sha256Hex(oldData);
      final sOld = await store.beginOrResumePut(
        peerId: 'peer-old',
        sha256: oldHash,
        expectedSize: oldData.length,
        offset: 0,
      );
      await sOld.writeChunk(oldData.sublist(0, 256));
      await sOld.abort(deletePart: false);

      // Advance clock 23 hours; create a fresh part.
      now = now.add(const Duration(hours: 23));
      final freshData = _patternBytes(1024, seed: 21);
      final freshHash = sha256Hex(freshData);
      final sFresh = await store.beginOrResumePut(
        peerId: 'peer-fresh',
        sha256: freshHash,
        expectedSize: freshData.length,
        offset: 0,
      );
      await sFresh.writeChunk(freshData.sublist(0, 128));
      await sFresh.abort(deletePart: false);

      // Advance 2 more hours (old is 25h old, fresh is 2h old).
      now = now.add(const Duration(hours: 2));
      final removed = await store.cleanupExpiredParts();
      expect(removed, 1);
      expect(await store.partFile('peer-old', oldHash).exists(), isFalse);
      expect(await store.partFile('peer-fresh', freshHash).exists(), isTrue);
    });

    test('evicts per pool using true LRU with read-hit refresh', () async {
      final store = await makeStore(
        authorizer: const AllowAllBlobAuthorizer(),
        poolQuotas: {
          BlobPool.avatarsIcons: 200,
          BlobPool.chatMedia: 200,
          BlobPool.downloads: null,
        },
      );

      final a = _patternBytes(100, seed: 31);
      final b = _patternBytes(100, seed: 32);
      final c = _patternBytes(100, seed: 33);
      final d = _patternBytes(150, seed: 34); // Separate pool.
      final dl = _patternBytes(500, seed: 35); // Unmanaged pool.

      final hashA = (await store.putLocal(a, pool: BlobPool.chatMedia)).sha256;
      final hashB = (await store.putLocal(b, pool: BlobPool.chatMedia)).sha256;
      final hashD = (await store.putLocal(
        d,
        pool: BlobPool.avatarsIcons,
      )).sha256;
      final hashDl = (await store.putLocal(
        dl,
        pool: BlobPool.downloads,
      )).sha256;

      // Touch A so B becomes the least-recently-used item in chatMedia.
      final readA = await store.openRead('p', hashA);
      await _collect(readA.stream);

      // Inserting C (100 B) forces eviction in chatMedia (300 > 200) -> evicts B.
      final hashC = (await store.putLocal(c, pool: BlobPool.chatMedia)).sha256;

      expect(await store.blobFile(hashA).exists(), isTrue);
      expect(await store.blobFile(hashB).exists(), isFalse);
      expect(await store.blobFile(hashC).exists(), isTrue);
      // Other pools must be completely untouched.
      expect(await store.blobFile(hashD).exists(), isTrue);
      expect(await store.blobFile(hashDl).exists(), isTrue);
      expect(store.poolUsageBytes(BlobPool.chatMedia), 200);
      expect(store.poolUsageBytes(BlobPool.avatarsIcons), 150);
      expect(store.poolUsageBytes(BlobPool.downloads), 500);
    });

    test('caches on-demand thumbnail and text preview variants', () async {
      var thumbCalls = 0;
      final store = await makeStore(
        authorizer: const AllowAllBlobAuthorizer(),
        thumbnailGenerator: (sha256, origFile, mime) {
          thumbCalls++;
          return BlobThumbnail(
            bytes: Uint8List.fromList(utf8.encode('THUMB:$mime:$sha256')),
            mime: 'image/webp',
          );
        },
      );

      final imgBytes = _patternBytes(4096, seed: 40);
      final imgHash = (await store.putLocal(
        imgBytes,
        mime: 'image/png',
      )).sha256;

      final t1 = await store.openRead('p', imgHash, variant: BlobVariant.thumb);
      final t1Bytes = await _collect(t1.stream);
      final t2 = await store.openRead('p', imgHash, variant: BlobVariant.thumb);
      final t2Bytes = await _collect(t2.stream);

      expect(thumbCalls, 1); // Second read served directly from variant cache.
      expect(t1.mime, 'image/webp');
      expect(t2Bytes, equals(t1Bytes));

      // Deterministic preview variant for large text blob.
      final text = ('LINE-ENTRY-0123456789\n') * 300;
      final textBytes = Uint8List.fromList(utf8.encode(text));
      final textHash = (await store.putLocal(
        textBytes,
        mime: 'text/plain',
      )).sha256;
      final preview = await store.openRead(
        'p',
        textHash,
        variant: BlobVariant.preview,
      );
      final previewStr = utf8.decode(await _collect(preview.stream));
      expect(previewStr, contains(BlobSummaryExtractor.truncationMarker));
      expect(previewStr.length, lessThan(text.length));
    });

    test(
      'clamps executable mode to 0755 only for remoteServer/allowed puts',
      () async {
        final appliedModes = <int>[];
        final store = await makeStore(
          posixModeApplier: (_, mode) async => appliedModes.add(mode),
        );

        final bin = _patternBytes(512, seed: 50);
        final resServer = await store.putLocal(
          bin,
          pool: BlobPool.remoteServer,
          posixMode: 0xFFF,
        );
        expect(resServer.posixMode, blobModeExecutable);

        final data = _patternBytes(512, seed: 51);
        final resData = await store.putLocal(
          data,
          pool: BlobPool.chatMedia,
          posixMode: 0xFFF,
        );
        expect(resData.posixMode, blobModeData);
        expect(appliedModes, [blobModeExecutable, blobModeData]);
      },
    );
  });

  group('BlobTransferSession end-to-end', () {
    test('supports instant dedup, range get, and 0-byte blobs', () async {
      final auth = ScopedMapBlobAuthorizer();
      final store = await makeStore(authorizer: auth);
      final serverSession = BlobTransferSession(store: store);
      final clientSession = BlobTransferSession();

      // Upload a 180 KiB payload in 64 KiB chunks.
      final payload = _patternBytes(180 * 1024, seed: 77);
      final hash = sha256Hex(payload);
      final progressEvents = <BlobProgress>[];

      final (cPut, sPut) = _MemoryRawPipe.pair(maxReadSplit: 17 * 1024);
      final putServer = serverSession.serve(sPut, peerId: 'peer-1');
      final putAck = await clientSession.put(
        cPut,
        sha256: hash,
        totalSize: payload.length,
        openFromOffset: (off) => Stream.value(payload.sublist(off)),
        filename: '../../../evil/../../name.bin',
        chunkSize: 64 * 1024,
        onProgress: progressEvents.add,
      );
      await putServer;
      expect(putAck.ok, isTrue);
      expect(putAck.persistedBytes, payload.length);
      expect(progressEvents.length, 3); // 64K + 64K + 52K.
      expect(progressEvents.last.fraction, 1.0);

      // Grant peer-1 access and verify instant dedup (0 payload bytes sent).
      auth.grant('peer-1', hash);
      final dedupAck = await clientSession.putWithStat(
        openChannel: () {
          final (c, s) = _MemoryRawPipe.pair();
          unawaited(serverSession.serve(s, peerId: 'peer-1'));
          return c;
        },
        sha256: hash,
        totalSize: payload.length,
        openFromOffset: (_) =>
            throw StateError('Should not stream bytes on instant dedup'),
      );
      expect(dedupAck.ok, isTrue);
      expect(dedupAck.alreadyHad, isTrue);

      // Full get round-trip.
      final (cGet, sGet) = _MemoryRawPipe.pair(maxReadSplit: 9 * 1024);
      final getServer = serverSession.serve(sGet, peerId: 'peer-1');
      final downloaded = await clientSession.getBytes(cGet, sha256: hash);
      await getServer;
      expect(downloaded, equals(payload));

      // Range get round-trip.
      final (cRange, sRange) = _MemoryRawPipe.pair();
      final rangeServer = serverSession.serve(sRange, peerId: 'peer-1');
      final slice = await clientSession.getBytes(
        cRange,
        sha256: hash,
        offset: 50000,
        length: 70000,
      );
      await rangeServer;
      expect(slice, equals(payload.sublist(50000, 120000)));

      // 0-byte blob round-trip.
      final empty = Uint8List(0);
      final emptyHash = sha256Hex(empty);
      final (cE, sE) = _MemoryRawPipe.pair();
      final eServer = serverSession.serve(sE, peerId: 'peer-1');
      final eAck = await clientSession.put(
        cE,
        sha256: emptyHash,
        totalSize: 0,
        openFromOffset: (_) => const Stream<List<int>>.empty(),
      );
      await eServer;
      expect(eAck.ok, isTrue);
      auth.grant('peer-1', emptyHash);
      final (cEg, sEg) = _MemoryRawPipe.pair();
      final egServer = serverSession.serve(sEg, peerId: 'peer-1');
      final eBytes = await clientSession.getBytes(cEg, sha256: emptyHash);
      await egServer;
      expect(eBytes, isEmpty);
    });

    test('resumes cleanly after simulated weak-network mid-stream drop', () async {
      final auth = ScopedMapBlobAuthorizer();
      final store = await makeStore(authorizer: auth);
      final serverSession = BlobTransferSession(store: store);
      final clientSession = BlobTransferSession();

      final payload = _patternBytes(256 * 1024, seed: 88);
      final hash = sha256Hex(payload);

      // First attempt drops right after the first 64 KiB chunk.
      final (cDropRaw, sDrop) = _MemoryRawPipe.pair();
      final cDrop = _FlakyWriteChannel(cDropRaw, dropAfterBytes: 64 * 1024);
      final dropServer = serverSession.serve(sDrop, peerId: 'peer-flaky');

      await expectLater(
        clientSession.put(
          cDrop,
          sha256: hash,
          totalSize: payload.length,
          openFromOffset: (off) => Stream.value(payload.sublist(off)),
          chunkSize: 64 * 1024,
        ),
        throwsA(isA<BlobException>()),
      );
      await dropServer;

      // Second attempt negotiates stat, resumes from partial offset, succeeds.
      int? resumedFrom;
      final ack = await clientSession.putWithStat(
        openChannel: () {
          final (c, s) = _MemoryRawPipe.pair();
          unawaited(serverSession.serve(s, peerId: 'peer-flaky'));
          return c;
        },
        sha256: hash,
        totalSize: payload.length,
        openFromOffset: (off) {
          resumedFrom = off;
          return Stream.value(payload.sublist(off));
        },
        chunkSize: 64 * 1024,
      );
      expect(resumedFrom, 64 * 1024);
      expect(ack.ok, isTrue);
      expect(ack.persistedBytes, payload.length);

      auth.grant('peer-flaky', hash);
      final (cVerify, sVerify) = _MemoryRawPipe.pair();
      final vServer = serverSession.serve(sVerify, peerId: 'peer-flaky');
      final verified = await clientSession.getBytes(cVerify, sha256: hash);
      await vServer;
      expect(verified, equals(payload));
    });

    test('supports cooperative cancellation via BlobCancelToken', () async {
      final auth = ScopedMapBlobAuthorizer();
      final store = await makeStore(authorizer: auth);
      final serverSession = BlobTransferSession(store: store);
      final clientSession = BlobTransferSession();

      final payload = _patternBytes(256 * 1024, seed: 91);
      final hash = (await store.putLocal(payload)).sha256;
      auth.grant('peer-cancel', hash);

      final cancelGet = BlobCancelToken();
      final (cGet, sGet) = _MemoryRawPipe.pair();
      final gServer = serverSession.serve(sGet, peerId: 'peer-cancel');

      await expectLater(
        clientSession.getToSink(
          cGet,
          sha256: hash,
          chunkSize: 32 * 1024,
          cancelToken: cancelGet,
          onChunk: (_) => cancelGet.cancel('user aborted'),
        ),
        throwsA(isA<BlobCancelledException>()),
      );
      await gServer.catchError((_) {});
    });

    test('rejects chunk frames violating §2.5 single-layer raw invariant', () {
      final invalidCompressed = BlobWireFrame(
        flags: BlobTransferCodec.flagRawPayload | 0x01, // codec != RAW
        dictId: 0,
        body: Uint8List(0),
      );
      expect(
        () => BlobTransferCodec.assertValidRawChunkFrame(invalidCompressed),
        throwsA(isA<BlobProtocolException>()),
      );

      final invalidDict = BlobWireFrame(
        flags: BlobTransferCodec.flagRawPayload,
        dictId: 1,
        body: Uint8List(0),
      );
      expect(
        () => BlobTransferCodec.assertValidRawChunkFrame(invalidDict),
        throwsA(isA<BlobProtocolException>()),
      );

      final invalidNonRaw = BlobWireFrame(
        flags: 0x00,
        dictId: 0,
        body: Uint8List(0),
      );
      expect(
        () => BlobTransferCodec.assertValidRawChunkFrame(invalidNonRaw),
        throwsA(isA<BlobProtocolException>()),
      );
    });

    test(
      'reports fallbackFullUpload when uploaded bytes fail SHA-256',
      () async {
        final store = await makeStore();
        final serverSession = BlobTransferSession(store: store);
        final clientSession = BlobTransferSession();

        final orig = _patternBytes(4096, seed: 55);
        final tampered = Uint8List.fromList(orig)..[0] ^= 0xAA;
        final expectedHash = sha256Hex(orig);

        final (cPut, sPut) = _MemoryRawPipe.pair();
        final pServer = serverSession.serve(sPut, peerId: 'peer-bad');
        final ack = await clientSession.put(
          cPut,
          sha256: expectedHash,
          totalSize: orig.length,
          openFromOffset: (_) => Stream.value(tampered),
        );
        await pServer;

        expect(ack.ok, isFalse);
        expect(ack.fallbackFullUpload, isTrue);
        expect(ack.persistedBytes, 0);
        expect(
          await store.partFile('peer-bad', expectedHash).exists(),
          isFalse,
        );
      },
    );
  });

  group('Security and concurrency regressions', () {
    test(
      'CasBlobStore defaults to fail-closed DenyAllBlobAuthorizer',
      () async {
        final store = await makeStore();
        final bytes = _patternBytes(512, seed: 201);
        final hash = (await store.putLocal(bytes)).sha256;

        final stat = await store.stat('any-peer', [hash]);
        expect(stat.have, isEmpty);
        expect(stat.missing, [hash]);
        await expectLater(
          store.openRead('any-peer', hash),
          throwsA(isA<BlobNotFoundException>()),
        );
      },
    );

    test(
      'client blob.get rejects forged headers that bypass SHA-256',
      () async {
        final payload = _patternBytes(1024, seed: 202);
        final expectedHash = sha256Hex(payload);
        final otherHash = sha256Hex(utf8.encode('other'));
        final client = BlobTransferSession();

        Future<void> expectHeaderRejected(
          Map<String, Object?> badHeader,
        ) async {
          final (c, s) = _MemoryRawPipe.pair();
          final serverTask = () async {
            while (await s.read() != null) {}
            await s.write(BlobTransferCodec.encodeControlJson(badHeader));
            await s.write(
              BlobTransferCodec.encodeRawChunkFrame(payload, endOfStream: true),
            );
            await s.finish();
          }();
          await expectLater(
            client.getBytes(c, sha256: expectedHash),
            throwsA(isA<BlobProtocolException>()),
          );
          await serverTask;
        }

        // Spoofed totalSize != length on full orig request.
        await expectHeaderRejected({
          'op': BlobControlOp.getHeader.wireName,
          'sha256': expectedHash,
          'variant': BlobVariant.orig.name,
          'totalSize': payload.length + 100,
          'offset': 0,
          'length': payload.length,
          'mime': 'application/octet-stream',
          'compression': BlobCompression.raw.wireId,
          'chunkSize': 65536,
        });

        // Mismatched sha256.
        await expectHeaderRejected({
          'op': BlobControlOp.getHeader.wireName,
          'sha256': otherHash,
          'variant': BlobVariant.orig.name,
          'totalSize': payload.length,
          'offset': 0,
          'length': payload.length,
          'mime': 'application/octet-stream',
          'compression': BlobCompression.raw.wireId,
          'chunkSize': 65536,
        });

        // Mismatched offset.
        await expectHeaderRejected({
          'op': BlobControlOp.getHeader.wireName,
          'sha256': expectedHash,
          'variant': BlobVariant.orig.name,
          'totalSize': payload.length,
          'offset': 10,
          'length': payload.length - 10,
          'mime': 'application/octet-stream',
          'compression': BlobCompression.raw.wireId,
          'chunkSize': 65536,
        });

        // Non-raw compression.
        await expectHeaderRejected({
          'op': BlobControlOp.getHeader.wireName,
          'sha256': expectedHash,
          'variant': BlobVariant.orig.name,
          'totalSize': payload.length,
          'offset': 0,
          'length': payload.length,
          'mime': 'application/octet-stream',
          'compression': BlobCompression.zstd.wireId,
          'chunkSize': 65536,
        });
      },
    );

    test('remote blob.put enforces host upload policy and hides alreadyHad', () async {
      final auth = ScopedMapBlobAuthorizer();
      final appliedModes = <int>[];
      final store = await makeStore(
        authorizer: auth,
        posixModeApplier: (_, mode) async => appliedModes.add(mode),
      );
      final server = BlobTransferSession(
        store: store,
        uploadPolicyForPeer: (peer) => peer == 'peer-admin'
            ? const BlobUploadPolicy(
                allowedPools: {BlobPool.remoteServer},
                defaultPool: BlobPool.remoteServer,
                allowExecutable: true,
                allowUnboundedPool: true,
              )
            : const BlobUploadPolicy(),
      );
      final client = BlobTransferSession();

      final data = _patternBytes(2048, seed: 203);
      final hash = sha256Hex(data);

      // Default peer cannot target remoteServer or downloads.
      for (final forbiddenPool in [BlobPool.remoteServer, BlobPool.downloads]) {
        final (c, s) = _MemoryRawPipe.pair();
        final task = server.serve(s, peerId: 'peer-user');
        await expectLater(
          client.put(
            c,
            sha256: hash,
            totalSize: data.length,
            pool: forbiddenPool,
            posixMode: blobModeExecutable,
            openFromOffset: (_) => Stream.value(data),
          ),
          throwsA(isA<BlobInvalidArgumentException>()),
        );
        await task;
      }

      // Default peer requesting any execute bit on chatMedia is rejected
      // (fail-closed) without storing the blob.
      for (final mode in [blobModeExecutable, 0x40, 0x08]) {
        final (cExec, sExec) = _MemoryRawPipe.pair();
        final tExec = server.serve(sExec, peerId: 'peer-user');
        await expectLater(
          client.put(
            cExec,
            sha256: hash,
            totalSize: data.length,
            pool: BlobPool.chatMedia,
            posixMode: mode,
            openFromOffset: (_) => Stream.value(data),
          ),
          throwsA(isA<BlobInvalidArgumentException>()),
        );
        await tExec;
        expect(store.lookupMeta(hash), isNull);
      }

      // Non-executable mode (e.g. 0o666) is accepted and clamped to 0644.
      final (c1, s1) = _MemoryRawPipe.pair();
      final t1 = server.serve(s1, peerId: 'peer-user');
      final ack1 = await client.put(
        c1,
        sha256: hash,
        totalSize: data.length,
        pool: BlobPool.chatMedia,
        posixMode: 0x1B6,
        openFromOffset: (_) => Stream.value(data),
      );
      await t1;
      expect(ack1.ok, isTrue);
      expect(ack1.alreadyHad, isFalse);
      expect(store.lookupMeta(hash)?.posixMode, blobModeData);

      // Unauthorized peer uploading duplicate bytes must NOT learn alreadyHad.
      final (cDupNoAuth, sDupNoAuth) = _MemoryRawPipe.pair();
      final tDupNoAuth = server.serve(sDupNoAuth, peerId: 'peer-stranger');
      final ackDupNoAuth = await client.put(
        cDupNoAuth,
        sha256: hash,
        totalSize: data.length,
        pool: BlobPool.chatMedia,
        openFromOffset: (_) => Stream.value(data),
      );
      await tDupNoAuth;
      expect(ackDupNoAuth.ok, isTrue);
      expect(ackDupNoAuth.alreadyHad, isFalse);

      // Authorized peer receives alreadyHad == true.
      auth.grant('peer-user', hash);
      final (cDupAuth, sDupAuth) = _MemoryRawPipe.pair();
      final tDupAuth = server.serve(sDupAuth, peerId: 'peer-user');
      final ackDupAuth = await client.put(
        cDupAuth,
        sha256: hash,
        totalSize: data.length,
        pool: BlobPool.chatMedia,
        openFromOffset: (_) => Stream.value(data),
      );
      await tDupAuth;
      expect(ackDupAuth.ok, isTrue);
      expect(ackDupAuth.alreadyHad, isTrue);

      // Explicitly privileged peer may upload executable to remoteServer.
      final bin = _patternBytes(1024, seed: 204);
      final binHash = sha256Hex(bin);
      final (cAdm, sAdm) = _MemoryRawPipe.pair();
      final tAdm = server.serve(sAdm, peerId: 'peer-admin');
      final ackAdm = await client.put(
        cAdm,
        sha256: binHash,
        totalSize: bin.length,
        pool: BlobPool.remoteServer,
        posixMode: 0xFFF,
        openFromOffset: (_) => Stream.value(bin),
      );
      await tAdm;
      expect(ackAdm.ok, isTrue);
      expect(store.lookupMeta(binHash)?.posixMode, blobModeExecutable);

      // beginOrResumePut alone must not grant 0755 purely from pool name.
      final bin2 = _patternBytes(512, seed: 205);
      final bin2Hash = sha256Hex(bin2);
      final sess = await store.beginOrResumePut(
        peerId: 'peer-user',
        sha256: bin2Hash,
        expectedSize: bin2.length,
        offset: 0,
        pool: BlobPool.remoteServer,
        posixMode: blobModeExecutable,
      );
      await sess.writeChunk(bin2);
      final res2 = await sess.commit();
      expect(res2.posixMode, blobModeData);
    });

    test('rejects concurrent beginOrResumePut and serializes writes', () async {
      final store = await makeStore();
      final data = _patternBytes(4096, seed: 206);
      final hash = sha256Hex(data);

      final f1 = store.beginOrResumePut(
        peerId: 'peer-race',
        sha256: hash,
        expectedSize: data.length,
        offset: 0,
      );
      final f2 = store.beginOrResumePut(
        peerId: 'peer-race',
        sha256: hash,
        expectedSize: data.length,
        offset: 0,
      );
      await expectLater(f2, throwsA(isA<StateError>()));
      final session = await f1;

      // Concurrent writeChunk calls followed immediately by commit serialize cleanly.
      await Future.wait([
        session.writeChunk(data.sublist(0, 2048)),
        session.writeChunk(data.sublist(2048)),
      ]);
      final committed = await session.commit();
      expect(committed.size, data.length);
    });

    test('releases _activeReaders when _serveGet header write fails', () async {
      final auth = ScopedMapBlobAuthorizer();
      final store = await makeStore(
        authorizer: auth,
        poolQuotas: {BlobPool.chatMedia: 200},
      );
      final payload = _patternBytes(100, seed: 207);
      final hash = (await store.putLocal(
        payload,
        pool: BlobPool.chatMedia,
      )).sha256;
      auth.grant('peer-r', hash);

      final server = BlobTransferSession(store: store);
      final client = BlobTransferSession();
      final (c, s) = _MemoryRawPipe.pair();
      // Force server write to fail right when sending blob.get header.
      final failingServer = _FlakyWriteChannel(s, dropAfterBytes: 0);
      final serveTask = server.serve(failingServer, peerId: 'peer-r');
      await expectLater(
        client.getBytes(c, sha256: hash),
        throwsA(isA<BlobException>()),
      );
      await serveTask.catchError((_) {});

      // If reader hold leaked, eviction would skip `hash` and keep it forever.
      final report = await store.evictPool(
        BlobPool.chatMedia,
        overrideQuotaBytes: 0,
      );
      expect(report.evictedHashes, contains(hash));
    });

    test(
      'does not immediately evict freshly committed oversized blob',
      () async {
        final store = await makeStore(
          authorizer: const AllowAllBlobAuthorizer(),
          poolQuotas: {BlobPool.chatMedia: 50},
        );
        final big = _patternBytes(200, seed: 208);
        final hash = (await store.putLocal(
          big,
          pool: BlobPool.chatMedia,
        )).sha256;
        expect(await store.blobFile(hash).exists(), isTrue);
        expect(store.poolUsageBytes(BlobPool.chatMedia), 200);
      },
    );

    test('rebuilds LRU index from disk when index.json is corrupt', () async {
      final store1 = await makeStore(
        authorizer: const AllowAllBlobAuthorizer(),
        poolQuotas: {BlobPool.chatMedia: 250},
      );
      final a = _patternBytes(100, seed: 209);
      final b = _patternBytes(100, seed: 210);
      final hashA = (await store1.putLocal(a, pool: BlobPool.chatMedia)).sha256;
      final hashB = (await store1.putLocal(b, pool: BlobPool.chatMedia)).sha256;
      await store1.close();
      openStores.remove(store1);

      // Corrupt index.json on disk.
      await File('${tempDir.path}/index.json').writeAsString('{broken-json');

      final store2 = CasBlobStore(
        rootDir: tempDir,
        authorizer: const AllowAllBlobAuthorizer(),
        poolQuotas: {BlobPool.chatMedia: 250},
      );
      // Concurrent init() calls must share one initialization safely.
      await Future.wait([store2.init(), store2.init()]);
      openStores.add(store2);

      expect(store2.poolUsageBytes(BlobPool.chatMedia), 200);
      expect(store2.lookupMeta(hashA), isNotNull);
      expect(store2.lookupMeta(hashB), isNotNull);

      // Adding a 100B blob exceeds 250B quota -> evicts one surviving blob.
      final c = _patternBytes(100, seed: 211);
      final hashC = (await store2.putLocal(c, pool: BlobPool.chatMedia)).sha256;
      expect(await store2.blobFile(hashC).exists(), isTrue);
      expect(store2.poolUsageBytes(BlobPool.chatMedia), 200);
    });

    test(
      'rejects oversized stat batch, non-raw put, and bad control frames',
      () async {
        final store = await makeStore();
        final server = BlobTransferSession(store: store);
        final client = BlobTransferSession();

        // Oversized blob.stat batch (> 256).
        final (cs, ss) = _MemoryRawPipe.pair();
        final stTask = server.serve(ss, peerId: 'peer-p');
        final tooMany = List<String>.filled(
          BlobTransferCodec.maxStatBatchSize + 1,
          sha256Hex(const [1]),
        );
        await expectLater(
          client.stat(cs, tooMany),
          throwsA(isA<BlobInvalidArgumentException>()),
        );
        await stTask;

        // Non-raw blob.put compression.
        final (cp, sp) = _MemoryRawPipe.pair();
        final pTask = server.serve(sp, peerId: 'peer-p');
        await cp.write(const [BlobTransferCodec.streamKindBlob]);
        await cp.write(
          BlobTransferCodec.encodeControlJson({
            'op': BlobControlOp.putHeader.wireName,
            'sha256': sha256Hex(const [1, 2]),
            'totalSize': 2,
            'compression': BlobCompression.zstd.wireId,
          }),
        );
        await cp.finish();
        await pTask;
        final errPayload = await cp.read();
        expect(errPayload, isNotNull);
        expect(
          utf8.decode(errPayload!),
          contains('Unsupported blob.put compression'),
        );

        // decodeControlJson rejects non-zero codec/dictId and malformed JSON.
        expect(
          () => BlobTransferCodec.decodeControlJson(
            BlobWireFrame(flags: 0x01, dictId: 0, body: utf8.encode('{}')),
          ),
          throwsA(isA<BlobProtocolException>()),
        );
        expect(
          () => BlobTransferCodec.decodeControlJson(
            BlobWireFrame(flags: 0x00, dictId: 1, body: utf8.encode('{}')),
          ),
          throwsA(isA<BlobProtocolException>()),
        );
        expect(
          () => BlobTransferCodec.decodeControlJson(
            BlobWireFrame(flags: 0x00, dictId: 0, body: utf8.encode('{bad')),
          ),
          throwsA(isA<BlobProtocolException>()),
        );
      },
    );

    test(
      'cancelling BlobCancelToken unblocks stalled getToSink immediately',
      () async {
        final (c, s) = _MemoryRawPipe.pair();
        final client = BlobTransferSession();
        final token = BlobCancelToken();
        final hash = sha256Hex(const [1, 2, 3]);

        // Server never replies.
        unawaited(s.read());
        Timer(const Duration(milliseconds: 20), () => token.cancel('timeout'));

        await expectLater(
          client.getToSink(
            c,
            sha256: hash,
            cancelToken: token,
            onChunk: (_) {},
          ),
          throwsA(isA<BlobCancelledException>()),
        );
      },
    );
  });
}

Future<Uint8List> _collect(Stream<Uint8List> stream) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}
