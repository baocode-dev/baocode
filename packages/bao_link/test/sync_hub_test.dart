import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/sync.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _opaqueHash(int seed) {
  final bytes = Uint8List(kChunkHashLength);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = (seed * 31 + i * 17) & 0xff;
  }
  return bytes;
}

class _InMemoryStorageAdapter implements IdempotencyStorageAdapter {
  final Map<String, Map<String, Object?>> rows = {};
  final List<String> deletedKeys = [];

  @override
  List<Map<String, Object?>> loadAll() => rows.values.toList();

  @override
  void put(String peerId, String clientOpId, Map<String, Object?> json) {
    rows[idempotencyCompositeKey(peerId, clientOpId)] = Map.of(json);
  }

  @override
  void delete(String peerId, String clientOpId) {
    final key = idempotencyCompositeKey(peerId, clientOpId);
    deletedKeys.add(key);
    rows.remove(key);
  }

  @override
  void deleteBefore(int minTimestampMs) {
    rows.removeWhere((_, row) => (row['recordedAtMs'] as int) < minTimestampMs);
  }
}

void main() {
  group('CatalogSyncLog & StaticEtagRegistry', () {
    test('returns small incremental CatalogDelta (<2KB) inside window', () {
      var clock = 1000;
      final log = CatalogSyncLog(initialEpoch: 7, nowMs: () => ++clock);

      log.upsertProject(
        const CatalogProject(id: 'p1', name: 'BaoCode', path: '/repo'),
      );
      log.upsertSession(
        const CatalogSessionSummary(
          id: 's1',
          projectId: 'p1',
          title: 'Initial',
          updatedAtMs: 100,
        ),
      );
      log.upsertBot(const CatalogBotSummary(id: 'b1', name: 'Helper'));
      log.upsertGroup(
        const CatalogGroupSummary(
          id: 'g1',
          name: 'Core Team',
          memberBotIds: ['b1'],
        ),
      );
      log.upsertBoard(
        const CatalogBoardSummary(boardKey: 'bd1', title: 'M2 Sync'),
      );

      final clientSeq = log.catalogSeq;
      log.upsertSession(
        const CatalogSessionSummary(
          id: 's1',
          projectId: 'p1',
          title: 'Updated title',
          updatedAtMs: 200,
          status: CatalogSessionStatus.running,
          unread: true,
        ),
      );

      final result = log.syncSince(
        clientEpoch: 7,
        clientSeq: clientSeq,
        clientEtags: log.etagRegistry.etags,
      );

      expect(result, isA<CatalogDeltaResult>());
      final delta = (result as CatalogDeltaResult).delta;
      expect(delta.epoch, 7);
      expect(delta.fromSeq, clientSeq);
      expect(delta.toSeq, clientSeq + 1);
      expect(delta.ops, hasLength(1));
      expect(delta.ops.single.kind, CatalogOpKind.sessionUpsert);
      expect(delta.hasMore, isFalse);
      expect(delta.changedEtags, isEmpty);

      final wireBytes = utf8.encode(jsonEncode(delta.toJson())).length;
      expect(wireBytes, lessThan(2048));
    });

    test('preserves epoch across snapshot restore and bumps only on reset', () {
      final log = CatalogSyncLog(initialEpoch: 42, nowMs: () => 5000);
      log.upsertSession(
        const CatalogSessionSummary(
          id: 's1',
          title: 'Keep me',
          updatedAtMs: 10,
        ),
      );
      log.invalidateStaticResource(StaticResourceKind.choices, 'etag-m1');

      final encoded = jsonEncode(log.exportSnapshot());
      final restored = CatalogSyncLog.fromSnapshot(
        jsonDecode(encoded) as Map<String, Object?>,
        nowMs: () => 6000,
      );

      expect(restored.epoch, 42);
      expect(restored.catalogSeq, log.catalogSeq);
      expect(restored.sessions['s1']?.title, 'Keep me');
      expect(
        restored.etagRegistry.etagFor(StaticResourceKind.choices),
        'etag-m1',
      );

      final followUp = restored.syncSince(
        clientEpoch: 42,
        clientSeq: log.catalogSeq,
        clientEtags: {'models': 'etag-m1'},
      );
      expect(followUp, isA<CatalogDeltaResult>());

      restored.reset();
      expect(restored.epoch, 43);
      expect(restored.catalogSeq, 0);
      expect(restored.sessions, isEmpty);

      final afterReset = restored.syncSince(clientEpoch: 42, clientSeq: 1);
      expect(afterReset, isA<CatalogSlidingWindowResult>());
      expect(afterReset.epoch, 43);
    });

    test(
      'cold start and overflow return Top-30 Sliding Sync with pagination',
      () {
        final log = CatalogSyncLog(maxRingSize: 50, nowMs: () => 100);
        for (var i = 0; i < 300; i++) {
          final status = i < 3
              ? CatalogSessionStatus.running
              : (i == 3
                    ? CatalogSessionStatus.needsInput
                    : CatalogSessionStatus.idle);
          final unread = i >= 4 && i < 12;
          final pinned = i >= 12 && i < 15;
          log.upsertSession(
            CatalogSessionSummary(
              id: 's-${i.toString().padLeft(3, '0')}',
              title: 'Session $i',
              updatedAtMs: i,
              status: status,
              unread: unread,
              pinned: pinned,
            ),
          );
        }

        // Cold start (clientEpoch = 0) returns only Top-30 prioritized rows.
        final cold = log.syncSince(
          clientEpoch: 0,
          clientSeq: 0,
          windowSize: 30,
        );
        expect(cold, isA<CatalogSlidingWindowResult>());
        final window = (cold as CatalogSlidingWindowResult).window;
        expect(window.totalSessions, 300);
        expect(window.runningSessions, 4);
        expect(window.unreadSessions, 8);
        expect(window.sessions, hasLength(30));
        expect(window.cursor.hasMore, isTrue);
        expect(window.cursor.nextIndex, 30);

        // Running & needsInput come first, then unread, then pinned.
        expect(
          window.sessions
              .take(4)
              .every(
                (s) =>
                    s.status == CatalogSessionStatus.running ||
                    s.status == CatalogSessionStatus.needsInput,
              ),
          isTrue,
        );
        expect(window.sessions.skip(4).take(8).every((s) => s.unread), isTrue);
        expect(window.sessions.skip(12).take(3).every((s) => s.pinned), isTrue);

        // Expired cursor (evicted from ring of size 50) also falls back safely.
        final expired = log.syncSince(
          clientEpoch: log.epoch,
          clientSeq: 10,
          windowSize: 30,
        );
        expect(expired, isA<CatalogSlidingWindowResult>());

        // Pagination via cursor fetches the next slice without repeating sidecars.
        final page2 = log.buildSlidingWindow(
          windowSize: 30,
          startIndex: window.cursor.nextIndex,
        );
        expect(page2.sessions, hasLength(30));
        expect(page2.projects, isEmpty);
        expect(page2.cursor.startIndex, 30);
        expect(page2.cursor.nextIndex, 60);
      },
    );

    test(
      'ETag registry skips unchanged static catalogs and emits invalidation op',
      () {
        final log = CatalogSyncLog(nowMs: () => 1);
        log.invalidateStaticResource(StaticResourceKind.choices, 'm-v1');
        log.invalidateStaticResource(StaticResourceKind.botPersonas, 'bp-v1');
        log.invalidateStaticResource(StaticResourceKind.groupRules, 'gr-v1');
        log.invalidateStaticResource(StaticResourceKind.projectIcons, 'pi-v1');
        log.invalidateStaticResource(StaticResourceKind.extensions, 'ex-v1');

        // Same ETag returns null (no noisy op).
        expect(
          log.invalidateStaticResource(StaticResourceKind.choices, 'm-v1'),
          isNull,
        );

        final beforeSeq = log.catalogSeq;
        final invOp = log.invalidateStaticResource(
          StaticResourceKind.choices,
          'm-v2',
        );
        expect(invOp?.kind, CatalogOpKind.etagInvalidated);
        expect(invOp?.invalidatedEtagKey, 'models');

        final res = log.syncSince(
          clientEpoch: log.epoch,
          clientSeq: beforeSeq,
          clientEtags: {
            'choices': 'm-v1', // accepted via enum name too
            'bots_persona': 'bp-v1',
            'groups_rules': 'gr-v1',
            'project_icons': 'pi-v1',
            'extensions': 'ex-v1',
          },
        );
        expect(res.changedEtags, {'models': 'm-v2'});
      },
    );

    test('CatalogBoardSummary serializes optional sessionId with legacy compatibility', () {
      const legacyBoard = CatalogBoardSummary(
        boardKey: 'bd-legacy',
        title: 'Legacy',
        headSeq: 2,
        updatedAtMs: 100,
        active: false,
      );
      final legacyJson = legacyBoard.toJson();
      expect(legacyJson.containsKey('sessionId'), isFalse);

      final decodedLegacy = CatalogBoardSummary.fromJson({
        'boardKey': 'bd-legacy',
        'title': 'Legacy',
      });
      expect(decodedLegacy.sessionId, '');
      expect(decodedLegacy.active, isTrue);

      const modernBoard = CatalogBoardSummary(
        boardKey: 'bd-modern',
        sessionId: 'sess-coord-1',
        title: 'Modern',
        headSeq: 5,
        updatedAtMs: 250,
        active: true,
      );
      final modernJson = modernBoard.toJson();
      expect(modernJson['sessionId'], 'sess-coord-1');

      final decodedModern = CatalogBoardSummary.fromJson(modernJson);
      expect(decodedModern.boardKey, 'bd-modern');
      expect(decodedModern.sessionId, 'sess-coord-1');
      expect(decodedModern.title, 'Modern');
      expect(decodedModern.headSeq, 5);
      expect(decodedModern.updatedAtMs, 250);
      expect(decodedModern.active, isTrue);

      final log = CatalogSyncLog(nowMs: () => 500);
      log.upsertBoard(modernBoard);
      final restored = CatalogSyncLog.fromSnapshot(
        jsonDecode(jsonEncode(log.exportSnapshot())) as Map<String, Object?>,
        nowMs: () => 600,
      );
      expect(restored.boards['bd-modern']?.sessionId, 'sess-coord-1');
    });
  });

  group('SessionSyncEngine & AdaptiveDeltaCoalescer', () {
    test('seals immutable chunks with opaque 32B hashes and reuses cached chunks at 0 bytes', () {
      var hashCounter = 1;
      final engine = SessionSyncEngine(
        sessionId: 'sess-1',
        chunkSize: 20,
        sealOnTurnBoundary: false,
        chunkHashGenerator: (_) => _opaqueHash(hashCounter++),
        nowMs: () => 1000,
      );

      // Append 45 finalized items -> 2 sealed chunks (1..20, 21..40) + 5 tail (41..45).
      for (var i = 1; i <= 45; i++) {
        engine.appendItem(
          ChatItemRecord(
            itemId: 'item-$i',
            seq: i,
            turnId: 'turn-${(i - 1) ~/ 5}',
            role: i.isOdd ? SyncChatRole.user : SyncChatRole.assistant,
            fields: {'text': 'message $i'},
          ),
        );
      }

      expect(engine.sealedChunks, hasLength(2));
      expect(engine.tailItems, hasLength(5));
      expect(
        engine.sealedChunks[0].meta.chunkHash,
        hasLength(kChunkHashLength),
      );
      expect(engine.sealedChunks[0].meta.startSeq, 1);
      expect(engine.sealedChunks[0].meta.endSeq, 20);
      expect(engine.sealedChunks[1].meta.startSeq, 21);
      expect(engine.sealedChunks[1].meta.endSeq, 40);

      // Client caches chunk 1 hash and has tailSeq = 42.
      final response = engine.syncSession(
        knownChunkHashes: [engine.sealedChunks[0].meta.chunkHash],
        tailSeq: 42,
      );

      expect(response.keptChunkHashes, hasLength(1));
      expect(
        bytesEqual(
          response.keptChunkHashes.single,
          engine.sealedChunks[0].meta.chunkHash,
        ),
        isTrue,
      );
      expect(response.missingChunks, hasLength(1));
      expect(
        response.missingChunks.single.meta.chunkId,
        engine.sealedChunks[1].meta.chunkId,
      );
      expect(response.tailItems.map((e) => e.itemId), [
        'item-43',
        'item-44',
        'item-45',
      ]);

      // Client holding both hashes and caught up to tail receives 0 chunks, 0 tail items.
      final hot = engine.syncSession(
        knownChunkHashes: [
          engine.sealedChunks[0].meta.chunkHash,
          engine.sealedChunks[1].meta.chunkHash,
        ],
        tailSeq: 45,
      );
      expect(hot.keptChunkHashes, hasLength(2));
      expect(hot.missingChunks, isEmpty);
      expect(hot.tailItems, isEmpty);

      // Mutating a sealed item throws loudly.
      expect(
        () => engine.appendTextDeltaString(
          itemId: 'item-1',
          fieldPath: 'text',
          text: 'nope',
        ),
        throwsStateError,
      );
    });

    test('seals on turn boundary and streams stable itemId deltas without index drift', () {
      var hashCounter = 10;
      final engine = SessionSyncEngine(
        sessionId: 'sess-2',
        chunkSize: 20,
        sealOnTurnBoundary: true,
        chunkHashGenerator: (_) => _opaqueHash(hashCounter++),
        nowMs: () => 2000,
      );

      engine.appendItem(
        ChatItemRecord(
          itemId: 'u1',
          seq: 1,
          turnId: 't1',
          role: SyncChatRole.user,
          fields: {'text': 'hi'},
        ),
      );
      engine.appendItem(
        ChatItemRecord(
          itemId: 'a1',
          seq: 2,
          turnId: 't1',
          role: SyncChatRole.assistant,
          mutableTail: true,
          fields: {'text': ''},
        ),
      );

      final d1 = engine.appendTextDeltaString(
        itemId: 'a1',
        fieldPath: ItemPatchField.text.fieldPath,
        text: 'Hel',
      );
      final d2 = engine.appendTextDeltaString(
        itemId: 'a1',
        fieldPath: ItemPatchField.text.fieldPath,
        text: 'lo!',
      );
      expect(d1.prevDeltaSeq, 0);
      expect(d1.deltaSeq, 1);
      expect(d2.prevDeltaSeq, 1);
      expect(d2.deltaSeq, 2);
      expect(engine.itemById('a1')?.fieldText('text'), 'Hello!');

      engine.finalizeItem('a1');
      // Starting turn t2 auto-seals turn t1 into an immutable chunk.
      final emitted = engine.appendItem(
        ChatItemRecord(
          itemId: 'u2',
          seq: 3,
          turnId: 't2',
          role: SyncChatRole.user,
          fields: {'text': 'next'},
        ),
      );

      expect(emitted.whereType<ChunkSealedEvent>(), hasLength(1));
      expect(engine.sealedChunks, hasLength(1));
      expect(engine.sealedChunks.single.items.map((e) => e.itemId), [
        'u1',
        'a1',
      ]);
      expect(engine.tailItems.map((e) => e.itemId), ['u2']);
    });

    test(
      'truncateAfter (Rewind/Edit) preserves all preceding sealed chunks',
      () {
        var hashCounter = 1;
        final engine = SessionSyncEngine(
          sessionId: 'sess-rewind',
          chunkSize: 5,
          sealOnTurnBoundary: false,
          chunkHashGenerator: (_) => _opaqueHash(hashCounter++),
          nowMs: () => 3000,
        );

        for (var i = 1; i <= 14; i++) {
          engine.appendItem(
            ChatItemRecord(itemId: 'm$i', seq: i, turnId: 't1'),
          );
        }
        // Chunks: [1..5], [6..10]; tail: [11..14]
        final hash1 = engine.sealedChunks[0].meta.chunkHash;
        final hash2 = engine.sealedChunks[1].meta.chunkHash;

        final trunc = engine.truncateAfter(12, afterTurnId: 't1');
        expect(trunc.afterSeq, 12);
        expect(trunc.removedItemIds, ['m13', 'm14']);
        expect(engine.sealedChunks, hasLength(2));
        expect(
          bytesEqual(engine.sealedChunks[0].meta.chunkHash, hash1),
          isTrue,
        );
        expect(
          bytesEqual(engine.sealedChunks[1].meta.chunkHash, hash2),
          isTrue,
        );
        expect(engine.tailItems.map((e) => e.itemId), ['m11', 'm12']);
        expect(engine.headSeq, 12);

        // Mid-chunk rewind preserves chunk 1 verbatim and trims only chunk 2 above afterSeq.
        final midTrunc = engine.truncateAfter(7);
        expect(midTrunc.keptChunks, hasLength(1));
        expect(
          bytesEqual(engine.sealedChunks[0].meta.chunkHash, hash1),
          isTrue,
        );
        expect(engine.tailItems.map((e) => e.itemId), ['m6', 'm7']);
      },
    );

    test(
      'AdaptiveDeltaCoalescer scales window by RTT and merges adjacent deltas',
      () {
        final coalescer = AdaptiveDeltaCoalescer();

        // LAN RTT -> 50ms window.
        expect(
          coalescer.windowForRtt(const Duration(milliseconds: 5)),
          const Duration(milliseconds: 50),
        );
        expect(
          coalescer.windowForRtt(const Duration(milliseconds: 50)),
          const Duration(milliseconds: 50),
        );

        // High-latency RTT (>300ms) -> 150-250ms window.
        final at350 = coalescer.windowForRtt(const Duration(milliseconds: 350));
        expect(at350.inMilliseconds, inInclusiveRange(150, 250));
        final at1000 = coalescer.windowForRtt(
          const Duration(milliseconds: 1000),
        );
        expect(at1000, const Duration(milliseconds: 250));

        coalescer.updateRtt(const Duration(milliseconds: 500));
        final winMs = coalescer.currentWindow.inMilliseconds;
        expect(winMs, inInclusiveRange(150, 250));

        ItemTextDelta mkDelta(int prev, int next, String text, int ts) =>
            ItemTextDelta(
              sessionId: 's1',
              epoch: 1,
              eventSeq: next,
              tsMs: ts,
              itemId: 'a1',
              seq: 2,
              fieldPath: 'text',
              prevDeltaSeq: prev,
              deltaSeq: next,
              bytes: utf8.encode(text),
            );

        // Three adjacent deltas within window buffer into one.
        expect(coalescer.add(mkDelta(0, 1, 'foo', 1000), nowMs: 1000), isEmpty);
        expect(coalescer.add(mkDelta(1, 2, ' ', 1020), nowMs: 1020), isEmpty);
        expect(coalescer.add(mkDelta(2, 3, 'bar', 1040), nowMs: 1040), isEmpty);
        expect(coalescer.flushIfDue(nowMs: 1080), isEmpty);

        final flushed = coalescer.flushIfDue(nowMs: 1000 + winMs);
        expect(flushed, hasLength(1));
        final merged = flushed.single as ItemTextDelta;
        expect(merged.prevDeltaSeq, 0);
        expect(merged.deltaSeq, 3);
        expect(merged.text, 'foo bar');

        // Causal boundary: non-delta op flushes pending delta before itself.
        expect(coalescer.add(mkDelta(3, 4, 'baz', 2000), nowMs: 2000), isEmpty);
        final ordered = coalescer.add(
          ItemPatch(
            sessionId: 's1',
            epoch: 1,
            eventSeq: 5,
            tsMs: 2005,
            item: ChatItemRecord(itemId: 'a1', seq: 2, turnId: 't1'),
            prevDeltaSeq: 4,
          ),
          nowMs: 2005,
        );
        expect(ordered, hasLength(2));
        expect(ordered[0], isA<ItemTextDelta>());
        expect(ordered[1], isA<ItemPatch>());
      },
    );
  });

  group('IdempotencyLedger & #520 Conflict Convergence', () {
    test('replays return original receipt without double execution and persist across restarts', () {
      final adapter = _InMemoryStorageAdapter();
      final ledger = JsonBackedIdempotencyLedger(adapter);

      var executions = 0;
      final first = ledger.execute(
        peerId: 'phone-a',
        clientOpId: '01950000-0000-7000-8000-000000000001',
        action: () {
          executions += 1;
          return OpReceipt(
            peerId: 'phone-a',
            clientOpId: '01950000-0000-7000-8000-000000000001',
            status: OpStatus.completed,
            serverSeq: 99,
            createdItemId: 'item-99',
            recordedAtMs: 5000,
          );
        },
      );
      expect(executions, 1);
      expect(first.deduplicated, isFalse);

      // Replaying the same clientOpId on the same peer returns original receipt.
      final replay = ledger.execute(
        peerId: 'phone-a',
        clientOpId: '01950000-0000-7000-8000-000000000001',
        action: () {
          executions += 1;
          throw StateError('must not re-execute');
        },
      );
      expect(executions, 1);
      expect(replay.deduplicated, isTrue);
      expect(replay.serverSeq, 99);
      expect(replay.createdItemId, 'item-99');

      // Different peer with same clientOpId is isolated.
      final otherPeer = ledger.execute(
        peerId: 'phone-b',
        clientOpId: '01950000-0000-7000-8000-000000000001',
        action: () {
          executions += 1;
          return OpReceipt(
            peerId: 'phone-b',
            clientOpId: '01950000-0000-7000-8000-000000000001',
            status: OpStatus.completed,
            serverSeq: 100,
            recordedAtMs: 5001,
          );
        },
      );
      expect(executions, 2);
      expect(otherPeer.serverSeq, 100);

      // Restarting ledger from storage adapter keeps idempotency intact.
      final restarted = JsonBackedIdempotencyLedger(adapter);
      final postRestart = restarted.execute(
        peerId: 'phone-a',
        clientOpId: '01950000-0000-7000-8000-000000000001',
        action: () => throw StateError('must not re-execute after restart'),
      );
      expect(postRestart.deduplicated, isTrue);
      expect(postRestart.serverSeq, 99);
    });

    test(
      'InteractionArbiter enforces First-Writer-Wins and broadcasts once',
      () {
        final broadcasts = <InteractionResolution>[];
        final arbiter = InteractionArbiter(
          onResolved: broadcasts.add,
          nowMs: () => 9000,
        );

        arbiter.registerPending('ix-42', sessionId: 'sess-1');
        final win = arbiter.resolve(
          interactionId: 'ix-42',
          peerId: 'phone-a',
          chosenOptionId: 'allow',
        );
        final late = arbiter.resolve(
          interactionId: 'ix-42',
          peerId: 'phone-b',
          chosenOptionId: 'deny',
          approved: false,
        );

        expect(win.wonRace, isTrue);
        expect(win.alreadyResolved, isFalse);
        expect(win.status, InteractionStatus.resolved);
        expect(win.chosenOptionId, 'allow');

        expect(late.wonRace, isFalse);
        expect(late.alreadyResolved, isTrue);
        expect(late.resolvedByPeerId, 'phone-a');
        expect(late.chosenOptionId, 'allow');
        expect(late.approved, isTrue);

        expect(broadcasts, hasLength(1));
      },
    );

    test('ConfigCas guards optimistic expected_rev updates', () {
      final cas = ConfigCas<String>();
      cas.seed('s1', 'model-a', rev: 3);

      final stale = cas.compareAndSet(
        key: 's1',
        expectedRev: 2,
        updater: (_) => throw StateError('should not run on conflict'),
      );
      expect(stale.ok, isFalse);
      expect(stale.conflict, isTrue);
      expect(stale.currentRev, 3);
      expect(stale.value, 'model-a');

      final ok = cas.compareAndSet(
        key: 's1',
        expectedRev: 3,
        updater: (_) => 'model-b',
      );
      expect(ok.ok, isTrue);
      expect(ok.conflict, isFalse);
      expect(ok.currentRev, 4);
      expect(ok.value, 'model-b');
    });

    test('ReadWatermarkTracker converges bidirectionally via max(seq)', () {
      final updates = <ReadWatermarkUpdate>[];
      final tracker = ReadWatermarkTracker(
        onChanged: updates.add,
        nowMs: () => 1234,
      );

      expect(
        tracker
            .advance(
              scope: SyncStreamScope.session,
              streamId: 's1',
              seq: 10,
              peerId: 'phone-a',
            )
            ?.seq,
        10,
      );
      // Lower or equal watermark is ignored.
      expect(
        tracker.advance(
          scope: SyncStreamScope.session,
          streamId: 's1',
          seq: 7,
          peerId: 'phone-b',
        ),
        isNull,
      );
      expect(
        tracker.advance(
          scope: SyncStreamScope.session,
          streamId: 's1',
          seq: 10,
          peerId: 'phone-b',
        ),
        isNull,
      );
      // Higher watermark wins and broadcasts.
      expect(
        tracker
            .advance(
              scope: SyncStreamScope.session,
              streamId: 's1',
              seq: 15,
              peerId: 'phone-b',
            )
            ?.seq,
        15,
      );

      expect(tracker.current(SyncStreamScope.session, 's1'), 15);
      expect(updates, hasLength(2));
    });
  });

  group('#1785 Orchestrator Board & Host-Shared SyncHub', () {
    test(
      'supports since_seq event catch-up and ephemeral non-persisted presence',
      () {
        final board = OrchestratorBoardStream(
          boardKey: 'b-main',
          nowMs: () => 100,
        );
        board.appendEvent(
          type: OrchestratorEventType.title,
          payload: {'title': 'Wave 2'},
        );
        board.appendEvent(
          type: OrchestratorEventType.spawn,
          payload: {'name': 'worker-a'},
        );
        board.appendEvent(
          type: OrchestratorEventType.post,
          payload: {'from': 'worker-a', 'text': 'started'},
        );

        final headBeforePresence = board.headSeq;
        board.updatePresence(
          const MemberPresence(
            boardKey: 'b-main',
            memberName: 'worker-a',
            status: OrchestratorLiveStatus.working,
            activeTool: 'run_command',
            updatedAtMs: 150,
          ),
        );
        // Presence never advances seq or enters the durable event log.
        expect(board.headSeq, headBeforePresence);
        expect(board.retainedEventCount, 3);

        final delta = board.eventsSince(1, includePresence: true);
        expect(delta.fromSeq, 1);
        expect(delta.toSeq, 3);
        expect(delta.events.map((e) => e.seq), [2, 3]);
        expect(delta.presence.single.memberName, 'worker-a');
        expect(delta.presence.single.activeTool, 'run_command');
      },
    );

    test(
      'O(1) encodes once and fans out identical buffer to K active peers',
      () {
        var encodeCount = 0;
        final hub = SyncHub(
          encoder: (payload) {
            encodeCount += 1;
            return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
          },
          nowMs: () => 1000,
        );

        const peerCount = 10;
        final received = <String, List<SyncEnvelopePacket>>{};
        for (var i = 0; i < peerCount; i++) {
          final peerId = 'peer-$i';
          received[peerId] = [];
          hub.registerPeer(peerId, (id, packet) => received[id]!.add(packet));
          hub.subscribe(
            peerId: peerId,
            streamId: kCatalogStreamId,
            streamKind: SyncStreamKind.catalog,
          );
        }

        final op = hub.catalog.upsertSession(
          const CatalogSessionSummary(
            id: 's-fanout',
            title: 'Shared update',
            updatedAtMs: 1000,
          ),
        );
        hub.publishCatalogOp(op);

        expect(encodeCount, 1);
        expect(hub.stats.encodeCalls, 1);
        expect(hub.stats.deliveryCalls, peerCount);

        // Every recipient shares the exact same Uint8List instance (zero-copy).
        final canonical = received['peer-0']!.single.encodedBytes;
        for (var i = 1; i < peerCount; i++) {
          expect(
            identical(received['peer-$i']!.single.encodedBytes, canonical),
            isTrue,
          );
        }
      },
    );

    test(
      'appendAndPublishBoardEvent preserves existing sessionId in catalog',
      () {
        final hub = SyncHub(nowMs: () => 3000);
        hub.catalog.upsertBoard(
          const CatalogBoardSummary(
            boardKey: 'bd-sid',
            sessionId: 'sess-coord-9',
            title: 'Initial',
            headSeq: 1,
            updatedAtMs: 2900,
          ),
        );

        hub.appendAndPublishBoardEvent(
          boardKey: 'bd-sid',
          type: OrchestratorEventType.title,
          payload: {'title': 'Renamed'},
        );
        expect(hub.catalog.boards['bd-sid']?.sessionId, 'sess-coord-9');
        expect(hub.catalog.boards['bd-sid']?.title, 'Renamed');
        expect(hub.catalog.boards['bd-sid']?.active, isTrue);

        hub.appendAndPublishBoardEvent(
          boardKey: 'bd-sid',
          type: OrchestratorEventType.post,
          payload: {'from': 'worker', 'text': 'hello'},
        );
        expect(hub.catalog.boards['bd-sid']?.sessionId, 'sess-coord-9');
        expect(hub.catalog.boards['bd-sid']?.title, 'Renamed');

        hub.appendAndPublishBoardEvent(
          boardKey: 'bd-sid',
          type: OrchestratorEventType.close,
        );
        expect(hub.catalog.boards['bd-sid']?.sessionId, 'sess-coord-9');
        expect(hub.catalog.boards['bd-sid']?.active, isFalse);

        // Unknown board without a prior catalog entry defaults to empty string.
        hub.appendAndPublishBoardEvent(
          boardKey: 'bd-new',
          type: OrchestratorEventType.post,
          payload: {'text': 'first'},
        );
        expect(hub.catalog.boards['bd-new']?.sessionId, '');
      },
    );

    test('silences away peers, ignores ephemeral presence, and sends one catch-up on resume', () {
      final hub = SyncHub(nowMs: () => 2000);
      final livePackets = <SyncEnvelopePacket>[];
      final awayPackets = <SyncEnvelopePacket>[];

      hub.registerPeer('live', (_, p) => livePackets.add(p));
      hub.registerPeer('away-peer', (_, p) => awayPackets.add(p));

      hub.subscribe(
        peerId: 'live',
        streamId: 'bd-1',
        streamKind: SyncStreamKind.board,
      );
      hub.subscribe(
        peerId: 'away-peer',
        streamId: 'bd-1',
        streamKind: SyncStreamKind.board,
      );

      // Event 1 reaches both.
      hub.appendAndPublishBoardEvent(
        boardKey: 'bd-1',
        type: OrchestratorEventType.title,
        payload: {'title': 'Launch'},
      );
      expect(livePackets, hasLength(1));
      expect(awayPackets, hasLength(1));

      // Peer goes away; receives neither events nor ephemeral presence.
      hub.setPeerAway('away-peer', away: true);
      hub.appendAndPublishBoardEvent(
        boardKey: 'bd-1',
        type: OrchestratorEventType.post,
        payload: {'from': 'a', 'text': 'msg 2'},
      );
      hub.appendAndPublishBoardEvent(
        boardKey: 'bd-1',
        type: OrchestratorEventType.post,
        payload: {'from': 'b', 'text': 'msg 3'},
      );
      hub.publishPresence(
        const MemberPresence(
          boardKey: 'bd-1',
          memberName: 'a',
          status: OrchestratorLiveStatus.working,
          updatedAtMs: 2100,
        ),
      );

      expect(livePackets, hasLength(4)); // 3 board events + 1 presence
      expect(awayPackets, hasLength(1)); // silenced while away
      final awaySub = hub.subscriptionOf('away-peer', 'bd-1')!;
      expect(awaySub.isDirty, isTrue);
      expect(awaySub.dirtyCount, 2); // ephemeral presence NOT counted!

      // Resuming delivers a single consolidated incremental catch-up (seq 2..3).
      hub.setPeerAway('away-peer', away: false);
      expect(awayPackets, hasLength(2));
      final catchUp = awayPackets.last;
      expect(catchUp.fromSeq, 1);
      expect(catchUp.toSeq, 3);
      final decoded =
          jsonDecode(utf8.decode(catchUp.encodedBytes)) as Map<String, Object?>;
      expect((decoded['events'] as List<Object?>), hasLength(2));
      expect(awaySub.isDirty, isFalse);
      expect(awaySub.ackedSeq, 3);
    });
  });

  group('Double-Blind Review Regression Suite (H1-H5, M1-M6)', () {
    test('[H1] executeAsync coalesces concurrent calls, cleans failure, validates identity, and evicts oldest', () async {
      final adapter = _InMemoryStorageAdapter();
      var clock = 100;
      final ledger = JsonBackedIdempotencyLedger(
        adapter,
        maxEntries: 3,
        nowMs: () => ++clock,
      );

      final gate = Completer<OpReceipt>();
      var calls = 0;

      final f1 = ledger.executeAsync(
        peerId: 'p1',
        clientOpId: 'op-async',
        action: () {
          calls += 1;
          return gate.future;
        },
      );
      // Concurrent caller arrives while op-async is inProgress.
      final f2 = ledger.executeAsync(
        peerId: 'p1',
        clientOpId: 'op-async',
        action: () {
          calls += 1;
          throw StateError('must coalesce onto first execution');
        },
      );

      expect(ledger.lookup('p1', 'op-async')?.status, OpStatus.inProgress);
      expect(ledger.inFlightCount, 1);

      gate.complete(
        OpReceipt(
          peerId: 'p1',
          clientOpId: 'op-async',
          status: OpStatus.completed,
          serverSeq: 7,
          recordedAtMs: 200,
        ),
      );
      final results = await Future.wait([f1, f2]);
      expect(calls, 1);
      expect(results[0].deduplicated, isFalse);
      expect(results[1].deduplicated, isTrue);
      expect(results[1].serverSeq, 7);
      expect(ledger.inFlightCount, 0);

      // Failure clears inProgress placeholder so a subsequent retry succeeds.
      await expectLater(
        ledger.executeAsync(
          peerId: 'p1',
          clientOpId: 'op-fail',
          action: () async => throw StateError('boom'),
        ),
        throwsStateError,
      );
      expect(ledger.lookup('p1', 'op-fail'), isNull);
      final recovered = await ledger.executeAsync(
        peerId: 'p1',
        clientOpId: 'op-fail',
        action: () async => OpReceipt(
          peerId: 'p1',
          clientOpId: 'op-fail',
          status: OpStatus.completed,
          serverSeq: 8,
          recordedAtMs: 201,
        ),
      );
      expect(recovered.serverSeq, 8);

      // Identity mismatch rejected cleanly.
      expect(
        () => ledger.execute(
          peerId: 'p1',
          clientOpId: 'op-mismatch',
          action: () => OpReceipt(
            peerId: 'wrong-peer',
            clientOpId: 'op-mismatch',
            status: OpStatus.completed,
            serverSeq: 9,
            recordedAtMs: 202,
          ),
        ),
        throwsArgumentError,
      );
      expect(ledger.lookup('p1', 'op-mismatch'), isNull);

      // Bounded maxEntries=3 evicts oldest terminal entry (op-async) from memory & storage.
      ledger.record(
        OpReceipt(
          peerId: 'p1',
          clientOpId: 'op-3',
          status: OpStatus.completed,
          serverSeq: 10,
          recordedAtMs: 203,
        ),
      );
      ledger.record(
        OpReceipt(
          peerId: 'p1',
          clientOpId: 'op-4',
          status: OpStatus.completed,
          serverSeq: 11,
          recordedAtMs: 204,
        ),
      );
      expect(ledger.length, 3);
      expect(ledger.lookup('p1', 'op-async'), isNull);
      expect(
        adapter.deletedKeys,
        contains(idempotencyCompositeKey('p1', 'op-async')),
      );
    });

    test('[H2] InteractionArbiter removes pending metadata, bounds maxResolved, and supports pruning', () {
      var ts = 1000;
      final arbiter = InteractionArbiter(maxResolved: 3, nowMs: () => ++ts);

      arbiter.registerPending('i1', sessionId: 's1');
      arbiter.registerPending('i2', sessionId: 's1');
      arbiter.registerPending('i3', sessionId: 's1');
      arbiter.registerPending('i4', sessionId: 's1');
      expect(arbiter.pendingCount, 4);

      arbiter.resolve(interactionId: 'i1', peerId: 'a', chosenOptionId: 'ok');
      expect(arbiter.pendingCount, 3);
      arbiter.expire('i2');
      expect(arbiter.pendingCount, 2);
      arbiter.cancel('i3');
      expect(arbiter.pendingCount, 1);
      expect(arbiter.resolvedCount, 3);

      // 4th terminal evicts oldest (i1).
      arbiter.resolve(interactionId: 'i4', peerId: 'b', chosenOptionId: 'ok');
      expect(arbiter.pendingCount, 0);
      expect(arbiter.resolvedCount, 3);
      expect(arbiter.resolutionFor('i1'), isNull);
      expect(arbiter.resolutionFor('i4')?.status, InteractionStatus.resolved);

      // Explicit forget & prune & clear.
      expect(arbiter.forget('i2'), isTrue);
      expect(arbiter.pruneResolvedBefore(1004), 1); // drops i3 (ts=1003)
      expect(arbiter.resolvedCount, 1);
      arbiter.clear();
      expect(arbiter.resolvedCount, 0);
    });

    test('[H3] syncSession never drops finalized streaming tail items or split-chunk rewind items', () {
      var hashCounter = 1;
      final engine = SessionSyncEngine(
        sessionId: 'sess-h3',
        chunkSize: 5,
        sealOnTurnBoundary: false,
        chunkHashGenerator: (_) => _opaqueHash(hashCounter++),
        nowMs: () => 1000,
      );

      // Scenario A: streaming item finalized while still in tail.
      engine.appendItem(
        ChatItemRecord(
          itemId: 'a1',
          seq: 1,
          turnId: 't1',
          mutableTail: true,
          fields: {'text': 'part1'},
        ),
      );
      final snap1 = engine.syncSession(knownChunkHashes: const [], tailSeq: 0);
      engine.appendTextDeltaString(
        itemId: 'a1',
        fieldPath: 'text',
        text: '+part2',
      );
      engine.finalizeItem('a1');

      // Reconnect passing knownTailRev -> gets finalized a1 despite seq <= tailSeq!
      final afterFinalize = engine.syncSession(
        knownChunkHashes: const [],
        tailSeq: 1,
        knownTailRev: snap1.tailRev,
      );
      expect(afterFinalize.tailItems.map((e) => e.itemId), ['a1']);
      expect(afterFinalize.tailItems.single.mutableTail, isFalse);
      expect(afterFinalize.tailItems.single.fieldText('text'), 'part1+part2');

      // Legacy caller without knownTailRev also receives mutated finalized tail item.
      final afterFinalizeLegacy = engine.syncSession(
        knownChunkHashes: const [],
        tailSeq: 1,
      );
      expect(afterFinalizeLegacy.tailItems.map((e) => e.itemId), ['a1']);

      // Scenario B: Rewind splits a sealed chunk, client reconnects with old hash & old tailSeq.
      for (var i = 2; i <= 14; i++) {
        engine.appendItem(ChatItemRecord(itemId: 'm$i', seq: i, turnId: 't1'));
      }
      // Chunks: [1..5] (hash1), [6..10] (hash2); tail: [11..14]
      final hash1 = engine.sealedChunks[0].meta.chunkHash;
      final hash2 = engine.sealedChunks[1].meta.chunkHash;
      final beforeRewind = engine.syncSession(
        knownChunkHashes: [hash1, hash2],
        tailSeq: 14,
      );

      final trunc = engine.truncateAfter(7);
      // removedItemIds strictly ascending across split chunk (8..10) + tail (11..14).
      expect(trunc.removedItemIds, [
        'm8',
        'm9',
        'm10',
        'm11',
        'm12',
        'm13',
        'm14',
      ]);

      final afterRewind = engine.syncSession(
        knownChunkHashes: [hash1, hash2],
        tailSeq: 14,
        knownTailRev: beforeRewind.tailRev,
      );
      expect(afterRewind.resetTail, isTrue);
      expect(afterRewind.keptChunkHashes, hasLength(1));
      expect(bytesEqual(afterRewind.keptChunkHashes.single, hash1), isTrue);
      expect(afterRewind.tailItems.map((e) => e.itemId), ['m6', 'm7']);

      // Even if new items push headSeq past old tailSeq=14, stale hash2 still forces resetTail.
      for (var i = 8; i <= 10; i++) {
        engine.appendItem(
          ChatItemRecord(
            itemId: 'new-$i',
            seq: i,
            turnId: 't2',
            mutableTail: true,
          ),
        );
      }
      final afterRegrow = engine.syncSession(
        knownChunkHashes: [hash1, hash2],
        tailSeq: 10,
      );
      expect(afterRegrow.resetTail, isTrue);
      expect(afterRegrow.tailItems.map((e) => e.itemId), [
        'm6',
        'm7',
        'new-8',
        'new-9',
        'new-10',
      ]);

      // Bogus hash alone without truncation does not trigger resetTail.
      final fresh = SessionSyncEngine(sessionId: 'sess-bogus', chunkSize: 5);
      fresh.appendItem(ChatItemRecord(itemId: 'x1', seq: 1, turnId: 't1'));
      final bogusRes = fresh.syncSession(
        knownChunkHashes: [_opaqueHash(99)],
        tailSeq: 1,
      );
      expect(bogusRes.resetTail, isFalse);
      expect(bogusRes.tailItems, isEmpty);
    });

    test('[H3/M1/M2] truncateAfter(0), patchItem auto-seal, chunkSize cap per turn, and seq monotonicity', () {
      var hashCounter = 1;
      final engine = SessionSyncEngine(
        sessionId: 'sess-m2',
        chunkSize: 3,
        sealOnTurnBoundary: true,
        chunkHashGenerator: (_) => _opaqueHash(hashCounter++),
        nowMs: () => 100,
      );

      // Non-monotonic explicit seq rejected.
      engine.appendItem(
        ChatItemRecord(itemId: 'a', seq: 1, turnId: 't1', mutableTail: true),
      );
      expect(
        () => engine.appendItem(
          ChatItemRecord(itemId: 'b', seq: 1, turnId: 't1'),
        ),
        throwsArgumentError,
      );

      // patchItem finalizing triggers auto-seal once turn boundary follows.
      engine.appendItem(
        ChatItemRecord(itemId: 'b', seq: 2, turnId: 't1', mutableTail: true),
      );
      engine.appendItem(
        ChatItemRecord(itemId: 'c', seq: 3, turnId: 't1', mutableTail: true),
      );
      engine.appendItem(
        ChatItemRecord(itemId: 'd', seq: 4, turnId: 't1', mutableTail: true),
      );
      engine.patchItem(ChatItemRecord(itemId: 'a', seq: 1, turnId: 't1'));
      engine.patchItem(ChatItemRecord(itemId: 'b', seq: 2, turnId: 't1'));
      engine.patchItem(ChatItemRecord(itemId: 'c', seq: 3, turnId: 't1'));
      // First 3 finalized items seal immediately at chunkSize=3 (never exceed 3).
      expect(engine.sealedChunks, hasLength(1));
      expect(engine.sealedChunks.single.items.length, 3);
      engine.patchItem(ChatItemRecord(itemId: 'd', seq: 4, turnId: 't1'));
      // New turn seals remaining finalized item 'd' of turn t1 separately.
      engine.appendItem(ChatItemRecord(itemId: 'e', seq: 5, turnId: 't2'));
      expect(engine.sealedChunks, hasLength(2));
      expect(engine.sealedChunks[1].items.map((e) => e.itemId), ['d']);

      // truncateAfter(0) clears all chunks and tail in ascending order.
      final zeroTrunc = engine.truncateAfter(0);
      expect(zeroTrunc.removedItemIds, ['a', 'b', 'c', 'd', 'e']);
      expect(engine.sealedChunks, isEmpty);
      expect(engine.tailItems, isEmpty);
      expect(engine.headSeq, 0);
    });

    test('[H4] OrchestratorBoardStream detects ring overflow, negative seq, and seq > headSeq', () {
      final board = OrchestratorBoardStream(
        boardKey: 'bd-ring',
        maxEvents: 5,
        nowMs: () => 1,
      );
      for (var i = 1; i <= 10; i++) {
        board.appendEvent(type: OrchestratorEventType.post, payload: {'n': i});
      }
      expect(board.oldestRetainedSeq, 6);
      expect(board.eventsSince(3).truncated, isTrue);
      expect(board.eventsSince(3).needsResync, isTrue);
      expect(board.eventsSince(5).truncated, isFalse);
      expect(board.eventsSince(5).events.map((e) => e.seq), [6, 7, 8, 9, 10]);
      expect(board.eventsSince(-1).truncated, isTrue);
      expect(board.eventsSince(99).truncated, isTrue);
    });

    test('[H4] SyncHub loops catch-up past 256 ops, handles epoch reset while away, isolates sink errors, and cleans buckets', () {
      final sinkErrors = <String>[];
      final hub = SyncHub(
        catchUpBatchLimit: 100,
        onSinkError: (peerId, _, _) => sinkErrors.add(peerId),
        nowMs: () => 500,
      );

      final received = <SyncEnvelopePacket>[];
      hub.registerPeer('p-away', (_, p) => received.add(p), away: true);
      hub.registerPeer('p-bad', (_, _) => throw StateError('broken pipe'));
      hub.registerPeer('p-good', (_, _) {});

      // Composite key allows same streamId across different streamKinds.
      hub.subscribe(
        peerId: 'p-away',
        streamId: 'shared',
        streamKind: SyncStreamKind.board,
      );
      hub.subscribe(
        peerId: 'p-away',
        streamId: 'shared',
        streamKind: SyncStreamKind.session,
      );
      hub.subscribe(
        peerId: 'p-away',
        streamId: kCatalogStreamId,
        streamKind: SyncStreamKind.catalog,
      );
      hub.subscribe(
        peerId: 'p-bad',
        streamId: 'shared',
        streamKind: SyncStreamKind.board,
      );
      hub.subscribe(
        peerId: 'p-good',
        streamId: 'shared',
        streamKind: SyncStreamKind.board,
      );

      // Push 260 board events while p-away is away (triggers 3 catch-up batches of <=100).
      for (var i = 1; i <= 260; i++) {
        hub.appendAndPublishBoardEvent(
          boardKey: 'shared',
          type: OrchestratorEventType.post,
          payload: {'i': i},
        );
      }
      // Bad peer sink errors are isolated without stopping p-good.
      expect(sinkErrors, isNotEmpty);
      expect(hub.stats.sinkErrors, greaterThan(0));
      expect(
        hub
            .subscriptionOf(
              'p-good',
              'shared',
              streamKind: SyncStreamKind.board,
            )
            ?.ackedSeq,
        260,
      );

      // Unregistered peer setPeerAway is a no-op.
      hub.setPeerAway('ghost', away: true);
      expect(hub.stats.awayPeers, 1);

      // Resume triggers looped multi-batch catch-up covering ALL 260 board events (zero drop).
      hub.setPeerAway('p-away', away: false);
      final boardCatchUp = received
          .where((p) => p.streamKind == SyncStreamKind.board)
          .toList();
      expect(boardCatchUp, hasLength(3));
      final recoveredEvents = <int>[];
      for (final pkt in boardCatchUp) {
        final json =
            jsonDecode(utf8.decode(pkt.encodedBytes)) as Map<String, Object?>;
        for (final ev in json['events'] as List<Object?>) {
          recoveredEvents.add((ev as Map<String, Object?>)['seq'] as int);
        }
      }
      expect(recoveredEvents, List.generate(260, (i) => i + 1));
      final boardSub = hub.subscriptionOf(
        'p-away',
        'shared',
        streamKind: SyncStreamKind.board,
      )!;
      expect(boardSub.isDirty, isFalse);
      expect(boardSub.ackedSeq, 260);

      // Reset board + catalog while away -> epoch mismatch detected & ackedSeq reset.
      received.clear();
      hub.setPeerAway('p-away', away: true);
      hub.boardStream('shared').reset();
      hub.appendAndPublishBoardEvent(
        boardKey: 'shared',
        type: OrchestratorEventType.title,
        payload: {'title': 'After reset'},
      );
      hub.catalog.reset();
      hub.catalog.upsertSession(
        const CatalogSessionSummary(
          id: 'new-s',
          title: 'Fresh',
          updatedAtMs: 999,
        ),
      );
      hub.registerPeer('p-away', (_, p) => received.add(p), away: false);

      expect(boardSub.ackedEpoch, 2);
      expect(boardSub.ackedSeq, 1);
      final catSub = hub.subscriptionOf(
        'p-away',
        kCatalogStreamId,
        streamKind: SyncStreamKind.catalog,
      )!;
      expect(catSub.ackedEpoch, 2);
      expect(catSub.ackedSeq, 1);
      final resetKinds = received
          .map(
            (p) =>
                (jsonDecode(utf8.decode(p.encodedBytes))
                    as Map<String, Object?>)['kind'],
          )
          .toSet();
      expect(
        resetKinds,
        containsAll(['board_resync', 'catalog_sliding_window']),
      );

      // Cleanup prunes empty inner buckets.
      hub.unsubscribe('p-away', 'shared', streamKind: SyncStreamKind.session);
      hub.unregisterPeer('p-away');
      hub.unregisterPeer('p-bad');
      hub.unregisterPeer('p-good');
      expect(hub.stats.streamBucketCount, 0);
      expect(hub.removeSession('shared'), isFalse);
      expect(hub.removeBoard('shared'), isTrue);
    });

    test('[H5/M3/M4] keyset Sliding Sync stability, ETag clear/stale payload, readWatermark dedup, and ring trim', () {
      final log = CatalogSyncLog(maxRingSize: 3, nowMs: () => 1);
      for (var i = 1; i <= 6; i++) {
        log.upsertSession(
          CatalogSessionSummary(id: 's$i', title: 'S$i', updatedAtMs: 100 - i),
        );
      }

      // Page 1 returns s1, s2.
      final p1 = log.buildSlidingWindow(windowSize: 2);
      expect(p1.sessions.map((e) => e.id), ['s1', 's2']);

      // Insert a higher-priority running session and delete s1 before page 2!
      log.upsertSession(
        const CatalogSessionSummary(
          id: 'hot',
          title: 'Hot',
          updatedAtMs: 500,
          status: CatalogSessionStatus.running,
        ),
      );
      log.removeSession('s1');

      // Keyset cursor continues cleanly at s3, s4 (no duplicate s2, no skipped s3!).
      final p2 = log.buildSlidingWindow(
        windowSize: 2,
        afterPosition: p1.cursor.afterPosition,
        knownEpoch: p1.cursor.epoch,
      );
      expect(p2.sessions.map((e) => e.id), ['s3', 's4']);

      // clientSeq > catalogSeq falls back to Sliding Sync.
      expect(
        log.syncSince(clientEpoch: log.epoch, clientSeq: log.catalogSeq + 50),
        isA<CatalogSlidingWindowResult>(),
      );

      // Snapshot with oversized ring trims to maxRingSize.
      final snap = log.exportSnapshot();
      snap['ring'] = <Object?>[
        ...(snap['ring'] as List<Object?>),
        for (var i = 0; i < 5; i++)
          CatalogOp(
            catalogSeq: 100 + i,
            tsMs: 1,
            kind: CatalogOpKind.projectRemove,
            removeId: 'x$i',
          ).toJson(),
      ];
      final restored = CatalogSyncLog.fromSnapshot(snap);
      expect(restored.ringLength, 3);

      // StaticEtagRegistry clears stale payload and reports empty-ETag invalidation.
      final reg = StaticEtagRegistry();
      reg.updateKind(StaticResourceKind.choices, 'v1', payload: ['m1']);
      expect(reg.payloadFor(StaticResourceKind.choices), ['m1']);
      reg.updateKind(StaticResourceKind.choices, 'v2');
      expect(reg.payloadFor(StaticResourceKind.choices), isNull);
      reg.updateKind(StaticResourceKind.choices, '');
      expect(reg.diff({'models': 'v2'}), {'models': ''});

      // recordReadWatermark deduplicates monotonically across all scopes & unknown IDs.
      expect(
        log.recordReadWatermark(
          scope: SyncStreamScope.board,
          streamId: 'b1',
          watermarkSeq: 5,
        ),
        isNotNull,
      );
      expect(
        log.recordReadWatermark(
          scope: SyncStreamScope.board,
          streamId: 'b1',
          watermarkSeq: 5,
        ),
        isNull,
      );
      expect(
        log.recordReadWatermark(
          scope: SyncStreamScope.board,
          streamId: 'b1',
          watermarkSeq: 3,
        ),
        isNull,
      );
      expect(
        log.recordReadWatermark(
          scope: SyncStreamScope.session,
          streamId: 'unknown',
          watermarkSeq: 10,
        ),
        isNotNull,
      );
      expect(
        log.recordReadWatermark(
          scope: SyncStreamScope.session,
          streamId: 'unknown',
          watermarkSeq: 9,
        ),
        isNull,
      );
    });

    test('[M5/M6] AdaptiveDeltaCoalescer rejects invalid window config and flushes on item/field/seq breaks', () {
      expect(
        () => AdaptiveDeltaCoalescer(
          lanWindow: const Duration(milliseconds: 300),
          highLatencyRttThreshold: const Duration(milliseconds: 300),
        ),
        throwsA(isA<AssertionError>()),
      );

      final coalescer = AdaptiveDeltaCoalescer(
        initialRtt: const Duration(milliseconds: 500),
      );
      ItemTextDelta mk(
        String itemId,
        String field,
        int prev,
        int next,
        String text,
      ) => ItemTextDelta(
        sessionId: 's1',
        epoch: 1,
        eventSeq: next,
        tsMs: 1000,
        itemId: itemId,
        seq: 1,
        fieldPath: field,
        prevDeltaSeq: prev,
        deltaSeq: next,
        bytes: utf8.encode(text),
      );

      // Different itemId flushes prior pending delta immediately.
      expect(
        coalescer.add(mk('a1', 'text', 0, 1, 'one'), nowMs: 1000),
        isEmpty,
      );
      final flushedItem = coalescer.add(
        mk('a2', 'text', 0, 1, 'two'),
        nowMs: 1010,
      );
      expect((flushedItem.single as ItemTextDelta).itemId, 'a1');

      // Different fieldPath flushes prior pending delta immediately.
      final flushedField = coalescer.add(
        mk('a2', 'thinking', 1, 2, 'hmm'),
        nowMs: 1020,
      );
      expect((flushedField.single as ItemTextDelta).fieldPath, 'text');

      // Non-contiguous deltaSeq flushes prior pending delta immediately.
      final flushedGap = coalescer.add(
        mk('a2', 'thinking', 5, 6, 'jump'),
        nowMs: 1030,
      );
      expect((flushedGap.single as ItemTextDelta).text, 'hmm');
      expect((coalescer.flush().single as ItemTextDelta).text, 'jump');
    });
  });
}
