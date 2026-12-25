import 'dart:io';

import 'package:baocode/orchestrator/orchestrator_board.dart';
import 'package:baocode/orchestrator/orchestrator_board_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatting & path helpers', () {
    test('formatOrchestratorShortModel strips provider and plugin prefixes', () {
      expect(formatOrchestratorShortModel(''), '');
      expect(formatOrchestratorShortModel('  inherit '), '');
      expect(formatOrchestratorShortModel('claude-opus-4-6'), 'claude-opus-4-6');
      expect(
        formatOrchestratorShortModel('@relay/deepseek-v4.1-flash'),
        'deepseek-v4.1-flash',
      );
      expect(
        formatOrchestratorShortModel('@plugin:codex/gpt-5.4-codex'),
        'gpt-5.4-codex',
      );
      expect(
        formatOrchestratorShortModel('@plugin:antigravity/gemini-4-neon'),
        'gemini-4-neon',
      );
    });

    test('formatOrchestratorModelAndEffort combines model and effort cleanly', () {
      expect(formatOrchestratorModelAndEffort('', ''), '');
      expect(formatOrchestratorModelAndEffort('inherit', 'high'), 'High');
      expect(
        formatOrchestratorModelAndEffort('@plugin:codex/gpt-5.4', 'xhigh'),
        'gpt-5.4 · XHigh',
      );
      expect(
        formatOrchestratorModelAndEffort('claude-sonnet-4-6', ''),
        'claude-sonnet-4-6',
      );
    });

    test('canonicalOrchestratorAgentId & defaultOrchestratorAgentLabel', () {
      expect(canonicalOrchestratorAgentId(''), 'claude-code');
      expect(canonicalOrchestratorAgentId('Claude Code'), 'claude-code');
      expect(canonicalOrchestratorAgentId('CODEX'), 'codex');
      expect(canonicalOrchestratorAgentId('agy'), 'antigravity');
      expect(defaultOrchestratorAgentLabel('claude-code'), 'Claude Code');
      expect(defaultOrchestratorAgentLabel('codex'), 'Codex');
      expect(defaultOrchestratorAgentLabel('agy'), 'Antigravity');
    });

    test('normalizeOrchestratorScopePath & orchestratorPathsOverlap', () {
      expect(normalizeOrchestratorScopePath('./lib/foo/'), 'lib/foo');
      expect(normalizeOrchestratorScopePath(r'lib\foo\bar.dart'), 'lib/foo/bar.dart');
      expect(orchestratorPathsOverlap('lib/a.dart', 'lib/a.dart'), isTrue);
      expect(orchestratorPathsOverlap('lib/a/', 'lib/a/b.dart'), isTrue);
      expect(orchestratorPathsOverlap('lib/a/**', 'lib/a/sub/x.dart'), isTrue);
      expect(orchestratorPathsOverlap('lib/a/*.dart', 'lib/a/x.dart'), isTrue);
      expect(orchestratorPathsOverlap('lib/a.dart', 'lib/b.dart'), isFalse);
      expect(orchestratorPathsOverlap('lib/a/', 'lib/ab/'), isFalse);
    });
  });

  group('OrchestratorEvent JSONL codec', () {
    test('round-trips all event types and skips malformed lines', () {
      final ts = DateTime.utc(2026, 12, 25, 10, 0, 0);
      final events = [
        OrchestratorEvent(
          seq: 1,
          ts: ts,
          type: OrchestratorEventType.title,
          title: 'Auth Refactor',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: ts,
          type: OrchestratorEventType.spawn,
          name: '后端',
          sessionId: 's-be',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          worktreeBranch: 'orch/be',
          worktreePath: '/wt/be',
          filesOwned: const ['lib/auth/'],
          brief: 'Implement OAuth',
          from: orchestratorCoordinatorName,
        ),
        OrchestratorEvent(
          seq: 3,
          ts: ts,
          type: OrchestratorEventType.post,
          from: '后端',
          text: '@指挥官 [done] OAuth ready',
          mentions: const ['指挥官'],
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 4,
          ts: ts,
          type: OrchestratorEventType.model,
          name: '后端',
          sessionId: 's-be-2',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          effort: 'max',
          reason: 'rate_limit: 429',
        ),
        OrchestratorEvent(
          seq: 5,
          ts: ts,
          type: OrchestratorEventType.pause,
          name: '后端',
          reason: 'user requested',
        ),
        OrchestratorEvent(
          seq: 6,
          ts: ts,
          type: OrchestratorEventType.resume,
          name: '后端',
          text: 'focus on tests',
        ),
        OrchestratorEvent(
          seq: 7,
          ts: ts,
          type: OrchestratorEventType.merge,
          name: '后端',
          worktreeBranch: 'orch/be',
        ),
        OrchestratorEvent(
          seq: 8,
          ts: ts,
          type: OrchestratorEventType.kill,
          name: '后端',
          reason: 'done',
        ),
        OrchestratorEvent(
          seq: 9,
          ts: ts,
          type: OrchestratorEventType.close,
          from: orchestratorCoordinatorName,
          summary: 'All done',
        ),
      ];

      for (final event in events) {
        final line = event.toJsonLine();
        final decoded = OrchestratorEvent.tryParseJsonLine(line);
        expect(decoded, event);
      }

      expect(OrchestratorEvent.tryParseJsonLine(''), isNull);
      expect(OrchestratorEvent.tryParseJsonLine('{not valid json'), isNull);
      expect(OrchestratorEvent.tryParseJsonLine('{"type":"unknown"}'), isNull);
    });
  });

  group('OrchestratorMentions', () {
    test('parses exact, case-insensitive, CJK, shard prefixes, coordinator, and @all', () {
      const roster = ['前端', '后端', 'worker-1', 'worker-2', 'Review'];

      final direct = OrchestratorMentions.parse(
        '@review please check @前端 and @coordinator',
        roster,
      );
      expect(direct.isAll, isFalse);
      expect(direct.mentions, ['Review', '前端', orchestratorCoordinatorName]);

      final shards = OrchestratorMentions.parse('@worker sync now', roster);
      expect(shards.isAll, isFalse);
      expect(shards.mentions, ['worker-1', 'worker-2']);

      final cjkNoSpace = OrchestratorMentions.parse('@前端请看一下样式', roster);
      expect(cjkNoSpace.mentions, ['前端']);

      final broadcast = OrchestratorMentions.parse('@all freeze schema', roster);
      expect(broadcast.isAll, isTrue);

      final emailIgnored = OrchestratorMentions.parse(
        'contact dev@worker.io and foo@all.com',
        roster,
      );
      expect(emailIgnored.mentions, isEmpty);
      expect(emailIgnored.isAll, isFalse);
    });

    test('isDoneMessage detects leading [done] with optional mentions only', () {
      expect(OrchestratorMentions.isDoneMessage('[done] finished'), isTrue);
      expect(
        OrchestratorMentions.isDoneMessage('@指挥官 [done] 完成接口'),
        isTrue,
      );
      expect(
        OrchestratorMentions.isDoneMessage('@worker-1, @指挥官 [DONE]: ok'),
        isTrue,
      );
      expect(
        OrchestratorMentions.isDoneMessage('not [done] yet, keep going'),
        isFalse,
      );
      expect(
        OrchestratorMentions.isDoneMessage('Please post [done] when ready'),
        isFalse,
      );
    });
  });

  group('foldOrchestratorBoard', () {
    test('derives live status from probe, locks, failover, pause/resume, edges, and close', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final events = [
        OrchestratorEvent(
          seq: 1,
          ts: t0,
          type: OrchestratorEventType.title,
          title: 'v3 Engine',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: t0.add(const Duration(seconds: 1)),
          type: OrchestratorEventType.spawn,
          name: '后端',
          sessionId: 'sid-be',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          filesOwned: const ['lib/api/'],
          brief: 'Build API',
        ),
        OrchestratorEvent(
          seq: 3,
          ts: t0.add(const Duration(seconds: 2)),
          type: OrchestratorEventType.spawn,
          name: '前端',
          sessionId: 'sid-fe',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          filesOwned: const ['lib/ui/'],
          brief: 'Build UI',
        ),
        OrchestratorEvent(
          seq: 4,
          ts: t0.add(const Duration(seconds: 3)),
          type: OrchestratorEventType.post,
          from: '后端',
          text: '@all API ready on /v2',
          isAll: true,
        ),
        OrchestratorEvent(
          seq: 5,
          ts: t0.add(const Duration(seconds: 4)),
          type: OrchestratorEventType.pause,
          name: '前端',
        ),
        OrchestratorEvent(
          seq: 6,
          ts: t0.add(const Duration(seconds: 5)),
          type: OrchestratorEventType.model,
          name: '后端',
          sessionId: 'sid-be-2',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          reason: 'rate_limit: 429',
        ),
        OrchestratorEvent(
          seq: 7,
          ts: t0.add(const Duration(seconds: 6)),
          type: OrchestratorEventType.post,
          from: '后端',
          text: '@指挥官 [done] API tested',
          mentions: const ['指挥官'],
          isDone: true,
        ),
      ];

      final snap = foldOrchestratorBoard(
        events,
        probeMember: (name, sid) => switch (name) {
          '后端' => const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: false,
            stepsCount: 4,
            currentActivity: 'run: flutter test',
          ),
          '前端' => const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 2,
            currentActivity: 'edit: lib/ui/dock.dart',
          ),
          _ => OrchestratorLiveProbe.empty,
        },
        lastReadSeq: const {'前端': 3},
      );

      expect(snap.title, 'v3 Engine');
      expect(snap.head, 7);
      expect(snap.closed, isFalse);
      expect(snap.coordinatorPaused, isFalse);
      expect(snap.runningCount, 1);
      expect(snap.waitingCount, 1);
      expect(snap.pausedCount, 1);
      expect(snap.activeMemberCount, 2);

      final be = snap.memberByNameOrSession('后端')!;
      expect(be.sessionId, 'sid-be-2');
      expect(be.status, OrchestratorLiveStatus.waiting);
      expect(be.taskDone, isTrue);
      expect(be.holdsWriteLock, isFalse); // released on [done]
      expect(be.fallbackCount, 1);
      expect(be.failedOverFrom, 'Codex/gpt-5.4-codex');
      expect(be.postsCount, 2);
      expect(be.lastPostSeq, 7);
      expect(be.stepsCount, 4);

      final fe = snap.memberByNameOrSession('sid-fe')!;
      expect(fe.status, OrchestratorLiveStatus.working);
      expect(fe.paused, isTrue);
      expect(fe.holdsWriteLock, isTrue); // still holds lock while paused
      expect(fe.unreadCount, 2); // #4 and #7 after lastReadSeq=3

      // Verify edges include spawn briefs, @all, and direct mentions.
      final coordToBe = snap.edges.firstWhere(
        (e) => e.from == orchestratorCoordinatorName && e.to == '后端',
      );
      expect(coordToBe.directCount, 1);
      final beToCoord = snap.edges.firstWhere(
        (e) => e.from == '后端' && e.to == orchestratorCoordinatorName,
      );
      expect(beToCoord.directCount, 1);
      expect(beToCoord.viaAllCount, 1);
      expect(beToCoord.totalCount, 2);
    });
  });

  group('OrchestratorBoardStore disk mutex & worker IDs', () {
    test('serializes concurrent appends with strictly monotonic seqs', () async {
      final dir = await Directory.systemTemp.createTemp('baocode-board-test-');
      addTearDown(() => dir.delete(recursive: true));

      final store = OrchestratorBoardStore(
        storage: FileOrchestratorBoardStorage(dir.path),
      );

      final futures = [
        for (var i = 0; i < 20; i++)
          store.appendEvent(
            'session-abc',
            (seq) => OrchestratorEvent(
              seq: seq,
              ts: DateTime.utc(2026, 12, 25, 12, 0, i),
              type: OrchestratorEventType.post,
              from: 'w-$i',
              text: 'msg $i',
            ),
          ),
      ];
      final appended = await Future.wait(futures);
      expect(appended.map((e) => e.seq).toList()..sort(), List.generate(20, (i) => i + 1));

      // Fresh store instance reads back all 20 events cleanly from disk.
      final freshStore = OrchestratorBoardStore(
        storage: FileOrchestratorBoardStorage(dir.path),
      );
      expect(await freshStore.exists('session-abc'), isTrue);
      final loaded = await freshStore.readEvents('session-abc');
      expect(loaded, hasLength(20));
      expect(loaded.map((e) => e.seq), List.generate(20, (i) => i + 1));

      // Persists and reloads sidebar worker exclusion IDs.
      await store.recordWorkerId('worker-sid-1');
      await store.recordWorkerId('worker-sid-2');
      final reloadedIds = await freshStore.loadWorkerIds();
      expect(reloadedIds, containsAll(['worker-sid-1', 'worker-sid-2']));
    });
  });
}
