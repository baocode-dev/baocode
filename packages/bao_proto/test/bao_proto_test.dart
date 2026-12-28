import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_proto/bao_proto.dart';
import 'package:test/test.dart';

Uint8List _bytes(int length, [int seed = 1]) =>
    Uint8List.fromList(List<int>.generate(length, (i) => (i + seed) & 0xFF));

void main() {
  group('WireFrameHeader (6-byte codec)', () {
    test('round-trips all codecs, flags, and dict IDs', () {
      const cases = [
        WireFrameHeader(bodyLength: 0),
        WireFrameHeader(
          bodyLength: 1024,
          codec: CompressionCodec.COMPRESSION_CODEC_ZSTD,
          idempotent: true,
        ),
        WireFrameHeader(
          bodyLength: 4096,
          codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
          dictId: 1,
          endOfStream: true,
        ),
        WireFrameHeader(
          bodyLength: defaultMaxFrameBytes,
          codec: CompressionCodec.COMPRESSION_CODEC_RAW,
          rawPayload: true,
        ),
        WireFrameHeader(
          bodyLength: 0xFFFFFFFF,
          codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
          dictId: 255,
          rawPayload: true,
          idempotent: true,
          endOfStream: true,
          microControl: true,
        ),
      ];

      for (final header in cases) {
        final encoded = encodeWireHeader(header);
        expect(encoded.length, wireHeaderBytes);
        expect(decodeWireHeader(encoded), header);
      }
    });

    test('decodes from non-zero offset with exact big-endian layout', () {
      final header = const WireFrameHeader(
        bodyLength: 0x01020304,
        codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
        rawPayload: true,
        endOfStream: true,
        dictId: 0xAB,
      );
      final encoded = encodeWireHeader(header);
      expect(encoded, equals([0x01, 0x02, 0x03, 0x04, 0x16, 0xAB]));

      final prefixed = Uint8List.fromList([0x01, ...encoded, 0xFF]);
      expect(decodeWireHeader(prefixed, offset: 1), header);
    });

    test('rejects invalid headers on encode and decode', () {
      expect(
        () => encodeWireHeader(const WireFrameHeader(bodyLength: -1)),
        throwsRangeError,
      );
      expect(
        () => encodeWireHeader(const WireFrameHeader(bodyLength: 0x100000000)),
        throwsRangeError,
      );
      expect(
        () => encodeWireHeader(
          const WireFrameHeader(
            bodyLength: 1,
            codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
            dictId: 256,
          ),
        ),
        throwsRangeError,
      );
      expect(
        () => encodeWireHeader(
          const WireFrameHeader(
            bodyLength: 1,
            codec: CompressionCodec.COMPRESSION_CODEC_RESERVED,
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => encodeWireHeader(
          const WireFrameHeader(
            bodyLength: 1,
            codec: CompressionCodec.COMPRESSION_CODEC_ZSTD,
            dictId: 1,
          ),
        ),
        throwsArgumentError,
      );
      // ZSTD_DICT requires non-zero dictId on both encode and decode.
      expect(
        () => encodeWireHeader(
          const WireFrameHeader(
            bodyLength: 1,
            codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
            dictId: 0,
          ),
        ),
        throwsArgumentError,
      );

      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0])),
        throwsFormatException,
      );
      // Reserved bits 6..7 set.
      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0x40, 0])),
        throwsFormatException,
      );
      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0x80, 0])),
        throwsFormatException,
      );
      // Reserved codec bits 0b11.
      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0x03, 0])),
        throwsFormatException,
      );
      // Non-zero dict_id when codec != ZSTD_DICT.
      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0x01, 0x01])),
        throwsFormatException,
      );
      // Zero dict_id when codec == ZSTD_DICT (0x02).
      expect(
        () => decodeWireHeader(Uint8List.fromList([0, 0, 0, 1, 0x02, 0x00])),
        throwsFormatException,
      );
    });
  });

  group('Micro-control PING / PONG (9B body / 15B wire)', () {
    test('encodes exact 15-byte layout and round-trips timestamps', () {
      const timestamps = [
        0,
        1,
        123456789,
        0x0102030405060708,
        0x7FFFFFFFFFFFFFFF,
        -1, // 0xFFFFFFFFFFFFFFFF bit pattern
      ];

      for (final ts in timestamps) {
        final pingBytes = encodeMicroPing(ts);
        final pongBytes = encodeMicroPong(ts);
        expect(pingBytes.length, microControlFrameBytes);
        expect(pongBytes.length, microControlFrameBytes);
        expect(pingBytes.sublist(0, 7), [0, 0, 0, 9, 0x20, 0, 0x01]);
        expect(pongBytes.sublist(0, 7), [0, 0, 0, 9, 0x20, 0, 0x02]);
        // Exact big-endian u64 timestamp bytes check.
        final expectedTsBytes = [
          for (var shift = 56; shift >= 0; shift -= 8) (ts >>> shift) & 0xFF,
        ];
        expect(pingBytes.sublist(7, 15), expectedTsBytes);
        expect(pongBytes.sublist(7, 15), expectedTsBytes);

        expect(
          decodeMicroPing(pingBytes),
          MicroControlFrame(type: MicroControlType.ping, monotonicUs: ts),
        );
        expect(
          decodeMicroPong(pongBytes),
          MicroControlFrame(type: MicroControlType.pong, monotonicUs: ts),
        );
        expect(
          decodeMicroControl(pingBytes),
          MicroControlFrame(type: MicroControlType.ping, monotonicUs: ts),
        );
        expect(
          decodeMicroControl(pongBytes),
          MicroControlFrame(type: MicroControlType.pong, monotonicUs: ts),
        );
      }
    });

    test('decodes micro-control frame from non-zero offset', () {
      final streamBytes = Uint8List.fromList([
        StreamKind.STREAM_KIND_CONTROL.value,
        ...encodeMicroPing(0x0011223344556677),
      ]);
      final frame = decodeMicroPing(streamBytes, offset: 1);
      expect(frame.monotonicUs, 0x0011223344556677);
    });

    test('rejects mismatched types and malformed frames', () {
      final ping = encodeMicroPing(42);
      final pong = encodeMicroPong(42);

      expect(() => decodeMicroPong(ping), throwsFormatException);
      expect(() => decodeMicroPing(pong), throwsFormatException);
      expect(
        () => decodeMicroControl(Uint8List(microControlFrameBytes - 1)),
        throwsFormatException,
      );

      final wrongBodyLen = Uint8List.fromList(ping);
      wrongBodyLen[3] = 8;
      expect(() => decodeMicroControl(wrongBodyLen), throwsFormatException);

      final missingFlag = Uint8List.fromList(ping);
      missingFlag[4] = 0x00;
      expect(() => decodeMicroControl(missingFlag), throwsFormatException);

      final nonZeroDict = Uint8List.fromList(ping);
      nonZeroDict[5] = 0x01;
      expect(() => decodeMicroControl(nonZeroDict), throwsFormatException);

      final badType = Uint8List.fromList(ping);
      badType[6] = 0x03;
      expect(() => decodeMicroControl(badType), throwsFormatException);
    });
  });

  group('Priority and capability helpers', () {
    test('maps logical QuicPriority to signed transport values', () {
      expect(quicPriorityToTransport(QuicPriority.QUIC_PRIORITY_LOW), -50);
      expect(quicPriorityToTransport(QuicPriority.QUIC_PRIORITY_NORMAL), 0);
      expect(quicPriorityToTransport(QuicPriority.QUIC_PRIORITY_HIGH), 50);
      expect(quicPriorityToTransport(QuicPriority.QUIC_PRIORITY_CRITICAL), 100);
      expect(
        () => quicPriorityToTransport(QuicPriority.QUIC_PRIORITY_UNSPECIFIED),
        throwsArgumentError,
      );
    });

    test('packs and tests CapabilityBit masks', () {
      final mask = capabilityMask([
        CapabilityBit.CAPABILITY_BIT_PROTOBUF_V3,
        CapabilityBit.CAPABILITY_BIT_ZSTD_DICT_V1,
        CapabilityBit.CAPABILITY_BIT_UDP_RELAY,
      ]);
      expect(
        hasCapability(mask, CapabilityBit.CAPABILITY_BIT_PROTOBUF_V3),
        isTrue,
      );
      expect(
        hasCapability(mask, CapabilityBit.CAPABILITY_BIT_ZSTD_DICT_V1),
        isTrue,
      );
      expect(
        hasCapability(mask, CapabilityBit.CAPABILITY_BIT_UDP_RELAY),
        isTrue,
      );
      expect(hasCapability(mask, CapabilityBit.CAPABILITY_BIT_ZSTD), isFalse);
      expect(
        hasCapability(mask, CapabilityBit.CAPABILITY_BIT_UNSPECIFIED),
        isFalse,
      );
      expect(
        () => capabilityMask([CapabilityBit.CAPABILITY_BIT_UNSPECIFIED]),
        throwsArgumentError,
      );
    });
  });

  group('Crypto & rendezvous helpers', () {
    test('freezes Argon2id parameters and 3 distinct slot salts', () {
      expect(rendezvousArgon2Version, 0x13);
      expect(rendezvousArgon2MemoryKiB, 65536);
      expect(rendezvousArgon2Iterations, 3);
      expect(rendezvousArgon2Parallelism, 1);
      expect(rendezvousSlotBytes, 16);
      expect(rendezvousSlotHexLength, 32);
      expect(rendezvousTtlSeconds, 180);
      expect(
        {
          rendezvousSlotInitSalt,
          rendezvousSlotRespSalt,
          rendezvousSlotConfirmSalt,
        }.length,
        3,
      );
    });

    test('normalizes Crockford Base32 short codes', () {
      expect(normalizePairingCode('abcd-2345'), 'ABCD2345');
      expect(normalizePairingCode('i l - o 0 \t 9z 8k'), '11009Z8K');
      expect(normalizePairingCode('ILO0-1234'), '11001234');
      expect(normalizePairingCode('  a-b c\td\n2 3 4 5  '), 'ABCD2345');
      expect(normalizePairingCode('ab-cd', expectedLength: null), 'ABCD');

      expect(() => normalizePairingCode(''), throwsFormatException);
      expect(() => normalizePairingCode('ABCD234'), throwsFormatException);
      expect(() => normalizePairingCode('ABCD23456'), throwsFormatException);
      // 'U' is excluded from Crockford Base32.
      expect(() => normalizePairingCode('ABCD234U'), throwsFormatException);
      expect(() => normalizePairingCode('ABCD234!'), throwsFormatException);
      expect(
        () => normalizePairingCode('ABCD234\u00e9'),
        throwsFormatException,
      );
      // Non-ASCII whitespace, BOM, dotless-i/long-s, and vertical tab.
      for (final bad in [
        'ABCD\u30002345',
        'ABCD\u00A02345',
        '\uFEFFABCD2345',
        'ABCD234\u0131',
        'ABCD234\u017F',
        'ABCD\v2345',
      ]) {
        expect(
          () => normalizePairingCode(bad),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains('ABCD')),
            ),
          ),
        );
      }
      // Error message must never leak raw pairing code characters.
      expect(
        () => normalizePairingCode('SECRET!9'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            isNot(contains('SECRET')),
          ),
        ),
      );
      expect(
        () => normalizePairingCode('ABCD2345', expectedLength: 0),
        throwsArgumentError,
      );
      expect(
        () => normalizePairingCode('ABCD2345', expectedLength: -1),
        throwsArgumentError,
      );
    });

    test('builds canonical domain-separated SignedEnvelope input', () {
      final body = Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF]);
      final input = computeSignedEnvelopeInput(domainRosterEvent, body);
      final domainBytes = utf8.encode(domainRosterEvent);

      expect(input.length, domainBytes.length + 4 + body.length);
      expect(input.sublist(0, domainBytes.length), domainBytes);
      expect(input.sublist(domainBytes.length, domainBytes.length + 4), [
        0x00,
        0x00,
        0x00,
        0x04,
      ]);
      expect(input.sublist(domainBytes.length + 4), body);

      // Empty body still includes 4-byte zero length prefix.
      final emptyInput = computeSignedEnvelopeInput(
        domainGoingOffline,
        Uint8List(0),
      );
      expect(emptyInput.sublist(emptyInput.length - 4), [
        0x00,
        0x00,
        0x00,
        0x00,
      ]);

      // Distinct domains prevent cross-context signature reuse.
      expect(
        computeSignedEnvelopeInput(domainPresenceBeacon, body),
        isNot(equals(input)),
      );
      expect(
        computeSignedEnvelopeInput(domainApprovalSig, body),
        isNot(equals(input)),
      );
      expect(() => computeSignedEnvelopeInput('', body), throwsArgumentError);
    });

    test('builds rendezvous AAD and validates slot hex format', () {
      const slot = '0123456789abcdef0123456789abcdef';
      expect(
        computeRendezvousAad(slot),
        utf8.encode('$rendezvousAadPrefix$slot'),
      );
      expect(() => computeRendezvousAad('0123'), throwsFormatException);
      expect(
        () => computeRendezvousAad('0123456789ABCDEF0123456789abcdef'),
        throwsFormatException,
      );
    });

    test('builds symmetric SAS input regardless of peer ordering', () {
      final pkA = _bytes(32, 10);
      final pkB = _bytes(32, 200);
      final nonceA = _bytes(16, 5);
      final nonceB = _bytes(16, 99);

      final ab = computeSasInput(
        pubKeyA: pkA,
        pubKeyB: pkB,
        nonceA: nonceA,
        nonceB: nonceB,
      );
      final ba = computeSasInput(
        pubKeyA: pkB,
        pubKeyB: pkA,
        nonceA: nonceB,
        nonceB: nonceA,
      );
      expect(ab, equals(ba));
      expect(ab.sublist(0, sasDomainV3.length), utf8.encode(sasDomainV3));

      // Fixed byte-layout vector: prefix(14) || pkLow(32) || pkHigh(32) ||
      // nonceLow(16) || nonceHigh(16) = 110 bytes.
      final prefixLen = sasDomainV3.length;
      expect(ab.length, prefixLen + 32 + 32 + 16 + 16);
      expect(ab.sublist(prefixLen, prefixLen + 32), pkA);
      expect(ab.sublist(prefixLen + 32, prefixLen + 64), pkB);
      expect(ab.sublist(prefixLen + 64, prefixLen + 80), nonceA);
      expect(ab.sublist(prefixLen + 80, prefixLen + 96), nonceB);

      // Fixed length validation on public keys (32 B) and nonces (16 B).
      expect(
        () => computeSasInput(
          pubKeyA: _bytes(31),
          pubKeyB: pkB,
          nonceA: nonceA,
          nonceB: nonceB,
        ),
        throwsArgumentError,
      );
      expect(
        () => computeSasInput(
          pubKeyA: pkA,
          pubKeyB: _bytes(33),
          nonceA: nonceA,
          nonceB: nonceB,
        ),
        throwsArgumentError,
      );
      expect(
        () => computeSasInput(
          pubKeyA: pkA,
          pubKeyB: pkB,
          nonceA: _bytes(15),
          nonceB: nonceB,
        ),
        throwsArgumentError,
      );
      expect(
        () => computeSasInput(
          pubKeyA: pkA,
          pubKeyB: pkB,
          nonceA: nonceA,
          nonceB: _bytes(17),
        ),
        throwsArgumentError,
      );
    });
  });

  group('Protobuf binary round-trips across all 8 schemas', () {
    test('envelope.proto: FrameEnvelope and FrameStats', () {
      final env = FrameEnvelope(
        requestId: Int64(42),
        method: 'session.open',
        idempotent: true,
        clientOpId: _bytes(16, 1),
        timestampMs: Int64(1735400000000),
        endOfStream: true,
        traceId: 'trace-1',
        error: ProtocolError(
          code: ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          message: 'need scope',
          details: [const MapEntry('scope', 'remote.host')],
          retryable: false,
          requiredCapability: 'remote.host',
        ),
      );
      final decoded = FrameEnvelope.fromBuffer(env.writeToBuffer());
      expect(decoded, env);
      expect(decoded.whichBody(), FrameEnvelope_Body.error);

      final stats = FrameStats(
        streamKind: StreamKind.STREAM_KIND_PUSH,
        codec: CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
        dictId: DictionaryId.DICTIONARY_ID_V1,
        uncompressedBytes: Int64(1024),
        wireBytes: Int64(312),
        encodeUs: 45,
        decodeUs: 22,
      );
      expect(FrameStats.fromBuffer(stats.writeToBuffer()), stats);
    });

    test('handshake.proto: SyncHello, SyncHelloAck, AwayStateUpdate', () {
      final hello = SyncHello(
        protoVersion: protocolV3Version,
        capabilities: capabilityMask([
          CapabilityBit.CAPABILITY_BIT_PROTOBUF_V3,
          CapabilityBit.CAPABILITY_BIT_ZSTD_DICT_V1,
        ]),
        supportedDicts: [DictionaryId.DICTIONARY_ID_V1],
        activeDictSha256: _bytes(32, 3),
        device: DeviceSummary(
          deviceId: _bytes(32, 7),
          name: 'dev-laptop',
          osKind: 'macos',
          osVersion: '15.2',
          appVersion: '2.0.20',
          profile: ClientProfile.CLIENT_PROFILE_DESKTOP,
          runState: HostRunState.HOST_RUN_STATE_ONLINE_INTERACTIVE,
          routes: RelayHint(
            relays: ['https://relay.example.com'],
            addrs: ['192.0.2.10:443'],
            relayDirVersion: Int64(5),
          ),
        ),
        catalogEpoch: Int64(9),
        catalogSeq: Int64(120),
        etags: EtagCursor(modelsEtag: 'm1', relayDirEtag: 'r1'),
        subscriptions: [
          ActiveChunkCursor(
            scope: SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 'sess-1',
            epoch: Int64(2),
            tailSeq: Int64(88),
            knownChunkHashes: [_bytes(32, 11)],
            viewportItems: 30,
            readOnly: true,
          ),
        ],
        rosterHeadIds: [_bytes(32, 22)],
        attemptId: 'att-1',
      );
      expect(SyncHello.fromBuffer(hello.writeToBuffer()), hello);

      final ack = SyncHelloAck(
        status: SyncHelloStatus.SYNC_HELLO_STATUS_OK,
        protoVersion: protocolV3Version,
        negotiatedCapabilities: hello.capabilities,
        activeDictId: DictionaryId.DICTIONARY_ID_V1,
        earlyDataAccepted: false,
        controlMaxFrameBytes: controlMaxFrameBytes,
        maxConcurrentBidiStreams: 512,
      );
      expect(SyncHelloAck.fromBuffer(ack.writeToBuffer()), ack);

      final away = AwayStateUpdate(away: true, clientCatalogSeq: Int64(120));
      expect(AwayStateUpdate.fromBuffer(away.writeToBuffer()), away);
    });

    test(
      'catalog.proto: CatalogDelta, SlidingSyncWindow, ModelChoiceCatalog',
      () {
        final delta = CatalogDelta(
          epoch: Int64(3),
          fromSeq: Int64(10),
          toSeq: Int64(12),
          ops: [
            CatalogOp(
              catalogSeq: Int64(11),
              sessionUpsert: SessionSummary(
                id: 's1',
                projectId: 'p1',
                title: 'Refactor wire codec',
                status: SessionStatus.SESSION_STATUS_RUNNING,
                unread: true,
                headSeq: Int64(55),
              ),
            ),
            CatalogOp(
              catalogSeq: Int64(12),
              readWatermark: ReadWatermarkUpdate(
                scope: SyncStreamScope.SYNC_STREAM_SCOPE_GROUP,
                streamId: 'g1',
                watermarkSeq: Int64(19),
              ),
            ),
          ],
        );
        expect(CatalogDelta.fromBuffer(delta.writeToBuffer()), delta);

        final window = SlidingSyncWindow(
          epoch: Int64(3),
          catalogSeq: Int64(12),
          totalSessions: 50,
          unreadSessions: 4,
          runningSessions: 2,
          modelsEtag: 'etag-m',
        );
        expect(SlidingSyncWindow.fromBuffer(window.writeToBuffer()), window);

        final models = ModelChoiceCatalog(
          etag: 'etag-m',
          agents: [
            AgentChoices(
              agentId: 'default',
              models: [
                ModelChoice(id: 'm1', label: 'Model 1', defaultOption: true),
              ],
            ),
          ],
        );
        expect(ModelChoiceCatalog.fromBuffer(models.writeToBuffer()), models);
      },
    );

    test('session.proto: SessionChunk, EnqueueMessageRequest optional index, OpReceipt', () {
      final chunk = SessionChunk(
        meta: ChunkMeta(
          chunkId: 'c1',
          startSeq: Int64(1),
          endSeq: Int64(2),
          chunkHash: _bytes(32, 33),
          itemCount: 2,
        ),
        items: [
          ChatItem(
            itemId: 'i1',
            seq: Int64(1),
            role: ChatRole.CHAT_ROLE_USER,
            userMessage: UserMessageBody(
              text: 'hello',
              clientOpId: _bytes(16, 4),
              images: [
                BlobRef(
                  sha256: _bytes(32, 9),
                  size: Int64(2048),
                  mime: 'image/webp',
                  pool: BlobPool.BLOB_POOL_MEDIA_AND_OUTPUT,
                ),
              ],
            ),
          ),
          ChatItem(
            itemId: 'i2',
            seq: Int64(2),
            role: ChatRole.CHAT_ROLE_ASSISTANT,
            assistantText: AssistantTextBody(text: 'hi', streaming: false),
          ),
        ],
      );
      expect(SessionChunk.fromBuffer(chunk.writeToBuffer()), chunk);

      // Verify optional target_index preserves unset vs explicit 0 vs k.
      final appendEnd = EnqueueMessageRequest(sessionId: 's1', text: 'end');
      final decodedEnd = EnqueueMessageRequest.fromBuffer(
        appendEnd.writeToBuffer(),
      );
      expect(decodedEnd.hasTargetIndex(), isFalse);

      final insertHead = EnqueueMessageRequest(
        sessionId: 's1',
        text: 'head',
        targetIndex: 0,
      );
      final decodedHead = EnqueueMessageRequest.fromBuffer(
        insertHead.writeToBuffer(),
      );
      expect(decodedHead.hasTargetIndex(), isTrue);
      expect(decodedHead.targetIndex, 0);

      final insertAt = EnqueueMessageRequest(
        sessionId: 's1',
        text: 'mid',
        targetIndex: 3,
      );
      final decodedAt = EnqueueMessageRequest.fromBuffer(
        insertAt.writeToBuffer(),
      );
      expect(decodedAt.hasTargetIndex(), isTrue);
      expect(decodedAt.targetIndex, 3);

      final receipt = OpReceipt(
        clientOpId: _bytes(16, 4),
        accepted: true,
        deduplicated: true,
        assignedSeq: Int64(42),
      );
      expect(OpReceipt.fromBuffer(receipt.writeToBuffer()), receipt);
    });

    test('blob.proto: BlobStreamOpen oneof all 4 variants and BlobPutHeader tag 11', () {
      final variants = [
        (
          BlobStreamOpen(
            get: BlobGetRequest(
              sha256: _bytes(32, 1),
              variant: BlobVariant.BLOB_VARIANT_THUMB,
              preferredCompression: BlobCompression.BLOB_COMPRESSION_ZSTD,
            ),
          ),
          BlobStreamOpen_Open.get,
        ),
        (
          BlobStreamOpen(
            put: BlobPutHeader(
              sha256: _bytes(32, 2),
              totalSize: Int64(4096),
              mime: 'application/octet-stream',
              compression: BlobCompression.BLOB_COMPRESSION_RAW,
              pool: BlobPool.BLOB_POOL_MEDIA_AND_OUTPUT,
              chunkSize: 65536,
            ),
          ),
          BlobStreamOpen_Open.put,
        ),
        (
          BlobStreamOpen(
            serverUpload: ServerUploadHeader(
              serverVersion: '2.0.20',
              platform: 'linux-x64',
              targetSha256: _bytes(32, 3),
              totalSize: Int64(1048576),
              codec: RemoteServerCodec.REMOTE_SERVER_CODEC_ZST_PATCH,
              posixMode: 0x1ED, // 0755
            ),
          ),
          BlobStreamOpen_Open.serverUpload,
        ),
        (
          BlobStreamOpen(
            remoteBlob: RemoteBlobHeader(
              sessionId: 'rs-1',
              remotePath: 'src/main.dart',
              isUpload: true,
              blob: BlobRef(sha256: _bytes(32, 4), size: Int64(128)),
            ),
          ),
          BlobStreamOpen_Open.remoteBlob,
        ),
      ];

      for (final (msg, expectedKind) in variants) {
        final decoded = BlobStreamOpen.fromBuffer(msg.writeToBuffer());
        expect(decoded.whichOpen(), expectedKind);
        expect(decoded, msg);
      }

      // Confirm BlobPutHeader.chunkSize uses field tag 11 (tag 10 is reserved).
      final putHeader = BlobPutHeader(chunkSize: 131072);
      expect(putHeader.getTagNumber('chunkSize'), 11);

      final ack = BlobPutAck(
        ok: true,
        sha256: _bytes(32, 2),
        persistedBytes: Int64(4096),
      );
      expect(BlobPutAck.fromBuffer(ack.writeToBuffer()), ack);
    });

    test('orchestrator.proto: OrchestratorEvent oneof all 9 variants', () {
      final events = [
        (
          OrchestratorEvent(
            seq: Int64(1),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_TITLE,
            title: BoardTitlePayload(title: 'Wave 1'),
          ),
          OrchestratorEvent_Payload.title,
        ),
        (
          OrchestratorEvent(
            seq: Int64(2),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_SPAWN,
            spawn: BoardSpawnPayload(
              name: 'worker-a',
              sessionId: 's-a',
              filesOwned: ['packages/bao_proto/'],
              brief: 'generate bindings',
            ),
          ),
          OrchestratorEvent_Payload.spawn,
        ),
        (
          OrchestratorEvent(
            seq: Int64(3),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_POST,
            post: BoardPostPayload(
              from: 'worker-a',
              text: 'done',
              mentions: ['coordinator'],
              isDone: true,
            ),
          ),
          OrchestratorEvent_Payload.post,
        ),
        (
          OrchestratorEvent(
            seq: Int64(4),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_MODEL,
            model: BoardModelPayload(name: 'worker-a', model: 'fast'),
          ),
          OrchestratorEvent_Payload.model,
        ),
        (
          OrchestratorEvent(
            seq: Int64(5),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_PAUSE,
            pause: BoardPausePayload(name: 'worker-a', reason: 'wait'),
          ),
          OrchestratorEvent_Payload.pause,
        ),
        (
          OrchestratorEvent(
            seq: Int64(6),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_RESUME,
            resume: BoardResumePayload(name: 'worker-a', reason: 'go'),
          ),
          OrchestratorEvent_Payload.resume,
        ),
        (
          OrchestratorEvent(
            seq: Int64(7),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_MERGE,
            merge: BoardMergePayload(
              name: 'worker-a',
              worktreeBranch: 'feat/proto',
              summary: 'merged',
            ),
          ),
          OrchestratorEvent_Payload.merge,
        ),
        (
          OrchestratorEvent(
            seq: Int64(8),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_KILL,
            kill: BoardKillPayload(name: 'worker-a', reason: 'cleanup'),
          ),
          OrchestratorEvent_Payload.kill,
        ),
        (
          OrchestratorEvent(
            seq: Int64(9),
            type: OrchestratorEventType.ORCHESTRATOR_EVENT_TYPE_CLOSE,
            close: BoardClosePayload(summary: 'complete'),
          ),
          OrchestratorEvent_Payload.close,
        ),
      ];

      for (final (event, expectedPayload) in events) {
        final decoded = OrchestratorEvent.fromBuffer(event.writeToBuffer());
        expect(decoded.whichPayload(), expectedPayload);
        expect(decoded, event);
      }
    });

    test(
      'mesh.proto: SignedEnvelope, RosterEvent, RendezvousEnvelope (tag 9)',
      () {
        final body = RosterEventBody(
          groupId: _bytes(32, 1),
          seq: Int64(7),
          prevEventIds: [_bytes(32, 2)],
          actorId: _bytes(32, 3),
          opType: RosterOpType.ROSTER_OP_TYPE_MEMBER_UPDATE_ROUTES,
          updateRoutes: MemberUpdateRoutesOp(
            deviceId: _bytes(32, 3),
            routes: RelayHint(relays: ['https://relay.example.com']),
          ),
        );
        final rosterEvent = RosterEvent(
          eventId: _bytes(32, 4),
          envelope: SignedEnvelope(
            domain: domainRosterEvent,
            signerId: _bytes(32, 3),
            body: body.writeToBuffer(),
            sig: _bytes(64, 5),
          ),
        );
        expect(
          RosterEvent.fromBuffer(rosterEvent.writeToBuffer()),
          rosterEvent,
        );

        final env = RendezvousEnvelope(
          slot: '0123456789abcdef0123456789abcdef',
          kdf: RendezvousKdf.RENDEZVOUS_KDF_PAKE_CPACE,
          salt: _bytes(16, 6),
          pakeMsg: _bytes(32, 7),
          nonce: _bytes(24, 8),
          ciphertext: _bytes(64, 9),
          ttlSeconds: rendezvousTtlSeconds,
        );
        expect(env.getTagNumber('slot'), 9);
        expect(RendezvousEnvelope.fromBuffer(env.writeToBuffer()), env);

        final offline = GoingOfflineNotice(
          envelope: SignedEnvelope(
            domain: domainGoingOffline,
            signerId: _bytes(32, 3),
            body: GoingOfflineBody(
              deviceId: _bytes(32, 3),
              groupId: _bytes(32, 1),
              nonce: _bytes(16, 12),
              reason: OfflineReason.OFFLINE_REASON_SLEEP,
              atMs: Int64(1735400000000),
            ).writeToBuffer(),
            sig: _bytes(64, 13),
          ),
        );
        expect(GoingOfflineNotice.fromBuffer(offline.writeToBuffer()), offline);
      },
    );

    test('remote_broker.proto: RawTunnelOpen oneof all 3 variants and broker messages', () {
      final tunnels = [
        (
          RawTunnelOpen(
            pty: RawPtyHeader(
              sessionId: 'rs-1',
              ptyId: 'pty-1',
              command: '/bin/zsh',
              cols: 120,
              rows: 40,
            ),
          ),
          RawTunnelOpen_Open.pty,
        ),
        (
          RawTunnelOpen(
            proc: RawProcHeader(
              sessionId: 'rs-1',
              procId: 'proc-1',
              kind: 'lsp',
              command: 'dart',
              args: ['language-server'],
            ),
          ),
          RawTunnelOpen_Open.proc,
        ),
        (
          RawTunnelOpen(
            tunnel: RawTunnelHeader(
              sessionId: 'rs-1',
              mode: RawTunnelHeader_Mode.MODE_CONNECT,
              targetHost: '127.0.0.1',
              targetPort: 8080,
              label: 'dev-server',
            ),
          ),
          RawTunnelOpen_Open.tunnel,
        ),
      ];

      for (final (msg, expectedKind) in tunnels) {
        final decoded = RawTunnelOpen.fromBuffer(msg.writeToBuffer());
        expect(decoded.whichOpen(), expectedKind);
        expect(decoded, msg);
      }

      final openReq = RemoteOpenSessionRequest(
        serverVersion: '2.0.20',
        platform: 'linux-x64',
        expectedSha256: _bytes(32, 14),
        sessionId: 'rs-1',
        resume: true,
        preferRawMux: true,
      );
      expect(
        RemoteOpenSessionRequest.fromBuffer(openReq.writeToBuffer()),
        openReq,
      );

      final jumpReq = SshJumpRequest(
        targetAlias: 'staging',
        targetHost: '198.51.100.5',
        targetPort: 22,
      );
      expect(SshJumpRequest.fromBuffer(jumpReq.writeToBuffer()), jumpReq);
    });
  });
}
